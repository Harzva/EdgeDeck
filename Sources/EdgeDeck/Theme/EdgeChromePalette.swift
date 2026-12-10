import AppKit
import EdgeDeckCore
import SwiftUI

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
public struct EdgeSkinTokens: @unchecked Sendable {
    public let resolvedSkin: EdgeAppearanceMode
    public let skinID: String
    public let isDark: Bool
    public let hasBackgroundImage: Bool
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
        hasBackgroundImage: Bool = false,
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
        self.hasBackgroundImage = hasBackgroundImage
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

        let hasBackground = clean.hasBackgroundImage
        let cardTopOpacity = hasBackground ? (isDark ? 0.54 : 0.64) : (isDark ? 0.94 : 0.92)
        let cardBottomOpacity = hasBackground ? (isDark ? 0.60 : 0.58) : (isDark ? 0.96 : 0.86)
        let pillFillOpacity = hasBackground ? (isDark ? 0.68 : 0.78) : (isDark ? 0.96 : 0.92)
        let dockControlFillOpacity = hasBackground ? (isDark ? 0.64 : 0.76) : (isDark ? 0.94 : 0.90)

        return EdgeSkinTokens(
            resolvedSkin: resolvedLegacy,
            skinID: clean.id,
            isDark: isDark,
            hasBackgroundImage: hasBackground,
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
            cardTop: color(rgb: surfaceRGB, opacity: cardTopOpacity),
            cardBottom: color(rgb: cardBottomRGB, opacity: cardBottomOpacity),
            cardStrokeTop: hasBackground
                ? (isDark
                    ? color(rgb: strokeTintRGB, opacity: min(0.32, max(0.14, hairlineOpacity * 1.45)))
                    : Color.white.opacity(0.95))
                : (isDark
                    ? color(rgb: strokeTintRGB, opacity: min(0.24, max(0.085, hairlineOpacity * 1.15)))
                    : Color.white.opacity(0.92)),
            cardStrokeBottom: isDark
                ? color(rgb: accentRGB, opacity: min(0.12, max(0.04, hairlineOpacity * 0.50)))
                : color(rgb: primaryTextRGB, opacity: min(0.12, max(0.055, hairlineOpacity * 0.85))),
            pillFill: color(rgb: elevatedRGB, opacity: pillFillOpacity),
            pillBorder: isDark
                ? color(rgb: strokeTintRGB, opacity: min(0.28, max(0.12, hairlineOpacity * 1.35)))
                : color(rgb: primaryTextRGB, opacity: min(0.18, max(0.09, hairlineOpacity * 1.25))),
            inactivePillFill: isDark
                ? color(rgb: elevatedRGB, opacity: hasBackground ? 0.58 : 0.94)
                : color(rgb: primaryTextRGB, opacity: hasBackground ? 0.085 : 0.065),
            activePillFill: isDark
                ? color(rgb: blend(primaryTextRGB, with: whiteRGB, fraction: 0.65))
                : color(rgb: primaryTextRGB),
            activePillText: isDark
                ? color(rgb: baseRGB)
                : color(rgb: surfaceRGB),
            dockControlFill: color(rgb: elevatedRGB, opacity: dockControlFillOpacity),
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

    /// Resolves readability scrim colors for a skin background image, preferring explicit `scrimHex`
    /// and falling back to the skin's shell top/bottom pigments.
    public static func backgroundScrimColors(
        for background: EdgeSkinBackground,
        tokens: EdgeSkinTokens
    ) -> (top: Color, bottom: Color) {
        if let rawHex = background.scrimHex,
           let rgb = EdgeSkinSanitizer.parseHex(rawHex) {
            let scrimColor = color(rgb: rgb)
            return (scrimColor, scrimColor)
        }
        return (tokens.shellTop, tokens.shellBottom)
    }

    /// Maps a declarative `EdgeSkinBackgroundAlignment` to a SwiftUI `Alignment`.
    public static func swiftUIAlignment(for alignment: EdgeSkinBackgroundAlignment) -> Alignment {
        switch alignment {
        case .center: return .center
        case .top: return .top
        case .bottom: return .bottom
        case .leading: return .leading
        case .trailing: return .trailing
        case .topLeading: return .topLeading
        case .topTrailing: return .topTrailing
        case .bottomLeading: return .bottomLeading
        case .bottomTrailing: return .bottomTrailing
        }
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
