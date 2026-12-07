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
    public let signatureVerifiedIDs: [String]

    public init(
        succeededIDs: [String],
        failed: [EdgeMarketplaceBatchUpdateFailure],
        needsManualTrustIDs: [String],
        signatureVerifiedIDs: [String] = []
    ) {
        self.succeededIDs = succeededIDs
        self.failed = failed
        self.needsManualTrustIDs = needsManualTrustIDs
        self.signatureVerifiedIDs = signatureVerifiedIDs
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
    @Published public private(set) var publicKeysByItemID: [String: String] = [:]
    @Published public private(set) var officialRegistryPublicKey: String?
    @Published public private(set) var lastUpgradeResultsByID: [String: EdgeRegistryUpgradeResult] = [:]
    @Published public private(set) var signatureVerifiedExtensionIDs: Set<String> = []
    @Published public private(set) var officialSignatureVerifiedExtensionIDs: Set<String> = []

    /// Optional hook invoked whenever ETag / check timestamp is persisted, allowing host preferences to mirror state.
    public var onMetadataPersisted: (@MainActor (_ etag: String?, _ checkedAt: Date) -> Void)?

    public var updateCount: Int {
        availableUpdates.count
    }

    public var mergedCatalogItems: [EdgeMarketplaceItem] {
        Self.mergeCatalogPreservingV1(
            curated: EdgeMarketplaceCatalog.curatedItems,
            remote: remoteItems,
            platform: platform
        )
    }

    public let hostVersion: String
    public let platform: String

    private let urlSession: URLSession?
    private let officialFeedURL: URL?
    private let fallbackFeedURL: URL?
    private let cacheFileURL: URL?
    private let staleIntervalSeconds: TimeInterval

    private var cachedOfficialItems: [EdgeMarketplaceItem] = []
    private var cachedOfficialPublicKey: String?
    private var hasLoadedDiskCache = false
    private var startupTask: Task<Void, Never>?

    public init(
        urlSession: URLSession? = nil,
        officialFeedURL: URL? = URL(string: EdgeMarketplaceCatalog.officialFeedURLString),
        fallbackFeedURL: URL? = URL(string: EdgeMarketplaceCatalog.officialFeedFallbackURLString),
        cacheFileURL: URL? = EdgeAppPaths.shared.baseURL
            .appendingPathComponent("marketplace-official-cache.json", isDirectory: false),
        staleIntervalSeconds: TimeInterval = EdgeMarketplaceStalePolicy.defaultIntervalSeconds,
        hostVersion: String = EdgeRegistryProtocolV1.currentHostVersion,
        platform: String = EdgeRegistryProtocolV1.currentPlatformIdentifier
    ) {
        self.urlSession = urlSession
        self.officialFeedURL = officialFeedURL
        self.fallbackFeedURL = fallbackFeedURL
        self.cacheFileURL = cacheFileURL
        self.staleIntervalSeconds = staleIntervalSeconds
        self.hostVersion = hostVersion
        self.platform = platform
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

    public func registryPublicKey(for itemID: String) -> String? {
        if let direct = Self.normalizedNonEmpty(publicKeysByItemID[itemID]) {
            return direct
        }
        return nil
    }

    public func compatibilityStatus(for item: EdgeMarketplaceItem) -> EdgeRegistryCompatibilityStatus {
        EdgeRegistryProtocolV1.checkCompatibility(
            item: item,
            hostVersion: hostVersion,
            platform: platform
        )
    }

    public func hasDeclaredSignature(for item: EdgeMarketplaceItem) -> Bool {
        let artifactSig = item.resolvedArtifact(for: platform)?.signature ?? item.signature
        guard Self.normalizedNonEmpty(artifactSig) != nil else { return false }
        return registryPublicKey(for: item.id) != nil
    }

    public func hasOfficialDeclaredSignature(for item: EdgeMarketplaceItem) -> Bool {
        item.isOfficial && hasDeclaredSignature(for: item)
    }

    public func isSignatureVerified(for extensionID: String) -> Bool {
        signatureVerifiedExtensionIDs.contains(extensionID)
    }

    public func isOfficialSignatureVerified(for extensionID: String) -> Bool {
        officialSignatureVerifiedExtensionIDs.contains(extensionID)
    }

    /// Merges curated built-in entries with remote Registry v1 entries while preserving all v1 fields
    /// (`artifacts`, `mirrors`, `minHostVersion`, `treeSha256`, `signature`, `platforms`, `channel`, etc.).
    public static func mergeCatalogPreservingV1(
        curated: [EdgeMarketplaceItem],
        remote: [EdgeMarketplaceItem],
        platform: String = EdgeRegistryProtocolV1.currentPlatformIdentifier
    ) -> [EdgeMarketplaceItem] {
        var orderedIDs: [String] = []
        var itemsByID: [String: EdgeMarketplaceItem] = [:]

        func upsert(_ incoming: EdgeMarketplaceItem) {
            guard let existing = itemsByID[incoming.id] else {
                orderedIDs.append(incoming.id)
                itemsByID[incoming.id] = incoming
                return
            }
            if shouldPreferV1(incoming: incoming, over: existing, platform: platform) {
                itemsByID[incoming.id] = mergeWinningItemV1(incoming, fallback: existing)
            }
        }

        for item in curated {
            upsert(item)
        }
        for item in remote {
            upsert(item)
        }
        return orderedIDs.compactMap { itemsByID[$0] }
    }

    public static func isOfficialArchiveVerified(
        _ item: EdgeMarketplaceItem,
        platform: String = EdgeRegistryProtocolV1.currentPlatformIdentifier
    ) -> Bool {
        guard item.isOfficial else { return false }
        if let artifact = item.resolvedArtifact(for: platform) {
            return !artifact.sha256.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        if let download = Self.normalizedNonEmpty(item.downloadURL) {
            _ = download
            return Self.normalizedNonEmpty(item.sha256) != nil
        }
        return Self.normalizedNonEmpty(item.bundledTemplateName) != nil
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
                officialRegistryPublicKey = cachedOfficialPublicKey
                if let cachedKey = cachedOfficialPublicKey {
                    var restoredKeys = publicKeysByItemID
                    for item in cachedOfficialItems {
                        restoredKeys[item.id] = cachedKey
                    }
                    publicKeysByItemID = restoredKeys
                }
            }
            recomputeAvailableUpdates(extensionManager: extensionManager)
            return
        }

        let customFeedURLs = preferences.marketplaceFeedURLs
        if !officialEnabled && customFeedURLs.isEmpty {
            remoteItems = []
            publicKeysByItemID = [:]
            officialRegistryPublicKey = nil
            lastError = nil
            recomputeAvailableUpdates(extensionManager: extensionManager)
            return
        }

        guard !isChecking else { return }
        isChecking = true
        defer { isChecking = false }
        lastError = nil

        var fetchedOfficial: [EdgeMarketplaceItem] = []
        var fetchedOfficialKey: String?
        var fetchedCustomEntries: [(item: EdgeMarketplaceItem, publicKey: String?)] = []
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
                case let .updated(feed, etag):
                    cachedOfficialItems = feed.items
                    cachedOfficialPublicKey = Self.normalizedNonEmpty(feed.publicKey)
                    saveDiskCache(feed)
                    fetchedOfficial = feed.items
                    fetchedOfficialKey = cachedOfficialPublicKey
                    nextETag = etag
                    anySuccess = true
                case let .notModified(etag):
                    fetchedOfficial = cachedOfficialItems
                    fetchedOfficialKey = cachedOfficialPublicKey
                    nextETag = etag ?? storedETag
                    anySuccess = true
                }
            } catch {
                fetchedOfficial = cachedOfficialItems
                fetchedOfficialKey = cachedOfficialPublicKey
                errors.append("官方源：\(error.localizedDescription)")
            }
        }

        for raw in customFeedURLs {
            guard raw != EdgeMarketplaceCatalog.officialFeedURLString,
                  let url = URL(string: raw) else {
                continue
            }
            do {
                let feed = try await EdgeMarketplaceCatalog.fetchRemoteFeed(from: url, session: urlSession)
                let feedKey = Self.normalizedNonEmpty(feed.publicKey)
                // Custom third-party feeds must never spoof official auto-trust verification.
                for item in feed.items {
                    fetchedCustomEntries.append((item: item.withOfficialFlag(false), publicKey: feedKey))
                }
                anySuccess = true
            } catch {
                errors.append("\(url.host ?? raw)：\(error.localizedDescription)")
            }
        }

        let officialEntries = fetchedOfficial.map { (item: $0, publicKey: fetchedOfficialKey) }
        let mergedRemote = Self.mergeEntriesPreservingV1(
            primary: officialEntries,
            secondary: fetchedCustomEntries,
            platform: platform
        )
        remoteItems = mergedRemote.items
        officialRegistryPublicKey = fetchedOfficialKey
        publicKeysByItemID = mergedRemote.publicKeysByItemID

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

    /// Manually fetches a single custom HTTPS Registry v1 feed URL, tracks its `publicKey`, and merges its items.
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

        let feed = try await EdgeMarketplaceCatalog.fetchRemoteFeed(from: url, session: urlSession)
        let isOfficialSource = (rawURL == EdgeMarketplaceCatalog.officialFeedURLString)
        let feedKey = Self.normalizedNonEmpty(feed.publicKey)
        let normalized = isOfficialSource ? feed.items : feed.items.map { $0.withOfficialFlag(false) }

        let existingEntries = remoteItems.map { (item: $0, publicKey: publicKeysByItemID[$0.id]) }
        let incomingEntries = normalized.map { (item: $0, publicKey: feedKey) }
        let merged = Self.mergeEntriesPreservingV1(
            primary: existingEntries,
            secondary: incomingEntries,
            platform: platform
        )
        remoteItems = merged.items
        publicKeysByItemID = merged.publicKeysByItemID
        if isOfficialSource {
            officialRegistryPublicKey = feedKey
        }
        lastError = nil
        recomputeAvailableUpdates(extensionManager: extensionManager)
        return normalized.count
    }

    /// Recomputes compatible `availableUpdates` immediately after any install, uninstall, update, or reload.
    public func recomputeAvailableUpdates(extensionManager: EdgeExtensionManager) {
        let merged = mergedCatalogItems
        let catalogByID = Dictionary(uniqueKeysWithValues: merged.map { ($0.id, $0) })

        var updates: [EdgeMarketplaceAvailableUpdate] = []
        for descriptor in extensionManager.items.map(\.descriptor) {
            guard let item = catalogByID[descriptor.id] else { continue }
            guard compatibilityStatus(for: item) == .compatible else { continue }
            let hasRemoteArtifact = item.resolvedArtifact(for: platform) != nil
            let hasBundled = Self.normalizedNonEmpty(item.bundledTemplateName) != nil
            guard hasRemoteArtifact || hasBundled else { continue }

            let installedVer = EdgePluginVersion(descriptor.manifest.version)
            let catalogVer = EdgePluginVersion(item.version)
            guard catalogVer > installedVer else { continue }

            let displayName = item.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? descriptor.manifest.name
                : item.name
            updates.append(
                EdgeMarketplaceAvailableUpdate(
                    id: descriptor.id,
                    name: displayName,
                    installedVersion: descriptor.manifest.version,
                    availableVersion: item.version,
                    changelog: item.releaseNotes,
                    catalogItem: item,
                    isOfficialVerified: Self.isOfficialArchiveVerified(item, platform: platform)
                )
            )
        }

        availableUpdates = updates.sorted { lhs, rhs in
            let order = lhs.id.localizedCaseInsensitiveCompare(rhs.id)
            if order != .orderedSame {
                return order == .orderedAscending
            }
            return lhs.id < rhs.id
        }
    }

    /// Downloads (mirror failover + HTTPS + <= 10 MB + SHA-256 + optional treeSha256 & Ed25519 verification)
    /// and atomically installs/upgrades an extension via `EdgeRegistryProtocolV1.downloadAndInstallOrUpgrade`.
    public func installOrUpgradeRemoteItem(
        _ item: EdgeMarketplaceItem,
        extensionManager: EdgeExtensionManager,
        extensionConfigsDirectory: URL = EdgeAppPaths.shared.extensionConfigsDirectory,
        allowAutoTrustOfficial: Bool = false
    ) async throws -> EdgeRegistryUpgradeResult {
        guard !activeUpdatingIDs.contains(item.id) else {
            throw EdgeMarketplaceError.io("插件「\(item.name)」正在安装或更新中")
        }

        activeUpdatingIDs.insert(item.id)
        isUpdating = true
        defer {
            activeUpdatingIDs.remove(item.id)
            isUpdating = !activeUpdatingIDs.isEmpty || batchProgressText != nil
        }

        let upgradeResult = try await EdgeRegistryProtocolV1.downloadAndInstallOrUpgrade(
            item: item,
            into: extensionManager.catalog.directoryURL,
            extensionConfigsDirectory: extensionConfigsDirectory,
            trustStore: extensionManager.trustStore,
            registryPublicKey: registryPublicKey(for: item.id),
            hostVersion: hostVersion,
            platform: platform,
            requireChecksumForUpgrade: true,
            session: urlSession
        )

        lastUpgradeResultsByID[upgradeResult.descriptor.id] = upgradeResult
        if upgradeResult.signatureVerified {
            signatureVerifiedExtensionIDs.insert(upgradeResult.descriptor.id)
            if item.isOfficial {
                officialSignatureVerifiedExtensionIDs.insert(upgradeResult.descriptor.id)
            } else {
                officialSignatureVerifiedExtensionIDs.remove(upgradeResult.descriptor.id)
            }
        } else {
            signatureVerifiedExtensionIDs.remove(upgradeResult.descriptor.id)
            officialSignatureVerifiedExtensionIDs.remove(upgradeResult.descriptor.id)
        }

        EdgeExtensionLogoCache.shared.invalidate()
        extensionManager.reload()

        if allowAutoTrustOfficial && Self.isOfficialArchiveVerified(item, platform: platform) {
            extensionManager.trust(upgradeResult.descriptor.id)
        }

        lastError = nil
        recomputeAvailableUpdates(extensionManager: extensionManager)
        return upgradeResult
    }

    /// Downloads via Registry v1 (`downloadAndInstallOrUpgrade` with mirror failover, SHA-256, `treeSha256`,
    /// optional Ed25519 verification, and rollback-safe atomic swap) or installs from a newer bundled template,
    /// preserving `ExtensionConfigs/<id>.json`, reloading, and re-trusting ONLY when
    /// `autoTrustOfficialVerified && update.isOfficialVerified`.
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
            switch compatibilityStatus(for: update.catalogItem) {
            case .compatible:
                break
            case let .incompatibleHost(required, current):
                throw EdgeMarketplaceError.incompatibleHostVersion(required: required, current: current)
            case let .unsupportedPlatform(current, _):
                throw EdgeMarketplaceError.unsupportedPlatform(current)
            }

            let descriptor: EdgeExtensionDescriptor
            if update.catalogItem.resolvedArtifact(for: platform) != nil {
                let upgradeResult = try await EdgeRegistryProtocolV1.downloadAndInstallOrUpgrade(
                    item: update.catalogItem,
                    into: extensionManager.catalog.directoryURL,
                    extensionConfigsDirectory: extensionManager.configStore.directoryURL,
                    trustStore: extensionManager.trustStore,
                    registryPublicKey: registryPublicKey(for: update.id),
                    hostVersion: hostVersion,
                    platform: platform,
                    requireChecksumForUpgrade: true,
                    session: urlSession
                )
                lastUpgradeResultsByID[upgradeResult.descriptor.id] = upgradeResult
                if upgradeResult.signatureVerified {
                    signatureVerifiedExtensionIDs.insert(upgradeResult.descriptor.id)
                    if update.catalogItem.isOfficial {
                        officialSignatureVerifiedExtensionIDs.insert(upgradeResult.descriptor.id)
                    } else {
                        officialSignatureVerifiedExtensionIDs.remove(upgradeResult.descriptor.id)
                    }
                } else {
                    signatureVerifiedExtensionIDs.remove(upgradeResult.descriptor.id)
                    officialSignatureVerifiedExtensionIDs.remove(upgradeResult.descriptor.id)
                }
                descriptor = upgradeResult.descriptor
            } else if let templateName = update.catalogItem.bundledTemplateName,
                      !templateName.isEmpty {
                descriptor = try EdgeMarketplaceCatalog.installBundledTemplate(
                    named: templateName,
                    fromSearchRoots: bundledTemplateSearchRoots,
                    into: extensionManager.catalog.directoryURL,
                    overwriteExisting: true
                )
                lastUpgradeResultsByID.removeValue(forKey: descriptor.id)
                signatureVerifiedExtensionIDs.remove(descriptor.id)
                officialSignatureVerifiedExtensionIDs.remove(descriptor.id)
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
            return EdgeMarketplaceBatchUpdateReport(
                succeededIDs: [],
                failed: [],
                needsManualTrustIDs: [],
                signatureVerifiedIDs: []
            )
        }

        isUpdating = true
        defer {
            batchProgressText = nil
            isUpdating = !activeUpdatingIDs.isEmpty
        }

        var succeededIDs: [String] = []
        var failed: [EdgeMarketplaceBatchUpdateFailure] = []
        var needsManualTrustIDs: [String] = []
        var signatureVerifiedIDs: [String] = []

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
                if lastUpgradeResultsByID[descriptor.id]?.signatureVerified == true {
                    signatureVerifiedIDs.append(descriptor.id)
                }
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
            needsManualTrustIDs: needsManualTrustIDs,
            signatureVerifiedIDs: signatureVerifiedIDs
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
    ) async throws -> EdgeMarketplaceRegistryFeedFetchResult {
        do {
            return try await EdgeMarketplaceCatalog.fetchRemoteFeedConditional(
                from: primaryURL,
                ifNoneMatch: ifNoneMatch,
                session: urlSession
            )
        } catch let primaryError {
            guard let fallbackURL, fallbackURL != primaryURL else {
                throw primaryError
            }
            do {
                return try await EdgeMarketplaceCatalog.fetchRemoteFeedConditional(
                    from: fallbackURL,
                    ifNoneMatch: ifNoneMatch,
                    session: urlSession
                )
            } catch {
                throw primaryError
            }
        }
    }

    private func loadDiskCacheIfNeeded() {
        guard !hasLoadedDiskCache else { return }
        hasLoadedDiskCache = true
        guard let cacheFileURL,
              let data = try? Data(contentsOf: cacheFileURL),
              let decoded = try? EdgeMarketplaceCatalog.decodeRegistryFeedJSON(data) else {
            return
        }
        cachedOfficialItems = decoded.items
        cachedOfficialPublicKey = Self.normalizedNonEmpty(decoded.publicKey)
    }

    private func saveDiskCache(_ feed: EdgeRegistryFeed) {
        guard let cacheFileURL else { return }
        do {
            try FileManager.default.createDirectory(
                at: cacheFileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(feed)
            try data.write(to: cacheFileURL, options: .atomic)
        } catch {
            // Non-fatal: cache persistence failure simply forces a fresh 200 fetch next launch.
        }
    }

    private static func normalizedNonEmpty(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func mergeEntriesPreservingV1(
        primary: [(item: EdgeMarketplaceItem, publicKey: String?)],
        secondary: [(item: EdgeMarketplaceItem, publicKey: String?)],
        platform: String
    ) -> (items: [EdgeMarketplaceItem], publicKeysByItemID: [String: String]) {
        var orderedIDs: [String] = []
        var itemsByID: [String: EdgeMarketplaceItem] = [:]
        var keysByID: [String: String] = [:]

        func upsert(_ incoming: EdgeMarketplaceItem, publicKey: String?) {
            guard let existing = itemsByID[incoming.id] else {
                orderedIDs.append(incoming.id)
                itemsByID[incoming.id] = incoming
                if let key = normalizedNonEmpty(publicKey) {
                    keysByID[incoming.id] = key
                }
                return
            }
            if shouldPreferV1(incoming: incoming, over: existing, platform: platform) {
                itemsByID[incoming.id] = mergeWinningItemV1(incoming, fallback: existing)
                if let key = normalizedNonEmpty(publicKey) {
                    keysByID[incoming.id] = key
                } else {
                    keysByID.removeValue(forKey: incoming.id)
                }
            }
        }

        for entry in primary {
            upsert(entry.item, publicKey: entry.publicKey)
        }
        for entry in secondary {
            upsert(entry.item, publicKey: entry.publicKey)
        }
        return (orderedIDs.compactMap { itemsByID[$0] }, keysByID)
    }

    private static func shouldPreferV1(
        incoming: EdgeMarketplaceItem,
        over existing: EdgeMarketplaceItem,
        platform: String
    ) -> Bool {
        let incomingVersion = EdgePluginVersion(incoming.version)
        let existingVersion = EdgePluginVersion(existing.version)

        if incomingVersion != existingVersion {
            return incomingVersion > existingVersion
        }

        let incomingHasVerifiedDownload = hasVerifiedRemoteArtifactV1(incoming, platform: platform)
        let existingHasVerifiedDownload = hasVerifiedRemoteArtifactV1(existing, platform: platform)
        if incomingHasVerifiedDownload && !existingHasVerifiedDownload {
            if existing.isOfficial && !incoming.isOfficial {
                return false
            }
            return true
        }
        return false
    }

    private static func hasVerifiedRemoteArtifactV1(
        _ item: EdgeMarketplaceItem,
        platform: String
    ) -> Bool {
        if let artifact = item.resolvedArtifact(for: platform) {
            return !artifact.candidateURLs.isEmpty
                && !artifact.sha256.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return normalizedNonEmpty(item.downloadURL) != nil && normalizedNonEmpty(item.sha256) != nil
    }

    private static func mergeWinningItemV1(
        _ winner: EdgeMarketplaceItem,
        fallback: EdgeMarketplaceItem
    ) -> EdgeMarketplaceItem {
        EdgeMarketplaceItem(
            id: winner.id,
            name: winner.name.isEmpty ? fallback.name : winner.name,
            subtitle: winner.subtitle.isEmpty ? fallback.subtitle : winner.subtitle,
            version: winner.version,
            author: winner.author.isEmpty ? fallback.author : winner.author,
            icon: winner.icon.isEmpty ? fallback.icon : winner.icon,
            category: winner.category.isEmpty ? fallback.category : winner.category,
            tags: winner.tags.isEmpty ? fallback.tags : winner.tags,
            downloadURL: winner.downloadURL,
            bundledTemplateName: winner.bundledTemplateName ?? fallback.bundledTemplateName,
            sha256: winner.sha256,
            isOfficial: winner.isOfficial,
            isRecommendedDefault: winner.isRecommendedDefault || fallback.isRecommendedDefault,
            showcase: winner.showcase ?? fallback.showcase,
            changelog: winner.changelog ?? fallback.changelog,
            updatedAt: winner.updatedAt ?? fallback.updatedAt,
            minHostVersion: winner.minHostVersion ?? fallback.minHostVersion,
            channel: winner.channel,
            homepage: winner.homepage ?? fallback.homepage,
            repository: winner.repository ?? fallback.repository,
            license: winner.license ?? fallback.license,
            mirrors: winner.mirrors,
            treeSha256: winner.treeSha256,
            sizeBytes: winner.sizeBytes,
            signature: winner.signature,
            platforms: winner.platforms,
            artifacts: winner.artifacts
        )
    }
}
