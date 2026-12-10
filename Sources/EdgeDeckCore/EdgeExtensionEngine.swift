import CryptoKit
import Darwin
import Foundation

public enum EdgeExtensionError: Error, Equatable, LocalizedError, Sendable {
    case invalidManifest(String)
    case missingManifest(URL)
    case pathTraversal(String)
    case malformedRoute(String)
    case unsupportedURL(URL)
    case extensionNotFound(String)
    case actionNotAllowed(String)
    case notTrusted(String)
    case pendingReTrust(String)
    case io(String)

    public var errorDescription: String? {
        switch self {
        case let .invalidManifest(message): return "Invalid extension manifest: \(message)"
        case let .missingManifest(url): return "Missing extension manifest at \(url.path)"
        case let .pathTraversal(path): return "Extension path escapes its directory: \(path)"
        case let .malformedRoute(route): return "Malformed EdgeDeck extension route: \(route)"
        case let .unsupportedURL(url): return "Unsupported EdgeDeck URL: \(url.absoluteString)"
        case let .extensionNotFound(id): return "Extension not found: \(id)"
        case let .actionNotAllowed(action): return "Extension action is not allowed: \(action)"
        case let .notTrusted(id): return "Extension is not trusted: \(id)"
        case let .pendingReTrust(id): return "Extension changed since last approval and requires re-trust: \(id)"
        case let .io(message): return message
        }
    }
}

public struct EdgeExtensionAction: Codable, Equatable, Sendable {
    public let id: String
    public let title: String
    /// Path relative to the extension root directory. Only this file may be executed.
    public let executablePath: String?
    public let allowURLTrigger: Bool
    public let args: [String]
    public let timeoutSeconds: TimeInterval
    public let readOnly: Bool
    public let style: String?
    public let icon: String?

    public init(
        id: String,
        title: String? = nil,
        executablePath: String? = nil,
        allowURLTrigger: Bool = false,
        args: [String] = [],
        timeoutSeconds: TimeInterval = 20,
        readOnly: Bool = false,
        style: String? = nil,
        icon: String? = nil
    ) {
        self.id = id
        self.title = title ?? id
        self.executablePath = executablePath
        self.allowURLTrigger = allowURLTrigger
        self.args = args
        self.timeoutSeconds = Self.clampedTimeout(timeoutSeconds)
        self.readOnly = readOnly
        self.style = style
        self.icon = icon
    }

    private static func clampedTimeout(_ raw: TimeInterval?) -> TimeInterval {
        guard let raw, raw.isFinite else { return 20 }
        return min(max(raw, 1), 120)
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case title
        case path
        case script
        case executable
        case allowURLTrigger
        case allowURLTriggerSnake = "allow_url_trigger"
        case args
        case timeoutSeconds
        case timeoutSecondsSnake = "timeout_seconds"
        case timeout
        case readOnly
        case readOnlySnake = "read_only"
        case style
        case icon
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let rawID = try values.decode(String.self, forKey: .id).trimmingCharacters(in: .whitespacesAndNewlines)
        guard EdgeExtensionManifest.isSafeIdentifier(rawID) else {
            throw EdgeExtensionError.invalidManifest("action id is invalid: \(rawID)")
        }
        id = rawID
        title = try values.decodeIfPresent(String.self, forKey: .title) ?? rawID
        executablePath = try values.decodeIfPresent(String.self, forKey: .path)
            ?? values.decodeIfPresent(String.self, forKey: .script)
            ?? values.decodeIfPresent(String.self, forKey: .executable)
        allowURLTrigger = try values.decodeIfPresent(Bool.self, forKey: .allowURLTrigger)
            ?? values.decodeIfPresent(Bool.self, forKey: .allowURLTriggerSnake)
            ?? false
        args = try values.decodeIfPresent([String].self, forKey: .args) ?? []
        let rawTimeout = try values.decodeIfPresent(TimeInterval.self, forKey: .timeoutSeconds)
            ?? values.decodeIfPresent(TimeInterval.self, forKey: .timeoutSecondsSnake)
            ?? values.decodeIfPresent(TimeInterval.self, forKey: .timeout)
        timeoutSeconds = Self.clampedTimeout(rawTimeout)
        readOnly = try values.decodeIfPresent(Bool.self, forKey: .readOnly)
            ?? values.decodeIfPresent(Bool.self, forKey: .readOnlySnake)
            ?? false
        style = try values.decodeIfPresent(String.self, forKey: .style)
        icon = try values.decodeIfPresent(String.self, forKey: .icon)
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(title, forKey: .title)
        try values.encodeIfPresent(executablePath, forKey: .path)
        try values.encode(allowURLTrigger, forKey: .allowURLTrigger)
        if !args.isEmpty { try values.encode(args, forKey: .args) }
        if timeoutSeconds != 20 { try values.encode(timeoutSeconds, forKey: .timeoutSeconds) }
        if readOnly { try values.encode(readOnly, forKey: .readOnly) }
        try values.encodeIfPresent(style, forKey: .style)
        try values.encodeIfPresent(icon, forKey: .icon)
    }
}

public struct EdgeExtensionManifest: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let id: String
    public let name: String
    public let version: String
    public let subtitle: String?
    public let categoryRaw: String?
    public let icon: String
    public let logo: String?
    public let order: Int
    public let entry: String
    public let pinTo: [String]
    public let statusAction: String?
    public let quickActionIDs: [String]
    public let hasWorkbench: Bool
    public let actions: [EdgeExtensionAction]
    public let configSchema: [EdgeExtensionConfigField]

    public init(
        id: String,
        name: String,
        version: String = "1.0.0",
        subtitle: String? = nil,
        categoryRaw: String? = nil,
        icon: String = "puzzlepiece.extension",
        logo: String? = nil,
        order: Int = 100,
        entry: String = "index.html",
        pinTo: [String] = [],
        statusAction: String? = nil,
        quickActionIDs: [String] = [],
        hasWorkbench: Bool = true,
        actions: [EdgeExtensionAction] = [],
        schemaVersion: Int = 1,
        configSchema: [EdgeExtensionConfigField] = []
    ) {
        self.schemaVersion = max(1, schemaVersion)
        self.id = id
        self.name = name
        self.version = version
        self.subtitle = subtitle
        self.categoryRaw = categoryRaw?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true
            ? nil
            : categoryRaw?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.icon = icon
        self.logo = Self.sanitizedRelativeLogoPath(logo)
        self.order = order
        self.entry = entry
        self.pinTo = pinTo
        self.statusAction = statusAction
        self.quickActionIDs = quickActionIDs
        self.hasWorkbench = hasWorkbench
        self.actions = actions
        self.configSchema = configSchema
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case schemaVersionSnake = "schema_version"
        case id
        case name
        case title
        case version
        case subtitle
        case description
        case category
        case icon
        case logo
        case logoPath = "logo_path"
        case order
        case entry
        case webEntry = "web_entry"
        case pinTo
        case pinToSnake = "pin_to"
        case statusAction
        case statusActionSnake = "status_action"
        case quickActionIDs
        case quickActions = "quick_actions"
        case hasWorkbench
        case workbench
        case actions
        case configSchema
        case configSchemaSnake = "config_schema"
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let rawSchemaVersion = try values.decodeIfPresent(Int.self, forKey: .schemaVersion)
            ?? values.decodeIfPresent(Int.self, forKey: .schemaVersionSnake)
            ?? 1
        guard rawSchemaVersion >= 1 else {
            throw EdgeExtensionError.invalidManifest("schemaVersion must be >= 1")
        }
        schemaVersion = rawSchemaVersion
        let rawID = try values.decode(String.self, forKey: .id).trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isSafeIdentifier(rawID) else {
            throw EdgeExtensionError.invalidManifest("extension id is invalid: \(rawID)")
        }
        id = rawID
        name = try values.decodeIfPresent(String.self, forKey: .name)
            ?? values.decodeIfPresent(String.self, forKey: .title)
            ?? rawID
        version = try values.decodeIfPresent(String.self, forKey: .version) ?? "1.0.0"
        subtitle = try values.decodeIfPresent(String.self, forKey: .subtitle)
            ?? values.decodeIfPresent(String.self, forKey: .description)
        let decodedCategory = try? values.decodeIfPresent(String.self, forKey: .category)
        let trimmedCategory = decodedCategory?.trimmingCharacters(in: .whitespacesAndNewlines)
        categoryRaw = (trimmedCategory?.isEmpty == false) ? trimmedCategory : nil
        icon = try values.decodeIfPresent(String.self, forKey: .icon) ?? "puzzlepiece.extension"
        let rawLogo = try values.decodeIfPresent(String.self, forKey: .logo)
            ?? values.decodeIfPresent(String.self, forKey: .logoPath)
        logo = Self.sanitizedRelativeLogoPath(rawLogo)
        order = try values.decodeIfPresent(Int.self, forKey: .order) ?? 100
        entry = try values.decodeIfPresent(String.self, forKey: .entry)
            ?? values.decodeIfPresent(String.self, forKey: .webEntry)
            ?? "index.html"

        if let pins = try? values.decode([String].self, forKey: .pinTo) {
            pinTo = pins
        } else if let pin = try? values.decode(String.self, forKey: .pinTo) {
            pinTo = [pin]
        } else if let pins = try? values.decode([String].self, forKey: .pinToSnake) {
            pinTo = pins
        } else if let pin = try? values.decode(String.self, forKey: .pinToSnake) {
            pinTo = [pin]
        } else {
            pinTo = []
        }

        statusAction = try values.decodeIfPresent(String.self, forKey: .statusAction)
            ?? values.decodeIfPresent(String.self, forKey: .statusActionSnake)
        quickActionIDs = try values.decodeIfPresent([String].self, forKey: .quickActionIDs)
            ?? values.decodeIfPresent([String].self, forKey: .quickActions)
            ?? []
        hasWorkbench = try values.decodeIfPresent(Bool.self, forKey: .hasWorkbench)
            ?? values.decodeIfPresent(Bool.self, forKey: .workbench)
            ?? true
        actions = try values.decodeIfPresent([EdgeExtensionAction].self, forKey: .actions) ?? []
        let decodedSchema = try values.decodeIfPresent([EdgeExtensionConfigField].self, forKey: .configSchema)
            ?? values.decodeIfPresent([EdgeExtensionConfigField].self, forKey: .configSchemaSnake)
            ?? []
        var seenKeys: Set<String> = []
        for field in decodedSchema {
            guard seenKeys.insert(field.key).inserted else {
                throw EdgeExtensionError.invalidManifest("duplicate configSchema key: \(field.key)")
            }
        }
        configSchema = decodedSchema
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        if schemaVersion != 1 || !configSchema.isEmpty {
            try values.encode(max(schemaVersion, configSchema.isEmpty ? schemaVersion : 2), forKey: .schemaVersion)
        }
        try values.encode(id, forKey: .id)
        try values.encode(name, forKey: .name)
        try values.encode(version, forKey: .version)
        try values.encodeIfPresent(subtitle, forKey: .subtitle)
        try values.encodeIfPresent(categoryRaw, forKey: .category)
        if icon != "puzzlepiece.extension" { try values.encode(icon, forKey: .icon) }
        try values.encodeIfPresent(logo, forKey: .logo)
        if order != 100 { try values.encode(order, forKey: .order) }
        try values.encode(entry, forKey: .entry)
        if !pinTo.isEmpty { try values.encode(pinTo, forKey: .pinTo) }
        try values.encodeIfPresent(statusAction, forKey: .statusAction)
        if !quickActionIDs.isEmpty { try values.encode(quickActionIDs, forKey: .quickActionIDs) }
        if !hasWorkbench { try values.encode(hasWorkbench, forKey: .hasWorkbench) }
        try values.encode(actions, forKey: .actions)
        if !configSchema.isEmpty { try values.encode(configSchema, forKey: .configSchema) }
    }

    public static func sanitizedRelativeLogoPath(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              !trimmed.hasPrefix("/") else {
            return nil
        }
        let segments = trimmed.split(separator: "/", omittingEmptySubsequences: false)
        guard !segments.contains("..") else {
            return nil
        }
        return trimmed
    }

    public static func isSafeIdentifier(_ id: String) -> Bool {
        guard !id.isEmpty, id.count <= 80, id != ".", id != "..", !id.hasPrefix(".") else {
            return false
        }
        return id.unicodeScalars.allSatisfy { scalar in
            scalar.isASCII && (scalar == "-" || scalar == "_" || scalar == "."
                || (scalar.value >= 48 && scalar.value <= 57)
                || (scalar.value >= 65 && scalar.value <= 90)
                || (scalar.value >= 97 && scalar.value <= 122))
        }
    }
}

public struct EdgeExtensionDescriptor: Equatable, Sendable {
    public let rootURL: URL
    public let manifest: EdgeExtensionManifest

    public init(rootURL: URL, manifest: EdgeExtensionManifest) {
        self.rootURL = rootURL.standardizedFileURL
        self.manifest = manifest
    }

    public var id: String { manifest.id }

    public var entryURL: URL {
        rootURL.appendingPathComponent(manifest.entry)
    }
}

public enum EdgeExtensionPathPolicy {
    /// Resolve a manifest-relative path while rejecting absolute paths, `..` traversal,
    /// and symlinks pointing outside the extension root directory.
    public static func resolve(relativePath: String, inside rootURL: URL) throws -> URL {
        guard !relativePath.isEmpty, !relativePath.hasPrefix("/") else {
            throw EdgeExtensionError.pathTraversal(relativePath)
        }
        let resolvedRoot = rootURL.standardizedFileURL.resolvingSymlinksInPath()
        let lexicalCandidate = resolvedRoot.appendingPathComponent(relativePath).standardizedFileURL
        guard isInside(lexicalCandidate, root: resolvedRoot) else {
            throw EdgeExtensionError.pathTraversal(relativePath)
        }

        var probe = lexicalCandidate
        var statBuf = stat()
        while lstat(probe.path, &statBuf) != 0 && probe.path != "/" && probe.path != resolvedRoot.path {
            probe = probe.deletingLastPathComponent()
        }
        let resolvedProbe = probe.resolvingSymlinksInPath()
        guard isInside(resolvedProbe, root: resolvedRoot) else {
            throw EdgeExtensionError.pathTraversal(relativePath)
        }
        if probe.path == lexicalCandidate.path {
            return resolvedProbe
        }
        return lexicalCandidate
    }

    private static func isInside(_ url: URL, root: URL) -> Bool {
        url.path == root.path || url.path.hasPrefix(root.path + "/")
    }

    public static func validate(manifest: EdgeExtensionManifest, rootURL: URL) throws {
        _ = try resolve(relativePath: manifest.entry, inside: rootURL)
        for action in manifest.actions {
            if let executablePath = action.executablePath {
                _ = try resolve(relativePath: executablePath, inside: rootURL)
            }
        }
    }
}

public final class EdgeExtensionCatalog: @unchecked Sendable {
    public static let defaultDirectoryURL: URL = {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("EdgeDeck", isDirectory: true)
            .appendingPathComponent("Extensions", isDirectory: true)
    }()

    public let directoryURL: URL
    public private(set) var descriptors: [EdgeExtensionDescriptor] = []

    public init(directoryURL: URL = EdgeExtensionCatalog.defaultDirectoryURL) {
        self.directoryURL = directoryURL.standardizedFileURL
    }

    public struct DiscoveryReport: Sendable {
        public let descriptors: [EdgeExtensionDescriptor]
        public let errors: [String]

        public init(descriptors: [EdgeExtensionDescriptor], errors: [String]) {
            self.descriptors = descriptors
            self.errors = errors
        }
    }

    @discardableResult
    public func reload() throws -> [EdgeExtensionDescriptor] {
        descriptors = try Self.discover(in: directoryURL)
        return descriptors
    }

    @discardableResult
    public func reloadResilient() -> [String] {
        let report = Self.discoverResilient(in: directoryURL)
        descriptors = report.descriptors
        return report.errors
    }

    public func descriptor(for id: String) -> EdgeExtensionDescriptor? {
        descriptors.first { $0.id == id }
    }

    public static func discoverResilient(in directoryURL: URL) -> DiscoveryReport {
        let manager = FileManager.default
        guard manager.fileExists(atPath: directoryURL.path) else {
            return DiscoveryReport(descriptors: [], errors: [])
        }
        let children: [URL]
        do {
            children = try manager.contentsOfDirectory(
                at: directoryURL,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            )
        } catch {
            return DiscoveryReport(
                descriptors: [],
                errors: ["Unable to enumerate extensions: \(error.localizedDescription)"]
            )
        }

        var result: [EdgeExtensionDescriptor] = []
        var errors: [String] = []
        for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let values = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values?.isDirectory == true, values?.isSymbolicLink != true else { continue }
            let manifestURL = child.appendingPathComponent("manifest.json")
            guard manager.fileExists(atPath: manifestURL.path) else { continue }
            do {
                result.append(try loadDescriptor(from: child, manifestURL: manifestURL))
            } catch {
                errors.append("\(child.lastPathComponent): \(error.localizedDescription)")
            }
        }
        result.sort(by: Self.descriptorSort)
        return DiscoveryReport(descriptors: result, errors: errors)
    }

    public static func discover(in directoryURL: URL) throws -> [EdgeExtensionDescriptor] {
        let manager = FileManager.default
        guard manager.fileExists(atPath: directoryURL.path) else { return [] }
        let children: [URL]
        do {
            children = try manager.contentsOfDirectory(
                at: directoryURL,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            )
        } catch {
            throw EdgeExtensionError.io("Unable to enumerate extensions: \(error.localizedDescription)")
        }

        var result: [EdgeExtensionDescriptor] = []
        for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let values = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values?.isDirectory == true, values?.isSymbolicLink != true else { continue }
            let manifestURL = child.appendingPathComponent("manifest.json")
            guard manager.fileExists(atPath: manifestURL.path) else { continue }
            result.append(try loadDescriptor(from: child, manifestURL: manifestURL))
        }
        result.sort(by: Self.descriptorSort)
        return result
    }

    private static func descriptorSort(_ lhs: EdgeExtensionDescriptor, _ rhs: EdgeExtensionDescriptor) -> Bool {
        if lhs.manifest.order != rhs.manifest.order {
            return lhs.manifest.order < rhs.manifest.order
        }
        return lhs.id < rhs.id
    }

    private static func loadDescriptor(from directory: URL, manifestURL: URL) throws -> EdgeExtensionDescriptor {
        do {
            let data = try Data(contentsOf: manifestURL)
            let manifest = try JSONDecoder().decode(EdgeExtensionManifest.self, from: data)
            try EdgeExtensionPathPolicy.validate(manifest: manifest, rootURL: directory)
            guard manifest.id == directory.lastPathComponent else {
                throw EdgeExtensionError.invalidManifest("directory name must match id \(manifest.id)")
            }
            return EdgeExtensionDescriptor(rootURL: directory, manifest: manifest)
        } catch let error as EdgeExtensionError {
            throw error
        } catch {
            throw EdgeExtensionError.invalidManifest("\(manifestURL.path): \(error.localizedDescription)")
        }
    }
}

public struct EdgeExtensionFingerprint: Codable, Equatable, Sendable {
    public let manifestSHA256: String
    public let executableSHA256: [String: String]
    public let treeSHA256: String?

    public init(
        manifestSHA256: String,
        executableSHA256: [String: String],
        treeSHA256: String? = nil
    ) {
        self.manifestSHA256 = manifestSHA256
        self.executableSHA256 = executableSHA256
        self.treeSHA256 = treeSHA256
    }

    public var combinedHash: String {
        treeSHA256 ?? manifestSHA256
    }

    public var shortSummary: String {
        let prefix = String(combinedHash.prefix(8))
        return executableSHA256.isEmpty ? prefix : "\(prefix)·\(executableSHA256.count)脚本"
    }
}

public enum EdgeExtensionTrustStatus: Equatable, Sendable {
    case trusted
    case untrusted
    case pendingReTrust(previousHash: String, currentHash: String)

    public var isTrusted: Bool {
        if case .trusted = self { return true }
        return false
    }
}

public final class EdgeExtensionTrustStore: @unchecked Sendable {
    public static let defaultFileURL: URL = {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("EdgeDeck", isDirectory: true)
            .appendingPathComponent("extensions-trust.json")
    }()

    private struct Record: Codable, Equatable, Sendable {
        let fingerprint: EdgeExtensionFingerprint
        let trustedAt: Date
    }

    public let fileURL: URL
    public let pretrustedIDs: Set<String>
    private var records: [String: Record]
    private let fileManager = FileManager.default

    public init(
        fileURL: URL = EdgeExtensionTrustStore.defaultFileURL,
        pretrustedIDs: Set<String> = []
    ) {
        self.fileURL = fileURL.standardizedFileURL
        self.pretrustedIDs = pretrustedIDs
        self.records = [:]
        load()
    }

    public func trustStatus(for descriptor: EdgeExtensionDescriptor) throws -> EdgeExtensionTrustStatus {
        if records[descriptor.id] == nil, pretrustedIDs.contains(descriptor.id) {
            try trust(descriptor)
            return .trusted
        }
        guard let record = records[descriptor.id] else {
            return .untrusted
        }
        let current = try fingerprint(for: descriptor)
        if record.fingerprint == current {
            return .trusted
        }
        return .pendingReTrust(
            previousHash: record.fingerprint.combinedHash,
            currentHash: current.combinedHash
        )
    }

    public func isTrusted(_ descriptor: EdgeExtensionDescriptor) throws -> Bool {
        try trustStatus(for: descriptor).isTrusted
    }

    public func trust(_ descriptor: EdgeExtensionDescriptor) throws {
        records[descriptor.id] = Record(
            fingerprint: try fingerprint(for: descriptor),
            trustedAt: Date()
        )
        try save()
    }

    /// Explicitly re-trusts an extension after user approval, optionally purging stale Python
    /// bytecode caches (`__pycache__`, `*.pyc`, `*.pyo`) before computing the new SHA-256 fingerprint.
    public func retrust(_ descriptor: EdgeExtensionDescriptor, purgeBytecodeCaches: Bool = true) throws {
        if purgeBytecodeCaches {
            _ = Self.purgePythonBytecodeCaches(in: descriptor.rootURL)
        }
        try trust(descriptor)
    }

    /// Recursively removes `__pycache__` directories and `*.pyc`/`*.pyo` files inside `directoryURL`.
    /// Call ONLY during extension install, explicit user re-trust, or one-time v0.4.0 migration —
    /// NEVER silently before trust verification.
    @discardableResult
    public static func purgePythonBytecodeCaches(in directoryURL: URL) -> Int {
        let manager = FileManager.default
        var isDir: ObjCBool = false
        guard manager.fileExists(atPath: directoryURL.path, isDirectory: &isDir), isDir.boolValue else {
            return 0
        }
        let resolvedRoot = directoryURL.standardizedFileURL.resolvingSymlinksInPath()
        let rootPrefix = resolvedRoot.path.hasSuffix("/") ? resolvedRoot.path : (resolvedRoot.path + "/")
        guard let enumerator = manager.enumerator(
            at: resolvedRoot,
            includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey],
            options: []
        ) else {
            return 0
        }

        var targetsToRemove: [URL] = []
        while let next = enumerator.nextObject() as? URL {
            let item = next.standardizedFileURL
            let values = try? item.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
            if values?.isSymbolicLink == true {
                enumerator.skipDescendants()
                continue
            }
            guard item.path.hasPrefix(rootPrefix) else { continue }
            if values?.isDirectory == true && item.lastPathComponent == "__pycache__" {
                enumerator.skipDescendants()
                targetsToRemove.append(item)
                continue
            }
            if values?.isRegularFile == true {
                let ext = item.pathExtension.lowercased()
                if ext == "pyc" || ext == "pyo" {
                    targetsToRemove.append(item)
                }
            }
        }

        var removedCount = 0
        for target in targetsToRemove {
            guard target.path.hasPrefix(rootPrefix) else { continue }
            if (try? manager.removeItem(at: target)) != nil {
                removedCount += 1
            }
        }
        return removedCount
    }

    public func revoke(id: String) throws {
        records.removeValue(forKey: id)
        try save()
    }

    public func revoke(extensionID: String) throws {
        try revoke(id: extensionID)
    }

    public func fingerprint(for descriptor: EdgeExtensionDescriptor) throws -> EdgeExtensionFingerprint {
        let manifestURL = try EdgeExtensionPathPolicy.resolve(relativePath: "manifest.json", inside: descriptor.rootURL)
        let manifestData = try read(manifestURL)
        var executableHashes: [String: String] = [:]
        for action in descriptor.manifest.actions {
            guard let path = action.executablePath else { continue }
            let url = try EdgeExtensionPathPolicy.resolve(relativePath: path, inside: descriptor.rootURL)
            executableHashes[path] = Self.sha256(try read(url))
        }
        let treeHash = try computeTreeSHA256(for: descriptor.rootURL)
        return EdgeExtensionFingerprint(
            manifestSHA256: Self.sha256(manifestData),
            executableSHA256: executableHashes,
            treeSHA256: treeHash
        )
    }

    private func computeTreeSHA256(for rootURL: URL) throws -> String {
        let resolvedRoot = rootURL.standardizedFileURL.resolvingSymlinksInPath()
        let rootPrefix = resolvedRoot.path.hasSuffix("/") ? resolvedRoot.path : (resolvedRoot.path + "/")
        guard let enumerator = fileManager.enumerator(
            at: resolvedRoot,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: []
        ) else {
            throw EdgeExtensionError.io("Unable to enumerate extension tree at \(resolvedRoot.path)")
        }

        var relativeFiles: [(relativePath: String, fileURL: URL)] = []
        while let next = enumerator.nextObject() as? URL {
            let item = next.standardizedFileURL
            let fileName = item.lastPathComponent
            // Whitelist ONLY non-executable macOS metadata (.DS_Store and AppleDouble ._*).
            // STRICTLY DO NOT ignore *.pyc, *.pyo, __pycache__, or .so so post-trust bytecode injection trips PendingReTrust.
            if fileName == ".DS_Store" || fileName.hasPrefix("._") { continue }
            let values = try? item.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            let relPath: String
            if item.path.hasPrefix(rootPrefix) {
                relPath = String(item.path.dropFirst(rootPrefix.count))
            } else {
                relPath = item.lastPathComponent
            }
            if values?.isSymbolicLink == true {
                _ = try EdgeExtensionPathPolicy.resolve(relativePath: relPath, inside: resolvedRoot)
                continue
            }
            guard values?.isRegularFile == true else { continue }
            relativeFiles.append((relPath, item))
        }
        relativeFiles.sort { $0.relativePath < $1.relativePath }

        var hasher = SHA256()
        for entry in relativeFiles {
            hasher.update(data: Data(entry.relativePath.utf8))
            hasher.update(data: Data([0]))
            hasher.update(data: try read(entry.fileURL))
            hasher.update(data: Data([0]))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func read(_ url: URL) throws -> Data {
        do { return try Data(contentsOf: url) }
        catch { throw EdgeExtensionError.io("Unable to fingerprint \(url.path): \(error.localizedDescription)") }
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let loaded = try? JSONDecoder.edgeDeck.decode([String: Record].self, from: data) else { return }
        records = loaded
    }

    private func save() throws {
        do {
            try fileManager.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder.edgeDeck.encode(records)
            try data.write(to: fileURL, options: .atomic)
            try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        } catch {
            throw EdgeExtensionError.io("Unable to save extension trust store: \(error.localizedDescription)")
        }
    }

    private static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

private extension JSONEncoder {
    static var edgeDeck: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }
}

private extension JSONDecoder {
    static var edgeDeck: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

public struct EdgeExtensionCardMetric: Codable, Equatable, Sendable {
    public let label: String
    public let value: String
    public let tone: String?

    public init(label: String, value: String, tone: String? = nil) {
        self.label = label
        self.value = value
        self.tone = tone
    }
}

/// Compact inline trailing button rendered on the right side of an extension card row.
public struct EdgeExtensionCardRowButton: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let label: String
    public let kind: String?
    public let action: String
    public let params: [String: String]?
    public let enabled: Bool

    public init(
        id: String? = nil,
        label: String,
        kind: String? = nil,
        action: String,
        params: [String: String]? = nil,
        enabled: Bool = true
    ) {
        self.id = (id?.isEmpty == false ? id! : "\(action)|\(label)")
        self.label = label
        self.kind = kind
        self.action = action
        self.params = params
        self.enabled = enabled
    }

    private enum CodingKeys: String, CodingKey {
        case id, label, kind, action, params, enabled
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let label = try values.decode(String.self, forKey: .label)
        let action = try values.decode(String.self, forKey: .action)
        let explicitID = try values.decodeIfPresent(String.self, forKey: .id)
        self.id = (explicitID?.isEmpty == false ? explicitID! : "\(action)|\(label)")
        self.label = label
        self.kind = try values.decodeIfPresent(String.self, forKey: .kind)
        self.action = action
        self.params = try values.decodeIfPresent([String: String].self, forKey: .params)
        self.enabled = try values.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
    }
}

/// Optional micro-pill badge attached to a structured extension row (for example agent tags).
public struct EdgeExtensionCardRowBadge: Codable, Equatable, Sendable, Identifiable {
    public var id: String { "\(label)|\(tone ?? "")" }
    public let label: String
    public let tone: String?

    public init(label: String, tone: String? = nil) {
        self.label = label
        self.tone = tone
    }
}

public struct EdgeExtensionCardRow: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let label: String
    public let detail: String?
    public let tone: String?
    public let action: String?
    public let params: [String: String]?
    /// Optional row kind (for example `"header"` for a provider group header).
    public let kind: String?
    /// When `true`, the row renders indented under the preceding header row.
    public let indented: Bool?
    /// Optional compact inline trailing buttons.
    public let buttons: [EdgeExtensionCardRowButton]?
    /// Optional compact badge chips rendered alongside or beneath the row (e.g. agents used).
    public let badges: [EdgeExtensionCardRowBadge]?

    public init(
        id: String? = nil,
        label: String,
        detail: String? = nil,
        tone: String? = nil,
        action: String? = nil,
        params: [String: String]? = nil,
        kind: String? = nil,
        indented: Bool? = nil,
        buttons: [EdgeExtensionCardRowButton]? = nil,
        badges: [EdgeExtensionCardRowBadge]? = nil
    ) {
        self.id = (id?.isEmpty == false ? id! : "\(label)|\(detail ?? "")")
        self.label = label
        self.detail = detail
        self.tone = tone
        self.action = action
        self.params = params
        self.kind = kind
        self.indented = indented
        self.buttons = buttons
        self.badges = badges
    }

    private enum CodingKeys: String, CodingKey {
        case id, label, detail, tone, action, params, kind, indented, buttons, badges
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let label = try values.decode(String.self, forKey: .label)
        let detail = try values.decodeIfPresent(String.self, forKey: .detail)
        let explicitID = try values.decodeIfPresent(String.self, forKey: .id)
        self.id = (explicitID?.isEmpty == false ? explicitID! : "\(label)|\(detail ?? "")")
        self.label = label
        self.detail = detail
        self.tone = try values.decodeIfPresent(String.self, forKey: .tone)
        self.action = try values.decodeIfPresent(String.self, forKey: .action)
        self.params = try values.decodeIfPresent([String: String].self, forKey: .params)
        self.kind = try values.decodeIfPresent(String.self, forKey: .kind)
        self.indented = try values.decodeIfPresent(Bool.self, forKey: .indented)
        self.buttons = try values.decodeIfPresent([EdgeExtensionCardRowButton].self, forKey: .buttons)
        self.badges = try values.decodeIfPresent([EdgeExtensionCardRowBadge].self, forKey: .badges)
    }
}

public struct EdgeExtensionAppBadge: Codable, Equatable, Sendable, Identifiable {
    public var id: String { appKey }
    public let appKey: String
    public let bundleIDs: [String]
    public let appNames: [String]
    public let activeSessions: Int
    public let label: String
    public let detail: String?
    public let tone: String?

    public init(
        appKey: String,
        bundleIDs: [String] = [],
        appNames: [String] = [],
        activeSessions: Int,
        label: String? = nil,
        detail: String? = nil,
        tone: String? = "accent"
    ) {
        self.appKey = appKey
        self.bundleIDs = bundleIDs
        self.appNames = appNames
        let clamped = max(0, activeSessions)
        self.activeSessions = clamped
        self.label = label ?? "\(clamped)"
        self.detail = detail
        self.tone = tone
    }

    private enum CodingKeys: String, CodingKey {
        case appKey
        case appKeySnake = "app_key"
        case bundleIDs
        case bundleIdsCamel = "bundleIds"
        case bundleIDsSnake = "bundle_ids"
        case appNames
        case appNamesSnake = "app_names"
        case activeSessions
        case activeSessionsSnake = "active_sessions"
        case label
        case detail
        case tone
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        appKey = try values.decodeIfPresent(String.self, forKey: .appKey)
            ?? values.decodeIfPresent(String.self, forKey: .appKeySnake)
            ?? UUID().uuidString
        bundleIDs = try values.decodeIfPresent([String].self, forKey: .bundleIDs)
            ?? values.decodeIfPresent([String].self, forKey: .bundleIdsCamel)
            ?? values.decodeIfPresent([String].self, forKey: .bundleIDsSnake)
            ?? []
        appNames = try values.decodeIfPresent([String].self, forKey: .appNames)
            ?? values.decodeIfPresent([String].self, forKey: .appNamesSnake)
            ?? []
        let rawCount = try values.decodeIfPresent(Int.self, forKey: .activeSessions)
            ?? values.decodeIfPresent(Int.self, forKey: .activeSessionsSnake)
            ?? 0
        let clamped = max(0, rawCount)
        activeSessions = clamped
        label = try values.decodeIfPresent(String.self, forKey: .label) ?? "\(clamped)"
        detail = try values.decodeIfPresent(String.self, forKey: .detail)
        tone = try values.decodeIfPresent(String.self, forKey: .tone)
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(appKey, forKey: .appKey)
        if !bundleIDs.isEmpty { try values.encode(bundleIDs, forKey: .bundleIDs) }
        if !appNames.isEmpty { try values.encode(appNames, forKey: .appNames) }
        try values.encode(activeSessions, forKey: .activeSessions)
        try values.encode(label, forKey: .label)
        try values.encodeIfPresent(detail, forKey: .detail)
        try values.encodeIfPresent(tone, forKey: .tone)
    }

    public func matches(title: String, targetPath: String, bundleIdentifier: String?) -> Bool {
        if let bid = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !bid.isEmpty,
           bundleIDs.contains(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == bid }) {
            return true
        }
        let normalizedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let url = URL(fileURLWithPath: targetPath)
        let stem = url.deletingPathExtension().lastPathComponent.lowercased()
        let leaf = url.lastPathComponent.lowercased()
        return appNames.contains { candidate in
            let c = candidate.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !c.isEmpty else { return false }
            return normalizedTitle == c || stem == c || leaf == c
                || normalizedTitle.contains(c) || stem.contains(c)
        }
    }
}

public struct EdgeExtensionHeatmapApp: Codable, Equatable, Sendable, Identifiable {
    public var id: String { name }
    public let name: String
    public let seconds: Int
    public let label: String

    public init(name: String, seconds: Int, label: String) {
        self.name = name
        self.seconds = max(0, seconds)
        self.label = label
    }
}

public struct EdgeExtensionHeatmapDay: Codable, Equatable, Sendable, Identifiable {
    public var id: String { date }
    public let date: String
    public let weekday: Int
    public let seconds: Int
    public let level: Int
    public let title: String?
    public let durationLabel: String?
    public let topApps: [EdgeExtensionHeatmapApp]?

    public init(
        date: String,
        weekday: Int,
        seconds: Int,
        level: Int,
        title: String? = nil,
        durationLabel: String? = nil,
        topApps: [EdgeExtensionHeatmapApp]? = nil
    ) {
        self.date = date
        self.weekday = min(max(weekday, 0), 6)
        self.seconds = max(0, seconds)
        self.level = min(max(level, 0), 4)
        self.title = title
        self.durationLabel = durationLabel
        self.topApps = topApps
    }
}

public struct EdgeExtensionHeatmapMonthLabel: Codable, Equatable, Sendable {
    public let column: Int
    public let label: String

    public init(column: Int, label: String) {
        self.column = max(0, column)
        self.label = label
    }
}

public struct EdgeExtensionCardHeatmap: Codable, Equatable, Sendable {
    public let weeks: Int
    public let days: [EdgeExtensionHeatmapDay]
    public let months: [EdgeExtensionHeatmapMonthLabel]?
    public let selectedDate: String?
    public let currentStreak: Int?
    public let bestStreak: Int?
    public let productiveDays: Int?
    public let footnote: String?

    public init(
        weeks: Int,
        days: [EdgeExtensionHeatmapDay],
        months: [EdgeExtensionHeatmapMonthLabel]? = nil,
        selectedDate: String? = nil,
        currentStreak: Int? = nil,
        bestStreak: Int? = nil,
        productiveDays: Int? = nil,
        footnote: String? = nil
    ) {
        self.weeks = max(1, weeks)
        self.days = days
        self.months = months
        self.selectedDate = selectedDate
        self.currentStreak = currentStreak
        self.bestStreak = bestStreak
        self.productiveDays = productiveDays
        self.footnote = footnote
    }
}

public struct EdgeExtensionQuotaRing: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let usedPercent: Double?
    public let remainingPercent: Double?
    public let fiveHourLimit: String?
    public let weeklyLimit: String?
    public let resetsAt: String?
    public let updatedAt: String?
    public let statusLabel: String?
    public let tone: String?
    public let appBundleID: String?
    public let appName: String?

    public init(
        id: String,
        name: String,
        usedPercent: Double? = nil,
        remainingPercent: Double? = nil,
        fiveHourLimit: String? = nil,
        weeklyLimit: String? = nil,
        resetsAt: String? = nil,
        updatedAt: String? = nil,
        statusLabel: String? = nil,
        tone: String? = nil,
        appBundleID: String? = nil,
        appName: String? = nil
    ) {
        self.id = id
        self.name = name
        let clampedUsed = usedPercent.flatMap { $0.isFinite ? min(max($0, 0), 100) : nil }
        let clampedRem = remainingPercent.flatMap { $0.isFinite ? min(max($0, 0), 100) : nil }
        if let u = clampedUsed {
            self.usedPercent = u
            self.remainingPercent = clampedRem ?? max(0, 100 - u)
        } else if let r = clampedRem {
            self.remainingPercent = r
            self.usedPercent = max(0, 100 - r)
        } else {
            self.usedPercent = nil
            self.remainingPercent = nil
        }
        self.fiveHourLimit = fiveHourLimit
        self.weeklyLimit = weeklyLimit
        self.resetsAt = resetsAt
        self.updatedAt = updatedAt
        self.statusLabel = statusLabel
        self.tone = tone
        self.appBundleID = appBundleID
        self.appName = appName
    }

    public func displayPercent(showRemaining: Bool) -> Double? {
        showRemaining ? remainingPercent : usedPercent
    }

    public func formattedPercentText(showRemaining: Bool) -> String {
        guard let value = displayPercent(showRemaining: showRemaining) else {
            return "—"
        }
        return "\(Int(value.rounded()))%"
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, tone
        case usedPercent
        case usedPercentSnake = "used_percent"
        case remainingPercent
        case remainingPercentSnake = "remaining_percent"
        case fiveHourLimit
        case fiveHourLimitSnake = "five_hour_limit"
        case weeklyLimit
        case weeklyLimitSnake = "weekly_limit"
        case resetsAt
        case resetsAtSnake = "resets_at"
        case updatedAt
        case updatedAtSnake = "updated_at"
        case statusLabel
        case statusLabelSnake = "status_label"
        case appBundleID
        case appBundleIDSnake = "app_bundle_id"
        case appName
        case appNameSnake = "app_name"
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let decodedID = try values.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        let decodedName = try values.decodeIfPresent(String.self, forKey: .name) ?? decodedID
        let rawUsed = try values.decodeIfPresent(Double.self, forKey: .usedPercent)
            ?? values.decodeIfPresent(Double.self, forKey: .usedPercentSnake)
        let rawRem = try values.decodeIfPresent(Double.self, forKey: .remainingPercent)
            ?? values.decodeIfPresent(Double.self, forKey: .remainingPercentSnake)
        let fiveH = try values.decodeIfPresent(String.self, forKey: .fiveHourLimit)
            ?? values.decodeIfPresent(String.self, forKey: .fiveHourLimitSnake)
        let weekL = try values.decodeIfPresent(String.self, forKey: .weeklyLimit)
            ?? values.decodeIfPresent(String.self, forKey: .weeklyLimitSnake)
        let resets = try values.decodeIfPresent(String.self, forKey: .resetsAt)
            ?? values.decodeIfPresent(String.self, forKey: .resetsAtSnake)
        let updated = try values.decodeIfPresent(String.self, forKey: .updatedAt)
            ?? values.decodeIfPresent(String.self, forKey: .updatedAtSnake)
        let status = try values.decodeIfPresent(String.self, forKey: .statusLabel)
            ?? values.decodeIfPresent(String.self, forKey: .statusLabelSnake)
        let toneVal = try values.decodeIfPresent(String.self, forKey: .tone)
        let bundleID = try values.decodeIfPresent(String.self, forKey: .appBundleID)
            ?? values.decodeIfPresent(String.self, forKey: .appBundleIDSnake)
        let appNameVal = try values.decodeIfPresent(String.self, forKey: .appName)
            ?? values.decodeIfPresent(String.self, forKey: .appNameSnake)

        self.init(
            id: decodedID,
            name: decodedName,
            usedPercent: rawUsed,
            remainingPercent: rawRem,
            fiveHourLimit: fiveH,
            weeklyLimit: weekL,
            resetsAt: resets,
            updatedAt: updated,
            statusLabel: status,
            tone: toneVal,
            appBundleID: bundleID,
            appName: appNameVal
        )
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(name, forKey: .name)
        try values.encodeIfPresent(usedPercent, forKey: .usedPercent)
        try values.encodeIfPresent(remainingPercent, forKey: .remainingPercent)
        try values.encodeIfPresent(fiveHourLimit, forKey: .fiveHourLimit)
        try values.encodeIfPresent(weeklyLimit, forKey: .weeklyLimit)
        try values.encodeIfPresent(resetsAt, forKey: .resetsAt)
        try values.encodeIfPresent(updatedAt, forKey: .updatedAt)
        try values.encodeIfPresent(statusLabel, forKey: .statusLabel)
        try values.encodeIfPresent(tone, forKey: .tone)
        try values.encodeIfPresent(appBundleID, forKey: .appBundleID)
        try values.encodeIfPresent(appName, forKey: .appName)
    }
}

public struct EdgeExtensionCardSnapshot: Codable, Equatable, Sendable {
    public let badge: String?
    public let tone: String?
    public let summary: String?
    public let metrics: [EdgeExtensionCardMetric]?
    public let items: [EdgeExtensionCardRow]?
    public let appBadges: [EdgeExtensionAppBadge]?
    public let heatmap: EdgeExtensionCardHeatmap?
    public let quotas: [EdgeExtensionQuotaRing]?
    public let updatedAt: String?

    public init(
        badge: String? = nil,
        tone: String? = nil,
        summary: String? = nil,
        metrics: [EdgeExtensionCardMetric]? = nil,
        items: [EdgeExtensionCardRow]? = nil,
        appBadges: [EdgeExtensionAppBadge]? = nil,
        heatmap: EdgeExtensionCardHeatmap? = nil,
        quotas: [EdgeExtensionQuotaRing]? = nil,
        updatedAt: String? = nil
    ) {
        self.badge = badge
        self.tone = tone
        self.summary = summary
        self.metrics = metrics
        self.items = items
        self.appBadges = appBadges
        self.heatmap = heatmap
        self.quotas = quotas
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case badge, tone, summary, metrics, items, rows, heatmap, quotas
        case aiQuotas
        case aiQuotasSnake = "ai_quotas"
        case appBadges
        case appBadgesSnake = "app_badges"
        case updatedAt
        case updatedAtSnake = "updated_at"
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        badge = try values.decodeIfPresent(String.self, forKey: .badge)
        tone = try values.decodeIfPresent(String.self, forKey: .tone)
        summary = try values.decodeIfPresent(String.self, forKey: .summary)
        metrics = try values.decodeIfPresent([EdgeExtensionCardMetric].self, forKey: .metrics)
        items = try values.decodeIfPresent([EdgeExtensionCardRow].self, forKey: .items)
            ?? values.decodeIfPresent([EdgeExtensionCardRow].self, forKey: .rows)
        appBadges = try values.decodeIfPresent([EdgeExtensionAppBadge].self, forKey: .appBadges)
            ?? values.decodeIfPresent([EdgeExtensionAppBadge].self, forKey: .appBadgesSnake)
        heatmap = try values.decodeIfPresent(EdgeExtensionCardHeatmap.self, forKey: .heatmap)
        quotas = try values.decodeIfPresent([EdgeExtensionQuotaRing].self, forKey: .quotas)
            ?? values.decodeIfPresent([EdgeExtensionQuotaRing].self, forKey: .aiQuotas)
            ?? values.decodeIfPresent([EdgeExtensionQuotaRing].self, forKey: .aiQuotasSnake)
        updatedAt = try values.decodeIfPresent(String.self, forKey: .updatedAt)
            ?? values.decodeIfPresent(String.self, forKey: .updatedAtSnake)
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encodeIfPresent(badge, forKey: .badge)
        try values.encodeIfPresent(tone, forKey: .tone)
        try values.encodeIfPresent(summary, forKey: .summary)
        try values.encodeIfPresent(metrics, forKey: .metrics)
        try values.encodeIfPresent(items, forKey: .items)
        try values.encodeIfPresent(appBadges, forKey: .appBadges)
        try values.encodeIfPresent(heatmap, forKey: .heatmap)
        try values.encodeIfPresent(quotas, forKey: .quotas)
        try values.encodeIfPresent(updatedAt, forKey: .updatedAt)
    }
}

public enum EdgeExtensionRoute: Equatable, Sendable {
    case open(extensionID: String)
    case run(extensionID: String, actionID: String)
    case reload
}

public enum EdgeExtensionURLRouter {
    public static func parse(_ url: URL) throws -> EdgeExtensionRoute {
        guard url.scheme?.lowercased() == "edgedeck" else {
            throw EdgeExtensionError.unsupportedURL(url)
        }
        guard url.query == nil, url.fragment == nil else {
            throw EdgeExtensionError.malformedRoute(url.absoluteString)
        }
        let host = url.host?.lowercased()
        let components = url.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        if host == "reload" {
            guard components.isEmpty else {
                throw EdgeExtensionError.malformedRoute(url.absoluteString)
            }
            return .reload
        }
        guard host == "ext" else {
            throw EdgeExtensionError.unsupportedURL(url)
        }
        guard let operation = components.first else {
            throw EdgeExtensionError.malformedRoute(url.absoluteString)
        }
        let decoded = components.dropFirst().map { $0.removingPercentEncoding ?? $0 }
        switch operation {
        case "open":
            guard decoded.count == 1, EdgeExtensionManifest.isSafeIdentifier(decoded[0]) else {
                throw EdgeExtensionError.malformedRoute(url.absoluteString)
            }
            return .open(extensionID: decoded[0])
        case "run":
            guard decoded.count == 2,
                  EdgeExtensionManifest.isSafeIdentifier(decoded[0]),
                  EdgeExtensionManifest.isSafeIdentifier(decoded[1]) else {
                throw EdgeExtensionError.malformedRoute(url.absoluteString)
            }
            return .run(extensionID: decoded[0], actionID: decoded[1])
        case "reload":
            guard decoded.isEmpty else {
                throw EdgeExtensionError.malformedRoute(url.absoluteString)
            }
            return .reload
        default:
            throw EdgeExtensionError.malformedRoute(url.absoluteString)
        }
    }

    public static func authorize(
        _ route: EdgeExtensionRoute,
        catalog: EdgeExtensionCatalog,
        trustStore: EdgeExtensionTrustStore
    ) throws {
        switch route {
        case .reload:
            return
        case let .open(extensionID):
            _ = try verifiedDescriptor(extensionID: extensionID, catalog: catalog, trustStore: trustStore)
        case let .run(extensionID, actionID):
            let descriptor = try verifiedDescriptor(extensionID: extensionID, catalog: catalog, trustStore: trustStore)
            guard let action = descriptor.manifest.actions.first(where: { $0.id == actionID }),
                  action.allowURLTrigger else {
                throw EdgeExtensionError.actionNotAllowed("\(extensionID)/\(actionID)")
            }
        }
    }

    private static func verifiedDescriptor(
        extensionID: String,
        catalog: EdgeExtensionCatalog,
        trustStore: EdgeExtensionTrustStore
    ) throws -> EdgeExtensionDescriptor {
        guard let descriptor = catalog.descriptor(for: extensionID) else {
            throw EdgeExtensionError.extensionNotFound(extensionID)
        }
        switch try trustStore.trustStatus(for: descriptor) {
        case .trusted:
            return descriptor
        case .untrusted:
            throw EdgeExtensionError.notTrusted(extensionID)
        case .pendingReTrust:
            throw EdgeExtensionError.pendingReTrust(extensionID)
        }
    }
}

/// 1-click zero-compile extension generator for onboarding new users.
public enum EdgeExtensionScaffolder {
    public static func uniqueStarterID(
        in directoryURL: URL = EdgeExtensionCatalog.defaultDirectoryURL,
        base: String = "my-first-widget"
    ) -> String {
        let manager = FileManager.default
        let safeBase = EdgeExtensionManifest.isSafeIdentifier(base) ? base : "my-first-widget"
        if !manager.fileExists(atPath: directoryURL.appendingPathComponent(safeBase).path) {
            return safeBase
        }
        for index in 2...999 {
            let candidate = "\(safeBase)-\(index)"
            if !manager.fileExists(atPath: directoryURL.appendingPathComponent(candidate).path) {
                return candidate
            }
        }
        return "\(safeBase)-\(UUID().uuidString.prefix(6).lowercased())"
    }

    @discardableResult
    public static func createStarterExtension(
        in directoryURL: URL = EdgeExtensionCatalog.defaultDirectoryURL,
        id: String? = nil,
        name: String = "我的第一个扩展"
    ) throws -> URL {
        let resolvedID = id ?? uniqueStarterID(in: directoryURL)
        guard EdgeExtensionManifest.isSafeIdentifier(resolvedID) else {
            throw EdgeExtensionError.invalidManifest("invalid starter extension id: \(resolvedID)")
        }

        let manager = FileManager.default
        let extRoot = directoryURL.standardizedFileURL.appendingPathComponent(resolvedID, isDirectory: true)
        let actionsDir = extRoot.appendingPathComponent("actions", isDirectory: true)
        let panelDir = extRoot.appendingPathComponent("panel", isDirectory: true)

        do {
            try manager.createDirectory(at: actionsDir, withIntermediateDirectories: true)
            try manager.createDirectory(at: panelDir, withIntermediateDirectories: true)

            let manifest = EdgeExtensionManifest(
                id: resolvedID,
                name: name,
                version: "1.0.0",
                subtitle: "零编译 Python + HTML 示例扩展，可随时修改或让 AI 续写",
                icon: "sparkles",
                order: 20,
                entry: "panel/index.html",
                pinTo: ["drawer"],
                statusAction: "summary",
                quickActionIDs: ["ping"],
                hasWorkbench: true,
                actions: [
                    EdgeExtensionAction(
                        id: "summary",
                        title: "刷新卡片",
                        executablePath: "actions/widget.py",
                        allowURLTrigger: false,
                        args: ["summary"],
                        timeoutSeconds: 8,
                        readOnly: true
                    ),
                    EdgeExtensionAction(
                        id: "ping",
                        title: "运行示例动作",
                        executablePath: "actions/widget.py",
                        allowURLTrigger: true,
                        args: ["ping"],
                        timeoutSeconds: 8,
                        readOnly: true,
                        icon: "bolt"
                    ),
                ]
            )

            let manifestData = try JSONEncoder.edgeDeck.encode(manifest)
            try manifestData.write(to: extRoot.appendingPathComponent("manifest.json"), options: .atomic)

            let scriptURL = actionsDir.appendingPathComponent("widget.py")
            try starterPythonScript.write(to: scriptURL, atomically: true, encoding: .utf8)
            try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

            let htmlURL = panelDir.appendingPathComponent("index.html")
            try starterPanelHTML(name: name, id: resolvedID).write(to: htmlURL, atomically: true, encoding: .utf8)

            return extRoot
        } catch let error as EdgeExtensionError {
            throw error
        } catch {
            throw EdgeExtensionError.io("Unable to scaffold starter extension: \(error.localizedDescription)")
        }
    }

    private static let starterPythonScript = """
    #!/usr/bin/env python3
    import datetime
    import json
    import platform
    import sys


    def main() -> None:
        cmd = sys.argv[1] if len(sys.argv) > 1 else "summary"
        now = datetime.datetime.now().strftime("%H:%M:%S")
        if cmd == "ping":
            print(json.dumps({
                "ok": True,
                "message": f"示例扩展响应正常 ({now})",
                "host": platform.node(),
                "timestamp": now,
            }, ensure_ascii=False))
            return

        snapshot = {
            "badge": "就绪",
            "tone": "ok",
            "summary": "这是一个零编译示例扩展。直接编辑 actions/widget.py 即可扩展能力。",
            "metrics": [
                {"label": "更新", "value": now, "tone": "accent"},
                {"label": "运行时", "value": f"Py {platform.python_version()}", "tone": "neutral"},
            ],
            "items": [
                {"id": "host", "label": "本机节点", "detail": platform.node(), "tone": "neutral"},
                {"id": "action", "label": "运行示例动作", "detail": "点击立即测试脚本响应", "action": "ping", "tone": "accent"},
            ],
            "updatedAt": now,
        }
        print(json.dumps(snapshot, ensure_ascii=False))


    if __name__ == "__main__":
        main()
    """

    private static func starterPanelHTML(name: String, id: String) -> String {
        """
        <!doctype html>
        <html lang="zh-CN">
        <head>
          <meta charset="utf-8" />
          <meta http-equiv="Content-Security-Policy" content="default-src 'self' 'unsafe-inline'; connect-src 'none';" />
          <meta name="viewport" content="width=device-width, initial-scale=1" />
          <title>\(name)</title>
          <style>
            :root { color-scheme: light dark; font-family: -apple-system, BlinkMacSystemFont, sans-serif; }
            body { margin: 20px; background: transparent; color: inherit; }
            .card { padding: 16px; border-radius: 12px; border: 1px solid rgba(128,128,128,0.25); }
            button { margin-top: 12px; padding: 6px 14px; border-radius: 8px; cursor: pointer; }
            pre { margin-top: 12px; padding: 12px; border-radius: 8px; background: rgba(128,128,128,0.12); overflow: auto; }
          </style>
        </head>
        <body>
          <div class="card">
            <h2>\(name)</h2>
            <p>扩展 ID：<code>\(id)</code></p>
            <button id="run">运行示例动作</button>
            <pre id="out">点击按钮调用 actions/widget.py ...</pre>
          </div>
          <script>
            document.getElementById("run").addEventListener("click", async () => {
              const out = document.getElementById("out");
              out.textContent = "执行中...";
              try {
                const result = await window.edgedeck.invoke("ping", {});
                out.textContent = JSON.stringify(result, null, 2);
              } catch (err) {
                out.textContent = String(err);
              }
            });
          </script>
        </body>
        </html>
        """
    }
}
