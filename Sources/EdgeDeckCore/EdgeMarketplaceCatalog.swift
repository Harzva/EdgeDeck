import CryptoKit
import Darwin
import Foundation

/// Curated & community marketplace category filters.
public enum EdgeMarketplaceCategory: String, CaseIterable, Identifiable, Sendable {
    case all
    case ai
    case workspace
    case system
    case connector

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .all: return "全部"
        case .ai: return "AI 与算力"
        case .workspace: return "工作台"
        case .system: return "系统监控"
        case .connector: return "连接器"
        }
    }

    public var symbolName: String {
        switch self {
        case .all: return "square.grid.2x2"
        case .ai: return "cpu"
        case .workspace: return "rectangle.3.group"
        case .system: return "gauge.with.dots.needle.67percent"
        case .connector: return "point.3.connected.trianglepath.dotted"
        }
    }

    public func matches(_ rawCategory: String) -> Bool {
        let normalized = rawCategory.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch self {
        case .all:
            return true
        case .ai:
            return normalized == "ai"
                || normalized == "compute"
                || normalized == "developer"
                || normalized == "gpu"
        case .workspace:
            return normalized == "workspace"
                || normalized == "starter"
                || normalized == "productivity"
                || normalized == "utility"
        case .system:
            return normalized == "system"
                || normalized == "monitor"
                || normalized == "diagnostics"
        case .connector:
            return normalized == "connector"
                || normalized == "workflow"
                || normalized == "bridge"
                || normalized == "integration"
        }
    }
}

public enum EdgeMarketplaceError: Error, Equatable, LocalizedError, Sendable {
    case insecureFeedURL(String)
    case feedResponseTooLarge(Int)
    case feedFetchFailed(String)
    case invalidFeedFormat(String)
    case invalidArchive(String)
    case archivePathTraversal(String)
    case archiveSymlinkRejected(String)
    case archiveTooLarge(UInt64)
    case archiveTooManyFiles(Int)
    case manifestMissingOrInvalid(String)
    case checksumMismatch(expected: String, actual: String)
    case templateNotFound(String)
    case io(String)
    case unsupportedProtocolVersion(Int)
    case treeChecksumMismatch(expected: String, actual: String)
    case signatureVerificationFailed(String)
    case incompatibleHostVersion(required: String, current: String)
    case unsupportedPlatform(String)
    case atomicSwapFailed(String)
    case downloadFailed(String)

    public var errorDescription: String? {
        switch self {
        case let .insecureFeedURL(url):
            return "Marketplace feed must use https://: \(url)"
        case let .feedResponseTooLarge(size):
            return "Marketplace feed exceeds 512 KB limit (\(size) bytes)"
        case let .feedFetchFailed(message):
            return "Failed to fetch marketplace feed: \(message)"
        case let .invalidFeedFormat(message):
            return "Invalid marketplace feed JSON: \(message)"
        case let .invalidArchive(message):
            return "Invalid extension archive: \(message)"
        case let .archivePathTraversal(entry):
            return "Archive rejected due to unsafe path: \(entry)"
        case let .archiveSymlinkRejected(entry):
            return "Archive rejected due to symbolic link entry: \(entry)"
        case let .archiveTooLarge(size):
            return "Archive uncompressed size exceeds 10 MB limit (\(size) bytes)"
        case let .archiveTooManyFiles(count):
            return "Archive exceeds 128-file limit (\(count) files)"
        case let .manifestMissingOrInvalid(message):
            return "Extension archive manifest invalid: \(message)"
        case let .checksumMismatch(expected, actual):
            return "Extension archive SHA-256 checksum mismatch (expected \(expected.prefix(12))..., got \(actual.prefix(12))...)"
        case let .templateNotFound(name):
            return "Bundled template not found: \(name)"
        case let .io(message):
            return message
        case let .unsupportedProtocolVersion(version):
            return "Unsupported registry protocol version: v\(version) (supported: v1)"
        case let .treeChecksumMismatch(expected, actual):
            return "Extension tree SHA-256 checksum mismatch (expected \(expected.prefix(12))..., got \(actual.prefix(12))...)"
        case let .signatureVerificationFailed(message):
            return "Extension Ed25519 signature verification failed: \(message)"
        case let .incompatibleHostVersion(required, current):
            return "Extension requires EdgeDeck >= \(required) (current host: \(current))"
        case let .unsupportedPlatform(platform):
            return "Extension has no compatible artifact for platform: \(platform)"
        case let .atomicSwapFailed(message):
            return "Atomic extension upgrade failed: \(message)"
        case let .downloadFailed(message):
            return "Failed to download extension archive: \(message)"
        }
    }
}

public struct EdgeMarketplaceHighlight: Codable, Equatable, Sendable {
    public let title: String
    public let detail: String

    public init(title: String, detail: String) {
        self.title = title
        self.detail = detail
    }
}

public struct EdgeMarketplaceShowcase: Codable, Equatable, Sendable {
    public let badge: String
    public let headline: String
    public let story: String
    public let highlights: [EdgeMarketplaceHighlight]
    public let gradientHexes: [UInt32]
    public let previewSide: String

    public init(
        badge: String,
        headline: String,
        story: String,
        highlights: [EdgeMarketplaceHighlight],
        gradientHexes: [UInt32] = [0x2D4BFF, 0x6942F5, 0x9B4DFF],
        previewSide: String = "left"
    ) {
        self.badge = badge
        self.headline = headline
        self.story = story
        self.highlights = highlights
        self.gradientHexes = gradientHexes
        self.previewSide = previewSide
    }
}

public struct EdgeRegistryArtifact: Codable, Equatable, Sendable {
    public let url: String
    public let mirrors: [String]
    public let format: String
    public let sizeBytes: UInt64?
    public let sha256: String
    public let treeSha256: String?
    public let signature: String?

    public init(
        url: String,
        mirrors: [String] = [],
        format: String = "zip",
        sizeBytes: UInt64? = nil,
        sha256: String,
        treeSha256: String? = nil,
        signature: String? = nil
    ) {
        self.url = url
        self.mirrors = mirrors
        self.format = format
        self.sizeBytes = sizeBytes
        self.sha256 = sha256
        self.treeSha256 = treeSha256
        self.signature = signature
    }

    private enum CodingKeys: String, CodingKey {
        case url, mirrors, format
        case sizeBytes, size_bytes
        case sha256
        case treeSha256, tree_sha256
        case signature
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawURL = try container.decode(String.self, forKey: .url)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsed = URL(string: rawURL),
              parsed.scheme?.lowercased() == "https",
              let host = parsed.host,
              !host.isEmpty else {
            throw EdgeMarketplaceError.insecureFeedURL(rawURL)
        }
        self.url = rawURL

        let rawMirrors = try container.decodeIfPresent([String].self, forKey: .mirrors) ?? []
        var validatedMirrors: [String] = []
        validatedMirrors.reserveCapacity(rawMirrors.count)
        for rawMirror in rawMirrors {
            let trimmed = rawMirror.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let parsedMirror = URL(string: trimmed),
                  parsedMirror.scheme?.lowercased() == "https",
                  let mirrorHost = parsedMirror.host,
                  !mirrorHost.isEmpty else {
                throw EdgeMarketplaceError.insecureFeedURL(rawMirror)
            }
            validatedMirrors.append(trimmed)
        }
        self.mirrors = validatedMirrors

        self.format = try container.decodeIfPresent(String.self, forKey: .format) ?? "zip"
        self.sizeBytes = try container.decodeIfPresent(UInt64.self, forKey: .sizeBytes)
            ?? container.decodeIfPresent(UInt64.self, forKey: .size_bytes)
        self.sha256 = try container.decode(String.self, forKey: .sha256)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.treeSha256 = try container.decodeIfPresent(String.self, forKey: .treeSha256)
            ?? container.decodeIfPresent(String.self, forKey: .tree_sha256)
        self.signature = try container.decodeIfPresent(String.self, forKey: .signature)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(url, forKey: .url)
        if !mirrors.isEmpty { try container.encode(mirrors, forKey: .mirrors) }
        if format != "zip" { try container.encode(format, forKey: .format) }
        try container.encodeIfPresent(sizeBytes, forKey: .sizeBytes)
        try container.encode(sha256, forKey: .sha256)
        try container.encodeIfPresent(treeSha256, forKey: .treeSha256)
        try container.encodeIfPresent(signature, forKey: .signature)
    }
}

public struct EdgeRegistryFeed: Codable, Equatable, Sendable {
    public let protocolVersion: Int
    public let registryId: String?
    public let name: String?
    public let generatedAt: String?
    public let publicKey: String?
    public let items: [EdgeMarketplaceItem]

    public init(
        protocolVersion: Int = 1,
        registryId: String? = nil,
        name: String? = nil,
        generatedAt: String? = nil,
        publicKey: String? = nil,
        items: [EdgeMarketplaceItem]
    ) {
        self.protocolVersion = protocolVersion
        self.registryId = registryId
        self.name = name
        self.generatedAt = generatedAt
        self.publicKey = publicKey
        self.items = items
    }
}

public struct EdgeMarketplaceItem: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let subtitle: String
    public let version: String
    public let author: String
    public let icon: String
    public let category: String
    public let tags: [String]
    public let downloadURL: String?
    public let bundledTemplateName: String?
    public let sha256: String?
    public let isOfficial: Bool
    public let isRecommendedDefault: Bool
    public let showcase: EdgeMarketplaceShowcase?
    public let changelog: String?
    public let updatedAt: String?
    public let minHostVersion: String?
    public let channel: String
    public let homepage: String?
    public let repository: String?
    public let license: String?
    public let mirrors: [String]
    public let treeSha256: String?
    public let sizeBytes: UInt64?
    public let signature: String?
    public let platforms: [String]
    public let artifacts: [String: EdgeRegistryArtifact]

    public var releaseNotes: String? { changelog }

    public init(
        id: String,
        name: String,
        subtitle: String,
        version: String = "1.0.0",
        author: String = "EdgeDeck",
        icon: String = "puzzlepiece.extension",
        category: String = "utility",
        tags: [String] = [],
        downloadURL: String? = nil,
        bundledTemplateName: String? = nil,
        sha256: String? = nil,
        isOfficial: Bool = false,
        isRecommendedDefault: Bool = false,
        showcase: EdgeMarketplaceShowcase? = nil,
        changelog: String? = nil,
        updatedAt: String? = nil,
        minHostVersion: String? = nil,
        channel: String = "stable",
        homepage: String? = nil,
        repository: String? = nil,
        license: String? = nil,
        mirrors: [String] = [],
        treeSha256: String? = nil,
        sizeBytes: UInt64? = nil,
        signature: String? = nil,
        platforms: [String] = [],
        artifacts: [String: EdgeRegistryArtifact] = [:]
    ) {
        self.id = id
        self.name = name
        self.subtitle = subtitle
        self.version = version
        self.author = author
        self.icon = icon
        self.category = category
        self.tags = tags
        self.downloadURL = downloadURL
        self.bundledTemplateName = bundledTemplateName
        self.sha256 = sha256
        self.isOfficial = isOfficial
        self.isRecommendedDefault = isRecommendedDefault
        self.showcase = showcase
        self.changelog = changelog
        self.updatedAt = updatedAt
        self.minHostVersion = minHostVersion
        self.channel = channel
        self.homepage = homepage
        self.repository = repository
        self.license = license
        self.mirrors = mirrors
        self.treeSha256 = treeSha256
        self.sizeBytes = sizeBytes
        self.signature = signature
        self.platforms = platforms
        self.artifacts = artifacts
    }

    public func withOfficialFlag(_ isOfficial: Bool) -> EdgeMarketplaceItem {
        EdgeMarketplaceItem(
            id: id,
            name: name,
            subtitle: subtitle,
            version: version,
            author: author,
            icon: icon,
            category: category,
            tags: tags,
            downloadURL: downloadURL,
            bundledTemplateName: bundledTemplateName,
            sha256: sha256,
            isOfficial: isOfficial,
            isRecommendedDefault: isRecommendedDefault,
            showcase: showcase,
            changelog: changelog,
            updatedAt: updatedAt,
            minHostVersion: minHostVersion,
            channel: channel,
            homepage: homepage,
            repository: repository,
            license: license,
            mirrors: mirrors,
            treeSha256: treeSha256,
            sizeBytes: sizeBytes,
            signature: signature,
            platforms: platforms,
            artifacts: artifacts
        )
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, subtitle, description, version, author, icon, category, tags
        case downloadURL, download_url
        case bundledTemplateName, bundled_template_name
        case sha256, isOfficial, is_official
        case isRecommendedDefault, is_recommended_default
        case showcase
        case changelog, releaseNotes, release_notes
        case updatedAt, updated_at
        case minHostVersion, min_host_version
        case channel, homepage, repository, license
        case mirrors
        case treeSha256, tree_sha256
        case sizeBytes, size_bytes
        case signature, platforms, artifacts
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawID = try container.decode(String.self, forKey: .id).trimmingCharacters(in: .whitespacesAndNewlines)
        guard EdgeExtensionManifest.isSafeIdentifier(rawID) else {
            throw EdgeMarketplaceError.invalidFeedFormat("unsafe marketplace item id: \(rawID)")
        }
        self.id = rawID
        self.name = try container.decodeIfPresent(String.self, forKey: .name) ?? rawID
        self.subtitle = try container.decodeIfPresent(String.self, forKey: .subtitle)
            ?? container.decodeIfPresent(String.self, forKey: .description)
            ?? ""
        self.version = try container.decodeIfPresent(String.self, forKey: .version) ?? "1.0.0"
        self.author = try container.decodeIfPresent(String.self, forKey: .author) ?? "Community"
        self.icon = try container.decodeIfPresent(String.self, forKey: .icon) ?? "puzzlepiece.extension"
        self.category = try container.decodeIfPresent(String.self, forKey: .category) ?? "utility"
        self.tags = try container.decodeIfPresent([String].self, forKey: .tags) ?? []
        let rawDownload = try container.decodeIfPresent(String.self, forKey: .downloadURL)
            ?? container.decodeIfPresent(String.self, forKey: .download_url)
        if let rawDownload, !rawDownload.isEmpty {
            let trimmedDownload = rawDownload.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let parsed = URL(string: trimmedDownload),
                  parsed.scheme?.lowercased() == "https",
                  let host = parsed.host,
                  !host.isEmpty else {
                throw EdgeMarketplaceError.insecureFeedURL(rawDownload)
            }
            self.downloadURL = trimmedDownload
        } else {
            self.downloadURL = nil
        }
        self.bundledTemplateName = try container.decodeIfPresent(String.self, forKey: .bundledTemplateName)
            ?? container.decodeIfPresent(String.self, forKey: .bundled_template_name)
        self.sha256 = try container.decodeIfPresent(String.self, forKey: .sha256)
        self.isOfficial = try container.decodeIfPresent(Bool.self, forKey: .isOfficial)
            ?? container.decodeIfPresent(Bool.self, forKey: .is_official)
            ?? false
        self.isRecommendedDefault = try container.decodeIfPresent(Bool.self, forKey: .isRecommendedDefault)
            ?? container.decodeIfPresent(Bool.self, forKey: .is_recommended_default)
            ?? false
        self.showcase = try container.decodeIfPresent(EdgeMarketplaceShowcase.self, forKey: .showcase)
        self.changelog = try container.decodeIfPresent(String.self, forKey: .changelog)
            ?? container.decodeIfPresent(String.self, forKey: .releaseNotes)
            ?? container.decodeIfPresent(String.self, forKey: .release_notes)
        self.updatedAt = try container.decodeIfPresent(String.self, forKey: .updatedAt)
            ?? container.decodeIfPresent(String.self, forKey: .updated_at)
        self.minHostVersion = try container.decodeIfPresent(String.self, forKey: .minHostVersion)
            ?? container.decodeIfPresent(String.self, forKey: .min_host_version)
        let rawChannel = (try container.decodeIfPresent(String.self, forKey: .channel) ?? "stable")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.channel = rawChannel.isEmpty ? "stable" : rawChannel

        let rawHomepage = try container.decodeIfPresent(String.self, forKey: .homepage)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let rawHomepage, !rawHomepage.isEmpty {
            guard let parsed = URL(string: rawHomepage),
                  parsed.scheme?.lowercased() == "https",
                  let host = parsed.host,
                  !host.isEmpty else {
                throw EdgeMarketplaceError.insecureFeedURL(rawHomepage)
            }
            self.homepage = rawHomepage
        } else {
            self.homepage = nil
        }

        let rawRepository = try container.decodeIfPresent(String.self, forKey: .repository)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let rawRepository, !rawRepository.isEmpty {
            guard let parsed = URL(string: rawRepository),
                  parsed.scheme?.lowercased() == "https",
                  let host = parsed.host,
                  !host.isEmpty else {
                throw EdgeMarketplaceError.insecureFeedURL(rawRepository)
            }
            self.repository = rawRepository
        } else {
            self.repository = nil
        }

        self.license = try container.decodeIfPresent(String.self, forKey: .license)

        let rawMirrors = try container.decodeIfPresent([String].self, forKey: .mirrors) ?? []
        var validatedMirrors: [String] = []
        validatedMirrors.reserveCapacity(rawMirrors.count)
        for rawMirror in rawMirrors {
            let trimmed = rawMirror.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let parsed = URL(string: trimmed),
                  parsed.scheme?.lowercased() == "https",
                  let host = parsed.host,
                  !host.isEmpty else {
                throw EdgeMarketplaceError.insecureFeedURL(rawMirror)
            }
            validatedMirrors.append(trimmed)
        }
        self.mirrors = validatedMirrors

        self.treeSha256 = try container.decodeIfPresent(String.self, forKey: .treeSha256)
            ?? container.decodeIfPresent(String.self, forKey: .tree_sha256)
        self.sizeBytes = try container.decodeIfPresent(UInt64.self, forKey: .sizeBytes)
            ?? container.decodeIfPresent(UInt64.self, forKey: .size_bytes)
        self.signature = try container.decodeIfPresent(String.self, forKey: .signature)
        self.platforms = try container.decodeIfPresent([String].self, forKey: .platforms) ?? []
        self.artifacts = try container.decodeIfPresent([String: EdgeRegistryArtifact].self, forKey: .artifacts) ?? [:]
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(subtitle, forKey: .subtitle)
        try container.encode(version, forKey: .version)
        try container.encode(author, forKey: .author)
        try container.encode(icon, forKey: .icon)
        try container.encode(category, forKey: .category)
        if !tags.isEmpty { try container.encode(tags, forKey: .tags) }
        try container.encodeIfPresent(downloadURL, forKey: .downloadURL)
        try container.encodeIfPresent(bundledTemplateName, forKey: .bundledTemplateName)
        try container.encodeIfPresent(sha256, forKey: .sha256)
        try container.encode(isOfficial, forKey: .isOfficial)
        if isRecommendedDefault {
            try container.encode(isRecommendedDefault, forKey: .isRecommendedDefault)
        }
        try container.encodeIfPresent(showcase, forKey: .showcase)
        try container.encodeIfPresent(changelog, forKey: .changelog)
        try container.encodeIfPresent(updatedAt, forKey: .updatedAt)
        try container.encodeIfPresent(minHostVersion, forKey: .minHostVersion)
        if channel != "stable" {
            try container.encode(channel, forKey: .channel)
        }
        try container.encodeIfPresent(homepage, forKey: .homepage)
        try container.encodeIfPresent(repository, forKey: .repository)
        try container.encodeIfPresent(license, forKey: .license)
        if !mirrors.isEmpty { try container.encode(mirrors, forKey: .mirrors) }
        try container.encodeIfPresent(treeSha256, forKey: .treeSha256)
        try container.encodeIfPresent(sizeBytes, forKey: .sizeBytes)
        try container.encodeIfPresent(signature, forKey: .signature)
        if !platforms.isEmpty { try container.encode(platforms, forKey: .platforms) }
        if !artifacts.isEmpty { try container.encode(artifacts, forKey: .artifacts) }
    }
}

public enum EdgeMarketplaceFeedFetchResult: Equatable, Sendable {
    case notModified(etag: String?)
    case updated(items: [EdgeMarketplaceItem], etag: String?)
}

public enum EdgeMarketplaceRegistryFeedFetchResult: Equatable, Sendable {
    case notModified(etag: String?)
    case updated(feed: EdgeRegistryFeed, etag: String?)
}

public struct EdgeArchivePreflightReport: Equatable, Sendable {
    public let entryPaths: [String]
    public let fileCount: Int
    public let totalUncompressedBytes: UInt64

    public init(entryPaths: [String], fileCount: Int, totalUncompressedBytes: UInt64) {
        self.entryPaths = entryPaths
        self.fileCount = fileCount
        self.totalUncompressedBytes = totalUncompressedBytes
    }
}

/// Built-in curated plugin marketplace, manual HTTPS-only remote index loader,
/// clean `/usr/bin/ditto` exporter, and hardened Zip-Slip/Symlink-safe archive importer.
public enum EdgeMarketplaceCatalog {
    public static let officialFeedURLString = "https://github.com/Harzva/EdgeDeck/releases/download/market-latest/market-index.json"
    public static let officialFeedFallbackURLString = "https://raw.githubusercontent.com/Harzva/EdgeDeck/main/market-index.json"
    public static let maxFeedBytes: Int = 524_288            // 512 KB
    public static let feedTimeoutSeconds: TimeInterval = 10  // 10 s
    public static let maxArchiveBytes: UInt64 = 10_485_760   // 10 MB
    public static let maxArchiveFileCount: Int = 128

    public static let recommendedStarterIDs: [String] = [
        "system-controls",
        "clipboard-history",
        "mac-task-manager",
        "mac-spaces-windows",
        "mac-activity-heatmap",
    ]

    /// Only the locally curated starter list may be installed in bulk.
    /// Optional integrations must be explicitly selected by the user.
    public static func isRecommendedBundledStarter(_ item: EdgeMarketplaceItem) -> Bool {
        item.isOfficial && recommendedStarterIDs.contains(item.id) && item.bundledTemplateName == item.id
    }

    public static var recommendedStarterItems: [EdgeMarketplaceItem] {
        let map = Dictionary(uniqueKeysWithValues: curatedItems.map { ($0.id, $0) })
        return recommendedStarterIDs.compactMap { map[$0] }
    }

    /// Installs user-confirmed official bundled starter templates and records their official SHA-256 trust
    /// while preserving `PendingReTrust` tamper protection and skipping already-installed extensions.
    /// Third-party / non-official items are ignored here so manual SHA-256 verification stays strictly enforced.
    @discardableResult
    public static func installAndTrustOfficialStarterItems(
        _ items: [EdgeMarketplaceItem],
        fromSearchRoots searchRoots: [URL],
        into extensionsDirectory: URL = EdgeAppPaths.shared.extensionsDirectory,
        trustStore: EdgeExtensionTrustStore
    ) throws -> [EdgeExtensionDescriptor] {
        var installed: [EdgeExtensionDescriptor] = []
        let fm = FileManager.default
        let resolvedExtDir = extensionsDirectory.standardizedFileURL
        for item in items where isRecommendedBundledStarter(item) {
            guard let templateName = item.bundledTemplateName else { continue }
            let existingManifest = resolvedExtDir
                .appendingPathComponent(item.id, isDirectory: true)
                .appendingPathComponent("manifest.json", isDirectory: false)
            if fm.fileExists(atPath: existingManifest.path) {
                continue
            }
            let descriptor = try installBundledTemplate(
                named: templateName,
                fromSearchRoots: searchRoots,
                into: resolvedExtDir,
                overwriteExisting: false
            )
            try trustStore.trust(descriptor)
            installed.append(descriptor)
        }
        return installed
    }

    public static let curatedItems: [EdgeMarketplaceItem] = [
        EdgeMarketplaceItem(
            id: "system-controls",
            name: "系统快捷控制",
            subtitle: "零权限防休眠、Finder 隐藏文件、网络代理探测与系统设置直达",
            version: "1.0.0",
            author: "EdgeDeck Official",
            icon: "slider.horizontal.3",
            category: "system",
            tags: ["zero-tcc", "caffeinate", "finder", "settings"],
            bundledTemplateName: "system-controls",
            isOfficial: true,
            isRecommendedDefault: true,
            showcase: EdgeMarketplaceShowcase(
                badge: "官方推荐 · 零权限",
                headline: "常用系统开关，贴边抬手即达。",
                story: "开会投屏或长任务运行前，无需层层翻找系统菜单，悬停右缘即可一键开启防休眠、切换隐藏文件显示或核对当前网络代理。",
                highlights: [
                    EdgeMarketplaceHighlight(
                        title: "一键防休眠守护",
                        detail: "调用系统原生 caffeinate 保持屏幕与任务常亮，可在微调面板自由设定默认防休眠时长。"
                    ),
                    EdgeMarketplaceHighlight(
                        title: "访达隐藏文件速切",
                        detail: "查看配置文件或清理工程目录时，单击即可切换隐藏文件可见性并即时生效。"
                    ),
                    EdgeMarketplaceHighlight(
                        title: "代理透视与设置直达",
                        detail: "直观显示当前系统代理状态与端口，一键跳转首选系统设置面板，全程零权限弹窗。"
                    ),
                ],
                gradientHexes: [0x1D4ED8, 0x3B82F6, 0x06B6D4],
                previewSide: "right"
            )
        ),
        EdgeMarketplaceItem(
            id: "mac-task-manager",
            name: "任务管理器",
            subtitle: "应用内存聚合、异常高耗红线预警与后台程序内存透视（零 TCC）",
            version: "1.0.0",
            author: "EdgeDeck Official",
            icon: "memorychip",
            category: "system",
            tags: ["内存", "后台", "异常监控", "零TCC"],
            bundledTemplateName: "mac-task-manager",
            isOfficial: true,
            isRecommendedDefault: true,
            showcase: EdgeMarketplaceShowcase(
                badge: "官方推荐 · 零权限",
                headline: "谁在悄悄吃内存，一眼揪出高耗应用。",
                story: "风扇提速或机身发烫时，无需打开厚重的活动监视器，滑出侧栏即可按应用合并查看真实内存占用与异常红线预警。",
                highlights: [
                    EdgeMarketplaceHighlight(
                        title: "按应用合并真实占用",
                        detail: "自动将主程序与关联渲染辅助进程聚合计算，告别零散进程列表带来的排查负担。"
                    ),
                    EdgeMarketplaceHighlight(
                        title: "两级红线预警可调",
                        detail: "内置桌面应用与后台程序两档内存阈值，可按本机内存容量自由微调报警红线。"
                    ),
                    EdgeMarketplaceHighlight(
                        title: "温和释放异常进程",
                        detail: "发现后台卡滞或异常膨胀的非关键进程时，点击操作按钮即可安全结束并回收内存。"
                    ),
                ],
                gradientHexes: [0x0F766E, 0x10B981, 0x3B82F6],
                previewSide: "right"
            )
        ),
        EdgeMarketplaceItem(
            id: "mac-activity-heatmap",
            name: "Mac 活跃热力图",
            subtitle: "每日用机时长热力图、连续打卡与 App 耗时分布（纯本地零权限）",
            version: "1.0.0",
            author: "EdgeDeck Official",
            icon: "square.grid.3x3.topleft.filled",
            category: "system",
            tags: ["热力图", "活跃时长", "纯本地", "零TCC"],
            bundledTemplateName: "mac-activity-heatmap",
            isOfficial: true,
            isRecommendedDefault: true,
            showcase: EdgeMarketplaceShowcase(
                badge: "官方推荐 · 零权限",
                headline: "纯本地用机热力图，复盘每日专注节奏。",
                story: "无需开启屏幕录制或辅助功能授权，仅凭前台活跃应用切换事件在本地生成热力方块，你的专注足迹只留在自己的 Mac 上。",
                highlights: [
                    EdgeMarketplaceHighlight(
                        title: "点选查看单日明细",
                        detail: "悬停或点击任意日期方块，即可展开当日总活跃时长与主要应用的耗时比例条。"
                    ),
                    EdgeMarketplaceHighlight(
                        title: "连续专注天数打卡",
                        detail: "支持自定义每日高效时长门槛与展示周数，自动累计连续达标天数激励日常节奏。"
                    ),
                    EdgeMarketplaceHighlight(
                        title: "过滤干扰与随时清空",
                        detail: "可在配置中填写忽略应用名单排除挂机工具，并支持随时一键清空本地统计记录。"
                    ),
                ],
                gradientHexes: [0x065F46, 0x059669, 0x34D399],
                previewSide: "right"
            )
        ),
        EdgeMarketplaceItem(
            id: "botstudio-bridge",
            name: "Bot Studio 连接器",
            subtitle: "可选连接器：需单独从市场安装，只读发现本机 Bot Studio 桌面智能体（零 TCC）",
            version: "1.0.0",
            author: "EdgeDeck Official",
            icon: "sparkles.rectangle.stack",
            category: "connector",
            tags: ["Bot Studio", "Bot", "连接器", "零TCC"],
            // Market-only integration, not part of the universal application bundle.
            isOfficial: true,
            showcase: EdgeMarketplaceShowcase(
                badge: "效率连接器 · 零权限",
                headline: "把常用的桌面 Bot 钉在屏幕边缘随时唤起。",
                story: "只读发现本机已配置的 Bot Studio 桌面智能体角色，既可从侧边卡片一键拉起对话，也能把高频助手钉入左侧扩展坞。",
                highlights: [
                    EdgeMarketplaceHighlight(
                        title: "静默发现可用角色",
                        detail: "短超时只读查询本机桌面 Bot 清单；主程序未启动时温和展示一键开启入口，绝不卡顿。"
                    ),
                    EdgeMarketplaceHighlight(
                        title: "单击直达专属对话",
                        detail: "点击任意 Bot 行即可直接唤起对应角色会话窗口，省去多窗口翻找切换的步骤。"
                    ),
                    EdgeMarketplaceHighlight(
                        title: "固定至左侧扩展坞",
                        detail: "支持将高频 Bot 一键固定到左侧栏并附带来源标记，与常用开发软件同屏排布。"
                    ),
                ],
                gradientHexes: [0x4F46E5, 0x7C3AED, 0xEC4899],
                previewSide: "left"
            )
        ),
        EdgeMarketplaceItem(
            id: "clipboard-history",
            name: "剪贴板历史",
            subtitle: "零定时器事件驱动文本/链接/路径历史记录、置顶收藏与一键回填（自动跳过密码）",
            version: "1.0.0",
            author: "EdgeDeck Official",
            icon: "clipboard.fill",
            category: "workspace",
            tags: ["剪贴板", "历史", "零轮询", "隐私保护"],
            bundledTemplateName: "clipboard-history",
            isOfficial: true,
            isRecommendedDefault: true,
            showcase: EdgeMarketplaceShowcase(
                badge: "官方推荐 · 零权限",
                headline: "复制过的文本、链接与路径，随时找回重贴。",
                story: "采用事件驱动机制在侧栏呼出与复制时轻量归档，后台零常驻轮询耗电，帮你稳妥留存刚刚滑过的代码片段、地址与常用回复。",
                highlights: [
                    EdgeMarketplaceHighlight(
                        title: "自动跳过密码与隐私项",
                        detail: "严格识别密码管理器与系统机密剪贴板标记，敏感口令绝不落盘，纯本地保存更安心。"
                    ),
                    EdgeMarketplaceHighlight(
                        title: "高频片段一键置顶",
                        detail: "支持将常用命令、网址或固定话术置顶锁定，不被后续新增的复制记录顶出列表。"
                    ),
                    EdgeMarketplaceHighlight(
                        title: "单击回填与条数可控",
                        detail: "点击任意条目即可写回系统剪贴板直接粘贴，支持单条清理与自定义历史保留上限。"
                    ),
                ],
                gradientHexes: [0x4338CA, 0x6366F1, 0xA855F7],
                previewSide: "right"
            )
        ),
        EdgeMarketplaceItem(
            id: "github-repo-radar",
            name: "GitHub 仓库雷达",
            subtitle: "基于 gh CLI 透视本地/远端仓库状态、PR/Issue 与语言分布（零凭据自持）",
            version: "1.0.0",
            author: "EdgeDeck Official",
            icon: "chevron.left.forwardslash.chevron.right",
            category: "workspace",
            tags: ["GitHub", "Git", "仓库", "gh"],
            bundledTemplateName: "github-repo-radar",
            isOfficial: true,
            showcase: EdgeMarketplaceShowcase(
                badge: "代码工作流 · 零凭据自持",
                headline: "云端与本地仓库同屏对照，告别分支漂移。",
                story: "直接复用本机已登录的 GitHub CLI 授权态，无需在扩展内粘贴任何个人密钥，即可一屏掌握多仓库同步状态与待审动态。",
                highlights: [
                    EdgeMarketplaceHighlight(
                        title: "线上线下同步比对",
                        detail: "自动对照远端仓库与本地代码目录，醒目标记未提交修改、仅在线上或未推送的分支。"
                    ),
                    EdgeMarketplaceHighlight(
                        title: "速览待办 PR 与 Issue",
                        detail: "按仓库快速读取最新拉取请求、问题单与版本发布状态，点击即可在浏览器直达。"
                    ),
                    EdgeMarketplaceHighlight(
                        title: "多账号与多目录适配",
                        detail: "支持自定义多个 GitHub 账号与本地工程扫描目录，轻松兼顾个人开源与团队仓库。"
                    ),
                ],
                gradientHexes: [0x1E293B, 0x334155, 0x3B82F6],
                previewSide: "left"
            )
        ),
        EdgeMarketplaceItem(
            id: "mac-spaces-windows",
            name: "窗口与空间切换",
            subtitle: "零 TCC 列出多桌面空间与当前可见窗口，一键置前聚焦应用（不触发录屏）",
            version: "1.0.0",
            author: "EdgeDeck Official",
            icon: "macwindow.on.rectangle",
            category: "system",
            tags: ["多屏", "Spaces", "窗口切换", "零TCC"],
            bundledTemplateName: "mac-spaces-windows",
            isOfficial: true,
            isRecommendedDefault: true,
            showcase: EdgeMarketplaceShowcase(
                badge: "官方推荐 · 零权限",
                headline: "多屏与多桌面窗口，不开录屏也能一键聚焦。",
                story: "外接显示器或同时铺开十几个软件窗口时，无需授予屏幕录制权限，贴边一瞥即可看清运行中的前台应用并瞬间切回目标窗口。",
                highlights: [
                    EdgeMarketplaceHighlight(
                        title: "零录屏权限极速切窗",
                        detail: "完全不截取任何屏幕画面，清爽列出当前运行中的桌面应用，单击立即置前激活。"
                    ),
                    EdgeMarketplaceHighlight(
                        title: "一键呼出调度中心",
                        detail: "内置系统调度中心快捷按钮，手不离鼠即可纵览多桌面空间分布并顺滑切换。"
                    ),
                    EdgeMarketplaceHighlight(
                        title: "保存常用工作区场景",
                        detail: "支持将当前一组活跃应用保存为工作区场景，并可隐藏后台辅助小工具保持列表纯粹。"
                    ),
                ],
                gradientHexes: [0x2563EB, 0x4F46E5, 0x7C3AED],
                previewSide: "right"
            )
        ),
        EdgeMarketplaceItem(
            id: "project-discovery",
            name: "工程发现",
            subtitle: "只读聚合 Codex / Claude / Antigravity / OpenCode / Kimi 本地工程活动，一键打开目录并查看各工程所用智能体（零 TCC）",
            version: "1.0.0",
            author: "EdgeDeck Official",
            icon: "folder.badge.gearshape",
            category: "workspace",
            tags: ["工程发现", "AI智能体", "目录直达", "零TCC"],
            bundledTemplateName: "project-discovery",
            isOfficial: true,
            showcase: EdgeMarketplaceShowcase(
                badge: "工程导航 · 原生加速",
                headline: "自动汇总活跃工程，看清每个项目用过哪些智能体。",
                story: "只读聚合主流编程助手的最近工程足迹与本地代码仓，以工程路径为主键清晰归并，跨周接续开发或多工具协作不再迷路。",
                highlights: [
                    EdgeMarketplaceHighlight(
                        title: "多智能体协作徽章",
                        detail: "直观标注每个工程参与过的 Codex、Claude、Antigravity、OpenCode 或 Kimi 记录。"
                    ),
                    EdgeMarketplaceHighlight(
                        title: "分支状态与面板识别",
                        detail: "自动探测当前 Git 分支、未提交变更以及工程内 HTML 工作台，支持一键预览。"
                    ),
                    EdgeMarketplaceHighlight(
                        title: "访达与终端一步直达",
                        detail: "点击操作按钮即可在访达打开工程、在终端进入目录或将其固定到左侧常用栏。"
                    ),
                ],
                gradientHexes: [0x0EA5E9, 0x2563EB, 0x6366F1],
                previewSide: "left"
            )
        ),
        EdgeMarketplaceItem(
            id: "html-workbench-radar",
            name: "HTML 工作台雷达",
            subtitle: "按自定义关键字索引 index.html / main.html 与本地工作台，一键打开或钉入左侧",
            version: "1.0.0",
            author: "EdgeDeck Official",
            icon: "doc.text.magnifyingglass",
            category: "workspace",
            tags: ["index.html", "main.html", "自定义关键字", "工作台"],
            bundledTemplateName: "html-workbench-radar",
            isOfficial: true,
            showcase: EdgeMarketplaceShowcase(
                badge: "工作台索引 · 原生加速",
                headline: "散落在各工程里的 HTML 面板，秒级搜出钉入侧栏。",
                story: "专为习惯用单页 HTML 制作实验看板、评估报告与本地小工具的创作者设计，按自定义关键字快速索引并变成侧边常驻工作台。",
                highlights: [
                    EdgeMarketplaceHighlight(
                        title: "文件名与标题双匹配",
                        detail: "同时支持按 index.html、main.html 等文件名与网页标题关键字精准定位目标面板。"
                    ),
                    EdgeMarketplaceHighlight(
                        title: "零拷贝钉入左侧甲板",
                        detail: "无需移动或复制原文件，一键钉入即可在 EdgeDeck 左侧内嵌展开或独立窗口打开。"
                    ),
                    EdgeMarketplaceHighlight(
                        title: "扫描目录与层级可控",
                        detail: "可在微调面板自由配置扫描根目录、最大递归深度与展示上限，自动跳过缓存目录。"
                    ),
                ],
                gradientHexes: [0x0284C7, 0x0D9488, 0x10B981],
                previewSide: "left"
            )
        ),
        EdgeMarketplaceItem(
            id: "colab-gpu-monitor",
            name: "Colab GPU 监控",
            subtitle: "Google Colab 算力会话 · 零残留守护与一键关机",
            version: "1.0.0",
            author: "EdgeDeck Official",
            icon: "cpu",
            category: "ai",
            tags: ["gpu", "colab", "compute"],
            bundledTemplateName: "colab-gpu-monitor",
            isOfficial: true,
            showcase: EdgeMarketplaceShowcase(
                badge: "AI 与算力 · 防遗忘空跑",
                headline: "云端 Colab 算力会话实时守望，下班一键清零。",
                story: "跑完模型微调或评测实验后怕忘记断开运行时？滑出侧边栏即可确认当前活跃 Colab GPU 会话与连接时长，守住宝贵算力配额。",
                highlights: [
                    EdgeMarketplaceHighlight(
                        title: "活跃 GPU 会话速览",
                        detail: "集中展示当前在线的云端显卡会话、实例状态与持续运行摘要，有无残留一目了然。"
                    ),
                    EdgeMarketplaceHighlight(
                        title: "按需同步零后台耗电",
                        detail: "仅在展开侧栏或点击刷新时拉取最新快照，平时收起保持零后台网络请求。"
                    ),
                    EdgeMarketplaceHighlight(
                        title: "一键停止全部会话",
                        detail: "合盖离开前点击一次即可批量终止所有残留运行时，彻底告别算力空跑焦虑。"
                    ),
                ],
                gradientHexes: [0xD97706, 0xEA580C, 0xDC2626],
                previewSide: "right"
            )
        ),
        EdgeMarketplaceItem(
            id: "gpu-servers",
            name: "GPU 与算力服务器",
            subtitle: "并行 SSH 探测 GPU 显存 / 温度 / 负载与一键终端",
            version: "1.0.0",
            author: "EdgeDeck Official",
            icon: "server.rack",
            category: "ai",
            tags: ["ssh", "gpu", "cluster"],
            bundledTemplateName: "gpu-servers",
            isOfficial: true,
            showcase: EdgeMarketplaceShowcase(
                badge: "AI 与算力 · 集群巡检",
                headline: "多台远程 GPU 服务器显存、温度与负载同屏巡检。",
                story: "无需逐台切终端敲命令，直接复用本机已有 SSH 配置并行探测多台训练机显卡占用，哪台卡空闲可以立刻投递任务一看便知。",
                highlights: [
                    EdgeMarketplaceHighlight(
                        title: "并行汇总显存与温度",
                        detail: "同时采集多节点的 GPU 利用率、显存余量与核心温度，高负载机器醒目分色提示。"
                    ),
                    EdgeMarketplaceHighlight(
                        title: "沿用系统 SSH 免密配置",
                        detail: "直接复用 ~/.ssh 标准主机别名发起只读查询，不在扩展内重复保存服务器密码。"
                    ),
                    EdgeMarketplaceHighlight(
                        title: "单击直连 SSH 终端",
                        detail: "选定空闲算力节点后，点击卡片动作即可一键在本地终端打开对应 SSH 会话。"
                    ),
                ],
                gradientHexes: [0x6D28D9, 0x4F46E5, 0x0EA5E9],
                previewSide: "right"
            )
        ),
        EdgeMarketplaceItem(
            id: "taskline-bridge",
            name: "Taskline 任务桥",
            subtitle: "安全桥接 Taskline 晾衣绳任务与 Agent 注册表",
            version: "1.0.0",
            author: "EdgeDeck Official",
            icon: "point.3.connected.trianglepath.dotted",
            category: "connector",
            tags: ["tasks", "agent", "bridge"],
            bundledTemplateName: "taskline-bridge",
            isOfficial: true,
            showcase: EdgeMarketplaceShowcase(
                badge: "生态联动 · 任务协同",
                headline: "在屏幕边缘速览待办晾衣绳，随手挂入新任务。",
                story: "与桌面任务编排工具 Taskline 无缝配合，写代码或读文档途中想到的新待办无需切走当前窗口，在侧栏即可随手挂入并追踪进度。",
                highlights: [
                    EdgeMarketplaceHighlight(
                        title: "实时同步任务与执行态",
                        detail: "清晰汇总本机任务队列中的待处理、执行中与已完成计数，同步展示已注册智能体状态。"
                    ),
                    EdgeMarketplaceHighlight(
                        title: "安全脱敏快速记待办",
                        detail: "支持直接从侧栏挂入新任务卡片，写入时自动执行原子落盘与敏感令牌脱敏保护。"
                    ),
                    EdgeMarketplaceHighlight(
                        title: "一键唤起主编排台",
                        detail: "需要进一步拆解多步执行计划时，单击即可打开 Taskline 主界面无缝接力。"
                    ),
                ],
                gradientHexes: [0x0D9488, 0x0284C7, 0x4F46E5],
                previewSide: "right"
            )
        ),
        EdgeMarketplaceItem(
            id: "agent-sessions-radar",
            name: "智能体活跃会话雷达",
            subtitle: "零 TCC 探测 Antigravity / Bot Studio / Codex / Claude Code / Kimi 活跃会话并推送左侧角标",
            version: "1.0.0",
            author: "EdgeDeck Official",
            icon: "bubble.left.and.text.bubble.right",
            category: "connector",
            tags: ["AI会话", "角标", "连接器", "零TCC"],
            bundledTemplateName: "agent-sessions-radar",
            isOfficial: true,
            showcase: EdgeMarketplaceShowcase(
                badge: "智能体协同 · 零权限",
                headline: "各路 AI 助手谁在忙、额度剩多少，一屏尽收眼底。",
                story: "多线并行使用 Claude Code、Codex、Antigravity 与 Kimi 时，自动汇总活跃会话并向左侧应用图标推送实时数字角标与环形额度盘。",
                highlights: [
                    EdgeMarketplaceHighlight(
                        title: "左侧应用实时数字角标",
                        detail: "探测时间窗内的活跃本地会话数，自动点亮左侧栏对应 AI 软件图标右上角的活跃角标。"
                    ),
                    EdgeMarketplaceHighlight(
                        title: "环形额度盘悬停看重置",
                        detail: "并排展示多助手彩色进度环，点击可切换已用或剩余口径，悬停查看 5 小时与周限额重置时间。"
                    ),
                    EdgeMarketplaceHighlight(
                        title: "监控名单与时间窗可调",
                        detail: "可在参数面板自由勾选需要追踪的智能体、调整活跃判定分钟数或隐藏空闲助手。"
                    ),
                ],
                gradientHexes: [0x7C3AED, 0xC026D3, 0xF43F5E],
                previewSide: "right"
            )
        ),
        EdgeMarketplaceItem(
            id: "proxy-rules-radar",
            name: "代理规则与连接雷达",
            subtitle: "零 TCC 透视 ProxyBridge / Clash / Mihomo 代理规则、内核状态与实时连接",
            version: "1.0.0",
            author: "EdgeDeck Official",
            icon: "network.badge.shield.half.filled",
            category: "connector",
            tags: ["proxy", "ProxyBridge", "Clash", "Mihomo", "零TCC"],
            bundledTemplateName: "proxy-rules-radar",
            isOfficial: true,
            showcase: EdgeMarketplaceShowcase(
                badge: "网络诊断 · 零权限",
                headline: "分流规则、代理内核与活跃连接数透明可查。",
                story: "接口偶发超时或拉取依赖缓慢时，滑开侧栏即可确认 ProxyBridge、Mihomo 或 Clash 内核在线状态、控制端口与当前分流命中。",
                highlights: [
                    EdgeMarketplaceHighlight(
                        title: "主流代理内核自动识别",
                        detail: "零权限只读检测本机 ProxyBridge 规则与 Clash / Mihomo 控制接口，无需繁琐抓包排查。"
                    ),
                    EdgeMarketplaceHighlight(
                        title: "实时连接与规则概览",
                        detail: "直观呈现当前活跃连接数与核心分流规则条数，支持自定义控制端口号与最大展示数量。"
                    ),
                    EdgeMarketplaceHighlight(
                        title: "一键呼出代理客户端",
                        detail: "需要切换出站节点或调整分流模式时，点击卡片按钮即可直接打开本机代理管理应用。"
                    ),
                ],
                gradientHexes: [0x1E3A8A, 0x0284C7, 0x06B6D4],
                previewSide: "right"
            )
        ),
        EdgeMarketplaceItem(
            id: "context-press",
            name: "ContextPress 选题工坊",
            subtitle: "从本地 AI 工程会话提炼脱敏 StoryPack、公众号与小红书草稿",
            version: "1.0.0",
            author: "EdgeDeck Official",
            icon: "doc.text.magnifyingglass",
            category: "workspace",
            tags: ["选题工坊", "StoryPack", "公众号", "小红书", "AI会话", "脱敏"],
            bundledTemplateName: "context-press",
            isOfficial: true,
            showcase: EdgeMarketplaceShowcase(
                badge: "内容创作 · 自动脱敏",
                headline: "把每日真实的 AI 实战会话，提炼成可发布的创作素材包。",
                story: "写技术复盘、公众号长文或小红书图文不再面对空白页，从近期高价值本地会话中自动梳理问题、转折与成果，并默认剔除隐私路径。",
                highlights: [
                    EdgeMarketplaceHighlight(
                        title: "按价值分筛选实战素材",
                        detail: "支持设定统计天数、最低素材评分阈值与仅看含图视频会话，快速锁定有故事感的记录。"
                    ),
                    EdgeMarketplaceHighlight(
                        title: "一键生成脱敏 StoryPack",
                        detail: "自动清洗本机目录路径与敏感凭据字段，提炼出结构清晰的背景痛点与解决脉络。"
                    ),
                    EdgeMarketplaceHighlight(
                        title: "公众号与小红书双草稿",
                        detail: "内置长文叙事与小红书短图文两套结构模板，一键输出初稿供你润色定稿。"
                    ),
                ],
                gradientHexes: [0xBE185D, 0xE11D48, 0xF59E0B],
                previewSide: "left"
            )
        ),
        EdgeMarketplaceItem(
            id: "devspace-roots",
            name: "DevSpace 授权目录",
            subtitle: "粘贴路径到 DevSpace 的允许目录",
            version: "1.0.0",
            author: "EdgeDeck Official",
            icon: "folder.badge.plus",
            category: "workspace",
            tags: ["DevSpace", "授权目录", "工作区", "零TCC"],
            bundledTemplateName: "devspace-roots",
            isOfficial: true,
            showcase: EdgeMarketplaceShowcase(
                badge: "工作区协同 · 目录授权",
                headline: "粘贴项目目录，一键授权并重载本机 DevSpace。",
                story: "无需手动修改 config.jsonc 或重启后台服务，在侧栏粘贴本机项目路径即可自动校验安全边界、写入 DevSpace 允许目录并平滑重载。",
                highlights: [
                    EdgeMarketplaceHighlight(
                        title: "安全路径边界校验",
                        detail: "自动规范化路径并拦截系统根目录、用户主目录及敏感凭据目录，防止越权授权。"
                    ),
                    EdgeMarketplaceHighlight(
                        title: "原子写入 config.jsonc",
                        detail: "通过文件锁串行调用本机 DevSpace 配置接口更新允许目录列表，避免并发写入冲突。"
                    ),
                    EdgeMarketplaceHighlight(
                        title: "一键重载与健康检查",
                        detail: "写入后自动触发 launchd 服务平滑重启并轮询 healthz 端点确认工作台就绪。"
                    ),
                ],
                gradientHexes: [0x0EA5E9, 0x2563EB, 0x4F46E5],
                previewSide: "left"
            )
        ),
        EdgeMarketplaceItem(
            id: "hello-widget",
            name: "Hello Widget",
            subtitle: "40 行免编译 EdgeDeck 扩展起点，可随时让 AI 续写",
            version: "1.0.0",
            author: "EdgeDeck Official",
            icon: "sparkles",
            category: "workspace",
            tags: ["starter", "template", "python"],
            bundledTemplateName: "hello-widget",
            isOfficial: true,
            showcase: EdgeMarketplaceShowcase(
                badge: "30 秒上手 · 入门模板",
                headline: "仅需 40 行脚本，开启你的第一个免编译边缘组件。",
                story: "最纯粹的 EdgeDeck 扩展最小范本：无需安装编译工具链，改一行脚本文字或把想法说给 AI 助手，保存瞬间即可在屏幕边缘热加载生效。",
                highlights: [
                    EdgeMarketplaceHighlight(
                        title: "一眼看懂清单与脚本结构",
                        detail: "用最精简的 manifest.json 与标准输出脚本，清晰示范状态徽章、指标格与列表行写法。"
                    ),
                    EdgeMarketplaceHighlight(
                        title: "完整体验动作按钮闭环",
                        detail: "内置交互演示动作，点击即可感受侧栏按钮调用脚本并实时刷新卡片反馈的全流程。"
                    ),
                    EdgeMarketplaceHighlight(
                        title: "一键交给 Agent 续写改造",
                        detail: "点击「让 Agent 微调」描述你的需求，半分钟就能把它演进为盯端口、看构建或查汇率卡片。"
                    ),
                ],
                gradientHexes: [0x6366F1, 0x8B5CF6, 0xEC4899],
                previewSide: "right"
            )
        ),
    ]

    /// Fetches a remote `https://`-only JSON registry feed (`<= 512 KB`, 10s timeout) with
    /// optional HTTP `If-None-Match` ETag revalidation (returning `.notModified` on HTTP 304).
    public static func fetchRemoteFeedConditional(
        from url: URL,
        ifNoneMatch: String? = nil,
        session: URLSession? = nil
    ) async throws -> EdgeMarketplaceRegistryFeedFetchResult {
        guard url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty else {
            throw EdgeMarketplaceError.insecureFeedURL(url.absoluteString)
        }

        let ownedSession: URLSession?
        let activeSession: URLSession
        if let session {
            ownedSession = nil
            activeSession = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = feedTimeoutSeconds
            config.timeoutIntervalForResource = feedTimeoutSeconds
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            let created = URLSession(configuration: config)
            ownedSession = created
            activeSession = created
        }
        defer { ownedSession?.invalidateAndCancel() }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: feedTimeoutSeconds)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let trimmedETag = ifNoneMatch?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let trimmedETag, !trimmedETag.isEmpty {
            request.setValue(trimmedETag, forHTTPHeaderField: "If-None-Match")
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await activeSession.data(for: request)
        } catch {
            throw EdgeMarketplaceError.feedFetchFailed(error.localizedDescription)
        }

        var responseETag: String?
        if let httpResponse = response as? HTTPURLResponse {
            responseETag = httpResponse.value(forHTTPHeaderField: "ETag")?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if responseETag?.isEmpty == true {
                responseETag = nil
            }
            if httpResponse.statusCode == 304 {
                return .notModified(etag: responseETag ?? trimmedETag)
            }
            guard (200...299).contains(httpResponse.statusCode) else {
                throw EdgeMarketplaceError.feedFetchFailed("HTTP \(httpResponse.statusCode)")
            }
            if httpResponse.expectedContentLength > Int64(maxFeedBytes) {
                throw EdgeMarketplaceError.feedResponseTooLarge(Int(httpResponse.expectedContentLength))
            }
        }
        guard data.count <= maxFeedBytes else {
            throw EdgeMarketplaceError.feedResponseTooLarge(data.count)
        }
        let feed = try decodeRegistryFeedJSON(data)
        return .updated(feed: feed, etag: responseETag)
    }

    /// Fetches a remote `https://`-only JSON registry feed (`<= 512 KB`, 10s timeout) including
    /// v1 envelope metadata (`protocolVersion`, `registryId`, `name`, `publicKey`, `items`).
    public static func fetchRemoteFeed(
        from url: URL,
        session: URLSession? = nil
    ) async throws -> EdgeRegistryFeed {
        switch try await fetchRemoteFeedConditional(from: url, ifNoneMatch: nil, session: session) {
        case let .updated(feed, _):
            return feed
        case .notModified:
            throw EdgeMarketplaceError.feedFetchFailed("HTTP 304")
        }
    }

    /// Fetches a remote `https://`-only JSON marketplace index (`<= 512 KB`, 10s timeout) with
    /// optional HTTP `If-None-Match` ETag revalidation (returning `.notModified` on HTTP 304).
    public static func fetchRemoteIndexConditional(
        from url: URL,
        ifNoneMatch: String? = nil,
        session: URLSession? = nil
    ) async throws -> EdgeMarketplaceFeedFetchResult {
        switch try await fetchRemoteFeedConditional(from: url, ifNoneMatch: ifNoneMatch, session: session) {
        case let .notModified(etag):
            return .notModified(etag: etag)
        case let .updated(feed, etag):
            return .updated(items: feed.items, etag: etag)
        }
    }

    /// Fetches a remote `https://`-only JSON marketplace index (`<= 512 KB`, 10s timeout).
    public static func fetchRemoteIndex(
        from url: URL,
        session: URLSession? = nil
    ) async throws -> [EdgeMarketplaceItem] {
        switch try await fetchRemoteIndexConditional(from: url, ifNoneMatch: nil, session: session) {
        case let .updated(items, _):
            return items
        case .notModified:
            throw EdgeMarketplaceError.feedFetchFailed("HTTP 304")
        }
    }

    /// Computes lowercase hex SHA-256 of in-memory data using CryptoKit.
    public static func sha256Hex(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Computes lowercase hex SHA-256 of a file on disk using streaming CryptoKit hashing.
    public static func sha256Hex(of fileURL: URL) throws -> String {
        let resolvedURL = fileURL.standardizedFileURL
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: resolvedURL)
        } catch {
            throw EdgeMarketplaceError.invalidArchive("cannot read archive for SHA-256: \(error.localizedDescription)")
        }
        defer { try? handle.close() }

        var hasher = SHA256()
        while true {
            let chunk: Data
            do {
                chunk = try handle.read(upToCount: 65_536) ?? Data()
            } catch {
                throw EdgeMarketplaceError.invalidArchive("cannot read archive for SHA-256: \(error.localizedDescription)")
            }
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Verifies a downloaded extension archive's SHA-256 digest (case-insensitive hex).
    /// Throws `EdgeMarketplaceError.checksumMismatch` on mismatch.
    public static func verifyArchiveSHA256(_ archiveURL: URL, expected: String) throws {
        var normalizedExpected = expected
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if normalizedExpected.hasPrefix("sha256:") {
            normalizedExpected = String(normalizedExpected.dropFirst("sha256:".count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let actual = try sha256Hex(of: archiveURL)
        guard !normalizedExpected.isEmpty, actual == normalizedExpected else {
            throw EdgeMarketplaceError.checksumMismatch(expected: normalizedExpected, actual: actual)
        }
    }

    private struct RegistryFeedVersionHeader: Decodable {
        let protocolVersion: Int?
    }

    private struct RegistryFeedEnvelope: Decodable {
        let protocolVersion: Int?
        let schemaVersion: Int?
        let registryId: String?
        let name: String?
        let generatedAt: String?
        let publicKey: String?
        let items: [EdgeMarketplaceItem]?
        let plugins: [EdgeMarketplaceItem]?
    }

    public static func decodeRegistryFeedJSON(_ data: Data) throws -> EdgeRegistryFeed {
        guard data.count <= maxFeedBytes else {
            throw EdgeMarketplaceError.feedResponseTooLarge(data.count)
        }
        let decoder = JSONDecoder()
        let firstNonWhitespace = data.first { byte in
            byte != 0x20 && byte != 0x09 && byte != 0x0A && byte != 0x0D
        }
        if firstNonWhitespace == UInt8(ascii: "[") {
            do {
                let direct = try decoder.decode([EdgeMarketplaceItem].self, from: data)
                return EdgeRegistryFeed(protocolVersion: 1, items: direct)
            } catch let error as EdgeMarketplaceError {
                throw error
            } catch {
                throw EdgeMarketplaceError.invalidFeedFormat(error.localizedDescription)
            }
        }
        do {
            // Validate protocolVersion BEFORE decoding items so future v2 feeds with
            // incompatible item schemas reliably surface `.unsupportedProtocolVersion`.
            if let header = try? decoder.decode(RegistryFeedVersionHeader.self, from: data),
               let proto = header.protocolVersion,
               proto != 1 {
                throw EdgeMarketplaceError.unsupportedProtocolVersion(proto)
            }
            let envelope = try decoder.decode(RegistryFeedEnvelope.self, from: data)
            if let proto = envelope.protocolVersion, proto != 1 {
                throw EdgeMarketplaceError.unsupportedProtocolVersion(proto)
            }
            guard let resolvedItems = envelope.items ?? envelope.plugins else {
                throw EdgeMarketplaceError.invalidFeedFormat("missing 'items' array")
            }
            return EdgeRegistryFeed(
                protocolVersion: envelope.protocolVersion ?? envelope.schemaVersion ?? 1,
                registryId: envelope.registryId,
                name: envelope.name,
                generatedAt: envelope.generatedAt,
                publicKey: envelope.publicKey,
                items: resolvedItems
            )
        } catch let error as EdgeMarketplaceError {
            throw error
        } catch {
            throw EdgeMarketplaceError.invalidFeedFormat(error.localizedDescription)
        }
    }

    public static func decodeFeedJSON(_ data: Data) throws -> [EdgeMarketplaceItem] {
        try decodeRegistryFeedJSON(data).items
    }

    /// Exports an immutable extension directory (`Extensions/<id>/`) using `/usr/bin/ditto -c -k --sequesterRsrc`.
    /// Never touches or bundles `ExtensionConfigs/<id>.json`.
    @discardableResult
    public static func exportExtensionArchive(
        extensionDirectory: URL,
        to archiveURL: URL
    ) throws -> URL {
        let resolvedDir = extensionDirectory.standardizedFileURL
        let manifestURL = try EdgeExtensionPathPolicy.resolve(relativePath: "manifest.json", inside: resolvedDir)
        guard FileManager.default.fileExists(atPath: manifestURL.path) else {
            throw EdgeMarketplaceError.manifestMissingOrInvalid("manifest.json not found in \(resolvedDir.path)")
        }
        let manifestData = try Data(contentsOf: manifestURL)
        let manifest: EdgeExtensionManifest
        do {
            manifest = try JSONDecoder().decode(EdgeExtensionManifest.self, from: manifestData)
            try EdgeExtensionPathPolicy.validate(manifest: manifest, rootURL: resolvedDir)
        } catch {
            throw EdgeMarketplaceError.manifestMissingOrInvalid(error.localizedDescription)
        }
        guard manifest.id == resolvedDir.lastPathComponent else {
            throw EdgeMarketplaceError.manifestMissingOrInvalid("directory name must match manifest id \(manifest.id)")
        }
        try verifyNoEscapingSymlinks(inside: resolvedDir)

        let destination = archiveURL.standardizedFileURL
        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k", "--sequesterRsrc", "--keepParent", resolvedDir.path, destination.path]
        let stderrPipe = Pipe()
        process.standardError = stderrPipe
        process.standardOutput = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            throw EdgeMarketplaceError.io("Unable to launch ditto: \(error.localizedDescription)")
        }
        guard process.terminationStatus == 0 else {
            let errText = String(data: stderrPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw EdgeMarketplaceError.io("ditto export failed (\(process.terminationStatus)): \(errText)")
        }
        return destination
    }

    /// Strictly inspects ZIP Central Directory headers BEFORE extraction.
    /// Rejects `..`, absolute paths, symlinks (`S_IFLNK`), `> 10 MB` uncompressed size, or `> 128` files.
    public static func preflightArchive(at archiveURL: URL) throws -> EdgeArchivePreflightReport {
        let resolvedURL = archiveURL.standardizedFileURL
        let attrs: [FileAttributeKey: Any]
        do {
            attrs = try FileManager.default.attributesOfItem(atPath: resolvedURL.path)
        } catch {
            throw EdgeMarketplaceError.invalidArchive("cannot read archive attributes: \(error.localizedDescription)")
        }
        if let rawSize = attrs[.size] as? UInt64, rawSize > maxArchiveBytes {
            throw EdgeMarketplaceError.archiveTooLarge(rawSize)
        }

        let data: Data
        do {
            data = try Data(contentsOf: resolvedURL)
        } catch {
            throw EdgeMarketplaceError.invalidArchive("cannot read archive: \(error.localizedDescription)")
        }
        guard data.count >= 22 else {
            throw EdgeMarketplaceError.invalidArchive("archive is truncated or not a ZIP file")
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
            throw EdgeMarketplaceError.invalidArchive("ZIP End-of-Central-Directory header not found")
        }

        let entryCount = Int(readUInt16LE(data, at: eocd + 10))
        let centralDirSize = Int(readUInt32LE(data, at: eocd + 12))
        let centralDirOffset = Int(readUInt32LE(data, at: eocd + 16))
        if entryCount == 0xFFFF || centralDirOffset == 0xFFFF_FFFF {
            throw EdgeMarketplaceError.archiveTooLarge(maxArchiveBytes + 1)
        }
        guard centralDirOffset >= 0,
              centralDirSize >= 0,
              centralDirOffset + centralDirSize <= eocd else {
            throw EdgeMarketplaceError.invalidArchive("corrupt ZIP central directory bounds")
        }

        var offset = centralDirOffset
        var entries: [String] = []
        var fileCount = 0
        var totalUncompressed: UInt64 = 0

        for _ in 0..<entryCount {
            guard offset + 46 <= centralDirOffset + centralDirSize else {
                throw EdgeMarketplaceError.invalidArchive("truncated ZIP central directory record")
            }
            guard readUInt32LE(data, at: offset) == 0x0201_4b50 else {
                throw EdgeMarketplaceError.invalidArchive("invalid ZIP central directory signature")
            }
            let uncompressed32 = readUInt32LE(data, at: offset + 24)
            if uncompressed32 == 0xFFFF_FFFF {
                throw EdgeMarketplaceError.archiveTooLarge(UInt64(UInt32.max))
            }
            let nameLen = Int(readUInt16LE(data, at: offset + 28))
            let extraLen = Int(readUInt16LE(data, at: offset + 30))
            let commentLen = Int(readUInt16LE(data, at: offset + 32))
            let externalAttr = readUInt32LE(data, at: offset + 38)
            let nameStart = offset + 46
            let nameEnd = nameStart + nameLen
            guard nameEnd + extraLen + commentLen <= centralDirOffset + centralDirSize else {
                throw EdgeMarketplaceError.invalidArchive("ZIP entry extends past central directory")
            }

            let nameBytes = data[nameStart..<nameEnd]
            guard !nameBytes.contains(0), let entryName = String(data: nameBytes, encoding: .utf8) else {
                throw EdgeMarketplaceError.archivePathTraversal("<non-utf8-or-nul>")
            }

            if entryName.hasPrefix("/") || entryName.hasPrefix("\\") {
                throw EdgeMarketplaceError.archivePathTraversal(entryName)
            }
            let components = entryName.split(whereSeparator: { $0 == "/" || $0 == "\\" })
            if components.contains(where: { $0 == ".." }) {
                throw EdgeMarketplaceError.archivePathTraversal(entryName)
            }

            let unixFileType = (externalAttr >> 16) & 0o170000
            if unixFileType == 0o120000 {
                throw EdgeMarketplaceError.archiveSymlinkRejected(entryName)
            }
            if unixFileType == 0o010000 || unixFileType == 0o020000 || unixFileType == 0o060000 || unixFileType == 0o140000 {
                throw EdgeMarketplaceError.invalidArchive("unsupported special file entry: \(entryName)")
            }

            let (nextTotal, overflow) = totalUncompressed.addingReportingOverflow(UInt64(uncompressed32))
            if overflow || nextTotal > maxArchiveBytes {
                throw EdgeMarketplaceError.archiveTooLarge(overflow ? UInt64.max : nextTotal)
            }
            totalUncompressed = nextTotal

            let isDirEntry = entryName.hasSuffix("/") || unixFileType == 0o040000
            if !isDirEntry {
                fileCount += 1
                if fileCount > maxArchiveFileCount {
                    throw EdgeMarketplaceError.archiveTooManyFiles(fileCount)
                }
            }
            entries.append(entryName)
            offset = nameEnd + extraLen + commentLen
        }

        return EdgeArchivePreflightReport(
            entryPaths: entries,
            fileCount: fileCount,
            totalUncompressedBytes: totalUncompressed
        )
    }

    /// Preflights, optionally verifies SHA-256, extracts to temp staging, validates `manifest.json`,
    /// and atomically installs strictly as UNTRUSTED into `extensionsDirectory/<manifest.id>/`.
    /// When `overwriteExisting == true`, replacement uses same-volume `FileManager.replaceItemAt`
    /// so any error leaves the existing installed extension intact.
    @discardableResult
    public static func importExtensionArchive(
        from archiveURL: URL,
        into extensionsDirectory: URL = EdgeAppPaths.shared.extensionsDirectory,
        overwriteExisting: Bool = false,
        expectedSHA256: String? = nil,
        expectedExtensionID: String? = nil
    ) throws -> EdgeExtensionDescriptor {
        if let expectedSHA256,
           !expectedSHA256.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            try verifyArchiveSHA256(archiveURL, expected: expectedSHA256)
        }
        _ = try preflightArchive(at: archiveURL)

        let manager = FileManager.default
        let stagingDir = manager.temporaryDirectory
            .appendingPathComponent("edgedeck-ext-import-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: stagingDir) }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-x", "-k", archiveURL.standardizedFileURL.path, stagingDir.path]
        let stderrPipe = Pipe()
        process.standardError = stderrPipe
        process.standardOutput = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            throw EdgeMarketplaceError.io("Unable to extract archive: \(error.localizedDescription)")
        }
        guard process.terminationStatus == 0 else {
            let errText = String(data: stderrPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw EdgeMarketplaceError.invalidArchive("ditto extract failed: \(errText)")
        }

        // Remove macOS resource-fork sidecar directory before auditing extracted extension tree.
        let macosxMeta = stagingDir.appendingPathComponent("__MACOSX", isDirectory: true)
        if manager.fileExists(atPath: macosxMeta.path) {
            try? manager.removeItem(at: macosxMeta)
        }

        try verifyExtractedTreeSafe(at: stagingDir)
        let sourceRoot = try locateExtensionRoot(in: stagingDir)
        let manifestURL = sourceRoot.appendingPathComponent("manifest.json", isDirectory: false)
        let manifestData = try Data(contentsOf: manifestURL)
        let manifest: EdgeExtensionManifest
        do {
            manifest = try JSONDecoder().decode(EdgeExtensionManifest.self, from: manifestData)
            try EdgeExtensionPathPolicy.validate(manifest: manifest, rootURL: sourceRoot)
        } catch {
            throw EdgeMarketplaceError.manifestMissingOrInvalid(error.localizedDescription)
        }
        if let expectedExtensionID, manifest.id != expectedExtensionID {
            throw EdgeMarketplaceError.manifestMissingOrInvalid(
                "archive manifest id '\(manifest.id)' does not match expected '\(expectedExtensionID)'"
            )
        }

        let targetDir = try installPreparedExtensionDirectory(
            from: sourceRoot,
            manifestID: manifest.id,
            into: extensionsDirectory,
            overwriteExisting: overwriteExisting
        )
        return EdgeExtensionDescriptor(rootURL: targetDir, manifest: manifest)
    }

    /// Installs a bundled/official template folder into `extensionsDirectory/<id>/` (strictly untrusted).
    /// When `overwriteExisting == true`, replacement uses same-volume `FileManager.replaceItemAt`
    /// so any error leaves the existing installed extension intact.
    @discardableResult
    public static func installBundledTemplate(
        named templateName: String,
        fromSearchRoots searchRoots: [URL],
        into extensionsDirectory: URL = EdgeAppPaths.shared.extensionsDirectory,
        overwriteExisting: Bool = false
    ) throws -> EdgeExtensionDescriptor {
        guard EdgeExtensionManifest.isSafeIdentifier(templateName) else {
            throw EdgeMarketplaceError.templateNotFound(templateName)
        }
        let manager = FileManager.default
        guard let sourceDir = searchRoots
            .map({ $0.appendingPathComponent(templateName, isDirectory: true).standardizedFileURL })
            .first(where: { manager.fileExists(atPath: $0.appendingPathComponent("manifest.json").path) }) else {
            throw EdgeMarketplaceError.templateNotFound(templateName)
        }
        try verifyNoEscapingSymlinks(inside: sourceDir)
        let manifestData = try Data(contentsOf: sourceDir.appendingPathComponent("manifest.json"))
        let manifest: EdgeExtensionManifest
        do {
            manifest = try JSONDecoder().decode(EdgeExtensionManifest.self, from: manifestData)
            try EdgeExtensionPathPolicy.validate(manifest: manifest, rootURL: sourceDir)
        } catch {
            throw EdgeMarketplaceError.manifestMissingOrInvalid(error.localizedDescription)
        }

        let targetDir = try installPreparedExtensionDirectory(
            from: sourceDir,
            manifestID: manifest.id,
            into: extensionsDirectory,
            overwriteExisting: overwriteExisting
        )
        return EdgeExtensionDescriptor(rootURL: targetDir, manifest: manifest)
    }

    /// Prepares a clean staged copy inside a hidden sibling directory on the same volume, then
    /// atomically swaps it into place with `FileManager.replaceItemAt` (or `moveItem` for fresh installs).
    private static func installPreparedExtensionDirectory(
        from sourceRoot: URL,
        manifestID: String,
        into extensionsDirectory: URL,
        overwriteExisting: Bool
    ) throws -> URL {
        let manager = FileManager.default
        let resolvedExtensionsDir = extensionsDirectory.standardizedFileURL
        try manager.createDirectory(at: resolvedExtensionsDir, withIntermediateDirectories: true)
        let targetDir = resolvedExtensionsDir.appendingPathComponent(manifestID, isDirectory: true)
        let targetExists = manager.fileExists(atPath: targetDir.path)
        if targetExists && !overwriteExisting {
            throw EdgeMarketplaceError.io("Extension already exists: \(manifestID)")
        }

        let siblingStageParent = resolvedExtensionsDir
            .appendingPathComponent(".edgedeck-stage-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: siblingStageParent, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: siblingStageParent) }

        let stagedCopy = siblingStageParent.appendingPathComponent(manifestID, isDirectory: true)
        try manager.copyItem(at: sourceRoot, to: stagedCopy)
        _ = EdgeExtensionTrustStore.purgePythonBytecodeCaches(in: stagedCopy)

        if targetExists {
            _ = try manager.replaceItemAt(
                targetDir,
                withItemAt: stagedCopy,
                backupItemName: nil,
                options: []
            )
        } else {
            try manager.moveItem(at: stagedCopy, to: targetDir)
        }
        return targetDir
    }

    /// 1-click safe uninstall for an installed extension (`Extensions/<id>/`), with strict path-traversal
    /// containment, optional config cleanup (`ExtensionConfigs/<id>.json`), and trust revocation.
    public static func uninstallExtension(
        id: String,
        extensionsDirectory: URL = EdgeAppPaths.shared.extensionsDirectory,
        extensionConfigsDirectory: URL? = EdgeAppPaths.shared.extensionConfigsDirectory,
        trustStore: EdgeExtensionTrustStore? = nil,
        removeConfig: Bool = false
    ) throws {
        guard EdgeExtensionManifest.isSafeIdentifier(id),
              !id.contains(".."),
              !id.contains("/"),
              !id.contains("\\") else {
            throw EdgeMarketplaceError.archivePathTraversal(id)
        }

        let manager = FileManager.default
        let resolvedBase = extensionsDirectory.standardizedFileURL.resolvingSymlinksInPath()
        let basePrefix = resolvedBase.path.hasSuffix("/") ? resolvedBase.path : (resolvedBase.path + "/")
        let lexicalTarget = resolvedBase.appendingPathComponent(id, isDirectory: true).standardizedFileURL

        guard lexicalTarget.path.hasPrefix(basePrefix),
              lexicalTarget.deletingLastPathComponent().path == resolvedBase.path else {
            throw EdgeMarketplaceError.archivePathTraversal(id)
        }

        var st = stat()
        guard Darwin.lstat(lexicalTarget.path, &st) == 0 else {
            throw EdgeExtensionError.extensionNotFound(id)
        }
        if (st.st_mode & S_IFMT) == S_IFLNK {
            throw EdgeMarketplaceError.archivePathTraversal(id)
        }
        let resolvedTarget = lexicalTarget.resolvingSymlinksInPath()
        guard resolvedTarget.path.hasPrefix(basePrefix),
              resolvedTarget.path != resolvedBase.path else {
            throw EdgeMarketplaceError.archivePathTraversal(id)
        }

        do {
            try manager.removeItem(at: lexicalTarget)
        } catch {
            throw EdgeMarketplaceError.io("Unable to uninstall extension \(id): \(error.localizedDescription)")
        }

        if removeConfig, let configsDirectory = extensionConfigsDirectory {
            let resolvedConfigs = configsDirectory.standardizedFileURL.resolvingSymlinksInPath()
            let configPrefix = resolvedConfigs.path.hasSuffix("/") ? resolvedConfigs.path : (resolvedConfigs.path + "/")
            let configURL = resolvedConfigs.appendingPathComponent("\(id).json", isDirectory: false).standardizedFileURL

            guard configURL.path.hasPrefix(configPrefix),
                  configURL.deletingLastPathComponent().path == resolvedConfigs.path else {
                throw EdgeMarketplaceError.archivePathTraversal("\(id).json")
            }

            var cfgStat = stat()
            if Darwin.lstat(configURL.path, &cfgStat) == 0 {
                if (cfgStat.st_mode & S_IFMT) == S_IFLNK {
                    throw EdgeMarketplaceError.archivePathTraversal("\(id).json")
                }
                let resolvedConfig = configURL.resolvingSymlinksInPath()
                guard resolvedConfig.path.hasPrefix(configPrefix) else {
                    throw EdgeMarketplaceError.archivePathTraversal("\(id).json")
                }
                do {
                    try manager.removeItem(at: configURL)
                } catch {
                    throw EdgeMarketplaceError.io("Unable to remove config for \(id): \(error.localizedDescription)")
                }
            }
        }

        if let trustStore {
            try trustStore.revoke(extensionID: id)
        }
    }

    static func locateExtensionRoot(in stagingDir: URL) throws -> URL {
        let manager = FileManager.default
        let directManifest = stagingDir.appendingPathComponent("manifest.json")
        if manager.fileExists(atPath: directManifest.path) {
            return stagingDir
        }
        let children = try manager.contentsOfDirectory(
            at: stagingDir,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        )
        let directories = children.filter { url in
            let vals = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            return vals?.isDirectory == true && vals?.isSymbolicLink != true
        }
        if directories.count == 1,
           manager.fileExists(atPath: directories[0].appendingPathComponent("manifest.json").path) {
            return directories[0]
        }
        throw EdgeMarketplaceError.manifestMissingOrInvalid("archive must contain a single root manifest.json")
    }

    static func verifyExtractedTreeSafe(at rootURL: URL) throws {
        let manager = FileManager.default
        guard let enumerator = manager.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey],
            options: []
        ) else {
            throw EdgeMarketplaceError.invalidArchive("unable to inspect extracted staging tree")
        }
        var totalBytes: UInt64 = 0
        var fileCount = 0
        while let next = enumerator.nextObject() as? URL {
            let vals = try next.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            if vals.isSymbolicLink == true {
                throw EdgeMarketplaceError.archiveSymlinkRejected(next.lastPathComponent)
            }
            if vals.isRegularFile == true {
                fileCount += 1
                if fileCount > maxArchiveFileCount {
                    throw EdgeMarketplaceError.archiveTooManyFiles(fileCount)
                }
                let size = UInt64(max(0, vals.fileSize ?? 0))
                let (nextTotal, overflow) = totalBytes.addingReportingOverflow(size)
                if overflow || nextTotal > maxArchiveBytes {
                    throw EdgeMarketplaceError.archiveTooLarge(overflow ? UInt64.max : nextTotal)
                }
                totalBytes = nextTotal
            }
        }
    }

    private static func verifyNoEscapingSymlinks(inside rootURL: URL) throws {
        let resolvedRoot = rootURL.standardizedFileURL.resolvingSymlinksInPath()
        let prefix = resolvedRoot.path.hasSuffix("/") ? resolvedRoot.path : (resolvedRoot.path + "/")
        guard let enumerator = FileManager.default.enumerator(
            at: resolvedRoot,
            includingPropertiesForKeys: [.isSymbolicLinkKey],
            options: []
        ) else { return }
        while let next = enumerator.nextObject() as? URL {
            let vals = try? next.resourceValues(forKeys: [.isSymbolicLinkKey])
            if vals?.isSymbolicLink == true {
                let rel = next.path.hasPrefix(prefix) ? String(next.path.dropFirst(prefix.count)) : next.lastPathComponent
                do {
                    _ = try EdgeExtensionPathPolicy.resolve(relativePath: rel, inside: resolvedRoot)
                } catch {
                    throw EdgeMarketplaceError.archiveSymlinkRejected(rel)
                }
            }
        }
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
