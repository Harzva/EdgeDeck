import AppKit
import ApplicationServices
import Combine
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - 1. Drop Target Descriptor & Payload Models

public struct EdgeAppDropTargetDescriptor: Equatable, Identifiable, Sendable {
    public let id: String
    public let appName: String
    public let appPath: String
    public let bundleIdentifier: String?
    public let pinnedItemID: UUID?

    public init(
        id: String,
        appName: String,
        appPath: String,
        bundleIdentifier: String? = nil,
        pinnedItemID: UUID? = nil
    ) {
        self.id = id
        self.appName = appName
        self.appPath = URL(fileURLWithPath: appPath).standardizedFileURL.path
        self.bundleIdentifier = bundleIdentifier
        self.pinnedItemID = pinnedItemID
    }

    public init?(pinnedItem: EdgePinnedItem) {
        guard pinnedItem.kind == .application else { return nil }
        let stdPath = URL(fileURLWithPath: pinnedItem.target).standardizedFileURL.path
        let bid = Bundle(url: URL(fileURLWithPath: stdPath))?.bundleIdentifier
        self.init(
            id: pinnedItem.id.uuidString,
            appName: pinnedItem.title,
            appPath: stdPath,
            bundleIdentifier: bid,
            pinnedItemID: pinnedItem.id
        )
    }
}

public struct EdgeAppDropRegisteredFrame: Equatable, Sendable {
    public let descriptor: EdgeAppDropTargetDescriptor
    public let frame: CGRect
    public let clipsToScrollViewport: Bool

    public init(
        descriptor: EdgeAppDropTargetDescriptor,
        frame: CGRect,
        clipsToScrollViewport: Bool = true
    ) {
        self.descriptor = descriptor
        self.frame = frame
        self.clipsToScrollViewport = clipsToScrollViewport
    }
}

public struct EdgeAppDropPayload: Equatable, Sendable {
    public let fileURLs: [URL]
    public let normalizedPNGData: Data?
    public let normalizedTIFFData: Data?
    public let isAnimatedGIF: Bool
    public let webURLs: [URL]
    public let strings: [String]
    public let directoryFlags: [Bool]

    public init(
        fileURLs: [URL] = [],
        normalizedPNGData: Data? = nil,
        normalizedTIFFData: Data? = nil,
        isAnimatedGIF: Bool = false,
        webURLs: [URL] = [],
        strings: [String] = [],
        directoryFlags: [Bool]? = nil
    ) {
        let stdFiles = fileURLs.map { $0.standardizedFileURL }
        self.fileURLs = stdFiles
        self.normalizedPNGData = normalizedPNGData
        self.normalizedTIFFData = normalizedTIFFData
        self.isAnimatedGIF = isAnimatedGIF
        self.webURLs = webURLs
        self.strings = strings
        if let directoryFlags, directoryFlags.count == stdFiles.count {
            self.directoryFlags = directoryFlags
        } else {
            self.directoryFlags = stdFiles.map { url in
                var isDir: ObjCBool = false
                return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
            }
        }
    }

    public var isEmpty: Bool {
        fileURLs.isEmpty
            && normalizedPNGData == nil
            && normalizedTIFFData == nil
            && webURLs.isEmpty
            && strings.isEmpty
    }

    public var isRawImageWithoutSourceURLs: Bool {
        (normalizedPNGData != nil || normalizedTIFFData != nil)
            && webURLs.isEmpty
            && strings.isEmpty
            && fileURLs.allSatisfy { EdgeAppDropStaging.isManagedDropRelayFile($0) }
    }

    public var hasDirectory: Bool {
        directoryFlags.contains(true)
    }

    public var imageFileCount: Int {
        var count = 0
        for (idx, url) in fileURLs.enumerated() {
            if directoryFlags.indices.contains(idx), directoryFlags[idx] { continue }
            if EdgeAppDropStaging.isImageExtension(url.pathExtension) {
                count += 1
            }
        }
        if count == 0 && (normalizedPNGData != nil || normalizedTIFFData != nil) {
            return 1
        }
        return count
    }

    public var hasImages: Bool {
        imageFileCount > 0 || normalizedPNGData != nil || normalizedTIFFData != nil
    }

    public var hasNonImageFiles: Bool {
        for (idx, url) in fileURLs.enumerated() {
            if directoryFlags.indices.contains(idx), directoryFlags[idx] {
                return true
            }
            if !EdgeAppDropStaging.isImageExtension(url.pathExtension) {
                return true
            }
        }
        return false
    }

    /// True ONLY when transferring a single static image (no multi-file, no animated GIF, no folders/docs).
    public var isSingleStaticImage: Bool {
        guard !isAnimatedGIF,
              !hasDirectory,
              !hasNonImageFiles,
              normalizedPNGData != nil || normalizedTIFFData != nil else {
            return false
        }
        return fileURLs.count <= 1
    }

    public var summaryLabel: String {
        if hasDirectory {
            if fileURLs.count == 1, let first = fileURLs.first {
                return "文件夹「\(first.lastPathComponent)」"
            }
            return "\(fileURLs.count) 个项目"
        }
        if isSingleStaticImage || (hasImages && !hasNonImageFiles) {
            let count = max(1, imageFileCount)
            return count == 1 ? "图片" : "\(count) 张图片"
        }
        if !fileURLs.isEmpty {
            if fileURLs.count == 1, let first = fileURLs.first {
                return "「\(first.lastPathComponent)」"
            }
            return "\(fileURLs.count) 个文件"
        }
        if !webURLs.isEmpty {
            return webURLs.count == 1 ? "链接" : "\(webURLs.count) 条链接"
        }
        return "文本"
    }
}

// MARK: - 2. Volatile Temp Staging, 24h Lazy Cleanup & Image Normalization

public enum EdgeAppDropStaging {
    public static let defaultExpirationSeconds: TimeInterval = 24 * 60 * 60

    public static let supportedImageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "webp", "heic", "heif", "tiff", "tif", "gif", "bmp",
    ]

    public static let volatilePathMarkers: [String] = [
        "com.tencent.xinwechat",
        "xwechat_files",
        "/var/folders/",
        "/private/var/folders/",
        "/tmp/",
        "/private/tmp/",
        "temporaryitems",
        "nsird_",
    ]

    public static func isImageExtension(_ ext: String) -> Bool {
        supportedImageExtensions.contains(ext.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    public static func isVolatilePath(_ rawPath: String) -> Bool {
        let lowered = rawPath.lowercased()
        return volatilePathMarkers.contains { lowered.contains($0) }
    }

    public static func isManagedDropRelayFile(_ url: URL, relayDirectory: URL = EdgeAppPaths.shared.dropRelayDirectory) -> Bool {
        let stdRelay = relayDirectory.standardizedFileURL.resolvingSymlinksInPath().path
        let stdFile = url.standardizedFileURL.resolvingSymlinksInPath().path
        return stdFile.hasPrefix(stdRelay + "/")
    }

    fileprivate static func prepareRelayDirectory(_ directory: URL, requiredBytes: Int64 = 0) throws {
        let paths = EdgeAppPaths.shared
        if directory.standardizedFileURL == paths.dropRelayDirectory.standardizedFileURL {
            try paths.ensureMediaDirectory(directory, requiredBytes: requiredBytes)
        } else if !FileManager.default.fileExists(atPath: directory.path) {
            // Callers can inject an isolated relay. Never manufacture its mount or parents.
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        }
    }

    /// Lazily removes files/folders inside `relayDirectory` older than `maxAgeSeconds` (default 24h).
    /// Zero background timers — invoked only on demand during drop staging.
    @discardableResult
    public static func pruneExpiredStagedFiles(
        in relayDirectory: URL = EdgeAppPaths.shared.dropRelayDirectory,
        maxAgeSeconds: TimeInterval = defaultExpirationSeconds,
        now: Date = Date()
    ) -> Int {
        let fm = FileManager.default
        let paths = EdgeAppPaths.shared
        if relayDirectory.standardizedFileURL == paths.dropRelayDirectory.standardizedFileURL,
           paths.hasMediaLocation, (try? paths.validateMediaStorage()) == nil {
            return 0
        }
        guard fm.fileExists(atPath: relayDirectory.path),
              let children = try? fm.contentsOfDirectory(
                  at: relayDirectory,
                  includingPropertiesForKeys: [.contentModificationDateKey, .creationDateKey],
                  options: []
              ) else {
            return 0
        }
        var removedCount = 0
        for child in children {
            let vals = try? child.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey])
            let stamp = vals?.contentModificationDate ?? vals?.creationDate ?? .distantPast
            if now.timeIntervalSince(stamp) >= maxAgeSeconds {
                if (try? fm.removeItem(at: child)) != nil {
                    removedCount += 1
                }
            }
        }
        return removedCount
    }

    /// Copies volatile source files (e.g. WeChat sandbox temp files or `/var/folders/...`) into `DropRelay/`
    /// so destination apps can reliably read them after the drag session ends.
    public static func stageIfVolatile(
        _ sourceURL: URL,
        relayDirectory: URL = EdgeAppPaths.shared.dropRelayDirectory,
        now: Date = Date()
    ) -> URL {
        let standardized = sourceURL.standardizedFileURL
        guard isVolatilePath(standardized.path),
              !isManagedDropRelayFile(standardized, relayDirectory: relayDirectory) else {
            return standardized
        }
        let fm = FileManager.default
        guard fm.fileExists(atPath: standardized.path) else {
            return standardized
        }
        do {
            let byteCount = try standardized.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            try prepareRelayDirectory(relayDirectory, requiredBytes: Int64(byteCount))
            _ = pruneExpiredStagedFiles(in: relayDirectory, now: now)
            let dest = uniqueStagedURL(originalFilename: standardized.lastPathComponent, in: relayDirectory, now: now)
            try fm.copyItem(at: standardized, to: dest)
            return dest.standardizedFileURL
        } catch {
            return standardized
        }
    }

    /// Writes raw image bytes (when dragged from a source providing only pasteboard bitmap data and no file URL)
    /// into `DropRelay/` so `.nativeOpenFiles` fallback always has a valid on-disk PNG file.
    public static func stageNormalizedPNG(
        _ pngData: Data,
        relayDirectory: URL = EdgeAppPaths.shared.dropRelayDirectory,
        now: Date = Date()
    ) -> URL? {
        stageImageBytes(pngData, filename: "drop-image.png", relayDirectory: relayDirectory, now: now)
    }

    fileprivate static func stageImageBytes(_ data: Data, filename: String, relayDirectory: URL, now: Date = Date()) -> URL? {
        guard !data.isEmpty else { return nil }
        do {
            try prepareRelayDirectory(relayDirectory, requiredBytes: Int64(data.count))
            _ = pruneExpiredStagedFiles(in: relayDirectory, now: now)
            let dest = uniqueStagedURL(originalFilename: filename, in: relayDirectory, now: now)
            try data.write(to: dest, options: .atomic)
            return dest.standardizedFileURL
        } catch {
            return nil
        }
    }

    /// Normalizes arbitrary image data (PNG/JPEG/HEIC/WebP/TIFF) into canonical `(png, tiff)` representations.
    public static func normalizeImageData(_ rawData: Data) -> (png: Data, tiff: Data, isAnimatedGIF: Bool)? {
        guard !rawData.isEmpty else { return nil }
        let opts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(rawData as CFData, opts as CFDictionary) else {
            return nil
        }
        let frameCount = CGImageSourceGetCount(source)
        guard frameCount > 0 else { return nil }
        let containerType = (CGImageSourceGetType(source) as String?)?.lowercased() ?? ""
        let isAnimated = frameCount > 1 && containerType.contains("gif")
        if isAnimated {
            return (rawData, rawData, true)
        }
        guard let cgImage = CGImageSourceCreateImageAtIndex(source, 0, opts as CFDictionary) else {
            return nil
        }
        let rep = NSBitmapImageRep(cgImage: cgImage)
        guard let png = rep.representation(using: .png, properties: [:]),
              let tiff = rep.tiffRepresentation else {
            return nil
        }
        return (png, tiff, false)
    }

    public static func normalizeImageFile(at fileURL: URL) -> (png: Data, tiff: Data, isAnimatedGIF: Bool)? {
        guard isImageExtension(fileURL.pathExtension),
              let data = try? Data(contentsOf: fileURL) else {
            return nil
        }
        if fileURL.pathExtension.lowercased() == "gif" {
            let opts: [CFString: Any] = [kCGImageSourceShouldCache: false]
            if let src = CGImageSourceCreateWithData(data as CFData, opts as CFDictionary),
               CGImageSourceGetCount(src) > 1 {
                return (data, data, true)
            }
        }
        return normalizeImageData(data)
    }

    private static func uniqueStagedURL(originalFilename: String, in directory: URL, now: Date) -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: now)
        let suffix = UUID().uuidString.prefix(6).lowercased()
        let cleanLeaf = originalFilename
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let leaf = cleanLeaf.isEmpty ? "item" : cleanLeaf
        return directory.appendingPathComponent("\(stamp)-\(suffix)-\(leaf)", isDirectory: false)
    }
}

// MARK: - 3. Deterministic Strategy Resolver (Pure & Unit-Testable)

public enum EdgeAppDropAppCategory: String, Equatable, Sendable {
    case chatOrAIAgent
    case codeEditorIDE
    case generalApp
}

public enum EdgeAppDropDeliveryStrategy: String, Equatable, Sendable {
    case activateAndPaste
    case activateAndCopyOnly
    case nativeOpenFiles
}

public enum EdgeAppDropStrategyResolver {
    private static let chatBundleIDMarkers: [String] = [
        "com.anthropic.claudefordesktop",
        "com.openai.chat",
        "com.openai.codex",
        "com.google.antigravity",
        "com.tencent.xinwechat",
        "com.tinyspeck.slackmacgap",
        "com.hnc.discord",
        "com.electron.lark",
        "com.bytedance.feishu",
        "ru.keepcoder.telegram",
    ]

    private static let chatNameKeywords: [String] = [
        "claude", "chatgpt", "codex", "gemini", "antigravity", "bot studio", "botstudio",
        "openbot", "deepseek", "doubao", "豆包", "perplexity", "poe", "kimi", "yuanbao",
        "元宝", "qwen", "通义", "cherry studio", "chatbox", "workbuddy", "wechat", "微信",
        "feishu", "飞书", "lark", "slack", "discord", "telegram",
    ]

    private static let ideBundleIDMarkers: [String] = [
        "com.cursor.ide",
        "com.todesktop.230313mzl4w4u92", // Cursor legacy bundle ID
        "com.exafunction.windsurf",
        "com.microsoft.vscode",
        "dev.zed.zed",
        "com.apple.dt.xcode",
    ]

    private static let ideNameKeywords: [String] = [
        "cursor", "windsurf", "visual studio code", "vscode", "zed", "xcode",
        "trae", "kiro", "qoder", "codebuddy", "opencode",
    ]

    public static func classifyApp(
        appName: String,
        bundleIdentifier: String? = nil,
        appPath: String? = nil
    ) -> EdgeAppDropAppCategory {
        let lowerBID = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let pathStem = appPath.map {
            URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent.lowercased()
        } ?? ""
        let lowerName = appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let combinedName = "\(lowerName) \(pathStem)"

        // Check IDE first so "Cursor" / "Windsurf" / "OpenCode" route to IDE semantics.
        if !lowerBID.isEmpty && ideBundleIDMarkers.contains(where: { lowerBID.contains($0) }) {
            return .codeEditorIDE
        }
        if ideNameKeywords.contains(where: { matchesWordOrSubstring($0, in: combinedName) }) {
            return .codeEditorIDE
        }

        if !lowerBID.isEmpty && chatBundleIDMarkers.contains(where: { lowerBID.contains($0) }) {
            return .chatOrAIAgent
        }
        if chatNameKeywords.contains(where: { combinedName.contains($0) }) {
            return .chatOrAIAgent
        }

        return .generalApp
    }

    public static func resolve(
        target: EdgeAppDropTargetDescriptor,
        payload: EdgeAppDropPayload,
        isAccessibilityTrusted: Bool
    ) -> EdgeAppDropDeliveryStrategy {
        let category = classifyApp(
            appName: target.appName,
            bundleIdentifier: target.bundleIdentifier,
            appPath: target.appPath
        )

        switch category {
        case .chatOrAIAgent:
            if payload.hasDirectory {
                return .nativeOpenFiles
            }
            if payload.hasNonImageFiles {
                return isAccessibilityTrusted ? .activateAndPaste : .nativeOpenFiles
            }
            return isAccessibilityTrusted ? .activateAndPaste : .activateAndCopyOnly

        case .codeEditorIDE:
            if payload.hasDirectory || payload.hasNonImageFiles {
                return .nativeOpenFiles
            }
            if payload.hasImages {
                return isAccessibilityTrusted ? .activateAndPaste : .nativeOpenFiles
            }
            return isAccessibilityTrusted ? .activateAndPaste : .activateAndCopyOnly

        case .generalApp:
            if !payload.fileURLs.isEmpty || payload.hasImages {
                return .nativeOpenFiles
            }
            return isAccessibilityTrusted ? .activateAndPaste : .activateAndCopyOnly
        }
    }

    private static func matchesWordOrSubstring(_ keyword: String, in haystack: String) -> Bool {
        if keyword == "zed" || keyword == "trae" || keyword == "kiro" {
            let tokens = haystack.split { !$0.isLetter && !$0.isNumber }.map(String.init)
            return tokens.contains(keyword)
        }
        return haystack.contains(keyword)
    }
}

// MARK: - 4. Synchronous Dragging Pasteboard & NSFilePromiseReceiver Extractor

public enum EdgeAppDropPayloadExtractor {
    private static let promiseQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "io.edgedeck.drop-relay.file-promises"
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = 4
        return queue
    }()

    /// Returns true if the pasteboard carries a delayed `NSFilePromiseReceiver` or raw bitmap image bytes.
    @MainActor
    public static func hasRawImageOrFilePromise(in pasteboard: NSPasteboard) -> Bool {
        let promisedTypes = NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }
        if pasteboard.availableType(from: promisedTypes) != nil {
            return true
        }
        let imageTypes: [NSPasteboard.PasteboardType] = [
            .png,
            .tiff,
            EdgePasteboardDropExtractor.publicJPEGType,
            EdgePasteboardDropExtractor.publicHEICType,
            EdgePasteboardDropExtractor.webpType,
            EdgePasteboardDropExtractor.gifType,
            EdgePasteboardDropExtractor.publicImageType,
        ]
        for imgType in imageTypes {
            if let data = pasteboard.data(forType: imgType), !data.isEmpty {
                return true
            }
        }
        return false
    }

    /// MUST be invoked synchronously inside `performDragOperation(_:)` before returning so
    /// `NSFilePromiseReceiver.receivePromisedFiles(...)` registers during the active AppKit drag session.
    @MainActor
    public static func extractFromDraggingPasteboard(
        _ pasteboard: NSPasteboard,
        relayDirectory: URL = EdgeAppPaths.shared.dropRelayDirectory,
        completion: @escaping @MainActor (EdgeAppDropPayload) -> Void
    ) -> Bool {
        // 1. Check for delayed file promises (WeChat / Photos / Mail) FIRST and invoke synchronously!
        if let receivers = pasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self], options: nil) as? [NSFilePromiseReceiver],
           !receivers.isEmpty {
            let batchDir = relayDirectory
                .appendingPathComponent("Promise-\(UUID().uuidString.prefix(8).lowercased())", isDirectory: true)
            do {
                try EdgeAppDropStaging.prepareRelayDirectory(relayDirectory)
                _ = EdgeAppDropStaging.pruneExpiredStagedFiles(in: relayDirectory)
                try FileManager.default.createDirectory(at: batchDir, withIntermediateDirectories: false)
            } catch {
                return false
            }

            let collector = PromisedFilesCollector { urls in
                let payload = buildPayloadFromFileURLs(
                    urls,
                    webURLs: [],
                    strings: [],
                    rawImageFallback: nil,
                    relayDirectory: relayDirectory
                )
                Task { @MainActor in
                    completion(payload)
                }
            }

            var expectedCount = 0
            for receiver in receivers {
                receiver.receivePromisedFiles(
                    atDestination: batchDir,
                    options: [:],
                    operationQueue: promiseQueue
                ) { fileURL, error in
                    collector.record(url: error == nil ? fileURL : nil)
                }
                // Legacy providers can promise several files from one receiver.
                expectedCount += max(1, receiver.fileNames.count, receiver.fileTypes.count)
            }
            collector.expect(expectedCount)
            return true
        }

        // 2. Immediate pasteboard extraction (local file URLs, raw image bytes, web URLs, strings)
        let payload = extractImmediatePayload(from: pasteboard, relayDirectory: relayDirectory)
        guard !payload.isEmpty else { return false }
        completion(payload)
        return true
    }

    @MainActor
    public static func extractImmediatePayload(
        from pasteboard: NSPasteboard,
        relayDirectory: URL = EdgeAppPaths.shared.dropRelayDirectory
    ) -> EdgeAppDropPayload {
        let extractedTextAndURLs = EdgePasteboardDropExtractor.extract(from: pasteboard)
        var rawFileURLs: [URL] = []
        var seenFilePaths: Set<String> = []
        var webURLs: [URL] = []
        var seenWeb: Set<String> = []

        func addFile(_ url: URL) {
            let resolved = ((url as NSURL).filePathURL ?? url).standardizedFileURL
            guard FileManager.default.fileExists(atPath: resolved.path) else { return }
            if seenFilePaths.insert(resolved.path).inserted {
                rawFileURLs.append(resolved)
            }
        }

        for url in extractedTextAndURLs.urls {
            if url.isFileURL {
                addFile(url)
            } else if seenWeb.insert(url.absoluteString).inserted {
                webURLs.append(url)
            }
        }

        if let legacyPaths = pasteboard.propertyList(forType: EdgePasteboardDropExtractor.legacyFilenamesType) as? [String] {
            for path in legacyPaths where !path.isEmpty {
                addFile(URL(fileURLWithPath: path))
            }
        }

        // Probe raw pasteboard image bytes when no image file URL was provided (or alongside single image).
        let rawImageData: Data? = {
            let imageTypes: [NSPasteboard.PasteboardType] = [
                .png,
                .tiff,
                EdgePasteboardDropExtractor.publicJPEGType,
                EdgePasteboardDropExtractor.publicHEICType,
                EdgePasteboardDropExtractor.webpType,
                EdgePasteboardDropExtractor.gifType,
                EdgePasteboardDropExtractor.publicImageType,
            ]
            for imgType in imageTypes {
                if let data = pasteboard.data(forType: imgType), !data.isEmpty {
                    return data
                }
            }
            return nil
        }()

        // Filter out filename-mirror strings when files were dropped.
        let filePathsSet = Set(rawFileURLs.map(\.path))
        let fileNamesSet = Set(rawFileURLs.map(\.lastPathComponent))
        let filteredStrings = extractedTextAndURLs.strings.filter { s in
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return !filePathsSet.contains(trimmed) && !fileNamesSet.contains(trimmed)
        }

        return buildPayloadFromFileURLs(
            rawFileURLs,
            webURLs: webURLs,
            strings: filteredStrings,
            rawImageFallback: rawImageData,
            relayDirectory: relayDirectory
        )
    }

    private static func buildPayloadFromFileURLs(
        _ inputFileURLs: [URL],
        webURLs: [URL],
        strings: [String],
        rawImageFallback: Data?,
        relayDirectory: URL
    ) -> EdgeAppDropPayload {
        var stagedFiles = inputFileURLs.map {
            EdgeAppDropStaging.stageIfVolatile($0, relayDirectory: relayDirectory)
        }

        var pngData: Data?
        var tiffData: Data?
        var animatedGIF = false

        if stagedFiles.count == 1,
           let onlyFile = stagedFiles.first {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: onlyFile.path, isDirectory: &isDir),
               !isDir.boolValue,
               let normalized = EdgeAppDropStaging.normalizeImageFile(at: onlyFile) {
                if normalized.isAnimatedGIF {
                    animatedGIF = true
                } else {
                    pngData = normalized.png
                    tiffData = normalized.tiff
                }
            }
        } else if stagedFiles.isEmpty,
                  let rawImageFallback,
                  let normalized = EdgeAppDropStaging.normalizeImageData(rawImageFallback) {
            if normalized.isAnimatedGIF {
                animatedGIF = true
                if let stagedGIF = EdgeAppDropStaging.stageImageBytes(rawImageFallback, filename: "drop-image.gif", relayDirectory: relayDirectory) {
                    stagedFiles = [stagedGIF]
                }
            } else {
                pngData = normalized.png
                tiffData = normalized.tiff
                if let stagedPNG = EdgeAppDropStaging.stageNormalizedPNG(normalized.png, relayDirectory: relayDirectory) {
                    stagedFiles = [stagedPNG]
                }
            }
        }

        return EdgeAppDropPayload(
            fileURLs: stagedFiles,
            normalizedPNGData: pngData,
            normalizedTIFFData: tiffData,
            isAnimatedGIF: animatedGIF,
            webURLs: webURLs,
            strings: strings
        )
    }
}

private final class PromisedFilesCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var expectedCount: Int?
    private var callbackCount = 0
    private var completed = false
    private var collected: [URL] = []
    private let onComplete: @Sendable ([URL]) -> Void

    init(onComplete: @escaping @Sendable ([URL]) -> Void) {
        self.onComplete = onComplete
    }

    func expect(_ count: Int) {
        lock.lock()
        expectedCount = count
        let snapshot = completeIfReady()
        lock.unlock()
        if let snapshot { onComplete(snapshot) }
    }

    func record(url: URL?) {
        lock.lock()
        callbackCount += 1
        if let url {
            collected.append(url.standardizedFileURL)
        }
        let snapshot = completeIfReady()
        lock.unlock()
        if let snapshot { onComplete(snapshot) }
    }

    private func completeIfReady() -> [URL]? {
        guard let expectedCount, callbackCount >= expectedCount, !completed else { return nil }
        completed = true
        return collected
    }
}

// MARK: - 5. Pasteboard Writer, Frontmost Activation & Cmd+V Synthesizer

public enum EdgeAppDropDeliveryOutcome: Equatable, Sendable {
    case delivered(strategy: EdgeAppDropDeliveryStrategy, message: String)
    case copiedNeedsManualPaste(message: String)
    case failed(message: String)

    public var statusMessage: String {
        switch self {
        case let .delivered(_, msg),
             let .copiedNeedsManualPaste(msg),
             let .failed(msg):
            return msg
        }
    }
}

public enum EdgeAppDropPasteboardPlan: Equatable, Sendable {
    case singleImageData(png: Data?, tiff: Data?)
    case fileURLs([URL])
    case plainText(String)
    case empty

    public var declaredTypeRawValues: Set<String> {
        switch self {
        case let .singleImageData(png, tiff):
            var types: Set<String> = []
            if png != nil { types.insert(NSPasteboard.PasteboardType.png.rawValue) }
            if tiff != nil { types.insert(NSPasteboard.PasteboardType.tiff.rawValue) }
            return types
        case .fileURLs:
            return [NSPasteboard.PasteboardType.fileURL.rawValue]
        case .plainText:
            return [NSPasteboard.PasteboardType.string.rawValue]
        case .empty:
            return []
        }
    }
}

public enum EdgeAppDropRelay {
    private static let axTrustedPromptKey = "AXTrustedCheckOptionPrompt"

    /// Silent read-only Accessibility trust check (NEVER triggers a macOS TCC system popup).
    public static func isAccessibilityTrustedSilently() -> Bool {
        let options = [axTrustedPromptKey: false] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    /// Computes the exact pasteboard write plan for `payload`.
    /// CRITICAL ANTI-DUPLICATE INVARIANT: for a single static image (`payload.isSingleStaticImage`),
    /// plans ONLY `.png` and `.tiff` — NEVER `.fileURL` — matching macOS `⌘⌃⇧4` screenshot clipboard
    /// so Electron/Chromium chat inputs (Claude, ChatGPT, Antigravity, Cursor) never paste two copies.
    public static func pasteboardPlan(for payload: EdgeAppDropPayload) -> EdgeAppDropPasteboardPlan {
        if payload.isSingleStaticImage {
            guard payload.normalizedPNGData != nil || payload.normalizedTIFFData != nil else {
                return .empty
            }
            return .singleImageData(png: payload.normalizedPNGData, tiff: payload.normalizedTIFFData)
        }
        if !payload.fileURLs.isEmpty {
            return .fileURLs(payload.fileURLs.map(\.standardizedFileURL))
        }
        var textParts: [String] = []
        for url in payload.webURLs {
            textParts.append(url.absoluteString)
        }
        for s in payload.strings where !textParts.contains(s) {
            textParts.append(s)
        }
        let joined = textParts.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return joined.isEmpty ? .empty : .plainText(joined)
    }

    /// Writes `payload` onto `pasteboard` according to `pasteboardPlan(for:)`.
    @discardableResult
    public static func writePayloadToPasteboard(
        _ payload: EdgeAppDropPayload,
        into pasteboard: NSPasteboard = .general
    ) -> Bool {
        switch pasteboardPlan(for: payload) {
        case let .singleImageData(png, tiff):
            pasteboard.clearContents()
            let item = NSPasteboardItem()
            if let png {
                item.setData(png, forType: .png)
            }
            if let tiff {
                item.setData(tiff, forType: .tiff)
            }
            return pasteboard.writeObjects([item])

        case let .fileURLs(urls):
            pasteboard.clearContents()
            let nsURLs = urls.map { $0 as NSURL }
            return pasteboard.writeObjects(nsURLs)

        case let .plainText(joined):
            pasteboard.clearContents()
            return pasteboard.setString(joined, forType: .string)

        case .empty:
            return false
        }
    }

    /// Zero-TCC window reveal for 550ms drag-hover Spring-Load.
    @MainActor
    public static func springLoadApp(_ target: EdgeAppDropTargetDescriptor) {
        let appURL = URL(fileURLWithPath: target.appPath)
        guard FileManager.default.fileExists(atPath: appURL.path) else { return }
        if let running = findRunningApplication(for: target) {
            running.unhide()
            _ = running.activate(options: [])
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: appURL, configuration: config, completionHandler: nil)
    }

    @MainActor
    public static func deliver(
        payload: EdgeAppDropPayload,
        to target: EdgeAppDropTargetDescriptor,
        accessibilityChecker: () -> Bool = isAccessibilityTrustedSilently
    ) async -> EdgeAppDropDeliveryOutcome {
        guard !payload.isEmpty else {
            return .failed(message: "未识别到可投递的图片、文件或文本")
        }
        let appURL = URL(fileURLWithPath: target.appPath)
        guard FileManager.default.fileExists(atPath: appURL.path) else {
            return .failed(message: "目标应用不存在：\(target.appName)")
        }

        let axTrusted = accessibilityChecker()
        let strategy = EdgeAppDropStrategyResolver.resolve(
            target: target,
            payload: payload,
            isAccessibilityTrusted: axTrusted
        )

        switch strategy {
        case .nativeOpenFiles:
            var urlsToOpen = payload.fileURLs
            if urlsToOpen.isEmpty,
               let png = payload.normalizedPNGData,
               let staged = EdgeAppDropStaging.stageNormalizedPNG(png) {
                urlsToOpen = [staged]
            }
            guard !urlsToOpen.isEmpty else {
                return .failed(message: "没有可由 \(target.appName) 直接打开的本地文件")
            }
            let opened = await openFilesNatively(urlsToOpen, withAppAt: appURL)
            if opened {
                return .delivered(
                    strategy: .nativeOpenFiles,
                    message: "已将\(payload.summaryLabel)发送至 \(target.appName)"
                )
            }
            return .failed(message: "无法使用 \(target.appName) 打开\(payload.summaryLabel)")

        case .activateAndCopyOnly:
            _ = await activateAndAwaitFrontmost(target: target, appURL: appURL)
            guard writePayloadToPasteboard(payload) else {
                return .failed(message: "写入系统剪贴板失败")
            }
            return .copiedNeedsManualPaste(
                message: "已复制\(payload.summaryLabel)，请在 \(target.appName) 中按 ⌘V 粘贴；开启辅助功能可自动粘贴"
            )

        case .activateAndPaste:
            let wasAlreadyRunning = (findRunningApplication(for: target) != nil)
            let becameFrontmost = await activateAndAwaitFrontmost(target: target, appURL: appURL)
            if becameFrontmost {
                let settleMs: UInt64 = wasAlreadyRunning ? 180 : 900
                try? await Task.sleep(nanoseconds: settleMs * 1_000_000)
            }
            guard writePayloadToPasteboard(payload) else {
                return .failed(message: "写入系统剪贴板失败")
            }
            // Check the recipient after activation and write the intended payload immediately before posting.
            if isFrontmostMatching(target: target), postCommandVKeystroke() {
                return .delivered(
                    strategy: .activateAndPaste,
                    message: "已将\(payload.summaryLabel)直传至 \(target.appName)"
                )
            }
            return .copiedNeedsManualPaste(
                message: "已复制\(payload.summaryLabel)，请在 \(target.appName) 中按 ⌘V 粘贴"
            )
        }
    }

    @MainActor
    private static func findRunningApplication(for target: EdgeAppDropTargetDescriptor) -> NSRunningApplication? {
        if let bid = target.bundleIdentifier, !bid.isEmpty {
            if let hit = NSRunningApplication.runningApplications(withBundleIdentifier: bid)
                .first(where: { !$0.isTerminated }) {
                return hit
            }
        }
        let targetCanon = URL(fileURLWithPath: target.appPath).standardizedFileURL.resolvingSymlinksInPath().path
        return NSWorkspace.shared.runningApplications.first { app in
            guard !app.isTerminated, let bundleURL = app.bundleURL else { return false }
            return bundleURL.standardizedFileURL.resolvingSymlinksInPath().path == targetCanon
        }
    }

    @MainActor
    private static func isFrontmostMatching(target: EdgeAppDropTargetDescriptor) -> Bool {
        guard let front = NSWorkspace.shared.frontmostApplication else { return false }
        if let bid = target.bundleIdentifier?.lowercased(),
           let frontBID = front.bundleIdentifier?.lowercased(),
           !bid.isEmpty,
           bid == frontBID {
            return true
        }
        guard let frontURL = front.bundleURL else { return false }
        let frontCanon = frontURL.standardizedFileURL.resolvingSymlinksInPath().path
        let targetCanon = URL(fileURLWithPath: target.appPath).standardizedFileURL.resolvingSymlinksInPath().path
        return frontCanon == targetCanon
    }

    @MainActor
    private static func openFilesNatively(_ urls: [URL], withAppAt appURL: URL) async -> Bool {
        await withCheckedContinuation { continuation in
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.open(urls, withApplicationAt: appURL, configuration: config) { app, error in
                continuation.resume(returning: app != nil && error == nil)
            }
        }
    }

    @MainActor
    private static func activateAndAwaitFrontmost(
        target: EdgeAppDropTargetDescriptor,
        appURL: URL,
        timeoutSeconds: TimeInterval = 3.2
    ) async -> Bool {
        if let existing = findRunningApplication(for: target) {
            existing.unhide()
            _ = existing.activate(options: [])
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: appURL, configuration: config, completionHandler: nil)

        if isFrontmostMatching(target: target) {
            return true
        }

        return await withCheckedContinuation { continuation in
            let box = FrontmostContinuationBox(continuation)
            let token = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification,
                object: nil,
                queue: .main
            ) { _ in
                Task { @MainActor in
                    if isFrontmostMatching(target: target) {
                        box.finish(result: true)
                    }
                }
            }
            box.installObserver(token)

            Task { @MainActor in
                let nanos = UInt64((max(0.2, timeoutSeconds) * 1_000_000_000).rounded())
                try? await Task.sleep(nanoseconds: nanos)
                let matched = isFrontmostMatching(target: target)
                box.finish(result: matched)
            }
        }
    }

    private static func postCommandVKeystroke() -> Bool {
        guard let source = CGEventSource(stateID: .privateState),
              let keyDown = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(9), keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(9), keyDown: false) else {
            return false
        }
        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
        return true
    }
}

@MainActor
private final class FrontmostContinuationBox {
    private var continuation: CheckedContinuation<Bool, Never>?
    private var observer: NSObjectProtocol?

    init(_ continuation: CheckedContinuation<Bool, Never>) {
        self.continuation = continuation
    }

    func installObserver(_ token: NSObjectProtocol) {
        if continuation == nil {
            NSWorkspace.shared.notificationCenter.removeObserver(token)
        } else {
            self.observer = token
        }
    }

    func finish(result: Bool) {
        guard let cont = continuation else { return }
        continuation = nil
        if let observer {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            self.observer = nil
        }
        cont.resume(returning: result)
    }
}

// MARK: - 6. Real-Time Row Frame Hit-Testing & 550ms Spring-Load Coordinator

@MainActor
public final class EdgeAppDropTargetCoordinator: ObservableObject {
    public nonisolated static let coordinateSpaceName = "edgedeck.dock.dropCoordinateSpace"

    @Published public private(set) var hoveredTarget: EdgeAppDropTargetDescriptor?
    @Published public private(set) var springLoadedTargetID: String?

    public var springLoadDelayNanoseconds: UInt64 = 550_000_000
    public var onSpringLoad: (@MainActor (EdgeAppDropTargetDescriptor) -> Void)?

    private var registeredFrames: [String: EdgeAppDropRegisteredFrame] = [:]
    private var orderedIDs: [String] = []
    private var scrollViewportFrame: CGRect?
    private var springLoadTask: Task<Void, Never>?

    public init(onSpringLoad: (@MainActor (EdgeAppDropTargetDescriptor) -> Void)? = nil) {
        self.onSpringLoad = onSpringLoad
    }

    public func syncTargets(_ entries: [EdgeAppDropRegisteredFrame], scrollViewport: CGRect? = nil) {
        var nextMap: [String: EdgeAppDropRegisteredFrame] = [:]
        var nextOrder: [String] = []
        for entry in entries where entry.frame.width > 4 && entry.frame.height > 4 {
            if nextMap[entry.descriptor.id] == nil {
                nextOrder.append(entry.descriptor.id)
            }
            nextMap[entry.descriptor.id] = entry
        }
        self.registeredFrames = nextMap
        self.orderedIDs = nextOrder
        if let scrollViewport {
            self.scrollViewportFrame = scrollViewport
        }
        if let currentHovered = hoveredTarget, nextMap[currentHovered.id] == nil {
            cancelSpringLoad()
            hoveredTarget = nil
            springLoadedTargetID = nil
        }
    }

    public func updateScrollViewport(_ viewport: CGRect?) {
        self.scrollViewportFrame = viewport
    }

    /// Hit-tests a top-left-origin dock-space point against visible `.application` rows,
    /// clipping scrollable rows against `scrollViewportFrame` so offscreen scrolled rows never intercept drops.
    public func target(at point: CGPoint) -> EdgeAppDropTargetDescriptor? {
        for id in orderedIDs {
            guard let entry = registeredFrames[id] else { continue }
            let effectiveRect: CGRect
            if entry.clipsToScrollViewport, let viewport = scrollViewportFrame, viewport.width > 0, viewport.height > 0 {
                let clipped = entry.frame.intersection(viewport)
                if clipped.isNull || clipped.height < 6 || clipped.width < 6 {
                    continue
                }
                effectiveRect = clipped
            } else {
                effectiveRect = entry.frame
            }
            if effectiveRect.contains(point) {
                return entry.descriptor
            }
        }
        return nil
    }

    /// Updates hover state during `draggingEntered` / `draggingUpdated` without mutating `@Published`
    /// properties when the hovered target ID has not changed.
    @discardableResult
    public func updateDragLocation(_ point: CGPoint?) -> EdgeAppDropTargetDescriptor? {
        let hit = point.flatMap { target(at: $0) }
        if hoveredTarget?.id == hit?.id {
            return hit
        }

        cancelSpringLoad()
        springLoadedTargetID = nil
        hoveredTarget = hit

        if let hit {
            let delay = springLoadDelayNanoseconds
            let targetID = hit.id
            springLoadTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: delay)
                guard !Task.isCancelled,
                      let self,
                      self.hoveredTarget?.id == targetID else { return }
                self.springLoadedTargetID = targetID
                if let handler = self.onSpringLoad {
                    handler(hit)
                } else {
                    EdgeAppDropRelay.springLoadApp(hit)
                }
            }
        }
        return hit
    }

    public func endDragSession() {
        cancelSpringLoad()
        if hoveredTarget != nil {
            hoveredTarget = nil
        }
        if springLoadedTargetID != nil {
            springLoadedTargetID = nil
        }
    }

    public func resetAll() {
        endDragSession()
        registeredFrames.removeAll()
        orderedIDs.removeAll()
        scrollViewportFrame = nil
    }

    private func cancelSpringLoad() {
        springLoadTask?.cancel()
        springLoadTask = nil
    }
}
