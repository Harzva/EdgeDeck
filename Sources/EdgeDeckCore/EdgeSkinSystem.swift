import AppKit
import Combine
import Darwin
import Foundation

public enum EdgeSkinError: Error, Equatable, LocalizedError, Sendable {
    case fileTooLarge(Int)
    case invalidUTF8
    case invalidJSON(String)
    case invalidSkinID(String)
    case builtInSkinReadOnly(String)
    case skinNotFound(String)
    case invalidBackgroundPath(String)
    case backgroundImageTooLarge(Int)
    case invalidArchive(String)
    case archivePathTraversal(String)
    case archiveSymlinkRejected(String)
    case archiveExecutableRejected(String)
    case archiveTooLarge(UInt64)
    case archiveTooManyFiles(Int)
    case io(String)

    public var errorDescription: String? {
        switch self {
        case let .fileTooLarge(size):
            return "Skin JSON exceeds 64 KB limit (\(size) bytes)"
        case .invalidUTF8:
            return "Skin file is not valid UTF-8 text"
        case let .invalidJSON(message):
            return "Invalid skin JSON: \(message)"
        case let .invalidSkinID(id):
            return "Invalid skin identifier: \(id)"
        case let .builtInSkinReadOnly(id):
            return "Built-in skin cannot be overwritten or deleted: \(id)"
        case let .skinNotFound(id):
            return "Skin not found: \(id)"
        case let .invalidBackgroundPath(path):
            return "Invalid or disallowed skin background path: \(path)"
        case let .backgroundImageTooLarge(size):
            return "Skin background image exceeds 4 MB limit (\(size) bytes)"
        case let .invalidArchive(message):
            return "Invalid skin archive: \(message)"
        case let .archivePathTraversal(entry):
            return "Skin archive rejected due to unsafe path: \(entry)"
        case let .archiveSymlinkRejected(entry):
            return "Skin archive rejected due to symbolic link entry: \(entry)"
        case let .archiveExecutableRejected(entry):
            return "Skin archive rejected due to executable or script entry: \(entry)"
        case let .archiveTooLarge(size):
            return "Skin archive exceeds 5 MB limit (\(size) bytes)"
        case let .archiveTooManyFiles(count):
            return "Skin archive exceeds 16-file limit (\(count) files)"
        case let .io(message):
            return message
        }
    }
}

public enum EdgeSkinMaterialStyle: String, CaseIterable, Codable, Equatable, Identifiable, Sendable {
    case hudWindow
    case sidebar
    case popover
    case underWindowBackground
    case headerView

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .hudWindow: return "深邃浮层 (HUD)"
        case .sidebar: return "侧栏磨砂 (Sidebar)"
        case .popover: return "通透气泡 (Popover)"
        case .underWindowBackground: return "窗口底层 (UnderWindow)"
        case .headerView: return "标题玻璃 (HeaderView)"
        }
    }

    public var nsVisualEffectMaterial: NSVisualEffectView.Material {
        switch self {
        case .hudWindow: return .hudWindow
        case .sidebar: return .sidebar
        case .popover: return .popover
        case .underWindowBackground: return .underWindowBackground
        case .headerView: return .headerView
        }
    }
}

public struct EdgeSkinPalette: Codable, Equatable, Sendable {
    public var baseHex: String
    public var surfaceHex: String
    public var elevatedHex: String
    public var accentHex: String
    public var accentSecondaryHex: String
    public var primaryTextHex: String
    public var secondaryTextHex: String

    public init(
        baseHex: String,
        surfaceHex: String,
        elevatedHex: String,
        accentHex: String,
        accentSecondaryHex: String,
        primaryTextHex: String,
        secondaryTextHex: String
    ) {
        self.baseHex = baseHex
        self.surfaceHex = surfaceHex
        self.elevatedHex = elevatedHex
        self.accentHex = accentHex
        self.accentSecondaryHex = accentSecondaryHex
        self.primaryTextHex = primaryTextHex
        self.secondaryTextHex = secondaryTextHex
    }
}

public enum EdgeSurfaceStyle: String, CaseIterable, Codable, Equatable, Identifiable, Sendable {
    case cards
    case hairline

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .cards: return "卡片容器"
        case .hairline: return "极简三线框"
        }
    }

    public var shortLabel: String {
        switch self {
        case .cards: return "卡片"
        case .hairline: return "三线"
        }
    }
}

public enum EdgeSurfaceStyleOverride: String, CaseIterable, Codable, Equatable, Identifiable, Sendable {
    case followSkin
    case cards
    case hairline

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .followSkin: return "跟随皮肤"
        case .cards: return "卡片"
        case .hairline: return "三线"
        }
    }
}

public struct EdgeSkinMaterial: Codable, Equatable, Sendable {
    public var style: EdgeSkinMaterialStyle
    public var baseTintOpacity: Double
    public var rimOpacity: Double
    public var hairlineOpacity: Double
    public var surfaceStyle: EdgeSurfaceStyle?

    public var resolvedSurfaceStyle: EdgeSurfaceStyle {
        surfaceStyle ?? .cards
    }

    public init(
        style: EdgeSkinMaterialStyle = .hudWindow,
        baseTintOpacity: Double = 0.90,
        rimOpacity: Double = 0.14,
        hairlineOpacity: Double = 0.10,
        surfaceStyle: EdgeSurfaceStyle? = nil
    ) {
        self.style = style
        self.baseTintOpacity = baseTintOpacity
        self.rimOpacity = rimOpacity
        self.hairlineOpacity = hairlineOpacity
        self.surfaceStyle = surfaceStyle
    }

    private enum CodingKeys: String, CodingKey {
        case style
        case baseTintOpacity
        case rimOpacity
        case hairlineOpacity
        case surfaceStyle
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawStyle = try container.decodeIfPresent(String.self, forKey: .style)
        self.style = rawStyle.flatMap(EdgeSkinMaterialStyle.init(rawValue:)) ?? .hudWindow
        self.baseTintOpacity = try container.decodeIfPresent(Double.self, forKey: .baseTintOpacity) ?? 0.90
        self.rimOpacity = try container.decodeIfPresent(Double.self, forKey: .rimOpacity) ?? 0.14
        self.hairlineOpacity = try container.decodeIfPresent(Double.self, forKey: .hairlineOpacity) ?? 0.10
        if let rawSurfaceStyle = try? container.decodeIfPresent(String.self, forKey: .surfaceStyle) {
            let trimmed = rawSurfaceStyle.trimmingCharacters(in: .whitespacesAndNewlines)
            self.surfaceStyle = EdgeSurfaceStyle(rawValue: trimmed)
        } else {
            self.surfaceStyle = nil
        }
    }
}

public struct EdgeSkinLiquid: Codable, Equatable, Sendable {
    public var bulgeIntensity: Double
    public var bulgeSpread: Double
    public var glowOpacity: Double

    public init(
        bulgeIntensity: Double = 1.0,
        bulgeSpread: Double = 1.0,
        glowOpacity: Double = 0.35
    ) {
        self.bulgeIntensity = bulgeIntensity
        self.bulgeSpread = bulgeSpread
        self.glowOpacity = glowOpacity
    }

    private enum CodingKeys: String, CodingKey {
        case bulgeIntensity
        case bulgeSpread
        case glowOpacity
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.bulgeIntensity = try container.decodeIfPresent(Double.self, forKey: .bulgeIntensity) ?? 1.0
        self.bulgeSpread = try container.decodeIfPresent(Double.self, forKey: .bulgeSpread) ?? 1.0
        self.glowOpacity = try container.decodeIfPresent(Double.self, forKey: .glowOpacity) ?? 0.35
    }
}

public enum EdgeSkinBackgroundContentMode: String, CaseIterable, Codable, Equatable, Identifiable, Sendable {
    case fill
    case fit
    case top
    case bottom

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .fill: return "铺满裁剪 (Fill)"
        case .fit: return "完整适应 (Fit)"
        case .top: return "顶部对齐 (Top)"
        case .bottom: return "底部对齐 (Bottom)"
        }
    }
}

public enum EdgeSkinBackgroundAlignment: String, CaseIterable, Codable, Equatable, Identifiable, Sendable {
    case center
    case top
    case bottom
    case leading
    case trailing
    case topLeading
    case topTrailing
    case bottomLeading
    case bottomTrailing

    public var id: String { rawValue }
}

public struct EdgeSkinBackground: Codable, Equatable, Sendable {
    public static let opacityRange: ClosedRange<Double> = 0.05...0.95
    public static let blurRadiusRange: ClosedRange<Double> = 0.0...24.0
    public static let scrimOpacityRange: ClosedRange<Double> = 0.15...0.92
    public static let defaultOpacity: Double = 0.38
    public static let defaultBlurRadius: Double = 0.0
    public static let defaultScrimOpacity: Double = 0.52
    public static let allowedImageExtensions: Set<String> = ["png", "webp", "jpg", "jpeg", "heic"]
    public static let maxImageBytes: Int = 4_194_304 // 4 MB

    public var imagePath: String
    public var opacity: Double
    public var blurRadius: Double
    public var scrimHex: String?
    public var scrimOpacity: Double
    public var contentMode: EdgeSkinBackgroundContentMode
    public var alignment: EdgeSkinBackgroundAlignment

    public init(
        imagePath: String,
        opacity: Double = EdgeSkinBackground.defaultOpacity,
        blurRadius: Double = EdgeSkinBackground.defaultBlurRadius,
        scrimHex: String? = nil,
        scrimOpacity: Double = EdgeSkinBackground.defaultScrimOpacity,
        contentMode: EdgeSkinBackgroundContentMode = .fill,
        alignment: EdgeSkinBackgroundAlignment = .center
    ) {
        self.imagePath = imagePath
        self.opacity = opacity
        self.blurRadius = blurRadius
        self.scrimHex = scrimHex
        self.scrimOpacity = scrimOpacity
        self.contentMode = contentMode
        self.alignment = alignment
    }

    private enum CodingKeys: String, CodingKey {
        case imagePath
        case opacity
        case blurRadius
        case scrimHex
        case scrimOpacity
        case contentMode
        case alignment
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.imagePath = try container.decode(String.self, forKey: .imagePath)
        self.opacity = try container.decodeIfPresent(Double.self, forKey: .opacity) ?? Self.defaultOpacity
        self.blurRadius = try container.decodeIfPresent(Double.self, forKey: .blurRadius) ?? Self.defaultBlurRadius
        self.scrimHex = try container.decodeIfPresent(String.self, forKey: .scrimHex)
        self.scrimOpacity = try container.decodeIfPresent(Double.self, forKey: .scrimOpacity) ?? Self.defaultScrimOpacity
        let rawContentMode = try container.decodeIfPresent(String.self, forKey: .contentMode)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.contentMode = rawContentMode.flatMap(EdgeSkinBackgroundContentMode.init(rawValue:)) ?? .fill
        let rawAlignment = try container.decodeIfPresent(String.self, forKey: .alignment)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.alignment = rawAlignment.flatMap(EdgeSkinBackgroundAlignment.init(rawValue:)) ?? .center
    }

    /// Validates a skin-relative background image path. Rejects `..`, `.`, leading `/`, `\`, `://`,
    /// control characters, empty segments, and non-whitelisted image extensions.
    public static func sanitizeImagePath(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.count <= 240,
              !trimmed.hasPrefix("/"),
              !trimmed.hasPrefix("\\"),
              !trimmed.hasPrefix("~"),
              !trimmed.contains("\\"),
              !trimmed.contains("://"),
              !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            return nil
        }
        let segments = trimmed.split(separator: "/", omittingEmptySubsequences: false)
        guard !segments.isEmpty else { return nil }
        for seg in segments {
            if seg.isEmpty || seg == "." || seg == ".." || seg.hasPrefix("._") {
                return nil
            }
        }
        let ext = URL(fileURLWithPath: trimmed).pathExtension.lowercased()
        guard allowedImageExtensions.contains(ext) else {
            return nil
        }
        return trimmed
    }
}

public struct EdgeSkinDefinition: Codable, Equatable, Identifiable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var id: String
    public var name: String
    public var subtitle: String
    public var author: String
    public var isDark: Bool
    public var palette: EdgeSkinPalette
    public var material: EdgeSkinMaterial
    public var liquid: EdgeSkinLiquid
    public var background: EdgeSkinBackground?
    public var isBuiltIn: Bool

    public init(
        schemaVersion: Int = EdgeSkinDefinition.currentSchemaVersion,
        id: String,
        name: String,
        subtitle: String = "",
        author: String = "EdgeDeck",
        isDark: Bool = true,
        palette: EdgeSkinPalette,
        material: EdgeSkinMaterial = EdgeSkinMaterial(),
        liquid: EdgeSkinLiquid = EdgeSkinLiquid(),
        background: EdgeSkinBackground? = nil,
        isBuiltIn: Bool = false
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.name = name
        self.subtitle = subtitle
        self.author = author
        self.isDark = isDark
        self.palette = palette
        self.material = material
        self.liquid = liquid
        self.background = background
        self.isBuiltIn = isBuiltIn
    }

    public var hasBackgroundImage: Bool {
        background != nil
    }

    public var nsAppearanceName: NSAppearance.Name {
        isDark ? .darkAqua : .aqua
    }

    public func effectiveSurfaceStyle(override: EdgeSurfaceStyleOverride) -> EdgeSurfaceStyle {
        switch override {
        case .followSkin:
            return material.resolvedSurfaceStyle
        case .cards:
            return .cards
        case .hairline:
            return .hairline
        }
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case id
        case name
        case subtitle
        case author
        case isDark
        case palette
        case material
        case liquid
        case background
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? Self.currentSchemaVersion
        self.id = try container.decode(String.self, forKey: .id)
        self.name = try container.decodeIfPresent(String.self, forKey: .name) ?? self.id
        self.subtitle = try container.decodeIfPresent(String.self, forKey: .subtitle) ?? ""
        self.author = try container.decodeIfPresent(String.self, forKey: .author) ?? "Custom"
        self.isDark = try container.decodeIfPresent(Bool.self, forKey: .isDark) ?? true
        self.palette = try container.decode(EdgeSkinPalette.self, forKey: .palette)
        self.material = try container.decodeIfPresent(EdgeSkinMaterial.self, forKey: .material) ?? EdgeSkinMaterial()
        self.liquid = try container.decodeIfPresent(EdgeSkinLiquid.self, forKey: .liquid) ?? EdgeSkinLiquid()
        self.background = try container.decodeIfPresent(EdgeSkinBackground.self, forKey: .background)
        self.isBuiltIn = false
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(subtitle, forKey: .subtitle)
        try container.encode(author, forKey: .author)
        try container.encode(isDark, forKey: .isDark)
        try container.encode(palette, forKey: .palette)
        try container.encode(material, forKey: .material)
        try container.encode(liquid, forKey: .liquid)
        try container.encodeIfPresent(background, forKey: .background)
    }
}

public struct EdgeSkinRGB: Equatable, Sendable {
    public let r: Double
    public let g: Double
    public let b: Double

    public init(r: Double, g: Double, b: Double) {
        self.r = min(max(r.isFinite ? r : 0, 0), 1)
        self.g = min(max(g.isFinite ? g : 0, 0), 1)
        self.b = min(max(b.isFinite ? b : 0, 0), 1)
    }

    public var uint32Hex: UInt32 {
        let red = UInt32((r * 255.0).rounded()) & 0xFF
        let green = UInt32((g * 255.0).rounded()) & 0xFF
        let blue = UInt32((b * 255.0).rounded()) & 0xFF
        return (red << 16) | (green << 8) | blue
    }

    public var hexString: String {
        String(format: "#%06X", uint32Hex)
    }
}

public struct EdgeSkinSanitizeResult: Equatable, Sendable {
    public let skin: EdgeSkinDefinition
    public let adjustments: [String]

    public init(skin: EdgeSkinDefinition, adjustments: [String]) {
        self.skin = skin
        self.adjustments = adjustments
    }
}

public enum EdgeSkinSanitizer {
    public static let baseTintOpacityRange: ClosedRange<Double> = 0.35...0.98
    public static let rimOpacityRange: ClosedRange<Double> = 0.0...1.0
    public static let hairlineOpacityRange: ClosedRange<Double> = 0.0...0.8
    public static let bulgeIntensityRange: ClosedRange<Double> = 0.0...1.5
    public static let bulgeSpreadRange: ClosedRange<Double> = 0.5...1.5
    public static let glowOpacityRange: ClosedRange<Double> = 0.0...1.0
    public static let backgroundOpacityRange: ClosedRange<Double> = EdgeSkinBackground.opacityRange
    public static let backgroundBlurRadiusRange: ClosedRange<Double> = EdgeSkinBackground.blurRadiusRange
    public static let backgroundScrimOpacityRange: ClosedRange<Double> = EdgeSkinBackground.scrimOpacityRange
    public static let maxBackgroundImageBytes: Int = EdgeSkinBackground.maxImageBytes
    public static let maxSkinArchiveBytes: UInt64 = 5_242_880 // 5 MB
    public static let maxSkinArchiveFileCount: Int = 16
    public static let minimumTextContrastRatio: Double = 3.0
    public static let maxSkinJSONBytes: Int = 65_536

    public static func parseHex(_ raw: String) -> EdgeSkinRGB? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("#") {
            cleaned.removeFirst()
        }
        if cleaned.count == 3 {
            let chars = Array(cleaned)
            cleaned = String([chars[0], chars[0], chars[1], chars[1], chars[2], chars[2]])
        }
        guard cleaned.count == 6,
              cleaned.unicodeScalars.allSatisfy({
                  ($0.value >= 48 && $0.value <= 57)
                      || ($0.value >= 65 && $0.value <= 70)
                      || ($0.value >= 97 && $0.value <= 102)
              }),
              let value = UInt32(cleaned, radix: 16) else {
            return nil
        }
        let r = Double((value >> 16) & 0xFF) / 255.0
        let g = Double((value >> 8) & 0xFF) / 255.0
        let b = Double(value & 0xFF) / 255.0
        return EdgeSkinRGB(r: r, g: g, b: b)
    }

    public static func hexUInt32(_ raw: String, fallback: UInt32 = 0x06060A) -> UInt32 {
        parseHex(raw)?.uint32Hex ?? fallback
    }

    public static func relativeLuminance(of rgb: EdgeSkinRGB) -> Double {
        func linearize(_ channel: Double) -> Double {
            channel <= 0.04045 ? (channel / 12.92) : pow((channel + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearize(rgb.r) + 0.7152 * linearize(rgb.g) + 0.0722 * linearize(rgb.b)
    }

    public static func contrastRatio(hex1: String, hex2: String) -> Double {
        guard let c1 = parseHex(hex1), let c2 = parseHex(hex2) else { return 1.0 }
        let l1 = relativeLuminance(of: c1)
        let l2 = relativeLuminance(of: c2)
        let lighter = max(l1, l2)
        let darker = min(l1, l2)
        return (lighter + 0.05) / (darker + 0.05)
    }

    public static func sanitize(_ skin: EdgeSkinDefinition) -> EdgeSkinDefinition {
        sanitizeWithDiagnostics(skin).skin
    }

    public static func sanitizeWithDiagnostics(_ skin: EdgeSkinDefinition) -> EdgeSkinSanitizeResult {
        var adjustments: [String] = []
        let fallbackPalette = skin.isDark ? EdgeSkinPresets.obsidian.palette : EdgeSkinPresets.porcelain.palette

        let resolvedSchemaVersion: Int
        if skin.schemaVersion == EdgeSkinDefinition.currentSchemaVersion {
            resolvedSchemaVersion = skin.schemaVersion
        } else {
            resolvedSchemaVersion = EdgeSkinDefinition.currentSchemaVersion
            adjustments.append("schemaVersion normalized to \(resolvedSchemaVersion)")
        }

        let resolvedID = sanitizeIdentifier(skin.id)
        if resolvedID != skin.id {
            adjustments.append("id normalized to \(resolvedID)")
        }

        let resolvedName = sanitizeLabel(skin.name, fallback: resolvedID, maxLength: 48)
        let resolvedSubtitle = sanitizeLabel(skin.subtitle, fallback: "", maxLength: 120)
        let resolvedAuthor = sanitizeLabel(skin.author, fallback: "Custom", maxLength: 48)

        let baseHex = sanitizeHex(skin.palette.baseHex, fallback: fallbackPalette.baseHex, label: "palette.baseHex", adjustments: &adjustments)
        let surfaceHex = sanitizeHex(skin.palette.surfaceHex, fallback: fallbackPalette.surfaceHex, label: "palette.surfaceHex", adjustments: &adjustments)
        let elevatedHex = sanitizeHex(skin.palette.elevatedHex, fallback: fallbackPalette.elevatedHex, label: "palette.elevatedHex", adjustments: &adjustments)
        let accentHex = sanitizeHex(skin.palette.accentHex, fallback: fallbackPalette.accentHex, label: "palette.accentHex", adjustments: &adjustments)
        let accentSecondaryHex = sanitizeHex(skin.palette.accentSecondaryHex, fallback: fallbackPalette.accentSecondaryHex, label: "palette.accentSecondaryHex", adjustments: &adjustments)
        var primaryTextHex = sanitizeHex(skin.palette.primaryTextHex, fallback: fallbackPalette.primaryTextHex, label: "palette.primaryTextHex", adjustments: &adjustments)
        var secondaryTextHex = sanitizeHex(skin.palette.secondaryTextHex, fallback: fallbackPalette.secondaryTextHex, label: "palette.secondaryTextHex", adjustments: &adjustments)

        if contrastRatio(hex1: primaryTextHex, hex2: baseHex) < minimumTextContrastRatio {
            let repaired = bestContrastTextHex(against: baseHex, preferredLight: "#F7F7FA", preferredDark: "#111116")
            adjustments.append("palette.primaryTextHex contrast < 3.0:1 repaired to \(repaired)")
            primaryTextHex = repaired
        }

        if contrastRatio(hex1: secondaryTextHex, hex2: baseHex) < minimumTextContrastRatio {
            let preferredLight = contrastRatio(hex1: "#B8BCC8", hex2: baseHex) >= minimumTextContrastRatio ? "#B8BCC8" : "#F2F4F8"
            let preferredDark = contrastRatio(hex1: "#454854", hex2: baseHex) >= minimumTextContrastRatio ? "#454854" : "#111116"
            let repaired = bestContrastTextHex(against: baseHex, preferredLight: preferredLight, preferredDark: preferredDark)
            adjustments.append("palette.secondaryTextHex contrast < 3.0:1 repaired to \(repaired)")
            secondaryTextHex = repaired
        }

        let baseTintOpacity = clampFinite(
            skin.material.baseTintOpacity,
            range: baseTintOpacityRange,
            fallback: skin.isDark ? 0.92 : 0.88,
            label: "material.baseTintOpacity",
            adjustments: &adjustments
        )
        let rimOpacity = clampFinite(
            skin.material.rimOpacity,
            range: rimOpacityRange,
            fallback: 0.14,
            label: "material.rimOpacity",
            adjustments: &adjustments
        )
        let hairlineOpacity = clampFinite(
            skin.material.hairlineOpacity,
            range: hairlineOpacityRange,
            fallback: 0.10,
            label: "material.hairlineOpacity",
            adjustments: &adjustments
        )

        let bulgeIntensity = clampFinite(
            skin.liquid.bulgeIntensity,
            range: bulgeIntensityRange,
            fallback: 1.0,
            label: "liquid.bulgeIntensity",
            adjustments: &adjustments
        )
        let bulgeSpread = clampFinite(
            skin.liquid.bulgeSpread,
            range: bulgeSpreadRange,
            fallback: 1.0,
            label: "liquid.bulgeSpread",
            adjustments: &adjustments
        )
        let glowOpacity = clampFinite(
            skin.liquid.glowOpacity,
            range: glowOpacityRange,
            fallback: 0.35,
            label: "liquid.glowOpacity",
            adjustments: &adjustments
        )

        var resolvedBackground: EdgeSkinBackground? = nil
        if let bg = skin.background {
            if let cleanImagePath = EdgeSkinBackground.sanitizeImagePath(bg.imagePath) {
                let bgOpacity = clampFinite(
                    bg.opacity,
                    range: backgroundOpacityRange,
                    fallback: EdgeSkinBackground.defaultOpacity,
                    label: "background.opacity",
                    adjustments: &adjustments
                )
                let bgBlur = clampFinite(
                    bg.blurRadius,
                    range: backgroundBlurRadiusRange,
                    fallback: EdgeSkinBackground.defaultBlurRadius,
                    label: "background.blurRadius",
                    adjustments: &adjustments
                )
                let bgScrimOpacity = clampFinite(
                    bg.scrimOpacity,
                    range: backgroundScrimOpacityRange,
                    fallback: EdgeSkinBackground.defaultScrimOpacity,
                    label: "background.scrimOpacity",
                    adjustments: &adjustments
                )
                var cleanScrimHex: String? = nil
                if let rawScrim = bg.scrimHex?.trimmingCharacters(in: .whitespacesAndNewlines), !rawScrim.isEmpty {
                    if let parsed = parseHex(rawScrim) {
                        cleanScrimHex = parsed.hexString
                    } else {
                        adjustments.append("background.scrimHex invalid hex cleared")
                    }
                }
                resolvedBackground = EdgeSkinBackground(
                    imagePath: cleanImagePath,
                    opacity: bgOpacity,
                    blurRadius: bgBlur,
                    scrimHex: cleanScrimHex,
                    scrimOpacity: bgScrimOpacity,
                    contentMode: bg.contentMode,
                    alignment: bg.alignment
                )
            } else {
                adjustments.append("background.imagePath invalid or disallowed; background removed")
            }
        }

        let cleanSkin = EdgeSkinDefinition(
            schemaVersion: resolvedSchemaVersion,
            id: resolvedID,
            name: resolvedName,
            subtitle: resolvedSubtitle,
            author: resolvedAuthor,
            isDark: skin.isDark,
            palette: EdgeSkinPalette(
                baseHex: baseHex,
                surfaceHex: surfaceHex,
                elevatedHex: elevatedHex,
                accentHex: accentHex,
                accentSecondaryHex: accentSecondaryHex,
                primaryTextHex: primaryTextHex,
                secondaryTextHex: secondaryTextHex
            ),
            material: EdgeSkinMaterial(
                style: skin.material.style,
                baseTintOpacity: baseTintOpacity,
                rimOpacity: rimOpacity,
                hairlineOpacity: hairlineOpacity,
                surfaceStyle: skin.material.surfaceStyle
            ),
            liquid: EdgeSkinLiquid(
                bulgeIntensity: bulgeIntensity,
                bulgeSpread: bulgeSpread,
                glowOpacity: glowOpacity
            ),
            background: resolvedBackground,
            isBuiltIn: skin.isBuiltIn
        )
        return EdgeSkinSanitizeResult(skin: cleanSkin, adjustments: adjustments)
    }

    /// Resolves a relative asset file inside `rootDirectory` with strict symlink-free containment,
    /// regular-file check, and byte-size cap.
    public static func resolveSafeAssetURL(
        relativePath: String,
        inside rootDirectory: URL,
        allowedExtensions: Set<String>,
        maxBytes: Int
    ) -> URL? {
        let trimmed = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.count <= 240,
              !trimmed.hasPrefix("/"),
              !trimmed.hasPrefix("\\"),
              !trimmed.hasPrefix("~"),
              !trimmed.contains("\\"),
              !trimmed.contains("://"),
              !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            return nil
        }
        let segments = trimmed.split(separator: "/", omittingEmptySubsequences: false)
        guard !segments.isEmpty else { return nil }
        for seg in segments {
            if seg.isEmpty || seg == "." || seg == ".." || seg.hasPrefix("._") {
                return nil
            }
        }
        let ext = URL(fileURLWithPath: trimmed).pathExtension.lowercased()
        guard allowedExtensions.contains(ext) else { return nil }

        let resolvedRoot = rootDirectory.standardizedFileURL.resolvingSymlinksInPath()
        let rootPrefix = resolvedRoot.path.hasSuffix("/") ? resolvedRoot.path : (resolvedRoot.path + "/")

        // Walk every path segment under resolvedRoot with lstat to reject any symlink (even intra-tree).
        var cursor = resolvedRoot
        var st = stat()
        for seg in segments {
            cursor = cursor.appendingPathComponent(String(seg))
            guard Darwin.lstat(cursor.path, &st) == 0 else { return nil }
            let fileType = st.st_mode & S_IFMT
            if fileType == S_IFLNK {
                return nil
            }
        }
        guard (st.st_mode & S_IFMT) == S_IFREG else {
            return nil
        }
        guard st.st_size >= 0, Int64(st.st_size) <= Int64(maxBytes) else {
            return nil
        }
        let finalURL = cursor.standardizedFileURL.resolvingSymlinksInPath()
        guard finalURL.path.hasPrefix(rootPrefix) else {
            return nil
        }
        return finalURL
    }

    /// Safely resolves `skin.background.imagePath` inside `skinDirectory` (symlink-free, <= 4 MB).
    public static func resolveBackgroundImageURL(
        for skin: EdgeSkinDefinition,
        in skinDirectory: URL
    ) -> URL? {
        guard let background = skin.background,
              let cleanPath = EdgeSkinBackground.sanitizeImagePath(background.imagePath) else {
            return nil
        }
        return resolveSafeAssetURL(
            relativePath: cleanPath,
            inside: skinDirectory,
            allowedExtensions: EdgeSkinBackground.allowedImageExtensions,
            maxBytes: EdgeSkinBackground.maxImageBytes
        )
    }

    /// Strictly decodes UTF-8 skin JSON (`<= 64 KB`), tolerating non-conforming NaN/Infinity tokens
    /// so `sanitize` can safely repair them without crashing.
    public static func decodeSkinJSON(from data: Data) throws -> EdgeSkinSanitizeResult {
        guard data.count <= maxSkinJSONBytes else {
            throw EdgeSkinError.fileTooLarge(data.count)
        }
        guard let rawText = String(data: data, encoding: .utf8) else {
            throw EdgeSkinError.invalidUTF8
        }
        let preparedData = Data(quoteBareNonConformingFloats(in: rawText).utf8)
        let decoder = JSONDecoder()
        decoder.nonConformingFloatDecodingStrategy = .convertFromString(
            positiveInfinity: "Infinity",
            negativeInfinity: "-Infinity",
            nan: "NaN"
        )
        let decoded: EdgeSkinDefinition
        do {
            decoded = try decoder.decode(EdgeSkinDefinition.self, from: preparedData)
        } catch {
            throw EdgeSkinError.invalidJSON(error.localizedDescription)
        }
        return sanitizeWithDiagnostics(decoded)
    }

    private static func bestContrastTextHex(
        against baseHex: String,
        preferredLight: String,
        preferredDark: String
    ) -> String {
        let lightContrast = contrastRatio(hex1: preferredLight, hex2: baseHex)
        let darkContrast = contrastRatio(hex1: preferredDark, hex2: baseHex)
        return lightContrast >= darkContrast ? preferredLight : preferredDark
    }

    private static func sanitizeHex(
        _ raw: String,
        fallback: String,
        label: String,
        adjustments: inout [String]
    ) -> String {
        if let parsed = parseHex(raw) {
            return parsed.hexString
        }
        adjustments.append("\(label) invalid hex replaced with \(fallback)")
        return parseHex(fallback)?.hexString ?? "#06060A"
    }

    private static func clampFinite(
        _ value: Double,
        range: ClosedRange<Double>,
        fallback: Double,
        label: String,
        adjustments: inout [String]
    ) -> Double {
        guard value.isFinite else {
            adjustments.append("\(label) non-finite replaced with \(fallback)")
            return fallback
        }
        let clamped = min(max(value, range.lowerBound), range.upperBound)
        if clamped != value {
            adjustments.append("\(label) clamped to \(clamped)")
        }
        return clamped
    }

    public static func sanitizeIdentifier(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if EdgeExtensionManifest.isSafeIdentifier(trimmed) {
            return trimmed
        }
        var result = ""
        for scalar in trimmed.lowercased().unicodeScalars {
            if (scalar.value >= 97 && scalar.value <= 122)
                || (scalar.value >= 48 && scalar.value <= 57)
                || scalar == "-" || scalar == "_" {
                result.unicodeScalars.append(scalar)
            } else if scalar == " " || scalar == "." || scalar == "/" {
                if !result.hasSuffix("-") && !result.isEmpty {
                    result.append("-")
                }
            }
        }
        result = result.trimmingCharacters(in: CharacterSet(charactersIn: "-_"))
        if result.isEmpty || !EdgeExtensionManifest.isSafeIdentifier(result) {
            return "custom-skin"
        }
        return String(result.prefix(64))
    }

    private static func sanitizeLabel(_ raw: String, fallback: String, maxLength: Int) -> String {
        let filtered = String(raw.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if filtered.isEmpty { return fallback }
        return String(filtered.prefix(maxLength))
    }

    /// Replaces bare JSON tokens `NaN`, `Infinity`, `-Infinity` outside quoted strings with quoted forms.
    private static func quoteBareNonConformingFloats(in text: String) -> String {
        var output = ""
        output.reserveCapacity(text.count + 16)
        let chars = Array(text)
        var i = 0
        var inString = false
        var escaped = false

        while i < chars.count {
            let ch = chars[i]
            if inString {
                output.append(ch)
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    inString = false
                }
                i += 1
                continue
            }
            if ch == "\"" {
                inString = true
                output.append(ch)
                i += 1
                continue
            }
            if matchToken("-Infinity", in: chars, at: i) {
                output.append("\"-Infinity\"")
                i += 9
                continue
            }
            if matchToken("Infinity", in: chars, at: i) {
                output.append("\"Infinity\"")
                i += 8
                continue
            }
            if matchToken("NaN", in: chars, at: i) {
                output.append("\"NaN\"")
                i += 3
                continue
            }
            output.append(ch)
            i += 1
        }
        return output
    }

    private static func matchToken(_ token: String, in chars: [Character], at index: Int) -> Bool {
        let tokenChars = Array(token)
        guard index + tokenChars.count <= chars.count else { return false }
        if index > 0 {
            let prev = chars[index - 1]
            if prev.isLetter || prev.isNumber || prev == "_" { return false }
        }
        for offset in 0..<tokenChars.count where chars[index + offset] != tokenChars[offset] {
            return false
        }
        let afterIndex = index + tokenChars.count
        if afterIndex < chars.count {
            let next = chars[afterIndex]
            if next.isLetter || next.isNumber || next == "_" { return false }
        }
        return true
    }
}

public enum EdgeSkinPresets {
    public static let obsidian = EdgeSkinDefinition(
        id: "obsidian",
        name: "曜石纯黑",
        subtitle: "零缝隙黑边融合",
        author: "EdgeDeck",
        isDark: true,
        palette: EdgeSkinPalette(
            baseHex: "#06060A",
            surfaceHex: "#13131A",
            elevatedHex: "#1A1A22",
            accentHex: "#6E9BFF",
            accentSecondaryHex: "#9B7BFF",
            primaryTextHex: "#F7F7FA",
            secondaryTextHex: "#9A9AA6"
        ),
        material: EdgeSkinMaterial(style: .hudWindow, baseTintOpacity: 0.94, rimOpacity: 0.11, hairlineOpacity: 0.085),
        liquid: EdgeSkinLiquid(bulgeIntensity: 1.0, bulgeSpread: 1.0, glowOpacity: 0.30),
        isBuiltIn: true
    )

    public static let midnight = EdgeSkinDefinition(
        id: "midnight",
        name: "午夜深蓝",
        subtitle: "深邃午夜铝感",
        author: "EdgeDeck",
        isDark: true,
        palette: EdgeSkinPalette(
            baseHex: "#081020",
            surfaceHex: "#0F1A30",
            elevatedHex: "#16233E",
            accentHex: "#5EA8FF",
            accentSecondaryHex: "#88C8FF",
            primaryTextHex: "#F4F8FF",
            secondaryTextHex: "#96A9C9"
        ),
        material: EdgeSkinMaterial(style: .hudWindow, baseTintOpacity: 0.94, rimOpacity: 0.18, hairlineOpacity: 0.11),
        liquid: EdgeSkinLiquid(bulgeIntensity: 1.0, bulgeSpread: 1.05, glowOpacity: 0.36),
        isBuiltIn: true
    )

    public static let graphite = EdgeSkinDefinition(
        id: "graphite",
        name: "钛金石墨",
        subtitle: "温润钛黑琥珀",
        author: "EdgeDeck",
        isDark: true,
        palette: EdgeSkinPalette(
            baseHex: "#15171C",
            surfaceHex: "#1C1E25",
            elevatedHex: "#242730",
            accentHex: "#E5A95C",
            accentSecondaryHex: "#F5CB86",
            primaryTextHex: "#F7F6F3",
            secondaryTextHex: "#A8A7AE"
        ),
        material: EdgeSkinMaterial(style: .hudWindow, baseTintOpacity: 0.95, rimOpacity: 0.145, hairlineOpacity: 0.095),
        liquid: EdgeSkinLiquid(bulgeIntensity: 0.95, bulgeSpread: 1.0, glowOpacity: 0.32),
        isBuiltIn: true
    )

    public static let emerald = EdgeSkinDefinition(
        id: "emerald",
        name: "幽谷墨绿",
        subtitle: "护眼松石深绿",
        author: "EdgeDeck",
        isDark: true,
        palette: EdgeSkinPalette(
            baseHex: "#071512",
            surfaceHex: "#0D1F1A",
            elevatedHex: "#132A24",
            accentHex: "#34D399",
            accentSecondaryHex: "#5EEAD4",
            primaryTextHex: "#F2FAF7",
            secondaryTextHex: "#8FB3A7"
        ),
        material: EdgeSkinMaterial(style: .hudWindow, baseTintOpacity: 0.95, rimOpacity: 0.155, hairlineOpacity: 0.10),
        liquid: EdgeSkinLiquid(bulgeIntensity: 1.0, bulgeSpread: 1.0, glowOpacity: 0.34),
        isBuiltIn: true
    )

    public static let amethyst = EdgeSkinDefinition(
        id: "amethyst",
        name: "暮夜紫晶",
        subtitle: "极光暗紫质感",
        author: "EdgeDeck",
        isDark: true,
        palette: EdgeSkinPalette(
            baseHex: "#120B20",
            surfaceHex: "#18112B",
            elevatedHex: "#22183B",
            accentHex: "#B27CFF",
            accentSecondaryHex: "#E08BFF",
            primaryTextHex: "#F7F4FF",
            secondaryTextHex: "#AA9EC5"
        ),
        material: EdgeSkinMaterial(style: .hudWindow, baseTintOpacity: 0.95, rimOpacity: 0.165, hairlineOpacity: 0.105),
        liquid: EdgeSkinLiquid(bulgeIntensity: 1.05, bulgeSpread: 1.05, glowOpacity: 0.38),
        isBuiltIn: true
    )

    public static let porcelain = EdgeSkinDefinition(
        id: "porcelain",
        name: "素瓷浅色",
        subtitle: "通透磨砂瓷白",
        author: "EdgeDeck",
        isDark: false,
        palette: EdgeSkinPalette(
            baseHex: "#F5F6FA",
            surfaceHex: "#FFFFFF",
            elevatedHex: "#ECEEF5",
            accentHex: "#3B5BFF",
            accentSecondaryHex: "#6F7EFF",
            primaryTextHex: "#111116",
            secondaryTextHex: "#52525E"
        ),
        material: EdgeSkinMaterial(style: .popover, baseTintOpacity: 0.90, rimOpacity: 0.80, hairlineOpacity: 0.08),
        liquid: EdgeSkinLiquid(bulgeIntensity: 0.92, bulgeSpread: 1.0, glowOpacity: 0.25),
        isBuiltIn: true
    )

    public static let cyberNeon = EdgeSkinDefinition(
        id: "cyber-neon",
        name: "赛博霓虹",
        subtitle: "高对比电光青品",
        author: "EdgeDeck",
        isDark: true,
        palette: EdgeSkinPalette(
            baseHex: "#090714",
            surfaceHex: "#141028",
            elevatedHex: "#1D173A",
            accentHex: "#00F0FF",
            accentSecondaryHex: "#FF3D9A",
            primaryTextHex: "#F4FAFF",
            secondaryTextHex: "#9BA7CC"
        ),
        material: EdgeSkinMaterial(style: .hudWindow, baseTintOpacity: 0.92, rimOpacity: 0.28, hairlineOpacity: 0.16),
        liquid: EdgeSkinLiquid(bulgeIntensity: 1.25, bulgeSpread: 1.12, glowOpacity: 0.62),
        isBuiltIn: true
    )

    public static let forestMoss = EdgeSkinDefinition(
        id: "forest-moss",
        name: "森林苔藓",
        subtitle: "深林雾绿暖苔",
        author: "EdgeDeck",
        isDark: true,
        palette: EdgeSkinPalette(
            baseHex: "#0D1410",
            surfaceHex: "#16211A",
            elevatedHex: "#1F2E24",
            accentHex: "#7FD18C",
            accentSecondaryHex: "#C6B76E",
            primaryTextHex: "#EFF6F0",
            secondaryTextHex: "#9AB0A0"
        ),
        material: EdgeSkinMaterial(style: .sidebar, baseTintOpacity: 0.93, rimOpacity: 0.16, hairlineOpacity: 0.10),
        liquid: EdgeSkinLiquid(bulgeIntensity: 0.95, bulgeSpread: 1.05, glowOpacity: 0.30),
        isBuiltIn: true
    )

    public static let sunsetCopper = EdgeSkinDefinition(
        id: "sunset-copper",
        name: "日落铜金",
        subtitle: "熔岩铜橘余晖",
        author: "EdgeDeck",
        isDark: true,
        palette: EdgeSkinPalette(
            baseHex: "#180F0C",
            surfaceHex: "#241713",
            elevatedHex: "#31201A",
            accentHex: "#F59E56",
            accentSecondaryHex: "#F06470",
            primaryTextHex: "#FDF5F0",
            secondaryTextHex: "#C0A294"
        ),
        material: EdgeSkinMaterial(style: .hudWindow, baseTintOpacity: 0.94, rimOpacity: 0.20, hairlineOpacity: 0.11),
        liquid: EdgeSkinLiquid(bulgeIntensity: 1.08, bulgeSpread: 1.05, glowOpacity: 0.44),
        isBuiltIn: true
    )

    public static let glacierAurora = EdgeSkinDefinition(
        id: "glacier-aurora",
        name: "冰川极光",
        subtitle: "北境寒冰青蓝",
        author: "EdgeDeck",
        isDark: false,
        palette: EdgeSkinPalette(
            baseHex: "#EDF5FA",
            surfaceHex: "#F9FCFF",
            elevatedHex: "#DFEEF7",
            accentHex: "#0EA5E9",
            accentSecondaryHex: "#14B8A6",
            primaryTextHex: "#0D1B2A",
            secondaryTextHex: "#45607A"
        ),
        material: EdgeSkinMaterial(style: .underWindowBackground, baseTintOpacity: 0.88, rimOpacity: 0.72, hairlineOpacity: 0.10),
        liquid: EdgeSkinLiquid(bulgeIntensity: 1.02, bulgeSpread: 1.08, glowOpacity: 0.36),
        isBuiltIn: true
    )

    public static let paperTerminal = EdgeSkinDefinition(
        id: "paper-terminal",
        name: "纸墨终端",
        subtitle: "复古暖纸墨绿",
        author: "EdgeDeck",
        isDark: false,
        palette: EdgeSkinPalette(
            baseHex: "#F4EFE4",
            surfaceHex: "#FBF8F1",
            elevatedHex: "#E8E0CF",
            accentHex: "#2D6A4F",
            accentSecondaryHex: "#B45309",
            primaryTextHex: "#1C1A17",
            secondaryTextHex: "#5C564C"
        ),
        material: EdgeSkinMaterial(
            style: .headerView,
            baseTintOpacity: 0.94,
            rimOpacity: 0.55,
            hairlineOpacity: 0.12,
            surfaceStyle: .hairline
        ),
        liquid: EdgeSkinLiquid(bulgeIntensity: 0.85, bulgeSpread: 0.95, glowOpacity: 0.22),
        isBuiltIn: true
    )

    public static let obsidianHairline = EdgeSkinDefinition(
        id: "obsidian-hairline",
        name: "曜石三线",
        subtitle: "极简三线纯黑",
        author: "EdgeDeck",
        isDark: true,
        palette: EdgeSkinPalette(
            baseHex: "#06060A",
            surfaceHex: "#0E0F14",
            elevatedHex: "#161820",
            accentHex: "#7AA2FF",
            accentSecondaryHex: "#A688FF",
            primaryTextHex: "#F5F6FA",
            secondaryTextHex: "#9EA2B0"
        ),
        material: EdgeSkinMaterial(
            style: .hudWindow,
            baseTintOpacity: 0.94,
            rimOpacity: 0.12,
            hairlineOpacity: 0.14,
            surfaceStyle: .hairline
        ),
        liquid: EdgeSkinLiquid(bulgeIntensity: 0.95, bulgeSpread: 1.0, glowOpacity: 0.28),
        isBuiltIn: true
    )

    public static let all: [EdgeSkinDefinition] = [
        obsidian,
        obsidianHairline,
        midnight,
        graphite,
        emerald,
        amethyst,
        porcelain,
        cyberNeon,
        forestMoss,
        sunsetCopper,
        glacierAurora,
        paperTerminal,
    ]

    public static let builtInIDs: Set<String> = Set(all.map(\.id))

    public static func preset(id: String) -> EdgeSkinDefinition? {
        all.first { $0.id == id }
    }

    public static func preset(
        forLegacyAppearance mode: EdgeAppearanceMode,
        systemIsDark: Bool = true
    ) -> EdgeSkinDefinition {
        switch mode {
        case .obsidian: return obsidian
        case .midnight: return midnight
        case .graphite: return graphite
        case .emerald: return emerald
        case .amethyst: return amethyst
        case .porcelain: return porcelain
        case .system: return systemIsDark ? obsidian : porcelain
        }
    }

    public static func legacyAppearance(forSkinID skinID: String) -> EdgeAppearanceMode? {
        switch skinID {
        case "obsidian": return .obsidian
        case "midnight": return .midnight
        case "graphite": return .graphite
        case "emerald": return .emerald
        case "amethyst": return .amethyst
        case "porcelain": return .porcelain
        default: return nil
        }
    }
}

public struct EdgeTriEdgeSkinEdges: Codable, Equatable, Sendable {
    public let left: String
    public let right: String
    public let top: String

    public init(left: String, right: String, top: String) {
        self.left = left
        self.right = right
        self.top = top
    }

    public func skinID(for side: EdgeDockSide) -> String {
        switch side {
        case .left: return left
        case .right: return right
        case .top: return top
        }
    }

    public func contains(skinID: String) -> Bool {
        left == skinID || right == skinID || top == skinID
    }
}

public struct EdgeTriEdgeSkinSet: Codable, Equatable, Identifiable, Sendable {
    public let setId: String
    public let setName: String
    public let edges: EdgeTriEdgeSkinEdges
    public let wallpaper: EdgeDesktopWallpaper?

    public var id: String { setId }

    public init(setId: String, setName: String, edges: EdgeTriEdgeSkinEdges, wallpaper: EdgeDesktopWallpaper? = nil) {
        self.setId = setId
        self.setName = setName
        self.edges = edges
        self.wallpaper = wallpaper
    }
}

private struct EdgeTriEdgeSkinSetManifest: Decodable {
    let schemaVersion: Int?
    let sets: [EdgeTriEdgeSkinSet]
    let desktopWallpapers: [EdgeDesktopWallpaper]?
}

@MainActor
public final class EdgeSkinStore: ObservableObject {
    public static let shared = EdgeSkinStore()
    public static let defaultSkinID = EdgeSkinPresets.obsidian.id
    public static let maxSkinJSONBytes = EdgeSkinSanitizer.maxSkinJSONBytes
    public static let maxSkinArchiveBytes = EdgeSkinSanitizer.maxSkinArchiveBytes
    public static let maxSkinArchiveFileCount = EdgeSkinSanitizer.maxSkinArchiveFileCount

    public let paths: EdgeAppPaths
    public let preferences: EdgeDeckPreferences
    public let bundledSearchRoots: [URL]

    @Published public private(set) var skins: [EdgeSkinDefinition]
    @Published public private(set) var bundledSkins: [EdgeSkinDefinition]
    @Published public private(set) var customSkins: [EdgeSkinDefinition]
    @Published public private(set) var triEdgeSets: [EdgeTriEdgeSkinSet] = []
    @Published public private(set) var desktopWallpapers: [EdgeDesktopWallpaper] = []
    private var wallpaperRoots: [String: URL] = [:]
    @Published public private(set) var activeSkinID: String
    @Published public private(set) var loadErrors: [String] = []

    private var bundledSkinIDs: Set<String> = []
    private var bundledSkinDirectoriesByID: [String: URL] = [:]
    private var userSkinDirectoriesByID: [String: URL] = [:]
    private var preferencesCancellable: AnyCancellable?
    private var isSyncingPreferences = false

    public init(
        paths: EdgeAppPaths = .shared,
        preferences: EdgeDeckPreferences = .shared,
        bundledSearchRoots: [URL]? = nil
    ) {
        self.paths = paths
        self.preferences = preferences
        self.bundledSearchRoots = bundledSearchRoots ?? Self.defaultBundledSkinsSearchRoots()
        self.bundledSkins = []
        self.customSkins = []
        self.skins = EdgeSkinPresets.all
        self.activeSkinID = preferences.activeSkinID
        reloadCustomSkins()
        if skin(for: activeSkinID) == nil {
            activeSkinID = Self.defaultSkinID
        }
        preferencesCancellable = preferences.$activeSkinID
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] newID in
                guard let self, !self.isSyncingPreferences else { return }
                if self.skin(for: newID) != nil {
                    self.activeSkinID = newID
                } else {
                    self.activeSkinID = Self.defaultSkinID
                }
            }
    }

    public nonisolated static func defaultBundledSkinsSearchRoots() -> [URL] {
        EdgePureDataArchive.defaultBundledResourceSearchRoots(folderName: "bundled-skins")
    }

    public var activeSkin: EdgeSkinDefinition {
        skin(for: activeSkinID) ?? EdgeSkinPresets.obsidian
    }

    public var effectiveSurfaceStyle: EdgeSurfaceStyle {
        activeSkin.effectiveSurfaceStyle(override: preferences.surfaceStyleOverride)
    }

    public func skin(for id: String) -> EdgeSkinDefinition? {
        skins.first { $0.id == id }
    }

    public func triEdgeSet(containing skinID: String) -> EdgeTriEdgeSkinSet? {
        triEdgeSets.first { $0.edges.contains(skinID: skinID) }
    }

    public func resolvedSkinID(
        for side: EdgeDockSide,
        baseSkinID: String? = nil,
        triEdgeLinkingEnabled: Bool? = nil
    ) -> String {
        let baseID = baseSkinID ?? activeSkinID
        if baseSkinID == nil, let override = preferences.edgeSkinOverrides[side.rawValue], skin(for: override) != nil {
            return override
        }
        let linking = triEdgeLinkingEnabled ?? preferences.triEdgeSkinLinkingEnabled
        guard linking, let set = triEdgeSet(containing: baseID) else {
            return baseID
        }
        let targetID = set.edges.skinID(for: side)
        if skin(for: targetID) != nil || EdgeSkinPresets.preset(id: targetID) != nil {
            return targetID
        }
        return baseID
    }

    public func resolvedSkin(
        for side: EdgeDockSide,
        baseSkinID: String? = nil,
        triEdgeLinkingEnabled: Bool? = nil
    ) -> EdgeSkinDefinition {
        let resolvedID = resolvedSkinID(
            for: side,
            baseSkinID: baseSkinID,
            triEdgeLinkingEnabled: triEdgeLinkingEnabled
        )
        return skin(for: resolvedID)
            ?? EdgeSkinPresets.preset(id: resolvedID)
            ?? activeSkin
    }

    public func skinDirectoryURL(for skinID: String) -> URL? {
        if let userDir = userSkinDirectoriesByID[skinID] {
            return userDir
        }
        return bundledSkinDirectoriesByID[skinID]
    }

    /// Safely resolves the skin's `background.imagePath`, validating symlink-free containment
    /// inside the skin folder and enforcing the `<= 4 MB` image limit.
    public func backgroundImageURL(for skin: EdgeSkinDefinition) -> URL? {
        guard skin.background != nil else { return nil }
        let userDir = paths.skinDirectory(for: skin.id)
        if FileManager.default.fileExists(atPath: userDir.path),
           let resolved = EdgeSkinSanitizer.resolveBackgroundImageURL(for: skin, in: userDir) {
            return resolved
        }
        if let bundledDir = bundledSkinDirectoriesByID[skin.id],
           let resolved = EdgeSkinSanitizer.resolveBackgroundImageURL(for: skin, in: bundledDir) {
            return resolved
        }
        return nil
    }

    public func selectSkin(id: String) {
        let resolvedID = skin(for: id) != nil ? id : Self.defaultSkinID
        activeSkinID = resolvedID
        isSyncingPreferences = true
        preferences.activeSkinID = resolvedID
        isSyncingPreferences = false
    }

    @discardableResult
    public func selectEdgeSkin(id: String?, for side: EdgeDockSide) -> Bool {
        if let id, skin(for: id) == nil { return false }
        var current = preferences.edgeSkinOverrides
        current[side.rawValue] = id
        preferences.edgeSkinOverrides = current
        return true
    }

    public func canApplyEdges(in set: EdgeTriEdgeSkinSet) -> Bool {
        triEdgeSets.contains(set) && EdgeDockSide.allCases.allSatisfy { skin(for: set.edges.skinID(for: $0)) != nil }
    }

    @discardableResult
    public func applySetEdges(_ set: EdgeTriEdgeSkinSet) -> Bool {
        guard canApplyEdges(in: set) else { return false }
        preferences.edgeSkinOverrides = Dictionary(uniqueKeysWithValues: EdgeDockSide.allCases.map {
            ($0.rawValue, set.edges.skinID(for: $0))
        })
        return true
    }

    public func desktopWallpaperURL(for wallpaper: EdgeDesktopWallpaper) -> URL? {
        guard desktopWallpapers.contains(wallpaper), let root = wallpaperRoots[wallpaper.id] else { return nil }
        return EdgeDesktopWallpaperFiles.resolve(wallpaper, in: root)
    }

    public func resetToDefaultSkin() {
        preferences.edgeSkinOverrides = [:]
        selectSkin(id: Self.defaultSkinID)
    }

    public func reload() {
        reloadCustomSkins()
    }

    public func reloadCustomSkins() {
        let manager = FileManager.default
        var errors: [String] = []
        var loadedBundled: [EdgeSkinDefinition] = []
        var newBundledDirs: [String: URL] = [:]
        var seenBundledIDs = EdgeSkinPresets.builtInIDs

        // 1. Discover bundled rich skins from `bundled-skins/<skin-id>/skin.json`.
        for searchRoot in bundledSearchRoots {
            let rootURL = searchRoot.standardizedFileURL
            guard manager.fileExists(atPath: rootURL.path),
                  let children = try? manager.contentsOfDirectory(
                      at: rootURL,
                      includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                      options: [.skipsHiddenFiles]
                  ) else {
                continue
            }
            for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let values = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard values?.isDirectory == true, values?.isSymbolicLink != true else { continue }
                let skinFile = child.appendingPathComponent("skin.json", isDirectory: false)
                guard manager.fileExists(atPath: skinFile.path) else { continue }
                do {
                    let loadedSkin = try Self.loadSkinFromDirectory(child, isBuiltIn: true)
                    guard !seenBundledIDs.contains(loadedSkin.id) else { continue }
                    seenBundledIDs.insert(loadedSkin.id)
                    newBundledDirs[loadedSkin.id] = child.standardizedFileURL
                    loadedBundled.append(loadedSkin)
                } catch {
                    errors.append("bundled/\(child.lastPathComponent): \(error.localizedDescription)")
                }
            }
        }

        // 2. Discover user skins from `~/Library/Application Support/EdgeDeck/Skins/<skin-id>/skin.json`.
        var loadedCustom: [EdgeSkinDefinition] = []
        var newUserDirs: [String: URL] = [:]
        var seenUserIDs = seenBundledIDs
        let userRootURL = paths.skinsDirectory.standardizedFileURL

        if manager.fileExists(atPath: userRootURL.path) {
            do {
                let children = try manager.contentsOfDirectory(
                    at: userRootURL,
                    includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                    options: [.skipsHiddenFiles]
                )
                for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                    let values = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                    guard values?.isDirectory == true, values?.isSymbolicLink != true else { continue }
                    let skinFile = child.appendingPathComponent("skin.json", isDirectory: false)
                    guard manager.fileExists(atPath: skinFile.path) else { continue }
                    do {
                        let custom = try Self.loadSkinFromDirectory(child, isBuiltIn: false)
                        guard !seenUserIDs.contains(custom.id) else {
                            throw EdgeSkinError.builtInSkinReadOnly(custom.id)
                        }
                        seenUserIDs.insert(custom.id)
                        newUserDirs[custom.id] = child.standardizedFileURL
                        loadedCustom.append(custom)
                    } catch {
                        errors.append("\(child.lastPathComponent): \(error.localizedDescription)")
                    }
                }
            } catch {
                errors.append("Unable to enumerate skins: \(error.localizedDescription)")
            }
        }

        bundledSkins = loadedBundled
        bundledSkinIDs = Set(loadedBundled.map(\.id))
        bundledSkinDirectoriesByID = newBundledDirs
        userSkinDirectoriesByID = newUserDirs
        customSkins = loadedCustom
        skins = EdgeSkinPresets.all + loadedBundled + loadedCustom
        let catalog = Self.loadAppearanceSets(from: bundledSearchRoots)
        wallpaperRoots = catalog.roots
        triEdgeSets = catalog.sets
        desktopWallpapers = catalog.wallpapers
        loadErrors = errors
        if skin(for: activeSkinID) == nil {
            activeSkinID = Self.defaultSkinID
        }
    }

    private static func loadAppearanceSets(from searchRoots: [URL]) -> (sets: [EdgeTriEdgeSkinSet], wallpapers: [EdgeDesktopWallpaper], roots: [String: URL]) {
        let manager = FileManager.default
        var loaded: [EdgeTriEdgeSkinSet] = []
        var seenSetIDs = Set<String>()
        var wallpapers: [EdgeDesktopWallpaper] = []
        var roots: [String: URL] = [:]
        for searchRoot in searchRoots {
            let fileURL = searchRoot
                .standardizedFileURL
                .appendingPathComponent("tri-edge-sets.json", isDirectory: false)
            guard manager.fileExists(atPath: fileURL.path),
                  let data = try? Data(contentsOf: fileURL),
                  let manifest = try? JSONDecoder().decode(EdgeTriEdgeSkinSetManifest.self, from: data) else {
                continue
            }
            let newSets = manifest.sets.filter { seenSetIDs.insert($0.setId).inserted }
            loaded.append(contentsOf: newSets)
            for wallpaper in newSets.compactMap(\.wallpaper) + (manifest.desktopWallpapers ?? []) {
                guard roots[wallpaper.id] == nil,
                      EdgeDesktopWallpaperFiles.resolve(wallpaper, in: searchRoot) != nil else { continue }
                roots[wallpaper.id] = searchRoot
                wallpapers.append(wallpaper)
            }
        }
        return (loaded, wallpapers, roots)
    }

    private static func loadSkinFromDirectory(_ directoryURL: URL, isBuiltIn: Bool) throws -> EdgeSkinDefinition {
        let manager = FileManager.default
        let resolvedFile = try EdgeExtensionPathPolicy.resolve(relativePath: "skin.json", inside: directoryURL)
        let attrs = try manager.attributesOfItem(atPath: resolvedFile.path)
        if let fileSize = attrs[.size] as? Int, fileSize > maxSkinJSONBytes {
            throw EdgeSkinError.fileTooLarge(fileSize)
        }
        let data = try Data(contentsOf: resolvedFile)
        var decoded = try EdgeSkinSanitizer.decodeSkinJSON(from: data).skin
        decoded.isBuiltIn = isBuiltIn
        guard decoded.id == directoryURL.lastPathComponent else {
            throw EdgeSkinError.invalidSkinID("directory \(directoryURL.lastPathComponent) does not match skin id \(decoded.id)")
        }
        return decoded
    }

    private func isReadOnlySkinID(_ id: String) -> Bool {
        EdgeSkinPresets.builtInIDs.contains(id) || bundledSkinIDs.contains(id)
    }

    public func uniqueCustomSkinID(base: String) -> String {
        let safeBase = EdgeSkinSanitizer.sanitizeIdentifier(base)
        let existingIDs = Set(skins.map(\.id))
        if !existingIDs.contains(safeBase) && !isReadOnlySkinID(safeBase) {
            return safeBase
        }
        let customBase = isReadOnlySkinID(safeBase) ? "\(safeBase)-custom" : safeBase
        if !existingIDs.contains(customBase) {
            return customBase
        }
        for idx in 2...999 {
            let candidate = "\(customBase)-\(idx)"
            if !existingIDs.contains(candidate) {
                return candidate
            }
        }
        return "\(customBase)-\(UUID().uuidString.prefix(6).lowercased())"
    }

    @discardableResult
    public func saveCustomSkin(_ skin: EdgeSkinDefinition) throws -> EdgeSkinDefinition {
        var sanitized = EdgeSkinSanitizer.sanitize(skin)
        sanitized.isBuiltIn = false
        guard EdgeExtensionManifest.isSafeIdentifier(sanitized.id) else {
            throw EdgeSkinError.invalidSkinID(sanitized.id)
        }
        guard !isReadOnlySkinID(sanitized.id) else {
            throw EdgeSkinError.builtInSkinReadOnly(sanitized.id)
        }

        let targetDir = paths.skinDirectory(for: sanitized.id)
        let targetFile = paths.skinFileURL(for: sanitized.id)
        do {
            try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
            let data = try exportSkinJSON(sanitized)
            try data.write(to: targetFile, options: .atomic)
        } catch let error as EdgeSkinError {
            throw error
        } catch {
            throw EdgeSkinError.io("Unable to save skin \(sanitized.id): \(error.localizedDescription)")
        }
        reloadCustomSkins()
        return sanitized
    }

    public func deleteCustomSkin(id: String) throws {
        guard EdgeExtensionManifest.isSafeIdentifier(id) else {
            throw EdgeSkinError.invalidSkinID(id)
        }
        guard !isReadOnlySkinID(id) else {
            throw EdgeSkinError.builtInSkinReadOnly(id)
        }
        let targetDir = paths.skinDirectory(for: id)
        guard FileManager.default.fileExists(atPath: targetDir.path) else {
            throw EdgeSkinError.skinNotFound(id)
        }
        do {
            try FileManager.default.removeItem(at: targetDir)
        } catch {
            throw EdgeSkinError.io("Unable to delete skin \(id): \(error.localizedDescription)")
        }
        reloadCustomSkins()
        if activeSkinID == id {
            resetToDefaultSkin()
        }
    }

    public func exportSkinJSON(_ skin: EdgeSkinDefinition) throws -> Data {
        var sanitized = EdgeSkinSanitizer.sanitize(skin)
        sanitized.isBuiltIn = false
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            return try encoder.encode(sanitized)
        } catch {
            throw EdgeSkinError.io("Unable to encode skin \(skin.id): \(error.localizedDescription)")
        }
    }

    @discardableResult
    public func exportSkinJSON(_ skin: EdgeSkinDefinition, to destinationURL: URL) throws -> URL {
        let data = try exportSkinJSON(skin)
        do {
            try FileManager.default.createDirectory(
                at: destinationURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: destinationURL, options: .atomic)
            return destinationURL
        } catch {
            throw EdgeSkinError.io("Unable to write exported skin: \(error.localizedDescription)")
        }
    }

    /// Exports a skin (including its optional background image asset) as a `.edgedeckskin` ZIP archive.
    @discardableResult
    public func exportSkinArchive(_ skin: EdgeSkinDefinition, to destinationURL: URL) throws -> URL {
        var sanitized = EdgeSkinSanitizer.sanitize(skin)
        sanitized.isBuiltIn = false
        let fm = FileManager.default
        let stagingParent = fm.temporaryDirectory
            .appendingPathComponent("edgedeck-skin-export-\(UUID().uuidString)", isDirectory: true)
        let stagedDir = stagingParent.appendingPathComponent(sanitized.id, isDirectory: true)
        try fm.createDirectory(at: stagedDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stagingParent) }

        if let bg = sanitized.background,
           let sourceImageURL = backgroundImageURL(for: skin),
           let cleanRel = EdgeSkinBackground.sanitizeImagePath(bg.imagePath) {
            let destImageURL = stagedDir.appendingPathComponent(cleanRel, isDirectory: false)
            try fm.createDirectory(at: destImageURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: sourceImageURL, to: destImageURL)
        } else if sanitized.background != nil {
            sanitized.background = nil
        }

        let jsonData = try exportSkinJSON(sanitized)
        try jsonData.write(to: stagedDir.appendingPathComponent("skin.json", isDirectory: false), options: .atomic)

        do {
            return try EdgePureDataArchive.createArchive(directory: stagedDir, to: destinationURL)
        } catch let error as EdgePureDataArchiveError {
            throw Self.mapArchiveError(error)
        } catch {
            throw EdgeSkinError.io(error.localizedDescription)
        }
    }

    @discardableResult
    public func importSkin(from sourceURL: URL) throws -> EdgeSkinDefinition {
        let ext = sourceURL.pathExtension.lowercased()
        if ext == "edgedeckskin" || ext == "zip" {
            return try importSkinArchive(from: sourceURL)
        }
        return try importSkinJSON(from: sourceURL)
    }

    @discardableResult
    public func importSkinJSON(from sourceURL: URL) throws -> EdgeSkinDefinition {
        let attrs = try? FileManager.default.attributesOfItem(atPath: sourceURL.path)
        if let fileSize = attrs?[.size] as? Int, fileSize > Self.maxSkinJSONBytes {
            throw EdgeSkinError.fileTooLarge(fileSize)
        }
        let data: Data
        do {
            data = try Data(contentsOf: sourceURL)
        } catch {
            throw EdgeSkinError.io("Unable to read skin JSON at \(sourceURL.path): \(error.localizedDescription)")
        }
        return try importSkinJSON(data: data)
    }

    @discardableResult
    public func importSkinJSON(data: Data) throws -> EdgeSkinDefinition {
        var sanitized = try EdgeSkinSanitizer.decodeSkinJSON(from: data).skin
        sanitized.isBuiltIn = false
        if isReadOnlySkinID(sanitized.id) {
            sanitized.id = uniqueCustomSkinID(base: sanitized.id)
        }
        return try saveCustomSkin(sanitized)
    }

    /// Imports a `.edgedeckskin` ZIP archive (max 5 MB, max 16 files, strict Zip-Slip, symlink & executable checks).
    @discardableResult
    public func importSkinArchive(from archiveURL: URL) throws -> EdgeSkinDefinition {
        let fm = FileManager.default
        let limits = EdgePureDataArchive.Limits(
            maxArchiveBytes: Self.maxSkinArchiveBytes,
            maxFileCount: Self.maxSkinArchiveFileCount,
            rejectExecutables: true
        )
        let stagingDir: URL
        do {
            stagingDir = try EdgePureDataArchive.preflightAndExtract(archiveURL: archiveURL, limits: limits)
        } catch let error as EdgePureDataArchiveError {
            throw Self.mapArchiveError(error)
        }
        defer { try? fm.removeItem(at: stagingDir) }

        let sourceRoot: URL
        do {
            sourceRoot = try EdgePureDataArchive.locatePackageRoot(in: stagingDir, manifestFilename: "skin.json")
        } catch let error as EdgePureDataArchiveError {
            throw Self.mapArchiveError(error)
        }

        let skinFile = sourceRoot.appendingPathComponent("skin.json", isDirectory: false)
        let skinAttrs = try? fm.attributesOfItem(atPath: skinFile.path)
        if let size = skinAttrs?[.size] as? Int, size > Self.maxSkinJSONBytes {
            throw EdgeSkinError.fileTooLarge(size)
        }
        let rawData = try Data(contentsOf: skinFile)
        var sanitized = try EdgeSkinSanitizer.decodeSkinJSON(from: rawData).skin
        sanitized.isBuiltIn = false

        var resolvedBackgroundSource: (relPath: String, sourceURL: URL)?
        if let bg = sanitized.background {
            guard let cleanRel = EdgeSkinBackground.sanitizeImagePath(bg.imagePath) else {
                throw EdgeSkinError.invalidBackgroundPath(bg.imagePath)
            }
            let candidatePath = sourceRoot.appendingPathComponent(cleanRel, isDirectory: false)
            if let imgAttrs = try? fm.attributesOfItem(atPath: candidatePath.path),
               let imgSize = imgAttrs[.size] as? Int,
               imgSize > EdgeSkinBackground.maxImageBytes {
                throw EdgeSkinError.backgroundImageTooLarge(imgSize)
            }
            guard let verifiedImage = EdgeSkinSanitizer.resolveBackgroundImageURL(for: sanitized, in: sourceRoot) else {
                throw EdgeSkinError.invalidBackgroundPath(cleanRel)
            }
            resolvedBackgroundSource = (cleanRel, verifiedImage)
        }

        if isReadOnlySkinID(sanitized.id) {
            sanitized.id = uniqueCustomSkinID(base: sanitized.id)
        }

        let skinsRoot = paths.skinsDirectory.standardizedFileURL
        try fm.createDirectory(at: skinsRoot, withIntermediateDirectories: true)
        let siblingStage = skinsRoot.appendingPathComponent(".edgedeck-skin-stage-\(UUID().uuidString)", isDirectory: true)
        let stagedSkinDir = siblingStage.appendingPathComponent(sanitized.id, isDirectory: true)
        try fm.createDirectory(at: stagedSkinDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: siblingStage) }

        if let bgAsset = resolvedBackgroundSource {
            let destImage = stagedSkinDir.appendingPathComponent(bgAsset.relPath, isDirectory: false)
            try fm.createDirectory(at: destImage.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: bgAsset.sourceURL, to: destImage)
        }

        let cleanJSON = try exportSkinJSON(sanitized)
        try cleanJSON.write(to: stagedSkinDir.appendingPathComponent("skin.json", isDirectory: false), options: .atomic)

        let targetDir = paths.skinDirectory(for: sanitized.id)
        if fm.fileExists(atPath: targetDir.path) {
            _ = try fm.replaceItemAt(targetDir, withItemAt: stagedSkinDir, backupItemName: nil, options: [])
        } else {
            try fm.moveItem(at: stagedSkinDir, to: targetDir)
        }

        reloadCustomSkins()
        return sanitized
    }

    private static func mapArchiveError(_ error: EdgePureDataArchiveError) -> EdgeSkinError {
        switch error {
        case let .invalidArchive(msg): return .invalidArchive(msg)
        case let .pathTraversal(entry): return .archivePathTraversal(entry)
        case let .symlinkRejected(entry): return .archiveSymlinkRejected(entry)
        case let .executableRejected(entry): return .archiveExecutableRejected(entry)
        case let .tooLarge(bytes): return .archiveTooLarge(bytes)
        case let .tooManyFiles(count): return .archiveTooManyFiles(count)
        case let .io(msg): return .io(msg)
        }
    }
}

public enum EdgePureDataArchiveError: Error, Equatable, Sendable {
    case invalidArchive(String)
    case pathTraversal(String)
    case symlinkRejected(String)
    case executableRejected(String)
    case tooLarge(UInt64)
    case tooManyFiles(Int)
    case io(String)
}

/// Shared pure-data archive preflight, safe extraction, and clean ZIP packaging used by
/// `.edgedeckskin` and `.edgelogopack` (zero executable code, strict Zip-Slip & symlink rejection).
public enum EdgePureDataArchive {
    public struct Limits: Equatable, Sendable {
        public let maxArchiveBytes: UInt64
        public let maxFileCount: Int
        public let rejectExecutables: Bool

        public init(maxArchiveBytes: UInt64, maxFileCount: Int, rejectExecutables: Bool = true) {
            self.maxArchiveBytes = maxArchiveBytes
            self.maxFileCount = maxFileCount
            self.rejectExecutables = rejectExecutables
        }
    }

    public static let disallowedExecutableExtensions: Set<String> = [
        "sh", "bash", "zsh", "csh", "ksh", "fish", "command",
        "py", "pyc", "pyo", "rb", "pl", "pm", "php",
        "js", "mjs", "cjs", "ts", "jsx", "tsx",
        "swift", "scpt", "applescript", "osa",
        "exe", "bat", "cmd", "ps1", "msi", "dll",
        "dmg", "pkg", "mpkg", "app", "dylib", "so", "bundle", "bin", "out",
    ]

    public static func defaultBundledResourceSearchRoots(folderName: String) -> [URL] {
        var candidates: [URL] = []
        if let resURL = Bundle.main.resourceURL {
            candidates.append(resURL.appendingPathComponent(folderName, isDirectory: true))
        }
        let bundleParent = Bundle.main.bundleURL.deletingLastPathComponent()
        candidates.append(bundleParent.appendingPathComponent(folderName, isDirectory: true))
        candidates.append(
            bundleParent.deletingLastPathComponent().appendingPathComponent(folderName, isDirectory: true)
        )
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        candidates.append(cwd.appendingPathComponent(folderName, isDirectory: true))
        if var probe = Bundle.main.executableURL?.deletingLastPathComponent() {
            for _ in 0..<6 {
                candidates.append(probe.appendingPathComponent(folderName, isDirectory: true))
                let parent = probe.deletingLastPathComponent()
                if parent.path == probe.path { break }
                probe = parent
            }
        }
        var seen: Set<String> = []
        return candidates.compactMap { raw in
            let std = raw.standardizedFileURL
            return seen.insert(std.path).inserted ? std : nil
        }
    }

    public static func isDisallowedExecutablePath(_ entryPath: String) -> Bool {
        let filename = URL(fileURLWithPath: entryPath).lastPathComponent
        guard !filename.isEmpty else { return false }
        let ext = URL(fileURLWithPath: filename).pathExtension.lowercased()
        if !ext.isEmpty && disallowedExecutableExtensions.contains(ext) {
            return true
        }
        return false
    }

    /// Inspects ZIP Central Directory headers BEFORE extraction.
    public static func preflight(archiveURL: URL, limits: Limits) throws -> EdgeArchivePreflightReport {
        let resolvedURL = archiveURL.standardizedFileURL
        let attrs: [FileAttributeKey: Any]
        do {
            attrs = try FileManager.default.attributesOfItem(atPath: resolvedURL.path)
        } catch {
            throw EdgePureDataArchiveError.invalidArchive("cannot read archive attributes: \(error.localizedDescription)")
        }
        if let rawSize = attrs[.size] as? UInt64, rawSize > limits.maxArchiveBytes {
            throw EdgePureDataArchiveError.tooLarge(rawSize)
        }

        let data: Data
        do {
            data = try Data(contentsOf: resolvedURL)
        } catch {
            throw EdgePureDataArchiveError.invalidArchive("cannot read archive: \(error.localizedDescription)")
        }
        guard data.count >= 22 else {
            throw EdgePureDataArchiveError.invalidArchive("archive is truncated or not a ZIP file")
        }

        let minEOCD = max(0, data.count - 65_557)
        var eocdOffset: Int?
        var cursor = data.count - 22
        while cursor >= minEOCD {
            if readUInt32LE(data, at: cursor) == 0x0605_4b50 {
                let commentLen = Int(readUInt16LE(data, at: cursor + 20))
                if cursor + 22 + commentLen == data.count {
                    eocdOffset = cursor
                    break
                }
            }
            if cursor == 0 { break }
            cursor -= 1
        }

        guard let eocd = eocdOffset else {
            throw EdgePureDataArchiveError.invalidArchive("ZIP End-of-Central-Directory header not found")
        }

        let entryCount = Int(readUInt16LE(data, at: eocd + 10))
        let centralDirSize = Int(readUInt32LE(data, at: eocd + 12))
        let centralDirOffset = Int(readUInt32LE(data, at: eocd + 16))
        if entryCount == 0xFFFF || centralDirOffset == 0xFFFF_FFFF {
            throw EdgePureDataArchiveError.tooLarge(limits.maxArchiveBytes + 1)
        }
        guard centralDirOffset >= 0,
              centralDirSize >= 0,
              centralDirOffset + centralDirSize <= eocd else {
            throw EdgePureDataArchiveError.invalidArchive("corrupt ZIP central directory bounds")
        }

        var offset = centralDirOffset
        var entries: [String] = []
        var fileCount = 0
        var totalUncompressed: UInt64 = 0

        for _ in 0..<entryCount {
            guard offset + 46 <= centralDirOffset + centralDirSize else {
                throw EdgePureDataArchiveError.invalidArchive("truncated ZIP central directory record")
            }
            guard readUInt32LE(data, at: offset) == 0x0201_4b50 else {
                throw EdgePureDataArchiveError.invalidArchive("invalid ZIP central directory signature")
            }
            let uncompressed32 = readUInt32LE(data, at: offset + 24)
            if uncompressed32 == 0xFFFF_FFFF {
                throw EdgePureDataArchiveError.tooLarge(UInt64(UInt32.max))
            }
            let nameLen = Int(readUInt16LE(data, at: offset + 28))
            let extraLen = Int(readUInt16LE(data, at: offset + 30))
            let commentLen = Int(readUInt16LE(data, at: offset + 32))
            let externalAttr = readUInt32LE(data, at: offset + 38)
            let nameStart = offset + 46
            let nameEnd = nameStart + nameLen
            guard nameEnd + extraLen + commentLen <= centralDirOffset + centralDirSize else {
                throw EdgePureDataArchiveError.invalidArchive("ZIP entry extends past central directory")
            }

            let nameBytes = data[nameStart..<nameEnd]
            guard !nameBytes.contains(0), let entryName = String(data: nameBytes, encoding: .utf8) else {
                throw EdgePureDataArchiveError.pathTraversal("<non-utf8-or-nul>")
            }

            if entryName.hasPrefix("/") || entryName.hasPrefix("\\") || entryName.contains("\\") {
                throw EdgePureDataArchiveError.pathTraversal(entryName)
            }
            let components = entryName.split(whereSeparator: { $0 == "/" || $0 == "\\" })
            if components.contains(where: { $0 == ".." }) {
                throw EdgePureDataArchiveError.pathTraversal(entryName)
            }

            let unixMode = (externalAttr >> 16) & 0xFFFF
            let unixFileType = unixMode & 0o170000
            if unixFileType == 0o120000 {
                throw EdgePureDataArchiveError.symlinkRejected(entryName)
            }
            if unixFileType == 0o010000 || unixFileType == 0o020000 || unixFileType == 0o060000 || unixFileType == 0o140000 {
                throw EdgePureDataArchiveError.invalidArchive("unsupported special file entry: \(entryName)")
            }

            let isDirEntry = entryName.hasSuffix("/") || unixFileType == 0o040000
            let isMacOSMetadata = components.first == "__MACOSX"
                || (components.last.map { $0.hasPrefix("._") } ?? false)
            if !isDirEntry && !isMacOSMetadata {
                if limits.rejectExecutables {
                    if isDisallowedExecutablePath(entryName) {
                        throw EdgePureDataArchiveError.executableRejected(entryName)
                    }
                    if unixFileType == 0o100000 && (unixMode & 0o111) != 0 {
                        throw EdgePureDataArchiveError.executableRejected(entryName)
                    }
                }
                fileCount += 1
                if fileCount > limits.maxFileCount {
                    throw EdgePureDataArchiveError.tooManyFiles(fileCount)
                }
            }

            let (nextTotal, overflow) = totalUncompressed.addingReportingOverflow(UInt64(uncompressed32))
            if overflow || nextTotal > limits.maxArchiveBytes {
                throw EdgePureDataArchiveError.tooLarge(overflow ? UInt64.max : nextTotal)
            }
            totalUncompressed = nextTotal
            entries.append(entryName)
            offset = nameEnd + extraLen + commentLen
        }

        return EdgeArchivePreflightReport(
            entryPaths: entries,
            fileCount: fileCount,
            totalUncompressedBytes: totalUncompressed
        )
    }

    public static func preflightAndExtract(archiveURL: URL, limits: Limits) throws -> URL {
        _ = try preflight(archiveURL: archiveURL, limits: limits)

        let fm = FileManager.default
        let stagingDir = fm.temporaryDirectory
            .appendingPathComponent("edgedeck-pack-extract-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)

        do {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            process.arguments = ["-x", "-k", archiveURL.standardizedFileURL.path, stagingDir.path]
            let stderrPipe = Pipe()
            process.standardError = stderrPipe
            process.standardOutput = FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                let errText = String(data: stderrPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                throw EdgePureDataArchiveError.invalidArchive("ditto extract failed: \(errText)")
            }

            let macosxMeta = stagingDir.appendingPathComponent("__MACOSX", isDirectory: true)
            if fm.fileExists(atPath: macosxMeta.path) {
                try? fm.removeItem(at: macosxMeta)
            }

            try verifyExtractedTreeSafe(at: stagingDir, limits: limits)
            return stagingDir
        } catch {
            try? fm.removeItem(at: stagingDir)
            throw error
        }
    }

    public static func verifyExtractedTreeSafe(at rootURL: URL, limits: Limits) throws {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey],
            options: []
        ) else {
            throw EdgePureDataArchiveError.invalidArchive("unable to inspect extracted archive tree")
        }
        var totalBytes: UInt64 = 0
        var fileCount = 0
        while let next = enumerator.nextObject() as? URL {
            if next.lastPathComponent.hasPrefix("._") || next.lastPathComponent == ".DS_Store" {
                try? fm.removeItem(at: next)
                continue
            }
            var st = stat()
            guard Darwin.lstat(next.path, &st) == 0 else { continue }
            let fileType = st.st_mode & S_IFMT
            if fileType == S_IFLNK {
                throw EdgePureDataArchiveError.symlinkRejected(next.lastPathComponent)
            }
            if fileType == S_IFREG {
                if limits.rejectExecutables {
                    if isDisallowedExecutablePath(next.lastPathComponent) || (st.st_mode & 0o111) != 0 {
                        throw EdgePureDataArchiveError.executableRejected(next.lastPathComponent)
                    }
                }
                fileCount += 1
                if fileCount > limits.maxFileCount {
                    throw EdgePureDataArchiveError.tooManyFiles(fileCount)
                }
                let size = UInt64(max(0, st.st_size))
                let (nextTotal, overflow) = totalBytes.addingReportingOverflow(size)
                if overflow || nextTotal > limits.maxArchiveBytes {
                    throw EdgePureDataArchiveError.tooLarge(overflow ? UInt64.max : nextTotal)
                }
                totalBytes = nextTotal
            }
        }
    }

    public static func locatePackageRoot(in stagingDir: URL, manifestFilename: String) throws -> URL {
        let fm = FileManager.default
        let directManifest = stagingDir.appendingPathComponent(manifestFilename, isDirectory: false)
        if fm.fileExists(atPath: directManifest.path) {
            return stagingDir
        }
        let children = try fm.contentsOfDirectory(
            at: stagingDir,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        )
        let directories = children.filter { url in
            let vals = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            return vals?.isDirectory == true && vals?.isSymbolicLink != true
        }
        if directories.count == 1,
           fm.fileExists(atPath: directories[0].appendingPathComponent(manifestFilename).path) {
            return directories[0]
        }
        throw EdgePureDataArchiveError.invalidArchive("archive must contain a single root \(manifestFilename)")
    }

    @discardableResult
    public static func createArchive(directory: URL, to destinationURL: URL) throws -> URL {
        let resolvedDir = directory.standardizedFileURL
        let destination = destinationURL.standardizedFileURL
        let fm = FileManager.default
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: destination.path) {
            try fm.removeItem(at: destination)
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k", "--norsrc", "--keepParent", resolvedDir.path, destination.path]
        let stderrPipe = Pipe()
        process.standardError = stderrPipe
        process.standardOutput = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            throw EdgePureDataArchiveError.io("Unable to launch ditto: \(error.localizedDescription)")
        }
        guard process.terminationStatus == 0 else {
            let errText = String(data: stderrPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw EdgePureDataArchiveError.io("ditto export failed (\(process.terminationStatus)): \(errText)")
        }
        return destination
    }

    private static func readUInt16LE(_ data: Data, at offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private static func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }
}
