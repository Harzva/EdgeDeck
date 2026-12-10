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

/// Top-Pinned 3-State Dynamic Island Controller:
/// `.compact` (`36–40pt` circular character avatar badge) -> `.peek` (`88–100pt` hover top skin banner reveal)
/// -> `.expanded` (`128–144pt` full skin banner, staged files list, quick-send targets & Top Shelf),
/// with live tri-edge skin sync and 3-side outer-perimeter Venom liquid linkage.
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
    private var onOpenTopShelf: (@MainActor () -> Void)?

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
    private var isRepositioningDrag = false
    private var dragStartScreenX: CGFloat = 0
    private var dragStartHorizontalOffset: CGFloat = 0
    private var dragDidSnapToCenter = false
    private var liveHorizontalOffset: CGFloat = 0
    private var didPushClosedHandCursor = false

    private static let appleFluidTiming = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)

    /// Well-known AI / collaboration apps auto-discovered on macOS for instant quick-send pills.
    private static let fallbackRelayCandidates: [(name: String, bundleIDs: [String], defaultPath: String)] = [
        ("Antigravity", ["com.google.antigravity"], "/Applications/Antigravity.app"),
        ("ChatGPT", ["com.openai.chat", "com.openai.codex"], "/Applications/ChatGPT.app"),
        ("Claude", ["com.anthropic.claudefordesktop"], "/Applications/Claude.app"),
        ("Cursor", ["com.todesktop.230313mzl4w4u92"], "/Applications/Cursor.app"),
        ("Gemini", ["com.google.GeminiMacOS"], "/Applications/Gemini.app"),
        ("微信", ["com.tencent.xinWeChat", "com.tencent.xinwechat"], "/Applications/WeChat.app"),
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
        onOpenFullShelf: @escaping @MainActor () -> Void,
        onOpenTopShelf: (@MainActor () -> Void)? = nil
    ) {
        self.preferences = preferences
        self.pinnedStore = pinnedStore
        self.skinStore = skinStore
        self.screenshotStore = screenshotStore
        self.onOpenFullShelf = onOpenFullShelf
        self.onOpenTopShelf = onOpenTopShelf
        self.model.skinStore = skinStore
        self.isStarted = true

        observeDependencies(preferences: preferences, pinnedStore: pinnedStore, skinStore: skinStore)
        installScreenObserverIfNeeded()
        refreshRelayTargets()
        syncActiveSkinModel()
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
        isRepositioningDrag = false
        model.isRepositioning = false
        if didPushClosedHandCursor {
            NSCursor.pop()
            didPushClosedHandCursor = false
        }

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
        syncActiveSkinModel()
        if let skin = model.activeTopSkin {
            perimeterVenomController.updateSkin(skin)
        }
        if let panel {
            panel.appearance = resolvedAppearance()
            updateRootView()
            syncPerimeterVenom(welcomePulse: false)
        }
    }

    private func syncActiveSkinModel() {
        let topSkin = resolvedActiveSkin()
        let setName = resolvedActiveTriEdgeSetName()
        if model.activeTopSkin != topSkin {
            model.activeTopSkin = topSkin
        }
        if model.activeTriEdgeSetName != setName {
            model.activeTriEdgeSetName = setName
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

        // 2. Non-image local files/folders -> pin to the current Workspace Dock & record in Island Drop Shelf
        let otherFiles = payload.fileURLs.filter {
            !EdgeAppDropStaging.isImageExtension($0.pathExtension)
        }
        if !otherFiles.isEmpty {
            if let side = preferences?.preferredWorkspaceSide() {
                _ = pinnedStore?.pin(droppedURLs: otherFiles, droppedStrings: [], side: side)
            }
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
            if let side = preferences?.preferredWorkspaceSide() {
                _ = pinnedStore?.pin(droppedURLs: payload.webURLs, droppedStrings: [], side: side)
            }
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
            if let side = preferences?.preferredWorkspaceSide() {
                _ = pinnedStore?.pin(droppedURLs: [], droppedStrings: payload.strings, side: side)
            }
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

    public func notifyNewScreenshotCaptured(filename: String) {
        guard isStarted, preferences?.dynamicIslandEnabled == true else { return }
        flashNotice("已捕获新截图", isSuccess: true, durationMilliseconds: 3600)
        perimeterVenomController.triggerWelcomePulse(normalizedArcPosition: 0.5, amplitudeScale: 0.88)
    }

    private func flashNotice(
        _ text: String,
        isSuccess: Bool = false,
        durationMilliseconds: Int = 2200
    ) {
        noticeClearTask?.cancel()
        model.statusNotice = text
        model.statusNoticeIsSuccess = isSuccess
        noticeClearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(durationMilliseconds))
            guard !Task.isCancelled, let self else { return }
            self.model.statusNotice = nil
            self.model.statusNoticeIsSuccess = false
        }
    }

    // MARK: - Panel Layout, Hover Dwell & Outer-Perimeter Venom Linkage

    private func currentTelemetry() -> EdgeDynamicIslandTelemetrySnapshot {
        EdgeDynamicIslandTelemetrySnapshot(
            stashedDropCount: model.stashedDrops.count,
            isDropTargeted: model.isDropTargeted,
            isRelayingDrop: false,
            isTendederoRunning: EdgeDeckPreferences.detectTendederoRunning()
        )
    }

    private func syncVisibilityAndLayout(animated: Bool, welcomePulse: Bool = false) {
        guard isStarted,
              let preferences,
              preferences.dynamicIslandEnabled,
              !isSuppressedByTopDrawer else {
            perimeterVenomController.detach()
            removeDragProximityMonitors()
            removeGlobalClickOutsideMonitor()
            panel?.orderOut(nil)
            return
        }

        guard let placement = EdgeDisplayTopologyManager.shared.placement(for: .top, preferences: preferences),
              let targetScreen = activeTargetScreen() else {
            perimeterVenomController.detach()
            removeDragProximityMonitors()
            removeGlobalClickOutsideMonitor()
            panel?.orderOut(nil)
            return
        }
        let notch = EdgeNotchSpec.resolve(for: targetScreen)
        let telemetry = currentTelemetry()
        let effectiveOffset = isRepositioningDrag
            ? liveHorizontalOffset
            : CGFloat(preferences.dynamicIslandHorizontalOffset)
        let nextLayout = EdgeDynamicIslandGeometry.resolveLayout(
            state: model.state,
            notch: notch,
            telemetry: telemetry,
            autoHideOnNonNotch: preferences.dynamicIslandAutoHideOnNonNotch,
            horizontalOffset: effectiveOffset
        )
        // For staggered/stacked displays, never cover the inter-screen passage
        // with the interactive island. Retain its enabled preference so it
        // automatically returns on reconnect or a new binding.
        guard placement.permitsTopStrip(nextLayout.frame) else {
            perimeterVenomController.detach()
            removeDragProximityMonitors()
            removeGlobalClickOutsideMonitor()
            panel?.orderOut(nil)
            return
        }
        liveHorizontalOffset = nextLayout.effectiveHorizontalOffset(relativeTo: notch)
        model.horizontalOffset = liveHorizontalOffset
        model.layout = nextLayout
        syncActiveSkinModel()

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
                ctx.duration = 0.28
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
            onOpenTopShelf: { [weak self] in
                guard let self else { return }
                self.transition(to: .compact, animated: false)
                if let onOpenTopShelf = self.onOpenTopShelf {
                    onOpenTopShelf()
                } else {
                    self.onOpenFullShelf?()
                }
            },
            onCollapse: { [weak self] in
                self?.transition(to: .compact, animated: true)
            },
            onRepositionDragChanged: { [weak self] in
                self?.handleRepositionDragChanged()
            },
            onRepositionDragEnded: { [weak self] in
                self?.handleRepositionDragEnded()
            },
            onResetHorizontalPosition: { [weak self] in
                self?.handleResetHorizontalPosition()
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

    // MARK: - Horizontal Reposition Dragging & Center Reset

    private func handleRepositionDragChanged() {
        guard isStarted, let preferences, let panel else { return }
        let mouseX = NSEvent.mouseLocation.x
        let notch = EdgeNotchSpec.resolve(for: panel.screen ?? activeTargetScreen())
        let telemetry = currentTelemetry()

        if !isRepositioningDrag {
            isRepositioningDrag = true
            model.isRepositioning = true
            hoverExpandTask?.cancel()
            hoverExpandTask = nil
            hoverCollapseTask?.cancel()
            hoverCollapseTask = nil
            dragStartScreenX = mouseX
            dragStartHorizontalOffset = model.layout.effectiveHorizontalOffset(relativeTo: notch)
            dragDidSnapToCenter = abs(dragStartHorizontalOffset) < 1
            if !didPushClosedHandCursor {
                NSCursor.closedHand.push()
                didPushClosedHandCursor = true
            }
        }

        let rawOffset = dragStartHorizontalOffset + (mouseX - dragStartScreenX)
        let snappedOffset = EdgeDynamicIslandGeometry.clampHorizontalOffset(
            rawOffset,
            state: model.state,
            notch: notch,
            telemetry: telemetry,
            autoHideOnNonNotch: preferences.dynamicIslandAutoHideOnNonNotch,
            snapToCenter: true
        )
        if abs(snappedOffset) < 1 && !dragDidSnapToCenter {
            dragDidSnapToCenter = true
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
        } else if abs(snappedOffset) >= 1 {
            dragDidSnapToCenter = false
        }

        liveHorizontalOffset = snappedOffset
        model.horizontalOffset = snappedOffset

        let nextLayout = EdgeDynamicIslandGeometry.resolveLayout(
            state: model.state,
            notch: notch,
            telemetry: telemetry,
            autoHideOnNonNotch: preferences.dynamicIslandAutoHideOnNonNotch,
            horizontalOffset: snappedOffset
        )
        model.layout = nextLayout
        panel.setFrame(nextLayout.frame, display: true)
    }

    private func handleRepositionDragEnded() {
        guard isRepositioningDrag else { return }
        isRepositioningDrag = false
        model.isRepositioning = false
        if didPushClosedHandCursor {
            NSCursor.pop()
            didPushClosedHandCursor = false
        }
        let finalOffset = Double(liveHorizontalOffset.rounded())
        if preferences?.dynamicIslandHorizontalOffset != finalOffset {
            preferences?.dynamicIslandHorizontalOffset = finalOffset
        }
        syncPerimeterVenom(welcomePulse: false)
        if !isMouseInside && model.state == .peek {
            if let panel, panel.frame.contains(NSEvent.mouseLocation) {
                return
            }
            scheduleHoverCollapse(delayNanoseconds: 280_000_000)
        }
    }

    private func handleResetHorizontalPosition() {
        liveHorizontalOffset = 0
        model.horizontalOffset = 0
        preferences?.dynamicIslandHorizontalOffset = 0
        syncVisibilityAndLayout(animated: true)
        flashNotice("已居中重置位置")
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
        guard !model.isDropTargeted && !isRepositioningDrag else { return }
        switch model.state {
        case .peek:
            scheduleHoverCollapse(delayNanoseconds: 280_000_000)
        case .expanded:
            scheduleHoverCollapse(delayNanoseconds: 420_000_000)
        case .compact:
            break
        }
    }

    private func scheduleHoverCollapse(delayNanoseconds: UInt64) {
        hoverCollapseTask?.cancel()
        hoverCollapseTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delayNanoseconds)
            guard !Task.isCancelled,
                  let self,
                  !self.isMouseInside,
                  !self.model.isDropTargeted,
                  !self.isRepositioningDrag else { return }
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
            if model.state != .expanded {
                transition(to: .expanded, animated: true)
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
            if !isMouseInside && model.state != .compact {
                scheduleHoverCollapse(delayNanoseconds: 300_000_000)
            } else {
                syncVisibilityAndLayout(animated: true)
            }
        }
    }

    /// Lightweight zero-TCC `.leftMouseDragged` proximity wake: when dragging a file/image within `72pt`
    /// of the top center of the screen, pre-expands the razor strip horizontally to `.peek` so it's effortless to drop!
    private func evaluateSystemDragProximity(mouseLocation: CGPoint) {
        guard isStarted,
              !isRepositioningDrag,
              NSEvent.pressedMouseButtons != 0,
              let screen = activeTargetScreen() else { return }
        let distFromTop = screen.frame.maxY - mouseLocation.y
        let islandCenterX = panel?.frame.midX ?? model.layout.frame.midX
        let proximityHalfWidth = max(240, model.layout.frame.width * 0.5 + 140)
        let distFromIsland = abs(mouseLocation.x - islandCenterX)
        if distFromTop >= -4 && distFromTop <= 72 && distFromIsland <= proximityHalfWidth {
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

        preferences.$displayBindings
            .map { $0[EdgeDockSide.top.rawValue] }
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in self?.syncVisibilityAndLayout(animated: false) }
            }
            .store(in: &cancellables)

        preferences.$dynamicIslandEnabled
            .combineLatest(preferences.$dynamicIslandAutoHideOnNonNotch, preferences.$dynamicIslandHorizontalOffset)
            .dropFirst()
            .sink { [weak self] _, _, _ in
                Task { @MainActor [weak self] in
                    guard let self, !self.isRepositioningDrag else { return }
                    self.syncVisibilityAndLayout(animated: true)
                }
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
            .combineLatest(preferences.$activeSkinID, preferences.$triEdgeSkinLinkingEnabled)
            .dropFirst()
            .sink { [weak self] _, _, _ in
                Task { @MainActor in self?.refreshAppearance() }
            }
            .store(in: &cancellables)

        skinStore.$activeSkinID
            .combineLatest(skinStore.$skins, skinStore.$triEdgeSets)
            .dropFirst()
            .sink { [weak self] _, _, _ in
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
        let pinnedApps: [EdgeAppDropTargetDescriptor] = (pinnedStore?.items ?? []).compactMap { item in
            guard item.kind == .application,
                  let desc = EdgeAppDropTargetDescriptor(pinnedItem: item),
                  FileManager.default.fileExists(atPath: desc.appPath) else {
                return nil
            }
            return desc
        }

        // 1. Prioritize Antigravity / ChatGPT / Claude first so .peek shows the core AI quick-send pills immediately
        for candidate in Self.fallbackRelayCandidates.prefix(3) {
            if let pinned = pinnedApps.first(where: {
                $0.appName.caseInsensitiveCompare(candidate.name) == .orderedSame
                    || $0.appPath == candidate.defaultPath
                    || candidate.bundleIDs.contains($0.bundleIdentifier ?? "")
            }) {
                let stdPath = URL(fileURLWithPath: pinned.appPath).standardizedFileURL.path
                if seenPaths.insert(stdPath).inserted {
                    resolved.append(pinned)
                }
                continue
            }
            if let url = resolveAppURL(defaultPath: candidate.defaultPath, bundleIDs: candidate.bundleIDs) {
                let stdPath = url.standardizedFileURL.path
                if seenPaths.insert(stdPath).inserted {
                    resolved.append(
                        EdgeAppDropTargetDescriptor(
                            id: "island-relay-\(candidate.bundleIDs.first ?? candidate.name.lowercased())",
                            appName: candidate.name,
                            appPath: stdPath,
                            bundleIdentifier: candidate.bundleIDs.first
                        )
                    )
                }
            }
        }

        // 2. Append user-pinned applications
        for pinned in pinnedApps {
            let stdPath = URL(fileURLWithPath: pinned.appPath).standardizedFileURL.path
            if seenPaths.insert(stdPath).inserted {
                resolved.append(pinned)
            }
            if resolved.count >= 6 { break }
        }

        // 3. Fill remaining slots with additional AI / collaboration candidates (Cursor, Gemini, WeChat)
        if resolved.count < 5 {
            for candidate in Self.fallbackRelayCandidates.dropFirst(3) {
                if let url = resolveAppURL(defaultPath: candidate.defaultPath, bundleIDs: candidate.bundleIDs) {
                    let stdPath = url.standardizedFileURL.path
                    if seenPaths.insert(stdPath).inserted {
                        resolved.append(
                            EdgeAppDropTargetDescriptor(
                                id: "island-relay-\(candidate.bundleIDs.first ?? candidate.name.lowercased())",
                                appName: candidate.name,
                                appPath: stdPath,
                                bundleIdentifier: candidate.bundleIDs.first
                            )
                        )
                    }
                }
                if resolved.count >= 6 { break }
            }
        }

        model.relayTargets = Array(resolved.prefix(6))
    }

    private func resolveAppURL(defaultPath: String, bundleIDs: [String]) -> URL? {
        if FileManager.default.fileExists(atPath: defaultPath) {
            return URL(fileURLWithPath: defaultPath)
        }
        for bid in bundleIDs {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid) {
                return url
            }
        }
        return nil
    }

    private func resolvedActiveSkin() -> EdgeSkinDefinition? {
        guard let preferences else { return skinStore?.activeSkin }
        if preferences.appearanceMode == .system, preferences.edgeSkinOverrides[EdgeDockSide.top.rawValue] == nil {
            return nil
        }
        let baseID = preferences.activeSkinID
        let override = preferences.edgeSkinOverrides[EdgeDockSide.top.rawValue]
            .flatMap { skinStore?.skin(for: $0) == nil ? nil : $0 }
        let topSkinID = override ?? skinStore?.resolvedSkinID(
            for: .top,
            baseSkinID: baseID,
            triEdgeLinkingEnabled: preferences.triEdgeSkinLinkingEnabled
        ) ?? baseID
        return skinStore?.skin(for: topSkinID)
            ?? EdgeSkinPresets.preset(id: topSkinID)
            ?? EdgeSkinPresets.preset(forLegacyAppearance: preferences.appearanceMode)
    }

    private func resolvedActiveTriEdgeSetName() -> String? {
        guard let preferences, let skinStore else { return nil }
        if !preferences.edgeSkinOverrides.isEmpty {
            return skinStore.triEdgeSets.first { suite in
                EdgeDockSide.allCases.allSatisfy {
                    preferences.edgeSkinOverrides[$0.rawValue] == suite.edges.skinID(for: $0)
                }
            }?.setName
        }
        guard preferences.appearanceMode != .system, preferences.triEdgeSkinLinkingEnabled else { return nil }
        let baseID = skinStore.activeSkinID
        return skinStore.triEdgeSet(containing: baseID)?.setName
    }

    private func resolvedAppearance() -> NSAppearance? {
        if preferences?.appearanceMode == .system, preferences?.edgeSkinOverrides[EdgeDockSide.top.rawValue] == nil {
            return nil
        }
        if let skin = resolvedActiveSkin() {
            return NSAppearance(named: skin.isDark ? .darkAqua : .aqua)
        }
        return NSAppearance(named: .darkAqua)
    }

    private func activeTargetScreen() -> NSScreen? {
        EdgeDisplayTopologyManager.shared.screen(for: .top, preferences: preferences)
    }

    private func installScreenObserverIfNeeded() {
        guard screenObserver == nil else { return }
        screenObserver = NotificationCenter.default.addObserver(
            forName: EdgeDisplayTopologyManager.didChangeNotification,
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
        skinStore: EdgeSkinStore = .shared,
        triEdgeSetName: String? = nil,
        outputURL: URL
    ) throws {
        let cleanSkin = EdgeSkinSanitizer.sanitize(skin)
        let scale: CGFloat = 2.0
        let canvasSize = CGSize(width: 920, height: 240)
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
            auxiliaryLeftWidth: hasHardwareNotch ? 364 : nil,
            auxiliaryRightWidth: hasHardwareNotch ? 364 : nil,
            backingScaleFactor: scale
        )
        let telemetry = EdgeDynamicIslandTelemetrySnapshot(
            stashedDropCount: state == .compact ? 0 : 2,
            isDropTargeted: false
        )
        let layout = EdgeDynamicIslandGeometry.resolveLayout(
            state: state,
            notch: notchSpec,
            telemetry: telemetry
        )

        let snapModel = EdgeDynamicIslandModel(layout: layout, skinStore: skinStore)
        snapModel.state = state
        snapModel.isDropTargeted = false
        snapModel.activeTopSkin = cleanSkin
        snapModel.activeTriEdgeSetName = triEdgeSetName ?? skinStore.triEdgeSet(containing: cleanSkin.id)?.setName
        snapModel.stashedDrops = [
            EdgeIslandDropItem(kind: .image, title: "Design-Spec.png", target: "/tmp/Design-Spec.png"),
            EdgeIslandDropItem(kind: .file, title: "Prompt.md", target: "/tmp/Prompt.md"),
        ]
        snapModel.relayTargets = [
            EdgeAppDropTargetDescriptor(id: "antigravity", appName: "Antigravity", appPath: "/Applications/Antigravity.app"),
            EdgeAppDropTargetDescriptor(id: "chatgpt", appName: "ChatGPT", appPath: "/Applications/ChatGPT.app"),
            EdgeAppDropTargetDescriptor(id: "claude", appName: "Claude", appPath: "/Applications/Claude.app"),
            EdgeAppDropTargetDescriptor(id: "cursor", appName: "Cursor", appPath: "/Applications/Cursor.app"),
            EdgeAppDropTargetDescriptor(id: "wechat", appName: "微信", appPath: "/Applications/WeChat.app"),
        ]

        let swiftUIView = EdgeDynamicIslandView(
            model: snapModel,
            onPrimaryTap: {},
            onPasteClipboardDrop: {},
            onActivateStashedItem: { _ in },
            onRelayLatestToApp: { _ in },
            onClearStashedItems: {},
            onOpenFullShelf: {},
            onOpenTopShelf: {},
            onCollapse: {},
            onRepositionDragChanged: {},
            onRepositionDragEnded: {},
            onResetHorizontalPosition: {}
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
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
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
