import AppKit
import EdgeDeckCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Live In-Memory Skin Studio Draft (Zero Disk Churn While Tweaking)

/// In-memory editable skin draft backed by `ObservableObject`/`@Published` (macOS 13+ compatible).
/// Never touches disk while sliders or hex fields change; disk persistence happens only on explicit Save/Export.
@MainActor
public final class EdgeSkinDraft: ObservableObject {
    @Published public var name: String
    @Published public var subtitle: String
    @Published public var isDark: Bool
    @Published public var baseHex: String
    @Published public var accentHex: String
    @Published public var accentSecondaryHex: String
    @Published public var baseTintOpacity: Double
    @Published public var bulgeIntensity: Double
    @Published public var bulgeSpread: Double
    @Published public var glowOpacity: Double
    @Published public var materialStyle: EdgeSkinMaterialStyle
    @Published public var surfaceStyle: EdgeSurfaceStyle

    public init(from skin: EdgeSkinDefinition = EdgeSkinPresets.obsidian) {
        let clean = EdgeSkinSanitizer.sanitize(skin)
        self.name = clean.isBuiltIn ? "\(clean.name) 定制" : clean.name
        self.subtitle = clean.subtitle.isEmpty ? "实时皮肤工坊定制" : clean.subtitle
        self.isDark = clean.isDark
        self.baseHex = clean.palette.baseHex
        self.accentHex = clean.palette.accentHex
        self.accentSecondaryHex = clean.palette.accentSecondaryHex
        self.baseTintOpacity = clean.material.baseTintOpacity
        self.bulgeIntensity = clean.liquid.bulgeIntensity
        self.bulgeSpread = clean.liquid.bulgeSpread
        self.glowOpacity = clean.liquid.glowOpacity
        self.materialStyle = clean.material.style
        self.surfaceStyle = clean.material.resolvedSurfaceStyle
    }

    public func load(from skin: EdgeSkinDefinition) {
        let clean = EdgeSkinSanitizer.sanitize(skin)
        name = clean.isBuiltIn ? "\(clean.name) 定制" : clean.name
        subtitle = clean.subtitle.isEmpty ? "实时皮肤工坊定制" : clean.subtitle
        isDark = clean.isDark
        baseHex = clean.palette.baseHex
        accentHex = clean.palette.accentHex
        accentSecondaryHex = clean.palette.accentSecondaryHex
        baseTintOpacity = clean.material.baseTintOpacity
        bulgeIntensity = clean.liquid.bulgeIntensity
        bulgeSpread = clean.liquid.bulgeSpread
        glowOpacity = clean.liquid.glowOpacity
        materialStyle = clean.material.style
        surfaceStyle = clean.material.resolvedSurfaceStyle
    }

    public func applyBasePreset(hex: String, isDark suggestedDark: Bool) {
        baseHex = hex
        isDark = suggestedDark
    }

    public func applyAccentPreset(primary: String, secondary: String) {
        accentHex = primary
        accentSecondaryHex = secondary
    }

    /// Builds a sanitized `EdgeSkinDefinition` entirely in memory with derived surface/elevated/text layers.
    public func sanitizeResult(id: String = "draft-preview") -> EdgeSkinSanitizeResult {
        let fallbackBase = isDark ? "#06060A" : "#F5F6FA"
        let baseRGB = EdgeSkinSanitizer.parseHex(baseHex)
            ?? EdgeSkinSanitizer.parseHex(fallbackBase)
            ?? EdgeSkinRGB(r: 0.024, g: 0.024, b: 0.039)
        let accentRGB = EdgeSkinSanitizer.parseHex(accentHex)
            ?? EdgeSkinRGB(r: 0.431, g: 0.608, b: 1.0)
        let secondaryRGB = EdgeSkinSanitizer.parseHex(accentSecondaryHex)
            ?? Self.deriveSecondaryAccent(from: accentRGB)

        let surfaceHex = Self.deriveSurfaceHex(from: baseRGB, isDark: isDark)
        let elevatedHex = Self.deriveElevatedHex(from: baseRGB, isDark: isDark)
        let primaryTextHex = isDark ? "#F7F7FA" : "#111116"
        let secondaryTextHex = isDark ? "#9E9FAD" : "#52525E"
        let rimOpacity = isDark ? min(0.36, 0.11 + glowOpacity * 0.24) : 0.72
        let hairlineOpacity = isDark ? min(0.20, 0.085 + glowOpacity * 0.09) : 0.095

        let raw = EdgeSkinDefinition(
            schemaVersion: EdgeSkinDefinition.currentSchemaVersion,
            id: id,
            name: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "自定义皮肤" : name,
            subtitle: subtitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "实时皮肤工坊定制" : subtitle,
            author: "Custom",
            isDark: isDark,
            palette: EdgeSkinPalette(
                baseHex: baseHex,
                surfaceHex: surfaceHex,
                elevatedHex: elevatedHex,
                accentHex: accentHex,
                accentSecondaryHex: secondaryRGB.hexString,
                primaryTextHex: primaryTextHex,
                secondaryTextHex: secondaryTextHex
            ),
            material: EdgeSkinMaterial(
                style: materialStyle,
                baseTintOpacity: baseTintOpacity,
                rimOpacity: rimOpacity,
                hairlineOpacity: hairlineOpacity,
                surfaceStyle: surfaceStyle
            ),
            liquid: EdgeSkinLiquid(
                bulgeIntensity: bulgeIntensity,
                bulgeSpread: bulgeSpread,
                glowOpacity: glowOpacity
            ),
            isBuiltIn: false
        )
        return EdgeSkinSanitizer.sanitizeWithDiagnostics(raw)
    }

    public var sanitizedPreview: EdgeSkinDefinition {
        sanitizeResult().skin
    }

    public var contrastRatio: Double {
        let preview = sanitizedPreview
        return EdgeSkinSanitizer.contrastRatio(
            hex1: preview.palette.primaryTextHex,
            hex2: preview.palette.baseHex
        )
    }

    public var contrastStatusText: String {
        let ratio = contrastRatio
        let grade: String
        if ratio >= 7.0 {
            grade = "极佳可读"
        } else if ratio >= 4.5 {
            grade = "清晰可读"
        } else {
            grade = "已安全保底"
        }
        return String(format: "对比度 %.1f:1 · %@", ratio, grade)
    }

    private static func deriveSurfaceHex(from base: EdgeSkinRGB, isDark: Bool) -> String {
        if isDark {
            return EdgeSkinRGB(
                r: min(1.0, base.r + 0.055),
                g: min(1.0, base.g + 0.055),
                b: min(1.0, base.b + 0.068)
            ).hexString
        }
        return EdgeSkinRGB(
            r: min(1.0, base.r + 0.04),
            g: min(1.0, base.g + 0.04),
            b: min(1.0, base.b + 0.04)
        ).hexString
    }

    private static func deriveElevatedHex(from base: EdgeSkinRGB, isDark: Bool) -> String {
        if isDark {
            return EdgeSkinRGB(
                r: min(1.0, base.r + 0.095),
                g: min(1.0, base.g + 0.095),
                b: min(1.0, base.b + 0.115)
            ).hexString
        }
        return EdgeSkinRGB(
            r: max(0.0, base.r - 0.045),
            g: max(0.0, base.g - 0.045),
            b: max(0.0, base.b - 0.040)
        ).hexString
    }

    private static func deriveSecondaryAccent(from accent: EdgeSkinRGB) -> EdgeSkinRGB {
        EdgeSkinRGB(
            r: min(1.0, accent.r * 0.78 + 0.22),
            g: min(1.0, accent.g * 0.72 + 0.16),
            b: min(1.0, accent.b * 0.90 + 0.12)
        )
    }
}

// MARK: - Skin Marketplace + Live Skin Studio

/// Zero-accordion, zero-nested-bordered-banner Skin Marketplace & Live In-Memory Skin Studio.
public struct EdgeSkinMarketplaceView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var envActiveSkin

    @ObservedObject public var preferences: EdgeDeckPreferences
    @ObservedObject public var skinStore: EdgeSkinStore
    public let onAskAgentForSkin: (@MainActor () -> Void)?
    public let onSkinApplied: (@MainActor (EdgeSkinDefinition) -> Void)?

    @StateObject private var draft: EdgeSkinDraft
    @State private var statusMessage: String?
    @State private var isStatusError: Bool = false

    private static let galleryColumns: [GridItem] = [
        GridItem(.flexible(), spacing: 8),
        GridItem(.flexible(), spacing: 8),
    ]

    private static let basePresets: [(name: String, hex: String, isDark: Bool)] = [
        ("曜石黑", "#06060A", true),
        ("午夜蓝", "#081020", true),
        ("赛博紫", "#090714", true),
        ("深林墨", "#0D1410", true),
        ("熔岩铜", "#180F0C", true),
        ("素瓷白", "#F5F6FA", false),
        ("极光冰", "#EDF5FA", false),
        ("暖纸墨", "#F4EFE4", false),
    ]

    private static let accentPresets: [(name: String, primary: String, secondary: String)] = [
        ("曜石蓝", "#6E9BFF", "#9B7BFF"),
        ("电光青", "#00F0FF", "#FF3D9A"),
        ("松石绿", "#34D399", "#5EEAD4"),
        ("极光紫", "#B27CFF", "#E08BFF"),
        ("日落铜", "#F59E56", "#F06470"),
        ("霓虹品", "#FF3D9A", "#9B5CFF"),
        ("皇家蓝", "#3B5BFF", "#6F7EFF"),
        ("终端绿", "#2D6A4F", "#B45309"),
    ]

    private static let studioMaterials: [(style: EdgeSkinMaterialStyle, label: String)] = [
        (.hudWindow, "深邃 HUD"),
        (.sidebar, "侧栏磨砂"),
        (.popover, "通透气泡"),
    ]

    @MainActor
    public init(
        preferences: EdgeDeckPreferences = .shared,
        skinStore: EdgeSkinStore = .shared,
        onAskAgentForSkin: (@MainActor () -> Void)? = nil,
        onSkinApplied: (@MainActor (EdgeSkinDefinition) -> Void)? = nil
    ) {
        self.preferences = preferences
        self.skinStore = skinStore
        self.onAskAgentForSkin = onAskAgentForSkin
        self.onSkinApplied = onSkinApplied
        let initialSkin = skinStore.activeSkin
        self._draft = StateObject(wrappedValue: EdgeSkinDraft(from: initialSkin))
    }

    private var resolvedTokens: EdgeChromeTokens {
        EdgeChromePalette.tokens(
            for: appearanceMode,
            activeSkin: envActiveSkin ?? skinStore.activeSkin,
            colorScheme: colorScheme
        )
    }

    public var body: some View {
        let tokens = resolvedTokens

        GeometryReader { proxy in
            if proxy.size.width >= 820 {
                HStack(alignment: .top, spacing: 14) {
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 12) {
                            surfaceStyleOverrideCard(tokens: tokens)
                            venomToggleCard(tokens: tokens)
                            statusBannerIfNeeded(tokens: tokens)
                            skinGallerySection(tokens: tokens)
                            loadErrorsNoticeIfNeeded(tokens: tokens)
                        }
                        .padding(.horizontal, 4)
                        .padding(.vertical, 4)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 12) {
                            liveSkinStudioCard(tokens: tokens)
                        }
                        .padding(.horizontal, 4)
                        .padding(.vertical, 4)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 14) {
                        surfaceStyleOverrideCard(tokens: tokens)
                        venomToggleCard(tokens: tokens)
                        statusBannerIfNeeded(tokens: tokens)
                        skinGallerySection(tokens: tokens)
                        liveSkinStudioCard(tokens: tokens)
                        loadErrorsNoticeIfNeeded(tokens: tokens)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                }
            }
        }
    }

    // MARK: - 0. Dual Surface Style Override Control ([跟随皮肤 | 卡片 | 三线])

    private func surfaceStyleOverrideCard(tokens: EdgeChromeTokens) -> some View {
        let effectiveStyle = skinStore.activeSkin.effectiveSurfaceStyle(override: preferences.surfaceStyleOverride)
        return EdgeGlassCard(cornerRadius: EdgeArchitecturalMetrics.innerCardCornerRadius, padding: 13) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .center, spacing: 8) {
                    Image(systemName: effectiveStyle == .hairline ? "line.3.horizontal" : "rectangle.stack")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(tokens.accent)

                    VStack(alignment: .leading, spacing: 1.5) {
                        Text("容器形态 · 双表面引擎")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(tokens.primaryText)
                        Text("当前生效：\(effectiveStyle.displayName)（不改写内置只读皮肤包）")
                            .font(.system(size: 10))
                            .foregroundStyle(tokens.secondaryText)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    Text(effectiveStyle.shortLabel)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(tokens.accent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(tokens.accent.opacity(tokens.isDark ? 0.18 : 0.12))
                        )
                }

                HStack(spacing: 4) {
                    ForEach(EdgeSurfaceStyleOverride.allCases) { option in
                        let selected = preferences.surfaceStyleOverride == option
                        Button {
                            preferences.surfaceStyleOverride = option
                            onSkinApplied?(skinStore.activeSkin)
                        } label: {
                            Text(option.displayName)
                                .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                                .foregroundStyle(selected ? tokens.activePillText : tokens.secondaryText)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(selected ? tokens.activePillFill : Color.clear)
                                )
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("edgedeck.skins.surfaceOverride.\(option.rawValue)")
                    }
                }
                .padding(3)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(tokens.subtleSurface)
                )
            }
        }
    }

    // MARK: - 1. Prominent Venom Liquid Edge Toggle Card

    private func venomToggleCard(tokens: EdgeChromeTokens) -> some View {
        let enabled = preferences.venomEdgeEnabled
        let badgeColor = enabled
            ? EdgeChromePalette.toneColor("ok", for: tokens)
            : tokens.secondaryText
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let tendederoRunning = EdgeDeckPreferences.detectTendederoRunning()

        return EdgeGlassCard(cornerRadius: EdgeArchitecturalMetrics.innerCardCornerRadius, padding: 13) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .center, spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [
                                        tokens.accent.opacity(tokens.isDark ? 0.28 : 0.16),
                                        tokens.accentSecondary.opacity(tokens.isDark ? 0.18 : 0.10),
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                        Image(systemName: enabled ? "drop.fill" : "drop")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(enabled ? tokens.accent : tokens.secondaryText)
                    }
                    .frame(width: 30, height: 30)

                    VStack(alignment: .leading, spacing: 3) {
                        Text("毒液液态边缘交互")
                            .font(.system(size: 13, weight: .semibold))
                            .tracking(-0.2)
                            .foregroundStyle(tokens.primaryText)

                        HStack(spacing: 5) {
                            Circle()
                                .fill(badgeColor)
                                .frame(width: 6, height: 6)
                            Text(enabled ? "静止 0% CPU · 悬停 120Hz 液态磁吸" : "已关闭 · 零渲染开销")
                                .font(.system(size: 10.5, weight: .medium))
                                .monospacedDigit()
                                .foregroundStyle(enabled ? badgeColor : tokens.secondaryText)
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 8)

                    Toggle("", isOn: $preferences.venomEdgeEnabled)
                        .toggleStyle(.switch)
                        .labelsHidden()
                        .controlSize(.small)
                        .accessibilityIdentifier("edgedeck.skins.venomToggle")
                }

                Text("关闭后立即销毁漫游透传窗口与 CoreAnimation 图层，彻底零显存残留；开启时仅在悬停屏边按需唤醒。")
                    .font(.system(size: 11))
                    .foregroundStyle(tokens.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)

                if enabled {
                    Divider().overlay(tokens.hairline)

                    HStack {
                        Text("面板与顶部灵动岛三边外沿毒液膜")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(tokens.primaryText)
                        Spacer()
                        Toggle("", isOn: $preferences.perimeterVenomEnabled)
                            .toggleStyle(.switch)
                            .labelsHidden()
                            .controlSize(.small)
                    }

                    if preferences.perimeterVenomEnabled {
                        EdgePerimeterVenomTuningControlsView(
                            preferences: preferences,
                            compact: false
                        )
                    }
                }

                if reduceMotion {
                    Text("系统已开启「减弱动态效果」，液态边缘动画会自动静默降级。")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(EdgeChromePalette.toneColor("warn", for: tokens))
                } else if tendederoRunning && enabled {
                    Text("检测到 Tendedero 运行中，顶部边缘液态凸起将自动避让，左右边缘保持正常。")
                        .font(.system(size: 10.5))
                        .foregroundStyle(tokens.tertiaryText)
                }
            }
        }
    }

    // MARK: - 2. Skin Gallery Grid (11 Built-In + Custom Skins)

    private func skinGallerySection(tokens: EdgeChromeTokens) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .center, spacing: 6) {
                Text("皮肤陈列室")
                    .font(.system(size: 12.5, weight: .semibold))
                    .tracking(-0.15)
                    .foregroundStyle(tokens.primaryText)

                Text("\(skinStore.skins.count) 款")
                    .font(.system(size: 10, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(tokens.secondaryText)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Capsule(style: .continuous).fill(tokens.subtleSurface))

                Spacer(minLength: 4)

                Button("恢复默认曜石黑") {
                    skinStore.resetToDefaultSkin()
                    draft.load(from: skinStore.activeSkin)
                    onSkinApplied?(skinStore.activeSkin)
                    showStatus("已恢复默认「曜石纯黑」皮肤", isError: false)
                }
                .buttonStyle(EdgeTextActionButtonStyle())
                .accessibilityIdentifier("edgedeck.skins.resetDefault")
            }

            LazyVGrid(columns: Self.galleryColumns, spacing: 8) {
                ForEach(skinStore.skins) { skin in
                    skinGalleryCard(skin: skin, tokens: tokens)
                }
            }
        }
    }

    private func skinGalleryCard(
        skin: EdgeSkinDefinition,
        tokens: EdgeChromeTokens
    ) -> some View {
        let isSelected = skinStore.activeSkinID == skin.id
        let baseColor = EdgeChromePalette.color(hexString: skin.palette.baseHex)
        let surfaceColor = EdgeChromePalette.color(hexString: skin.palette.surfaceHex)
        let accentColor = EdgeChromePalette.color(hexString: skin.palette.accentHex)
        let accentSecondary = EdgeChromePalette.color(hexString: skin.palette.accentSecondaryHex)

        return VStack(alignment: .leading, spacing: 0) {
            // Dual-tone architectural swatch header
            ZStack(alignment: .topTrailing) {
                HStack(spacing: 0) {
                    ZStack(alignment: .bottomLeading) {
                        LinearGradient(
                            colors: [baseColor, surfaceColor],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                        // Mini liquid accent pulse strip
                        Capsule(style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [accentColor, accentSecondary],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(width: 28, height: 3.5)
                            .padding(.leading, 8)
                            .padding(.bottom, 7)
                    }
                    .frame(maxWidth: .infinity)

                    LinearGradient(
                        colors: [accentColor, accentSecondary],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(width: 22)
                }
                .frame(height: 34)

                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Color.white)
                        .shadow(color: Color.black.opacity(0.45), radius: 2, x: 0, y: 1)
                        .padding(6)
                }
            }
            .clipShape(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
            )
            .padding([.top, .horizontal], 6)

            // Skin metadata & actions
            HStack(alignment: .center, spacing: 4) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(skin.name)
                            .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(tokens.primaryText)
                            .lineLimit(1)

                        Text(skin.material.resolvedSurfaceStyle.shortLabel)
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(
                                skin.material.resolvedSurfaceStyle == .hairline
                                    ? accentColor
                                    : tokens.secondaryText
                            )
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(
                                        skin.material.resolvedSurfaceStyle == .hairline
                                            ? accentColor.opacity(tokens.isDark ? 0.22 : 0.14)
                                            : tokens.subtleSurface
                                    )
                            )

                        if !skin.isBuiltIn {
                            Text("自定义")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(accentColor)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(accentColor.opacity(tokens.isDark ? 0.18 : 0.11))
                                )
                        }
                    }

                    Text(skin.subtitle.isEmpty ? skin.id : skin.subtitle)
                        .font(.system(size: 9.5))
                        .foregroundStyle(tokens.tertiaryText)
                        .lineLimit(1)
                }

                Spacer(minLength: 2)

                if !skin.isBuiltIn {
                    Button {
                        deleteCustomSkin(skin)
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .buttonStyle(EdgeIconButtonStyle(size: 22))
                    .help("删除自定义皮肤「\(skin.name)」")
                    .accessibilityIdentifier("edgedeck.skins.delete.\(skin.id)")
                }
            }
            .padding(.horizontal, 8)
            .padding(.top, 7)
            .padding(.bottom, 8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(
                    isSelected
                        ? accentColor.opacity(tokens.isDark ? 0.16 : 0.10)
                        : tokens.cardTop
                )
        }
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    isSelected ? accentColor.opacity(0.75) : tokens.hairline,
                    lineWidth: isSelected ? 1.25 : 0.65
                )
                .allowsHitTesting(false)
        }
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onTapGesture {
            applySkin(skin)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("edgedeck.skins.card.\(skin.id)")
    }

    @ViewBuilder
    private func statusBannerIfNeeded(tokens: EdgeChromeTokens) -> some View {
        if let statusMessage, !statusMessage.isEmpty {
            let tint = isStatusError
                ? EdgeChromePalette.toneColor("error", for: tokens)
                : EdgeChromePalette.toneColor("ok", for: tokens)

            HStack(spacing: 7) {
                Image(systemName: isStatusError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(tint)

                Text(statusMessage)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(tokens.primaryText)
                    .lineLimit(2)

                Spacer(minLength: 4)

                Button {
                    self.statusMessage = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .semibold))
                }
                .buttonStyle(EdgeIconButtonStyle(size: 20))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(tint.opacity(tokens.isDark ? 0.14 : 0.10))
            )
        }
    }

    // MARK: - 3. Live In-Memory Skin Studio Tweaker

    private func liveSkinStudioCard(tokens: EdgeChromeTokens) -> some View {
        let previewSkin = draft.sanitizedPreview
        let previewTokens = EdgeChromePalette.tokens(for: previewSkin)
        let contrastOK = draft.contrastRatio >= 4.5
        let contrastTone = EdgeChromePalette.toneColor(contrastOK ? "ok" : "warn", for: tokens)

        return EdgeGlassCard(cornerRadius: EdgeArchitecturalMetrics.innerCardCornerRadius, padding: 13) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 6) {
                    Text("实时皮肤工坊")
                        .font(.system(size: 13, weight: .semibold))
                        .tracking(-0.15)
                        .foregroundStyle(tokens.primaryText)

                    Spacer(minLength: 4)

                    HStack(spacing: 4) {
                        Circle()
                            .fill(contrastTone)
                            .frame(width: 6, height: 6)
                        Text(draft.contrastStatusText)
                            .font(.system(size: 10, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(contrastTone)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        Capsule(style: .continuous)
                            .fill(contrastTone.opacity(tokens.isDark ? 0.16 : 0.11))
                    )
                    .accessibilityIdentifier("edgedeck.skins.contrastBadge")
                }

                // Live Miniature Curved Bezel + Venom Bulge Preview
                miniBezelPreview(previewSkin: previewSkin, previewTokens: previewTokens)

                // Name + Light/Dark Mode
                HStack(spacing: 8) {
                    TextField("自定义皮肤名称", text: $draft.name)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(tokens.primaryText)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(tokens.pillFill)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(tokens.pillBorder, lineWidth: 0.75)
                        )

                    HStack(spacing: 3) {
                        modeChip(title: "深色", selected: draft.isDark, tokens: tokens) {
                            draft.isDark = true
                        }
                        modeChip(title: "浅色", selected: !draft.isDark, tokens: tokens) {
                            draft.isDark = false
                        }
                    }
                    .padding(2.5)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(tokens.subtleSurface)
                    )
                }

                // Base Surface Color Swatches + Hex Field
                colorRowSection(
                    title: "基底表面 (Base)",
                    hexBinding: $draft.baseHex,
                    tokens: tokens
                ) {
                    HStack(spacing: 6) {
                        ForEach(Self.basePresets, id: \.hex) { preset in
                            colorChipButton(
                                hex: preset.hex,
                                label: preset.name,
                                isSelected: draft.baseHex.uppercased() == preset.hex,
                                tokens: tokens
                            ) {
                                draft.applyBasePreset(hex: preset.hex, isDark: preset.isDark)
                            }
                        }
                    }
                }

                // Accent Color Swatches + Hex Field
                colorRowSection(
                    title: "主题强调色 (Accent)",
                    hexBinding: $draft.accentHex,
                    tokens: tokens
                ) {
                    HStack(spacing: 6) {
                        ForEach(Self.accentPresets, id: \.primary) { preset in
                            colorChipButton(
                                hex: preset.primary,
                                label: preset.name,
                                isSelected: draft.accentHex.uppercased() == preset.primary,
                                tokens: tokens
                            ) {
                                draft.applyAccentPreset(primary: preset.primary, secondary: preset.secondary)
                            }
                        }
                    }
                }

                Divider().overlay(tokens.hairline)

                // Precision Sliders (Pure In-Memory State, Zero Disk Writes)
                VStack(alignment: .leading, spacing: 9) {
                    studioSliderRow(
                        title: "玻璃透明度",
                        valueText: "\(Int((draft.baseTintOpacity * 100).rounded()))%",
                        value: $draft.baseTintOpacity,
                        range: EdgeSkinSanitizer.baseTintOpacityRange,
                        tokens: tokens
                    )

                    studioSliderRow(
                        title: "液态凸起强度",
                        valueText: String(format: "%.2f×", draft.bulgeIntensity),
                        value: $draft.bulgeIntensity,
                        range: EdgeSkinSanitizer.bulgeIntensityRange,
                        tokens: tokens
                    )

                    studioSliderRow(
                        title: "边缘微光",
                        valueText: "\(Int((draft.glowOpacity * 100).rounded()))%",
                        value: $draft.glowOpacity,
                        range: EdgeSkinSanitizer.glowOpacityRange,
                        tokens: tokens
                    )
                }

                // Surface Style Picker (cards vs hairline for custom skins)
                VStack(alignment: .leading, spacing: 6) {
                    Text("默认容器形态")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(tokens.secondaryText)

                    HStack(spacing: 6) {
                        ForEach(EdgeSurfaceStyle.allCases) { styleOption in
                            let selected = draft.surfaceStyle == styleOption
                            Button {
                                draft.surfaceStyle = styleOption
                            } label: {
                                Text(styleOption.displayName)
                                    .font(.system(size: 11, weight: selected ? .semibold : .medium))
                                    .foregroundStyle(selected ? tokens.activePillText : tokens.secondaryText)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6)
                                    .background(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(selected ? tokens.activePillFill : tokens.subtleSurface)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                // Material Picker
                VStack(alignment: .leading, spacing: 6) {
                    Text("毛玻璃材质")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(tokens.secondaryText)

                    HStack(spacing: 6) {
                        ForEach(Self.studioMaterials, id: \.style) { option in
                            let selected = draft.materialStyle == option.style
                            Button {
                                draft.materialStyle = option.style
                            } label: {
                                Text(option.label)
                                    .font(.system(size: 11, weight: selected ? .semibold : .medium))
                                    .foregroundStyle(selected ? tokens.activePillText : tokens.secondaryText)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6)
                                    .background(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(selected ? tokens.activePillFill : tokens.subtleSurface)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                Divider().overlay(tokens.hairline)

                // Studio Action Bar (No Nested Bordered Banners)
                studioActionRow(tokens: tokens)
            }
        }
    }

    // MARK: - Live Miniature Curved Bezel & Venom Preview

    private func miniBezelPreview(
        previewSkin: EdgeSkinDefinition,
        previewTokens: EdgeChromeTokens
    ) -> some View {
        let previewSurfaceStyle = previewSkin.effectiveSurfaceStyle(override: preferences.surfaceStyleOverride)
        let curveShape = EdgeArchitecturalCurveShape(
            side: .right,
            flareHeight: 16,
            flareReach: 12,
            outerCornerRadius: 12
        )
        let rimPath = EdgeArchitecturalRimPath(
            side: .right,
            flareHeight: 16,
            flareReach: 12,
            outerCornerRadius: 12,
            insetAmount: 0.7
        )

        return ZStack {
            // Vivid mini wallpaper backdrop contrasting the curved shell & Venom liquid bulge
            LinearGradient(
                colors: previewSkin.isDark
                    ? [
                        Color(red: 0.145, green: 0.278, blue: 0.788),
                        Color(red: 0.365, green: 0.239, blue: 0.804),
                        Color(red: 0.678, green: 0.275, blue: 0.561),
                    ]
                    : [
                        Color(red: 0.77, green: 0.86, blue: 0.99),
                        Color(red: 0.89, green: 0.85, blue: 0.98),
                        Color(red: 0.98, green: 0.89, blue: 0.86),
                    ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            HStack(spacing: 0) {
                // Left edge live Venom bulge preview driven by draft liquid params
                ZStack(alignment: .leading) {
                    Rectangle()
                        .fill(Color(red: 0.04, green: 0.04, blue: 0.06))
                        .frame(width: 4)

                    EdgeMiniVenomBulgeShape(liquid: previewSkin.liquid)
                        .fill(previewTokens.baseTint)
                        .overlay {
                            EdgeMiniVenomBulgeShape(liquid: previewSkin.liquid)
                                .stroke(
                                    previewTokens.accent.opacity(min(0.95, 0.28 + previewSkin.liquid.glowOpacity * 0.72)),
                                    lineWidth: 1.15
                                )
                                .shadow(
                                    color: previewTokens.accent.opacity(previewSkin.liquid.glowOpacity * 0.85),
                                    radius: 4,
                                    x: 0,
                                    y: 0
                                )
                        }
                        .frame(width: 26, height: 108)
                        .padding(.leading, 4)
                }

                Spacer(minLength: 10)

                // Right edge scaled Swivora curved liquid-meniscus deck preview
                ZStack {
                    LinearGradient(
                        colors: [
                            previewTokens.shellTop.opacity(previewTokens.baseTintOpacity),
                            previewTokens.shellBottom.opacity(min(0.99, previewTokens.baseTintOpacity + 0.015)),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .clipShape(curveShape)
                    .overlay {
                        rimPath
                            .stroke(
                                previewTokens.rimHighlightTop.opacity(0.9),
                                style: StrokeStyle(lineWidth: 1.0, lineCap: .butt, lineJoin: .round)
                            )
                            .shadow(
                                color: previewTokens.rimGlow.opacity(previewSkin.liquid.glowOpacity * 0.8),
                                radius: 4,
                                x: 0,
                                y: 0
                            )
                            .mask {
                                EdgeBezelRimFeatherMask(side: .right, flareHeight: 16, flareReach: 12)
                            }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(previewTokens.accent)
                                .frame(width: 7, height: 7)
                            Text(previewSkin.name)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(previewTokens.primaryText)
                                .lineLimit(1)
                            Spacer(minLength: 2)
                            Text(previewSurfaceStyle.shortLabel)
                                .font(.system(size: 8.5, weight: .semibold))
                                .foregroundStyle(previewTokens.accent)
                        }

                        if previewSurfaceStyle == .hairline {
                            // Sleek 1px hairline preview (no inner rounded box)
                            VStack(alignment: .leading, spacing: 5) {
                                Rectangle()
                                    .fill(previewTokens.effectiveHairline)
                                    .frame(height: 0.5)

                                HStack(spacing: 5) {
                                    RoundedRectangle(cornerRadius: 1, style: .continuous)
                                        .fill(previewTokens.accent)
                                        .frame(width: 2, height: 22)

                                    VStack(alignment: .leading, spacing: 3.5) {
                                        Text("极简三线框 · \(Int((previewSkin.material.baseTintOpacity * 100).rounded()))%")
                                            .font(.system(size: 9.5, weight: .medium))
                                            .foregroundStyle(previewTokens.secondaryText)
                                            .lineLimit(1)

                                        GeometryReader { geo in
                                            ZStack(alignment: .leading) {
                                                Capsule(style: .continuous)
                                                    .fill(previewTokens.subtleSurface)
                                                Capsule(style: .continuous)
                                                    .fill(
                                                        LinearGradient(
                                                            colors: [previewTokens.accent, previewTokens.accentSecondary],
                                                            startPoint: .leading,
                                                            endPoint: .trailing
                                                        )
                                                    )
                                                    .frame(width: max(18, geo.size.width * 0.68))
                                            }
                                        }
                                        .frame(height: 4)
                                    }
                                }

                                Rectangle()
                                    .fill(previewTokens.effectiveHairline)
                                    .frame(height: 0.5)
                            }
                            .padding(.vertical, 2)
                        } else {
                            // Mini elevated card showing surface contrast & accent spectrum
                            VStack(alignment: .leading, spacing: 4) {
                                Text("边缘液态预览 · \(Int((previewSkin.material.baseTintOpacity * 100).rounded()))%")
                                    .font(.system(size: 9.5, weight: .medium))
                                    .foregroundStyle(previewTokens.secondaryText)
                                    .lineLimit(1)

                                GeometryReader { geo in
                                    ZStack(alignment: .leading) {
                                        Capsule(style: .continuous)
                                            .fill(previewTokens.subtleSurface)
                                        Capsule(style: .continuous)
                                            .fill(
                                                LinearGradient(
                                                    colors: [previewTokens.accent, previewTokens.accentSecondary],
                                                    startPoint: .leading,
                                                    endPoint: .trailing
                                                )
                                            )
                                            .frame(width: max(18, geo.size.width * 0.68))
                                    }
                                }
                                .frame(height: 5)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(previewTokens.cardTop)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(previewTokens.cardStrokeTop, lineWidth: 0.6)
                            )
                        }
                    }
                    .padding(.leading, 12)
                    .padding(.trailing, 10)
                    .padding(.vertical, 18)
                }
                .frame(width: 176, height: 108)
            }
        }
        .frame(height: 108)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75)
                .allowsHitTesting(false)
        )
    }

    // MARK: - Studio Controls

    private func modeChip(
        title: String,
        selected: Bool,
        tokens: EdgeChromeTokens,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? tokens.activePillText : tokens.secondaryText)
                .padding(.horizontal, 10)
                .padding(.vertical, 4.5)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(selected ? tokens.activePillFill : Color.clear)
                )
        }
        .buttonStyle(.plain)
    }

    private func colorRowSection<Swatches: View>(
        title: String,
        hexBinding: Binding<String>,
        tokens: EdgeChromeTokens,
        @ViewBuilder swatches: () -> Swatches
    ) -> some View {
        let previewColor = EdgeChromePalette.color(hexString: hexBinding.wrappedValue)

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(tokens.secondaryText)

                Spacer(minLength: 4)

                HStack(spacing: 5) {
                    Circle()
                        .fill(previewColor)
                        .frame(width: 11, height: 11)
                        .overlay(
                            Circle()
                                .strokeBorder(tokens.hairline, lineWidth: 0.75)
                        )

                    TextField("#06060A", text: hexBinding)
                        .textFieldStyle(.plain)
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(tokens.primaryText)
                        .frame(width: 66)
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 3.5)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(tokens.pillFill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(tokens.pillBorder, lineWidth: 0.7)
                )
            }

            swatches()
        }
    }

    private func colorChipButton(
        hex: String,
        label: String,
        isSelected: Bool,
        tokens: EdgeChromeTokens,
        action: @escaping () -> Void
    ) -> some View {
        let swatchColor = EdgeChromePalette.color(hexString: hex)
        return Button(action: action) {
            Circle()
                .fill(swatchColor)
                .frame(width: 20, height: 20)
                .overlay(
                    Circle()
                        .strokeBorder(
                            isSelected ? tokens.accent : Color.white.opacity(0.24),
                            lineWidth: isSelected ? 2.0 : 0.75
                        )
                )
                .shadow(
                    color: isSelected ? tokens.accent.opacity(0.42) : .clear,
                    radius: 3,
                    x: 0,
                    y: 0
                )
        }
        .buttonStyle(.plain)
        .help("\(label) (\(hex))")
    }

    private func studioSliderRow(
        title: String,
        valueText: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        tokens: EdgeChromeTokens
    ) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(tokens.secondaryText)
                Spacer()
                Text(valueText)
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(tokens.primaryText)
            }

            Slider(value: value, in: range)
                .controlSize(.small)
                .tint(tokens.accent)
        }
    }

    private func studioActionRow(tokens: EdgeChromeTokens) -> some View {
        let saveButton = Button {
            saveDraftAsNewSkin()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "checkmark.seal.fill")
                Text("保存为新皮肤")
            }
            .lineLimit(1)
        }
        .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
        .accessibilityIdentifier("edgedeck.skins.saveNew")

        let exportButton = Button {
            exportDraftSkinPackage()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "square.and.arrow.up")
                Text("导出皮肤包")
            }
            .lineLimit(1)
        }
        .buttonStyle(EdgeTextActionButtonStyle())
        .accessibilityIdentifier("edgedeck.skins.export")

        let importButton = Button {
            importSkinPackage()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "square.and.arrow.down")
                Text("导入皮肤包")
            }
            .lineLimit(1)
        }
        .buttonStyle(EdgeTextActionButtonStyle())
        .accessibilityIdentifier("edgedeck.skins.import")

        return VStack(alignment: .leading, spacing: 7) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    saveButton
                    exportButton
                    importButton
                    Spacer(minLength: 0)
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        saveButton
                        Spacer(minLength: 0)
                        Text("仅保存时写入 Skins/")
                            .font(.system(size: 10))
                            .foregroundStyle(tokens.tertiaryText)
                    }
                    HStack(spacing: 6) {
                        exportButton
                        importButton
                        Spacer(minLength: 0)
                    }
                }
            }

            if let onAskAgentForSkin {
                HStack(spacing: 6) {
                    Button {
                        onAskAgentForSkin()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "sparkles")
                            Text("让 Agent 按描述生成专属皮肤")
                        }
                        .lineLimit(1)
                    }
                    .buttonStyle(EdgeTextActionButtonStyle())
                    .accessibilityIdentifier("edgedeck.skins.askAgent")

                    Spacer(minLength: 0)
                }
            }
        }
    }

    @ViewBuilder
    private func loadErrorsNoticeIfNeeded(tokens: EdgeChromeTokens) -> some View {
        if !skinStore.loadErrors.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("自定义皮肤加载提示（\(skinStore.loadErrors.count)）")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(EdgeChromePalette.toneColor("warn", for: tokens))
                ForEach(Array(skinStore.loadErrors.prefix(3).enumerated()), id: \.offset) { _, message in
                    Text(message)
                        .font(.system(size: 10))
                        .foregroundStyle(tokens.secondaryText)
                        .lineLimit(2)
                }
            }
            .padding(.horizontal, 4)
        }
    }

    // MARK: - Actions

    private func applySkin(_ skin: EdgeSkinDefinition) {
        skinStore.selectSkin(id: skin.id)
        draft.load(from: skin)
        onSkinApplied?(skinStore.activeSkin)
    }

    private func saveDraftAsNewSkin() {
        let baseName = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidateBase = baseName.isEmpty ? "custom-skin" : baseName
        let uniqueID = skinStore.uniqueCustomSkinID(base: candidateBase)
        let prepared = draft.sanitizeResult(id: uniqueID).skin

        do {
            let saved = try skinStore.saveCustomSkin(prepared)
            skinStore.selectSkin(id: saved.id)
            draft.load(from: saved)
            onSkinApplied?(saved)
            showStatus("已保存并应用「\(saved.name)」（\(saved.id)）", isError: false)
        } catch {
            showStatus("保存皮肤失败：\(error.localizedDescription)", isError: true)
        }
    }

    private func exportDraftSkinPackage() {
        let baseName = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let suggestedID = EdgeSkinSanitizer.sanitizeIdentifier(baseName.isEmpty ? "custom-skin" : baseName)
        let exportable = draft.sanitizeResult(id: suggestedID).skin

        let panel = NSSavePanel()
        panel.title = "导出 EdgeDeck 皮肤包"
        panel.prompt = "导出"
        panel.canCreateDirectories = true
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "\(suggestedID).edgedeckskin.json"

        guard panel.runModal() == .OK, let destinationURL = panel.url else { return }
        do {
            try skinStore.exportSkinJSON(exportable, to: destinationURL)
            showStatus("已导出皮肤包：\(destinationURL.lastPathComponent)", isError: false)
        } catch {
            showStatus("导出失败：\(error.localizedDescription)", isError: true)
        }
    }

    private func importSkinPackage() {
        let panel = NSOpenPanel()
        panel.title = "导入 EdgeDeck 皮肤包"
        panel.prompt = "导入"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.json]

        guard panel.runModal() == .OK, let sourceURL = panel.url else { return }
        do {
            let imported = try skinStore.importSkinJSON(from: sourceURL)
            skinStore.selectSkin(id: imported.id)
            draft.load(from: imported)
            onSkinApplied?(imported)
            showStatus("已导入并启用「\(imported.name)」", isError: false)
        } catch {
            showStatus("导入皮肤失败：\(error.localizedDescription)", isError: true)
        }
    }

    private func deleteCustomSkin(_ skin: EdgeSkinDefinition) {
        do {
            try skinStore.deleteCustomSkin(id: skin.id)
            draft.load(from: skinStore.activeSkin)
            onSkinApplied?(skinStore.activeSkin)
            showStatus("已删除自定义皮肤「\(skin.name)」", isError: false)
        } catch {
            showStatus("删除失败：\(error.localizedDescription)", isError: true)
        }
    }

    private func showStatus(_ message: String, isError: Bool) {
        statusMessage = message
        isStatusError = isError
    }
}

// MARK: - Vector Venom Liquid Preview Shape (Zero SwiftUI Canvas)

private struct EdgeMiniVenomBulgeShape: Shape, Sendable {
    let liquid: EdgeSkinLiquid

    func path(in rect: CGRect) -> Path {
        var state = EdgeVenomSpringState()
        state.amplitude = 14.5
        state.targetAmplitude = 14.5
        state.stretchVelocity = 340.0

        let miniConfig = EdgeVenomPhysicsConfig(
            maxAmplitude: 16.0,
            baseHalfWidth: Double(max(24.0, rect.height * 0.34)),
            apertureLength: Double(rect.height),
            apertureThickness: Double(rect.width)
        )
        let cgPath = EdgeVenomProfileSampler.buildCGPath(
            side: .left,
            in: rect,
            state: state,
            liquid: liquid,
            apexLocalOffset: 0,
            sampleCount: 40,
            isFlipped: true,
            config: miniConfig
        )
        return Path(cgPath)
    }
}

// MARK: - Compact Inline Skin & Venom Strip (for Drawer Customize / Settings)

/// Clean compact skin swatch strip + inline Venom edge switch designed for narrow side drawers.
public struct EdgeSkinCompactPickerSection: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var envActiveSkin

    @ObservedObject public var preferences: EdgeDeckPreferences
    @ObservedObject public var skinStore: EdgeSkinStore
    public let onOpenSkinStudio: (@MainActor () -> Void)?

    private static let compactColumns: [GridItem] = [
        GridItem(.flexible(), spacing: 6),
        GridItem(.flexible(), spacing: 6),
    ]

    @MainActor
    public init(
        preferences: EdgeDeckPreferences = .shared,
        skinStore: EdgeSkinStore = .shared,
        onOpenSkinStudio: (@MainActor () -> Void)? = nil
    ) {
        self.preferences = preferences
        self.skinStore = skinStore
        self.onOpenSkinStudio = onOpenSkinStudio
    }

    public var body: some View {
        let tokens = EdgeChromePalette.tokens(
            for: appearanceMode,
            activeSkin: envActiveSkin ?? skinStore.activeSkin,
            colorScheme: colorScheme
        )

        VStack(alignment: .leading, spacing: 10) {
            // Compact Venom switch row
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("毒液液态边缘")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(tokens.primaryText)
                    Text(preferences.venomEdgeEnabled ? "静止 0% CPU · 悬停 120Hz" : "已关闭 · 零渲染开销")
                        .font(.system(size: 10))
                        .foregroundStyle(tokens.secondaryText)
                }

                Spacer(minLength: 4)

                Toggle("", isOn: $preferences.venomEdgeEnabled)
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .controlSize(.small)
            }

            if preferences.venomEdgeEnabled {
                HStack {
                    Text("面板三边外沿毒液膜")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(tokens.primaryText)
                    Spacer()
                    Toggle("", isOn: $preferences.perimeterVenomEnabled)
                        .toggleStyle(.switch)
                        .labelsHidden()
                        .controlSize(.small)
                }

                if preferences.perimeterVenomEnabled {
                    EdgePerimeterVenomTuningControlsView(
                        preferences: preferences,
                        compact: true,
                        initiallyExpandedSliders: false
                    )
                }
            }

            Divider().overlay(tokens.hairline)

            VStack(alignment: .leading, spacing: 6) {
                Text("容器形态")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(tokens.primaryText)

                HStack(spacing: 4) {
                    ForEach(EdgeSurfaceStyleOverride.allCases) { option in
                        let selected = preferences.surfaceStyleOverride == option
                        Button {
                            preferences.surfaceStyleOverride = option
                        } label: {
                            Text(option.displayName)
                                .font(.system(size: 11, weight: selected ? .semibold : .medium))
                                .foregroundStyle(selected ? tokens.activePillText : tokens.secondaryText)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 5)
                                .background(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(selected ? tokens.activePillFill : Color.clear)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2.5)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(tokens.subtleSurface)
                )
            }

            Divider().overlay(tokens.hairline)

            HStack(spacing: 6) {
                Text("外观皮肤（\(skinStore.skins.count)）")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(tokens.primaryText)

                Spacer(minLength: 4)

                if let onOpenSkinStudio {
                    Button("皮肤工坊") {
                        onOpenSkinStudio()
                    }
                    .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                }
            }

            LazyVGrid(columns: Self.compactColumns, spacing: 6) {
                ForEach(skinStore.skins) { skin in
                    compactSwatchPill(skin: skin, tokens: tokens)
                }
            }
        }
    }

    private func compactSwatchPill(
        skin: EdgeSkinDefinition,
        tokens: EdgeChromeTokens
    ) -> some View {
        let isSelected = skinStore.activeSkinID == skin.id
        let surface = EdgeChromePalette.color(hexString: skin.palette.baseHex)
        let accent = EdgeChromePalette.color(hexString: skin.palette.accentHex)

        return Button {
            skinStore.selectSkin(id: skin.id)
        } label: {
            HStack(spacing: 7) {
                ZStack {
                    Circle().fill(surface)
                    Circle()
                        .fill(accent)
                        .frame(width: 7, height: 7)
                        .offset(x: 2.5, y: 2.5)
                }
                .frame(width: 16, height: 16)
                .clipShape(Circle())
                .overlay(
                    Circle()
                        .strokeBorder(
                            isSelected ? accent.opacity(0.95) : tokens.hairline,
                            lineWidth: isSelected ? 1.4 : 0.75
                        )
                )

                Text(skin.name)
                    .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? tokens.primaryText : tokens.secondaryText)
                    .lineLimit(1)

                Spacer(minLength: 2)

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(accent)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(
                        isSelected
                            ? accent.opacity(tokens.isDark ? 0.20 : 0.14)
                            : tokens.subtleSurface
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .help("\(skin.name) · \(skin.subtitle)")
        .accessibilityIdentifier("edgedeck.skins.compact.\(skin.id)")
    }
}
