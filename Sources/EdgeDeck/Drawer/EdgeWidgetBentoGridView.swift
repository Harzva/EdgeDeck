import AppKit
import EdgeDeckCore
import SwiftUI
import UniformTypeIdentifiers

/// Lightweight descriptor consumed by Bento tiles and section headers without instantiating heavy widget bodies.
internal struct EdgeWidgetTileDescriptor: Identifiable {
    let id: String
    let symbol: String
    let logoImage: NSImage?
    let title: String
    let metricText: String
    let metricTone: String?
    let category: EdgeWidgetCategory
    let preference: EdgeWidgetFocusItemPreference
    let isUntrusted: Bool
    let isPendingReTrust: Bool
    let hasWorkbench: Bool
    let extensionID: String?
    let isQuickCapture: Bool
}

/// Non-collapsible flat section header matching `EdgePinnedGroupHeader` on the Left Workspace Dock.
internal struct EdgeWidgetSectionHeader: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    let title: String
    let symbol: String
    let count: Int
    var highlighted: Bool = false

    var body: some View {
        let tokens = EdgeChromePalette.tokens(
            for: appearanceMode,
            activeSkin: activeSkin,
            colorScheme: colorScheme
        )
        HStack(spacing: 4) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(highlighted ? tokens.accent : tokens.tertiaryText)

            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .tracking(-0.1)
                .foregroundStyle(tokens.secondaryText)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)

            Text(verbatim: "\(count)")
                .font(.system(size: 9.5, weight: .medium).monospacedDigit())
                .foregroundStyle(tokens.tertiaryText)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(
                    Capsule(style: .continuous)
                        .fill(tokens.subtleSurface)
                )
                .fixedSize()

            Rectangle()
                .fill(tokens.hairline)
                .frame(minWidth: 2, maxWidth: .infinity, maxHeight: 0.75)
        }
        .padding(.horizontal, 4)
        .padding(.top, 4)
        .padding(.bottom, 2)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title)，共 \(count) 项")
    }
}

/// Controlled Pinned Hero Card wrapper in Bento Grid mode (only for `isPinned && isExpanded`, max 2).
internal struct EdgeWidgetBentoHeroCard<HeroBody: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin
    @Environment(\.edgeSurfaceStyle) private var surfaceStyle

    let descriptor: EdgeWidgetTileDescriptor
    let onOpenDetail: @MainActor () -> Void
    let onCollapseToTile: @MainActor () -> Void
    let onTogglePin: @MainActor () -> Void
    @ViewBuilder let heroBody: () -> HeroBody

    @State private var isHovered = false

    private var tokens: EdgeSkinTokens {
        EdgeChromePalette.tokens(
            for: appearanceMode,
            activeSkin: activeSkin,
            colorScheme: colorScheme
        )
    }

    var body: some View {
        let tokens = self.tokens
        let metricColor: Color = {
            if let tone = descriptor.metricTone, !tone.isEmpty {
                return EdgeChromePalette.toneColor(tone, for: tokens)
            }
            return tokens.secondaryText
        }()

        EdgeDeckSectionContainer(
            cornerRadius: EdgeArchitecturalMetrics.defaultInnerCardRadius,
            cardPadding: 11,
            hairlineHorizontalPadding: 12,
            hairlineVerticalPadding: 8,
            isFocused: isHovered,
            isExpanded: true,
            showTopDivider: false,
            showBottomDivider: true,
            dividerInset: 12
        ) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    if let logo = descriptor.logoImage {
                        Image(nsImage: logo)
                            .interpolation(.high)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 16, height: 16)
                    } else {
                        Image(systemName: descriptor.symbol)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(tokens.accent)
                            .frame(width: 15, height: 15)
                    }

                    Text(descriptor.title)
                        .font(.system(size: 12, weight: .semibold))
                        .tracking(-0.15)
                        .foregroundStyle(tokens.primaryText)
                        .lineLimit(1)

                    Image(systemName: "pin.fill")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(tokens.accent.opacity(0.85))
                        .help("已置顶展开")

                    Spacer(minLength: 4)

                    if isHovered {
                        HStack(spacing: 4) {
                            Button(action: onOpenDetail) {
                                Image(systemName: "arrow.up.left.and.arrow.down.right")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(tokens.secondaryText)
                                    .frame(width: 22, height: 22)
                                    .background(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .fill(tokens.subtleSurface)
                                    )
                            }
                            .buttonStyle(.plain)
                            .help("进入专注全卡视图")

                            Button(action: onCollapseToTile) {
                                Image(systemName: "chevron.up")
                                    .font(.system(size: 9.5, weight: .bold))
                                    .foregroundStyle(tokens.secondaryText)
                                    .frame(width: 22, height: 22)
                                    .background(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .fill(tokens.subtleSurface)
                                    )
                            }
                            .buttonStyle(.plain)
                            .help("收起为磁贴")
                            .accessibilityIdentifier("edgedeck.bento.hero.collapse.\(descriptor.id)")
                        }
                        .transition(.opacity)
                    } else if !descriptor.metricText.isEmpty {
                        Text(descriptor.metricText)
                            .font(.system(size: 10.5, weight: .medium, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(metricColor)
                            .lineLimit(1)
                            .transition(.opacity)
                    }
                }
                .frame(minHeight: 22)

                heroBody()
            }
        }
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.14)) {
                isHovered = hovering
            }
        }
        .contextMenu {
            Button("专注全卡查看") { onOpenDetail() }
            Button("收起为磁贴") { onCollapseToTile() }
            Divider()
            Button("取消置顶") { onTogglePin() }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("edgedeck.bento.hero.\(descriptor.id)")
    }
}

/// Lightweight 2-column Bento telemetry tile (~162pt × 76pt).
/// Strictly consumes summary metadata only — zero heavy widget body instantiation.
internal struct EdgeWidgetBentoTile: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin
    @Environment(\.edgeSurfaceStyle) private var surfaceStyle

    let descriptor: EdgeWidgetTileDescriptor
    let canMoveUp: Bool
    let canMoveDown: Bool
    let onTap: @MainActor () -> Void
    let onTogglePin: @MainActor () -> Void
    let onPromoteHero: @MainActor () -> Void
    let onMoveUp: @MainActor () -> Void
    let onMoveDown: @MainActor () -> Void
    let onOpenWorkbench: (@MainActor () -> Void)?
    let onQuickCaptureDrop: (@MainActor ([NSItemProvider]) -> Bool)?

    @State private var isHovered = false
    @State private var isDropTargeted = false

    private var tokens: EdgeSkinTokens {
        EdgeChromePalette.tokens(
            for: appearanceMode,
            activeSkin: activeSkin,
            colorScheme: colorScheme
        )
    }

    var body: some View {
        let tokens = self.tokens
        let isHairline = surfaceStyle == .hairline
        let toneColor: Color = {
            if descriptor.isPendingReTrust {
                return EdgeChromePalette.toneColor("error", for: tokens)
            }
            if descriptor.isUntrusted {
                return EdgeChromePalette.toneColor("warn", for: tokens)
            }
            if let tone = descriptor.metricTone, !tone.isEmpty {
                return EdgeChromePalette.toneColor(tone, for: tokens)
            }
            return tokens.secondaryText
        }()

        let statusText: String = {
            if !descriptor.metricText.isEmpty {
                return descriptor.metricText
            }
            return descriptor.category.shortLabel
        }()

        let tileFill: LinearGradient = {
            if isDropTargeted {
                let tint = tokens.accent.opacity(tokens.isDark ? 0.18 : 0.12)
                return LinearGradient(colors: [tint, tint], startPoint: .top, endPoint: .bottom)
            }
            if isHairline {
                let fill = isHovered ? tokens.primaryText.opacity(tokens.isDark ? 0.055 : 0.045) : Color.clear
                return LinearGradient(colors: [fill, fill], startPoint: .top, endPoint: .bottom)
            }
            if isHovered {
                return LinearGradient(
                    colors: [tokens.hoverSurface, tokens.cardBottom],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            return LinearGradient(
                colors: [tokens.cardTop, tokens.cardBottom],
                startPoint: .top,
                endPoint: .bottom
            )
        }()

        let tileBorder: LinearGradient = {
            if isDropTargeted {
                let tint = tokens.accent.opacity(0.85)
                return LinearGradient(colors: [tint, tint], startPoint: .top, endPoint: .bottom)
            }
            if isHovered {
                let tint = tokens.accent.opacity(tokens.isDark ? 0.36 : 0.28)
                return LinearGradient(colors: [tint, tokens.cardStrokeBottom], startPoint: .top, endPoint: .bottom)
            }
            if isHairline {
                return LinearGradient(
                    colors: [tokens.effectiveHairline, tokens.effectiveHairline],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            return LinearGradient(
                colors: [tokens.cardStrokeTop, tokens.cardStrokeBottom],
                startPoint: .top,
                endPoint: .bottom
            )
        }()

        let tileContent = Button(action: onTap) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(
                                descriptor.isUntrusted
                                    ? toneColor.opacity(tokens.isDark ? 0.16 : 0.12)
                                    : tokens.accent.opacity(tokens.isDark ? 0.14 : 0.10)
                            )
                        if let logo = descriptor.logoImage {
                            Image(nsImage: logo)
                                .interpolation(.high)
                                .resizable()
                                .scaledToFit()
                                .frame(width: 15, height: 15)
                        } else {
                            Image(systemName: descriptor.symbol)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(descriptor.isUntrusted ? toneColor : tokens.accent)
                        }
                    }
                    .frame(width: 24, height: 24)

                    Spacer(minLength: 4)

                    if descriptor.isUntrusted {
                        Image(systemName: descriptor.isPendingReTrust ? "exclamationmark.shield.fill" : "lock.shield.fill")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(toneColor)
                            .help(descriptor.isPendingReTrust ? "扩展代码已变更，需重新确认信任" : "扩展待确认信任")
                    } else if isHovered {
                        Button(action: onTogglePin) {
                            Image(systemName: descriptor.preference.isPinned ? "pin.fill" : "pin")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(descriptor.preference.isPinned ? tokens.accent : tokens.secondaryText)
                                .frame(width: 20, height: 20)
                                .background(
                                    RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                                        .fill(
                                            descriptor.preference.isPinned
                                                ? tokens.accent.opacity(tokens.isDark ? 0.18 : 0.12)
                                                : tokens.subtleSurface
                                        )
                                )
                        }
                        .buttonStyle(.plain)
                        .help(descriptor.preference.isPinned ? "取消置顶常用" : "置顶到常用")
                        .accessibilityIdentifier("edgedeck.bento.pin.\(descriptor.id)")
                    } else if descriptor.preference.isPinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(tokens.accent.opacity(0.75))
                    }
                }

                Spacer(minLength: 4)

                Text(descriptor.title)
                    .font(.system(size: 12, weight: .semibold))
                    .tracking(-0.15)
                    .foregroundStyle(tokens.primaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)

                HStack(spacing: 4.5) {
                    Circle()
                        .fill(toneColor.opacity(descriptor.metricTone != nil || descriptor.isUntrusted ? 0.92 : 0.45))
                        .frame(width: 5, height: 5)

                    Text(isDropTargeted ? "松开以暂存…" : statusText)
                        .font(.system(size: 10.5, weight: .medium, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(isDropTargeted ? tokens.accent : toneColor)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .padding(.top, 2.5)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, minHeight: 76, maxHeight: 76, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(tileFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(tileBorder, lineWidth: isDropTargeted ? 1.25 : 0.75)
                    .allowsHitTesting(false)
            )
            .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.14)) {
                isHovered = hovering
            }
        }
        .contextMenu {
            if descriptor.isUntrusted {
                Button("确认信任扩展…") { onTap() }
            } else {
                Button("专注全卡查看") { onTap() }
                Button("置顶并实时展开") { onPromoteHero() }
            }
            Button(descriptor.preference.isPinned ? "取消置顶常用" : "置顶到常用") {
                onTogglePin()
            }
            if let onOpenWorkbench, descriptor.hasWorkbench {
                Divider()
                Button("在独立工作台打开") { onOpenWorkbench() }
            }
            Divider()
            Button("前移") { onMoveUp() }
                .disabled(!canMoveUp)
            Button("后移") { onMoveDown() }
                .disabled(!canMoveDown)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("edgedeck.bento.tile.\(descriptor.id)")

        if descriptor.isQuickCapture, let onQuickCaptureDrop {
            tileContent
                .onDrop(
                    of: [UTType.fileURL, UTType.url, UTType.utf8PlainText, UTType.plainText],
                    isTargeted: $isDropTargeted
                ) { providers in
                    onQuickCaptureDrop(providers)
                }
        } else {
            tileContent
        }
    }
}

/// Compact dismissible footer entry for the Starter Guide so it never clutters Favorites / AI / top Bento rows.
internal struct EdgeStarterGuideFooterStrip: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    let onOpenGuide: @MainActor () -> Void
    let onDismiss: @MainActor () -> Void

    var body: some View {
        let tokens = EdgeChromePalette.tokens(
            for: appearanceMode,
            activeSkin: activeSkin,
            colorScheme: colorScheme
        )
        HStack(spacing: 8) {
            Image(systemName: "sparkles")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(tokens.accent)

            Button(action: onOpenGuide) {
                HStack(spacing: 4) {
                    Text("30 秒打造专属小组件")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(tokens.primaryText)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text("指南")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(tokens.accent)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(tokens.tertiaryText)
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
            .help("隐藏引导条")
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(tokens.subtleSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(tokens.hairline, lineWidth: 0.75)
                .allowsHitTesting(false)
        )
        .accessibilityIdentifier("edgedeck.drawer.starterGuideFooter")
    }
}
