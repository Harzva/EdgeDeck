import AppKit
import Combine
import EdgeDeckCore
import Foundation
import Sparkle

/// Coordinates Raycast/Arc-grade 1-click app auto-updates via Sparkle 2 (for signed `.app` bundles)
/// with a gentle, ETag/cooldown-gated read-only fallback for local ad-hoc dev builds.
///
/// Safety invariants:
/// - Never instantiates `SPUStandardUpdaterController` in XCTest, `--cli`, `--snapshot-*`,
///   non-`.app` runs, or bundles lacking a valid `SUFeedURL` + `SUPublicEDKey`.
/// - Implements Sparkle 2 gentle scheduled update reminders (`supportsGentleScheduledUpdateReminders`)
///   so background checks never interrupt the user with unexpected modal dialogs; instead,
///   `hasAvailableUpdate` lights up the top-bar update arrow for 1-click installation.
/// - Zero background polling timers (0.0% idle CPU).
@MainActor
public final class EdgeAppUpdateManager: NSObject, ObservableObject {
    public static let shared = EdgeAppUpdateManager()

    private enum DefaultsKeys {
        static let lastFallbackCheckAt = "EdgeDeck.appUpdate.lastFallbackCheckAt"
        static let appcastETag = "EdgeDeck.appUpdate.appcastETag"
        static let githubETag = "EdgeDeck.appUpdate.githubETag"
        static let cachedReleaseData = "EdgeDeck.appUpdate.cachedRelease"
    }

    /// Minimum interval between automatic read-only fallback checks (6 hours).
    private static let fallbackCooldownSeconds: TimeInterval = 6 * 3600
    /// Sparkle scheduled check interval fallback (12 hours) if not overridden by Info.plist.
    private static let defaultCheckIntervalSeconds: TimeInterval = 12 * 3600

    @Published public private(set) var state: EdgeAppUpdateState = .idle
    @Published public private(set) var availableRelease: EdgeAppReleaseInfo?
    @Published public private(set) var lastCheckedAt: Date?
    @Published public private(set) var isSparkleActive: Bool = false
    @Published public private(set) var canCheckForUpdates: Bool = true
    @Published public private(set) var automaticChecksEnabled: Bool = true
    @Published public private(set) var eligibilityReason: String = ""

    private var updaterController: SPUStandardUpdaterController?
    private var canCheckObservation: NSKeyValueObservation?
    private var defaults: UserDefaults = .standard
    private var hasStarted: Bool = false
    private var startupTask: Task<Void, Never>?
    private var fallbackCheckTask: Task<Void, Never>?
    private var configuredFeedURL: URL?

    public let currentVersion: String
    public let currentBuildNumber: String?

    public var currentVersionDisplay: String {
        "v\(currentVersion)"
    }

    public var hasAvailableUpdate: Bool {
        availableRelease != nil
    }

    public var statusSummary: String {
        switch state {
        case .idle:
            return isSparkleActive
                ? "当前 \(currentVersionDisplay) · 自动更新已就绪"
                : "当前 \(currentVersionDisplay)"
        case .checking:
            return "正在检查新版本…"
        case let .upToDate(checkedAt):
            if let checkedAt {
                let formatted = Self.shortTimeFormatter.string(from: checkedAt)
                return "已是最新版本 \(currentVersionDisplay)（\(formatted) 已查）"
            }
            return "已是最新版本 \(currentVersionDisplay)"
        case let .available(release):
            return "发现新版本 \(release.displayVersion)"
        case .installing:
            return "正在下载并准备安装更新…"
        case let .failed(message):
            return "更新检查失败：\(message)"
        }
    }

    private static let shortTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    private override init() {
        let versionTuple = EdgeAppUpdateEnvironment.currentAppVersion()
        self.currentVersion = versionTuple.version
        self.currentBuildNumber = versionTuple.build
        super.init()
    }

    deinit {
        startupTask?.cancel()
        fallbackCheckTask?.cancel()
        canCheckObservation?.invalidate()
    }

    // MARK: - Lifecycle

    /// Starts update coordination. Safe to call unconditionally during app launch:
    /// automatically skips all Sparkle & network work in XCTest, `--cli`, and `--snapshot-*`.
    public func start(
        preferences: EdgeDeckPreferences,
        autoCheckEnabled: Bool = true
    ) {
        self.defaults = preferences.defaults
        self.automaticChecksEnabled = autoCheckEnabled

        if hasStarted {
            setAutomaticChecksEnabled(autoCheckEnabled)
            return
        }
        hasStarted = true

        let report = EdgeAppUpdateEnvironment.evaluate()
        self.eligibilityReason = report.reason
        self.configuredFeedURL = report.feedURL ?? URL(string: EdgeAppUpdateEnvironment.defaultFeedURLString)

        // Hard guard: zero side effects in XCTest, CLI, or headless snapshot renders.
        guard !report.isAutomatedOrCLI else {
            self.isSparkleActive = false
            return
        }

        if let timestamp = defaults.object(forKey: DefaultsKeys.lastFallbackCheckAt) as? Double,
           timestamp > 0 {
            self.lastCheckedAt = Date(timeIntervalSince1970: timestamp)
        }

        if report.canStartSparkle {
            startSparkleEngine(autoCheckEnabled: autoCheckEnabled)
        } else {
            self.isSparkleActive = false
            restoreCachedFallbackReleaseIfStillNewer()
            if autoCheckEnabled {
                scheduleGentleFallbackCheck()
            }
        }
    }

    /// Updates automatic background update check preference at runtime.
    public func setAutomaticChecksEnabled(_ enabled: Bool) {
        automaticChecksEnabled = enabled
        if let updater = updaterController?.updater {
            updater.automaticallyChecksForUpdates = enabled
            updater.automaticallyDownloadsUpdates = false
        } else if enabled && hasStarted && !EdgeAppUpdateEnvironment.isAutomatedOrCLIProcess() {
            scheduleGentleFallbackCheck()
        }
    }

    // MARK: - User Actions

    /// Checks for updates.
    /// - Parameter userInitiated: When `true`, displays interactive feedback (Sparkle native UI if active,
    ///   or an immediate network check bypassing cooldown on ad-hoc dev builds).
    public func checkForUpdates(userInitiated: Bool = true) {
        guard !EdgeAppUpdateEnvironment.isAutomatedOrCLIProcess() else { return }

        if isSparkleActive, let controller = updaterController {
            state = .checking
            if userInitiated {
                NSApp.activate(ignoringOtherApps: true)
                controller.checkForUpdates(nil)
            } else {
                controller.updater.checkForUpdatesInBackground()
            }
            return
        }

        fallbackCheckTask?.cancel()
        fallbackCheckTask = Task { @MainActor [weak self] in
            await self?.performReadOnlyFallbackCheck(userInitiated: userInitiated)
        }
    }

    /// Triggers 1-click update installation and relaunch via Sparkle 2 when signed with EdDSA,
    /// or opens the GitHub Release page gracefully for unsigned/ad-hoc local builds.
    public func installAvailableUpdate() {
        guard !EdgeAppUpdateEnvironment.isAutomatedOrCLIProcess() else { return }

        if isSparkleActive, let controller = updaterController {
            state = .installing
            NSApp.activate(ignoringOtherApps: true)
            controller.checkForUpdates(nil)
            return
        }

        openReleaseDownloadOrPage()
    }

    /// Opens the GitHub release notes page in the user's default browser.
    public func openReleaseNotes() {
        let targetURL = availableRelease?.releaseURL
            ?? URL(string: EdgeAppUpdateEnvironment.defaultReleasesPageURLString)
        guard let targetURL else { return }
        NSWorkspace.shared.open(targetURL)
    }

    private func openReleaseDownloadOrPage() {
        let targetURL = availableRelease?.releaseURL
            ?? availableRelease?.downloadURL
            ?? URL(string: EdgeAppUpdateEnvironment.defaultReleasesPageURLString)
        guard let targetURL else { return }
        NSWorkspace.shared.open(targetURL)
    }

    // MARK: - Sparkle 2 Engine

    private func startSparkleEngine(autoCheckEnabled: Bool) {
        let controller = SPUStandardUpdaterController(
            startingUpdater: false,
            updaterDelegate: self,
            userDriverDelegate: self
        )

        let updater = controller.updater
        updater.automaticallyChecksForUpdates = autoCheckEnabled
        updater.automaticallyDownloadsUpdates = false
        if updater.updateCheckInterval <= 0 {
            updater.updateCheckInterval = Self.defaultCheckIntervalSeconds
        }

        do {
            // Use `updater.start()` instead of `controller.startUpdater()` so any misconfiguration
            // degrades silently to read-only checks rather than popping a cold-start alert dialog.
            try updater.start()
        } catch {
            self.updaterController = nil
            self.isSparkleActive = false
            self.eligibilityReason = "Sparkle 启动受限，已切换为只读检查（\(error.localizedDescription)）"
            restoreCachedFallbackReleaseIfStillNewer()
            if autoCheckEnabled {
                scheduleGentleFallbackCheck()
            }
            return
        }

        self.updaterController = controller
        self.isSparkleActive = true
        self.canCheckForUpdates = updater.canCheckForUpdates
        self.lastCheckedAt = updater.lastUpdateCheckDate

        self.canCheckObservation = updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] _, change in
            let canCheck = change.newValue ?? true
            Task { @MainActor [weak self] in
                self?.canCheckForUpdates = canCheck
            }
        }

        // Gentle one-shot background probe shortly after launch if Sparkle hasn't checked recently.
        if autoCheckEnabled {
            let lastCheck = updater.lastUpdateCheckDate
            let shouldProbeSoon: Bool
            if let lastCheck {
                shouldProbeSoon = Date().timeIntervalSince(lastCheck) >= Self.fallbackCooldownSeconds
            } else {
                shouldProbeSoon = true
            }
            if shouldProbeSoon {
                startupTask?.cancel()
                startupTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 6_000_000_000)
                    guard !Task.isCancelled, let self, self.isSparkleActive,
                          let activeUpdater = self.updaterController?.updater,
                          activeUpdater.automaticallyChecksForUpdates,
                          !activeUpdater.sessionInProgress else {
                        return
                    }
                    activeUpdater.checkForUpdatesInBackground()
                }
            }
        }
    }

    // MARK: - Read-Only Fallback (Ad-hoc / Dev Builds)

    private func scheduleGentleFallbackCheck() {
        if let lastCheckedAt,
           Date().timeIntervalSince(lastCheckedAt) < Self.fallbackCooldownSeconds {
            return
        }
        startupTask?.cancel()
        startupTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            guard !Task.isCancelled, let self, !self.isSparkleActive, self.automaticChecksEnabled else {
                return
            }
            await self.performReadOnlyFallbackCheck(userInitiated: false)
        }
    }

    private func performReadOnlyFallbackCheck(userInitiated: Bool) async {
        if !userInitiated,
           let lastCheckedAt,
           Date().timeIntervalSince(lastCheckedAt) < Self.fallbackCooldownSeconds {
            return
        }

        state = .checking
        let feedURL = configuredFeedURL ?? URL(string: EdgeAppUpdateEnvironment.defaultFeedURLString)!
        let githubAPIURL = URL(string: EdgeAppUpdateEnvironment.defaultGitHubLatestReleaseAPIURLString)!
        let userAgent = "EdgeDeck/\(currentVersion) (macOS)"

        // 1. Try appcast.xml first (fast, supports ETag 304).
        let storedAppcastETag = userInitiated ? nil : defaults.string(forKey: DefaultsKeys.appcastETag)
        let appcastOutcome = await Self.fetchRemoteRelease(
            url: feedURL,
            etag: storedAppcastETag,
            userAgent: userAgent,
            isGitHubAPI: false
        )

        var resolvedOutcome = appcastOutcome

        // 2. Fall back to GitHub Releases API when appcast.xml is not yet published (e.g. 404).
        if case .unavailable = appcastOutcome {
            let storedGitHubETag = userInitiated ? nil : defaults.string(forKey: DefaultsKeys.githubETag)
            resolvedOutcome = await Self.fetchRemoteRelease(
                url: githubAPIURL,
                etag: storedGitHubETag,
                userAgent: userAgent,
                isGitHubAPI: true
            )
        }

        let now = Date()
        lastCheckedAt = now
        defaults.set(now.timeIntervalSince1970, forKey: DefaultsKeys.lastFallbackCheckAt)

        switch resolvedOutcome {
        case .notModified:
            restoreCachedFallbackReleaseIfStillNewer()
            if availableRelease == nil {
                state = .upToDate(checkedAt: now)
            }
        case let .found(release, newETag, isGitHubAPI):
            if let newETag, !newETag.isEmpty {
                defaults.set(newETag, forKey: isGitHubAPI ? DefaultsKeys.githubETag : DefaultsKeys.appcastETag)
            }
            applyDiscoveredRelease(release, checkedAt: now)
        case .noRelease:
            clearCachedFallbackRelease()
            availableRelease = nil
            state = .upToDate(checkedAt: now)
        case let .unavailable(reason):
            if userInitiated {
                state = .failed(reason)
            } else {
                // Silent failure on background checks to avoid noisy error badges.
                if let cached = availableRelease {
                    state = .available(cached)
                } else {
                    state = .idle
                }
            }
        }
    }

    private func applyDiscoveredRelease(_ release: EdgeAppReleaseInfo, checkedAt: Date) {
        let isNewer = EdgeAppSemVer.isNewer(
            candidateVersion: release.version,
            candidateBuild: release.buildNumber,
            thanCurrentVersion: currentVersion,
            currentBuild: currentBuildNumber
        )
        if isNewer {
            availableRelease = release
            state = .available(release)
            if let encoded = try? JSONEncoder().encode(release) {
                defaults.set(encoded, forKey: DefaultsKeys.cachedReleaseData)
            }
        } else {
            clearCachedFallbackRelease()
            availableRelease = nil
            state = .upToDate(checkedAt: checkedAt)
        }
    }

    private func restoreCachedFallbackReleaseIfStillNewer() {
        guard let data = defaults.data(forKey: DefaultsKeys.cachedReleaseData),
              let cached = try? JSONDecoder().decode(EdgeAppReleaseInfo.self, from: data) else {
            return
        }
        let stillNewer = EdgeAppSemVer.isNewer(
            candidateVersion: cached.version,
            candidateBuild: cached.buildNumber,
            thanCurrentVersion: currentVersion,
            currentBuild: currentBuildNumber
        )
        if stillNewer {
            availableRelease = cached
            state = .available(cached)
        } else {
            clearCachedFallbackRelease()
            availableRelease = nil
        }
    }

    private func clearCachedFallbackRelease() {
        defaults.removeObject(forKey: DefaultsKeys.cachedReleaseData)
    }

    private enum FetchOutcome: Sendable {
        case found(EdgeAppReleaseInfo, etag: String?, isGitHubAPI: Bool)
        case notModified
        case noRelease
        case unavailable(String)
    }

    private nonisolated static func fetchRemoteRelease(
        url: URL,
        etag: String?,
        userAgent: String,
        isGitHubAPI: Bool
    ) async -> FetchOutcome {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 12
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        if isGitHubAPI {
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        } else {
            request.setValue("application/rss+xml, application/xml, text/xml;q=0.9", forHTTPHeaderField: "Accept")
        }
        if let etag, !etag.isEmpty {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return .unavailable("无效的网络响应")
            }
            if http.statusCode == 304 {
                return .notModified
            }
            guard (200...299).contains(http.statusCode) else {
                return .unavailable("HTTP \(http.statusCode)")
            }

            let newETag = http.value(forHTTPHeaderField: "ETag")
            if isGitHubAPI {
                if let release = EdgeAppcastParser.parseGitHubLatestRelease(from: data) {
                    return .found(release, etag: newETag, isGitHubAPI: true)
                }
                return .noRelease
            } else {
                let latest = try EdgeAppcastParser.latestCompatibleRelease(from: data)
                if let latest {
                    return .found(latest, etag: newETag, isGitHubAPI: false)
                }
                return .noRelease
            }
        } catch {
            return .unavailable(error.localizedDescription)
        }
    }

    // MARK: - Appcast Item Mapping

    private nonisolated static func releaseInfo(from item: SUAppcastItem) -> EdgeAppReleaseInfo {
        let fallbackURL = URL(string: EdgeAppUpdateEnvironment.defaultReleasesPageURLString)
        let notesURL = item.releaseNotesURL ?? item.infoURL ?? fallbackURL
        let summary = EdgeAppcastParser.sanitizeReleaseNotes(item.itemDescription ?? "")
        let byteSize: Int64? = item.contentLength > 0 ? Int64(clamping: item.contentLength) : nil
        return EdgeAppReleaseInfo(
            version: item.displayVersionString,
            buildNumber: item.versionString,
            title: item.title,
            releaseNotesSummary: summary,
            releaseURL: notesURL,
            downloadURL: item.fileURL,
            edSignature: nil,
            contentLength: byteSize,
            minimumSystemVersion: item.minimumSystemVersion,
            publishedAt: item.date
        )
    }
}

// MARK: - SPUUpdaterDelegate

extension EdgeAppUpdateManager: SPUUpdaterDelegate {
    public func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        let info = Self.releaseInfo(from: item)
        self.availableRelease = info
        self.lastCheckedAt = Date()
        self.state = .available(info)
    }

    public func updaterDidNotFindUpdate(_ updater: SPUUpdater) {
        let now = Date()
        self.availableRelease = nil
        self.lastCheckedAt = now
        self.state = .upToDate(checkedAt: now)
    }

    public func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: any Error) {
        let now = Date()
        self.availableRelease = nil
        self.lastCheckedAt = now
        self.state = .upToDate(checkedAt: now)
    }

    public func updater(_ updater: SPUUpdater, willDownloadUpdate item: SUAppcastItem, with request: NSMutableURLRequest) {
        self.state = .installing
    }

    public func updater(_ updater: SPUUpdater, willExtractUpdate item: SUAppcastItem) {
        self.state = .installing
    }

    public func updater(_ updater: SPUUpdater, willInstallUpdate item: SUAppcastItem) {
        self.state = .installing
    }

    public func updater(_ updater: SPUUpdater, failedToDownloadUpdate item: SUAppcastItem, error: any Error) {
        self.state = .failed(error.localizedDescription)
    }

    public func userDidCancelDownload(_ updater: SPUUpdater) {
        if let release = self.availableRelease {
            self.state = .available(release)
        } else {
            self.state = .idle
        }
    }

    public func updater(
        _ updater: SPUUpdater,
        didFinishUpdateCycleFor updateCheck: SPUUpdateCheck,
        error: (any Error)?
    ) {
        let now = Date()
        self.lastCheckedAt = now

        guard let error else {
            if case .checking = self.state, let release = self.availableRelease {
                self.state = .available(release)
            } else if case .checking = self.state {
                self.state = .upToDate(checkedAt: now)
            }
            return
        }

        let nsError = error as NSError
        if nsError.domain == SUSparkleErrorDomain {
            let code = OSStatus(nsError.code)
            if code == SUError.noUpdateError.rawValue {
                self.availableRelease = nil
                self.state = .upToDate(checkedAt: now)
                return
            }
            if code == SUError.installationCanceledError.rawValue {
                if let release = self.availableRelease {
                    self.state = .available(release)
                } else {
                    self.state = .idle
                }
                return
            }
        }

        if updateCheck == .updates {
            self.state = .failed(error.localizedDescription)
        } else if let release = self.availableRelease {
            self.state = .available(release)
        } else {
            self.state = .idle
        }
    }
}

// MARK: - SPUStandardUserDriverDelegate (Gentle Scheduled Reminders)

extension EdgeAppUpdateManager: SPUStandardUserDriverDelegate {
    /// Enables Sparkle 2 gentle reminders so scheduled background checks light up the top-bar
    /// update arrow instead of stealing focus with a modal dialog.
    nonisolated public var supportsGentleScheduledUpdateReminders: Bool {
        true
    }

    nonisolated public func standardUserDriverShouldHandleShowingScheduledUpdate(
        _ update: SUAppcastItem,
        andInImmediateFocus immediateFocus: Bool
    ) -> Bool {
        // Always defer scheduled updates to our subtle top-bar arrow button.
        // User-initiated checks (`checkForUpdates`) are still handled directly by Sparkle's UI.
        false
    }

    nonisolated public func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool,
        forUpdate update: SUAppcastItem,
        state: SPUUserUpdateState
    ) {
        let info = Self.releaseInfo(from: update)
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.availableRelease = info
            if !handleShowingUpdate {
                self.state = .available(info)
            }
        }
    }

    nonisolated public func standardUserDriverWillFinishUpdateSession() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            if case .installing = self.state {
                if let release = self.availableRelease {
                    self.state = .available(release)
                } else {
                    self.state = .idle
                }
            }
        }
    }
}
