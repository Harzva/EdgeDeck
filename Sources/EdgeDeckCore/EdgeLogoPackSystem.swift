import Combine
import Darwin
import Foundation

public enum EdgeLogoPackError: Error, Equatable, LocalizedError, Sendable {
    case fileTooLarge(Int)
    case invalidUTF8
    case invalidJSON(String)
    case invalidPackID(String)
    case invalidIconPath(String)
    case iconTooLarge(Int)
    case bundledPackReadOnly(String)
    case packNotFound(String)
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
            return "Logo pack manifest exceeds 256 KB limit (\(size) bytes)"
        case .invalidUTF8:
            return "Logo pack manifest is not valid UTF-8 text"
        case let .invalidJSON(message):
            return "Invalid logo pack JSON: \(message)"
        case let .invalidPackID(id):
            return "Invalid logo pack identifier: \(id)"
        case let .invalidIconPath(path):
            return "Invalid or disallowed logo icon path: \(path)"
        case let .iconTooLarge(size):
            return "Logo icon file exceeds 512 KB limit (\(size) bytes)"
        case let .bundledPackReadOnly(id):
            return "Bundled logo pack cannot be deleted directly: \(id)"
        case let .packNotFound(id):
            return "Logo pack not found: \(id)"
        case let .invalidArchive(message):
            return "Invalid logo pack archive: \(message)"
        case let .archivePathTraversal(entry):
            return "Logo pack archive rejected due to unsafe path: \(entry)"
        case let .archiveSymlinkRejected(entry):
            return "Logo pack archive rejected due to symbolic link entry: \(entry)"
        case let .archiveExecutableRejected(entry):
            return "Logo pack archive rejected due to executable or script entry: \(entry)"
        case let .archiveTooLarge(size):
            return "Logo pack archive exceeds 10 MB limit (\(size) bytes)"
        case let .archiveTooManyFiles(count):
            return "Logo pack archive exceeds 256-file limit (\(count) files)"
        case let .io(message):
            return message
        }
    }
}

public struct EdgeLogoBadgeStyle: Codable, Equatable, Sendable {
    public static let paddingRatioRange: ClosedRange<Double> = 0.0...0.35
    public static let defaultPaddingRatio: Double = 0.12
    public static let validCornerStyles: Set<String> = ["rounded", "fullBleed"]

    public var backgroundHex: String?
    public var paddingRatio: Double
    public var cornerStyle: String?

    public init(
        backgroundHex: String? = nil,
        paddingRatio: Double = EdgeLogoBadgeStyle.defaultPaddingRatio,
        cornerStyle: String? = nil
    ) {
        self.backgroundHex = Self.sanitizeOptionalHex(backgroundHex)
        self.paddingRatio = Self.clampPaddingRatio(paddingRatio)
        self.cornerStyle = Self.sanitizeCornerStyle(cornerStyle)
    }

    private enum CodingKeys: String, CodingKey {
        case backgroundHex
        case paddingRatio
        case cornerStyle
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawHex = try container.decodeIfPresent(String.self, forKey: .backgroundHex)
        let rawPadding = try container.decodeIfPresent(Double.self, forKey: .paddingRatio) ?? Self.defaultPaddingRatio
        let rawCorner = try container.decodeIfPresent(String.self, forKey: .cornerStyle)
        self.init(backgroundHex: rawHex, paddingRatio: rawPadding, cornerStyle: rawCorner)
    }

    public static func clampPaddingRatio(_ value: Double) -> Double {
        guard value.isFinite else { return defaultPaddingRatio }
        return min(max(value, paddingRatioRange.lowerBound), paddingRatioRange.upperBound)
    }

    public static func sanitizeOptionalHex(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              let parsed = EdgeSkinSanitizer.parseHex(trimmed) else {
            return nil
        }
        return parsed.hexString
    }

    public static func sanitizeCornerStyle(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              validCornerStyles.contains(trimmed) else {
            return nil
        }
        return trimmed
    }
}

public struct EdgeLogoMatchRule: Codable, Equatable, Sendable {
    public static let priorityBoostRange: ClosedRange<Int> = -50...50

    public var hostPorts: [String]?
    public var domains: [String]?
    public var urlPatterns: [String]?
    public var ports: [Int]?
    public var pathKeywords: [String]?
    public var titleKeywords: [String]?
    public var priorityBoost: Int?

    public init(
        hostPorts: [String]? = nil,
        domains: [String]? = nil,
        urlPatterns: [String]? = nil,
        ports: [Int]? = nil,
        pathKeywords: [String]? = nil,
        titleKeywords: [String]? = nil,
        priorityBoost: Int? = nil
    ) {
        self.hostPorts = Self.cleanStrings(hostPorts)
        self.domains = Self.cleanStrings(domains)
        self.urlPatterns = Self.cleanStrings(urlPatterns)
        self.ports = Self.cleanPorts(ports)
        self.pathKeywords = Self.cleanStrings(pathKeywords)
        self.titleKeywords = Self.cleanStrings(titleKeywords)
        if let priorityBoost {
            self.priorityBoost = Self.clampPriorityBoost(priorityBoost)
        } else {
            self.priorityBoost = nil
        }
    }

    public var clampedPriorityBoost: Int {
        Self.clampPriorityBoost(priorityBoost ?? 0)
    }

    public static func clampPriorityBoost(_ raw: Int) -> Int {
        min(max(raw, priorityBoostRange.lowerBound), priorityBoostRange.upperBound)
    }

    private enum CodingKeys: String, CodingKey {
        case hostPorts
        case domains
        case urlPatterns
        case ports
        case pathKeywords
        case titleKeywords
        case priorityBoost
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let hostPorts = try container.decodeIfPresent([String].self, forKey: .hostPorts)
        let domains = try container.decodeIfPresent([String].self, forKey: .domains)
        let urlPatterns = try container.decodeIfPresent([String].self, forKey: .urlPatterns)
        let ports = try container.decodeIfPresent([Int].self, forKey: .ports)
        let pathKeywords = try container.decodeIfPresent([String].self, forKey: .pathKeywords)
        let titleKeywords = try container.decodeIfPresent([String].self, forKey: .titleKeywords)
        let priorityBoost = try container.decodeIfPresent(Int.self, forKey: .priorityBoost)
        self.init(
            hostPorts: hostPorts,
            domains: domains,
            urlPatterns: urlPatterns,
            ports: ports,
            pathKeywords: pathKeywords,
            titleKeywords: titleKeywords,
            priorityBoost: priorityBoost
        )
    }

    private static func cleanStrings(_ raw: [String]?) -> [String]? {
        guard let raw else { return nil }
        let cleaned = raw
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) }
        return cleaned.isEmpty ? nil : cleaned
    }

    private static func cleanPorts(_ raw: [Int]?) -> [Int]? {
        guard let raw else { return nil }
        let cleaned = raw.filter { (1...65_535).contains($0) }
        return cleaned.isEmpty ? nil : cleaned
    }
}

public struct EdgeLogoPackEntry: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var iconFile: String
    public var badgeStyle: EdgeLogoBadgeStyle?
    public var match: EdgeLogoMatchRule

    public init(
        id: String,
        name: String,
        iconFile: String,
        badgeStyle: EdgeLogoBadgeStyle? = nil,
        match: EdgeLogoMatchRule
    ) {
        self.id = id
        self.name = name
        self.iconFile = iconFile
        self.badgeStyle = badgeStyle
        self.match = match
    }
}

public struct EdgeLogoPackDefinition: Codable, Equatable, Identifiable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var id: String
    public var name: String
    public var subtitle: String
    public var version: String
    public var author: String
    public var category: String
    public var enabledByDefault: Bool
    public var entries: [EdgeLogoPackEntry]
    public var isBundled: Bool

    public init(
        schemaVersion: Int = EdgeLogoPackDefinition.currentSchemaVersion,
        id: String,
        name: String,
        subtitle: String = "",
        version: String = "1.0.0",
        author: String = "EdgeDeck",
        category: String = "general",
        enabledByDefault: Bool = true,
        entries: [EdgeLogoPackEntry] = [],
        isBundled: Bool = false
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.name = name
        self.subtitle = subtitle
        self.version = version
        self.author = author
        self.category = category
        self.enabledByDefault = enabledByDefault
        self.entries = entries
        self.isBundled = isBundled
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case id
        case name
        case subtitle
        case version
        case author
        case category
        case enabledByDefault
        case entries
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? Self.currentSchemaVersion
        self.id = try container.decode(String.self, forKey: .id).trimmingCharacters(in: .whitespacesAndNewlines)
        self.name = try container.decodeIfPresent(String.self, forKey: .name) ?? self.id
        self.subtitle = try container.decodeIfPresent(String.self, forKey: .subtitle) ?? ""
        self.version = try container.decodeIfPresent(String.self, forKey: .version) ?? "1.0.0"
        self.author = try container.decodeIfPresent(String.self, forKey: .author) ?? "Custom"
        self.category = try container.decodeIfPresent(String.self, forKey: .category) ?? "general"
        self.enabledByDefault = try container.decodeIfPresent(Bool.self, forKey: .enabledByDefault) ?? true
        self.entries = try container.decodeIfPresent([EdgeLogoPackEntry].self, forKey: .entries) ?? []
        self.isBundled = false
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(subtitle, forKey: .subtitle)
        try container.encode(version, forKey: .version)
        try container.encode(author, forKey: .author)
        try container.encode(category, forKey: .category)
        try container.encode(enabledByDefault, forKey: .enabledByDefault)
        try container.encode(entries, forKey: .entries)
    }
}

public struct EdgeLogoMatchResult: Equatable, Sendable {
    public let packID: String
    public let entry: EdgeLogoPackEntry
    public let iconURL: URL
    public let score: Int
    public let matchedBy: String

    public init(
        packID: String,
        entry: EdgeLogoPackEntry,
        iconURL: URL,
        score: Int,
        matchedBy: String
    ) {
        self.packID = packID
        self.entry = entry
        self.iconURL = iconURL
        self.score = score
        self.matchedBy = matchedBy
    }
}

public enum EdgeLogoPackValidator {
    public static let maxPackJSONBytes: Int = 262_144       // 256 KB
    public static let maxIconFileBytes: Int = 524_288       // 512 KB
    public static let maxArchiveBytes: UInt64 = 10_485_760  // 10 MB
    public static let maxArchiveFileCount: Int = 256
    public static let allowedIconExtensions: Set<String> = ["png", "webp", "jpg", "jpeg", "icns", "svg"]

    /// Validates a pack-relative icon path. Rejects `..`, `.`, leading `/`, `\`, `://`,
    /// control characters, empty segments, and non-whitelisted icon extensions.
    public static func sanitizeIconPath(_ raw: String) -> String? {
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
        guard allowedIconExtensions.contains(ext) else {
            return nil
        }
        return trimmed
    }

    public static func resolveIconURL(relativePath: String, inside packDirectory: URL) -> URL? {
        guard let cleanPath = sanitizeIconPath(relativePath) else { return nil }
        return EdgeSkinSanitizer.resolveSafeAssetURL(
            relativePath: cleanPath,
            inside: packDirectory,
            allowedExtensions: allowedIconExtensions,
            maxBytes: maxIconFileBytes
        )
    }

    public static func decodePackJSON(from data: Data) throws -> EdgeLogoPackDefinition {
        guard data.count <= maxPackJSONBytes else {
            throw EdgeLogoPackError.fileTooLarge(data.count)
        }
        guard String(data: data, encoding: .utf8) != nil else {
            throw EdgeLogoPackError.invalidUTF8
        }
        let decoded: EdgeLogoPackDefinition
        do {
            decoded = try JSONDecoder().decode(EdgeLogoPackDefinition.self, from: data)
        } catch {
            throw EdgeLogoPackError.invalidJSON(error.localizedDescription)
        }
        guard decoded.schemaVersion == EdgeLogoPackDefinition.currentSchemaVersion else {
            throw EdgeLogoPackError.invalidJSON("unsupported schemaVersion \(decoded.schemaVersion) (expected 1)")
        }
        guard EdgeExtensionManifest.isSafeIdentifier(decoded.id) else {
            throw EdgeLogoPackError.invalidPackID(decoded.id)
        }
        var seenEntryIDs: Set<String> = []
        var cleanEntries: [EdgeLogoPackEntry] = []
        cleanEntries.reserveCapacity(decoded.entries.count)
        for entry in decoded.entries {
            let trimmedID = entry.id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard EdgeExtensionManifest.isSafeIdentifier(trimmedID) else {
                throw EdgeLogoPackError.invalidJSON("invalid entry id: \(entry.id)")
            }
            guard seenEntryIDs.insert(trimmedID).inserted else {
                throw EdgeLogoPackError.invalidJSON("duplicate entry id: \(trimmedID)")
            }
            guard let cleanIcon = sanitizeIconPath(entry.iconFile) else {
                throw EdgeLogoPackError.invalidIconPath(entry.iconFile)
            }
            let cleanName = sanitizeText(entry.name, fallback: trimmedID, maxLength: 80)
            cleanEntries.append(EdgeLogoPackEntry(
                id: trimmedID,
                name: cleanName,
                iconFile: cleanIcon,
                badgeStyle: entry.badgeStyle,
                match: entry.match
            ))
        }
        return EdgeLogoPackDefinition(
            schemaVersion: decoded.schemaVersion,
            id: decoded.id,
            name: sanitizeText(decoded.name, fallback: decoded.id, maxLength: 64),
            subtitle: sanitizeText(decoded.subtitle, fallback: "", maxLength: 160),
            version: sanitizeText(decoded.version, fallback: "1.0.0", maxLength: 32),
            author: sanitizeText(decoded.author, fallback: "Custom", maxLength: 64),
            category: sanitizeText(decoded.category, fallback: "general", maxLength: 40),
            enabledByDefault: decoded.enabledByDefault,
            entries: cleanEntries,
            isBundled: decoded.isBundled
        )
    }

    public static func loadPack(
        from directoryURL: URL,
        isBundled: Bool,
        requireDirectoryNameMatch: Bool = true
    ) throws -> (pack: EdgeLogoPackDefinition, resolvedIcons: [String: URL]) {
        let fm = FileManager.default
        let resolvedManifest = try EdgeExtensionPathPolicy.resolve(relativePath: "pack.json", inside: directoryURL)
        var st = stat()
        guard Darwin.lstat(resolvedManifest.path, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG else {
            throw EdgeLogoPackError.invalidJSON("pack.json is missing or not a regular file")
        }
        if st.st_size > Int64(maxPackJSONBytes) {
            throw EdgeLogoPackError.fileTooLarge(Int(st.st_size))
        }
        let data = try Data(contentsOf: resolvedManifest)
        var pack = try decodePackJSON(from: data)
        pack.isBundled = isBundled
        if requireDirectoryNameMatch && pack.id != directoryURL.lastPathComponent {
            throw EdgeLogoPackError.invalidPackID(
                "directory \(directoryURL.lastPathComponent) does not match pack id \(pack.id)"
            )
        }

        var resolvedIcons: [String: URL] = [:]
        resolvedIcons.reserveCapacity(pack.entries.count)
        for entry in pack.entries {
            let lexicalCandidate = directoryURL.appendingPathComponent(entry.iconFile, isDirectory: false)
            if let attrs = try? fm.attributesOfItem(atPath: lexicalCandidate.path),
               let size = attrs[.size] as? Int,
               size > maxIconFileBytes {
                throw EdgeLogoPackError.iconTooLarge(size)
            }
            guard let iconURL = resolveIconURL(relativePath: entry.iconFile, inside: directoryURL) else {
                throw EdgeLogoPackError.invalidIconPath(entry.iconFile)
            }
            resolvedIcons[entry.id] = iconURL
        }
        return (pack, resolvedIcons)
    }

    private static func sanitizeText(_ raw: String, fallback: String, maxLength: Int) -> String {
        let filtered = String(raw.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if filtered.isEmpty { return fallback }
        return String(filtered.prefix(maxLength))
    }
}

/// Pure value-type, pre-indexed deterministic Logo Pack matcher performing ZERO disk I/O at match time.
public struct EdgeLogoPackMatcher: Equatable, Sendable {
    public struct IndexedPack: Equatable, Sendable {
        public let pack: EdgeLogoPackDefinition
        public let iconURLsByEntryID: [String: URL]

        public init(pack: EdgeLogoPackDefinition, iconURLsByEntryID: [String: URL]) {
            self.pack = pack
            self.iconURLsByEntryID = iconURLsByEntryID
        }
    }

    private struct CompiledHostPort: Equatable, Sendable {
        let raw: String
        let normalizedHost: String
        let port: Int
    }

    private struct CompiledURLPattern: Equatable, Sendable {
        let raw: String
        let lowercased: String
        let nonWildcardCount: Int
    }

    private struct CompiledEntry: Equatable, Sendable {
        let packID: String
        let entry: EdgeLogoPackEntry
        let iconURL: URL
        let boost: Int
        let hostPorts: [CompiledHostPort]
        let domains: [String]
        let urlPatterns: [CompiledURLPattern]
        let ports: Set<Int>
        let pathKeywords: [String]
        let titleKeywords: [String]
    }

    private let compiledEntries: [CompiledEntry]

    public init(indexedPacks: [IndexedPack] = []) {
        var entries: [CompiledEntry] = []
        for indexed in indexedPacks {
            for entry in indexed.pack.entries {
                guard let iconURL = indexed.iconURLsByEntryID[entry.id] else { continue }
                let rule = entry.match
                let compiledHostPorts: [CompiledHostPort] = (rule.hostPorts ?? []).compactMap { raw in
                    guard let parsed = Self.parseHostPort(raw) else { return nil }
                    return CompiledHostPort(raw: raw, normalizedHost: parsed.host, port: parsed.port)
                }
                let compiledDomains: [String] = (rule.domains ?? []).compactMap { raw in
                    let normalized = Self.normalizeDomain(raw)
                    return normalized.isEmpty ? nil : normalized
                }
                let compiledPatterns: [CompiledURLPattern] = (rule.urlPatterns ?? []).compactMap { raw in
                    let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    guard !lower.isEmpty else { return nil }
                    let nonWild = lower.filter { $0 != "*" }.count
                    return CompiledURLPattern(raw: raw, lowercased: lower, nonWildcardCount: nonWild)
                }
                let compiledPorts = Set(rule.ports ?? [])
                let compiledPathKWs = (rule.pathKeywords ?? [])
                    .map { $0.lowercased() }
                    .filter { !$0.isEmpty }
                let compiledTitleKWs = (rule.titleKeywords ?? [])
                    .map { $0.lowercased() }
                    .filter { !$0.isEmpty }

                entries.append(CompiledEntry(
                    packID: indexed.pack.id,
                    entry: entry,
                    iconURL: iconURL,
                    boost: rule.clampedPriorityBoost,
                    hostPorts: compiledHostPorts,
                    domains: compiledDomains,
                    urlPatterns: compiledPatterns,
                    ports: compiledPorts,
                    pathKeywords: compiledPathKWs,
                    titleKeywords: compiledTitleKWs
                ))
            }
        }
        self.compiledEntries = entries
    }

    public var isEmpty: Bool {
        compiledEntries.isEmpty
    }

    public var indexedEntryCount: Int {
        compiledEntries.count
    }

    public func match(
        for item: EdgePinnedItem,
        includeApplications: Bool = false
    ) -> EdgeLogoMatchResult? {
        if item.kind == .application && !includeApplications {
            return nil
        }
        guard !compiledEntries.isEmpty else { return nil }

        let context = MatchContext(item: item)
        var best: EdgeLogoMatchResult?

        for compiled in compiledEntries {
            guard let hit = evaluate(entry: compiled, context: context) else { continue }
            if let current = best {
                // Strictly greater preserves tie-break: earlier enabled pack > earlier entry.
                if hit.score > current.score {
                    best = hit
                }
            } else {
                best = hit
            }
        }
        return best
    }

    public func matchPreview(
        urlOrTitle: String,
        kind: EdgePinnedItemKind = .webURL
    ) -> EdgeLogoMatchResult? {
        let trimmed = urlOrTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let target: String
        let title: String
        switch kind {
        case .webURL:
            if trimmed.lowercased().hasPrefix("http://") || trimmed.lowercased().hasPrefix("https://") {
                target = trimmed
                title = trimmed
            } else if trimmed.contains(".") || trimmed.contains(":") || trimmed.lowercased().hasPrefix("localhost") {
                let hostProbe = trimmed.split(separator: "/").first.map(String.init) ?? trimmed
                let hostOnly = Self.parseHostPort(hostProbe)?.host ?? Self.normalizeHost(hostProbe)
                let scheme = Self.isLoopbackOrLANHost(hostOnly) ? "http" : "https"
                target = "\(scheme)://\(trimmed)"
                title = trimmed
            } else {
                target = ""
                title = trimmed
            }
        case .localHTML, .cliAgent, .fileLink, .folderLink, .application, .textSnippet:
            target = trimmed
            title = trimmed
        }

        let synthetic = EdgePinnedItem(
            kind: kind,
            title: title,
            target: target
        )
        return match(for: synthetic, includeApplications: kind == .application)
    }

    private struct MatchContext {
        let kind: EdgePinnedItemKind
        let normalizedHost: String?
        let domainHost: String?
        let effectivePort: Int?
        let explicitPort: Int?
        let isLoopbackOrLAN: Bool
        let lowercasedURLCandidates: [String]
        let lowercasedPathHaystack: String?
        let lowercasedTitleHaystacks: [String]

        init(item: EdgePinnedItem) {
            self.kind = item.kind

            if item.kind == .webURL,
               let url = URL(string: item.target),
               let rawHost = url.host,
               !rawHost.isEmpty {
                let normHost = EdgeLogoPackMatcher.normalizeHost(rawHost)
                self.normalizedHost = normHost
                self.domainHost = EdgeLogoPackMatcher.stripLeadingWWW(normHost)
                self.explicitPort = url.port
                let scheme = url.scheme?.lowercased()
                if let explicit = url.port {
                    self.effectivePort = explicit
                } else if scheme == "https" {
                    self.effectivePort = 443
                } else if scheme == "http" {
                    self.effectivePort = 80
                } else {
                    self.effectivePort = nil
                }
                self.isLoopbackOrLAN = EdgeLogoPackMatcher.isLoopbackOrLANHost(rawHost)

                let lowerRaw = item.target.lowercased()
                var candidates = [lowerRaw]
                if normHost == "localhost" {
                    var comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
                    comps?.host = "localhost"
                    if let normalizedURLStr = comps?.string?.lowercased(), normalizedURLStr != lowerRaw {
                        candidates.append(normalizedURLStr)
                    }
                }
                self.lowercasedURLCandidates = candidates
                let pathPart = url.path.lowercased()
                self.lowercasedPathHaystack = pathPart.isEmpty ? nil : pathPart
            } else {
                self.normalizedHost = nil
                self.domainHost = nil
                self.effectivePort = nil
                self.explicitPort = nil
                self.isLoopbackOrLAN = false
                self.lowercasedURLCandidates = []
                if item.kind != .textSnippet && !item.target.isEmpty {
                    self.lowercasedPathHaystack = item.target.lowercased()
                } else {
                    self.lowercasedPathHaystack = nil
                }
            }

            var titles: [String] = []
            let lowerTitle = item.title.lowercased()
            if !lowerTitle.isEmpty {
                titles.append(lowerTitle)
            }
            if item.kind == .cliAgent {
                let execName = URL(fileURLWithPath: item.target).lastPathComponent.lowercased()
                if !execName.isEmpty && !titles.contains(execName) {
                    titles.append(execName)
                }
                let lowerSub = item.subtitleText.lowercased()
                if !lowerSub.isEmpty && !titles.contains(lowerSub) {
                    titles.append(lowerSub)
                }
            }
            self.lowercasedTitleHaystacks = titles
        }
    }

    private func evaluate(entry: CompiledEntry, context: MatchContext) -> EdgeLogoMatchResult? {
        var bestTierScore: Int?
        var bestReason: String?

        func consider(_ score: Int, reason: String) {
            if let existing = bestTierScore {
                if score > existing {
                    bestTierScore = score
                    bestReason = reason
                }
            } else {
                bestTierScore = score
                bestReason = reason
            }
        }

        // Tier 5 (500): hostPorts exact match (with loopback normalization)
        if let itemHost = context.normalizedHost, let itemPort = context.effectivePort {
            for hp in entry.hostPorts {
                if hp.normalizedHost == itemHost && hp.port == itemPort {
                    consider(500 + entry.boost, reason: "hostPort:\(hp.raw)")
                    break
                }
            }
        }

        // Tier 4 (400 + min(domain.count, 80)): domains exact or subdomain suffix (strip leading www.)
        if let itemDomain = context.domainHost {
            for ruleDomain in entry.domains {
                if itemDomain == ruleDomain || itemDomain.hasSuffix("." + ruleDomain) {
                    consider(400 + min(ruleDomain.count, 80) + entry.boost, reason: "domain:\(ruleDomain)")
                }
            }
        }

        // Tier 3 (300 + min(nonWildcardChars, 80)): urlPatterns case-insensitive * glob (zero regex)
        if !context.lowercasedURLCandidates.isEmpty && !entry.urlPatterns.isEmpty {
            for pat in entry.urlPatterns {
                if context.lowercasedURLCandidates.contains(where: { Self.wildcardMatch(pattern: pat.lowercased, text: $0) }) {
                    consider(300 + min(pat.nonWildcardCount, 80) + entry.boost, reason: "urlPattern:\(pat.raw)")
                }
            }
        }

        // Tier 3 (300): ports match on loopback/LAN host
        if context.isLoopbackOrLAN, let port = context.explicitPort, entry.ports.contains(port) {
            consider(300 + entry.boost, reason: "port:\(port)")
        }

        // Tier 2 (200 + min(kw.count, 80)): pathKeywords case-insensitive substring on URL path or file path
        if let pathHaystack = context.lowercasedPathHaystack, !entry.pathKeywords.isEmpty {
            for kw in entry.pathKeywords {
                if pathHaystack.contains(kw) {
                    consider(200 + min(kw.count, 80) + entry.boost, reason: "pathKeyword:\(kw)")
                }
            }
        }

        // Tier 1 (100 + min(kw.count, 80)): titleKeywords case-insensitive substring on item.title (+ cliAgent exec/subtitle)
        if !context.lowercasedTitleHaystacks.isEmpty && !entry.titleKeywords.isEmpty {
            for kw in entry.titleKeywords {
                if context.lowercasedTitleHaystacks.contains(where: { $0.contains(kw) }) {
                    consider(100 + min(kw.count, 80) + entry.boost, reason: "titleKeyword:\(kw)")
                }
            }
        }

        guard let finalScore = bestTierScore, let reason = bestReason else {
            return nil
        }
        return EdgeLogoMatchResult(
            packID: entry.packID,
            entry: entry.entry,
            iconURL: entry.iconURL,
            score: finalScore,
            matchedBy: reason
        )
    }

    /// Normalizes hostnames so `127.0.0.1`, `localhost`, `[::1]`, `::1`, `0.0.0.0` are equivalent (`"localhost"`).
    public static func normalizeHost(_ raw: String) -> String {
        var host = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if host.hasPrefix("[") && host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        switch host {
        case "127.0.0.1", "localhost", "::1", "0:0:0:0:0:0:0:1", "0.0.0.0":
            return "localhost"
        default:
            return host
        }
    }

    public static func stripLeadingWWW(_ host: String) -> String {
        if host.hasPrefix("www.") && host.count > 4 {
            return String(host.dropFirst(4))
        }
        return host
    }

    public static func normalizeDomain(_ raw: String) -> String {
        let host = normalizeHost(raw)
        return stripLeadingWWW(host)
    }

    public static func isLoopbackOrLANHost(_ raw: String) -> Bool {
        let normalized = normalizeHost(raw)
        if normalized == "localhost" {
            return true
        }
        return EdgePinInputResolver.isLocalOrPrivateLANHost(raw)
    }

    private static func parseHostPort(_ raw: String) -> (host: String, port: Int)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("[") {
            guard let closeIdx = trimmed.firstIndex(of: "]") else { return nil }
            let hostPart = String(trimmed[trimmed.index(after: trimmed.startIndex)..<closeIdx])
            let afterBracket = trimmed.index(after: closeIdx)
            guard afterBracket < trimmed.endIndex, trimmed[afterBracket] == ":" else { return nil }
            let portStr = String(trimmed[trimmed.index(after: afterBracket)...])
            guard let port = Int(portStr), (1...65_535).contains(port) else { return nil }
            return (normalizeHost(hostPart), port)
        }
        guard let colonIdx = trimmed.lastIndex(of: ":") else { return nil }
        let hostPart = String(trimmed[..<colonIdx])
        let portStr = String(trimmed[trimmed.index(after: colonIdx)...])
        guard !hostPart.isEmpty, let port = Int(portStr), (1...65_535).contains(port) else { return nil }
        return (normalizeHost(hostPart), port)
    }

    /// Zero-regex, bounded iterative `*` wildcard matcher (case-insensitive inputs expected).
    public static func wildcardMatch(pattern: String, text: String) -> Bool {
        let p = Array(pattern)
        let t = Array(text)
        var pi = 0
        var ti = 0
        var starIdx: Int?
        var matchIdx = 0

        while ti < t.count {
            if pi < p.count && p[pi] == t[ti] {
                pi += 1
                ti += 1
            } else if pi < p.count && p[pi] == "*" {
                starIdx = pi
                matchIdx = ti
                pi += 1
            } else if let star = starIdx {
                pi = star + 1
                matchIdx += 1
                ti = matchIdx
            } else {
                return false
            }
        }
        while pi < p.count && p[pi] == "*" {
            pi += 1
        }
        return pi == p.count
    }
}

@MainActor
public final class EdgeLogoPackStore: ObservableObject {
    public static let shared = EdgeLogoPackStore()

    public let paths: EdgeAppPaths
    public let preferences: EdgeDeckPreferences
    public let bundledSearchRoots: [URL]

    @Published public private(set) var packs: [EdgeLogoPackDefinition] = []
    @Published public private(set) var enabledPackIDs: [String] = []
    @Published public private(set) var revision: Int = 0
    @Published public private(set) var loadErrors: [String] = []

    private var packDirectoriesByID: [String: URL] = [:]
    private var bundledDirectoriesByID: [String: URL] = [:]
    private var resolvedIconsByPackID: [String: [String: URL]] = [:]
    private var matcher = EdgeLogoPackMatcher()

    public init(
        paths: EdgeAppPaths = .shared,
        preferences: EdgeDeckPreferences = .shared,
        bundledSearchRoots: [URL]? = nil
    ) {
        self.paths = paths
        self.preferences = preferences
        self.bundledSearchRoots = bundledSearchRoots ?? Self.defaultBundledIconPacksSearchRoots()
        reload()
    }

    public nonisolated static func defaultBundledIconPacksSearchRoots() -> [URL] {
        EdgePureDataArchive.defaultBundledResourceSearchRoots(folderName: "bundled-icon-packs")
    }

    public var enabledPackCount: Int {
        enabledPackIDs.count
    }

    public var totalEnabledEntryCount: Int {
        let enabledSet = Set(enabledPackIDs)
        return packs
            .filter { enabledSet.contains($0.id) }
            .reduce(0) { $0 + $1.entries.count }
    }

    public var bundledPacks: [EdgeLogoPackDefinition] {
        packs.filter(\.isBundled)
    }

    public var userPacks: [EdgeLogoPackDefinition] {
        packs.filter { !$0.isBundled }
    }

    /// Enabled packs in priority order, followed by disabled packs in discovery order.
    public var orderedPacks: [EdgeLogoPackDefinition] {
        let byID = Dictionary(uniqueKeysWithValues: packs.map { ($0.id, $0) })
        let enabled = enabledPackIDs.compactMap { byID[$0] }
        let enabledSet = Set(enabledPackIDs)
        let disabled = packs.filter { !enabledSet.contains($0.id) }
        return enabled + disabled
    }

    public func pack(for id: String) -> EdgeLogoPackDefinition? {
        packs.first { $0.id == id }
    }

    public func packDirectoryURL(for packID: String) -> URL? {
        packDirectoriesByID[packID]
    }

    public func isPackEnabled(_ id: String) -> Bool {
        enabledPackIDs.contains(id)
    }

    public func reload() {
        let fm = FileManager.default
        var errors: [String] = []
        var loadedBundledByID: [String: EdgeLogoPackDefinition] = [:]
        var bundledOrder: [String] = []
        var newBundledDirs: [String: URL] = [:]
        var newIconsByPackID: [String: [String: URL]] = [:]

        // 1. Discover bundled packs from `bundled-icon-packs/<pack-id>/pack.json`.
        for searchRoot in bundledSearchRoots {
            let rootURL = searchRoot.standardizedFileURL
            guard fm.fileExists(atPath: rootURL.path),
                  let children = try? fm.contentsOfDirectory(
                      at: rootURL,
                      includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                      options: [.skipsHiddenFiles]
                  ) else {
                continue
            }
            for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let vals = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard vals?.isDirectory == true, vals?.isSymbolicLink != true else { continue }
                let manifestFile = child.appendingPathComponent("pack.json", isDirectory: false)
                guard fm.fileExists(atPath: manifestFile.path) else { continue }
                do {
                    let (pack, icons) = try EdgeLogoPackValidator.loadPack(from: child, isBundled: true)
                    guard loadedBundledByID[pack.id] == nil else { continue }
                    loadedBundledByID[pack.id] = pack
                    bundledOrder.append(pack.id)
                    newBundledDirs[pack.id] = child.standardizedFileURL
                    newIconsByPackID[pack.id] = icons
                } catch {
                    errors.append("bundled/\(child.lastPathComponent): \(error.localizedDescription)")
                }
            }
        }

        // 2. Discover user packs from `~/Library/Application Support/EdgeDeck/IconPacks/<pack-id>/pack.json`.
        var loadedUserByID: [String: EdgeLogoPackDefinition] = [:]
        var userOrder: [String] = []
        var newPackDirs = newBundledDirs
        let userRoot = paths.iconPacksDirectory.standardizedFileURL

        if fm.fileExists(atPath: userRoot.path) {
            do {
                let children = try fm.contentsOfDirectory(
                    at: userRoot,
                    includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                    options: [.skipsHiddenFiles]
                )
                for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                    let vals = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                    guard vals?.isDirectory == true, vals?.isSymbolicLink != true else { continue }
                    let manifestFile = child.appendingPathComponent("pack.json", isDirectory: false)
                    guard fm.fileExists(atPath: manifestFile.path) else { continue }
                    do {
                        let (pack, icons) = try EdgeLogoPackValidator.loadPack(from: child, isBundled: false)
                        loadedUserByID[pack.id] = pack
                        if loadedBundledByID[pack.id] == nil {
                            userOrder.append(pack.id)
                        }
                        newPackDirs[pack.id] = child.standardizedFileURL
                        newIconsByPackID[pack.id] = icons
                    } catch {
                        errors.append("\(child.lastPathComponent): \(error.localizedDescription)")
                    }
                }
            } catch {
                errors.append("Unable to enumerate icon packs: \(error.localizedDescription)")
            }
        }

        var merged: [EdgeLogoPackDefinition] = []
        for id in bundledOrder {
            if let userOverride = loadedUserByID[id] {
                merged.append(userOverride)
            } else if let bundled = loadedBundledByID[id] {
                merged.append(bundled)
            }
        }
        for id in userOrder {
            if let userPack = loadedUserByID[id] {
                merged.append(userPack)
            }
        }

        let validIDs = Set(merged.map(\.id))
        let resolvedEnabled: [String]
        if !preferences.hasCustomizedIconPacks {
            resolvedEnabled = merged
                .filter(\.enabledByDefault)
                .map(\.id)
        } else {
            resolvedEnabled = preferences.enabledIconPackIDs.filter { validIDs.contains($0) }
        }

        packs = merged
        bundledDirectoriesByID = newBundledDirs
        packDirectoriesByID = newPackDirs
        resolvedIconsByPackID = newIconsByPackID
        enabledPackIDs = resolvedEnabled
        loadErrors = errors
        rebuildMatcherAndBumpRevision()
    }

    public func setPackEnabled(_ id: String, enabled: Bool) {
        guard pack(for: id) != nil else { return }
        var next = enabledPackIDs
        if enabled {
            if !next.contains(id) {
                next.append(id)
            }
        } else {
            next.removeAll { $0 == id }
        }
        preferences.hasCustomizedIconPacks = true
        preferences.enabledIconPackIDs = next
        enabledPackIDs = next
        rebuildMatcherAndBumpRevision()
    }

    public func canMovePack(id: String, direction: Int) -> Bool {
        guard direction != 0, let idx = enabledPackIDs.firstIndex(of: id) else { return false }
        let target = idx + (direction < 0 ? -1 : 1)
        return enabledPackIDs.indices.contains(target)
    }

    public func movePack(id: String, direction: Int) {
        guard direction != 0, let idx = enabledPackIDs.firstIndex(of: id) else { return }
        let target = idx + (direction < 0 ? -1 : 1)
        guard enabledPackIDs.indices.contains(target) else { return }
        var next = enabledPackIDs
        next.swapAt(idx, target)
        preferences.hasCustomizedIconPacks = true
        preferences.enabledIconPackIDs = next
        enabledPackIDs = next
        rebuildMatcherAndBumpRevision()
    }

    public func resetEnabledPacksToDefaults() {
        preferences.hasCustomizedIconPacks = false
        preferences.enabledIconPackIDs = []
        let defaults = packs.filter(\.enabledByDefault).map(\.id)
        enabledPackIDs = defaults
        rebuildMatcherAndBumpRevision()
    }

    public func match(
        for item: EdgePinnedItem,
        includeApplications: Bool = false
    ) -> EdgeLogoMatchResult? {
        matcher.match(for: item, includeApplications: includeApplications)
    }

    public func matchPreview(
        urlOrTitle: String,
        kind: EdgePinnedItemKind = .webURL
    ) -> EdgeLogoMatchResult? {
        matcher.matchPreview(urlOrTitle: urlOrTitle, kind: kind)
    }

    public func iconURL(for packID: String, iconFile: String) -> URL? {
        guard let dir = packDirectoriesByID[packID] else { return nil }
        return EdgeLogoPackValidator.resolveIconURL(relativePath: iconFile, inside: dir)
    }

    /// Imports a `.edgelogopack` ZIP archive with strict Zip-Slip, symlink, executable, size & file-count checks.
    @discardableResult
    public func importPackArchive(from url: URL) throws -> EdgeLogoPackDefinition {
        let fm = FileManager.default
        let limits = EdgePureDataArchive.Limits(
            maxArchiveBytes: EdgeLogoPackValidator.maxArchiveBytes,
            maxFileCount: EdgeLogoPackValidator.maxArchiveFileCount,
            rejectExecutables: true
        )
        let stagingDir: URL
        do {
            stagingDir = try EdgePureDataArchive.preflightAndExtract(archiveURL: url, limits: limits)
        } catch let error as EdgePureDataArchiveError {
            throw Self.mapArchiveError(error)
        }
        defer { try? fm.removeItem(at: stagingDir) }

        let sourceRoot: URL
        do {
            sourceRoot = try EdgePureDataArchive.locatePackageRoot(in: stagingDir, manifestFilename: "pack.json")
        } catch let error as EdgePureDataArchiveError {
            throw Self.mapArchiveError(error)
        }

        let (validatedPack, _) = try EdgeLogoPackValidator.loadPack(
            from: sourceRoot,
            isBundled: false,
            requireDirectoryNameMatch: false
        )

        let packsRoot = paths.iconPacksDirectory.standardizedFileURL
        try fm.createDirectory(at: packsRoot, withIntermediateDirectories: true)
        let siblingStage = packsRoot.appendingPathComponent(".edgedeck-pack-stage-\(UUID().uuidString)", isDirectory: true)
        let stagedPackDir = siblingStage.appendingPathComponent(validatedPack.id, isDirectory: true)
        try fm.createDirectory(at: siblingStage, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: siblingStage) }

        try fm.copyItem(at: sourceRoot, to: stagedPackDir)

        let targetDir = paths.iconPackDirectory(for: validatedPack.id)
        if fm.fileExists(atPath: targetDir.path) {
            _ = try fm.replaceItemAt(targetDir, withItemAt: stagedPackDir, backupItemName: nil, options: [])
        } else {
            try fm.moveItem(at: stagedPackDir, to: targetDir)
        }

        if preferences.hasCustomizedIconPacks && validatedPack.enabledByDefault {
            var next = preferences.enabledIconPackIDs
            if !next.contains(validatedPack.id) {
                next.append(validatedPack.id)
                preferences.enabledIconPackIDs = next
            }
        }

        reload()
        return pack(for: validatedPack.id) ?? validatedPack
    }

    @discardableResult
    public func exportPackArchive(id: String, to destinationURL: URL) throws -> URL {
        guard EdgeExtensionManifest.isSafeIdentifier(id) else {
            throw EdgeLogoPackError.invalidPackID(id)
        }
        guard let sourceDir = packDirectoriesByID[id] else {
            throw EdgeLogoPackError.packNotFound(id)
        }
        // Re-validate before exporting so corrupt/tampered packs are never archived.
        _ = try EdgeLogoPackValidator.loadPack(from: sourceDir, isBundled: false, requireDirectoryNameMatch: false)

        let fm = FileManager.default
        let stagingParent = fm.temporaryDirectory
            .appendingPathComponent("edgedeck-pack-export-\(UUID().uuidString)", isDirectory: true)
        let stagedDir = stagingParent.appendingPathComponent(id, isDirectory: true)
        try fm.createDirectory(at: stagingParent, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stagingParent) }

        try fm.copyItem(at: sourceDir, to: stagedDir)
        do {
            return try EdgePureDataArchive.createArchive(directory: stagedDir, to: destinationURL)
        } catch let error as EdgePureDataArchiveError {
            throw Self.mapArchiveError(error)
        } catch {
            throw EdgeLogoPackError.io(error.localizedDescription)
        }
    }

    /// Copies a bundled logo pack into the user's `IconPacks/<id>/` directory if not already present,
    /// enabling safe local customization while keeping the bundled source pristine.
    @discardableResult
    public func installBundledPackCopyIfNeeded(id: String) throws -> URL {
        guard EdgeExtensionManifest.isSafeIdentifier(id) else {
            throw EdgeLogoPackError.invalidPackID(id)
        }
        let targetDir = paths.iconPackDirectory(for: id)
        let fm = FileManager.default
        if fm.fileExists(atPath: targetDir.appendingPathComponent("pack.json").path) {
            return targetDir
        }
        guard let bundledDir = bundledDirectoriesByID[id] else {
            throw EdgeLogoPackError.packNotFound(id)
        }
        try fm.createDirectory(at: paths.iconPacksDirectory, withIntermediateDirectories: true)
        try fm.copyItem(at: bundledDir, to: targetDir)
        reload()
        return targetDir
    }

    public func deleteUserPack(id: String) throws {
        guard EdgeExtensionManifest.isSafeIdentifier(id) else {
            throw EdgeLogoPackError.invalidPackID(id)
        }
        let targetDir = paths.iconPackDirectory(for: id).standardizedFileURL
        let fm = FileManager.default
        var st = stat()
        guard Darwin.lstat(targetDir.path, &st) == 0 else {
            if bundledDirectoriesByID[id] != nil {
                throw EdgeLogoPackError.bundledPackReadOnly(id)
            }
            throw EdgeLogoPackError.packNotFound(id)
        }
        if (st.st_mode & S_IFMT) == S_IFLNK {
            throw EdgeLogoPackError.archivePathTraversal(id)
        }
        do {
            try fm.removeItem(at: targetDir)
        } catch {
            throw EdgeLogoPackError.io("Unable to delete logo pack \(id): \(error.localizedDescription)")
        }

        if bundledDirectoriesByID[id] == nil && preferences.hasCustomizedIconPacks {
            let filtered = preferences.enabledIconPackIDs.filter { $0 != id }
            if filtered != preferences.enabledIconPackIDs {
                preferences.enabledIconPackIDs = filtered
            }
        }
        reload()
    }

    private func rebuildMatcherAndBumpRevision() {
        let byID = Dictionary(uniqueKeysWithValues: packs.map { ($0.id, $0) })
        let indexed: [EdgeLogoPackMatcher.IndexedPack] = enabledPackIDs.compactMap { id in
            guard let pack = byID[id],
                  let icons = resolvedIconsByPackID[id] else {
                return nil
            }
            return EdgeLogoPackMatcher.IndexedPack(pack: pack, iconURLsByEntryID: icons)
        }
        matcher = EdgeLogoPackMatcher(indexedPacks: indexed)
        revision += 1
    }

    private static func mapArchiveError(_ error: EdgePureDataArchiveError) -> EdgeLogoPackError {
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
