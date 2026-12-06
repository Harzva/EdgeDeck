import Foundation

/// Closed 5-primitive type set for declarative `manifest.json` v2 `configSchema`.
public enum EdgeConfigFieldType: String, CaseIterable, Codable, Equatable, Sendable {
    case boolean
    case number
    case enumOption = "enum"
    case multiSelect
    case string

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self).trimmingCharacters(in: .whitespacesAndNewlines)
        switch raw {
        case "boolean", "bool":
            self = .boolean
        case "number", "float", "double", "integer", "int":
            self = .number
        case "enum":
            self = .enumOption
        case "multiSelect", "multi_select", "multiselect":
            self = .multiSelect
        case "string", "text":
            self = .string
        default:
            throw EdgeExtensionError.invalidManifest("Unsupported configSchema field type: \(raw)")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// Option descriptor for `enum` and `multiSelect` configuration fields.
public struct EdgeConfigOption: Codable, Equatable, Identifiable, Sendable {
    public let value: String
    public let label: String

    public var id: String { value }

    public init(value: String, label: String? = nil) {
        self.value = value
        self.label = label ?? value
    }

    private enum CodingKeys: String, CodingKey {
        case value
        case label
        case title
    }

    public init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(),
           let plain = try? single.decode(String.self) {
            self.value = plain
            self.label = plain
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedValue = try container.decode(String.self, forKey: .value)
        let decodedLabel = try container.decodeIfPresent(String.self, forKey: .label)
            ?? container.decodeIfPresent(String.self, forKey: .title)
            ?? decodedValue
        self.value = decodedValue
        self.label = decodedLabel
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(value, forKey: .value)
        try container.encode(label, forKey: .label)
    }
}

/// Pure-data value stored inside `ExtensionConfigs/<id>.json`.
public enum EdgeConfigValue: Codable, Equatable, Sendable {
    case bool(Bool)
    case number(Double)
    case string(String)
    case stringArray([String])

    public var boolValue: Bool? {
        if case let .bool(v) = self { return v }
        return nil
    }

    public var numberValue: Double? {
        if case let .number(v) = self { return v }
        return nil
    }

    public var stringValue: String? {
        if case let .string(v) = self { return v }
        return nil
    }

    public var stringArrayValue: [String]? {
        if case let .stringArray(v) = self { return v }
        return nil
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let boolVal = try? container.decode(Bool.self) {
            self = .bool(boolVal)
            return
        }
        if let numVal = try? container.decode(Double.self) {
            self = .number(numVal)
            return
        }
        if let strVal = try? container.decode(String.self) {
            self = .string(strVal)
            return
        }
        if let arrVal = try? container.decode([String].self) {
            self = .stringArray(arrVal)
            return
        }
        throw DecodingError.dataCorruptedError(
            in: container,
            debugDescription: "EdgeConfigValue only supports bool, number, string, or [string]"
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case let .bool(v):
            try container.encode(v)
        case let .number(v):
            try container.encode(v.isFinite ? v : 0)
        case let .string(v):
            try container.encode(v)
        case let .stringArray(v):
            try container.encode(v)
        }
    }
}

/// Declarative configuration field in `manifest.json` v2 (`configSchema`).
public struct EdgeExtensionConfigField: Codable, Equatable, Identifiable, Sendable {
    public static let defaultMaxStringLength = 512

    public var id: String { key }
    public let key: String
    public let type: EdgeConfigFieldType
    public let title: String
    public let description: String?
    public let defaultValue: EdgeConfigValue
    public let min: Double?
    public let max: Double?
    public let step: Double?
    public let options: [EdgeConfigOption]
    public let maxLength: Int?
    public let pattern: String?

    public init(
        key: String,
        type: EdgeConfigFieldType,
        title: String,
        description: String? = nil,
        defaultValue: EdgeConfigValue,
        min: Double? = nil,
        max: Double? = nil,
        step: Double? = nil,
        options: [EdgeConfigOption] = [],
        maxLength: Int? = nil,
        pattern: String? = nil
    ) {
        self.key = key
        self.type = type
        self.title = title
        self.description = description
        self.defaultValue = defaultValue
        self.min = min
        self.max = max
        self.step = step
        self.options = options
        self.maxLength = maxLength
        self.pattern = pattern
    }

    private enum CodingKeys: String, CodingKey {
        case key
        case type
        case title
        case label
        case description
        case defaultValue
        case defaultShort = "default"
        case defaultSnake = "default_value"
        case min
        case minimum
        case max
        case maximum
        case step
        case options
        case maxLength
        case maxLengthSnake = "max_length"
        case pattern
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawKey = try container.decode(String.self, forKey: .key).trimmingCharacters(in: .whitespacesAndNewlines)
        guard EdgeExtensionManifest.isSafeIdentifier(rawKey) else {
            throw EdgeExtensionError.invalidManifest("configSchema key is invalid: \(rawKey)")
        }
        self.key = rawKey
        let decodedType = try container.decode(EdgeConfigFieldType.self, forKey: .type)
        self.type = decodedType
        self.title = try container.decodeIfPresent(String.self, forKey: .title)
            ?? container.decodeIfPresent(String.self, forKey: .label)
            ?? rawKey
        self.description = try container.decodeIfPresent(String.self, forKey: .description)
        self.min = try container.decodeIfPresent(Double.self, forKey: .min)
            ?? container.decodeIfPresent(Double.self, forKey: .minimum)
        self.max = try container.decodeIfPresent(Double.self, forKey: .max)
            ?? container.decodeIfPresent(Double.self, forKey: .maximum)
        self.step = try container.decodeIfPresent(Double.self, forKey: .step)
        let decodedOptions = try container.decodeIfPresent([EdgeConfigOption].self, forKey: .options) ?? []
        self.options = decodedOptions
        self.maxLength = try container.decodeIfPresent(Int.self, forKey: .maxLength)
            ?? container.decodeIfPresent(Int.self, forKey: .maxLengthSnake)
        self.pattern = try container.decodeIfPresent(String.self, forKey: .pattern)

        let rawDefault = try container.decodeIfPresent(EdgeConfigValue.self, forKey: .defaultValue)
            ?? container.decodeIfPresent(EdgeConfigValue.self, forKey: .defaultShort)
            ?? container.decodeIfPresent(EdgeConfigValue.self, forKey: .defaultSnake)
        self.defaultValue = Self.fallbackDefault(
            for: decodedType,
            rawDefault: rawDefault,
            min: self.min,
            options: decodedOptions
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(key, forKey: .key)
        try container.encode(type, forKey: .type)
        try container.encode(title, forKey: .title)
        try container.encodeIfPresent(description, forKey: .description)
        try container.encode(defaultValue, forKey: .defaultValue)
        try container.encodeIfPresent(min, forKey: .min)
        try container.encodeIfPresent(max, forKey: .max)
        try container.encodeIfPresent(step, forKey: .step)
        if !options.isEmpty { try container.encode(options, forKey: .options) }
        try container.encodeIfPresent(maxLength, forKey: .maxLength)
        try container.encodeIfPresent(pattern, forKey: .pattern)
    }

    public func sanitizeValue(_ raw: EdgeConfigValue?) -> EdgeConfigValue {
        switch type {
        case .boolean:
            if case let .bool(v) = raw {
                return .bool(v)
            }
            if case let .bool(fallback) = defaultValue {
                return .bool(fallback)
            }
            return .bool(false)

        case .number:
            let fallbackNum: Double
            if case let .number(def) = defaultValue, def.isFinite {
                fallbackNum = clampBoundsOnly(def)
            } else {
                fallbackNum = clampNumber(min ?? 0)
            }
            guard case let .number(candidate) = raw, candidate.isFinite else {
                return .number(fallbackNum)
            }
            if abs(candidate - fallbackNum) < 0.0001 {
                return .number(fallbackNum)
            }
            return .number(clampNumber(candidate))

        case .enumOption:
            let allowed = options.map(\.value)
            guard !allowed.isEmpty else {
                if case let .string(s) = raw { return .string(cleanString(s)) }
                if case let .string(def) = defaultValue { return .string(cleanString(def)) }
                return .string("")
            }
            let allowedSet = Set(allowed)
            if case let .string(candidate) = raw, allowedSet.contains(candidate) {
                return .string(candidate)
            }
            if case let .string(def) = defaultValue, allowedSet.contains(def) {
                return .string(def)
            }
            return .string(allowed[0])

        case .multiSelect:
            let allowed = options.map(\.value)
            let allowedSet = Set(allowed)
            let sourceArray: [String]
            if case let .stringArray(candidate) = raw {
                sourceArray = candidate
            } else if case let .stringArray(def) = defaultValue {
                sourceArray = def
            } else {
                sourceArray = []
            }
            var seen: Set<String> = []
            var filtered: [String] = []
            for item in sourceArray {
                let valid = allowedSet.isEmpty || allowedSet.contains(item)
                if valid, seen.insert(item).inserted {
                    filtered.append(item)
                }
            }
            return .stringArray(filtered)

        case .string:
            let fallbackStr: String
            if case let .string(def) = defaultValue {
                fallbackStr = cleanString(def)
            } else {
                fallbackStr = ""
            }
            guard case let .string(candidate) = raw else {
                return .string(fallbackStr)
            }
            let cleaned = cleanString(candidate)
            if let pattern, !pattern.isEmpty {
                guard matchesPattern(cleaned, pattern: pattern) else {
                    return .string(fallbackStr)
                }
            }
            return .string(cleaned)
        }
    }

    private func clampBoundsOnly(_ value: Double) -> Double {
        var result = value.isFinite ? value : 0
        if let min, min.isFinite {
            result = Swift.max(result, min)
        }
        if let max, max.isFinite {
            result = Swift.min(result, max)
        }
        return result
    }

    private func clampNumber(_ value: Double) -> Double {
        var result = value.isFinite ? value : 0
        if let min, min.isFinite {
            result = Swift.max(result, min)
        }
        if let max, max.isFinite {
            result = Swift.min(result, max)
        }
        if let step, step.isFinite, step > 0 {
            let anchor = (min?.isFinite == true) ? (min ?? 0) : 0
            let steps = ((result - anchor) / step).rounded()
            var snapped = anchor + steps * step
            // Mitigate binary floating-point representation drift (e.g., 0.30000000000000004).
            snapped = (snapped * 1_000_000).rounded() / 1_000_000
            if let min, min.isFinite {
                snapped = Swift.max(snapped, min)
            }
            if let max, max.isFinite {
                snapped = Swift.min(snapped, max)
            }
            result = snapped
        }
        return result
    }

    private func cleanString(_ raw: String) -> String {
        let stripped = String(raw.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
        let limit = Swift.max(1, Swift.min(maxLength ?? Self.defaultMaxStringLength, 4096))
        if stripped.count <= limit {
            return stripped
        }
        return String(stripped.prefix(limit))
    }

    private func matchesPattern(_ candidate: String, pattern: String) -> Bool {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return true
        }
        let range = NSRange(candidate.startIndex..<candidate.endIndex, in: candidate)
        return regex.firstMatch(in: candidate, options: [], range: range) != nil
    }

    private static func fallbackDefault(
        for type: EdgeConfigFieldType,
        rawDefault: EdgeConfigValue?,
        min: Double?,
        options: [EdgeConfigOption]
    ) -> EdgeConfigValue {
        switch type {
        case .boolean:
            if case let .bool(v) = rawDefault { return .bool(v) }
            return .bool(false)
        case .number:
            if case let .number(v) = rawDefault, v.isFinite { return .number(v) }
            return .number(min?.isFinite == true ? (min ?? 0) : 0)
        case .enumOption:
            if case let .string(v) = rawDefault { return .string(v) }
            return .string(options.first?.value ?? "")
        case .multiSelect:
            if case let .stringArray(v) = rawDefault { return .stringArray(v) }
            return .stringArray([])
        case .string:
            if case let .string(v) = rawDefault { return .string(v) }
            return .string("")
        }
    }
}

/// Ready-to-inject runtime configuration payload for an extension process or WebView bridge.
public struct EdgeExtensionConfigPayload: Equatable, Sendable {
    public let extensionID: String
    public let values: [String: EdgeConfigValue]
    public let fileURL: URL
    /// Compact UTF-8 JSON representation, or `nil` if the serialized payload is `>= 16 KB`.
    public let jsonString: String?

    public init(
        extensionID: String,
        values: [String: EdgeConfigValue],
        fileURL: URL,
        jsonString: String?
    ) {
        self.extensionID = extensionID
        self.values = values
        self.fileURL = fileURL
        self.jsonString = jsonString
    }

    public var environmentVariables: [String: String] {
        var env: [String: String] = [
            "EDGEDECK_EXT_CONFIG_PATH": fileURL.path,
        ]
        if let jsonString {
            env["EDGEDECK_EXT_CONFIG_JSON"] = jsonString
        }
        return env
    }
}

/// Physically isolated config store reading/writing ONLY `ExtensionConfigs/<id>.json`.
/// Never touches `Extensions/<id>/`, keeping SHA-256 code trust intact across live tweaks.
public final class EdgeExtensionConfigStore: @unchecked Sendable {
    public static let shared = EdgeExtensionConfigStore()
    public static let maxInlineJSONBytes = 16_384

    public let directoryURL: URL
    private let lock = NSLock()

    public init(directoryURL: URL = EdgeAppPaths.shared.extensionConfigsDirectory) {
        self.directoryURL = directoryURL.standardizedFileURL
    }

    public func configFileURL(for extensionID: String) throws -> URL {
        guard EdgeExtensionManifest.isSafeIdentifier(extensionID) else {
            throw EdgeExtensionError.invalidManifest("invalid extension id for config: \(extensionID)")
        }
        return directoryURL.appendingPathComponent("\(extensionID).json", isDirectory: false)
    }

    public func sanitizedValues(
        _ raw: [String: EdgeConfigValue],
        against schema: [EdgeExtensionConfigField]
    ) -> [String: EdgeConfigValue] {
        var sanitized: [String: EdgeConfigValue] = [:]
        for field in schema {
            sanitized[field.key] = field.sanitizeValue(raw[field.key])
        }
        return sanitized
    }

    public func load(
        for extensionID: String,
        schema: [EdgeExtensionConfigField]
    ) -> [String: EdgeConfigValue] {
        lock.lock()
        defer { lock.unlock() }
        guard let url = try? configFileURL(for: extensionID),
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([String: EdgeConfigValue].self, from: data) else {
            return sanitizedValues([:], against: schema)
        }
        return sanitizedValues(decoded, against: schema)
    }

    public func load(for descriptor: EdgeExtensionDescriptor) -> [String: EdgeConfigValue] {
        load(for: descriptor.id, schema: descriptor.manifest.configSchema)
    }

    @discardableResult
    public func save(
        _ values: [String: EdgeConfigValue],
        for extensionID: String,
        schema: [EdgeExtensionConfigField]
    ) throws -> [String: EdgeConfigValue] {
        lock.lock()
        defer { lock.unlock() }
        let fileURL = try configFileURL(for: extensionID)
        let clean = sanitizedValues(values, against: schema)
        do {
            try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(clean)
            try data.write(to: fileURL, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
            return clean
        } catch {
            throw EdgeExtensionError.io("Unable to save extension config for \(extensionID): \(error.localizedDescription)")
        }
    }

    @discardableResult
    public func save(
        _ values: [String: EdgeConfigValue],
        for descriptor: EdgeExtensionDescriptor
    ) throws -> [String: EdgeConfigValue] {
        try save(values, for: descriptor.id, schema: descriptor.manifest.configSchema)
    }

    @discardableResult
    public func reset(
        for extensionID: String,
        schema: [EdgeExtensionConfigField]
    ) throws -> [String: EdgeConfigValue] {
        try save([:], for: extensionID, schema: schema)
    }

    public func deleteConfig(for extensionID: String) throws {
        lock.lock()
        defer { lock.unlock() }
        let fileURL = try configFileURL(for: extensionID)
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        do {
            try FileManager.default.removeItem(at: fileURL)
        } catch {
            throw EdgeExtensionError.io("Unable to delete extension config for \(extensionID): \(error.localizedDescription)")
        }
    }

    public func runtimeInjection(
        for extensionID: String,
        schema: [EdgeExtensionConfigField]
    ) throws -> EdgeExtensionConfigPayload {
        let fileURL = try configFileURL(for: extensionID)
        let values = load(for: extensionID, schema: schema)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let compactData = try encoder.encode(values)
        let inlineString: String?
        if compactData.count < Self.maxInlineJSONBytes {
            inlineString = String(data: compactData, encoding: .utf8)
        } else {
            inlineString = nil
        }
        return EdgeExtensionConfigPayload(
            extensionID: extensionID,
            values: values,
            fileURL: fileURL,
            jsonString: inlineString
        )
    }

    public func runtimeInjection(for descriptor: EdgeExtensionDescriptor) throws -> EdgeExtensionConfigPayload {
        try runtimeInjection(for: descriptor.id, schema: descriptor.manifest.configSchema)
    }
}
