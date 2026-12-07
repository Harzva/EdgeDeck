import AppKit
import Combine
import EdgeDeckCore
import SwiftUI

@MainActor
public final class EdgeDrawerController: NSObject {
    public static let shared = EdgeDrawerController()
    public static let didRevealScreenshotsNotification = Notification.Name(
        "EdgeDrawerControllerDidRevealScreenshotsNotification"
    )
    public static let didRequestPasteClipboardNotification = Notification.Name(
        "EdgeDrawerControllerDidRequestPasteClipboardNotification"
    )

    public let fixedSide: EdgeDockSide?
    @Published public internal(set) var isVisible: Bool = false
    public internal(set) var currentDockSide: EdgeDockSide
    public internal(set) var currentBodyWidth: CGFloat
    public internal(set) var activeWorkbenchItemID: UUID?
    public private(set) var isDropTargeted: Bool = false
    public var onVisibilityChange: (@MainActor (Bool) -> Void)?

    public let systemPulseModel: SystemPulseModel
    public let quickCaptureStore: QuickCaptureStore
    public let focusCoordinator = EdgeWidgetFocusCoordinator()
    public internal(set) var pinnedStore: EdgePinnedDockStore
    public internal(set) var skinStore: EdgeSkinStore
    public internal(set) var screenshotStore: EdgeScreenshotShelfStore
    public let activeWebState = EdgePinnedWebWorkbenchState()
    public let appDropCoordinator = EdgeAppDropTargetCoordinator()
    public let perimeterVenomController: EdgePerimeterVenomController

    private let snapPreviewOverlay = EdgeSnapPreviewOverlay()
    var panel: EdgeDrawerPanel?
    var trackingContainer: EdgeDrawerTrackingContainerView?
    private var hostingView: EdgeDropForwardingHostingView<AnyView>?

    private var preferences: EdgeDeckPreferences?
    private var extensionManager: EdgeExtensionManager?
    private var onOpenSearch: (@MainActor () -> Void)?
    private var onOpenWorkbench: (@MainActor (String?) -> Void)?
    private var onOpenHub: (@MainActor (EdgeHubSection) -> Void)?
    private var onScreenshotFolderChanged: (@MainActor () -> Void)?
    private var dockSideCancellable: AnyCancellable?
    private var sideConfigsCancellable: AnyCancellable?
    private var appearanceCancellable: AnyCancellable?
    private var skinCancellable: AnyCancellable?
    private var customSkinsCancellable: AnyCancellable?
    private var surfaceStyleCancellable: AnyCancellable?
    private var venomPrefsCancellable: AnyCancellable?
    private var venomTuningCancellable: AnyCancellable?
    private var screenObserver: NSObjectProtocol?

    private var keyDownMonitor: Any?
    private var globalClickMonitor: Any?
    private var dragReleaseLocalMonitor: Any?
    private var dragReleaseGlobalMonitor: Any?
    private var hoverHideTask: Task<Void, Never>?
    var idleHibernationTask: Task<Void, Never>?
    private let reclaimHandlerID = UUID()
    public var idleHibernationDelay: Duration = .seconds(180)

    private var isMouseInside = false
    private var isDragging = false
    private var dragOriginFrame: CGRect?
    private var animationGeneration: Int = 0
    var isVisualCheckMode = false
    var visualCheckAppearance: NSAppearance?
    var visualCheckAppearanceMode: EdgeAppearanceMode?
    var visualCheckSkin: EdgeSkinDefinition?
    var visualCheckSurfaceStyleOverride: EdgeSurfaceStyle?
    var visualCheckForcedRole: EdgeSideRole?
    var visualCheckInitialRailMode: EdgeWorkspaceRailInitialMode = .list
    var visualCheckPublicAIOnly: Bool = false
    public private(set) var requestedInitialRailMode: EdgeWorkspaceRailInitialMode = .list
    public private(set) var railInstanceNonce: Int = 0
    var cachedWebViewSnapshots: [EdgeDrawerCachedWebViewSnapshot] = []
    private var lastDropNotice: String?
    private var dropNonce: Int = 0

    public init(
        side: EdgeDockSide? = nil,
        systemPulseModel: SystemPulseModel = SystemPulseModel(),
        quickCaptureStore: QuickCaptureStore = .shared,
        pinnedStore: EdgePinnedDockStore = .shared,
        skinStore: EdgeSkinStore = .shared,
        screenshotStore: EdgeScreenshotShelfStore = .shared
    ) {
        let initialSide = side ?? .right
        self.fixedSide = side
        self.currentDockSide = initialSide
        self.currentBodyWidth = EdgeSideConfig.defaultConfig(for: initialSide).railWidth
        self.systemPulseModel = systemPulseModel
        self.quickCaptureStore = quickCaptureStore
        self.pinnedStore = pinnedStore
        self.skinStore = skinStore
        self.screenshotStore = screenshotStore
        self.perimeterVenomController = EdgePerimeterVenomController(
            side: initialSide,
            skin: skinStore.activeSkin,
            isEnabled: true
        )
        super.init()
        EdgeMemoryRegistry.shared.registerReclaimHandler(id: reclaimHandlerID) { [weak self] in
            guard let self else { return }
            if !self.isVisible {
                if self.activeWorkbenchItemID != nil {
                    self.hibernateIdleWorkbench()
                }
                self.screenshotStore.purgeThumbnailCache()
                self.releaseHiddenHostingViewIfEligible()
            }
        }
    }

    public var effectiveSide: EdgeDockSide {
        fixedSide ?? preferences?.dockSide ?? currentDockSide
    }

    public func show(
        preferences: EdgeDeckPreferences,
        extensionManager: EdgeExtensionManager,
        pinnedStore: EdgePinnedDockStore? = nil,
        skinStore: EdgeSkinStore? = nil,
        screenshotStore: EdgeScreenshotShelfStore? = nil,
        initialRailMode: EdgeWorkspaceRailInitialMode? = nil,
        onOpenSearch: @escaping @MainActor () -> Void,
        onOpenWorkbench: @escaping @MainActor (String?) -> Void,
        onOpenHub: (@MainActor (EdgeHubSection) -> Void)? = nil,
        onScreenshotFolderChanged: (@MainActor () -> Void)? = nil
    ) {
        isVisualCheckMode = false
        visualCheckAppearance = nil
        visualCheckAppearanceMode = nil
        visualCheckSkin = nil
        visualCheckForcedRole = nil
        visualCheckInitialRailMode = .list
        cachedWebViewSnapshots.removeAll()
        idleHibernationTask?.cancel()
        idleHibernationTask = nil
        if let pinnedStore {
            self.pinnedStore = pinnedStore
        }
        if let skinStore {
            self.skinStore = skinStore
        }
        if let screenshotStore {
            self.screenshotStore = screenshotStore
        }
        if let initialRailMode {
            requestedInitialRailMode = initialRailMode
            railInstanceNonce &+= 1
            if (initialRailMode == .screenshots || initialRailMode == .aiCollector) && activeWorkbenchItemID != nil {
                activeWebState.teardownForHibernation()
                activeWorkbenchItemID = nil
            }
        }

        bindDependencies(
            preferences: preferences,
            extensionManager: extensionManager,
            onOpenSearch: onOpenSearch,
            onOpenWorkbench: onOpenWorkbench,
            onOpenHub: onOpenHub,
            onScreenshotFolderChanged: onScreenshotFolderChanged
        )

        let side = effectiveSide
        currentDockSide = side
        let role = resolvedRole(for: side)
        if role == .widgetDeck {
            systemPulseModel.refresh()
        } else if role == .workspaceDock {
            self.screenshotStore.cancelScheduledPurge()
        }

        let targetWidth = desiredBodyWidth(for: side, role: role)
        currentBodyWidth = targetWidth
        let visibleFrame = activeVisibleFrame()
        let openFrame = computeOpenFrame(for: side, role: role, bodyWidth: targetWidth, visibleFrame: visibleFrame)
        let panel = ensurePanel(initialFrame: openFrame)
        let targetAppearance = resolvedAppearance()
        panel.appearance = targetAppearance
        trackingContainer?.appearance = targetAppearance
        updateRootView(forcedColorScheme: Self.colorScheme(for: targetAppearance), paddedSnapshotBackdrop: false)

        hoverHideTask?.cancel()
        hoverHideTask = nil
        animationGeneration += 1

        let expectedOpenGen = animationGeneration
        if isVisible {
            animatePanel(
                panel,
                to: openFrame,
                alpha: 1,
                duration: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.08 : 0.26,
                timingFunction: Self.appleSmoothTiming
            ) { [weak self] in
                guard let self, self.animationGeneration == expectedOpenGen, self.isVisible else { return }
                self.attachOrSyncPerimeterVenom(welcomePulse: false)
            }
            panel.orderFrontRegardless()
            return
        }

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let startFrame = reduceMotion
            ? openFrame
            : EdgePanelGeometry.closedFrame(for: side, openFrame: openFrame)
        panel.setFrame(startFrame, display: true)
        panel.alphaValue = 0
        panel.orderFrontRegardless()

        isVisible = true
        installDismissMonitors()
        installScreenObserver()
        onVisibilityChange?(true)

        animatePanel(
            panel,
            to: openFrame,
            alpha: 1,
            duration: reduceMotion ? 0.10 : 0.28,
            timingFunction: Self.appleSmoothTiming
        ) { [weak self] in
            guard let self, self.animationGeneration == expectedOpenGen, self.isVisible else { return }
            self.attachOrSyncPerimeterVenom(welcomePulse: !reduceMotion)
        }
    }

    public func revealScreenshotsTab(
        highlightedID: String? = nil,
        preferences: EdgeDeckPreferences,
        extensionManager: EdgeExtensionManager,
        pinnedStore: EdgePinnedDockStore? = nil,
        skinStore: EdgeSkinStore? = nil,
        screenshotStore: EdgeScreenshotShelfStore? = nil,
        onOpenSearch: @escaping @MainActor () -> Void,
        onOpenWorkbench: @escaping @MainActor (String?) -> Void,
        onOpenHub: (@MainActor (EdgeHubSection) -> Void)? = nil,
        onScreenshotFolderChanged: (@MainActor () -> Void)? = nil
    ) {
        let targetScreenshotStore = screenshotStore ?? self.screenshotStore
        if let highlightedID {
            targetScreenshotStore.highlightedScreenshotID = highlightedID
        }
        show(
            preferences: preferences,
            extensionManager: extensionManager,
            pinnedStore: pinnedStore,
            skinStore: skinStore,
            screenshotStore: targetScreenshotStore,
            initialRailMode: .screenshots,
            onOpenSearch: onOpenSearch,
            onOpenWorkbench: onOpenWorkbench,
            onOpenHub: onOpenHub,
            onScreenshotFolderChanged: onScreenshotFolderChanged
        )
        NotificationCenter.default.post(
            name: Self.didRevealScreenshotsNotification,
            object: self,
            userInfo: highlightedID.map { ["highlightedID": $0] }
        )
    }

    public func hide() {
        hoverHideTask?.cancel()
        hoverHideTask = nil
        perimeterVenomController.detach()
        focusCoordinator.resetImmediately()
        appDropCoordinator.endDragSession()
        snapPreviewOverlay.hide()
        isDragging = false
        removeDragReleaseMonitors()
        isDropTargeted = false
        dragOriginFrame = nil
        removeDismissMonitors()
        removeScreenObserver()

        guard isVisible else {
            scheduleIdleHibernationIfNeeded()
            return
        }
        isVisible = false
        onVisibilityChange?(false)
        scheduleIdleHibernationIfNeeded()
        if resolvedRole(for: effectiveSide) == .workspaceDock {
            screenshotStore.schedulePurgeAfterDrawerClose(delaySeconds: 6)
        }

        guard let panel else { return }
        animationGeneration += 1
        let expectedGen = animationGeneration
        let side = effectiveSide
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let exitFrame = reduceMotion
            ? panel.frame
            : EdgePanelGeometry.closedFrame(for: side, openFrame: panel.frame)

        NSAnimationContext.runAnimationGroup { context in
            context.duration = reduceMotion ? 0.08 : 0.18
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().setFrame(exitFrame, display: true)
            panel.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.animationGeneration == expectedGen, !self.isVisible else { return }
                self.panel?.orderOut(nil)
                self.scheduleHiddenHostingRelease(expectedGeneration: expectedGen)
            }
        }
    }

    public func toggle(
        preferences: EdgeDeckPreferences,
        extensionManager: EdgeExtensionManager,
        pinnedStore: EdgePinnedDockStore? = nil,
        onOpenSearch: @escaping @MainActor () -> Void,
        onOpenWorkbench: @escaping @MainActor (String?) -> Void
    ) {
        if isVisible {
            hide()
        } else {
            show(
                preferences: preferences,
                extensionManager: extensionManager,
                pinnedStore: pinnedStore,
                onOpenSearch: onOpenSearch,
                onOpenWorkbench: onOpenWorkbench
            )
        }
    }

    // MARK: - Drag-to-Pin Wake, Pinned Workbench Expansion & Live Width Resize

    public func showForDragDrop(
        preferences: EdgeDeckPreferences,
        extensionManager: EdgeExtensionManager,
        pinnedStore: EdgePinnedDockStore? = nil,
        onOpenSearch: @escaping @MainActor () -> Void,
        onOpenWorkbench: @escaping @MainActor (String?) -> Void
    ) {
        setDropTargeted(true, refreshView: false)
        show(
            preferences: preferences,
            extensionManager: extensionManager,
            pinnedStore: pinnedStore,
            onOpenSearch: onOpenSearch,
            onOpenWorkbench: onOpenWorkbench
        )
        updateRootView(forcedColorScheme: resolvedColorScheme(), paddedSnapshotBackdrop: false)
    }

    public func clearDragDropHighlight() {
        appDropCoordinator.endDragSession()
        removeDragReleaseMonitors()
        guard isDropTargeted else { return }
        isDropTargeted = false
        if isVisible {
            updateRootView(forcedColorScheme: resolvedColorScheme(), paddedSnapshotBackdrop: false)
        }
    }

    private func setDropTargeted(_ targeted: Bool, refreshView: Bool = true) {
        perimeterVenomController.setDragBoosted(targeted)
        if targeted {
            hoverHideTask?.cancel()
            hoverHideTask = nil
            installDragReleaseMonitors()
        } else {
            appDropCoordinator.endDragSession()
            removeDragReleaseMonitors()
        }
        guard isDropTargeted != targeted else { return }
        isDropTargeted = targeted
        if refreshView, isVisible {
            updateRootView(
                forcedColorScheme: resolvedColorScheme(),
                paddedSnapshotBackdrop: false
            )
        }
    }

    @discardableResult
    public func handleExternalDrop(urls: [URL], strings: [String]) -> Bool {
        appDropCoordinator.endDragSession()
        let side = effectiveSide
        let normalizedURLs = urls.map(Self.normalizeDroppedURL)
        let normalizedStrings = strings.map(Self.normalizeDroppedString)
        let pinned = pinnedStore.pin(droppedURLs: normalizedURLs, droppedStrings: normalizedStrings, side: side)
        removeDragReleaseMonitors()
        isDropTargeted = false
        if !pinned.isEmpty {
            perimeterVenomController.triggerWelcomePulse(normalizedArcPosition: 0.5, amplitudeScale: 0.85)
            if pinned.count == 1, let first = pinned.first {
                if first.resolvedGroup == .mediaMaterials {
                    lastDropNotice = "已收录至「自媒体素材」：\(first.title)"
                } else {
                    lastDropNotice = "已固定「\(first.title)」"
                }
            } else {
                lastDropNotice = "已固定 \(pinned.count) 项"
            }
            dropNonce &+= 1
        }
        if isVisible {
            updateRootView(forcedColorScheme: resolvedColorScheme(), paddedSnapshotBackdrop: false)
        }
        return !pinned.isEmpty
    }

    private func performTargetedAppDrop(at dockTopLeftPoint: CGPoint, pasteboard: NSPasteboard) -> Bool {
        guard resolvedRole(for: effectiveSide) == .workspaceDock else { return false }
        guard let target = appDropCoordinator.target(at: dockTopLeftPoint) ?? appDropCoordinator.hoveredTarget else {
            return false
        }
        appDropCoordinator.endDragSession()
        removeDragReleaseMonitors()
        isDropTargeted = false

        let accepted = EdgeAppDropPayloadExtractor.extractFromDraggingPasteboard(pasteboard) { [weak self] payload in
            guard let self else { return }
            if payload.isEmpty {
                self.lastDropNotice = "未识别到可直传的图片或文件"
                self.dropNonce &+= 1
                if self.isVisible {
                    self.updateRootView(forcedColorScheme: self.resolvedColorScheme(), paddedSnapshotBackdrop: false)
                }
                return
            }
            if let pinnedID = target.pinnedItemID {
                self.pinnedStore.markOpened(id: pinnedID)
            }
            if !self.isCurrentSidePinned() {
                self.hide()
            } else if self.isVisible {
                self.lastDropNotice = "正在直传\(payload.summaryLabel)至 \(target.appName)…"
                self.dropNonce &+= 1
                self.updateRootView(forcedColorScheme: self.resolvedColorScheme(), paddedSnapshotBackdrop: false)
            }

            Task { @MainActor [weak self] in
                let outcome = await EdgeAppDropRelay.deliver(payload: payload, to: target)
                guard let self else { return }
                self.lastDropNotice = outcome.statusMessage
                self.dropNonce &+= 1
                if self.isVisible {
                    self.updateRootView(forcedColorScheme: self.resolvedColorScheme(), paddedSnapshotBackdrop: false)
                }
            }
        }
        if !accepted, isVisible {
            updateRootView(forcedColorScheme: resolvedColorScheme(), paddedSnapshotBackdrop: false)
        }
        return accepted
    }

    private func handleEmptyAreaRawImageDropHint() -> Bool {
        appDropCoordinator.endDragSession()
        removeDragReleaseMonitors()
        isDropTargeted = false
        lastDropNotice = "请将图片直接拖到目标应用行（如 Claude）松手直传"
        dropNonce &+= 1
        if isVisible {
            updateRootView(forcedColorScheme: resolvedColorScheme(), paddedSnapshotBackdrop: false)
        }
        return true
    }

    public func openPinnedItem(
        _ item: EdgePinnedItem,
        preferences: EdgeDeckPreferences,
        extensionManager: EdgeExtensionManager,
        pinnedStore: EdgePinnedDockStore? = nil,
        skinStore: EdgeSkinStore? = nil,
        screenshotStore: EdgeScreenshotShelfStore? = nil,
        forceInline: Bool = false,
        onOpenSearch: @escaping @MainActor () -> Void,
        onOpenWorkbench: @escaping @MainActor (String?) -> Void,
        onOpenHub: (@MainActor (EdgeHubSection) -> Void)? = nil,
        onScreenshotFolderChanged: (@MainActor () -> Void)? = nil
    ) {
        if let pinnedStore {
            self.pinnedStore = pinnedStore
        }

        switch item.kind {
        case .webURL:
            if !forceInline && preferences.openWebInExternalBrowserByDefault {
                if let url = item.targetURL {
                    self.pinnedStore.markOpened(id: item.id)
                    NSWorkspace.shared.open(url)
                }
                return
            }
            activeWorkbenchItemID = item.id
            currentBodyWidth = EdgePinnedItem.clampPreferredWidth(item.preferredWidth)
            self.pinnedStore.markOpened(id: item.id)
            show(
                preferences: preferences,
                extensionManager: extensionManager,
                pinnedStore: self.pinnedStore,
                skinStore: skinStore,
                screenshotStore: screenshotStore,
                onOpenSearch: onOpenSearch,
                onOpenWorkbench: onOpenWorkbench,
                onOpenHub: onOpenHub,
                onScreenshotFolderChanged: onScreenshotFolderChanged
            )
            resize(to: currentBodyWidth, animated: true)

        case .localHTML:
            let fileURL = URL(fileURLWithPath: item.target)
            if !forceInline && preferences.openWebInExternalBrowserByDefault {
                guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
                self.pinnedStore.markOpened(id: item.id)
                NSWorkspace.shared.open(fileURL)
                return
            }
            activeWorkbenchItemID = item.id
            currentBodyWidth = EdgePinnedItem.clampPreferredWidth(item.preferredWidth)
            self.pinnedStore.markOpened(id: item.id)
            show(
                preferences: preferences,
                extensionManager: extensionManager,
                pinnedStore: self.pinnedStore,
                skinStore: skinStore,
                screenshotStore: screenshotStore,
                onOpenSearch: onOpenSearch,
                onOpenWorkbench: onOpenWorkbench,
                onOpenHub: onOpenHub,
                onScreenshotFolderChanged: onScreenshotFolderChanged
            )
            resize(to: currentBodyWidth, animated: true)

        case .application:
            let appURL = URL(fileURLWithPath: item.target)
            guard FileManager.default.fileExists(atPath: appURL.path) else { return }
            self.pinnedStore.markOpened(id: item.id)
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(at: appURL, configuration: config, completionHandler: nil)

        case .fileLink, .folderLink:
            let targetURL = URL(fileURLWithPath: item.target)
            guard FileManager.default.fileExists(atPath: targetURL.path) else { return }
            self.pinnedStore.markOpened(id: item.id)
            NSWorkspace.shared.open(targetURL)

        case .cliAgent:
            if let scriptURL = try? EdgeCLILauncher.writeTerminalCommandScript(executablePath: item.target) {
                self.pinnedStore.markOpened(id: item.id)
                NSWorkspace.shared.open(scriptURL)
            }
        case .textSnippet:
            let payload = item.copyPayload
            guard !payload.isEmpty else { return }
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(payload, forType: .string)
            self.pinnedStore.recordCopy(id: item.id)
        }
    }

    public func attachPreferences(_ preferences: EdgeDeckPreferences) {
        self.preferences = preferences
        if let fixedSide {
            self.currentDockSide = fixedSide
            let cfg = preferences.config(for: fixedSide)
            self.currentBodyWidth = activeWorkbenchItemID == nil ? cfg.railWidth : cfg.expandedWidth
        } else {
            self.currentDockSide = preferences.dockSide
        }
        observePreferences(preferences)
    }

    public func snap(to side: EdgeDockSide, withMomentum: Bool = false) {
        if let fixedSide, fixedSide != side {
            // Fixed-side controllers stay pinned to their assigned screen edge.
            realignPanelFrame(animated: true, withMomentum: withMomentum)
            return
        }

        let sideChanged = currentDockSide != side
        currentDockSide = side
        if let preferences, preferences.dockSide != side {
            preferences.dockSide = side
        }
        snapPreviewOverlay.hide()

        guard isVisible, let panel else { return }
        let visibleFrame = activeVisibleFrame()
        let role = resolvedRole(for: side)
        let width = desiredBodyWidth(for: side, role: role)
        currentBodyWidth = width
        let targetFrame = computeOpenFrame(for: side, role: role, bodyWidth: width, visibleFrame: visibleFrame)
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        updateRootView(forcedColorScheme: resolvedColorScheme(), paddedSnapshotBackdrop: false)
        animatePanel(
            panel,
            to: targetFrame,
            alpha: 1,
            duration: reduceMotion ? 0.08 : (withMomentum ? 0.34 : 0.28),
            timingFunction: withMomentum ? Self.appleMomentumTiming : Self.appleSmoothTiming
        ) { [weak self] in
            self?.perimeterVenomController.syncHostGeometry(hostFrame: targetFrame, side: side)
        }

        if sideChanged {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
        }
    }

    public func resize(to width: CGFloat, animated: Bool = false) {
        let side = effectiveSide
        let safeWidth = width.isFinite ? width : currentBodyWidth
        let minWidth: CGFloat = activeWorkbenchItemID != nil
            ? EdgePinnedItem.preferredWidthRange.lowerBound
            : EdgeSideConfig.railWidthRange.lowerBound
        let visibleFrame = activeVisibleFrame()
        let screenCap = max(minWidth, visibleFrame.width - EdgePanelGeometry.maxResizableBezelReserve)
        let maxWidth = min(EdgeSideConfig.expandedWidthRange.upperBound, screenCap)
        let clamped = min(max(safeWidth, minWidth), maxWidth).rounded()
        currentBodyWidth = clamped

        guard isVisible, let panel, !isVisualCheckMode else { return }
        let role = resolvedRole(for: side)
        let targetFrame = computeOpenFrame(for: side, role: role, bodyWidth: clamped, visibleFrame: visibleFrame)
        if animated {
            let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            animatePanel(
                panel,
                to: targetFrame,
                alpha: 1,
                duration: reduceMotion ? 0.08 : 0.24,
                timingFunction: Self.appleSmoothTiming
            ) { [weak self] in
                self?.perimeterVenomController.syncHostGeometry(hostFrame: targetFrame, side: side)
            }
        } else {
            panel.setFrame(targetFrame, display: true)
            perimeterVenomController.syncHostGeometry(hostFrame: targetFrame, side: side)
        }
        updateRootView(forcedColorScheme: resolvedColorScheme(), paddedSnapshotBackdrop: false)
    }

    public func expandWorkbench(_ item: EdgePinnedItem) {
        guard item.kind.isEmbeddedWorkbench else { return }
        idleHibernationTask?.cancel()
        idleHibernationTask = nil
        activeWorkbenchItemID = item.id
        let targetWidth = EdgePinnedItem.clampPreferredWidth(item.preferredWidth)
        resize(to: targetWidth, animated: true)
    }

    public func collapseWorkbench() {
        idleHibernationTask?.cancel()
        idleHibernationTask = nil
        activeWebState.teardownForHibernation()
        activeWorkbenchItemID = nil
        let railWidth = preferences?.config(for: effectiveSide).railWidth ?? EdgeSideConfig.defaultRailWidth
        resize(to: railWidth, animated: true)
    }

    /// Releases an invisible expanded `WKWebView` after idle timeout or manual reclaim,
    /// freeing WebKit helper memory while keeping `WKWebsiteDataStore.default()` login sessions intact.
    public func hibernateIdleWorkbench() {
        idleHibernationTask?.cancel()
        idleHibernationTask = nil
        guard activeWorkbenchItemID != nil else { return }
        activeWebState.teardownForHibernation()
        activeWorkbenchItemID = nil
        currentBodyWidth = preferences?.config(for: effectiveSide).railWidth ?? EdgeSideConfig.defaultRailWidth
        if isVisible {
            if hostingView != nil {
                updateRootView(forcedColorScheme: resolvedColorScheme(), paddedSnapshotBackdrop: false)
            }
        } else {
            releaseHiddenHostingViewIfEligible()
        }
    }

    /// Releases offscreen SwiftUI `NSHostingView` and CoreAnimation layer backing stores while hidden.
    /// `show()` automatically recreates `hostingView` via `updateRootView(...)` on the next reveal.
    private func releaseHiddenHostingViewIfEligible() {
        guard !isVisible, !isVisualCheckMode, activeWorkbenchItemID == nil else { return }
        cachedWebViewSnapshots.removeAll(keepingCapacity: false)
        if let host = hostingView {
            host.unregisterDraggedTypes()
            host.removeFromSuperview()
            hostingView = nil
        }
        trackingContainer?.layer?.contents = nil
    }

    private func scheduleHiddenHostingRelease(expectedGeneration: Int) {
        guard !isVisualCheckMode, activeWorkbenchItemID == nil else { return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled,
                  let self,
                  self.animationGeneration == expectedGeneration,
                  !self.isVisible else { return }
            self.releaseHiddenHostingViewIfEligible()
        }
    }

    private func scheduleIdleHibernationIfNeeded() {
        guard !isVisualCheckMode, !isVisible, activeWorkbenchItemID != nil else { return }
        idleHibernationTask?.cancel()
        let delay = idleHibernationDelay
        idleHibernationTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            guard !self.isVisible, self.activeWorkbenchItemID != nil else { return }
            self.hibernateIdleWorkbench()
        }
    }

    // MARK: - Drag-and-Fling Handling

    private func handleDragBegan() {
        guard fixedSide == nil else { return }
        isDragging = true
        hoverHideTask?.cancel()
        hoverHideTask = nil
        dragOriginFrame = panel?.frame
    }

    private func handleDragChanged(
        pointerLocation: CGPoint,
        velocity: CGVector,
        translation: CGSize
    ) {
        guard fixedSide == nil else { return }
        let visibleFrame = activeVisibleFrame()
        let currentSide = effectiveSide

        if let panel, let origin = dragOriginFrame {
            let dampX = rubberbandOffset(translation.width, limit: 38)
            let dampY = rubberbandOffset(translation.height, limit: 38)
            let offsetFrame = origin.offsetBy(dx: dampX, dy: dampY)
            panel.setFrame(offsetFrame, display: true)
        }

        let input = EdgeFlingInput(
            pointerLocation: pointerLocation,
            velocity: velocity,
            visibleFrame: visibleFrame,
            currentSide: currentSide
        )
        let result = EdgeFlingSnapEngine.resolve(input)
        snapPreviewOverlay.update(
            targetSide: result.targetSide,
            triggeredByFling: result.triggeredByFling,
            visibleFrame: visibleFrame,
            appearanceMode: resolvedAppearanceMode(),
            activeSkin: resolvedActiveSkin()
        )
    }

    private func handleDragEnded(pointerLocation: CGPoint, velocity: CGVector) {
        guard fixedSide == nil else { return }
        let visibleFrame = activeVisibleFrame()
        let currentSide = effectiveSide
        isDragging = false
        dragOriginFrame = nil
        snapPreviewOverlay.hide()

        let input = EdgeFlingInput(
            pointerLocation: pointerLocation,
            velocity: velocity,
            visibleFrame: visibleFrame,
            currentSide: currentSide
        )
        let result = EdgeFlingSnapEngine.resolve(input)
        snap(to: result.targetSide, withMomentum: result.triggeredByFling)
    }

    private func handleDragCancelled() {
        guard fixedSide == nil else { return }
        isDragging = false
        dragOriginFrame = nil
        snapPreviewOverlay.hide()
        snap(to: effectiveSide)
    }

    private func rubberbandOffset(_ delta: CGFloat, limit: CGFloat) -> CGFloat {
        let sign: CGFloat = delta >= 0 ? 1 : -1
        let magnitude = abs(delta)
        let constant: CGFloat = 0.55
        let scaled = (magnitude * limit * constant) / (limit + magnitude * constant)
        return sign * min(scaled, limit)
    }

    // MARK: - Dependency Binding & View Hosting

    func bindDependencies(
        preferences: EdgeDeckPreferences,
        extensionManager: EdgeExtensionManager,
        onOpenSearch: @escaping @MainActor () -> Void,
        onOpenWorkbench: @escaping @MainActor (String?) -> Void,
        onOpenHub: (@MainActor (EdgeHubSection) -> Void)? = nil,
        onScreenshotFolderChanged: (@MainActor () -> Void)? = nil
    ) {
        self.preferences = preferences
        self.extensionManager = extensionManager
        self.onOpenSearch = onOpenSearch
        self.onOpenWorkbench = onOpenWorkbench
        if let onOpenHub {
            self.onOpenHub = onOpenHub
        }
        if let onScreenshotFolderChanged {
            self.onScreenshotFolderChanged = onScreenshotFolderChanged
        }
        observePreferences(preferences)
    }

    private func observePreferences(_ preferences: EdgeDeckPreferences) {
        dockSideCancellable?.cancel()
        sideConfigsCancellable?.cancel()
        appearanceCancellable?.cancel()
        skinCancellable?.cancel()
        customSkinsCancellable?.cancel()
        surfaceStyleCancellable?.cancel()
        venomPrefsCancellable?.cancel()
        venomTuningCancellable?.cancel()

        appearanceCancellable = preferences.$appearanceMode
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] _ in
                Task { @MainActor in
                    guard let self, !self.isVisualCheckMode else { return }
                    self.applyLiveAppearance()
                }
            }

        skinCancellable = preferences.$activeSkinID
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] _ in
                Task { @MainActor in
                    guard let self, !self.isVisualCheckMode else { return }
                    self.applyLiveAppearance()
                }
            }

        customSkinsCancellable = skinStore.$skins
            .dropFirst()
            .sink { [weak self] _ in
                Task { @MainActor in
                    guard let self, !self.isVisualCheckMode else { return }
                    self.applyLiveAppearance()
                }
            }

        surfaceStyleCancellable = preferences.$surfaceStyleOverride
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] _ in
                Task { @MainActor in
                    guard let self, !self.isVisualCheckMode else { return }
                    self.applyLiveAppearance()
                }
            }

        venomPrefsCancellable = preferences.$venomEdgeEnabled
            .combineLatest(preferences.$perimeterVenomEnabled)
            .dropFirst()
            .sink { [weak self] _, _ in
                Task { @MainActor in
                    guard let self, !self.isVisualCheckMode else { return }
                    self.attachOrSyncPerimeterVenom(welcomePulse: false)
                }
            }

        venomTuningCancellable = preferences.$perimeterVenomMaxProtrusion
            .combineLatest(preferences.$perimeterVenomDampingRatio, preferences.$perimeterVenomGlowIntensity)
            .dropFirst()
            .sink { [weak self] _, _, _ in
                Task { @MainActor in
                    guard let self, !self.isVisualCheckMode, let prefs = self.preferences else { return }
                    self.perimeterVenomController.updateTuning(
                        prefs.perimeterVenomTuning,
                        previewPulse: self.isVisible && self.isPerimeterVenomActive()
                    )
                }
            }

        if let fixedSide {
            sideConfigsCancellable = preferences.$sideConfigs
                .dropFirst()
                .sink { [weak self] _ in
                    Task { @MainActor in
                        guard let self, !self.isVisualCheckMode else { return }
                        let cfg = preferences.config(for: fixedSide)
                        if !cfg.enabled && self.isVisible {
                            self.hide()
                            return
                        }
                        if self.isVisible {
                            self.updateRootView(
                                forcedColorScheme: self.resolvedColorScheme(),
                                paddedSnapshotBackdrop: false
                            )
                        }
                    }
                }
        } else {
            dockSideCancellable = preferences.$dockSide
                .dropFirst()
                .removeDuplicates()
                .sink { [weak self] newSide in
                    Task { @MainActor in
                        guard let self, !self.isVisualCheckMode else { return }
                        if self.currentDockSide != newSide {
                            self.snap(to: newSide)
                        }
                    }
                }
        }
    }

    public func resolvedActiveSkin() -> EdgeSkinDefinition? {
        if isVisualCheckMode {
            if let visualCheckSkin {
                return visualCheckSkin
            }
            if visualCheckAppearanceMode == .system {
                return nil
            }
            if let mode = visualCheckAppearanceMode {
                return EdgeSkinPresets.preset(forLegacyAppearance: mode)
            }
            return nil
        }
        guard let preferences else { return skinStore.activeSkin }
        if preferences.appearanceMode == .system {
            return nil
        }
        return skinStore.skin(for: preferences.activeSkinID)
            ?? EdgeSkinPresets.preset(id: preferences.activeSkinID)
            ?? EdgeSkinPresets.preset(forLegacyAppearance: preferences.appearanceMode)
    }

    public func resolvedAppearance() -> NSAppearance? {
        if isVisualCheckMode {
            return visualCheckAppearance
        }
        if preferences?.appearanceMode == .system {
            return nil
        }
        if let activeSkin = resolvedActiveSkin() {
            return NSAppearance(named: activeSkin.isDark ? .darkAqua : .aqua)
        }
        return preferences?.appearanceMode.nsAppearanceName.flatMap { NSAppearance(named: $0) }
    }

    public func resolvedAppearanceMode() -> EdgeAppearanceMode {
        if isVisualCheckMode, let visualCheckAppearanceMode {
            return visualCheckAppearanceMode
        }
        return preferences?.appearanceMode ?? .obsidian
    }

    public func refreshActiveSkin() {
        guard !isVisualCheckMode else { return }
        applyLiveAppearance()
    }

    private func resolvedColorScheme() -> ColorScheme? {
        Self.colorScheme(for: resolvedAppearance())
    }

    private func applyLiveAppearance() {
        let targetAppearance = resolvedAppearance()
        panel?.appearance = targetAppearance
        trackingContainer?.appearance = targetAppearance
        perimeterVenomController.updateSkin(resolvedActiveSkin() ?? skinStore.activeSkin)
        if isVisible {
            updateRootView(forcedColorScheme: Self.colorScheme(for: targetAppearance), paddedSnapshotBackdrop: false)
            attachOrSyncPerimeterVenom(welcomePulse: false)
        }
    }

    private func isPerimeterVenomActive() -> Bool {
        guard !isVisualCheckMode else { return false }
        let edgeOn = preferences?.venomEdgeEnabled ?? true
        let perimOn = preferences?.perimeterVenomEnabled ?? true
        return edgeOn && perimOn
    }

    private func attachOrSyncPerimeterVenom(welcomePulse: Bool) {
        guard isVisible, let panel, isPerimeterVenomActive() else {
            perimeterVenomController.detach()
            return
        }
        let activeSkin = resolvedActiveSkin() ?? skinStore.activeSkin
        let tuning = preferences?.perimeterVenomTuning ?? .balanced
        perimeterVenomController.setEnabled(true)
        perimeterVenomController.attach(
            to: panel,
            side: effectiveSide,
            metrics: EdgeArchitecturalMetrics(),
            skin: activeSkin,
            tuning: tuning,
            welcomePulse: welcomePulse
        )
    }

    private func resolvedRole(for side: EdgeDockSide) -> EdgeSideRole {
        if let visualCheckForcedRole {
            return visualCheckForcedRole
        }
        if fixedSide != nil {
            return preferences?.config(for: side).role ?? EdgeSideConfig.defaultConfig(for: side).role
        }
        return .widgetDeck
    }

    private func isCurrentSidePinned() -> Bool {
        guard let preferences else { return false }
        if let fixedSide {
            return preferences.config(for: fixedSide).pinned
        }
        return preferences.pinned
    }

    private func desiredBodyWidth(for side: EdgeDockSide, role: EdgeSideRole) -> CGFloat {
        switch role {
        case .workspaceDock:
            if let activeID = activeWorkbenchItemID,
               let item = pinnedStore.item(for: activeID),
               item.kind.isEmbeddedWorkbench {
                return EdgePinnedItem.clampPreferredWidth(
                    currentBodyWidth >= EdgePinnedItem.preferredWidthRange.lowerBound
                        ? currentBodyWidth
                        : item.preferredWidth
                )
            }
            return preferences?.config(for: side).railWidth ?? EdgeSideConfig.defaultRailWidth

        case .widgetDeck:
            return side.isHorizontal
                ? EdgePanelGeometry.defaultTopSize.width
                : EdgePanelGeometry.defaultVerticalWidth
        }
    }

    private func computeOpenFrame(
        for side: EdgeDockSide,
        role: EdgeSideRole,
        bodyWidth: CGFloat,
        visibleFrame: CGRect
    ) -> CGRect {
        let verticalMargin = EdgePanelGeometry.recommendedVerticalMargin(
            for: visibleFrame,
            bodyWidth: bodyWidth
        )
        let resolvedMargin: CGFloat? = side.isVertical ? verticalMargin : nil
        switch role {
        case .workspaceDock:
            return EdgePanelGeometry.openFrame(
                for: side,
                visibleFrame: visibleFrame,
                bodyWidth: bodyWidth,
                axisMargin: resolvedMargin
            )
        case .widgetDeck:
            return EdgePanelGeometry.openFrame(
                for: side,
                visibleFrame: visibleFrame,
                verticalWidth: bodyWidth,
                axisMargin: resolvedMargin
            )
        }
    }

    private func realignPanelFrame(animated: Bool, withMomentum: Bool = false) {
        guard isVisible, let panel, !isVisualCheckMode else { return }
        let side = effectiveSide
        let role = resolvedRole(for: side)
        let width = desiredBodyWidth(for: side, role: role)
        currentBodyWidth = width
        let targetFrame = computeOpenFrame(for: side, role: role, bodyWidth: width, visibleFrame: activeVisibleFrame())
        if animated {
            let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            animatePanel(
                panel,
                to: targetFrame,
                alpha: 1,
                duration: reduceMotion ? 0.08 : (withMomentum ? 0.32 : 0.26),
                timingFunction: withMomentum ? Self.appleMomentumTiming : Self.appleSmoothTiming
            )
        } else {
            panel.setFrame(targetFrame, display: true)
        }
    }

    func ensurePanel(initialFrame: CGRect) -> EdgeDrawerPanel {
        if let panel {
            return panel
        }
        let created = EdgeDrawerPanel(
            contentRect: initialFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        created.isOpaque = false
        created.backgroundColor = .clear
        created.hasShadow = true
        created.level = .floating
        created.hidesOnDeactivate = false
        created.isReleasedWhenClosed = false
        created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]

        let container = EdgeDrawerTrackingContainerView(frame: NSRect(origin: .zero, size: initialFrame.size))
        container.autoresizingMask = [.width, .height]
        container.onMouseEntered = { [weak self] in
            self?.handleMouseEntered()
        }
        container.onMouseExited = { [weak self] in
            self?.handleMouseExited()
        }
        container.acceptsDropProvider = { [weak self] in
            guard let self else { return false }
            return self.resolvedRole(for: self.effectiveSide) == .workspaceDock
        }
        container.onDragHighlightChanged = { [weak self] targeted in
            self?.setDropTargeted(targeted)
        }
        container.onDragLocationChanged = { [weak self] point in
            guard let self else { return }
            if let point {
                _ = self.appDropCoordinator.updateDragLocation(point)
            } else {
                self.appDropCoordinator.endDragSession()
            }
        }
        container.onPerformTargetedAppDrop = { [weak self] point, pasteboard in
            self?.performTargetedAppDrop(at: point, pasteboard: pasteboard) ?? false
        }
        container.onEmptyAreaRawImageDrop = { [weak self] in
            self?.handleEmptyAreaRawImageDropHint() ?? false
        }
        container.onPerformDrop = { [weak self] urls, strings in
            self?.handleExternalDrop(urls: urls, strings: strings) ?? false
        }
        created.contentView = container

        self.panel = created
        self.trackingContainer = container
        return created
    }

    func updateRootView(forcedColorScheme: ColorScheme?, paddedSnapshotBackdrop: Bool) {
        guard let preferences,
              let extensionManager,
              let container = trackingContainer else { return }

        let side = effectiveSide
        let role = resolvedRole(for: side)
        let innerContent: AnyView

        switch role {
        case .workspaceDock:
            let resolvedRailMode = isVisualCheckMode ? visualCheckInitialRailMode : requestedInitialRailMode
            let workspaceView = EdgeWorkspaceDockView(
                side: side,
                preferences: preferences,
                pinnedStore: pinnedStore,
                activeWebState: activeWebState,
                screenshotStore: screenshotStore,
                skinStore: skinStore,
                extensionManager: extensionManager,
                appDropCoordinator: appDropCoordinator,
                activeItemID: activeWorkbenchItemID,
                currentBodyWidth: currentBodyWidth,
                isDropTargeted: isDropTargeted,
                showsShellShadow: paddedSnapshotBackdrop,
                initialRailMode: resolvedRailMode,
                publicAIOnly: isVisualCheckMode ? visualCheckPublicAIOnly : false,
                dropNotice: lastDropNotice,
                dropNonce: dropNonce,
                visibilityUpdates: isVisualCheckMode
                    ? Just(false).eraseToAnyPublisher()
                    : $isVisible.eraseToAnyPublisher(),
                onSelectWorkbench: { [weak self] item in
                    self?.expandWorkbench(item)
                },
                onCollapseWorkbench: { [weak self] in
                    self?.collapseWorkbench()
                },
                onLiveResizeWidth: { [weak self] width in
                    self?.resize(to: width, animated: false)
                },
                onCommitResizeWidth: { [weak self] width in
                    guard let self else { return }
                    self.preferences?.setSideExpandedWidth(side, width: width)
                    self.resize(to: width, animated: true)
                },
                onPopoutWorkbench: { [weak self] item in
                    guard let self else { return }
                    EdgePinnedPopoutWindowController.shared.open(
                        item: item,
                        pinnedStore: self.pinnedStore,
                        onDockBack: { [weak self] dockedItem in
                            self?.expandWorkbench(dockedItem)
                        }
                    )
                },
                onDropPayload: { [weak self] urls, strings in
                    self?.handleExternalDrop(urls: urls, strings: strings) ?? false
                },
                onDropTargetChanged: { [weak self] targeted in
                    guard let self else { return }
                    if targeted {
                        self.hoverHideTask?.cancel()
                        self.hoverHideTask = nil
                    } else {
                        self.clearDragDropHighlight()
                    }
                },
                onOpenHub: onOpenHub,
                onScreenshotFolderChanged: onScreenshotFolderChanged,
                onClose: { [weak self] in
                    self?.hide()
                }
            )
            .id("workspace-rail-\(railInstanceNonce)")
            innerContent = AnyView(workspaceView)

        case .widgetDeck:
            let drawerView = EdgeDrawerView(
                preferences: preferences,
                extensionManager: extensionManager,
                systemPulseModel: systemPulseModel,
                quickCaptureStore: quickCaptureStore,
                skinStore: skinStore,
                focusCoordinator: focusCoordinator,
                onOpenSearch: { [weak self] in
                    self?.onOpenSearch?()
                },
                onOpenWorkbench: { [weak self] extID in
                    self?.onOpenWorkbench?(extID)
                },
                onOpenHub: onOpenHub,
                onSnapToSide: { [weak self] targetSide in
                    self?.snap(to: targetSide)
                },
                onClose: { [weak self] in
                    self?.hide()
                },
                dragCallbacks: EdgeDrawerDragCallbacks(
                    onDragBegan: { [weak self] in self?.handleDragBegan() },
                    onDragChanged: { [weak self] point, velocity, translation in
                        self?.handleDragChanged(pointerLocation: point, velocity: velocity, translation: translation)
                    },
                    onDragEnded: { [weak self] point, velocity in
                        self?.handleDragEnded(pointerLocation: point, velocity: velocity)
                    },
                    onDragCancelled: { [weak self] in self?.handleDragCancelled() }
                ),
                showsShellShadow: paddedSnapshotBackdrop,
                side: side
            )
            innerContent = AnyView(drawerView)
        }

        let activeMode = resolvedAppearanceMode()
        let activeSkin = resolvedActiveSkin()
        let activeSurfaceStyle: EdgeSurfaceStyle = {
            if isVisualCheckMode, let forcedStyle = visualCheckSurfaceStyleOverride {
                return forcedStyle
            }
            return EdgeChromePalette.resolvedSurfaceStyle(
                activeSkin: activeSkin,
                override: preferences.surfaceStyleOverride
            )
        }()
        let themedInner = innerContent
            .environment(\.edgeAppearanceMode, activeMode)
            .environment(\.edgeActiveSkin, activeSkin)
            .environment(\.edgeSurfaceStyle, activeSurfaceStyle)
        let root: AnyView
        if paddedSnapshotBackdrop {
            root = EdgeDrawerSnapshotRenderer.wrapWithVisualCheckBackdrop(
                themedInner,
                side: side,
                forcedColorScheme: forcedColorScheme,
                activeMode: activeMode,
                activeSkin: activeSkin,
                surfaceStyle: activeSurfaceStyle
            )
        } else if let forcedColorScheme {
            root = AnyView(themedInner.environment(\.colorScheme, forcedColorScheme))
        } else {
            root = AnyView(themedInner)
        }

        if let hostingView {
            hostingView.rootView = root
            hostingView.registerForDraggedTypes(EdgeAppKitDropSupport.supportedTypes)
        } else {
            let host = EdgeDropForwardingHostingView(rootView: root)
            host.frame = container.bounds
            host.autoresizingMask = [.width, .height]
            host.acceptsDropProvider = { [weak self] in
                guard let self else { return false }
                return self.resolvedRole(for: self.effectiveSide) == .workspaceDock
            }
            host.onDragHighlightChanged = { [weak self] targeted in
                self?.setDropTargeted(targeted)
            }
            host.onDragLocationChanged = { [weak self] point in
                guard let self else { return }
                if let point {
                    _ = self.appDropCoordinator.updateDragLocation(point)
                } else {
                    self.appDropCoordinator.endDragSession()
                }
            }
            host.onPerformTargetedAppDrop = { [weak self] point, pasteboard in
                self?.performTargetedAppDrop(at: point, pasteboard: pasteboard) ?? false
            }
            host.onEmptyAreaRawImageDrop = { [weak self] in
                self?.handleEmptyAreaRawImageDropHint() ?? false
            }
            host.onPerformDrop = { [weak self] urls, strings in
                self?.handleExternalDrop(urls: urls, strings: strings) ?? false
            }
            container.addSubview(host)
            self.hostingView = host
        }
        Self.hideLegacyScrollbars(in: container)
    }

    /// Critically damped Apple fluid arrival curve (no overshoot).
    private static let appleSmoothTiming = CAMediaTimingFunction(controlPoints: 0.20, 1.0, 0.32, 1.0)
    /// Momentum-driven spring-like arrival curve for flung dock transitions.
    private static let appleMomentumTiming = CAMediaTimingFunction(controlPoints: 0.22, 1.06, 0.36, 1.0)

    private func animatePanel(
        _ panel: NSPanel,
        to frame: CGRect,
        alpha: CGFloat,
        duration: TimeInterval,
        timingFunction: CAMediaTimingFunction,
        completion: (@MainActor () -> Void)? = nil
    ) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = timingFunction
            panel.animator().setFrame(frame, display: true)
            panel.animator().alphaValue = alpha
        } completionHandler: {
            if let completion {
                Task { @MainActor in
                    completion()
                }
            }
        }
    }

    // MARK: - Hover-Exit Grace Period & Dismiss Monitors

    private func handleMouseEntered() {
        if isDropTargeted && NSEvent.pressedMouseButtons == 0 {
            clearDragDropHighlight()
        }
        isMouseInside = true
        hoverHideTask?.cancel()
        hoverHideTask = nil
    }

    private func handleMouseExited() {
        if isDropTargeted && NSEvent.pressedMouseButtons == 0 {
            clearDragDropHighlight()
        }
        isMouseInside = false
        guard isVisible, !isVisualCheckMode, !isDragging, !isDropTargeted else { return }
        guard !isCurrentSidePinned() else { return }

        hoverHideTask?.cancel()
        hoverHideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 320_000_000)
            guard !Task.isCancelled, let self else { return }
            guard self.isVisible,
                  !self.isMouseInside,
                  !self.isDragging,
                  !self.isDropTargeted,
                  !self.isCurrentSidePinned() else { return }
            if let panel = self.panel, panel.frame.contains(NSEvent.mouseLocation) {
                return
            }
            self.hide()
        }
    }

    private func installDismissMonitors() {
        removeDismissMonitors()

        keyDownMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { // Escape
                Task { @MainActor in
                    guard let self, self.isVisible else { return }
                    if self.panel?.isKeyWindow == true || self.fixedSide == nil {
                        self.hide()
                    }
                }
                return nil
            }
            let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if modifiers == .command,
               event.charactersIgnoringModifiers?.lowercased() == "v",
               Thread.isMainThread {
                let handled = MainActor.assumeIsolated { () -> Bool in
                    guard let self,
                          self.isVisible,
                          self.resolvedRole(for: self.effectiveSide) == .workspaceDock,
                          let panel = self.panel,
                          panel.isKeyWindow,
                          !(panel.firstResponder is NSTextView) else {
                        return false
                    }
                    NotificationCenter.default.post(
                        name: Self.didRequestPasteClipboardNotification,
                        object: self,
                        userInfo: ["side": self.effectiveSide.rawValue]
                    )
                    return true
                }
                if handled {
                    return nil
                }
            }
            return event
        }

        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self,
                      self.isVisible,
                      !self.isVisualCheckMode,
                      !self.isDragging,
                      !self.isDropTargeted,
                      !self.isCurrentSidePinned(),
                      let panel = self.panel else { return }
                if !panel.frame.contains(NSEvent.mouseLocation) {
                    self.hide()
                }
            }
        }
    }

    private func installDragReleaseMonitors() {
        removeDragReleaseMonitors()

        dragReleaseLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { [weak self] event in
            Task { @MainActor [weak self] in
                self?.clearDragDropHighlight()
            }
            return event
        }

        dragReleaseGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.clearDragDropHighlight()
            }
        }
    }

    private func removeDragReleaseMonitors() {
        if let dragReleaseLocalMonitor {
            NSEvent.removeMonitor(dragReleaseLocalMonitor)
            self.dragReleaseLocalMonitor = nil
        }
        if let dragReleaseGlobalMonitor {
            NSEvent.removeMonitor(dragReleaseGlobalMonitor)
            self.dragReleaseGlobalMonitor = nil
        }
    }

    private func removeDismissMonitors() {
        removeDragReleaseMonitors()
        if let keyDownMonitor {
            NSEvent.removeMonitor(keyDownMonitor)
            self.keyDownMonitor = nil
        }
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
            self.globalClickMonitor = nil
        }
    }

    private func installScreenObserver() {
        removeScreenObserver()
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isVisible, !self.isVisualCheckMode else { return }
                self.realignPanelFrame(animated: true)
            }
        }
    }

    private func removeScreenObserver() {
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }
    }

    private func activeVisibleFrame() -> CGRect {
        let mouseLocation = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(mouseLocation) }) {
            return screen.visibleFrame
        }
        if let main = NSScreen.main {
            return main.visibleFrame
        }
        return CGRect(x: 0, y: 0, width: 1440, height: 875)
    }

    static func colorScheme(for appearance: NSAppearance?) -> ColorScheme? {
        guard let appearance else { return nil }
        let match = appearance.bestMatch(from: [.darkAqua, .aqua])
        return match == .darkAqua ? .dark : .light
    }

    static func hideLegacyScrollbars(in view: NSView) {
        EdgeDrawerSnapshotRenderer.hideLegacyScrollbars(in: view)
    }

    private static func normalizeDroppedURL(_ url: URL) -> URL {
        if url.isFileURL, let pathURL = (url as NSURL).filePathURL {
            return pathURL.standardizedFileURL
        }
        return url
    }

    private static func normalizeDroppedString(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasPrefix("file://"),
           let fileURL = URL(string: trimmed),
           let pathURL = (fileURL as NSURL).filePathURL {
            return pathURL.standardizedFileURL.path
        }
        return trimmed
    }
}

final class EdgeDrawerPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
private enum EdgeAppKitDropSupport {
    static let legacyFilenamesType = NSPasteboard.PasteboardType("NSFilenamesPboardType")

    static var supportedTypes: [NSPasteboard.PasteboardType] {
        var types = EdgePasteboardDropExtractor.supportedTypes
        let extras: [NSPasteboard.PasteboardType] = [
            .URL,
            .fileURL,
            .string,
            .html,
            legacyFilenamesType,
            NSPasteboard.PasteboardType("public.file-url"),
            NSPasteboard.PasteboardType("public.url"),
            NSPasteboard.PasteboardType("public.url-name"),
            NSPasteboard.PasteboardType("public.utf8-plain-text"),
            NSPasteboard.PasteboardType("public.plain-text"),
            NSPasteboard.PasteboardType("public.html"),
            EdgePasteboardDropExtractor.webURLsWithTitlesType,
        ]
        for type in extras where !types.contains(type) {
            types.append(type)
        }
        return types
    }

    static func canAccept(_ pasteboard: NSPasteboard) -> Bool {
        EdgePasteboardDropExtractor.canAccept(pasteboard)
            || pasteboard.availableType(from: supportedTypes) != nil
    }

    static func extract(from pasteboard: NSPasteboard) -> (urls: [URL], strings: [String]) {
        let extracted = EdgePasteboardDropExtractor.extract(from: pasteboard)
        var urls: [URL] = []
        var seenKeys: Set<String> = []

        func appendNormalized(_ url: URL) {
            let normalized = (url.isFileURL ? ((url as NSURL).filePathURL ?? url).standardizedFileURL : url)
            let key = normalized.isFileURL ? normalized.path : normalized.absoluteString
            if seenKeys.insert(key).inserted {
                urls.append(normalized)
            }
        }

        for url in extracted.urls {
            appendNormalized(url)
        }
        if let legacyPaths = pasteboard.propertyList(forType: legacyFilenamesType) as? [String] {
            for path in legacyPaths where !path.isEmpty {
                appendNormalized(URL(fileURLWithPath: path))
            }
        }
        return (urls, extracted.strings)
    }
}

@MainActor
private final class EdgeDropForwardingHostingView<Content: View>: NSHostingView<Content> {
    var acceptsDropProvider: (@MainActor () -> Bool)?
    var onDragHighlightChanged: (@MainActor (Bool) -> Void)?
    var onDragLocationChanged: (@MainActor (CGPoint?) -> Void)?
    var onPerformTargetedAppDrop: (@MainActor (CGPoint, NSPasteboard) -> Bool)?
    var onEmptyAreaRawImageDrop: (@MainActor () -> Bool)?
    var onPerformDrop: (@MainActor ([URL], [String]) -> Bool)?

    required init(rootView: Content) {
        super.init(rootView: rootView)
        registerForDraggedTypes(EdgeAppKitDropSupport.supportedTypes)
    }

    @available(*, unavailable)
    @MainActor required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func dockTopLeftPoint(for sender: any NSDraggingInfo) -> CGPoint {
        let local = convert(sender.draggingLocation, from: nil)
        return isFlipped ? local : CGPoint(x: local.x, y: bounds.height - local.y)
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if acceptsDropProvider?() == true,
           EdgeAppKitDropSupport.canAccept(sender.draggingPasteboard) {
            onDragHighlightChanged?(true)
            onDragLocationChanged?(dockTopLeftPoint(for: sender))
            return .copy
        }
        return super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if acceptsDropProvider?() == true,
           EdgeAppKitDropSupport.canAccept(sender.draggingPasteboard) {
            onDragHighlightChanged?(true)
            onDragLocationChanged?(dockTopLeftPoint(for: sender))
            return .copy
        }
        return super.draggingUpdated(sender)
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        if acceptsDropProvider?() == true {
            onDragLocationChanged?(nil)
            onDragHighlightChanged?(false)
        }
        super.draggingExited(sender)
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        if acceptsDropProvider?() == true {
            onDragLocationChanged?(nil)
            onDragHighlightChanged?(false)
        }
        super.draggingEnded(sender)
    }

    override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        if acceptsDropProvider?() == true {
            onDragLocationChanged?(nil)
            onDragHighlightChanged?(false)
        }
        super.concludeDragOperation(sender)
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        if acceptsDropProvider?() == true,
           EdgeAppKitDropSupport.canAccept(sender.draggingPasteboard) {
            return true
        }
        return super.prepareForDragOperation(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        if acceptsDropProvider?() == true,
           EdgeAppKitDropSupport.canAccept(sender.draggingPasteboard) {
            let pt = dockTopLeftPoint(for: sender)
            if onPerformTargetedAppDrop?(pt, sender.draggingPasteboard) == true {
                return true
            }
            onDragLocationChanged?(nil)
            onDragHighlightChanged?(false)
            let payload = EdgeAppKitDropSupport.extract(from: sender.draggingPasteboard)
            if !payload.urls.isEmpty || !payload.strings.isEmpty {
                return onPerformDrop?(payload.urls, payload.strings) ?? false
            }
            if EdgeAppDropPayloadExtractor.hasRawImageOrFilePromise(in: sender.draggingPasteboard) {
                return onEmptyAreaRawImageDrop?() ?? false
            }
            return false
        }
        return super.performDragOperation(sender)
    }
}

@MainActor
final class EdgeDrawerTrackingContainerView: NSView {
    var onMouseEntered: (@MainActor () -> Void)?
    var onMouseExited: (@MainActor () -> Void)?
    var acceptsDropProvider: (@MainActor () -> Bool)?
    var onDragHighlightChanged: (@MainActor (Bool) -> Void)?
    var onDragLocationChanged: (@MainActor (CGPoint?) -> Void)?
    var onPerformTargetedAppDrop: (@MainActor (CGPoint, NSPasteboard) -> Bool)?
    var onEmptyAreaRawImageDrop: (@MainActor () -> Bool)?
    var onPerformDrop: (@MainActor ([URL], [String]) -> Bool)?
    private var trackingArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes(EdgeAppKitDropSupport.supportedTypes)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func dockTopLeftPoint(for sender: any NSDraggingInfo) -> CGPoint {
        let local = convert(sender.draggingLocation, from: nil)
        return isFlipped ? local : CGPoint(x: local.x, y: bounds.height - local.y)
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

    override func mouseEntered(with event: NSEvent) {
        onMouseEntered?()
    }

    override func mouseExited(with event: NSEvent) {
        onMouseExited?()
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard acceptsDropProvider?() == true,
              EdgeAppKitDropSupport.canAccept(sender.draggingPasteboard) else {
            return []
        }
        onDragHighlightChanged?(true)
        onDragLocationChanged?(dockTopLeftPoint(for: sender))
        return .copy
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard acceptsDropProvider?() == true,
              EdgeAppKitDropSupport.canAccept(sender.draggingPasteboard) else {
            return []
        }
        onDragHighlightChanged?(true)
        onDragLocationChanged?(dockTopLeftPoint(for: sender))
        return .copy
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        onDragLocationChanged?(nil)
        onDragHighlightChanged?(false)
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        onDragLocationChanged?(nil)
        onDragHighlightChanged?(false)
    }

    override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        onDragLocationChanged?(nil)
        onDragHighlightChanged?(false)
        super.concludeDragOperation(sender)
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        acceptsDropProvider?() == true && EdgeAppKitDropSupport.canAccept(sender.draggingPasteboard)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let pt = dockTopLeftPoint(for: sender)
        if onPerformTargetedAppDrop?(pt, sender.draggingPasteboard) == true {
            return true
        }
        onDragLocationChanged?(nil)
        onDragHighlightChanged?(false)
        let payload = EdgeAppKitDropSupport.extract(from: sender.draggingPasteboard)
        if !payload.urls.isEmpty || !payload.strings.isEmpty {
            return onPerformDrop?(payload.urls, payload.strings) ?? false
        }
        if EdgeAppDropPayloadExtractor.hasRawImageOrFilePromise(in: sender.draggingPasteboard) {
            return onEmptyAreaRawImageDrop?() ?? false
        }
        return false
    }
}
