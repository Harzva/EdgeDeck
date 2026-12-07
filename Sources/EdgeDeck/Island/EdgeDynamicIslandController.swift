import AppKit
import Combine
import EdgeDeckCore
import QuartzCore
import SwiftUI

private final class EdgeDynamicIslandPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
private final class EdgeDynamicIslandContainerView: NSView {
    var onMouseEntered: (@MainActor () -> Void)?
    var onMouseExited: (@MainActor () -> Void)?
    var onDragEnteredOrUpdated: (@MainActor (CGPoint) -> Void)?
    var onDragExitedOrEnded: (@MainActor () -> Void)?
    var onPerformDrop: (@MainActor (CGPoint, NSPasteboard) -> Bool)?

    private var trackingArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes(Self.supportedDragTypes)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    static var supportedDragTypes: [NSPasteboard.PasteboardType] {
        var types = EdgePasteboardDropExtractor.supportedTypes
        let promised = NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }
        let extras: [NSPasteboard.PasteboardType] = [
            .URL,
            .fileURL,
            .string,
            .png,
            .tiff,
            EdgePasteboardDropExtractor.legacyFilenamesType,
            NSPasteboard.PasteboardType("public.file-url"),
            NSPasteboard.PasteboardType("public.url"),
            NSPasteboard.PasteboardType("public.utf8-plain-text"),
        ] + promised
        for item in extras where !types.contains(item) {
            types.append(item)
        }
        return types
    }

    private func topLeftPoint(for sender: any NSDraggingInfo) -> CGPoint {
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
        let pb = sender.draggingPasteboard
        guard EdgePasteboardDropExtractor.canAccept(pb)
            || EdgeAppDropPayloadExtractor.hasRawImageOrFilePromise(in: pb)
            || pb.availableType(from: Self.supportedDragTypes) != nil else {
            return []
        }
        onDragEnteredOrUpdated?(topLeftPoint(for: sender))
        return .copy
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        onDragEnteredOrUpdated?(topLeftPoint(for: sender))
        return .copy
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        onDragExitedOrEnded?()
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        onDragExitedOrEnded?()
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        true
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        onPerformDrop?(topLeftPoint(for: sender), sender.draggingPasteboard) ?? false
    }
}

/// Top Flush Razor Dynamic Island Controller (Option A: `28pt` compact -> `36pt` peek -> `40pt` expanded,
/// strictly `<= 42pt` single-row flat height, with 3-side outer-perimeter Venom liquid linkage).
@MainActor
public final class EdgeDynamicIslandController: NSObject {
    public static let shared = EdgeDynamicIslandController()

    public let model: EdgeDynamicIslandModel
    public let perimeterVenomController: EdgePerimeterVenomController

    public var isVisible: Bool {
        panel?.isVisible == true
    }

    public var currentFrame: CGRect {
        panel?.frame ?? model.layout.frame
    }

    private var panel: EdgeDynamicIslandPanel?
    private var containerView: EdgeDynamicIslandContainerView?
    private var hostingView: NSHostingView<AnyView>?

    private var preferences: EdgeDeckPreferences?
    private var pinnedStore: EdgePinnedDockStore?
    private var skinStore: EdgeSkinStore?
    private var screenshotStore: EdgeScreenshotShelfStore?
    private var onOpenFullShelf: (@MainActor () -> Void)?

    private var cancellables: Set<AnyCancellable> = []
    private var screenObserver: NSObjectProtocol?
    private var globalDragProximityMonitor: Any?
    private var localDragProximityMonitor: Any?
    private var globalClickOutsideMonitor: Any?

    private var hoverExpandTask: Task<Void, Never>?
    private var hoverCollapseTask: Task<Void, Never>?
    private var noticeClearTask: Task<Void, Never>?
    private var isMouseInside = false
    private var isSuppressedByTopDrawer = false
    private var isStarted = false

    private static let appleFluidTiming = CAMediaTimingFunction(controlPoints: 0.20, 1.0, 0.32, 1.0)

    /// Well-known AI / collaboration apps auto-discovered on macOS if the user has not pinned custom `.application` items yet.
    private static let fallbackRelayCandidates: [(name: String, bundleID: String, defaultPath: String)] = [
        ("Claude", "com.anthropic.claudefordesktop", "/Applications/Claude.app"),
        ("ChatGPT", "com.openai.chat", "/Applications/ChatGPT.app"),
        ("Codex", "com.openai.codex", "/Applications/Codex.app"),
        ("Cursor", "com.todesktop.230313mzl4w4u92", "/Applications/Cursor.app"),
        ("微信", "com.tencent.xinwechat", "/Applications/WeChat.app"),
    ]

    public override init() {
        let initialNotch = EdgeNotchSpec(
            screenFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875)
        )
        let initialLayout = EdgeDynamicIslandGeometry.resolveLayout(state: .compact, notch: initialNotch)
        self.model = EdgeDynamicIslandModel(layout: initialLayout)
        self.perimeterVenomController = EdgePerimeterVenomController(
            side: .top,
            skin: EdgeSkinPresets.obsidian,
            isEnabled: true,
            metrics: EdgeArchitecturalMetrics(
                flareHeight: initialLayout.flareHeight,
                flareReach: initialLayout.flareReach,
                outerCornerRadius: initialLayout.cornerRadius
            )
        )
        super.init()
    }

    public func start(
        preferences: EdgeDeckPreferences,
        pinnedStore: EdgePinnedDockStore,
        skinStore: EdgeSkinStore,
        screenshotStore: EdgeScreenshotShelfStore,
        onOpenFullShelf: @escaping @MainActor () -> Void
    ) {
        self.preferences = preferences
        self.pinnedStore = pinnedStore
        self.skinStore = skinStore
        self.screenshotStore = screenshotStore
        self.onOpenFullShelf = onOpenFullShelf
        self.isStarted = true

        observeDependencies(preferences: preferences, pinnedStore: pinnedStore, skinStore: skinStore)
        refreshRelayTargets()
        syncVisibilityAndLayout(animated: false)
    }

    public func stop() {
        isStarted = false
        hoverExpandTask?.cancel()
        hoverExpandTask = nil
        hoverCollapseTask?.cancel()
        hoverCollapseTask = nil
        noticeClearTask?.cancel()
        noticeClearTask = nil
        cancellables.removeAll()
        removeScreenObserver()
        removeDragProximityMonitors()
        removeGlobalClickOutsideMonitor()
        perimeterVenomController.detach()
        model.appDropCoordinator.resetAll()
        model.isDropTargeted = false
        model.state = .compact

        panel?.orderOut(nil)
        hostingView?.removeFromSuperview()
        hostingView = nil
        containerView = nil
        panel = nil
    }

    public func setSuppressedByTopDrawer(_ suppressed: Bool) {
        guard isSuppressedByTopDrawer != suppressed else { return }
        isSuppressedByTopDrawer = suppressed
        syncVisibilityAndLayout(animated: true)
    }

    public func refreshAppearance() {
        guard isStarted else { return }
        let skin = resolvedActiveSkin()
        if let skin {
            perimeterVenomController.updateSkin(skin)
        }
        if let panel {
            panel.appearance = resolvedAppearance()
            updateRootView()
            syncPerimeterVenom(welcomePulse: false)
        }
    }

    public func transition(to nextState: EdgeDynamicIslandExpansionState, animated: Bool = true) {
        guard model.state != nextState else { return }
        model.state = nextState
        if nextState == .expanded {
            installGlobalClickOutsideMonitor()
        } else {
            removeGlobalClickOutsideMonitor()
        }
        syncVisibilityAndLayout(animated: animated, welcomePulse: nextState != .compact)
    }

    // MARK: - Drop Stashing, Clipboard Drop & 1-Click App Relay

    private func handleDrop(at topLeftPoint: CGPoint, pasteboard: NSPasteboard) -> Bool {
        let hoveredTarget = model.appDropCoordinator.target(at: topLeftPoint)
            ?? model.appDropCoordinator.hoveredTarget
        model.appDropCoordinator.endDragSession()
        model.isDropTargeted = false
        perimeterVenomController.setDragBoosted(false)

        let accepted = EdgeAppDropPayloadExtractor.extractFromDraggingPasteboard(pasteboard) { [weak self] payload in
            guard let self else { return }
            if payload.isEmpty {
                self.flashNotice("未识别到可空投内容")
                return
            }
            if let target = hoveredTarget {
                self.relayPayload(payload, to: target)
            } else {
                self.stashPayload(payload)
            }
        }

        if !accepted {
            let fallback = EdgePasteboardDropExtractor.extract(from: pasteboard)
            if !fallback.urls.isEmpty || !fallback.strings.isEmpty {
                let payload = EdgeAppDropPayload(
                    fileURLs: fallback.urls.filter(\.isFileURL),
                    webURLs: fallback.urls.filter { !$0.isFileURL },
                    strings: fallback.strings
                )
                if let target = hoveredTarget {
                    relayPayload(payload, to: target)
                } else {
                    stashPayload(payload)
                }
                return true
            }
        }
        return accepted
    }

    private func handlePasteClipboardDrop() {
        let payload = EdgeAppDropPayloadExtractor.extractImmediatePayload(from: .general)
        guard !payload.isEmpty else {
            flashNotice("剪贴板为空")
            return
        }
        stashPayload(payload)
    }

    private func stashPayload(_ payload: EdgeAppDropPayload) {
        var addedItems: [EdgeIslandDropItem] = []

        // 1. Image files or raw screenshots -> import into ScreenshotStore & record in Island Drop Shelf
        var imageURLs: [URL] = payload.fileURLs.filter {
            EdgeAppDropStaging.isImageExtension($0.pathExtension)
        }
        if imageURLs.isEmpty,
           let png = payload.normalizedPNGData,
           let staged = EdgeAppDropStaging.stageNormalizedPNG(png) {
            imageURLs = [staged]
        }
        if !imageURLs.isEmpty {
            let stagedItems = (try? screenshotStore?.stageDroppedImageURLs(imageURLs)) ?? []
            if !stagedItems.isEmpty {
                for item in stagedItems {
                    addedItems.append(
                        EdgeIslandDropItem(
                            kind: .image,
                            title: item.filename,
                            target: item.url.path
                        )
                    )
                }
            } else {
                for url in imageURLs {
                    addedItems.append(
                        EdgeIslandDropItem(
                            kind: .image,
                            title: url.lastPathComponent,
                            target: url.path
                        )
                    )
                }
            }
        }

        // 2. Non-image local files/folders -> pin to Left Workspace Dock & record in Island Drop Shelf
        let otherFiles = payload.fileURLs.filter {
            !EdgeAppDropStaging.isImageExtension($0.pathExtension)
        }
        if !otherFiles.isEmpty {
            _ = pinnedStore?.pin(droppedURLs: otherFiles, droppedStrings: [], side: .left)
            for url in otherFiles {
                addedItems.append(
                    EdgeIslandDropItem(
                        kind: .file,
                        title: url.lastPathComponent,
                        target: url.path
                    )
                )
            }
        }

        // 3. Web URLs & Text snippets
        if !payload.webURLs.isEmpty {
            _ = pinnedStore?.pin(droppedURLs: payload.webURLs, droppedStrings: [], side: .left)
            for url in payload.webURLs {
                addedItems.append(
                    EdgeIslandDropItem(
                        kind: .url,
                        title: url.host ?? url.absoluteString,
                        target: url.absoluteString
                    )
                )
            }
        }
        if !payload.strings.isEmpty && addedItems.isEmpty {
            _ = pinnedStore?.pin(droppedURLs: [], droppedStrings: payload.strings, side: .left)
            for text in payload.strings {
                let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !clean.isEmpty else { continue }
                let preview = String(clean.prefix(22))
                addedItems.append(
                    EdgeIslandDropItem(
                        kind: .text,
                        title: preview,
                        target: clean
                    )
                )
            }
        }

        for item in addedItems.reversed() {
            model.stashedDrops.removeAll { $0.target == item.target }
            model.stashedDrops.insert(item, at: 0)
        }
        if model.stashedDrops.count > 8 {
            model.stashedDrops = Array(model.stashedDrops.prefix(8))
        }

        perimeterVenomController.triggerWelcomePulse(normalizedArcPosition: 0.5, amplitudeScale: 0.92)
        flashNotice("已暂存\(payload.summaryLabel)")
        transition(to: .expanded, animated: true)
    }

    private func relayPayload(_ payload: EdgeAppDropPayload, to target: EdgeAppDropTargetDescriptor) {
        if let pinnedID = target.pinnedItemID {
            pinnedStore?.markOpened(id: pinnedID)
        }
        flashNotice("正在直传至 \(target.appName)…")
        perimeterVenomController.triggerWelcomePulse(normalizedArcPosition: 0.5, amplitudeScale: 0.95)

        Task { @MainActor [weak self] in
            let outcome = await EdgeAppDropRelay.deliver(payload: payload, to: target)
            guard let self else { return }
            self.flashNotice(outcome.statusMessage)
            if !self.isMouseInside {
                self.scheduleHoverCollapse(delayNanoseconds: 900_000_000)
            }
        }
    }

    private func relayLatestStashedItem(to target: EdgeAppDropTargetDescriptor) {
        guard let latest = model.stashedDrops.first else {
            flashNotice("请先拖入文件或图片")
            return
        }
        let payload: EdgeAppDropPayload
        switch latest.kind {
        case .image:
            let fileURL = URL(fileURLWithPath: latest.target)
            let norm = EdgeAppDropStaging.normalizeImageFile(at: fileURL)
            payload = EdgeAppDropPayload(
                fileURLs: [fileURL],
                normalizedPNGData: norm?.png,
                normalizedTIFFData: norm?.tiff,
                isAnimatedGIF: norm?.isAnimatedGIF ?? false
            )
        case .file:
            payload = EdgeAppDropPayload(fileURLs: [URL(fileURLWithPath: latest.target)])
        case .url:
            if let url = URL(string: latest.target) {
                payload = EdgeAppDropPayload(webURLs: [url])
            } else {
                payload = EdgeAppDropPayload(strings: [latest.target])
            }
        case .text:
            payload = EdgeAppDropPayload(strings: [latest.target])
        }
        relayPayload(payload, to: target)
    }

    private func activateStashedItem(_ item: EdgeIslandDropItem) {
        let payload: EdgeAppDropPayload
        switch item.kind {
        case .image:
            let url = URL(fileURLWithPath: item.target)
            let norm = EdgeAppDropStaging.normalizeImageFile(at: url)
            payload = EdgeAppDropPayload(
                fileURLs: [url],
                normalizedPNGData: norm?.png,
                normalizedTIFFData: norm?.tiff,
                isAnimatedGIF: norm?.isAnimatedGIF ?? false
            )
        case .file:
            payload = EdgeAppDropPayload(fileURLs: [URL(fileURLWithPath: item.target)])
        case .url:
            if let url = URL(string: item.target) {
                payload = EdgeAppDropPayload(webURLs: [url])
            } else {
                payload = EdgeAppDropPayload(strings: [item.target])
            }
        case .text:
            payload = EdgeAppDropPayload(strings: [item.target])
        }
        if EdgeAppDropRelay.writePayloadToPasteboard(payload) {
            flashNotice("已复制「\(item.title)」")
        }
    }

    private func flashNotice(_ text: String) {
        noticeClearTask?.cancel()
        model.statusNotice = text
        noticeClearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(2200))
            guard !Task.isCancelled, let self else { return }
            self.model.statusNotice = nil
        }
    }

    // MARK: - Panel Layout, Hover Dwell & Outer-Perimeter Venom Linkage

    private func syncVisibilityAndLayout(animated: Bool, welcomePulse: Bool = false) {
        guard isStarted,
              let preferences,
              preferences.dynamicIslandEnabled,
              !isSuppressedByTopDrawer else {
            perimeterVenomController.detach()
            removeDragProximityMonitors()
            removeScreenObserver()
            removeGlobalClickOutsideMonitor()
            panel?.orderOut(nil)
            return
        }

        let targetScreen = activeTargetScreen()
        let notch = EdgeNotchSpec.resolve(for: targetScreen)
        let telemetry = EdgeDynamicIslandTelemetrySnapshot(
            stashedDropCount: model.stashedDrops.count,
            isDropTargeted: model.isDropTargeted,
            isRelayingDrop: false,
            isTendederoRunning: EdgeDeckPreferences.detectTendederoRunning()
        )
        let nextLayout = EdgeDynamicIslandGeometry.resolveLayout(
            state: model.state,
            notch: notch,
            telemetry: telemetry,
            autoHideOnNonNotch: preferences.dynamicIslandAutoHideOnNonNotch
        )
        model.layout = nextLayout

        let islandPanel = ensurePanel(initialFrame: nextLayout.frame)
        islandPanel.appearance = resolvedAppearance()
        updateRootView()
        installScreenObserverIfNeeded()
        installDragProximityMonitorsIfNeeded()

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if !islandPanel.isVisible {
            islandPanel.setFrame(nextLayout.frame, display: true)
            islandPanel.alphaValue = 1
            islandPanel.orderFrontRegardless()
            syncPerimeterVenom(welcomePulse: welcomePulse && !reduceMotion)
        } else if animated && !reduceMotion {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.22
                ctx.timingFunction = Self.appleFluidTiming
                islandPanel.animator().setFrame(nextLayout.frame, display: true)
            } completionHandler: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.syncPerimeterVenom(welcomePulse: welcomePulse)
                }
            }
        } else {
            islandPanel.setFrame(nextLayout.frame, display: true)
            syncPerimeterVenom(welcomePulse: false)
        }
    }

    private func syncPerimeterVenom(welcomePulse: Bool) {
        guard let panel,
              panel.isVisible,
              let preferences,
              preferences.venomEdgeEnabled,
              preferences.perimeterVenomEnabled,
              !model.layout.isMinimizedBreathingStrip else {
            perimeterVenomController.detach()
            return
        }
        let skin = resolvedActiveSkin() ?? skinStore?.activeSkin ?? EdgeSkinPresets.obsidian
        let metrics = EdgeArchitecturalMetrics(
            flareHeight: model.layout.flareHeight,
            flareReach: model.layout.flareReach,
            outerCornerRadius: model.layout.cornerRadius
        )
        perimeterVenomController.setEnabled(true)
        perimeterVenomController.attach(
            to: panel,
            side: .top,
            metrics: metrics,
            skin: skin,
            tuning: preferences.perimeterVenomTuning,
            welcomePulse: welcomePulse
        )
    }

    private func ensurePanel(initialFrame: CGRect) -> EdgeDynamicIslandPanel {
        if let existing = panel {
            return existing
        }
        let created = EdgeDynamicIslandPanel(
            contentRect: initialFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        created.isOpaque = false
        created.backgroundColor = .clear
        created.hasShadow = false
        created.hidesOnDeactivate = false
        created.isReleasedWhenClosed = false
        created.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

        let container = EdgeDynamicIslandContainerView(frame: CGRect(origin: .zero, size: initialFrame.size))
        container.autoresizingMask = [.width, .height]
        container.onMouseEntered = { [weak self] in
            self?.handleMouseEntered()
        }
        container.onMouseExited = { [weak self] in
            self?.handleMouseExited()
        }
        container.onDragEnteredOrUpdated = { [weak self] topLeftPt in
            self?.handleDragEnteredOrUpdated(topLeftPt)
        }
        container.onDragExitedOrEnded = { [weak self] in
            self?.handleDragExitedOrEnded()
        }
        container.onPerformDrop = { [weak self] topLeftPt, pb in
            self?.handleDrop(at: topLeftPt, pasteboard: pb) ?? false
        }

        created.contentView = container
        self.panel = created
        self.containerView = container
        return created
    }

    private func updateRootView() {
        guard let container = containerView else { return }
        let activeMode = preferences?.appearanceMode ?? .obsidian
        let activeSkin = resolvedActiveSkin()
        let surfaceStyle = EdgeChromePalette.resolvedSurfaceStyle(
            activeSkin: activeSkin,
            override: preferences?.surfaceStyleOverride ?? .followSkin
        )
        let islandView = EdgeDynamicIslandView(
            model: model,
            onPrimaryTap: { [weak self] in
                guard let self else { return }
                switch self.model.state {
                case .compact, .peek:
                    self.transition(to: .expanded, animated: true)
                case .expanded:
                    self.transition(to: .compact, animated: true)
                }
            },
            onPasteClipboardDrop: { [weak self] in
                self?.handlePasteClipboardDrop()
            },
            onActivateStashedItem: { [weak self] item in
                self?.activateStashedItem(item)
            },
            onRelayLatestToApp: { [weak self] target in
                self?.relayLatestStashedItem(to: target)
            },
            onClearStashedItems: { [weak self] in
                guard let self else { return }
                self.model.stashedDrops.removeAll()
                self.syncVisibilityAndLayout(animated: true)
            },
            onOpenFullShelf: { [weak self] in
                self?.onOpenFullShelf?()
            },
            onCollapse: { [weak self] in
                self?.transition(to: .compact, animated: true)
            }
        )
        .environment(\.edgeAppearanceMode, activeMode)
        .environment(\.edgeActiveSkin, activeSkin)
        .environment(\.edgeSurfaceStyle, surfaceStyle)

        let root = AnyView(islandView)
        if let hostingView {
            hostingView.rootView = root
        } else {
            let host = NSHostingView(rootView: root)
            host.frame = container.bounds
            host.autoresizingMask = [.width, .height]
            container.addSubview(host)
            self.hostingView = host
        }
    }

    // MARK: - Hover & Drag Wake Lifecycle

    private func handleMouseEntered() {
        isMouseInside = true
        hoverCollapseTask?.cancel()
        hoverCollapseTask = nil
        guard model.state == .compact else { return }

        hoverExpandTask?.cancel()
        hoverExpandTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 110_000_000)
            guard !Task.isCancelled, let self, self.isMouseInside, self.model.state == .compact else { return }
            self.transition(to: .peek, animated: true)
        }
    }

    private func handleMouseExited() {
        isMouseInside = false
        hoverExpandTask?.cancel()
        hoverExpandTask = nil
        guard !model.isDropTargeted else { return }
        if model.state == .peek {
            scheduleHoverCollapse(delayNanoseconds: 280_000_000)
        }
    }

    private func scheduleHoverCollapse(delayNanoseconds: UInt64) {
        hoverCollapseTask?.cancel()
        hoverCollapseTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delayNanoseconds)
            guard !Task.isCancelled,
                  let self,
                  !self.isMouseInside,
                  !self.model.isDropTargeted else { return }
            if let panel = self.panel, panel.frame.contains(NSEvent.mouseLocation) {
                return
            }
            if self.model.state != .compact {
                self.transition(to: .compact, animated: true)
            }
        }
    }

    private func handleDragEnteredOrUpdated(_ topLeftPoint: CGPoint) {
        hoverCollapseTask?.cancel()
        hoverCollapseTask = nil
        if !model.isDropTargeted {
            model.isDropTargeted = true
            perimeterVenomController.setDragBoosted(true)
            if model.state == .compact {
                transition(to: .peek, animated: true)
            } else {
                syncVisibilityAndLayout(animated: true)
            }
        }
        _ = model.appDropCoordinator.updateDragLocation(topLeftPoint)
    }

    private func handleDragExitedOrEnded() {
        model.appDropCoordinator.endDragSession()
        if model.isDropTargeted {
            model.isDropTargeted = false
            perimeterVenomController.setDragBoosted(false)
            if !isMouseInside && model.state == .peek {
                scheduleHoverCollapse(delayNanoseconds: 260_000_000)
            } else {
                syncVisibilityAndLayout(animated: true)
            }
        }
    }

    /// Lightweight zero-TCC `.leftMouseDragged` proximity wake: when dragging a file/image within `72pt`
    /// of the top center of the screen, pre-expands the razor strip horizontally to `.peek` so it's effortless to drop!
    private func evaluateSystemDragProximity(mouseLocation: CGPoint) {
        guard isStarted,
              NSEvent.pressedMouseButtons != 0,
              let screen = activeTargetScreen() else { return }
        let distFromTop = screen.frame.maxY - mouseLocation.y
        let distFromCenter = abs(mouseLocation.x - screen.frame.midX)
        if distFromTop >= -4 && distFromTop <= 72 && distFromCenter <= 320 {
            let dragPB = NSPasteboard(name: .drag)
            let hasPayload = EdgePasteboardDropExtractor.canAccept(dragPB)
                || EdgeAppDropPayloadExtractor.hasRawImageOrFilePromise(in: dragPB)
            if hasPayload && model.state == .compact {
                transition(to: .peek, animated: true)
                perimeterVenomController.setDragBoosted(true, screenLocation: mouseLocation)
            }
        }
    }

    // MARK: - Dependency Observation & Target App Discovery

    private func observeDependencies(
        preferences: EdgeDeckPreferences,
        pinnedStore: EdgePinnedDockStore,
        skinStore: EdgeSkinStore
    ) {
        cancellables.removeAll()

        preferences.$dynamicIslandEnabled
            .combineLatest(preferences.$dynamicIslandAutoHideOnNonNotch)
            .dropFirst()
            .sink { [weak self] _, _ in
                Task { @MainActor in self?.syncVisibilityAndLayout(animated: true) }
            }
            .store(in: &cancellables)

        preferences.$venomEdgeEnabled
            .combineLatest(preferences.$perimeterVenomEnabled)
            .dropFirst()
            .sink { [weak self] _, _ in
                Task { @MainActor in self?.syncPerimeterVenom(welcomePulse: false) }
            }
            .store(in: &cancellables)

        preferences.$perimeterVenomMaxProtrusion
            .combineLatest(preferences.$perimeterVenomDampingRatio, preferences.$perimeterVenomGlowIntensity)
            .dropFirst()
            .sink { [weak self] _, _, _ in
                Task { @MainActor [weak self] in
                    guard let self, let prefs = self.preferences else { return }
                    self.perimeterVenomController.updateTuning(
                        prefs.perimeterVenomTuning,
                        previewPulse: self.isVisible && !self.model.layout.isMinimizedBreathingStrip
                    )
                }
            }
            .store(in: &cancellables)

        preferences.$appearanceMode
            .combineLatest(preferences.$activeSkinID)
            .dropFirst()
            .sink { [weak self] _, _ in
                Task { @MainActor in self?.refreshAppearance() }
            }
            .store(in: &cancellables)

        skinStore.$skins
            .dropFirst()
            .sink { [weak self] _ in
                Task { @MainActor in self?.refreshAppearance() }
            }
            .store(in: &cancellables)

        pinnedStore.$items
            .dropFirst()
            .sink { [weak self] _ in
                Task { @MainActor in self?.refreshRelayTargets() }
            }
            .store(in: &cancellables)
    }

    private func refreshRelayTargets() {
        var resolved: [EdgeAppDropTargetDescriptor] = []
        var seenPaths: Set<String> = []

        if let items = pinnedStore?.items {
            for item in items where item.kind == .application {
                if let desc = EdgeAppDropTargetDescriptor(pinnedItem: item),
                   FileManager.default.fileExists(atPath: desc.appPath),
                   seenPaths.insert(desc.appPath).inserted {
                    resolved.append(desc)
                }
            }
        }

        if resolved.count < 3 {
            for candidate in Self.fallbackRelayCandidates {
                let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: candidate.bundleID)
                    ?? (FileManager.default.fileExists(atPath: candidate.defaultPath)
                        ? URL(fileURLWithPath: candidate.defaultPath)
                        : nil)
                if let url {
                    let stdPath = url.standardizedFileURL.path
                    if seenPaths.insert(stdPath).inserted {
                        resolved.append(
                            EdgeAppDropTargetDescriptor(
                                id: "island-relay-\(candidate.bundleID)",
                                appName: candidate.name,
                                appPath: stdPath,
                                bundleIdentifier: candidate.bundleID
                            )
                        )
                    }
                }
                if resolved.count >= 4 { break }
            }
        }

        model.relayTargets = Array(resolved.prefix(4))
    }

    private func resolvedActiveSkin() -> EdgeSkinDefinition? {
        guard let preferences else { return skinStore?.activeSkin }
        if preferences.appearanceMode == .system {
            return nil
        }
        return skinStore?.skin(for: preferences.activeSkinID)
            ?? EdgeSkinPresets.preset(id: preferences.activeSkinID)
            ?? EdgeSkinPresets.preset(forLegacyAppearance: preferences.appearanceMode)
    }

    private func resolvedAppearance() -> NSAppearance? {
        if preferences?.appearanceMode == .system {
            return nil
        }
        if let skin = resolvedActiveSkin() {
            return NSAppearance(named: skin.isDark ? .darkAqua : .aqua)
        }
        return NSAppearance(named: .darkAqua)
    }

    private func activeTargetScreen() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first(where: { $0.frame.contains(mouse) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
    }

    private func installScreenObserverIfNeeded() {
        guard screenObserver == nil else { return }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.syncVisibilityAndLayout(animated: false)
            }
        }
    }

    private func removeScreenObserver() {
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }
    }

    private func installDragProximityMonitorsIfNeeded() {
        if globalDragProximityMonitor == nil {
            globalDragProximityMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDragged]) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.evaluateSystemDragProximity(mouseLocation: NSEvent.mouseLocation)
                }
            }
        }
        if localDragProximityMonitor == nil {
            localDragProximityMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDragged]) { [weak self] event in
                Task { @MainActor [weak self] in
                    self?.evaluateSystemDragProximity(mouseLocation: NSEvent.mouseLocation)
                }
                return event
            }
        }
    }

    private func removeDragProximityMonitors() {
        if let globalDragProximityMonitor {
            NSEvent.removeMonitor(globalDragProximityMonitor)
            self.globalDragProximityMonitor = nil
        }
        if let localDragProximityMonitor {
            NSEvent.removeMonitor(localDragProximityMonitor)
            self.localDragProximityMonitor = nil
        }
    }

    private func installGlobalClickOutsideMonitor() {
        guard globalClickOutsideMonitor == nil else { return }
        globalClickOutsideMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.model.state == .expanded else { return }
                if let panel = self.panel, !panel.frame.contains(NSEvent.mouseLocation) {
                    self.transition(to: .compact, animated: true)
                }
            }
        }
    }

    private func removeGlobalClickOutsideMonitor() {
        if let globalClickOutsideMonitor {
            NSEvent.removeMonitor(globalClickOutsideMonitor)
            self.globalClickOutsideMonitor = nil
        }
    }
}

// MARK: - Deterministic 2x Retina Snapshot Renderer for Flat Razor Drop Island QA

extension EdgeDynamicIslandController {
    public static func renderSnapshot(
        state: EdgeDynamicIslandExpansionState,
        hasHardwareNotch: Bool = false,
        skin: EdgeSkinDefinition,
        outputURL: URL
    ) throws {
        let cleanSkin = EdgeSkinSanitizer.sanitize(skin)
        let scale: CGFloat = 2.0
        let canvasSize = CGSize(width: 820, height: 180)
        let pixelW = Int((canvasSize.width * scale).rounded())
        let pixelH = Int((canvasSize.height * scale).rounded())

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelW,
            pixelsHigh: pixelH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ), let gCtx = NSGraphicsContext(bitmapImageRep: rep) else {
            throw EdgeVenomSnapshotError.bitmapCreationFailed
        }
        rep.size = canvasSize

        let notchSpec = EdgeNotchSpec(
            screenFrame: CGRect(origin: .zero, size: canvasSize),
            visibleFrame: CGRect(x: 0, y: 0, width: canvasSize.width, height: canvasSize.height - 28),
            safeAreaTopInset: hasHardwareNotch ? 32 : 0,
            auxiliaryLeftWidth: hasHardwareNotch ? 316 : nil,
            auxiliaryRightWidth: hasHardwareNotch ? 316 : nil,
            backingScaleFactor: scale
        )
        let telemetry = EdgeDynamicIslandTelemetrySnapshot(
            stashedDropCount: state == .compact ? 0 : 2,
            isDropTargeted: state == .peek
        )
        let layout = EdgeDynamicIslandGeometry.resolveLayout(
            state: state,
            notch: notchSpec,
            telemetry: telemetry
        )

        let snapModel = EdgeDynamicIslandModel(layout: layout)
        snapModel.state = state
        snapModel.isDropTargeted = (state == .peek)
        snapModel.stashedDrops = [
            EdgeIslandDropItem(kind: .image, title: "Design-Spec.png", target: "/tmp/Design-Spec.png"),
            EdgeIslandDropItem(kind: .file, title: "Prompt.md", target: "/tmp/Prompt.md"),
        ]
        snapModel.relayTargets = [
            EdgeAppDropTargetDescriptor(id: "claude", appName: "Claude", appPath: "/Applications/Claude.app"),
            EdgeAppDropTargetDescriptor(id: "codex", appName: "Codex", appPath: "/Applications/Codex.app"),
            EdgeAppDropTargetDescriptor(id: "chatgpt", appName: "ChatGPT", appPath: "/Applications/ChatGPT.app"),
        ]

        let swiftUIView = EdgeDynamicIslandView(
            model: snapModel,
            onPrimaryTap: {},
            onPasteClipboardDrop: {},
            onActivateStashedItem: { _ in },
            onRelayLatestToApp: { _ in },
            onClearStashedItems: {},
            onOpenFullShelf: {},
            onCollapse: {}
        )
        .environment(\.colorScheme, cleanSkin.isDark ? .dark : .light)
        .environment(\.edgeActiveSkin, cleanSkin)

        let host = NSHostingView(rootView: swiftUIView)
        host.appearance = NSAppearance(named: cleanSkin.isDark ? .darkAqua : .aqua)
        host.frame = CGRect(origin: .zero, size: layout.frame.size)
        host.layoutSubtreeIfNeeded()

        let islandBitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)
        if let islandBitmap {
            host.cacheDisplay(in: host.bounds, to: islandBitmap)
        }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = gCtx
        defer { NSGraphicsContext.restoreGraphicsState() }

        let ctx = gCtx.cgContext
        let bezelHeight: CGFloat = 12
        let desktopRect = CGRect(x: 0, y: 0, width: canvasSize.width, height: canvasSize.height - bezelHeight)

        // 1. Aurora Desktop Wallpaper
        let bgColors: [CGColor] = [
            NSColor(srgbRed: 0.05, green: 0.11, blue: 0.34, alpha: 1).cgColor,
            NSColor(srgbRed: 0.16, green: 0.10, blue: 0.42, alpha: 1).cgColor,
            NSColor(srgbRed: 0.06, green: 0.28, blue: 0.36, alpha: 1).cgColor,
        ]
        if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: bgColors as CFArray, locations: [0, 0.52, 1]) {
            ctx.drawLinearGradient(
                grad,
                start: CGPoint(x: 0, y: desktopRect.maxY),
                end: CGPoint(x: desktopRect.maxX, y: 0),
                options: []
            )
        }

        // 2. Subtle Menu Bar Strip
        NSColor.black.withAlphaComponent(0.22).setFill()
        CGRect(x: 0, y: desktopRect.maxY - 28, width: canvasSize.width, height: 28).fill()

        let islandDestRect = CGRect(
            x: layout.frame.minX,
            y: desktopRect.maxY - layout.frame.height,
            width: layout.frame.width,
            height: layout.frame.height
        )

        // 3. Outer-Perimeter Venom Liquid Bulge under the Flat Razor Island (for .peek / .expanded)
        if state != .compact {
            let frames = EdgePerimeterVenomSampler.haloFrames(forPanelFrame: islandDestRect, side: .top)
            let table = EdgePerimeterContourTable(
                side: .top,
                panelRect: frames.localPanelRect,
                flareHeight: layout.flareHeight,
                flareReach: layout.flareReach,
                outerCornerRadius: layout.cornerRadius
            )
            var spring = EdgeVenomSpringState()
            spring.amplitude = state == .peek ? 17.5 : 15.0
            spring.targetAmplitude = 18.0
            spring.centerOffset = table.totalArcLength * 0.50
            spring.stretchVelocity = 240.0

            let geom = EdgePerimeterVenomSampler.buildGeometry(
                table: table,
                haloBounds: CGRect(origin: .zero, size: frames.haloFrame.size),
                state: spring,
                liquid: cleanSkin.liquid,
                isDragBoosted: state == .peek
            )

            ctx.saveGState()
            ctx.translateBy(x: frames.haloFrame.minX, y: frames.haloFrame.minY)
            ctx.addPath(geom.exteriorEvenOddClipPath)
            ctx.clip(using: .evenOdd)
            ctx.addPath(geom.meniscusFillPath)
            ctx.setFillColor(EdgeChromePalette.cgColor(hexString: cleanSkin.palette.baseHex, alpha: 0.90))
            ctx.fillPath()
            if let rim = geom.outerRimPath {
                ctx.setShadow(
                    offset: .zero,
                    blur: 7,
                    color: EdgeChromePalette.cgColor(hexString: cleanSkin.palette.accentHex, alpha: 0.95)
                )
                ctx.addPath(rim)
                ctx.setStrokeColor(EdgeChromePalette.cgColor(hexString: cleanSkin.palette.accentHex, alpha: 0.95))
                ctx.setLineWidth(1.5)
                ctx.strokePath()
            }
            ctx.restoreGState()
        }

        // 4. Composite Hosted Flat Dynamic Island SwiftUI View
        if let islandBitmap {
            let img = NSImage(size: layout.frame.size)
            img.addRepresentation(islandBitmap)
            img.draw(in: islandDestRect)
        }

        // 5. Optional Physical Camera Notch Housing Overlay + Top Hardware Bezel
        if hasHardwareNotch {
            let notchW = notchSpec.physicalNotchWidth
            let notchH = notchSpec.razorCompactHeight
            let notchRect = CGRect(
                x: (canvasSize.width - notchW) * 0.5,
                y: desktopRect.maxY - notchH,
                width: notchW,
                height: notchH
            )
            NSColor(srgbRed: 0.015, green: 0.015, blue: 0.02, alpha: 1).setFill()
            NSBezierPath(roundedRect: notchRect, xRadius: 8, yRadius: 8).fill()
        }

        NSColor(srgbRed: 0.03, green: 0.03, blue: 0.04, alpha: 1).setFill()
        CGRect(x: 0, y: desktopRect.maxY, width: canvasSize.width, height: bezelHeight).fill()

        guard let pngData = rep.representation(using: .png, properties: [:]) else {
            throw EdgeVenomSnapshotError.pngEncodingFailed
        }
        try FileManager.default.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try pngData.write(to: outputURL, options: .atomic)
    }
}
