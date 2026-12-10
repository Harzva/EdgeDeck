import AppKit
import EdgeDeckCore
import SwiftUI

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
    @ObservedObject private var preferences = EdgeDeckPreferences.shared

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
        let defaultPanelOpacity = min(
            max(tokens.baseTintOpacity, EdgeSkinSanitizer.baseTintOpacityRange.lowerBound),
            EdgeSkinSanitizer.baseTintOpacityRange.upperBound
        )
        let baseOpacity = reduceTransparency
            ? 1.0
            : preferences.effectiveSkinPanelOpacity(defaultOpacity: defaultPanelOpacity)
        let bottomOpacity = reduceTransparency ? 1.0 : min(0.99, baseOpacity + 0.015)
        let intensity = preferences.effectiveSkinBackgroundIntensity
        let resolvedBackground: (spec: EdgeSkinBackground, image: NSImage)? = {
            guard !reduceTransparency,
                  intensity > 0.005,
                  let skin = activeSkin,
                  let bg = skin.background,
                  let img = EdgeSkinBackgroundCache.shared.backgroundImage(for: skin) else {
                return nil
            }
            return (bg, img)
        }()

        ZStack {
            if !reduceTransparency {
                EdgeVisualEffectBacking(
                    material: tokens.material,
                    blendingMode: .behindWindow,
                    state: .active
                )
            }

            if let bg = resolvedBackground {
                let scrim = EdgeChromePalette.backgroundScrimColors(for: bg.spec, tokens: tokens)
                let scrimOpacity = min(
                    max(bg.spec.scrimOpacity, EdgeSkinBackground.scrimOpacityRange.lowerBound),
                    EdgeSkinBackground.scrimOpacityRange.upperBound
                )
                // Scale panel & scrim cleanly with both baseOpacity and intensity so dragging
                // glass opacity down to 40% creates airy frosted glass and lowering wallpaper
                // opacity toward 0% fades smoothly with zero pop at 0%.
                let panelScale = min(1.15, max(0.35, baseOpacity / max(0.40, defaultPanelOpacity)))
                let glassAttenuation = baseOpacity < defaultPanelOpacity
                    ? max(0.42, baseOpacity / max(0.45, defaultPanelOpacity))
                    : 1.0
                let intensityScrimFade = min(1.0, intensity / 0.35)
                let vividScrimEase = max(0.75, min(1.15, 2.0 - intensity))
                let scrimScale = panelScale * intensityScrimFade * vividScrimEase
                let topScrimOpacity = min(0.80, scrimOpacity * 0.90 * scrimScale)
                let upperListScrimOpacity = min(0.56, scrimOpacity * 0.58 * scrimScale)
                let torsoScrimOpacity = min(0.30, scrimOpacity * 0.22 * scrimScale)
                let heroScrimOpacity = min(0.18, scrimOpacity * 0.12 * scrimScale)

                // Soft matte foundation underneath wallpaper art scaled by effective panel opacity.
                LinearGradient(
                    colors: [
                        tokens.shellTop.opacity(min(0.96, baseOpacity)),
                        tokens.shellBottom.opacity(min(0.98, bottomOpacity)),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )

                skinBackgroundImageLayer(
                    image: bg.image,
                    spec: bg.spec,
                    intensity: intensity,
                    glassAttenuation: glassAttenuation
                )

                // Adaptive 4-stop readability scrim: crisp header & search at top, readable upper list,
                // and wide-open hero focal zone below so character & scene artwork shines vividly.
                LinearGradient(
                    stops: [
                        .init(color: scrim.top.opacity(topScrimOpacity), location: 0.00),
                        .init(color: scrim.top.opacity(upperListScrimOpacity), location: 0.38),
                        .init(color: scrim.bottom.opacity(torsoScrimOpacity), location: 0.66),
                        .init(color: scrim.bottom.opacity(heroScrimOpacity), location: 1.00),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            } else {
                // Declarative architectural shell pigment driven by active skin.json v1 or curated mode
                LinearGradient(
                    colors: [
                        tokens.shellTop.opacity(baseOpacity),
                        tokens.shellBottom.opacity(bottomOpacity),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }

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

    @ViewBuilder
    private func skinBackgroundImageLayer(
        image: NSImage,
        spec: EdgeSkinBackground,
        intensity: Double,
        glassAttenuation: Double
    ) -> some View {
        let clampedSpecOpacity = min(
            max(spec.opacity, EdgeSkinBackground.opacityRange.lowerBound),
            EdgeSkinBackground.opacityRange.upperBound
        )
        let effectiveImageOpacity = min(0.98, max(0.0, clampedSpecOpacity * intensity)) * glassAttenuation
        let clampedBlur = min(
            max(spec.blurRadius, EdgeSkinBackground.blurRadiusRange.lowerBound),
            EdgeSkinBackground.blurRadiusRange.upperBound
        )
        let effectiveAlignment: Alignment = {
            switch spec.contentMode {
            case .top:
                return .top
            case .bottom:
                return .bottom
            case .fill, .fit:
                return EdgeChromePalette.swiftUIAlignment(for: spec.alignment)
            }
        }()
        let aspectMode: ContentMode = spec.contentMode == .fit ? .fit : .fill

        GeometryReader { proxy in
            let styledImage = Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: aspectMode)
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: effectiveAlignment)
                .opacity(effectiveImageOpacity)

            if clampedBlur > 0.5 {
                styledImage
                    .blur(radius: clampedBlur)
                    .clipped()
            } else {
                styledImage
                    .clipped()
            }
        }
        .clipped()
        .allowsHitTesting(false)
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
