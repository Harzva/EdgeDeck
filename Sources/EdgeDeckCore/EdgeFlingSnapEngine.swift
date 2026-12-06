import CoreGraphics
import Foundation

/// Input snapshot in AppKit screen coordinates (+X right, +Y up) for drag-and-fling edge resolution.
public struct EdgeFlingInput: Equatable, Sendable {
    public let pointerLocation: CGPoint
    public let velocity: CGVector
    public let visibleFrame: CGRect
    public let currentSide: EdgeDockSide

    public init(
        pointerLocation: CGPoint,
        velocity: CGVector,
        visibleFrame: CGRect,
        currentSide: EdgeDockSide
    ) {
        self.pointerLocation = pointerLocation
        self.velocity = velocity
        self.visibleFrame = visibleFrame
        self.currentSide = currentSide
    }
}

/// Resolved target edge for drag-and-fling docking.
public struct EdgeSnapResult: Equatable, Sendable {
    public let targetSide: EdgeDockSide
    public let confidence: Double
    public let triggeredByFling: Bool

    public init(targetSide: EdgeDockSide, confidence: Double, triggeredByFling: Bool) {
        self.targetSide = targetSide
        self.confidence = confidence
        self.triggeredByFling = triggeredByFling
    }
}

/// Pure, deterministic 3-edge drag-and-fling physics engine (Left / Right / Top)
/// powered by Apple's exponential-decay momentum projection.
public enum EdgeFlingSnapEngine {
    public static let defaultFlingSpeedThreshold: CGFloat = 420
    public static let defaultSnapZoneRatio: CGFloat = 0.28
    public static let defaultDecelerationRate: CGFloat = 0.992

    /// Apple's exponential-decay momentum projection (WWDC *Designing Fluid Interfaces*):
    /// `project(v, d) = (v / 1000) * d / (1 - d)`.
    public static func project(
        velocity: CGFloat,
        decelerationRate: CGFloat = defaultDecelerationRate
    ) -> CGFloat {
        guard velocity.isFinite else { return 0 }
        let d = min(max(decelerationRate, 0.5), 0.9995)
        return (velocity / 1000.0) * d / (1.0 - d)
    }

    /// Projects a 2D resting position from the release point and velocity.
    public static func projectedPoint(
        from origin: CGPoint,
        velocity: CGVector,
        decelerationRate: CGFloat = defaultDecelerationRate
    ) -> CGPoint {
        let vx = velocity.dx.isFinite ? velocity.dx : 0
        let vy = velocity.dy.isFinite ? velocity.dy : 0
        return CGPoint(
            x: origin.x + project(velocity: vx, decelerationRate: decelerationRate),
            y: origin.y + project(velocity: vy, decelerationRate: decelerationRate)
        )
    }

    public static func resolve(
        _ input: EdgeFlingInput,
        flingSpeedThreshold: CGFloat = defaultFlingSpeedThreshold,
        decelerationRate: CGFloat = defaultDecelerationRate
    ) -> EdgeSnapResult {
        let frame = input.visibleFrame
        let safeWidth = max(frame.width, 1)
        let safeHeight = max(frame.height, 1)

        let vx = input.velocity.dx.isFinite ? input.velocity.dx : 0
        let vy = input.velocity.dy.isFinite ? input.velocity.dy : 0
        let speed = hypot(vx, vy)
        let threshold = max(flingSpeedThreshold, 1)

        let projected = projectedPoint(
            from: input.pointerLocation,
            velocity: CGVector(dx: vx, dy: vy),
            decelerationRate: decelerationRate
        )
        let projDX = projected.x - input.pointerLocation.x
        let projDY = projected.y - input.pointerLocation.y

        // 1. High-velocity fling takes priority along its dominant supported direction.
        if speed >= threshold {
            let absX = abs(projDX)
            let absY = abs(projDY)
            let confidence = min(1.0, max(0.65, Double(speed / (threshold * 2.0))))

            if projDY > 0 && absY >= absX * 1.05 {
                return EdgeSnapResult(targetSide: .top, confidence: confidence, triggeredByFling: true)
            }
            if absX > 0 {
                let side: EdgeDockSide = projDX < 0 ? .left : .right
                return EdgeSnapResult(targetSide: side, confidence: confidence, triggeredByFling: true)
            }
            if projDY > 0 {
                return EdgeSnapResult(targetSide: .top, confidence: confidence, triggeredByFling: true)
            }
            // Downward-only fling (bottom edge is not a dock target): fall through to proximity.
        }

        // 2. Gentle momentum flick whose projected endpoint crosses a supported bezel edge.
        if speed >= threshold * 0.45 {
            if projected.y > frame.maxY && projDY > 0 {
                return EdgeSnapResult(targetSide: .top, confidence: 0.78, triggeredByFling: true)
            }
            if projected.x < frame.minX && projDX < 0 {
                return EdgeSnapResult(targetSide: .left, confidence: 0.78, triggeredByFling: true)
            }
            if projected.x > frame.maxX && projDX > 0 {
                return EdgeSnapResult(targetSide: .right, confidence: 0.78, triggeredByFling: true)
            }
        }

        // 3. Proximity resolution using the Apple-projected resting point.
        // Ignore downward-only throw drift so bottom-edge flings resolve cleanly by horizontal position.
        let effectivePoint = (abs(vx) < 1 && vy < -threshold * 0.5)
            ? input.pointerLocation
            : projected
        let clampedX = min(max(effectivePoint.x, frame.minX), frame.maxX)
        let clampedY = min(max(effectivePoint.y, frame.minY), frame.maxY)

        let leftDist = (clampedX - frame.minX) / safeWidth
        let rightDist = (frame.maxX - clampedX) / safeWidth
        let topDist = (frame.maxY - clampedY) / safeHeight

        let candidates: [(EdgeDockSide, CGFloat)] = [
            (.left, leftDist),
            (.right, rightDist),
            (.top, topDist),
        ]

        guard let closest = candidates.min(by: { lhs, rhs in
            if abs(lhs.1 - rhs.1) < 0.0001 {
                if lhs.0 == input.currentSide { return true }
                if rhs.0 == input.currentSide { return false }
                return lhs.0.rawValue < rhs.0.rawValue
            }
            return lhs.1 < rhs.1
        }) else {
            return EdgeSnapResult(targetSide: input.currentSide, confidence: 0.5, triggeredByFling: false)
        }

        // Keep currentSide when resting comfortably inside the center dead-zone.
        if closest.1 > defaultSnapZoneRatio {
            let currentDist = candidates.first(where: { $0.0 == input.currentSide })?.1 ?? closest.1
            if closest.0 == input.currentSide || (currentDist - closest.1) < 0.16 {
                return EdgeSnapResult(
                    targetSide: input.currentSide,
                    confidence: 0.45,
                    triggeredByFling: false
                )
            }
        }

        let proximityConfidence = min(1.0, max(0.5, Double(1.0 - min(closest.1 / defaultSnapZoneRatio, 1.0) * 0.45)))
        return EdgeSnapResult(
            targetSide: closest.0,
            confidence: proximityConfidence,
            triggeredByFling: false
        )
    }
}

/// Clamped geometric parameters for the deep liquid-meniscus architectural bezel-flow silhouette.
public struct EdgeArchitecturalMetrics: Equatable, Sendable {
    public static let flareHeight: CGFloat = 46
    public static let flareReach: CGFloat = 34
    public static let outerCornerRadius: CGFloat = 30
    public static let outerPadding: CGFloat = 12
    public static let innerCardCornerRadius: CGFloat = 18

    // Backward-compatible static defaults synced with liquid-meniscus v0.2 geometry.
    public static let defaultFlareHeight: CGFloat = flareHeight
    public static let defaultFlareReach: CGFloat = flareReach
    public static let defaultFlareRadius: CGFloat = flareHeight
    public static let defaultOuterCornerRadius: CGFloat = outerCornerRadius
    public static let defaultInnerCardRadius: CGFloat = innerCardCornerRadius
    public static let defaultRowCornerRadius: CGFloat = 10
    public static let defaultOuterPadding: CGFloat = outerPadding
    public static let defaultBezierTension: CGFloat = 0.62

    public let flareHeight: CGFloat
    public let flareReach: CGFloat
    public let outerCornerRadius: CGFloat
    public let outerPadding: CGFloat
    public let innerCardCornerRadius: CGFloat
    public let bezierTension: CGFloat

    /// Backward-compatible alias returning `flareHeight`.
    public var flareRadius: CGFloat { flareHeight }

    public init(
        flareHeight: CGFloat = EdgeArchitecturalMetrics.flareHeight,
        flareReach: CGFloat = EdgeArchitecturalMetrics.flareReach,
        outerCornerRadius: CGFloat = EdgeArchitecturalMetrics.outerCornerRadius,
        outerPadding: CGFloat = EdgeArchitecturalMetrics.outerPadding,
        innerCardCornerRadius: CGFloat? = nil,
        bezierTension: CGFloat = EdgeArchitecturalMetrics.defaultBezierTension
    ) {
        let safeHeight = flareHeight.isFinite ? max(0, flareHeight) : EdgeArchitecturalMetrics.flareHeight
        let safeReach = flareReach.isFinite ? max(0, flareReach) : EdgeArchitecturalMetrics.flareReach
        let safeOuter = outerCornerRadius.isFinite ? max(0, outerCornerRadius) : EdgeArchitecturalMetrics.outerCornerRadius
        let safePadding = outerPadding.isFinite ? max(0, outerPadding) : EdgeArchitecturalMetrics.outerPadding
        let computedInner = innerCardCornerRadius ?? max(0, safeOuter - safePadding)
        self.flareHeight = safeHeight
        self.flareReach = safeReach
        self.outerCornerRadius = safeOuter
        self.outerPadding = safePadding
        self.innerCardCornerRadius = computedInner.isFinite ? max(0, computedInner) : max(0, safeOuter - safePadding)
        self.bezierTension = bezierTension.isFinite ? min(max(bezierTension, 0.45), 0.78) : EdgeArchitecturalMetrics.defaultBezierTension
    }

    /// Backward-compatible initializer accepting `flareRadius`.
    public init(
        flareRadius: CGFloat,
        outerCornerRadius: CGFloat = EdgeArchitecturalMetrics.outerCornerRadius,
        bezierTension: CGFloat = EdgeArchitecturalMetrics.defaultBezierTension
    ) {
        let ratio: CGFloat = EdgeArchitecturalMetrics.flareHeight > 0
            ? (EdgeArchitecturalMetrics.flareReach / EdgeArchitecturalMetrics.flareHeight)
            : 1.0
        let safeRadius = flareRadius.isFinite ? max(0, flareRadius) : EdgeArchitecturalMetrics.flareHeight
        self.init(
            flareHeight: safeRadius,
            flareReach: safeRadius * ratio,
            outerCornerRadius: outerCornerRadius,
            outerPadding: EdgeArchitecturalMetrics.outerPadding,
            bezierTension: bezierTension
        )
    }

    /// Computes non-overlapping flare and outer corner metrics guaranteed to fit `size`.
    public func clamped(for side: EdgeDockSide, in size: CGSize) -> EdgeArchitecturalMetrics {
        let axisLength = side.isVertical ? size.height : size.width
        let depthLength = side.isVertical ? size.width : size.height
        guard axisLength > 1, depthLength > 1 else {
            return EdgeArchitecturalMetrics(
                flareHeight: 0,
                flareReach: 0,
                outerCornerRadius: 0,
                outerPadding: outerPadding,
                innerCardCornerRadius: 0,
                bezierTension: bezierTension
            )
        }

        // Along the bezel axis we need: 2 * (flareHeight + outerCornerRadius) <= axisLength.
        // Across panel depth we need: flareReach + outerCornerRadius <= depthLength.
        let requestedAxisPair = flareHeight + outerCornerRadius
        let requestedDepthPair = flareReach + outerCornerRadius
        let axisScale = requestedAxisPair > (axisLength * 0.5) && requestedAxisPair > 0
            ? ((axisLength * 0.5) / requestedAxisPair)
            : 1.0
        let depthScale = requestedDepthPair > depthLength && requestedDepthPair > 0
            ? (depthLength / requestedDepthPair)
            : 1.0
        let scale = min(axisScale, depthScale)

        let scaledOuter = outerCornerRadius * scale
        return EdgeArchitecturalMetrics(
            flareHeight: flareHeight * scale,
            flareReach: flareReach * scale,
            outerCornerRadius: scaledOuter,
            outerPadding: outerPadding,
            innerCardCornerRadius: max(0, scaledOuter - outerPadding),
            bezierTension: bezierTension
        )
    }

    /// Safe interior rect clear of both concave bezel flares so inner content is never clipped.
    public func safeContentRect(for side: EdgeDockSide, in rect: CGRect) -> CGRect {
        let resolved = clamped(for: side, in: rect.size)
        switch side {
        case .left, .right:
            return rect.insetBy(dx: 0, dy: resolved.flareHeight)
        case .top:
            return rect.insetBy(dx: resolved.flareHeight, dy: 0)
        }
    }
}

/// Deterministic screen-space frame calculations for 3-edge flush-to-bezel open, closed, snap preview, and hover sensor rects.
public enum EdgePanelGeometry {
    public static let defaultFlareHeight: CGFloat = EdgeArchitecturalMetrics.flareHeight
    public static let defaultFlareReach: CGFloat = EdgeArchitecturalMetrics.flareReach
    public static let defaultFlareRadius: CGFloat = EdgeArchitecturalMetrics.flareHeight
    public static let defaultOuterCornerRadius: CGFloat = EdgeArchitecturalMetrics.outerCornerRadius
    public static let defaultVerticalWidth: CGFloat = 356
    public static let defaultLeftRailWidth: CGFloat = 328
    public static let defaultWorkspaceExpandedWidth: CGFloat = 780
    public static let workspaceExpandedWidthRange: ClosedRange<CGFloat> = 420...1200
    public static let defaultTopSize = CGSize(width: 820, height: 308)
    public static let defaultAxisMargin: CGFloat = 18
    public static let maxResizableBezelReserve: CGFloat = 36

    /// Recommended top/bottom bezel margin so both liquid-meniscus concave flares stay unmistakably visible.
    /// Narrow rails (`bodyWidth <= 440`) center at ~84% screen height (`max(52, round(height * 0.08))`);
    /// expanded Web Workbenches (`bodyWidth > 440`) use a compact `24pt` margin for spacious reading while preserving crisp flares.
    public static func recommendedVerticalMargin(
        for visibleFrame: CGRect,
        bodyWidth: CGFloat
    ) -> CGFloat {
        let safeHeight = visibleFrame.height.isFinite ? max(0, visibleFrame.height) : 0
        let safeWidth = bodyWidth.isFinite ? bodyWidth : defaultVerticalWidth
        if safeWidth <= 440 {
            return max(52, round(safeHeight * 0.08))
        }
        return 24
    }

    public static func openFrame(
        for side: EdgeDockSide,
        visibleFrame: CGRect,
        verticalWidth: CGFloat = defaultVerticalWidth,
        topSize: CGSize = defaultTopSize,
        flareRadius: CGFloat = defaultFlareRadius,
        axisMargin: CGFloat? = nil
    ) -> CGRect {
        let safeFlare = max(0, flareRadius)
        let safeRequestedWidth = verticalWidth.isFinite ? verticalWidth : defaultVerticalWidth

        switch side {
        case .left:
            let verticalMargin = axisMargin.map { max(0, $0) }
                ?? recommendedVerticalMargin(for: visibleFrame, bodyWidth: safeRequestedWidth)
            let horizontalReserve = axisMargin.map { max(0, $0) } ?? defaultAxisMargin
            let maxWidth = max(240, visibleFrame.width - horizontalReserve)
            let width = min(max(240, safeRequestedWidth), maxWidth).rounded()
            let maxHeight = max(200, visibleFrame.height - verticalMargin * 2)
            let height = min(visibleFrame.height, maxHeight).rounded()
            let y = (visibleFrame.minY + (visibleFrame.height - height) / 2).rounded()
            return CGRect(x: visibleFrame.minX, y: y, width: width, height: height)

        case .right:
            let verticalMargin = axisMargin.map { max(0, $0) }
                ?? recommendedVerticalMargin(for: visibleFrame, bodyWidth: safeRequestedWidth)
            let horizontalReserve = axisMargin.map { max(0, $0) } ?? defaultAxisMargin
            let maxWidth = max(240, visibleFrame.width - horizontalReserve)
            let width = min(max(240, safeRequestedWidth), maxWidth).rounded()
            let maxHeight = max(200, visibleFrame.height - verticalMargin * 2)
            let height = min(visibleFrame.height, maxHeight).rounded()
            let y = (visibleFrame.minY + (visibleFrame.height - height) / 2).rounded()
            return CGRect(x: visibleFrame.maxX - width, y: y, width: width, height: height)

        case .top:
            let safeMargin = max(0, axisMargin ?? defaultAxisMargin)
            let maxWidth = max(360, visibleFrame.width - safeMargin * 2)
            let desiredWidth = max(360, topSize.width) + safeFlare * 2
            let width = min(desiredWidth, maxWidth).rounded()
            let maxHeight = max(200, visibleFrame.height - safeMargin)
            let height = min(max(200, topSize.height), maxHeight).rounded()
            let x = (visibleFrame.midX - width / 2).rounded()
            let y = visibleFrame.maxY - height
            return CGRect(x: x, y: y, width: width, height: height)
        }
    }

    /// Resizable open frame for dynamic workspace decks (e.g., Left Workspace Dock expanding across 420...1200pt)
    /// while staying strictly 0pt flush to the docked screen bezel and capped at `visibleFrame.width - 36`.
    public static func openFrame(
        for side: EdgeDockSide,
        visibleFrame: CGRect,
        bodyWidth: CGFloat,
        topSize: CGSize = defaultTopSize,
        flareHeight: CGFloat = EdgeArchitecturalMetrics.flareHeight,
        axisMargin: CGFloat? = nil
    ) -> CGRect {
        let safeFlare = max(0, flareHeight)
        let safeRequestedWidth = bodyWidth.isFinite ? bodyWidth : defaultVerticalWidth

        switch side {
        case .left:
            let verticalMargin = axisMargin.map { max(0, $0) }
                ?? recommendedVerticalMargin(for: visibleFrame, bodyWidth: safeRequestedWidth)
            let screenCap = max(240, visibleFrame.width - maxResizableBezelReserve)
            let maxWidth = min(EdgeSideConfig.expandedWidthRange.upperBound, screenCap)
            let width = min(max(240, safeRequestedWidth), maxWidth).rounded()
            let maxHeight = max(200, visibleFrame.height - verticalMargin * 2)
            let height = min(visibleFrame.height, maxHeight).rounded()
            let y = (visibleFrame.minY + (visibleFrame.height - height) / 2).rounded()
            return CGRect(x: visibleFrame.minX, y: y, width: width, height: height)

        case .right:
            let verticalMargin = axisMargin.map { max(0, $0) }
                ?? recommendedVerticalMargin(for: visibleFrame, bodyWidth: safeRequestedWidth)
            let screenCap = max(240, visibleFrame.width - maxResizableBezelReserve)
            let maxWidth = min(EdgeSideConfig.expandedWidthRange.upperBound, screenCap)
            let width = min(max(240, safeRequestedWidth), maxWidth).rounded()
            let maxHeight = max(200, visibleFrame.height - verticalMargin * 2)
            let height = min(visibleFrame.height, maxHeight).rounded()
            let y = (visibleFrame.minY + (visibleFrame.height - height) / 2).rounded()
            return CGRect(x: visibleFrame.maxX - width, y: y, width: width, height: height)

        case .top:
            let safeMargin = max(0, axisMargin ?? defaultAxisMargin)
            let maxWidth = max(360, visibleFrame.width - safeMargin * 2)
            let baseWidth = max(360, safeRequestedWidth > 0 ? safeRequestedWidth : topSize.width)
            let desiredWidth = baseWidth + safeFlare * 2
            let width = min(desiredWidth, maxWidth).rounded()
            let maxHeight = max(200, visibleFrame.height - safeMargin)
            let height = min(max(200, topSize.height), maxHeight).rounded()
            let x = (visibleFrame.midX - width / 2).rounded()
            let y = visibleFrame.maxY - height
            return CGRect(x: x, y: y, width: width, height: height)
        }
    }

    public static func closedFrame(
        for side: EdgeDockSide,
        openFrame: CGRect
    ) -> CGRect {
        let travelBuffer: CGFloat = 24
        switch side {
        case .left:
            return openFrame.offsetBy(dx: -(openFrame.width + travelBuffer), dy: 0)
        case .right:
            return openFrame.offsetBy(dx: openFrame.width + travelBuffer, dy: 0)
        case .top:
            return openFrame.offsetBy(dx: 0, dy: openFrame.height + travelBuffer)
        }
    }

    public static func snapPreviewFrame(
        for side: EdgeDockSide,
        visibleFrame: CGRect,
        verticalWidth: CGFloat = defaultVerticalWidth,
        topSize: CGSize = defaultTopSize,
        flareRadius: CGFloat = defaultFlareRadius,
        axisMargin: CGFloat? = nil
    ) -> CGRect {
        openFrame(
            for: side,
            visibleFrame: visibleFrame,
            verticalWidth: verticalWidth,
            topSize: topSize,
            flareRadius: flareRadius,
            axisMargin: axisMargin
        )
    }

    public static func sensorFrame(
        for side: EdgeDockSide,
        visibleFrame: CGRect,
        thickness: CGFloat = 3,
        cornerExclusion: CGFloat = 44
    ) -> CGRect {
        let strip = max(1, thickness)
        let exclusion = max(0, cornerExclusion)

        switch side {
        case .left:
            let height = max(40, visibleFrame.height - exclusion * 2)
            let y = visibleFrame.midY - height / 2
            return CGRect(x: visibleFrame.minX, y: y, width: strip, height: height).integral

        case .right:
            let height = max(40, visibleFrame.height - exclusion * 2)
            let y = visibleFrame.midY - height / 2
            return CGRect(x: visibleFrame.maxX - strip, y: y, width: strip, height: height).integral

        case .top:
            let width = max(80, visibleFrame.width - exclusion * 2)
            let x = visibleFrame.midX - width / 2
            return CGRect(x: x, y: visibleFrame.maxY - strip, width: width, height: strip).integral
        }
    }
}
