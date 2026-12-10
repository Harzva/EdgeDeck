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

// MARK: - Unified Appearance Market Tab

public enum EdgeAppearanceMarketTab: String, CaseIterable, Identifiable, Sendable {
    case skins
    case suites
    case wallpapers
    case logoPacks

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .skins: return "边栏皮肤"
        case .suites: return "主题套件"
        case .wallpapers: return "桌面壁纸"
        case .logoPacks: return "Logo 图标包"
        }
    }

    public var symbolName: String {
        switch self {
        case .skins: return "paintpalette"
        case .suites: return "rectangle.3.group"
        case .wallpapers: return "desktopcomputer"
        case .logoPacks: return "app.badge.checkmark"
        }
    }
}

// MARK: - Skin Marketplace + Live Skin Studio

/// Unified Appearance Marketplace combining Theme Wallpaper & Palette Skins, Live Skin Studio,
/// and the zero-network Auto-Match Logo Pack Manager.
public struct EdgeSkinMarketplaceView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var envActiveSkin

    @ObservedObject public var preferences: EdgeDeckPreferences
    @ObservedObject public var skinStore: EdgeSkinStore
    @ObservedObject private var logoPackStore = EdgeLogoPackStore.shared
    public let initialMarketTab: EdgeAppearanceMarketTab
    public let onAskAgentForSkin: (@MainActor () -> Void)?
    public let onSkinApplied: (@MainActor (EdgeSkinDefinition) -> Void)?

    @State private var selectedMarketTab: EdgeAppearanceMarketTab
    @StateObject private var draft: EdgeSkinDraft
    @State private var statusMessage: String?
    @State private var isStatusError: Bool = false

    private static let wallpaperColumns: [GridItem] = Array(
        repeating: GridItem(.flexible(), spacing: 10),
        count: 3
    )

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
        initialMarketTab: EdgeAppearanceMarketTab = .skins,
        onAskAgentForSkin: (@MainActor () -> Void)? = nil,
        onSkinApplied: (@MainActor (EdgeSkinDefinition) -> Void)? = nil
    ) {
        self.preferences = preferences
        self.skinStore = skinStore
        self.initialMarketTab = initialMarketTab
        self.onAskAgentForSkin = onAskAgentForSkin
        self.onSkinApplied = onSkinApplied
        self._selectedMarketTab = State(initialValue: initialMarketTab)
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

    private var wallpaperSkins: [EdgeSkinDefinition] {
        skinStore.skins.filter(\.hasBackgroundImage)
    }

    private var paletteSkins: [EdgeSkinDefinition] {
        skinStore.skins.filter { !$0.hasBackgroundImage }
    }

    public var body: some View {
        let tokens = resolvedTokens

        VStack(alignment: .leading, spacing: 12) {
            appearanceMarketHeaderBar(tokens: tokens)

            Group {
                switch selectedMarketTab {
                case .skins:
                    skinsMarketBody(tokens: tokens)
                case .suites, .wallpapers:
                    EdgeDesktopSuiteMarket(
                        store: skinStore, preferences: preferences, tokens: tokens,
                        showSuites: selectedMarketTab == .suites, onSkinApplied: onSkinApplied
                    )
                    .id(selectedMarketTab)
                case .logoPacks:
                    EdgeLogoPackMarketplaceView(
                        logoPackStore: logoPackStore,
                        pinnedStore: .shared
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onChange(of: initialMarketTab) { nextTab in
            selectedMarketTab = nextTab
        }
    }

    // MARK: - Top Appearance Market Pill Switcher

    private func appearanceMarketHeaderBar(tokens: EdgeChromeTokens) -> some View {
        HStack(spacing: 10) {
            HStack(spacing: 4) {
                ForEach(EdgeAppearanceMarketTab.allCases) { tab in
                    let isSelected = selectedMarketTab == tab
                    let countBadge: String = {
                        switch tab {
                        case .skins: return "\(skinStore.skins.count)"
                        case .suites: return "\(skinStore.triEdgeSets.count)"
                        case .wallpapers: return "\(skinStore.desktopWallpapers.count)"
                        case .logoPacks: return "\(logoPackStore.totalEnabledEntryCount)"
                        }
                    }()

                    Button {
                        withAnimation(.easeOut(duration: 0.16)) {
                            selectedMarketTab = tab
                        }
                    } label: {
                        HStack(spacing: 5.5) {
                            Image(systemName: tab.symbolName)
                                .font(.system(size: 11, weight: .semibold))
                            Text(tab.displayName)
                                .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                            Text(countBadge)
                                .font(.system(size: 9.5, weight: .semibold))
                                .monospacedDigit()
                                .padding(.horizontal, 5.5)
                                .padding(.vertical, 1.5)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(
                                            isSelected
                                                ? tokens.activePillText.opacity(0.18)
                                                : tokens.subtleSurface
                                        )
                                )
                        }
                        .foregroundStyle(isSelected ? tokens.activePillText : tokens.secondaryText)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(
                            Capsule(style: .continuous)
                                .fill(isSelected ? tokens.activePillFill : Color.clear)
                        )
                        .contentShape(Capsule(style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("edgedeck.appearance.tab.\(tab.rawValue)")
                }
            }
            .padding(3)
            .background(
                Capsule(style: .continuous)
                    .fill(tokens.subtleSurface)
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(tokens.hairline, lineWidth: 0.65)
                    .allowsHitTesting(false)
            )

            Spacer(minLength: 8)

            if selectedMarketTab == .skins {
                HStack(spacing: 6) {
                    Button {
                        importSkinPackage()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "square.and.arrow.down")
                            Text("导入皮肤")
                        }
                    }
                    .buttonStyle(EdgeTextActionButtonStyle())
                    .help("支持导入 .edgedeckskin 壁纸皮肤包与 .json 配色皮肤")

                    Button("恢复默认曜石黑") {
                        skinStore.resetToDefaultSkin()
                        draft.load(from: skinStore.activeSkin)
                        onSkinApplied?(skinStore.activeSkin)
                        showStatus("已恢复默认「曜石纯黑」皮肤", isError: false)
                    }
                    .buttonStyle(EdgeTextActionButtonStyle())
                    .accessibilityIdentifier("edgedeck.skins.resetDefault")
                }
            } else {
                Text("当前皮肤：\(skinStore.activeSkin.name)")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(tokens.tertiaryText)
                    .lineLimit(1)
            }
        }
    }

    private func skinsMarketBody(tokens: EdgeChromeTokens) -> some View {
        GeometryReader { proxy in
            if proxy.size.width >= 820 {
                HStack(alignment: .top, spacing: 14) {
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 14) {
                            statusBannerIfNeeded(tokens: tokens)
                            wallpaperSkinsSection(tokens: tokens)
                            paletteSkinsSection(tokens: tokens)
                            venomToggleCard(tokens: tokens)
                            loadErrorsNoticeIfNeeded(tokens: tokens)
                        }
                        .padding(.horizontal, 4)
                        .padding(.vertical, 4)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 12) {
                            triEdgeLinkingCard(tokens: tokens)
                            surfaceStyleOverrideCard(tokens: tokens)
                            liveOpacityControlCard(tokens: tokens)
                            liveSkinStudioCard(tokens: tokens)
                        }
                        .padding(.horizontal, 4)
                        .padding(.vertical, 4)
                    }
                    .frame(width: min(410, max(350, proxy.size.width * 0.39)), alignment: .top)
                    .frame(maxHeight: .infinity)
                }
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 14) {
                        statusBannerIfNeeded(tokens: tokens)
                        wallpaperSkinsSection(tokens: tokens)
                        paletteSkinsSection(tokens: tokens)
                        triEdgeLinkingCard(tokens: tokens)
                        surfaceStyleOverrideCard(tokens: tokens)
                        liveOpacityControlCard(tokens: tokens)
                        venomToggleCard(tokens: tokens)
                        liveSkinStudioCard(tokens: tokens)
                        loadErrorsNoticeIfNeeded(tokens: tokens)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                }
            }
        }
    }

    // MARK: - 0A. Left · Right · Top Tri-Edge Skin Linking Card

    private func triEdgeLinkingCard(tokens: EdgeChromeTokens) -> some View {
        let appliedSet = skinStore.triEdgeSets.first { set in
            EdgeDockSide.allCases.allSatisfy { preferences.edgeSkinOverrides[$0.rawValue] == set.edges.skinID(for: $0) }
        }
        let activeSet = appliedSet ?? skinStore.triEdgeSet(containing: skinStore.activeSkinID)
        let linkingOn = preferences.triEdgeSkinLinkingEnabled

        return EdgeGlassCard(cornerRadius: EdgeArchitecturalMetrics.innerCardCornerRadius, padding: 13) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .center, spacing: 8) {
                    Image(systemName: "rectangle.3.group.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(tokens.accent)

                    VStack(alignment: .leading, spacing: 1.5) {
                        Text("左 · 右 · 顶 三边联动套装")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(tokens.primaryText)
                        Text(
                            linkingOn && activeSet != nil
                                ? "当前联动：\(activeSet!.setName)（自动分配左 / 右 / 顶搭档角色）"
                                : "这里快捷换三边；完整套件和壁纸请切换上方标签"
                        )
                        .font(.system(size: 10))
                        .foregroundStyle(tokens.secondaryText)
                        .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    Toggle("", isOn: $preferences.triEdgeSkinLinkingEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .accessibilityIdentifier("edgedeck.skins.triEdgeLinkingToggle")
                }

                if linkingOn || appliedSet != nil, let activeSet {
                    HStack(spacing: 6) {
                        triEdgeRolePill(edgeLabel: "左", skinID: activeSet.edges.left, tokens: tokens)
                        triEdgeRolePill(edgeLabel: "右", skinID: activeSet.edges.right, tokens: tokens)
                        triEdgeRolePill(edgeLabel: "顶", skinID: activeSet.edges.top, tokens: tokens)
                    }
                }

                if !skinStore.triEdgeSets.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(skinStore.triEdgeSets) { triSet in
                                let isCurrentSet = (linkingOn || appliedSet != nil) && activeSet?.setId == triSet.setId
                                Button {
                                    if skinStore.applySetEdges(triSet) {
                                        onSkinApplied?(skinStore.activeSkin)
                                        showStatus("已应用「\(triSet.setName)」三边，桌面壁纸未改", isError: false)
                                    }
                                } label: {
                                    Text(triSet.setName)
                                        .font(.system(size: 10.5, weight: isCurrentSet ? .semibold : .medium))
                                        .foregroundStyle(isCurrentSet ? tokens.activePillText : tokens.secondaryText)
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 4.5)
                                        .background(
                                            Capsule(style: .continuous)
                                                .fill(isCurrentSet ? tokens.activePillFill : tokens.subtleSurface)
                                        )
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("edgedeck.skins.triEdgeSet.\(triSet.setId)")
                            }
                        }
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("edgedeck.skins.triEdgeLinkingCard")
    }

    private func triEdgeRolePill(
        edgeLabel: String,
        skinID: String,
        tokens: EdgeChromeTokens
    ) -> some View {
        let rawName = skinStore.skin(for: skinID)?.name ?? skinID
        let shortName = rawName.components(separatedBy: " · ").first ?? rawName
        return HStack(spacing: 4) {
            Text(edgeLabel)
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(tokens.accent)
            Text(shortName)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(tokens.primaryText)
                .lineLimit(1)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3.5)
        .frame(maxWidth: .infinity)
        .background(
            Capsule(style: .continuous)
                .fill(tokens.subtleSurface)
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(tokens.hairline, lineWidth: 0.5)
                .allowsHitTesting(false)
        )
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

    // MARK: - 0B. Live Opacity Control Card (Wallpaper & Sidebar Glass)

    private func liveOpacityControlCard(tokens: EdgeChromeTokens) -> some View {
        EdgeGlassCard(cornerRadius: EdgeArchitecturalMetrics.innerCardCornerRadius, padding: 13) {
            EdgeSkinOpacityControlsView(
                preferences: preferences,
                skinStore: skinStore,
                compact: false
            )
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("edgedeck.skins.liveOpacityCard")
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

    // MARK: - 2A. Featured Theme Wallpaper Skins Section

    @ViewBuilder
    private func wallpaperSkinsSection(tokens: EdgeChromeTokens) -> some View {
        let items = wallpaperSkins
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .center, spacing: 6) {
                    Image(systemName: "photo.artframe")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(tokens.accent)

                    Text("边栏图像皮肤")
                        .font(.system(size: 13, weight: .semibold))
                        .tracking(-0.15)
                        .foregroundStyle(tokens.primaryText)

                    Text("\(items.count) 款")
                        .font(.system(size: 10, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(tokens.secondaryText)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule(style: .continuous).fill(tokens.subtleSurface))

                    Spacer(minLength: 4)

                    Text("侧栏沉浸壁纸 · 自适应对比遮罩")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(tokens.tertiaryText)
                        .lineLimit(1)
                }

                LazyVGrid(columns: Self.wallpaperColumns, spacing: 10) {
                    ForEach(items) { skin in
                        wallpaperSkinCard(skin: skin, tokens: tokens)
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("edgedeck.skins.wallpaperSection")
        }
    }

    private func wallpaperSkinCard(
        skin: EdgeSkinDefinition,
        tokens: EdgeChromeTokens
    ) -> some View {
        let isSelected = skinStore.activeSkinID == skin.id
        let baseColor = EdgeChromePalette.color(hexString: skin.palette.baseHex)
        let surfaceColor = EdgeChromePalette.color(hexString: skin.palette.surfaceHex)
        let accentColor = EdgeChromePalette.color(hexString: skin.palette.accentHex)
        let accentSecondary = EdgeChromePalette.color(hexString: skin.palette.accentSecondaryHex)
        let primaryText = EdgeChromePalette.color(hexString: skin.palette.primaryTextHex)
        let scrimColor = EdgeChromePalette.color(
            hexString: skin.background?.scrimHex ?? skin.palette.baseHex
        )
        let bgOpacity = skin.background?.opacity ?? EdgeSkinBackground.defaultOpacity
        let previewImage = EdgeSkinBackgroundCache.shared.thumbnailImage(for: skin, skinStore: skinStore)
        let posterVerticalFraction: CGFloat = {
            switch skin.background?.alignment ?? .bottom {
            case .top, .topLeading, .topTrailing:
                return 0.0
            case .center, .leading, .trailing:
                return 0.50
            case .bottom, .bottomLeading, .bottomTrailing:
                return 0.60
            }
        }()
        let surfaceStyle = skin.material.resolvedSurfaceStyle

        return VStack(alignment: .leading, spacing: 0) {
            // Portrait poster preview (186pt height, layout-neutral full-bleed background so artwork stars)
            VStack(alignment: .leading, spacing: 4) {
                // Minimal top chrome confined strictly to top 36pt — leaves lower 70%+ character artwork unobstructed
                HStack(spacing: 4) {
                    Text(surfaceStyle.shortLabel)
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(skin.isDark ? Color.white.opacity(0.92) : primaryText)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 1.5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(scrimColor.opacity(skin.isDark ? 0.54 : 0.68))
                        )
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(primaryText.opacity(0.18), lineWidth: 0.5)
                        )

                    Spacer(minLength: 4)

                    if isSelected {
                        HStack(spacing: 2.5) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 8.5, weight: .bold))
                            Text("使用中")
                                .font(.system(size: 8.5, weight: .semibold))
                        }
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(accentColor.opacity(0.94))
                        )
                        .shadow(color: Color.black.opacity(0.32), radius: 2.5, x: 0, y: 1)
                    }
                }
                .frame(height: 15)

                // Whisper-subtle frosted mini search/row hint (height: 18) signaling sidebar context
                HStack(spacing: 5) {
                    if surfaceStyle == .hairline {
                        RoundedRectangle(cornerRadius: 1, style: .continuous)
                            .fill(accentColor)
                            .frame(width: 2, height: 10)
                    } else {
                        Circle()
                            .fill(accentColor)
                            .frame(width: 5, height: 5)
                    }

                    Capsule(style: .continuous)
                        .fill(primaryText.opacity(0.76))
                        .frame(width: 42, height: 2.5)

                    Spacer(minLength: 4)

                    Capsule(style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [accentColor.opacity(0.92), accentSecondary.opacity(0.85)],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: 14, height: 3.5)
                }
                .padding(.horizontal, 6.5)
                .frame(height: 18)
                .background {
                    if surfaceStyle == .cards {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(surfaceColor.opacity(skin.isDark ? 0.38 : 0.52))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(
                                        skin.isDark ? Color.white.opacity(0.18) : Color.white.opacity(0.78),
                                        lineWidth: 0.5
                                    )
                            )
                    } else {
                        VStack(spacing: 0) {
                            Spacer(minLength: 0)
                            Rectangle()
                                .fill(primaryText.opacity(0.22))
                                .frame(height: 0.5)
                        }
                    }
                }

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 7)
            .padding(.top, 6.5)
            .padding(.bottom, 6)
            .frame(maxWidth: .infinity)
            .frame(height: 186, alignment: .topLeading)
            .background {
                ZStack {
                    LinearGradient(
                        colors: [baseColor, surfaceColor],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )

                    if let previewImage {
                        GeometryReader { geo in
                            let imgSize = previewImage.size
                            let scale = max(
                                geo.size.width / max(1, imgSize.width),
                                geo.size.height / max(1, imgSize.height)
                            )
                            let scaledW = imgSize.width * scale
                            let scaledH = imgSize.height * scale
                            let overflowY = max(0, scaledH - geo.size.height)

                            Image(nsImage: previewImage)
                                .resizable()
                                .interpolation(.high)
                                .frame(width: scaledW, height: scaledH)
                                .offset(y: -overflowY * posterVerticalFraction)
                                .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
                                .clipped()
                        }
                        .opacity(min(0.98, max(0.86, bgOpacity + 0.12)))
                    }

                    // Feather-light top + bottom vignette so character/scenery stays vibrant and unobstructed
                    LinearGradient(
                        stops: [
                            .init(color: scrimColor.opacity(0.42), location: 0.00),
                            .init(color: scrimColor.opacity(0.04), location: 0.28),
                            .init(color: Color.clear, location: 0.56),
                            .init(color: scrimColor.opacity(0.26), location: 1.00),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(
                        isSelected ? accentColor.opacity(0.84) : primaryText.opacity(0.14),
                        lineWidth: isSelected ? 1.25 : 0.6
                    )
                    .allowsHitTesting(false)
            )
            .padding([.top, .horizontal], 5)

            // Compact poster footer: full-width title & subtitle + streamlined export/apply controls
            VStack(alignment: .leading, spacing: 5) {
                VStack(alignment: .leading, spacing: 1.5) {
                    HStack(spacing: 4) {
                        Text(skin.name)
                            .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(tokens.primaryText)
                            .lineLimit(1)

                        if !skin.isBuiltIn {
                            Text("自定义")
                                .font(.system(size: 8, weight: .semibold))
                                .foregroundStyle(accentColor)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(accentColor.opacity(tokens.isDark ? 0.18 : 0.12))
                                )
                        }
                    }

                    Text(skin.subtitle.isEmpty ? skin.id : skin.subtitle)
                        .font(.system(size: 9.5))
                        .foregroundStyle(tokens.tertiaryText)
                        .lineLimit(1)
                }

                HStack(alignment: .center, spacing: 4) {
                    HStack(spacing: 2.5) {
                        Circle()
                            .fill(accentColor)
                            .frame(width: 6, height: 6)
                        Circle()
                            .fill(accentSecondary)
                            .frame(width: 6, height: 6)
                    }

                    Spacer(minLength: 2)

                    Button {
                        exportSkinArchive(skin)
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 9.5, weight: .medium))
                    }
                    .buttonStyle(EdgeIconButtonStyle(size: 20))
                    .help("导出「\(skin.name)」为 .edgedeckskin")

                    if !skin.isBuiltIn {
                        Button {
                            deleteCustomSkin(skin)
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 9.5, weight: .medium))
                        }
                        .buttonStyle(EdgeIconButtonStyle(size: 20))
                        .help("删除自定义皮肤「\(skin.name)」")
                        .accessibilityIdentifier("edgedeck.skins.delete.\(skin.id)")
                    }

                    if isSelected {
                        Text("已应用")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(accentColor)
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 2.5)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(accentColor.opacity(tokens.isDark ? 0.18 : 0.12))
                            )
                    } else {
                        Button("应用") {
                            applySkin(skin)
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(tokens.accent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(tokens.accent.opacity(tokens.isDark ? 0.16 : 0.10))
                        )
                    }
                }
            }
            .padding(.horizontal, 7.5)
            .padding(.top, 6.5)
            .padding(.bottom, 7.5)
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
                    isSelected ? accentColor.opacity(0.80) : tokens.hairline,
                    lineWidth: isSelected ? 1.3 : 0.65
                )
                .allowsHitTesting(false)
        }
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onTapGesture {
            applySkin(skin)
        }
        .contextMenu {
            ForEach(EdgeDockSide.allCases) { side in
                Button("只用\(side == .left ? "左栏" : side == .right ? "右栏" : "顶栏")") {
                    if skinStore.selectEdgeSkin(id: skin.id, for: side) {
                        onSkinApplied?(skinStore.activeSkin)
                        showStatus("已单独应用「\(skin.name)」", isError: false)
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("edgedeck.skins.card.\(skin.id)")
    }

    // MARK: - 2B. Classic Palette & Material Skins Grid (12 Presets + Custom Palette Skins)

    private func paletteSkinsSection(tokens: EdgeChromeTokens) -> some View {
        let items = paletteSkins
        return VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .center, spacing: 6) {
                Text("纯色与材质皮肤")
                    .font(.system(size: 12.5, weight: .semibold))
                    .tracking(-0.15)
                    .foregroundStyle(tokens.primaryText)

                Text("\(items.count) 款")
                    .font(.system(size: 10, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(tokens.secondaryText)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Capsule(style: .continuous).fill(tokens.subtleSurface))

                Spacer(minLength: 4)
            }

            LazyVGrid(columns: Self.galleryColumns, spacing: 8) {
                ForEach(items) { skin in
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
        .contextMenu {
            ForEach(EdgeDockSide.allCases) { side in
                Button("只用\(side == .left ? "左栏" : side == .right ? "右栏" : "顶栏")") {
                    if skinStore.selectEdgeSkin(id: skin.id, for: side) {
                        onSkinApplied?(skinStore.activeSkin)
                        showStatus("已单独应用「\(skin.name)」", isError: false)
                    }
                }
            }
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
                        title: "默认玻璃不透明度",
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
        exportSkinArchive(exportable)
    }

    private func exportSkinArchive(_ skin: EdgeSkinDefinition) {
        let suggestedID = EdgeSkinSanitizer.sanitizeIdentifier(skin.id)

        let panel = NSSavePanel()
        panel.title = "导出 EdgeDeck 皮肤包"
        panel.prompt = "导出"
        panel.canCreateDirectories = true
        var allowed: [UTType] = [.zip, .json]
        if let skinType = UTType(filenameExtension: "edgedeckskin") {
            allowed.insert(skinType, at: 0)
        }
        panel.allowedContentTypes = allowed
        panel.nameFieldStringValue = "\(suggestedID).edgedeckskin"

        guard panel.runModal() == .OK, let destinationURL = panel.url else { return }
        do {
            if destinationURL.pathExtension.lowercased() == "json" {
                try skinStore.exportSkinJSON(skin, to: destinationURL)
            } else {
                try skinStore.exportSkinArchive(skin, to: destinationURL)
            }
            showStatus("已导出皮肤包：\(destinationURL.lastPathComponent)", isError: false)
        } catch {
            showStatus("导出失败：\(error.localizedDescription)", isError: true)
        }
    }

    private func importSkinPackage() {
        let panel = NSOpenPanel()
        panel.title = "导入 EdgeDeck 皮肤包 (.edgedeckskin / .json)"
        panel.prompt = "导入"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        var allowed: [UTType] = [.zip, .json]
        if let skinType = UTType(filenameExtension: "edgedeckskin") {
            allowed.insert(skinType, at: 0)
        }
        panel.allowedContentTypes = allowed

        guard panel.runModal() == .OK, let sourceURL = panel.url else { return }
        let ext = sourceURL.pathExtension.lowercased()
        guard ext == "edgedeckskin" || ext == "zip" || ext == "json" else {
            showStatus("仅支持导入 .edgedeckskin、.zip 或 .json 皮肤文件", isError: true)
            return
        }
        do {
            let imported = try skinStore.importSkin(from: sourceURL)
            EdgeSkinBackgroundCache.shared.purge()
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

// MARK: - Reusable Live Transparency Controls (Wallpaper & Sidebar Glass)

/// Apple-native reusable real-time transparency sliders for both the Skin Marketplace live card
/// and the Sidebar's inline ⚙️ Settings drawer.
/// Dragging updates in-memory live previews at 60fps with ZERO UserDefaults disk writes;
/// persistence happens strictly on drag release (`editing == false`) or explicit Reset.
@MainActor
public struct EdgeSkinOpacityControlsView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var envActiveSkin

    @ObservedObject public var preferences: EdgeDeckPreferences
    @ObservedObject public var skinStore: EdgeSkinStore
    public let compact: Bool

    @State private var wallpaperDraft: Double
    @State private var panelOpacityDraft: Double
    @State private var isEditingWallpaper: Bool = false
    @State private var isEditingPanelOpacity: Bool = false
    @State private var hasPendingWallpaperCommit: Bool = false
    @State private var hasPendingPanelCommit: Bool = false

    public init(
        preferences: EdgeDeckPreferences = .shared,
        skinStore: EdgeSkinStore = .shared,
        compact: Bool = false
    ) {
        self.preferences = preferences
        self.skinStore = skinStore
        self.compact = compact
        let activeDefaultPanel = EdgeDeckPreferences.clampSkinPanelOpacity(
            EdgeSkinSanitizer.sanitize(skinStore.activeSkin).material.baseTintOpacity
        )
        self._wallpaperDraft = State(initialValue: preferences.effectiveSkinBackgroundIntensity)
        self._panelOpacityDraft = State(
            initialValue: preferences.effectiveSkinPanelOpacity(defaultOpacity: activeDefaultPanel)
        )
    }

    private var activeSkin: EdgeSkinDefinition {
        envActiveSkin ?? skinStore.activeSkin
    }

    private var tokens: EdgeChromeTokens {
        EdgeChromePalette.tokens(
            for: appearanceMode,
            activeSkin: activeSkin,
            colorScheme: colorScheme
        )
    }

    private var activeSkinDefaultPanelOpacity: Double {
        EdgeDeckPreferences.clampSkinPanelOpacity(activeSkin.material.baseTintOpacity)
    }

    private var currentWallpaperIntensity: Double {
        isEditingWallpaper
            ? wallpaperDraft
            : preferences.effectiveSkinBackgroundIntensity
    }

    private var currentPanelOpacity: Double {
        isEditingPanelOpacity
            ? panelOpacityDraft
            : preferences.effectiveSkinPanelOpacity(defaultOpacity: activeSkinDefaultPanelOpacity)
    }

    private var isUsingDefaultPanelOpacity: Bool {
        (preferences.liveSkinPanelOpacityPreview ?? preferences.skinPanelOpacityOverride) == nil
    }

    private var wallpaperBinding: Binding<Double> {
        Binding(
            get: { currentWallpaperIntensity },
            set: { newValue in
                let clamped = EdgeDeckPreferences.clampSkinBackgroundIntensity(newValue)
                wallpaperDraft = clamped
                hasPendingWallpaperCommit = true
                preferences.liveSkinBackgroundIntensityPreview = clamped
            }
        )
    }

    private var panelOpacityBinding: Binding<Double> {
        Binding(
            get: { currentPanelOpacity },
            set: { newValue in
                let clamped = EdgeDeckPreferences.clampSkinPanelOpacity(newValue)
                panelOpacityDraft = clamped
                hasPendingPanelCommit = true
                preferences.liveSkinPanelOpacityPreview = clamped
            }
        )
    }

    public var body: some View {
        let resolvedTokens = tokens
        let hasWallpaper = activeSkin.hasBackgroundImage
        let wallpaperPercent = Int((currentWallpaperIntensity * 100).rounded())
        let panelPercent = Int((currentPanelOpacity * 100).rounded())

        VStack(alignment: .leading, spacing: compact ? 8 : 10) {
            // Header + conditional Reset
            HStack(alignment: .center, spacing: 6) {
                Image(systemName: "circle.lefthalf.filled")
                    .font(.system(size: compact ? 11 : 12, weight: .semibold))
                    .foregroundStyle(resolvedTokens.accent)

                VStack(alignment: .leading, spacing: 1) {
                    Text(compact ? "实时透明度" : "实时透明度控制")
                        .font(.system(size: compact ? 11.5 : 12.5, weight: .semibold))
                        .foregroundStyle(resolvedTokens.primaryText)

                    if !compact {
                        Text("拖动即实时生效，无需另存自定义皮肤")
                            .font(.system(size: 10))
                            .foregroundStyle(resolvedTokens.secondaryText)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 4)

                if preferences.hasCustomOpacityOverrides {
                    if compact {
                        Button("重置") {
                            resetOverrides()
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(resolvedTokens.accent)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .background(
                            Capsule(style: .continuous)
                                .fill(resolvedTokens.accent.opacity(resolvedTokens.isDark ? 0.16 : 0.11))
                        )
                        .accessibilityIdentifier("edgedeck.skins.opacity.reset")
                    } else {
                        Button("重置") {
                            resetOverrides()
                        }
                        .buttonStyle(EdgeTextActionButtonStyle())
                        .accessibilityIdentifier("edgedeck.skins.opacity.reset")
                    }
                }
            }

            // Slider 1: Wallpaper Background Opacity (0%–120%)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text("壁纸透明度")
                        .font(.system(size: compact ? 10.5 : 11, weight: .medium))
                        .foregroundStyle(hasWallpaper ? resolvedTokens.secondaryText : resolvedTokens.tertiaryText)

                    Spacer(minLength: 4)

                    Text(wallpaperPercent == 0 ? "隐藏" : "\(wallpaperPercent)%")
                        .font(.system(size: compact ? 10 : 10.5, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(hasWallpaper ? resolvedTokens.primaryText : resolvedTokens.tertiaryText)
                }

                Slider(
                    value: wallpaperBinding,
                    in: EdgeDeckPreferences.skinBackgroundIntensityRange,
                    step: 0.05
                ) { editing in
                    isEditingWallpaper = editing
                    if !editing {
                        preferences.liveSkinBackgroundIntensityPreview = nil
                        if hasPendingWallpaperCommit {
                            hasPendingWallpaperCommit = false
                            let clamped = EdgeDeckPreferences.clampSkinBackgroundIntensity(wallpaperDraft)
                            if abs(preferences.skinBackgroundIntensity - clamped) > 0.001 {
                                preferences.skinBackgroundIntensity = clamped
                            }
                        }
                    }
                }
                .controlSize(.small)
                .tint(resolvedTokens.accent)
                .disabled(!hasWallpaper)
                .opacity(hasWallpaper ? 1.0 : 0.55)
                .accessibilityIdentifier("edgedeck.skins.wallpaperIntensitySlider")

                if !hasWallpaper {
                    Text("当前为纯色皮肤，切换壁纸皮肤后生效")
                        .font(.system(size: 9.5))
                        .foregroundStyle(resolvedTokens.tertiaryText)
                        .lineLimit(1)
                }
            }

            // Slider 2: Sidebar Glass Opacity (40%–100%, works on every skin)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text("侧栏玻璃不透明度")
                        .font(.system(size: compact ? 10.5 : 11, weight: .medium))
                        .foregroundStyle(resolvedTokens.secondaryText)

                    Spacer(minLength: 4)

                    if isUsingDefaultPanelOpacity {
                        Text("默认")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(resolvedTokens.secondaryText)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(resolvedTokens.subtleSurface)
                            )
                    }

                    Text("\(panelPercent)%")
                        .font(.system(size: compact ? 10 : 10.5, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(resolvedTokens.primaryText)
                }

                Slider(
                    value: panelOpacityBinding,
                    in: EdgeDeckPreferences.skinPanelOpacityRange,
                    step: 0.02
                ) { editing in
                    isEditingPanelOpacity = editing
                    if !editing {
                        preferences.liveSkinPanelOpacityPreview = nil
                        if hasPendingPanelCommit {
                            hasPendingPanelCommit = false
                            let clamped = EdgeDeckPreferences.clampSkinPanelOpacity(panelOpacityDraft)
                            if preferences.skinPanelOpacityOverride.map({ abs($0 - clamped) > 0.001 }) ?? true {
                                preferences.skinPanelOpacityOverride = clamped
                            }
                        }
                    }
                }
                .controlSize(.small)
                .tint(resolvedTokens.accent)
                .accessibilityIdentifier("edgedeck.skins.panelOpacitySlider")
            }
        }
    }

    private func resetOverrides() {
        hasPendingWallpaperCommit = false
        hasPendingPanelCommit = false
        isEditingWallpaper = false
        isEditingPanelOpacity = false
        preferences.resetOpacityOverrides()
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

            EdgeSkinOpacityControlsView(
                preferences: preferences,
                skinStore: skinStore,
                compact: true
            )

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
