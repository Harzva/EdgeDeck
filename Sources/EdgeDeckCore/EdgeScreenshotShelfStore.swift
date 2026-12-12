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
            return "已跳过受保护或临时剪贴板内容"
        case .clipboardNoImage:
            return "剪贴板当前没有图片"
        case let .invalidOrIncompleteImage(path):
            return "文件不是完整可读的图片：\(path)"
        case let .tccProtectedWithoutAuthorization(path):
            return "访问该目录需要手动授权：\(path)"
        case let .io(message):
            return message
        }
    }
}

public enum EdgeScreenshotSource: String, Codable, Equatable, CaseIterable, Sendable {
    case pinned
    case staging
    case imported
    case tendedero
    case systemNonTCC
    case authorizedFolder

    public var displayName: String {
        switch self {
        case .pinned: return "已固定"
        case .staging: return "暂存区"
        case .imported: return "导入图片"
        case .tendedero: return "Tendedero"
        case .systemNonTCC: return "系统截图"
        case .authorizedFolder: return "已授权目录"
        }
    }
}

public struct EdgeScreenshotItem: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let url: URL
    public let filename: String
    public let source: EdgeScreenshotSource
    public let fileSizeBytes: Int64
    public let modifiedAt: Date
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let batchID: String?
    public let batchTitle: String?

    public var isPinned: Bool {
        source == .pinned
    }

    public var isImported: Bool {
        source == .imported
    }

    public var isScreenshotCategory: Bool {
        source != .imported && source != .pinned
    }

    public init(
        url: URL,
        source: EdgeScreenshotSource,
        fileSizeBytes: Int64,
        modifiedAt: Date,
        pixelWidth: Int,
        pixelHeight: Int,
        batchID: String? = nil,
        batchTitle: String? = nil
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
        self.batchID = batchID
        self.batchTitle = batchTitle
    }
}

/// Visual shelf entry representing either a single image or a layered multi-image import stack.
public enum EdgeScreenshotShelfEntry: Identifiable, Equatable, Sendable {
    case single(EdgeScreenshotItem)
    case stack(id: String, title: String, items: [EdgeScreenshotItem])

    public var id: String {
        switch self {
        case let .single(item):
            return item.id
        case let .stack(id, _, _):
            return "stack:\(id)"
        }
    }

    public var latestModifiedAt: Date {
        switch self {
        case let .single(item):
            return item.modifiedAt
        case let .stack(_, _, items):
            return items.map(\.modifiedAt).max() ?? Date.distantPast
        }
    }

    public var allItems: [EdgeScreenshotItem] {
        switch self {
        case let .single(item):
            return [item]
        case let .stack(_, _, items):
            return items
        }
    }

    public var isPinned: Bool {
        switch self {
        case let .single(item):
            return item.isPinned
        case let .stack(_, _, items):
            return !items.isEmpty && items.allSatisfy(\.isPinned)
        }
    }
}

private struct EdgeScreenshotShelfMetadata: Codable, Equatable {
    var pinnedOriginByPinnedPath: [String: String] = [:]
    var customOrderIDs: [String] = []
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
    @Published public private(set) var customOrderIDs: [String] = []
    @Published public private(set) var authorizedFolderURL: URL?
    @Published public private(set) var customImportedFolderURL: URL?
    @Published public private(set) var lastStatusMessage: String?
    @Published public private(set) var lastErrorMessage: String?
    @Published public var highlightedScreenshotID: String? = nil

    public var onNewScreenshotsDetected: (@MainActor ([EdgeScreenshotItem]) -> Void)?

    private let thumbnailCache: NSCache<NSString, NSImage>
    private var activeSecurityScopedURL: URL?
    private var activeImportedSecurityScopedURL: URL?
    private var coalesceRefreshTask: Task<Void, Never>?
    private var followUpRefreshTask: Task<Void, Never>?
    private var idlePurgeTask: Task<Void, Never>?
    private var hasCompletedInitialScan = false
    private var knownItemPaths: Set<String> = []
    private var selfStagedPaths: Set<String> = []
    private var pinnedOriginByPinnedPath: [String: String] = [:]

    private var locationObserver: AnyCancellable?
    private var storageError: String?

    // Local metadata only. A missing volume must never look like an empty shelf.
    private var metadataFileURL: URL {
        paths.baseURL.appendingPathComponent("Screenshots/.shelf-metadata.json", isDirectory: false)
    }

    private var indexFileURL: URL {
        paths.baseURL.appendingPathComponent("screenshot-index.json", isDirectory: false)
    }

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
        restoreCustomImportedFolderFromPreferences()
        loadShelfMetadata()
        if paths.hasMediaLocation,
           let data = try? Data(contentsOf: indexFileURL),
           let cached = try? JSONDecoder().decode([EdgeScreenshotItem].self, from: data) {
            items = Self.sortByPinnedAndCustomOrder(
                cached, customOrderIDs: customOrderIDs, id: \.id, isPinned: \.isPinned,
                modifiedAt: \.modifiedAt, tieBreaker: \.filename
            )
        }
        locationObserver = NotificationCenter.default.publisher(for: .edgeMediaLocationDidChange)
            .merge(with: NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.stopSecurityScopedAccess()
                self.stopImportedSecurityScopedAccess()
                self.authorizedFolderURL = nil
                self.customImportedFolderURL = nil
                self.restoreAuthorizedFolderFromPreferences()
                self.restoreCustomImportedFolderFromPreferences()
                self.loadShelfMetadata()
                self.hasCompletedInitialScan = false
                self.refreshNow()
            }
    }

    public var systemScreencaptureDirectory: URL {
        paths.systemScreencaptureLocation(defaults: systemScreencaptureDefaults)
    }

    public var effectiveImportedDirectory: URL {
        paths.hasMediaLocation ? paths.screenshotsImportedDirectory
            : (customImportedFolderURL ?? paths.screenshotsImportedDirectory)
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

    public var screenshotCategoryItems: [EdgeScreenshotItem] {
        items.filter(\.isScreenshotCategory)
    }

    public var importedItems: [EdgeScreenshotItem] {
        items.filter(\.isImported)
    }

    /// Groups items sharing a non-nil `batchID` with 2+ items into layered stacks,
    /// preserving pinned-first + user custom order + recency fallback.
    nonisolated public static func groupIntoShelfEntries(
        _ sourceItems: [EdgeScreenshotItem],
        customOrderIDs: [String] = []
    ) -> [EdgeScreenshotShelfEntry] {
        var groupedByBatch: [String: [EdgeScreenshotItem]] = [:]
        var singles: [EdgeScreenshotItem] = []

        for item in sourceItems {
            if let batchID = item.batchID, !batchID.isEmpty {
                groupedByBatch[batchID, default: []].append(item)
            } else {
                singles.append(item)
            }
        }

        var entries: [EdgeScreenshotShelfEntry] = singles.map { .single($0) }
        for (batchID, rawGroup) in groupedByBatch {
            let sortedGroup = rawGroup.sorted { lhs, rhs in
                if lhs.modifiedAt != rhs.modifiedAt {
                    return lhs.modifiedAt > rhs.modifiedAt
                }
                return lhs.filename < rhs.filename
            }
            if sortedGroup.count >= 2 {
                let rawTitle = sortedGroup.first?.batchTitle
                let title = (rawTitle?.isEmpty == false)
                    ? rawTitle!
                    : displayTitleForBatchFolder(batchID, count: sortedGroup.count)
                entries.append(.stack(id: batchID, title: title, items: sortedGroup))
            } else if let only = sortedGroup.first {
                entries.append(.single(only))
            }
        }

        return sortByPinnedAndCustomOrder(
            entries,
            customOrderIDs: customOrderIDs,
            id: \.id,
            isPinned: \.isPinned,
            modifiedAt: \.latestModifiedAt,
            tieBreaker: \.id
        )
    }

    nonisolated private static func sortByPinnedAndCustomOrder<T>(
        _ elements: [T],
        customOrderIDs: [String],
        id: (T) -> String,
        isPinned: (T) -> Bool,
        modifiedAt: (T) -> Date,
        tieBreaker: (T) -> String
    ) -> [T] {
        var rankByID: [String: Int] = [:]
        rankByID.reserveCapacity(customOrderIDs.count)
        for (idx, itemID) in customOrderIDs.enumerated() where rankByID[itemID] == nil {
            rankByID[itemID] = idx
        }

        func sortZone(_ zone: [T]) -> [T] {
            var unranked: [T] = []
            var ranked: [(element: T, rank: Int)] = []
            for element in zone {
                if let rank = rankByID[id(element)] {
                    ranked.append((element, rank))
                } else {
                    unranked.append(element)
                }
            }
            unranked.sort { lhs, rhs in
                let lhsDate = modifiedAt(lhs)
                let rhsDate = modifiedAt(rhs)
                if lhsDate != rhsDate {
                    return lhsDate > rhsDate
                }
                return tieBreaker(lhs) < tieBreaker(rhs)
            }
            ranked.sort { $0.rank < $1.rank }
            return unranked + ranked.map(\.element)
        }

        let pinned = elements.filter(isPinned)
        let unpinned = elements.filter { !isPinned($0) }
        return sortZone(pinned) + sortZone(unpinned)
    }

    /// Active directories safe to scan right now (strictly excluding unauthorized TCC folders).
    public func activeSourceDirectories() -> [(EdgeScreenshotSource, URL)] {
        var sources: [(EdgeScreenshotSource, URL)] = [
            (.pinned, paths.screenshotsPinnedDirectory),
            (.staging, paths.screenshotsStagingDirectory),
            (.imported, effectiveImportedDirectory),
        ]
        if paths.hasMediaLocation {
            sources.append((.systemNonTCC, paths.systemScreenshotsDirectory))
        }
        if paths.hasMediaLocation, let customImportedFolderURL {
            // The custom folder remains a readable source, never a second write destination.
            sources.append((.imported, customImportedFolderURL))
        }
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
    /// Schedules one short follow-up rescan if no new screenshot was ready yet (e.g. atomic screencapture write).
    public func scheduleRefresh() {
        coalesceRefreshTask?.cancel()
        followUpRefreshTask?.cancel()
        followUpRefreshTask = nil
        coalesceRefreshTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: Self.refreshCoalesceNanoseconds)
            guard !Task.isCancelled, let self else { return }
            let detected = self.refreshNowReturningNewlyDetected()
            if detected.isEmpty {
                self.followUpRefreshTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 450_000_000)
                    guard !Task.isCancelled, let self else { return }
                    _ = self.refreshNowReturningNewlyDetected()
                }
            }
        }
    }

    /// Synchronously scans active non-TCC and explicitly authorized screenshot sources.
    public func refreshNow() {
        followUpRefreshTask?.cancel()
        followUpRefreshTask = nil
        _ = refreshNowReturningNewlyDetected()
    }

    @discardableResult
    private func refreshNowReturningNewlyDetected() -> [EdgeScreenshotItem] {
        coalesceRefreshTask?.cancel()
        coalesceRefreshTask = nil

        guard storageAvailableForScan() else { return [] }
        let sources = activeSourceDirectories()
        var rawDiscovered: [EdgeScreenshotItem] = []
        var seenPaths: Set<String> = []

        for (source, directory) in sources {
            let entries = Self.scanDirectory(directory, source: source)
            for entry in entries where seenPaths.insert(entry.url.path).inserted {
                rawDiscovered.append(entry)
            }
        }

        // A disconnect in the middle of enumeration must not invalidate any paths.
        guard storageAvailableForScan() else { return [] }
        let livePinnedIDs = Set(rawDiscovered.filter(\.isPinned).map(\.id))
        let liveOrigins = pinnedOriginByPinnedPath.filter { livePinnedIDs.contains($0.key) }
        if !paths.hasMediaLocation, liveOrigins != pinnedOriginByPinnedPath {
            pinnedOriginByPinnedPath = liveOrigins
            saveShelfMetadata()
        }

        let suppressedOriginPaths = Set(liveOrigins.values)
        var pinnedFingerprints: Set<String> = []
        for entry in rawDiscovered where entry.isPinned {
            pinnedFingerprints.insert(Self.dedupFingerprint(for: entry))
        }

        let deduplicated = rawDiscovered.filter { entry in
            if entry.isPinned { return true }
            if suppressedOriginPaths.contains(entry.id) { return false }
            if pinnedFingerprints.contains(Self.dedupFingerprint(for: entry)) { return false }
            return true
        }

        let discovered = Self.sortByPinnedAndCustomOrder(
            deduplicated,
            customOrderIDs: customOrderIDs,
            id: \.id,
            isPinned: \.isPinned,
            modifiedAt: \.modifiedAt,
            tieBreaker: \.filename
        )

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
        if paths.hasMediaLocation, items != discovered {
            do {
                try JSONEncoder().encode(discovered).write(to: indexFileURL, options: .atomic)
            } catch {
                lastErrorMessage = "截图索引保存失败：\(error.localizedDescription)"
            }
        }
        items = discovered

        if !newlyDetected.isEmpty {
            followUpRefreshTask?.cancel()
            followUpRefreshTask = nil
            onNewScreenshotsDetected?(newlyDetected)
        }
        return newlyDetected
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

    public func clearErrorMessage() {
        lastErrorMessage = nil
    }

    public func clearStatusMessage() {
        lastStatusMessage = nil
    }

    public func clearAuthorizedFolder() {
        stopSecurityScopedAccess()
        preferences.clearAuthorizedScreenshotFolder()
        authorizedFolderURL = nil
        lastStatusMessage = "已取消关联外部截图目录"
        refreshNow()
    }

    public func authorizeCustomImportedFolder(_ url: URL, storeBookmark: Bool = true) {
        stopImportedSecurityScopedAccess()
        let standardized = url.standardizedFileURL
        var bookmarkData: Data?
        if storeBookmark {
            bookmarkData = try? standardized.bookmarkData(
                options: .withSecurityScope,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
        }
        preferences.setCustomImportedImagesFolder(url: standardized, bookmark: bookmarkData)
        customImportedFolderURL = standardized
        lastErrorMessage = nil
        lastStatusMessage = "已设置图片导入目录：\(standardized.lastPathComponent)"
        refreshNow()
    }

    public func clearCustomImportedFolder() {
        stopImportedSecurityScopedAccess()
        preferences.clearCustomImportedImagesFolder()
        customImportedFolderURL = nil
        lastStatusMessage = "已恢复默认图片导入目录"
        refreshNow()
    }

    /// Only the native capture completion path calls this. Manual pasteboard imports
    /// remain separate and must never re-trigger a drawer or a post-capture action.
    public private(set) var incomingSystemScreenshot: URL?

    @discardableResult
    public func saveSystemScreenshotPNG(_ data: Data) throws -> URL {
        guard paths.hasMediaLocation else {
            throw EdgeScreenshotError.io("请先选择媒体保存位置。")
        }
        let directory = paths.systemScreenshotsDirectory
        try checkStorage(directory: directory, requiredBytes: Int64(data.count))
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.dateFormat = "yyyy-MM-dd HH.mm.ss.SSS"
        let file = directory.appendingPathComponent("截屏\(date.string(from: Date()))-\(UUID().uuidString.prefix(8)).png")
        do {
            try data.write(to: file, options: .atomic)
        } catch {
            let message = "截图仍在剪贴板，未能写入媒体目录。\(error.localizedDescription)"
            lastErrorMessage = message
            throw EdgeScreenshotError.io(message)
        }
        incomingSystemScreenshot = file
        defer { incomingSystemScreenshot = nil }
        let initial = !hasCompletedInitialScan
        refreshNow()
        if initial, let item = items.first(where: { $0.url.path == file.path }) {
            onNewScreenshotsDetected?([item])
        }
        return file
    }

    /// Manually captures an image from `pasteboard` ONLY when explicitly triggered by user action.
    /// Rejects concealed or transient pasteboard contents (e.g. password managers).
    @discardableResult
    public func captureFromPasteboard(_ pasteboard: NSPasteboard = .general) throws -> EdgeScreenshotItem {
        if Self.containsConcealedOrTransientMarker(in: pasteboard) {
            lastErrorMessage = EdgeScreenshotError.clipboardConcealed.localizedDescription
            throw EdgeScreenshotError.clipboardConcealed
        }

        try checkStorage()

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

    /// Validates dropped image files for completeness and imports them into `effectiveImportedDirectory`.
    /// Multiple dropped images (2+) are grouped in a batch subfolder so they render as a layered stack.
    @discardableResult
    public func stageDroppedImageURLs(_ urls: [URL], applyAutoCopy: Bool = true) throws -> [EdgeScreenshotItem] {
        let importRoot = effectiveImportedDirectory
        try checkStorage()

        var validURLs: [URL] = []
        for rawURL in urls {
            let url = rawURL.standardizedFileURL
            guard url.isFileURL,
                  !url.lastPathComponent.hasPrefix("."),
                  Self.supportedExtensions.contains(url.pathExtension.lowercased()),
                  Self.inspectCompleteImage(at: url) != nil else {
                continue
            }
            validURLs.append(url)
        }
        guard !validURLs.isEmpty else { return [] }

        let totalBytes = try validURLs.reduce(Int64(0)) { total, url in
            total + Int64(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        }
        try checkStorage(directory: importRoot, requiredBytes: totalBytes)
        let isMultiBatch = validURLs.count >= 2
        let batchID: String?
        let destinationDirectory: URL
        if isMultiBatch {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyyMMdd-HHmmss"
            let suffix = UUID().uuidString.prefix(4).lowercased()
            let folderName = "Batch-\(formatter.string(from: Date()))-\(suffix)"
            let batchURL = importRoot.appendingPathComponent(folderName, isDirectory: true)
            try FileManager.default.createDirectory(at: batchURL, withIntermediateDirectories: false)
            batchID = folderName
            destinationDirectory = batchURL
        } else {
            batchID = nil
            destinationDirectory = importRoot
        }

        let batchTitle = batchID.map { Self.displayTitleForBatchFolder($0, count: validURLs.count) }
        var staged: [EdgeScreenshotItem] = []

        for url in validURLs {
            try checkStorage(directory: destinationDirectory)
            let destination = uniqueDestinationURL(
                forFilename: url.lastPathComponent,
                in: destinationDirectory
            )
            do {
                try FileManager.default.copyItem(at: url.resolvingSymlinksInPath(), to: destination)
            } catch {
                try checkStorage()
                throw EdgeScreenshotError.io("图片导入失败：\(url.lastPathComponent)，\(error.localizedDescription)")
            }
            if let item = Self.buildItem(
                at: destination,
                source: .imported,
                batchID: batchID,
                batchTitle: batchTitle
            ) {
                selfStagedPaths.insert(item.url.path)
                staged.append(item)
            }
        }

        if !staged.isEmpty {
            switch applyAutoCopy ? preferences.importedImageAutoCopyMode : .none {
            case .none:
                break
            case .image:
                _ = Self.copyImagesToPasteboard(staged)
            case .filePath:
                _ = Self.copyPathsToPasteboard(staged)
            }
            lastErrorMessage = nil
            lastStatusMessage = isMultiBatch
                ? "已收拢 \(staged.count) 张图片为分层图集"
                : "已导入 1 张图片"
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
        try checkStorage(directory: paths.screenshotsPinnedDirectory, requiredBytes: item.fileSizeBytes)
        let destination = uniqueDestinationURL(
            forFilename: item.filename,
            in: paths.screenshotsPinnedDirectory
        )
        do {
            try FileManager.default.copyItem(at: item.url, to: destination)
        } catch {
            try checkStorage()
            throw EdgeScreenshotError.io("收藏截图失败：\(error.localizedDescription)")
        }
        guard let pinnedItem = Self.buildItem(at: destination, source: .pinned) else {
            throw EdgeScreenshotError.invalidOrIncompleteImage(destination.path)
        }
        selfStagedPaths.insert(pinnedItem.url.path)
        pinnedOriginByPinnedPath[pinnedItem.id] = item.id
        replaceCustomOrderID(from: item.id, to: pinnedItem.id, insertAtTopIfMissing: true)
        saveShelfMetadata()
        lastErrorMessage = nil
        lastStatusMessage = "已收藏置顶：\(pinnedItem.filename)"
        refreshNow()
        return pinnedItem
    }

    /// Unpins a pinned screenshot: removes the `Screenshots/Pinned/` duplicate if the original file still exists
    /// in an active non-pinned folder, or moves it safely back into `Screenshots/Staging/` so no image is lost.
    @discardableResult
    public func unpinScreenshot(_ item: EdgeScreenshotItem) throws -> EdgeScreenshotItem? {
        guard item.isPinned else {
            return item
        }
        try requireManagedItem(item)
        let manager = FileManager.default
        let cacheKey = Self.thumbnailCacheKey(for: item.url, maxPixelSize: Self.defaultThumbnailMaxPixelSize)
        thumbnailCache.removeObject(forKey: cacheKey)

        let existingOriginURL = resolveExistingOriginURL(forPinned: item)
        let restoredID: String

        if let originURL = existingOriginURL {
            try requireManagedItem(item)
            if manager.fileExists(atPath: item.url.path) {
                try manager.removeItem(at: item.url)
            }
            restoredID = originURL.standardizedFileURL.path
        } else if manager.fileExists(atPath: item.url.path) {
            try checkStorage(directory: paths.screenshotsStagingDirectory)
            let destination = uniqueDestinationURL(
                forFilename: item.filename,
                in: paths.screenshotsStagingDirectory
            )
            do {
                try manager.moveItem(at: item.url, to: destination)
            } catch {
                try checkStorage()
                throw EdgeScreenshotError.io("取消收藏失败：\(error.localizedDescription)")
            }
            let standardizedDest = destination.standardizedFileURL.path
            selfStagedPaths.insert(standardizedDest)
            restoredID = standardizedDest
        } else {
            if paths.hasMediaLocation {
                throw EdgeScreenshotError.io("收藏文件暂不可用，请检查媒体保存位置。")
            }
            pinnedOriginByPinnedPath.removeValue(forKey: item.id)
            removeCustomOrderID(item.id)
            saveShelfMetadata()
            refreshNow()
            return nil
        }

        pinnedOriginByPinnedPath.removeValue(forKey: item.id)
        replaceCustomOrderID(from: item.id, to: restoredID, insertAtTopIfMissing: true)
        saveShelfMetadata()
        lastErrorMessage = nil
        lastStatusMessage = "已取消置顶：\(item.filename)"
        refreshNow()
        return items.first(where: { $0.id == restoredID })
    }

    /// Moves/swaps `sourceID` to `targetID`'s slot, persisting custom order and automatically pinning/unpinning
    /// if the drag crosses between the pinned and unpinned zones.
    @discardableResult
    public func moveItem(
        sourceID: String,
        toTargetID targetID: String
    ) throws -> (movedItem: EdgeScreenshotItem, pinStateChanged: Bool)? {
        guard sourceID != targetID,
              let initialSource = items.first(where: { $0.id == sourceID }),
              let targetItem = items.first(where: { $0.id == targetID }) else {
            return nil
        }

        try checkStorage()
        let effectiveSource: EdgeScreenshotItem
        let pinStateChanged: Bool
        if initialSource.isPinned != targetItem.isPinned {
            if targetItem.isPinned {
                effectiveSource = try pinScreenshot(initialSource)
            } else {
                guard let unpinned = try unpinScreenshot(initialSource) else { return nil }
                effectiveSource = unpinned
            }
            pinStateChanged = true
        } else {
            effectiveSource = initialSource
            pinStateChanged = false
        }

        let targetPinned = targetItem.isPinned
        var zoneIDs = items.filter { $0.isPinned == targetPinned }.map(\.id)
        let otherZoneIDs = items.filter { $0.isPinned != targetPinned }.map(\.id)

        guard let oldSourceIdx = zoneIDs.firstIndex(of: effectiveSource.id),
              let oldTargetIdx = zoneIDs.firstIndex(of: targetID),
              oldSourceIdx != oldTargetIdx else {
            return (effectiveSource, pinStateChanged)
        }

        zoneIDs.remove(at: oldSourceIdx)
        let insertionIdx = min(max(0, oldTargetIdx), zoneIDs.count)
        zoneIDs.insert(effectiveSource.id, at: insertionIdx)

        customOrderIDs = targetPinned ? (zoneIDs + otherZoneIDs) : (otherZoneIDs + zoneIDs)
        saveShelfMetadata()

        items = Self.sortByPinnedAndCustomOrder(
            items,
            customOrderIDs: customOrderIDs,
            id: \.id,
            isPinned: \.isPinned,
            modifiedAt: \.modifiedAt,
            tieBreaker: \.filename
        )
        let updatedItem = items.first(where: { $0.id == effectiveSource.id }) ?? effectiveSource
        return (updatedItem, pinStateChanged)
    }

    /// Moves an item by `delta` (`-1` up/prev, `+1` down/next) within its current zone (`pinned` or `unpinned`).
    @discardableResult
    public func moveItemByOffset(id: String, delta: Int) -> Bool {
        guard delta != 0,
              let target = items.first(where: { $0.id == id }) else {
            return false
        }
        let zoneItems = items.filter { $0.isPinned == target.isPinned }
        guard let currentIndex = zoneItems.firstIndex(where: { $0.id == id }) else {
            return false
        }
        let destinationIndex = currentIndex + delta
        guard zoneItems.indices.contains(destinationIndex) else {
            return false
        }
        let neighborID = zoneItems[destinationIndex].id
        return (try? moveItem(sourceID: id, toTargetID: neighborID)) != nil
    }

    public func deleteScreenshot(_ item: EdgeScreenshotItem) throws {
        try requireManagedItem(item)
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
            case .imported:
                let managedRoot = paths.screenshotsImportedDirectory.standardizedFileURL.path
                if item.url.standardizedFileURL.path.hasPrefix(managedRoot + "/") {
                    try manager.removeItem(at: item.url)
                } else {
                    do {
                        try manager.trashItem(at: item.url, resultingItemURL: nil)
                    } catch {
                        try manager.removeItem(at: item.url)
                    }
                }
            case .tendedero, .systemNonTCC, .authorizedFolder:
                do {
                    try manager.trashItem(at: item.url, resultingItemURL: nil)
                } catch {
                    try manager.removeItem(at: item.url)
                }
            }
            if let batchID = item.batchID, !batchID.isEmpty {
                let batchDir = item.url.deletingLastPathComponent()
                let remaining = (try? manager.contentsOfDirectory(atPath: batchDir.path))?
                    .filter { !$0.hasPrefix(".") } ?? []
                if remaining.isEmpty {
                    try? manager.removeItem(at: batchDir)
                }
            }
        } catch {
            try checkStorage()
            throw EdgeScreenshotError.io("移除截图失败：\(error.localizedDescription)")
        }
        pinnedOriginByPinnedPath.removeValue(forKey: item.id)
        removeCustomOrderID(item.id)
        saveShelfMetadata()
        lastErrorMessage = nil
        lastStatusMessage = "已移除：\(item.filename)"
        refreshNow()
    }

    public func deleteStack(batchID: String) throws {
        let stackItems = items.filter { $0.batchID == batchID }
        guard !stackItems.isEmpty else { return }
        for item in stackItems { try requireManagedItem(item) }
        for entry in stackItems {
            let cacheKey = Self.thumbnailCacheKey(for: entry.url, maxPixelSize: Self.defaultThumbnailMaxPixelSize)
            thumbnailCache.removeObject(forKey: cacheKey)
        }
        let batchDir = stackItems[0].url.deletingLastPathComponent()
        let manager = FileManager.default
        let managedRoot = paths.screenshotsImportedDirectory.standardizedFileURL.path
        if batchDir.standardizedFileURL.path.hasPrefix(managedRoot + "/") {
            try manager.removeItem(at: batchDir)
        } else {
            for entry in stackItems {
                if (try? manager.trashItem(at: entry.url, resultingItemURL: nil)) == nil {
                    try? manager.removeItem(at: entry.url)
                }
            }
            let remaining = (try? manager.contentsOfDirectory(atPath: batchDir.path))?
                .filter { !$0.hasPrefix(".") } ?? []
            if remaining.isEmpty {
                try? manager.removeItem(at: batchDir)
            }
        }
        lastErrorMessage = nil
        lastStatusMessage = "已移除图集（\(stackItems.count) 张）"
        refreshNow()
    }

    public func ungroupStack(batchID: String) throws {
        let stackItems = items.filter { $0.batchID == batchID }
        guard !stackItems.isEmpty else { return }
        for item in stackItems { try requireManagedItem(item) }
        let manager = FileManager.default
        let importRoot = effectiveImportedDirectory
        try checkStorage(directory: importRoot)
        let batchDir = stackItems[0].url.deletingLastPathComponent()

        for entry in stackItems {
            let dest = uniqueDestinationURL(forFilename: entry.filename, in: importRoot)
            try manager.moveItem(at: entry.url, to: dest)
            selfStagedPaths.insert(dest.path)
        }
        let remaining = (try? manager.contentsOfDirectory(atPath: batchDir.path))?
            .filter { !$0.hasPrefix(".") } ?? []
        if remaining.isEmpty {
            try? manager.removeItem(at: batchDir)
        }
        lastErrorMessage = nil
        lastStatusMessage = "已解散图集为独立图片（\(stackItems.count) 张）"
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

    /// Copies one or more screenshot/image items onto `pasteboard`.
    /// Single item includes both `.fileURL` and `.png`; multi-item writes all `.fileURL` objects.
    @discardableResult
    nonisolated public static func copyImagesToPasteboard(
        _ items: [EdgeScreenshotItem],
        pasteboard: NSPasteboard = .general
    ) -> Bool {
        let existing = items.filter { FileManager.default.fileExists(atPath: $0.url.standardizedFileURL.path) }
        guard let first = existing.first else { return false }
        if existing.count == 1 {
            return copyScreenshotToPasteboard(first, pasteboard: pasteboard)
        }
        let nsURLs = existing.map { $0.url.standardizedFileURL as NSURL }
        pasteboard.clearContents()
        return pasteboard.writeObjects(nsURLs)
    }

    /// Copies one or more item file paths onto `pasteboard` joined by `separator` (`; ` by default).
    /// Writes strictly `.string` so target inputs receive text paths rather than file attachments.
    @discardableResult
    nonisolated public static func copyPathsToPasteboard(
        _ items: [EdgeScreenshotItem],
        separator: String = "; ",
        pasteboard: NSPasteboard = .general
    ) -> Bool {
        let paths = items
            .map { $0.url.standardizedFileURL.path }
            .filter { FileManager.default.fileExists(atPath: $0) }
        guard !paths.isEmpty else { return false }
        pasteboard.clearContents()
        return pasteboard.setString(paths.joined(separator: separator), forType: .string)
    }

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

    nonisolated private static func displayTitleForBatchFolder(_ folderName: String, count: Int) -> String {
        if folderName.hasPrefix("Batch-") {
            return "导入图集 · \(count) 张"
        }
        return folderName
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
            guard !name.hasPrefix(".") else { continue }
            let values = try? child.resourceValues(forKeys: [.isDirectoryKey])
            if values?.isDirectory == true, source == .imported {
                guard let nested = try? manager.contentsOfDirectory(
                    at: child,
                    includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey],
                    options: [.skipsHiddenFiles]
                ) else {
                    continue
                }
                var batchItems: [EdgeScreenshotItem] = []
                for subChild in nested {
                    let subName = subChild.lastPathComponent
                    guard !subName.hasPrefix("."),
                          supportedExtensions.contains(subChild.pathExtension.lowercased()),
                          let item = buildItem(at: subChild, source: .imported, batchID: name, batchTitle: nil) else {
                        continue
                    }
                    batchItems.append(item)
                }
                let count = batchItems.count
                let resolvedTitle = displayTitleForBatchFolder(name, count: count)
                for entry in batchItems {
                    results.append(EdgeScreenshotItem(
                        url: entry.url,
                        source: .imported,
                        fileSizeBytes: entry.fileSizeBytes,
                        modifiedAt: entry.modifiedAt,
                        pixelWidth: entry.pixelWidth,
                        pixelHeight: entry.pixelHeight,
                        batchID: count >= 2 ? name : nil,
                        batchTitle: count >= 2 ? resolvedTitle : nil
                    ))
                }
                continue
            }

            guard supportedExtensions.contains(child.pathExtension.lowercased()) else {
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
        source: EdgeScreenshotSource,
        batchID: String? = nil,
        batchTitle: String? = nil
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
            pixelHeight: dimensions.height,
            batchID: batchID,
            batchTitle: batchTitle
        )
    }

    nonisolated private static func thumbnailCacheKey(for url: URL, maxPixelSize: Int) -> NSString {
        "\(url.standardizedFileURL.path)#\(maxPixelSize)" as NSString
    }

    private func checkStorage(directory: URL? = nil, requiredBytes: Int64 = 0) throws {
        do {
            if let directory {
                if !paths.hasMediaLocation, let customImportedFolderURL,
                   directory == customImportedFolderURL || directory.path.hasPrefix(customImportedFolderURL.path + "/") {
                    // Legacy custom folders must still exist. Do not recreate a missing mount.
                    guard FileManager.default.isWritableFile(atPath: directory.path) else {
                        throw EdgeScreenshotError.io("自定义图片目录不可用，请重新连接或选择目录。")
                    }
                } else {
                    try paths.ensureMediaDirectory(directory, requiredBytes: requiredBytes)
                }
            } else if paths.hasMediaLocation {
                try paths.validateMediaStorage(requiredBytes: requiredBytes)
            }
            if let storageError, lastErrorMessage == storageError { lastErrorMessage = nil }
            storageError = nil
        } catch {
            storageError = error.localizedDescription
            lastErrorMessage = storageError
            throw error
        }
    }

    private func storageAvailableForScan() -> Bool {
        do {
            try checkStorage()
            return true
        } catch {
            hasCompletedInitialScan = false
            return false
        }
    }

    private func requireManagedItem(_ item: EdgeScreenshotItem) throws {
        guard paths.hasMediaLocation else { return }
        try checkStorage()
        let file = item.url.standardizedFileURL.resolvingSymlinksInPath()
        let root = paths.screenshotsDirectory.standardizedFileURL
        guard item.source != .authorizedFolder, item.source != .tendedero,
              file.path.hasPrefix(root.path + "/") else {
            throw EdgeScreenshotError.io("此目录仅授权读取，请在访达中管理原文件。")
        }
        try checkStorage(directory: item.url.deletingLastPathComponent())
    }

    private func writeStagedImageData(
        _ data: Data,
        preferredExtension: String
    ) throws -> EdgeScreenshotItem? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let baseName = "clipboard-\(formatter.string(from: Date())).\(preferredExtension)"
        try checkStorage(directory: paths.screenshotsStagingDirectory, requiredBytes: Int64(data.count))
        let targetURL = uniqueDestinationURL(forFilename: baseName, in: paths.screenshotsStagingDirectory)
        do {
            try data.write(to: targetURL, options: .atomic)
        } catch {
            try checkStorage()
            throw EdgeScreenshotError.io("保存剪贴板图片失败：\(error.localizedDescription)")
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

    nonisolated private static func dedupFingerprint(for item: EdgeScreenshotItem) -> String {
        "\(item.filename)|\(item.fileSizeBytes)|\(item.pixelWidth)x\(item.pixelHeight)"
    }

    private func resolveExistingOriginURL(forPinned item: EdgeScreenshotItem) -> URL? {
        let manager = FileManager.default
        if let recordedOrigin = pinnedOriginByPinnedPath[item.id],
           recordedOrigin != item.id,
           manager.contentsEqual(atPath: recordedOrigin, andPath: item.url.path) {
            return URL(fileURLWithPath: recordedOrigin)
        }
        let targetFingerprint = Self.dedupFingerprint(for: item)
        for (source, directory) in activeSourceDirectories() where source != .pinned {
            let candidates = Self.scanDirectory(directory, source: source)
            if let match = candidates.first(where: {
                Self.dedupFingerprint(for: $0) == targetFingerprint
                    && manager.contentsEqual(atPath: $0.url.path, andPath: item.url.path)
            }) {
                return match.url
            }
        }
        return nil
    }

    private func replaceCustomOrderID(from oldID: String, to newID: String, insertAtTopIfMissing: Bool) {
        var next = customOrderIDs
        if let idx = next.firstIndex(of: oldID) {
            next[idx] = newID
        } else if insertAtTopIfMissing, !next.contains(newID) {
            next.insert(newID, at: 0)
        }
        var seen: Set<String> = []
        customOrderIDs = next.filter { seen.insert($0).inserted }
    }

    private func removeCustomOrderID(_ id: String) {
        customOrderIDs.removeAll { $0 == id }
    }

    private func loadShelfMetadata() {
        let url = metadataFileURL
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(EdgeScreenshotShelfMetadata.self, from: data) else {
            return
        }
        pinnedOriginByPinnedPath = decoded.pinnedOriginByPinnedPath
        customOrderIDs = decoded.customOrderIDs
    }

    private func saveShelfMetadata() {
        let payload = EdgeScreenshotShelfMetadata(
            pinnedOriginByPinnedPath: pinnedOriginByPinnedPath,
            customOrderIDs: customOrderIDs
        )
        let url = metadataFileURL
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let encoded = try? JSONEncoder().encode(payload) {
            try? encoded.write(to: url, options: .atomic)
        }
    }

    private func restoreAuthorizedFolderFromPreferences() {
        if let bookmark = preferences.screenshotAuthorizedFolderBookmark {
            var isStale = false
            if let resolved = try? URL(
                resolvingBookmarkData: bookmark,
                options: [.withSecurityScope, .withoutMounting, .withoutUI],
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
            authorizedFolderURL = url
        }
    }

    private func stopSecurityScopedAccess() {
        activeSecurityScopedURL?.stopAccessingSecurityScopedResource()
        activeSecurityScopedURL = nil
    }

    private func restoreCustomImportedFolderFromPreferences() {
        if let bookmark = preferences.customImportedImagesFolderBookmark {
            var isStale = false
            if let resolved = try? URL(
                resolvingBookmarkData: bookmark,
                options: [.withSecurityScope, .withoutMounting, .withoutUI],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) {
                if resolved.startAccessingSecurityScopedResource() {
                    activeImportedSecurityScopedURL = resolved
                }
                customImportedFolderURL = resolved.standardizedFileURL
                return
            }
        }
        if let path = preferences.customImportedImagesFolderPath, !path.isEmpty {
            let url = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
            customImportedFolderURL = url
        }
    }

    private func stopImportedSecurityScopedAccess() {
        activeImportedSecurityScopedURL?.stopAccessingSecurityScopedResource()
        activeImportedSecurityScopedURL = nil
    }
}
