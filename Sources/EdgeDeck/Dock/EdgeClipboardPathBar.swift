import AppKit
import EdgeDeckCore
import SwiftUI

// MARK: - Smart Clipboard Path Detection Card (Files Tab)

/// Compact glass suggestion banner surfaced at the top of the Left Dock "文件" tab
/// whenever `NSPasteboard.general` carries unpinned local folder/file path(s).
internal struct EdgeClipboardPathDetectionCard: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    let paths: [EdgeDetectedLocalPath]
    @Binding var autoPinEnabled: Bool
    let onPinAll: () -> Void
    let onDismiss: () -> Void

    @State private var isPinHovered = false

    private var primaryPath: EdgeDetectedLocalPath? {
        paths.first
    }

    var body: some View {
        let tokens = EdgeChromePalette.tokens(
            for: appearanceMode,
            activeSkin: activeSkin,
            colorScheme: colorScheme
        )
        let isDark = tokens.isDark

        if let first = primaryPath {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 5) {
                    Image(systemName: "doc.on.clipboard.fill")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(tokens.accent)

                    Text("识别到剪贴板路径")
                        .font(.system(size: 10, weight: .semibold))
                        .tracking(-0.1)
                        .foregroundStyle(tokens.accent)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)

                    if paths.count > 1 {
                        Text(verbatim: "\(paths.count) 项")
                            .font(.system(size: 9, weight: .bold).monospacedDigit())
                            .foregroundStyle(tokens.accent)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(tokens.accent.opacity(isDark ? 0.20 : 0.13))
                            )
                            .fixedSize(horizontal: true, vertical: false)
                    }

                    Spacer(minLength: 4)

                    Button {
                        withAnimation(.easeOut(duration: 0.16)) {
                            autoPinEnabled.toggle()
                        }
                    } label: {
                        HStack(spacing: 2.5) {
                            Image(systemName: autoPinEnabled ? "bolt.fill" : "bolt")
                                .font(.system(size: 8.5, weight: .bold))
                            Text(autoPinEnabled ? "自动开" : "自动")
                                .font(.system(size: 9.5, weight: .semibold))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .foregroundStyle(autoPinEnabled ? tokens.accent : tokens.tertiaryText)
                        .padding(.horizontal, 6)
                        .frame(height: 19)
                        .background(
                            Capsule(style: .continuous)
                                .fill(
                                    autoPinEnabled
                                        ? tokens.accent.opacity(isDark ? 0.22 : 0.14)
                                        : tokens.subtleSurface
                                )
                        )
                    }
                    .buttonStyle(.plain)
                    .help(
                        autoPinEnabled
                            ? "已开启：进入「文件」栏时自动收藏剪贴板中的本地路径（点击关闭）"
                            : "点击开启：进入「文件」栏时自动将剪贴板路径收藏到文件夹"
                    )
                    .accessibilityIdentifier("edgedeck.dock.clipboardPathCard.autoToggle")

                    Button(action: onDismiss) {
                        Image(systemName: "xmark")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(tokens.tertiaryText)
                            .frame(width: 18, height: 18)
                            .background(
                                Circle()
                                    .fill(tokens.subtleSurface.opacity(isDark ? 0.72 : 0.90))
                            )
                    }
                    .buttonStyle(.plain)
                    .help("本次忽略此剪贴板路径")
                    .accessibilityLabel("忽略剪贴板路径")
                    .accessibilityIdentifier("edgedeck.dock.clipboardPathCard.dismiss")
                }

                HStack(spacing: 8.5) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(tokens.accent.opacity(isDark ? 0.18 : 0.11))
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(
                                tokens.accent.opacity(isDark ? 0.32 : 0.22),
                                lineWidth: 0.75
                            )
                        Image(systemName: first.isDirectory ? "folder.fill" : "doc.fill")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(tokens.accent)
                    }
                    .frame(width: 30, height: 30)

                    VStack(alignment: .leading, spacing: 1.5) {
                        Text(
                            paths.count == 1
                                ? first.displayName
                                : "\(first.displayName) 等 \(paths.count) 项"
                        )
                        .font(.system(size: 12, weight: .semibold))
                        .tracking(-0.15)
                        .foregroundStyle(tokens.primaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)

                        Text(first.parentSummary)
                            .font(.system(size: 10))
                            .foregroundStyle(tokens.secondaryText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    Spacer(minLength: 4)

                    Button(action: onPinAll) {
                        HStack(spacing: 3) {
                            Image(systemName: "plus")
                                .font(.system(size: 9, weight: .bold))
                            Text("收藏")
                                .font(.system(size: 10.5, weight: .semibold))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .foregroundStyle(tokens.activePillText)
                        .padding(.horizontal, 9.5)
                        .frame(height: 24)
                        .background(
                            Capsule(style: .continuous)
                                .fill(tokens.activePillFill)
                        )
                        .shadow(
                            color: Color.black.opacity(isDark ? 0.26 : 0.10),
                            radius: isPinHovered ? 5 : 3,
                            y: 1
                        )
                        .scaleEffect(isPinHovered ? 1.03 : 1.0)
                    }
                    .buttonStyle(.plain)
                    .onHover { hovering in
                        withAnimation(.easeOut(duration: 0.14)) {
                            isPinHovered = hovering
                        }
                    }
                    .help(
                        paths.count == 1
                            ? "以零拷贝软链收藏「\(first.displayName)」到侧边栏文件夹（快捷键 ⌘V）"
                            : "以零拷贝软链收藏这 \(paths.count) 个路径到侧边栏文件栏（快捷键 ⌘V）"
                    )
                    .accessibilityLabel("收藏剪贴板路径")
                    .accessibilityIdentifier("edgedeck.dock.clipboardPathCard.pin")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8.5)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(isDark ? tokens.cardTop.opacity(0.84) : Color.white.opacity(0.86))
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(tokens.accent.opacity(isDark ? 0.11 : 0.065))
                }
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                tokens.accent.opacity(isDark ? 0.48 : 0.34),
                                tokens.hairline,
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.95
                    )
                    .allowsHitTesting(false)
            )
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("edgedeck.dock.clipboardPathCard")
        }
    }
}

// MARK: - Search / Path Input Quick-Pin Bar

/// Inline action bar shown directly beneath the sidebar search field whenever the user
/// pastes or types one or more existing local file/folder paths into the input field.
internal struct EdgeSearchBarPathQuickPinBar: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    let paths: [EdgeDetectedLocalPath]
    let onPin: () -> Void

    var body: some View {
        let tokens = EdgeChromePalette.tokens(
            for: appearanceMode,
            activeSkin: activeSkin,
            colorScheme: colorScheme
        )
        let isDark = tokens.isDark
        let emerald = EdgeLiveRunningDot.emeraldColor(isDark: isDark)

        if let first = paths.first {
            Button(action: onPin) {
                HStack(spacing: 8) {
                    Image(systemName: first.isDirectory ? "folder.badge.plus" : "doc.badge.plus")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(emerald)
                        .frame(width: 22, height: 22)
                        .background(
                            RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                                .fill(emerald.opacity(isDark ? 0.18 : 0.12))
                        )

                    VStack(alignment: .leading, spacing: 1) {
                        Text(
                            paths.count == 1
                                ? first.displayName
                                : "\(first.displayName) 等 \(paths.count) 项"
                        )
                        .font(.system(size: 11.5, weight: .semibold))
                        .tracking(-0.1)
                        .foregroundStyle(tokens.primaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)

                        Text("回车或点击，零拷贝收藏到「文件夹」")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(tokens.secondaryText)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    Text("收藏 ↵")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8.5)
                        .frame(height: 22)
                        .background(
                            Capsule(style: .continuous)
                                .fill(emerald)
                        )
                        .fixedSize(horizontal: true, vertical: false)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    ZStack {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(tokens.subtleSurface.opacity(isDark ? 0.78 : 0.90))
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(emerald.opacity(isDark ? 0.13 : 0.08))
                    }
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(emerald.opacity(isDark ? 0.46 : 0.34), lineWidth: 0.9)
                        .allowsHitTesting(false)
                )
                .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            }
            .buttonStyle(.plain)
            .help("按回车或点击立即将该本地路径以零拷贝软链加入侧边栏文件夹")
            .accessibilityIdentifier("edgedeck.dock.searchPathQuickPin")
        }
    }
}
