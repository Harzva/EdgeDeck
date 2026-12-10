import AppKit
import EdgeDeckCore
import SwiftUI

// MARK: - Marketplace Tabs & View Modes

public enum EdgeMarketplaceTab: String, CaseIterable, Identifiable, Sendable {
    case curated
    case installed
    case feeds

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .curated: return "精选市场"
        case .installed: return "已安装微调"
        case .feeds: return "订阅源"
        }
    }

    public var symbolName: String {
        switch self {
        case .curated: return "square.grid.2x2"
        case .installed: return "slider.horizontal.3"
        case .feeds: return "dot.radiowaves.left.and.right"
        }
    }
}

public enum EdgeMarketplaceViewMode: String, CaseIterable, Identifiable, Sendable {
    case showcase
    case grid

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .showcase: return "手册画廊"
        case .grid: return "紧凑网格"
        }
    }

    public var symbolName: String {
        switch self {
        case .showcase: return "rectangle.split.2x1.fill"
        case .grid: return "square.grid.2x2"
        }
    }
}

// MARK: - Plugin Marketplace & Parameter Tweaker Studio

@MainActor
public struct EdgePluginMarketplaceView: View {
    struct PendingTrustPrompt: Equatable, Sendable {
        let extensionID: String
        let displayName: String
        let fingerprintSummary: String
        let originLabel: String
    }

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    @ObservedObject public var extensionManager: EdgeExtensionManager
    @ObservedObject public var preferences: EdgeDeckPreferences
    @ObservedObject public var updateCoordinator: EdgeMarketplaceUpdateCoordinator
    public let configStore: EdgeExtensionConfigStore
    public let paths: EdgeAppPaths
    public let bundledTemplateSearchRoots: [URL]
    public let renderStarterSheetInlineForSnapshot: Bool
    public let onConfigSaved: (@MainActor (String) -> Void)?
    public let onAskAgentToTweak: (@MainActor (String) -> Void)?
    public let onAskAgentToCreate: (@MainActor () -> Void)?
    public let onOpenWorkbench: (@MainActor (String) -> Void)?
    public let onOpenDesktopWallpapers: (@MainActor () -> Void)?

    @State var selectedTab: EdgeMarketplaceTab
    @State var selectedCategory: EdgeMarketplaceCategory
    @State var viewMode: EdgeMarketplaceViewMode
    @State var searchQuery: String = ""
    @State var selectedInstalledID: String?
    @State var isRefreshingFeeds: Bool = false
    @State var newFeedURLText: String = ""
    @State var statusBannerText: String?
    @State var statusBannerTone: String = "info"
    @State var lastExportedArchiveURL: URL?
    @State var pendingTrustPrompt: PendingTrustPrompt?
    @State var pendingUninstallID: String?
    @State var pendingUninstallRemoveConfig: Bool = false
    @State var isConfirmingBatchUpdate: Bool = false
    @State var isShowingStarterSheet: Bool
    @State var expandedGridManualIDs: Set<String> = []

    public init(
        extensionManager: EdgeExtensionManager = .shared,
        preferences: EdgeDeckPreferences = .shared,
        updateCoordinator: EdgeMarketplaceUpdateCoordinator = .shared,
        configStore: EdgeExtensionConfigStore = .shared,
        paths: EdgeAppPaths = .shared,
        initialTab: EdgeMarketplaceTab = .curated,
        initialCategory: EdgeMarketplaceCategory = .all,
        initialViewMode: EdgeMarketplaceViewMode = .showcase,
        initialSelectedExtensionID: String? = nil,
        initialPresentStarterSheet: Bool = false,
        renderStarterSheetInlineForSnapshot: Bool = false,
        bundledTemplateSearchRoots: [URL]? = nil,
        onConfigSaved: (@MainActor (String) -> Void)? = nil,
        onAskAgentToTweak: (@MainActor (String) -> Void)? = nil,
        onAskAgentToCreate: (@MainActor () -> Void)? = nil,
        onOpenWorkbench: (@MainActor (String) -> Void)? = nil,
        onOpenDesktopWallpapers: (@MainActor () -> Void)? = nil
    ) {
        self.extensionManager = extensionManager
        self.preferences = preferences
        self.updateCoordinator = updateCoordinator
        self.configStore = configStore
        self.paths = paths
        self.renderStarterSheetInlineForSnapshot = renderStarterSheetInlineForSnapshot
        self.bundledTemplateSearchRoots = bundledTemplateSearchRoots ?? Self.defaultBundledTemplateSearchRoots()
        self.onConfigSaved = onConfigSaved
        self.onAskAgentToTweak = onAskAgentToTweak
        self.onAskAgentToCreate = onAskAgentToCreate
        self.onOpenWorkbench = onOpenWorkbench
        self.onOpenDesktopWallpapers = onOpenDesktopWallpapers
        self._selectedTab = State(initialValue: initialTab)
        self._selectedCategory = State(initialValue: initialCategory)
        self._viewMode = State(initialValue: initialViewMode)
        self._selectedInstalledID = State(initialValue: initialSelectedExtensionID)
        self._isShowingStarterSheet = State(initialValue: initialPresentStarterSheet)
    }

    public static func defaultBundledTemplateSearchRoots() -> [URL] {
        var candidates: [URL] = []
        if let resURL = Bundle.main.resourceURL {
            candidates.append(resURL.appendingPathComponent("extensions-examples", isDirectory: true))
        }
        let bundleParent = Bundle.main.bundleURL.deletingLastPathComponent()
        candidates.append(bundleParent.appendingPathComponent("extensions-examples", isDirectory: true))
        candidates.append(
            bundleParent.deletingLastPathComponent().appendingPathComponent("extensions-examples", isDirectory: true)
        )
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        candidates.append(cwd.appendingPathComponent("extensions-examples", isDirectory: true))
        if var probe = Bundle.main.executableURL?.deletingLastPathComponent() {
            for _ in 0..<6 {
                candidates.append(probe.appendingPathComponent("extensions-examples", isDirectory: true))
                let parent = probe.deletingLastPathComponent()
                if parent.path == probe.path { break }
                probe = parent
            }
        }
        var seen: Set<String> = []
        return candidates.compactMap { raw in
            let std = raw.standardizedFileURL
            return seen.insert(std.path).inserted ? std : nil
        }
    }

    var tokens: EdgeSkinTokens {
        if let activeSkin {
            return EdgeChromePalette.tokens(for: activeSkin)
        }
        return EdgeChromePalette.tokens(for: appearanceMode, colorScheme: colorScheme)
    }

    var effectiveColorScheme: ColorScheme {
        tokens.isDark ? .dark : .light
    }

    var combinedCatalogItems: [EdgeMarketplaceItem] {
        updateCoordinator.mergedCatalogItems
    }

    var filteredCatalogItems: [EdgeMarketplaceItem] {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return combinedCatalogItems.filter { item in
            guard selectedCategory.matches(item.category) else { return false }
            guard !query.isEmpty else { return true }
            if item.name.lowercased().contains(query)
                || item.subtitle.lowercased().contains(query)
                || item.id.lowercased().contains(query)
                || item.author.lowercased().contains(query)
                || categoryLabel(for: resolvedCategory(for: item)).lowercased().contains(query) {
                return true
            }
            if let showcase = item.showcase {
                if showcase.headline.lowercased().contains(query)
                    || showcase.story.lowercased().contains(query)
                    || showcase.badge.lowercased().contains(query)
                    || showcase.highlights.contains(where: {
                        $0.title.lowercased().contains(query) || $0.detail.lowercased().contains(query)
                    }) {
                    return true
                }
            }
            return item.tags.contains { $0.lowercased().contains(query) }
        }
    }

    var filteredInstalledItems: [EdgeExtensionItem] {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return extensionManager.items }
        return extensionManager.items.filter { item in
            let manifest = item.descriptor.manifest
            return manifest.name.lowercased().contains(query)
                || (manifest.subtitle?.lowercased().contains(query) ?? false)
                || item.id.lowercased().contains(query)
        }
    }

    private var marketCardColumns: [GridItem] {
        [
            GridItem(.flexible(), spacing: 11, alignment: .top),
            GridItem(.flexible(), spacing: 11, alignment: .top),
        ]
    }

    public var body: some View {
        ZStack {
            VStack(alignment: .leading, spacing: 11) {
                marketplaceTopCommandBar
                if let onOpenDesktopWallpapers {
                    HStack {
                        Spacer(minLength: 0)
                        Button(action: onOpenDesktopWallpapers) {
                            Label("桌面壁纸", systemImage: "desktopcomputer")
                        }
                        .buttonStyle(EdgeTextActionButtonStyle())
                        .accessibilityIdentifier("edgedeck.market.openDesktopWallpapers")
                    }
                }

                if let progressText = updateCoordinator.batchProgressText, !progressText.isEmpty {
                    batchUpdateProgressBanner(progressText)
                }

                if isConfirmingBatchUpdate, !updateCoordinator.availableUpdates.isEmpty {
                    batchUpdateConfirmationBanner(updateCoordinator.availableUpdates)
                }

                if let prompt = pendingTrustPrompt {
                    pendingTrustConfirmationBanner(prompt)
                }

                if let banner = statusBannerText, !banner.isEmpty {
                    statusBanner(text: banner, tone: statusBannerTone)
                }

                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 10) {
                        switch selectedTab {
                        case .curated:
                            curatedCatalogSection
                        case .installed:
                            HStack {
                                Spacer(minLength: 0)
                                EdgeMarketplaceProfileShareLink(items: extensionManager.items, configStore: configStore) { copied in
                                    showStatus(copied ? "已复制 Profile" : "无法复制 Profile", tone: copied ? "ok" : "error")
                                }
                            }
                            installedTweakerSection
                        case .feeds:
                            remoteFeedsSection
                        }
                    }
                    .padding(.bottom, 18)
                }
                .edgeScrollBottomFade(height: 14)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            if renderStarterSheetInlineForSnapshot && isShowingStarterSheet {
                Color.black.opacity(0.45)
                    .ignoresSafeArea()
                starterBundleModalContent
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .strokeBorder(tokens.hairline, lineWidth: 1)
                    )
                    .shadow(color: Color.black.opacity(0.38), radius: 24, x: 0, y: 12)
            }
        }
        .sheet(
            isPresented: Binding(
                get: { !renderStarterSheetInlineForSnapshot && isShowingStarterSheet },
                set: { next in
                    if !next {
                        preferences.hasDismissedStarterBundlePrompt = true
                    }
                    isShowingStarterSheet = next
                }
            )
        ) {
            starterBundleModalContent
        }
        .onAppear {
            if extensionManager.items.isEmpty {
                extensionManager.reload()
            }
            ensureSelectedInstalledID()
            updateCoordinator.recomputeAvailableUpdates(extensionManager: extensionManager)
            let isSnapshot = EdgeDeckLaunchArguments.isSnapshotMode(ProcessInfo.processInfo.arguments)
            let isXCTest = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            if !isSnapshot && !isXCTest {
                if extensionManager.items.isEmpty && !preferences.hasDismissedStarterBundlePrompt {
                    isShowingStarterSheet = true
                }
                Task { @MainActor in
                    await updateCoordinator.checkForUpdates(
                        extensionManager: extensionManager,
                        preferences: preferences,
                        force: false
                    )
                }
            }
        }
        .onChange(of: extensionManager.revision) { _ in
            ensureSelectedInstalledID()
            updateCoordinator.recomputeAvailableUpdates(extensionManager: extensionManager)
        }
        .onChange(of: searchQuery) { nextQuery in
            if !nextQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               selectedTab == .feeds {
                selectedTab = .curated
            }
        }
    }

    private var starterBundleModalContent: some View {
        EdgeStarterBundleSheetView(
            extensionManager: extensionManager,
            onInstallSelected: { selectedItems in
                installAndEnableStarterBundle(selectedItems)
            },
            onSkip: {
                preferences.hasDismissedStarterBundlePrompt = true
                isShowingStarterSheet = false
            }
        )
    }

    // MARK: - Top Search & Download Command Bar

    private var marketplaceTopCommandBar: some View {
        HStack(alignment: .center, spacing: 8) {
            HStack(spacing: 4) {
                ForEach(EdgeMarketplaceTab.allCases) { tab in
                    let isSelected = selectedTab == tab
                    let badgeCount: Int? = {
                        switch tab {
                        case .curated: return combinedCatalogItems.count
                        case .installed: return extensionManager.items.count
                        case .feeds: return preferences.marketplaceFeedURLs.isEmpty ? nil : preferences.marketplaceFeedURLs.count
                        }
                    }()

                    Button {
                        withAnimation(.spring(response: 0.24, dampingFraction: 0.92)) {
                            selectedTab = tab
                            pendingUninstallID = nil
                            pendingUninstallRemoveConfig = false
                        }
                    } label: {
                        HStack(spacing: 4.5) {
                            Image(systemName: tab.symbolName)
                                .font(.system(size: 10, weight: .semibold))
                            Text(tab.displayName)
                                .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                                .lineLimit(1)
                            if let badgeCount {
                                Text("\(badgeCount)")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .monospacedDigit()
                                    .opacity(isSelected ? 0.78 : 0.65)
                            }
                            if tab == .installed, updateCoordinator.updateCount > 0 {
                                Text("↑\(updateCoordinator.updateCount)")
                                    .font(.system(size: 9, weight: .bold))
                                    .monospacedDigit()
                                    .foregroundStyle(isSelected ? tokens.activePillText : tokens.accent)
                            }
                        }
                        .foregroundStyle(isSelected ? tokens.activePillText : tokens.secondaryText)
                        .padding(.horizontal, 9.5)
                        .padding(.vertical, 5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(isSelected ? tokens.activePillFill : tokens.inactivePillFill)
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("edgedeck.marketplace.tab.\(tab.rawValue)")
                }
            }
            .fixedSize(horizontal: true, vertical: false)

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(tokens.tertiaryText)

                TextField("搜索插件、手册用法或标签…", text: $searchQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundStyle(tokens.primaryText)
                    .accessibilityIdentifier("edgedeck.marketplace.search")

                if !searchQuery.isEmpty {
                    Button {
                        searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 10.5))
                            .foregroundStyle(tokens.tertiaryText)
                    }
                    .buttonStyle(.plain)
                    .help("清空搜索")
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5.5)
            .frame(minWidth: 160, maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(tokens.pillFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(tokens.pillBorder, lineWidth: 0.75)
                    .allowsHitTesting(false)
            )

            Button {
                promptImportArchive()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text("导入安装")
                        .lineLimit(1)
                }
            }
            .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
            .fixedSize(horizontal: true, vertical: false)
            .help("从本地 .edgedeckext 导入安装（预检 Zip-Slip / 符号链接 / 体积上限）")
            .accessibilityIdentifier("edgedeck.marketplace.import")

            Button {
                Task { @MainActor in
                    await refreshAllRemoteFeeds()
                }
            } label: {
                Group {
                    if isRefreshingFeeds || updateCoordinator.isChecking {
                        ProgressView()
                            .controlSize(.mini)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                }
                .frame(width: 16, height: 14)
            }
            .buttonStyle(EdgeTextActionButtonStyle())
            .disabled(isRefreshingFeeds || updateCoordinator.isChecking || updateCoordinator.isUpdating)
            .help("立即检查插件更新与远程订阅源（支持 ETag 304 轻量缓存）")
            .accessibilityIdentifier("edgedeck.marketplace.refreshFeeds")
        }
    }

    // MARK: - Inline Batch Update Progress & Confirmation Banners

    private func batchUpdateProgressBanner(_ progressText: String) -> some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text(progressText)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(tokens.primaryText)
                .lineLimit(1)
            Spacer(minLength: 0)
            Text("配置已保护")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(tokens.secondaryText)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8.5)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(tokens.accent.opacity(tokens.isDark ? 0.16 : 0.10))
        )
        .accessibilityIdentifier("edgedeck.marketplace.batchProgress")
    }

    private func batchUpdateConfirmationBanner(_ updates: [EdgeMarketplaceAvailableUpdate]) -> some View {
        let okColor = EdgeChromePalette.toneColor("ok", for: effectiveColorScheme)
        let warnColor = EdgeChromePalette.toneColor("warn", for: effectiveColorScheme)
        return VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(tokens.accent)

                VStack(alignment: .leading, spacing: 2) {
                    Text("确认全部更新（\(updates.count) 个插件）")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(tokens.primaryText)
                    Text("更新采用原子替换，保留所有 ExtensionConfigs 个人参数；官方 SHA-256 校验项将自动重信任，第三方源保持待审核。")
                        .font(.system(size: 10.5))
                        .foregroundStyle(tokens.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }

            VStack(alignment: .leading, spacing: 5) {
                ForEach(updates) { update in
                    HStack(spacing: 7) {
                        Text(update.name)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(tokens.primaryText)
                            .lineLimit(1)

                        Text("v\(update.installedVersion) → v\(update.availableVersion)")
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(tokens.accent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(tokens.accent.opacity(tokens.isDark ? 0.18 : 0.11))
                            )

                        if let note = update.changelog?.trimmingCharacters(in: .whitespacesAndNewlines),
                           !note.isEmpty {
                            Text(note)
                                .font(.system(size: 10))
                                .foregroundStyle(tokens.tertiaryText)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }

                        Spacer(minLength: 4)

                        let hasDeclaredSig = updateCoordinator.hasDeclaredSignature(for: update.catalogItem)
                        let hasOfficialSig = updateCoordinator.hasOfficialDeclaredSignature(for: update.catalogItem)
                        let badgeText: String = {
                            if hasOfficialSig { return "官方 Ed25519 签名" }
                            if update.isOfficialVerified { return "官方 SHA-256" }
                            if hasDeclaredSig { return "第三方 Ed25519 签名" }
                            return "第三方·待核验"
                        }()
                        pillBadge(
                            text: badgeText,
                            color: (hasOfficialSig || update.isOfficialVerified) ? okColor : warnColor
                        )
                    }
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(tokens.subtleSurface)
            )

            HStack(spacing: 8) {
                Button {
                    isConfirmingBatchUpdate = false
                    Task { @MainActor in
                        await performBatchUpdate(updates)
                    }
                } label: {
                    Label("确认全部更新", systemImage: "checkmark.circle.fill")
                }
                .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                .disabled(updateCoordinator.isUpdating)
                .accessibilityIdentifier("edgedeck.marketplace.confirmUpdateAll")

                Button {
                    withAnimation(.spring(response: 0.22, dampingFraction: 0.92)) {
                        isConfirmingBatchUpdate = false
                    }
                } label: {
                    Text("取消")
                }
                .buttonStyle(EdgeTextActionButtonStyle())
                .accessibilityIdentifier("edgedeck.marketplace.cancelUpdateAll")

                Spacer(minLength: 0)
            }
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(tokens.accent.opacity(tokens.isDark ? 0.14 : 0.08))
        )
        .accessibilityIdentifier("edgedeck.marketplace.batchUpdateBanner")
    }

    // MARK: - Inline SHA-256 Trust Prompt & Status Banner

    private func pendingTrustConfirmationBanner(_ prompt: PendingTrustPrompt) -> some View {
        let warn = EdgeChromePalette.toneColor("warn", for: effectiveColorScheme)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "checkmark.shield")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(warn)
                    .padding(.top, 1)

                VStack(alignment: .leading, spacing: 2.5) {
                    Text("请核验 SHA-256 指纹后再启用「\(prompt.displayName)」")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(tokens.primaryText)

                    Text("来源：\(prompt.originLabel) · ID：`\(prompt.extensionID)` · 目录树指纹：`\(prompt.fingerprintSummary)`")
                        .font(.system(size: 10.5))
                        .foregroundStyle(tokens.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            HStack(spacing: 8) {
                Button {
                    extensionManager.trust(prompt.extensionID)
                    pendingTrustPrompt = nil
                    showStatus("已信任并启用「\(prompt.displayName)」", tone: "ok")
                } label: {
                    Label("信任并启用", systemImage: "checkmark.seal.fill")
                }
                .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                .accessibilityIdentifier("edgedeck.marketplace.confirmTrust.\(prompt.extensionID)")

                Button {
                    pendingTrustPrompt = nil
                    showStatus("已暂留「\(prompt.displayName)」为未信任态，可随时在「已安装微调」中审核", tone: "info")
                } label: {
                    Text("稍后审核")
                }
                .buttonStyle(EdgeTextActionButtonStyle())

                Spacer(minLength: 0)
            }
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(warn.opacity(tokens.isDark ? 0.14 : 0.09))
        )
    }

    private func statusBanner(text: String, tone: String) -> some View {
        let color = EdgeChromePalette.toneColor(tone, for: effectiveColorScheme)
        return HStack(spacing: 7) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)

            Text(text)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(tokens.primaryText)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 4)

            if let exported = lastExportedArchiveURL {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([exported])
                } label: {
                    Text("显示文件")
                }
                .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
            }

            Button {
                statusBannerText = nil
                lastExportedArchiveURL = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(tokens.tertiaryText)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("关闭提示")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(color.opacity(tokens.isDark ? 0.14 : 0.09))
        )
    }

    // MARK: - Tab 1: Swivora Showcase Manual Gallery + Compact 2-Column Grid

    private var curatedCatalogSection: some View {
        let missingStarters = uninstalledRecommendedStarterItems
        return VStack(alignment: .leading, spacing: 11) {
            if !missingStarters.isEmpty {
                starterBundleTopBanner(missingCount: missingStarters.count)
            }

            categoryFilterStrip

            if filteredCatalogItems.isEmpty {
                EdgeGlassCard(cornerRadius: 14, padding: 18) {
                    HStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(tokens.subtleSurface)
                                .frame(width: 36, height: 36)
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(tokens.tertiaryText)
                        }

                        VStack(alignment: .leading, spacing: 2.5) {
                            Text("当前筛选条件下暂无匹配小组件")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(tokens.primaryText)
                            Text("可切换分类标签、清空关键词，或让本机 Agent 免编译生成专属小组件。")
                                .font(.system(size: 10.5))
                                .foregroundStyle(tokens.secondaryText)
                        }

                        Spacer(minLength: 8)

                        Button {
                            withAnimation(.spring(response: 0.22, dampingFraction: 0.92)) {
                                selectedCategory = .all
                                searchQuery = ""
                            }
                        } label: {
                            Text("重置筛选")
                        }
                        .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                    }
                }
            } else if viewMode == .showcase {
                LazyVStack(spacing: 14) {
                    ForEach(Array(filteredCatalogItems.enumerated()), id: \.element.id) { index, item in
                        showcaseCatalogItemCard(item, index: index)
                    }
                }
            } else {
                LazyVGrid(columns: marketCardColumns, spacing: 11) {
                    ForEach(filteredCatalogItems) { item in
                        catalogItemCard(item)
                    }
                }
            }

            if let onAskAgentToCreate {
                EdgeGlassCard(cornerRadius: 14, padding: 12) {
                    HStack(spacing: 10) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(tokens.accent.opacity(tokens.isDark ? 0.18 : 0.12))
                                .frame(width: 34, height: 34)
                            Image(systemName: "sparkles")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(tokens.accent)
                        }

                        VStack(alignment: .leading, spacing: 2) {
                            Text("没有找到需要的小组件？")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(tokens.primaryText)
                            Text("用自然语言生成 < 800 tokens 极简任务包，让本机 Agent 免编译写出带 configSchema 的扩展。")
                                .font(.system(size: 10.5))
                                .foregroundStyle(tokens.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Spacer(minLength: 6)

                        Button {
                            onAskAgentToCreate()
                        } label: {
                            Text("让 Agent 创造")
                        }
                        .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                    }
                }
            }
        }
    }

    private func starterBundleTopBanner(missingCount: Int) -> some View {
        let okColor = EdgeChromePalette.toneColor("ok", for: effectiveColorScheme)
        return EdgeGlassCard(cornerRadius: 13, padding: 11) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(okColor.opacity(tokens.isDark ? 0.20 : 0.12))
                        .frame(width: 34, height: 34)
                    Image(systemName: "sparkles.rectangle.stack.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(okColor)
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("新手推荐 · 5 款零权限必备套装")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(tokens.primaryText)
                        pillBadge(text: "剩余 \(missingCount) 款可装", color: okColor)
                    }
                    Text("系统控制、剪贴板历史、进程体检、空间窗口与专注热力图——默认勾选、0 TCC 弹窗、一键启用。")
                        .font(.system(size: 10.5))
                        .foregroundStyle(tokens.secondaryText)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                Button {
                    isShowingStarterSheet = true
                } label: {
                    Label("打开推荐套装", systemImage: "checkmark.circle.fill")
                }
                .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityIdentifier("edgedeck.marketplace.openStarterBanner")
            }
        }
    }

    private var categoryFilterStrip: some View {
        let uninstalledBundledItems = filteredCatalogItems.filter {
            extensionManager.item(for: $0.id) == nil && EdgeMarketplaceCatalog.isRecommendedBundledStarter($0)
        }
        return HStack(alignment: .center, spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(EdgeMarketplaceCategory.allCases) { category in
                        let isSelected = selectedCategory == category
                        let count = combinedCatalogItems.filter { category.matches($0.category) }.count
                        Button {
                            withAnimation(.spring(response: 0.22, dampingFraction: 0.92)) {
                                selectedCategory = category
                                pendingUninstallID = nil
                                pendingUninstallRemoveConfig = false
                            }
                        } label: {
                            HStack(spacing: 4.5) {
                                Image(systemName: category.symbolName)
                                    .font(.system(size: 10, weight: .semibold))
                                Text(categoryLabel(for: category))
                                    .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                                    .lineLimit(1)
                                Text("\(count)")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .monospacedDigit()
                                    .opacity(isSelected ? 0.80 : 0.62)
                            }
                            .foregroundStyle(isSelected ? tokens.activePillText : tokens.secondaryText)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(isSelected ? tokens.activePillFill : tokens.inactivePillFill)
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("edgedeck.marketplace.category.\(category.rawValue)")
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 3) {
                ForEach(EdgeMarketplaceViewMode.allCases) { mode in
                    let isSelected = viewMode == mode
                    Button {
                        withAnimation(.spring(response: 0.22, dampingFraction: 0.92)) {
                            viewMode = mode
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: mode.symbolName)
                                .font(.system(size: 9.5, weight: .semibold))
                            Text(mode.displayName)
                                .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(isSelected ? tokens.activePillText : tokens.secondaryText)
                        .padding(.horizontal, 8.5)
                        .padding(.vertical, 4.5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(isSelected ? tokens.activePillFill : .clear)
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("edgedeck.marketplace.viewMode.\(mode.rawValue)")
                }
            }
            .padding(2)
            .background(
                Capsule(style: .continuous)
                    .fill(tokens.inactivePillFill)
            )
            .fixedSize(horizontal: true, vertical: false)

            if !updateCoordinator.availableUpdates.isEmpty {
                Button {
                    withAnimation(.spring(response: 0.22, dampingFraction: 0.92)) {
                        isConfirmingBatchUpdate.toggle()
                    }
                } label: {
                    Label(
                        updateCoordinator.isUpdating
                            ? "更新中…"
                            : "全部更新 (\(updateCoordinator.updateCount))",
                        systemImage: "arrow.triangle.2.circlepath.circle.fill"
                    )
                }
                .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                .fixedSize(horizontal: true, vertical: false)
                .disabled(updateCoordinator.isUpdating)
                .help("一键查看版本差异并批量更新全部已安装插件（保留所有个人参数配置）")
                .accessibilityIdentifier("edgedeck.marketplace.updateAll")
            }

            if !uninstalledBundledItems.isEmpty {
                Button {
                    installAllBundledItems(uninstalledBundledItems)
                } label: {
                    Label("安装推荐 (\(uninstalledBundledItems.count))", systemImage: "arrow.down.circle.fill")
                }
                .buttonStyle(EdgeTextActionButtonStyle(prominent: updateCoordinator.availableUpdates.isEmpty))
                .fixedSize(horizontal: true, vertical: false)
                .help("只安装尚未安装的通用推荐组件；可选连接器需单独选择")
                .accessibilityIdentifier("edgedeck.marketplace.installAll")
            }
        }
    }

    // MARK: - Swivora Showcase Split Manual Card

    private func showcaseCatalogItemCard(_ item: EdgeMarketplaceItem, index: Int) -> some View {
        let installed = extensionManager.item(for: item.id)
        let trust = installed.map(resolvedTrustStatus(for:))
        let badge = catalogStatusBadge(installed: installed != nil, trust: trust)
        let displayedVersion = installed?.descriptor.manifest.version ?? item.version
        let category = resolvedCategory(for: item)
        let catColor = categoryAccentColor(for: category)
        let okColor = EdgeChromePalette.toneColor("ok", for: effectiveColorScheme)
        let stageOnLeft = index.isMultiple(of: 2)

        let stageView = EdgePluginShowcaseStageView(
            item: item,
            installedRootURL: installed?.descriptor.rootURL,
            logoFileName: installed?.descriptor.manifest.logo,
            stageHeight: 234
        )
        .frame(minWidth: 320, idealWidth: 376, maxWidth: 410)

        let manualColumn = VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                if item.isRecommendedDefault {
                    pillBadge(text: "新手必装", color: okColor)
                }
                pillBadge(
                    text: item.showcase?.badge ?? categoryLabel(for: category),
                    color: catColor
                )

                Spacer(minLength: 4)

                statusPillBadge(
                    text: badge.label,
                    color: badge.color,
                    showDot: installed != nil
                )
            }

            HStack(alignment: .center, spacing: 9) {
                EdgeExtensionLogoView(
                    extensionID: item.id,
                    bundledTemplateName: item.bundledTemplateName,
                    rootURL: installed?.descriptor.rootURL,
                    logoFileName: installed?.descriptor.manifest.logo,
                    fallbackSymbol: item.icon,
                    accentColor: catColor,
                    size: 30,
                    framed: true
                )

                Text(item.name)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(tokens.secondaryText)
                    .lineLimit(1)

                Text("v\(displayedVersion)")
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(tokens.tertiaryText)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(Capsule(style: .continuous).fill(tokens.subtleSurface))
            }

            Text(item.showcase?.headline ?? item.name)
                .font(.system(size: 17.5, weight: .bold))
                .tracking(-0.2)
                .foregroundStyle(tokens.primaryText)
                .fixedSize(horizontal: false, vertical: true)

            Text(item.showcase?.story ?? item.subtitle)
                .font(.system(size: 11.5))
                .foregroundStyle(tokens.secondaryText)
                .fixedSize(horizontal: false, vertical: true)

            if let highlights = item.showcase?.highlights, !highlights.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(highlights.enumerated()), id: \.offset) { _, point in
                        HStack(alignment: .top, spacing: 7) {
                            Circle()
                                .fill(catColor)
                                .frame(width: 5, height: 5)
                                .padding(.top, 5)

                            (
                                Text(point.title + "。")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundColor(tokens.primaryText)
                                +
                                Text(" " + point.detail)
                                    .font(.system(size: 11))
                                    .foregroundColor(tokens.secondaryText)
                            )
                            .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(.top, 1)
            }

            Spacer(minLength: 2)

            Divider()
                .overlay(tokens.hairline.opacity(0.75))

            catalogCardActionBar(item: item, installed: installed, trust: trust)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)

        return EdgeGlassCard(cornerRadius: 18, padding: 16) {
            HStack(alignment: .center, spacing: 18) {
                if stageOnLeft {
                    stageView
                    manualColumn
                } else {
                    manualColumn
                    stageView
                }
            }
        }
        .accessibilityIdentifier("edgedeck.marketplace.showcaseCard.\(item.id)")
    }

    // MARK: - Compact 2-Column Grid Card

    private func catalogItemCard(_ item: EdgeMarketplaceItem) -> some View {
        let installed = extensionManager.item(for: item.id)
        let trust = installed.map(resolvedTrustStatus(for:))
        let badge = catalogStatusBadge(installed: installed != nil, trust: trust)
        let pendingUpdate = updateCoordinator.availableUpdate(for: item.id)
        let compatibility = updateCoordinator.compatibilityStatus(for: item)
        let compatibilityBadge = Self.compatibilityWarningBadgeText(for: compatibility)
        let isOfficialSignatureVerified = updateCoordinator.isOfficialSignatureVerified(for: item.id)
        let isThirdPartySignatureVerified = !isOfficialSignatureVerified && updateCoordinator.isSignatureVerified(for: item.id)
        let displayedVersion = installed?.descriptor.manifest.version ?? item.version
        let category = resolvedCategory(for: item)
        let catColor = categoryAccentColor(for: category)
        let okColor = EdgeChromePalette.toneColor("ok", for: effectiveColorScheme)
        let isManualExpanded = expandedGridManualIDs.contains(item.id)

        return EdgeGlassCard(cornerRadius: 14, padding: 13, fillHeight: true) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .top, spacing: 10) {
                    EdgeExtensionLogoView(
                        extensionID: item.id,
                        bundledTemplateName: item.bundledTemplateName,
                        rootURL: installed?.descriptor.rootURL,
                        logoFileName: installed?.descriptor.manifest.logo,
                        fallbackSymbol: item.icon,
                        accentColor: catColor,
                        size: 42,
                        framed: true
                    )

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .center, spacing: 5) {
                            Text(item.name)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(tokens.primaryText)
                                .lineLimit(1)

                            Text("v\(displayedVersion)")
                                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                                .foregroundStyle(tokens.tertiaryText)
                                .padding(.horizontal, 5.5)
                                .padding(.vertical, 1.5)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(tokens.subtleSurface)
                                )
                                .lineLimit(1)

                            Spacer(minLength: 4)

                            statusPillBadge(
                                text: badge.label,
                                color: badge.color,
                                showDot: installed != nil
                            )
                        }

                        HStack(spacing: 5) {
                            if item.isRecommendedDefault {
                                pillBadge(text: "推荐", color: okColor)
                            }
                            pillBadge(text: categoryLabel(for: category), color: catColor)

                            if let compatibilityBadge {
                                pillBadge(
                                    text: compatibilityBadge,
                                    color: EdgeChromePalette.toneColor("warn", for: effectiveColorScheme)
                                )
                                .help(Self.compatibilityDetailMessage(for: compatibility, availableVersion: item.version) ?? "")
                                .accessibilityIdentifier("edgedeck.marketplace.incompatible.\(item.id)")
                            } else if let pendingUpdate {
                                pillBadge(
                                    text: "可更新 v\(pendingUpdate.availableVersion)",
                                    color: tokens.accent
                                )
                            }

                            if isOfficialSignatureVerified {
                                pillBadge(
                                    text: "官方已验签",
                                    color: okColor
                                )
                                .accessibilityIdentifier("edgedeck.marketplace.verifiedSignature.\(item.id)")
                            } else if isThirdPartySignatureVerified {
                                pillBadge(
                                    text: "第三方已验签",
                                    color: EdgeChromePalette.toneColor("warn", for: effectiveColorScheme)
                                )
                                .accessibilityIdentifier("edgedeck.marketplace.verifiedThirdPartySignature.\(item.id)")
                            }

                            if !item.isOfficial {
                                pillBadge(
                                    text: "远程源",
                                    color: EdgeChromePalette.toneColor("violet", for: effectiveColorScheme)
                                )
                            }

                            Spacer(minLength: 0)
                        }
                    }
                }

                Text(item.showcase?.headline ?? item.subtitle)
                    .font(.system(size: 11.5, weight: item.showcase != nil ? .semibold : .regular))
                    .foregroundStyle(item.showcase != nil ? tokens.primaryText : tokens.secondaryText)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, minHeight: 28, alignment: .topLeading)

                if isManualExpanded, let highlights = item.showcase?.highlights, !highlights.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(Array(highlights.enumerated()), id: \.offset) { _, point in
                            (
                                Text("• " + point.title + "：")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundColor(tokens.primaryText)
                                +
                                Text(point.detail)
                                    .font(.system(size: 10.5))
                                    .foregroundColor(tokens.secondaryText)
                            )
                            .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(tokens.subtleSurface)
                    )
                }

                if let pendingUpdate,
                   let note = pendingUpdate.changelog?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !note.isEmpty {
                    HStack(spacing: 4.5) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(tokens.accent)
                        Text("v\(pendingUpdate.availableVersion)：\(note)")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(tokens.secondaryText)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .help(note)
                }

                HStack(spacing: 6) {
                    if !item.tags.isEmpty {
                        EdgeFlowWrapLayout(spacing: 5, rowSpacing: 4) {
                            ForEach(item.tags.prefix(4), id: \.self) { tag in
                                Text("#\(tag)")
                                    .font(.system(size: 9.5, weight: .medium))
                                    .foregroundStyle(tokens.tertiaryText)
                                    .padding(.horizontal, 6.5)
                                    .padding(.vertical, 2)
                                    .background(Capsule(style: .continuous).fill(tokens.subtleSurface))
                            }
                        }
                    }

                    Spacer(minLength: 4)

                    if let highlights = item.showcase?.highlights, !highlights.isEmpty {
                        Button {
                            withAnimation(.easeOut(duration: 0.18)) {
                                if expandedGridManualIDs.contains(item.id) {
                                    expandedGridManualIDs.remove(item.id)
                                } else {
                                    expandedGridManualIDs.insert(item.id)
                                }
                            }
                        } label: {
                            Text(isManualExpanded ? "收起用法" : "查看用法")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(tokens.accent)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("edgedeck.marketplace.toggleManual.\(item.id)")
                    }
                }

                Spacer(minLength: 2)

                Divider()
                    .overlay(tokens.hairline.opacity(0.75))

                catalogCardActionBar(item: item, installed: installed, trust: trust)
            }
        }
    }

    @ViewBuilder
    private func catalogCardActionBar(
        item: EdgeMarketplaceItem,
        installed: EdgeExtensionItem?,
        trust: EdgeExtensionTrustStatus?
    ) -> some View {
        let pendingUpdate = updateCoordinator.availableUpdate(for: item.id)
        let compatibility = updateCoordinator.compatibilityStatus(for: item)
        let isCompatible = (compatibility == .compatible)
        let hasNewerCatalogVersion: Bool = {
            guard let installed else { return false }
            return EdgePluginVersion(item.version) > EdgePluginVersion(installed.descriptor.manifest.version)
        }()
        let hasRemoteArtifact = item.resolvedArtifact(for: updateCoordinator.platform) != nil
        let isUpdatingThis = updateCoordinator.activeUpdatingIDs.contains(item.id)
        let isConfirmingUninstall = pendingUninstallID == item.id

        if isConfirmingUninstall, let installed {
            inlineUninstallConfirmation(
                extensionID: installed.id,
                displayName: item.name,
                compact: true
            )
        } else {
            HStack(spacing: 6) {
                if let installed {
                    if let pendingUpdate {
                        Button {
                            Task { @MainActor in
                                await performSingleUpdate(pendingUpdate)
                            }
                        } label: {
                            if isUpdatingThis {
                                HStack(spacing: 4) {
                                    ProgressView()
                                        .controlSize(.mini)
                                    Text("更新中")
                                }
                            } else {
                                Label("更新", systemImage: "arrow.triangle.2.circlepath")
                            }
                        }
                        .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                        .disabled(isUpdatingThis || updateCoordinator.isUpdating)
                        .help("原子更新至 v\(pendingUpdate.availableVersion)（完整保留用户参数配置）")
                        .accessibilityIdentifier("edgedeck.marketplace.update.\(item.id)")
                    } else if !isCompatible && hasNewerCatalogVersion {
                        Button {} label: {
                            Label("更新", systemImage: "exclamationmark.triangle")
                        }
                        .buttonStyle(EdgeTextActionButtonStyle())
                        .disabled(true)
                        .opacity(0.55)
                        .help(Self.compatibilityDetailMessage(for: compatibility, availableVersion: item.version) ?? "")
                        .accessibilityIdentifier("edgedeck.marketplace.updateDisabled.\(item.id)")
                    }

                    if let trust, !trust.isTrusted {
                        Button {
                            extensionManager.trust(installed.id)
                            showStatus("已确认 SHA-256 并启用「\(item.name)」", tone: "ok")
                        } label: {
                            Label(
                                trust == .untrusted ? "信任" : "重审",
                                systemImage: "checkmark.shield"
                            )
                        }
                        .buttonStyle(EdgeTextActionButtonStyle(prominent: pendingUpdate == nil))
                    }

                    Button {
                        selectedInstalledID = installed.id
                        pendingUninstallID = nil
                        pendingUninstallRemoveConfig = false
                        withAnimation(.spring(response: 0.24, dampingFraction: 0.92)) {
                            selectedTab = .installed
                        }
                    } label: {
                        Label("微调", systemImage: "slider.horizontal.3")
                    }
                    .buttonStyle(EdgeTextActionButtonStyle(prominent: trust?.isTrusted == true && pendingUpdate == nil))
                    .accessibilityIdentifier("edgedeck.marketplace.tweak.\(item.id)")

                    if let onOpenWorkbench, installed.descriptor.manifest.hasWorkbench, trust?.isTrusted == true {
                        Button {
                            onOpenWorkbench(installed.id)
                        } label: {
                            Label("工作台", systemImage: "macwindow")
                        }
                        .buttonStyle(EdgeTextActionButtonStyle())
                    }

                    Spacer(minLength: 4)

                    Button {
                        withAnimation(.spring(response: 0.22, dampingFraction: 0.92)) {
                            pendingUninstallID = installed.id
                            pendingUninstallRemoveConfig = false
                        }
                    } label: {
                        Label("一键卸载", systemImage: "trash")
                    }
                    .buttonStyle(EdgeTextActionButtonStyle(destructive: true))
                    .accessibilityIdentifier("edgedeck.marketplace.cardUninstall.\(item.id)")
                } else if !isCompatible {
                    Button {} label: {
                        Label("暂不可安装", systemImage: "exclamationmark.triangle")
                    }
                    .buttonStyle(EdgeTextActionButtonStyle())
                    .disabled(true)
                    .opacity(0.55)
                    .help(Self.compatibilityDetailMessage(for: compatibility, availableVersion: item.version) ?? "")
                    .accessibilityIdentifier("edgedeck.marketplace.installDisabled.\(item.id)")

                    Spacer(minLength: 4)

                    Text(item.author)
                        .font(.system(size: 10))
                        .foregroundStyle(tokens.tertiaryText)
                        .lineLimit(1)
                } else if hasRemoteArtifact {
                    Button {
                        Task { @MainActor in
                            await installRemoteArchiveItem(item)
                        }
                    } label: {
                        if isUpdatingThis {
                            HStack(spacing: 4) {
                                ProgressView()
                                    .controlSize(.mini)
                                Text("安装中")
                            }
                        } else {
                            Label("下载安装", systemImage: "arrow.down.circle.fill")
                        }
                    }
                    .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                    .disabled(isUpdatingThis || updateCoordinator.isUpdating)
                    .accessibilityIdentifier("edgedeck.marketplace.install.\(item.id)")

                    Spacer(minLength: 4)

                    Text(item.author)
                        .font(.system(size: 10))
                        .foregroundStyle(tokens.tertiaryText)
                        .lineLimit(1)
                } else if item.id == "botstudio-bridge" {
                    Text("可选组件 · 刷新市场后单独安装")
                        .font(.system(size: 10))
                        .foregroundStyle(tokens.secondaryText)
                        .lineLimit(2)
                } else if let templateName = item.bundledTemplateName {
                    Button {
                        installBundledItem(item, templateName: templateName)
                    } label: {
                        Label("下载安装", systemImage: "arrow.down.circle.fill")
                    }
                    .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                    .accessibilityIdentifier("edgedeck.marketplace.install.\(item.id)")

                    Spacer(minLength: 4)

                    Text(item.author)
                        .font(.system(size: 10))
                        .foregroundStyle(tokens.tertiaryText)
                        .lineLimit(1)
                }
            }
        }
    }

    private func inlineUninstallConfirmation(
        extensionID: String,
        displayName: String,
        compact: Bool
    ) -> some View {
        let danger = EdgeChromePalette.toneColor("error", for: effectiveColorScheme)
        return VStack(alignment: .leading, spacing: compact ? 7 : 8) {
            HStack(spacing: 6) {
                Image(systemName: "trash")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(danger)
                Text("确认卸载「\(displayName)」？")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(tokens.primaryText)
                    .lineLimit(1)
                if !compact {
                    Text("将移除目录并撤销 SHA-256 信任")
                        .font(.system(size: 10.5))
                        .foregroundStyle(tokens.secondaryText)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }

            HStack(alignment: .center, spacing: 8) {
                Toggle(isOn: $pendingUninstallRemoveConfig) {
                    Text(compact ? "同时删除参数配置" : "同时删除参数配置（ExtensionConfigs/\(extensionID).json）")
                        .font(.system(size: 10.5))
                        .foregroundStyle(tokens.secondaryText)
                        .lineLimit(1)
                }
                .toggleStyle(.checkbox)
                .controlSize(.small)
                .accessibilityIdentifier("edgedeck.marketplace.uninstallRemoveConfig.\(extensionID)")

                Spacer(minLength: 4)

                Button {
                    withAnimation(.spring(response: 0.20, dampingFraction: 0.94)) {
                        pendingUninstallID = nil
                        pendingUninstallRemoveConfig = false
                    }
                } label: {
                    Text("取消")
                }
                .buttonStyle(EdgeTextActionButtonStyle())
                .accessibilityIdentifier("edgedeck.marketplace.cancelUninstall.\(extensionID)")

                Button {
                    performUninstall(extensionID: extensionID, displayName: displayName)
                } label: {
                    Text("确认卸载")
                }
                .buttonStyle(EdgeTextActionButtonStyle(destructive: true))
                .accessibilityIdentifier("edgedeck.marketplace.confirmUninstall.\(extensionID)")
            }
        }
        .padding(.top, 2)
    }

    // MARK: - Tab 2: Installed Extensions & Live Parameter Tweaker

    @ViewBuilder
    private var installedTweakerSection: some View {
        if extensionManager.items.isEmpty {
            EdgeGlassCard(cornerRadius: 14, padding: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("尚未安装任何扩展")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(tokens.primaryText)
                    Text("可一键启用 5 款零权限推荐套装（系统控制、剪贴板历史、进程体检等），或前往「精选市场」按手册挑选。")
                        .font(.system(size: 11))
                        .foregroundStyle(tokens.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        Button {
                            isShowingStarterSheet = true
                        } label: {
                            Label("查看 5 款推荐套装", systemImage: "sparkles.rectangle.stack.fill")
                        }
                        .buttonStyle(EdgeTextActionButtonStyle(prominent: true))

                        Button {
                            selectedTab = .curated
                        } label: {
                            Label("浏览精选市场", systemImage: "square.grid.2x2")
                        }
                        .buttonStyle(EdgeTextActionButtonStyle())
                    }
                }
            }
        } else if filteredInstalledItems.isEmpty {
            EdgeGlassCard(cornerRadius: 14, padding: 16) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(tokens.tertiaryText)
                    Text("没有匹配“\(searchQuery)”的已安装扩展")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(tokens.secondaryText)
                    Spacer(minLength: 4)
                    Button("清空搜索") {
                        searchQuery = ""
                    }
                    .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                }
            }
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(filteredInstalledItems) { item in
                        let isSelected = resolvedSelectedInstalledItem?.id == item.id
                        let status = resolvedTrustStatus(for: item)
                        Button {
                            selectedInstalledID = item.id
                            pendingUninstallID = nil
                            pendingUninstallRemoveConfig = false
                        } label: {
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(trustDotColor(for: status))
                                    .frame(width: 6, height: 6)
                                EdgeExtensionLogoView(
                                    extensionID: item.id,
                                    rootURL: item.descriptor.rootURL,
                                    logoFileName: item.descriptor.manifest.logo,
                                    fallbackSymbol: item.descriptor.manifest.icon,
                                    accentColor: isSelected ? tokens.activePillText : tokens.secondaryText,
                                    size: 15,
                                    framed: false
                                )
                                Text(item.descriptor.manifest.name)
                                    .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                                    .lineLimit(1)
                                if updateCoordinator.availableUpdate(for: item.id) != nil {
                                    Image(systemName: "arrow.triangle.2.circlepath")
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundStyle(isSelected ? tokens.activePillText : tokens.accent)
                                } else if !item.descriptor.manifest.configSchema.isEmpty {
                                    Image(systemName: "slider.horizontal.3")
                                        .font(.system(size: 9, weight: .semibold))
                                        .opacity(0.75)
                                }
                            }
                            .foregroundStyle(isSelected ? tokens.activePillText : tokens.secondaryText)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5.5)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(isSelected ? tokens.activePillFill : tokens.inactivePillFill)
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("edgedeck.marketplace.installed.\(item.id)")
                    }
                }
            }

            if let active = resolvedSelectedInstalledItem {
                installedExtensionDetailCard(active)
            }
        }
    }

    private func installedExtensionDetailCard(_ item: EdgeExtensionItem) -> some View {
        let trustStatus = resolvedTrustStatus(for: item)
        let manifest = item.descriptor.manifest
        let catalogItem = combinedCatalogItems.first(where: { $0.id == item.id })
        let compatibility = catalogItem.map { updateCoordinator.compatibilityStatus(for: $0) } ?? .compatible
        let isOfficialSignatureVerified = updateCoordinator.isOfficialSignatureVerified(for: item.id)
        let isThirdPartySignatureVerified = !isOfficialSignatureVerified && updateCoordinator.isSignatureVerified(for: item.id)

        return EdgeGlassCard(cornerRadius: 14, padding: 14) {
            VStack(alignment: .leading, spacing: 11) {
                HStack(alignment: .top, spacing: 10) {
                    EdgeExtensionLogoView(
                        extensionID: item.id,
                        rootURL: item.descriptor.rootURL,
                        logoFileName: manifest.logo,
                        fallbackSymbol: manifest.icon,
                        accentColor: tokens.accent,
                        size: 42,
                        framed: true
                    )

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(manifest.name)
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(tokens.primaryText)

                            Text("v\(manifest.version)")
                                .font(.system(size: 10))
                                .monospacedDigit()
                                .foregroundStyle(tokens.tertiaryText)

                            Spacer(minLength: 4)

                            if isOfficialSignatureVerified {
                                pillBadge(
                                    text: "官方已验签",
                                    color: EdgeChromePalette.toneColor("ok", for: effectiveColorScheme)
                                )
                            } else if isThirdPartySignatureVerified {
                                pillBadge(
                                    text: "第三方已验签",
                                    color: EdgeChromePalette.toneColor("warn", for: effectiveColorScheme)
                                )
                            }

                            trustStatusPill(trustStatus)
                        }

                        if let subtitle = manifest.subtitle, !subtitle.isEmpty {
                            Text(subtitle)
                                .font(.system(size: 11))
                                .foregroundStyle(tokens.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Text("ID：\(item.id) · SHA-256：\(item.fingerprintSummary)")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(tokens.tertiaryText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }

                if let pendingUpdate = updateCoordinator.availableUpdate(for: item.id) {
                    let isUpdatingThis = updateCoordinator.activeUpdatingIDs.contains(item.id)
                    let okColor = EdgeChromePalette.toneColor("ok", for: effectiveColorScheme)
                    let warnColor = EdgeChromePalette.toneColor("warn", for: effectiveColorScheme)
                    let hasDeclaredSig = updateCoordinator.hasDeclaredSignature(for: pendingUpdate.catalogItem)
                    let hasOfficialSig = updateCoordinator.hasOfficialDeclaredSignature(for: pendingUpdate.catalogItem)
                    let verifyBadgeText: String = {
                        if hasOfficialSig { return "官方 Ed25519 签名" }
                        if pendingUpdate.isOfficialVerified { return "官方 SHA-256 已校验" }
                        if hasDeclaredSig { return "第三方 Ed25519 签名·需手动核验" }
                        return "第三方源·需手动核验"
                    }()
                    HStack(alignment: .center, spacing: 9) {
                        Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(tokens.accent)

                        VStack(alignment: .leading, spacing: 2.5) {
                            HStack(spacing: 6) {
                                Text("发现新版本 v\(pendingUpdate.installedVersion) → v\(pendingUpdate.availableVersion)")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(tokens.primaryText)

                                pillBadge(
                                    text: verifyBadgeText,
                                    color: (hasOfficialSig || pendingUpdate.isOfficialVerified) ? okColor : warnColor
                                )
                            }

                            Text(
                                (pendingUpdate.changelog?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                                    ? "\(pendingUpdate.changelog!) · 个人参数配置将自动保留"
                                    : "采用原子替换升级扩展目录，现有 ExtensionConfigs 个人参数配置将完整保留。"
                            )
                            .font(.system(size: 10.5))
                            .foregroundStyle(tokens.secondaryText)
                            .lineLimit(2)
                        }

                        Spacer(minLength: 6)

                        Button {
                            Task { @MainActor in
                                await performSingleUpdate(pendingUpdate)
                            }
                        } label: {
                            if isUpdatingThis {
                                HStack(spacing: 4) {
                                    ProgressView()
                                        .controlSize(.mini)
                                    Text("更新中")
                                }
                            } else {
                                Label("立即更新", systemImage: "arrow.down.circle.fill")
                            }
                        }
                        .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                        .disabled(isUpdatingThis || updateCoordinator.isUpdating)
                        .accessibilityIdentifier("edgedeck.marketplace.installedUpdate.\(item.id)")
                    }
                    .padding(10)
                    .background(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(tokens.accent.opacity(tokens.isDark ? 0.16 : 0.09))
                    )
                } else if let catalogItem,
                          compatibility != .compatible,
                          EdgePluginVersion(catalogItem.version) > EdgePluginVersion(manifest.version) {
                    let warnColor = EdgeChromePalette.toneColor("warn", for: effectiveColorScheme)
                    let badgeText = Self.compatibilityWarningBadgeText(for: compatibility) ?? "暂不兼容"
                    let detailText = Self.compatibilityDetailMessage(for: compatibility, availableVersion: catalogItem.version) ?? ""
                    HStack(alignment: .center, spacing: 9) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(warnColor)

                        VStack(alignment: .leading, spacing: 2.5) {
                            HStack(spacing: 6) {
                                Text("发现新版本 v\(catalogItem.version)")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(tokens.primaryText)

                                pillBadge(text: badgeText, color: warnColor)
                            }

                            Text(detailText)
                                .font(.system(size: 10.5))
                                .foregroundStyle(tokens.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Spacer(minLength: 6)

                        Button {} label: {
                            Label("暂不可更新", systemImage: "xmark.circle")
                        }
                        .buttonStyle(EdgeTextActionButtonStyle())
                        .disabled(true)
                        .opacity(0.6)
                        .accessibilityIdentifier("edgedeck.marketplace.installedUpdateDisabled.\(item.id)")
                    }
                    .padding(10)
                    .background(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(warnColor.opacity(tokens.isDark ? 0.14 : 0.09))
                    )
                }

                if case let .pendingReTrust(previousHash, currentHash) = trustStatus {
                    let danger = EdgeChromePalette.toneColor("error", for: effectiveColorScheme)
                    VStack(alignment: .leading, spacing: 7) {
                        HStack(alignment: .top, spacing: 7) {
                            Image(systemName: "exclamationmark.shield.fill")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(danger)
                                .padding(.top, 1)

                            VStack(alignment: .leading, spacing: 2) {
                                Text("代码已变更·待重审（PendingReTrust）")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(tokens.primaryText)
                                Text("检测到 Extensions/\(item.id)/ 内容发生变动，已自动熔断执行。原指纹 \(String(previousHash.prefix(8))) → 当前 \(String(currentHash.prefix(8)))。")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(tokens.secondaryText)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }

                        HStack(spacing: 8) {
                            Button {
                                extensionManager.trust(item.id)
                                showStatus("已重新核验 SHA-256 并信任「\(manifest.name)」", tone: "ok")
                            } label: {
                                Label("重新核验并信任", systemImage: "checkmark.shield.fill")
                            }
                            .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                            .accessibilityIdentifier("edgedeck.marketplace.retrust.\(item.id)")

                            Button {
                                NSWorkspace.shared.open(item.descriptor.rootURL)
                            } label: {
                                Label("检查代码目录", systemImage: "folder")
                            }
                            .buttonStyle(EdgeTextActionButtonStyle())
                        }
                    }
                    .padding(10)
                    .background(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(danger.opacity(tokens.isDark ? 0.14 : 0.09))
                    )
                } else if trustStatus == .untrusted {
                    let warn = EdgeChromePalette.toneColor("warn", for: effectiveColorScheme)
                    HStack(spacing: 8) {
                        Image(systemName: "shield.lefthalf.filled")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(warn)
                        Text("此扩展尚未获得信任，脚本与动作当前处于拦截状态。")
                            .font(.system(size: 10.5))
                            .foregroundStyle(tokens.secondaryText)
                        Spacer(minLength: 4)
                        Button {
                            extensionManager.trust(item.id)
                            showStatus("已信任并启用「\(manifest.name)」", tone: "ok")
                        } label: {
                            Text("确认信任")
                        }
                        .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                    }
                    .padding(9)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(warn.opacity(tokens.isDark ? 0.13 : 0.09))
                    )
                }

                EdgeFlowWrapLayout(spacing: 6, rowSpacing: 6) {
                    Button {
                        promptExportArchive(for: item)
                    } label: {
                        Label("导出 .edgedeckext", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(EdgeTextActionButtonStyle())
                    .help("仅打包洁净的 Extensions/\(item.id)/，绝不包含个人配置")
                    .accessibilityIdentifier("edgedeck.marketplace.export.\(item.id)")

                    if let onAskAgentToTweak {
                        Button {
                            onAskAgentToTweak(item.id)
                        } label: {
                            Label("让 Agent 微调", systemImage: "sparkles")
                        }
                        .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                        .accessibilityIdentifier("edgedeck.marketplace.askAgent.\(item.id)")
                    }

                    if let onOpenWorkbench, manifest.hasWorkbench, trustStatus.isTrusted {
                        Button {
                            onOpenWorkbench(item.id)
                        } label: {
                            Label("打开工作台", systemImage: "macwindow")
                        }
                        .buttonStyle(EdgeTextActionButtonStyle())
                    }

                    Button {
                        NSWorkspace.shared.open(item.descriptor.rootURL)
                    } label: {
                        Label("打开目录", systemImage: "folder")
                    }
                    .buttonStyle(EdgeTextActionButtonStyle())

                    if trustStatus.isTrusted {
                        Button {
                            extensionManager.revoke(item.id)
                            showStatus("已撤销「\(manifest.name)」的信任授权", tone: "info")
                        } label: {
                            Label("撤销信任", systemImage: "hand.raised")
                        }
                        .buttonStyle(EdgeTextActionButtonStyle(destructive: true))
                    }

                    Button {
                        withAnimation(.spring(response: 0.22, dampingFraction: 0.92)) {
                            pendingUninstallID = item.id
                            pendingUninstallRemoveConfig = false
                        }
                    } label: {
                        Label("卸载", systemImage: "trash")
                    }
                    .buttonStyle(EdgeTextActionButtonStyle(destructive: true))
                    .accessibilityIdentifier("edgedeck.marketplace.uninstall.\(item.id)")
                }

                if pendingUninstallID == item.id {
                    Divider()
                        .overlay(tokens.hairline)

                    inlineUninstallConfirmation(
                        extensionID: item.id,
                        displayName: manifest.name,
                        compact: false
                    )
                }

                Divider()
                    .overlay(tokens.hairline)

                if !manifest.configSchema.isEmpty {
                    EdgeConfigSchemaFormView(
                        extensionID: item.id,
                        schema: manifest.configSchema,
                        configStore: configStore,
                        onConfigSaved: { savedID in
                            onConfigSaved?(savedID)
                            Task { @MainActor in
                                await extensionManager.refreshCard(extensionID: savedID)
                            }
                        }
                    )
                } else {
                    HStack(spacing: 8) {
                        Image(systemName: "info.circle")
                            .font(.system(size: 12))
                            .foregroundStyle(tokens.tertiaryText)
                        Text("该扩展当前未声明 configSchema（v1 兼容模式）。点击「让 Agent 微调」即可为其添加可视化参数。")
                            .font(.system(size: 10.5))
                            .foregroundStyle(tokens.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }
}
