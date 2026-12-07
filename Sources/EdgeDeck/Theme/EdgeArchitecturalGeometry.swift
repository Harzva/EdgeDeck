import AppKit
import EdgeDeckCore
import SwiftUI

// MARK: - Visual Effect Backing

public struct EdgeVisualEffectBacking: NSViewRepresentable {
    public let material: NSVisualEffectView.Material
    public let blendingMode: NSVisualEffectView.BlendingMode
    public let state: NSVisualEffectView.State

    public init(
        material: NSVisualEffectView.Material = .hudWindow,
        blendingMode: NSVisualEffectView.BlendingMode = .behindWindow,
        state: NSVisualEffectView.State = .active
    ) {
        self.material = material
        self.blendingMode = blendingMode
        self.state = state
    }

    public func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = state
        view.isEmphasized = true
        return view
    }

    public func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        if nsView.material != material {
            nsView.material = material
        }
        if nsView.blendingMode != blendingMode {
            nsView.blendingMode = blendingMode
        }
        if nsView.state != state {
            nsView.state = state
        }
    }
}

// MARK: - Swivora Liquid-Meniscus Architectural Bezel-Flow Silhouette

/// Shared path builder for EdgeDeck's flush-to-bezel liquid-meniscus wing geometry.
/// Each concave flare uses a true G2-continuous 2-cubic meniscus (`κ = 0` at both the screen bezel
/// and horizontal shoulder) that hugs the bezel smoothly before sweeping into the `30pt` outer corner.
internal enum EdgeArchitecturalPathBuilder {
    // G2-continuous liquid-meniscus control ratios: q1 * (c2 - c1) == (1 - c2) * (q2 - q1).
    private static let bezelLeadC1: CGFloat = 0.24
    private static let bezelLeadC2: CGFloat = 0.56
    private static let shoulderQ1: CGFloat = 0.36
    private static let shoulderQ2: CGFloat = 0.36 + 0.36 * (0.56 - 0.24) / (1.0 - 0.56)

    static func buildPath(
        in rect: CGRect,
        side: EdgeDockSide,
        flareHeight: CGFloat,
        flareReach: CGFloat,
        outerCornerRadius: CGFloat,
        tension: CGFloat,
        inset: CGFloat,
        closeAlongBezel: Bool
    ) -> Path {
        var path = Path()
        guard rect.width > 1, rect.height > 1 else { return path }

        let clamped = EdgeArchitecturalMetrics(
            flareHeight: flareHeight,
            flareReach: flareReach,
            outerCornerRadius: outerCornerRadius,
            bezierTension: tension
        ).clamped(for: side, in: rect.size)

        let fh = clamped.flareHeight
        let fr = clamped.flareReach
        let rRaw = clamped.outerCornerRadius
        let t = clamped.bezierTension
        let d = max(0, inset)
        let r = max(0, rRaw - d)

        switch side {
        case .right:
            let rightX = rect.maxX
            let leftX = min(rect.minX + d, rightX - 1)
            let topY = min(rect.minY + fh + d, rect.midY)
            let botY = max(topY, rect.maxY - fh - d)
            let fY = max(0, topY - rect.minY)
            let cr = min(r, max(0, (botY - topY) * 0.5), max(0, rightX - leftX))
            let fX = min(fr, max(0, rightX - leftX - cr))

            path.move(to: CGPoint(x: rightX, y: rect.minY))
            addMeniscusEnteringShoulder(
                to: &path,
                bezelTip: CGPoint(x: rightX, y: rect.minY),
                bezelVec: CGVector(dx: 0, dy: fY),
                outVec: CGVector(dx: -fX, dy: 0)
            )
            path.addLine(to: CGPoint(x: leftX + cr, y: topY))
            path.addCurve(
                to: CGPoint(x: leftX, y: topY + cr),
                control1: CGPoint(x: leftX + cr * (1 - t), y: topY),
                control2: CGPoint(x: leftX, y: topY + cr * (1 - t))
            )
            path.addLine(to: CGPoint(x: leftX, y: botY - cr))
            path.addCurve(
                to: CGPoint(x: leftX + cr, y: botY),
                control1: CGPoint(x: leftX, y: botY - cr * (1 - t)),
                control2: CGPoint(x: leftX + cr * (1 - t), y: botY)
            )
            path.addLine(to: CGPoint(x: rightX - fX, y: botY))
            addMeniscusLeavingShoulder(
                to: &path,
                bezelTip: CGPoint(x: rightX, y: rect.maxY),
                bezelVec: CGVector(dx: 0, dy: -(rect.maxY - botY)),
                outVec: CGVector(dx: -fX, dy: 0)
            )

        case .left:
            let leftX = rect.minX
            let rightX = max(rect.maxX - d, leftX + 1)
            let topY = min(rect.minY + fh + d, rect.midY)
            let botY = max(topY, rect.maxY - fh - d)
            let fY = max(0, topY - rect.minY)
            let cr = min(r, max(0, (botY - topY) * 0.5), max(0, rightX - leftX))
            let fX = min(fr, max(0, rightX - leftX - cr))

            path.move(to: CGPoint(x: leftX, y: rect.minY))
            addMeniscusEnteringShoulder(
                to: &path,
                bezelTip: CGPoint(x: leftX, y: rect.minY),
                bezelVec: CGVector(dx: 0, dy: fY),
                outVec: CGVector(dx: fX, dy: 0)
            )
            path.addLine(to: CGPoint(x: rightX - cr, y: topY))
            path.addCurve(
                to: CGPoint(x: rightX, y: topY + cr),
                control1: CGPoint(x: rightX - cr * (1 - t), y: topY),
                control2: CGPoint(x: rightX, y: topY + cr * (1 - t))
            )
            path.addLine(to: CGPoint(x: rightX, y: botY - cr))
            path.addCurve(
                to: CGPoint(x: rightX - cr, y: botY),
                control1: CGPoint(x: rightX, y: botY - cr * (1 - t)),
                control2: CGPoint(x: rightX - cr * (1 - t), y: botY)
            )
            path.addLine(to: CGPoint(x: leftX + fX, y: botY))
            addMeniscusLeavingShoulder(
                to: &path,
                bezelTip: CGPoint(x: leftX, y: rect.maxY),
                bezelVec: CGVector(dx: 0, dy: -(rect.maxY - botY)),
                outVec: CGVector(dx: fX, dy: 0)
            )

        case .top:
            let topY = rect.minY
            let botY = max(rect.maxY - d, topY + 1)
            let leftX = min(rect.minX + fh + d, rect.midX)
            let rightX = max(leftX, rect.maxX - fh - d)
            let fX = max(0, leftX - rect.minX)
            let cr = min(r, max(0, (rightX - leftX) * 0.5), max(0, botY - topY))
            let fY = min(fr, max(0, botY - topY - cr))

            path.move(to: CGPoint(x: rect.minX, y: topY))
            addMeniscusEnteringShoulder(
                to: &path,
                bezelTip: CGPoint(x: rect.minX, y: topY),
                bezelVec: CGVector(dx: fX, dy: 0),
                outVec: CGVector(dx: 0, dy: fY)
            )
            path.addLine(to: CGPoint(x: leftX, y: botY - cr))
            path.addCurve(
                to: CGPoint(x: leftX + cr, y: botY),
                control1: CGPoint(x: leftX, y: botY - cr * (1 - t)),
                control2: CGPoint(x: leftX + cr * (1 - t), y: botY)
            )
            path.addLine(to: CGPoint(x: rightX - cr, y: botY))
            path.addCurve(
                to: CGPoint(x: rightX, y: botY - cr),
                control1: CGPoint(x: rightX - cr * (1 - t), y: botY),
                control2: CGPoint(x: rightX, y: botY - cr * (1 - t))
            )
            path.addLine(to: CGPoint(x: rightX, y: topY + fY))
            addMeniscusLeavingShoulder(
                to: &path,
                bezelTip: CGPoint(x: rect.maxX, y: topY),
                bezelVec: CGVector(dx: -(rect.maxX - rightX), dy: 0),
                outVec: CGVector(dx: 0, dy: fY)
            )
        }

        if closeAlongBezel {
            path.closeSubpath()
        }
        return path
    }

    private static func addMeniscusEnteringShoulder(
        to path: inout Path,
        bezelTip: CGPoint,
        bezelVec: CGVector,
        outVec: CGVector
    ) {
        let p1 = CGPoint(
            x: bezelTip.x + bezelVec.dx * bezelLeadC1,
            y: bezelTip.y + bezelVec.dy * bezelLeadC1
        )
        let p2 = CGPoint(
            x: bezelTip.x + bezelVec.dx * bezelLeadC2,
            y: bezelTip.y + bezelVec.dy * bezelLeadC2
        )
        let q1 = CGPoint(
            x: bezelTip.x + bezelVec.dx + outVec.dx * shoulderQ1,
            y: bezelTip.y + bezelVec.dy + outVec.dy * shoulderQ1
        )
        let q2 = CGPoint(
            x: bezelTip.x + bezelVec.dx + outVec.dx * shoulderQ2,
            y: bezelTip.y + bezelVec.dy + outVec.dy * shoulderQ2
        )
        let mid = CGPoint(x: (p2.x + q1.x) * 0.5, y: (p2.y + q1.y) * 0.5)
        let end = CGPoint(
            x: bezelTip.x + bezelVec.dx + outVec.dx,
            y: bezelTip.y + bezelVec.dy + outVec.dy
        )
        path.addCurve(to: mid, control1: p1, control2: p2)
        path.addCurve(to: end, control1: q1, control2: q2)
    }

    private static func addMeniscusLeavingShoulder(
        to path: inout Path,
        bezelTip: CGPoint,
        bezelVec: CGVector,
        outVec: CGVector
    ) {
        let p1 = CGPoint(
            x: bezelTip.x + bezelVec.dx * bezelLeadC1,
            y: bezelTip.y + bezelVec.dy * bezelLeadC1
        )
        let p2 = CGPoint(
            x: bezelTip.x + bezelVec.dx * bezelLeadC2,
            y: bezelTip.y + bezelVec.dy * bezelLeadC2
        )
        let q1 = CGPoint(
            x: bezelTip.x + bezelVec.dx + outVec.dx * shoulderQ1,
            y: bezelTip.y + bezelVec.dy + outVec.dy * shoulderQ1
        )
        let q2 = CGPoint(
            x: bezelTip.x + bezelVec.dx + outVec.dx * shoulderQ2,
            y: bezelTip.y + bezelVec.dy + outVec.dy * shoulderQ2
        )
        let mid = CGPoint(x: (p2.x + q1.x) * 0.5, y: (p2.y + q1.y) * 0.5)
        path.addCurve(to: mid, control1: q2, control2: q1)
        path.addCurve(to: bezelTip, control1: p2, control2: p1)
    }

    static func proportionalReach(for flareRadius: CGFloat) -> CGFloat {
        guard EdgeArchitecturalMetrics.flareHeight > 0 else { return flareRadius }
        return flareRadius * (EdgeArchitecturalMetrics.flareReach / EdgeArchitecturalMetrics.flareHeight)
    }
}

/// Closed flush-to-bezel liquid-meniscus wing shape with G2 concave flares and `30pt` outer corners.
public struct EdgeArchitecturalCurveShape: Shape, InsettableShape, Sendable {
    public let side: EdgeDockSide
    public let flareHeight: CGFloat
    public let flareReach: CGFloat
    public let outerCornerRadius: CGFloat
    public let bezierTension: CGFloat
    private var insetAmount: CGFloat = 0

    public var flareRadius: CGFloat { flareHeight }

    public init(
        side: EdgeDockSide,
        flareHeight: CGFloat = EdgeArchitecturalMetrics.flareHeight,
        flareReach: CGFloat = EdgeArchitecturalMetrics.flareReach,
        outerCornerRadius: CGFloat = EdgeArchitecturalMetrics.outerCornerRadius,
        bezierTension: CGFloat = EdgeArchitecturalMetrics.defaultBezierTension
    ) {
        self.side = side
        self.flareHeight = flareHeight
        self.flareReach = flareReach
        self.outerCornerRadius = outerCornerRadius
        self.bezierTension = bezierTension
    }

    public init(
        side: EdgeDockSide,
        flareRadius: CGFloat,
        outerCornerRadius: CGFloat = EdgeArchitecturalMetrics.outerCornerRadius,
        bezierTension: CGFloat = EdgeArchitecturalMetrics.defaultBezierTension
    ) {
        self.side = side
        self.flareHeight = flareRadius
        self.flareReach = EdgeArchitecturalPathBuilder.proportionalReach(for: flareRadius)
        self.outerCornerRadius = outerCornerRadius
        self.bezierTension = bezierTension
    }

    public func path(in rect: CGRect) -> Path {
        EdgeArchitecturalPathBuilder.buildPath(
            in: rect,
            side: side,
            flareHeight: flareHeight,
            flareReach: flareReach,
            outerCornerRadius: outerCornerRadius,
            tension: bezierTension,
            inset: insetAmount,
            closeAlongBezel: true
        )
    }

    public func inset(by amount: CGFloat) -> EdgeArchitecturalCurveShape {
        var copy = self
        copy.insetAmount += amount
        return copy
    }
}

/// Exposed-edge-only specular contour that traces the concave meniscus flares and convex free edge
/// WITHOUT drawing a line along the flush screen bezel.
public struct EdgeArchitecturalRimPath: Shape, Sendable {
    public let side: EdgeDockSide
    public let flareHeight: CGFloat
    public let flareReach: CGFloat
    public let outerCornerRadius: CGFloat
    public let bezierTension: CGFloat
    public let insetAmount: CGFloat

    public var flareRadius: CGFloat { flareHeight }

    public init(
        side: EdgeDockSide,
        flareHeight: CGFloat = EdgeArchitecturalMetrics.flareHeight,
        flareReach: CGFloat = EdgeArchitecturalMetrics.flareReach,
        outerCornerRadius: CGFloat = EdgeArchitecturalMetrics.outerCornerRadius,
        bezierTension: CGFloat = EdgeArchitecturalMetrics.defaultBezierTension,
        insetAmount: CGFloat = 0.5
    ) {
        self.side = side
        self.flareHeight = flareHeight
        self.flareReach = flareReach
        self.outerCornerRadius = outerCornerRadius
        self.bezierTension = bezierTension
        self.insetAmount = insetAmount
    }

    public init(
        side: EdgeDockSide,
        flareRadius: CGFloat,
        outerCornerRadius: CGFloat = EdgeArchitecturalMetrics.outerCornerRadius,
        bezierTension: CGFloat = EdgeArchitecturalMetrics.defaultBezierTension,
        insetAmount: CGFloat = 0.5
    ) {
        self.side = side
        self.flareHeight = flareRadius
        self.flareReach = EdgeArchitecturalPathBuilder.proportionalReach(for: flareRadius)
        self.outerCornerRadius = outerCornerRadius
        self.bezierTension = bezierTension
        self.insetAmount = insetAmount
    }

    public func path(in rect: CGRect) -> Path {
        EdgeArchitecturalPathBuilder.buildPath(
            in: rect,
            side: side,
            flareHeight: flareHeight,
            flareReach: flareReach,
            outerCornerRadius: outerCornerRadius,
            tension: bezierTension,
            inset: insetAmount,
            closeAlongBezel: false
        )
    }
}

// MARK: - Glass Orientation & Adaptive Obsidian / Porcelain Palette

public enum EdgeGlassOrientation: Hashable, Sendable {
    case left
    case right
    case top
    case floating

    public init(dockSide: EdgeDockSide) {
        switch dockSide {
        case .left:
            self = .left
        case .right:
            self = .right
        case .top:
            self = .top
        }
    }

    public var dockSide: EdgeDockSide? {
        switch self {
        case .left: return .left
        case .right: return .right
        case .top: return .top
        case .floating: return nil
        }
    }

    var specularStartPoint: UnitPoint {
        switch self {
        case .right: return .topLeading
        case .left: return .topTrailing
        case .top, .floating: return .top
        }
    }

    var specularEndPoint: UnitPoint {
        switch self {
        case .right: return .bottomTrailing
        case .left: return .bottomLeading
        case .top, .floating: return .bottom
        }
    }

    var washStartPoint: UnitPoint {
        switch self {
        case .right: return .leading
        case .left: return .trailing
        case .top: return .bottom
        case .floating: return .top
        }
    }

    var washEndPoint: UnitPoint {
        switch self {
        case .right: return .trailing
        case .left: return .leading
        case .top: return .top
        case .floating: return .bottom
        }
    }

    var shadowOffset: CGSize {
        switch self {
        case .right: return CGSize(width: -6, height: 10)
        case .left: return CGSize(width: 6, height: 10)
        case .top: return CGSize(width: 0, height: 12)
        case .floating: return CGSize(width: 0, height: 16)
        }
    }
}
