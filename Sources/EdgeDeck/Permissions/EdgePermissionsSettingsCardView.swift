import EdgeDeckCore
import SwiftUI

/// Compact, glass-styled Permissions & Launch-at-Login card designed for embedding in
/// Left Dock Settings (`EdgeWorkspaceInlineSettingsView`), Right Drawer Settings (`EdgeDrawerView`),
/// and MenuBar quick settings.
///
/// Performs strictly silent read-only status refresh on appear (zero cold-start TCC, zero background timers).
public struct EdgePermissionsSettingsCardView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    @ObservedObject public var preferences: EdgeDeckPreferences
    @ObservedObject public var skinStore: EdgeSkinStore
    @ObservedObject public var screenshotStore: EdgeScreenshotShelfStore
    @ObservedObject public var permissionManager: EdgePermissionManager

    public let onScreenshotFolderChanged: (@MainActor () -> Void)?
    public let onOpenOnboarding: (@MainActor () -> Void)?
    public let onStatusNotice: (@MainActor (String) -> Void)?

    public init(
        preferences: EdgeDeckPreferences,
        skinStore: EdgeSkinStore = .shared,
        screenshotStore: EdgeScreenshotShelfStore = .shared,
        permissionManager: EdgePermissionManager = .shared,
        onScreenshotFolderChanged: (@MainActor () -> Void)? = nil,
        onOpenOnboarding: (@MainActor () -> Void)? = nil,
        onStatusNotice: (@MainActor (String) -> Void)? = nil
    ) {
        self.preferences = preferences
        self.skinStore = skinStore
        self.screenshotStore = screenshotStore
        self.permissionManager = permissionManager
        self.onScreenshotFolderChanged = onScreenshotFolderChanged
        self.onOpenOnboarding = onOpenOnboarding
        self.onStatusNotice = onStatusNotice
    }

    private var tokens: EdgeSkinTokens {
        EdgeChromePalette.tokens(for: appearanceMode, activeSkin: activeSkin, colorScheme: colorScheme)
    }

    public var body: some View {
        let tokens = self.tokens
        let summary = permissionManager.summary
        let summaryColor = EdgeChromePalette.toneColor(summary.tone, for: tokens)
        let loginStatus = permissionManager.loginItemStatus
        let loginToneColor = EdgeChromePalette.toneColor(loginStatus.tone, for: tokens)
        let errorColor = EdgeChromePalette.toneColor("error", for: tokens)

        EdgeGlassCard(cornerRadius: EdgeArchitecturalMetrics.innerCardCornerRadius, padding: 13) {
            VStack(alignment: .leading, spacing: 9) {
                // Header
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.shield.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(tokens.accent)

                    Text("系统权限与开机启动")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(tokens.primaryText)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    Text(summary.compactBadgeText)
                        .font(.system(size: 10, weight: .semibold).monospacedDigit())
                        .foregroundStyle(summaryColor)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .background(
                            Capsule(style: .continuous)
                                .fill(summaryColor.opacity(tokens.isDark ? 0.16 : 0.11))
                        )
                        .fixedSize()
                }

                // 3 Optional Permissions Status Rows
                VStack(spacing: 6) {
                    ForEach(permissionManager.optionalItems) { item in
                        compactPermissionRow(item: item, tokens: tokens)
                    }
                }

                Divider().overlay(tokens.hairline)

                // Launch at Login Toggle (`SMAppService.mainApp`)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 1.5) {
                            HStack(spacing: 5) {
                                Text("开机自动启动")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(tokens.primaryText)

                                Text(loginStatus.displayLabel)
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(loginToneColor)
                                    .padding(.horizontal, 5.5)
                                    .padding(.vertical, 1.5)
                                    .background(
                                        Capsule(style: .continuous)
                                            .fill(loginToneColor.opacity(tokens.isDark ? 0.15 : 0.10))
                                    )
                                    .fixedSize()
                            }

                            if let err = permissionManager.loginItemErrorMessage, !err.isEmpty {
                                Text(err)
                                    .font(.system(size: 10))
                                    .foregroundStyle(errorColor)
                                    .fixedSize(horizontal: false, vertical: true)
                            } else if loginStatus == .requiresApproval || loginStatus == .unavailable {
                                Text(loginStatus.hintText)
                                    .font(.system(size: 10))
                                    .foregroundStyle(tokens.tertiaryText)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }

                        Spacer(minLength: 4)

                        Toggle(
                            "",
                            isOn: Binding(
                                get: { permissionManager.loginItemStatus.isEnabled },
                                set: { enabled in
                                    let ok = permissionManager.setLaunchAtLogin(enabled)
                                    if ok, let notice = permissionManager.lastNoticeMessage {
                                        onStatusNotice?(notice)
                                    } else if let err = permissionManager.loginItemErrorMessage {
                                        onStatusNotice?(err)
                                    }
                                }
                            )
                        )
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .disabled(!loginStatus.canToggle)
                        .accessibilityIdentifier("edgedeck.permissions.card.launchAtLogin")
                    }

                    if loginStatus == .requiresApproval {
                        Button("打开系统登录项批准") {
                            _ = permissionManager.openLoginItemsSettings()
                        }
                        .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                    }
                }

                Divider().overlay(tokens.hairline)

                // Zero-TCC Reassurance Micro-Caption
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(EdgeChromePalette.toneColor("ok", for: tokens))
                    Text("贴边呼出、快捷键、应用/工程扫描与软链均免权限即用")
                        .font(.system(size: 10))
                        .foregroundStyle(tokens.tertiaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }

                // Footer Actions
                HStack(spacing: 6) {
                    Button("打开引导向导") {
                        openOnboardingWindow()
                    }
                    .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                    .accessibilityIdentifier("edgedeck.permissions.card.openOnboarding")

                    Spacer(minLength: 4)

                    Button("刷新状态") {
                        permissionManager.refreshStatuses(preferences: preferences)
                        onStatusNotice?("已刷新系统权限状态（\(permissionManager.summary.badgeText)）")
                    }
                    .buttonStyle(EdgeTextActionButtonStyle())
                    .accessibilityIdentifier("edgedeck.permissions.card.refresh")
                }
            }
        }
        .onAppear {
            permissionManager.refreshStatuses(preferences: preferences)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("edgedeck.permissions.settingsCard")
    }

    private func compactPermissionRow(item: EdgePermissionItemInfo, tokens: EdgeSkinTokens) -> some View {
        let dotColor = EdgeChromePalette.toneColor(item.status.tone, for: tokens)

        return HStack(spacing: 8) {
            Circle()
                .fill(dotColor)
                .frame(width: 6.5, height: 6.5)

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(item.title)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(tokens.primaryText)
                        .lineLimit(1)

                    Text(item.status.displayLabel)
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(dotColor)
                        .lineLimit(1)
                }

                if let detail = item.detailText, !detail.isEmpty {
                    Text(detail)
                        .font(.system(size: 10))
                        .foregroundStyle(tokens.tertiaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }

            Spacer(minLength: 4)

            if let actionLabel = item.compactActionTitle {
                Button(actionLabel) {
                    triggerAction(for: item.kind)
                }
                .buttonStyle(EdgeTextActionButtonStyle(prominent: item.status == .notGranted))
                .accessibilityIdentifier("edgedeck.permissions.card.action.\(item.kind.rawValue)")
            } else {
                Image(systemName: item.status.symbolName)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(dotColor)
                    .help(item.status.displayLabel)
            }
        }
        .padding(.vertical, 2)
    }

    private func triggerAction(for kind: EdgePermissionKind) {
        switch kind {
        case .accessibility:
            permissionManager.authorizeAccessibility(preferences: preferences)
            onStatusNotice?("已打开辅助功能设置并显示悬浮拖拽授权卡")
        case .screenRecording:
            permissionManager.authorizeScreenRecording(preferences: preferences)
            onStatusNotice?("已打开录屏设置并显示悬浮拖拽授权卡")
        case .screenshotFolder:
            if let url = permissionManager.authorizeScreenshotFolder(
                preferences: preferences,
                screenshotStore: screenshotStore,
                onChanged: onScreenshotFolderChanged
            ) {
                onStatusNotice?("已授权 EdgeDeck 读取截图目录：\(url.lastPathComponent)")
            }
        case .zeroTCCCore:
            break
        }
    }

    private func openOnboardingWindow() {
        if let onOpenOnboarding {
            onOpenOnboarding()
        } else {
            EdgePermissionOnboardingWindowController.shared.show(
                preferences: preferences,
                skinStore: skinStore,
                screenshotStore: screenshotStore,
                permissionManager: permissionManager,
                onScreenshotFolderChanged: onScreenshotFolderChanged
            )
        }
    }
}
