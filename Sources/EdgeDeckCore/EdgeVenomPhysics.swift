import CoreGraphics
import Foundation

/// Tuning parameters for the Venom liquid edge bulge spring and compactly-supported quintic kernel.
public struct EdgeVenomPhysicsConfig: Equatable, Sendable {
    public static let `default` = EdgeVenomPhysicsConfig()

    /// Natural angular frequency (rad/s) for amplitude spring.
    public var amplitudeAngularFrequency: Double
    /// Natural angular frequency (rad/s) for along-edge center tracking.
    public var centerAngularFrequency: Double
    /// Dimensionless second-order spring damping ratio (`< 1.0` elastic bounce, `1.0` critically damped, `> 1.0` viscous heavy).
    public var dampingRatio: Double
    /// Exponential decay rate (1/s) governing viscous tail relaxation.
    public var stretchDecayRate: Double
    /// Reference tangential speed (pt/s) producing full viscous stretch asymmetry.
    public var referenceStretchSpeed: Double
    /// Maximum protrusion amplitude (pt) before skin `bulgeIntensity` scaling.
    public var maxAmplitude: Double
    /// Base half-width (pt) of the quintic support before skin `bulgeSpread` scaling.
    public var baseHalfWidth: Double
    /// Length of the roaming local aperture along the screen bezel (pt).
    public var apertureLength: Double
    /// Depth/thickness of the roaming local aperture perpendicular to the bezel (pt).
    public var apertureThickness: Double

    public init(
        amplitudeAngularFrequency: Double = 22.0,
        centerAngularFrequency: Double = 26.0,
        dampingRatio: Double = 1.0,
        stretchDecayRate: Double = 12.0,
        referenceStretchSpeed: Double = 900.0,
        maxAmplitude: Double = 26.0,
        baseHalfWidth: Double = 84.0,
        apertureLength: Double = 280.0,
        apertureThickness: Double = 40.0
    ) {
        self.amplitudeAngularFrequency = amplitudeAngularFrequency
        self.centerAngularFrequency = centerAngularFrequency
        self.dampingRatio = min(max(dampingRatio.isFinite ? dampingRatio : 1.0, 0.45), 1.60)
        self.stretchDecayRate = stretchDecayRate
        self.referenceStretchSpeed = referenceStretchSpeed
        self.maxAmplitude = maxAmplitude
        self.baseHalfWidth = baseHalfWidth
        self.apertureLength = apertureLength
        self.apertureThickness = apertureThickness
    }
}

/// Compactly-supported C² quintic bulge kernel with velocity-asymmetric viscous stretching.
public enum EdgeVenomKernel {
    /// Canonical C² quintic kernel: `h(u) = A * max(0, 1 - u^2)^3` for `|u| <= 1`, `0` outside.
    public static func evaluate(u: Double, amplitude: Double) -> Double {
        guard u.isFinite, amplitude.isFinite, amplitude > 0 else { return 0 }
        let absU = abs(u)
        guard absU < 1.0 else { return 0 }
        let term = 1.0 - absU * absU
        return amplitude * term * term * term
    }

    /// Evaluates the bulge height at signed distance `offset` from the bulge apex.
    /// Fast tangential motion compresses the leading edge and stretches the trailing meniscus tail.
    public static func evaluateAsymmetric(
        offset: Double,
        halfWidth: Double,
        amplitude: Double,
        stretchVelocity: Double,
        referenceSpeed: Double = 900.0,
        maxHalfWidth: Double = 136.0
    ) -> Double {
        guard offset.isFinite, halfWidth.isFinite, halfWidth > 1e-4, amplitude.isFinite, amplitude > 0 else {
            return 0
        }
        let safeVel = stretchVelocity.isFinite ? stretchVelocity : 0
        let safeRef = max(100.0, referenceSpeed.isFinite ? referenceSpeed : 900.0)
        let bias = min(max(safeVel / safeRef, -0.65), 0.65)
        let absBias = abs(bias)

        let isLeading = (offset * bias) > 0
        let scale = isLeading ? (1.0 - 0.28 * absBias) : (1.0 + 0.55 * absBias)
        let effectiveHalfWidth = min(max(halfWidth * scale, 12.0), max(12.0, maxHalfWidth))
        return evaluate(u: offset / effectiveHalfWidth, amplitude: amplitude)
    }
}

/// Pure headless critically-damped spring solver for Venom liquid edge physics.
public struct EdgeVenomSpringState: Equatable, Sendable {
    public var amplitude: Double
    public var amplitudeVelocity: Double
    public var centerOffset: Double
    public var centerVelocity: Double
    public var stretchVelocity: Double
    public var targetAmplitude: Double
    public var targetCenter: Double

    public init(
        amplitude: Double = 0,
        amplitudeVelocity: Double = 0,
        centerOffset: Double = 0,
        centerVelocity: Double = 0,
        stretchVelocity: Double = 0,
        targetAmplitude: Double = 0,
        targetCenter: Double = 0
    ) {
        self.amplitude = amplitude
        self.amplitudeVelocity = amplitudeVelocity
        self.centerOffset = centerOffset
        self.centerVelocity = centerVelocity
        self.stretchVelocity = stretchVelocity
        self.targetAmplitude = targetAmplitude
        self.targetCenter = targetCenter
    }

    /// Exact dormancy invariant guaranteeing 0 FPS / 0.0% CPU sleep when the bulge has retracted.
    public var isSettled: Bool {
        abs(amplitude) < 0.08
            && abs(amplitudeVelocity) < 0.5
            && abs(centerVelocity) < 1.0
            && targetAmplitude == 0
    }

    public mutating func engage(targetAmplitude: Double, targetCenter: Double) {
        self.targetAmplitude = targetAmplitude.isFinite ? max(0, targetAmplitude) : 0
        if targetCenter.isFinite {
            self.targetCenter = targetCenter
        }
    }

    public mutating func disengage() {
        self.targetAmplitude = 0
    }

    public mutating func snapToRest() {
        amplitude = 0
        amplitudeVelocity = 0
        centerVelocity = 0
        stretchVelocity = 0
        targetAmplitude = 0
        centerOffset = targetCenter
    }

    /// Advances all second-order damped springs analytically over clamped `dt` seconds
    /// (supporting underdamped `< 1`, critically damped `== 1`, and viscous overdamped `> 1` regimes).
    public mutating func step(dt rawDT: Double, config: EdgeVenomPhysicsConfig = .default) {
        guard rawDT.isFinite, rawDT > 0 else { return }
        let dt = min(rawDT, 1.0 / 15.0)
        let zeta = min(max(config.dampingRatio.isFinite ? config.dampingRatio : 1.0, 0.45), 1.60)

        let ampResult = Self.dampedSpringStep(
            value: amplitude,
            velocity: amplitudeVelocity,
            target: max(0, targetAmplitude.isFinite ? targetAmplitude : 0),
            omega: max(1.0, config.amplitudeAngularFrequency),
            zeta: zeta,
            dt: dt
        )
        if ampResult.value < 0 {
            amplitude = 0
            amplitudeVelocity = max(0, ampResult.velocity)
        } else {
            amplitude = ampResult.value
            amplitudeVelocity = ampResult.velocity
        }

        // Center tracking keeps a slightly calmer minimum damping so along-edge tracking never jitters.
        let centerZeta = max(0.76, zeta)
        let centerResult = Self.dampedSpringStep(
            value: centerOffset,
            velocity: centerVelocity,
            target: targetCenter.isFinite ? targetCenter : centerOffset,
            omega: max(1.0, config.centerAngularFrequency),
            zeta: centerZeta,
            dt: dt
        )
        centerOffset = centerResult.value
        centerVelocity = centerResult.velocity

        let blend = 1.0 - exp(-max(0.5, config.stretchDecayRate) * dt)
        let targetStretch = targetAmplitude > 0 ? centerVelocity : 0
        stretchVelocity += (targetStretch - stretchVelocity) * blend
        if !stretchVelocity.isFinite {
            stretchVelocity = 0
        }
    }

    private static func dampedSpringStep(
        value: Double,
        velocity: Double,
        target: Double,
        omega: Double,
        zeta: Double,
        dt: Double
    ) -> (value: Double, velocity: Double) {
        let safeVal = value.isFinite ? value : target
        let safeVel = velocity.isFinite ? velocity : 0
        let x0 = safeVal - target

        if abs(zeta - 1.0) <= 1e-3 {
            let decay = exp(-omega * dt)
            let c = safeVel + omega * x0
            let nextValue = target + decay * (x0 + c * dt)
            let nextVelocity = decay * (safeVel - omega * c * dt)
            return (nextValue, nextVelocity)
        } else if zeta < 1.0 {
            let omegaD = omega * sqrt(max(1e-6, 1.0 - zeta * zeta))
            let decay = exp(-zeta * omega * dt)
            let a = x0
            let b = (safeVel + zeta * omega * x0) / omegaD
            let cosWT = cos(omegaD * dt)
            let sinWT = sin(omegaD * dt)
            let disp = decay * (a * cosWT + b * sinWT)
            let vel = decay * ((omegaD * b - zeta * omega * a) * cosWT - (omegaD * a + zeta * omega * b) * sinWT)
            return (target + disp, vel)
        } else {
            let gamma = omega * sqrt(max(1e-6, zeta * zeta - 1.0))
            let r1 = -zeta * omega + gamma
            let r2 = -zeta * omega - gamma
            let c1 = (safeVel - r2 * x0) / (2.0 * gamma)
            let c2 = (r1 * x0 - safeVel) / (2.0 * gamma)
            let e1 = exp(r1 * dt)
            let e2 = exp(r2 * dt)
            let disp = c1 * e1 + c2 * e2
            let vel = c1 * r1 * e1 + c2 * r2 * e2
            return (target + disp, vel)
        }
    }
}

/// Samples smooth Venom liquid-bulge boundary coordinates and closed `CGPath` geometry
/// inside a roaming local aperture rect (`40x280pt` for `.left`/`.right`, `280x40pt` for `.top`).
public enum EdgeVenomProfileSampler {
    public static let defaultApertureLength: CGFloat = 280
    public static let defaultApertureThickness: CGFloat = 40

    public static func apertureSize(
        for side: EdgeDockSide,
        length: CGFloat = defaultApertureLength,
        thickness: CGFloat = defaultApertureThickness
    ) -> CGSize {
        switch side {
        case .left, .right:
            return CGSize(width: thickness, height: length)
        case .top:
            return CGSize(width: length, height: thickness)
        }
    }

    /// Computes the screen-space roaming aperture frame centered on `anchorCoordinate` along `side`,
    /// clamped inside `visibleFrame`, together with the residual `apexLocalOffset` from aperture center.
    public static func roamingApertureFrame(
        side: EdgeDockSide,
        anchorCoordinate: CGFloat,
        visibleFrame: CGRect,
        config: EdgeVenomPhysicsConfig = .default
    ) -> (frame: CGRect, apexLocalOffset: CGFloat) {
        let size = apertureSize(
            for: side,
            length: CGFloat(config.apertureLength),
            thickness: CGFloat(config.apertureThickness)
        )
        switch side {
        case .left:
            let minY = visibleFrame.minY
            let maxY = max(minY, visibleFrame.maxY - size.height)
            let clampedOriginY = min(max(anchorCoordinate - size.height * 0.5, minY), maxY)
            let frame = CGRect(x: visibleFrame.minX, y: clampedOriginY, width: size.width, height: min(size.height, visibleFrame.height))
            return (frame, anchorCoordinate - frame.midY)

        case .right:
            let minY = visibleFrame.minY
            let maxY = max(minY, visibleFrame.maxY - size.height)
            let clampedOriginY = min(max(anchorCoordinate - size.height * 0.5, minY), maxY)
            let frame = CGRect(x: visibleFrame.maxX - size.width, y: clampedOriginY, width: size.width, height: min(size.height, visibleFrame.height))
            return (frame, anchorCoordinate - frame.midY)

        case .top:
            let minX = visibleFrame.minX
            let maxX = max(minX, visibleFrame.maxX - size.width)
            let clampedOriginX = min(max(anchorCoordinate - size.width * 0.5, minX), maxX)
            let frame = CGRect(x: clampedOriginX, y: visibleFrame.maxY - size.height, width: min(size.width, visibleFrame.width), height: size.height)
            return (frame, anchorCoordinate - frame.midX)
        }
    }

    /// Samples smooth boundary points along the free liquid edge of `rect`.
    /// - Parameter isFlipped: `false` (default) uses AppKit/CALayer bottom-left coordinates (`maxY` is top bezel);
    ///   `true` uses SwiftUI top-left coordinates (`minY` is top bezel).
    public static func samplePoints(
        side: EdgeDockSide,
        in rect: CGRect,
        state: EdgeVenomSpringState,
        liquid: EdgeSkinLiquid = EdgeSkinLiquid(),
        apexLocalOffset: CGFloat = 0,
        sampleCount: Int = 48,
        isFlipped: Bool = false,
        config: EdgeVenomPhysicsConfig = .default
    ) -> [CGPoint] {
        guard rect.width > 1, rect.height > 1 else { return [] }
        let steps = max(8, min(sampleCount, 128))
        let intensity = min(max(liquid.bulgeIntensity.isFinite ? liquid.bulgeIntensity : 1.0, 0.0), 1.5)
        let spread = min(max(liquid.bulgeSpread.isFinite ? liquid.bulgeSpread : 1.0, 0.5), 1.5)

        let span = side.isVertical ? rect.height : rect.width
        let depthLimit = max(0, (side.isVertical ? rect.width : rect.height) - 1.0)
        let scaledAmplitude = min(max(0, state.amplitude * intensity), Double(depthLimit))
        let halfWidth = config.baseHalfWidth * spread
        let maxHalfWidth = max(16.0, Double(span) * 0.5 - 2.0)

        var points: [CGPoint] = []
        points.reserveCapacity(steps + 1)

        for index in 0...steps {
            let t = CGFloat(index) / CGFloat(steps)
            switch side {
            case .left:
                let y = rect.minY + t * rect.height
                let offset = Double(y - (rect.midY + apexLocalOffset))
                let h = CGFloat(EdgeVenomKernel.evaluateAsymmetric(
                    offset: offset,
                    halfWidth: halfWidth,
                    amplitude: scaledAmplitude,
                    stretchVelocity: state.stretchVelocity,
                    referenceSpeed: config.referenceStretchSpeed,
                    maxHalfWidth: maxHalfWidth
                ))
                points.append(CGPoint(x: min(rect.maxX, rect.minX + h), y: y))

            case .right:
                let y = rect.minY + t * rect.height
                let offset = Double(y - (rect.midY + apexLocalOffset))
                let h = CGFloat(EdgeVenomKernel.evaluateAsymmetric(
                    offset: offset,
                    halfWidth: halfWidth,
                    amplitude: scaledAmplitude,
                    stretchVelocity: state.stretchVelocity,
                    referenceSpeed: config.referenceStretchSpeed,
                    maxHalfWidth: maxHalfWidth
                ))
                points.append(CGPoint(x: max(rect.minX, rect.maxX - h), y: y))

            case .top:
                let x = rect.minX + t * rect.width
                let offset = Double(x - (rect.midX + apexLocalOffset))
                let h = CGFloat(EdgeVenomKernel.evaluateAsymmetric(
                    offset: offset,
                    halfWidth: halfWidth,
                    amplitude: scaledAmplitude,
                    stretchVelocity: state.stretchVelocity,
                    referenceSpeed: config.referenceStretchSpeed,
                    maxHalfWidth: maxHalfWidth
                ))
                let y = isFlipped ? min(rect.maxY, rect.minY + h) : max(rect.minY, rect.maxY - h)
                points.append(CGPoint(x: x, y: y))
            }
        }
        return points
    }

    /// Builds a closed `CGPath` anchored flush to the screen bezel for direct `CAShapeLayer` rendering.
    public static func buildCGPath(
        side: EdgeDockSide,
        in rect: CGRect,
        state: EdgeVenomSpringState,
        liquid: EdgeSkinLiquid = EdgeSkinLiquid(),
        apexLocalOffset: CGFloat = 0,
        sampleCount: Int = 48,
        isFlipped: Bool = false,
        config: EdgeVenomPhysicsConfig = .default
    ) -> CGPath {
        let points = samplePoints(
            side: side,
            in: rect,
            state: state,
            liquid: liquid,
            apexLocalOffset: apexLocalOffset,
            sampleCount: sampleCount,
            isFlipped: isFlipped,
            config: config
        )
        let path = CGMutablePath()
        guard let first = points.first, let last = points.last else { return path }

        let bezelStart: CGPoint
        let bezelEnd: CGPoint
        switch side {
        case .left:
            bezelStart = CGPoint(x: rect.minX, y: first.y)
            bezelEnd = CGPoint(x: rect.minX, y: last.y)
        case .right:
            bezelStart = CGPoint(x: rect.maxX, y: first.y)
            bezelEnd = CGPoint(x: rect.maxX, y: last.y)
        case .top:
            let bezelY = isFlipped ? rect.minY : rect.maxY
            bezelStart = CGPoint(x: first.x, y: bezelY)
            bezelEnd = CGPoint(x: last.x, y: bezelY)
        }

        path.move(to: bezelStart)
        path.addLine(to: first)
        for point in points.dropFirst() {
            path.addLine(to: point)
        }
        path.addLine(to: bezelEnd)
        path.closeSubpath()
        return path
    }
}

// MARK: - Phase 1: Outer-Perimeter 3-Side Arc-Length Normal Venom Physics

/// A single arc-length-parameterized sample along an expanded panel's exposed 3-side outer contour
/// (`上 / 右 / 下` for `.left`, `上 / 左 / 下` for `.right`, `左 / 下 / 右` for `.top` & Dynamic Island).
public struct EdgePerimeterContourSample: Equatable, Sendable {
    public let point: CGPoint
    public let normal: CGVector
    public let arcLength: Double
    public let bezelTaper: Double

    public init(point: CGPoint, normal: CGVector, arcLength: Double, bezelTaper: Double) {
        self.point = point
        self.normal = normal
        self.arcLength = arcLength
        self.bezelTaper = bezelTaper
    }
}

/// Pre-sampled uniform-arc-length contour table for an expanded panel's exposed outer perimeter
/// in AppKit bottom-left (`+X` right, `+Y` up) coordinates.
public struct EdgePerimeterContourTable: Equatable, Sendable {
    public let side: EdgeDockSide
    public let panelRect: CGRect
    public let flareHeight: CGFloat
    public let flareReach: CGFloat
    public let outerCornerRadius: CGFloat
    public let bezierTension: CGFloat
    public let samples: [EdgePerimeterContourSample]
    public let totalArcLength: Double

    private static let bezelLeadC1: CGFloat = 0.24
    private static let bezelLeadC2: CGFloat = 0.56
    private static let shoulderQ1: CGFloat = 0.36
    private static let shoulderQ2: CGFloat = 0.36 + 0.36 * (0.56 - 0.24) / (1.0 - 0.56)

    public init(
        side: EdgeDockSide,
        panelRect: CGRect,
        flareHeight: CGFloat = EdgeArchitecturalMetrics.flareHeight,
        flareReach: CGFloat = EdgeArchitecturalMetrics.flareReach,
        outerCornerRadius: CGFloat = EdgeArchitecturalMetrics.outerCornerRadius,
        bezierTension: CGFloat = EdgeArchitecturalMetrics.defaultBezierTension,
        sampleCount: Int = 144,
        bezelTaperDistance: Double = 28.0
    ) {
        self.side = side
        self.panelRect = panelRect
        self.flareHeight = flareHeight
        self.flareReach = flareReach
        self.outerCornerRadius = outerCornerRadius
        self.bezierTension = bezierTension

        guard panelRect.width > 2, panelRect.height > 2 else {
            self.samples = []
            self.totalArcLength = 0
            return
        }

        let densePoints = Self.buildDenseContourPolyline(
            side: side,
            in: panelRect,
            flareHeight: flareHeight,
            flareReach: flareReach,
            outerCornerRadius: outerCornerRadius,
            tension: bezierTension
        )

        guard densePoints.count >= 4 else {
            self.samples = []
            self.totalArcLength = 0
            return
        }

        var cumulative: [Double] = [0.0]
        cumulative.reserveCapacity(densePoints.count)
        var running = 0.0
        for idx in 1..<densePoints.count {
            let dx = Double(densePoints[idx].x - densePoints[idx - 1].x)
            let dy = Double(densePoints[idx].y - densePoints[idx - 1].y)
            running += hypot(dx, dy)
            cumulative.append(running)
        }

        self.totalArcLength = running
        guard running > 1.0 else {
            self.samples = []
            return
        }

        let targetSteps = max(24, min(sampleCount, 320))
        var uniformPoints: [CGPoint] = []
        var uniformArcs: [Double] = []
        uniformPoints.reserveCapacity(targetSteps + 1)
        uniformArcs.reserveCapacity(targetSteps + 1)

        var segIdx = 0
        for step in 0...targetSteps {
            let targetS = (Double(step) / Double(targetSteps)) * running
            while segIdx + 1 < cumulative.count - 1 && cumulative[segIdx + 1] < targetS {
                segIdx += 1
            }
            let s0 = cumulative[segIdx]
            let s1 = cumulative[min(segIdx + 1, cumulative.count - 1)]
            let p0 = densePoints[segIdx]
            let p1 = densePoints[min(segIdx + 1, densePoints.count - 1)]
            let span = max(1e-9, s1 - s0)
            let alpha = CGFloat(min(max((targetS - s0) / span, 0.0), 1.0))
            let pt = CGPoint(
                x: p0.x + (p1.x - p0.x) * alpha,
                y: p0.y + (p1.y - p0.y) * alpha
            )
            uniformPoints.append(pt)
            uniformArcs.append(targetS)
        }

        let taperSpan = max(4.0, min(bezelTaperDistance, running * 0.25))
        var builtSamples: [EdgePerimeterContourSample] = []
        builtSamples.reserveCapacity(uniformPoints.count)

        for idx in 0..<uniformPoints.count {
            let prev = uniformPoints[max(0, idx - 1)]
            let next = uniformPoints[min(uniformPoints.count - 1, idx + 1)]
            let tx = Double(next.x - prev.x)
            let ty = Double(next.y - prev.y)
            let tLen = hypot(tx, ty)

            let normal: CGVector
            if tLen > 1e-7 {
                let ux = tx / tLen
                let uy = ty / tLen
                switch side {
                case .left:
                    // Clockwise traversal in +Y-up coordinates -> outward normal is (-uy, +ux)
                    normal = CGVector(dx: -uy, dy: ux)
                case .right, .top:
                    // Counter-clockwise traversal in +Y-up coordinates -> outward normal is (+uy, -ux)
                    normal = CGVector(dx: uy, dy: -ux)
                }
            } else {
                switch side {
                case .left: normal = CGVector(dx: 1, dy: 0)
                case .right: normal = CGVector(dx: -1, dy: 0)
                case .top: normal = CGVector(dx: 0, dy: -1)
                }
            }

            let s = uniformArcs[idx]
            let distFromNearestBezelTip = min(s, running - s)
            let taper: Double
            if distFromNearestBezelTip >= taperSpan {
                taper = 1.0
            } else if distFromNearestBezelTip <= 0 {
                taper = 0.0
            } else {
                let phase = (0.5 * Double.pi) * (distFromNearestBezelTip / taperSpan)
                let sinVal = sin(phase)
                taper = sinVal * sinVal
            }

            builtSamples.append(
                EdgePerimeterContourSample(
                    point: uniformPoints[idx],
                    normal: normal,
                    arcLength: s,
                    bezelTaper: taper
                )
            )
        }

        self.samples = builtSamples
    }

    /// Builds the exact closed `CGPath` matching `EdgeArchitecturalCurveShape` in AppKit `+Y`-up coordinates.
    public func buildPanelArchitecturalCGPath(inset: CGFloat = 0) -> CGPath {
        let pts = Self.buildDenseContourPolyline(
            side: side,
            in: panelRect,
            flareHeight: flareHeight,
            flareReach: flareReach,
            outerCornerRadius: outerCornerRadius,
            tension: bezierTension,
            inset: inset
        )
        let path = CGMutablePath()
        guard let first = pts.first else { return path }
        path.move(to: first)
        for pt in pts.dropFirst() {
            path.addLine(to: pt)
        }
        path.closeSubpath()
        return path
    }

    private static func buildDenseContourPolyline(
        side: EdgeDockSide,
        in rect: CGRect,
        flareHeight: CGFloat,
        flareReach: CGFloat,
        outerCornerRadius: CGFloat,
        tension: CGFloat,
        inset: CGFloat = 0
    ) -> [CGPoint] {
        let clamped = EdgeArchitecturalMetrics(
            flareHeight: flareHeight,
            flareReach: flareReach,
            outerCornerRadius: outerCornerRadius,
            bezierTension: tension
        ).clamped(for: side, in: rect.size)

        let fh = clamped.flareHeight
        let fr = clamped.flareReach
        let t = clamped.bezierTension
        let d = max(0, inset)
        let r = max(0, clamped.outerCornerRadius - d)

        var pts: [CGPoint] = []
        pts.reserveCapacity(160)

        func appendCubic(from p0: CGPoint, c1: CGPoint, c2: CGPoint, to p3: CGPoint, steps: Int = 18) {
            for step in 1...steps {
                let u = CGFloat(step) / CGFloat(steps)
                let inv = 1.0 - u
                let b0 = inv * inv * inv
                let b1 = 3.0 * inv * inv * u
                let b2 = 3.0 * inv * u * u
                let b3 = u * u * u
                pts.append(
                    CGPoint(
                        x: b0 * p0.x + b1 * c1.x + b2 * c2.x + b3 * p3.x,
                        y: b0 * p0.y + b1 * c1.y + b2 * c2.y + b3 * p3.y
                    )
                )
            }
        }

        func appendLine(from p0: CGPoint, to p1: CGPoint, maxSegmentLength: CGFloat = 6.0) {
            let dist = hypot(p1.x - p0.x, p1.y - p0.y)
            guard dist > 1e-4 else { return }
            let steps = max(1, Int(ceil(dist / maxSegmentLength)))
            for step in 1...steps {
                let u = CGFloat(step) / CGFloat(steps)
                pts.append(
                    CGPoint(
                        x: p0.x + (p1.x - p0.x) * u,
                        y: p0.y + (p1.y - p0.y) * u
                    )
                )
            }
        }

        func appendEnteringMeniscus(bezelTip: CGPoint, bezelVec: CGVector, outVec: CGVector) -> CGPoint {
            let p1 = CGPoint(x: bezelTip.x + bezelVec.dx * bezelLeadC1, y: bezelTip.y + bezelVec.dy * bezelLeadC1)
            let p2 = CGPoint(x: bezelTip.x + bezelVec.dx * bezelLeadC2, y: bezelTip.y + bezelVec.dy * bezelLeadC2)
            let q1 = CGPoint(
                x: bezelTip.x + bezelVec.dx + outVec.dx * shoulderQ1,
                y: bezelTip.y + bezelVec.dy + outVec.dy * shoulderQ1
            )
            let q2 = CGPoint(
                x: bezelTip.x + bezelVec.dx + outVec.dx * shoulderQ2,
                y: bezelTip.y + bezelVec.dy + outVec.dy * shoulderQ2
            )
            let mid = CGPoint(x: (p2.x + q1.x) * 0.5, y: (p2.y + q1.y) * 0.5)
            let end = CGPoint(x: bezelTip.x + bezelVec.dx + outVec.dx, y: bezelTip.y + bezelVec.dy + outVec.dy)
            appendCubic(from: bezelTip, c1: p1, c2: p2, to: mid, steps: 14)
            appendCubic(from: mid, c1: q1, c2: q2, to: end, steps: 14)
            return end
        }

        func appendLeavingMeniscus(from start: CGPoint, bezelTip: CGPoint, bezelVec: CGVector, outVec: CGVector) {
            let p1 = CGPoint(x: bezelTip.x + bezelVec.dx * bezelLeadC1, y: bezelTip.y + bezelVec.dy * bezelLeadC1)
            let p2 = CGPoint(x: bezelTip.x + bezelVec.dx * bezelLeadC2, y: bezelTip.y + bezelVec.dy * bezelLeadC2)
            let q1 = CGPoint(
                x: bezelTip.x + bezelVec.dx + outVec.dx * shoulderQ1,
                y: bezelTip.y + bezelVec.dy + outVec.dy * shoulderQ1
            )
            let q2 = CGPoint(
                x: bezelTip.x + bezelVec.dx + outVec.dx * shoulderQ2,
                y: bezelTip.y + bezelVec.dy + outVec.dy * shoulderQ2
            )
            let mid = CGPoint(x: (p2.x + q1.x) * 0.5, y: (p2.y + q1.y) * 0.5)
            appendCubic(from: start, c1: q2, c2: q1, to: mid, steps: 14)
            appendCubic(from: mid, c1: p2, c2: p1, to: bezelTip, steps: 14)
        }

        switch side {
        case .left:
            // AppKit +Y-up: top bezel corner is (minX, maxY), bottom bezel corner is (minX, minY).
            let leftX = rect.minX
            let rightX = max(rect.maxX - d, leftX + 1)
            let topShoulderY = max(rect.maxY - fh - d, rect.midY)
            let botShoulderY = min(topShoulderY, rect.minY + fh + d)
            let fY = max(0, rect.maxY - topShoulderY)
            let cr = min(r, max(0, (topShoulderY - botShoulderY) * 0.5), max(0, rightX - leftX))
            let fX = min(fr, max(0, rightX - leftX - cr))

            let startTip = CGPoint(x: leftX, y: rect.maxY)
            pts.append(startTip)
            let s1 = appendEnteringMeniscus(
                bezelTip: startTip,
                bezelVec: CGVector(dx: 0, dy: -fY),
                outVec: CGVector(dx: fX, dy: 0)
            )
            let topCornerStart = CGPoint(x: rightX - cr, y: topShoulderY)
            appendLine(from: s1, to: topCornerStart)
            let topCornerEnd = CGPoint(x: rightX, y: topShoulderY - cr)
            appendCubic(
                from: topCornerStart,
                c1: CGPoint(x: rightX - cr * (1 - t), y: topShoulderY),
                c2: CGPoint(x: rightX, y: topShoulderY - cr * (1 - t)),
                to: topCornerEnd
            )
            let botCornerStart = CGPoint(x: rightX, y: botShoulderY + cr)
            appendLine(from: topCornerEnd, to: botCornerStart)
            let botCornerEnd = CGPoint(x: rightX - cr, y: botShoulderY)
            appendCubic(
                from: botCornerStart,
                c1: CGPoint(x: rightX, y: botShoulderY + cr * (1 - t)),
                c2: CGPoint(x: rightX - cr * (1 - t), y: botShoulderY),
                to: botCornerEnd
            )
            let leaveStart = CGPoint(x: leftX + fX, y: botShoulderY)
            appendLine(from: botCornerEnd, to: leaveStart)
            appendLeavingMeniscus(
                from: leaveStart,
                bezelTip: CGPoint(x: leftX, y: rect.minY),
                bezelVec: CGVector(dx: 0, dy: botShoulderY - rect.minY),
                outVec: CGVector(dx: fX, dy: 0)
            )

        case .right:
            let rightX = rect.maxX
            let leftX = min(rect.minX + d, rightX - 1)
            let topShoulderY = max(rect.maxY - fh - d, rect.midY)
            let botShoulderY = min(topShoulderY, rect.minY + fh + d)
            let fY = max(0, rect.maxY - topShoulderY)
            let cr = min(r, max(0, (topShoulderY - botShoulderY) * 0.5), max(0, rightX - leftX))
            let fX = min(fr, max(0, rightX - leftX - cr))

            let startTip = CGPoint(x: rightX, y: rect.maxY)
            pts.append(startTip)
            let s1 = appendEnteringMeniscus(
                bezelTip: startTip,
                bezelVec: CGVector(dx: 0, dy: -fY),
                outVec: CGVector(dx: -fX, dy: 0)
            )
            let topCornerStart = CGPoint(x: leftX + cr, y: topShoulderY)
            appendLine(from: s1, to: topCornerStart)
            let topCornerEnd = CGPoint(x: leftX, y: topShoulderY - cr)
            appendCubic(
                from: topCornerStart,
                c1: CGPoint(x: leftX + cr * (1 - t), y: topShoulderY),
                c2: CGPoint(x: leftX, y: topShoulderY - cr * (1 - t)),
                to: topCornerEnd
            )
            let botCornerStart = CGPoint(x: leftX, y: botShoulderY + cr)
            appendLine(from: topCornerEnd, to: botCornerStart)
            let botCornerEnd = CGPoint(x: leftX + cr, y: botShoulderY)
            appendCubic(
                from: botCornerStart,
                c1: CGPoint(x: leftX, y: botShoulderY + cr * (1 - t)),
                c2: CGPoint(x: leftX + cr * (1 - t), y: botShoulderY),
                to: botCornerEnd
            )
            let leaveStart = CGPoint(x: rightX - fX, y: botShoulderY)
            appendLine(from: botCornerEnd, to: leaveStart)
            appendLeavingMeniscus(
                from: leaveStart,
                bezelTip: CGPoint(x: rightX, y: rect.minY),
                bezelVec: CGVector(dx: 0, dy: botShoulderY - rect.minY),
                outVec: CGVector(dx: -fX, dy: 0)
            )

        case .top:
            // AppKit +Y-up: top screen bezel is rect.maxY, exposed bottom edge is rect.minY.
            let topY = rect.maxY
            let botY = min(rect.minY + d, topY - 1)
            let leftX = min(rect.minX + fh + d, rect.midX)
            let rightX = max(leftX, rect.maxX - fh - d)
            let fX = max(0, leftX - rect.minX)
            let cr = min(r, max(0, (rightX - leftX) * 0.5), max(0, topY - botY))
            let fY = min(fr, max(0, topY - botY - cr))

            let startTip = CGPoint(x: rect.minX, y: topY)
            pts.append(startTip)
            let s1 = appendEnteringMeniscus(
                bezelTip: startTip,
                bezelVec: CGVector(dx: fX, dy: 0),
                outVec: CGVector(dx: 0, dy: -fY)
            )
            let blCornerStart = CGPoint(x: leftX, y: botY + cr)
            appendLine(from: s1, to: blCornerStart)
            let blCornerEnd = CGPoint(x: leftX + cr, y: botY)
            appendCubic(
                from: blCornerStart,
                c1: CGPoint(x: leftX, y: botY + cr * (1 - t)),
                c2: CGPoint(x: leftX + cr * (1 - t), y: botY),
                to: blCornerEnd
            )
            let brCornerStart = CGPoint(x: rightX - cr, y: botY)
            appendLine(from: blCornerEnd, to: brCornerStart)
            let brCornerEnd = CGPoint(x: rightX, y: botY + cr)
            appendCubic(
                from: brCornerStart,
                c1: CGPoint(x: rightX - cr * (1 - t), y: botY),
                c2: CGPoint(x: rightX, y: botY + cr * (1 - t)),
                to: brCornerEnd
            )
            let leaveStart = CGPoint(x: rightX, y: topY - fY)
            appendLine(from: brCornerEnd, to: leaveStart)
            appendLeavingMeniscus(
                from: leaveStart,
                bezelTip: CGPoint(x: rect.maxX, y: topY),
                bezelVec: CGVector(dx: -(rect.maxX - rightX), dy: 0),
                outVec: CGVector(dx: 0, dy: -fY)
            )
        }

        return pts
    }
}

/// Closest-point arc-length projection of a pointer onto an expanded panel's outer perimeter.
public struct EdgePerimeterVenomProjection: Equatable, Sendable {
    public let closestPoint: CGPoint
    public let arcLength: Double
    /// Signed distance along the outward normal (`> 0` outside panel on desktop, `< 0` inside panel).
    public let signedNormalDistance: Double
    /// Absolute Euclidean distance to the closest perimeter sample.
    public let euclideanDistance: Double
    /// Smooth proximity activation factor in `[0, 1]` (`0` when far outside or deep inside the panel).
    public let proximityFactor: Double

    public var isEngaged: Bool {
        proximityFactor > 0.01
    }
}

/// Sampled CoreGraphics paths for rendering the 3-side outer-perimeter Venom liquid membrane.
public struct EdgePerimeterVenomGeometry: @unchecked Sendable {
    public let displacedPoints: [CGPoint]
    public let meniscusFillPath: CGPath
    public let outerRimPath: CGPath?
    public let innerSheenPath: CGPath?
    public let exteriorEvenOddClipPath: CGPath
}

/// Tactile & visual presets for the 3-side outer-perimeter Venom liquid membrane.
public enum EdgePerimeterVenomPreset: String, CaseIterable, Codable, Identifiable, Sendable {
    case subtle
    case balanced
    case viscous
    case symbiote
    case custom

    public var id: String { rawValue }

    public static let selectablePresets: [EdgePerimeterVenomPreset] = [
        .subtle,
        .balanced,
        .viscous,
        .symbiote,
    ]

    public var displayName: String {
        switch self {
        case .subtle: return "克制微澜"
        case .balanced: return "丝滑均衡"
        case .viscous: return "粘稠拉丝"
        case .symbiote: return "狂暴共生"
        case .custom: return "自定义"
        }
    }

    public var subtitle: String {
        switch self {
        case .subtle: return "13pt · 温润收敛 · 65% 微光"
        case .balanced: return "21pt · 临界丝滑 · 100% 高光"
        case .viscous: return "27pt · 柔韧拉丝 · 135% 流光"
        case .symbiote: return "33pt · Q弹磁吸 · 175% 霓虹"
        case .custom: return "手动三轴微调参数"
        }
    }

    public var defaultTuning: EdgePerimeterVenomTuning {
        switch self {
        case .subtle:
            return EdgePerimeterVenomTuning(maxProtrusionPt: 13.0, dampingRatio: 1.18, glowIntensity: 0.65)
        case .balanced, .custom:
            return EdgePerimeterVenomTuning(maxProtrusionPt: 21.0, dampingRatio: 1.00, glowIntensity: 1.00)
        case .viscous:
            return EdgePerimeterVenomTuning(maxProtrusionPt: 27.0, dampingRatio: 0.82, glowIntensity: 1.35)
        case .symbiote:
            return EdgePerimeterVenomTuning(maxProtrusionPt: 33.0, dampingRatio: 0.64, glowIntensity: 1.75)
        }
    }
}

/// User-adjustable 3-axis tuning parameters for the 3-side outer-perimeter Venom liquid membrane.
public struct EdgePerimeterVenomTuning: Equatable, Codable, Sendable {
    public static let protrusionRange: ClosedRange<Double> = 8.0...34.0
    public static let dampingRange: ClosedRange<Double> = 0.55...1.35
    public static let glowRange: ClosedRange<Double> = 0.30...2.00

    public static let balanced = EdgePerimeterVenomPreset.balanced.defaultTuning

    /// Maximum outward protrusion amplitude in points (`8 ... 34 pt`).
    public var maxProtrusionPt: Double
    /// Second-order spring damping ratio (`0.55` bouncy elastic -> `1.00` critically damped -> `1.35` heavy viscous).
    public var dampingRatio: Double
    /// Theme-color rim & halo glow intensity multiplier (`0.30` = 30% -> `2.00` = 200%).
    public var glowIntensity: Double

    public init(
        maxProtrusionPt: Double = 21.0,
        dampingRatio: Double = 1.00,
        glowIntensity: Double = 1.00
    ) {
        self.maxProtrusionPt = Self.clamp(maxProtrusionPt, to: Self.protrusionRange, fallback: 21.0)
        self.dampingRatio = Self.clamp(dampingRatio, to: Self.dampingRange, fallback: 1.00)
        self.glowIntensity = Self.clamp(glowIntensity, to: Self.glowRange, fallback: 1.00)
    }

    /// Matches one of the 4 canonical presets within slider tolerance, or `.custom` otherwise.
    public var matchedPreset: EdgePerimeterVenomPreset {
        for preset in EdgePerimeterVenomPreset.selectablePresets {
            let target = preset.defaultTuning
            if abs(maxProtrusionPt - target.maxProtrusionPt) <= 0.6
                && abs(dampingRatio - target.dampingRatio) <= 0.03
                && abs(glowIntensity - target.glowIntensity) <= 0.04 {
                return preset
            }
        }
        return .custom
    }

    public var dampingFeelLabel: String {
        if dampingRatio < 0.74 {
            return "高弹磁吸"
        } else if dampingRatio < 0.94 {
            return "柔韧拉丝"
        } else if dampingRatio <= 1.06 {
            return "临界丝滑"
        } else {
            return "浓稠重胶"
        }
    }

    /// Translates the 3 user sliders into an exact `EdgeVenomPhysicsConfig`.
    public func resolvedPhysicsConfig() -> EdgeVenomPhysicsConfig {
        let clampedAmp = Self.clamp(maxProtrusionPt, to: Self.protrusionRange, fallback: 21.0)
        let clampedZeta = Self.clamp(dampingRatio, to: Self.dampingRange, fallback: 1.00)
        // Lower damping feels snappier (higher natural frequency); higher damping feels syrupy and viscous.
        let omegaScale = 1.24 - 0.24 * clampedZeta
        let ampOmega = max(14.0, min(28.0, 21.0 * omegaScale))
        let centerOmega = max(17.0, min(32.0, 25.0 * omegaScale))
        let tailDecay = max(6.5, min(16.0, 14.5 - 3.2 * clampedZeta))
        let halfWidth = max(56.0, min(104.0, 54.0 + clampedAmp * 1.15))

        return EdgeVenomPhysicsConfig(
            amplitudeAngularFrequency: ampOmega,
            centerAngularFrequency: centerOmega,
            dampingRatio: clampedZeta,
            stretchDecayRate: tailDecay,
            referenceStretchSpeed: 900.0,
            maxAmplitude: clampedAmp,
            baseHalfWidth: halfWidth,
            apertureLength: 280.0,
            apertureThickness: 42.0
        )
    }

    private static func clamp(_ value: Double, to range: ClosedRange<Double>, fallback: Double) -> Double {
        guard value.isFinite else { return fallback }
        return min(max(value, range.lowerBound), range.upperBound)
    }
}

/// Pure geometric & physical evaluator for the 3-side outer-perimeter Venom liquid membrane.
public enum EdgePerimeterVenomSampler {
    public static let defaultHaloOutset: CGFloat = 40
    public static let defaultOuterEngageDistance: Double = 46
    public static let defaultInnerRetractDistance: Double = 18

    /// Computes the screen-space halo frame expanding `outset` outward ONLY on the 3 exposed desktop sides
    /// (keeping the flush screen-bezel edge anchored at `0pt` offset), plus `localPanelRect` inside the halo.
    public static func haloFrames(
        forPanelFrame panelFrame: CGRect,
        side: EdgeDockSide,
        outset: CGFloat = defaultHaloOutset
    ) -> (haloFrame: CGRect, localPanelRect: CGRect) {
        let pad = max(8, outset)
        switch side {
        case .left:
            let halo = CGRect(
                x: panelFrame.minX,
                y: panelFrame.minY - pad,
                width: panelFrame.width + pad,
                height: panelFrame.height + pad * 2
            )
            let local = CGRect(x: 0, y: pad, width: panelFrame.width, height: panelFrame.height)
            return (halo, local)

        case .right:
            let halo = CGRect(
                x: panelFrame.minX - pad,
                y: panelFrame.minY - pad,
                width: panelFrame.width + pad,
                height: panelFrame.height + pad * 2
            )
            let local = CGRect(x: pad, y: pad, width: panelFrame.width, height: panelFrame.height)
            return (halo, local)

        case .top:
            let halo = CGRect(
                x: panelFrame.minX - pad,
                y: panelFrame.minY - pad,
                width: panelFrame.width + pad * 2,
                height: panelFrame.height + pad
            )
            let local = CGRect(x: pad, y: pad, width: panelFrame.width, height: panelFrame.height)
            return (halo, local)
        }
    }

    /// Projects a halo-local pointer coordinate onto the 3-side contour table and computes smooth proximity activation.
    public static func projectPointer(
        _ localPoint: CGPoint,
        onto table: EdgePerimeterContourTable,
        outerRange: Double = defaultOuterEngageDistance,
        innerRange: Double = defaultInnerRetractDistance
    ) -> EdgePerimeterVenomProjection? {
        guard !table.samples.isEmpty else { return nil }

        var bestIndex = 0
        var bestDistSq = Double.greatestFiniteMagnitude
        for (idx, sample) in table.samples.enumerated() {
            let dx = Double(localPoint.x - sample.point.x)
            let dy = Double(localPoint.y - sample.point.y)
            let dSq = dx * dx + dy * dy
            if dSq < bestDistSq {
                bestDistSq = dSq
                bestIndex = idx
            }
        }

        let best = table.samples[bestIndex]
        let dx = Double(localPoint.x - best.point.x)
        let dy = Double(localPoint.y - best.point.y)
        let euclid = sqrt(bestDistSq)
        let signedNormal = dx * Double(best.normal.dx) + dy * Double(best.normal.dy)

        let safeOuter = max(8.0, outerRange)
        let safeInner = max(6.0, innerRange)
        let factor: Double
        if euclid > safeOuter + 4.0 {
            factor = 0.0
        } else if signedNormal >= 0 {
            if signedNormal >= safeOuter {
                factor = 0.0
            } else if signedNormal <= 4.0 {
                factor = best.bezelTaper
            } else {
                let u = (signedNormal - 4.0) / max(1.0, safeOuter - 4.0)
                let cosFade = 0.5 * (1.0 + cos(Double.pi * min(max(u, 0), 1)))
                factor = cosFade * best.bezelTaper
            }
        } else {
            let depthInside = -signedNormal
            if depthInside >= safeInner {
                factor = 0.0
            } else if depthInside <= 3.0 {
                factor = best.bezelTaper
            } else {
                let u = (depthInside - 3.0) / max(1.0, safeInner - 3.0)
                let cosFade = 0.5 * (1.0 + cos(Double.pi * min(max(u, 0), 1)))
                factor = cosFade * best.bezelTaper
            }
        }

        return EdgePerimeterVenomProjection(
            closestPoint: best.point,
            arcLength: best.arcLength,
            signedNormalDistance: signedNormal,
            euclideanDistance: euclid,
            proximityFactor: min(max(factor, 0.0), 1.0)
        )
    }

    /// Evaluates outward-displaced boundary points `P'_i = P_i + h(s_i - s*) * N_i` along all 3 exposed sides,
    /// seamlessly wrapping across the 30pt outer rounded corners.
    public static func sampleDisplacedPoints(
        table: EdgePerimeterContourTable,
        state: EdgeVenomSpringState,
        liquid: EdgeSkinLiquid = EdgeSkinLiquid(),
        maxOutwardReach: CGFloat = defaultHaloOutset - 3,
        isDragBoosted: Bool = false,
        config: EdgeVenomPhysicsConfig = .default
    ) -> [(point: CGPoint, protrusion: CGFloat)] {
        guard !table.samples.isEmpty else { return [] }
        let intensity = min(max(liquid.bulgeIntensity.isFinite ? liquid.bulgeIntensity : 1.0, 0.0), 1.5)
        let spread = min(max(liquid.bulgeSpread.isFinite ? liquid.bulgeSpread : 1.0, 0.5), 1.5)
        let dragMultiplier = isDragBoosted ? 1.25 : 1.0
        let cap = Double(max(2.0, maxOutwardReach))
        let scaledAmplitude = min(max(0.0, state.amplitude * intensity * dragMultiplier), cap)
        let halfWidth = config.baseHalfWidth * spread * 1.08
        let maxHalfWidth = max(24.0, min(168.0, table.totalArcLength * 0.35))

        var output: [(point: CGPoint, protrusion: CGFloat)] = []
        output.reserveCapacity(table.samples.count)

        for sample in table.samples {
            let offset = sample.arcLength - state.centerOffset
            let rawH = EdgeVenomKernel.evaluateAsymmetric(
                offset: offset,
                halfWidth: halfWidth,
                amplitude: scaledAmplitude,
                stretchVelocity: state.stretchVelocity,
                referenceSpeed: config.referenceStretchSpeed,
                maxHalfWidth: maxHalfWidth
            )
            let h = CGFloat(min(cap, max(0.0, rawH * sample.bezelTaper)))
            let displaced = CGPoint(
                x: sample.point.x + sample.normal.dx * h,
                y: sample.point.y + sample.normal.dy * h
            )
            output.append((displaced, h))
        }

        return output
    }

    /// Builds closed meniscus fill, glowing outer specular rim, inner sheen, and exterior even-odd clip mask
    /// so the Venom membrane hugs the outer 3 edges while painting 0 pixels over inner panel controls.
    public static func buildGeometry(
        table: EdgePerimeterContourTable,
        haloBounds: CGRect,
        state: EdgeVenomSpringState,
        liquid: EdgeSkinLiquid = EdgeSkinLiquid(),
        maxOutwardReach: CGFloat = defaultHaloOutset - 3,
        isDragBoosted: Bool = false,
        config: EdgeVenomPhysicsConfig = .default
    ) -> EdgePerimeterVenomGeometry {
        let evaluated = sampleDisplacedPoints(
            table: table,
            state: state,
            liquid: liquid,
            maxOutwardReach: maxOutwardReach,
            isDragBoosted: isDragBoosted,
            config: config
        )

        let displacedPoints = evaluated.map(\.point)
        let fillPath = CGMutablePath()
        if let firstOuter = evaluated.first?.point, table.samples.count == evaluated.count {
            fillPath.move(to: firstOuter)
            for item in evaluated.dropFirst() {
                fillPath.addLine(to: item.point)
            }
            let inwardTuck: CGFloat = 1.4
            for sample in table.samples.reversed() {
                let tucked = CGPoint(
                    x: sample.point.x - sample.normal.dx * inwardTuck,
                    y: sample.point.y - sample.normal.dy * inwardTuck
                )
                fillPath.addLine(to: tucked)
            }
            fillPath.closeSubpath()
        }

        // Only stroke rim segments where the liquid membrane actively protrudes (> 0.25pt) for razor-clean joins
        let rimThreshold: CGFloat = 0.25
        let rimPath = CGMutablePath()
        let sheenPath = CGMutablePath()
        var rimStarted = false
        var sheenStarted = false

        for (idx, item) in evaluated.enumerated() {
            if item.protrusion > rimThreshold {
                if !rimStarted {
                    rimPath.move(to: item.point)
                    rimStarted = true
                } else {
                    rimPath.addLine(to: item.point)
                }
            } else {
                rimStarted = false
            }

            if item.protrusion > 0.9, idx < table.samples.count {
                let n = table.samples[idx].normal
                let shifted = CGPoint(
                    x: item.point.x - n.dx * 0.95,
                    y: item.point.y - n.dy * 0.95
                )
                if !sheenStarted {
                    sheenPath.move(to: shifted)
                    sheenStarted = true
                } else {
                    sheenPath.addLine(to: shifted)
                }
            } else {
                sheenStarted = false
            }
        }

        let clipPath = CGMutablePath()
        clipPath.addRect(haloBounds.insetBy(dx: -4, dy: -4))
        clipPath.addPath(table.buildPanelArchitecturalCGPath(inset: 0.4))

        return EdgePerimeterVenomGeometry(
            displacedPoints: displacedPoints,
            meniscusFillPath: fillPath,
            outerRimPath: rimPath.isEmpty ? nil : rimPath,
            innerSheenPath: sheenPath.isEmpty ? nil : sheenPath,
            exteriorEvenOddClipPath: clipPath
        )
    }
}

