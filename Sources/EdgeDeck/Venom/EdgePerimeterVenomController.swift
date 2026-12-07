import AppKit
import CoreGraphics
import EdgeDeckCore
import Foundation
import QuartzCore

@MainActor
private protocol EdgePerimeterVenomFrameDriver: AnyObject {
    func invalidate()
}

#if compiler(>=5.9)
@available(macOS 14.0, *)
@MainActor
private final class EdgePerimeterCADisplayLinkTrampoline: NSObject {
    weak var driver: EdgePerimeterCADisplayLinkDriver?

    @objc func handleTick(_ link: CADisplayLink) {
        guard let driver else {
            link.invalidate()
            return
        }
        driver.tick(link)
    }
}

@available(macOS 14.0, *)
@MainActor
private final class EdgePerimeterCADisplayLinkDriver: EdgePerimeterVenomFrameDriver {
    private var displayLink: CADisplayLink?
    private let trampoline = EdgePerimeterCADisplayLinkTrampoline()
    private let onTick: @MainActor (Double) -> Void
    private var lastTimestamp: CFTimeInterval = 0

    init(view: NSView, onTick: @escaping @MainActor (Double) -> Void) {
        self.onTick = onTick
        trampoline.driver = self
        let link = view.displayLink(
            target: trampoline,
            selector: #selector(EdgePerimeterCADisplayLinkTrampoline.handleTick(_:))
        )
        link.add(to: .main, forMode: .common)
        self.displayLink = link
    }

    func tick(_ link: CADisplayLink) {
        let now = link.timestamp > 0 ? link.timestamp : CACurrentMediaTime()
        let dt: Double
        if lastTimestamp > 0 {
            dt = min(max(now - lastTimestamp, 1.0 / 240.0), 1.0 / 15.0)
        } else if link.targetTimestamp > link.timestamp {
            dt = min(max(link.targetTimestamp - link.timestamp, 1.0 / 240.0), 1.0 / 15.0)
        } else {
            dt = 1.0 / 60.0
        }
        lastTimestamp = now
        onTick(dt)
    }

    func invalidate() {
        displayLink?.invalidate()
        displayLink = nil
        trampoline.driver = nil
    }
}
#endif

@MainActor
private final class EdgePerimeterTimerDriver: EdgePerimeterVenomFrameDriver {
    private var timer: DispatchSourceTimer?
    private var lastTimestamp: CFTimeInterval = CACurrentMediaTime()

    init(onTick: @escaping @MainActor (Double) -> Void) {
        let source = DispatchSource.makeTimerSource(queue: .main)
        source.schedule(deadline: .now() + .milliseconds(8), repeating: .milliseconds(8), leeway: .milliseconds(2))
        source.setEventHandler { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let now = CACurrentMediaTime()
                let dt = min(max(now - self.lastTimestamp, 1.0 / 240.0), 1.0 / 15.0)
                self.lastTimestamp = now
                onTick(dt)
            }
        }
        self.timer = source
        source.resume()
    }

    func invalidate() {
        timer?.setEventHandler {}
        timer?.cancel()
        timer = nil
    }
}

private final class EdgePerimeterPassThroughPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// CoreAnimation surface rendering the 3-side outer-perimeter Venom membrane clipped strictly
/// to the exterior of the host panel's G2 architectural silhouette.
@MainActor
private final class EdgePerimeterVenomCanvasView: NSView {
    let exteriorGroupLayer = CALayer()
    let exteriorMaskLayer = CAShapeLayer()
    let fillLayer = CAShapeLayer()
    let rimLayer = CAShapeLayer()
    let sheenLayer = CAShapeLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let root = CALayer()
        root.backgroundColor = NSColor.clear.cgColor
        root.masksToBounds = false
        layer = root
        wantsLayer = true

        exteriorMaskLayer.fillRule = .evenOdd
        exteriorMaskLayer.fillColor = NSColor.black.cgColor
        exteriorMaskLayer.actions = [
            "path": NSNull(),
            "bounds": NSNull(),
            "position": NSNull(),
        ]

        fillLayer.fillRule = .nonZero
        fillLayer.strokeColor = nil
        fillLayer.actions = [
            "path": NSNull(),
            "fillColor": NSNull(),
            "bounds": NSNull(),
            "position": NSNull(),
        ]

        rimLayer.fillColor = nil
        rimLayer.lineWidth = 1.35
        rimLayer.lineCap = .round
        rimLayer.lineJoin = .round
        rimLayer.shadowOffset = .zero
        rimLayer.actions = [
            "path": NSNull(),
            "strokeColor": NSNull(),
            "shadowColor": NSNull(),
            "shadowOpacity": NSNull(),
            "shadowRadius": NSNull(),
        ]

        sheenLayer.fillColor = nil
        sheenLayer.lineWidth = 0.85
        sheenLayer.lineCap = .round
        sheenLayer.lineJoin = .round
        sheenLayer.actions = [
            "path": NSNull(),
            "strokeColor": NSNull(),
        ]

        exteriorGroupLayer.masksToBounds = false
        exteriorGroupLayer.addSublayer(fillLayer)
        exteriorGroupLayer.addSublayer(rimLayer)
        exteriorGroupLayer.addSublayer(sheenLayer)
        exteriorGroupLayer.mask = exteriorMaskLayer
        exteriorGroupLayer.actions = [
            "bounds": NSNull(),
            "position": NSNull(),
        ]

        root.addSublayer(exteriorGroupLayer)
        updateContentsScale(2.0)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        syncSublayerFrames()
    }

    func updateContentsScale(_ scale: CGFloat) {
        let safeScale = max(1.0, scale.isFinite ? scale : 2.0)
        layer?.contentsScale = safeScale
        exteriorGroupLayer.contentsScale = safeScale
        exteriorMaskLayer.contentsScale = safeScale
        fillLayer.contentsScale = safeScale
        rimLayer.contentsScale = safeScale
        sheenLayer.contentsScale = safeScale
    }

    func applySkin(
        _ skin: EdgeSkinDefinition,
        tuning: EdgePerimeterVenomTuning = .balanced,
        isDragBoosted: Bool = false
    ) {
        let clean = EdgeSkinSanitizer.sanitize(skin)
        let glowGain = min(max(tuning.glowIntensity.isFinite ? tuning.glowIntensity : 1.0, 0.30), 2.00)
        let skinGlow = min(max(clean.liquid.glowOpacity, 0.0), 1.0)
        let effectiveGlow = min(max(skinGlow * glowGain, 0.08), 2.0)
        let boost: Double = isDragBoosted ? 0.16 : 0.0
        let baseAlpha = CGFloat(min(0.96, clean.material.baseTintOpacity + boost * 0.5))
        let accentAlpha = CGFloat(min(1.0, max(0.22, 0.18 + effectiveGlow * 0.58 + boost)))
        let accentCG = EdgeChromePalette.cgColor(hexString: clean.palette.accentHex, alpha: accentAlpha)
        let glowShadowCG = EdgeChromePalette.cgColor(hexString: clean.palette.accentHex, alpha: 1.0)
        let sheenAlpha: CGFloat = clean.isDark
            ? CGFloat(min(0.90, max(0.10, 0.14 + effectiveGlow * 0.36 + boost)))
            : CGFloat(min(0.94, max(0.20, 0.32 + effectiveGlow * 0.28 + boost)))

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fillLayer.fillColor = EdgeChromePalette.cgColor(
            hexString: clean.palette.baseHex,
            alpha: baseAlpha
        )
        rimLayer.lineWidth = CGFloat(min(2.20, max(1.00, 1.00 + glowGain * 0.42 + (isDragBoosted ? 0.18 : 0))))
        rimLayer.strokeColor = accentCG
        rimLayer.shadowColor = glowShadowCG
        rimLayer.shadowOpacity = Float(min(1.0, max(0.10, effectiveGlow * 0.72 + boost)))
        rimLayer.shadowRadius = CGFloat(min(12.0, max(1.6, 1.6 + effectiveGlow * 4.8 + (isDragBoosted ? 1.4 : 0))))
        sheenLayer.strokeColor = NSColor.white.withAlphaComponent(sheenAlpha).cgColor
        CATransaction.commit()
    }

    func updateGeometry(
        table: EdgePerimeterContourTable,
        state: EdgeVenomSpringState,
        skin: EdgeSkinDefinition,
        maxOutwardReach: CGFloat,
        isDragBoosted: Bool,
        config: EdgeVenomPhysicsConfig
    ) {
        let rect = bounds
        guard rect.width > 2, rect.height > 2, !table.samples.isEmpty else {
            clearPaths()
            return
        }

        let geometry = EdgePerimeterVenomSampler.buildGeometry(
            table: table,
            haloBounds: rect,
            state: state,
            liquid: skin.liquid,
            maxOutwardReach: maxOutwardReach,
            isDragBoosted: isDragBoosted,
            config: config
        )

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        syncSublayerFrames()
        exteriorMaskLayer.path = geometry.exteriorEvenOddClipPath
        fillLayer.path = geometry.meniscusFillPath
        rimLayer.path = geometry.outerRimPath
        sheenLayer.path = geometry.innerSheenPath
        CATransaction.commit()
    }

    func clearPaths() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        exteriorMaskLayer.path = nil
        fillLayer.path = nil
        rimLayer.path = nil
        sheenLayer.path = nil
        CATransaction.commit()
    }

    func tearDownLayers() {
        clearPaths()
        exteriorGroupLayer.mask = nil
        fillLayer.removeFromSuperlayer()
        rimLayer.removeFromSuperlayer()
        sheenLayer.removeFromSuperlayer()
        exteriorGroupLayer.removeFromSuperlayer()
    }

    private func syncSublayerFrames() {
        guard let root = layer else { return }
        let b = bounds
        root.frame = b
        exteriorGroupLayer.frame = b
        exteriorMaskLayer.frame = b
        fillLayer.frame = b
        rimLayer.frame = b
        sheenLayer.frame = b
    }
}

/// Companion outer-perimeter 3-side Venom liquid membrane controller (`上/外/下` for vertical decks,
/// `左/下/右` for top decks & Dynamic Island).
///
/// Hard guarantees:
/// - `ignoresMouseEvents = true` pass-through halo window -> zero click/scroll occlusion & zero change to `hostPanel.frame`.
/// - Even-odd exterior clip mask -> zero pixels drawn inside the host panel's interior UI.
/// - Demand-driven `CADisplayLink` / timer stops & hides halo panel immediately when `springState.isSettled == true` (`0 FPS / 0.0% CPU`).
@MainActor
public final class EdgePerimeterVenomController: NSObject {
    public private(set) var side: EdgeDockSide
    public private(set) var tuning: EdgePerimeterVenomTuning
    public private(set) var config: EdgeVenomPhysicsConfig
    public private(set) var skin: EdgeSkinDefinition
    public private(set) var isEnabled: Bool
    public private(set) var isDragBoosted: Bool = false
    public private(set) var springState: EdgeVenomSpringState = EdgeVenomSpringState()
    public private(set) var contourTable: EdgePerimeterContourTable?
    public private(set) var activeFrameCount: Int = 0

    public var isHaloVisible: Bool {
        haloPanel?.isVisible == true
    }

    public var isAnimating: Bool {
        frameDriver != nil
    }

    private let haloOutset: CGFloat
    private let reduceMotionProvider: @MainActor () -> Bool

    private weak var hostWindow: NSWindow?
    private var architecturalMetrics: EdgeArchitecturalMetrics
    private var haloPanel: EdgePerimeterPassThroughPanel?
    private var canvasView: EdgePerimeterVenomCanvasView?
    private var frameDriver: (any EdgePerimeterVenomFrameDriver)?

    private var localMouseMonitor: Any?
    private var globalMouseMonitor: Any?
    private var windowMoveObserver: NSObjectProtocol?
    private var windowResizeObserver: NSObjectProtocol?
    private var accessibilityObserver: NSObjectProtocol?

    private var currentHaloFrame: CGRect = .zero
    private var isPointerEngaged: Bool = false
    private var isPulseActive: Bool = false
    private var pulseDecayTask: Task<Void, Never>?
    private var lastPointerScreenLocation: CGPoint?
    private var stationaryFrameCount: Int = 0

    private static let stationaryFrameLimit: Int = 65

    public init(
        side: EdgeDockSide,
        skin: EdgeSkinDefinition = EdgeSkinPresets.obsidian,
        tuning: EdgePerimeterVenomTuning = .balanced,
        isEnabled: Bool = true,
        metrics: EdgeArchitecturalMetrics = EdgeArchitecturalMetrics(),
        haloOutset: CGFloat = EdgePerimeterVenomSampler.defaultHaloOutset,
        config: EdgeVenomPhysicsConfig? = nil,
        reduceMotionProvider: (@MainActor () -> Bool)? = nil
    ) {
        self.side = side
        self.skin = EdgeSkinSanitizer.sanitize(skin)
        self.tuning = tuning
        self.isEnabled = isEnabled
        self.architecturalMetrics = metrics
        self.haloOutset = max(16, haloOutset)
        self.config = config ?? tuning.resolvedPhysicsConfig()
        self.reduceMotionProvider = reduceMotionProvider ?? {
            NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        }
        super.init()
    }

    /// Attaches the 3-side outer Venom membrane to a visible host panel without altering `hostWindow.frame`.
    public func attach(
        to hostWindow: NSWindow,
        side: EdgeDockSide,
        metrics: EdgeArchitecturalMetrics? = nil,
        skin: EdgeSkinDefinition? = nil,
        tuning: EdgePerimeterVenomTuning? = nil,
        welcomePulse: Bool = false
    ) {
        self.hostWindow = hostWindow
        self.side = side
        if let metrics {
            self.architecturalMetrics = metrics
        }
        if let skin {
            self.skin = EdgeSkinSanitizer.sanitize(skin)
        }
        if let tuning {
            self.tuning = tuning
            self.config = tuning.resolvedPhysicsConfig()
        }

        guard shouldPermitEffect() else {
            detach()
            return
        }

        rebuildContourTable(forHostFrame: hostWindow.frame)
        installWindowObservers(for: hostWindow)
        installPointerMonitorsIfNeeded()
        installAccessibilityObserverIfNeeded()
        canvasView?.applySkin(self.skin, tuning: self.tuning, isDragBoosted: isDragBoosted)

        if welcomePulse {
            triggerWelcomePulse()
        } else {
            evaluatePointer(screenPoint: NSEvent.mouseLocation)
        }
    }

    /// Updates architectural contour metrics or host frame while already attached (e.g., panel resize or Dynamic Island state transition).
    public func syncHostGeometry(
        hostFrame: CGRect? = nil,
        side: EdgeDockSide? = nil,
        metrics: EdgeArchitecturalMetrics? = nil
    ) {
        if let side {
            self.side = side
        }
        if let metrics {
            self.architecturalMetrics = metrics
        }
        guard let targetFrame = hostFrame ?? hostWindow?.frame, targetFrame.width > 2, targetFrame.height > 2 else {
            return
        }
        let previousTotal = contourTable?.totalArcLength ?? 0
        rebuildContourTable(forHostFrame: targetFrame)
        if let newTotal = contourTable?.totalArcLength, previousTotal > 1, newTotal > 1 {
            let ratio = min(max(springState.centerOffset / previousTotal, 0.0), 1.0)
            springState.centerOffset = ratio * newTotal
            springState.targetCenter = min(max(springState.targetCenter / previousTotal, 0.0), 1.0) * newTotal
        }
        if haloPanel?.isVisible == true {
            syncVisualFrame()
        }
    }

    public func setEnabled(_ enabled: Bool) {
        guard isEnabled != enabled else {
            if !enabled {
                detach()
            }
            return
        }
        isEnabled = enabled
        if !enabled {
            detach()
        } else if let hostWindow, hostWindow.isVisible {
            attach(to: hostWindow, side: side, metrics: architecturalMetrics, skin: skin)
        }
    }

    public func updateSkin(_ skin: EdgeSkinDefinition) {
        self.skin = EdgeSkinSanitizer.sanitize(skin)
        canvasView?.applySkin(self.skin, tuning: self.tuning, isDragBoosted: isDragBoosted)
        if haloPanel?.isVisible == true {
            syncVisualFrame()
        }
    }

    /// Applies updated 3-axis Venom tuning (`maxProtrusionPt`, `dampingRatio`, `glowIntensity`) live,
    /// optionally firing a brief tactile preview pulse when the host panel is currently visible.
    public func updateTuning(_ nextTuning: EdgePerimeterVenomTuning, previewPulse: Bool = false) {
        self.tuning = nextTuning
        self.config = nextTuning.resolvedPhysicsConfig()
        canvasView?.applySkin(self.skin, tuning: self.tuning, isDragBoosted: isDragBoosted)
        if isPointerEngaged {
            springState.targetAmplitude = min(springState.targetAmplitude, config.maxAmplitude)
        }
        if previewPulse, let host = hostWindow, host.isVisible, shouldPermitEffect() {
            triggerWelcomePulse(normalizedArcPosition: 0.5, amplitudeScale: 0.92)
        } else if haloPanel?.isVisible == true {
            syncVisualFrame()
        }
    }

    public func setDragBoosted(_ boosted: Bool, screenLocation: CGPoint? = nil) {
        guard isDragBoosted != boosted else {
            if boosted, let screenLocation {
                evaluatePointer(screenPoint: screenLocation)
            }
            return
        }
        isDragBoosted = boosted
        canvasView?.applySkin(skin, tuning: tuning, isDragBoosted: boosted)
        if boosted {
            evaluatePointer(screenPoint: screenLocation ?? NSEvent.mouseLocation)
        } else if !isPointerEngaged && !isPulseActive {
            springState.disengage()
            if springState.isSettled {
                settleToIdle()
            }
        }
    }

    /// Fires a brief organic ripple along the outer contour (e.g., on drawer reveal or drop arrival)
    /// that automatically decays back to 0 FPS sleep.
    public func triggerWelcomePulse(normalizedArcPosition: Double = 0.5, amplitudeScale: Double = 0.62) {
        guard shouldPermitEffect(), let table = contourTable, table.totalArcLength > 8 else { return }
        pulseDecayTask?.cancel()
        isPulseActive = true
        let clampedPos = min(max(normalizedArcPosition, 0.14), 0.86)
        let arcTarget = clampedPos * table.totalArcLength
        if springState.amplitude < 0.2 {
            springState.centerOffset = arcTarget
            springState.centerVelocity = 0
        }
        springState.engage(
            targetAmplitude: config.maxAmplitude * min(max(amplitudeScale, 0.2), 1.15),
            targetCenter: arcTarget
        )
        ensureHaloPanelIfNeeded()
        startDriverIfNeeded()
        syncVisualFrame()

        pulseDecayTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, let self else { return }
            self.isPulseActive = false
            if !self.isPointerEngaged {
                self.springState.disengage()
            }
        }
    }

    /// Immediately stops all monitors, timers, and CoreAnimation layers when the host panel hides.
    public func detach() {
        pulseDecayTask?.cancel()
        pulseDecayTask = nil
        isPulseActive = false
        isPointerEngaged = false
        isDragBoosted = false
        stopDisplayLink()
        removePointerMonitors()
        removeWindowObservers()
        removeAccessibilityObserver()
        springState.snapToRest()

        if let halo = haloPanel {
            halo.parent?.removeChildWindow(halo)
            halo.orderOut(nil)
            halo.contentView = nil
        }
        canvasView?.tearDownLayers()
        canvasView = nil
        haloPanel = nil
        contourTable = nil
        hostWindow = nil
    }

    /// Deterministic pointer evaluation hook for headless unit tests.
    public func evaluatePointerForTesting(screenPoint: CGPoint, hostFrame: CGRect) {
        rebuildContourTable(forHostFrame: hostFrame)
        evaluatePointer(screenPoint: screenPoint)
    }

    /// Deterministic frame-step hook for headless unit tests.
    public func stepForTesting(dt: Double, pointerScreenLocation: CGPoint? = nil) {
        handleFrameTick(dt: dt, overrideMouseLocation: pointerScreenLocation)
    }

    // MARK: - Internal Lifecycle & Physics Tick

    private func shouldPermitEffect() -> Bool {
        guard isEnabled else { return false }
        if reduceMotionProvider() { return false }
        return true
    }

    private func rebuildContourTable(forHostFrame hostFrame: CGRect) {
        let frames = EdgePerimeterVenomSampler.haloFrames(
            forPanelFrame: hostFrame,
            side: side,
            outset: haloOutset
        )
        currentHaloFrame = frames.haloFrame
        contourTable = EdgePerimeterContourTable(
            side: side,
            panelRect: frames.localPanelRect,
            flareHeight: architecturalMetrics.flareHeight,
            flareReach: architecturalMetrics.flareReach,
            outerCornerRadius: architecturalMetrics.outerCornerRadius,
            bezierTension: architecturalMetrics.bezierTension
        )
        if let halo = haloPanel, halo.frame != frames.haloFrame {
            halo.setFrame(frames.haloFrame, display: false)
            canvasView?.frame = CGRect(origin: .zero, size: frames.haloFrame.size)
        }
    }

    private func evaluatePointer(screenPoint: CGPoint) {
        guard shouldPermitEffect(), let table = contourTable else {
            detach()
            return
        }
        if let host = hostWindow, !host.isVisible {
            settleToIdle()
            return
        }

        let localPoint = CGPoint(
            x: screenPoint.x - currentHaloFrame.minX,
            y: screenPoint.y - currentHaloFrame.minY
        )
        let outerRange = isDragBoosted
            ? EdgePerimeterVenomSampler.defaultOuterEngageDistance + 22.0
            : EdgePerimeterVenomSampler.defaultOuterEngageDistance
        let innerRange = isDragBoosted
            ? EdgePerimeterVenomSampler.defaultInnerRetractDistance + 18.0
            : EdgePerimeterVenomSampler.defaultInnerRetractDistance

        guard let projection = EdgePerimeterVenomSampler.projectPointer(
            localPoint,
            onto: table,
            outerRange: outerRange,
            innerRange: innerRange
        ), projection.isEngaged else {
            isPointerEngaged = false
            stationaryFrameCount = 0
            if !isPulseActive {
                springState.disengage()
                if springState.isSettled {
                    settleToIdle()
                } else if haloPanel != nil {
                    startDriverIfNeeded()
                }
            }
            return
        }

        if !isPointerEngaged && springState.amplitude < 0.15 {
            springState.centerOffset = projection.arcLength
            springState.centerVelocity = 0
            springState.stretchVelocity = 0
        }

        if let prev = lastPointerScreenLocation,
           hypot(screenPoint.x - prev.x, screenPoint.y - prev.y) >= 0.5 {
            stationaryFrameCount = 0
            lastPointerScreenLocation = screenPoint
        } else if lastPointerScreenLocation == nil {
            stationaryFrameCount = 0
            lastPointerScreenLocation = screenPoint
        }

        isPointerEngaged = true
        let targetAmp = config.maxAmplitude * projection.proximityFactor
        springState.engage(targetAmplitude: targetAmp, targetCenter: projection.arcLength)

        ensureHaloPanelIfNeeded()
        startDriverIfNeeded()
        syncVisualFrame()
    }

    private func handleFrameTick(dt: Double, overrideMouseLocation: CGPoint?) {
        guard shouldPermitEffect() else {
            detach()
            return
        }
        if let host = hostWindow, host.frame.width > 2 {
            let expectedHalo = EdgePerimeterVenomSampler.haloFrames(
                forPanelFrame: host.frame,
                side: side,
                outset: haloOutset
            ).haloFrame
            if abs(expectedHalo.minX - currentHaloFrame.minX) > 0.5
                || abs(expectedHalo.minY - currentHaloFrame.minY) > 0.5
                || abs(expectedHalo.width - currentHaloFrame.width) > 0.5
                || abs(expectedHalo.height - currentHaloFrame.height) > 0.5 {
                syncHostGeometry(hostFrame: host.frame)
            }
        }

        let mouse = overrideMouseLocation ?? NSEvent.mouseLocation
        if isPointerEngaged, let table = contourTable {
            let localPoint = CGPoint(
                x: mouse.x - currentHaloFrame.minX,
                y: mouse.y - currentHaloFrame.minY
            )
            let outerRange = isDragBoosted
                ? EdgePerimeterVenomSampler.defaultOuterEngageDistance + 22.0
                : EdgePerimeterVenomSampler.defaultOuterEngageDistance
            let innerRange = isDragBoosted
                ? EdgePerimeterVenomSampler.defaultInnerRetractDistance + 18.0
                : EdgePerimeterVenomSampler.defaultInnerRetractDistance

            if let proj = EdgePerimeterVenomSampler.projectPointer(
                localPoint,
                onto: table,
                outerRange: outerRange,
                innerRange: innerRange
            ), proj.isEngaged {
                springState.engage(
                    targetAmplitude: config.maxAmplitude * proj.proximityFactor,
                    targetCenter: proj.arcLength
                )
                if let prev = lastPointerScreenLocation,
                   hypot(mouse.x - prev.x, mouse.y - prev.y) < 0.5,
                   !isDragBoosted {
                    stationaryFrameCount += 1
                    if stationaryFrameCount >= Self.stationaryFrameLimit {
                        isPointerEngaged = false
                        springState.disengage()
                    }
                } else {
                    stationaryFrameCount = 0
                    lastPointerScreenLocation = mouse
                }
            } else {
                isPointerEngaged = false
                stationaryFrameCount = 0
                if !isPulseActive {
                    springState.disengage()
                }
            }
        }

        springState.step(dt: dt, config: config)
        activeFrameCount &+= 1

        if springState.isSettled && !isPulseActive {
            settleToIdle()
            return
        }

        syncVisualFrame()
    }

    private func ensureHaloPanelIfNeeded() {
        let scale = hostWindow?.screen?.backingScaleFactor
            ?? NSScreen.main?.backingScaleFactor
            ?? 2.0

        if let existing = haloPanel, let view = canvasView {
            view.updateContentsScale(scale)
            view.applySkin(skin, tuning: tuning, isDragBoosted: isDragBoosted)
            if let host = hostWindow {
                existing.level = host.level
            }
            return
        }

        let rect = currentHaloFrame.width > 2
            ? currentHaloFrame
            : CGRect(x: 0, y: 0, width: 360, height: 640)

        let panel = EdgePerimeterPassThroughPanel(
            contentRect: rect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.ignoresMouseEvents = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.level = hostWindow?.level ?? .floating
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

        let view = EdgePerimeterVenomCanvasView(frame: CGRect(origin: .zero, size: rect.size))
        view.autoresizingMask = [.width, .height]
        view.updateContentsScale(scale)
        view.applySkin(skin, tuning: tuning, isDragBoosted: isDragBoosted)

        panel.contentView = view
        self.haloPanel = panel
        self.canvasView = view
    }

    private func syncVisualFrame() {
        guard let halo = haloPanel, let view = canvasView, let table = contourTable else { return }
        if halo.frame != currentHaloFrame {
            halo.setFrame(currentHaloFrame, display: false)
        }
        view.frame = CGRect(origin: .zero, size: currentHaloFrame.size)
        view.updateGeometry(
            table: table,
            state: springState,
            skin: skin,
            maxOutwardReach: haloOutset - 3,
            isDragBoosted: isDragBoosted,
            config: config
        )

        if let host = hostWindow, host.isVisible {
            if halo.level != host.level {
                halo.level = host.level
            }
            if halo.parent !== host {
                halo.parent?.removeChildWindow(halo)
                host.addChildWindow(halo, ordered: .above)
            }
            if !halo.isVisible {
                halo.orderFrontRegardless()
            }
        } else if !halo.isVisible {
            halo.orderFrontRegardless()
        }
    }

    private func startDriverIfNeeded() {
        guard frameDriver == nil, let view = canvasView else { return }
        #if compiler(>=5.9)
        if #available(macOS 14.0, *) {
            frameDriver = EdgePerimeterCADisplayLinkDriver(view: view) { [weak self] dt in
                self?.handleFrameTick(dt: dt, overrideMouseLocation: nil)
            }
        } else {
            frameDriver = EdgePerimeterTimerDriver { [weak self] dt in
                self?.handleFrameTick(dt: dt, overrideMouseLocation: nil)
            }
        }
        #else
        _ = view
        frameDriver = EdgePerimeterTimerDriver { [weak self] dt in
            self?.handleFrameTick(dt: dt, overrideMouseLocation: nil)
        }
        #endif
    }

    private func stopDisplayLink() {
        frameDriver?.invalidate()
        frameDriver = nil
    }

    /// Hard zero-residue sleep when settled: 0 FPS, 0 GPU paths, child window detached & ordered out.
    private func settleToIdle() {
        springState.snapToRest()
        stopDisplayLink()
        stationaryFrameCount = 0
        lastPointerScreenLocation = nil
        canvasView?.clearPaths()
        if let halo = haloPanel {
            halo.parent?.removeChildWindow(halo)
            halo.orderOut(nil)
        }
    }

    // MARK: - Demand-Driven Event Monitors & Window Observers (Active ONLY While Host Visible)

    private func installPointerMonitorsIfNeeded() {
        if localMouseMonitor == nil {
            localMouseMonitor = NSEvent.addLocalMonitorForEvents(
                matching: [.mouseMoved, .leftMouseDragged]
            ) { [weak self] event in
                Task { @MainActor [weak self] in
                    self?.evaluatePointer(screenPoint: NSEvent.mouseLocation)
                }
                return event
            }
        }
        if globalMouseMonitor == nil {
            globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(
                matching: [.mouseMoved, .leftMouseDragged]
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.evaluatePointer(screenPoint: NSEvent.mouseLocation)
                }
            }
        }
    }

    private func removePointerMonitors() {
        if let localMouseMonitor {
            NSEvent.removeMonitor(localMouseMonitor)
            self.localMouseMonitor = nil
        }
        if let globalMouseMonitor {
            NSEvent.removeMonitor(globalMouseMonitor)
            self.globalMouseMonitor = nil
        }
    }

    private func installWindowObservers(for window: NSWindow) {
        removeWindowObservers()
        windowMoveObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let host = self.hostWindow else { return }
                self.syncHostGeometry(hostFrame: host.frame)
            }
        }
        windowResizeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResizeNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let host = self.hostWindow else { return }
                self.syncHostGeometry(hostFrame: host.frame)
            }
        }
    }

    private func removeWindowObservers() {
        if let windowMoveObserver {
            NotificationCenter.default.removeObserver(windowMoveObserver)
            self.windowMoveObserver = nil
        }
        if let windowResizeObserver {
            NotificationCenter.default.removeObserver(windowResizeObserver)
            self.windowResizeObserver = nil
        }
    }

    private func installAccessibilityObserverIfNeeded() {
        guard accessibilityObserver == nil else { return }
        accessibilityObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if !self.shouldPermitEffect() {
                    self.detach()
                }
            }
        }
    }

    private func removeAccessibilityObserver() {
        if let accessibilityObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(accessibilityObserver)
            self.accessibilityObserver = nil
        }
    }
}

// MARK: - Deterministic Retina Snapshot Renderer for 3-Side Outer-Perimeter Venom QA

extension EdgePerimeterVenomController {
    public static func renderSnapshot(
        side: EdgeDockSide,
        skin: EdgeSkinDefinition,
        outputURL: URL,
        normalizedArcPosition: Double = 0.24,
        simulatedVelocity: Double = 360.0
    ) throws {
        let cleanSkin = EdgeSkinSanitizer.sanitize(skin)
        let scale: CGFloat = 2.0
        let canvasSize = side.isVertical
            ? CGSize(width: 480, height: 520)
            : CGSize(width: 620, height: 340)
        let pixelW = max(1, Int((canvasSize.width * scale).rounded()))
        let pixelH = max(1, Int((canvasSize.height * scale).rounded()))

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

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = gCtx
        defer { NSGraphicsContext.restoreGraphicsState() }

        let ctx = gCtx.cgContext
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        // 1. Aurora Desktop Wallpaper Stage
        let bgColors: [CGColor] = cleanSkin.isDark
            ? [
                NSColor(srgbRed: 0.11, green: 0.19, blue: 0.56, alpha: 1).cgColor,
                NSColor(srgbRed: 0.28, green: 0.17, blue: 0.62, alpha: 1).cgColor,
                NSColor(srgbRed: 0.56, green: 0.21, blue: 0.48, alpha: 1).cgColor,
            ]
            : [
                NSColor(srgbRed: 0.78, green: 0.87, blue: 0.99, alpha: 1).cgColor,
                NSColor(srgbRed: 0.90, green: 0.86, blue: 0.98, alpha: 1).cgColor,
                NSColor(srgbRed: 0.99, green: 0.89, blue: 0.86, alpha: 1).cgColor,
            ]
        if let grad = CGGradient(colorsSpace: colorSpace, colors: bgColors as CFArray, locations: [0, 0.5, 1]) {
            ctx.drawLinearGradient(
                grad,
                start: CGPoint(x: 0, y: canvasSize.height),
                end: CGPoint(x: canvasSize.width, y: 0),
                options: []
            )
        }

        // 2. Panel Placement Flush to Bezel
        let bezel: CGFloat = 14
        let panelFrame: CGRect
        switch side {
        case .left:
            panelFrame = CGRect(x: bezel, y: 64, width: 256, height: canvasSize.height - 128)
        case .right:
            panelFrame = CGRect(x: canvasSize.width - bezel - 256, y: 64, width: 256, height: canvasSize.height - 128)
        case .top:
            panelFrame = CGRect(x: (canvasSize.width - 420) * 0.5, y: canvasSize.height - bezel - 148, width: 420, height: 148)
        }

        let metrics = side == .top
            ? EdgeArchitecturalMetrics(flareHeight: 24, flareReach: 18, outerCornerRadius: 24)
            : EdgeArchitecturalMetrics()
        let frames = EdgePerimeterVenomSampler.haloFrames(forPanelFrame: panelFrame, side: side)
        let table = EdgePerimeterContourTable(
            side: side,
            panelRect: frames.localPanelRect,
            flareHeight: metrics.flareHeight,
            flareReach: metrics.flareReach,
            outerCornerRadius: metrics.outerCornerRadius
        )

        // 3. Render Host Architectural Panel Silhouette
        ctx.saveGState()
        ctx.translateBy(x: frames.haloFrame.minX, y: frames.haloFrame.minY)
        let panelPath = table.buildPanelArchitecturalCGPath()
        ctx.addPath(panelPath)
        ctx.setFillColor(EdgeChromePalette.cgColor(hexString: cleanSkin.palette.baseHex, alpha: 0.90))
        ctx.fillPath()
        ctx.addPath(panelPath)
        ctx.setStrokeColor(EdgeChromePalette.cgColor(hexString: cleanSkin.palette.accentHex, alpha: 0.36))
        ctx.setLineWidth(1.1)
        ctx.strokePath()
        ctx.restoreGState()

        // 4. Render Real 3-Side Outer-Perimeter Venom Canvas Layer
        let tuning = EdgePerimeterVenomTuning.balanced
        var state = EdgeVenomSpringState()
        state.amplitude = tuning.maxProtrusionPt - 0.5
        state.targetAmplitude = tuning.maxProtrusionPt
        state.centerOffset = min(max(normalizedArcPosition, 0.08), 0.92) * table.totalArcLength
        state.stretchVelocity = simulatedVelocity

        let config = tuning.resolvedPhysicsConfig()
        let venomCanvas = EdgePerimeterVenomCanvasView(frame: CGRect(origin: .zero, size: frames.haloFrame.size))
        venomCanvas.updateContentsScale(scale)
        venomCanvas.applySkin(cleanSkin, tuning: tuning, isDragBoosted: false)
        venomCanvas.updateGeometry(
            table: table,
            state: state,
            skin: cleanSkin,
            maxOutwardReach: EdgePerimeterVenomSampler.defaultHaloOutset - 3,
            isDragBoosted: false,
            config: config
        )

        ctx.saveGState()
        ctx.translateBy(x: frames.haloFrame.minX, y: frames.haloFrame.minY)
        venomCanvas.layer?.render(in: ctx)
        ctx.restoreGState()

        // 5. Hardware Bezel Strip
        NSColor(srgbRed: 0.035, green: 0.035, blue: 0.048, alpha: 1.0).setFill()
        switch side {
        case .left:
            CGRect(x: 0, y: 0, width: bezel, height: canvasSize.height).fill()
        case .right:
            CGRect(x: canvasSize.width - bezel, y: 0, width: bezel, height: canvasSize.height).fill()
        case .top:
            CGRect(x: 0, y: canvasSize.height - bezel, width: canvasSize.width, height: bezel).fill()
        }

        guard let pngData = rep.representation(using: .png, properties: [:]) else {
            throw EdgeVenomSnapshotError.pngEncodingFailed
        }
        try FileManager.default.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try pngData.write(to: outputURL, options: .atomic)
    }
}
