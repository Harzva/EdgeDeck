import AppKit
import EdgeDeckCore
import SwiftUI

@MainActor
struct EdgeMenuBarPopoverView: View {
    @ObservedObject var preferences: EdgeDeckPreferences
    @ObservedObject var extensionManager: EdgeExtensionManager
    @ObservedObject var pinnedStore: EdgePinnedDockStore
    @ObservedObject var skinStore: EdgeSkinStore
    @ObservedObject var coordinator: EdgeDeckCoordinator
    @ObservedObject private var memoryRegistry = EdgeMemoryRegistry.shared
    @ObservedObject private var permissionManager = EdgePermissionManager.shared
    @ObservedObject private var appUpdater = EdgeAppUpdateManager.shared
    @ObservedObject private var marketplaceUpdates = EdgeMarketplaceUpdateCoordinator.shared
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    private var tokens: EdgeSkinTokens {
        EdgeChromePalette.tokens(for: appearanceMode, activeSkin: activeSkin, colorScheme: colorScheme)
    }

    private var accent: Color {
        tokens.accent
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerSection
            Divider()
            primaryActionsSection
            Divider()
            islandAndVenomQuickSection
            Divider()
            sideDecksSection
            Divider()
            selfMemorySection
            Divider()
            footerSection
        }
        .padding(14)
        .frame(width: 288)
        .onAppear {
            _ = memoryRegistry.refreshSnapshot()
            permissionManager.refreshStatuses(preferences: preferences)
        }
    }

    private var islandAndVenomQuickSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("顶部灵动岛与外沿毒液")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)

            HStack(spacing: 6) {
                quickPillToggle(
                    title: "顶部空投岛",
                    symbol: "menubar.dock.rectangle",
                    isOn: preferences.dynamicIslandEnabled
                ) {
                    preferences.dynamicIslandEnabled.toggle()
                }
                .accessibilityIdentifier("edgedeck.menubar.toggleDynamicIsland")

                quickPillToggle(
                    title: "三边外沿毒液",
                    symbol: "drop.halffull",
                    isOn: preferences.venomEdgeEnabled && preferences.perimeterVenomEnabled
                ) {
                    if !preferences.venomEdgeEnabled {
                        preferences.venomEdgeEnabled = true
                        preferences.perimeterVenomEnabled = true
                    } else {
                        preferences.perimeterVenomEnabled.toggle()
                    }
                }
                .accessibilityIdentifier("edgedeck.menubar.togglePerimeterVenom")
            }

            if preferences.venomEdgeEnabled && preferences.perimeterVenomEnabled {
                EdgePerimeterVenomTuningControlsView(
                    preferences: preferences,
                    compact: true,
                    initiallyExpandedSliders: false
                )
                .padding(.top, 2)
            }
        }
    }

    private func quickPillToggle(
        title: String,
        symbol: String,
        isOn: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .semibold))
                Text(title)
                    .font(.system(size: 11.5, weight: isOn ? .semibold : .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(
                isOn
                    ? accent
                    : EdgeChromePalette.secondaryText(for: appearanceMode, colorScheme: colorScheme)
            )
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .padding(.horizontal, 7)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(
                        isOn
                            ? accent.opacity(0.15)
                            : EdgeChromePalette.subtleSurface(for: appearanceMode, colorScheme: colorScheme)
                    )
            )
        }
        .buttonStyle(.plain)
    }

    private var selfMemorySection: some View {
        let snap = memoryRegistry.latestSnapshot
        let healthColor = EdgeChromePalette.footprintHealthColor(
            snap.health,
            for: appearanceMode,
            colorScheme: colorScheme
        )
        let recommendations = snap.reclaimRecommendations
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Circle()
                    .fill(healthColor)
                    .frame(width: 6, height: 6)

                Text("自身内存 \(snap.formattedFootprint) · \(snap.health.displayLabel)")
                    .font(.system(size: 11, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .accessibilityIdentifier("edgedeck.menubar.selffootprint")

                Spacer(minLength: 4)

                Button("释放闲置缓存") {
                    _ = coordinator.reclaimIdleMemory()
                }
                .buttonStyle(EdgeTextActionButtonStyle(prominent: snap.health != .optimal || snap.activeWebViewCount > 0))
                .help(snap.needsOptimizationHint ?? "清理 URLCache 并休眠隐藏中的网页工作台（保留登录态）")
                .accessibilityIdentifier("edgedeck.menubar.reclaim")
            }

            if let first = recommendations.first {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Image(systemName: "lightbulb")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(healthColor.opacity(0.85))
                    Text(first)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if recommendations.count > 1 {
                        Text("+\(recommendations.count - 1)")
                            .font(.system(size: 9.5, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(.leading, 12)
                .help(recommendations.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n"))
                .accessibilityIdentifier("edgedeck.menubar.reclaimrecommendation")
            }
        }
    }

    private var headerSection: some View {
        HStack(spacing: 9) {
            Image(systemName: "sidebar.squares.leading")
                .font(.system(size: 14.5, weight: .semibold))
                .foregroundStyle(accent)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(preferences.assistantName)
                        .font(.system(size: 13.5, weight: .semibold))
                        .lineLimit(1)
                    if let greeting = preferences.greetingText() {
                        Text("· \(greeting)")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                EdgeAppVersionCaption(color: tokens.tertiaryText)
                Text("\(pinnedStore.items.count) 固定项 · \(extensionManager.items.count) 个扩展")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            if preferences.config(for: .left).pinned || preferences.config(for: .right).pinned {
                Image(systemName: "pin.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(accent)
                    .help("已有甲板处于固定常驻状态")
            }
        }
    }

    private var primaryActionsSection: some View {
        VStack(spacing: 4) {
            HStack(spacing: 6) {
                Button {
                    coordinator.openHub(section: .marketplace, marketplaceTab: .curated)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "square.grid.2x2")
                            .font(.system(size: 11.5, weight: .semibold))
                        Text("插件市场")
                            .font(.system(size: 12, weight: .semibold))
                            .lineLimit(1)
                        if marketplaceUpdates.updateCount > 0 {
                            Text("有 \(marketplaceUpdates.updateCount) 个更新")
                                .font(.system(size: 9.5, weight: .bold).monospacedDigit())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 5.5)
                                .padding(.vertical, 1.5)
                                .background(Capsule(style: .continuous).fill(accent))
                        } else {
                            Text("\(EdgeMarketplaceCatalog.curatedItems.count)")
                                .font(.system(size: 10, weight: .semibold).monospacedDigit())
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Capsule(style: .continuous).fill(accent.opacity(0.16)))
                        }
                    }
                    .foregroundStyle(accent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6.5)
                    .padding(.horizontal, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(accent.opacity(0.14))
                    )
                }
                .buttonStyle(.plain)
                .help("打开插件市场，直接搜索与下载官方和远程插件")
                .accessibilityIdentifier("edgedeck.menubar.openMarketplace")

                Button {
                    coordinator.openSearch()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 11.5, weight: .medium))
                        Text("全局快搜")
                            .font(.system(size: 12, weight: .medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6.5)
                    .padding(.horizontal, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.primary.opacity(0.06))
                    )
                }
                .buttonStyle(.plain)
                .help("全局快搜 (\(preferences.searchShortcut == .disabled ? "⌃⌥Space" : preferences.searchShortcut.displayName))")
            }
            .padding(.bottom, 2)

            let leftOpen = coordinator.isDrawerVisible(on: .left)
            let leftCount = pinnedStore.items(for: .left).count
            menuRowButton(
                title: leftOpen ? "收起左侧工作台甲板" : "展开左侧工作台甲板",
                symbol: "sidebar.left",
                trailingText: leftCount > 0 ? "\(leftCount) 项" : "工作台"
            ) {
                coordinator.toggleDrawer(on: .left)
            }

            let rightOpen = coordinator.isDrawerVisible(on: .right)
            menuRowButton(
                title: rightOpen ? "收起右侧组件甲板" : "展开右侧组件甲板",
                symbol: "sidebar.right",
                trailingText: preferences.drawerShortcut == .disabled ? nil : preferences.drawerShortcut.displayName
            ) {
                coordinator.toggleDrawer(on: .right)
            }

            menuRowButton(
                title: "左侧截图暂存架",
                symbol: "photo.on.rectangle.angled",
                trailingText: nil
            ) {
                coordinator.openScreenshotShelf()
            }

            let isRecordingNow: Bool = {
                if case .recording = EdgeScreenRecorderEngine.shared.state { return true }
                return false
            }()
            menuRowButton(
                title: isRecordingNow ? "停止窗口录屏" : "点选窗口录屏",
                symbol: isRecordingNow ? "stop.circle.fill" : "record.circle",
                trailingText: preferences.recordShortcut == .disabled ? nil : preferences.recordShortcut.displayName
            ) {
                coordinator.toggleQuickWindowRecording()
            }

            menuRowButton(
                title: "皮肤与图标市场",
                symbol: "paintpalette",
                trailingText: skinStore.activeSkin.name
            ) {
                coordinator.openHub(section: .skins)
            }

            menuRowButton(
                title: "让 Agent 创造小组件",
                symbol: "sparkles",
                trailingText: "AI"
            ) {
                coordinator.openHub(section: .agentStudio, agentMode: .createExtension)
            }

            menuRowButton(
                title: "打开扩展工作台",
                symbol: "macwindow.on.rectangle",
                trailingText: nil
            ) {
                coordinator.openWorkbench()
            }

            menuRowButton(
                title: "系统权限与启动引导",
                symbol: "checkmark.shield",
                trailingText: permissionManager.summary.compactBadgeText
            ) {
                EdgePermissionOnboardingWindowController.shared.show(
                    preferences: preferences,
                    skinStore: skinStore,
                    screenshotStore: coordinator.screenshotStore,
                    onScreenshotFolderChanged: {
                        coordinator.syncFileWatchScreenshotDirectories()
                    },
                    onComplete: {
                        preferences.hasCompletedPermissionOnboarding = true
                    }
                )
            }

            EdgeMenuBarUpdateRow(updateManager: appUpdater)
        }
    }

    private var sideDecksSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("独立边缘甲板")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)

            HStack(spacing: 4) {
                ForEach([EdgeDockSide.left, .top, .right]) { side in
                    let cfg = preferences.config(for: side)
                    let isOpen = coordinator.isDrawerVisible(on: side)
                    let isHighlighted = isOpen || cfg.enabled
                    Button {
                        coordinator.toggleDrawer(on: side)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: side.symbolName)
                                .font(.system(size: 11, weight: .medium))
                            Text(side.displayName)
                                .font(.system(size: 12, weight: isOpen ? .semibold : .medium))
                        }
                        .foregroundStyle(
                            isOpen
                                ? accent
                                : (cfg.enabled
                                    ? EdgeChromePalette.primaryText(for: appearanceMode, colorScheme: colorScheme)
                                    : EdgeChromePalette.secondaryText(for: appearanceMode, colorScheme: colorScheme))
                        )
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(
                                    isHighlighted
                                        ? EdgeChromePalette.selectedRowBackground(for: appearanceMode, colorScheme: colorScheme)
                                        : EdgeChromePalette.subtleSurface(for: appearanceMode, colorScheme: colorScheme)
                                )
                        )
                    }
                    .buttonStyle(.plain)
                    .help(cfg.role.displayName)
                    .accessibilityIdentifier("edgedeck.menubar.dock.\(side.rawValue)")
                }
            }
            EdgeDisplayBindingMenu(preferences: preferences)
        }
    }

    private var footerSection: some View {
        HStack {
            Button("打开扩展目录") {
                extensionManager.openExtensionsDirectory()
            }
            .buttonStyle(.plain)
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)

            Spacer()

            Button("退出") {
                NSApplication.shared.terminate(nil)
            }
            .buttonStyle(.plain)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(.secondary)
            .keyboardShortcut("q", modifiers: .command)
        }
    }

    private func menuRowButton(
        title: String,
        symbol: String,
        trailingText: String?,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(accent)
                    .frame(width: 18)
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer()
                if let trailingText {
                    Text(trailingText)
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
