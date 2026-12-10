import AppKit
import EdgeDeckCore
import SwiftUI

/// Compact Swivora-symmetrical top header bar for the vertical Right Widget Deck,
/// mirroring `EdgeWorkspaceDockView.railHeaderBar` 1:1 in height, typography, and icon rhythm.
internal struct EdgeDrawerHeaderBar: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    @ObservedObject var preferences: EdgeDeckPreferences
    @ObservedObject var appUpdater: EdgeAppUpdateManager
    @ObservedObject var marketplaceUpdates: EdgeMarketplaceUpdateCoordinator

    let side: EdgeDockSide
    let itemCount: Int
    let isCustomizing: Bool
    let isDetailFocused: Bool
    let isPinned: Bool
    let onExitSubMode: @MainActor () -> Void
    let onOpenHub: (@MainActor (EdgeHubSection) -> Void)?
    let onOpenWorkbench: @MainActor (String?) -> Void
    let onTogglePin: @MainActor () -> Void
    let onClose: @MainActor () -> Void

    private var tokens: EdgeSkinTokens {
        EdgeChromePalette.tokens(
            for: appearanceMode,
            activeSkin: activeSkin,
            colorScheme: colorScheme
        )
    }

    private var headerTitle: String {
        if isCustomizing {
            return "组件甲板设置"
        }
        if isDetailFocused {
            return "组件专注视图"
        }
        return preferences.assistantName == EdgeDeckPreferences.defaultAssistantName
            ? "小组件甲板"
            : "\(preferences.assistantName) · 组件"
    }

    var body: some View {
        let tokens = self.tokens
        return HStack(spacing: 7) {
            VStack(alignment: .leading, spacing: 1) {
                Text(headerTitle)
                    .font(.system(size: 12.5, weight: .semibold))
                    .tracking(-0.2)
                    .foregroundStyle(tokens.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                EdgeAppVersionCaption(color: tokens.tertiaryText)
            }

            if !isCustomizing && !isDetailFocused && itemCount > 0 {
                Text("\(itemCount)")
                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(tokens.tertiaryText)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(
                        Capsule(style: .continuous)
                            .fill(tokens.subtleSurface)
                    )
                    .fixedSize()
            }

            Spacer(minLength: 4)

            EdgeUpdateArrowButton(updateManager: appUpdater, size: 24)

            if isCustomizing {
                Button("返回") {
                    onExitSubMode()
                }
                .buttonStyle(EdgeTextActionButtonStyle())
                .accessibilityIdentifier("edgedeck.drawer.header.back")
            } else if !isDetailFocused {
                Button {
                    if let onOpenHub {
                        onOpenHub(.marketplace)
                    } else {
                        onOpenWorkbench(nil)
                    }
                } label: {
                    Text(Image(systemName: "square.grid.2x2"))
                }
                .buttonStyle(EdgeIconButtonStyle(size: 24))
                .overlay(alignment: .topTrailing) {
                    if marketplaceUpdates.updateCount > 0 {
                        Circle()
                            .fill(tokens.accent)
                            .frame(width: 6.5, height: 6.5)
                            .offset(x: -1, y: 1)
                            .allowsHitTesting(false)
                    }
                }
                .help(
                    marketplaceUpdates.updateCount > 0
                        ? "打开插件市场（有 \(marketplaceUpdates.updateCount) 个插件可更新）"
                        : "打开插件市场"
                )
                .accessibilityIdentifier("edgedeck.drawer.hub.marketplace")

                Button {
                    if let onOpenHub {
                        onOpenHub(.skins)
                    } else {
                        onOpenWorkbench(nil)
                    }
                } label: {
                    Text(Image(systemName: "paintpalette"))
                }
                .buttonStyle(EdgeIconButtonStyle(size: 24))
                .help("打开皮肤与图标市场")
                .accessibilityIdentifier("edgedeck.drawer.hub.skins")

                Button {
                    if let onOpenHub {
                        onOpenHub(.agentStudio)
                    } else {
                        onOpenWorkbench(nil)
                    }
                } label: {
                    Text(Image(systemName: "sparkles"))
                }
                .buttonStyle(EdgeIconButtonStyle(size: 24))
                .help("打开 Agent 创造工坊")
                .accessibilityIdentifier("edgedeck.drawer.hub.agentStudio")
            }

            Button(action: onTogglePin) {
                Text(Image(systemName: isPinned ? "pin.fill" : "pin"))
            }
            .buttonStyle(EdgeIconButtonStyle(isActive: isPinned, size: 24))
            .help((isPinned ? "取消固定\(side.displayName)甲板" : "固定\(side.displayName)甲板（鼠标移开不自动收起）") + "\n" + EdgePinBehaviorContextMenu.helpSuffix)
            .edgePinBehaviorContextMenu(preferences: preferences) {
                if !isPinned {
                    onTogglePin()
                }
            }

            Button(action: onClose) {
                Text(Image(systemName: "xmark"))
                    .font(.system(size: 10, weight: .semibold))
            }
            .buttonStyle(EdgeIconButtonStyle(size: 24))
            .help("收起抽屉 (Esc)")
        }
        .padding(.horizontal, 14)
        .padding(.top, 4)
        .padding(.bottom, 8)
    }
}
