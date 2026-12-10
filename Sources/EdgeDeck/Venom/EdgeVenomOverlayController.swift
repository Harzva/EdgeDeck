import AppKit
import CoreGraphics
import EdgeDeckCore
import Foundation
import QuartzCore

public enum EdgeVenomSnapshotError: Error, LocalizedError, Sendable {
    case bitmapCreationFailed
    case pngEncodingFailed

    public var errorDescription: String? {
        switch self {
        case .bitmapCreationFailed:
            return "Unable to allocate 2x Retina bitmap context for Venom snapshot."
        case .pngEncodingFailed:
            return "Unable to encode Venom liquid edge snapshot as PNG."
        }
    }
}

@MainActor
private protocol EdgeVenomFrameDriver: AnyObject {
    func invalidate()
}

#if compiler(>=5.9)
@available(macOS 14.0, *)
@MainActor
private final class EdgeVenomCADisplayLinkTrampoline: NSObject {
    weak var driver: EdgeVenomCADisplayLinkDriver?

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
private final class EdgeVenomCADisplayLinkDriver: EdgeVenomFrameDriver {
    private var displayLink: CADisplayLink?
    private let trampoline = EdgeVenomCADisplayLinkTrampoline()
    private let onTick: @MainActor (Double) -> Void
    private var lastTimestamp: CFTimeInterval = 0

    init(view: NSView, onTick: @escaping @MainActor (Double) -> Void) {
        self.onTick = onTick
        trampoline.driver = self
        let link = view.displayLink(
            target: trampoline,
            selector: #selector(EdgeVenomCADisplayLinkTrampoline.handleTick(_:))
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

/// Demand-driven macOS 13 fallback driver active ONLY while the Venom spring is non-settled.
@MainActor
private final class EdgeVenomTimerDriver: EdgeVenomFrameDriver {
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

private final class EdgeVenomPassThroughPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Pure CoreAnimation local-aperture surface hosting the Venom filled meniscus + feathered specular rim.
@MainActor
private final class EdgeVenomCanvasView: NSView {
    let fillLayer = CAShapeLayer()
    let rimGroupLayer = CALayer()
    let rimLayer = CAShapeLayer()
    let sheenLayer = CAShapeLayer()
    let rimMaskLayer = CAGradientLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let root = CALayer()
        root.backgroundColor = NSColor.clear.cgColor
        root.masksToBounds = false
        layer = root
        wantsLayer = true

        fillLayer.fillRule = .nonZero
        fillLayer.strokeColor = nil
        fillLayer.actions = [
            "path": NSNull(),
            "fillColor": NSNull(),
            "bounds": NSNull(),
            "position": NSNull(),
        ]

        rimLayer.fillColor = nil
        rimLayer.lineWidth = 1.25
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

        rimMaskLayer.colors = [
            NSColor.clear.cgColor,
            NSColor.black.cgColor,
            NSColor.black.cgColor,
            NSColor.clear.cgColor,
        ]
        rimMaskLayer.locations = [0.03, 0.22, 0.78, 0.97]
        rimMaskLayer.actions = [
            "bounds": NSNull(),
            "position": NSNull(),
            "startPoint": NSNull(),
            "endPoint": NSNull(),
        ]

        rimGroupLayer.masksToBounds = false
        rimGroupLayer.addSublayer(rimLayer)
        rimGroupLayer.addSublayer(sheenLayer)
        rimGroupLayer.mask = rimMaskLayer
        rimGroupLayer.actions = [
            "bounds": NSNull(),
            "position": NSNull(),
        ]

        root.addSublayer(fillLayer)
        root.addSublayer(rimGroupLayer)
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
        fillLayer.contentsScale = safeScale
        rimGroupLayer.contentsScale = safeScale
        rimLayer.contentsScale = safeScale
        sheenLayer.contentsScale = safeScale
        rimMaskLayer.contentsScale = safeScale
    }

    func applySkin(_ skin: EdgeSkinDefinition, side: EdgeDockSide) {
        let clean = EdgeSkinSanitizer.sanitize(skin)
        let glow = min(max(clean.liquid.glowOpacity, 0.0), 1.0)
        let baseAlpha = CGFloat(clean.material.baseTintOpacity)
        let accentAlpha = CGFloat(min(0.95, max(0.32, 0.28 + glow * 0.72)))
        let accentCG = EdgeChromePalette.cgColor(hexString: clean.palette.accentHex, alpha: accentAlpha)
        let glowShadowCG = EdgeChromePalette.cgColor(hexString: clean.palette.accentHex, alpha: 1.0)
        let sheenAlpha: CGFloat = clean.isDark
            ? CGFloat(min(0.68, 0.22 + glow * 0.36))
            : CGFloat(min(0.84, 0.44 + glow * 0.30))

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fillLayer.fillColor = EdgeChromePalette.cgColor(
            hexString: clean.palette.baseHex,
            alpha: baseAlpha
        )
        rimLayer.strokeColor = accentCG
        rimLayer.shadowColor = glowShadowCG
        rimLayer.shadowOpacity = Float(min(0.88, max(0.14, glow * 0.95)))
        rimLayer.shadowRadius = CGFloat(min(6.5, 2.2 + glow * 4.5))
        sheenLayer.strokeColor = NSColor.white.withAlphaComponent(sheenAlpha).cgColor
        updateMaskOrientation(for: side)
        CATransaction.commit()
    }

    func updateGeometry(
        side: EdgeDockSide,
        state: EdgeVenomSpringState,
        skin: EdgeSkinDefinition,
        apexLocalOffset: CGFloat,
        config: EdgeVenomPhysicsConfig
    ) {
        let rect = bounds
        guard rect.width > 1, rect.height > 1 else {
            clearPaths()
            return
        }

        let fillPath = EdgeVenomProfileSampler.buildCGPath(
            side: side,
            in: rect,
            state: state,
            liquid: skin.liquid,
            apexLocalOffset: apexLocalOffset,
            sampleCount: 64,
            isFlipped: false,
            config: config
        )

        let points = EdgeVenomProfileSampler.samplePoints(
            side: side,
            in: rect,
            state: state,
            liquid: skin.liquid,
            apexLocalOffset: apexLocalOffset,
            sampleCount: 64,
            isFlipped: false,
            config: config
        )

        let rimPath = Self.buildOpenCurvePath(points: points)
        let sheenPath = Self.buildInnerSheenPath(points: points, side: side, in: rect)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        syncSublayerFrames()
        updateMaskOrientation(for: side)
        fillLayer.path = fillPath
        rimLayer.path = rimPath
        sheenLayer.path = sheenPath
        CATransaction.commit()
    }

    func clearPaths() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fillLayer.path = nil
        rimLayer.path = nil
        sheenLayer.path = nil
        CATransaction.commit()
    }

    func tearDownLayers() {
        clearPaths()
        rimGroupLayer.mask = nil
        rimLayer.removeFromSuperlayer()
        sheenLayer.removeFromSuperlayer()
        rimGroupLayer.removeFromSuperlayer()
        fillLayer.removeFromSuperlayer()
    }

    private func syncSublayerFrames() {
        guard let root = layer else { return }
        let b = bounds
        root.frame = b
        fillLayer.frame = b
        rimGroupLayer.frame = b
        rimLayer.frame = b
        sheenLayer.frame = b
        rimMaskLayer.frame = b
    }

    private func updateMaskOrientation(for side: EdgeDockSide) {
        switch side {
        case .left, .right:
            rimMaskLayer.startPoint = CGPoint(x: 0.5, y: 0.0)
            rimMaskLayer.endPoint = CGPoint(x: 0.5, y: 1.0)
        case .top:
            rimMaskLayer.startPoint = CGPoint(x: 0.0, y: 0.5)
            rimMaskLayer.endPoint = CGPoint(x: 1.0, y: 0.5)
        }
    }

    private static func buildOpenCurvePath(points: [CGPoint]) -> CGPath? {
        guard let first = points.first, points.count >= 2 else { return nil }
        let path = CGMutablePath()
        path.move(to: first)
        for pt in points.dropFirst() {
            path.addLine(to: pt)
        }
        return path
    }

    private static func buildInnerSheenPath(
        points: [CGPoint],
        side: EdgeDockSide,
        in rect: CGRect
    ) -> CGPath? {
        let inset: CGFloat = 0.9
        let threshold: CGFloat = 0.75
        let path = CGMutablePath()
        var started = false

        for pt in points {
            let protrusion: CGFloat
            let shifted: CGPoint
            switch side {
            case .left:
                protrusion = pt.x - rect.minX
                shifted = CGPoint(x: max(rect.minX, pt.x - inset), y: pt.y)
            case .right:
                protrusion = rect.maxX - pt.x
                shifted = CGPoint(x: min(rect.maxX, pt.x + inset), y: pt.y)
            case .top:
                protrusion = rect.maxY - pt.y
                shifted = CGPoint(x: pt.x, y: min(rect.maxY, pt.y + inset))
            }

            if protrusion > threshold {
                if !started {
                    path.move(to: shifted)
                    started = true
                } else {
                    path.addLine(to: shifted)
                }
            } else {
                started = false
            }
        }
        return path.isEmpty ? nil : path
    }
}

/// Dual-window local-aperture controller rendering the Venom liquid edge bulge via `CAShapeLayer`
/// + demand-driven 60-120Hz `NSView.displayLink` with hard 0 FPS / 0% CPU / 0 GPU idle invariants.
@MainActor
public final class EdgeVenomOverlayController: NSObject {
    public let side: EdgeDockSide
    public private(set) var config: EdgeVenomPhysicsConfig
    public private(set) var skin: EdgeSkinDefinition
    public private(set) var isEnabled: Bool
    public private(set) var isSuppressed: Bool = false
    public private(set) var springState: EdgeVenomSpringState = EdgeVenomSpringState()

    public var isOverlayVisible: Bool {
        panel?.isVisible == true
    }

    public var isAnimating: Bool {
        frameDriver != nil
    }

    public var hasAllocatedPanel: Bool {
        panel != nil
    }

    public private(set) var activeFrameCount: Int = 0

    private let reduceMotionProvider: @MainActor () -> Bool
    private let tendederoRunningProvider: @MainActor () -> Bool

    private var panel: EdgeVenomPassThroughPanel?
    private var canvasView: EdgeVenomCanvasView?
    private var frameDriver: (any EdgeVenomFrameDriver)?
    private var accessibilityObserver: NSObjectProtocol?

    private var activeVisibleFrame: CGRect = CGRect(x: 0, y: 0, width: 1440, height: 875)
    private var isPointerInsideSensor: Bool = false
    private var lastTickMouseLocation: CGPoint?
    private var stationaryFrameCount: Int = 0

    private static let edgeWatchdogTolerance: CGFloat = 14.0
    private static let stationaryFrameLimit: Int = 60

    public init(
        side: EdgeDockSide,
        skin: EdgeSkinDefinition = EdgeSkinPresets.obsidian,
        isEnabled: Bool = true,
        config: EdgeVenomPhysicsConfig = .default,
        reduceMotionProvider: (@MainActor () -> Bool)? = nil,
        tendederoRunningProvider: (@MainActor () -> Bool)? = nil
    ) {
        self.side = side
        self.skin = EdgeSkinSanitizer.sanitize(skin)
        self.isEnabled = isEnabled
        self.config = config
        self.reduceMotionProvider = reduceMotionProvider ?? {
            NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        }
        self.tendederoRunningProvider = tendederoRunningProvider ?? {
            EdgeDeckPreferences.detectTendederoRunning()
        }
        super.init()
    }

    public func setEnabled(_ enabled: Bool) {
        guard isEnabled != enabled else {
            if !enabled {
                tearDown()
            }
            return
        }
        isEnabled = enabled
        if !enabled {
            tearDown()
        }
    }

    public func setSuppressed(_ suppressed: Bool) {
        guard isSuppressed != suppressed else { return }
        isSuppressed = suppressed
        if suppressed {
            isPointerInsideSensor = false
            settleToIdle()
        }
    }

    public func updateSkin(_ skin: EdgeSkinDefinition) {
        self.skin = EdgeSkinSanitizer.sanitize(skin)
        canvasView?.applySkin(self.skin, side: side)
    }

    public func updatePointer(screenPoint: CGPoint, isInside: Bool,
                              routedVisibleFrame: CGRect? = nil, routedScreenScale: CGFloat? = nil) {
        guard isInside else {
            pointerExited()
            return
        }
        guard shouldPermitOverlay() else {
            tearDown()
            return
        }
        guard !isSuppressed else {
            settleToIdle()
            return
        }

        let screen = routedVisibleFrame == nil ? screenContaining(screenPoint) : nil
        let frame = routedVisibleFrame ?? screen?.visibleFrame ?? activeVisibleFrame
        if frame != activeVisibleFrame && isPointerInsideSensor {
            tearDown()
        }
        activeVisibleFrame = frame
        let scale = routedScreenScale ?? screen?.backingScaleFactor ?? 2.0
        let anchorCoord: CGFloat = side.isVertical ? screenPoint.y : screenPoint.x

        if !isPointerInsideSensor && springState.amplitude < 0.1 {
            springState.centerOffset = Double(anchorCoord)
            springState.centerVelocity = 0
            springState.stretchVelocity = 0
        }

        if let prev = lastTickMouseLocation,
           hypot(screenPoint.x - prev.x, screenPoint.y - prev.y) >= 0.5 {
            stationaryFrameCount = 0
            lastTickMouseLocation = screenPoint
        } else if lastTickMouseLocation == nil {
            stationaryFrameCount = 0
            lastTickMouseLocation = screenPoint
        }

        isPointerInsideSensor = true
        springState.engage(targetAmplitude: config.maxAmplitude, targetCenter: Double(anchorCoord))

        ensurePanelIfNeeded(anchorCoordinate: anchorCoord, visibleFrame: activeVisibleFrame, screenScale: scale)
        installAccessibilityObserverIfNeeded()
        startDriverIfNeeded()
        syncVisualFrame()
    }

    public func pointerExited() {
        isPointerInsideSensor = false
        stationaryFrameCount = 0
        lastTickMouseLocation = nil
        springState.disengage()

        if !shouldPermitOverlay() {
            tearDown()
            return
        }
        if springState.isSettled {
            settleToIdle()
        } else if panel != nil {
            startDriverIfNeeded()
        }
    }

    /// Destroys the roving pass-through micro-panel, CoreAnimation layers, driver, and observers immediately.
    public func tearDown() {
        stopDisplayLink()
        removeAccessibilityObserver()
        isPointerInsideSensor = false
        stationaryFrameCount = 0
        lastTickMouseLocation = nil
        springState.snapToRest()

        canvasView?.tearDownLayers()
        panel?.orderOut(nil)
        panel?.contentView = nil
        canvasView = nil
        panel = nil
    }

    /// Deterministic stepping hook for headless unit tests verifying spring convergence and settle invariants.
    public func stepForTesting(
        dt: Double,
        mouseLocation: CGPoint? = nil,
        visibleFrame: CGRect? = nil
    ) {
        if let visibleFrame {
            activeVisibleFrame = visibleFrame
        }
        handleFrameTick(dt: dt, overrideMouseLocation: mouseLocation)
    }

    // MARK: - Safety Guards & Lifecycle

    private func shouldPermitOverlay() -> Bool {
        guard isEnabled else { return false }
        if reduceMotionProvider() { return false }
        if side == .top && tendederoRunningProvider() { return false }
        return true
    }

    private func ensurePanelIfNeeded(
        anchorCoordinate: CGFloat,
        visibleFrame: CGRect,
        screenScale: CGFloat
    ) {
        if let existing = panel, let view = canvasView {
            view.updateContentsScale(screenScale)
            view.applySkin(skin, side: side)
            if existing.level != .statusBar {
                existing.level = .statusBar
            }
            return
        }

        let aperture = EdgeVenomProfileSampler.apertureSize(
            for: side,
            length: CGFloat(config.apertureLength),
            thickness: CGFloat(config.apertureThickness)
        )
        let roaming = EdgeVenomProfileSampler.roamingApertureFrame(
            side: side,
            anchorCoordinate: anchorCoordinate,
            visibleFrame: visibleFrame,
            config: config
        )

        let microPanel = EdgeVenomPassThroughPanel(
            contentRect: roaming.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        microPanel.ignoresMouseEvents = true
        microPanel.isOpaque = false
        microPanel.backgroundColor = .clear
        microPanel.hasShadow = false
        microPanel.hidesOnDeactivate = false
        microPanel.level = .statusBar
        microPanel.animationBehavior = .none
        microPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

        let view = EdgeVenomCanvasView(frame: CGRect(origin: .zero, size: aperture))
        view.autoresizingMask = [.width, .height]
        view.updateContentsScale(screenScale)
        view.applySkin(skin, side: side)

        microPanel.contentView = view
        self.panel = microPanel
        self.canvasView = view
    }

    private func startDriverIfNeeded() {
        guard frameDriver == nil, let view = canvasView else { return }
        #if compiler(>=5.9)
        if #available(macOS 14.0, *) {
            frameDriver = EdgeVenomCADisplayLinkDriver(view: view) { [weak self] dt in
                self?.handleFrameTick(dt: dt, overrideMouseLocation: nil)
            }
        } else {
            frameDriver = EdgeVenomTimerDriver { [weak self] dt in
                self?.handleFrameTick(dt: dt, overrideMouseLocation: nil)
            }
        }
        #else
        _ = view
        frameDriver = EdgeVenomTimerDriver { [weak self] dt in
            self?.handleFrameTick(dt: dt, overrideMouseLocation: nil)
        }
        #endif
    }

    private func stopDisplayLink() {
        frameDriver?.invalidate()
        frameDriver = nil
    }

    /// Hard zero-residue invariant: 0 FPS, 0.0% CPU, 0 GPU backing while idle.
    private func settleToIdle() {
        springState.snapToRest()
        stopDisplayLink()
        stationaryFrameCount = 0
        lastTickMouseLocation = nil
        canvasView?.clearPaths()
        panel?.orderOut(nil)
    }

    private func handleFrameTick(dt: Double, overrideMouseLocation: CGPoint?) {
        guard shouldPermitOverlay() else {
            tearDown()
            return
        }
        guard !isSuppressed else {
            settleToIdle()
            return
        }

        let mouse = overrideMouseLocation ?? NSEvent.mouseLocation
        if isPointerInsideSensor {
            let nearEdge = Self.isPointNearActiveEdge(
                mouse,
                side: side,
                visibleFrame: activeVisibleFrame,
                tolerance: Self.edgeWatchdogTolerance
            )
            if !nearEdge {
                isPointerInsideSensor = false
                stationaryFrameCount = 0
                springState.disengage()
            } else {
                let anchor: CGFloat = side.isVertical ? mouse.y : mouse.x
                springState.engage(targetAmplitude: config.maxAmplitude, targetCenter: Double(anchor))

                if let prev = lastTickMouseLocation,
                   hypot(mouse.x - prev.x, mouse.y - prev.y) < 0.5 {
                    stationaryFrameCount += 1
                    if stationaryFrameCount >= Self.stationaryFrameLimit {
                        isPointerInsideSensor = false
                        springState.disengage()
                    }
                } else {
                    stationaryFrameCount = 0
                    lastTickMouseLocation = mouse
                }
            }
        }

        springState.step(dt: dt, config: config)
        activeFrameCount &+= 1

        if springState.isSettled {
            settleToIdle()
            return
        }

        syncVisualFrame()
    }

    private func syncVisualFrame() {
        guard let panel, let canvasView else { return }
        let anchorCoord = CGFloat(springState.centerOffset)
        let roaming = EdgeVenomProfileSampler.roamingApertureFrame(
            side: side,
            anchorCoordinate: anchorCoord,
            visibleFrame: activeVisibleFrame,
            config: config
        )

        if panel.frame != roaming.frame {
            panel.setFrame(roaming.frame, display: false)
        }
        canvasView.frame = CGRect(origin: .zero, size: roaming.frame.size)
        canvasView.updateGeometry(
            side: side,
            state: springState,
            skin: skin,
            apexLocalOffset: roaming.apexLocalOffset,
            config: config
        )

        if !panel.isVisible {
            panel.orderFrontRegardless()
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
                if !self.shouldPermitOverlay() {
                    self.tearDown()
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

    private func screenContaining(_ point: CGPoint) -> NSScreen? {
        if let match = NSScreen.screens.first(where: { $0.frame.contains(point) }) {
            return match
        }
        return NSScreen.main ?? NSScreen.screens.first
    }

    private static func isPointNearActiveEdge(
        _ point: CGPoint,
        side: EdgeDockSide,
        visibleFrame: CGRect,
        tolerance: CGFloat
    ) -> Bool {
        switch side {
        case .left:
            return abs(point.x - visibleFrame.minX) <= tolerance
                && point.y >= visibleFrame.minY - 8
                && point.y <= visibleFrame.maxY + 8
        case .right:
            return abs(point.x - visibleFrame.maxX) <= tolerance
                && point.y >= visibleFrame.minY - 8
                && point.y <= visibleFrame.maxY + 8
        case .top:
            return abs(point.y - visibleFrame.maxY) <= tolerance
                && point.x >= visibleFrame.minX - 8
                && point.x <= visibleFrame.maxX + 8
        }
    }
}

// MARK: - Deterministic Retina Visual QA Snapshot Renderer

extension EdgeVenomOverlayController {
    /// Renders a deterministic 2x Retina PNG of the real `CAShapeLayer` Venom liquid edge bulge
    /// against a vivid macOS-wallpaper bezel stage for visual QA verification.
    public static func renderSnapshot(
        side: EdgeDockSide,
        skin: EdgeSkinDefinition,
        outputURL: URL,
        pointerNormalizedOffset: CGFloat = 0.48,
        simulatedVelocity: CGFloat = 420
    ) throws {
        let cleanSkin = EdgeSkinSanitizer.sanitize(skin)
        let scale: CGFloat = 2.0
        let canvasSize = side.isVertical
            ? CGSize(width: 460, height: 420)
            : CGSize(width: 520, height: 280)
        let pixelWidth = max(1, Int((canvasSize.width * scale).rounded()))
        let pixelHeight = max(1, Int((canvasSize.height * scale).rounded()))

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelWidth,
            pixelsHigh: pixelHeight,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            throw EdgeVenomSnapshotError.bitmapCreationFailed
        }
        rep.size = canvasSize

        guard let graphicsContext = NSGraphicsContext(bitmapImageRep: rep) else {
            throw EdgeVenomSnapshotError.bitmapCreationFailed
        }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphicsContext
        defer { NSGraphicsContext.restoreGraphicsState() }

        let ctx = graphicsContext.cgContext
        let fullRect = CGRect(origin: .zero, size: canvasSize)
        let bezelThickness: CGFloat = 14

        // 1. Vivid macOS Aurora Wallpaper Backdrop
        drawWallpaperBackdrop(in: fullRect, skin: cleanSkin, side: side, context: ctx)

        // 2. Subtle Translucent Desktop Window & Scrollbar Cue (demonstrating pass-through coexistence)
        drawDesktopCoexistenceHint(in: fullRect, side: side, bezelThickness: bezelThickness, skin: cleanSkin)

        // 3. Hardware Screen Bezel Frame along the Active Edge
        drawHardwareBezel(in: fullRect, side: side, bezelThickness: bezelThickness)

        // 4. Real EdgeVenomCanvasView CAShapeLayer Meniscus + Feathered Specular Rim
        let config = EdgeVenomPhysicsConfig.default
        let apertureSize = EdgeVenomProfileSampler.apertureSize(
            for: side,
            length: CGFloat(config.apertureLength),
            thickness: CGFloat(config.apertureThickness)
        )
        let normalizedOffset = min(max(pointerNormalizedOffset.isFinite ? pointerNormalizedOffset : 0.48, 0.18), 0.82)
        let safeVelocity = simulatedVelocity.isFinite ? Double(simulatedVelocity) : 420.0

        let apertureOrigin: CGPoint
        let apexLocalOffset: CGFloat
        switch side {
        case .left:
            apertureOrigin = CGPoint(x: bezelThickness, y: (canvasSize.height - apertureSize.height) * 0.5)
            apexLocalOffset = (normalizedOffset - 0.5) * (apertureSize.height * 0.50)
        case .right:
            apertureOrigin = CGPoint(
                x: canvasSize.width - bezelThickness - apertureSize.width,
                y: (canvasSize.height - apertureSize.height) * 0.5
            )
            apexLocalOffset = (normalizedOffset - 0.5) * (apertureSize.height * 0.50)
        case .top:
            apertureOrigin = CGPoint(
                x: (canvasSize.width - apertureSize.width) * 0.5,
                y: canvasSize.height - bezelThickness - apertureSize.height
            )
            apexLocalOffset = (normalizedOffset - 0.5) * (apertureSize.width * 0.50)
        }

        var activeState = EdgeVenomSpringState()
        activeState.amplitude = config.maxAmplitude * 0.96
        activeState.targetAmplitude = config.maxAmplitude
        activeState.stretchVelocity = safeVelocity

        let canvasView = EdgeVenomCanvasView(frame: CGRect(origin: .zero, size: apertureSize))
        canvasView.updateContentsScale(scale)
        canvasView.applySkin(cleanSkin, side: side)
        canvasView.updateGeometry(
            side: side,
            state: activeState,
            skin: cleanSkin,
            apexLocalOffset: apexLocalOffset,
            config: config
        )

        ctx.saveGState()
        ctx.translateBy(x: apertureOrigin.x, y: apertureOrigin.y)
        canvasView.layer?.render(in: ctx)
        ctx.restoreGState()

        // 5. Subtle Cursor Ring & Velocity Trail Cue near the Apex
        let apexPoint: CGPoint
        switch side {
        case .left:
            apexPoint = CGPoint(x: bezelThickness + 5, y: apertureOrigin.y + apertureSize.height * 0.5 + apexLocalOffset)
        case .right:
            apexPoint = CGPoint(
                x: canvasSize.width - bezelThickness - 5,
                y: apertureOrigin.y + apertureSize.height * 0.5 + apexLocalOffset
            )
        case .top:
            apexPoint = CGPoint(
                x: apertureOrigin.x + apertureSize.width * 0.5 + apexLocalOffset,
                y: canvasSize.height - bezelThickness - 5
            )
        }
        drawCursorIndicator(at: apexPoint, side: side, velocity: safeVelocity, skin: cleanSkin)

        // 6. Crisp Technical Spec Pill in the Open Desktop Corner
        drawSnapshotBadge(in: fullRect, side: side, skin: cleanSkin, apertureSize: apertureSize)

        guard let pngData = rep.representation(using: .png, properties: [:]) else {
            throw EdgeVenomSnapshotError.pngEncodingFailed
        }
        try FileManager.default.createDirectory(
            at: outputURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try pngData.write(to: outputURL, options: .atomic)
    }
}

private extension EdgeVenomOverlayController {
    static func drawWallpaperBackdrop(
        in rect: CGRect,
        skin: EdgeSkinDefinition,
        side: EdgeDockSide,
        context ctx: CGContext
    ) {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let gradientColors: [CGColor] = skin.isDark
            ? [
                NSColor(srgbRed: 0.145, green: 0.278, blue: 0.788, alpha: 1.0).cgColor,
                NSColor(srgbRed: 0.365, green: 0.239, blue: 0.804, alpha: 1.0).cgColor,
                NSColor(srgbRed: 0.678, green: 0.275, blue: 0.561, alpha: 1.0).cgColor,
            ]
            : [
                NSColor(srgbRed: 0.760, green: 0.855, blue: 0.992, alpha: 1.0).cgColor,
                NSColor(srgbRed: 0.885, green: 0.848, blue: 0.985, alpha: 1.0).cgColor,
                NSColor(srgbRed: 0.988, green: 0.878, blue: 0.850, alpha: 1.0).cgColor,
            ]

        if let gradient = CGGradient(
            colorsSpace: colorSpace,
            colors: gradientColors as CFArray,
            locations: [0.0, 0.52, 1.0]
        ) {
            let start = side == .left
                ? CGPoint(x: rect.minX, y: rect.maxY)
                : CGPoint(x: rect.maxX, y: rect.maxY)
            let end = side == .left
                ? CGPoint(x: rect.maxX, y: rect.minY)
                : CGPoint(x: rect.minX, y: rect.minY)
            ctx.drawLinearGradient(gradient, start: start, end: end, options: [])
        }

        // Soft aurora glow orb aligned behind the active bezel to showcase meniscus contrast.
        let accentColor = EdgeChromePalette.nsColor(hexString: skin.palette.accentHex, alpha: skin.isDark ? 0.36 : 0.24)
        let secondaryColor = EdgeChromePalette.nsColor(hexString: skin.palette.accentSecondaryHex, alpha: skin.isDark ? 0.24 : 0.16)
        if let orb1 = CGGradient(
            colorsSpace: colorSpace,
            colors: [accentColor.cgColor, accentColor.withAlphaComponent(0).cgColor] as CFArray,
            locations: [0.0, 1.0]
        ) {
            let center1 = CGPoint(x: rect.midX * 1.12, y: rect.midY * 1.15)
            ctx.drawRadialGradient(orb1, startCenter: center1, startRadius: 8, endCenter: center1, endRadius: 210, options: [])
        }
        if let orb2 = CGGradient(
            colorsSpace: colorSpace,
            colors: [secondaryColor.cgColor, secondaryColor.withAlphaComponent(0).cgColor] as CFArray,
            locations: [0.0, 1.0]
        ) {
            let center2 = CGPoint(x: rect.midX * 0.65, y: rect.midY * 0.45)
            ctx.drawRadialGradient(orb2, startCenter: center2, startRadius: 6, endCenter: center2, endRadius: 190, options: [])
        }
    }

    static func drawDesktopCoexistenceHint(
        in rect: CGRect,
        side: EdgeDockSide,
        bezelThickness: CGFloat,
        skin: EdgeSkinDefinition
    ) {
        let cardInset: CGFloat = 24
        let windowRect: CGRect
        switch side {
        case .right:
            windowRect = CGRect(
                x: -28,
                y: 34,
                width: rect.width - bezelThickness - 10,
                height: rect.height - 68
            )
        case .left:
            windowRect = CGRect(
                x: bezelThickness + 38,
                y: 34,
                width: rect.width - bezelThickness - 10,
                height: rect.height - 68
            )
        case .top:
            windowRect = CGRect(
                x: cardInset,
                y: -24,
                width: rect.width - cardInset * 2,
                height: rect.height - bezelThickness - 38
            )
        }

        let windowPath = NSBezierPath(roundedRect: windowRect, xRadius: 14, yRadius: 14)
        let fillAlpha: CGFloat = skin.isDark ? 0.22 : 0.42
        let strokeAlpha: CGFloat = skin.isDark ? 0.16 : 0.30
        (skin.isDark ? NSColor.black : NSColor.white).withAlphaComponent(fillAlpha).setFill()
        windowPath.fill()
        NSColor.white.withAlphaComponent(strokeAlpha).setStroke()
        windowPath.lineWidth = 0.85
        windowPath.stroke()

        // Delicate macOS overlay scrollbar thumb near right edge demonstrating zero click occlusion.
        if side == .right {
            let thumbRect = CGRect(
                x: windowRect.maxX - 9,
                y: windowRect.midY - 46,
                width: 5,
                height: 92
            )
            NSColor.white.withAlphaComponent(skin.isDark ? 0.30 : 0.55).setFill()
            NSBezierPath(roundedRect: thumbRect, xRadius: 2.5, yRadius: 2.5).fill()
        }
    }

    static func drawHardwareBezel(in rect: CGRect, side: EdgeDockSide, bezelThickness: CGFloat) {
        let bezelRect: CGRect
        let innerLineStart: CGPoint
        let innerLineEnd: CGPoint

        switch side {
        case .left:
            bezelRect = CGRect(x: 0, y: 0, width: bezelThickness, height: rect.height)
            innerLineStart = CGPoint(x: bezelThickness, y: 0)
            innerLineEnd = CGPoint(x: bezelThickness, y: rect.height)
        case .right:
            bezelRect = CGRect(x: rect.width - bezelThickness, y: 0, width: bezelThickness, height: rect.height)
            innerLineStart = CGPoint(x: rect.width - bezelThickness, y: 0)
            innerLineEnd = CGPoint(x: rect.width - bezelThickness, y: rect.height)
        case .top:
            bezelRect = CGRect(x: 0, y: rect.height - bezelThickness, width: rect.width, height: bezelThickness)
            innerLineStart = CGPoint(x: 0, y: rect.height - bezelThickness)
            innerLineEnd = CGPoint(x: rect.width, y: rect.height - bezelThickness)
        }

        NSColor(srgbRed: 0.035, green: 0.035, blue: 0.048, alpha: 1.0).setFill()
        bezelRect.fill()

        let edgeLine = NSBezierPath()
        edgeLine.move(to: innerLineStart)
        edgeLine.line(to: innerLineEnd)
        NSColor.white.withAlphaComponent(0.14).setStroke()
        edgeLine.lineWidth = 0.75
        edgeLine.stroke()
    }

    static func drawCursorIndicator(
        at apexPoint: CGPoint,
        side: EdgeDockSide,
        velocity: Double,
        skin: EdgeSkinDefinition
    ) {
        let accent = EdgeChromePalette.nsColor(hexString: skin.palette.accentHex, alpha: 0.92)
        let outerRing = CGRect(x: apexPoint.x - 9, y: apexPoint.y - 9, width: 18, height: 18)
        let innerDot = CGRect(x: apexPoint.x - 3, y: apexPoint.y - 3, width: 6, height: 6)

        accent.withAlphaComponent(0.24).setFill()
        NSBezierPath(ovalIn: outerRing).fill()

        NSColor.white.withAlphaComponent(0.88).setStroke()
        let ringPath = NSBezierPath(ovalIn: outerRing)
        ringPath.lineWidth = 1.25
        ringPath.stroke()

        NSColor.white.withAlphaComponent(0.96).setFill()
        NSBezierPath(ovalIn: innerDot).fill()

        // Delicate velocity-tail ticks illustrating tangential drag direction.
        if abs(velocity) > 60 {
            let dir: CGFloat = velocity > 0 ? -1 : 1
            for step in 1...3 {
                let offset = CGFloat(step) * 8.5 * dir
                let dotCenter: CGPoint = side.isVertical
                    ? CGPoint(x: apexPoint.x, y: apexPoint.y + offset)
                    : CGPoint(x: apexPoint.x + offset, y: apexPoint.y)
                let radius = max(1.0, 2.2 - CGFloat(step) * 0.45)
                let alpha = max(0.15, 0.58 - CGFloat(step) * 0.14)
                accent.withAlphaComponent(alpha).setFill()
                let rect = CGRect(x: dotCenter.x - radius, y: dotCenter.y - radius, width: radius * 2, height: radius * 2)
                NSBezierPath(ovalIn: rect).fill()
            }
        }
    }

    static func drawSnapshotBadge(
        in rect: CGRect,
        side: EdgeDockSide,
        skin: EdgeSkinDefinition,
        apertureSize: CGSize
    ) {
        let primaryColor = EdgeChromePalette.nsColor(hexString: skin.palette.primaryTextHex, alpha: 0.96)
        let secondaryColor = EdgeChromePalette.nsColor(hexString: skin.palette.secondaryTextHex, alpha: 0.92)
        let titleStyle = NSMutableParagraphStyle()
        titleStyle.lineBreakMode = .byTruncatingTail

        let title = NSAttributedString(
            string: "\(skin.name) · Venom 液态磁吸",
            attributes: [
                .font: NSFont.systemFont(ofSize: 12.5, weight: .semibold),
                .foregroundColor: primaryColor,
                .paragraphStyle: titleStyle,
            ]
        )
        let dims = "\(Int(apertureSize.width))×\(Int(apertureSize.height))pt 局部孔径 · 静止 0% CPU"
        let subtitle = NSAttributedString(
            string: dims,
            attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium),
                .foregroundColor: secondaryColor,
                .paragraphStyle: titleStyle,
            ]
        )

        let measuredWidth = max(title.size().width, subtitle.size().width) + 28
        let pillWidth = min(max(244, ceil(measuredWidth)), rect.width - 76)
        let pillHeight: CGFloat = 54
        let pillOrigin: CGPoint
        switch side {
        case .right:
            pillOrigin = CGPoint(x: 24, y: rect.height - pillHeight - 24)
        case .left:
            pillOrigin = CGPoint(x: rect.width - pillWidth - 24, y: rect.height - pillHeight - 24)
        case .top:
            pillOrigin = CGPoint(x: 24, y: 24)
        }
        let pillRect = CGRect(origin: pillOrigin, size: CGSize(width: pillWidth, height: pillHeight))
        let pillPath = NSBezierPath(roundedRect: pillRect, xRadius: 14, yRadius: 14)

        let bgColor = EdgeChromePalette.nsColor(hexString: skin.palette.baseHex, alpha: 0.86)
        let strokeColor = EdgeChromePalette.nsColor(hexString: skin.palette.accentHex, alpha: 0.42)
        bgColor.setFill()
        pillPath.fill()
        strokeColor.setStroke()
        pillPath.lineWidth = 1.0
        pillPath.stroke()

        let textWidth = max(40, pillRect.width - 28)
        title.draw(in: CGRect(x: pillRect.minX + 14, y: pillRect.maxY - 25, width: textWidth, height: 18))
        subtitle.draw(in: CGRect(x: pillRect.minX + 14, y: pillRect.minY + 10, width: textWidth, height: 16))
    }
}
