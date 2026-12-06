import AppKit
import Combine
import Foundation

public enum EdgeSkinError: Error, Equatable, LocalizedError, Sendable {
    case fileTooLarge(Int)
    case invalidUTF8
    case invalidJSON(String)
    case invalidSkinID(String)
    case builtInSkinReadOnly(String)
    case skinNotFound(String)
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
        self.isBuiltIn = isBuiltIn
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
            isBuiltIn: skin.isBuiltIn
        )
        return EdgeSkinSanitizeResult(skin: cleanSkin, adjustments: adjustments)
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

@MainActor
public final class EdgeSkinStore: ObservableObject {
    public static let shared = EdgeSkinStore()
    public static let defaultSkinID = EdgeSkinPresets.obsidian.id
    public static let maxSkinJSONBytes = EdgeSkinSanitizer.maxSkinJSONBytes

    public let paths: EdgeAppPaths
    public let preferences: EdgeDeckPreferences

    @Published public private(set) var skins: [EdgeSkinDefinition]
    @Published public private(set) var customSkins: [EdgeSkinDefinition]
    @Published public private(set) var activeSkinID: String
    @Published public private(set) var loadErrors: [String] = []

    private var preferencesCancellable: AnyCancellable?
    private var isSyncingPreferences = false

    public init(
        paths: EdgeAppPaths = .shared,
        preferences: EdgeDeckPreferences = .shared
    ) {
        self.paths = paths
        self.preferences = preferences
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

    public var activeSkin: EdgeSkinDefinition {
        skin(for: activeSkinID) ?? EdgeSkinPresets.obsidian
    }

    public var effectiveSurfaceStyle: EdgeSurfaceStyle {
        activeSkin.effectiveSurfaceStyle(override: preferences.surfaceStyleOverride)
    }

    public func skin(for id: String) -> EdgeSkinDefinition? {
        skins.first { $0.id == id }
    }

    public func selectSkin(id: String) {
        let resolvedID = skin(for: id) != nil ? id : Self.defaultSkinID
        activeSkinID = resolvedID
        isSyncingPreferences = true
        preferences.activeSkinID = resolvedID
        isSyncingPreferences = false
    }

    public func resetToDefaultSkin() {
        selectSkin(id: Self.defaultSkinID)
    }

    public func reloadCustomSkins() {
        let manager = FileManager.default
        let rootURL = paths.skinsDirectory.standardizedFileURL
        guard manager.fileExists(atPath: rootURL.path) else {
            customSkins = []
            skins = EdgeSkinPresets.all
            loadErrors = []
            if skin(for: activeSkinID) == nil {
                activeSkinID = Self.defaultSkinID
            }
            return
        }

        let children: [URL]
        do {
            children = try manager.contentsOfDirectory(
                at: rootURL,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            )
        } catch {
            loadErrors = ["Unable to enumerate skins: \(error.localizedDescription)"]
            return
        }

        var loaded: [EdgeSkinDefinition] = []
        var errors: [String] = []
        var seenIDs = EdgeSkinPresets.builtInIDs

        for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let values = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values?.isDirectory == true, values?.isSymbolicLink != true else { continue }
            let skinFile = child.appendingPathComponent("skin.json", isDirectory: false)
            guard manager.fileExists(atPath: skinFile.path) else { continue }

            do {
                let resolvedFile = try EdgeExtensionPathPolicy.resolve(relativePath: "skin.json", inside: child)
                let attrs = try manager.attributesOfItem(atPath: resolvedFile.path)
                if let fileSize = attrs[.size] as? Int, fileSize > Self.maxSkinJSONBytes {
                    throw EdgeSkinError.fileTooLarge(fileSize)
                }
                let data = try Data(contentsOf: resolvedFile)
                let sanitized = try EdgeSkinSanitizer.decodeSkinJSON(from: data).skin
                var custom = sanitized
                custom.isBuiltIn = false
                guard custom.id == child.lastPathComponent else {
                    throw EdgeSkinError.invalidSkinID("directory \(child.lastPathComponent) does not match skin id \(custom.id)")
                }
                guard !seenIDs.contains(custom.id) else {
                    throw EdgeSkinError.builtInSkinReadOnly(custom.id)
                }
                seenIDs.insert(custom.id)
                loaded.append(custom)
            } catch {
                errors.append("\(child.lastPathComponent): \(error.localizedDescription)")
            }
        }

        customSkins = loaded
        skins = EdgeSkinPresets.all + loaded
        loadErrors = errors
        if skin(for: activeSkinID) == nil {
            activeSkinID = Self.defaultSkinID
        }
    }

    public func uniqueCustomSkinID(base: String) -> String {
        let safeBase = EdgeSkinSanitizer.sanitizeIdentifier(base)
        let existingIDs = Set(skins.map(\.id))
        if !existingIDs.contains(safeBase) && !EdgeSkinPresets.builtInIDs.contains(safeBase) {
            return safeBase
        }
        let customBase = EdgeSkinPresets.builtInIDs.contains(safeBase) ? "\(safeBase)-custom" : safeBase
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
        guard !EdgeSkinPresets.builtInIDs.contains(sanitized.id) else {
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
        guard !EdgeSkinPresets.builtInIDs.contains(id) else {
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
        if EdgeSkinPresets.builtInIDs.contains(sanitized.id) {
            sanitized.id = uniqueCustomSkinID(base: sanitized.id)
        }
        return try saveCustomSkin(sanitized)
    }
}
