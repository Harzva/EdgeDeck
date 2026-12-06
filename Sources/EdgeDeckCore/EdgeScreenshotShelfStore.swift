import AppKit
import Combine
import Foundation
import ImageIO

public enum EdgeScreenshotError: Error, Equatable, LocalizedError, Sendable {
    case clipboardConcealed
    case clipboardNoImage
    case invalidOrIncompleteImage(String)
    case tccProtectedWithoutAuthorization(String)
    case io(String)

    public var errorDescription: String? {
        switch self {
        case .clipboardConcealed:
            return "Skipped clipboard capture because content is marked concealed or transient"
        case .clipboardNoImage:
            return "Clipboard does not contain an image"
        case let .invalidOrIncompleteImage(path):
            return "File is not a complete readable image: \(path)"
        case let .tccProtectedWithoutAuthorization(path):
            return "Directory requires explicit user authorization: \(path)"
        case let .io(message):
            return message
        }
    }
}

public enum EdgeScreenshotSource: String, Codable, Equatable, CaseIterable, Sendable {
    case pinned
    case staging
    case tendedero
    case systemNonTCC
    case authorizedFolder

    public var displayName: String {
        switch self {
        case .pinned: return "已固定"
        case .staging: return "暂存区"
        case .tendedero: return "Tendedero"
        case .systemNonTCC: return "系统截图"
        case .authorizedFolder: return "已授权目录"
        }
    }
}

public struct EdgeScreenshotItem: Equatable, Identifiable, Sendable {
    public let id: String
    public let url: URL
    public let filename: String
    public let source: EdgeScreenshotSource
    public let fileSizeBytes: Int64
    public let modifiedAt: Date
    public let pixelWidth: Int
    public let pixelHeight: Int

    public var isPinned: Bool {
        source == .pinned
    }

    public init(
        url: URL,
        source: EdgeScreenshotSource,
        fileSizeBytes: Int64,
        modifiedAt: Date,
        pixelWidth: Int,
        pixelHeight: Int
    ) {
        let normalized = url.standardizedFileURL
        self.id = normalized.path
        self.url = normalized
        self.filename = normalized.lastPathComponent
        self.source = source
        self.fileSizeBytes = fileSizeBytes
        self.modifiedAt = modifiedAt
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
    }
}

/// Manages left-edge screenshot staging, pinning, privacy-guarded manual clipboard capture,
/// and strictly bounded 3.0 MB downsampled thumbnail caching with zero cold-start TCC access.
@MainActor
public final class EdgeScreenshotShelfStore: ObservableObject {
    public static let shared = EdgeScreenshotShelfStore()

    nonisolated public static let thumbnailCacheCostLimitBytes: Int = 3 * 1024 * 1024
    nonisolated public static let thumbnailCacheCountLimit: Int = 24
    nonisolated public static let defaultThumbnailMaxPixelSize: Int = 240
    nonisolated public static let refreshCoalesceNanoseconds: UInt64 = 150_000_000
    nonisolated public static let supportedExtensions: Set<String> = [
        "png", "jpg", "jpeg", "webp", "heic", "tiff", "tif", "gif", "bmp",
    ]
    nonisolated public static let concealedPasteboardTypes: Set<NSPasteboard.PasteboardType> = [
        NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"),
        NSPasteboard.PasteboardType("org.nspasteboard.TransientType"),
    ]

    public let paths: EdgeAppPaths
    public let preferences: EdgeDeckPreferences
    public let systemScreencaptureDefaults: UserDefaults?

    @Published public private(set) var items: [EdgeScreenshotItem] = []
    @Published public private(set) var authorizedFolderURL: URL?
    @Published public private(set) var lastStatusMessage: String?
    @Published public private(set) var lastErrorMessage: String?
    @Published public var highlightedScreenshotID: String? = nil

    public var onNewScreenshotsDetected: (@MainActor ([EdgeScreenshotItem]) -> Void)?

    private let thumbnailCache: NSCache<NSString, NSImage>
    private var activeSecurityScopedURL: URL?
    private var coalesceRefreshTask: Task<Void, Never>?
    private var idlePurgeTask: Task<Void, Never>?
    private var hasCompletedInitialScan = false
    private var knownItemPaths: Set<String> = []
    private var selfStagedPaths: Set<String> = []

    public var thumbnailCacheTotalCostLimit: Int {
        thumbnailCache.totalCostLimit
    }

    public var thumbnailCacheMaxCount: Int {
        thumbnailCache.countLimit
    }

    public init(
        paths: EdgeAppPaths = .shared,
        preferences: EdgeDeckPreferences = .shared,
        systemScreencaptureDefaults: UserDefaults? = UserDefaults(suiteName: "com.apple.screencapture")
    ) {
        self.paths = paths
        self.preferences = preferences
        self.systemScreencaptureDefaults = systemScreencaptureDefaults

        let cache = NSCache<NSString, NSImage>()
        cache.totalCostLimit = Self.thumbnailCacheCostLimitBytes
        cache.countLimit = Self.thumbnailCacheCountLimit
        cache.name = "io.edgedeck.screenshots.thumbnails"
        self.thumbnailCache = cache

        restoreAuthorizedFolderFromPreferences()
    }

    public var systemScreencaptureDirectory: URL {
        paths.systemScreencaptureLocation(defaults: systemScreencaptureDefaults)
    }

    /// True when macOS saves screenshots into a TCC-protected folder (`~/Desktop`, `~/Documents`,
    /// `~/Downloads`) and the user has not explicitly authorized a folder via `NSOpenPanel`.
    public var requiresSystemFolderAuthorization: Bool {
        paths.isTCCProtectedDirectory(systemScreencaptureDirectory) && authorizedFolderURL == nil
    }

    public var pinnedItems: [EdgeScreenshotItem] {
        items.filter(\.isPinned)
    }

    public var recentItems: [EdgeScreenshotItem] {
        items.filter { !$0.isPinned }
    }

    /// Active directories safe to scan right now (strictly excluding unauthorized TCC folders).
    public func activeSourceDirectories() -> [(EdgeScreenshotSource, URL)] {
        var sources: [(EdgeScreenshotSource, URL)] = [
            (.pinned, paths.screenshotsPinnedDirectory),
            (.staging, paths.screenshotsStagingDirectory),
        ]
        let tendedero = paths.tendederoScreenshotsDirectory
        if !paths.isTCCProtectedDirectory(tendedero),
           FileManager.default.fileExists(atPath: tendedero.path) {
            sources.append((.tendedero, tendedero))
        }
        let sysDir = systemScreencaptureDirectory
        if !paths.isTCCProtectedDirectory(sysDir),
           FileManager.default.fileExists(atPath: sysDir.path) {
            sources.append((.systemNonTCC, sysDir))
        }
        if let authorized = authorizedFolderURL,
           FileManager.default.fileExists(atPath: authorized.path) {
            sources.append((.authorizedFolder, authorized))
        }
        return deduplicateSources(sources)
    }

    /// Coalesces rapid filesystem events over 150ms before rescanning.
    public func scheduleRefresh() {
        coalesceRefreshTask?.cancel()
        coalesceRefreshTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: Self.refreshCoalesceNanoseconds)
            guard !Task.isCancelled, let self else { return }
            self.refreshNow()
        }
    }

    /// Synchronously scans active non-TCC and explicitly authorized screenshot sources.
    public func refreshNow() {
        coalesceRefreshTask?.cancel()
        coalesceRefreshTask = nil

        let sources = activeSourceDirectories()
        var discovered: [EdgeScreenshotItem] = []
        var seenPaths: Set<String> = []

        for (source, directory) in sources {
            let entries = Self.scanDirectory(directory, source: source)
            for entry in entries where seenPaths.insert(entry.url.path).inserted {
                discovered.append(entry)
            }
        }

        discovered.sort { lhs, rhs in
            if lhs.isPinned != rhs.isPinned {
                return lhs.isPinned && !rhs.isPinned
            }
            if lhs.modifiedAt != rhs.modifiedAt {
                return lhs.modifiedAt > rhs.modifiedAt
            }
            return lhs.filename < rhs.filename
        }

        let now = Date()
        let currentPaths = Set(discovered.map { $0.url.path })
        let newlyDetected: [EdgeScreenshotItem]
        if hasCompletedInitialScan {
            newlyDetected = discovered.filter { item in
                let path = item.url.path
                guard !knownItemPaths.contains(path), !selfStagedPaths.contains(path) else {
                    return false
                }
                return abs(now.timeIntervalSince(item.modifiedAt)) <= 20.0
            }
        } else {
            newlyDetected = []
            hasCompletedInitialScan = true
        }

        knownItemPaths = currentPaths
        selfStagedPaths = selfStagedPaths.intersection(currentPaths)
        items = discovered

        if !newlyDetected.isEmpty {
            onNewScreenshotsDetected?(newlyDetected)
        }
    }

    /// Stores an explicitly user-authorized folder (typically obtained via `NSOpenPanel`).
    public func authorizeFolder(_ url: URL, storeBookmark: Bool = true) {
        stopSecurityScopedAccess()
        let standardized = url.standardizedFileURL
        var bookmarkData: Data?
        if storeBookmark {
            bookmarkData = try? standardized.bookmarkData(
                options: .withSecurityScope,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
        }
        preferences.setAuthorizedScreenshotFolder(url: standardized, bookmark: bookmarkData)
        authorizedFolderURL = standardized
        lastErrorMessage = nil
        lastStatusMessage = "已关联截图目录：\(standardized.lastPathComponent)"
        refreshNow()
    }

    public func clearAuthorizedFolder() {
        stopSecurityScopedAccess()
        preferences.clearAuthorizedScreenshotFolder()
        authorizedFolderURL = nil
        lastStatusMessage = "已取消关联外部截图目录"
        refreshNow()
    }

    /// Manually captures an image from `pasteboard` ONLY when explicitly triggered by user action.
    /// Rejects concealed or transient pasteboard contents (e.g. password managers).
    @discardableResult
    public func captureFromPasteboard(_ pasteboard: NSPasteboard = .general) throws -> EdgeScreenshotItem {
        if Self.containsConcealedOrTransientMarker(in: pasteboard) {
            lastErrorMessage = EdgeScreenshotError.clipboardConcealed.localizedDescription
            throw EdgeScreenshotError.clipboardConcealed
        }

        try paths.ensureCoreDirectories()

        if let pngData = pasteboard.data(forType: .png),
           let written = try writeStagedImageData(pngData, preferredExtension: "png") {
            selfStagedPaths.insert(written.url.path)
            lastErrorMessage = nil
            lastStatusMessage = "已从剪贴板暂存截图"
            refreshNow()
            return written
        }

        if let tiffData = pasteboard.data(forType: .tiff),
           let rep = NSBitmapImageRep(data: tiffData),
           let pngData = rep.representation(using: .png, properties: [:]),
           let written = try writeStagedImageData(pngData, preferredExtension: "png") {
            selfStagedPaths.insert(written.url.path)
            lastErrorMessage = nil
            lastStatusMessage = "已从剪贴板暂存截图"
            refreshNow()
            return written
        }

        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] {
            let staged = try stageDroppedImageURLs(urls)
            if let first = staged.first {
                lastErrorMessage = nil
                lastStatusMessage = "已从剪贴板暂存图片文件"
                return first
            }
        }

        lastErrorMessage = EdgeScreenshotError.clipboardNoImage.localizedDescription
        throw EdgeScreenshotError.clipboardNoImage
    }

    /// Validates dropped image files for completeness and copies them into `Screenshots/Staging/`.
    @discardableResult
    public func stageDroppedImageURLs(_ urls: [URL]) throws -> [EdgeScreenshotItem] {
        try paths.ensureCoreDirectories()
        var staged: [EdgeScreenshotItem] = []

        for rawURL in urls {
            let url = rawURL.standardizedFileURL
            guard url.isFileURL,
                  !url.lastPathComponent.hasPrefix("."),
                  Self.supportedExtensions.contains(url.pathExtension.lowercased()),
                  Self.inspectCompleteImage(at: url) != nil else {
                continue
            }
            let destination = uniqueDestinationURL(
                forFilename: url.lastPathComponent,
                in: paths.screenshotsStagingDirectory
            )
            do {
                try FileManager.default.copyItem(at: url, to: destination)
            } catch {
                throw EdgeScreenshotError.io("Unable to stage screenshot \(url.lastPathComponent): \(error.localizedDescription)")
            }
            if let item = Self.buildItem(at: destination, source: .staging) {
                selfStagedPaths.insert(item.url.path)
                staged.append(item)
            }
        }

        if !staged.isEmpty {
            lastErrorMessage = nil
            lastStatusMessage = "已暂存 \(staged.count) 张截图"
            refreshNow()
        }
        return staged
    }

    /// Cross-volume safe pin operation using `FileManager.copyItem` into `Screenshots/Pinned/`.
    @discardableResult
    public func pinScreenshot(_ item: EdgeScreenshotItem) throws -> EdgeScreenshotItem {
        if item.isPinned {
            return item
        }
        try paths.ensureCoreDirectories()
        let destination = uniqueDestinationURL(
            forFilename: item.filename,
            in: paths.screenshotsPinnedDirectory
        )
        do {
            try FileManager.default.copyItem(at: item.url, to: destination)
        } catch {
            throw EdgeScreenshotError.io("Unable to pin screenshot: \(error.localizedDescription)")
        }
        guard let pinnedItem = Self.buildItem(at: destination, source: .pinned) else {
            throw EdgeScreenshotError.invalidOrIncompleteImage(destination.path)
        }
        selfStagedPaths.insert(pinnedItem.url.path)
        lastErrorMessage = nil
        lastStatusMessage = "已固定截图：\(pinnedItem.filename)"
        refreshNow()
        return pinnedItem
    }

    public func deleteScreenshot(_ item: EdgeScreenshotItem) throws {
        let manager = FileManager.default
        let cacheKey = Self.thumbnailCacheKey(for: item.url, maxPixelSize: Self.defaultThumbnailMaxPixelSize)
        thumbnailCache.removeObject(forKey: cacheKey)

        guard manager.fileExists(atPath: item.url.path) else {
            refreshNow()
            return
        }
        do {
            switch item.source {
            case .staging, .pinned:
                try manager.removeItem(at: item.url)
            case .tendedero, .systemNonTCC, .authorizedFolder:
                do {
                    try manager.trashItem(at: item.url, resultingItemURL: nil)
                } catch {
                    try manager.removeItem(at: item.url)
                }
            }
        } catch {
            throw EdgeScreenshotError.io("Unable to remove screenshot: \(error.localizedDescription)")
        }
        lastErrorMessage = nil
        lastStatusMessage = "已移除截图：\(item.filename)"
        refreshNow()
    }

    /// Synchronous downsampled thumbnail lookup/decode strictly capped by `totalCostLimit = 3 MB` and `countLimit = 24`.
    public func loadThumbnail(
        for item: EdgeScreenshotItem,
        maxPixelSize: Int = EdgeScreenshotShelfStore.defaultThumbnailMaxPixelSize
    ) -> NSImage? {
        cancelScheduledPurge()
        let key = Self.thumbnailCacheKey(for: item.url, maxPixelSize: maxPixelSize)
        if let cached = thumbnailCache.object(forKey: key) {
            return cached
        }
        guard let decoded = Self.decodeDownsampledCGImage(from: item.url, maxPixelSize: maxPixelSize) else {
            return nil
        }
        let image = NSImage(
            cgImage: decoded.cgImage,
            size: NSSize(width: decoded.cgImage.width, height: decoded.cgImage.height)
        )
        thumbnailCache.setObject(image, forKey: key, cost: decoded.byteCost)
        return image
    }

    /// Asynchronous off-main-thread downsampled thumbnail decode with MainActor bounded `NSCache` insertion.
    public func thumbnail(
        for item: EdgeScreenshotItem,
        maxPixelSize: Int = EdgeScreenshotShelfStore.defaultThumbnailMaxPixelSize
    ) async -> NSImage? {
        cancelScheduledPurge()
        let key = Self.thumbnailCacheKey(for: item.url, maxPixelSize: maxPixelSize)
        if let cached = thumbnailCache.object(forKey: key) {
            return cached
        }
        let targetURL = item.url
        let decoded = await Task.detached(priority: .utility) {
            Self.decodeDownsampledCGImage(from: targetURL, maxPixelSize: maxPixelSize)
        }.value
        guard let decoded else { return nil }
        let image = NSImage(
            cgImage: decoded.cgImage,
            size: NSSize(width: decoded.cgImage.width, height: decoded.cgImage.height)
        )
        thumbnailCache.setObject(image, forKey: key, cost: decoded.byteCost)
        return image
    }

    public func purgeThumbnailCache() {
        cancelScheduledPurge()
        thumbnailCache.removeAllObjects()
    }

    public func schedulePurgeAfterDrawerClose(delaySeconds: TimeInterval = 10) {
        idlePurgeTask?.cancel()
        let clampedSeconds = max(0.05, delaySeconds)
        let nanos = UInt64((clampedSeconds * 1_000_000_000).rounded())
        idlePurgeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: nanos)
            guard !Task.isCancelled, let self else { return }
            self.thumbnailCache.removeAllObjects()
        }
    }

    public func cancelScheduledPurge() {
        idlePurgeTask?.cancel()
        idlePurgeTask = nil
    }

    // MARK: - Pure Static Helpers

    /// Copies a screenshot item onto `pasteboard` with both `.fileURL` and `.png` representations
    /// decoded safely via ImageIO / `NSBitmapImageRep`.
    @discardableResult
    nonisolated public static func copyScreenshotToPasteboard(
        _ item: EdgeScreenshotItem,
        pasteboard: NSPasteboard = .general
    ) -> Bool {
        let fileURL = item.url.standardizedFileURL
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return false
        }
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(fileURL as CFURL, sourceOptions as CFDictionary),
              CGImageSourceGetStatus(source) == .statusComplete,
              CGImageSourceGetCount(source) > 0 else {
            return false
        }

        let pngData: Data
        if fileURL.pathExtension.lowercased() == "png",
           let rawData = try? Data(contentsOf: fileURL),
           !rawData.isEmpty {
            pngData = rawData
        } else if let cgImage = CGImageSourceCreateImageAtIndex(source, 0, sourceOptions as CFDictionary),
                  let encoded = NSBitmapImageRep(cgImage: cgImage).representation(using: .png, properties: [:]) {
            pngData = encoded
        } else {
            return false
        }

        let pbItem = NSPasteboardItem()
        pbItem.setString(fileURL.absoluteString, forType: .fileURL)
        pbItem.setData(pngData, forType: .png)
        pasteboard.clearContents()
        return pasteboard.writeObjects([pbItem])
    }

    nonisolated public static func containsConcealedOrTransientMarker(in pasteboard: NSPasteboard) -> Bool {
        if let types = pasteboard.types, !concealedPasteboardTypes.isDisjoint(with: types) {
            return true
        }
        if let items = pasteboard.pasteboardItems {
            for item in items {
                if !concealedPasteboardTypes.isDisjoint(with: item.types) {
                    return true
                }
            }
        }
        return false
    }

    nonisolated public static func decodeDownsampledCGImage(
        from url: URL,
        maxPixelSize: Int = defaultThumbnailMaxPixelSize
    ) -> (cgImage: CGImage, byteCost: Int)? {
        let clampedMax = max(32, min(maxPixelSize, 512))
        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary),
              CGImageSourceGetStatus(source) == .statusComplete else {
            return nil
        }
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCache: false,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: clampedMax,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
            return nil
        }
        let cost = max(1, cgImage.bytesPerRow * cgImage.height)
        return (cgImage, cost)
    }

    nonisolated public static func inspectCompleteImage(at url: URL) -> (width: Int, height: Int)? {
        let options: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options as CFDictionary),
              CGImageSourceGetStatus(source) == .statusComplete,
              CGImageSourceGetCount(source) > 0,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, options as CFDictionary) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else {
            return nil
        }
        return (width, height)
    }

    nonisolated private static func scanDirectory(
        _ directoryURL: URL,
        source: EdgeScreenshotSource
    ) -> [EdgeScreenshotItem] {
        let manager = FileManager.default
        guard manager.fileExists(atPath: directoryURL.path),
              let children = try? manager.contentsOfDirectory(
                  at: directoryURL,
                  includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .contentModificationDateKey, .fileSizeKey],
                  options: [.skipsHiddenFiles]
              ) else {
            return []
        }

        var results: [EdgeScreenshotItem] = []
        for child in children {
            let name = child.lastPathComponent
            guard !name.hasPrefix("."),
                  supportedExtensions.contains(child.pathExtension.lowercased()) else {
                continue
            }
            if let item = buildItem(at: child, source: source) {
                results.append(item)
            }
        }
        return results
    }

    nonisolated private static func buildItem(
        at url: URL,
        source: EdgeScreenshotSource
    ) -> EdgeScreenshotItem? {
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey])
        guard values?.isRegularFile == true,
              let dimensions = inspectCompleteImage(at: url) else {
            return nil
        }
        return EdgeScreenshotItem(
            url: url,
            source: source,
            fileSizeBytes: Int64(values?.fileSize ?? 0),
            modifiedAt: values?.contentModificationDate ?? Date.distantPast,
            pixelWidth: dimensions.width,
            pixelHeight: dimensions.height
        )
    }

    nonisolated private static func thumbnailCacheKey(for url: URL, maxPixelSize: Int) -> NSString {
        "\(url.standardizedFileURL.path)#\(maxPixelSize)" as NSString
    }

    private func writeStagedImageData(
        _ data: Data,
        preferredExtension: String
    ) throws -> EdgeScreenshotItem? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let baseName = "clipboard-\(formatter.string(from: Date())).\(preferredExtension)"
        let targetURL = uniqueDestinationURL(forFilename: baseName, in: paths.screenshotsStagingDirectory)
        do {
            try data.write(to: targetURL, options: .atomic)
        } catch {
            throw EdgeScreenshotError.io("Unable to save clipboard image: \(error.localizedDescription)")
        }
        guard let item = Self.buildItem(at: targetURL, source: .staging) else {
            try? FileManager.default.removeItem(at: targetURL)
            throw EdgeScreenshotError.invalidOrIncompleteImage(targetURL.path)
        }
        return item
    }

    private func uniqueDestinationURL(forFilename filename: String, in directory: URL) -> URL {
        let manager = FileManager.default
        let cleanName = filename.hasPrefix(".") ? "image-\(filename.dropFirst())" : filename
        let baseCandidate = directory.appendingPathComponent(cleanName, isDirectory: false)
        if !manager.fileExists(atPath: baseCandidate.path) {
            return baseCandidate
        }
        let stem = (cleanName as NSString).deletingPathExtension
        let ext = (cleanName as NSString).pathExtension
        for idx in 2...999 {
            let nextName = ext.isEmpty ? "\(stem)-\(idx)" : "\(stem)-\(idx).\(ext)"
            let candidate = directory.appendingPathComponent(nextName, isDirectory: false)
            if !manager.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        let suffix = UUID().uuidString.prefix(6).lowercased()
        let fallbackName = ext.isEmpty ? "\(stem)-\(suffix)" : "\(stem)-\(suffix).\(ext)"
        return directory.appendingPathComponent(fallbackName, isDirectory: false)
    }

    private func deduplicateSources(
        _ raw: [(EdgeScreenshotSource, URL)]
    ) -> [(EdgeScreenshotSource, URL)] {
        var seen: Set<String> = []
        var result: [(EdgeScreenshotSource, URL)] = []
        for (source, url) in raw {
            let normalized = url.standardizedFileURL.resolvingSymlinksInPath().path.lowercased()
            if seen.insert(normalized).inserted {
                result.append((source, url.standardizedFileURL))
            }
        }
        return result
    }

    private func restoreAuthorizedFolderFromPreferences() {
        if let bookmark = preferences.screenshotAuthorizedFolderBookmark {
            var isStale = false
            if let resolved = try? URL(
                resolvingBookmarkData: bookmark,
                options: [.withSecurityScope],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) {
                if resolved.startAccessingSecurityScopedResource() {
                    activeSecurityScopedURL = resolved
                }
                authorizedFolderURL = resolved.standardizedFileURL
                return
            }
        }
        if let path = preferences.screenshotAuthorizedFolderPath, !path.isEmpty {
            let url = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
            if FileManager.default.fileExists(atPath: url.path) {
                authorizedFolderURL = url
            }
        }
    }

    private func stopSecurityScopedAccess() {
        activeSecurityScopedURL?.stopAccessingSecurityScopedResource()
        activeSecurityScopedURL = nil
    }
}
