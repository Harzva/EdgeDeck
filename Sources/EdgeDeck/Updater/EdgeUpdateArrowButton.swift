import AppKit
import EdgeDeckCore
import SwiftUI

// MARK: - Top-Bar 1-Click Update Arrow Button (Raycast / Arc Style)

/// Subtle, zero-clutter top-bar update trigger.
/// Renders nothing while on the latest version; lights up with an accented downward-arrow badge
/// when a newer GitHub Release is detected, opening a crisp popover for 1-click update & relaunch.
public struct EdgeUpdateArrowButton: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    @ObservedObject public var updateManager: EdgeAppUpdateManager
    public let size: CGFloat

    @State private var isHovered = false
    @State private var isPopoverPresented = false

    public init(
        updateManager: EdgeAppUpdateManager = .shared,
        size: CGFloat = 26
    ) {
        self.updateManager = updateManager
        self.size = size
    }

    private var tokens: EdgeSkinTokens {
        EdgeChromePalette.tokens(
            for: appearanceMode,
            activeSkin: activeSkin,
            colorScheme: colorScheme
        )
    }

    public var body: some View {
        if let release = updateManager.availableRelease {
            let accent = tokens.accent
            let isDark = tokens.isDark

            Button {
                isPopoverPresented.toggle()
            } label: {
                ZStack {
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [
                                    accent.opacity(isHovered ? (isDark ? 0.34 : 0.24) : (isDark ? 0.24 : 0.16)),
                                    tokens.accentSecondary.opacity(isDark ? 0.16 : 0.10),
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )

                    Circle()
                        .strokeBorder(
                            accent.opacity(isHovered ? 0.85 : 0.55),
                            lineWidth: 0.9
                        )

                    if updateManager.state.isInstalling {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.7)
                    } else {
                        Image(systemName: "arrow.down.circle.fill")
                            .symbolRenderingMode(.hierarchical)
                            .font(.system(size: size >= 26 ? 13.5 : 12.5, weight: .semibold))
                            .foregroundStyle(accent)
                    }
                }
                .frame(width: size, height: size)
                .shadow(
                    color: accent.opacity(isDark ? (isHovered ? 0.45 : 0.28) : (isHovered ? 0.26 : 0.15)),
                    radius: isHovered ? 5 : 3,
                    x: 0,
                    y: 0
                )
                .scaleEffect(isHovered ? 1.05 : 1.0)
                .animation(.spring(response: 0.22, dampingFraction: 0.9), value: isHovered)
            }
            .buttonStyle(.plain)
            .onHover { isHovered = $0 }
            .help("发现新版本 \(release.displayVersion) · 点击查看并一键更新")
            .accessibilityIdentifier("edgedeck.updater.arrowButton")
            .popover(isPresented: $isPopoverPresented, arrowEdge: .bottom) {
                EdgeUpdateReleasePopover(
                    updateManager: updateManager,
                    release: release,
                    tokens: tokens,
                    onDismiss: { isPopoverPresented = false }
                )
            }
        }
    }
}

// MARK: - Release Highlights & 1-Click Update Popover

private struct EdgeUpdateReleasePopover: View {
    @ObservedObject var updateManager: EdgeAppUpdateManager
    let release: EdgeAppReleaseInfo
    let tokens: EdgeSkinTokens
    let onDismiss: () -> Void

    var body: some View {
        let accent = tokens.accent
        let isInstalling = updateManager.state.isInstalling

        VStack(alignment: .leading, spacing: 12) {
            // Header with version transition pill
            HStack(alignment: .center, spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(accent.opacity(tokens.isDark ? 0.22 : 0.14))
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(accent)
                }
                .frame(width: 32, height: 32)

                VStack(alignment: .leading, spacing: 3) {
                    Text("发现新版本")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.primary)

                    HStack(spacing: 5) {
                        Text(updateManager.currentVersionDisplay)
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)

                        Image(systemName: "arrow.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.tertiary)

                        Text(release.displayVersion)
                            .font(.system(size: 11, weight: .semibold).monospacedDigit())
                            .foregroundStyle(accent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(accent.opacity(0.14))
                            )

                        if let sizeLabel = release.formattedByteSize {
                            Text("· \(sizeLabel)")
                                .font(.system(size: 10.5).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Spacer(minLength: 4)
            }

            // Release highlights box
            VStack(alignment: .leading, spacing: 5) {
                Text("更新亮点")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)

                ScrollView {
                    Text(
                        release.releaseNotesSummary.isEmpty
                            ? "新版 EdgeDeck 已发布。完成更新后将自动重启，并保留当前配置与已授予的系统权限。"
                            : release.releaseNotesSummary
                    )
                    .font(.system(size: 11.5))
                    .foregroundStyle(.primary.opacity(0.9))
                    .lineSpacing(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                }
                .frame(maxHeight: 132)
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(tokens.isDark ? 0.06 : 0.04))
            )

            if !updateManager.isSparkleActive {
                HStack(spacing: 5) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                    Text("当前为本地签名版本，将打开 GitHub Release 页面下载安装。")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            // Primary + Secondary actions
            HStack(spacing: 8) {
                Button {
                    onDismiss()
                    updateManager.openReleaseNotes()
                } label: {
                    HStack(spacing: 4) {
                        Text("查看发行说明")
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 9.5, weight: .semibold))
                    }
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.primary.opacity(0.06))
                    )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("edgedeck.updater.releaseNotesButton")

                Spacer(minLength: 4)

                Button {
                    onDismiss()
                    updateManager.installAvailableUpdate()
                } label: {
                    HStack(spacing: 6) {
                        if isInstalling {
                            ProgressView()
                                .controlSize(.small)
                                .scaleEffect(0.75)
                        } else {
                            Image(systemName: updateManager.isSparkleActive ? "arrow.down.circle.fill" : "safari")
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                        Text(updateManager.isSparkleActive ? "一键更新并重启" : "前往下载新版")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6.5)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(accent)
                    )
                }
                .buttonStyle(.plain)
                .disabled(isInstalling)
                .accessibilityIdentifier("edgedeck.updater.installButton")
            }
        }
        .padding(14)
        .frame(width: 304)
    }
}

// MARK: - MenuBar Update Row

/// Compact update row tailored for `EdgeMenuBarPopoverView`.
/// Displays either an accented 1-click update banner or a clean "检查应用更新 · vX.Y.Z" row.
public struct EdgeMenuBarUpdateRow: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    @ObservedObject public var updateManager: EdgeAppUpdateManager

    public init(updateManager: EdgeAppUpdateManager = .shared) {
        self.updateManager = updateManager
    }

    private var tokens: EdgeSkinTokens {
        EdgeChromePalette.tokens(
            for: appearanceMode,
            activeSkin: activeSkin,
            colorScheme: colorScheme
        )
    }

    public var body: some View {
        let accent = tokens.accent

        if let release = updateManager.availableRelease {
            Button {
                updateManager.installAvailableUpdate()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(accent)
                        .frame(width: 18)

                    VStack(alignment: .leading, spacing: 1) {
                        Text("发现新版本 \(release.displayVersion) · 一键更新")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(accent)
                            .lineLimit(1)

                        Text("\(updateManager.currentVersionDisplay) → \(release.displayVersion)")
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 4)

                    if updateManager.state.isInstalling {
                        ProgressView()
                            .controlSize(.mini)
                    } else {
                        Text("更新")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(accent)
                            )
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6.5)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(accent.opacity(tokens.isDark ? 0.16 : 0.11))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(accent.opacity(0.35), lineWidth: 0.75)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("点击下载并安装 EdgeDeck \(release.displayVersion)")
            .accessibilityIdentifier("edgedeck.menubar.appUpdateRow")
        } else {
            Button {
                updateManager.checkForUpdates(userInitiated: true)
            } label: {
                HStack(spacing: 8) {
                    Group {
                        if updateManager.state.isChecking {
                            ProgressView()
                                .controlSize(.mini)
                                .scaleEffect(0.78)
                        } else {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(accent)
                        }
                    }
                    .frame(width: 18)

                    Text(idleRowTitle)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    Text(updateManager.currentVersionDisplay)
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(updateManager.state.isChecking || !updateManager.canCheckForUpdates)
            .help(updateManager.statusSummary)
            .accessibilityIdentifier("edgedeck.menubar.appUpdateRow")
        }
    }

    private var idleRowTitle: String {
        switch updateManager.state {
        case .checking:
            return "正在检查更新…"
        case .upToDate:
            return "已是最新版本"
        case .failed:
            return "重试检查应用更新"
        default:
            return "检查应用更新"
        }
    }
}

// MARK: - Compact Inline Settings Row (Drawer & Left Dock Settings)

/// Reusable "应用版本与更新" settings row with manual check button, 1-click install trigger,
/// and automatic check toggle for inline settings views.
public struct EdgeAppUpdateSettingsRow: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    @ObservedObject public var updateManager: EdgeAppUpdateManager
    @Binding public var autoCheckEnabled: Bool

    public init(
        updateManager: EdgeAppUpdateManager = .shared,
        autoCheckEnabled: Binding<Bool>
    ) {
        self.updateManager = updateManager
        self._autoCheckEnabled = autoCheckEnabled
    }

    private var tokens: EdgeSkinTokens {
        EdgeChromePalette.tokens(
            for: appearanceMode,
            activeSkin: activeSkin,
            colorScheme: colorScheme
        )
    }

    public var body: some View {
        let accent = tokens.accent

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: updateManager.hasAvailableUpdate ? "arrow.down.circle.fill" : "sparkles")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(accent)

                VStack(alignment: .leading, spacing: 1.5) {
                    HStack(spacing: 6) {
                        Text("应用版本与更新")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(tokens.primaryText)

                        Text(updateManager.currentVersionDisplay)
                            .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(tokens.secondaryText)
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 1)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(tokens.subtleSurface)
                            )
                    }

                    Text(updateManager.statusSummary)
                        .font(.system(size: 10.5))
                        .foregroundStyle(updateManager.hasAvailableUpdate ? accent : tokens.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                Spacer(minLength: 4)

                if let release = updateManager.availableRelease {
                    Button("一键更新 \(release.displayVersion)") {
                        updateManager.installAvailableUpdate()
                    }
                    .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                    .disabled(updateManager.state.isInstalling)
                } else {
                    Button(updateManager.state.isChecking ? "检查中…" : "检查更新") {
                        updateManager.checkForUpdates(userInitiated: true)
                    }
                    .buttonStyle(EdgeTextActionButtonStyle(prominent: false))
                    .disabled(updateManager.state.isChecking || !updateManager.canCheckForUpdates)
                }
            }

            HStack {
                Text("自动检测新版本并点亮顶栏更新箭头")
                    .font(.system(size: 11))
                    .foregroundStyle(tokens.secondaryText)

                Spacer(minLength: 4)

                Toggle("", isOn: $autoCheckEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .onChange(of: autoCheckEnabled) { newValue in
                        updateManager.setAutomaticChecksEnabled(newValue)
                    }
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(tokens.subtleSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(tokens.effectiveHairline, lineWidth: 0.75)
        )
        .accessibilityIdentifier("edgedeck.settings.appUpdateRow")
    }
}
