import AppKit
import EdgeDeckCore
import SwiftUI

/// Swivora-symmetrical Search Pill + 6-Tab Single-Row Menu Bar + Compact View/Action Strip
/// for the vertical Right Widget Deck.
internal struct EdgeWidgetFilterBar: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    @Binding var searchText: String
    @Binding var selectedTab: EdgeWidgetDeckTab
    @ObservedObject var preferences: EdgeDeckPreferences

    let layoutMode: EdgeWidgetLayoutMode
    let hasExpandedCards: Bool
    let isSearchingAcrossAll: Bool
    let onTabSelected: @MainActor (EdgeWidgetDeckTab) -> Void
    let onCollapseAll: @MainActor () -> Void
    let onRefreshAll: @MainActor () -> Void
    let onOpenGlobalSearch: @MainActor () -> Void

    private var tokens: EdgeSkinTokens {
        EdgeChromePalette.tokens(
            for: appearanceMode,
            activeSkin: activeSkin,
            colorScheme: colorScheme
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            searchPill
                .padding(.horizontal, 14)
                .padding(.top, 2)

            categoryTabBar
                .padding(.horizontal, 14)
                .padding(.top, 9)
                .padding(.bottom, 6)

            compactActionStrip
                .padding(.horizontal, 14)
                .padding(.bottom, 7)
        }
    }

    // MARK: - Search Pill (Mirrors Left Dock swivoraSearchPill)

    private var searchPill: some View {
        let tokens = self.tokens
        return HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(tokens.tertiaryText)

            TextField("搜索小组件、扩展或状态...", text: $searchText)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .foregroundStyle(tokens.primaryText)
                .accessibilityIdentifier("edgedeck.drawer.searchField")

            if isSearchingAcrossAll && selectedTab != .all {
                Text("跨类")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(tokens.accent)
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 1.5)
                    .background(
                        Capsule(style: .continuous)
                            .fill(tokens.accent.opacity(tokens.isDark ? 0.16 : 0.11))
                    )
                    .fixedSize()
            }

            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(tokens.tertiaryText)
                }
                .buttonStyle(.plain)
                .help("清空搜索 (Esc)")
                .accessibilityIdentifier("edgedeck.drawer.searchClear")
            }
        }
        .padding(.horizontal, 13)
        .frame(height: 36)
        .background(
            Capsule(style: .continuous)
                .fill(tokens.pillFill)
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(tokens.pillBorder, lineWidth: 1)
                .allowsHitTesting(false)
        )
    }

    // MARK: - Single-Row 6-Pill Category Menu Bar

    private var categoryTabBar: some View {
        let tokens = self.tokens
        return HStack(spacing: 3) {
            ForEach(EdgeWidgetDeckTab.allCases) { tab in
                let isSelected = !isSearchingAcrossAll && selectedTab == tab
                Button {
                    let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                    withAnimation(reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.24, dampingFraction: 1.0)) {
                        selectedTab = tab
                        onTabSelected(tab)
                    }
                } label: {
                    Text(tab.displayName)
                        .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .foregroundStyle(
                            isSelected
                                ? tokens.activePillText
                                : tokens.primaryText.opacity(0.84)
                        )
                        .padding(.horizontal, 8.5)
                        .frame(height: 26)
                        .background(
                            Capsule(style: .continuous)
                                .fill(isSelected ? tokens.activePillFill : tokens.inactivePillFill)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("edgedeck.drawer.tab.\(tab.rawValue)")
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: - Compact View & Stow Action Strip

    private var compactActionStrip: some View {
        let tokens = self.tokens
        let isGridMode = layoutMode == .grid
        let isGrouped = preferences.widgetGroupedView
        let isSingleExpand = preferences.widgetSingleExpand

        return HStack(spacing: 3) {
            Button {
                let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                withAnimation(reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.24, dampingFraction: 0.92)) {
                    preferences.widgetLayoutMode = isGridMode ? .list : .grid
                }
            } label: {
                HStack(spacing: 2.5) {
                    Image(systemName: isGridMode ? "square.grid.2x2.fill" : "list.bullet")
                        .font(.system(size: 8.5, weight: .semibold))
                    Text(isGridMode ? "网格" : "列表")
                        .font(.system(size: 9.5, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .foregroundStyle(isGridMode ? tokens.accent : tokens.secondaryText)
                .padding(.horizontal, 6.5)
                .frame(height: 24)
                .background(
                    Capsule(style: .continuous)
                        .fill(isGridMode ? tokens.accent.opacity(tokens.isDark ? 0.16 : 0.11) : tokens.subtleSurface)
                )
            }
            .buttonStyle(.plain)
            .help(isGridMode ? "当前 2 列磁贴网格（点卡片进入专注全卡），点击切换列表视图" : "当前纵向列表视图，点击切换 2 列磁贴网格")
            .accessibilityIdentifier("edgedeck.drawer.toggle.layoutMode")

            Button {
                let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                withAnimation(reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.24, dampingFraction: 0.92)) {
                    preferences.widgetGroupedView.toggle()
                }
            } label: {
                HStack(spacing: 2.5) {
                    Image(systemName: isGrouped ? "rectangle.3.group" : "rectangle.stack")
                        .font(.system(size: 8.5, weight: .semibold))
                    Text(isGrouped ? "分组" : "平铺")
                        .font(.system(size: 9.5, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .foregroundStyle(isGrouped ? tokens.primaryText.opacity(0.92) : tokens.secondaryText)
                .padding(.horizontal, 6.5)
                .frame(height: 24)
                .background(
                    Capsule(style: .continuous)
                        .fill(isGrouped ? tokens.hoverSurface : tokens.subtleSurface)
                )
            }
            .buttonStyle(.plain)
            .help(isGrouped ? "当前按领域分组显示，点击切换平铺视图" : "当前平铺视图，点击切换按领域分组显示")
            .accessibilityIdentifier("edgedeck.drawer.toggle.groupedView")

            Spacer(minLength: 2)

            if !isGridMode {
                Button {
                    let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                    withAnimation(reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.24, dampingFraction: 0.92)) {
                        preferences.widgetSingleExpand.toggle()
                    }
                } label: {
                    HStack(spacing: 2) {
                        Image(systemName: isSingleExpand ? "rectangle.compress.vertical" : "rectangle.expand.vertical")
                            .font(.system(size: 8.5, weight: .semibold))
                        Text(isSingleExpand ? "单开" : "多开")
                            .font(.system(size: 9.5, weight: .semibold))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .foregroundStyle(isSingleExpand ? tokens.accent : tokens.secondaryText)
                    .padding(.horizontal, 6)
                    .frame(height: 24)
                    .background(
                        Capsule(style: .continuous)
                            .fill(isSingleExpand ? tokens.accent.opacity(tokens.isDark ? 0.14 : 0.09) : tokens.subtleSurface)
                    )
                }
                .buttonStyle(.plain)
                .help(isSingleExpand ? "单开模式：展开新卡片时自动收起其他未置顶卡片" : "多开模式：允许同时展开多张列表卡片")
                .accessibilityIdentifier("edgedeck.drawer.toggle.singleExpand")
            }

            if hasExpandedCards {
                Button(action: onCollapseAll) {
                    HStack(spacing: 2) {
                        Image(systemName: "arrow.up.and.line.horizontal.and.arrow.down")
                            .font(.system(size: 8.5, weight: .semibold))
                        Text(isGridMode ? "全收磁贴" : "全收起")
                            .font(.system(size: 9.5, weight: .semibold))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .foregroundStyle(tokens.primaryText.opacity(0.90))
                    .padding(.horizontal, 6)
                    .frame(height: 24)
                    .background(
                        Capsule(style: .continuous)
                            .fill(tokens.subtleSurface)
                    )
                }
                .buttonStyle(.plain)
                .help("一键收纳所有已展开的卡片，保持甲板整洁")
                .accessibilityIdentifier("edgedeck.drawer.action.collapseAll")
            }

            Button(action: onRefreshAll) {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(tokens.secondaryText)
                    .frame(width: 24, height: 24)
                    .background(
                        Circle()
                            .fill(tokens.subtleSurface)
                    )
            }
            .buttonStyle(.plain)
            .help("刷新系统状态与在线扩展摘要")
            .accessibilityIdentifier("edgedeck.drawer.action.refreshAll")

            Button(action: onOpenGlobalSearch) {
                Image(systemName: "command")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(tokens.secondaryText)
                    .frame(width: 24, height: 24)
                    .background(
                        Circle()
                            .fill(tokens.subtleSurface)
                    )
            }
            .buttonStyle(.plain)
            .help("全局快搜 (\(preferences.searchShortcut.keyComboBadge))")
            .accessibilityIdentifier("edgedeck.drawer.action.globalSearch")
        }
    }
}
