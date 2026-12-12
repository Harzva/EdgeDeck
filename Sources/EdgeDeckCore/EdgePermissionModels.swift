import Foundation

/// System permission categories displayed in EdgeDeck's Permission Transparency Center.
public enum EdgePermissionKind: String, CaseIterable, Codable, Identifiable, Equatable, Sendable {
    case accessibility
    case screenRecording
    case screenshotFolder
    case zeroTCCCore

    public var id: String { rawValue }

    /// Optional permissions the user may choose to grant for enhanced workflows.
    public static let optionalPermissions: [EdgePermissionKind] = [
        .accessibility,
        .screenRecording,
        .screenshotFolder,
    ]

    /// True for the 3 optional permissions; false for the always-ready zero-TCC core capabilities row.
    public var isOptionalPermission: Bool {
        self != .zeroTCCCore
    }

    /// True when macOS System Settings accepts dragging `EdgeDeck.app` directly into the privacy list.
    public var requiresDragFallback: Bool {
        switch self {
        case .accessibility, .screenRecording:
            return true
        case .screenshotFolder, .zeroTCCCore:
            return false
        }
    }

    /// Exact macOS System Settings deep-link URL string, when applicable.
    public var deepLinkURLString: String? {
        switch self {
        case .accessibility:
            return "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        case .screenRecording:
            return "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        case .screenshotFolder, .zeroTCCCore:
            return nil
        }
    }

    /// Parsed macOS System Settings deep-link URL, when applicable.
    public var deepLinkURL: URL? {
        deepLinkURLString.flatMap(URL.init(string:))
    }

    public var defaultTitle: String {
        switch self {
        case .accessibility:
            return "辅助功能"
        case .screenRecording:
            return "录屏与系统录音"
        case .screenshotFolder:
            return "截图目录访问"
        case .zeroTCCCore:
            return "开箱即用 · 零权限核心能力"
        }
    }

    public var paneDisplayName: String {
        switch self {
        case .accessibility:
            return "隐私与安全性 → 辅助功能"
        case .screenRecording:
            return "隐私与安全性 → 录屏与系统录音"
        case .screenshotFolder:
            return "安全书签目录授权"
        case .zeroTCCCore:
            return "免授权核心引擎"
        }
    }

    public var defaultSubtitle: String {
        switch self {
        case .accessibility:
            return "用于「固定并排推开（共用一屏）」自动避让前台窗口"
        case .screenRecording:
            return "用于点选窗口录屏、实时窗口识别与自定义区域录制"
        case .screenshotFolder:
            return "用于读取左侧「截图暂存架」中的 macOS 系统截图；不会改变系统截图保存位置"
        case .zeroTCCCore:
            return "贴边呼出、全局快捷键、应用/工程/Git 只读扫描、剪贴板、零拷贝软链均免权限即用"
        }
    }

    public var symbolName: String {
        switch self {
        case .accessibility:
            return "figure.stand.line.dotted.figure.stand"
        case .screenRecording:
            return "record.circle"
        case .screenshotFolder:
            return "folder.badge.person.crop"
        case .zeroTCCCore:
            return "checkmark.shield.fill"
        }
    }

    /// Single-line Chinese instruction shown inside the floating drag-to-authorize card.
    public var dragGuideInstruction: String? {
        switch self {
        case .accessibility:
            return "系统设置已有 EdgeDeck 直接打开开关；若未出现，将下方芯片拖进列表再开启。"
        case .screenRecording:
            return "在「录屏与系统录音」中开启 EdgeDeck。列表里没有时，把下方应用拖进去。系统提示重新打开时，选择「退出并重新打开」。"
        case .screenshotFolder, .zeroTCCCore:
            return nil
        }
    }
}

/// Tri-state permission status presented across onboarding, settings cards, and diagnostics.
public enum EdgePermissionStatus: String, Codable, Equatable, Sendable {
    case granted
    case notGranted
    case notRequired

    public var displayLabel: String {
        switch self {
        case .granted:
            return "已授权"
        case .notGranted:
            return "未授权"
        case .notRequired:
            return "免权限"
        }
    }

    public var tone: String {
        switch self {
        case .granted:
            return "ok"
        case .notGranted:
            return "warn"
        case .notRequired:
            return "info"
        }
    }

    public var symbolName: String {
        switch self {
        case .granted:
            return "checkmark.circle.fill"
        case .notGranted:
            return "exclamationmark.circle.fill"
        case .notRequired:
            return "sparkles"
        }
    }

    /// True when the capability can be used right now without additional user authorization.
    public var isReady: Bool {
        switch self {
        case .granted, .notRequired:
            return true
        case .notGranted:
            return false
        }
    }
}

/// Pure, testable snapshot describing one row in EdgeDeck's Permission Transparency Center.
public struct EdgePermissionItemInfo: Identifiable, Equatable, Sendable {
    public let id: String
    public let kind: EdgePermissionKind
    public let title: String
    public let subtitle: String
    public let detailText: String?
    public let symbolName: String
    public let deepLinkURL: URL?
    public let requiresDragFallback: Bool
    public let status: EdgePermissionStatus

    public init(
        id: String? = nil,
        kind: EdgePermissionKind,
        title: String? = nil,
        subtitle: String? = nil,
        detailText: String? = nil,
        symbolName: String? = nil,
        deepLinkURL: URL? = nil,
        requiresDragFallback: Bool? = nil,
        status: EdgePermissionStatus
    ) {
        self.id = id ?? kind.rawValue
        self.kind = kind
        self.title = title ?? kind.defaultTitle
        self.subtitle = subtitle ?? kind.defaultSubtitle
        self.detailText = detailText
        self.symbolName = symbolName ?? kind.symbolName
        self.deepLinkURL = deepLinkURL ?? kind.deepLinkURL
        self.requiresDragFallback = requiresDragFallback ?? kind.requiresDragFallback
        self.status = status
    }

    /// Action button title appropriate for the current permission kind and status, or `nil` when no action is needed.
    public var primaryActionTitle: String? {
        switch kind {
        case .accessibility, .screenRecording:
            return status == .granted ? nil : "去授权"
        case .screenshotFolder:
            switch status {
            case .notGranted:
                return "选择目录"
            case .granted:
                return "更改目录"
            case .notRequired:
                return "自定义目录"
            }
        case .zeroTCCCore:
            return nil
        }
    }

    /// Compact button label suited for narrow sidebar settings cards.
    public var compactActionTitle: String? {
        switch kind {
        case .accessibility, .screenRecording:
            return status == .granted ? nil : "去授权"
        case .screenshotFolder:
            switch status {
            case .notGranted:
                return "选择目录"
            case .granted:
                return "更改"
            case .notRequired:
                return nil
            }
        case .zeroTCCCore:
            return nil
        }
    }
}

/// Launch-at-Login state backed by `SMAppService.mainApp`.
public enum EdgeLoginItemStatus: String, Codable, Equatable, Sendable {
    case enabled
    case disabled
    case requiresApproval
    case unavailable

    public var isEnabled: Bool {
        self == .enabled
    }

    public var canToggle: Bool {
        self != .unavailable
    }

    public var displayLabel: String {
        switch self {
        case .enabled:
            return "已开启"
        case .disabled:
            return "未开启"
        case .requiresApproval:
            return "待系统批准"
        case .unavailable:
            return "仅正式打包版可用"
        }
    }

    public var tone: String {
        switch self {
        case .enabled:
            return "ok"
        case .disabled:
            return "neutral"
        case .requiresApproval:
            return "warn"
        case .unavailable:
            return "neutral"
        }
    }

    public var hintText: String {
        switch self {
        case .enabled:
            return "登录 macOS 时将自动静默驻留后台（零弹窗、零闲置 CPU）"
        case .disabled:
            return "开启后登录 macOS 时自动准备贴边甲板与全局快捷键"
        case .requiresApproval:
            return "已在系统登录项登记，请在「系统设置 → 通用 → 登录项」中允许 EdgeDeck"
        case .unavailable:
            return "从已打包的 EdgeDeck.app 启动后可配置开机自动启动"
        }
    }
}

/// Aggregated badge counts over optional permissions (excludes the always-ready `.zeroTCCCore` strip).
public struct EdgePermissionSummary: Equatable, Sendable {
    public let totalOptionalCount: Int
    public let grantedCount: Int
    public let notRequiredCount: Int
    public let missingCount: Int

    public var readyOptionalCount: Int {
        grantedCount + notRequiredCount
    }

    public var allOptionalReady: Bool {
        missingCount == 0
    }

    public var badgeText: String {
        if totalOptionalCount > 0 && allOptionalReady {
            return "全部就绪 (\(readyOptionalCount)/\(totalOptionalCount))"
        }
        return "\(readyOptionalCount)/\(totalOptionalCount) 已就绪"
    }

    public var compactBadgeText: String {
        if totalOptionalCount > 0 && allOptionalReady {
            return "已就绪"
        }
        return "\(readyOptionalCount)/\(totalOptionalCount)"
    }

    public var tone: String {
        allOptionalReady ? "ok" : "warn"
    }

    public init(
        totalOptionalCount: Int,
        grantedCount: Int,
        notRequiredCount: Int,
        missingCount: Int
    ) {
        self.totalOptionalCount = max(0, totalOptionalCount)
        self.grantedCount = max(0, grantedCount)
        self.notRequiredCount = max(0, notRequiredCount)
        self.missingCount = max(0, missingCount)
    }

    public static func from(items: [EdgePermissionItemInfo]) -> EdgePermissionSummary {
        let optional = items.filter { $0.kind.isOptionalPermission }
        var granted = 0
        var notRequired = 0
        var missing = 0
        for item in optional {
            switch item.status {
            case .granted:
                granted += 1
            case .notRequired:
                notRequired += 1
            case .notGranted:
                missing += 1
            }
        }
        return EdgePermissionSummary(
            totalOptionalCount: optional.count,
            grantedCount: granted,
            notRequiredCount: notRequired,
            missingCount: missing
        )
    }
}

/// Pure catalog builders and URL helpers with zero TCC or UI side effects.
public enum EdgePermissionCatalog {
    public static let systemSettingsSecurityURLString = "x-apple.systempreferences:com.apple.preference.security"
    public static let systemSettingsSecurityURL = URL(string: systemSettingsSecurityURLString)!
    public static let loginItemsSettingsURLString = "x-apple.systempreferences:com.apple.LoginItems-Settings.extension"
    public static let loginItemsSettingsURL = URL(string: loginItemsSettingsURLString)!

    /// Returns the deep-link URL for a permission kind, or the general Privacy & Security fallback URL.
    public static func resolvedSettingsURL(for kind: EdgePermissionKind) -> URL {
        kind.deepLinkURL ?? systemSettingsSecurityURL
    }

    /// Evaluates screenshot folder authorization state strictly from paths without touching disk or triggering TCC.
    public static func evaluateScreenshotFolderState(
        authorizedFolderPath: String?,
        systemScreencaptureURL: URL,
        homeDirectoryURL: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> (status: EdgePermissionStatus, detailText: String) {
        if let trimmed = authorizedFolderPath?.trimmingCharacters(in: .whitespacesAndNewlines),
           !trimmed.isEmpty {
            let folderURL = URL(fileURLWithPath: trimmed, isDirectory: true).standardizedFileURL
            let name = folderURL.lastPathComponent
            let display = name.isEmpty ? folderURL.path : name
            return (.granted, "已授权读取：\(display)")
        }

        let normalizedSystem = systemScreencaptureURL.standardizedFileURL
        let folderName = normalizedSystem.lastPathComponent
        let display = folderName.isEmpty ? normalizedSystem.path : folderName

        if EdgeAppPaths.isTCCProtectedDirectory(normalizedSystem, homeDirectoryURL: homeDirectoryURL) {
            return (.notGranted, "读取系统截图目录（\(display)）受隐私保护，需手动授权")
        }
        return (.notRequired, "可直接读取系统截图目录（\(display)），不会改变其保存位置")
    }

    /// Builds the ordered 4-item permission transparency list from pure read-only inputs.
    public static func makeItems(
        accessibilityGranted: Bool,
        screenRecordingGranted: Bool,
        authorizedScreenshotFolderPath: String?,
        systemScreencaptureURL: URL,
        homeDirectoryURL: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [EdgePermissionItemInfo] {
        let screenshotState = evaluateScreenshotFolderState(
            authorizedFolderPath: authorizedScreenshotFolderPath,
            systemScreencaptureURL: systemScreencaptureURL,
            homeDirectoryURL: homeDirectoryURL
        )

        return [
            EdgePermissionItemInfo(
                kind: .accessibility,
                detailText: accessibilityGranted ? "并排推开与自动避让已就绪" : "仅在使用「固定并排推开（共用一屏）」时需要",
                status: accessibilityGranted ? .granted : .notGranted
            ),
            EdgePermissionItemInfo(
                kind: .screenRecording,
                detailText: screenRecordingGranted ? "窗口与区域录屏已就绪" : "仅在使用点选窗口录屏或区域录屏时需要",
                status: screenRecordingGranted ? .granted : .notGranted
            ),
            EdgePermissionItemInfo(
                kind: .screenshotFolder,
                detailText: screenshotState.detailText,
                status: screenshotState.status
            ),
            EdgePermissionItemInfo(
                kind: .zeroTCCCore,
                detailText: "首次冷启动不弹任何系统权限框，不运行后台轮询定时器",
                status: .notRequired
            ),
        ]
    }
}

/// User actions that dismiss the first-run onboarding window.
public enum EdgePermissionOnboardingDismissAction: String, Equatable, Sendable {
    case deferForLater
    case completeAndEnter
    case windowClosed
}

/// Pure launch and dismissal policy ensuring onboarding never blocks tests, CLI, or snapshot automation.
public enum EdgePermissionOnboardingPolicy {
    public static let disableOnboardingEnvKey = "EDGEDECK_DISABLE_ONBOARDING"

    public static func shouldPresentOnLaunch(
        hasCompletedOnboarding: Bool,
        arguments: [String],
        environment: [String: String]
    ) -> Bool {
        guard !hasCompletedOnboarding else { return false }

        if arguments.contains("--cli") {
            return false
        }
        if arguments.contains(where: { $0.hasPrefix("--snapshot-") }) {
            return false
        }
        if environment["XCTestConfigurationFilePath"] != nil
            || environment["XCTestBundlePath"] != nil
            || environment["XCTestSessionIdentifier"] != nil {
            return false
        }
        if let disabled = environment[disableOnboardingEnvKey]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           disabled == "1" || disabled == "true" || disabled == "yes" {
            return false
        }
        return true
    }

    /// Both "稍后设置", "完成进入", and closing the window persist completion so onboarding never nags repeatedly.
    public static func shouldPersistCompletion(for action: EdgePermissionOnboardingDismissAction) -> Bool {
        switch action {
        case .deferForLater, .completeAndEnter, .windowClosed:
            return true
        }
    }
}
