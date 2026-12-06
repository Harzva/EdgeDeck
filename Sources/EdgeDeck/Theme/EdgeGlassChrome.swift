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
private enum EdgeArchitecturalPathBuilder {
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

// MARK: - Appearance Skin Environment & Tokens

private struct EdgeAppearanceModeKey: EnvironmentKey {
    static let defaultValue: EdgeAppearanceMode = .obsidian
}

private struct EdgeActiveSkinKey: EnvironmentKey {
    static let defaultValue: EdgeSkinDefinition? = nil
}

private struct EdgeSurfaceStyleKey: EnvironmentKey {
    static let defaultValue: EdgeSurfaceStyle = .cards
}

public extension EnvironmentValues {
    var edgeAppearanceMode: EdgeAppearanceMode {
        get { self[EdgeAppearanceModeKey.self] }
        set { self[EdgeAppearanceModeKey.self] = newValue }
    }

    var edgeActiveSkin: EdgeSkinDefinition? {
        get { self[EdgeActiveSkinKey.self] }
        set { self[EdgeActiveSkinKey.self] = newValue }
    }

    var edgeSurfaceStyle: EdgeSurfaceStyle {
        get { self[EdgeSurfaceStyleKey.self] }
        set { self[EdgeSurfaceStyleKey.self] = newValue }
    }
}

public typealias EdgeChromeTokens = EdgeSkinTokens

/// Complete architectural surface & ink token set for a resolved EdgeDeck skin.
public struct EdgeSkinTokens: Sendable {
    public let resolvedSkin: EdgeAppearanceMode
    public let skinID: String
    public let isDark: Bool
    public let materialStyle: EdgeSkinMaterialStyle
    public let baseTint: Color
    public let baseTintOpacity: Double
    public let rimGlow: Color
    public let liquid: EdgeSkinLiquid
    public let shellTop: Color
    public let shellBottom: Color
    public let shellSheenTop: Color
    public let shellSheenMid: Color
    public let rimHighlightTop: Color
    public let rimHighlightMid: Color
    public let rimHighlightBottom: Color
    public let rimOuter: Color
    public let cardTop: Color
    public let cardBottom: Color
    public let cardStrokeTop: Color
    public let cardStrokeBottom: Color
    public let pillFill: Color
    public let pillBorder: Color
    public let inactivePillFill: Color
    public let activePillFill: Color
    public let activePillText: Color
    public let dockControlFill: Color
    public let dockControlBorder: Color
    public let subtleSurface: Color
    public let hoverSurface: Color
    public let selectedRow: Color
    public let hairline: Color
    public let hairlineAlpha: Double
    public let primaryText: Color
    public let secondaryText: Color
    public let tertiaryText: Color
    public let accent: Color
    public let accentSecondary: Color

    public var material: NSVisualEffectView.Material {
        materialStyle.nsVisualEffectMaterial
    }

    /// Roundtable contrast floor for `.hairline` 极简三线框 dividers so low-alpha skins never lose separation.
    public var effectiveHairline: Color {
        EdgeChromePalette.effectiveHairlineColor(
            borderAlpha: hairlineAlpha,
            borderColor: hairline,
            primaryText: primaryText,
            isDark: isDark
        )
    }

    public init(
        resolvedSkin: EdgeAppearanceMode,
        skinID: String? = nil,
        isDark: Bool,
        materialStyle: EdgeSkinMaterialStyle? = nil,
        baseTint: Color? = nil,
        baseTintOpacity: Double? = nil,
        rimGlow: Color? = nil,
        liquid: EdgeSkinLiquid = EdgeSkinLiquid(),
        shellTop: Color,
        shellBottom: Color,
        shellSheenTop: Color,
        shellSheenMid: Color,
        rimHighlightTop: Color,
        rimHighlightMid: Color,
        rimHighlightBottom: Color,
        rimOuter: Color,
        cardTop: Color,
        cardBottom: Color,
        cardStrokeTop: Color,
        cardStrokeBottom: Color,
        pillFill: Color,
        pillBorder: Color,
        inactivePillFill: Color,
        activePillFill: Color,
        activePillText: Color,
        dockControlFill: Color,
        dockControlBorder: Color,
        subtleSurface: Color,
        hoverSurface: Color,
        selectedRow: Color,
        hairline: Color,
        hairlineAlpha: Double? = nil,
        primaryText: Color,
        secondaryText: Color,
        tertiaryText: Color,
        accent: Color,
        accentSecondary: Color
    ) {
        let resolvedOpacity = baseTintOpacity ?? (isDark ? 0.965 : 0.91)
        self.resolvedSkin = resolvedSkin
        self.skinID = skinID ?? resolvedSkin.rawValue
        self.isDark = isDark
        self.materialStyle = materialStyle ?? (isDark ? .hudWindow : .popover)
        self.baseTint = baseTint ?? shellBottom.opacity(resolvedOpacity)
        self.baseTintOpacity = resolvedOpacity
        self.rimGlow = rimGlow ?? accent.opacity(liquid.glowOpacity)
        self.liquid = liquid
        self.shellTop = shellTop
        self.shellBottom = shellBottom
        self.shellSheenTop = shellSheenTop
        self.shellSheenMid = shellSheenMid
        self.rimHighlightTop = rimHighlightTop
        self.rimHighlightMid = rimHighlightMid
        self.rimHighlightBottom = rimHighlightBottom
        self.rimOuter = rimOuter
        self.cardTop = cardTop
        self.cardBottom = cardBottom
        self.cardStrokeTop = cardStrokeTop
        self.cardStrokeBottom = cardStrokeBottom
        self.pillFill = pillFill
        self.pillBorder = pillBorder
        self.inactivePillFill = inactivePillFill
        self.activePillFill = activePillFill
        self.activePillText = activePillText
        self.dockControlFill = dockControlFill
        self.dockControlBorder = dockControlBorder
        self.subtleSurface = subtleSurface
        self.hoverSurface = hoverSurface
        self.selectedRow = selectedRow
        self.hairline = hairline
        self.hairlineAlpha = hairlineAlpha ?? (isDark ? 0.12 : 0.10)
        self.primaryText = primaryText
        self.secondaryText = secondaryText
        self.tertiaryText = tertiaryText
        self.accent = accent
        self.accentSecondary = accentSecondary
    }
}

public enum EdgeChromePalette {
    /// Signature EdgeDeck spectrum (Cobalt → Violet → Rose → Warm Coral Amber).
    public static let brandSpectrumColors: [Color] = [
        Color(red: 0.310, green: 0.420, blue: 1.000), // #4F6BFF
        Color(red: 0.608, green: 0.361, blue: 1.000), // #9B5CFF
        Color(red: 0.925, green: 0.361, blue: 0.545), // #EC5C8B
        Color(red: 0.961, green: 0.533, blue: 0.251), // #F58840
    ]

    public static func color(hex: UInt32, opacity: Double = 1.0) -> Color {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        return Color(red: r, green: g, blue: b).opacity(opacity)
    }

    public static func color(rgb: EdgeSkinRGB, opacity: Double = 1.0) -> Color {
        Color(red: rgb.r, green: rgb.g, blue: rgb.b).opacity(opacity)
    }

    public static func color(
        hexString: String,
        opacity: Double = 1.0,
        fallback: UInt32 = 0x06060A
    ) -> Color {
        if let rgb = EdgeSkinSanitizer.parseHex(hexString) {
            return color(rgb: rgb, opacity: opacity)
        }
        return color(hex: fallback, opacity: opacity)
    }

    public static func nsColor(
        hexString: String,
        alpha: CGFloat = 1.0,
        fallback: UInt32 = 0x06060A
    ) -> NSColor {
        let hex = EdgeSkinSanitizer.hexUInt32(hexString, fallback: fallback)
        let r = CGFloat((hex >> 16) & 0xFF) / 255.0
        let g = CGFloat((hex >> 8) & 0xFF) / 255.0
        let b = CGFloat(hex & 0xFF) / 255.0
        return NSColor(srgbRed: r, green: g, blue: b, alpha: min(max(alpha, 0), 1))
    }

    public static func cgColor(
        hexString: String,
        alpha: CGFloat = 1.0,
        fallback: UInt32 = 0x06060A
    ) -> CGColor {
        nsColor(hexString: hexString, alpha: alpha, fallback: fallback).cgColor
    }

    private static func blend(
        _ lhs: EdgeSkinRGB,
        with rhs: EdgeSkinRGB,
        fraction rawFraction: Double
    ) -> EdgeSkinRGB {
        let t = min(max(rawFraction.isFinite ? rawFraction : 0, 0), 1)
        return EdgeSkinRGB(
            r: lhs.r + (rhs.r - lhs.r) * t,
            g: lhs.g + (rhs.g - lhs.g) * t,
            b: lhs.b + (rhs.b - lhs.b) * t
        )
    }

    /// Resolves declarative `skin.json` v1 palette, material, and liquid parameters into full architectural tokens.
    public static func tokens(for skin: EdgeSkinDefinition) -> EdgeChromeTokens {
        let clean = EdgeSkinSanitizer.sanitize(skin)

        // Preserve hand-crafted calibration on the 6 built-in legacy skins while honoring material & liquid tokens.
        if clean.isBuiltIn,
           let legacy = EdgeSkinPresets.legacyAppearance(forSkinID: clean.id),
           let builtInPreset = EdgeSkinPresets.preset(id: clean.id),
           clean == builtInPreset {
            let legacyTokens = tokens(for: legacy, colorScheme: clean.isDark ? .dark : .light)
            return EdgeSkinTokens(
                resolvedSkin: legacy,
                skinID: clean.id,
                isDark: legacyTokens.isDark,
                materialStyle: clean.material.style,
                baseTint: color(hexString: clean.palette.baseHex, opacity: clean.material.baseTintOpacity),
                baseTintOpacity: clean.material.baseTintOpacity,
                rimGlow: color(hexString: clean.palette.accentHex, opacity: clean.liquid.glowOpacity),
                liquid: clean.liquid,
                shellTop: legacyTokens.shellTop,
                shellBottom: legacyTokens.shellBottom,
                shellSheenTop: legacyTokens.shellSheenTop,
                shellSheenMid: legacyTokens.shellSheenMid,
                rimHighlightTop: legacyTokens.rimHighlightTop,
                rimHighlightMid: legacyTokens.rimHighlightMid,
                rimHighlightBottom: legacyTokens.rimHighlightBottom,
                rimOuter: legacyTokens.rimOuter,
                cardTop: legacyTokens.cardTop,
                cardBottom: legacyTokens.cardBottom,
                cardStrokeTop: legacyTokens.cardStrokeTop,
                cardStrokeBottom: legacyTokens.cardStrokeBottom,
                pillFill: legacyTokens.pillFill,
                pillBorder: legacyTokens.pillBorder,
                inactivePillFill: legacyTokens.inactivePillFill,
                activePillFill: legacyTokens.activePillFill,
                activePillText: legacyTokens.activePillText,
                dockControlFill: legacyTokens.dockControlFill,
                dockControlBorder: legacyTokens.dockControlBorder,
                subtleSurface: legacyTokens.subtleSurface,
                hoverSurface: legacyTokens.hoverSurface,
                selectedRow: legacyTokens.selectedRow,
                hairline: legacyTokens.hairline,
                primaryText: legacyTokens.primaryText,
                secondaryText: legacyTokens.secondaryText,
                tertiaryText: legacyTokens.tertiaryText,
                accent: legacyTokens.accent,
                accentSecondary: legacyTokens.accentSecondary
            )
        }

        let blackRGB = EdgeSkinRGB(r: 0, g: 0, b: 0)
        let whiteRGB = EdgeSkinRGB(r: 1, g: 1, b: 1)
        let isDark = clean.isDark

        let baseRGB = EdgeSkinSanitizer.parseHex(clean.palette.baseHex)
            ?? (isDark ? EdgeSkinRGB(r: 0.024, g: 0.024, b: 0.039) : EdgeSkinRGB(r: 0.961, g: 0.965, b: 0.980))
        let surfaceRGB = EdgeSkinSanitizer.parseHex(clean.palette.surfaceHex) ?? baseRGB
        let elevatedRGB = EdgeSkinSanitizer.parseHex(clean.palette.elevatedHex) ?? surfaceRGB
        let accentRGB = EdgeSkinSanitizer.parseHex(clean.palette.accentHex)
            ?? EdgeSkinRGB(r: 0.431, g: 0.608, b: 1.0)
        let accentSecondaryRGB = EdgeSkinSanitizer.parseHex(clean.palette.accentSecondaryHex) ?? accentRGB
        let primaryTextRGB = EdgeSkinSanitizer.parseHex(clean.palette.primaryTextHex)
            ?? (isDark ? EdgeSkinRGB(r: 0.969, g: 0.969, b: 0.980) : EdgeSkinRGB(r: 0.067, g: 0.067, b: 0.086))
        let secondaryTextRGB = EdgeSkinSanitizer.parseHex(clean.palette.secondaryTextHex) ?? primaryTextRGB

        let baseTintOpacity = clean.material.baseTintOpacity
        let rimOpacity = clean.material.rimOpacity
        let hairlineOpacity = clean.material.hairlineOpacity
        let glowOpacity = clean.liquid.glowOpacity

        let shellTopRGB = isDark
            ? blend(baseRGB, with: blackRGB, fraction: 0.24)
            : blend(baseRGB, with: whiteRGB, fraction: 0.45)
        let shellBottomRGB = isDark
            ? blend(baseRGB, with: surfaceRGB, fraction: 0.26)
            : baseRGB
        let cardBottomRGB = blend(surfaceRGB, with: baseRGB, fraction: isDark ? 0.30 : 0.22)
        let tertiaryTextRGB = blend(secondaryTextRGB, with: baseRGB, fraction: isDark ? 0.34 : 0.26)
        let rimTintRGB = blend(accentRGB, with: whiteRGB, fraction: 0.52)
        let rimMidTintRGB = blend(accentRGB, with: whiteRGB, fraction: 0.36)
        let rimBottomTintRGB = blend(accentSecondaryRGB, with: whiteRGB, fraction: 0.46)
        let strokeTintRGB = blend(accentRGB, with: whiteRGB, fraction: 0.65)
        let resolvedLegacy = EdgeSkinPresets.legacyAppearance(forSkinID: clean.id)
            ?? (isDark ? .obsidian : .porcelain)

        return EdgeSkinTokens(
            resolvedSkin: resolvedLegacy,
            skinID: clean.id,
            isDark: isDark,
            materialStyle: clean.material.style,
            baseTint: color(rgb: baseRGB, opacity: baseTintOpacity),
            baseTintOpacity: baseTintOpacity,
            rimGlow: color(rgb: accentRGB, opacity: glowOpacity),
            liquid: clean.liquid,
            shellTop: color(rgb: shellTopRGB),
            shellBottom: color(rgb: shellBottomRGB),
            shellSheenTop: isDark
                ? color(rgb: accentRGB, opacity: min(0.11, 0.032 + glowOpacity * 0.085))
                : Color.white.opacity(0.46),
            shellSheenMid: isDark
                ? color(rgb: accentSecondaryRGB, opacity: min(0.036, 0.008 + glowOpacity * 0.025))
                : Color.white.opacity(0.14),
            rimHighlightTop: isDark
                ? color(rgb: rimTintRGB, opacity: min(0.42, max(0.09, rimOpacity)))
                : Color.white.opacity(min(0.92, max(0.48, rimOpacity))),
            rimHighlightMid: isDark
                ? color(rgb: rimMidTintRGB, opacity: min(0.28, max(0.06, rimOpacity * 0.64)))
                : Color.white.opacity(min(0.64, max(0.32, rimOpacity * 0.60))),
            rimHighlightBottom: isDark
                ? color(rgb: rimBottomTintRGB, opacity: min(0.34, max(0.08, rimOpacity * 0.82)))
                : Color.white.opacity(min(0.80, max(0.42, rimOpacity * 0.84))),
            rimOuter: isDark
                ? color(rgb: rimMidTintRGB, opacity: min(0.26, max(0.075, rimOpacity * 0.62)))
                : color(rgb: primaryTextRGB, opacity: min(0.18, max(0.08, hairlineOpacity * 1.15))),
            cardTop: color(rgb: surfaceRGB, opacity: isDark ? 0.94 : 0.92),
            cardBottom: color(rgb: cardBottomRGB, opacity: isDark ? 0.96 : 0.86),
            cardStrokeTop: isDark
                ? color(rgb: strokeTintRGB, opacity: min(0.24, max(0.085, hairlineOpacity * 1.15)))
                : Color.white.opacity(0.92),
            cardStrokeBottom: isDark
                ? color(rgb: accentRGB, opacity: min(0.12, max(0.04, hairlineOpacity * 0.50)))
                : color(rgb: primaryTextRGB, opacity: min(0.12, max(0.055, hairlineOpacity * 0.85))),
            pillFill: color(rgb: elevatedRGB, opacity: isDark ? 0.96 : 0.92),
            pillBorder: isDark
                ? color(rgb: strokeTintRGB, opacity: min(0.28, max(0.12, hairlineOpacity * 1.35)))
                : color(rgb: primaryTextRGB, opacity: min(0.18, max(0.09, hairlineOpacity * 1.25))),
            inactivePillFill: isDark
                ? color(rgb: elevatedRGB, opacity: 0.94)
                : color(rgb: primaryTextRGB, opacity: 0.065),
            activePillFill: isDark
                ? color(rgb: blend(primaryTextRGB, with: whiteRGB, fraction: 0.65))
                : color(rgb: primaryTextRGB),
            activePillText: isDark
                ? color(rgb: baseRGB)
                : color(rgb: surfaceRGB),
            dockControlFill: color(rgb: elevatedRGB, opacity: isDark ? 0.94 : 0.90),
            dockControlBorder: isDark
                ? color(rgb: strokeTintRGB, opacity: min(0.24, max(0.11, hairlineOpacity * 1.25)))
                : color(rgb: primaryTextRGB, opacity: min(0.16, max(0.085, hairlineOpacity * 1.1))),
            subtleSurface: isDark
                ? color(rgb: strokeTintRGB, opacity: 0.085)
                : color(rgb: primaryTextRGB, opacity: 0.050),
            hoverSurface: isDark
                ? color(rgb: accentRGB, opacity: 0.15)
                : color(rgb: primaryTextRGB, opacity: 0.085),
            selectedRow: color(rgb: accentRGB, opacity: isDark ? 0.22 : 0.13),
            hairline: isDark
                ? color(rgb: strokeTintRGB, opacity: min(0.22, max(0.08, hairlineOpacity)))
                : color(rgb: primaryTextRGB, opacity: min(0.16, max(0.065, hairlineOpacity))),
            hairlineAlpha: hairlineOpacity,
            primaryText: color(rgb: primaryTextRGB),
            secondaryText: color(rgb: secondaryTextRGB),
            tertiaryText: color(rgb: tertiaryTextRGB),
            accent: color(rgb: accentRGB),
            accentSecondary: color(rgb: accentSecondaryRGB)
        )
    }

    /// Roundtable contrast floor for hairline dividers: when `borderAlpha < 0.08`, falls back to
    /// `primaryText.opacity(isDark ? 0.14 : 0.10)` so flat/borderless skins never render invisible lines.
    public static func effectiveHairlineColor(
        borderAlpha: Double,
        borderColor: Color,
        primaryText: Color,
        isDark: Bool
    ) -> Color {
        if borderAlpha >= 0.08 {
            return borderColor
        }
        return primaryText.opacity(isDark ? 0.14 : 0.10)
    }

    /// Resolves effective deck container surface style from active skin + user override.
    public static func resolvedSurfaceStyle(
        activeSkin: EdgeSkinDefinition?,
        override: EdgeSurfaceStyleOverride
    ) -> EdgeSurfaceStyle {
        if let activeSkin {
            return activeSkin.effectiveSurfaceStyle(override: override)
        }
        switch override {
        case .followSkin, .cards:
            return .cards
        case .hairline:
            return .hairline
        }
    }

    /// Resolves active skin tokens preferring `@Environment(\.edgeActiveSkin)` when present,
    /// seamlessly falling back to legacy `EdgeAppearanceMode` + `ColorScheme`.
    public static func tokens(
        for mode: EdgeAppearanceMode,
        activeSkin: EdgeSkinDefinition?,
        colorScheme: ColorScheme
    ) -> EdgeChromeTokens {
        if let activeSkin {
            return tokens(for: activeSkin)
        }
        return tokens(for: mode, colorScheme: colorScheme)
    }

    /// Resolves `.system` against the active SwiftUI `ColorScheme`; all explicit skins remain fixed.
    public static func resolvedSkin(
        for mode: EdgeAppearanceMode,
        colorScheme: ColorScheme
    ) -> EdgeAppearanceMode {
        switch mode {
        case .system:
            return colorScheme == .dark ? .obsidian : .porcelain
        case .obsidian, .midnight, .graphite, .emerald, .amethyst, .porcelain:
            return mode
        }
    }

    public static func tokens(
        for mode: EdgeAppearanceMode,
        colorScheme: ColorScheme
    ) -> EdgeSkinTokens {
        let skin = resolvedSkin(for: mode, colorScheme: colorScheme)
        switch skin {
        case .obsidian:
            return EdgeSkinTokens(
                resolvedSkin: .obsidian,
                isDark: true,
                shellTop: color(hex: 0x030306),
                shellBottom: color(hex: 0x08080D),
                shellSheenTop: Color(red: 0.48, green: 0.58, blue: 1.0).opacity(0.034),
                shellSheenMid: Color.white.opacity(0.008),
                rimHighlightTop: Color.white.opacity(0.11),
                rimHighlightMid: Color.white.opacity(0.075),
                rimHighlightBottom: Color.white.opacity(0.095),
                rimOuter: Color.white.opacity(0.075),
                cardTop: color(hex: 0x13131A, opacity: 0.94),
                cardBottom: color(hex: 0x0E0E14, opacity: 0.96),
                cardStrokeTop: Color.white.opacity(0.095),
                cardStrokeBottom: Color.white.opacity(0.040),
                pillFill: color(hex: 0x1A1A22, opacity: 0.96),
                pillBorder: Color.white.opacity(0.13),
                inactivePillFill: color(hex: 0x1A1A22, opacity: 0.94),
                activePillFill: Color.white,
                activePillText: color(hex: 0x0B0B0F),
                dockControlFill: color(hex: 0x1A1A22, opacity: 0.94),
                dockControlBorder: Color.white.opacity(0.115),
                subtleSurface: Color.white.opacity(0.065),
                hoverSurface: Color.white.opacity(0.11),
                selectedRow: color(hex: 0x6E9BFF, opacity: 0.22),
                hairline: Color.white.opacity(0.085),
                primaryText: color(hex: 0xF7F7FA),
                secondaryText: color(hex: 0x9A9AA6),
                tertiaryText: color(hex: 0x666673),
                accent: color(hex: 0x6E9BFF),
                accentSecondary: color(hex: 0x9B7BFF)
            )

        case .midnight:
            return EdgeSkinTokens(
                resolvedSkin: .midnight,
                isDark: true,
                shellTop: color(hex: 0x050914),
                shellBottom: color(hex: 0x0B1426),
                shellSheenTop: color(hex: 0x5EA8FF, opacity: 0.055),
                shellSheenMid: color(hex: 0x93C5FD, opacity: 0.015),
                rimHighlightTop: color(hex: 0x8CB8FF, opacity: 0.18),
                rimHighlightMid: color(hex: 0x74A4FF, opacity: 0.11),
                rimHighlightBottom: color(hex: 0x8CB8FF, opacity: 0.14),
                rimOuter: color(hex: 0x6E9EFF, opacity: 0.11),
                cardTop: color(hex: 0x0F1A30, opacity: 0.94),
                cardBottom: color(hex: 0x0B1426, opacity: 0.96),
                cardStrokeTop: color(hex: 0xA8CBFF, opacity: 0.13),
                cardStrokeBottom: color(hex: 0x5EA8FF, opacity: 0.055),
                pillFill: color(hex: 0x16233E, opacity: 0.96),
                pillBorder: color(hex: 0x9CC2FF, opacity: 0.16),
                inactivePillFill: color(hex: 0x16233E, opacity: 0.94),
                activePillFill: color(hex: 0xF4F8FF),
                activePillText: color(hex: 0x081020),
                dockControlFill: color(hex: 0x16233E, opacity: 0.94),
                dockControlBorder: color(hex: 0x9CC2FF, opacity: 0.15),
                subtleSurface: color(hex: 0x7BAEFF, opacity: 0.095),
                hoverSurface: color(hex: 0x7BAEFF, opacity: 0.15),
                selectedRow: color(hex: 0x5EA8FF, opacity: 0.23),
                hairline: color(hex: 0x8EB8FF, opacity: 0.11),
                primaryText: color(hex: 0xF4F8FF),
                secondaryText: color(hex: 0x96A9C9),
                tertiaryText: color(hex: 0x63789C),
                accent: color(hex: 0x5EA8FF),
                accentSecondary: color(hex: 0x88C8FF)
            )

        case .graphite:
            return EdgeSkinTokens(
                resolvedSkin: .graphite,
                isDark: true,
                shellTop: color(hex: 0x0F1014),
                shellBottom: color(hex: 0x181A20),
                shellSheenTop: color(hex: 0xE5A95C, opacity: 0.048),
                shellSheenMid: color(hex: 0xF5E6D0, opacity: 0.012),
                rimHighlightTop: color(hex: 0xF2DFC4, opacity: 0.145),
                rimHighlightMid: color(hex: 0xE5CFAF, opacity: 0.090),
                rimHighlightBottom: color(hex: 0xF2DFC4, opacity: 0.115),
                rimOuter: color(hex: 0xE5C69A, opacity: 0.095),
                cardTop: color(hex: 0x1C1E25, opacity: 0.95),
                cardBottom: color(hex: 0x171920, opacity: 0.96),
                cardStrokeTop: color(hex: 0xF5E7D2, opacity: 0.115),
                cardStrokeBottom: Color.white.opacity(0.048),
                pillFill: color(hex: 0x242730, opacity: 0.96),
                pillBorder: color(hex: 0xF2E2CC, opacity: 0.14),
                inactivePillFill: color(hex: 0x242730, opacity: 0.94),
                activePillFill: color(hex: 0xF7F2E8),
                activePillText: color(hex: 0x131419),
                dockControlFill: color(hex: 0x242730, opacity: 0.94),
                dockControlBorder: color(hex: 0xF2E2CC, opacity: 0.13),
                subtleSurface: Color.white.opacity(0.075),
                hoverSurface: color(hex: 0xE5A95C, opacity: 0.13),
                selectedRow: color(hex: 0xE5A95C, opacity: 0.22),
                hairline: color(hex: 0xF0E4D4, opacity: 0.095),
                primaryText: color(hex: 0xF7F6F3),
                secondaryText: color(hex: 0xA8A7AE),
                tertiaryText: color(hex: 0x767680),
                accent: color(hex: 0xE5A95C),
                accentSecondary: color(hex: 0xF5CB86)
            )

        case .emerald:
            return EdgeSkinTokens(
                resolvedSkin: .emerald,
                isDark: true,
                shellTop: color(hex: 0x040D0B),
                shellBottom: color(hex: 0x0A1814),
                shellSheenTop: color(hex: 0x34D399, opacity: 0.052),
                shellSheenMid: color(hex: 0xA7F3D0, opacity: 0.012),
                rimHighlightTop: color(hex: 0x6EE7B7, opacity: 0.155),
                rimHighlightMid: color(hex: 0x4ADE80, opacity: 0.092),
                rimHighlightBottom: color(hex: 0x6EE7B7, opacity: 0.125),
                rimOuter: color(hex: 0x34D399, opacity: 0.095),
                cardTop: color(hex: 0x0D1F1A, opacity: 0.95),
                cardBottom: color(hex: 0x091713, opacity: 0.96),
                cardStrokeTop: color(hex: 0xA7F3D0, opacity: 0.12),
                cardStrokeBottom: color(hex: 0x34D399, opacity: 0.050),
                pillFill: color(hex: 0x132A24, opacity: 0.96),
                pillBorder: color(hex: 0x86EFAC, opacity: 0.15),
                inactivePillFill: color(hex: 0x132A24, opacity: 0.94),
                activePillFill: color(hex: 0xEEFCF6),
                activePillText: color(hex: 0x061410),
                dockControlFill: color(hex: 0x132A24, opacity: 0.94),
                dockControlBorder: color(hex: 0x86EFAC, opacity: 0.14),
                subtleSurface: color(hex: 0x5EEAD4, opacity: 0.085),
                hoverSurface: color(hex: 0x34D399, opacity: 0.14),
                selectedRow: color(hex: 0x34D399, opacity: 0.21),
                hairline: color(hex: 0x86EFAC, opacity: 0.10),
                primaryText: color(hex: 0xF2FAF7),
                secondaryText: color(hex: 0x8FB3A7),
                tertiaryText: color(hex: 0x5F8277),
                accent: color(hex: 0x34D399),
                accentSecondary: color(hex: 0x5EEAD4)
            )

        case .amethyst:
            return EdgeSkinTokens(
                resolvedSkin: .amethyst,
                isDark: true,
                shellTop: color(hex: 0x0A0613),
                shellBottom: color(hex: 0x150E26),
                shellSheenTop: color(hex: 0xB27CFF, opacity: 0.055),
                shellSheenMid: color(hex: 0xE9D5FF, opacity: 0.014),
                rimHighlightTop: color(hex: 0xCFA8FF, opacity: 0.165),
                rimHighlightMid: color(hex: 0xB27CFF, opacity: 0.10),
                rimHighlightBottom: color(hex: 0xCFA8FF, opacity: 0.135),
                rimOuter: color(hex: 0xB27CFF, opacity: 0.105),
                cardTop: color(hex: 0x18112B, opacity: 0.95),
                cardBottom: color(hex: 0x120C21, opacity: 0.96),
                cardStrokeTop: color(hex: 0xDDD6FE, opacity: 0.125),
                cardStrokeBottom: color(hex: 0xB27CFF, opacity: 0.052),
                pillFill: color(hex: 0x22183B, opacity: 0.96),
                pillBorder: color(hex: 0xD8B4FE, opacity: 0.155),
                inactivePillFill: color(hex: 0x22183B, opacity: 0.94),
                activePillFill: color(hex: 0xF7F2FF),
                activePillText: color(hex: 0x110A20),
                dockControlFill: color(hex: 0x22183B, opacity: 0.94),
                dockControlBorder: color(hex: 0xD8B4FE, opacity: 0.145),
                subtleSurface: color(hex: 0xC49BFF, opacity: 0.095),
                hoverSurface: color(hex: 0xB27CFF, opacity: 0.15),
                selectedRow: color(hex: 0xB27CFF, opacity: 0.23),
                hairline: color(hex: 0xD8B4FE, opacity: 0.105),
                primaryText: color(hex: 0xF7F4FF),
                secondaryText: color(hex: 0xAA9EC5),
                tertiaryText: color(hex: 0x756991),
                accent: color(hex: 0xB27CFF),
                accentSecondary: color(hex: 0xE08BFF)
            )

        case .porcelain, .system:
            return EdgeSkinTokens(
                resolvedSkin: .porcelain,
                isDark: false,
                shellTop: color(hex: 0xFBFBFD),
                shellBottom: color(hex: 0xF4F5F9),
                shellSheenTop: Color.white.opacity(0.46),
                shellSheenMid: Color.white.opacity(0.14),
                rimHighlightTop: Color.white.opacity(0.86),
                rimHighlightMid: Color.white.opacity(0.50),
                rimHighlightBottom: Color.white.opacity(0.74),
                rimOuter: color(hex: 0x0B0B10, opacity: 0.12),
                cardTop: Color.white.opacity(0.92),
                cardBottom: color(hex: 0xFCFDFE, opacity: 0.85),
                cardStrokeTop: Color.white.opacity(0.95),
                cardStrokeBottom: color(hex: 0x0B0B10, opacity: 0.075),
                pillFill: Color.white.opacity(0.94),
                pillBorder: color(hex: 0x0B0B10, opacity: 0.11),
                inactivePillFill: color(hex: 0x0B0B10, opacity: 0.065),
                activePillFill: color(hex: 0x111116),
                activePillText: Color.white,
                dockControlFill: Color.white.opacity(0.90),
                dockControlBorder: color(hex: 0x0B0B10, opacity: 0.095),
                subtleSurface: color(hex: 0x0B0B10, opacity: 0.045),
                hoverSurface: color(hex: 0x0B0B10, opacity: 0.075),
                selectedRow: color(hex: 0x3B5BFF, opacity: 0.11),
                hairline: color(hex: 0x0B0B10, opacity: 0.075),
                primaryText: color(hex: 0x111116),
                secondaryText: color(hex: 0x52525E),
                tertiaryText: color(hex: 0x7A7A88),
                accent: color(hex: 0x3B5BFF),
                accentSecondary: color(hex: 0x6F7EFF)
            )
        }
    }

    public static func primaryText(for mode: EdgeAppearanceMode, colorScheme: ColorScheme) -> Color {
        tokens(for: mode, colorScheme: colorScheme).primaryText
    }

    public static func secondaryText(for mode: EdgeAppearanceMode, colorScheme: ColorScheme) -> Color {
        tokens(for: mode, colorScheme: colorScheme).secondaryText
    }

    public static func tertiaryText(for mode: EdgeAppearanceMode, colorScheme: ColorScheme) -> Color {
        tokens(for: mode, colorScheme: colorScheme).tertiaryText
    }

    public static func hairline(for mode: EdgeAppearanceMode, colorScheme: ColorScheme) -> Color {
        tokens(for: mode, colorScheme: colorScheme).hairline
    }

    public static func outerRim(for mode: EdgeAppearanceMode, colorScheme: ColorScheme) -> Color {
        tokens(for: mode, colorScheme: colorScheme).rimOuter
    }

    public static func subtleSurface(for mode: EdgeAppearanceMode, colorScheme: ColorScheme) -> Color {
        tokens(for: mode, colorScheme: colorScheme).subtleSurface
    }

    public static func hoverSurface(for mode: EdgeAppearanceMode, colorScheme: ColorScheme) -> Color {
        tokens(for: mode, colorScheme: colorScheme).hoverSurface
    }

    public static func dockControlFill(for mode: EdgeAppearanceMode, colorScheme: ColorScheme) -> Color {
        tokens(for: mode, colorScheme: colorScheme).dockControlFill
    }

    public static func dockControlBorder(for mode: EdgeAppearanceMode, colorScheme: ColorScheme) -> Color {
        tokens(for: mode, colorScheme: colorScheme).dockControlBorder
    }

    public static func inputBackground(for mode: EdgeAppearanceMode, colorScheme: ColorScheme) -> Color {
        tokens(for: mode, colorScheme: colorScheme).pillFill
    }

    public static func inputBorder(for mode: EdgeAppearanceMode, colorScheme: ColorScheme) -> Color {
        tokens(for: mode, colorScheme: colorScheme).pillBorder
    }

    public static func searchPillBackground(for mode: EdgeAppearanceMode, colorScheme: ColorScheme) -> Color {
        tokens(for: mode, colorScheme: colorScheme).pillFill
    }

    public static func searchPillBorder(for mode: EdgeAppearanceMode, colorScheme: ColorScheme) -> Color {
        tokens(for: mode, colorScheme: colorScheme).pillBorder
    }

    public static func activeFilterPillFill(for mode: EdgeAppearanceMode, colorScheme: ColorScheme) -> Color {
        tokens(for: mode, colorScheme: colorScheme).activePillFill
    }

    public static func activeFilterPillText(for mode: EdgeAppearanceMode, colorScheme: ColorScheme) -> Color {
        tokens(for: mode, colorScheme: colorScheme).activePillText
    }

    public static func inactiveFilterPillFill(for mode: EdgeAppearanceMode, colorScheme: ColorScheme) -> Color {
        tokens(for: mode, colorScheme: colorScheme).inactivePillFill
    }

    public static func selectedRowBackground(for mode: EdgeAppearanceMode, colorScheme: ColorScheme) -> Color {
        tokens(for: mode, colorScheme: colorScheme).selectedRow
    }

    public static func accent(for mode: EdgeAppearanceMode, colorScheme: ColorScheme) -> Color {
        tokens(for: mode, colorScheme: colorScheme).accent
    }

    public static func accentGradient(for mode: EdgeAppearanceMode, colorScheme: ColorScheme) -> [Color] {
        let t = tokens(for: mode, colorScheme: colorScheme)
        return [t.accent, t.accentSecondary]
    }

    public static func toneColor(_ tone: String?, for tokens: EdgeChromeTokens) -> Color {
        let effectiveScheme: ColorScheme = tokens.isDark ? .dark : .light
        switch tone?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "info", "accent", "blue":
            return tokens.accent
        case nil, "":
            return tokens.secondaryText
        default:
            return toneColor(tone, for: effectiveScheme)
        }
    }

    public static func footprintHealthColor(
        _ health: EdgeFootprintHealth,
        for tokens: EdgeChromeTokens
    ) -> Color {
        switch health {
        case .optimal:
            return toneColor("ok", for: tokens)
        case .elevated:
            return toneColor("warn", for: tokens)
        case .anomaly:
            return toneColor("error", for: tokens)
        }
    }

    public static func toneColor(
        _ tone: String?,
        for mode: EdgeAppearanceMode,
        colorScheme: ColorScheme
    ) -> Color {
        toneColor(tone, for: tokens(for: mode, colorScheme: colorScheme))
    }

    public static func footprintHealthColor(
        _ health: EdgeFootprintHealth,
        for mode: EdgeAppearanceMode,
        colorScheme: ColorScheme
    ) -> Color {
        switch health {
        case .optimal:
            return toneColor("ok", for: mode, colorScheme: colorScheme)
        case .elevated:
            return toneColor("warn", for: mode, colorScheme: colorScheme)
        case .anomaly:
            return toneColor("error", for: mode, colorScheme: colorScheme)
        }
    }

    public static func primaryText(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.969, green: 0.969, blue: 0.980) // #F7F7FA
            : Color(red: 0.067, green: 0.067, blue: 0.086) // #111116
    }

    public static func secondaryText(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.604, green: 0.604, blue: 0.651) // #9A9AA6
            : Color(red: 0.322, green: 0.322, blue: 0.369) // #52525E
    }

    public static func tertiaryText(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.388, green: 0.388, blue: 0.431) // #63636E
            : Color(red: 0.478, green: 0.478, blue: 0.533) // #7A7A88
    }

    public static func hairline(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color.white.opacity(0.085)
            : Color(red: 0.043, green: 0.043, blue: 0.063).opacity(0.075)
    }

    public static func outerRim(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color.white.opacity(0.095)
            : Color(red: 0.043, green: 0.043, blue: 0.063).opacity(0.12)
    }

    public static func subtleSurface(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color.white.opacity(0.065)
            : Color(red: 0.043, green: 0.043, blue: 0.063).opacity(0.045)
    }

    public static func hoverSurface(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color.white.opacity(0.11)
            : Color(red: 0.043, green: 0.043, blue: 0.063).opacity(0.075)
    }

    public static func dockControlFill(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.110, green: 0.110, blue: 0.137).opacity(0.92) // #1C1C23
            : Color.white.opacity(0.90)
    }

    public static func dockControlBorder(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color.white.opacity(0.115)
            : Color(red: 0.043, green: 0.043, blue: 0.063).opacity(0.095)
    }

    public static func inputBackground(for scheme: ColorScheme) -> Color {
        searchPillBackground(for: scheme)
    }

    public static func inputBorder(for scheme: ColorScheme) -> Color {
        searchPillBorder(for: scheme)
    }

    /// Swivora close-up pill search fill (`#18181D` matte charcoal in Dark / crisp Porcelain white in Light).
    public static func searchPillBackground(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.094, green: 0.094, blue: 0.114).opacity(0.96) // #18181D
            : Color.white.opacity(0.94)
    }

    /// Crisp 1px pill input hairline (`white @ 0.13` in Dark).
    public static func searchPillBorder(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color.white.opacity(0.13)
            : Color(red: 0.043, green: 0.043, blue: 0.063).opacity(0.11)
    }

    /// Pure white active filter pill (`#FFFFFF` in Dark / pitch `#111116` in Light).
    public static func activeFilterPillFill(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color.white
            : Color(red: 0.067, green: 0.067, blue: 0.086) // #111116
    }

    /// High-contrast ink on active filter pill (`#0B0B0F` in Dark / `#FFFFFF` in Light).
    public static func activeFilterPillText(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.043, green: 0.043, blue: 0.059) // #0B0B0F
            : Color.white
    }

    /// Muted dark charcoal inactive filter pill (`#1E1E24` in Dark / calm porcelain tint in Light).
    public static func inactiveFilterPillFill(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.118, green: 0.118, blue: 0.141).opacity(0.95) // #1E1E24
            : Color(red: 0.043, green: 0.043, blue: 0.063).opacity(0.065)
    }

    public static func selectedRowBackground(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.310, green: 0.420, blue: 1.000).opacity(0.22)
            : Color(red: 0.231, green: 0.357, blue: 1.000).opacity(0.11)
    }

    public static func accent(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.431, green: 0.608, blue: 1.000) // #6E9BFF
            : Color(red: 0.231, green: 0.357, blue: 1.000) // #3B5BFF
    }

    public static func toneColor(_ tone: String?, for scheme: ColorScheme) -> Color {
        switch tone?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "ok", "good", "success", "healthy", "green":
            return scheme == .dark
                ? Color(red: 0.204, green: 0.827, blue: 0.600) // #34D399
                : Color(red: 0.051, green: 0.580, blue: 0.345) // #0D9458
        case "warn", "warning", "amber", "orange", "yellow":
            return scheme == .dark
                ? Color(red: 0.984, green: 0.749, blue: 0.141) // #FBBF24
                : Color(red: 0.851, green: 0.467, blue: 0.024) // #D97706
        case "error", "danger", "critical", "red":
            return scheme == .dark
                ? Color(red: 0.973, green: 0.443, blue: 0.443) // #F87171
                : Color(red: 0.863, green: 0.149, blue: 0.149) // #DC2626
        case "violet", "purple", "extension":
            return scheme == .dark
                ? Color(red: 0.655, green: 0.545, blue: 0.980) // #A78BFA
                : Color(red: 0.486, green: 0.227, blue: 0.929) // #7C3AED
        case "info", "accent", "blue":
            return accent(for: scheme)
        default:
            return secondaryText(for: scheme)
        }
    }
}

// MARK: - Architectural Liquid-Bezel Obsidian & Porcelain Shell

/// Dual-axis alpha feather mask that dissolves the exposed hairline rim smoothly to `0.0` opacity
/// as it enters both concave meniscus flare tips, so the panel melts seamlessly out of the screen bezel.
struct EdgeBezelRimFeatherMask: View {
    let side: EdgeDockSide
    let flareHeight: CGFloat
    let flareReach: CGFloat

    var body: some View {
        let axisFade = max(18, flareHeight * 1.05)
        let depthFade = max(14, flareReach * 0.72)

        switch side {
        case .left:
            HStack(spacing: 0) {
                LinearGradient(
                    colors: [Color.black.opacity(0.0), Color.black],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(width: depthFade)
                Color.black
            }
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(
                        colors: [Color.black.opacity(0.0), Color.black.opacity(0.0), Color.black],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: axisFade)
                    Color.black
                    LinearGradient(
                        colors: [Color.black, Color.black.opacity(0.0), Color.black.opacity(0.0)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: axisFade)
                }
            }

        case .right:
            HStack(spacing: 0) {
                Color.black
                LinearGradient(
                    colors: [Color.black, Color.black.opacity(0.0)],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(width: depthFade)
            }
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(
                        colors: [Color.black.opacity(0.0), Color.black.opacity(0.0), Color.black],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: axisFade)
                    Color.black
                    LinearGradient(
                        colors: [Color.black, Color.black.opacity(0.0), Color.black.opacity(0.0)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: axisFade)
                }
            }

        case .top:
            VStack(spacing: 0) {
                LinearGradient(
                    colors: [Color.black.opacity(0.0), Color.black],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: depthFade)
                Color.black
            }
            .mask {
                HStack(spacing: 0) {
                    LinearGradient(
                        colors: [Color.black.opacity(0.0), Color.black.opacity(0.0), Color.black],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: axisFade)
                    Color.black
                    LinearGradient(
                        colors: [Color.black, Color.black.opacity(0.0), Color.black.opacity(0.0)],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: axisFade)
                }
            }
        }
    }
}

public struct EdgeGlassContainerModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    public let orientation: EdgeGlassOrientation
    public let cornerRadius: CGFloat
    public let flareHeight: CGFloat
    public let flareReach: CGFloat
    public let showsShadow: Bool

    public var flareRadius: CGFloat { flareHeight }

    public init(
        orientation: EdgeGlassOrientation = .floating,
        cornerRadius: CGFloat = EdgeArchitecturalMetrics.outerCornerRadius,
        flareHeight: CGFloat = EdgeArchitecturalMetrics.flareHeight,
        flareReach: CGFloat = EdgeArchitecturalMetrics.flareReach,
        showsShadow: Bool = true
    ) {
        self.orientation = orientation
        self.cornerRadius = cornerRadius
        self.flareHeight = flareHeight
        self.flareReach = flareReach
        self.showsShadow = showsShadow
    }

    public init(
        orientation: EdgeGlassOrientation = .floating,
        cornerRadius: CGFloat = EdgeArchitecturalMetrics.outerCornerRadius,
        flareRadius: CGFloat,
        showsShadow: Bool = true
    ) {
        self.orientation = orientation
        self.cornerRadius = cornerRadius
        self.flareHeight = flareRadius
        self.flareReach = EdgeArchitecturalPathBuilder.proportionalReach(for: flareRadius)
        self.showsShadow = showsShadow
    }

    public func body(content: Content) -> some View {
        let tokens = EdgeChromePalette.tokens(
            for: appearanceMode,
            activeSkin: activeSkin,
            colorScheme: colorScheme
        )
        let isDark = tokens.isDark
        let offset = orientation.shadowOffset
        let showLiquidGlow = tokens.liquid.glowOpacity > 0.36

        if let dockSide = orientation.dockSide {
            let curveShape = EdgeArchitecturalCurveShape(
                side: dockSide,
                flareHeight: flareHeight,
                flareReach: flareReach,
                outerCornerRadius: cornerRadius
            )
            content
                .background { shellMaterial(tokens: tokens) }
                .clipShape(curveShape)
                .contentShape(curveShape)
                .overlay {
                    ZStack {
                        if showLiquidGlow {
                            EdgeArchitecturalRimPath(
                                side: dockSide,
                                flareHeight: flareHeight,
                                flareReach: flareReach,
                                outerCornerRadius: cornerRadius,
                                insetAmount: 1.0
                            )
                            .stroke(
                                tokens.rimGlow.opacity(min(0.55, tokens.liquid.glowOpacity * 0.72)),
                                style: StrokeStyle(lineWidth: 1.4, lineCap: .butt, lineJoin: .round)
                            )
                            .shadow(
                                color: tokens.rimGlow.opacity(isDark ? 0.55 : 0.28),
                                radius: 5,
                                x: 0,
                                y: 0
                            )
                        }

                        EdgeArchitecturalRimPath(
                            side: dockSide,
                            flareHeight: flareHeight,
                            flareReach: flareReach,
                            outerCornerRadius: cornerRadius,
                            insetAmount: 0.75
                        )
                        .stroke(
                            LinearGradient(
                                stops: dockedRimStops(tokens: tokens),
                                startPoint: dockSide == .top ? .leading : .top,
                                endPoint: dockSide == .top ? .trailing : .bottom
                            ),
                            style: StrokeStyle(lineWidth: 0.9, lineCap: .butt, lineJoin: .round)
                        )

                        EdgeArchitecturalRimPath(
                            side: dockSide,
                            flareHeight: flareHeight,
                            flareReach: flareReach,
                            outerCornerRadius: cornerRadius,
                            insetAmount: 0.25
                        )
                        .stroke(
                            tokens.rimOuter,
                            style: StrokeStyle(lineWidth: 0.5, lineCap: .butt, lineJoin: .round)
                        )
                    }
                    .mask {
                        EdgeBezelRimFeatherMask(
                            side: dockSide,
                            flareHeight: flareHeight,
                            flareReach: flareReach
                        )
                    }
                    .allowsHitTesting(false)
                }
                .shadow(
                    color: showsShadow ? Color.black.opacity(isDark ? 0.54 : 0.14) : .clear,
                    radius: showsShadow ? 26 : 0,
                    x: showsShadow ? offset.width : 0,
                    y: showsShadow ? offset.height : 0
                )
                .shadow(
                    color: showsShadow ? Color.black.opacity(isDark ? 0.32 : 0.06) : .clear,
                    radius: showsShadow ? 5 : 0,
                    x: 0,
                    y: showsShadow ? 2 : 0
                )
        } else {
            let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            content
                .background { shellMaterial(tokens: tokens) }
                .clipShape(shape)
                .contentShape(shape)
                .overlay {
                    shape
                        .inset(by: 0.6)
                        .strokeBorder(
                            LinearGradient(
                                stops: floatingRimStops(tokens: tokens),
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.9
                        )
                        .allowsHitTesting(false)
                }
                .overlay {
                    shape
                        .strokeBorder(tokens.rimOuter, lineWidth: 0.5)
                        .allowsHitTesting(false)
                }
                .shadow(
                    color: showsShadow ? Color.black.opacity(isDark ? 0.56 : 0.16) : .clear,
                    radius: showsShadow ? 30 : 0,
                    x: 0,
                    y: showsShadow ? 14 : 0
                )
        }
    }

    @ViewBuilder
    private func shellMaterial(tokens: EdgeSkinTokens) -> some View {
        let baseOpacity = reduceTransparency
            ? 1.0
            : min(max(tokens.baseTintOpacity, EdgeSkinSanitizer.baseTintOpacityRange.lowerBound), EdgeSkinSanitizer.baseTintOpacityRange.upperBound)
        let bottomOpacity = reduceTransparency ? 1.0 : min(0.99, baseOpacity + 0.015)

        ZStack {
            if !reduceTransparency {
                EdgeVisualEffectBacking(
                    material: tokens.material,
                    blendingMode: .behindWindow,
                    state: .active
                )
            }

            // Declarative architectural shell pigment driven by active skin.json v1 or curated mode
            LinearGradient(
                colors: [
                    tokens.shellTop.opacity(baseOpacity),
                    tokens.shellBottom.opacity(bottomOpacity),
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            // Whisper-quiet directional edge sheen along exposed free edge (keeps bezel throat matte)
            LinearGradient(
                colors: [
                    tokens.shellSheenTop,
                    tokens.shellSheenMid,
                    Color.clear,
                ],
                startPoint: orientation.washStartPoint,
                endPoint: orientation.washEndPoint
            )
        }
    }

    private func dockedRimStops(tokens: EdgeSkinTokens) -> [Gradient.Stop] {
        [
            .init(color: Color.clear, location: 0.0),
            .init(color: tokens.rimHighlightTop, location: 0.14),
            .init(color: tokens.rimHighlightMid, location: 0.50),
            .init(color: tokens.rimHighlightBottom, location: 0.86),
            .init(color: Color.clear, location: 1.0),
        ]
    }

    private func floatingRimStops(tokens: EdgeSkinTokens) -> [Gradient.Stop] {
        [
            .init(color: tokens.rimHighlightTop, location: 0.0),
            .init(color: tokens.rimHighlightMid, location: 0.38),
            .init(color: tokens.rimHighlightMid.opacity(0.65), location: 0.76),
            .init(color: tokens.rimHighlightBottom, location: 1.0),
        ]
    }
}

public extension View {
    func edgeGlassContainer(
        orientation: EdgeGlassOrientation = .floating,
        cornerRadius: CGFloat = EdgeArchitecturalMetrics.outerCornerRadius,
        flareHeight: CGFloat = EdgeArchitecturalMetrics.flareHeight,
        flareReach: CGFloat = EdgeArchitecturalMetrics.flareReach,
        showsShadow: Bool = true
    ) -> some View {
        modifier(
            EdgeGlassContainerModifier(
                orientation: orientation,
                cornerRadius: cornerRadius,
                flareHeight: flareHeight,
                flareReach: flareReach,
                showsShadow: showsShadow
            )
        )
    }

    func edgeGlassContainer(
        orientation: EdgeGlassOrientation = .floating,
        cornerRadius: CGFloat = EdgeArchitecturalMetrics.outerCornerRadius,
        flareRadius: CGFloat,
        showsShadow: Bool = true
    ) -> some View {
        modifier(
            EdgeGlassContainerModifier(
                orientation: orientation,
                cornerRadius: cornerRadius,
                flareRadius: flareRadius,
                showsShadow: showsShadow
            )
        )
    }
}

public struct EdgeGlassShell<Content: View>: View {
    public let orientation: EdgeGlassOrientation
    public let cornerRadius: CGFloat
    public let flareHeight: CGFloat
    public let flareReach: CGFloat
    public let showsShadow: Bool
    private let content: Content

    public var flareRadius: CGFloat { flareHeight }

    public init(
        orientation: EdgeGlassOrientation = .floating,
        cornerRadius: CGFloat = EdgeArchitecturalMetrics.outerCornerRadius,
        flareHeight: CGFloat = EdgeArchitecturalMetrics.flareHeight,
        flareReach: CGFloat = EdgeArchitecturalMetrics.flareReach,
        showsShadow: Bool = true,
        @ViewBuilder content: () -> Content
    ) {
        self.orientation = orientation
        self.cornerRadius = cornerRadius
        self.flareHeight = flareHeight
        self.flareReach = flareReach
        self.showsShadow = showsShadow
        self.content = content()
    }

    public init(
        orientation: EdgeGlassOrientation = .floating,
        cornerRadius: CGFloat = EdgeArchitecturalMetrics.outerCornerRadius,
        flareRadius: CGFloat,
        showsShadow: Bool = true,
        @ViewBuilder content: () -> Content
    ) {
        self.orientation = orientation
        self.cornerRadius = cornerRadius
        self.flareHeight = flareRadius
        self.flareReach = EdgeArchitecturalPathBuilder.proportionalReach(for: flareRadius)
        self.showsShadow = showsShadow
        self.content = content()
    }

    public var body: some View {
        content
            .edgeGlassContainer(
                orientation: orientation,
                cornerRadius: cornerRadius,
                flareHeight: flareHeight,
                flareReach: flareReach,
                showsShadow: showsShadow
            )
    }
}

// MARK: - Drag-to-Pin Drop Highlight Overlay

/// Reusable non-blocking drop feedback overlay for drag-to-pin interactions on any docked edge deck.
public struct EdgeDropHighlightOverlay: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin
    public let side: EdgeDockSide
    public let message: String?
    public let flareHeight: CGFloat
    public let flareReach: CGFloat
    public let cornerRadius: CGFloat

    public init(
        side: EdgeDockSide,
        message: String? = nil,
        flareHeight: CGFloat = EdgeArchitecturalMetrics.flareHeight,
        flareReach: CGFloat = EdgeArchitecturalMetrics.flareReach,
        cornerRadius: CGFloat = EdgeArchitecturalMetrics.outerCornerRadius
    ) {
        self.side = side
        self.message = message
        self.flareHeight = flareHeight
        self.flareReach = flareReach
        self.cornerRadius = cornerRadius
    }

    public var body: some View {
        let tokens = EdgeChromePalette.tokens(
            for: appearanceMode,
            activeSkin: activeSkin,
            colorScheme: colorScheme
        )
        let isDark = tokens.isDark
        let accent = tokens.accent
        let curveShape = EdgeArchitecturalCurveShape(
            side: side,
            flareHeight: flareHeight,
            flareReach: flareReach,
            outerCornerRadius: cornerRadius
        )
        let rimPath = EdgeArchitecturalRimPath(
            side: side,
            flareHeight: flareHeight,
            flareReach: flareReach,
            outerCornerRadius: cornerRadius,
            insetAmount: 1.1
        )
        let promptText = message ?? "松手即可固定到\(side.displayName)甲板"

        ZStack {
            curveShape
                .fill(
                    LinearGradient(
                        colors: [
                            accent.opacity(isDark ? 0.19 : 0.11),
                            tokens.accentSecondary.opacity(isDark ? 0.10 : 0.06),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )

            rimPath
                .stroke(
                    LinearGradient(
                        colors: [accent, tokens.accentSecondary, accent],
                        startPoint: side.isHorizontal ? .leading : .top,
                        endPoint: side.isHorizontal ? .trailing : .bottom
                    )
                    .opacity(isDark ? 0.92 : 0.84),
                    style: StrokeStyle(lineWidth: 2.0, lineCap: .butt, lineJoin: .round)
                )
                .mask {
                    EdgeBezelRimFeatherMask(
                        side: side,
                        flareHeight: flareHeight,
                        flareReach: flareReach
                    )
                }
                .shadow(color: accent.opacity(isDark ? 0.48 : 0.24), radius: 8, x: 0, y: 0)

            HStack(spacing: 8) {
                Text(Image(systemName: "plus.circle.fill"))
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(accent)

                Text(promptText)
                    .font(.system(size: 12.5, weight: .semibold))
                    .tracking(-0.15)
                    .foregroundStyle(tokens.primaryText)
                    .lineLimit(1)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background {
                Capsule(style: .continuous)
                    .fill(
                        isDark
                            ? tokens.shellBottom.opacity(0.95)
                            : Color.white.opacity(0.95)
                    )
                    .overlay {
                        Capsule(style: .continuous)
                            .strokeBorder(accent.opacity(isDark ? 0.50 : 0.34), lineWidth: 1.0)
                    }
                    .shadow(color: Color.black.opacity(isDark ? 0.52 : 0.16), radius: 16, x: 0, y: 6)
            }
            .padding(.vertical, side.isVertical ? flareHeight : 0)
            .padding(.horizontal, side.isHorizontal ? flareHeight : 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
    }
}

// MARK: - Concentric Elevated Card (30pt outer - 12pt pad = 18pt inner)

public struct EdgeGlassCard<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin
    public let cornerRadius: CGFloat
    public let padding: CGFloat
    public let fillHeight: Bool
    private let content: Content

    public init(
        cornerRadius: CGFloat = EdgeArchitecturalMetrics.innerCardCornerRadius,
        padding: CGFloat = 14,
        fillHeight: Bool = false,
        @ViewBuilder content: () -> Content
    ) {
        self.cornerRadius = cornerRadius
        self.padding = padding
        self.fillHeight = fillHeight
        self.content = content()
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let tokens = EdgeChromePalette.tokens(
            for: appearanceMode,
            activeSkin: activeSkin,
            colorScheme: colorScheme
        )
        let isDark = tokens.isDark

        content
            .padding(padding)
            .frame(
                maxWidth: .infinity,
                maxHeight: fillHeight ? .infinity : nil,
                alignment: fillHeight ? .topLeading : .leading
            )
            .background {
                shape.fill(
                    LinearGradient(
                        colors: [tokens.cardTop, tokens.cardBottom],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            }
            .overlay {
                shape
                    .strokeBorder(
                        LinearGradient(
                            colors: [tokens.cardStrokeTop, tokens.cardStrokeBottom],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.75
                    )
                    .allowsHitTesting(false)
            }
            .shadow(
                color: Color.black.opacity(isDark ? 0.28 : 0.05),
                radius: isDark ? 10 : 7,
                x: 0,
                y: isDark ? 4 : 2.5
            )
    }
}

// MARK: - Physical 1px Hairline Divider & Dual-Surface Section Container (v0.4.0)

/// Physical `1px` (`1.0 / displayScale`, `0.5pt` on Retina `@2x`) horizontal divider with
/// Roundtable contrast floor so `.hairline` (极简三线框) stays razor-crisp across all 12+ skins.
public struct EdgeDeckHairline: View {
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    public let horizontalInset: CGFloat

    public init(horizontalInset: CGFloat = 12) {
        self.horizontalInset = horizontalInset
    }

    public var body: some View {
        let tokens = EdgeChromePalette.tokens(
            for: appearanceMode,
            activeSkin: activeSkin,
            colorScheme: colorScheme
        )
        let pixelHeight = 1.0 / max(1.0, displayScale)

        Rectangle()
            .fill(tokens.effectiveHairline)
            .frame(height: pixelHeight)
            .padding(.horizontal, horizontalInset)
            .allowsHitTesting(false)
    }
}

/// Dual-surface section primitive:
/// - `.cards`: concentric rounded glass card (`EdgeGlassCard`)
/// - `.hairline`: strips inner card background, inner rounded border & shadow cleanly, rendering
///   sleek vertical breathing room separated by physical `1px` `EdgeDeckHairline` dividers and an
///   optional `2pt` left accent bar when focused or expanded.
public struct EdgeDeckSectionContainer<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin
    @Environment(\.edgeSurfaceStyle) private var surfaceStyle

    public let cornerRadius: CGFloat
    public let cardPadding: CGFloat
    public let hairlineHorizontalPadding: CGFloat
    public let hairlineVerticalPadding: CGFloat
    public let fillHeight: Bool
    public let isFocused: Bool
    public let isExpanded: Bool
    public let showTopDivider: Bool
    public let showBottomDivider: Bool
    public let dividerInset: CGFloat
    private let content: Content

    public init(
        cornerRadius: CGFloat = EdgeArchitecturalMetrics.innerCardCornerRadius,
        cardPadding: CGFloat = 14,
        hairlineHorizontalPadding: CGFloat = 12,
        hairlineVerticalPadding: CGFloat = 10,
        fillHeight: Bool = false,
        isFocused: Bool = false,
        isExpanded: Bool = false,
        showTopDivider: Bool = false,
        showBottomDivider: Bool = true,
        dividerInset: CGFloat = 12,
        @ViewBuilder content: () -> Content
    ) {
        self.cornerRadius = cornerRadius
        self.cardPadding = cardPadding
        self.hairlineHorizontalPadding = hairlineHorizontalPadding
        self.hairlineVerticalPadding = hairlineVerticalPadding
        self.fillHeight = fillHeight
        self.isFocused = isFocused
        self.isExpanded = isExpanded
        self.showTopDivider = showTopDivider
        self.showBottomDivider = showBottomDivider
        self.dividerInset = dividerInset
        self.content = content()
    }

    public var body: some View {
        switch surfaceStyle {
        case .cards:
            EdgeGlassCard(
                cornerRadius: cornerRadius,
                padding: cardPadding,
                fillHeight: fillHeight
            ) {
                content
            }

        case .hairline:
            let tokens = EdgeChromePalette.tokens(
                for: appearanceMode,
                activeSkin: activeSkin,
                colorScheme: colorScheme
            )
            let showAccentBar = isFocused || isExpanded

            VStack(spacing: 0) {
                if showTopDivider {
                    EdgeDeckHairline(horizontalInset: dividerInset)
                }

                content
                    .padding(.horizontal, hairlineHorizontalPadding)
                    .padding(.vertical, hairlineVerticalPadding)
                    .frame(
                        maxWidth: .infinity,
                        maxHeight: fillHeight ? .infinity : nil,
                        alignment: fillHeight ? .topLeading : .leading
                    )
                    .overlay(alignment: .leading) {
                        if showAccentBar {
                            RoundedRectangle(cornerRadius: 1, style: .continuous)
                                .fill(tokens.accent)
                                .frame(width: 2)
                                .padding(.vertical, 6)
                                .padding(.leading, 2)
                                .allowsHitTesting(false)
                        }
                    }

                if showBottomDivider {
                    EdgeDeckHairline(horizontalInset: dividerInset)
                }
            }
        }
    }
}

// MARK: - Sculptural Luminous Metric Ring

public struct EdgeMetricRing: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin
    public let title: String
    public let valueText: String
    public let subtitle: String?
    public let progress: Double
    public let tint: Color
    public let gradientColors: [Color]?
    public let size: CGFloat

    @State private var isHovered = false

    public init(
        title: String,
        valueText: String,
        subtitle: String? = nil,
        progress: Double,
        tint: Color,
        gradientColors: [Color]? = nil,
        size: CGFloat = 52
    ) {
        self.title = title
        self.valueText = valueText
        self.subtitle = subtitle
        self.progress = progress
        self.tint = tint
        self.gradientColors = gradientColors
        self.size = size
    }

    public var body: some View {
        let clamped = min(max(progress, 0), 1)
        let tokens = EdgeChromePalette.tokens(
            for: appearanceMode,
            activeSkin: activeSkin,
            colorScheme: colorScheme
        )
        let isDark = tokens.isDark
        let ringWidth: CGFloat = 4.5
        let stops = resolvedGradientColors(isDark: isDark)

        VStack(spacing: 6) {
            ZStack {
                // Refined circular track groove
                Circle()
                    .stroke(
                        isDark ? tokens.hairline.opacity(1.1) : Color(red: 0.043, green: 0.043, blue: 0.063).opacity(0.075),
                        lineWidth: ringWidth
                    )

                Circle()
                    .stroke(
                        isDark ? Color.black.opacity(0.42) : Color.white.opacity(0.85),
                        lineWidth: 0.6
                    )
                    .padding(ringWidth * 0.48)

                // Luminous multi-stop active progress arc
                Circle()
                    .trim(from: 0, to: max(clamped, 0.03))
                    .stroke(
                        AngularGradient(
                            gradient: Gradient(colors: stops),
                            center: .center,
                            startAngle: .degrees(0),
                            endAngle: .degrees(360)
                        ),
                        style: StrokeStyle(lineWidth: ringWidth, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
                    .shadow(
                        color: (stops.last ?? tint).opacity(isDark ? (isHovered ? 0.55 : 0.40) : 0.22),
                        radius: isHovered ? 5.5 : 3.5,
                        x: 0,
                        y: 0
                    )

                Text(valueText)
                    .font(.system(size: size >= 52 ? 12.5 : 11.5, weight: .semibold, design: .rounded))
                    .tracking(-0.3)
                    .monospacedDigit()
                    .foregroundStyle(tokens.primaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .frame(width: size, height: size)
            .scaleEffect(isHovered ? 1.035 : 1.0)
            .animation(.spring(response: 0.28, dampingFraction: 1.0), value: isHovered)

            VStack(spacing: 1.5) {
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .tracking(-0.1)
                    .foregroundStyle(tokens.primaryText)
                    .lineLimit(1)

                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 10, weight: .regular))
                        .monospacedDigit()
                        .foregroundStyle(tokens.secondaryText)
                        .lineLimit(1)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
    }

    private func resolvedGradientColors(isDark: Bool) -> [Color] {
        if let gradientColors, gradientColors.count >= 2 {
            return gradientColors
        }
        return [
            tint.opacity(isDark ? 0.78 : 0.80),
            tint,
            tint.opacity(isDark ? 0.96 : 0.90),
        ]
    }
}

// MARK: - Clean Borderless & Sculptural Dock Interactive Styles

public struct EdgeIconButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin
    public let isActive: Bool
    public let size: CGFloat

    public init(isActive: Bool = false, size: CGFloat = 26) {
        self.isActive = isActive
        self.size = size
    }

    public func makeBody(configuration: Configuration) -> some View {
        EdgeIconButtonBody(
            configuration: configuration,
            isActive: isActive,
            size: size,
            tokens: EdgeChromePalette.tokens(
                for: appearanceMode,
                activeSkin: activeSkin,
                colorScheme: colorScheme
            )
        )
    }
}

private struct EdgeIconButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let isActive: Bool
    let size: CGFloat
    let tokens: EdgeSkinTokens
    @State private var isHovered = false

    var body: some View {
        let accent = tokens.accent
        configuration.label
            .symbolRenderingMode(.monochrome)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(
                isActive
                    ? accent
                    : (isHovered ? tokens.primaryText : tokens.secondaryText)
            )
            .frame(width: size, height: size)
            .background {
                Circle()
                    .fill(backgroundColor(accent: accent))
            }
            .scaleEffect(configuration.isPressed ? 0.93 : 1.0)
            .animation(.spring(response: 0.22, dampingFraction: 1.0), value: configuration.isPressed)
            .onHover { isHovered = $0 }
    }

    private func backgroundColor(accent: Color) -> Color {
        if isActive {
            return accent.opacity(tokens.isDark ? 0.20 : 0.13)
        }
        if configuration.isPressed {
            return tokens.hoverSurface
        }
        if isHovered {
            return tokens.subtleSurface
        }
        return .clear
    }
}

public struct EdgeTextActionButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin
    public let prominent: Bool
    public let destructive: Bool

    public init(prominent: Bool = false, destructive: Bool = false) {
        self.prominent = prominent
        self.destructive = destructive
    }

    public func makeBody(configuration: Configuration) -> some View {
        EdgeTextActionButtonBody(
            configuration: configuration,
            prominent: prominent,
            destructive: destructive,
            tokens: EdgeChromePalette.tokens(
                for: appearanceMode,
                activeSkin: activeSkin,
                colorScheme: colorScheme
            )
        )
    }
}

private struct EdgeTextActionButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let prominent: Bool
    let destructive: Bool
    let tokens: EdgeSkinTokens
    @State private var isHovered = false

    var body: some View {
        let accent = tokens.accent
        let danger = EdgeChromePalette.toneColor("error", for: tokens)
        let fg: Color = {
            if destructive { return danger }
            if prominent { return accent }
            return isHovered ? tokens.primaryText : tokens.secondaryText
        }()

        let bg: Color = {
            if prominent {
                return accent.opacity(
                    configuration.isPressed ? 0.24 : (isHovered ? 0.19 : (tokens.isDark ? 0.14 : 0.10))
                )
            }
            if destructive && (isHovered || configuration.isPressed) {
                return danger.opacity(0.14)
            }
            if configuration.isPressed {
                return tokens.hoverSurface
            }
            if isHovered {
                return tokens.subtleSurface
            }
            return .clear
        }()

        configuration.label
            .font(.system(size: 11.5, weight: prominent ? .semibold : .medium))
            .foregroundStyle(fg)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Capsule(style: .continuous).fill(bg))
            .scaleEffect(configuration.isPressed ? 0.96 : 1.0)
            .animation(.spring(response: 0.22, dampingFraction: 1.0), value: configuration.isPressed)
            .onHover { isHovered = $0 }
    }
}

/// Sculptural 34pt circular dock control (left Customize / right New Extension in the Swivora-inspired bottom dock).
public struct EdgeDockCircleButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin
    public let isActive: Bool
    public let size: CGFloat

    public init(isActive: Bool = false, size: CGFloat = 34) {
        self.isActive = isActive
        self.size = size
    }

    public func makeBody(configuration: Configuration) -> some View {
        EdgeDockCircleBody(
            configuration: configuration,
            isActive: isActive,
            size: size,
            tokens: EdgeChromePalette.tokens(
                for: appearanceMode,
                activeSkin: activeSkin,
                colorScheme: colorScheme
            )
        )
    }
}

private struct EdgeDockCircleBody: View {
    let configuration: ButtonStyle.Configuration
    let isActive: Bool
    let size: CGFloat
    let tokens: EdgeSkinTokens
    @State private var isHovered = false

    var body: some View {
        let accent = tokens.accent
        configuration.label
            .symbolRenderingMode(.monochrome)
            .font(.system(size: 13.5, weight: .medium))
            .foregroundStyle(
                isActive
                    ? accent
                    : (isHovered ? tokens.primaryText : tokens.secondaryText)
            )
            .frame(width: size, height: size)
            .background {
                Circle()
                    .fill(
                        isActive
                            ? accent.opacity(tokens.isDark ? 0.22 : 0.14)
                            : (isHovered ? tokens.hoverSurface : tokens.dockControlFill)
                    )
            }
            .overlay {
                Circle()
                    .strokeBorder(
                        isActive ? accent.opacity(0.45) : tokens.dockControlBorder,
                        lineWidth: 0.75
                    )
                    .allowsHitTesting(false)
            }
            .scaleEffect(configuration.isPressed ? 0.93 : 1.0)
            .animation(.spring(response: 0.22, dampingFraction: 1.0), value: configuration.isPressed)
            .onHover { isHovered = $0 }
    }
}

/// Sculptural center capsule pill for the bottom 3-control dock bar.
public struct EdgeDockPillButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        EdgeDockPillBody(
            configuration: configuration,
            tokens: EdgeChromePalette.tokens(
                for: appearanceMode,
                activeSkin: activeSkin,
                colorScheme: colorScheme
            )
        )
    }
}

private struct EdgeDockPillBody: View {
    let configuration: ButtonStyle.Configuration
    let tokens: EdgeSkinTokens
    @State private var isHovered = false

    var body: some View {
        configuration.label
            .symbolRenderingMode(.monochrome)
            .font(.system(size: 12, weight: .medium))
            .tracking(-0.1)
            .foregroundStyle(
                isHovered
                    ? tokens.primaryText
                    : tokens.primaryText.opacity(0.88)
            )
            .padding(.horizontal, 18)
            .frame(height: 34)
            .background {
                Capsule(style: .continuous)
                    .fill(isHovered ? tokens.hoverSurface : tokens.dockControlFill)
            }
            .overlay {
                Capsule(style: .continuous)
                    .strokeBorder(tokens.dockControlBorder, lineWidth: 0.75)
                    .allowsHitTesting(false)
            }
            .scaleEffect(configuration.isPressed ? 0.96 : 1.0)
            .animation(.spring(response: 0.22, dampingFraction: 1.0), value: configuration.isPressed)
            .onHover { isHovered = $0 }
    }
}

// MARK: - Architectural Skin Swatch Picker (Zero Accordions, Zero Nested Borders)

/// Reusable 2-column architectural skin selector shared by Right Deck Customize & Left Dock Settings.
public struct EdgeSkinPickerView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin
    @Binding public var selection: EdgeAppearanceMode
    public let accessibilityPrefix: String

    private static let gridColumns: [GridItem] = [
        GridItem(.flexible(), spacing: 6),
        GridItem(.flexible(), spacing: 6),
    ]

    public init(
        selection: Binding<EdgeAppearanceMode>,
        accessibilityPrefix: String = "edgedeck.appearance"
    ) {
        self._selection = selection
        self.accessibilityPrefix = accessibilityPrefix
    }

    public var body: some View {
        let tokens = EdgeChromePalette.tokens(
            for: appearanceMode,
            activeSkin: activeSkin,
            colorScheme: colorScheme
        )
        let explicitSkins = EdgeAppearanceMode.orderedForPicker.filter { $0 != .system }

        VStack(spacing: 6) {
            LazyVGrid(columns: Self.gridColumns, spacing: 6) {
                ForEach(explicitSkins) { mode in
                    skinPill(for: mode, tokens: tokens, showSubtitle: false)
                }
            }

            skinPill(for: .system, tokens: tokens, showSubtitle: true)
        }
    }

    private func skinPill(
        for mode: EdgeAppearanceMode,
        tokens: EdgeSkinTokens,
        showSubtitle: Bool
    ) -> some View {
        let isSelected = selection == mode
        let skinAccent = EdgeChromePalette.color(hex: mode.swatchAccentHex)

        return Button {
            selection = mode
        } label: {
            HStack(spacing: 7) {
                EdgeSkinSwatchDot(mode: mode, isSelected: isSelected)

                VStack(alignment: .leading, spacing: 1) {
                    Text(mode.displayName)
                        .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? tokens.primaryText : tokens.secondaryText)
                        .lineLimit(1)

                    if showSubtitle {
                        Text(mode.subtitle)
                            .font(.system(size: 9.5))
                            .foregroundStyle(tokens.tertiaryText)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 2)

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(skinAccent)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, showSubtitle ? 7 : 7.5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(
                        isSelected
                            ? skinAccent.opacity(tokens.isDark ? 0.20 : 0.14)
                            : tokens.subtleSurface
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .help("\(mode.displayName) · \(mode.subtitle)")
        .accessibilityIdentifier("\(accessibilityPrefix).\(mode.rawValue)")
    }
}

private struct EdgeSkinSwatchDot: View {
    let mode: EdgeAppearanceMode
    let isSelected: Bool

    var body: some View {
        let surface = EdgeChromePalette.color(hex: mode.swatchSurfaceHex)
        let accent = EdgeChromePalette.color(hex: mode.swatchAccentHex)

        ZStack {
            if mode == .system {
                HStack(spacing: 0) {
                    EdgeChromePalette.color(hex: 0x06060A)
                    EdgeChromePalette.color(hex: 0xF5F6FA)
                }
                .clipShape(Circle())
            } else {
                Circle()
                    .fill(surface)
                Circle()
                    .fill(accent)
                    .frame(width: 7, height: 7)
                    .offset(x: 2.5, y: 2.5)
            }
        }
        .frame(width: 16, height: 16)
        .clipShape(Circle())
        .overlay(
            Circle()
                .strokeBorder(
                    isSelected
                        ? accent.opacity(0.95)
                        : (mode == .porcelain ? Color.black.opacity(0.18) : Color.white.opacity(0.24)),
                    lineWidth: isSelected ? 1.4 : 0.75
                )
        )
    }
}

public extension View {
    /// Applies a soft scroll-edge alpha fade at the bottom so scrolling content dissolves
    /// gracefully instead of slicing text glyphs hard against adjacent chrome.
    func edgeScrollBottomFade(height: CGFloat = 16) -> some View {
        mask {
            VStack(spacing: 0) {
                Color.black
                LinearGradient(
                    colors: [Color.black, Color.black.opacity(0.0)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: height)
            }
        }
    }
}
