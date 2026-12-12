import AppKit
import Combine
import EdgeDeckCore
import SwiftUI
import WebKit

public enum EdgeWorkbenchBridgeScript {
    public static let messageHandlerName = "edgedeckExtension"

    public static func makeUserScriptSource(
        for descriptor: EdgeExtensionDescriptor,
        configJSON: String = "{}"
    ) -> String {
        let metaDict: [String: String] = [
            "id": descriptor.id,
            "name": descriptor.manifest.name,
            "version": descriptor.manifest.version,
            "extensionDir": descriptor.rootURL.path,
            "host": "EdgeDeck",
        ]
        let metaJSON = (try? String(
            data: JSONSerialization.data(withJSONObject: metaDict, options: [.sortedKeys]),
            encoding: .utf8
        )) ?? "{}"
        let safeConfigJSON: String = {
            let trimmed = configJSON.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  let data = trimmed.data(using: .utf8),
                  (try? JSONSerialization.jsonObject(with: data, options: [])) != nil else {
                return "{}"
            }
            return trimmed
        }()

        return """
        (() => {
          const initialConfig = Object.freeze(\(safeConfigJSON));
          const bridge = Object.freeze({
            meta: Object.freeze(\(metaJSON)),
            config: initialConfig,
            invoke(action, params = {}) {
              return window.webkit.messageHandlers.\(messageHandlerName).postMessage({ action, params });
            },
            runAction(action, params = {}) {
              return window.webkit.messageHandlers.\(messageHandlerName).postMessage({ action, params });
            },
            getConfig() {
              return window.webkit.messageHandlers.\(messageHandlerName).postMessage({ __control: 'getConfig' });
            },
            reload() {
              return window.webkit.messageHandlers.\(messageHandlerName).postMessage({ __control: 'reload' });
            }
          });
          window.edgedeck = bridge;
          window.harvis = bridge;
        })();
        """
    }
}

public enum EdgeHubSection: String, CaseIterable, Identifiable, Sendable {
    case marketplace
    case skins
    case agentStudio
    case workbench

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .marketplace: return "插件市场"
        case .skins: return "皮肤与图标"
        case .agentStudio: return "让 Agent 创造"
        case .workbench: return "扩展工作台"
        }
    }

    public var symbolName: String {
        switch self {
        case .marketplace: return "square.grid.2x2"
        case .skins: return "paintpalette"
        case .agentStudio: return "sparkles"
        case .workbench: return "macwindow.on.rectangle"
        }
    }
}

@MainActor
public final class EdgeWorkbenchWindowController: NSWindowController, NSWindowDelegate {
    public static let shared = EdgeWorkbenchWindowController()

    @MainActor
    final class SelectionState: ObservableObject {
        @Published var activeSection: EdgeHubSection = .workbench
        @Published var selectedExtensionID: String?
        @Published var marketplaceTab: EdgeMarketplaceTab = .curated
        @Published var marketplaceCategory: EdgeMarketplaceCategory = .all
        @Published var marketplaceViewMode: EdgeMarketplaceViewMode = .showcase
        @Published var skinMarketTab: EdgeAppearanceMarketTab = .skins
        @Published var presentStarterSheet: Bool = false
        @Published var renderStarterSheetInlineForSnapshot: Bool = false
        @Published var agentMode: EdgeAgentTaskMode = .createExtension
        @Published var agentTargetExtensionID: String?
        @Published var agentGoal: String = ""
        @Published var manualReloadNonce: Int = 0
        @Published var viewInstanceNonce: Int = 0
    }

    private let selectionState = SelectionState()
    private var activeManager: EdgeExtensionManager = .shared
    private var activePreferences: EdgeDeckPreferences = .shared
    private var activeSkinStore: EdgeSkinStore = .shared
    private var activeWatcher: EdgeFileWatchCoordinator = .shared
    private var activePaths: EdgeAppPaths = .shared
    private var skinCancellable: AnyCancellable?
    private var sectionCancellable: AnyCancellable?
    private var visualCheckAppearance: NSAppearance?

    public init() {
        super.init(window: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public func show(
        extensionManager: EdgeExtensionManager = .shared,
        preferences: EdgeDeckPreferences = .shared,
        skinStore: EdgeSkinStore = .shared,
        fileWatchCoordinator: EdgeFileWatchCoordinator = .shared,
        paths: EdgeAppPaths = .shared,
        selectedExtensionID: String? = nil,
        section: EdgeHubSection = .workbench,
        marketplaceTab: EdgeMarketplaceTab? = nil,
        marketplaceCategory: EdgeMarketplaceCategory? = nil,
        marketplaceViewMode: EdgeMarketplaceViewMode? = nil,
        skinMarketTab: EdgeAppearanceMarketTab = .skins,
        presentStarterSheet: Bool = false,
        agentMode: EdgeAgentTaskMode? = nil,
        agentTargetExtensionID: String? = nil,
        agentGoal: String? = nil
    ) {
        activeManager = extensionManager
        activePreferences = preferences
        activeSkinStore = skinStore
        activeWatcher = fileWatchCoordinator
        activePaths = paths
        visualCheckAppearance = nil

        if extensionManager.items.isEmpty {
            extensionManager.reload()
        }

        let workbenchItems = extensionManager.items.filter { $0.descriptor.manifest.hasWorkbench }
        if let requested = selectedExtensionID,
           workbenchItems.contains(where: { $0.id == requested }) {
            selectionState.selectedExtensionID = requested
        } else if selectionState.selectedExtensionID == nil
                    || !workbenchItems.contains(where: { $0.id == selectionState.selectedExtensionID }) {
            selectionState.selectedExtensionID = workbenchItems.first?.id
        }

        selectionState.activeSection = section
        if let marketplaceTab {
            selectionState.marketplaceTab = marketplaceTab
        }
        if let marketplaceCategory {
            selectionState.marketplaceCategory = marketplaceCategory
        }
        if let marketplaceViewMode {
            selectionState.marketplaceViewMode = marketplaceViewMode
        }
        selectionState.skinMarketTab = skinMarketTab
        selectionState.presentStarterSheet = presentStarterSheet
        selectionState.renderStarterSheetInlineForSnapshot = false
        if let agentMode {
            selectionState.agentMode = agentMode
        }
        if let agentTargetExtensionID {
            selectionState.agentTargetExtensionID = agentTargetExtensionID
        }
        if let agentGoal {
            selectionState.agentGoal = agentGoal
        }
        selectionState.viewInstanceNonce &+= 1

        let resolvedSkin = resolvedActiveSkin(preferences: preferences, skinStore: skinStore)
        let targetAppearance = resolvedAppearance(preferences: preferences, activeSkin: resolvedSkin)
        let rootView = makeRootView(
            forcedColorScheme: nil,
            activeSkinOverride: nil
        )

        observeSkinChanges(preferences: preferences, skinStore: skinStore)

        if let existing = window {
            existing.appearance = targetAppearance
            existing.title = "EdgeDeck · \(section.displayName)"
            if let hosting = existing.contentViewController as? NSHostingController<AnyView> {
                hosting.rootView = rootView
            } else {
                existing.contentViewController = NSHostingController(rootView: rootView)
            }
            existing.makeKeyAndOrderFront(nil)
            NSApplication.shared.activate(ignoringOtherApps: true)
            return
        }

        let hostingController = NSHostingController(rootView: rootView)
        let createdWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1060, height: 720),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        createdWindow.title = "EdgeDeck · \(section.displayName)"
        createdWindow.contentMinSize = NSSize(width: 780, height: 520)
        createdWindow.isReleasedWhenClosed = false
        createdWindow.appearance = targetAppearance
        createdWindow.contentViewController = hostingController
        createdWindow.delegate = self
        createdWindow.center()

        self.window = createdWindow
        createdWindow.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    public func presentHubForVisualCheck(
        section: EdgeHubSection,
        marketplaceTab: EdgeMarketplaceTab = .installed,
        marketplaceCategory: EdgeMarketplaceCategory = .all,
        marketplaceViewMode: EdgeMarketplaceViewMode = .showcase,
        skinMarketTab: EdgeAppearanceMarketTab = .skins,
        presentStarterSheet: Bool = false,
        selectedExtensionID: String? = nil,
        agentMode: EdgeAgentTaskMode = .createExtension,
        agentGoal: String = "",
        skin: EdgeSkinDefinition,
        preferences: EdgeDeckPreferences,
        extensionManager: EdgeExtensionManager,
        skinStore: EdgeSkinStore,
        fileWatchCoordinator: EdgeFileWatchCoordinator,
        paths: EdgeAppPaths = .shared,
        size: NSSize = NSSize(width: 1160, height: 820)
    ) {
        activeManager = extensionManager
        activePreferences = preferences
        activeSkinStore = skinStore
        activeWatcher = fileWatchCoordinator
        activePaths = paths

        selectionState.activeSection = section
        selectionState.selectedExtensionID = selectedExtensionID ?? extensionManager.items.first?.id
        selectionState.marketplaceTab = marketplaceTab
        selectionState.marketplaceCategory = marketplaceCategory
        selectionState.marketplaceViewMode = marketplaceViewMode
        selectionState.skinMarketTab = skinMarketTab
        selectionState.presentStarterSheet = presentStarterSheet
        selectionState.renderStarterSheetInlineForSnapshot = presentStarterSheet
        selectionState.agentMode = agentMode
        selectionState.agentTargetExtensionID = selectedExtensionID
        selectionState.agentGoal = agentGoal
        selectionState.viewInstanceNonce &+= 1

        let effectiveAppearance = NSAppearance(named: skin.isDark ? .darkAqua : .aqua)
        visualCheckAppearance = effectiveAppearance
        let forcedScheme: ColorScheme = skin.isDark ? .dark : .light
        let rootView = makeRootView(
            forcedColorScheme: forcedScheme,
            activeSkinOverride: skin
        )

        let hostingController = NSHostingController(rootView: rootView)
        let createdWindow = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: size.width, height: size.height),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        createdWindow.isOpaque = false
        createdWindow.backgroundColor = .clear
        createdWindow.hasShadow = false
        createdWindow.appearance = effectiveAppearance
        createdWindow.contentViewController = hostingController
        createdWindow.setFrame(NSRect(x: 100, y: 100, width: size.width, height: size.height), display: true)
        self.window = createdWindow
        createdWindow.orderFrontRegardless()
        createdWindow.contentView?.layoutSubtreeIfNeeded()
        if let contentView = createdWindow.contentView {
            Self.hideLegacyScrollbars(in: contentView)
        }
        createdWindow.displayIfNeeded()
    }

    public func writeVisualCheckSnapshotPNG(to url: URL) throws {
        guard let window else {
            throw NSError(
                domain: "EdgeWorkbenchWindowController",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Hub window is not presented for visual snapshot."]
            )
        }
        try EdgeQuickSearchController.captureWindowPNG(
            window,
            appearance: visualCheckAppearance ?? window.appearance,
            to: url
        )
    }

    public func selectExtension(_ extensionID: String) {
        selectionState.selectedExtensionID = extensionID
    }

    public func windowWillClose(_ notification: Notification) {
        skinCancellable?.cancel()
        skinCancellable = nil
        sectionCancellable?.cancel()
        sectionCancellable = nil
        if let contentView = window?.contentView {
            Self.teardownWebViews(in: contentView)
        }
        window?.contentViewController = nil
        window = nil
        _ = EdgeMemoryRegistry.shared.refreshSnapshot()
    }

    private func makeRootView(
        forcedColorScheme: ColorScheme?,
        activeSkinOverride: EdgeSkinDefinition?
    ) -> AnyView {
        let base = EdgeHubContainerView(
            manager: activeManager,
            preferences: activePreferences,
            skinStore: activeSkinStore,
            fileWatchCoordinator: activeWatcher,
            paths: activePaths,
            selection: selectionState,
            activeSkinOverride: activeSkinOverride
        )
        if let forcedColorScheme {
            return AnyView(base.environment(\.colorScheme, forcedColorScheme))
        }
        return AnyView(base)
    }

    private func observeSkinChanges(
        preferences: EdgeDeckPreferences,
        skinStore: EdgeSkinStore
    ) {
        skinCancellable?.cancel()
        skinCancellable = Publishers.Merge(
            preferences.$activeSkinID.map { _ in () },
            preferences.$appearanceMode.map { _ in () }
        )
        .sink { [weak self] _ in
            Task { @MainActor in
                guard let self, let window = self.window, self.visualCheckAppearance == nil else { return }
                let resolved = self.resolvedActiveSkin(preferences: preferences, skinStore: skinStore)
                window.appearance = self.resolvedAppearance(preferences: preferences, activeSkin: resolved)
            }
        }
        sectionCancellable?.cancel()
        sectionCancellable = selectionState.$activeSection
            .sink { [weak self] section in
                Task { @MainActor in
                    guard let self, let window = self.window, self.visualCheckAppearance == nil else { return }
                    window.title = "EdgeDeck · \(section.displayName)"
                }
            }
    }

    private func resolvedActiveSkin(
        preferences: EdgeDeckPreferences,
        skinStore: EdgeSkinStore
    ) -> EdgeSkinDefinition? {
        if preferences.appearanceMode == .system {
            return nil
        }
        return skinStore.skin(for: preferences.activeSkinID)
            ?? EdgeSkinPresets.preset(id: preferences.activeSkinID)
            ?? EdgeSkinPresets.preset(forLegacyAppearance: preferences.appearanceMode)
    }

    private func resolvedAppearance(
        preferences: EdgeDeckPreferences,
        activeSkin: EdgeSkinDefinition?
    ) -> NSAppearance? {
        if preferences.appearanceMode == .system {
            return nil
        }
        if let activeSkin {
            return NSAppearance(named: activeSkin.isDark ? .darkAqua : .aqua)
        }
        return preferences.appearanceMode.nsAppearanceName.flatMap { NSAppearance(named: $0) }
    }

    private static func hideLegacyScrollbars(in view: NSView) {
        if let scrollView = view as? NSScrollView {
            scrollView.scrollerStyle = .overlay
            scrollView.hasVerticalScroller = false
            scrollView.hasHorizontalScroller = false
            scrollView.autohidesScrollers = true
        }
        for subview in view.subviews {
            hideLegacyScrollbars(in: subview)
        }
    }

    private static func teardownWebViews(in view: NSView) {
        if let webView = view as? WKWebView {
            webView.configuration.userContentController.removeScriptMessageHandler(
                forName: EdgeWorkbenchBridgeScript.messageHandlerName,
                contentWorld: .page
            )
            webView.navigationDelegate = nil
            webView.stopLoading()
            webView.loadHTMLString("", baseURL: nil)
            EdgeMemoryRegistry.shared.unregisterWebView(webView)
            return
        }
        for subview in view.subviews {
            teardownWebViews(in: subview)
        }
    }
}

private struct EdgeHubContainerView: View {
    @ObservedObject var manager: EdgeExtensionManager
    @ObservedObject var preferences: EdgeDeckPreferences
    @ObservedObject var skinStore: EdgeSkinStore
    @ObservedObject var fileWatchCoordinator: EdgeFileWatchCoordinator
    let paths: EdgeAppPaths
    @ObservedObject var selection: EdgeWorkbenchWindowController.SelectionState
    let activeSkinOverride: EdgeSkinDefinition?

    @Environment(\.colorScheme) private var colorScheme

    private var resolvedSkin: EdgeSkinDefinition? {
        if let activeSkinOverride {
            return activeSkinOverride
        }
        if preferences.appearanceMode == .system {
            return nil
        }
        return skinStore.skin(for: preferences.activeSkinID)
            ?? EdgeSkinPresets.preset(id: preferences.activeSkinID)
            ?? skinStore.activeSkin
    }

    private var tokens: EdgeSkinTokens {
        EdgeChromePalette.tokens(
            for: preferences.appearanceMode,
            activeSkin: resolvedSkin,
            colorScheme: colorScheme
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            hubTopTabBar
            Divider().overlay(tokens.hairline)

            Group {
                switch selection.activeSection {
                case .marketplace:
                    EdgePluginMarketplaceView(
                        extensionManager: manager,
                        preferences: preferences,
                        configStore: manager.configStore,
                        paths: paths,
                        initialTab: selection.marketplaceTab,
                        initialCategory: selection.marketplaceCategory,
                        initialViewMode: selection.marketplaceViewMode,
                        initialSelectedExtensionID: selection.selectedExtensionID,
                        initialPresentStarterSheet: selection.presentStarterSheet,
                        renderStarterSheetInlineForSnapshot: selection.renderStarterSheetInlineForSnapshot,
                        onConfigSaved: { _ in
                            selection.manualReloadNonce &+= 1
                        },
                        onAskAgentToTweak: { extID in
                            selection.agentMode = .tweakExtension
                            selection.agentTargetExtensionID = extID
                            selection.agentGoal = ""
                            selection.activeSection = .agentStudio
                            selection.viewInstanceNonce &+= 1
                        },
                        onAskAgentToCreate: {
                            selection.agentMode = .createExtension
                            selection.agentTargetExtensionID = nil
                            selection.agentGoal = ""
                            selection.activeSection = .agentStudio
                            selection.viewInstanceNonce &+= 1
                        },
                        onOpenWorkbench: { extID in
                            selection.selectedExtensionID = extID
                            selection.activeSection = .workbench
                        },
                        onOpenDesktopWallpapers: {
                            selection.skinMarketTab = .wallpapers
                            selection.activeSection = .skins
                            selection.viewInstanceNonce &+= 1
                        }
                    )
                    .id("market-\(selection.viewInstanceNonce)")
                    .padding(18)

                case .skins:
                    EdgeSkinMarketplaceView(
                        preferences: preferences,
                        skinStore: skinStore,
                        initialMarketTab: selection.skinMarketTab,
                        onAskAgentForSkin: {
                            selection.agentMode = .createSkin
                            selection.agentTargetExtensionID = nil
                            selection.agentGoal = ""
                            selection.activeSection = .agentStudio
                            selection.viewInstanceNonce &+= 1
                        }
                    )
                    .id("skins-\(selection.viewInstanceNonce)")
                    .padding(18)

                case .agentStudio:
                    EdgeAgentCreatorView(
                        extensionManager: manager,
                        skinStore: skinStore,
                        fileWatchCoordinator: fileWatchCoordinator,
                        paths: paths,
                        initialMode: selection.agentMode,
                        initialTargetExtensionID: selection.agentTargetExtensionID,
                        initialGoal: selection.agentGoal,
                        onReloadRequested: {
                            manager.reload()
                            skinStore.reloadCustomSkins()
                            Task { @MainActor in
                                await manager.refreshAllCards()
                            }
                        }
                    )
                    .id("agent-\(selection.viewInstanceNonce)")
                    .padding(18)

                case .workbench:
                    EdgeWorkbenchView(
                        manager: manager,
                        selection: selection
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(
            LinearGradient(
                colors: [tokens.shellTop, tokens.shellBottom],
                startPoint: .top,
                endPoint: .bottom
            )
        )
        .environment(\.edgeAppearanceMode, preferences.appearanceMode)
        .environment(\.edgeActiveSkin, resolvedSkin)
        .environment(
            \.edgeSurfaceStyle,
            EdgeChromePalette.resolvedSurfaceStyle(
                activeSkin: resolvedSkin,
                override: preferences.surfaceStyleOverride
            )
        )
        .frame(minWidth: 780, minHeight: 520)
    }

    private var hubTopTabBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 7) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(tokens.accent.opacity(tokens.isDark ? 0.24 : 0.14))
                        .frame(width: 24, height: 24)
                    Image(systemName: "sidebar.squares.leading")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(tokens.accent)
                }

                Text(preferences.assistantName)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(tokens.primaryText)
            }

            Spacer(minLength: 10)

            HStack(spacing: 5) {
                ForEach(EdgeHubSection.allCases) { section in
                    let isSelected = selection.activeSection == section
                    Button {
                        withAnimation(.spring(response: 0.24, dampingFraction: 0.94)) {
                            selection.activeSection = section
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: section.symbolName)
                                .font(.system(size: 11, weight: .semibold))
                            Text(section.displayName)
                                .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                        }
                        .foregroundStyle(isSelected ? tokens.activePillText : tokens.secondaryText)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(
                            Capsule(style: .continuous)
                                .fill(isSelected ? tokens.activePillFill : tokens.inactivePillFill)
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("edgedeck.hub.tab.\(section.rawValue)")
                }
            }

            Spacer(minLength: 10)

            Text(resolvedSkin?.name ?? preferences.appearanceMode.displayName)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(tokens.tertiaryText)
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(
                    Capsule(style: .continuous)
                        .fill(tokens.subtleSurface)
                )
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(tokens.shellTop.opacity(0.95))
    }
}

private struct EdgeWorkbenchView: View {
    @ObservedObject var manager: EdgeExtensionManager
    @ObservedObject var selection: EdgeWorkbenchWindowController.SelectionState
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    private var tokens: EdgeSkinTokens {
        EdgeChromePalette.tokens(for: appearanceMode, activeSkin: activeSkin, colorScheme: colorScheme)
    }

    private var workbenchItems: [EdgeExtensionItem] {
        manager.items.filter { $0.descriptor.manifest.hasWorkbench }
    }

    private var selectedItem: EdgeExtensionItem? {
        if let id = selection.selectedExtensionID,
           let match = workbenchItems.first(where: { $0.id == id }) {
            return match
        }
        return workbenchItems.first
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            detailArea
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 760, minHeight: 480)
        .onChange(of: manager.items.map(\.id)) { _ in
            if let current = selection.selectedExtensionID,
               !workbenchItems.contains(where: { $0.id == current }) {
                selection.selectedExtensionID = workbenchItems.first?.id
            } else if selection.selectedExtensionID == nil {
                selection.selectedExtensionID = workbenchItems.first?.id
            }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "puzzlepiece.extension")
                    .foregroundStyle(EdgeChromePalette.accent(for: colorScheme))
                Text("扩展工作台")
                    .font(.system(size: 13.5, weight: .semibold))
                Spacer()
                Text("\(workbenchItems.count)")
                    .font(.caption.monospacedDigit())
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(EdgeChromePalette.subtleSurface(for: colorScheme))
                    .clipShape(Capsule())
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)

            Divider()

            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 4) {
                    if workbenchItems.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("尚未安装扩展")
                                .font(.system(size: 12.5, weight: .semibold))
                            Text("点击下方「新建示例扩展」即可体验零编译热加载，或复制 AI 提示词快速生成。")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                        .padding(10)
                    } else {
                        ForEach(workbenchItems) { item in
                            sidebarRow(item)
                        }
                    }
                }
                .padding(8)
            }

            if !manager.loadErrors.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 4) {
                    Text("加载提醒（\(manager.loadErrors.count)）")
                        .font(.caption2.bold())
                        .foregroundStyle(.red)
                    ForEach(Array(manager.loadErrors.prefix(3).enumerated()), id: \.offset) { _, err in
                        Text(err)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                .padding(10)
            }

            Divider()

            LazyVGrid(
                columns: [
                    GridItem(.flexible(minimum: 0), spacing: 8, alignment: .topLeading),
                    GridItem(.flexible(minimum: 0), spacing: 8, alignment: .topLeading),
                ],
                alignment: .leading,
                spacing: 6
            ) {
                sidebarActionButton(
                    title: "重载全部",
                    accessibilityLabel: "热重载全部扩展",
                    symbol: "arrow.clockwise",
                    identifier: "edgedeck.workbench.sidebar.reloadAll",
                    detail: "重新扫描并热重载全部已安装扩展，同时刷新扩展卡片。快捷键：⌘R。"
                ) {
                    manager.reload()
                    Task { await manager.refreshAllCards() }
                    selection.manualReloadNonce &+= 1
                }
                .keyboardShortcut("r", modifiers: .command)

                sidebarActionButton(
                    title: "新建示例",
                    accessibilityLabel: "新建示例扩展",
                    symbol: "plus.square.on.square",
                    identifier: "edgedeck.workbench.sidebar.createExample",
                    detail: "在扩展目录中创建示例扩展，并自动选中该扩展。"
                ) {
                    if let dir = try? manager.scaffoldStarterExtension(openFinder: false) {
                        selection.selectedExtensionID = dir.lastPathComponent
                    }
                }

                sidebarActionButton(
                    title: "复制提示词",
                    accessibilityLabel: "复制 AI 生成提示词",
                    symbol: "sparkles",
                    identifier: "edgedeck.workbench.sidebar.copyPrompt",
                    detail: "把用于生成 EdgeDeck 扩展的 AI 提示词复制到剪贴板。"
                ) {
                    manager.copyAIExtensionPromptToPasteboard()
                }

                sidebarActionButton(
                    title: "扩展目录",
                    accessibilityLabel: "打开扩展目录",
                    symbol: "folder",
                    identifier: "edgedeck.workbench.sidebar.openFolder",
                    detail: "在 Finder 中打开 EdgeDeck 扩展目录。"
                ) {
                    manager.openExtensionsDirectory()
                }
            }
            .padding(10)
        }
        .frame(width: 232)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private func sidebarActionButton(
        title: String,
        accessibilityLabel: String,
        symbol: String,
        identifier: String,
        detail: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(EdgeChromePalette.accent(for: colorScheme))
                    .frame(width: 14)
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(detail)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityHint(detail)
        .accessibilityIdentifier(identifier)
    }

    private func sidebarRow(_ item: EdgeExtensionItem) -> some View {
        let isSelected = selectedItem?.id == item.id
        return Button {
            selection.selectedExtensionID = item.id
        } label: {
            HStack(spacing: 8) {
                EdgeExtensionLogoView(
                    extensionID: item.id,
                    rootURL: item.descriptor.rootURL,
                    logoFileName: item.descriptor.manifest.logo,
                    fallbackSymbol: item.descriptor.manifest.icon,
                    accentColor: isSelected ? Color.white : EdgeChromePalette.accent(for: colorScheme),
                    size: 18,
                    framed: false
                )
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.descriptor.manifest.name)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(isSelected ? Color.white : Color.primary)
                        .lineLimit(1)
                    if let subtitle = item.descriptor.manifest.subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 10.5))
                            .foregroundStyle(isSelected ? Color.white.opacity(0.84) : Color.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                Circle()
                    .fill(
                        item.trustStatus.isTrusted
                            ? Color.green
                            : (item.trustStatus == .untrusted ? Color.orange : Color.red)
                    )
                    .frame(width: 7, height: 7)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isSelected ? EdgeChromePalette.accent(for: colorScheme) : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.descriptor.manifest.name)
        .accessibilityIdentifier("edgedeck.workbench.ext.\(item.id)")
    }

    @ViewBuilder
    private var detailArea: some View {
        if let item = selectedItem {
            if !item.isTrusted {
                trustGateView(item)
            } else {
                EdgeWorkbenchWebView(
                    manager: manager,
                    descriptor: item.descriptor,
                    reloadToken: "\(item.id)#\(manager.revision)#\(selection.manualReloadNonce)",
                    onReloadRequested: {
                        manager.reload()
                        selection.manualReloadNonce &+= 1
                    }
                )
            }
        } else {
            emptyWorkbenchView
        }
    }

    private var emptyWorkbenchView: some View {
        VStack(spacing: 14) {
            Image(systemName: "puzzlepiece.extension")
                .font(.system(size: 36, weight: .light))
                .foregroundStyle(.secondary)
            Text("开始构建你的第一个免编译扩展")
                .font(.title3.weight(.semibold))
            Text("EdgeDeck 扩展仅由 manifest.json、可执行脚本与 HTML 面板组成，无需 Xcode 或重新编译。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)

            HStack(spacing: 12) {
                Button("新建示例扩展") {
                    if let dir = try? manager.scaffoldStarterExtension(openFinder: false) {
                        selection.selectedExtensionID = dir.lastPathComponent
                    }
                }
                .buttonStyle(.borderedProminent)

                Button("复制 AI 提示词") {
                    manager.copyAIExtensionPromptToPasteboard()
                }
                .buttonStyle(.plain)
                .foregroundStyle(EdgeChromePalette.accent(for: colorScheme))
            }
            .padding(.top, 4)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func trustGateView(_ item: EdgeExtensionItem) -> some View {
        let isPendingReTrust: Bool = {
            if case .pendingReTrust = item.trustStatus { return true }
            return false
        }()
        return VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: isPendingReTrust ? "exclamationmark.shield.fill" : "checkmark.shield")
                    .font(.system(size: 28))
                    .foregroundStyle(isPendingReTrust ? .red : .orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(isPendingReTrust ? "代码已变更 · 需要重新信任（PendingReTrust）" : "扩展需要信任确认")
                        .font(.title3.bold())
                    if case let .pendingReTrust(prev, curr) = item.trustStatus {
                        Text("「\(item.descriptor.manifest.name)」(\(item.id)) 目录内容发生变动，已自动熔断执行（\(prev.prefix(8)) → \(curr.prefix(8))）。")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("「\(item.descriptor.manifest.name)」(\(item.id)) 尚未加入信任列表，或脚本指纹已变更。")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Text("安全摘要")
                    .font(.subheadline.weight(.semibold))
                LabeledContent("扩展目录", value: item.descriptor.rootURL.path)
                LabeledContent("指纹摘要", value: item.fingerprintSummary)
                if !item.descriptor.manifest.actions.isEmpty {
                    Text("声明的动作脚本白名单")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.top, 4)
                    ForEach(item.descriptor.manifest.actions, id: \.id) { action in
                        HStack {
                            Text(action.id)
                                .font(.caption.monospaced())
                            Spacer()
                            Text(action.executablePath ?? "-")
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            Divider()

            HStack(spacing: 12) {
                Button("在 Finder 中查看") {
                    NSWorkspace.shared.open(item.descriptor.rootURL)
                }
                .buttonStyle(.plain)
                .foregroundStyle(EdgeChromePalette.accent(for: colorScheme))

                Spacer()

                Button("信任并启用此扩展") {
                    manager.trust(item.id)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("edgedeck.workbench.trust.\(item.id)")
            }
            Spacer()
        }
        .padding(28)
        .frame(maxWidth: 680, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct EdgeWorkbenchWebView: NSViewRepresentable {
    let manager: EdgeExtensionManager
    let descriptor: EdgeExtensionDescriptor
    let reloadToken: String
    let onReloadRequested: @MainActor () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(manager: manager, onReloadRequested: onReloadRequested)
    }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.addScriptMessageHandler(
            context.coordinator,
            contentWorld: .page,
            name: EdgeWorkbenchBridgeScript.messageHandlerName
        )

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        context.coordinator.webView = webView
        EdgeMemoryRegistry.shared.registerWebView(webView)
        loadIfNeeded(webView: webView, coordinator: context.coordinator)
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.manager = manager
        context.coordinator.onReloadRequested = onReloadRequested
        loadIfNeeded(webView: webView, coordinator: context.coordinator)
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeScriptMessageHandler(
            forName: EdgeWorkbenchBridgeScript.messageHandlerName,
            contentWorld: .page
        )
        webView.navigationDelegate = nil
        webView.stopLoading()
        webView.loadHTMLString("", baseURL: nil)
        EdgeMemoryRegistry.shared.unregisterWebView(webView)
    }

    private func loadIfNeeded(webView: WKWebView, coordinator: Coordinator) {
        guard coordinator.lastReloadToken != reloadToken else { return }
        coordinator.lastReloadToken = reloadToken
        coordinator.descriptor = descriptor

        let controller = webView.configuration.userContentController
        controller.removeAllUserScripts()

        let configJSON = (try? manager.configStore.runtimeInjection(for: descriptor).jsonString) ?? "{}"
        let scriptSource = EdgeWorkbenchBridgeScript.makeUserScriptSource(
            for: descriptor,
            configJSON: configJSON
        )
        controller.addUserScript(
            WKUserScript(
                source: scriptSource,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true,
                in: .page
            )
        )

        let entryURL = (try? EdgeExtensionPathPolicy.resolve(
            relativePath: descriptor.manifest.entry,
            inside: descriptor.rootURL
        )) ?? descriptor.entryURL
        let readAccessURL = descriptor.rootURL.standardizedFileURL.resolvingSymlinksInPath()
        coordinator.allowedRootURL = readAccessURL
        webView.loadFileURL(entryURL, allowingReadAccessTo: readAccessURL)
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandlerWithReply {
        weak var webView: WKWebView?
        var manager: EdgeExtensionManager
        var descriptor: EdgeExtensionDescriptor?
        var allowedRootURL: URL?
        var lastReloadToken: String?
        var onReloadRequested: @MainActor () -> Void

        init(
            manager: EdgeExtensionManager,
            onReloadRequested: @escaping @MainActor () -> Void
        ) {
            self.manager = manager
            self.onReloadRequested = onReloadRequested
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor action: WKNavigationAction
        ) async -> WKNavigationActionPolicy {
            guard action.targetFrame?.isMainFrame == true,
                  let targetURL = action.request.url?.standardizedFileURL.resolvingSymlinksInPath(),
                  targetURL.isFileURL,
                  let allowedRootURL else {
                return .cancel
            }
            let rootPath = allowedRootURL.path
            if targetURL.path == rootPath || targetURL.path.hasPrefix(rootPath + "/") {
                return .allow
            }
            return .cancel
        }

        func userContentController(
            _ controller: WKUserContentController,
            didReceive message: WKScriptMessage
        ) async -> (Any?, String?) {
            guard message.name == EdgeWorkbenchBridgeScript.messageHandlerName,
                  let currentWebView = webView,
                  message.webView === currentWebView,
                  message.frameInfo.isMainFrame,
                  let frameURL = message.frameInfo.request.url?.standardizedFileURL.resolvingSymlinksInPath(),
                  frameURL.isFileURL,
                  let allowedRootURL,
                  frameURL.path == allowedRootURL.path || frameURL.path.hasPrefix(allowedRootURL.path + "/"),
                  let descriptor else {
                return (nil, "页面来源未授权。")
            }

            guard let payload = message.body as? [String: Any] else {
                return (nil, "扩展调用参数必须是对象。")
            }
            if let control = payload["__control"] as? String {
                if control == "reload" {
                    onReloadRequested()
                    return (["ok": true], nil)
                }
                if control == "getConfig" {
                    if let injection = try? manager.configStore.runtimeInjection(for: descriptor),
                       let raw = injection.jsonString,
                       let data = raw.data(using: .utf8),
                       let obj = try? JSONSerialization.jsonObject(with: data, options: []) {
                        return (obj, nil)
                    }
                    return ([:], nil)
                }
            }
            guard let action = payload["action"] as? String, !action.isEmpty else {
                return (nil, "缺少 action 名称。")
            }
            let params = payload["params"] as? [String: Any] ?? [:]

            do {
                let result = try await manager.invoke(
                    extensionID: descriptor.id,
                    actionID: action,
                    params: params
                )
                return (result, nil)
            } catch {
                return (nil, error.localizedDescription)
            }
        }
    }
}
