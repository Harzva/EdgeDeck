import AppKit
import Combine
import CoreGraphics
import Foundation
import ImageIO
import QuickLookThumbnailing

// MARK: - Public Folder Cover Contract

public enum EdgeFolderSemanticKind: Equatable, Sendable {
    case empty
    case subfoldersOnly(count: Int)
    case documents(extensions: [String])
    case cloudPlaceholder
    case remoteVolume
    case brokenLink
    case mixed
}

public struct EdgeFolderCoverDigest: Equatable, Sendable {
    public let resolvedPath: String
    public let itemCount: Int
    public let isCountCapped: Bool
    public let subfolderCount: Int
    public let previewPaths: [String]
    public let directoryMtime: TimeInterval
    public let previewMtimes: [TimeInterval]
    public let semanticKind: EdgeFolderSemanticKind
    public let summaryLabel: String

    public var badgeCountText: String {
        isCountCapped ? "99+" : "\(itemCount)"
    }

    public init(
        resolvedPath: String,
        itemCount: Int,
        isCountCapped: Bool,
        subfolderCount: Int,
        previewPaths: [String],
        directoryMtime: TimeInterval,
        previewMtimes: [TimeInterval],
        semanticKind: EdgeFolderSemanticKind,
        summaryLabel: String
    ) {
        self.resolvedPath = resolvedPath
        self.itemCount = min(max(itemCount, 0), EdgeFolderCoverStore.maxEnumeratedItems)
        self.isCountCapped = isCountCapped
        self.subfolderCount = max(subfolderCount, 0)
        self.previewPaths = previewPaths
        self.directoryMtime = directoryMtime
        self.previewMtimes = previewMtimes
        self.semanticKind = semanticKind
        self.summaryLabel = summaryLabel
    }

    internal var cacheSignature: String {
        let previewPart = zip(previewPaths, previewMtimes)
            .map { "\($0.0)@\($0.1)" }
            .joined(separator: "|")
        return "\(resolvedPath)#\(directoryMtime)#\(itemCount)#\(isCountCapped)#\(previewPart)"
    }

    internal static func brokenLink(resolvedPath: String) -> EdgeFolderCoverDigest {
        EdgeFolderCoverDigest(
            resolvedPath: resolvedPath,
            itemCount: 0,
            isCountCapped: false,
            subfolderCount: 0,
            previewPaths: [],
            directoryMtime: 0,
            previewMtimes: [],
            semanticKind: .brokenLink,
            summaryLabel: "目录已失效"
        )
    }

    internal static func remoteVolume(
        resolvedPath: String,
        directoryMtime: TimeInterval
    ) -> EdgeFolderCoverDigest {
        EdgeFolderCoverDigest(
            resolvedPath: resolvedPath,
            itemCount: 0,
            isCountCapped: false,
            subfolderCount: 0,
            previewPaths: [],
            directoryMtime: directoryMtime,
            previewMtimes: [],
            semanticKind: .remoteVolume,
            summaryLabel: "网络卷"
        )
    }
}

public struct EdgeFolderCoverSnapshot: @unchecked Sendable {
    public let digest: EdgeFolderCoverDigest
    public let thumbnails: [NSImage]

    public var isVisualMediaMode: Bool {
        !thumbnails.isEmpty
    }

    public init(digest: EdgeFolderCoverDigest, thumbnails: [NSImage]) {
        self.digest = digest
        self.thumbnails = thumbnails
    }
}

// MARK: - Internal Caching & Concurrency Support

private final class EdgeFolderBitmapCacheEntry: NSObject {
    let signature: String
    let images: [NSImage]
    let totalByteCost: Int

    init(signature: String, images: [NSImage], totalByteCost: Int) {
        self.signature = signature
        self.images = images
        self.totalByteCost = max(1, totalByteCost)
        super.init()
    }
}

private struct EdgeDecodedCPUBitmap: Sendable {
    let cgImage: CGImage
    let byteCost: Int
}

private struct EdgeFolderPipelineResult: Sendable {
    let digest: EdgeFolderCoverDigest
    let bitmaps: [EdgeDecodedCPUBitmap]
}

private struct EdgeVisualMediaCandidate: Sendable {
    let url: URL
    let path: String
    let fileName: String
    let mtime: TimeInterval
    let isImage: Bool
}

private enum EdgeFolderValidationState: Sendable {
    case valid(needsBitmapDecode: Bool)
    case stale
}

/// Global async concurrency limiter capping active QuickLook thumbnail generations to `<= 2`.
private actor EdgeQuickLookConcurrencyLimiter {
    static let shared = EdgeQuickLookConcurrencyLimiter(maxConcurrent: 2)

    private let maxConcurrent: Int
    private var activeCount: Int = 0
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Bool, Never>)] = []

    init(maxConcurrent: Int) {
        self.maxConcurrent = max(1, maxConcurrent)
    }

    func acquire() async -> Bool {
        if Task.isCancelled {
            return false
        }
        if activeCount < maxConcurrent {
            activeCount += 1
            return true
        }
        let waiterID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: false)
                } else {
                    waiters.append((id: waiterID, continuation: continuation))
                }
            }
        } onCancel: {
            Task {
                await self.cancelWaiter(id: waiterID)
            }
        }
    }

    private func cancelWaiter(id: UUID) {
        if let idx = waiters.firstIndex(where: { $0.id == id }) {
            let waiter = waiters.remove(at: idx)
            waiter.continuation.resume(returning: false)
        }
    }

    func release() {
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.continuation.resume(returning: true)
        } else {
            activeCount = max(0, activeCount - 1)
        }
    }
}

private final class EdgeQLRequestCanceller: @unchecked Sendable {
    private let lock = NSLock()
    private let request: QLThumbnailGenerator.Request
    private var continuation: CheckedContinuation<EdgeDecodedCPUBitmap?, Never>?
    private var isCancelled = false

    init(request: QLThumbnailGenerator.Request) {
        self.request = request
    }

    func start(
        continuation: CheckedContinuation<EdgeDecodedCPUBitmap?, Never>,
        maxPixelSize: Int
    ) {
        lock.lock()
        if isCancelled {
            lock.unlock()
            continuation.resume(returning: nil)
            return
        }
        self.continuation = continuation
        let req = request
        lock.unlock()

        QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { [weak self] representation, _ in
            guard let self else { return }
            let materialized: EdgeDecodedCPUBitmap? = autoreleasepool {
                guard let representation else { return nil }
                // Immediately copy into a pure CPU sRGB CGContext bitmap and release representation
                // so IOSurface-backed QuickLook buffers never escape into the cache.
                return EdgeFolderCoverStore.materializeCPUsRGBBitmap(
                    from: representation.cgImage,
                    maxPixelSize: maxPixelSize
                )
            }
            self.finishOnce(with: materialized)
        }
    }

    func cancel() {
        lock.lock()
        isCancelled = true
        let req = request
        let pending = continuation
        continuation = nil
        lock.unlock()

        QLThumbnailGenerator.shared.cancel(req)
        pending?.resume(returning: nil)
    }

    private func finishOnce(with value: EdgeDecodedCPUBitmap?) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(returning: value)
    }
}

// MARK: - Bounded On-Demand Folder Cover Store

/// Bounded, event-free, on-demand folder cover sampling and thumbnail caching pipeline.
/// - Streams at most 100 direct children with hidden/package/subdirectory skipping.
/// - Keeps bitmaps strictly under a 3 MB CPU sRGB `NSCache` budget and reclaims immediately
///   when `EdgeMemoryRegistry` triggers idle memory cleanup.
@MainActor
public final class EdgeFolderCoverStore: ObservableObject {
    public static let shared = EdgeFolderCoverStore()

    nonisolated public static let maxEnumeratedItems: Int = 100
    nonisolated public static let maxPreviewCount: Int = 3
    nonisolated public static let maxThumbnailPixelSize: Int = 96
    nonisolated public static let maxLocalImageFileBytes: Int64 = 30 * 1024 * 1024
    nonisolated public static let bitmapCacheCostLimitBytes: Int = 3 * 1024 * 1024
    nonisolated public static let bitmapCacheCountLimit: Int = 48
    nonisolated public static let maxRetainedDigestCount: Int = 256
    nonisolated public static let quickLookTimeoutNanoseconds: UInt64 = 150_000_000

    nonisolated public static let localImageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "webp", "heic", "heif", "gif", "tiff", "tif", "bmp", "avif",
    ]
    nonisolated public static let quickLookMediaExtensions: Set<String> = [
        "mp4", "mov", "m4v", "webm", "pdf",
    ]

    private let bitmapCache = NSCache<NSString, EdgeFolderBitmapCacheEntry>()
    private var digestsByPath: [String: EdgeFolderCoverDigest] = [:]
    private var inFlightTasks: [String: (id: UUID, task: Task<EdgeFolderCoverSnapshot, Never>)] = [:]
    private let reclaimID = UUID()

    internal var bitmapCacheTotalCostLimit: Int {
        bitmapCache.totalCostLimit
    }

    public init(memoryRegistry: EdgeMemoryRegistry = .shared) {
        bitmapCache.name = "io.edgedeck.dock.foldercovers"
        bitmapCache.countLimit = Self.bitmapCacheCountLimit
        bitmapCache.totalCostLimit = Self.bitmapCacheCostLimitBytes

        memoryRegistry.registerReclaimHandler(id: reclaimID) { [weak self] in
            self?.cancelAllInFlight()
            self?.purgeBitmaps()
        }
    }

    public func cachedSnapshot(for folderPath: String) -> EdgeFolderCoverSnapshot? {
        let key = Self.normalizePathKey(folderPath)
        guard !key.isEmpty, let digest = digestsByPath[key] else {
            return nil
        }
        if let entry = bitmapCache.object(forKey: key as NSString),
           entry.signature == digest.cacheSignature {
            return EdgeFolderCoverSnapshot(digest: digest, thumbnails: entry.images)
        }
        return EdgeFolderCoverSnapshot(digest: digest, thumbnails: [])
    }

    public func loadCover(for folderPath: String) async -> EdgeFolderCoverSnapshot {
        let key = Self.normalizePathKey(folderPath)
        guard !key.isEmpty else {
            return EdgeFolderCoverSnapshot(
                digest: EdgeFolderCoverDigest.brokenLink(resolvedPath: ""),
                thumbnails: []
            )
        }

        if let existing = inFlightTasks[key] {
            return await existing.task.value
        }

        let existingDigest = digestsByPath[key]
        let cachedEntry = bitmapCache.object(forKey: key as NSString)
        let hasValidCachedBitmaps: Bool = {
            guard let existingDigest,
                  !existingDigest.previewPaths.isEmpty,
                  let cachedEntry,
                  cachedEntry.signature == existingDigest.cacheSignature,
                  !cachedEntry.images.isEmpty else {
                return false
            }
            return true
        }()

        let taskID = UUID()
        let rawPath = folderPath
        let worker = Task<EdgeFolderCoverSnapshot, Never> { @MainActor [weak self] in
            defer {
                if let self, self.inFlightTasks[key]?.id == taskID {
                    self.inFlightTasks.removeValue(forKey: key)
                }
            }

            // Fast-path freshness check against current directory + preview file mtimes.
            if let existingDigest {
                let validation = await Task.detached(priority: .utility) {
                    Self.validateCachedDigest(
                        inputPath: rawPath,
                        cachedDigest: existingDigest,
                        hasBitmapsInCache: hasValidCachedBitmaps
                    )
                }.value

                if Task.isCancelled {
                    return self?.cachedSnapshot(for: rawPath)
                        ?? EdgeFolderCoverSnapshot(digest: existingDigest, thumbnails: [])
                }

                switch validation {
                case .valid(let needsBitmapDecode):
                    if !needsBitmapDecode {
                        if let cachedEntry, cachedEntry.signature == existingDigest.cacheSignature {
                            return EdgeFolderCoverSnapshot(
                                digest: existingDigest,
                                thumbnails: cachedEntry.images
                            )
                        }
                        return EdgeFolderCoverSnapshot(digest: existingDigest, thumbnails: [])
                    }
                    // Digest is still fresh, only purged bitmaps need re-decoding.
                    let decoded = await Task.detached(priority: .utility) {
                        await Self.decodePreviewsForDigest(existingDigest)
                    }.value

                    if Task.isCancelled {
                        return self?.cachedSnapshot(for: rawPath)
                            ?? EdgeFolderCoverSnapshot(digest: existingDigest, thumbnails: [])
                    }

                    guard let self else {
                        return Self.buildSnapshot(from: decoded)
                    }
                    return self.storeAndBuildSnapshot(decoded, forKey: key)

                case .stale:
                    break
                }
            }

            // Full bounded streaming scan + up to 3 visual thumbnails decode off main thread.
            let pipelineResult = await Task.detached(priority: .utility) {
                await Self.scanAndDecodeFolder(at: rawPath)
            }.value

            if Task.isCancelled {
                if let self, let fallback = self.cachedSnapshot(for: rawPath) {
                    return fallback
                }
                return EdgeFolderCoverSnapshot(digest: pipelineResult.digest, thumbnails: [])
            }

            guard let self else {
                return Self.buildSnapshot(from: pipelineResult)
            }
            return self.storeAndBuildSnapshot(pipelineResult, forKey: key)
        }

        inFlightTasks[key] = (id: taskID, task: worker)
        return await worker.value
    }

    public func cancelAllInFlight() {
        let active = inFlightTasks.values
        inFlightTasks.removeAll(keepingCapacity: false)
        for entry in active {
            entry.task.cancel()
        }
    }

    public func purgeBitmaps() {
        bitmapCache.removeAllObjects()
    }

    // MARK: - MainActor Storage Helpers

    private func storeAndBuildSnapshot(
        _ result: EdgeFolderPipelineResult,
        forKey key: String
    ) -> EdgeFolderCoverSnapshot {
        if digestsByPath.count >= Self.maxRetainedDigestCount && digestsByPath[key] == nil {
            digestsByPath.removeAll(keepingCapacity: true)
        }
        digestsByPath[key] = result.digest

        let snapshot = Self.buildSnapshot(from: result)
        if !snapshot.thumbnails.isEmpty {
            let totalCost = result.bitmaps.reduce(0) { $0 + $1.byteCost }
            let cacheEntry = EdgeFolderBitmapCacheEntry(
                signature: result.digest.cacheSignature,
                images: snapshot.thumbnails,
                totalByteCost: totalCost
            )
            bitmapCache.setObject(cacheEntry, forKey: key as NSString, cost: cacheEntry.totalByteCost)
        } else {
            bitmapCache.removeObject(forKey: key as NSString)
        }
        return snapshot
    }

    private static func buildSnapshot(from result: EdgeFolderPipelineResult) -> EdgeFolderCoverSnapshot {
        let images: [NSImage] = result.bitmaps.map { bitmap in
            NSImage(
                cgImage: bitmap.cgImage,
                size: NSSize(width: bitmap.cgImage.width, height: bitmap.cgImage.height)
            )
        }
        return EdgeFolderCoverSnapshot(digest: result.digest, thumbnails: images)
    }

    nonisolated internal static func normalizePathKey(_ rawPath: String) -> String {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        var standardized = URL(fileURLWithPath: trimmed).standardizedFileURL.path
        while standardized.count > 1 && standardized.hasSuffix("/") {
            standardized.removeLast()
        }
        return standardized
    }

    // MARK: - Background Freshness Check

    nonisolated private static func validateCachedDigest(
        inputPath: String,
        cachedDigest: EdgeFolderCoverDigest,
        hasBitmapsInCache: Bool
    ) -> EdgeFolderValidationState {
        let trimmed = inputPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return cachedDigest.semanticKind == .brokenLink ? .valid(needsBitmapDecode: false) : .stale
        }

        let resolvedURL = URL(fileURLWithPath: trimmed)
            .standardizedFileURL
            .resolvingSymlinksInPath()
            .standardizedFileURL

        var isDir: ObjCBool = false
        let existsAsDir = FileManager.default.fileExists(atPath: resolvedURL.path, isDirectory: &isDir) && isDir.boolValue

        if !existsAsDir {
            if cachedDigest.semanticKind == .brokenLink && cachedDigest.resolvedPath == resolvedURL.path {
                return .valid(needsBitmapDecode: false)
            }
            return .stale
        }

        guard cachedDigest.semanticKind != .brokenLink,
              cachedDigest.resolvedPath == resolvedURL.path else {
            return .stale
        }

        let folderValues = try? resolvedURL.resourceValues(forKeys: [
            .volumeIsLocalKey,
            .contentModificationDateKey,
        ])
        if folderValues?.volumeIsLocal == false {
            return cachedDigest.semanticKind == .remoteVolume ? .valid(needsBitmapDecode: false) : .stale
        }
        if cachedDigest.semanticKind == .remoteVolume {
            return .stale
        }

        let currentDirMtime = folderValues?.contentModificationDate?.timeIntervalSince1970 ?? 0
        guard currentDirMtime == cachedDigest.directoryMtime else {
            return .stale
        }

        guard cachedDigest.previewPaths.count == cachedDigest.previewMtimes.count else {
            return .stale
        }

        for (previewPath, expectedMtime) in zip(cachedDigest.previewPaths, cachedDigest.previewMtimes) {
            let fileURL = URL(fileURLWithPath: previewPath)
            guard FileManager.default.fileExists(atPath: previewPath),
                  let values = try? fileURL.resourceValues(forKeys: [.contentModificationDateKey]),
                  let currentMtime = values.contentModificationDate?.timeIntervalSince1970,
                  currentMtime == expectedMtime else {
                return .stale
            }
        }

        if cachedDigest.previewPaths.isEmpty {
            return .valid(needsBitmapDecode: false)
        }
        return .valid(needsBitmapDecode: !hasBitmapsInCache)
    }

    // MARK: - Bounded Streaming Folder Scan & Decode Pipeline

    nonisolated private static func scanAndDecodeFolder(at rawPath: String) async -> EdgeFolderPipelineResult {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return EdgeFolderPipelineResult(
                digest: EdgeFolderCoverDigest.brokenLink(resolvedPath: ""),
                bitmaps: []
            )
        }

        let resolvedURL = URL(fileURLWithPath: trimmed)
            .standardizedFileURL
            .resolvingSymlinksInPath()
            .standardizedFileURL

        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolvedURL.path, isDirectory: &isDir),
              isDir.boolValue else {
            return EdgeFolderPipelineResult(
                digest: EdgeFolderCoverDigest.brokenLink(resolvedPath: resolvedURL.path),
                bitmaps: []
            )
        }

        let folderValues = try? resolvedURL.resourceValues(forKeys: [
            .volumeIsLocalKey,
            .contentModificationDateKey,
        ])
        let directoryMtime = folderValues?.contentModificationDate?.timeIntervalSince1970 ?? 0

        if folderValues?.volumeIsLocal == false {
            return EdgeFolderPipelineResult(
                digest: EdgeFolderCoverDigest.remoteVolume(
                    resolvedPath: resolvedURL.path,
                    directoryMtime: directoryMtime
                ),
                bitmaps: []
            )
        }

        // Only prefetch attributes needed for every entry. File size, mtime,
        // package status and iCloud download status are conditional queries.
        // This keeps text-only folders on the bounded metadata-only fast path.
        let resourceKeys: [URLResourceKey] = [.isDirectoryKey, .isUbiquitousItemKey]
        let keySet = Set(resourceKeys)
        let mediaKeys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]

        guard let enumerator = FileManager.default.enumerator(
            at: resolvedURL,
            includingPropertiesForKeys: resourceKeys,
            options: [.skipsSubdirectoryDescendants, .skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            return EdgeFolderPipelineResult(
                digest: EdgeFolderCoverDigest.brokenLink(resolvedPath: resolvedURL.path),
                bitmaps: []
            )
        }

        var rawCount = 0
        var isCountCapped = false
        var subfolderCount = 0
        var localFileCount = 0
        var cloudPlaceholderCount = 0
        var localImageCount = 0
        var localQuickLookMediaCount = 0
        var extensionCounts: [String: Int] = [:]
        var imageCandidates: [EdgeVisualMediaCandidate] = []
        var secondaryMediaCandidates: [EdgeVisualMediaCandidate] = []

        while let entry = enumerator.nextObject() as? URL {
            if Task.isCancelled {
                break
            }
            rawCount += 1
            if rawCount > maxEnumeratedItems {
                isCountCapped = true
                break
            }

            let values = try? entry.resourceValues(forKeys: keySet)
            let ext = entry.pathExtension.lowercased()

            // iCloud placeholder guard: never read bytes or invoke QuickLook for undownloaded items.
            let isUndownloadedCloudItem: Bool = {
                if ext == "icloud" {
                    return true
                }
                if values?.isUbiquitousItem == true {
                    let cloud = try? entry.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey])
                    return cloud?.ubiquitousItemDownloadingStatus != .current
                }
                return false
            }()

            if isUndownloadedCloudItem {
                cloudPlaceholderCount += 1
                continue
            }

            let isSubfolder = values?.isDirectory == true
                && (try? entry.resourceValues(forKeys: [.isPackageKey]).isPackage) != true
            if isSubfolder {
                subfolderCount += 1
                continue
            }

            localFileCount += 1
            if !ext.isEmpty {
                extensionCounts[".\(ext)", default: 0] += 1
            }

            if localImageExtensions.contains(ext) {
                localImageCount += 1
                let media = try? entry.resourceValues(forKeys: mediaKeys)
                let fileSize = Int64(media?.fileSize ?? 0)
                if fileSize > 0 && fileSize < maxLocalImageFileBytes {
                    let standardized = entry.standardizedFileURL
                    imageCandidates.append(
                        EdgeVisualMediaCandidate(
                            url: standardized,
                            path: standardized.path,
                            fileName: entry.lastPathComponent,
                            mtime: media?.contentModificationDate?.timeIntervalSince1970 ?? 0,
                            isImage: true
                        )
                    )
                }
            } else if quickLookMediaExtensions.contains(ext) {
                localQuickLookMediaCount += 1
                let media = try? entry.resourceValues(forKeys: mediaKeys)
                let fileSize = Int64(media?.fileSize ?? 0)
                if fileSize > 0 {
                    let standardized = entry.standardizedFileURL
                    secondaryMediaCandidates.append(
                        EdgeVisualMediaCandidate(
                            url: standardized,
                            path: standardized.path,
                            fileName: entry.lastPathComponent,
                            mtime: media?.contentModificationDate?.timeIntervalSince1970 ?? 0,
                            isImage: false
                        )
                    )
                }
            }
        }

        let itemCount = min(rawCount, maxEnumeratedItems)

        // Sort candidates deterministically: recency descending, filename ascending.
        let sortCandidates: (EdgeVisualMediaCandidate, EdgeVisualMediaCandidate) -> Bool = { lhs, rhs in
            if lhs.mtime != rhs.mtime {
                return lhs.mtime > rhs.mtime
            }
            return lhs.fileName.localizedStandardCompare(rhs.fileName) == .orderedAscending
        }
        imageCandidates.sort(by: sortCandidates)
        secondaryMediaCandidates.sort(by: sortCandidates)

        // Priority: local downloaded images strictly before local videos/PDFs.
        let orderedCandidates = Array(imageCandidates.prefix(6)) + Array(secondaryMediaCandidates.prefix(4))

        var decodedBitmaps: [EdgeDecodedCPUBitmap] = []
        var selectedPaths: [String] = []
        var selectedMtimes: [TimeInterval] = []

        for candidate in orderedCandidates {
            if Task.isCancelled || decodedBitmaps.count >= maxPreviewCount {
                break
            }
            let decoded: EdgeDecodedCPUBitmap?
            if candidate.isImage {
                decoded = decodeLocalImageThumbnail(at: candidate.url, maxPixelSize: maxThumbnailPixelSize)
            } else {
                decoded = await decodeQuickLookThumbnail(at: candidate.url, maxPixelSize: maxThumbnailPixelSize)
            }
            if let decoded {
                decodedBitmaps.append(decoded)
                selectedPaths.append(candidate.path)
                selectedMtimes.append(candidate.mtime)
            }
        }

        let topExtensions = extensionCounts
            .sorted { lhs, rhs in
                if lhs.value != rhs.value {
                    return lhs.value > rhs.value
                }
                return lhs.key < rhs.key
            }
            .prefix(2)
            .map(\.key)

        let (semanticKind, summaryLabel) = classifyFolderSemantics(
            itemCount: itemCount,
            isCountCapped: isCountCapped,
            subfolderCount: subfolderCount,
            localFileCount: localFileCount,
            cloudPlaceholderCount: cloudPlaceholderCount,
            localImageCount: localImageCount,
            localQuickLookMediaCount: localQuickLookMediaCount,
            decodedThumbnailCount: decodedBitmaps.count,
            topExtensions: topExtensions
        )

        let digest = EdgeFolderCoverDigest(
            resolvedPath: resolvedURL.path,
            itemCount: itemCount,
            isCountCapped: isCountCapped,
            subfolderCount: subfolderCount,
            previewPaths: selectedPaths,
            directoryMtime: directoryMtime,
            previewMtimes: selectedMtimes,
            semanticKind: semanticKind,
            summaryLabel: summaryLabel
        )

        return EdgeFolderPipelineResult(digest: digest, bitmaps: decodedBitmaps)
    }

    nonisolated private static func decodePreviewsForDigest(
        _ digest: EdgeFolderCoverDigest
    ) async -> EdgeFolderPipelineResult {
        var decodedBitmaps: [EdgeDecodedCPUBitmap] = []
        for path in digest.previewPaths.prefix(maxPreviewCount) {
            if Task.isCancelled {
                break
            }
            let url = URL(fileURLWithPath: path)
            let ext = url.pathExtension.lowercased()
            let decoded: EdgeDecodedCPUBitmap?
            if localImageExtensions.contains(ext) {
                decoded = decodeLocalImageThumbnail(at: url, maxPixelSize: maxThumbnailPixelSize)
            } else if quickLookMediaExtensions.contains(ext) {
                decoded = await decodeQuickLookThumbnail(at: url, maxPixelSize: maxThumbnailPixelSize)
            } else {
                decoded = nil
            }
            if let decoded {
                decodedBitmaps.append(decoded)
            }
        }
        return EdgeFolderPipelineResult(digest: digest, bitmaps: decodedBitmaps)
    }

    // MARK: - Semantic Classification & Summary Copy

    nonisolated internal static func classifyFolderSemantics(
        itemCount: Int,
        isCountCapped: Bool,
        subfolderCount: Int,
        localFileCount: Int,
        cloudPlaceholderCount: Int,
        localImageCount: Int,
        localQuickLookMediaCount: Int,
        decodedThumbnailCount: Int,
        topExtensions: [String]
    ) -> (EdgeFolderSemanticKind, String) {
        if itemCount == 0 {
            return (.empty, "空目录")
        }

        let countText = isCountCapped ? "99+" : "\(itemCount)"

        if localFileCount == 0 && subfolderCount == 0 && cloudPlaceholderCount > 0 {
            return (.cloudPlaceholder, "iCloud 云端")
        }

        if localFileCount == 0 && cloudPlaceholderCount == 0 && subfolderCount > 0 {
            let label = isCountCapped ? "99+ 个子目录" : "\(subfolderCount) 个子目录"
            return (.subfoldersOnly(count: subfolderCount), label)
        }

        let visualMediaCount = localImageCount + localQuickLookMediaCount

        // Pure non-media document/code folder (or document-only folder whose previews did not produce bitmaps).
        if subfolderCount == 0 && cloudPlaceholderCount == 0 && localImageCount == 0 && decodedThumbnailCount == 0 {
            let label: String
            if topExtensions.isEmpty {
                label = "\(countText) 项文件"
            } else {
                label = "\(countText) 项 · \(topExtensions.joined(separator: " / "))"
            }
            return (.documents(extensions: topExtensions), label)
        }

        // Pure image folder summary.
        if subfolderCount == 0 && cloudPlaceholderCount == 0 && localImageCount == localFileCount && localImageCount > 0 {
            return (.mixed, "\(countText) 张图片")
        }

        // Pure visual media (images + videos/PDFs) folder summary.
        if subfolderCount == 0 && cloudPlaceholderCount == 0 && visualMediaCount == localFileCount && visualMediaCount > 0 {
            return (.mixed, "\(countText) 项媒体")
        }

        // Mixed folder (files + subfolders or mixed media + documents).
        if !topExtensions.isEmpty {
            return (.mixed, "\(countText) 项 · \(topExtensions.joined(separator: " / "))")
        }
        return (.mixed, "\(countText) 项")
    }

    // MARK: - Tier 1: Pure CPU sRGB ImageIO Thumbnail Decoding

    nonisolated private static func decodeLocalImageThumbnail(
        at url: URL,
        maxPixelSize: Int = maxThumbnailPixelSize
    ) -> EdgeDecodedCPUBitmap? {
        autoreleasepool {
            let clampedMax = max(16, min(maxPixelSize, maxThumbnailPixelSize))
            let sourceOptions: [CFString: Any] = [
                kCGImageSourceShouldCache: false,
            ]
            guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary),
                  CGImageSourceGetCount(source) > 0 else {
                return nil
            }

            let thumbOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: clampedMax,
                kCGImageSourceShouldCache: false,
            ]

            guard let rawThumb = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary),
                  rawThumb.width > 0,
                  rawThumb.height > 0 else {
                return nil
            }

            return materializeCPUsRGBBitmap(from: rawThumb, maxPixelSize: clampedMax)
        }
    }

    // MARK: - Tier 2: Bounded QuickLook Thumbnail Decoding (Videos / PDFs)

    nonisolated private static func decodeQuickLookThumbnail(
        at url: URL,
        maxPixelSize: Int = maxThumbnailPixelSize
    ) async -> EdgeDecodedCPUBitmap? {
        guard await EdgeQuickLookConcurrencyLimiter.shared.acquire() else {
            return nil
        }
        let result = await performBoundedQuickLookDecode(at: url, maxPixelSize: maxPixelSize)
        await EdgeQuickLookConcurrencyLimiter.shared.release()
        return result
    }

    nonisolated private static func performBoundedQuickLookDecode(
        at url: URL,
        maxPixelSize: Int
    ) async -> EdgeDecodedCPUBitmap? {
        let clampedMax = max(16, min(maxPixelSize, maxThumbnailPixelSize))
        let startNanos = DispatchTime.now().uptimeNanoseconds
        let deadlineNanos = startNanos &+ quickLookTimeoutNanoseconds

        if let lowQuality = await runSingleQuickLookAttempt(
            at: url,
            maxPixelSize: clampedMax,
            representationTypes: .lowQualityThumbnail,
            timeoutNanoseconds: quickLookTimeoutNanoseconds
        ) {
            return lowQuality
        }

        let nowNanos = DispatchTime.now().uptimeNanoseconds
        guard !Task.isCancelled, nowNanos < deadlineNanos else {
            return nil
        }
        let remainingNanos = deadlineNanos - nowNanos
        guard remainingNanos >= 20_000_000 else {
            return nil
        }

        return await runSingleQuickLookAttempt(
            at: url,
            maxPixelSize: clampedMax,
            representationTypes: .thumbnail,
            timeoutNanoseconds: remainingNanos
        )
    }

    nonisolated private static func runSingleQuickLookAttempt(
        at url: URL,
        maxPixelSize: Int,
        representationTypes: QLThumbnailGenerator.Request.RepresentationTypes,
        timeoutNanoseconds: UInt64
    ) async -> EdgeDecodedCPUBitmap? {
        await withTaskGroup(of: EdgeDecodedCPUBitmap?.self) { group in
            group.addTask(priority: .utility) {
                let request = QLThumbnailGenerator.Request(
                    fileAt: url,
                    size: CGSize(width: maxPixelSize, height: maxPixelSize),
                    scale: 1.0,
                    representationTypes: representationTypes
                )
                return await generateQuickLookCPUBitmap(for: request, maxPixelSize: maxPixelSize)
            }
            group.addTask(priority: .utility) {
                try? await Task.sleep(nanoseconds: timeoutNanoseconds)
                return nil
            }

            let firstResult = await group.next() ?? nil
            group.cancelAll()
            return firstResult
        }
    }

    nonisolated private static func generateQuickLookCPUBitmap(
        for request: QLThumbnailGenerator.Request,
        maxPixelSize: Int
    ) async -> EdgeDecodedCPUBitmap? {
        if Task.isCancelled {
            return nil
        }
        let canceller = EdgeQLRequestCanceller(request: request)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                canceller.start(continuation: continuation, maxPixelSize: maxPixelSize)
            }
        } onCancel: {
            canceller.cancel()
        }
    }

    // MARK: - Pure CPU sRGB Materialization

    nonisolated fileprivate static func materializeCPUsRGBBitmap(
        from sourceImage: CGImage,
        maxPixelSize: Int = maxThumbnailPixelSize
    ) -> EdgeDecodedCPUBitmap? {
        let srcW = sourceImage.width
        let srcH = sourceImage.height
        guard srcW > 0, srcH > 0 else { return nil }

        let clampedMax = max(16, min(maxPixelSize, maxThumbnailPixelSize))
        let longest = max(srcW, srcH)
        let targetW: Int
        let targetH: Int
        if longest > clampedMax {
            let scale = Double(clampedMax) / Double(longest)
            targetW = max(1, Int((Double(srcW) * scale).rounded()))
            targetH = max(1, Int((Double(srcH) * scale).rounded()))
        } else {
            targetW = srcW
            targetH = srcH
        }

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let context = CGContext(
            data: nil,
            width: targetW,
            height: targetH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        context.interpolationQuality = .high
        context.draw(sourceImage, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))

        guard let cpuCGImage = context.makeImage() else {
            return nil
        }
        let byteCost = max(1, cpuCGImage.bytesPerRow * cpuCGImage.height)
        return EdgeDecodedCPUBitmap(cgImage: cpuCGImage, byteCost: byteCost)
    }
}
