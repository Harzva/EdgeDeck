import AppKit
import ApplicationServices
import Combine
import CoreGraphics
import EdgeDeckCore
import Foundation
import ServiceManagement

/// Centralized, strictly read-only-by-default Permission Transparency & Launch-at-Login manager.
///
/// Architectural guarantees:
/// - **Zero Cold-Start TCC**: `refreshStatuses(preferences:)` ONLY performs silent read-only checks
///   (`AXIsProcessTrustedWithOptions` with `prompt: false`, `CGPreflightScreenCaptureAccess()`,
///   non-touching screencapture `UserDefaults` inspection, and `SMAppService.mainApp.status`).
/// - **0.0% idle CPU**: runs zero background timers; refreshes strictly on explicit view appearance,
///   user clicks, or drag-guide grant callbacks.
@MainActor
public final class EdgePermissionManager: ObservableObject {
    public static let shared = EdgePermissionManager()

    @Published public private(set) var items: [EdgePermissionItemInfo] = []
    @Published public private(set) var loginItemStatus: EdgeLoginItemStatus = .unavailable
    @Published public private(set) var loginItemErrorMessage: String?
    @Published public private(set) var lastNoticeMessage: String?
    @Published public private(set) var lastRefreshedAt: Date?

    // System Settings can terminate the app before the authorization call returns.
    private static let resumeRecorderKey = "EdgeDeck.resumeRecorderAfterScreenAuthorization"

    static func takeRecentRecorderAuthorization(defaults: UserDefaults = .standard, now: Date = Date()) -> Bool {
        defer { defaults.removeObject(forKey: resumeRecorderKey) }
        guard let start = defaults.object(forKey: resumeRecorderKey) as? Date else { return false }
        return (0...900).contains(now.timeIntervalSince(start))
    }

    static func markRecorderAuthorization(defaults: UserDefaults = .standard, now: Date = Date()) {
        defaults.set(now, forKey: resumeRecorderKey)
    }

    private let paths: EdgeAppPaths
    private let screencaptureDefaults: UserDefaults?

    public init(
        paths: EdgeAppPaths = .shared,
        screencaptureDefaults: UserDefaults? = UserDefaults(suiteName: "com.apple.screencapture")
    ) {
        self.paths = paths
        self.screencaptureDefaults = screencaptureDefaults
        refreshStatuses(preferences: .shared)
    }

    // MARK: - Derived State

    public var optionalItems: [EdgePermissionItemInfo] {
        items.filter { $0.kind.isOptionalPermission }
    }

    public var coreCapabilityItem: EdgePermissionItemInfo? {
        items.first { $0.kind == .zeroTCCCore }
    }

    public var summary: EdgePermissionSummary {
        EdgePermissionSummary.from(items: items)
    }

    public var isAccessibilityGranted: Bool {
        status(for: .accessibility) == .granted
    }

    public var isScreenRecordingGranted: Bool {
        status(for: .screenRecording) == .granted
    }

    public var isScreenshotFolderReady: Bool {
        status(for: .screenshotFolder).isReady
    }

    public func item(for kind: EdgePermissionKind) -> EdgePermissionItemInfo? {
        items.first { $0.kind == kind }
    }

    public func status(for kind: EdgePermissionKind) -> EdgePermissionStatus {
        item(for: kind)?.status ?? .notGranted
    }

    public func clearNotice() {
        lastNoticeMessage = nil
    }

    // MARK: - Strictly Read-Only Silent Refresh (Zero TCC Prompts)

    /// Refreshes all permission statuses and Launch-at-Login state silently without ever displaying TCC prompts.
    public func refreshStatuses(preferences: EdgeDeckPreferences = .shared) {
        let accessibilityGranted = EdgePushAsideManager.shared.isAccessibilityTrusted()
        let screenRecordingGranted = EdgeScreenRecorderEngine.hasScreenRecordingPermission()
        let screencaptureURL = paths.systemScreencaptureLocation(defaults: screencaptureDefaults)

        items = EdgePermissionCatalog.makeItems(
            accessibilityGranted: accessibilityGranted,
            screenRecordingGranted: screenRecordingGranted,
            authorizedScreenshotFolderPath: preferences.screenshotAuthorizedFolderPath,
            systemScreencaptureURL: screencaptureURL,
            homeDirectoryURL: paths.homeDirectoryURL
        )

        loginItemStatus = Self.readLoginItemStatus()
        lastRefreshedAt = Date()
    }

    // MARK: - Explicit User-Triggered Authorization Actions

    /// Requests Accessibility trust, opens the macOS Accessibility privacy pane, and floats the drag guide card.
    /// Call ONLY in response to an explicit user click.
    public func authorizeAccessibility(preferences: EdgeDeckPreferences = .shared) {
        lastNoticeMessage = nil
        _ = EdgePushAsideManager.shared.requestAccessibilityPrompt()
        let opened = openSystemSettingsPane(for: .accessibility)
        if !opened {
            lastNoticeMessage = "未能自动跳转系统设置，请手动前往「系统设置 → 隐私与安全性 → 辅助功能」"
        }

        EdgePermissionDragGuideController.shared.show(
            for: .accessibility,
            appURL: Self.resolvedAppBundleURL(),
            onGranted: { [weak self] in
                guard let self else { return }
                self.refreshStatuses(preferences: preferences)
                self.lastNoticeMessage = "辅助功能已授权，并排推开功能已就绪"
            },
            onOpenSettingsFallback: { [weak self] in
                _ = self?.openSystemSettingsPane(for: .accessibility)
            }
        )

        refreshStatuses(preferences: preferences)
    }

    /// Requests Screen Recording registration, opens the Screen Recording privacy pane, and floats the drag guide card.
    /// Call ONLY in response to an explicit user click.
    public func authorizeScreenRecording(preferences: EdgeDeckPreferences = .shared) {
        lastNoticeMessage = nil
        Self.markRecorderAuthorization()
        let wasGranted = EdgeScreenRecorderEngine.hasScreenRecordingPermission()
        if !wasGranted {
            _ = CGRequestScreenCaptureAccess()
        }
        if !openSystemSettingsPane(for: .screenRecording) {
            lastNoticeMessage = "请打开「系统设置 → 隐私与安全性 → 录屏与系统录音」"
        }

        EdgePermissionDragGuideController.shared.show(
            for: .screenRecording,
            appURL: Self.resolvedAppBundleURL(),
            isReauthorizing: wasGranted,
            onGranted: { [weak self] in
                guard let self else { return }
                self.refreshStatuses(preferences: preferences)
                UserDefaults.standard.removeObject(forKey: Self.resumeRecorderKey)
                self.lastNoticeMessage = "录屏与系统录音已授权，窗口录屏已就绪"
            },
            onOpenSettingsFallback: { [weak self] in
                _ = self?.openSystemSettingsPane(for: .screenRecording)
            }
        )

        refreshStatuses(preferences: preferences)
    }

    /// Opens `NSOpenPanel` to select & persist a security-scoped screenshot folder bookmark.
    /// Call ONLY in response to an explicit user click.
    @discardableResult
    public func authorizeScreenshotFolder(
        preferences: EdgeDeckPreferences = .shared,
        screenshotStore: EdgeScreenshotShelfStore = .shared,
        onChanged: (@MainActor () -> Void)? = nil
    ) -> URL? {
        lastNoticeMessage = nil

        let panel = NSOpenPanel()
        panel.title = "授权读取系统截图目录"
        panel.message = "选择 macOS 当前截图保存目录。EdgeDeck 只会在你授权后读取其中的图片，不会修改 macOS 的截图保存位置。"
        panel.prompt = "授权读取"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.level = .modalPanel
        panel.directoryURL = screenshotStore.systemScreencaptureDirectory

        NSApplication.shared.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let selectedURL = panel.url else {
            return nil
        }

        let standardized = selectedURL.standardizedFileURL
        screenshotStore.authorizeFolder(standardized, storeBookmark: true)
        if screenshotStore.preferences !== preferences {
            preferences.setAuthorizedScreenshotFolder(
                url: standardized,
                bookmark: screenshotStore.preferences.screenshotAuthorizedFolderBookmark
            )
        }

        refreshStatuses(preferences: preferences)
        lastNoticeMessage = "已授权 EdgeDeck 读取截图目录：\(standardized.lastPathComponent)"
        onChanged?()
        return standardized
    }

    /// Clears the stored external screenshot folder authorization bookmark.
    public func clearAuthorizedScreenshotFolder(
        preferences: EdgeDeckPreferences = .shared,
        screenshotStore: EdgeScreenshotShelfStore = .shared,
        onChanged: (@MainActor () -> Void)? = nil
    ) {
        screenshotStore.clearAuthorizedFolder()
        if screenshotStore.preferences !== preferences {
            preferences.clearAuthorizedScreenshotFolder()
        }
        refreshStatuses(preferences: preferences)
        lastNoticeMessage = "已取消 EdgeDeck 读取外部截图目录的授权"
        onChanged?()
    }

    /// Opens the specific System Settings privacy pane for `kind`, falling back safely to Security Settings.
    @discardableResult
    public func openSystemSettingsPane(for kind: EdgePermissionKind) -> Bool {
        if let targetURL = kind.deepLinkURL, NSWorkspace.shared.open(targetURL) {
            return true
        }
        if NSWorkspace.shared.open(EdgePermissionCatalog.systemSettingsSecurityURL) {
            return true
        }
        let systemSettingsPaths = [
            "/System/Applications/System Settings.app",
            "/System/Applications/System Preferences.app",
        ]
        for appPath in systemSettingsPaths where FileManager.default.fileExists(atPath: appPath) {
            let appURL = URL(fileURLWithPath: appPath)
            NSWorkspace.shared.openApplication(at: appURL, configuration: NSWorkspace.OpenConfiguration())
            return true
        }
        return false
    }

    /// Opens macOS System Settings → General → Login Items.
    @discardableResult
    public func openLoginItemsSettings() -> Bool {
        SMAppService.openSystemSettingsLoginItems()
        return true
    }

    /// Reveals the running `EdgeDeck.app` bundle in Finder.
    public func revealCurrentAppInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([Self.resolvedAppBundleURL()])
    }

    // MARK: - Launch at Login (`SMAppService.mainApp`)

    /// Enables or disables Launch at Login safely using `SMAppService.mainApp`.
    /// Never crashes when executed from an unsigned binary or unit test environment.
    @discardableResult
    public func setLaunchAtLogin(_ enabled: Bool) -> Bool {
        loginItemErrorMessage = nil

        guard Self.isRunningFromAppBundle else {
            loginItemStatus = .unavailable
            loginItemErrorMessage = "请从已打包的 EdgeDeck.app 启动后再配置开机自动启动"
            return false
        }

        let service = SMAppService.mainApp
        do {
            if enabled {
                if service.status != .enabled {
                    try service.register()
                }
            } else {
                if service.status == .enabled || service.status == .requiresApproval {
                    try service.unregister()
                }
            }
            let updated = Self.readLoginItemStatus()
            loginItemStatus = updated
            if enabled && updated == .requiresApproval {
                lastNoticeMessage = "已在系统登录项登记，请在「系统设置 → 通用 → 登录项」中允许 EdgeDeck"
            } else {
                lastNoticeMessage = enabled ? "已开启开机自动启动" : "已关闭开机自动启动"
            }
            return true
        } catch {
            let updated = Self.readLoginItemStatus()
            loginItemStatus = updated
            loginItemErrorMessage = Self.friendlyLoginItemErrorMessage(for: error, attemptedEnable: enabled)
            return false
        }
    }

    // MARK: - Helpers

    public nonisolated static var isRunningFromAppBundle: Bool {
        Bundle.main.bundleURL.pathExtension.lowercased() == "app"
    }

    public nonisolated static func readLoginItemStatus() -> EdgeLoginItemStatus {
        guard isRunningFromAppBundle else {
            return .unavailable
        }
        switch SMAppService.mainApp.status {
        case .enabled:
            return .enabled
        case .notRegistered:
            return .disabled
        case .requiresApproval:
            return .requiresApproval
        case .notFound:
            return .unavailable
        @unknown default:
            return .unavailable
        }
    }

    /// Resolves the best `.app` bundle URL for Finder reveal and drag-to-authorize chip payloads.
    public nonisolated static func resolvedAppBundleURL() -> URL {
        let fm = FileManager.default
        let mainBundleURL = Bundle.main.bundleURL.standardizedFileURL
        if mainBundleURL.pathExtension.lowercased() == "app",
           !mainBundleURL.path.contains("/AppTranslocation/"),
           fm.fileExists(atPath: mainBundleURL.path) {
            return mainBundleURL
        }

        if let execPath = Bundle.main.executablePath {
            var cursor = URL(fileURLWithPath: execPath).standardizedFileURL
            while cursor.path != "/" {
                if cursor.pathExtension.lowercased() == "app",
                   !cursor.path.contains("/AppTranslocation/"),
                   fm.fileExists(atPath: cursor.path) {
                    return cursor
                }
                cursor = cursor.deletingLastPathComponent()
            }
        }

        let installedCandidates = [
            URL(fileURLWithPath: "/Applications/EdgeDeck.app"),
            fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications/EdgeDeck.app"),
        ]
        if let found = installedCandidates.first(where: { fm.fileExists(atPath: $0.path) }) {
            return found
        }

        return mainBundleURL
    }

    private nonisolated static func friendlyLoginItemErrorMessage(
        for error: any Error,
        attemptedEnable: Bool
    ) -> String {
        let nsError = error as NSError
        let desc = nsError.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        if nsError.code == Int(kSMErrorInvalidSignature) {
            return "当前为本地开发签名版本，请在正式签名打包版中开启开机自启"
        }
        if nsError.code == Int(kSMErrorLaunchDeniedByUser) {
            return "系统已拒绝自启请求，请前往「系统设置 → 通用 → 登录项」手动允许"
        }
        let action = attemptedEnable ? "开启" : "关闭"
        if desc.isEmpty {
            return "\(action)开机自动启动失败，请稍后重试或前往系统登录项设置"
        }
        return "\(action)开机自动启动失败：\(desc)"
    }
}
