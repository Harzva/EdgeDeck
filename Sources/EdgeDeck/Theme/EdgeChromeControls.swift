import EdgeDeckCore
import SwiftUI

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
