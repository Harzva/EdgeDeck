import AppKit
import Combine
import EdgeDeckCore
import SwiftUI

private struct EdgeDropDestinationCoordinatorKey: EnvironmentKey {
    static let defaultValue: EdgeDropDestinationCoordinator? = nil
}

public extension EnvironmentValues {
    var edgeDropDestinationCoordinator: EdgeDropDestinationCoordinator? {
        get { self[EdgeDropDestinationCoordinatorKey.self] }
        set { self[EdgeDropDestinationCoordinatorKey.self] = newValue }
    }
}

@MainActor
public final class EdgeDrawerController: NSObject {
    public static let shared = EdgeDrawerController()
    public static let didRevealScreenshotsNotification = Notification.Name(
        "EdgeDrawerControllerDidRevealScreenshotsNotification"
    )
    public static let didRequestPasteClipboardNotification = Notification.Name(
        "EdgeDrawerControllerDidRequestPasteClipboardNotification"
    )
    public static let didEnterPanelNotification = Notification.Name(
        "EdgeDrawerControllerDidEnterPanelNotification"
    )

    private final class WeakVisibleDrawerBox {
        weak var controller: EdgeDrawerController?
        init(_ controller: EdgeDrawerController) {
            self.controller = controller
        }
    }

    private static var visibleControllersBySide: [EdgeDockSide: [WeakVisibleDrawerBox]] = [:]

    /// Returns true when any `EdgeDrawerController` on `side` is currently open/visible.
    /// Used by `EdgeImageDropArcController` so the screen-edge drop arc never overlaps an open drawer.
    public static func hasVisibleDrawer(on side: EdgeDockSide) -> Bool {
        guard var boxes = visibleControllersBySide[side] else { return false }
        boxes.removeAll { $0.controller == nil || $0.controller?.isVisible != true }
        if boxes.isEmpty {
            visibleControllersBySide.removeValue(forKey: side)
            return false
        }
        visibleControllersBySide[side] = boxes
        return true
    }

    private static func syncVisibleRegistration(for controller: EdgeDrawerController) {
        let controllerID = ObjectIdentifier(controller)
        for side in EdgeDockSide.allCases {
            guard var boxes = visibleControllersBySide[side] else { continue }
            boxes.removeAll { box in
                guard let existing = box.controller else { return true }
                return ObjectIdentifier(existing) == controllerID || !existing.isVisible
            }
            if boxes.isEmpty {
                visibleControllersBySide.removeValue(forKey: side)
            } else {
                visibleControllersBySide[side] = boxes
            }
        }
        guard controller.isVisible else { return }
        visibleControllersBySide[controller.effectiveSide, default: []].append(WeakVisibleDrawerBox(controller))
    }

    public let fixedSide: EdgeDockSide?
    @Published public internal(set) var isVisible: Bool = false {
        didSet {
            Self.syncVisibleRegistration(for: self)
        }
    }
    public internal(set) var currentDockSide: EdgeDockSide {
        didSet {
            if isVisible {
                Self.syncVisibleRegistration(for: self)
            }
        }
    }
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
    public internal(set) var stagingStore: EdgeStagingShelfStore
    public internal(set) var accountQuotaStore: EdgeAccountQuotaStore
    public let activeWebState = EdgePinnedWebWorkbenchState()
    public let appDropCoordinator = EdgeAppDropTargetCoordinator()
    public let dropDestinationCoordinator = EdgeDropDestinationCoordinator()
    public let perimeterVenomController: EdgePerimeterVenomController

    private let snapPreviewOverlay = EdgeSnapPreviewOverlay()
    var panel: EdgeDrawerPanel?
    var trackingContainer: EdgeDrawerTrackingContainerView?
    var dropCoordinatorView: DropCoordinatorView?
    private var hostingView: EdgeDropForwardingHostingView<AnyView>?

    private var preferences: EdgeDeckPreferences?
    private var extensionManager: EdgeExtensionManager?
    private var onOpenSearch: (@MainActor () -> Void)?
    private var onOpenWorkbench: (@MainActor (String?) -> Void)?
    private var onOpenHub: (@MainActor (EdgeHubSection) -> Void)?
    private var onScreenshotFolderChanged: (@MainActor () -> Void)?
    private var dockSideCancellable: AnyCancellable?
    private var sideConfigsCancellable: AnyCancellable?
    private var displayBindingCancellable: AnyCancellable?
    private var appearanceCancellable: AnyCancellable?
    private var skinCancellable: AnyCancellable?
    private var customSkinsCancellable: AnyCancellable?
    private var surfaceStyleCancellable: AnyCancellable?
    private var venomPrefsCancellable: AnyCancellable?
    private var venomTuningCancellable: AnyCancellable?
    private var dragLifecycleCancellable: AnyCancellable?
    private var screenObserver: NSObjectProtocol?

    private var keyDownMonitor: Any?
    private var globalClickMonitor: Any?
    private var dragReleaseLocalMonitor: Any?
    private var dragReleaseGlobalMonitor: Any?
    private var retractEngine = EdgeContinuityRetractEngine()
    private var retractSampleTimer: DispatchSourceTimer?
    private var activeSamplingMode: EdgeContinuityRetractEngine.SamplingMode = .off
    private var pasteboardSettleTask: Task<Void, Never>?
    private var menuBeginObserver: NSObjectProtocol?
    private var menuEndObserver: NSObjectProtocol?
    private var workspaceActivateObserver: NSObjectProtocol?
    private var auxiliaryRegistryToken: UUID?
    private var childWindowFirstSeenAt: [ObjectIdentifier: TimeInterval] = [:]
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
    var visualCheckWidgetLayoutOverride: EdgeWidgetLayoutMode?
    var visualCheckWidgetTabOverride: EdgeWidgetDeckTab?
    var visualCheckForcedRole: EdgeSideRole?
    var visualCheckInitialRailMode: EdgeWorkspaceRailInitialMode = .list
    var visualCheckPublicAIOnly: Bool = false
    public private(set) var requestedInitialRailMode: EdgeWorkspaceRailInitialMode = .list
    public private(set) var railInstanceNonce: Int = 0
    var cachedWebViewSnapshots: [EdgeDrawerCachedWebViewSnapshot] = []
    public private(set) var lastDropDestination: EdgeDropDestination? = nil
    private var lastDropNotice: String?
    private var dropNonce: Int = 0
    private var screenshotDropHighlightTask: Task<Void, Never>?

    public init(
        side: EdgeDockSide? = nil,
        systemPulseModel: SystemPulseModel = SystemPulseModel(),
        quickCaptureStore: QuickCaptureStore = .shared,
        pinnedStore: EdgePinnedDockStore = .shared,
        skinStore: EdgeSkinStore = .shared,
        screenshotStore: EdgeScreenshotShelfStore = .shared,
        stagingStore: EdgeStagingShelfStore = .shared,
        accountQuotaStore: EdgeAccountQuotaStore = .shared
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
        self.stagingStore = stagingStore
        self.accountQuotaStore = accountQuotaStore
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
                self.stagingStore.purgeThumbnailCache()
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
        visualCheckSurfaceStyleOverride = nil
        visualCheckWidgetLayoutOverride = nil
        visualCheckWidgetTabOverride = nil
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
            if initialRailMode == .screenshots {
                preferences.lastSelectedDockTabRaw = "screenshots"
            } else if initialRailMode == .projects {
                preferences.lastSelectedDockTabRaw = "projects"
            }
            if (initialRailMode == .screenshots || initialRailMode == .aiCollector) && activeWorkbenchItemID != nil {
                activeWebState.teardownForHibernation()
                activeWorkbenchItemID = nil
            }
        } else {
            // Preserve railInstanceNonce and user's persisted tab/scroll memory on normal reopen.
            requestedInitialRailMode = .list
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

        resetRetractEngineAndStopTimers()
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
        let startFrame = reduceMotion ? openFrame : safeClosedFrame(for: side, openFrame: openFrame)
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
        captureCurrentScrollOffset()
        resetRetractEngineAndStopTimers()
        perimeterVenomController.detach()
        focusCoordinator.resetForDrawerHide()
        appDropCoordinator.endDragSession()
        dropDestinationCoordinator.endDragSession()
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
        let exitFrame = reduceMotion ? panel.frame : safeClosedFrame(for: side, openFrame: panel.frame)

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
        dropDestinationCoordinator.endDragSession()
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
            resetRetractEngineAndStopTimers()
            installDragReleaseMonitors()
        } else {
            appDropCoordinator.endDragSession()
            dropDestinationCoordinator.endDragSession()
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

    private static let directPinOnlyFileExtensions: Set<String> = [
        "html",
        "htm",
        "webloc",
        "app",
    ]

    /// Returns `false` when the dragged payload is an HTML workbench, `.webloc`, or `.app` bundle
    /// meant to be pinned onto the Left Dock rather than relayed as an attachment into an AI app row.
    public static func shouldAllowTargetedAppDrop(urls: [URL]) -> Bool {
        for url in urls where url.isFileURL {
            let ext = url.pathExtension.lowercased()
            if directPinOnlyFileExtensions.contains(ext) {
                return false
            }
        }
        return true
    }

    private static func shouldAllowTargetedAppDrop(for pasteboard: NSPasteboard) -> Bool {
        let payload = EdgeAppKitDropSupport.extract(from: pasteboard)
        return shouldAllowTargetedAppDrop(urls: payload.urls)
    }

    public func notifyExternalPin(_ item: EdgePinnedItem) {
        pinnedStore.highlightTemporarily(item.id)
        perimeterVenomController.triggerWelcomePulse(normalizedArcPosition: 0.5, amplitudeScale: 0.85)
        switch item.resolvedGroup {
        case .webWorkbenches, .mediaMaterials:
            lastDropDestination = .workbench
            preferences?.lastSelectedDockTabRaw = EdgeDropDestination.workbench.dockTabRawValue
            dropDestinationCoordinator.recordCompletedDrop(destination: .workbench)
        case .files:
            lastDropDestination = .files
            preferences?.lastSelectedDockTabRaw = EdgeDropDestination.files.dockTabRawValue
            dropDestinationCoordinator.recordCompletedDrop(destination: .files)
        case .apps, .aiAgents, .cliAgents:
            lastDropDestination = nil
            preferences?.lastSelectedDockTabRaw = "apps"
        case .snippets:
            lastDropDestination = nil
            preferences?.lastSelectedDockTabRaw = "all"
        }
        if item.resolvedGroup == .mediaMaterials {
            lastDropNotice = "已收录至「自媒体素材」：\(item.title)"
        } else {
            lastDropNotice = "已固定「\(item.title)」"
        }
        dropNonce &+= 1
        if isVisible {
            updateRootView(forcedColorScheme: resolvedColorScheme(), paddedSnapshotBackdrop: false)
        }
    }

    @discardableResult
    public func handleExternalDrop(
        urls: [URL],
        strings: [String],
        destination: EdgeDropDestination? = nil
    ) -> Bool {
        appDropCoordinator.endDragSession()
        dropDestinationCoordinator.endDragSession()
        removeDragReleaseMonitors()
        isDropTargeted = false

        let side = effectiveSide
        let normalizedURLs = urls.map(Self.normalizeDroppedURL)
        let normalizedStrings = strings.map(Self.normalizeDroppedString)

        if destination == .staging {
            var staged: [EdgeStagingItem] = []
            let fileURLs = normalizedURLs.filter(\.isFileURL)
            if !fileURLs.isEmpty {
                let added = (try? stagingStore.stageFileURLs(fileURLs)) ?? []
                staged.append(contentsOf: added)
            }
            let webURLs = normalizedURLs.filter { !$0.isFileURL }
            for webURL in webURLs {
                if let item = try? stagingStore.stagePlainText(webURL.absoluteString, suggestedTitle: webURL.host) {
                    staged.append(item)
                }
            }
            if staged.isEmpty {
                for raw in normalizedStrings where !raw.isEmpty {
                    let lower = raw.lowercased()
                    if lower.hasPrefix("<!doctype html") || lower.hasPrefix("<html") {
                        if let item = try? stagingStore.stageHTMLString(raw) {
                            staged.append(item)
                        }
                    } else if let item = try? stagingStore.stagePlainText(raw) {
                        staged.append(item)
                    }
                }
            }
            if !staged.isEmpty {
                completeStagingDrop(staged: staged)
                return true
            }
            return false
        }

        let effectivePinDestination: EdgeDropDestination? = (destination == .staging || destination == .aiApp) ? nil : destination
        let pinned = pinnedStore.pin(
            droppedURLs: normalizedURLs,
            droppedStrings: normalizedStrings,
            side: side,
            destination: effectivePinDestination
        )
        if !pinned.isEmpty {
            if let first = pinned.first {
                pinnedStore.highlightTemporarily(first.id)
            }
            perimeterVenomController.triggerWelcomePulse(normalizedArcPosition: 0.5, amplitudeScale: 0.85)

            let resolvedLanding: EdgeDropDestination? = {
                if let effectivePinDestination, effectivePinDestination != .staging {
                    if effectivePinDestination == .files && pinned.allSatisfy({ $0.kind == .application }) {
                        return nil
                    }
                    return effectivePinDestination
                }
                guard let first = pinned.first else { return nil }
                switch first.resolvedGroup {
                case .webWorkbenches, .mediaMaterials:
                    return .workbench
                case .files:
                    return .files
                case .apps, .aiAgents, .cliAgents, .snippets:
                    return nil
                }
            }()

            lastDropDestination = resolvedLanding
            if let resolvedLanding {
                preferences?.lastSelectedDockTabRaw = resolvedLanding.dockTabRawValue
                dropDestinationCoordinator.recordCompletedDrop(destination: resolvedLanding)
            } else if pinned.allSatisfy({ $0.kind == .application || $0.kind == .cliAgent }) {
                preferences?.lastSelectedDockTabRaw = "apps"
            }

            if pinned.count == 1, let first = pinned.first {
                if first.resolvedGroup == .mediaMaterials {
                    lastDropNotice = "已收录至「自媒体素材」：\(first.title)"
                } else if resolvedLanding == .files {
                    lastDropNotice = "已存入文件 · \(first.title)"
                } else if resolvedLanding == .workbench {
                    lastDropNotice = "已固定到工作台 · \(first.title)"
                } else {
                    lastDropNotice = "已固定「\(first.title)」"
                }
            } else if resolvedLanding == .files {
                lastDropNotice = "已存入 \(pinned.count) 项到文件"
            } else if resolvedLanding == .workbench {
                lastDropNotice = "已固定 \(pinned.count) 项到工作台"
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

    private func completeStagingDrop(staged: [EdgeStagingItem]) {
        guard let newest = staged.first else { return }
        if stagingStore.filterMode == .imagesOnly && staged.contains(where: { !$0.isImage }) {
            stagingStore.filterMode = .all
        }
        stagingStore.highlightedItemID = newest.id
        preferences?.lastSelectedDockTabRaw = EdgeDropDestination.staging.dockTabRawValue
        lastDropDestination = .staging
        dropDestinationCoordinator.recordCompletedDrop(destination: .staging)
        perimeterVenomController.triggerWelcomePulse(normalizedArcPosition: 0.5, amplitudeScale: 0.85)
        if staged.count == 1 {
            lastDropNotice = newest.isImporting
                ? "正在导入至中转架 · \(newest.filename)…"
                : "已暂存至中转架 · \(newest.filename)"
        } else {
            lastDropNotice = "已暂存 \(staged.count) 项至中转架"
        }
        dropNonce &+= 1
        NotificationCenter.default.post(
            name: Self.didRevealScreenshotsNotification,
            object: self,
            userInfo: ["stagedItemID": newest.id.uuidString]
        )
        if isVisible {
            updateRootView(forcedColorScheme: resolvedColorScheme(), paddedSnapshotBackdrop: false)
        }
    }

    private func availableAIAgentTargets() -> [EdgeAppDropTargetDescriptor] {
        let items = pinnedStore.items(for: effectiveSide)
        var targets: [EdgeAppDropTargetDescriptor] = []
        for item in items where item.kind == .application && pinnedStore.isTargetAvailable(item) {
            if let descriptor = EdgeAppDropTargetDescriptor(pinnedItem: item) {
                targets.append(descriptor)
            }
        }
        return targets
    }

    private func hasAvailableAIAgentTarget() -> Bool {
        !availableAIAgentTargets().isEmpty
    }

    private func bestAvailableAIAgentTarget() -> EdgeAppDropTargetDescriptor? {
        let targets = availableAIAgentTargets()
        guard !targets.isEmpty else { return nil }
        let monitor = EdgeRunningAppsMonitor.shared
        // Prefer running AI chat/agent apps first, then any AI chat/agent app, then any running app.
        if let runningAI = targets.first(where: { target in
            let cat = EdgeAppDropStrategyResolver.classifyApp(
                appName: target.appName,
                bundleIdentifier: target.bundleIdentifier,
                appPath: target.appPath
            )
            return cat == .chatOrAIAgent && monitor.isRunning(appPath: target.appPath, bundleIdentifier: target.bundleIdentifier)
        }) {
            return runningAI
        }
        if let anyAI = targets.first(where: { target in
            EdgeAppDropStrategyResolver.classifyApp(
                appName: target.appName,
                bundleIdentifier: target.bundleIdentifier,
                appPath: target.appPath
            ) == .chatOrAIAgent
        }) {
            return anyAI
        }
        if let runningAny = targets.first(where: { monitor.isRunning(appPath: $0.appPath, bundleIdentifier: $0.bundleIdentifier) }) {
            return runningAny
        }
        return targets.first
    }

    private func deliverPasteboard(_ pasteboard: NSPasteboard, to target: EdgeAppDropTargetDescriptor) -> Bool {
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

    private func isInternalOrOutboundDragActive() -> Bool {
        EdgeScreenshotInternalDragState.shared.clearIfStale()
        EdgeOutboundDragState.shared.clearIfStale()
        return EdgeScreenshotInternalDragState.shared.isDragging || EdgeOutboundDragState.shared.isDragging
    }

    private func handleDragEntered(at point: CGPoint, pasteboard: NSPasteboard) {
        guard !isInternalOrOutboundDragActive() else {
            handleDragEndedOrExited()
            return
        }
        setDropTargeted(true)
        let descriptor = EdgeDropPayloadDescriptor.fromPasteboard(
            pasteboard,
            hasAIAgentTargets: hasAvailableAIAgentTarget()
        )
        dropDestinationCoordinator.beginDrag(payload: descriptor)
        updateDragCoordinators(at: point, pasteboard: pasteboard)
    }

    private func handleDragUpdated(at point: CGPoint, pasteboard: NSPasteboard) {
        guard !isInternalOrOutboundDragActive() else {
            handleDragEndedOrExited()
            return
        }
        setDropTargeted(true)
        if !dropDestinationCoordinator.isDraggingOverDock {
            let descriptor = EdgeDropPayloadDescriptor.fromPasteboard(
                pasteboard,
                hasAIAgentTargets: hasAvailableAIAgentTarget()
            )
            dropDestinationCoordinator.beginDrag(payload: descriptor)
        }
        updateDragCoordinators(at: point, pasteboard: pasteboard)
    }

    private func updateDragCoordinators(at point: CGPoint, pasteboard: NSPasteboard) {
        _ = dropDestinationCoordinator.updateDragLocation(point)
        let allowAppDrop = !dropDestinationCoordinator.isHoveringChooserStrip
            && dropDestinationCoordinator.selectedDestination == nil
            && Self.shouldAllowTargetedAppDrop(for: pasteboard)
        if allowAppDrop {
            _ = appDropCoordinator.updateDragLocation(point)
        } else {
            appDropCoordinator.endDragSession()
        }
    }

    private func handleDragEndedOrExited() {
        dropDestinationCoordinator.endDragSession()
        appDropCoordinator.endDragSession()
        setDropTargeted(false)
    }

    @discardableResult
    public func handlePerformPasteboardDrop(at point: CGPoint, pasteboard: NSPasteboard) -> Bool {
        guard !isInternalOrOutboundDragActive() else {
            handleDragEndedOrExited()
            return false
        }
        _ = dropDestinationCoordinator.updateDragLocation(point)
        let explicitSelection = dropDestinationCoordinator.selectedDestination
        let hoveringChooser = dropDestinationCoordinator.isHoveringChooserStrip
        let effective = dropDestinationCoordinator.effectiveDestination

        // Direct drop onto a specific pinned AI app row when not targeting an override slot.
        if explicitSelection == nil
            && !hoveringChooser
            && Self.shouldAllowTargetedAppDrop(for: pasteboard)
            && performTargetedAppDrop(at: point, pasteboard: pasteboard) {
            dropDestinationCoordinator.endDragSession()
            return true
        }

        dropDestinationCoordinator.endDragSession()
        appDropCoordinator.endDragSession()
        removeDragReleaseMonitors()
        isDropTargeted = false

        // Explicit `[🤖 直传 AI]` override slot -> deliver to hovered or best available AI app target.
        if effective == .aiApp {
            if let target = appDropCoordinator.target(at: point) ?? bestAvailableAIAgentTarget() {
                dropDestinationCoordinator.recordCompletedDrop(destination: .aiApp)
                return deliverPasteboard(pasteboard, to: target)
            }
            // No available AI target -> safely fall back to Staging Shelf instead of dropping on the floor.
        }

        // Explicit `[📌 固定工作台]` or `[📁 存入文件]` override slots.
        if effective == .workbench || effective == .files {
            if let receivers = pasteboard.readObjects(
                forClasses: [NSFilePromiseReceiver.self],
                options: nil
            ) as? [NSFilePromiseReceiver],
               !receivers.isEmpty {
                return EdgeAppDropPayloadExtractor.extractFromDraggingPasteboard(pasteboard) { [weak self] payload in
                    guard let self else { return }
                    let combinedURLs = payload.fileURLs + payload.webURLs
                    if !combinedURLs.isEmpty || !payload.strings.isEmpty {
                        _ = self.handleExternalDrop(
                            urls: combinedURLs,
                            strings: payload.strings,
                            destination: effective
                        )
                    }
                }
            }
            let payload = EdgeAppKitDropSupport.extract(from: pasteboard)
            if !payload.urls.isEmpty || !payload.strings.isEmpty {
                return handleExternalDrop(urls: payload.urls, strings: payload.strings, destination: effective)
            }
            // Fall through to staging for raw images / raw HTML without URLs.
        }

        // Default safe drop (80%+ main canvas): universal 3-tier Staging Shelf（「中转架」）.
        // Invoked synchronously inside `performDragOperation(_:)` so `NSFilePromiseReceiver` succeeds reliably.
        let staged = stagingStore.stagePasteboard(pasteboard)
        if !staged.isEmpty {
            completeStagingDrop(staged: staged)
            return true
        }
        return false
    }

    private func performTargetedAppDrop(at dockTopLeftPoint: CGPoint, pasteboard: NSPasteboard) -> Bool {
        guard resolvedRole(for: effectiveSide) == .workspaceDock else { return false }
        guard Self.shouldAllowTargetedAppDrop(for: pasteboard) else { return false }
        guard let target = appDropCoordinator.target(at: dockTopLeftPoint) else {
            return false
        }
        appDropCoordinator.endDragSession()
        removeDragReleaseMonitors()
        isDropTargeted = false
        return deliverPasteboard(pasteboard, to: target)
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

    /// Captures the primary vertical `NSScrollView` offset inside the workspace dock and persists it
    /// for the active tab before hiding or releasing the offscreen hosting view.
    public func captureCurrentScrollOffset() {
        guard let preferences,
              let hostingView,
              resolvedRole(for: effectiveSide) == .workspaceDock,
              activeWorkbenchItemID == nil else {
            return
        }
        guard let primaryScrollView = Self.findPrimaryVerticalScrollView(in: hostingView) else {
            return
        }
        let contentView = primaryScrollView.contentView
        let rawY: CGFloat
        if contentView.isFlipped {
            rawY = contentView.bounds.origin.y
        } else if let documentView = primaryScrollView.documentView {
            rawY = max(0, documentView.bounds.height - contentView.bounds.height - contentView.bounds.origin.y)
        } else {
            rawY = contentView.bounds.origin.y
        }
        preferences.setDockScrollOffset(Double(max(0, rawY)), forTab: preferences.lastSelectedDockTabRaw)
    }

    private static func findPrimaryVerticalScrollView(in root: NSView) -> NSScrollView? {
        var best: NSScrollView?
        var bestHeight: CGFloat = 0

        func traverse(_ view: NSView) {
            if let scrollView = view as? NSScrollView,
               let doc = scrollView.documentView {
                let clipHeight = scrollView.contentView.bounds.height
                if doc.bounds.height > clipHeight + 2 && clipHeight > bestHeight {
                    best = scrollView
                    bestHeight = clipHeight
                }
            }
            for subview in view.subviews {
                traverse(subview)
            }
        }

        traverse(root)
        return best
    }

    /// Releases offscreen SwiftUI `NSHostingView` and CoreAnimation layer backing stores while hidden.
    /// `show()` automatically recreates `hostingView` via `updateRootView(...)` on the next reveal.
    func releaseHiddenHostingViewIfEligible() {
        guard !isVisible, !isVisualCheckMode, activeWorkbenchItemID == nil else { return }
        captureCurrentScrollOffset()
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
        resetRetractEngineAndStopTimers()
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
        displayBindingCancellable?.cancel()
        appearanceCancellable?.cancel()
        skinCancellable?.cancel()
        customSkinsCancellable?.cancel()
        surfaceStyleCancellable?.cancel()
        venomPrefsCancellable?.cancel()
        venomTuningCancellable?.cancel()
        dragLifecycleCancellable?.cancel()

        displayBindingCancellable = preferences.$displayBindings
            .map { [weak self] bindings in
                bindings[(self?.effectiveSide ?? .right).rawValue]
            }
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in self?.realignForDisplayTopology() }
            }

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
            .combineLatest(preferences.$triEdgeSkinLinkingEnabled)
            .dropFirst()
            .removeDuplicates { $0 == $1 }
            .sink { [weak self] _, _ in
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

        dragLifecycleCancellable = EdgeScreenshotInternalDragState.shared.$isDragging
            .combineLatest(EdgeOutboundDragState.shared.$isDragging)
            .dropFirst()
            .removeDuplicates { $0 == $1 }
            .sink { [weak self] internalDragging, outboundDragging in
                guard !internalDragging, !outboundDragging else { return }
                Task { @MainActor [weak self] in
                    guard let self,
                          self.isVisible,
                          !self.isMouseInside,
                          !self.isCurrentSidePinned() else {
                        return
                    }
                    self.stepRetractEngine(event: .surfaceExited(NSEvent.mouseLocation))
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
        if preferences.appearanceMode == .system, preferences.edgeSkinOverrides[effectiveSide.rawValue] == nil {
            return nil
        }
        let override = preferences.edgeSkinOverrides[effectiveSide.rawValue]
            .flatMap { skinStore.skin(for: $0) == nil ? nil : $0 }
        let sideSkinID = override ?? skinStore.resolvedSkinID(
            for: effectiveSide,
            baseSkinID: preferences.activeSkinID,
            triEdgeLinkingEnabled: preferences.triEdgeSkinLinkingEnabled
        )
        return skinStore.skin(for: sideSkinID)
            ?? EdgeSkinPresets.preset(id: sideSkinID)
            ?? EdgeSkinPresets.preset(forLegacyAppearance: preferences.appearanceMode)
    }

    public func resolvedAppearance() -> NSAppearance? {
        if isVisualCheckMode {
            return visualCheckAppearance
        }
        if preferences?.appearanceMode == .system, preferences?.edgeSkinOverrides[effectiveSide.rawValue] == nil {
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

    /// Do not discard an open embedded workbench or interrupt a drag.
    var canExchangeVerticalRole: Bool {
        activeWorkbenchItemID == nil && !isDragging && !isDropTargeted && !isInternalOrOutboundDragActive()
    }

    func prepareVerticalRoleExchange() {
        captureCurrentScrollOffset()
        requestedInitialRailMode = .list
        railInstanceNonce &+= 1
        focusCoordinator.resetForDrawerHide()
        appDropCoordinator.endDragSession()
        dropDestinationCoordinator.endDragSession()
        resetRetractEngineAndStopTimers()
    }

    func finishVerticalRoleExchange() {
        guard !isVisualCheckMode, isVisible else { return }
        animationGeneration += 1
        perimeterVenomController.detach()
        realignPanelFrame(animated: false)
        panel?.alphaValue = 1
        updateRootView(forcedColorScheme: resolvedColorScheme(), paddedSnapshotBackdrop: false)
        attachOrSyncPerimeterVenom(welcomePulse: false)
        resetRetractEngineAndStopTimers()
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
        guard EdgeDisplayTopologyManager.shared.placement(for: effectiveSide, preferences: preferences)?.hasSharedBoundary != true else { return false }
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

        let dropCoordinator = DropCoordinatorView(frame: container.bounds)
        dropCoordinator.autoresizingMask = [.width, .height]
        dropCoordinator.acceptsDropProvider = { [weak self] in
            guard let self else { return false }
            return self.resolvedRole(for: self.effectiveSide) == .workspaceDock
                && !self.isInternalOrOutboundDragActive()
        }
        dropCoordinator.onDragEntered = { [weak self] point, pasteboard in
            self?.handleDragEntered(at: point, pasteboard: pasteboard)
        }
        dropCoordinator.onDragUpdated = { [weak self] point, pasteboard in
            self?.handleDragUpdated(at: point, pasteboard: pasteboard)
        }
        dropCoordinator.onDragEndedOrExited = { [weak self] in
            self?.handleDragEndedOrExited()
        }
        dropCoordinator.onPerformPasteboardDrop = { [weak self] point, pasteboard in
            self?.handlePerformPasteboardDrop(at: point, pasteboard: pasteboard) ?? false
        }
        container.dropCoordinator = dropCoordinator
        container.addSubview(dropCoordinator)
        created.contentView = container

        self.panel = created
        self.trackingContainer = container
        self.dropCoordinatorView = dropCoordinator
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
                stagingStore: stagingStore,
                skinStore: skinStore,
                extensionManager: extensionManager,
                accountQuotaStore: accountQuotaStore,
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
                        self.resetRetractEngineAndStopTimers()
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
                side: side,
                forcedLayoutMode: isVisualCheckMode ? visualCheckWidgetLayoutOverride : nil,
                forcedDeckTab: isVisualCheckMode ? visualCheckWidgetTabOverride : nil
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
            .environment(\.edgeDropDestinationCoordinator, dropDestinationCoordinator)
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
            hostingView.dropCoordinator = dropCoordinatorView
            hostingView.registerForDraggedTypes(EdgeAppKitDropSupport.supportedTypes)
            if let dropCoordinatorView, dropCoordinatorView.superview === container {
                container.addSubview(dropCoordinatorView, positioned: .above, relativeTo: hostingView)
            }
        } else {
            let host = EdgeDropForwardingHostingView(rootView: root)
            host.frame = container.bounds
            host.autoresizingMask = [.width, .height]
            host.dropCoordinator = dropCoordinatorView
            if let dropCoordinatorView, dropCoordinatorView.superview === container {
                container.addSubview(host, positioned: .below, relativeTo: dropCoordinatorView)
            } else {
                container.addSubview(host)
            }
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

    // MARK: - SMKH Zero-TCC Anti-Retraction Engine & Dismiss Monitors

    private func stopRetractTimers() {
        retractSampleTimer?.cancel()
        retractSampleTimer = nil
        activeSamplingMode = .off
        pasteboardSettleTask?.cancel()
        pasteboardSettleTask = nil
    }

    private func resetRetractEngineAndStopTimers() {
        stopRetractTimers()
        childWindowFirstSeenAt.removeAll()
        retractEngine.resetForPresentation()
    }

    private func handleMouseEntered() {
        if isDropTargeted && NSEvent.pressedMouseButtons == 0 {
            clearDragDropHighlight()
        }
        isMouseInside = true
        if resolvedRole(for: effectiveSide) == .workspaceDock {
            NotificationCenter.default.post(
                name: Self.didEnterPanelNotification,
                object: self,
                userInfo: ["side": effectiveSide.rawValue]
            )
        }
        stepRetractEngine(event: .surfaceEntered(NSEvent.mouseLocation))
    }

    private func handleMouseExited() {
        if isDropTargeted && NSEvent.pressedMouseButtons == 0 {
            clearDragDropHighlight()
        }
        isMouseInside = false
        guard !isInternalOrOutboundDragActive() else { return }
        stepRetractEngine(event: .surfaceExited(NSEvent.mouseLocation))
    }

    private func buildRetractTopology(now: TimeInterval) -> EdgeContinuityRetractEngine.Topology {
        guard let panel else {
            return EdgeContinuityRetractEngine.Topology(dockSide: effectiveSide, panelFrame: .zero)
        }

        let trackedSnapshots = EdgeAuxiliarySurfaceRegistry.shared.activeSurfaces(for: panel)
        var seenWindowIDs: Set<ObjectIdentifier> = []
        var activeChildIDs: Set<ObjectIdentifier> = []
        var auxiliaryFrames: [CGRect] = []
        var hasNewborn = false
        var supportsCopyRoundTrip = panel.isKeyWindow && (panel.firstResponder is NSTextView)
        var isInsideTrackedAux = false

        for snapshot in trackedSnapshots {
            let winID = ObjectIdentifier(snapshot.window)
            guard seenWindowIDs.insert(winID).inserted else { continue }
            activeChildIDs.insert(winID)

            let firstSeen = childWindowFirstSeenAt[winID] ?? snapshot.createdAt
            childWindowFirstSeenAt[winID] = firstSeen
            let frame = snapshot.frame
            if (now - firstSeen) < 0.15 || frame.width < 10 || frame.height < 10 {
                hasNewborn = true
            }
            if frame.width >= 10 && frame.height >= 10 {
                auxiliaryFrames.append(frame)
            }
            if snapshot.supportsCopyRoundTrip || (snapshot.window.firstResponder is NSTextView) {
                supportsCopyRoundTrip = true
            }
            if snapshot.isPointerInside {
                isInsideTrackedAux = true
            }
        }

        for child in panel.childWindows ?? [] {
            guard child !== panel,
                  child.isVisible,
                  child.alphaValue > 0.01,
                  !child.ignoresMouseEvents,
                  child.parent === panel || child.sheetParent === panel else {
                continue
            }
            let winID = ObjectIdentifier(child)
            guard seenWindowIDs.insert(winID).inserted else { continue }
            activeChildIDs.insert(winID)

            let firstSeen: TimeInterval
            if let existing = childWindowFirstSeenAt[winID] {
                firstSeen = existing
            } else {
                firstSeen = now
                childWindowFirstSeenAt[winID] = now
            }
            let frame = child.frame
            if (now - firstSeen) < 0.15 || frame.width < 10 || frame.height < 10 {
                hasNewborn = true
            }
            if frame.width >= 10 && frame.height >= 10 {
                auxiliaryFrames.append(frame)
            }
            if child.firstResponder is NSTextView {
                supportsCopyRoundTrip = true
            }
        }

        childWindowFirstSeenAt = childWindowFirstSeenAt.filter { activeChildIDs.contains($0.key) }

        let side = effectiveSide
        let hasAdjacentScreen = hasAdjacentScreenAtDockEdge(panel: panel, side: side)
        let hasModalSheet = panel.attachedSheet != nil || NSApp.modalWindow != nil

        return EdgeContinuityRetractEngine.Topology(
            dockSide: side,
            panelFrame: panel.frame,
            auxiliaryFrames: auxiliaryFrames,
            isInsideTrackedView: isMouseInside || isInsideTrackedAux,
            hasAdjacentScreenAtDockEdge: hasAdjacentScreen,
            hasNewbornAuxiliarySurface: hasNewborn,
            hasModalSheet: hasModalSheet,
            supportsCopyRoundTrip: supportsCopyRoundTrip
        )
    }

    private func hasAdjacentScreenAtDockEdge(panel: NSPanel, side: EdgeDockSide) -> Bool {
        EdgeDisplayTopologyManager.shared.placement(for: side, preferences: preferences)?.hasSharedBoundary ?? false
    }

    private func stepRetractEngine(event: EdgeContinuityRetractEngine.Event) {
        guard isVisible,
              !isVisualCheckMode,
              !isDragging,
              !isInternalOrOutboundDragActive(),
              !isDropTargeted,
              !isCurrentSidePinned(),
              panel != nil else {
            stopRetractTimers()
            return
        }

        let now = ProcessInfo.processInfo.systemUptime
        let topology = buildRetractTopology(now: now)
        let input = EdgeContinuityRetractEngine.Input(
            timestamp: now,
            event: event,
            topology: topology,
            pasteboardChangeCount: NSPasteboard.general.changeCount
        )
        let decision = retractEngine.step(input)

        if case .retractNow = decision.action {
            stopRetractTimers()
            self.hide()
            return
        }

        updateRetractSamplingTimer(mode: decision.sampling)

        if let settleMs = decision.schedulePasteboardCheckAfterMs {
            pasteboardSettleTask?.cancel()
            pasteboardSettleTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(settleMs) * 1_000_000)
                guard !Task.isCancelled, let self else { return }
                self.stepRetractEngine(event: .pasteboardSettleCheck)
            }
        }
    }

    private func updateRetractSamplingTimer(mode: EdgeContinuityRetractEngine.SamplingMode) {
        if mode == .off {
            retractSampleTimer?.cancel()
            retractSampleTimer = nil
            activeSamplingMode = .off
            return
        }
        if activeSamplingMode == mode, retractSampleTimer != nil {
            return
        }

        retractSampleTimer?.cancel()
        activeSamplingMode = mode

        let interval: DispatchTimeInterval
        let leeway: DispatchTimeInterval
        switch mode {
        case .kinematic30Hz:
            interval = .milliseconds(33)
            leeway = .milliseconds(8)
        case .roundTrip4Hz:
            interval = .milliseconds(250)
            leeway = .milliseconds(50)
        case .off:
            return
        }

        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + interval, repeating: interval, leeway: leeway)
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isVisible else { return }
                self.stepRetractEngine(event: .pointerSample(NSEvent.mouseLocation))
            }
        }
        retractSampleTimer = timer
        timer.resume()
    }

    private func installDismissMonitors() {
        removeDismissMonitors()

        if let panel {
            auxiliaryRegistryToken = EdgeAuxiliarySurfaceRegistry.shared.registerListener(for: panel) { [weak self] event in
                guard let self, self.isVisible else { return }
                switch event {
                case .entered(let point):
                    self.stepRetractEngine(event: .surfaceEntered(point))
                case .exited(let point):
                    self.stepRetractEngine(event: .surfaceExited(point))
                case .changed:
                    if !self.isMouseInside {
                        self.stepRetractEngine(event: .pointerSample(NSEvent.mouseLocation))
                    }
                }
            }
        }

        keyDownMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { // Escape
                Task { @MainActor in
                    guard let self, self.isVisible else { return }
                    if self.panel?.isKeyWindow == true || self.fixedSide == nil {
                        if self.resolvedRole(for: self.effectiveSide) == .widgetDeck,
                           self.focusCoordinator.handleEscapeKey() {
                            return
                        }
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
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.stepRetractEngine(event: .externalMouseDown(NSEvent.mouseLocation))
            }
        }

        menuBeginObserver = NotificationCenter.default.addObserver(
            forName: NSMenu.didBeginTrackingNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isVisible, !self.isCurrentSidePinned() else { return }
                self.stepRetractEngine(event: .menuTrackingChanged(active: true, cursor: NSEvent.mouseLocation))
            }
        }

        menuEndObserver = NotificationCenter.default.addObserver(
            forName: NSMenu.didEndTrackingNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isVisible else { return }
                let cursor = NSEvent.mouseLocation
                self.isMouseInside = self.panel?.frame.contains(cursor) ?? false
                self.stepRetractEngine(event: .menuTrackingChanged(active: false, cursor: cursor))
            }
        }

        workspaceActivateObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let bundleID = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            Task { @MainActor [weak self] in
                guard let self,
                      self.isVisible,
                      bundleID != Bundle.main.bundleIdentifier else {
                    return
                }
                self.stepRetractEngine(event: .externalAppActivated(bundleID: bundleID))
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
        stopRetractTimers()
        if let auxiliaryRegistryToken {
            EdgeAuxiliarySurfaceRegistry.shared.unregisterListener(token: auxiliaryRegistryToken)
            self.auxiliaryRegistryToken = nil
        }
        if let keyDownMonitor {
            NSEvent.removeMonitor(keyDownMonitor)
            self.keyDownMonitor = nil
        }
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
            self.globalClickMonitor = nil
        }
        if let menuBeginObserver {
            NotificationCenter.default.removeObserver(menuBeginObserver)
            self.menuBeginObserver = nil
        }
        if let menuEndObserver {
            NotificationCenter.default.removeObserver(menuEndObserver)
            self.menuEndObserver = nil
        }
        if let workspaceActivateObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(workspaceActivateObserver)
            self.workspaceActivateObserver = nil
        }
    }

    private func installScreenObserver() {
        removeScreenObserver()
        screenObserver = NotificationCenter.default.addObserver(
            forName: EdgeDisplayTopologyManager.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.realignForDisplayTopology()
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
        EdgeDisplayTopologyManager.shared.placement(for: effectiveSide, preferences: preferences)?.display.visibleFrame
            ?? CGRect(x: 0, y: 0, width: 1440, height: 875)
    }

    /// Do not animate a closed window into the neighboring monitor. A manual
    /// interior binding uses a local fade rather than a cross-monitor slide.
    private func safeClosedFrame(for side: EdgeDockSide, openFrame: CGRect) -> CGRect {
        let manager = EdgeDisplayTopologyManager.shared
        let closed = EdgePanelGeometry.closedFrame(for: side, openFrame: openFrame)
        guard let placement = manager.placement(for: side, preferences: preferences) else { return openFrame }
        if placement.hasSharedBoundary || manager.topology.intersectsOtherDisplay(
            openFrame.union(closed), excluding: placement.display.id
        ) { return openFrame }
        return closed
    }

    private func realignForDisplayTopology() {
        guard isVisible, !isVisualCheckMode, let panel else { return }
        // Cancel stale completion callbacks and relocate atomically; never
        // animate a pinned drawer across multiple physical monitors.
        animationGeneration += 1
        perimeterVenomController.detach()
        resetRetractEngineAndStopTimers()
        snapPreviewOverlay.hide()
        if EdgeDisplayTopologyManager.shared.placement(for: effectiveSide, preferences: preferences) == nil {
            hide()
            return
        }
        realignPanelFrame(animated: false)
        panel.alphaValue = 1
        attachOrSyncPerimeterVenom(welcomePulse: false)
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
        let promiseTypes = NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }
        let extras: [NSPasteboard.PasteboardType] = promiseTypes + [
            .URL,
            .fileURL,
            .string,
            .html,
            .png,
            .tiff,
            legacyFilenamesType,
            NSPasteboard.PasteboardType("public.file-url"),
            NSPasteboard.PasteboardType("public.url"),
            NSPasteboard.PasteboardType("public.url-name"),
            NSPasteboard.PasteboardType("public.utf8-plain-text"),
            NSPasteboard.PasteboardType("public.plain-text"),
            NSPasteboard.PasteboardType("public.html"),
            EdgePasteboardDropExtractor.publicJPEGType,
            EdgePasteboardDropExtractor.publicHEICType,
            EdgePasteboardDropExtractor.webpType,
            EdgePasteboardDropExtractor.gifType,
            EdgePasteboardDropExtractor.publicImageType,
            EdgePasteboardDropExtractor.webURLsWithTitlesType,
        ]
        for type in extras where !types.contains(type) {
            types.append(type)
        }
        return types
    }

    static func canAccept(_ pasteboard: NSPasteboard) -> Bool {
        EdgePasteboardDropExtractor.canAccept(pasteboard)
            || EdgeAppDropPayloadExtractor.hasRawImageOrFilePromise(in: pasteboard)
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

/// Single window-level AppKit `NSDraggingDestination` coordinator for the Left Dock.
/// - Outside active drag sessions, `hitTest(_:)` returns `nil` so clicks, scrolls, text fields,
///   context menus, and outbound `DragSourceView` drags pass through to SwiftUI completely untouched.
/// - Handles all 3-tier inbound drags uniformly (`NSFilePromiseReceiver` -> `public.file-url` -> raw image/HTML/text).
@MainActor
public final class DropCoordinatorView: NSView {
    public var acceptsDropProvider: (@MainActor () -> Bool)?
    public var onDragEntered: (@MainActor (CGPoint, NSPasteboard) -> Void)?
    public var onDragUpdated: (@MainActor (CGPoint, NSPasteboard) -> Void)?
    public var onDragEndedOrExited: (@MainActor () -> Void)?
    public var onPerformPasteboardDrop: (@MainActor (CGPoint, NSPasteboard) -> Bool)?

    public private(set) var isActiveDragSession: Bool = false

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes(EdgeAppKitDropSupport.supportedTypes)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Pass-through outside active drag sessions so SwiftUI receives 100% of normal mouse & scroll events.
    public override func hitTest(_ point: NSPoint) -> NSView? {
        guard isActiveDragSession else { return nil }
        return super.hitTest(point)
    }

    private func dockTopLeftPoint(for sender: any NSDraggingInfo) -> CGPoint {
        let local = convert(sender.draggingLocation, from: nil)
        return isFlipped ? local : CGPoint(x: local.x, y: bounds.height - local.y)
    }

    internal func shouldInterceptDrag(pasteboard: NSPasteboard) -> Bool {
        acceptsDropProvider?() == true && EdgeAppKitDropSupport.canAccept(pasteboard)
    }

    public override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard shouldInterceptDrag(pasteboard: sender.draggingPasteboard) else {
            isActiveDragSession = false
            return []
        }
        isActiveDragSession = true
        onDragEntered?(dockTopLeftPoint(for: sender), sender.draggingPasteboard)
        return .copy
    }

    public override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard shouldInterceptDrag(pasteboard: sender.draggingPasteboard) else {
            if isActiveDragSession {
                isActiveDragSession = false
                onDragEndedOrExited?()
            }
            return []
        }
        isActiveDragSession = true
        onDragUpdated?(dockTopLeftPoint(for: sender), sender.draggingPasteboard)
        return .copy
    }

    public override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        if isActiveDragSession {
            isActiveDragSession = false
            onDragEndedOrExited?()
        }
    }

    public override func draggingEnded(_ sender: any NSDraggingInfo) {
        if isActiveDragSession {
            isActiveDragSession = false
            onDragEndedOrExited?()
        }
    }

    public override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        if isActiveDragSession {
            isActiveDragSession = false
            onDragEndedOrExited?()
        }
        super.concludeDragOperation(sender)
    }

    public override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        shouldInterceptDrag(pasteboard: sender.draggingPasteboard)
    }

    public override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard shouldInterceptDrag(pasteboard: sender.draggingPasteboard) else {
            isActiveDragSession = false
            return false
        }
        isActiveDragSession = false
        return onPerformPasteboardDrop?(dockTopLeftPoint(for: sender), sender.draggingPasteboard) ?? false
    }
}

@MainActor
private final class EdgeDropForwardingHostingView<Content: View>: NSHostingView<Content> {
    weak var dropCoordinator: DropCoordinatorView?

    required init(rootView: Content) {
        super.init(rootView: rootView)
        registerForDraggedTypes(EdgeAppKitDropSupport.supportedTypes)
    }

    @available(*, unavailable)
    @MainActor required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if let coordinator = dropCoordinator, coordinator.shouldInterceptDrag(pasteboard: sender.draggingPasteboard) {
            return coordinator.draggingEntered(sender)
        }
        return super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if let coordinator = dropCoordinator, coordinator.shouldInterceptDrag(pasteboard: sender.draggingPasteboard) {
            return coordinator.draggingUpdated(sender)
        }
        return super.draggingUpdated(sender)
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        if let coordinator = dropCoordinator, coordinator.isActiveDragSession {
            coordinator.draggingExited(sender)
            return
        }
        super.draggingExited(sender)
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        if let coordinator = dropCoordinator, coordinator.isActiveDragSession {
            coordinator.draggingEnded(sender)
            return
        }
        super.draggingEnded(sender)
    }

    override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        if let coordinator = dropCoordinator, coordinator.isActiveDragSession {
            coordinator.concludeDragOperation(sender)
            return
        }
        super.concludeDragOperation(sender)
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        if let coordinator = dropCoordinator, coordinator.shouldInterceptDrag(pasteboard: sender.draggingPasteboard) {
            return coordinator.prepareForDragOperation(sender)
        }
        return super.prepareForDragOperation(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        if let coordinator = dropCoordinator, coordinator.shouldInterceptDrag(pasteboard: sender.draggingPasteboard) {
            return coordinator.performDragOperation(sender)
        }
        return super.performDragOperation(sender)
    }
}

@MainActor
final class EdgeDrawerTrackingContainerView: NSView {
    var onMouseEntered: (@MainActor () -> Void)?
    var onMouseExited: (@MainActor () -> Void)?
    weak var dropCoordinator: DropCoordinatorView?
    private var trackingArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes(EdgeAppKitDropSupport.supportedTypes)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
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
        dropCoordinator?.draggingEntered(sender) ?? []
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        dropCoordinator?.draggingUpdated(sender) ?? []
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        dropCoordinator?.draggingExited(sender)
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        dropCoordinator?.draggingEnded(sender)
    }

    override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        dropCoordinator?.concludeDragOperation(sender)
        super.concludeDragOperation(sender)
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        dropCoordinator?.prepareForDragOperation(sender) ?? false
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        dropCoordinator?.performDragOperation(sender) ?? false
    }
}
