import CoreGraphics
import Foundation

/// Tuning parameters for the Venom liquid edge bulge spring and compactly-supported quintic kernel.
public struct EdgeVenomPhysicsConfig: Equatable, Sendable {
    public static let `default` = EdgeVenomPhysicsConfig()

    /// Natural angular frequency (rad/s) for critically-damped amplitude spring.
    public var amplitudeAngularFrequency: Double
    /// Natural angular frequency (rad/s) for critically-damped along-edge center tracking.
    public var centerAngularFrequency: Double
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
        stretchDecayRate: Double = 12.0,
        referenceStretchSpeed: Double = 900.0,
        maxAmplitude: Double = 26.0,
        baseHalfWidth: Double = 84.0,
        apertureLength: Double = 280.0,
        apertureThickness: Double = 40.0
    ) {
        self.amplitudeAngularFrequency = amplitudeAngularFrequency
        self.centerAngularFrequency = centerAngularFrequency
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

    /// Advances all critically-damped springs analytically over clamped `dt` seconds.
    public mutating func step(dt rawDT: Double, config: EdgeVenomPhysicsConfig = .default) {
        guard rawDT.isFinite, rawDT > 0 else { return }
        let dt = min(rawDT, 1.0 / 15.0)

        let ampResult = Self.criticallyDampedStep(
            value: amplitude,
            velocity: amplitudeVelocity,
            target: max(0, targetAmplitude.isFinite ? targetAmplitude : 0),
            omega: max(1.0, config.amplitudeAngularFrequency),
            dt: dt
        )
        amplitude = max(0, ampResult.value)
        amplitudeVelocity = ampResult.velocity

        let centerResult = Self.criticallyDampedStep(
            value: centerOffset,
            velocity: centerVelocity,
            target: targetCenter.isFinite ? targetCenter : centerOffset,
            omega: max(1.0, config.centerAngularFrequency),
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

    private static func criticallyDampedStep(
        value: Double,
        velocity: Double,
        target: Double,
        omega: Double,
        dt: Double
    ) -> (value: Double, velocity: Double) {
        let safeVal = value.isFinite ? value : target
        let safeVel = velocity.isFinite ? velocity : 0
        let x0 = safeVal - target
        let decay = exp(-omega * dt)
        let c = safeVel + omega * x0
        let nextValue = target + decay * (x0 + c * dt)
        let nextVelocity = decay * (safeVel - omega * c * dt)
        return (nextValue, nextVelocity)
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
