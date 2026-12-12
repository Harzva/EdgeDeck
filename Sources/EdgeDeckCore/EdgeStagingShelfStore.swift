import AppKit
import Combine
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - 1. Staging Shelf Models & Errors

public enum EdgeStagingError: Error, Equatable, LocalizedError, Sendable {
    case fileNotFound(String)
    case fileTooLarge(filename: String, sizeBytes: Int64, limitBytes: Int64)
    case emptyPayload
    case io(String)

    public var errorDescription: String? {
        switch self {
        case let .fileNotFound(path):
            return "找不到待暂存文件：\(path)"
        case let .fileTooLarge(filename, sizeBytes, limitBytes):
            let sizeMB = Double(sizeBytes) / (1024 * 1024)
            let limitMB = Double(limitBytes) / (1024 * 1024)
            return String(format: "文件「%@」体积 %.1f MB，超过单项上限 %.0f MB", filename, sizeMB, limitMB)
        case .emptyPayload:
            return "未识别到可暂存的内容"
        case let .io(message):
            return message
        }
    }
}

public enum EdgeStagingItemKind: String, Codable, Equatable, CaseIterable, Sendable {
    case image
    case html
    case file
    case textSnippet

    public var displayName: String {
        switch self {
        case .image: return "图片"
        case .html: return "HTML"
        case .file: return "文件"
        case .textSnippet: return "文本片段"
        }
    }

    public var symbolName: String {
        switch self {
        case .image: return "photo"
        case .html: return "doc.richtext"
        case .file: return "doc"
        case .textSnippet: return "text.alignleft"
        }
    }
}

public enum EdgeStagingItemState: Equatable, Codable, Sendable {
    case importing
    case ready
    case failed(String)

    private enum CodingKeys: String, CodingKey {
        case status
        case message
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let status = try container.decode(String.self, forKey: .status)
        switch status {
        case "importing":
            self = .importing
        case "ready":
            self = .ready
        case "failed":
            let msg = try container.decodeIfPresent(String.self, forKey: .message) ?? "导入失败"
            self = .failed(msg)
        default:
            self = .ready
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .importing:
            try container.encode("importing", forKey: .status)
        case .ready:
            try container.encode("ready", forKey: .status)
        case let .failed(msg):
            try container.encode("failed", forKey: .status)
            try container.encode(msg, forKey: .message)
        }
    }
}

public enum EdgeStagingFilterMode: String, Codable, Equatable, CaseIterable, Identifiable, Sendable {
    case all
    case imagesOnly

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .all: return "全部"
        case .imagesOnly: return "仅看图片"
        }
    }
}

public struct EdgeStagingItem: Identifiable, Equatable, Codable, Sendable {
    public let id: UUID
    public var kind: EdgeStagingItemKind
    public var state: EdgeStagingItemState
    public var filename: String
    public var title: String
    public var fileURL: URL
    public var sandboxDirectoryURL: URL
    public var siblingAssetsDirectoryURL: URL?
    public var fileSizeBytes: Int64
    public var pixelWidth: Int?
    public var pixelHeight: Int?
    public var textPreview: String?
    public var isRawSnippetOrigin: Bool
    public var isPinned: Bool
    public var createdAt: Date
    public var expiresAt: Date

    /// Strictly scoped sandbox folder `<Staging>/<item-uuid>/` to pass into
    /// `WKWebView.loadFileURL(_:allowingReadAccessTo:)` so an HTML card can never read sibling staged items.
    public var webPreviewAccessDirectoryURL: URL {
        sandboxDirectoryURL.standardizedFileURL
    }

    public var isImage: Bool { kind == .image }
    public var isHTML: Bool { kind == .html }
    public var isReady: Bool { state == .ready }
    public var isImporting: Bool { state == .importing }

    public init(
        id: UUID = UUID(),
        kind: EdgeStagingItemKind,
        state: EdgeStagingItemState = .ready,
        filename: String,
        title: String? = nil,
        fileURL: URL,
        sandboxDirectoryURL: URL,
        siblingAssetsDirectoryURL: URL? = nil,
        fileSizeBytes: Int64 = 0,
        pixelWidth: Int? = nil,
        pixelHeight: Int? = nil,
        textPreview: String? = nil,
        isRawSnippetOrigin: Bool = false,
        isPinned: Bool = false,
        createdAt: Date = Date(),
        expiresAt: Date? = nil
    ) {
        self.id = id
        self.kind = kind
        self.state = state
        self.filename = filename
        let defaultTitle = (filename as NSString).deletingPathExtension
        self.title = (title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? title!.trimmingCharacters(in: .whitespacesAndNewlines)
            : (defaultTitle.isEmpty ? filename : defaultTitle)
        self.fileURL = fileURL.standardizedFileURL
        self.sandboxDirectoryURL = sandboxDirectoryURL.standardizedFileURL
        self.siblingAssetsDirectoryURL = siblingAssetsDirectoryURL?.standardizedFileURL
        self.fileSizeBytes = fileSizeBytes
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.textPreview = textPreview
        self.isRawSnippetOrigin = isRawSnippetOrigin
        self.isPinned = isPinned
        self.createdAt = createdAt
        self.expiresAt = expiresAt ?? createdAt.addingTimeInterval(EdgeStagingShelfStore.defaultTTLSeconds)
    }
}

// MARK: - 2. Universal Lifecycle-Separated Staging Shelf Store（「中转架」）

/// Universal temporary staging shelf storing images, `.html` pages (with sibling `_files` folders),
/// regular files, and materialized HTML/text snippets inside isolated APFS sandbox folders:
/// `~/Library/Application Support/EdgeDeck/Staging/<item-uuid>/<OriginalFilename>.ext`.
///
/// Design invariants:
/// - `< 10 MB` local files copy synchronously via `FileManager.copyItem` (APFS COW, isolated inode).
/// - `>= 10 MB` files and `NSFilePromiseReceiver` drops insert an `.importing` placeholder immediately
///   and copy on a dedicated serial background queue.
/// - Per-item sandbox `<item-uuid>/` restricts `WKWebView` `allowingReadAccessTo`.
/// - 24h TTL + per-item size cap + `activeDragRefCount` lock (with 60s post-drag grace period) guarantee
///   GC never deletes a file during or immediately after an outbound drag session.
@MainActor
public final class EdgeStagingShelfStore: ObservableObject {
    public static let shared = EdgeStagingShelfStore()

    nonisolated public static let defaultSyncCopyThresholdBytes: Int64 = 10 * 1024 * 1024 // 10 MB
    nonisolated public static let defaultMaxItemSizeBytes: Int64 = 250 * 1024 * 1024 // 250 MB
    nonisolated public static let defaultMaxTotalStorageBytes: Int64 = 2 * 1024 * 1024 * 1024 // 2 GB
    nonisolated public static let defaultTTLSeconds: TimeInterval = 24 * 60 * 60 // 24 hours
    nonisolated public static let defaultDragGracePeriodSeconds: TimeInterval = 60.0 // 60s post-drag grace
    nonisolated public static let thumbnailCacheCostLimitBytes: Int = 3 * 1024 * 1024
    nonisolated public static let thumbnailCacheCountLimit: Int = 24
    nonisolated public static let defaultThumbnailMaxPixelSize: Int = 240

    private static let manifestFilename = "index.json"

    public let paths: EdgeAppPaths
    public let syncCopyThresholdBytes: Int64
    public let maxItemSizeBytes: Int64
    public let maxTotalStorageBytes: Int64
    public let ttlSeconds: TimeInterval
    public let dragGracePeriodSeconds: TimeInterval

    @Published public private(set) var items: [EdgeStagingItem] = []
    @Published public var filterMode: EdgeStagingFilterMode = .all
    @Published public var highlightedItemID: UUID? = nil
    @Published public private(set) var lastStatusMessage: String?
    @Published public private(set) var lastErrorMessage: String?

    public var filteredItems: [EdgeStagingItem] {
        switch filterMode {
        case .all:
            return items
        case .imagesOnly:
            return items.filter(\.isImage)
        }
    }

    public var imageItems: [EdgeStagingItem] {
        items.filter(\.isImage)
    }

    private let importQueue: DispatchQueue
    private let promiseQueue: OperationQueue
    private let thumbnailCache: NSCache<NSString, NSImage>

    // Drag lock & 60s grace tracking
    private var dragSessions: [UUID: [UUID]] = [:]
    private var activeDragCounts: [UUID: Int] = [:]
    private var dragGraceUntil: [UUID: Date] = [:]
    private var pendingDeletionSandboxes: [UUID: URL] = [:]

    public init(
        paths: EdgeAppPaths = .shared,
        syncCopyThresholdBytes: Int64 = EdgeStagingShelfStore.defaultSyncCopyThresholdBytes,
        maxItemSizeBytes: Int64 = EdgeStagingShelfStore.defaultMaxItemSizeBytes,
        maxTotalStorageBytes: Int64 = EdgeStagingShelfStore.defaultMaxTotalStorageBytes,
        ttlSeconds: TimeInterval = EdgeStagingShelfStore.defaultTTLSeconds,
        dragGracePeriodSeconds: TimeInterval = EdgeStagingShelfStore.defaultDragGracePeriodSeconds
    ) {
        self.paths = paths
        self.syncCopyThresholdBytes = max(1, syncCopyThresholdBytes)
        self.maxItemSizeBytes = max(1, maxItemSizeBytes)
        self.maxTotalStorageBytes = max(self.maxItemSizeBytes, maxTotalStorageBytes)
        self.ttlSeconds = max(1, ttlSeconds)
        self.dragGracePeriodSeconds = max(0, dragGracePeriodSeconds)

        self.importQueue = DispatchQueue(
            label: "io.edgedeck.staging.import.\(UUID().uuidString.prefix(6))",
            qos: .userInitiated
        )
        let pQueue = OperationQueue()
        pQueue.name = "io.edgedeck.staging.file-promises"
        pQueue.qualityOfService = .userInitiated
        pQueue.maxConcurrentOperationCount = 1
        self.promiseQueue = pQueue

        let cache = NSCache<NSString, NSImage>()
        cache.totalCostLimit = Self.thumbnailCacheCostLimitBytes
        cache.countLimit = Self.thumbnailCacheCountLimit
        cache.name = "io.edgedeck.staging.thumbnails"
        self.thumbnailCache = cache

        loadPersistedItems()
        _ = clearExpiredItems(now: Date())
        locationObserver = NotificationCenter.default.publisher(for: .edgeMediaLocationDidChange)
            .receive(on: DispatchQueue.main).sink { [weak self] _ in
                MainActor.assumeIsolated { self?.loadPersistedItems() }
            }
    }

    // MARK: - 3-Tier Inbound Pasteboard Entry Point

    /// Synchronously sniffs `pasteboard` inside `performDragOperation(_:)` using the verified 3-tier order:
    /// 1. `NSFilePromiseReceiver` (WeChat / Photos / Mail delayed files)
    /// 2. `public.file-url` + `NSFilenamesPboardType` (resolving `file:///.file/id=...` references)
    /// 3. Raw image bytes -> raw `public.html` -> `public.utf8-plain-text` / web URL (ONLY when Tier 1 & 2 yielded no files)
    @discardableResult
    public func stagePasteboard(_ pasteboard: NSPasteboard, now: Date = Date()) -> [EdgeStagingItem] {
        // Tier 1: NSFilePromiseReceiver (MUST register synchronously before performDragOperation returns!)
        if let receivers = pasteboard.readObjects(
            forClasses: [NSFilePromiseReceiver.self],
            options: nil
        ) as? [NSFilePromiseReceiver],
           !receivers.isEmpty {
            return stageFilePromises(receivers, now: now)
        }

        // Tier 2: Immediate file URLs (`public.file-url` + legacy `NSFilenamesPboardType`)
        var fileURLs: [URL] = []
        var seenFilePaths: Set<String> = []

        func appendExistingFile(_ url: URL) {
            let resolved = ((url as NSURL).filePathURL ?? url).standardizedFileURL
            guard resolved.isFileURL,
                  FileManager.default.fileExists(atPath: resolved.path),
                  seenFilePaths.insert(resolved.path).inserted else {
                return
            }
            fileURLs.append(resolved)
        }

        if let readURLs = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] {
            for url in readURLs {
                appendExistingFile(url)
            }
        }
        if let legacyPaths = pasteboard.propertyList(
            forType: EdgePasteboardDropExtractor.legacyFilenamesType
        ) as? [String] {
            for path in legacyPaths where !path.isEmpty {
                appendExistingFile(URL(fileURLWithPath: path))
            }
        }

        if !fileURLs.isEmpty {
            do {
                return try stageFileURLs(fileURLs, now: now)
            } catch {
                lastErrorMessage = error.localizedDescription
                return []
            }
        }

        // Tier 3: Raw image bytes -> raw HTML string -> plain text / web URL
        let rawImageTypes: [(NSPasteboard.PasteboardType, String)] = [
            (.png, "png"),
            (EdgePasteboardDropExtractor.publicJPEGType, "jpg"),
            (EdgePasteboardDropExtractor.publicHEICType, "heic"),
            (EdgePasteboardDropExtractor.webpType, "webp"),
            (EdgePasteboardDropExtractor.gifType, "gif"),
            (.tiff, "tiff"),
            (EdgePasteboardDropExtractor.publicImageType, "png"),
        ]
        for (pbType, ext) in rawImageTypes {
            if let data = pasteboard.data(forType: pbType), !data.isEmpty {
                do {
                    let item = try stageRawImageData(data, preferredExtension: ext, now: now)
                    return [item]
                } catch {
                    lastErrorMessage = error.localizedDescription
                    return []
                }
            }
        }

        let plainText = pasteboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines)

        // Check if plain text actually refers to existing local file paths first
        if let plainText, !plainText.isEmpty, EdgeWeChatLinkExtractor.extract(from: plainText) == nil {
            let localPaths = EdgeLocalPathExtractor.extractExistingPaths(from: plainText)
            if !localPaths.isEmpty {
                do {
                    return try stageFileURLs(localPaths.map(\.url), now: now)
                } catch {
                    lastErrorMessage = error.localizedDescription
                    return []
                }
            }
        }

        if let rawHTML = pasteboard.string(forType: .html)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawHTML.isEmpty {
            do {
                let item = try stageHTMLString(rawHTML, plainTextFallback: plainText, now: now)
                return [item]
            } catch {
                lastErrorMessage = error.localizedDescription
                return []
            }
        }

        if let plainText, !plainText.isEmpty {
            if Self.looksLikeRawHTMLDocument(plainText) {
                do {
                    let item = try stageHTMLString(plainText, plainTextFallback: nil, now: now)
                    return [item]
                } catch {
                    lastErrorMessage = error.localizedDescription
                    return []
                }
            }
            do {
                let item = try stagePlainText(plainText, now: now)
                return [item]
            } catch {
                lastErrorMessage = error.localizedDescription
                return []
            }
        }

        let extracted = EdgePasteboardDropExtractor.extract(from: pasteboard)
        if let firstWeb = extracted.urls.first {
            do {
                let item = try stagePlainText(firstWeb.absoluteString, suggestedTitle: firstWeb.host, now: now)
                return [item]
            } catch {
                lastErrorMessage = error.localizedDescription
                return []
            }
        }

        lastErrorMessage = EdgeStagingError.emptyPayload.localizedDescription
        return []
    }

    // MARK: - Inbound File URL Staging (APFS COW, <10MB Sync / >=10MB Async)

    /// Copies one or more local files/folders into isolated `<Staging>/<item-uuid>/<OriginalFilename>.ext` sandboxes.
    /// - `< syncCopyThresholdBytes` (default 10 MB): copies synchronously via `FileManager.copyItem` so volatile sources are safe immediately.
    /// - `>= syncCopyThresholdBytes`: inserts an `.importing` placeholder immediately and copies on the serial background queue.
    /// - For `.html`/`.htm` files, automatically copies sibling `<stem>_files` or `<stem>.files` directories when present.
    @discardableResult
    public func stageFileURLs(_ urls: [URL], now: Date = Date()) throws -> [EdgeStagingItem] {
        try ensureStagingDirectoryExists()
        _ = clearExpiredItems(now: now)

        var staged: [EdgeStagingItem] = []
        var firstError: Error?

        for rawURL in urls {
            let sourceURL = ((rawURL as NSURL).filePathURL ?? rawURL).standardizedFileURL
            guard sourceURL.isFileURL else { continue }
            guard FileManager.default.fileExists(atPath: sourceURL.path) else {
                firstError = firstError ?? EdgeStagingError.fileNotFound(sourceURL.path)
                continue
            }

            let originalFilename = Self.sanitizeLeafFilename(sourceURL.lastPathComponent)
            let kind = Self.classifyFileURL(sourceURL)
            let siblingSource = (kind == .html) ? Self.findSiblingHTMLAssetsDirectory(for: sourceURL) : nil

            let primarySize = Self.measureItemSizeBytes(at: sourceURL, cap: maxItemSizeBytes + 1)
            let siblingSize = siblingSource.map { Self.measureItemSizeBytes(at: $0, cap: maxItemSizeBytes + 1) } ?? 0
            let totalSize = primarySize + siblingSize

            if totalSize > maxItemSizeBytes {
                let err = EdgeStagingError.fileTooLarge(
                    filename: originalFilename,
                    sizeBytes: totalSize,
                    limitBytes: maxItemSizeBytes
                )
                firstError = firstError ?? err
                lastErrorMessage = err.localizedDescription
                continue
            }

            let itemID = UUID()
            let sandboxDir = paths.stagingItemDirectory(for: itemID)
            let destURL = sandboxDir.appendingPathComponent(originalFilename, isDirectory: Self.isDirectory(sourceURL))
            let destSiblingURL = siblingSource.map {
                sandboxDir.appendingPathComponent($0.lastPathComponent, isDirectory: true)
            }

            try paths.ensureMediaDirectory(sandboxDir, requiredBytes: totalSize)

            let shouldCopySynchronously = totalSize < syncCopyThresholdBytes

            if shouldCopySynchronously {
                do {
                    try FileManager.default.copyItem(at: sourceURL, to: destURL)
                    var copiedSiblingURL: URL? = nil
                    if let siblingSource, let destSiblingURL {
                        try FileManager.default.copyItem(at: siblingSource, to: destSiblingURL)
                        copiedSiblingURL = destSiblingURL
                    }
                    let dimensions = (kind == .image) ? EdgeScreenshotShelfStore.inspectCompleteImage(at: destURL) : nil
                    let item = EdgeStagingItem(
                        id: itemID,
                        kind: kind,
                        state: .ready,
                        filename: originalFilename,
                        fileURL: destURL,
                        sandboxDirectoryURL: sandboxDir,
                        siblingAssetsDirectoryURL: copiedSiblingURL,
                        fileSizeBytes: totalSize,
                        pixelWidth: dimensions?.width,
                        pixelHeight: dimensions?.height,
                        isRawSnippetOrigin: false,
                        isPinned: false,
                        createdAt: now,
                        expiresAt: now.addingTimeInterval(ttlSeconds)
                    )
                    insertOrUpdateItem(item)
                    staged.append(item)
                } catch {
                    try? FileManager.default.removeItem(at: sandboxDir)
                    firstError = firstError ?? EdgeStagingError.io("无法暂存「\(originalFilename)」：\(error.localizedDescription)")
                }
            } else {
                // >= 10 MB: insert immediate `.importing` placeholder & copy asynchronously on serial queue
                let placeholder = EdgeStagingItem(
                    id: itemID,
                    kind: kind,
                    state: .importing,
                    filename: originalFilename,
                    fileURL: destURL,
                    sandboxDirectoryURL: sandboxDir,
                    siblingAssetsDirectoryURL: destSiblingURL,
                    fileSizeBytes: totalSize,
                    isRawSnippetOrigin: false,
                    isPinned: false,
                    createdAt: now,
                    expiresAt: now.addingTimeInterval(ttlSeconds)
                )
                insertOrUpdateItem(placeholder)
                staged.append(placeholder)

                importQueue.async { [weak self] in
                    let fm = FileManager.default
                    do {
                        try fm.copyItem(at: sourceURL, to: destURL)
                        var copiedSibling: URL? = nil
                        if let siblingSource, let destSiblingURL {
                            try fm.copyItem(at: siblingSource, to: destSiblingURL)
                            copiedSibling = destSiblingURL
                        }
                        let dims = (kind == .image) ? EdgeScreenshotShelfStore.inspectCompleteImage(at: destURL) : nil
                        let finalSize = Self.measureItemSizeBytes(at: destURL, cap: Int64.max)
                            + (copiedSibling.map { Self.measureItemSizeBytes(at: $0, cap: Int64.max) } ?? 0)
                        Task { @MainActor [weak self] in
                            self?.completeAsyncImport(
                                itemID: itemID,
                                finalURL: destURL,
                                siblingURL: copiedSibling,
                                kind: kind,
                                fileSizeBytes: finalSize,
                                dimensions: dims
                            )
                        }
                    } catch {
                        try? fm.removeItem(at: sandboxDir)
                        let message = "导入「\(originalFilename)」失败：\(error.localizedDescription)"
                        Task { @MainActor [weak self] in
                            self?.failAsyncImport(itemID: itemID, message: message)
                        }
                    }
                }
            }
        }

        if !staged.isEmpty {
            highlightedItemID = staged.first?.id
            lastErrorMessage = nil
            lastStatusMessage = staged.count == 1
                ? "已暂存至中转架：\(staged[0].filename)"
                : "已暂存 \(staged.count) 项至中转架"
            persistManifest()
            _ = enforceStorageQuota(now: now)
            return staged
        }

        if let firstError {
            lastErrorMessage = firstError.localizedDescription
            throw firstError
        }
        return []
    }

    // MARK: - Inbound NSFilePromiseReceiver Staging

    /// Registers one `.importing` placeholder per `NSFilePromiseReceiver` and invokes
    /// `receivePromisedFiles(atDestination:options:operationQueue:)` synchronously into `<Staging>/<item-uuid>/`.
    @discardableResult
    public func stageFilePromises(
        _ receivers: [NSFilePromiseReceiver],
        now: Date = Date()
    ) -> [EdgeStagingItem] {
        guard !receivers.isEmpty else { return [] }
        do {
            try ensureStagingDirectoryExists()
        } catch {
            lastErrorMessage = EdgeStagingError.io(error.localizedDescription).localizedDescription
            return []
        }
        _ = clearExpiredItems(now: now)

        var placeholders: [EdgeStagingItem] = []

        for receiver in receivers {
            let itemID = UUID()
            let sandboxDir = paths.stagingItemDirectory(for: itemID)
            do {
                try paths.ensureMediaDirectory(sandboxDir)
            } catch {
                lastErrorMessage = EdgeStagingError.io(error.localizedDescription).localizedDescription
                continue
            }

            let preliminaryName = Self.preliminaryPromiseFilename(for: receiver)
            let preliminaryKind = Self.classifyFilename(preliminaryName, fallbackTypes: receiver.fileTypes)
            let preliminaryURL = sandboxDir.appendingPathComponent(preliminaryName, isDirectory: false)

            let placeholder = EdgeStagingItem(
                id: itemID,
                kind: preliminaryKind,
                state: .importing,
                filename: preliminaryName,
                fileURL: preliminaryURL,
                sandboxDirectoryURL: sandboxDir,
                fileSizeBytes: 0,
                isRawSnippetOrigin: false,
                isPinned: false,
                createdAt: now,
                expiresAt: now.addingTimeInterval(ttlSeconds)
            )
            insertOrUpdateItem(placeholder)
            placeholders.append(placeholder)

            let limitBytes = maxItemSizeBytes
            receiver.receivePromisedFiles(
                atDestination: sandboxDir,
                options: [:],
                operationQueue: promiseQueue
            ) { [weak self] deliveredURL, error in
                if let error {
                    try? FileManager.default.removeItem(at: sandboxDir)
                    let msg = "接收文件失败：\(error.localizedDescription)"
                    Task { @MainActor [weak self] in
                        self?.failAsyncImport(itemID: itemID, message: msg)
                    }
                    return
                }

                let standardized = deliveredURL.standardizedFileURL
                let size = Self.measureItemSizeBytes(at: standardized, cap: limitBytes + 1)
                if size > limitBytes {
                    try? FileManager.default.removeItem(at: sandboxDir)
                    let err = EdgeStagingError.fileTooLarge(
                        filename: standardized.lastPathComponent,
                        sizeBytes: size,
                        limitBytes: limitBytes
                    )
                    Task { @MainActor [weak self] in
                        self?.failAsyncImport(itemID: itemID, message: err.localizedDescription)
                    }
                    return
                }

                let detectedKind = Self.classifyFileURL(standardized)
                let dims = (detectedKind == .image)
                    ? EdgeScreenshotShelfStore.inspectCompleteImage(at: standardized)
                    : nil
                Task { @MainActor [weak self] in
                    self?.completeAsyncImport(
                        itemID: itemID,
                        finalURL: standardized,
                        siblingURL: nil,
                        kind: detectedKind,
                        fileSizeBytes: size,
                        dimensions: dims
                    )
                }
            }
        }

        if !placeholders.isEmpty {
            highlightedItemID = placeholders.first?.id
            lastErrorMessage = nil
            lastStatusMessage = placeholders.count == 1
                ? "正在导入：\(placeholders[0].filename)…"
                : "正在导入 \(placeholders.count) 个文件…"
            persistManifest()
        }
        return placeholders
    }

    // MARK: - Inbound Raw Image, HTML Snippet & Plain Text Staging

    /// Stages raw pasteboard image bytes into `<Staging>/<item-uuid>/<filename>.<ext>`.
    @discardableResult
    public func stageRawImageData(
        _ rawData: Data,
        preferredFilename: String? = nil,
        preferredExtension: String = "png",
        now: Date = Date()
    ) throws -> EdgeStagingItem {
        guard !rawData.isEmpty else { throw EdgeStagingError.emptyPayload }
        let size = Int64(rawData.count)
        if size > maxItemSizeBytes {
            throw EdgeStagingError.fileTooLarge(
                filename: preferredFilename ?? "image.\(preferredExtension)",
                sizeBytes: size,
                limitBytes: maxItemSizeBytes
            )
        }

        try ensureStagingDirectoryExists()
        _ = clearExpiredItems(now: now)

        let itemID = UUID()
        let sandboxDir = paths.stagingItemDirectory(for: itemID)
        try paths.ensureMediaDirectory(sandboxDir)

        let finalData: Data
        let finalExt: String
        if let normalized = EdgeAppDropStaging.normalizeImageData(rawData) {
            if normalized.isAnimatedGIF {
                finalData = rawData
                finalExt = "gif"
            } else {
                finalData = normalized.png
                finalExt = "png"
            }
        } else {
            finalData = rawData
            finalExt = preferredExtension.isEmpty ? "png" : preferredExtension.lowercased()
        }

        let filename: String
        if let preferredFilename, !preferredFilename.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let clean = Self.sanitizeLeafFilename(preferredFilename)
            filename = (clean as NSString).pathExtension.isEmpty ? "\(clean).\(finalExt)" : clean
        } else {
            filename = "image-\(Self.timestampString(now)).\(finalExt)"
        }

        let destURL = sandboxDir.appendingPathComponent(filename, isDirectory: false)
        try finalData.write(to: destURL, options: .atomic)

        let dims = EdgeScreenshotShelfStore.inspectCompleteImage(at: destURL)
        let item = EdgeStagingItem(
            id: itemID,
            kind: .image,
            state: .ready,
            filename: filename,
            fileURL: destURL,
            sandboxDirectoryURL: sandboxDir,
            fileSizeBytes: Int64(finalData.count),
            pixelWidth: dims?.width,
            pixelHeight: dims?.height,
            isRawSnippetOrigin: true,
            isPinned: false,
            createdAt: now,
            expiresAt: now.addingTimeInterval(ttlSeconds)
        )
        insertOrUpdateItem(item)
        highlightedItemID = item.id
        lastErrorMessage = nil
        lastStatusMessage = "已暂存图片至中转架：\(filename)"
        persistManifest()
        _ = enforceStorageQuota(now: now)
        return item
    }

    /// Materializes a raw HTML string into a UTF-8 `.html` file inside `<Staging>/<item-uuid>/`,
    /// automatically ensuring `<meta charset="utf-8">` is present so Chinese/UTF-8 content never garbles in `WKWebView`.
    @discardableResult
    public func stageHTMLString(
        _ rawHTML: String,
        suggestedTitle: String? = nil,
        plainTextFallback: String? = nil,
        now: Date = Date()
    ) throws -> EdgeStagingItem {
        let trimmed = rawHTML.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw EdgeStagingError.emptyPayload }

        let resolvedTitle = Self.deriveHTMLTitle(from: trimmed, suggestedTitle: suggestedTitle, fallbackText: plainTextFallback)
        let materialized = Self.materializeUTF8HTMLDocument(trimmed, title: resolvedTitle)
        guard let data = materialized.data(using: .utf8) else {
            throw EdgeStagingError.io("无法以 UTF-8 编码 HTML 内容")
        }

        let size = Int64(data.count)
        if size > maxItemSizeBytes {
            throw EdgeStagingError.fileTooLarge(
                filename: "\(resolvedTitle).html",
                sizeBytes: size,
                limitBytes: maxItemSizeBytes
            )
        }

        try ensureStagingDirectoryExists()
        _ = clearExpiredItems(now: now)

        let itemID = UUID()
        let sandboxDir = paths.stagingItemDirectory(for: itemID)
        try paths.ensureMediaDirectory(sandboxDir)

        let baseLeaf = Self.sanitizeLeafFilename(resolvedTitle)
        let filename = baseLeaf.lowercased().hasSuffix(".html") || baseLeaf.lowercased().hasSuffix(".htm")
            ? baseLeaf
            : "\(baseLeaf).html"
        let destURL = sandboxDir.appendingPathComponent(filename, isDirectory: false)
        try data.write(to: destURL, options: .atomic)

        let preview = (plainTextFallback?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? String(plainTextFallback!.trimmingCharacters(in: .whitespacesAndNewlines).prefix(240))
            : Self.extractPlainPreviewFromHTML(trimmed)

        let item = EdgeStagingItem(
            id: itemID,
            kind: .html,
            state: .ready,
            filename: filename,
            title: resolvedTitle,
            fileURL: destURL,
            sandboxDirectoryURL: sandboxDir,
            fileSizeBytes: size,
            textPreview: preview,
            isRawSnippetOrigin: true,
            isPinned: false,
            createdAt: now,
            expiresAt: now.addingTimeInterval(ttlSeconds)
        )
        insertOrUpdateItem(item)
        highlightedItemID = item.id
        lastErrorMessage = nil
        lastStatusMessage = "已将 HTML 片段存入中转架：\(filename)"
        persistManifest()
        _ = enforceStorageQuota(now: now)
        return item
    }

    /// Materializes a raw plain-text snippet into `<Staging>/<item-uuid>/<title>.txt`.
    @discardableResult
    public func stagePlainText(
        _ rawText: String,
        suggestedTitle: String? = nil,
        now: Date = Date()
    ) throws -> EdgeStagingItem {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw EdgeStagingError.emptyPayload }

        guard let data = trimmed.data(using: .utf8) else {
            throw EdgeStagingError.io("无法以 UTF-8 编码文本内容")
        }
        let size = Int64(data.count)
        if size > maxItemSizeBytes {
            throw EdgeStagingError.fileTooLarge(
                filename: "snippet.txt",
                sizeBytes: size,
                limitBytes: maxItemSizeBytes
            )
        }

        try ensureStagingDirectoryExists()
        _ = clearExpiredItems(now: now)

        let itemID = UUID()
        let sandboxDir = paths.stagingItemDirectory(for: itemID)
        try paths.ensureMediaDirectory(sandboxDir)

        let title = Self.derivePlainTextTitle(from: trimmed, suggestedTitle: suggestedTitle)
        let baseLeaf = Self.sanitizeLeafFilename(title)
        let filename = baseLeaf.lowercased().hasSuffix(".txt") ? baseLeaf : "\(baseLeaf).txt"
        let destURL = sandboxDir.appendingPathComponent(filename, isDirectory: false)
        try data.write(to: destURL, options: .atomic)

        let item = EdgeStagingItem(
            id: itemID,
            kind: .textSnippet,
            state: .ready,
            filename: filename,
            title: title,
            fileURL: destURL,
            sandboxDirectoryURL: sandboxDir,
            fileSizeBytes: size,
            textPreview: String(trimmed.prefix(500)),
            isRawSnippetOrigin: true,
            isPinned: false,
            createdAt: now,
            expiresAt: now.addingTimeInterval(ttlSeconds)
        )
        insertOrUpdateItem(item)
        highlightedItemID = item.id
        lastErrorMessage = nil
        lastStatusMessage = "已暂存文本片段：\(title)"
        persistManifest()
        _ = enforceStorageQuota(now: now)
        return item
    }

    // MARK: - Drag Lock (activeDragRefCount + 60s Grace Period)

    /// Acquires a drag-session reference lock for `itemIDs` so GC or deletion never unlinks an active dragged file.
    /// Returns a unique session token to pass to `releaseDragLock(token:now:)`.
    @discardableResult
    public func acquireDragLock(for itemIDs: [UUID]) -> UUID {
        let token = UUID()
        let uniqueIDs = Array(Set(itemIDs))
        dragSessions[token] = uniqueIDs
        for id in uniqueIDs {
            activeDragCounts[id, default: 0] += 1
        }
        return token
    }

    /// Releases a drag-session lock and starts the post-drag grace window (default 60s)
    /// so slow target apps (e.g., WeChat uploading a dropped `.html` file) still read a valid inode.
    public func releaseDragLock(token: UUID, now: Date = Date()) {
        guard let lockedIDs = dragSessions.removeValue(forKey: token) else { return }
        let graceDeadline = now.addingTimeInterval(dragGracePeriodSeconds)
        for id in lockedIDs {
            let next = max(0, (activeDragCounts[id] ?? 1) - 1)
            if next == 0 {
                activeDragCounts.removeValue(forKey: id)
            } else {
                activeDragCounts[id] = next
            }
            if let existing = dragGraceUntil[id] {
                dragGraceUntil[id] = max(existing, graceDeadline)
            } else if dragGracePeriodSeconds > 0 {
                dragGraceUntil[id] = graceDeadline
            }
        }
    }

    /// Returns the live number of active outbound drag sessions holding `itemID`.
    public func activeDragRefCount(for itemID: UUID) -> Int {
        activeDragCounts[itemID] ?? 0
    }

    /// Returns `true` when `itemID` is currently held by an active drag session OR still within its post-drag grace period.
    public func isDragLocked(_ itemID: UUID, now: Date = Date()) -> Bool {
        if activeDragCounts[itemID, default: 0] > 0 {
            return true
        }
        if let deadline = dragGraceUntil[itemID] {
            if deadline > now {
                return true
            }
            dragGraceUntil.removeValue(forKey: itemID)
        }
        return false
    }

    // MARK: - Item Lifecycle, Pinning & Garbage Collection

    public func item(for id: UUID) -> EdgeStagingItem? {
        items.first(where: { $0.id == id })
    }

    public func setPinned(_ pinned: Bool, id: UUID) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        items[idx].isPinned = pinned
        persistManifest()
    }

    /// Removes `id` from the visible shelf. If the item is currently drag-locked or inside its 60s grace window,
    /// its on-disk sandbox directory is deferred for removal until the lock & grace expire so active drags never fail.
    public func deleteItem(id: UUID, now: Date = Date()) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        do { try paths.validateMediaStorage() } catch { lastErrorMessage = error.localizedDescription; return }
        let removed = items.remove(at: idx)
        evictThumbnail(for: removed.fileURL)

        if isDragLocked(id, now: now) {
            pendingDeletionSandboxes[id] = removed.sandboxDirectoryURL
        } else {
            try? FileManager.default.removeItem(at: removed.sandboxDirectoryURL)
        }

        if highlightedItemID == id {
            highlightedItemID = nil
        }
        lastStatusMessage = "已从中转架移除：\(removed.filename)"
        persistManifest()
    }

    /// Lazily prunes expired items (older than TTL), deferred drag-locked deletions whose grace has elapsed,
    /// and orphaned sandbox directories. Never deletes `.importing`, pinned, or drag-locked items.
    @discardableResult
    public func clearExpiredItems(now: Date = Date()) -> Int {
        guard (try? paths.validateMediaStorage()) != nil else { return 0 }
        let fm = FileManager.default
        var removedCount = 0

        // 1. Flush deferred deletions whose drag lock + grace window has elapsed
        for (id, sandboxURL) in pendingDeletionSandboxes {
            if !isDragLocked(id, now: now), sandboxURL.path == paths.stagingItemDirectory(for: id).path {
                try? fm.removeItem(at: sandboxURL)
                pendingDeletionSandboxes.removeValue(forKey: id)
                removedCount += 1
            }
        }

        // 2. Prune expired shelf items that are neither pinned, importing, nor drag-locked
        var kept: [EdgeStagingItem] = []
        kept.reserveCapacity(items.count)
        for item in items {
            let isExpired = item.expiresAt <= now
            let isProtected = item.isPinned || item.state == .importing || isDragLocked(item.id, now: now)
            if isExpired && !isProtected && isCurrentSandbox(item) {
                evictThumbnail(for: item.fileURL)
                try? fm.removeItem(at: item.sandboxDirectoryURL)
                removedCount += 1
            } else {
                kept.append(item)
            }
        }

        if kept.count != items.count {
            items = kept
            persistManifest()
        }

        // 3. Reclaim orphaned `<uuid>/` directories not tracked in manifest or pending deletions
        let trackedDirs = Set(items.map { $0.sandboxDirectoryURL.standardizedFileURL.path })
            .union(pendingDeletionSandboxes.values.map { $0.standardizedFileURL.path })
        if let children = try? fm.contentsOfDirectory(
            at: paths.stagingDirectory,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) {
            for child in children {
                guard child.lastPathComponent != Self.manifestFilename, UUID(uuidString: child.lastPathComponent) != nil else { continue }
                let vals = try? child.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey])
                guard vals?.isDirectory == true else { continue }
                if trackedDirs.contains(child.standardizedFileURL.path) { continue }
                let mtime = vals?.contentModificationDate ?? .distantPast
                if now.timeIntervalSince(mtime) >= ttlSeconds {
                    if (try? fm.removeItem(at: child)) != nil {
                        removedCount += 1
                    }
                }
            }
        }

        return removedCount
    }

    /// Waits for all queued async large-file copy operations on `importQueue` and main-actor delivery to finish.
    /// Useful for deterministic unit tests and clean shutdown checks.
    public func waitForPendingImports() async {
        await withCheckedContinuation { continuation in
            importQueue.async {
                continuation.resume()
            }
        }
        await Task.yield()
    }

    // MARK: - Bounded Downsampled Thumbnails (3 MB / 24 items cap)

    public func loadThumbnail(
        for item: EdgeStagingItem,
        maxPixelSize: Int = EdgeStagingShelfStore.defaultThumbnailMaxPixelSize
    ) -> NSImage? {
        guard item.isImage, item.isReady else { return nil }
        let key = Self.thumbnailCacheKey(for: item.fileURL, maxPixelSize: maxPixelSize)
        if let cached = thumbnailCache.object(forKey: key) {
            return cached
        }
        guard let decoded = EdgeScreenshotShelfStore.decodeDownsampledCGImage(
            from: item.fileURL,
            maxPixelSize: maxPixelSize
        ) else {
            return nil
        }
        let image = NSImage(
            cgImage: decoded.cgImage,
            size: NSSize(width: decoded.cgImage.width, height: decoded.cgImage.height)
        )
        thumbnailCache.setObject(image, forKey: key, cost: decoded.byteCost)
        return image
    }

    public func thumbnail(
        for item: EdgeStagingItem,
        maxPixelSize: Int = EdgeStagingShelfStore.defaultThumbnailMaxPixelSize
    ) async -> NSImage? {
        guard item.isImage, item.isReady else { return nil }
        let key = Self.thumbnailCacheKey(for: item.fileURL, maxPixelSize: maxPixelSize)
        if let cached = thumbnailCache.object(forKey: key) {
            return cached
        }
        let url = item.fileURL
        let decoded = await Task.detached(priority: .utility) {
            EdgeScreenshotShelfStore.decodeDownsampledCGImage(from: url, maxPixelSize: maxPixelSize)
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
        thumbnailCache.removeAllObjects()
    }

    // MARK: - Security & Sandbox Verification Helpers

    /// Verifies that `candidateURL` resolves strictly inside `item.webPreviewAccessDirectoryURL` (`<Staging>/<item-uuid>/`).
    /// Blocks `../` traversal, symlink escapes, and cross-item sibling folder reads.
    nonisolated public static func isURLWithinSandbox(
        _ candidateURL: URL,
        for item: EdgeStagingItem
    ) -> Bool {
        guard candidateURL.isFileURL else { return false }
        let sandboxPath = normalizeResolvedPath(item.webPreviewAccessDirectoryURL)
        let candidatePath = normalizeResolvedPath(candidateURL)
        return candidatePath == sandboxPath || candidatePath.hasPrefix(sandboxPath + "/")
    }

    /// Ensures any raw HTML snippet or document has `<meta charset="utf-8">` so `WKWebView` renders UTF-8 cleanly.
    nonisolated public static func materializeUTF8HTMLDocument(_ rawHTML: String, title: String) -> String {
        let trimmed = rawHTML.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasCharsetMeta = trimmed.range(
            of: #"<meta\b[^>]*\bcharset\s*="#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil
        let hasHTMLTag = trimmed.range(
            of: #"<html\b[^>]*>"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil

        if hasHTMLTag {
            if hasCharsetMeta {
                return trimmed
            }
            if let headMatch = trimmed.range(
                of: #"<head\b[^>]*>"#,
                options: [.regularExpression, .caseInsensitive]
            ) {
                var result = trimmed
                result.insert(contentsOf: "\n<meta charset=\"utf-8\">", at: headMatch.upperBound)
                return result
            }
            if let htmlMatch = trimmed.range(
                of: #"<html\b[^>]*>"#,
                options: [.regularExpression, .caseInsensitive]
            ) {
                var result = trimmed
                result.insert(contentsOf: "\n<head><meta charset=\"utf-8\"></head>", at: htmlMatch.upperBound)
                return result
            }
            return trimmed
        }

        let escapedTitle = title
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        return """
        <!DOCTYPE html>
        <html>
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(escapedTitle)</title>
        </head>
        <body>
        \(trimmed)
        </body>
        </html>
        """
    }

    // MARK: - Private Completion, Persistence & Helpers

    private func completeAsyncImport(
        itemID: UUID,
        finalURL: URL,
        siblingURL: URL?,
        kind: EdgeStagingItemKind,
        fileSizeBytes: Int64,
        dimensions: (width: Int, height: Int)?
    ) {
        guard let idx = items.firstIndex(where: { $0.id == itemID }) else { return }
        let leaf = finalURL.lastPathComponent
        items[idx].kind = kind
        items[idx].state = .ready
        items[idx].filename = leaf
        let stem = (leaf as NSString).deletingPathExtension
        items[idx].title = stem.isEmpty ? leaf : stem
        items[idx].fileURL = finalURL.standardizedFileURL
        items[idx].siblingAssetsDirectoryURL = siblingURL?.standardizedFileURL
        items[idx].fileSizeBytes = fileSizeBytes
        items[idx].pixelWidth = dimensions?.width
        items[idx].pixelHeight = dimensions?.height
        lastErrorMessage = nil
        lastStatusMessage = "已完成导入：\(leaf)"
        persistManifest()
        _ = enforceStorageQuota(now: Date())
    }

    private func failAsyncImport(itemID: UUID, message: String) {
        guard let idx = items.firstIndex(where: { $0.id == itemID }) else { return }
        items[idx].state = .failed(message)
        lastErrorMessage = message
        persistManifest()
    }

    private func insertOrUpdateItem(_ item: EdgeStagingItem) {
        if let idx = items.firstIndex(where: { $0.id == item.id }) {
            items[idx] = item
        } else {
            items.insert(item, at: 0)
        }
    }

    private func isCurrentSandbox(_ item: EdgeStagingItem) -> Bool {
        item.sandboxDirectoryURL.standardizedFileURL.path == paths.stagingItemDirectory(for: item.id).path
    }

    private func enforceStorageQuota(now: Date) -> Int {
        guard (try? paths.validateMediaStorage()) != nil else { return 0 }
        var total = items.reduce(Int64(0)) { $0 + $1.fileSizeBytes }
        guard total > maxTotalStorageBytes else { return 0 }

        var evicted = 0
        // Evict oldest unlocked, non-pinned, non-importing items first
        let candidates = items
            .filter { isCurrentSandbox($0) && !$0.isPinned && $0.state != .importing && !isDragLocked($0.id, now: now) }
            .sorted { $0.createdAt < $1.createdAt }

        var evictedIDs: Set<UUID> = []
        for candidate in candidates where total > maxTotalStorageBytes {
            evictThumbnail(for: candidate.fileURL)
            try? FileManager.default.removeItem(at: candidate.sandboxDirectoryURL)
            total -= candidate.fileSizeBytes
            evictedIDs.insert(candidate.id)
            evicted += 1
        }
        if !evictedIDs.isEmpty {
            items.removeAll { evictedIDs.contains($0.id) }
            persistManifest()
        }
        return evicted
    }

    private func ensureStagingDirectoryExists() throws {
        try paths.ensureMediaDirectory(paths.stagingDirectory)
    }

    private var manifestURL: URL {
        paths.baseURL.appendingPathComponent("Staging", isDirectory: true).appendingPathComponent(Self.manifestFilename, isDirectory: false)
    }

    private var locationObserver: AnyCancellable?

    private func loadPersistedItems() {
        let fm = FileManager.default
        guard fm.fileExists(atPath: manifestURL.path),
              let data = try? Data(contentsOf: manifestURL) else {
            return
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let decoded = try? decoder.decode([EdgeStagingItem].self, from: data) else {
            return
        }
        // Keep only items whose sandboxed payload still exists on disk (drop crashed `.importing` ghosts).
        items = decoded.filter { item in
            item.state == .ready && (paths.hasMediaLocation || fm.fileExists(atPath: item.fileURL.path))
        }
    }

    private func persistManifest() {
        do {
            try FileManager.default.createDirectory(at: manifestURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(items)
            try data.write(to: manifestURL, options: .atomic)
        } catch {
            // Best-effort persistence; files remain safely in `<Staging>/<uuid>/`.
        }
    }

    private func evictThumbnail(for url: URL) {
        let key = Self.thumbnailCacheKey(for: url, maxPixelSize: Self.defaultThumbnailMaxPixelSize)
        thumbnailCache.removeObject(forKey: key)
    }

    nonisolated private static func thumbnailCacheKey(for url: URL, maxPixelSize: Int) -> NSString {
        "\(url.standardizedFileURL.path)#\(maxPixelSize)" as NSString
    }

    nonisolated private static func normalizeResolvedPath(_ url: URL) -> String {
        var path = url.standardizedFileURL.resolvingSymlinksInPath().path
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        return path
    }

    nonisolated private static func isDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    nonisolated private static func classifyFileURL(_ url: URL) -> EdgeStagingItemKind {
        if isDirectory(url) {
            return .file
        }
        return classifyFilename(url.lastPathComponent, fallbackTypes: [])
    }

    nonisolated private static func classifyFilename(_ filename: String, fallbackTypes: [String]) -> EdgeStagingItemKind {
        let ext = (filename as NSString).pathExtension.lowercased()
        if EdgeScreenshotShelfStore.supportedExtensions.contains(ext) || EdgeAppDropStaging.isImageExtension(ext) {
            return .image
        }
        if ext == "html" || ext == "htm" {
            return .html
        }
        for rawType in fallbackTypes {
            let lower = rawType.lowercased()
            if lower.contains("html") {
                return .html
            }
            if EdgeDropPayloadDescriptor.isImageUTIOrExtension(lower) {
                return .image
            }
        }
        return .file
    }

    nonisolated private static func findSiblingHTMLAssetsDirectory(for htmlFileURL: URL) -> URL? {
        let parent = htmlFileURL.deletingLastPathComponent()
        let stem = htmlFileURL.deletingPathExtension().lastPathComponent
        guard !stem.isEmpty else { return nil }
        let fm = FileManager.default
        for suffix in ["_files", ".files"] {
            let candidate = parent.appendingPathComponent("\(stem)\(suffix)", isDirectory: true)
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: candidate.path, isDirectory: &isDir), isDir.boolValue {
                return candidate.standardizedFileURL
            }
        }
        return nil
    }

    nonisolated private static func measureItemSizeBytes(at url: URL, cap: Int64) -> Int64 {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue {
            let vals = try? url.resourceValues(forKeys: [.fileSizeKey])
            return Int64(vals?.fileSize ?? 0)
        }
        var total: Int64 = 0
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: []
        ) else {
            return 0
        }
        for case let fileURL as URL in enumerator {
            let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            if vals?.isRegularFile == true {
                total += Int64(vals?.fileSize ?? 0)
                if total >= cap {
                    return total
                }
            }
        }
        return total
    }

    nonisolated private static func preliminaryPromiseFilename(for receiver: NSFilePromiseReceiver) -> String {
        if let first = receiver.fileNames.first, !first.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return sanitizeLeafFilename(first)
        }
        if let firstType = receiver.fileTypes.first {
            if let utType = UTType(firstType), let ext = utType.preferredFilenameExtension {
                return "promised-\(timestampString(Date())).\(ext)"
            }
            if firstType.lowercased().contains("html") {
                return "promised-\(timestampString(Date())).html"
            }
        }
        return "promised-\(timestampString(Date())).dat"
    }

    nonisolated private static func sanitizeLeafFilename(_ raw: String) -> String {
        var cleaned = raw
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .replacingOccurrences(of: "\u{0000}", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix(".") {
            cleaned.removeFirst()
        }
        if cleaned.isEmpty {
            return "item-\(timestampString(Date()))"
        }
        return cleaned
    }

    nonisolated private static func timestampString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: date)
    }

    nonisolated private static func looksLikeRawHTMLDocument(_ text: String) -> Bool {
        let lower = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower.hasPrefix("<!doctype html") || lower.hasPrefix("<html")
    }

    nonisolated private static func deriveHTMLTitle(
        from html: String,
        suggestedTitle: String?,
        fallbackText: String?
    ) -> String {
        if let suggestedTitle, !suggestedTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return String(suggestedTitle.trimmingCharacters(in: .whitespacesAndNewlines).prefix(48))
        }
        if let regex = try? NSRegularExpression(pattern: #"<title\b[^>]*>([\s\S]*?)</title>"#, options: [.caseInsensitive]),
           let match = regex.firstMatch(in: html, options: [], range: NSRange(location: 0, length: (html as NSString).length)),
           match.range(at: 1).location != NSNotFound {
            let raw = (html as NSString).substring(with: match.range(at: 1))
                .components(separatedBy: .whitespacesAndNewlines)
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            if !raw.isEmpty {
                return String(raw.prefix(48))
            }
        }
        if let fallbackText, !fallbackText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let line = fallbackText.split(whereSeparator: \.isNewline).first.map(String.init) ?? fallbackText
            let clean = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty {
                return String(clean.prefix(40))
            }
        }
        return "html-snippet-\(timestampString(Date()))"
    }

    nonisolated private static func derivePlainTextTitle(from text: String, suggestedTitle: String?) -> String {
        if let suggestedTitle, !suggestedTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return String(suggestedTitle.trimmingCharacters(in: .whitespacesAndNewlines).prefix(48))
        }
        let firstLine = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        let collapsed = firstLine
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return collapsed.isEmpty ? "snippet-\(timestampString(Date()))" : String(collapsed.prefix(40))
    }

    nonisolated private static func extractPlainPreviewFromHTML(_ html: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"<[^>]+>"#, options: []) else {
            return nil
        }
        let stripped = regex.stringByReplacingMatches(
            in: html,
            options: [],
            range: NSRange(location: 0, length: (html as NSString).length),
            withTemplate: " "
        )
        let collapsed = stripped
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return collapsed.isEmpty ? nil : String(collapsed.prefix(240))
    }
}

// MARK: - 3. Outbound Native Drag Pasteboard Writer Builder

/// Constructs outbound `NSPasteboardWriting` objects for both Staging Shelf cards and permanent 工作台/文件 cards.
///
/// Verified macOS pasteboard invariant (see `.scratch/pasteboard-probe/probe.swift`):
/// - For on-disk file items (including `.html`), writes **PURE `[NSURL]` (`public.file-url`) ONLY** by default
///   so dragging back to WeChat sends an `.html` file bubble with the original filename (never dumps raw text),
///   and Finder/browser uploads work 100%.
/// - Only attaches `public.html` / `public.utf8-plain-text` when `optionKeyPressed == true` OR when dragging
///   a pure `.textSnippet` card.
public enum EdgeOutboundDragPayloadBuilder {
    public static func pasteboardWriters(
        for items: [EdgeStagingItem],
        optionKeyPressed: Bool = false
    ) -> [NSPasteboardWriting] {
        var writers: [NSPasteboardWriting] = []
        writers.reserveCapacity(items.count)

        for item in items where item.isReady {
            switch item.kind {
            case .textSnippet:
                let pbItem = NSPasteboardItem()
                let text = (try? String(contentsOf: item.fileURL, encoding: .utf8)) ?? item.textPreview ?? item.title
                pbItem.setString(text, forType: .string)
                writers.append(pbItem)

            case .html:
                if optionKeyPressed, let htmlString = try? String(contentsOf: item.fileURL, encoding: .utf8) {
                    let pbItem = NSPasteboardItem()
                    pbItem.setString(htmlString, forType: .html)
                    pbItem.setString(item.textPreview ?? htmlString, forType: .string)
                    writers.append(pbItem)
                } else if FileManager.default.fileExists(atPath: item.fileURL.path) {
                    // PURE NSURL -> ONLY `public.file-url` (no `public.html` or `NSStringPboardType`)
                    writers.append(item.fileURL.standardizedFileURL as NSURL)
                }

            case .image, .file:
                if FileManager.default.fileExists(atPath: item.fileURL.path) {
                    writers.append(item.fileURL.standardizedFileURL as NSURL)
                }
            }
        }

        return writers
    }

    public static func pasteboardWriters(
        for pinnedItems: [EdgePinnedItem],
        optionKeyPressed: Bool = false
    ) -> [NSPasteboardWriting] {
        var writers: [NSPasteboardWriting] = []
        writers.reserveCapacity(pinnedItems.count)

        for item in pinnedItems {
            switch item.kind {
            case .localHTML:
                let fileURL = resolvePinnedFileURL(for: item)
                if optionKeyPressed,
                   let fileURL,
                   let htmlString = try? String(contentsOf: fileURL, encoding: .utf8) {
                    let pbItem = NSPasteboardItem()
                    pbItem.setString(htmlString, forType: .html)
                    pbItem.setString(htmlString, forType: .string)
                    writers.append(pbItem)
                } else if let fileURL {
                    // PURE NSURL -> WeChat sends `.html` file bubble with original filename
                    writers.append(fileURL as NSURL)
                }

            case .fileLink, .folderLink, .application:
                if let fileURL = resolvePinnedFileURL(for: item) {
                    writers.append(fileURL as NSURL)
                }

            case .webURL:
                if let webURL = URL(string: item.target) {
                    if optionKeyPressed {
                        let pbItem = NSPasteboardItem()
                        pbItem.setString(webURL.absoluteString, forType: .string)
                        writers.append(pbItem)
                    } else {
                        writers.append(webURL as NSURL)
                    }
                }

            case .textSnippet, .cliAgent:
                let pbItem = NSPasteboardItem()
                pbItem.setString(item.target, forType: .string)
                writers.append(pbItem)
            }
        }

        return writers
    }

    public static func resolvePinnedFileURL(for item: EdgePinnedItem) -> URL? {
        let fm = FileManager.default
        let targetURL = URL(fileURLWithPath: item.target).standardizedFileURL
        if fm.fileExists(atPath: targetURL.path) {
            return targetURL
        }
        if let symlink = item.managedSymlinkPath, !symlink.isEmpty {
            let linkURL = URL(fileURLWithPath: symlink).standardizedFileURL
            let resolved = linkURL.resolvingSymlinksInPath().standardizedFileURL
            if fm.fileExists(atPath: resolved.path) {
                return resolved
            }
            if fm.fileExists(atPath: linkURL.path) {
                return linkURL
            }
        }
        return nil
    }
}
