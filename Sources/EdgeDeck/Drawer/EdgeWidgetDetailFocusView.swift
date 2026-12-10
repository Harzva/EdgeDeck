import AppKit
import EdgeDeckCore
import SwiftUI

/// Full-width, full-height single-widget detail focus stage.
/// Eliminates vertical accordion crowding when inspecting complex widgets (Task Manager, Heatmap, Quotas, etc.)
/// and supports one-click / Esc stowing cleanly back to the Bento Grid.
internal struct EdgeWidgetDetailFocusView<DetailBody: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin
    @Environment(\.edgeSurfaceStyle) private var surfaceStyle

    let descriptor: EdgeWidgetTileDescriptor
    let isHeroExpanded: Bool
    let onBack: @MainActor () -> Void
    let onTogglePin: @MainActor () -> Void
    let onToggleHeroExpanded: @MainActor () -> Void
    let onRefresh: @MainActor () -> Void
    let onOpenWorkbench: (@MainActor () -> Void)?
    @ViewBuilder let detailBody: () -> DetailBody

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

        VStack(spacing: 0) {
            detailNavigationBar(tokens: tokens)

            EdgeDeckHairline(horizontalInset: 12)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 10) {
                    EdgeDeckSectionContainer(
                        cornerRadius: EdgeArchitecturalMetrics.defaultInnerCardRadius,
                        cardPadding: 12,
                        hairlineHorizontalPadding: 12,
                        hairlineVerticalPadding: 10,
                        isFocused: false,
                        isExpanded: true,
                        showTopDivider: false,
                        showBottomDivider: false
                    ) {
                        detailBody()
                    }

                    if !descriptor.isUntrusted {
                        heroPromotionFooter(tokens: tokens)
                    }
                }
                .padding(.horizontal, isHairline ? 0 : 12)
                .padding(.top, 10)
                .padding(.bottom, 22)
            }
            .scrollIndicators(.hidden)
            .edgeScrollBottomFade(height: 18)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("edgedeck.detailFocus.\(descriptor.id)")
    }

    private func detailNavigationBar(tokens: EdgeSkinTokens) -> some View {
        HStack(spacing: 7) {
            Button(action: onBack) {
                HStack(spacing: 3.5) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 10, weight: .bold))
                    Text("甲板")
                        .font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(tokens.accent)
                .padding(.horizontal, 8)
                .frame(height: 24)
                .background(
                    Capsule(style: .continuous)
                        .fill(tokens.accent.opacity(tokens.isDark ? 0.16 : 0.11))
                )
            }
            .buttonStyle(.plain)
            .help("返回小组件甲板 (Esc)")
            .accessibilityIdentifier("edgedeck.detailFocus.back")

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
            }

            Text(descriptor.title)
                .font(.system(size: 12.5, weight: .semibold))
                .tracking(-0.15)
                .foregroundStyle(tokens.primaryText)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 4)

            Button(action: onTogglePin) {
                Image(systemName: descriptor.preference.isPinned ? "pin.fill" : "pin")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(descriptor.preference.isPinned ? tokens.accent : tokens.secondaryText)
            }
            .buttonStyle(EdgeIconButtonStyle(isActive: descriptor.preference.isPinned, size: 24))
            .help(descriptor.preference.isPinned ? "取消置顶常用" : "置顶到常用")
            .accessibilityIdentifier("edgedeck.detailFocus.pin")

            Button(action: onRefresh) {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 10.5, weight: .semibold))
            }
            .buttonStyle(EdgeIconButtonStyle(size: 24))
            .help("刷新当前组件")
            .accessibilityIdentifier("edgedeck.detailFocus.refresh")

            if let onOpenWorkbench, descriptor.hasWorkbench {
                Button(action: onOpenWorkbench) {
                    Image(systemName: "arrow.up.right.square")
                        .font(.system(size: 10.5, weight: .semibold))
                }
                .buttonStyle(EdgeIconButtonStyle(size: 24))
                .help("在独立工作台打开")
                .accessibilityIdentifier("edgedeck.detailFocus.workbench")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func heroPromotionFooter(tokens: EdgeSkinTokens) -> some View {
        HStack(spacing: 8) {
            Image(systemName: isHeroExpanded ? "rectangle.inset.filled" : "rectangle.grid.2x2")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(isHeroExpanded ? tokens.accent : tokens.tertiaryText)

            Text(isHeroExpanded ? "已在甲板顶部保持实时展开" : "可在甲板顶部置顶实时展开")
                .font(.system(size: 11))
                .foregroundStyle(tokens.secondaryText)
                .lineLimit(1)

            Spacer(minLength: 4)

            Button(isHeroExpanded ? "收为磁贴" : "顶栏展开") {
                onToggleHeroExpanded()
            }
            .buttonStyle(EdgeTextActionButtonStyle(prominent: !isHeroExpanded))
            .accessibilityIdentifier("edgedeck.detailFocus.toggleHero")
        }
        .padding(.horizontal, 12)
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
        .padding(.horizontal, surfaceStyle == .hairline ? 12 : 0)
    }
}
