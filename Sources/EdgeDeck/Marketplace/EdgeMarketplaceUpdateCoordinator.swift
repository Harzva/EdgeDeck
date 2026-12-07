import EdgeDeckCore
import Foundation

public struct EdgeMarketplaceBatchUpdateFailure: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let errorDescription: String

    public init(id: String, name: String, errorDescription: String) {
        self.id = id
        self.name = name
        self.errorDescription = errorDescription
    }
}

public struct EdgeMarketplaceBatchUpdateReport: Equatable, Sendable {
    public let succeededIDs: [String]
    public let failed: [EdgeMarketplaceBatchUpdateFailure]
    public let needsManualTrustIDs: [String]

    public init(
        succeededIDs: [String],
        failed: [EdgeMarketplaceBatchUpdateFailure],
        needsManualTrustIDs: [String]
    ) {
        self.succeededIDs = succeededIDs
        self.failed = failed
        self.needsManualTrustIDs = needsManualTrustIDs
    }

    public var totalAttempted: Int {
        succeededIDs.count + failed.count
    }
}

/// Shared `@MainActor` coordinator managing event-driven marketplace update checks (ETag + 6h stale cooldown,
/// zero background polling timers), single-plugin atomic updates, and sequential batch Update-All workflows.
@MainActor
public final class EdgeMarketplaceUpdateCoordinator: ObservableObject {
    public static let shared = EdgeMarketplaceUpdateCoordinator()

    @Published public private(set) var remoteItems: [EdgeMarketplaceItem] = []
    @Published public private(set) var availableUpdates: [EdgeMarketplaceAvailableUpdate] = []
    @Published public private(set) var isChecking: Bool = false
    @Published public private(set) var isUpdating: Bool = false
    @Published public private(set) var activeUpdatingIDs: Set<String> = []
    @Published public private(set) var batchProgressText: String?
    @Published public private(set) var lastCheckedAt: Date?
    @Published public private(set) var lastError: String?
    @Published public private(set) var lastETag: String?

    /// Optional hook invoked whenever ETag / check timestamp is persisted, allowing host preferences to mirror state.
    public var onMetadataPersisted: (@MainActor (_ etag: String?, _ checkedAt: Date) -> Void)?

    public var updateCount: Int {
        availableUpdates.count
    }

    public var mergedCatalogItems: [EdgeMarketplaceItem] {
        EdgeMarketplaceCatalogMerger.merge(
            curated: EdgeMarketplaceCatalog.curatedItems,
            remote: remoteItems
        )
    }

    private let urlSession: URLSession?
    private let officialFeedURL: URL?
    private let fallbackFeedURL: URL?
    private let cacheFileURL: URL?
    private let staleIntervalSeconds: TimeInterval

    private var cachedOfficialItems: [EdgeMarketplaceItem] = []
    private var hasLoadedDiskCache = false
    private var startupTask: Task<Void, Never>?

    public init(
        urlSession: URLSession? = nil,
        officialFeedURL: URL? = URL(string: EdgeMarketplaceCatalog.officialFeedURLString),
        fallbackFeedURL: URL? = URL(string: EdgeMarketplaceCatalog.officialFeedFallbackURLString),
        cacheFileURL: URL? = EdgeAppPaths.shared.baseURL
            .appendingPathComponent("marketplace-official-cache.json", isDirectory: false),
        staleIntervalSeconds: TimeInterval = EdgeMarketplaceStalePolicy.defaultIntervalSeconds
    ) {
        self.urlSession = urlSession
        self.officialFeedURL = officialFeedURL
        self.fallbackFeedURL = fallbackFeedURL
        self.cacheFileURL = cacheFileURL
        self.staleIntervalSeconds = staleIntervalSeconds
    }

    /// Schedules a single one-shot delayed update check after launch (zero repeating timers).
    /// Strictly skipped in headless snapshot mode and XCTest runs.
    public func scheduleStartupCheck(
        extensionManager: EdgeExtensionManager,
        preferences: EdgeDeckPreferences,
        delaySeconds: TimeInterval = 4.0
    ) {
        guard !Self.isAutomatedOrSnapshotEnvironment else { return }
        startupTask?.cancel()
        let clampedDelay = max(0, delaySeconds)
        startupTask = Task { @MainActor [weak self] in
            if clampedDelay > 0 {
                try? await Task.sleep(nanoseconds: UInt64(clampedDelay * 1_000_000_000))
            }
            guard !Task.isCancelled, let self else { return }
            await self.checkForUpdates(
                extensionManager: extensionManager,
                preferences: preferences,
                force: false
            )
            self.startupTask = nil
        }
    }

    public func cancelScheduledStartupCheck() {
        startupTask?.cancel()
        startupTask = nil
    }

    public func isOfficialFeedEnabled(preferences: EdgeDeckPreferences) -> Bool {
        preferences.officialMarketplaceFeedEnabled
    }

    public func setOfficialFeedEnabled(_ enabled: Bool, preferences: EdgeDeckPreferences) {
        preferences.officialMarketplaceFeedEnabled = enabled
    }

    public func availableUpdate(for extensionID: String) -> EdgeMarketplaceAvailableUpdate? {
        availableUpdates.first { $0.id == extensionID }
    }

    /// Checks official and custom marketplace feeds (honoring stale cooldown and HTTP `ETag`/`If-None-Match` 304 cache),
    /// merges the catalog, persists metadata, and recomputes `availableUpdates`.
    public func checkForUpdates(
        extensionManager: EdgeExtensionManager,
        preferences: EdgeDeckPreferences,
        force: Bool = false
    ) async {
        let officialEnabled = isOfficialFeedEnabled(preferences: preferences)
        let storedLastChecked = preferences.lastMarketplaceUpdateCheckAt ?? lastCheckedAt
        let storedETag = preferences.marketplaceIndexETag ?? lastETag
        if lastCheckedAt == nil, let storedLastChecked {
            lastCheckedAt = storedLastChecked
        }
        if lastETag == nil, let storedETag {
            lastETag = storedETag
        }

        if officialEnabled {
            loadDiskCacheIfNeeded()
        }

        let now = Date()
        if !force && !EdgeMarketplaceStalePolicy.shouldCheck(
            lastCheckedAt: storedLastChecked,
            now: now,
            intervalSeconds: staleIntervalSeconds
        ) {
            if officialEnabled && remoteItems.isEmpty && !cachedOfficialItems.isEmpty {
                remoteItems = cachedOfficialItems
            }
            recomputeAvailableUpdates(extensionManager: extensionManager)
            return
        }

        let customFeedURLs = preferences.marketplaceFeedURLs
        if !officialEnabled && customFeedURLs.isEmpty {
            remoteItems = []
            lastError = nil
            recomputeAvailableUpdates(extensionManager: extensionManager)
            return
        }

        guard !isChecking else { return }
        isChecking = true
        defer { isChecking = false }
        lastError = nil

        var fetchedOfficial: [EdgeMarketplaceItem] = []
        var fetchedCustom: [EdgeMarketplaceItem] = []
        var errors: [String] = []
        var nextETag = storedETag
        var anySuccess = false

        if officialEnabled, let primaryURL = officialFeedURL {
            // Only send If-None-Match when we have a cached official index to fall back to on HTTP 304.
            let etagToSend = cachedOfficialItems.isEmpty ? nil : storedETag
            do {
                let result = try await fetchOfficialFeed(
                    primaryURL: primaryURL,
                    fallbackURL: fallbackFeedURL,
                    ifNoneMatch: etagToSend
                )
                switch result {
                case let .updated(items, etag):
                    cachedOfficialItems = items
                    saveDiskCache(items)
                    fetchedOfficial = items
                    nextETag = etag
                    anySuccess = true
                case let .notModified(etag):
                    fetchedOfficial = cachedOfficialItems
                    nextETag = etag ?? storedETag
                    anySuccess = true
                }
            } catch {
                fetchedOfficial = cachedOfficialItems
                errors.append("官方源：\(error.localizedDescription)")
            }
        }

        for raw in customFeedURLs {
            guard raw != EdgeMarketplaceCatalog.officialFeedURLString,
                  let url = URL(string: raw) else {
                continue
            }
            do {
                let items = try await EdgeMarketplaceCatalog.fetchRemoteIndex(from: url, session: urlSession)
                // Custom third-party feeds must never spoof official auto-trust verification.
                let sanitized = items.map { $0.withOfficialFlag(false) }
                fetchedCustom.append(contentsOf: sanitized)
                anySuccess = true
            } catch {
                errors.append("\(url.host ?? raw)：\(error.localizedDescription)")
            }
        }

        remoteItems = EdgeMarketplaceCatalogMerger.merge(
            curated: fetchedOfficial,
            remote: fetchedCustom
        )

        if anySuccess {
            let normalizedETag = (nextETag?.isEmpty == false) ? nextETag : nil
            preferences.marketplaceIndexETag = normalizedETag
            preferences.lastMarketplaceUpdateCheckAt = now
            lastCheckedAt = now
            lastETag = normalizedETag
            onMetadataPersisted?(normalizedETag, now)
        }

        lastError = errors.isEmpty ? nil : errors.joined(separator: "；")
        recomputeAvailableUpdates(extensionManager: extensionManager)
    }

    /// Manually fetches a single custom HTTPS feed URL and merges its items (always marked non-official).
    public func checkSingleCustomFeed(
        _ rawURL: String,
        extensionManager: EdgeExtensionManager
    ) async throws -> Int {
        guard let url = URL(string: rawURL) else {
            throw EdgeMarketplaceError.insecureFeedURL(rawURL)
        }
        guard !isChecking else { return 0 }
        isChecking = true
        defer { isChecking = false }

        let fetched = try await EdgeMarketplaceCatalog.fetchRemoteIndex(from: url, session: urlSession)
        let isOfficialSource = (rawURL == EdgeMarketplaceCatalog.officialFeedURLString)
        let normalized = isOfficialSource ? fetched : fetched.map { $0.withOfficialFlag(false) }
        remoteItems = EdgeMarketplaceCatalogMerger.merge(curated: remoteItems, remote: normalized)
        lastError = nil
        recomputeAvailableUpdates(extensionManager: extensionManager)
        return normalized.count
    }

    /// Recomputes `availableUpdates` immediately after any install, uninstall, update, or reload.
    public func recomputeAvailableUpdates(extensionManager: EdgeExtensionManager) {
        let merged = EdgeMarketplaceCatalogMerger.merge(
            curated: EdgeMarketplaceCatalog.curatedItems,
            remote: remoteItems
        )
        availableUpdates = EdgeMarketplaceUpdatePlanner.availableUpdates(
            installed: extensionManager.items.map(\.descriptor),
            catalog: merged
        )
    }

    /// Downloads (HTTPS + <= 10 MB + SHA-256 verification) or installs from a newer bundled template,
    /// atomically replaces `Extensions/<id>/` while preserving `ExtensionConfigs/<id>.json`, reloads,
    /// and re-trusts ONLY when `autoTrustOfficialVerified && update.isOfficialVerified`.
    public func updateSingle(
        _ update: EdgeMarketplaceAvailableUpdate,
        extensionManager: EdgeExtensionManager,
        bundledTemplateSearchRoots: [URL] = EdgePluginMarketplaceView.defaultBundledTemplateSearchRoots(),
        autoTrustOfficialVerified: Bool = true
    ) async -> Result<EdgeExtensionDescriptor, Error> {
        guard !activeUpdatingIDs.contains(update.id) else {
            return .failure(EdgeMarketplaceError.io("插件「\(update.name)」正在更新中"))
        }

        activeUpdatingIDs.insert(update.id)
        isUpdating = true
        defer {
            activeUpdatingIDs.remove(update.id)
            isUpdating = !activeUpdatingIDs.isEmpty || batchProgressText != nil
        }

        do {
            let descriptor: EdgeExtensionDescriptor
            if let rawDownload = update.catalogItem.downloadURL?.trimmingCharacters(in: .whitespacesAndNewlines),
               !rawDownload.isEmpty {
                guard let downloadURL = URL(string: rawDownload),
                      downloadURL.scheme?.lowercased() == "https",
                      let host = downloadURL.host,
                      !host.isEmpty else {
                    throw EdgeMarketplaceError.insecureFeedURL(rawDownload)
                }

                let data = try await downloadArchiveData(from: downloadURL)
                let tempArchive = FileManager.default.temporaryDirectory
                    .appendingPathComponent("edgedeck-update-\(UUID().uuidString).edgedeckext")
                try data.write(to: tempArchive, options: .atomic)
                defer { try? FileManager.default.removeItem(at: tempArchive) }

                let expectedSHA = update.catalogItem.sha256?.trimmingCharacters(in: .whitespacesAndNewlines)
                if let expectedSHA, !expectedSHA.isEmpty {
                    try EdgeMarketplaceCatalog.verifyArchiveSHA256(tempArchive, expected: expectedSHA)
                }

                descriptor = try EdgeMarketplaceCatalog.importExtensionArchive(
                    from: tempArchive,
                    into: extensionManager.catalog.directoryURL,
                    overwriteExisting: true,
                    expectedSHA256: expectedSHA,
                    expectedExtensionID: update.id
                )
            } else if let templateName = update.catalogItem.bundledTemplateName,
                      !templateName.isEmpty {
                descriptor = try EdgeMarketplaceCatalog.installBundledTemplate(
                    named: templateName,
                    fromSearchRoots: bundledTemplateSearchRoots,
                    into: extensionManager.catalog.directoryURL,
                    overwriteExisting: true
                )
            } else {
                throw EdgeMarketplaceError.invalidArchive("更新条目「\(update.id)」缺少下载地址或内置模板")
            }

            EdgeExtensionLogoCache.shared.invalidate()
            extensionManager.reload()

            // Only auto-retrust official SHA-256 verified updates AFTER explicit user click.
            // Unverified / third-party updates stay in pendingReTrust / untrusted for manual SHA-256 review.
            if autoTrustOfficialVerified && update.isOfficialVerified {
                extensionManager.trust(descriptor.id)
            }

            lastError = nil
            recomputeAvailableUpdates(extensionManager: extensionManager)
            return .success(descriptor)
        } catch {
            lastError = "\(update.name)：\(error.localizedDescription)"
            recomputeAvailableUpdates(extensionManager: extensionManager)
            return .failure(error)
        }
    }

    /// Sequentially updates a batch of plugins with live progress text.
    /// Never aborts remaining items if one plugin fails.
    public func updateAll(
        _ updates: [EdgeMarketplaceAvailableUpdate],
        extensionManager: EdgeExtensionManager,
        bundledTemplateSearchRoots: [URL] = EdgePluginMarketplaceView.defaultBundledTemplateSearchRoots(),
        autoTrustOfficialVerified: Bool = true
    ) async -> EdgeMarketplaceBatchUpdateReport {
        guard !updates.isEmpty else {
            return EdgeMarketplaceBatchUpdateReport(succeededIDs: [], failed: [], needsManualTrustIDs: [])
        }

        isUpdating = true
        defer {
            batchProgressText = nil
            isUpdating = !activeUpdatingIDs.isEmpty
        }

        var succeededIDs: [String] = []
        var failed: [EdgeMarketplaceBatchUpdateFailure] = []
        var needsManualTrustIDs: [String] = []

        for (index, update) in updates.enumerated() {
            batchProgressText = "正在更新 \(index + 1)/\(updates.count)：\(update.name)"
            let result = await updateSingle(
                update,
                extensionManager: extensionManager,
                bundledTemplateSearchRoots: bundledTemplateSearchRoots,
                autoTrustOfficialVerified: autoTrustOfficialVerified
            )
            switch result {
            case let .success(descriptor):
                succeededIDs.append(descriptor.id)
                if !(autoTrustOfficialVerified && update.isOfficialVerified) {
                    needsManualTrustIDs.append(descriptor.id)
                }
            case let .failure(error):
                failed.append(
                    EdgeMarketplaceBatchUpdateFailure(
                        id: update.id,
                        name: update.name,
                        errorDescription: error.localizedDescription
                    )
                )
            }
        }

        batchProgressText = nil
        recomputeAvailableUpdates(extensionManager: extensionManager)
        return EdgeMarketplaceBatchUpdateReport(
            succeededIDs: succeededIDs,
            failed: failed,
            needsManualTrustIDs: needsManualTrustIDs
        )
    }

    // MARK: - Helpers

    private static var isAutomatedOrSnapshotEnvironment: Bool {
        if EdgeDeckLaunchArguments.isSnapshotMode(ProcessInfo.processInfo.arguments) {
            return true
        }
        return ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    private func fetchOfficialFeed(
        primaryURL: URL,
        fallbackURL: URL?,
        ifNoneMatch: String?
    ) async throws -> EdgeMarketplaceFeedFetchResult {
        do {
            return try await EdgeMarketplaceCatalog.fetchRemoteIndexConditional(
                from: primaryURL,
                ifNoneMatch: ifNoneMatch,
                session: urlSession
            )
        } catch let primaryError {
            guard let fallbackURL, fallbackURL != primaryURL else {
                throw primaryError
            }
            do {
                return try await EdgeMarketplaceCatalog.fetchRemoteIndexConditional(
                    from: fallbackURL,
                    ifNoneMatch: ifNoneMatch,
                    session: urlSession
                )
            } catch {
                throw primaryError
            }
        }
    }

    private func downloadArchiveData(from url: URL) async throws -> Data {
        let ownedSession: URLSession?
        let activeSession: URLSession
        if let urlSession {
            ownedSession = nil
            activeSession = urlSession
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 15
            config.timeoutIntervalForResource = 30
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            let created = URLSession(configuration: config)
            ownedSession = created
            activeSession = created
        }
        defer { ownedSession?.invalidateAndCancel() }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await activeSession.data(from: url)
        } catch {
            throw EdgeMarketplaceError.feedFetchFailed(error.localizedDescription)
        }

        if let http = response as? HTTPURLResponse {
            guard (200...299).contains(http.statusCode) else {
                throw EdgeMarketplaceError.feedFetchFailed("HTTP \(http.statusCode)")
            }
            if http.expectedContentLength > Int64(EdgeMarketplaceCatalog.maxArchiveBytes) {
                throw EdgeMarketplaceError.archiveTooLarge(UInt64(http.expectedContentLength))
            }
        }
        guard UInt64(data.count) <= EdgeMarketplaceCatalog.maxArchiveBytes else {
            throw EdgeMarketplaceError.archiveTooLarge(UInt64(data.count))
        }
        return data
    }

    private func loadDiskCacheIfNeeded() {
        guard !hasLoadedDiskCache else { return }
        hasLoadedDiskCache = true
        guard let cacheFileURL,
              let data = try? Data(contentsOf: cacheFileURL),
              let decoded = try? EdgeMarketplaceCatalog.decodeFeedJSON(data) else {
            return
        }
        cachedOfficialItems = decoded
    }

    private func saveDiskCache(_ items: [EdgeMarketplaceItem]) {
        guard let cacheFileURL else { return }
        do {
            try FileManager.default.createDirectory(
                at: cacheFileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(items)
            try data.write(to: cacheFileURL, options: .atomic)
        } catch {
            // Non-fatal: cache persistence failure simply forces a fresh 200 fetch next launch.
        }
    }
}
