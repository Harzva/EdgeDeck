import AppKit
import EdgeDeckCore
import SwiftUI
import UniformTypeIdentifiers

struct EdgeAdaptivePairLayout<Content: View>: View {
    private let alignment: VerticalAlignment
    private let spacing: CGFloat
    private let content: Content

    init(
        alignment: VerticalAlignment = .center,
        spacing: CGFloat = 12,
        @ViewBuilder content: () -> Content
    ) {
        self.alignment = alignment
        self.spacing = spacing
        self.content = content()
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: alignment, spacing: spacing) {
                content
            }
            VStack(alignment: .leading, spacing: spacing) {
                content
            }
        }
    }
}

public struct EdgeDrawerDragCallbacks {
    public let onDragBegan: @MainActor () -> Void
    public let onDragChanged: @MainActor (_ pointerScreenLocation: CGPoint, _ velocity: CGVector, _ translation: CGSize) -> Void
    public let onDragEnded: @MainActor (_ pointerScreenLocation: CGPoint, _ velocity: CGVector) -> Void
    public let onDragCancelled: @MainActor () -> Void

    public init(
        onDragBegan: @escaping @MainActor () -> Void = {},
        onDragChanged: @escaping @MainActor (_ pointerScreenLocation: CGPoint, _ velocity: CGVector, _ translation: CGSize) -> Void = { _, _, _ in },
        onDragEnded: @escaping @MainActor (_ pointerScreenLocation: CGPoint, _ velocity: CGVector) -> Void = { _, _ in },
        onDragCancelled: @escaping @MainActor () -> Void = {}
    ) {
        self.onDragBegan = onDragBegan
        self.onDragChanged = onDragChanged
        self.onDragEnded = onDragEnded
        self.onDragCancelled = onDragCancelled
    }
}

public struct EdgeDrawerView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin
    @Environment(\.edgeSurfaceStyle) private var surfaceStyle
    @ObservedObject public var preferences: EdgeDeckPreferences
    @ObservedObject public var extensionManager: EdgeExtensionManager
    @ObservedObject public var systemPulseModel: SystemPulseModel
    @ObservedObject public var quickCaptureStore: QuickCaptureStore
    @ObservedObject public var skinStore: EdgeSkinStore
    @ObservedObject public var focusCoordinator: EdgeWidgetFocusCoordinator
    @ObservedObject private var appUpdater = EdgeAppUpdateManager.shared
    @ObservedObject private var marketplaceUpdates = EdgeMarketplaceUpdateCoordinator.shared

    public let onOpenSearch: @MainActor () -> Void
    public let onOpenWorkbench: @MainActor (String?) -> Void
    public let onOpenHub: (@MainActor (EdgeHubSection) -> Void)?
    public let onSnapToSide: @MainActor (EdgeDockSide) -> Void
    public let onClose: @MainActor () -> Void
    public let dragCallbacks: EdgeDrawerDragCallbacks
    public let showsShellShadow: Bool
    public let side: EdgeDockSide?
    public let forcedLayoutMode: EdgeWidgetLayoutMode?
    public let forcedDeckTab: EdgeWidgetDeckTab?

    @State private var isDraggingGrip = false
    @State private var selectedTab: EdgeWidgetDeckTab
    @State private var assistantNameDraft = ""
    @State private var userNicknameDraft = ""
    @State private var draggingWidgetID: String?
    @State private var dropTargetWidgetID: String?
    @State private var isDropTargetedTail = false
    @State private var isSelectingTrustItems = false
    @State private var selectedTrustIDs: Set<String> = []

    public init(
        preferences: EdgeDeckPreferences,
        extensionManager: EdgeExtensionManager,
        systemPulseModel: SystemPulseModel,
        quickCaptureStore: QuickCaptureStore,
        skinStore: EdgeSkinStore = .shared,
        focusCoordinator: EdgeWidgetFocusCoordinator = EdgeWidgetFocusCoordinator(),
        onOpenSearch: @escaping @MainActor () -> Void,
        onOpenWorkbench: @escaping @MainActor (String?) -> Void,
        onOpenHub: (@MainActor (EdgeHubSection) -> Void)? = nil,
        onSnapToSide: @escaping @MainActor (EdgeDockSide) -> Void,
        onClose: @escaping @MainActor () -> Void,
        dragCallbacks: EdgeDrawerDragCallbacks = EdgeDrawerDragCallbacks(),
        showsShellShadow: Bool = false,
        side: EdgeDockSide? = nil,
        forcedLayoutMode: EdgeWidgetLayoutMode? = nil,
        forcedDeckTab: EdgeWidgetDeckTab? = nil
    ) {
        self.preferences = preferences
        self.extensionManager = extensionManager
        self.systemPulseModel = systemPulseModel
        self.quickCaptureStore = quickCaptureStore
        self.skinStore = skinStore
        self.focusCoordinator = focusCoordinator
        self.onOpenSearch = onOpenSearch
        self.onOpenWorkbench = onOpenWorkbench
        self.onOpenHub = onOpenHub
        self.onSnapToSide = onSnapToSide
        self.onClose = onClose
        self.dragCallbacks = dragCallbacks
        self.showsShellShadow = showsShellShadow
        self.side = side
        self.forcedLayoutMode = forcedLayoutMode
        self.forcedDeckTab = forcedDeckTab
        let initialTab = forcedDeckTab ?? EdgeWidgetDeckTab.normalize(preferences.lastSelectedWidgetTabRaw)
        self._selectedTab = State(initialValue: initialTab)
    }

    private var tokens: EdgeSkinTokens {
        EdgeChromePalette.tokens(for: appearanceMode, activeSkin: activeSkin, colorScheme: colorScheme)
    }

    private var effectiveSide: EdgeDockSide {
        side ?? preferences.dockSide
    }

    private var effectivePinned: Bool {
        if let side {
            return preferences.config(for: side).pinned
        }
        return preferences.pinned
    }

    private func toggleEffectivePin() {
        if let side {
            preferences.setSidePinned(side, pinned: !preferences.config(for: side).pinned)
        } else {
            preferences.pinned.toggle()
        }
    }

    private var isCustomizing: Bool {
        focusCoordinator.isCustomizing
    }

    private var effectiveLayoutMode: EdgeWidgetLayoutMode {
        if let forcedLayoutMode {
            return forcedLayoutMode
        }
        // Backward compatibility: --focus-hover-id visual QA snapshots render legacy list rows cleanly.
        if focusCoordinator.forcedHoverID != nil {
            return .list
        }
        return preferences.widgetLayoutMode
    }

    private var effectiveSelectedTab: EdgeWidgetDeckTab {
        if let forcedDeckTab {
            return forcedDeckTab
        }
        if focusCoordinator.forcedHoverID != nil && forcedLayoutMode == nil {
            return .all
        }
        return selectedTab
    }

    private var isSearching: Bool {
        !focusCoordinator.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var body: some View {
        let activeSide = effectiveSide
        let orientation = EdgeGlassOrientation(dockSide: activeSide)
        let isTopShelf = activeSide.isHorizontal
        let flareHeight = EdgeArchitecturalMetrics.flareHeight
        let flareReach = EdgeArchitecturalMetrics.flareReach
        let allEntries = focusRailEntries
        let nonGuideCount = allEntries.filter {
            if case .builtIn(.starterGuide) = $0 { return false }
            return true
        }.count

        EdgeGlassShell(
            orientation: orientation,
            cornerRadius: EdgeArchitecturalMetrics.outerCornerRadius,
            flareHeight: flareHeight,
            flareReach: flareReach,
            showsShadow: showsShellShadow
        ) {
            VStack(spacing: 0) {
                if isTopShelf {
                    EdgeDragGrip(
                        isDragging: $isDraggingGrip,
                        callbacks: dragCallbacks
                    )

                    headerBar(isTopShelf: true, activeSide: activeSide)

                    EdgeDeckHairline(horizontalInset: 12)

                    if isCustomizing {
                        customizeBody(isTopShelf: true)
                    } else {
                        topShelfBody
                    }
                } else {
                    EdgeDrawerHeaderBar(
                        preferences: preferences,
                        appUpdater: appUpdater,
                        marketplaceUpdates: marketplaceUpdates,
                        side: activeSide,
                        itemCount: nonGuideCount,
                        isCustomizing: isCustomizing,
                        isDetailFocused: focusCoordinator.focusedDetailWidgetID != nil,
                        isPinned: effectivePinned,
                        onExitSubMode: {
                            let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                            withAnimation(reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.28, dampingFraction: 1.0)) {
                                if focusCoordinator.isCustomizing {
                                    focusCoordinator.isCustomizing = false
                                } else {
                                    focusCoordinator.exitDetailFocus()
                                }
                            }
                        },
                        onOpenHub: onOpenHub,
                        onOpenWorkbench: onOpenWorkbench,
                        onTogglePin: { toggleEffectivePin() },
                        onClose: onClose
                    )

                    if isCustomizing {
                        EdgeDeckHairline(horizontalInset: 12)
                        customizeBody(isTopShelf: false)
                    } else if let focusedID = focusCoordinator.focusedDetailWidgetID,
                              let focusedEntry = allEntries.first(where: { $0.id == focusedID }),
                              !isUntrustedEntry(focusedEntry) {
                        if !extensionManager.pendingTrustItems.isEmpty {
                            pendingTrustBanner
                                .padding(.horizontal, surfaceStyle == .hairline ? 0 : 12)
                                .padding(.bottom, 6)
                        }
                        detailFocusStage(for: focusedEntry, allEntries: allEntries)
                    } else {
                        verticalDeckBody(allEntries: allEntries)
                    }

                    Divider()
                        .overlay(tokens.hairline)
                        .padding(.horizontal, 14)

                    sculpturalBottomDockBar
                }
            }
            // Reserve safe insets clear of both concave bezel flares so no content is clipped.
            .padding(.vertical, isTopShelf ? 0 : flareHeight)
            .padding(.horizontal, isTopShelf ? flareHeight : 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            syncPersonaDraftsFromPreferences()
            if forcedDeckTab == nil {
                selectedTab = EdgeWidgetDeckTab.normalize(preferences.lastSelectedWidgetTabRaw)
            }
        }
        .onChange(of: selectedTab) { nextTab in
            if forcedDeckTab == nil && preferences.lastSelectedWidgetTabRaw != nextTab.rawValue {
                preferences.lastSelectedWidgetTabRaw = nextTab.rawValue
            }
        }
        .onChange(of: preferences.lastSelectedWidgetTabRaw) { newRaw in
            guard forcedDeckTab == nil else { return }
            let normalized = EdgeWidgetDeckTab.normalize(newRaw)
            if selectedTab != normalized {
                selectedTab = normalized
            }
        }
        .onChange(of: preferences.assistantName) { newValue in
            if assistantNameDraft != newValue {
                assistantNameDraft = newValue
            }
        }
        .onChange(of: preferences.userNickname) { newValue in
            if userNicknameDraft != newValue {
                userNicknameDraft = newValue
            }
        }
        .onChange(of: extensionManager.revision) { _ in
            let currentPending = Set(extensionManager.pendingTrustItems.map(\.id))
            selectedTrustIDs.formIntersection(currentPending)
            if currentPending.isEmpty {
                isSelectingTrustItems = false
            }
        }
        .onDisappear {
            draggingWidgetID = nil
            dropTargetWidgetID = nil
            isDropTargetedTail = false
        }
    }

    private func syncPersonaDraftsFromPreferences() {
        assistantNameDraft = preferences.assistantName
        userNicknameDraft = preferences.userNickname
    }

    // MARK: - Header Bar

    private func headerBar(isTopShelf: Bool, activeSide: EdgeDockSide) -> some View {
        let tokens = self.tokens
        let accent = tokens.accent
        let isDark = tokens.isDark
        let greeting = preferences.greetingText()
        let pinnedState = effectivePinned

        return HStack(spacing: 8) {
            // Sculpted geometric emblem tinted to the active architectural skin
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                accent.opacity(isDark ? 0.28 : 0.16),
                                tokens.accentSecondary.opacity(isDark ? 0.18 : 0.11),
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                Text(Image(systemName: activeSide.symbolName))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(accent)
            }
            .frame(width: 24, height: 24)

            if !isTopShelf, let greeting {
                VStack(alignment: .leading, spacing: 1.5) {
                    HStack(spacing: 6) {
                        Text(preferences.assistantName)
                            .font(.system(size: 14, weight: .semibold))
                            .tracking(-0.3)
                            .foregroundStyle(tokens.primaryText)
                            .lineLimit(1)
                            .truncationMode(.tail)

                        sidePillBadge(activeSide)
                    }

                    Text(greeting)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(tokens.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            } else {
                Text(preferences.assistantName)
                    .font(.system(size: 14, weight: .semibold))
                    .tracking(-0.3)
                    .foregroundStyle(tokens.primaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)

                sidePillBadge(activeSide)

                if isTopShelf, let greeting {
                    Text("· \(greeting)")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(tokens.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .padding(.leading, 2)
                } else if isTopShelf && !isCustomizing {
                    Text("拖动顶部横条可甩向左右边缘")
                        .font(.system(size: 10.5))
                        .foregroundStyle(tokens.tertiaryText)
                        .lineLimit(1)
                        .padding(.leading, 4)
                }
            }

            EdgeAppVersionCaption(color: tokens.tertiaryText)

            Spacer(minLength: 4)

            HStack(spacing: 3) {
                EdgeUpdateArrowButton(updateManager: appUpdater, size: 26)

                Button(action: onOpenSearch) {
                    Text(Image(systemName: "magnifyingglass"))
                }
                .buttonStyle(EdgeIconButtonStyle(size: 26))
                .help("全局快搜 (\(preferences.searchShortcut.keyComboBadge))")

                Button {
                    toggleEffectivePin()
                } label: {
                    Text(Image(systemName: pinnedState ? "pin.fill" : "pin"))
                }
                .buttonStyle(EdgeIconButtonStyle(isActive: pinnedState, size: 26))
                .help((pinnedState ? "取消固定抽屉" : "固定抽屉（鼠标移开不自动收起）") + "\n" + EdgePinBehaviorContextMenu.helpSuffix)
                .edgePinBehaviorContextMenu(preferences: preferences) {
                    if !effectivePinned {
                        toggleEffectivePin()
                    }
                }

                if isTopShelf {
                    Button {
                        toggleCustomizing()
                    } label: {
                        Text(Image(systemName: "gearshape"))
                    }
                    .buttonStyle(EdgeIconButtonStyle(isActive: isCustomizing, size: 26))
                    .help(isCustomizing ? "返回组件面板" : "自定义停靠与组件")

                    Button {
                        createStarterExtensionAndOpen()
                    } label: {
                        Text(Image(systemName: "plus"))
                    }
                    .buttonStyle(EdgeIconButtonStyle(size: 26))
                    .help("新建示例扩展")
                }

                Button(action: onClose) {
                    Text(Image(systemName: "xmark"))
                        .font(.system(size: 10.5, weight: .semibold))
                }
                .buttonStyle(EdgeIconButtonStyle(size: 26))
                .help("收起抽屉 (Esc)")
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 2)
        .padding(.bottom, isTopShelf ? 8 : 10)
    }

    private func sidePillBadge(_ activeSide: EdgeDockSide) -> some View {
        let tokens = self.tokens
        return Text(activeSide.displayName)
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(tokens.secondaryText)
            .padding(.horizontal, 7.5)
            .padding(.vertical, 2)
            .background(
                Capsule(style: .continuous)
                    .fill(tokens.subtleSurface)
            )
            .fixedSize()
    }

    // MARK: - Vertical Rail Body (Left / Right — Focus-Mode Deck + Dual Surface Style)

    private enum FocusRailEntry: Identifiable {
        case builtIn(EdgeStarterWidgetID)
        case extensionItem(EdgeExtensionItem)

        var id: String {
            switch self {
            case let .builtIn(widgetID):
                return widgetID.rawValue
            case let .extensionItem(item):
                return "ext:\(item.id)"
            }
        }
    }

    private var focusRailEntries: [FocusRailEntry] {
        var rawEntries: [FocusRailEntry] = []
        for widgetID in preferences.visibleWidgetOrder {
            if widgetID == .extensions && !extensionManager.items.isEmpty {
                for ext in extensionManager.items {
                    rawEntries.append(.extensionItem(ext))
                }
            } else {
                rawEntries.append(.builtIn(widgetID))
            }
        }
        let byID = Dictionary(uniqueKeysWithValues: rawEntries.map { ($0.id, $0) })
        let defaultIDs = rawEntries.map(\.id)
        let orderedIDs = preferences.orderedWidgetIDs(from: defaultIDs, defaultOrder: defaultIDs)
        return orderedIDs.compactMap { byID[$0] }
    }

    // MARK: - Vertical Deck Body (Swivora Mirrored Shell + Bento Grid / Single-Open List / Detail Focus)

    private static let bentoGridColumns: [GridItem] = [
        GridItem(.flexible(), spacing: 8),
        GridItem(.flexible(), spacing: 8),
    ]

    private func category(for entry: FocusRailEntry) -> EdgeWidgetCategory {
        switch entry {
        case let .builtIn(widgetID):
            return EdgeWidgetCategoryResolver.category(for: widgetID)
        case let .extensionItem(item):
            return EdgeWidgetCategoryResolver.category(for: item.descriptor.manifest)
        }
    }

    private func descriptor(for entry: FocusRailEntry) -> EdgeWidgetTileDescriptor {
        let meta = focusHeaderMetadata(for: entry)
        let pref = preferences.widgetFocusPreference(for: entry.id)
        let cat = category(for: entry)
        switch entry {
        case let .builtIn(widgetID):
            return EdgeWidgetTileDescriptor(
                id: entry.id,
                symbol: meta.symbol,
                logoImage: nil,
                title: meta.title,
                metricText: meta.metricText,
                metricTone: meta.metricTone,
                category: cat,
                preference: pref,
                isUntrusted: false,
                isPendingReTrust: false,
                hasWorkbench: false,
                extensionID: nil,
                isQuickCapture: widgetID == .quickCapture
            )
        case let .extensionItem(item):
            let logo = EdgeExtensionLogoCache.shared.image(
                extensionID: item.id,
                rootURL: item.descriptor.rootURL,
                logoFileName: item.descriptor.manifest.logo
            )
            let isPendingReTrust: Bool = {
                if case .pendingReTrust = item.trustStatus { return true }
                return false
            }()
            return EdgeWidgetTileDescriptor(
                id: entry.id,
                symbol: meta.symbol,
                logoImage: logo,
                title: meta.title,
                metricText: meta.metricText,
                metricTone: meta.metricTone,
                category: cat,
                preference: pref,
                isUntrusted: !item.isTrusted,
                isPendingReTrust: isPendingReTrust,
                hasWorkbench: item.descriptor.manifest.hasWorkbench,
                extensionID: item.id,
                isQuickCapture: false
            )
        }
    }

    private func filteredDeckEntries(from allEntries: [FocusRailEntry]) -> (items: [FocusRailEntry], starterGuideEntry: FocusRailEntry?) {
        let query = focusCoordinator.searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let activeTab = effectiveSelectedTab
        var starterGuideEntry: FocusRailEntry?
        var candidates: [FocusRailEntry] = []

        for entry in allEntries {
            if case .builtIn(.starterGuide) = entry {
                starterGuideEntry = entry
                if query.isEmpty {
                    // Demote starter guide out of primary Bento/Favorites/AI rows; shown as footer strip.
                    continue
                }
            }
            candidates.append(entry)
        }

        if !query.isEmpty {
            let matched = candidates.filter { entry in
                let meta = focusHeaderMetadata(for: entry)
                let cat = category(for: entry)
                if entry.id.lowercased().contains(query)
                    || meta.title.lowercased().contains(query)
                    || meta.metricText.lowercased().contains(query)
                    || cat.displayName.lowercased().contains(query)
                    || cat.shortLabel.lowercased().contains(query) {
                    return true
                }
                if case let .extensionItem(item) = entry {
                    return item.descriptor.manifest.id.lowercased().contains(query)
                        || (item.descriptor.manifest.subtitle?.lowercased().contains(query) ?? false)
                }
                return false
            }
            return (matched, nil)
        }

        let filtered: [FocusRailEntry] = {
            switch activeTab {
            case .all:
                return candidates
            case .favorites:
                let explicitlyPinned = candidates.filter { preferences.widgetFocusPreference(for: $0.id).isPinned }
                if !explicitlyPinned.isEmpty {
                    return explicitlyPinned
                }
                // Day-one non-empty guarantee: default Favorites shows SystemPulse + QuickCapture.
                return candidates.filter {
                    if case .builtIn(.systemPulse) = $0 { return true }
                    if case .builtIn(.quickCapture) = $0 { return true }
                    return false
                }
            case .system, .ai, .workspace, .connector:
                guard let targetCat = activeTab.correspondingCategory else { return candidates }
                return candidates.filter { category(for: $0) == targetCat }
            }
        }()

        let showGuideFooter = starterGuideEntry != nil && (activeTab == .all || activeTab == .workspace)
        return (filtered, showGuideFooter ? starterGuideEntry : nil)
    }

    private func verticalDeckBody(allEntries: [FocusRailEntry]) -> some View {
        let globalIDs = allEntries.map(\.id)
        let (visibleEntries, starterGuideEntry) = filteredDeckEntries(from: allEntries)
        let layoutMode = effectiveLayoutMode
        let hasExpandedCards: Bool = {
            if layoutMode == .grid {
                return visibleEntries.contains { entry in
                    let pref = preferences.widgetFocusPreference(for: entry.id)
                    return pref.isPinned && pref.expandPolicy == .pinnedOpen
                }
            }
            return visibleEntries.contains { entry in
                let pref = preferences.widgetFocusPreference(for: entry.id)
                return pref.expandPolicy == .pinnedOpen || focusCoordinator.forcedHoverID == entry.id
            }
        }()

        return VStack(spacing: 0) {
            EdgeWidgetFilterBar(
                searchText: $focusCoordinator.searchText,
                selectedTab: $selectedTab,
                preferences: preferences,
                layoutMode: layoutMode,
                hasExpandedCards: hasExpandedCards,
                isSearchingAcrossAll: isSearching,
                onTabSelected: { _ in
                    focusCoordinator.exitDetailFocus()
                },
                onCollapseAll: {
                    let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.20)) {
                        preferences.collapseAllWidgets(allIDs: globalIDs, keepPinnedOpen: false)
                        focusCoordinator.resetImmediately()
                    }
                },
                onRefreshAll: {
                    refreshAllVisibleWidgets()
                },
                onOpenGlobalSearch: onOpenSearch
            )

            if !extensionManager.pendingTrustItems.isEmpty {
                pendingTrustBanner
                    .padding(.horizontal, surfaceStyle == .hairline ? 0 : 12)
                    .padding(.bottom, 6)
            }

            if layoutMode == .grid {
                bentoGridScrollBody(
                    visibleEntries: visibleEntries,
                    allGlobalIDs: globalIDs,
                    starterGuideEntry: starterGuideEntry
                )
            } else {
                listModeScrollBody(
                    visibleEntries: visibleEntries,
                    allGlobalIDs: globalIDs,
                    starterGuideEntry: starterGuideEntry
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func bentoGridScrollBody(
        visibleEntries: [FocusRailEntry],
        allGlobalIDs: [String],
        starterGuideEntry: FocusRailEntry?
    ) -> some View {
        let isHairline = surfaceStyle == .hairline
        let activeTab = effectiveSelectedTab
        let showHeroes = !isSearching && (activeTab == .all || activeTab == .favorites || activeTab == .system)

        // Controlled Pinned Hero Slot: strictly orthogonal (`isPinned && expandPolicy == .pinnedOpen`), capped at 2.
        let heroCandidates: [FocusRailEntry] = showHeroes
            ? visibleEntries.filter { entry in
                let pref = preferences.widgetFocusPreference(for: entry.id)
                if case let .extensionItem(ext) = entry, !ext.isTrusted {
                    return false
                }
                return pref.isPinned && pref.expandPolicy == .pinnedOpen
            }
            : []
        let heroEntries = Array(heroCandidates.prefix(EdgeWidgetOrdering.maxPinnedHeroExpanded))
        let heroIDSet = Set(heroEntries.map(\.id))
        let tileEntries = visibleEntries.filter { !heroIDSet.contains($0.id) }
        let visibleSubsetIDs = visibleEntries.map(\.id)

        return ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 10) {
                if visibleEntries.isEmpty && starterGuideEntry == nil {
                    emptyFilteredNotice
                        .padding(.horizontal, isHairline ? 12 : 0)
                } else {
                    if !heroEntries.isEmpty {
                        VStack(spacing: isHairline ? 0 : 8) {
                            ForEach(heroEntries) { entry in
                                let desc = descriptor(for: entry)
                                EdgeWidgetBentoHeroCard(
                                    descriptor: desc,
                                    onOpenDetail: {
                                        openWidgetDetail(entry: entry)
                                    },
                                    onCollapseToTile: {
                                        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.20)) {
                                            preferences.setWidgetExpandPolicy(entry.id, policy: .hover)
                                        }
                                    },
                                    onTogglePin: {
                                        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.20)) {
                                            preferences.setWidgetPinned(entry.id, isPinned: false, allIDs: allGlobalIDs)
                                        }
                                    }
                                ) {
                                    focusExpandedBody(for: entry, isExpanded: true)
                                }
                            }
                        }
                    }

                    if !tileEntries.isEmpty {
                        if preferences.widgetGroupedView && activeTab == .all && !isSearching {
                            groupedBentoSections(
                                tileEntries: tileEntries,
                                visibleSubsetIDs: visibleSubsetIDs,
                                allGlobalIDs: allGlobalIDs
                            )
                        } else {
                            bentoTileGrid(
                                entries: tileEntries,
                                visibleSubsetIDs: visibleSubsetIDs,
                                allGlobalIDs: allGlobalIDs
                            )
                            .padding(.horizontal, isHairline ? 12 : 0)
                        }
                    }

                    if let guideEntry = starterGuideEntry {
                        EdgeStarterGuideFooterStrip(
                            onOpenGuide: {
                                openWidgetDetail(entry: guideEntry)
                            },
                            onDismiss: {
                                withAnimation(.easeOut(duration: 0.16)) {
                                    preferences.setWidgetVisible(.starterGuide, visible: false)
                                }
                            }
                        )
                        .padding(.horizontal, isHairline ? 12 : 0)
                        .padding(.top, 2)
                    }
                }
            }
            .padding(.horizontal, isHairline ? 0 : 12)
            .padding(.top, 4)
            .padding(.bottom, 22)
        }
        .scrollIndicators(.hidden)
        .edgeScrollBottomFade(height: 18)
    }

    @ViewBuilder
    private func groupedBentoSections(
        tileEntries: [FocusRailEntry],
        visibleSubsetIDs: [String],
        allGlobalIDs: [String]
    ) -> some View {
        let isHairline = surfaceStyle == .hairline
        let pinnedTiles = tileEntries.filter { preferences.widgetFocusPreference(for: $0.id).isPinned }
        let unpinnedTiles = tileEntries.filter { !preferences.widgetFocusPreference(for: $0.id).isPinned }

        VStack(alignment: .leading, spacing: 10) {
            if !pinnedTiles.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    EdgeWidgetSectionHeader(
                        title: "置顶常用",
                        symbol: "star.fill",
                        count: pinnedTiles.count,
                        highlighted: true
                    )
                    bentoTileGrid(
                        entries: pinnedTiles,
                        visibleSubsetIDs: visibleSubsetIDs,
                        allGlobalIDs: allGlobalIDs
                    )
                }
                .padding(.horizontal, isHairline ? 12 : 0)
            }

            ForEach(EdgeWidgetCategory.allCases) { cat in
                let bucket = unpinnedTiles.filter { category(for: $0) == cat }
                if !bucket.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        EdgeWidgetSectionHeader(
                            title: cat.displayName,
                            symbol: cat.symbolName,
                            count: bucket.count,
                            highlighted: cat == .ai
                        )
                        bentoTileGrid(
                            entries: bucket,
                            visibleSubsetIDs: visibleSubsetIDs,
                            allGlobalIDs: allGlobalIDs
                        )
                    }
                    .padding(.horizontal, isHairline ? 12 : 0)
                }
            }
        }
    }

    private func bentoTileGrid(
        entries: [FocusRailEntry],
        visibleSubsetIDs: [String],
        allGlobalIDs: [String]
    ) -> some View {
        LazyVGrid(columns: Self.bentoGridColumns, spacing: 8) {
            ForEach(entries) { entry in
                let desc = descriptor(for: entry)
                let canUp = canMoveWidgetInVisibleScope(
                    entryID: entry.id,
                    delta: -1,
                    visibleSubsetIDs: visibleSubsetIDs,
                    allGlobalIDs: allGlobalIDs
                )
                let canDown = canMoveWidgetInVisibleScope(
                    entryID: entry.id,
                    delta: 1,
                    visibleSubsetIDs: visibleSubsetIDs,
                    allGlobalIDs: allGlobalIDs
                )
                EdgeWidgetBentoTile(
                    descriptor: desc,
                    canMoveUp: canUp,
                    canMoveDown: canDown,
                    onTap: {
                        handleBentoTileTap(entry: entry, descriptor: desc)
                    },
                    onTogglePin: {
                        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.20)) {
                            preferences.setWidgetPinned(
                                entry.id,
                                isPinned: !desc.preference.isPinned,
                                allIDs: allGlobalIDs
                            )
                        }
                    },
                    onPromoteHero: {
                        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.20)) {
                            if !desc.preference.isPinned {
                                preferences.setWidgetPinned(entry.id, isPinned: true, allIDs: allGlobalIDs)
                            }
                            preferences.setWidgetExpandPolicy(
                                entry.id,
                                policy: .pinnedOpen,
                                allIDs: allGlobalIDs,
                                respectSingleExpand: false,
                                enforceHeroCap: true
                            )
                        }
                    },
                    onMoveUp: {
                        moveWidgetInVisibleScope(
                            entryID: entry.id,
                            delta: -1,
                            visibleSubsetIDs: visibleSubsetIDs,
                            allGlobalIDs: allGlobalIDs
                        )
                    },
                    onMoveDown: {
                        moveWidgetInVisibleScope(
                            entryID: entry.id,
                            delta: 1,
                            visibleSubsetIDs: visibleSubsetIDs,
                            allGlobalIDs: allGlobalIDs
                        )
                    },
                    onOpenWorkbench: desc.extensionID.map { extID in
                        { @MainActor in onOpenWorkbench(extID) }
                    },
                    onQuickCaptureDrop: desc.isQuickCapture
                        ? { @MainActor providers in quickCaptureStore.acceptDroppedProviders(providers) }
                        : nil
                )
            }
        }
    }

    private func isUntrustedEntry(_ entry: FocusRailEntry) -> Bool {
        if case let .extensionItem(ext) = entry {
            return !ext.isTrusted
        }
        return false
    }

    private func canMoveWidgetInVisibleScope(
        entryID: String,
        delta: Int,
        visibleSubsetIDs: [String],
        allGlobalIDs: [String]
    ) -> Bool {
        if visibleSubsetIDs.count < allGlobalIDs.count {
            let isPinned = preferences.widgetFocusPreference(for: entryID).isPinned
            let samePartitionVisible = visibleSubsetIDs.filter {
                preferences.widgetFocusPreference(for: $0).isPinned == isPinned
            }
            guard let idx = samePartitionVisible.firstIndex(of: entryID) else { return false }
            let target = idx + delta
            return target >= 0 && target < samePartitionVisible.count
        }
        return preferences.canMoveWidget(entryID, delta: delta, allIDs: allGlobalIDs)
    }

    private func moveWidgetInVisibleScope(
        entryID: String,
        delta: Int,
        visibleSubsetIDs: [String],
        allGlobalIDs: [String]
    ) {
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
            if visibleSubsetIDs.count < allGlobalIDs.count {
                let isPinned = preferences.widgetFocusPreference(for: entryID).isPinned
                let samePartitionVisible = visibleSubsetIDs.filter {
                    preferences.widgetFocusPreference(for: $0).isPinned == isPinned
                }
                guard let idx = samePartitionVisible.firstIndex(of: entryID) else { return }
                let targetIdx = idx + delta
                guard targetIdx >= 0 && targetIdx < samePartitionVisible.count else { return }
                let beforeTarget: String? = delta < 0
                    ? samePartitionVisible[targetIdx]
                    : (targetIdx + 1 < samePartitionVisible.count ? samePartitionVisible[targetIdx + 1] : nil)
                preferences.spliceReorderWidget(
                    draggedID: entryID,
                    beforeTargetID: beforeTarget,
                    visibleSubsetIDs: samePartitionVisible,
                    allGlobalIDs: allGlobalIDs
                )
            } else {
                preferences.moveWidget(entryID, delta: delta, allIDs: allGlobalIDs)
            }
        }
    }

    private func handleBentoTileTap(entry: FocusRailEntry, descriptor: EdgeWidgetTileDescriptor) {
        openWidgetDetail(entry: entry)
    }

    private func openWidgetDetail(entry: FocusRailEntry) {
        if case let .extensionItem(ext) = entry, !ext.isTrusted {
            // Security invariant: never instantiate untrusted extension body; reveal trust selector instead.
            let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                selectedTrustIDs.insert(ext.id)
                isSelectingTrustItems = true
            }
            return
        }
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
            focusCoordinator.openDetailFocus(id: entry.id)
        }
    }

    private func detailFocusStage(
        for entry: FocusRailEntry,
        allEntries: [FocusRailEntry]
    ) -> some View {
        let allGlobalIDs = allEntries.map(\.id)
        let desc = descriptor(for: entry)
        let isHeroExpanded = desc.preference.isPinned && desc.preference.expandPolicy == .pinnedOpen

        return EdgeWidgetDetailFocusView(
            descriptor: desc,
            isHeroExpanded: isHeroExpanded,
            onBack: {
                let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                    focusCoordinator.exitDetailFocus()
                }
            },
            onTogglePin: {
                let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                    preferences.setWidgetPinned(
                        entry.id,
                        isPinned: !desc.preference.isPinned,
                        allIDs: allGlobalIDs
                    )
                }
            },
            onToggleHeroExpanded: {
                let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                    if isHeroExpanded {
                        preferences.setWidgetExpandPolicy(entry.id, policy: .hover)
                    } else {
                        if !desc.preference.isPinned {
                            preferences.setWidgetPinned(entry.id, isPinned: true, allIDs: allGlobalIDs)
                        }
                        preferences.setWidgetExpandPolicy(
                            entry.id,
                            policy: .pinnedOpen,
                            allIDs: allGlobalIDs,
                            respectSingleExpand: false,
                            enforceHeroCap: true
                        )
                    }
                }
            },
            onRefresh: {
                refreshSingleWidget(entry: entry)
            },
            onOpenWorkbench: desc.extensionID.map { extID in
                { @MainActor in onOpenWorkbench(extID) }
            }
        ) {
            focusExpandedBody(for: entry, isExpanded: true)
        }
    }

    private func listModeScrollBody(
        visibleEntries: [FocusRailEntry],
        allGlobalIDs: [String],
        starterGuideEntry: FocusRailEntry?
    ) -> some View {
        let visibleIDs = visibleEntries.map(\.id)
        let isHairline = surfaceStyle == .hairline
        let activeTab = effectiveSelectedTab
        let showGrouped = preferences.widgetGroupedView && activeTab == .all && !isSearching && focusCoordinator.forcedHoverID == nil

        return ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: isHairline ? 0 : 8) {
                if visibleEntries.isEmpty && starterGuideEntry == nil {
                    emptyFilteredNotice
                        .padding(.horizontal, isHairline ? 12 : 0)
                } else if showGrouped {
                    groupedListSections(
                        entries: visibleEntries,
                        visibleSubsetIDs: visibleIDs,
                        allGlobalIDs: allGlobalIDs
                    )
                } else {
                    VStack(spacing: isHairline ? 0 : 8) {
                        ForEach(Array(visibleEntries.enumerated()), id: \.element.id) { index, entry in
                            focusWidgetRow(
                                entry: entry,
                                index: index,
                                totalCount: visibleEntries.count,
                                visibleSubsetIDs: visibleIDs,
                                allGlobalIDs: allGlobalIDs,
                                allowDrag: !isSearching
                            )
                        }

                        if draggingWidgetID != nil && !isSearching {
                            Color.clear
                                .frame(maxWidth: .infinity)
                                .frame(height: 16)
                                .overlay(alignment: .top) {
                                    if isDropTargetedTail {
                                        Capsule(style: .continuous)
                                            .fill(tokens.accent)
                                            .frame(height: 2)
                                            .padding(.horizontal, isHairline ? 12 : 4)
                                            .allowsHitTesting(false)
                                    }
                                }
                                .contentShape(Rectangle())
                                .onDrop(
                                    of: [.plainText],
                                    delegate: EdgeWidgetReorderDropDelegate(
                                        targetID: nil,
                                        visibleSubsetIDs: visibleIDs,
                                        allGlobalIDs: allGlobalIDs,
                                        preferences: preferences,
                                        draggingWidgetID: $draggingWidgetID,
                                        dropTargetWidgetID: $dropTargetWidgetID,
                                        isDropTargetedTail: $isDropTargetedTail
                                    )
                                )
                        }
                    }
                }

                if let guideEntry = starterGuideEntry {
                    EdgeStarterGuideFooterStrip(
                        onOpenGuide: {
                            openWidgetDetail(entry: guideEntry)
                        },
                        onDismiss: {
                            withAnimation(.easeOut(duration: 0.16)) {
                                preferences.setWidgetVisible(.starterGuide, visible: false)
                            }
                        }
                    )
                    .padding(.horizontal, isHairline ? 12 : 0)
                    .padding(.top, isHairline ? 8 : 2)
                }
            }
            .padding(.horizontal, isHairline ? 0 : 12)
            .padding(.top, 4)
            .padding(.bottom, 22)
        }
        .scrollIndicators(.hidden)
        .edgeScrollBottomFade(height: 18)
    }

    @ViewBuilder
    private func groupedListSections(
        entries: [FocusRailEntry],
        visibleSubsetIDs: [String],
        allGlobalIDs: [String]
    ) -> some View {
        let isHairline = surfaceStyle == .hairline
        let pinnedItems = entries.filter { preferences.widgetFocusPreference(for: $0.id).isPinned }
        let unpinnedItems = entries.filter { !preferences.widgetFocusPreference(for: $0.id).isPinned }

        VStack(alignment: .leading, spacing: isHairline ? 6 : 10) {
            if !pinnedItems.isEmpty {
                VStack(alignment: .leading, spacing: isHairline ? 0 : 6) {
                    EdgeWidgetSectionHeader(
                        title: "置顶常用",
                        symbol: "star.fill",
                        count: pinnedItems.count,
                        highlighted: true
                    )
                    .padding(.horizontal, isHairline ? 12 : 0)
                    ForEach(Array(pinnedItems.enumerated()), id: \.element.id) { idx, entry in
                        focusWidgetRow(
                            entry: entry,
                            index: idx,
                            totalCount: pinnedItems.count,
                            visibleSubsetIDs: visibleSubsetIDs,
                            allGlobalIDs: allGlobalIDs,
                            allowDrag: !isSearching
                        )
                    }
                }
            }

            ForEach(EdgeWidgetCategory.allCases) { cat in
                let bucket = unpinnedItems.filter { category(for: $0) == cat }
                if !bucket.isEmpty {
                    VStack(alignment: .leading, spacing: isHairline ? 0 : 6) {
                        EdgeWidgetSectionHeader(
                            title: cat.displayName,
                            symbol: cat.symbolName,
                            count: bucket.count,
                            highlighted: cat == .ai
                        )
                        .padding(.horizontal, isHairline ? 12 : 0)
                        ForEach(Array(bucket.enumerated()), id: \.element.id) { idx, entry in
                            focusWidgetRow(
                                entry: entry,
                                index: idx,
                                totalCount: bucket.count,
                                visibleSubsetIDs: visibleSubsetIDs,
                                allGlobalIDs: allGlobalIDs,
                                allowDrag: !isSearching
                            )
                        }
                    }
                }
            }
        }
    }

    private var emptyFilteredNotice: some View {
        EdgeGlassCard(cornerRadius: EdgeArchitecturalMetrics.defaultInnerCardRadius, padding: 14) {
            VStack(alignment: .leading, spacing: 8) {
                Text(isSearching ? "未找到匹配的组件" : "当前分类暂无组件")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(tokens.primaryText)
                Text(
                    isSearching
                        ? "试试换个关键词，或按 Esc 清空搜索回到全部视图。"
                        : "可以切换到「全部」查看所有组件，或打开插件市场安装更多扩展。"
                )
                .font(.system(size: 11))
                .foregroundStyle(tokens.secondaryText)

                HStack(spacing: 8) {
                    if isSearching {
                        Button("清空搜索") {
                            focusCoordinator.searchText = ""
                        }
                        .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                    } else if selectedTab != .all {
                        Button("查看全部") {
                            withAnimation(.easeOut(duration: 0.16)) {
                                selectedTab = .all
                            }
                        }
                        .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                    } else {
                        Button("恢复默认布局") {
                            preferences.resetWidgets()
                        }
                        .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                    }
                }
            }
        }
    }

    private func refreshSingleWidget(entry: FocusRailEntry) {
        switch entry {
        case .builtIn(.systemPulse):
            systemPulseModel.refresh()
        case let .extensionItem(item):
            guard item.isTrusted else { return }
            Task { @MainActor in
                await extensionManager.refreshCard(extensionID: item.id)
            }
        default:
            break
        }
    }

    private func refreshAllVisibleWidgets() {
        systemPulseModel.refresh()
        let trustedIDs = extensionManager.items.filter(\.isTrusted).map(\.id)
        Task { @MainActor in
            for extID in trustedIDs {
                await extensionManager.refreshCard(extensionID: extID)
            }
        }
    }

    private func focusWidgetRow(
        entry: FocusRailEntry,
        index: Int,
        totalCount: Int,
        visibleSubsetIDs: [String],
        allGlobalIDs: [String],
        allowDrag: Bool
    ) -> some View {
        let pref = preferences.widgetFocusPreference(for: entry.id)
        let expanded = pref.expandPolicy == .pinnedOpen || focusCoordinator.forcedHoverID == entry.id
        let headerMeta = focusHeaderMetadata(for: entry)
        let resolvedLogoImage: NSImage? = {
            if case let .extensionItem(item) = entry {
                return EdgeExtensionLogoCache.shared.image(
                    extensionID: item.id,
                    rootURL: item.descriptor.rootURL,
                    logoFileName: item.descriptor.manifest.logo
                )
            }
            return nil
        }()
        let canMoveUp = canMoveWidgetInVisibleScope(
            entryID: entry.id,
            delta: -1,
            visibleSubsetIDs: visibleSubsetIDs,
            allGlobalIDs: allGlobalIDs
        )
        let canMoveDown = canMoveWidgetInVisibleScope(
            entryID: entry.id,
            delta: 1,
            visibleSubsetIDs: visibleSubsetIDs,
            allGlobalIDs: allGlobalIDs
        )
        let isDropTarget = dropTargetWidgetID == entry.id && draggingWidgetID != entry.id
        let isDraggingRow = draggingWidgetID == entry.id
        let untrusted = isUntrustedEntry(entry)

        let row = EdgeFocusWidgetRow(
            widgetID: entry.id,
            symbol: headerMeta.symbol,
            logoImage: resolvedLogoImage,
            title: headerMeta.title,
            metricText: headerMeta.metricText,
            metricTone: headerMeta.metricTone,
            preference: pref,
            isExpanded: expanded,
            showTopDivider: index == 0,
            showBottomDivider: true,
            canMoveUp: canMoveUp,
            canMoveDown: canMoveDown,
            onClickHeader: {
                let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.20)) {
                    let nextPolicy: EdgeWidgetExpandPolicy = expanded ? .hover : .pinnedOpen
                    preferences.setWidgetExpandPolicy(
                        entry.id,
                        policy: nextPolicy,
                        allIDs: allGlobalIDs,
                        respectSingleExpand: preferences.widgetSingleExpand
                    )
                    focusCoordinator.resetImmediately()
                }
            },
            onTogglePin: {
                let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.20)) {
                    preferences.setWidgetPinned(entry.id, isPinned: !pref.isPinned, allIDs: allGlobalIDs)
                }
            },
            onMoveUp: {
                moveWidgetInVisibleScope(
                    entryID: entry.id,
                    delta: -1,
                    visibleSubsetIDs: visibleSubsetIDs,
                    allGlobalIDs: allGlobalIDs
                )
            },
            onMoveDown: {
                moveWidgetInVisibleScope(
                    entryID: entry.id,
                    delta: 1,
                    visibleSubsetIDs: visibleSubsetIDs,
                    allGlobalIDs: allGlobalIDs
                )
            },
            onCollapseAll: {
                let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.20)) {
                    preferences.collapseAllWidgets(allIDs: allGlobalIDs, keepPinnedOpen: false)
                    focusCoordinator.resetImmediately()
                }
            },
            onCollapseUnpinned: {
                let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.20)) {
                    preferences.collapseAllWidgets(allIDs: allGlobalIDs, keepPinnedOpen: true)
                    focusCoordinator.resetImmediately()
                }
            },
            onOpenDetailFocus: untrusted ? nil : { @MainActor in
                openWidgetDetail(entry: entry)
            }
        ) { isExpanded in
            focusExpandedBody(for: entry, isExpanded: isExpanded)
        }
        .overlay(alignment: .top) {
            if isDropTarget {
                Capsule(style: .continuous)
                    .fill(tokens.accent)
                    .frame(height: 2)
                    .padding(.horizontal, surfaceStyle == .hairline ? 12 : 4)
                    .allowsHitTesting(false)
            }
        }
        .opacity(isDraggingRow ? 0.55 : 1.0)

        if allowDrag {
            return AnyView(
                row
                    .onDrag {
                        draggingWidgetID = entry.id
                        return NSItemProvider(object: entry.id as NSString)
                    }
                    .onDrop(
                        of: [.plainText],
                        delegate: EdgeWidgetReorderDropDelegate(
                            targetID: entry.id,
                            visibleSubsetIDs: visibleSubsetIDs,
                            allGlobalIDs: allGlobalIDs,
                            preferences: preferences,
                            draggingWidgetID: $draggingWidgetID,
                            dropTargetWidgetID: $dropTargetWidgetID,
                            isDropTargetedTail: $isDropTargetedTail
                        )
                    )
            )
        }
        return AnyView(row)
    }

    private var pendingTrustBanner: some View {
        let tokens = self.tokens
        let pendingItems = extensionManager.pendingTrustItems
        let pendingIDs = pendingItems.map(\.id)
        let pendingSet = Set(pendingIDs)
        let validSelectedIDs = selectedTrustIDs.intersection(pendingSet)
        let allSelected = !pendingIDs.isEmpty && validSelectedIDs.count == pendingIDs.count
        let warnColor = EdgeChromePalette.toneColor("warn", for: tokens)
        let errorColor = EdgeChromePalette.toneColor("error", for: tokens)
        let isHairline = surfaceStyle == .hairline

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "shield.lefthalf.filled")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(warnColor)

                Text("有 \(pendingItems.count) 项扩展待确认信任")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(tokens.primaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.9)

                Spacer(minLength: 4)

                Button(isSelectingTrustItems ? "收起勾选" : "勾选信任") {
                    let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                        if !isSelectingTrustItems {
                            let existing = selectedTrustIDs.intersection(pendingSet)
                            selectedTrustIDs = existing.isEmpty ? pendingSet : existing
                        }
                        isSelectingTrustItems.toggle()
                    }
                }
                .buttonStyle(EdgeTextActionButtonStyle())
                .disabled(extensionManager.isBatchTrusting)
                .accessibilityIdentifier("edgedeck.drawer.pendingTrust.toggleSelect")

                Button("全部信任") {
                    _ = extensionManager.trustBatch(pendingIDs)
                    selectedTrustIDs.removeAll()
                    isSelectingTrustItems = false
                }
                .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                .disabled(extensionManager.isBatchTrusting)
                .accessibilityIdentifier("edgedeck.drawer.pendingTrust.trustAll")
            }

            if isSelectingTrustItems {
                Rectangle()
                    .fill(tokens.effectiveHairline)
                    .frame(height: 0.75)

                VStack(alignment: .leading, spacing: 4) {
                    ForEach(pendingItems) { item in
                        let isSelected = validSelectedIDs.contains(item.id)
                        let isCodeChanged: Bool = {
                            if case .pendingReTrust = item.trustStatus { return true }
                            return false
                        }()
                        let statusLabel = isCodeChanged ? "代码变更" : "首次信任"
                        let statusColor = isCodeChanged ? errorColor : warnColor
                        let fingerprintPrefix = pendingTrustFingerprintPrefix(for: item)

                        Button {
                            if selectedTrustIDs.contains(item.id) {
                                selectedTrustIDs.remove(item.id)
                            } else {
                                selectedTrustIDs.insert(item.id)
                            }
                        } label: {
                            HStack(spacing: 7) {
                                Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(isSelected ? tokens.accent : tokens.tertiaryText)

                                Text(item.descriptor.manifest.name)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(tokens.primaryText)
                                    .lineLimit(1)
                                    .truncationMode(.tail)

                                Text(statusLabel)
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(statusColor)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1.5)
                                    .background(
                                        Capsule(style: .continuous)
                                            .fill(statusColor.opacity(tokens.isDark ? 0.16 : 0.11))
                                    )
                                    .fixedSize()

                                Spacer(minLength: 4)

                                Text(fingerprintPrefix)
                                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                                    .foregroundStyle(tokens.tertiaryText)
                                    .lineLimit(1)
                            }
                            .padding(.vertical, 3.5)
                            .padding(.horizontal, 4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("edgedeck.drawer.pendingTrust.item.\(item.id)")
                    }
                }

                HStack(spacing: 8) {
                    Button(allSelected ? "全不选" : "全选") {
                        if allSelected {
                            selectedTrustIDs.removeAll()
                        } else {
                            selectedTrustIDs = pendingSet
                        }
                    }
                    .buttonStyle(EdgeTextActionButtonStyle())
                    .disabled(extensionManager.isBatchTrusting)
                    .accessibilityIdentifier("edgedeck.drawer.pendingTrust.selectAllToggle")

                    Spacer(minLength: 4)

                    Button("信任所选 (\(validSelectedIDs.count))") {
                        let orderedSelected = pendingIDs.filter { validSelectedIDs.contains($0) }
                        _ = extensionManager.trustBatch(orderedSelected)
                        selectedTrustIDs.subtract(orderedSelected)
                        if extensionManager.pendingTrustItems.isEmpty {
                            isSelectingTrustItems = false
                        }
                    }
                    .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                    .disabled(validSelectedIDs.isEmpty || extensionManager.isBatchTrusting)
                    .accessibilityIdentifier("edgedeck.drawer.pendingTrust.trustSelected")
                }
            }
        }
        .padding(.horizontal, isHairline ? 12 : 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if isHairline {
                warnColor.opacity(tokens.isDark ? 0.085 : 0.065)
            } else {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(warnColor.opacity(tokens.isDark ? 0.11 : 0.085))
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("edgedeck.drawer.pendingTrust.banner")
    }

    private func pendingTrustFingerprintPrefix(for item: EdgeExtensionItem) -> String {
        if case let .pendingReTrust(_, currentHash) = item.trustStatus, !currentHash.isEmpty {
            return String(currentHash.prefix(8))
        }
        let base = item.fingerprintSummary.split(separator: "·").first.map(String.init) ?? item.fingerprintSummary
        return String(base.prefix(8))
    }

    private func focusHeaderMetadata(for entry: FocusRailEntry) -> (symbol: String, title: String, metricText: String, metricTone: String?) {
        switch entry {
        case let .builtIn(widgetID):
            switch widgetID {
            case .systemPulse:
                let snap = systemPulseModel.snapshot
                let selfMB = Int(systemPulseModel.selfFootprint.footprintMB.rounded())
                return (
                    symbol: "gauge.with.dots.needle.67percent",
                    title: "系统状态",
                    metricText: "CPU \(snap.cpuPercentText) · \(selfMB) MB",
                    metricTone: nil
                )
            case .quickCapture:
                let count = quickCaptureStore.items.count
                return (
                    symbol: "tray.and.arrow.down",
                    title: "随手记与暂存",
                    metricText: count > 0 ? "\(count) 条" : "拖入/记录",
                    metricTone: nil
                )
            case .extensions:
                return (
                    symbol: "puzzlepiece.extension",
                    title: "扩展工作台",
                    metricText: "\(extensionManager.items.count) 个",
                    metricTone: nil
                )
            case .starterGuide:
                return (
                    symbol: "sparkles",
                    title: "30 秒打造小组件",
                    metricText: "指南",
                    metricTone: "info"
                )
            }

        case let .extensionItem(item):
            let manifest = item.descriptor.manifest
            if case .pendingReTrust = item.trustStatus {
                return (manifest.icon, manifest.name, "待重审", "error")
            }
            if !item.isTrusted {
                return (manifest.icon, manifest.name, "待信任", "warn")
            }
            if let badge = item.cardSnapshot?.badge, !badge.isEmpty {
                return (manifest.icon, manifest.name, badge, item.cardSnapshot?.tone)
            }
            if let firstMetric = item.cardSnapshot?.metrics?.first {
                return (manifest.icon, manifest.name, firstMetric.value, firstMetric.tone)
            }
            return (manifest.icon, manifest.name, "就绪", "ok")
        }
    }

    @ViewBuilder
    private func focusExpandedBody(for entry: FocusRailEntry, isExpanded: Bool) -> some View {
        switch entry {
        case let .builtIn(widgetID):
            switch widgetID {
            case .systemPulse:
                SystemPulseWidget(
                    model: systemPulseModel,
                    compact: false,
                    embeddedInFocusRow: true,
                    isExpanded: isExpanded
                )
            case .quickCapture:
                QuickCaptureWidget(
                    store: quickCaptureStore,
                    compact: false,
                    embeddedInFocusRow: true,
                    isExpanded: isExpanded
                )
            case .extensions:
                ExtensionDeckWidget(
                    extensionManager: extensionManager,
                    compact: false,
                    embeddedInFocusRow: true,
                    isExpanded: isExpanded,
                    onOpenWorkbench: onOpenWorkbench
                )
            case .starterGuide:
                StarterGuideWidget(
                    extensionManager: extensionManager,
                    compact: false,
                    embeddedInFocusRow: true,
                    isExpanded: isExpanded,
                    userNickname: preferences.userNickname,
                    assistantName: preferences.assistantName,
                    onOpenStarterBundle: {
                        EdgeDeckCoordinator.shared.openHub(
                            section: .marketplace,
                            marketplaceTab: .curated,
                            presentStarterSheet: true
                        )
                    },
                    onDismiss: {
                        withAnimation(.easeOut(duration: 0.16)) {
                            preferences.setWidgetVisible(.starterGuide, visible: false)
                        }
                    }
                )
            }

        case let .extensionItem(item):
            ExtensionCardItemView(
                item: item,
                compact: false,
                showHeader: false,
                onTrust: { extensionManager.trust(item.id) },
                onRefresh: {
                    Task { @MainActor in
                        await extensionManager.refreshCard(extensionID: item.id)
                    }
                },
                onInvoke: { actionID, params in
                    Task { @MainActor in
                        let payload: [String: Any] = params
                        _ = try? await extensionManager.invoke(
                            extensionID: item.id,
                            actionID: actionID,
                            params: payload
                        )
                    }
                },
                onOpenWorkbench: { onOpenWorkbench(item.id) }
            )
        }
    }

    private var studioQuickAccessStrip: some View {
        let entries: [(section: EdgeHubSection, label: String, symbol: String)] = [
            (.marketplace, "插件市场", "square.grid.2x2"),
            (.skins, "皮肤·图标", "paintpalette"),
            (.agentStudio, "Agent 创造", "sparkles"),
        ]
        let isHairline = surfaceStyle == .hairline
        return HStack(spacing: 6) {
            ForEach(entries, id: \.section.id) { entry in
                Button {
                    if let onOpenHub {
                        onOpenHub(entry.section)
                    } else {
                        onOpenWorkbench(nil)
                    }
                } label: {
                    HStack(spacing: 4.5) {
                        Image(systemName: entry.symbol)
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(tokens.accent)
                        Text(entry.label)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(tokens.primaryText)
                            .lineLimit(1)
                        if entry.section == .marketplace, marketplaceUpdates.updateCount > 0 {
                            Text("\(marketplaceUpdates.updateCount)")
                                .font(.system(size: 9, weight: .bold).monospacedDigit())
                                .foregroundStyle(tokens.activePillText)
                                .padding(.horizontal, 4.5)
                                .padding(.vertical, 1)
                                .background(Capsule(style: .continuous).fill(tokens.accent))
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .padding(.horizontal, 6)
                    .background {
                        if !isHairline {
                            Capsule(style: .continuous)
                                .fill(tokens.inactivePillFill)
                        }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("edgedeck.drawer.hub.\(entry.section.rawValue)")
            }
        }
    }

    /// Swivora-inspired calm 3-control bottom dock bar:
    /// `[⚙ Customize circle]` — `[ Center Pill: 工作台 ]` — `[+ 新建扩展 circle]`
    /// 34pt circles (r = 17pt) at 12pt edge inset align concentrically with the 28pt outer corners.
    private var sculpturalBottomDockBar: some View {
        let tokens = self.tokens
        let pillInk = tokens.primaryText.opacity(0.88)
        let circleInk = tokens.secondaryText
        let accent = tokens.accent

        return HStack(spacing: 10) {
            Button {
                toggleCustomizing()
            } label: {
                Text(Image(systemName: "gearshape"))
                    .foregroundStyle(isCustomizing ? accent : circleInk)
            }
            .buttonStyle(EdgeDockCircleButtonStyle(isActive: isCustomizing, size: 34))
            .help(isCustomizing ? "返回组件面板" : "自定义停靠与组件")

            Spacer(minLength: 4)

            Button {
                if isCustomizing {
                    toggleCustomizing()
                } else {
                    onOpenWorkbench(nil)
                }
            } label: {
                HStack(spacing: 6) {
                    Text(Image(systemName: isCustomizing ? "checkmark" : "square.grid.2x2"))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(pillInk)
                    Text(isCustomizing ? "完成" : "工作台")
                        .foregroundStyle(pillInk)
                }
            }
            .buttonStyle(EdgeDockPillButtonStyle())
            .help(isCustomizing ? "完成自定义" : "打开扩展工作台")

            Spacer(minLength: 4)

            Button {
                createStarterExtensionAndOpen()
            } label: {
                Text(Image(systemName: "plus"))
                    .foregroundStyle(circleInk)
            }
            .buttonStyle(EdgeDockCircleButtonStyle(size: 34))
            .help("新建示例扩展")
        }
        .padding(.horizontal, 12)
        .padding(.top, 9)
        .padding(.bottom, 12)
    }

    private func toggleCustomizing() {
        draggingWidgetID = nil
        dropTargetWidgetID = nil
        isDropTargetedTail = false
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.32, dampingFraction: 1.0)) {
            if !focusCoordinator.isCustomizing {
                focusCoordinator.exitDetailFocus()
            }
            focusCoordinator.isCustomizing.toggle()
        }
    }

    private func createStarterExtensionAndOpen() {
        if let dir = try? extensionManager.scaffoldStarterExtension(openFinder: false) {
            onOpenWorkbench(dir.lastPathComponent)
        } else {
            onOpenWorkbench(nil)
        }
    }

    // MARK: - Horizontal Top Shelf Body (Top, ~820x304)

    private var topShelfBody: some View {
        let columns = topShelfWidgets

        return Group {
            if columns.isEmpty {
                emptyWidgetsNotice
                    .padding(14)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(alignment: .top, spacing: 10) {
                    ForEach(columns) { widgetID in
                        widgetView(for: widgetID, compact: true)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .padding(.bottom, 12)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    /// Selects up to 3 balanced side-by-side cards for the compact 820x304 Top Shelf so
    /// rings, capture input, and extensions/onboarding sit spaciously without clipping.
    private var topShelfWidgets: [EdgeStarterWidgetID] {
        var ordered = preferences.visibleWidgetOrder
        if ordered.count > 3 {
            if extensionManager.items.isEmpty {
                // When no extensions exist yet, StarterGuide already provides create/open actions.
                ordered.removeAll { $0 == .extensions }
            } else {
                // Once extensions exist, prioritize live ExtensionDeck over onboarding card.
                ordered.removeAll { $0 == .starterGuide }
            }
        }
        return Array(ordered.prefix(3))
    }

    @ViewBuilder
    private func widgetView(for id: EdgeStarterWidgetID, compact: Bool) -> some View {
        switch id {
        case .systemPulse:
            SystemPulseWidget(model: systemPulseModel, compact: compact)
        case .quickCapture:
            QuickCaptureWidget(store: quickCaptureStore, compact: compact)
        case .extensions:
            ExtensionDeckWidget(
                extensionManager: extensionManager,
                compact: compact,
                onOpenWorkbench: onOpenWorkbench
            )
        case .starterGuide:
            StarterGuideWidget(
                extensionManager: extensionManager,
                compact: compact,
                userNickname: preferences.userNickname,
                assistantName: preferences.assistantName,
                onOpenStarterBundle: {
                    EdgeDeckCoordinator.shared.openHub(
                        section: .marketplace,
                        marketplaceTab: .curated,
                        presentStarterSheet: true
                    )
                },
                onDismiss: {
                    withAnimation(.easeOut(duration: 0.16)) {
                        preferences.setWidgetVisible(.starterGuide, visible: false)
                    }
                }
            )
        }
    }

    private var emptyWidgetsNotice: some View {
        EdgeGlassCard(cornerRadius: EdgeArchitecturalMetrics.defaultInnerCardRadius, padding: 14) {
            VStack(alignment: .leading, spacing: 8) {
                Text("当前所有组件均已隐藏")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(EdgeChromePalette.primaryText(for: colorScheme))
                Text("点击底部设置按钮重新启用组件，或一键恢复默认布局。")
                    .font(.system(size: 11))
                    .foregroundStyle(EdgeChromePalette.secondaryText(for: colorScheme))
                Button("恢复默认布局") {
                    preferences.resetWidgets()
                }
                .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
            }
        }
    }

    // MARK: - Customize Inline Mode (Clean Grouped Settings, Zero Accordions)

    private func customizeBody(isTopShelf: Bool) -> some View {
        ScrollView(.vertical, showsIndicators: false) {
            if isTopShelf {
                HStack(alignment: .top, spacing: 10) {
                    VStack(spacing: 10) {
                        personaNamingSettingsCard
                        appearanceModeSettingsCard
                        multiSideDecksSettingsCard
                        multiHomeDiscoverySettingsCard
                    }
                    .frame(maxWidth: .infinity)

                    VStack(spacing: 10) {
                        permissionsSettingsCard
                        EdgeMediaLocationSettingsCardView()
                        EdgeAppUpdateSettingsRow(
                            updateManager: appUpdater,
                            autoCheckEnabled: $preferences.autoCheckAppUpdates
                        )
                        dockAndTriggerSettingsCard
                        widgetOrderSettingsCard
                    }
                    .frame(maxWidth: .infinity)
                }
                .padding(.horizontal, 12)
                .padding(.top, 12)
                .padding(.bottom, 20)
            } else {
                VStack(spacing: 10) {
                    permissionsSettingsCard
                    EdgeMediaLocationSettingsCardView()
                    EdgeAppUpdateSettingsRow(
                        updateManager: appUpdater,
                        autoCheckEnabled: $preferences.autoCheckAppUpdates
                    )
                    multiHomeDiscoverySettingsCard
                    personaNamingSettingsCard
                    appearanceModeSettingsCard
                    multiSideDecksSettingsCard
                    dockAndTriggerSettingsCard
                    widgetOrderSettingsCard
                }
                .padding(.horizontal, 12)
                .padding(.top, 12)
                .padding(.bottom, 22)
            }
        }
        .scrollIndicators(.hidden)
        .edgeScrollBottomFade(height: 16)
    }

    private var permissionsSettingsCard: some View {
        EdgePermissionsSettingsCardView(
            preferences: preferences,
            skinStore: skinStore,
            onScreenshotFolderChanged: {
                EdgeDeckCoordinator.shared.syncFileWatchScreenshotDirectories()
            },
            onOpenOnboarding: {
                EdgePermissionOnboardingWindowController.shared.show(
                    preferences: preferences,
                    skinStore: skinStore,
                    onScreenshotFolderChanged: {
                        EdgeDeckCoordinator.shared.syncFileWatchScreenshotDirectories()
                    },
                    onComplete: {
                        preferences.hasCompletedPermissionOnboarding = true
                    }
                )
            }
        )
    }

    private var multiHomeDiscoverySettingsCard: some View {
        let tokens = EdgeChromePalette.tokens(for: appearanceMode, activeSkin: activeSkin, colorScheme: colorScheme)
        return EdgeGlassCard(cornerRadius: EdgeArchitecturalMetrics.innerCardCornerRadius, padding: 13) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "person.2.badge.gearshape")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(tokens.accent)
                    Text("智能体多开发现")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(tokens.primaryText)
                    Spacer()
                    Toggle("", isOn: $preferences.multiHomeAgentDiscoveryEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
                Text("在左侧栏「AI 智能体」分组中原地融合 Google、Codex、Claude、Kimi、OpenCode 隔离多账号目录。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(tokens.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var personaNamingSettingsCard: some View {
        EdgeGlassCard(cornerRadius: EdgeArchitecturalMetrics.innerCardCornerRadius, padding: 13) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("个性化称呼")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(EdgeChromePalette.primaryText(for: colorScheme))
                    Spacer()
                    Button("恢复默认") {
                        preferences.resetPersonaNames()
                        syncPersonaDraftsFromPreferences()
                    }
                    .buttonStyle(EdgeTextActionButtonStyle())
                }

                personaInputRow(
                    label: "我称它为",
                    placeholder: "例如 EdgeDeck 或自定义名称",
                    text: $assistantNameDraft,
                    onChange: { newValue in
                        let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty {
                            _ = preferences.setAssistantName(newValue)
                        }
                    },
                    onSubmit: {
                        if !preferences.setAssistantName(assistantNameDraft) {
                            assistantNameDraft = preferences.assistantName
                        } else {
                            assistantNameDraft = preferences.assistantName
                        }
                    }
                )

                personaInputRow(
                    label: "它称我为",
                    placeholder: "留空则不显示问候",
                    text: $userNicknameDraft,
                    onChange: { newValue in
                        _ = preferences.setUserNickname(newValue)
                    },
                    onSubmit: {
                        _ = preferences.setUserNickname(userNicknameDraft)
                        userNicknameDraft = preferences.userNickname
                    }
                )
            }
        }
    }

    private func personaInputRow(
        label: String,
        placeholder: String,
        text: Binding<String>,
        onChange: @escaping @MainActor (String) -> Void,
        onSubmit: @escaping @MainActor () -> Void
    ) -> some View {
        HStack(spacing: 10) {
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(EdgeChromePalette.secondaryText(for: colorScheme))
                .frame(width: 54, alignment: .leading)

            TextField(placeholder, text: text)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(EdgeChromePalette.primaryText(for: colorScheme))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(EdgeChromePalette.searchPillBackground(for: colorScheme))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(EdgeChromePalette.searchPillBorder(for: colorScheme), lineWidth: 0.8)
                        .allowsHitTesting(false)
                )
                .onChange(of: text.wrappedValue) { newValue in
                    onChange(newValue)
                }
                .onSubmit(onSubmit)
        }
    }

    private var appearanceModeSettingsCard: some View {
        let openStudioAction: (@MainActor () -> Void)? = onOpenHub.map { handler in
            { @MainActor in handler(.skins) }
        }
        return EdgeGlassCard(cornerRadius: EdgeArchitecturalMetrics.innerCardCornerRadius, padding: 13) {
            EdgeSkinCompactPickerSection(
                preferences: preferences,
                skinStore: skinStore,
                onOpenSkinStudio: openStudioAction
            )
        }
    }

    private var multiSideDecksSettingsCard: some View {
        let deckOrder: [EdgeDockSide] = [.left, .right, .top]

        return EdgeGlassCard(cornerRadius: EdgeArchitecturalMetrics.innerCardCornerRadius, padding: 13) {
            VStack(alignment: .leading, spacing: 9) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("双侧独立甲板")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(EdgeChromePalette.primaryText(for: colorScheme))
                    Text("左、右、顶三侧可同时独立启用、贴边呼出与固定")
                        .font(.system(size: 10.5))
                        .foregroundStyle(EdgeChromePalette.tertiaryText(for: colorScheme))
                }

                VStack(spacing: 0) {
                    ForEach(Array(deckOrder.enumerated()), id: \.element.id) { index, deckSide in
                        let config = preferences.config(for: deckSide)

                        if index > 0 {
                            Divider()
                                .overlay(EdgeChromePalette.hairline(for: colorScheme))
                                .padding(.vertical, 7)
                        }

                        VStack(alignment: .leading, spacing: 7) {
                            HStack(spacing: 8) {
                                Text(Image(systemName: deckSide.symbolName))
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(
                                        config.enabled
                                            ? EdgeChromePalette.accent(for: appearanceMode, colorScheme: colorScheme)
                                            : EdgeChromePalette.tertiaryText(for: appearanceMode, colorScheme: colorScheme)
                                    )
                                    .frame(width: 16)

                                VStack(alignment: .leading, spacing: 1) {
                                    Text(deckSide.displayName)
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(EdgeChromePalette.primaryText(for: colorScheme))
                                    Text(config.role.displayName)
                                        .font(.system(size: 10))
                                        .foregroundStyle(EdgeChromePalette.tertiaryText(for: colorScheme))
                                }

                                Spacer(minLength: 6)

                                Toggle(
                                    "",
                                    isOn: Binding(
                                        get: { preferences.config(for: deckSide).enabled },
                                        set: { preferences.setSideEnabled(deckSide, enabled: $0) }
                                    )
                                )
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .controlSize(.small)
                            }

                            if config.enabled {
                                HStack(spacing: 14) {
                                    HStack(spacing: 6) {
                                        Text("贴边呼出")
                                            .font(.system(size: 11))
                                            .foregroundStyle(EdgeChromePalette.secondaryText(for: colorScheme))
                                        Toggle(
                                            "",
                                            isOn: Binding(
                                                get: { preferences.config(for: deckSide).edgeTriggerEnabled },
                                                set: { preferences.setSideEdgeTriggerEnabled(deckSide, enabled: $0) }
                                            )
                                        )
                                        .labelsHidden()
                                        .toggleStyle(.switch)
                                        .controlSize(.mini)
                                    }

                                    Spacer(minLength: 4)

                                    HStack(spacing: 6) {
                                        Text("常驻固定")
                                            .font(.system(size: 11))
                                            .foregroundStyle(EdgeChromePalette.secondaryText(for: colorScheme))
                                        Toggle(
                                            "",
                                            isOn: Binding(
                                                get: { preferences.config(for: deckSide).pinned },
                                                set: { preferences.setSidePinned(deckSide, pinned: $0) }
                                            )
                                        )
                                        .labelsHidden()
                                        .toggleStyle(.switch)
                                        .controlSize(.mini)
                                    }
                                }
                                .padding(.leading, 24)
                            }
                        }
                    }
                }
            }
        }
    }

    private var dockAndTriggerSettingsCard: some View {
        let tokens = self.tokens
        let accent = tokens.accent
        let dockOrder: [EdgeDockSide] = [.left, .top, .right]

        return EdgeGlassCard(cornerRadius: EdgeArchitecturalMetrics.defaultInnerCardRadius, padding: 13) {
            VStack(alignment: .leading, spacing: 11) {
                Text("停靠边缘与触发")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(tokens.primaryText)

                // 3-way clean segmented pill picker
                HStack(spacing: 4) {
                    ForEach(dockOrder) { side in
                        let isSelected = preferences.dockSide == side
                        Button {
                            onSnapToSide(side)
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: side.symbolName)
                                    .font(.system(size: 11, weight: .medium))
                                Text(side.displayName)
                                    .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                            }
                            .foregroundStyle(isSelected ? accent : tokens.secondaryText)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(
                                        isSelected
                                            ? accent.opacity(tokens.isDark ? 0.22 : 0.14)
                                            : .clear
                                    )
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(3)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(tokens.subtleSurface)
                )

                if preferences.dockSide == .top && preferences.detectTendederoRunning() {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            Image(systemName: "info.circle.fill")
                                .font(.system(size: 11.5))
                                .foregroundStyle(EdgeChromePalette.toneColor("warn", for: colorScheme))
                            Text("检测到 Tendedero 正在使用顶部边缘")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(EdgeChromePalette.primaryText(for: colorScheme))
                        }
                        Text("顶部可与 Tendedero 共存；若希望完全错开贴边呼出区域，可一键切换至左右停靠。")
                            .font(.system(size: 10.5))
                            .foregroundStyle(EdgeChromePalette.secondaryText(for: colorScheme))
                            .fixedSize(horizontal: false, vertical: true)

                        HStack(spacing: 6) {
                            Button("改停靠右侧") { onSnapToSide(.right) }
                                .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                            Button("改停靠左侧") { onSnapToSide(.left) }
                                .buttonStyle(EdgeTextActionButtonStyle())
                        }
                    }
                    .padding(9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(EdgeChromePalette.toneColor("warn", for: colorScheme).opacity(0.09))
                    )
                }

                Divider()
                    .overlay(EdgeChromePalette.hairline(for: colorScheme))

                EdgeAdaptivePairLayout(spacing: 14) {
                    compactSettingsToggle(
                        "边缘贴边呼出",
                        isOn: $preferences.edgeTriggerEnabled,
                        identifier: "edgedeck.drawer.edgeTrigger"
                    )
                    compactSettingsToggle(
                        "边缘微光提示",
                        isOn: $preferences.ambientEdgeIndicator,
                        identifier: "edgedeck.drawer.ambientEdgeIndicator"
                    )
                }

                HStack {
                    Text("毒液边缘液态交互")
                        .font(.system(size: 12))
                        .foregroundStyle(tokens.primaryText)
                    Spacer()
                    Toggle("", isOn: $preferences.venomEdgeEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }

                Divider()
                    .overlay(EdgeChromePalette.hairline(for: colorScheme))

                EdgeAdaptivePairLayout(alignment: .top, spacing: 12) {
                    hotkeyMenuRow(
                        title: "抽屉快捷键",
                        selection: $preferences.drawerShortcut,
                        presets: EdgeHotkeyPreset.drawerPresets,
                        identifier: "edgedeck.drawer.shortcut.drawer"
                    )
                    hotkeyMenuRow(
                        title: "快搜快捷键",
                        selection: $preferences.searchShortcut,
                        presets: EdgeHotkeyPreset.searchPresets,
                        identifier: "edgedeck.drawer.shortcut.search"
                    )
                }
            }
        }
    }

    private func compactSettingsToggle(
        _ title: String,
        isOn: Binding<Bool>,
        identifier: String
    ) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(tokens.primaryText)
                .fixedSize(horizontal: true, vertical: false)
            Spacer(minLength: 4)
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .accessibilityLabel(title)
                .accessibilityIdentifier(identifier)
        }
    }

    private func hotkeyMenuRow(
        title: String,
        selection: Binding<EdgeHotkeyPreset>,
        presets: [EdgeHotkeyPreset],
        identifier: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(EdgeChromePalette.primaryText(for: colorScheme))
            Menu {
                ForEach(presets) { preset in
                    Button {
                        selection.wrappedValue = preset
                    } label: {
                        if selection.wrappedValue == preset {
                            Label(preset.displayName, systemImage: "checkmark")
                        } else {
                            Text(preset.displayName)
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(selection.wrappedValue.displayName)
                        .font(.system(size: 11.5, weight: .medium))
                        .monospacedDigit()
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                }
                .foregroundStyle(EdgeChromePalette.primaryText(for: colorScheme))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(EdgeChromePalette.subtleSurface(for: colorScheme))
                )
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("\(title)：\(selection.wrappedValue.displayName)")
            .accessibilityLabel(title)
            .accessibilityValue(selection.wrappedValue.displayName)
            .accessibilityHint("更改\(title)")
            .accessibilityIdentifier(identifier)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var widgetOrderSettingsCard: some View {
        EdgeGlassCard(cornerRadius: EdgeArchitecturalMetrics.defaultInnerCardRadius, padding: 13) {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Text("组件显示与顺序")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(EdgeChromePalette.primaryText(for: colorScheme))
                    Spacer()
                    Button("恢复默认") {
                        preferences.resetWidgets()
                    }
                    .buttonStyle(EdgeTextActionButtonStyle())
                }

                VStack(spacing: 0) {
                    ForEach(Array(preferences.widgetOrder.enumerated()), id: \.element.id) { index, widgetID in
                        if index > 0 {
                            Divider()
                                .overlay(EdgeChromePalette.hairline(for: colorScheme))
                                .padding(.vertical, 4)
                        }

                        HStack(spacing: 8) {
                            Image(systemName: widgetID.symbolName)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(EdgeChromePalette.accent(for: appearanceMode, colorScheme: colorScheme))
                                .frame(width: 16)

                            Text(widgetID.displayName)
                                .font(.system(size: 12))
                                .foregroundStyle(EdgeChromePalette.primaryText(for: colorScheme))

                            Spacer(minLength: 4)

                            Button {
                                preferences.moveWidget(widgetID, direction: -1)
                            } label: {
                                Image(systemName: "arrow.up")
                                    .font(.system(size: 10, weight: .semibold))
                            }
                            .buttonStyle(EdgeIconButtonStyle(size: 22))
                            .disabled(!preferences.canMoveWidget(widgetID, direction: -1))
                            .opacity(preferences.canMoveWidget(widgetID, direction: -1) ? 1 : 0.35)
                            .help("上移")

                            Button {
                                preferences.moveWidget(widgetID, direction: 1)
                            } label: {
                                Image(systemName: "arrow.down")
                                    .font(.system(size: 10, weight: .semibold))
                            }
                            .buttonStyle(EdgeIconButtonStyle(size: 22))
                            .disabled(!preferences.canMoveWidget(widgetID, direction: 1))
                            .opacity(preferences.canMoveWidget(widgetID, direction: 1) ? 1 : 0.35)
                            .help("下移")

                            Toggle(
                                "",
                                isOn: Binding(
                                    get: { preferences.isWidgetVisible(widgetID) },
                                    set: { preferences.setWidgetVisible(widgetID, visible: $0) }
                                )
                            )
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                        }
                        .padding(.vertical, 2)
                    }
                }

                HStack {
                    Spacer()
                    Button("完成") {
                        withAnimation(.easeOut(duration: 0.16)) {
                            focusCoordinator.isCustomizing = false
                        }
                    }
                    .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                }
                .padding(.top, 2)
            }
        }
    }
}

// MARK: - Native Vertical Widget Drag-and-Drop Reorder Delegate

@MainActor
private struct EdgeWidgetReorderDropDelegate: DropDelegate {
    let targetID: String?
    let visibleSubsetIDs: [String]
    let allGlobalIDs: [String]
    let preferences: EdgeDeckPreferences
    @Binding var draggingWidgetID: String?
    @Binding var dropTargetWidgetID: String?
    @Binding var isDropTargetedTail: Bool

    func validateDrop(info: DropInfo) -> Bool {
        guard let draggedID = draggingWidgetID else { return false }
        return allGlobalIDs.contains(draggedID)
    }

    func dropEntered(info: DropInfo) {
        guard let draggedID = draggingWidgetID else { return }
        if let targetID {
            isDropTargetedTail = false
            dropTargetWidgetID = (draggedID != targetID) ? targetID : nil
        } else {
            dropTargetWidgetID = nil
            isDropTargetedTail = true
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard draggingWidgetID != nil else { return DropProposal(operation: .forbidden) }
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        if let targetID {
            if dropTargetWidgetID == targetID {
                dropTargetWidgetID = nil
            }
        } else {
            isDropTargetedTail = false
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        defer {
            draggingWidgetID = nil
            dropTargetWidgetID = nil
            isDropTargetedTail = false
        }
        guard let draggedID = draggingWidgetID,
              allGlobalIDs.contains(draggedID) else {
            return false
        }
        if let targetID, draggedID == targetID {
            return false
        }
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
            if visibleSubsetIDs.count < allGlobalIDs.count {
                preferences.spliceReorderWidget(
                    draggedID: draggedID,
                    beforeTargetID: targetID,
                    visibleSubsetIDs: visibleSubsetIDs,
                    allGlobalIDs: allGlobalIDs
                )
            } else {
                preferences.reorderWidget(
                    draggedID: draggedID,
                    beforeTargetID: targetID,
                    allIDs: allGlobalIDs,
                    allowCrossPartition: true
                )
            }
        }
        return true
    }
}

// MARK: - Draggable Grip Pill (First-Click Non-Activating AppKit Screen Tracking)

public struct EdgeDragGrip: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin
    @Binding public var isDragging: Bool
    public let callbacks: EdgeDrawerDragCallbacks
    @State private var isHovered = false

    public init(
        isDragging: Binding<Bool>,
        callbacks: EdgeDrawerDragCallbacks
    ) {
        self._isDragging = isDragging
        self.callbacks = callbacks
    }

    public var body: some View {
        let tokens = EdgeChromePalette.tokens(for: appearanceMode, activeSkin: activeSkin, colorScheme: colorScheme)
        let accent = tokens.accent
        let pillWidth: CGFloat = isDragging ? 54 : (isHovered ? 46 : 38)
        let pillColor: Color = isDragging
            ? accent
            : (isHovered ? tokens.secondaryText : tokens.tertiaryText.opacity(0.85))

        ZStack {
            Capsule(style: .continuous)
                .fill(pillColor)
                .frame(width: pillWidth, height: 4)
                .animation(.spring(response: 0.28, dampingFraction: 1.0), value: isHovered)
                .animation(.spring(response: 0.24, dampingFraction: 1.0), value: isDragging)

            EdgeDragGripMouseOverlay(
                isDragging: $isDragging,
                isHovered: $isHovered,
                callbacks: callbacks
            )
        }
        .frame(maxWidth: .infinity)
        .frame(height: 15)
        .contentShape(Rectangle())
        .help("按住拖动或轻甩以切换停靠边缘（左 / 顶 / 右）")
    }
}

private struct EdgeDragGripMouseOverlay: NSViewRepresentable {
    @Binding var isDragging: Bool
    @Binding var isHovered: Bool
    let callbacks: EdgeDrawerDragCallbacks

    func makeNSView(context: Context) -> EdgeDragGripNSView {
        let view = EdgeDragGripNSView()
        updateHandlers(on: view)
        return view
    }

    func updateNSView(_ nsView: EdgeDragGripNSView, context: Context) {
        updateHandlers(on: nsView)
    }

    private func updateHandlers(on view: EdgeDragGripNSView) {
        view.onHoverChange = { hovered in
            if isHovered != hovered {
                isHovered = hovered
            }
        }
        view.onDragStateChange = { dragging in
            if isDragging != dragging {
                isDragging = dragging
            }
        }
        view.callbacks = callbacks
    }
}

private final class EdgeDragGripNSView: NSView {
    private struct PointerSample {
        let location: CGPoint
        let timestamp: TimeInterval
    }

    var callbacks = EdgeDrawerDragCallbacks()
    var onHoverChange: (@MainActor (Bool) -> Void)?
    var onDragStateChange: (@MainActor (Bool) -> Void)?

    private var trackingArea: NSTrackingArea?
    private var dragStartLocation: CGPoint?
    private var samples: [PointerSample] = []
    private var didBeginDrag = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: didBeginDrag ? .closedHand : .openHand)
    }

    override func mouseEntered(with event: NSEvent) {
        onHoverChange?(true)
        NSCursor.openHand.set()
    }

    override func mouseExited(with event: NSEvent) {
        if !didBeginDrag {
            onHoverChange?(false)
            NSCursor.arrow.set()
        }
    }

    override func mouseDown(with event: NSEvent) {
        let start = NSEvent.mouseLocation
        let now = ProcessInfo.processInfo.systemUptime
        dragStartLocation = start
        samples = [PointerSample(location: start, timestamp: now)]
        didBeginDrag = false
        NSCursor.closedHand.set()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStartLocation else { return }
        let current = NSEvent.mouseLocation
        let now = ProcessInfo.processInfo.systemUptime
        let dx = current.x - start.x
        let dy = current.y - start.y

        if !didBeginDrag {
            guard hypot(dx, dy) >= 4 else { return }
            didBeginDrag = true
            onDragStateChange?(true)
            callbacks.onDragBegan()
        }

        appendSample(location: current, timestamp: now)
        let velocity = computeVelocity()
        callbacks.onDragChanged(current, velocity, CGSize(width: dx, height: dy))
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            dragStartLocation = nil
            samples.removeAll()
            didBeginDrag = false
            onDragStateChange?(false)
            NSCursor.openHand.set()
        }
        guard didBeginDrag else { return }
        let current = NSEvent.mouseLocation
        let now = ProcessInfo.processInfo.systemUptime
        appendSample(location: current, timestamp: now)
        let velocity = computeVelocity()
        callbacks.onDragEnded(current, velocity)
    }

    private func appendSample(location: CGPoint, timestamp: TimeInterval) {
        samples.append(PointerSample(location: location, timestamp: timestamp))
        let cutoff = timestamp - 0.11
        while samples.count > 2, let first = samples.first, first.timestamp < cutoff {
            samples.removeFirst()
        }
    }

    private func computeVelocity() -> CGVector {
        guard let oldest = samples.first, let newest = samples.last else {
            return .zero
        }
        let dt = newest.timestamp - oldest.timestamp
        guard dt > 0.008 else { return .zero }
        return CGVector(
            dx: (newest.location.x - oldest.location.x) / dt,
            dy: (newest.location.y - oldest.location.y) / dt
        )
    }
}
