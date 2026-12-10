import Combine
import CoreGraphics
import Darwin
import Foundation

/// Supported item categories that can be pinned onto EdgeDeck's Workspace & Dock Deck.
public enum EdgePinnedItemKind: String, CaseIterable, Codable, Identifiable, Sendable {
    case webURL
    case localHTML
    case application
    case cliAgent
    case fileLink
    case folderLink
    case textSnippet

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .webURL: return "网页工作台"
        case .localHTML: return "本地 HTML"
        case .application: return "应用程序"
        case .cliAgent: return "终端 CLI"
        case .fileLink: return "文件软链"
        case .folderLink: return "文件夹软链"
        case .textSnippet: return "常用文本"
        }
    }

    public var shortBadge: String {
        switch self {
        case .webURL: return "Web"
        case .localHTML: return "HTML"
        case .application: return "App"
        case .cliAgent: return "CLI"
        case .fileLink: return "软链"
        case .folderLink: return "目录"
        case .textSnippet: return "文本"
        }
    }

    public var defaultSymbolName: String {
        switch self {
        case .webURL: return "globe"
        case .localHTML: return "doc.richtext"
        case .application: return "app.dashed"
        case .cliAgent: return "terminal"
        case .fileLink: return "doc"
        case .folderLink: return "folder"
        case .textSnippet: return "doc.on.clipboard"
        }
    }

    public var isEmbeddedWorkbench: Bool {
        self == .webURL || self == .localHTML
    }

    public var usesManagedSymlink: Bool {
        self == .fileLink || self == .folderLink
    }
}

/// Visual layout modes for pinned Workspace & Dock items.
public enum EdgePinnedLayoutMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case list
    case grid

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .list: return "列表"
        case .grid: return "网格"
        }
    }

    public var symbolName: String {
        switch self {
        case .list: return "list.bullet"
        case .grid: return "square.grid.3x3"
        }
    }
}

/// Sort modes for pinned Workspace & Dock items.
public enum EdgePinnedSortMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case frequency
    case manual

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .frequency: return "按复制频率"
        case .manual: return "手动顺序"
        }
    }

    public var symbolName: String {
        switch self {
        case .frequency: return "flame"
        case .manual: return "line.3.horizontal"
        }
    }
}

/// Detected creator / media material platform for pinned web URLs.
public enum EdgeMediaMaterialPlatform: String, CaseIterable, Equatable, Codable, Identifiable, Sendable {
    case bilibili
    case wechatChannels
    case wechatArticle
    case youtube
    case xiaohongshu
    case douyin

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .bilibili: return "B 站"
        case .wechatChannels: return "微信视频号"
        case .wechatArticle: return "微信公众号"
        case .youtube: return "YouTube"
        case .xiaohongshu: return "小红书"
        case .douyin: return "抖音"
        }
    }

    public var supportsDirectDownload: Bool {
        switch self {
        case .bilibili, .youtube:
            return true
        case .wechatChannels, .wechatArticle, .xiaohongshu, .douyin:
            return false
        }
    }

    public var prefersWindowRecording: Bool {
        switch self {
        case .wechatChannels, .wechatArticle:
            return true
        case .bilibili, .youtube, .xiaohongshu, .douyin:
            return false
        }
    }

    public static func detect(urlString: String) -> EdgeMediaMaterialPlatform? {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let rawHost = url.host else {
            return nil
        }
        return detect(host: rawHost)
    }

    public static func detect(host rawHost: String) -> EdgeMediaMaterialPlatform? {
        let host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !host.isEmpty else { return nil }

        if hostMatches(host, domain: "bilibili.com") || hostMatches(host, domain: "b23.tv") {
            return .bilibili
        }
        if hostMatches(host, domain: "channels.weixin.qq.com") || hostMatches(host, domain: "finder.video.qq.com") {
            return .wechatChannels
        }
        if hostMatches(host, domain: "mp.weixin.qq.com") {
            return .wechatArticle
        }
        if hostMatches(host, domain: "youtube.com") || hostMatches(host, domain: "youtu.be") {
            return .youtube
        }
        if hostMatches(host, domain: "xiaohongshu.com") || hostMatches(host, domain: "xhslink.com") {
            return .xiaohongshu
        }
        if hostMatches(host, domain: "douyin.com") {
            return .douyin
        }
        return nil
    }

    private static func hostMatches(_ host: String, domain: String) -> Bool {
        host == domain || host.hasSuffix("." + domain)
    }
}

/// Logical presentation groups for the Workspace & Dock rail.
public enum EdgePinnedGroup: String, CaseIterable, Identifiable, Sendable {
    case aiAgents
    case cliAgents
    case mediaMaterials
    case webWorkbenches
    case apps
    case files
    case snippets

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .aiAgents: return "AI 智能体"
        case .cliAgents: return "AI 终端 CLI"
        case .mediaMaterials: return "自媒体素材"
        case .webWorkbenches: return "工作台"
        case .apps: return "常用应用"
        case .files: return "文件软链"
        case .snippets: return "常用文本"
        }
    }

    public var symbolName: String {
        switch self {
        case .aiAgents: return "sparkles"
        case .cliAgents: return "terminal.fill"
        case .mediaMaterials: return "play.rectangle.on.rectangle"
        case .webWorkbenches: return "globe"
        case .apps: return "square.grid.2x2"
        case .files: return "folder"
        case .snippets: return "doc.on.clipboard"
        }
    }

    public static func classify(_ item: EdgePinnedItem) -> EdgePinnedGroup {
        if let rawTag = item.groupTag?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !rawTag.isEmpty {
            switch rawTag {
            case "ai-agent", "aiagents", "ai":
                return .aiAgents
            case "cli-agent", "cliagents", "cli":
                return .cliAgents
            case "media", "mediamaterials", "media-materials":
                return .mediaMaterials
            case "web", "webworkbenches":
                return .webWorkbenches
            case "app", "apps":
                return .apps
            case "file", "files":
                return .files
            case "snippet", "snippets", "text":
                return .snippets
            default:
                break
            }
        }

        switch item.kind {
        case .webURL:
            if EdgeMediaMaterialPlatform.detect(urlString: item.target) != nil {
                return .mediaMaterials
            }
            return .webWorkbenches
        case .localHTML:
            return .webWorkbenches
        case .application:
            if EdgeLocalDiscovery.isAIAgentApp(name: item.title, bundleIdentifier: nil, path: item.target) {
                return .aiAgents
            }
            return .apps
        case .cliAgent:
            return .cliAgents
        case .fileLink, .folderLink:
            return .files
        case .textSnippet:
            return .snippets
        }
    }
}

/// Filter pills used in the Workspace & Dock rail.
public enum EdgePinnedFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case web
    case apps
    case files

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .all: return "全部"
        case .web: return "工作台"
        case .apps: return "应用"
        case .files: return "文件"
        }
    }

    public func matches(_ kind: EdgePinnedItemKind) -> Bool {
        switch self {
        case .all:
            return true
        case .web:
            return kind == .webURL || kind == .localHTML
        case .apps:
            return kind == .application || kind == .cliAgent
        case .files:
            return kind == .fileLink || kind == .folderLink
        }
    }

    public func matches(_ item: EdgePinnedItem) -> Bool {
        switch self {
        case .all:
            return true
        case .web:
            if let tag = item.groupTag?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               !tag.isEmpty {
                return item.resolvedGroup == .webWorkbenches || item.resolvedGroup == .mediaMaterials
            }
            return matches(item.kind)
        case .apps:
            return matches(item.kind)
        case .files:
            if let tag = item.groupTag?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               !tag.isEmpty {
                return item.resolvedGroup == .files
            }
            return matches(item.kind)
        }
    }
}

/// Provenance metadata recorded when an AI agent or CLI tool hands off a deliverable to EdgeDeck.
public struct EdgePinnedHandoffMetadata: Codable, Equatable, Sendable {
    public var sourceAgent: String
    public var sessionID: String?
    public var projectName: String?
    public var projectPath: String?
    public var handedOffAt: Date
    public var summaryNote: String?

    public init(
        sourceAgent: String,
        sessionID: String? = nil,
        projectName: String? = nil,
        projectPath: String? = nil,
        handedOffAt: Date = Date(),
        summaryNote: String? = nil
    ) {
        self.sourceAgent = sourceAgent
        self.sessionID = sessionID
        self.projectName = projectName
        self.projectPath = projectPath
        self.handedOffAt = handedOffAt
        self.summaryNote = summaryNote
    }
}

/// Persisted record representing a pinned Web Workbench, Local HTML page, macOS Application, managed File/Folder Symlink, or Text Snippet.
public struct EdgePinnedItem: Identifiable, Codable, Equatable, Sendable {
    public static let preferredWidthRange: ClosedRange<CGFloat> = 420...1200
    public static let defaultPreferredWidth: CGFloat = 780

    public let id: UUID
    public var kind: EdgePinnedItemKind
    public var title: String
    /// Canonical URL string (`.webURL`), canonical absolute file path (`.localHTML`, `.application`, `.fileLink`, `.folderLink`), or snippet text (`.textSnippet`).
    public var target: String
    /// For `.localHTML` ONLY: parent directory path granted read-only access to WKWebView.
    public var readAccessDirectory: String?
    /// For `.fileLink` / `.folderLink`: managed symlink inside `PinnedLinks/` pointing to `target` (never copies original file).
    public var managedSymlinkPath: String?
    public var iconSymbol: String?
    public var faviconURLString: String?
    public var customIconPath: String?
    public var side: EdgeDockSide
    public var preferredWidth: CGFloat
    public let createdAt: Date
    public var lastOpenedAt: Date?
    public var copyCount: Int
    public var lastCopiedAt: Date?
    public var groupTag: String?
    public var handoff: EdgePinnedHandoffMetadata?
    public var launchCommand: String?
    public var launchWorkingDirectory: String?
    public var workflowCommand: String?
    public var workflowPlaceholder: String?

    public init(
        id: UUID = UUID(),
        kind: EdgePinnedItemKind,
        title: String,
        target: String,
        readAccessDirectory: String? = nil,
        managedSymlinkPath: String? = nil,
        iconSymbol: String? = nil,
        faviconURLString: String? = nil,
        customIconPath: String? = nil,
        side: EdgeDockSide = .left,
        preferredWidth: CGFloat = EdgePinnedItem.defaultPreferredWidth,
        createdAt: Date = Date(),
        lastOpenedAt: Date? = nil,
        copyCount: Int = 0,
        lastCopiedAt: Date? = nil,
        groupTag: String? = nil,
        handoff: EdgePinnedHandoffMetadata? = nil,
        launchCommand: String? = nil,
        launchWorkingDirectory: String? = nil,
        workflowCommand: String? = nil,
        workflowPlaceholder: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.target = target
        self.readAccessDirectory = kind == .localHTML ? readAccessDirectory : nil
        self.managedSymlinkPath = kind.usesManagedSymlink ? managedSymlinkPath : nil
        self.iconSymbol = iconSymbol
        self.faviconURLString = faviconURLString
        self.customIconPath = Self.sanitizeCustomIconPath(customIconPath)
        self.side = side
        self.preferredWidth = Self.clampPreferredWidth(preferredWidth)
        self.createdAt = createdAt
        self.lastOpenedAt = lastOpenedAt
        self.copyCount = max(0, copyCount)
        self.lastCopiedAt = lastCopiedAt
        let normalizedTag = groupTag?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.groupTag = (normalizedTag?.isEmpty == false) ? normalizedTag : nil
        self.handoff = handoff
        let normalizedCmd = launchCommand?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.launchCommand = (normalizedCmd?.isEmpty == false) ? normalizedCmd : nil
        let normalizedDir = launchWorkingDirectory?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.launchWorkingDirectory = (normalizedDir?.isEmpty == false) ? normalizedDir : nil
        let normalizedWorkflow = workflowCommand?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.workflowCommand = (normalizedWorkflow?.isEmpty == false) ? normalizedWorkflow : nil
        let normalizedPlaceholder = workflowPlaceholder?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.workflowPlaceholder = (normalizedPlaceholder?.isEmpty == false) ? normalizedPlaceholder : nil
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case kind
        case title
        case target
        case readAccessDirectory
        case managedSymlinkPath
        case iconSymbol
        case faviconURLString
        case customIconPath
        case side
        case preferredWidth
        case createdAt
        case lastOpenedAt
        case copyCount
        case lastCopiedAt
        case groupTag
        case handoff
        case launchCommand
        case launchWorkingDirectory
        case workflowCommand
        case workflowPlaceholder
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedID = try container.decode(UUID.self, forKey: .id)
        let decodedKind = try container.decode(EdgePinnedItemKind.self, forKey: .kind)
        let decodedTitle = try container.decode(String.self, forKey: .title)
        let decodedTarget = try container.decode(String.self, forKey: .target)
        let decodedReadAccess = try container.decodeIfPresent(String.self, forKey: .readAccessDirectory)
        let decodedSymlink = try container.decodeIfPresent(String.self, forKey: .managedSymlinkPath)
        let decodedIcon = try container.decodeIfPresent(String.self, forKey: .iconSymbol)
        let decodedFavicon = try container.decodeIfPresent(String.self, forKey: .faviconURLString)
        let decodedCustomIconPath = try container.decodeIfPresent(String.self, forKey: .customIconPath)
        let decodedSide = try container.decodeIfPresent(EdgeDockSide.self, forKey: .side) ?? .left
        let decodedWidth = try container.decodeIfPresent(CGFloat.self, forKey: .preferredWidth) ?? Self.defaultPreferredWidth
        let decodedCreatedAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        let decodedLastOpenedAt = try container.decodeIfPresent(Date.self, forKey: .lastOpenedAt)
        let decodedCopyCount = try container.decodeIfPresent(Int.self, forKey: .copyCount) ?? 0
        let decodedLastCopiedAt = try container.decodeIfPresent(Date.self, forKey: .lastCopiedAt)
        let decodedGroupTag = try container.decodeIfPresent(String.self, forKey: .groupTag)
        let decodedHandoff = try container.decodeIfPresent(EdgePinnedHandoffMetadata.self, forKey: .handoff)
        let decodedLaunchCommand = try container.decodeIfPresent(String.self, forKey: .launchCommand)
        let decodedLaunchDir = try container.decodeIfPresent(String.self, forKey: .launchWorkingDirectory)
        let decodedWorkflowCommand = try container.decodeIfPresent(String.self, forKey: .workflowCommand)
        let decodedWorkflowPlaceholder = try container.decodeIfPresent(String.self, forKey: .workflowPlaceholder)

        self.init(
            id: decodedID,
            kind: decodedKind,
            title: decodedTitle,
            target: decodedTarget,
            readAccessDirectory: decodedReadAccess,
            managedSymlinkPath: decodedSymlink,
            iconSymbol: decodedIcon,
            faviconURLString: decodedFavicon,
            customIconPath: decodedCustomIconPath,
            side: decodedSide,
            preferredWidth: decodedWidth,
            createdAt: decodedCreatedAt,
            lastOpenedAt: decodedLastOpenedAt,
            copyCount: decodedCopyCount,
            lastCopiedAt: decodedLastCopiedAt,
            groupTag: decodedGroupTag,
            handoff: decodedHandoff,
            launchCommand: decodedLaunchCommand,
            launchWorkingDirectory: decodedLaunchDir,
            workflowCommand: decodedWorkflowCommand,
            workflowPlaceholder: decodedWorkflowPlaceholder
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(kind, forKey: .kind)
        try container.encode(title, forKey: .title)
        try container.encode(target, forKey: .target)
        try container.encodeIfPresent(readAccessDirectory, forKey: .readAccessDirectory)
        try container.encodeIfPresent(managedSymlinkPath, forKey: .managedSymlinkPath)
        try container.encodeIfPresent(iconSymbol, forKey: .iconSymbol)
        try container.encodeIfPresent(faviconURLString, forKey: .faviconURLString)
        try container.encodeIfPresent(customIconPath, forKey: .customIconPath)
        try container.encode(side, forKey: .side)
        try container.encode(preferredWidth, forKey: .preferredWidth)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encodeIfPresent(lastOpenedAt, forKey: .lastOpenedAt)
        try container.encode(copyCount, forKey: .copyCount)
        try container.encodeIfPresent(lastCopiedAt, forKey: .lastCopiedAt)
        try container.encodeIfPresent(groupTag, forKey: .groupTag)
        try container.encodeIfPresent(handoff, forKey: .handoff)
        try container.encodeIfPresent(launchCommand, forKey: .launchCommand)
        try container.encodeIfPresent(launchWorkingDirectory, forKey: .launchWorkingDirectory)
        try container.encodeIfPresent(workflowCommand, forKey: .workflowCommand)
        try container.encodeIfPresent(workflowPlaceholder, forKey: .workflowPlaceholder)
    }

    public var copyPayload: String {
        target
    }

    public var resolvedGroup: EdgePinnedGroup {
        EdgePinnedGroup.classify(self)
    }

    public var mediaPlatform: EdgeMediaMaterialPlatform? {
        guard kind == .webURL else { return nil }
        return EdgeMediaMaterialPlatform.detect(urlString: target)
    }

    /// Recognizes built-in web downloader pages that pair cleanly with the local zero-cert `wx-fetch` workflow.
    public var isBuiltInWeChatDownloaderSite: Bool {
        guard kind == .webURL, let host = targetURL?.host?.lowercased() else { return false }
        return host == "changfengbox.top" || host.hasSuffix(".changfengbox.top")
    }

    public var effectiveWorkflowCommand: String? {
        guard kind == .webURL else { return nil }
        if let cmd = workflowCommand, !cmd.isEmpty {
            return cmd
        }
        if isBuiltInWeChatDownloaderSite {
            let localBin = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".local/bin/wx-fetch", isDirectory: false)
                .path
            return FileManager.default.isExecutableFile(atPath: localBin)
                ? "\(localBin) auto"
                : "wx-fetch auto"
        }
        return nil
    }

    public var effectiveWorkflowPlaceholder: String {
        if let ph = workflowPlaceholder, !ph.isEmpty {
            return ph
        }
        return "粘贴 https://weixin.qq.com/sph/... 或公众号链接"
    }

    public var targetURL: URL? {
        switch kind {
        case .webURL:
            return URL(string: target)
        case .localHTML, .application, .cliAgent, .fileLink, .folderLink:
            return URL(fileURLWithPath: target)
        case .textSnippet:
            return nil
        }
    }

    public var readAccessDirectoryURL: URL? {
        readAccessDirectory.map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    public var managedSymlinkURL: URL? {
        managedSymlinkPath.map { URL(fileURLWithPath: $0) }
    }

    public var subtitleText: String {
        switch kind {
        case .webURL:
            guard let url = URL(string: target), let host = url.host else { return target }
            let portPart = url.port.map { ":\($0)" } ?? ""
            let path = url.path == "/" ? "" : url.path
            return "\(host)\(portPart)\(path)"
        case .localHTML, .application, .cliAgent, .fileLink, .folderLink:
            return (target as NSString).abbreviatingWithTildeInPath
        case .textSnippet:
            let collapsed = target
                .components(separatedBy: .whitespacesAndNewlines)
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            if collapsed.count <= 90 {
                return collapsed
            }
            return String(collapsed.prefix(89)) + "…"
        }
    }

    public static func clampPreferredWidth(_ width: CGFloat) -> CGFloat {
        guard width.isFinite else { return defaultPreferredWidth }
        return min(max(width, preferredWidthRange.lowerBound), preferredWidthRange.upperBound)
    }

    public static func sanitizeCustomIconPath(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            return nil
        }
        return trimmed
    }
}

public enum EdgePinError: Error, Equatable, LocalizedError, Sendable {
    case invalidURL(String)
    case disallowedURLScheme(String)
    case insecureRemoteHTTP(String)
    case fileNotFound(String)
    case malformedWebloc(String)
    case symlinkCreationFailed(String)
    case persistenceFailed(String)
    case invalidRoute(String)

    public var errorDescription: String? {
        switch self {
        case let .invalidURL(raw): return "Invalid URL: \(raw)"
        case let .disallowedURLScheme(scheme): return "Disallowed URL scheme: \(scheme)"
        case let .insecureRemoteHTTP(host): return "Plain HTTP is restricted to localhost/LAN hosts: \(host)"
        case let .fileNotFound(path): return "Target file or folder does not exist: \(path)"
        case let .malformedWebloc(path): return "Unable to extract URL from .webloc file: \(path)"
        case let .symlinkCreationFailed(msg): return "Unable to create managed symlink: \(msg)"
        case let .persistenceFailed(msg): return "Unable to persist pinned items: \(msg)"
        case let .invalidRoute(raw): return "Invalid EdgeDeck dock/workbench route: \(raw)"
        }
    }
}

public struct EdgeResolvedPinInput: Equatable, Sendable {
    public let kind: EdgePinnedItemKind
    public let title: String
    public let target: String
    public let readAccessDirectory: String?
    public let iconSymbol: String?
    public let faviconURLString: String?

    public init(
        kind: EdgePinnedItemKind,
        title: String,
        target: String,
        readAccessDirectory: String? = nil,
        iconSymbol: String? = nil,
        faviconURLString: String? = nil
    ) {
        self.kind = kind
        self.title = title
        self.target = target
        self.readAccessDirectory = readAccessDirectory
        self.iconSymbol = iconSymbol
        self.faviconURLString = faviconURLString
    }
}

/// Deterministic input resolver converting URLs, `.webloc` plists, `.html` files/dirs, `.app` bundles,
/// and arbitrary files/folders into validated `EdgeResolvedPinInput` values.
public struct EdgePinInputResolver: Sendable {
    public init() {}

    public static func isAllowedWebURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              let host = url.host,
              !host.isEmpty else {
            return false
        }
        switch scheme {
        case "https":
            return true
        case "http":
            return isLocalOrPrivateLANHost(host)
        default:
            return false
        }
    }

    public static func isLocalOrPrivateLANHost(_ rawHost: String) -> Bool {
        var host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if host.hasPrefix("[") && host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        guard !host.isEmpty else { return false }

        if host == "localhost"
            || host == "::1"
            || host == "0:0:0:0:0:0:0:1"
            || host.hasSuffix(".localhost")
            || host.hasSuffix(".local") {
            return true
        }

        // Strict 4-octet decimal IPv4 check so crafted hostnames like "10.evil.com" are rejected.
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        var octets: [UInt8] = []
        octets.reserveCapacity(4)
        for part in parts {
            guard !part.isEmpty,
                  part.unicodeScalars.allSatisfy({ $0.value >= 48 && $0.value <= 57 }),
                  let value = UInt8(part) else {
                return false
            }
            octets.append(value)
        }

        switch octets[0] {
        case 127, 10, 100:
            return true
        case 192:
            return octets[1] == 168
        case 172:
            return (16...31).contains(octets[1])
        default:
            return false
        }
    }

    public static func parseWeblocURL(at fileURL: URL) throws -> URL {
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            throw EdgePinError.malformedWebloc(fileURL.path)
        }
        let plist: Any
        do {
            plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        } catch {
            throw EdgePinError.malformedWebloc(fileURL.path)
        }
        guard let dict = plist as? [String: Any],
              let raw = (dict["URL"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              let url = URL(string: raw) else {
            throw EdgePinError.malformedWebloc(fileURL.path)
        }
        return url
    }

    public static func resolve(urlString: String, title: String? = nil) throws -> EdgeResolvedPinInput {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              let url = URL(string: trimmed) else {
            throw EdgePinError.invalidURL(urlString)
        }

        guard let scheme = url.scheme?.lowercased() else {
            throw EdgePinError.invalidURL(urlString)
        }

        switch scheme {
        case "https":
            guard let host = url.host, !host.isEmpty else {
                throw EdgePinError.invalidURL(urlString)
            }
        case "http":
            guard let host = url.host, !host.isEmpty else {
                throw EdgePinError.invalidURL(urlString)
            }
            guard isLocalOrPrivateLANHost(host) else {
                throw EdgePinError.insecureRemoteHTTP(host)
            }
        default:
            throw EdgePinError.disallowedURLScheme(scheme)
        }

        let host = url.host ?? trimmed
        let formattedHost = (host.contains(":") && !host.hasPrefix("[")) ? "[\(host)]" : host
        let portSuffix = url.port.map { ":\($0)" } ?? ""
        let defaultTitle = "\(formattedHost)\(portSuffix)"
        let resolvedTitle = cleanTitle(title) ?? defaultTitle

        var faviconComponents = URLComponents()
        faviconComponents.scheme = scheme
        faviconComponents.host = formattedHost
        faviconComponents.port = url.port
        faviconComponents.path = "/favicon.ico"

        return EdgeResolvedPinInput(
            kind: .webURL,
            title: resolvedTitle,
            target: url.absoluteString,
            readAccessDirectory: nil,
            iconSymbol: EdgePinnedItemKind.webURL.defaultSymbolName,
            faviconURLString: faviconComponents.url?.absoluteString
        )
    }

    public static func resolve(
        fileURL: URL,
        title: String? = nil,
        preferFolderLink: Bool = false,
        preferFileLink: Bool = false
    ) throws -> EdgeResolvedPinInput {
        guard fileURL.isFileURL else {
            return try resolve(urlString: fileURL.absoluteString, title: title)
        }

        let standardized = fileURL.standardizedFileURL
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: standardized.path, isDirectory: &isDir) else {
            throw EdgePinError.fileNotFound(standardized.path)
        }

        let canonical = standardized.resolvingSymlinksInPath()
        let ext = canonical.pathExtension.lowercased()

        if !preferFileLink && !isDir.boolValue && ext == "webloc" {
            let extracted = try parseWeblocURL(at: canonical)
            let fallbackTitle = cleanTitle(title)
                ?? cleanTitle(standardized.deletingPathExtension().lastPathComponent)
            return try resolve(urlString: extracted.absoluteString, title: fallbackTitle)
        }

        if isDir.boolValue && ext == "app" {
            let resolvedTitle = cleanTitle(title)
                ?? cleanTitle(standardized.deletingPathExtension().lastPathComponent)
                ?? canonical.lastPathComponent
            return EdgeResolvedPinInput(
                kind: .application,
                title: resolvedTitle,
                target: canonical.path,
                readAccessDirectory: nil,
                iconSymbol: EdgePinnedItemKind.application.defaultSymbolName,
                faviconURLString: nil
            )
        }

        if !preferFileLink && !isDir.boolValue && (ext == "html" || ext == "htm") {
            let resolvedTitle = cleanTitle(title)
                ?? cleanTitle(canonical.deletingPathExtension().lastPathComponent)
                ?? canonical.lastPathComponent
            return EdgeResolvedPinInput(
                kind: .localHTML,
                title: resolvedTitle,
                target: canonical.path,
                readAccessDirectory: canonical.deletingLastPathComponent().path,
                iconSymbol: EdgePinnedItemKind.localHTML.defaultSymbolName,
                faviconURLString: nil
            )
        }

        if isDir.boolValue {
            if !preferFolderLink && !preferFileLink {
                for entryName in ["index.html", "index.htm"] {
                    let candidate = canonical.appendingPathComponent(entryName, isDirectory: false)
                    var entryIsDir: ObjCBool = false
                    if FileManager.default.fileExists(atPath: candidate.path, isDirectory: &entryIsDir),
                       !entryIsDir.boolValue {
                        let resolvedEntry = candidate.resolvingSymlinksInPath()
                        // Only treat index.html as localHTML if it remains inside the directory.
                        if resolvedEntry.path.hasPrefix(canonical.path + "/") {
                            let resolvedTitle = cleanTitle(title) ?? canonical.lastPathComponent
                            return EdgeResolvedPinInput(
                                kind: .localHTML,
                                title: resolvedTitle,
                                target: resolvedEntry.path,
                                readAccessDirectory: canonical.path,
                                iconSymbol: EdgePinnedItemKind.localHTML.defaultSymbolName,
                                faviconURLString: nil
                            )
                        }
                    }
                }
            }

            let resolvedTitle = cleanTitle(title) ?? canonical.lastPathComponent
            return EdgeResolvedPinInput(
                kind: .folderLink,
                title: resolvedTitle,
                target: canonical.path,
                readAccessDirectory: nil,
                iconSymbol: EdgePinnedItemKind.folderLink.defaultSymbolName,
                faviconURLString: nil
            )
        }

        let resolvedTitle = cleanTitle(title) ?? canonical.lastPathComponent
        return EdgeResolvedPinInput(
            kind: .fileLink,
            title: resolvedTitle,
            target: canonical.path,
            readAccessDirectory: nil,
            iconSymbol: EdgePinnedItemKind.fileLink.defaultSymbolName,
            faviconURLString: nil
        )
    }

    public static func resolve(
        droppedString: String,
        title: String? = nil,
        preferFolderLink: Bool = false,
        preferFileLink: Bool = false
    ) throws -> EdgeResolvedPinInput {
        let trimmed = droppedString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw EdgePinError.invalidURL(droppedString)
        }
        if let detected = EdgeLocalPathExtractor.resolveSingleExistingPath(from: trimmed) {
            return try resolve(
                fileURL: detected.url,
                title: title,
                preferFolderLink: preferFolderLink,
                preferFileLink: preferFileLink
            )
        }
        if trimmed.lowercased().hasPrefix("file://"), let fileURL = URL(string: trimmed), fileURL.isFileURL {
            return try resolve(
                fileURL: fileURL,
                title: title,
                preferFolderLink: preferFolderLink,
                preferFileLink: preferFileLink
            )
        }
        if trimmed.hasPrefix("/") || trimmed.hasPrefix("~/") {
            let expanded = (trimmed as NSString).expandingTildeInPath
            return try resolve(
                fileURL: URL(fileURLWithPath: expanded),
                title: title,
                preferFolderLink: preferFolderLink,
                preferFileLink: preferFileLink
            )
        }
        return try resolve(urlString: trimmed, title: title)
    }

    private static func cleanTitle(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            return nil
        }
        return String(trimmed.prefix(80))
    }
}

/// Extracted web link and derived title from mixed share text (WeChat articles, WeChat Channels, or general "title + URL").
public struct EdgeExtractedWebLink: Equatable, Sendable {
    public let urlString: String
    public let title: String?
    public let isWeChatArticle: Bool
    public let isWeChatChannel: Bool

    public init(
        urlString: String,
        title: String?,
        isWeChatArticle: Bool = false,
        isWeChatChannel: Bool = false
    ) {
        self.urlString = urlString
        self.title = title
        self.isWeChatArticle = isWeChatArticle
        self.isWeChatChannel = isWeChatChannel
    }
}

/// Pure, deterministic extractor for WeChat article / WeChat Channels share text and general mixed `"Title\nhttps://..."` strings.
public enum EdgeWeChatLinkExtractor {
    public static let trackingQueryKeys: Set<String> = [
        "chksm",
        "scene",
        "mpshare",
        "srcid",
        "sharer_shareinfo",
        "sharer_shareinfo_first",
        "from",
        "isappinstalled",
    ]

    public static let bilibiliTrackingQueryKeys: Set<String> = [
        "spm_id_from",
        "vd_source",
        "share_source",
        "share_medium",
        "bbid",
        "ts",
    ]

    public static let trailingCJKPunctuation: Set<Character> = Set("。，、；：！？）】》」』")

    private static let trailingStripCharacters: Set<Character> = Set("。，、；：！？）】》」』”’")

    private static let enclosingPairs: [(Character, Character)] = [
        ("【", "】"),
        ("「", "」"),
        ("『", "』"),
        ("《", "》"),
        ("“", "”"),
        ("‘", "’"),
        ("\"", "\""),
        ("'", "'"),
    ]

    private static let separatorTrimSet = CharacterSet(charactersIn: ":：-—–|·•。，、；！？")

    private static let urlRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"https?://[^\s"'<>]+"#,
        options: [.caseInsensitive]
    )

    public static func isWeChatArticleHost(_ host: String) -> Bool {
        let lower = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower == "mp.weixin.qq.com" || lower.hasSuffix(".mp.weixin.qq.com")
    }

    public static func isWeChatChannelHost(_ host: String) -> Bool {
        let lower = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower == "channels.weixin.qq.com"
            || lower.hasSuffix(".channels.weixin.qq.com")
            || lower == "finder.video.qq.com"
            || lower.hasSuffix(".finder.video.qq.com")
    }

    public static func isWeChatHost(_ host: String) -> Bool {
        isWeChatArticleHost(host) || isWeChatChannelHost(host)
    }

    public static func fallbackTitle(for url: URL) -> String? {
        guard let host = url.host else { return nil }
        if isWeChatArticleHost(host) {
            return "微信文章"
        }
        if isWeChatChannelHost(host) {
            return "微信视频号"
        }
        return nil
    }

    /// Strips trailing CJK punctuation, `#rd` fragment, and WeChat share tracking query keys
    /// while preserving canonical article parameters (`__biz`, `mid`, `idx`, `sn`, etc.).
    public static func cleanURLString(_ rawURLString: String) -> String? {
        let candidate = stripTrailingNoise(from: rawURLString.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !candidate.isEmpty,
              var components = URLComponents(string: candidate),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host,
              !host.isEmpty else {
            return nil
        }

        if let fragment = components.fragment,
           fragment.isEmpty || fragment.lowercased() == "rd" {
            components.fragment = nil
        }

        let isBilibili = EdgeMediaMaterialPlatform.detect(host: host) == .bilibili
        if let encodedItems = components.percentEncodedQueryItems {
            let filtered = encodedItems.filter { item in
                let decodedName = (item.name.removingPercentEncoding ?? item.name).lowercased()
                if trackingQueryKeys.contains(decodedName) {
                    return false
                }
                if isBilibili && bilibiliTrackingQueryKeys.contains(decodedName) {
                    return false
                }
                return true
            }
            components.percentEncodedQueryItems = filtered.isEmpty ? nil : filtered
        }

        return components.url?.absoluteString
    }

    /// Extracts the first `http(s)` URL and derives a clean title from mixed share text.
    public static func extract(from rawText: String) -> EdgeExtractedWebLink? {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let regex = urlRegex else { return nil }

        let nsText = trimmed as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)
        guard let match = regex.firstMatch(in: trimmed, options: [], range: fullRange),
              let swiftRange = Range(match.range, in: trimmed) else {
            return nil
        }

        let matchedSlice = String(trimmed[swiftRange])
        let tokenEndInMatch = firstCJKBoundaryIndex(in: matchedSlice) ?? matchedSlice.endIndex
        let rawToken = String(matchedSlice[..<tokenEndInMatch])
        let cleanedRawToken = stripTrailingNoise(from: rawToken)

        guard let cleanedURLString = cleanURLString(cleanedRawToken),
              let parsedURL = URL(string: cleanedURLString) else {
            return nil
        }

        let consumedCount = matchedSlice.distance(from: matchedSlice.startIndex, to: tokenEndInMatch)
        let afterURLStart = trimmed.index(swiftRange.lowerBound, offsetBy: consumedCount)
        let beforeURLText = String(trimmed[..<swiftRange.lowerBound])
        let afterURLText = String(trimmed[afterURLStart...])

        let derivedTitle = extractTitleLine(from: beforeURLText)
            ?? extractTitleLine(from: afterURLText)
            ?? fallbackTitle(for: parsedURL)

        let host = parsedURL.host ?? ""
        return EdgeExtractedWebLink(
            urlString: cleanedURLString,
            title: derivedTitle,
            isWeChatArticle: isWeChatArticleHost(host),
            isWeChatChannel: isWeChatChannelHost(host)
        )
    }

    private static func firstCJKBoundaryIndex(in text: String) -> String.Index? {
        text.firstIndex(where: { trailingCJKPunctuation.contains($0) })
    }

    private static func stripTrailingNoise(from raw: String) -> String {
        var result = raw
        while let last = result.last {
            if trailingStripCharacters.contains(last) {
                result.removeLast()
                continue
            }
            if last == ")" {
                let opens = result.filter { $0 == "(" }.count
                let closes = result.filter { $0 == ")" }.count
                if closes > opens {
                    result.removeLast()
                    continue
                }
            }
            if last == "]" {
                let opens = result.filter { $0 == "[" }.count
                let closes = result.filter { $0 == "]" }.count
                if closes > opens {
                    result.removeLast()
                    continue
                }
            }
            if last == "," || last == ";" {
                result.removeLast()
                continue
            }
            break
        }
        return result
    }

    private static func extractTitleLine(from segment: String) -> String? {
        let lines = segment.split(whereSeparator: \.isNewline)
        for line in lines {
            if let cleaned = cleanDerivedTitle(String(line)) {
                return cleaned
            }
        }
        return nil
    }

    private static func cleanDerivedTitle(_ raw: String) -> String? {
        let collapsed = raw
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: separatorTrimSet)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        var current = stripEnclosingPairs(from: collapsed)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: separatorTrimSet)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        current = stripEnclosingPairs(from: current)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // Filter out non-printable control characters so EdgePinInputResolver accepts the title cleanly.
        let sanitizedScalars = current.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        let sanitized = String(String.UnicodeScalarView(sanitizedScalars))
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !sanitized.isEmpty,
              sanitized.unicodeScalars.contains(where: {
                  !CharacterSet.punctuationCharacters.contains($0)
                      && !CharacterSet.whitespacesAndNewlines.contains($0)
              }) else {
            return nil
        }
        return String(sanitized.prefix(80))
    }

    private static func stripEnclosingPairs(from input: String) -> String {
        var value = input
        var didStrip = true
        while didStrip {
            didStrip = false
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count >= 2, let first = trimmed.first, let last = trimmed.last else {
                break
            }
            for (open, close) in enclosingPairs where first == open && last == close {
                if isEnclosingPair(trimmed, open: open, close: close) {
                    value = String(trimmed.dropFirst().dropLast())
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    didStrip = true
                    break
                }
            }
        }
        return value
    }

    private static func isEnclosingPair(_ text: String, open: Character, close: Character) -> Bool {
        guard text.count >= 2, text.first == open, text.last == close else { return false }
        if open == close {
            // Ensure no inner matching quote splits the string into two separate quoted phrases.
            let interior = text.dropFirst().dropLast()
            return !interior.contains(open)
        }
        var depth = 0
        for (idx, ch) in text.enumerated() {
            if ch == open {
                depth += 1
            } else if ch == close {
                depth -= 1
                if depth == 0 && idx < text.count - 1 {
                    return false
                }
            }
        }
        return depth == 0
    }
}

/// Parsed deep-link route for pinning web workbenches or local files/apps onto an EdgeDeck dock.
public enum EdgeDockURLRoute: Equatable, Sendable {
    case pinWebURL(
        urlString: String,
        side: EdgeDockSide,
        title: String?,
        preferredWidth: CGFloat?,
        handoff: EdgePinnedHandoffMetadata? = nil,
        groupTag: String? = nil
    )
    case pinFilePath(
        path: String,
        side: EdgeDockSide,
        title: String?,
        preferFolderLink: Bool,
        preferredWidth: CGFloat?,
        handoff: EdgePinnedHandoffMetadata? = nil,
        groupTag: String? = nil
    )
}

/// Parses `edgedeck://workbench/pin?...` and `edgedeck://dock/pin?...` URL scheme commands.
public enum EdgeDockURLRouter {
    public static func parse(_ url: URL, now: Date = Date(), defaultSide: EdgeDockSide? = .left) throws -> EdgeDockURLRoute {
        guard url.scheme?.lowercased() == "edgedeck",
              let host = url.host?.lowercased(),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw EdgePinError.invalidRoute(url.absoluteString)
        }

        let pathParts = url.path
            .split(separator: "/", omittingEmptySubsequences: true)
            .map { String($0).lowercased() }
        guard pathParts == ["pin"] else {
            throw EdgePinError.invalidRoute(url.absoluteString)
        }

        let queryItems = components.queryItems ?? []
        func queryValue(_ names: String...) -> String? {
            for name in names {
                if let hit = queryItems.first(where: { $0.name.lowercased() == name.lowercased() })?.value {
                    return hit
                }
            }
            return nil
        }

        func cleanQueryField(_ raw: String?, maxLength: Int) -> String? {
            guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !trimmed.isEmpty,
                  !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
                return nil
            }
            return String(trimmed.prefix(maxLength))
        }

        let side: EdgeDockSide
        if let rawSide = queryValue("side")?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !rawSide.isEmpty {
            guard let parsedSide = EdgeDockSide(rawValue: rawSide) else {
                throw EdgePinError.invalidRoute(url.absoluteString)
            }
            side = parsedSide
        } else {
            guard let defaultSide else { throw EdgePinError.invalidRoute(url.absoluteString) }
            side = defaultSide
        }

        let title = cleanQueryField(queryValue("title"), maxLength: 80)

        let preferredWidth: CGFloat?
        if let rawWidth = queryValue("width")?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawWidth.isEmpty {
            guard let numeric = Double(rawWidth), numeric.isFinite, numeric > 0 else {
                throw EdgePinError.invalidRoute(url.absoluteString)
            }
            preferredWidth = EdgePinnedItem.clampPreferredWidth(CGFloat(numeric))
        } else {
            preferredWidth = nil
        }

        let groupTag = cleanQueryField(queryValue("groupTag", "group_tag", "group"), maxLength: 32)
        let handoff: EdgePinnedHandoffMetadata? = {
            guard let sourceAgent = cleanQueryField(queryValue("sourceAgent", "source_agent"), maxLength: 64) else {
                return nil
            }
            let sessionID = cleanQueryField(queryValue("sessionID", "session_id", "botId", "bot_id"), maxLength: 120)
            let projectName = cleanQueryField(queryValue("projectName", "project_name"), maxLength: 80)
            let projectPath: String? = {
                guard let rawProj = cleanQueryField(queryValue("projectPath", "project_path"), maxLength: 512),
                      rawProj.hasPrefix("/") || rawProj.hasPrefix("~/") else {
                    return nil
                }
                return (rawProj as NSString).expandingTildeInPath
            }()
            let summaryNote = cleanQueryField(queryValue("summaryNote", "summary_note", "note"), maxLength: 160)
            return EdgePinnedHandoffMetadata(
                sourceAgent: sourceAgent,
                sessionID: sessionID,
                projectName: projectName,
                projectPath: projectPath,
                handedOffAt: now,
                summaryNote: summaryNote
            )
        }()

        func buildFilePathRoute(rawPath: String) throws -> EdgeDockURLRoute {
            guard !rawPath.isEmpty,
                  !rawPath.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
                  rawPath.hasPrefix("/") || rawPath.hasPrefix("~/") else {
                throw EdgePinError.invalidRoute(url.absoluteString)
            }
            let expanded = (rawPath as NSString).expandingTildeInPath
            let rawFolder = (queryValue("preferFolder", "asFolder") ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            let preferFolderLink = rawFolder == "1" || rawFolder == "true" || rawFolder == "yes"
            return .pinFilePath(
                path: expanded,
                side: side,
                title: title,
                preferFolderLink: preferFolderLink,
                preferredWidth: preferredWidth,
                handoff: handoff,
                groupTag: groupTag
            )
        }

        switch host {
        case "workbench":
            if let rawURL = queryValue("url")?.trimmingCharacters(in: .whitespacesAndNewlines),
               !rawURL.isEmpty {
                let resolved = try EdgePinInputResolver.resolve(urlString: rawURL, title: title)
                return .pinWebURL(
                    urlString: resolved.target,
                    side: side,
                    title: title,
                    preferredWidth: preferredWidth,
                    handoff: handoff,
                    groupTag: groupTag
                )
            }
            if let rawPath = queryValue("path")?.trimmingCharacters(in: .whitespacesAndNewlines),
               !rawPath.isEmpty {
                return try buildFilePathRoute(rawPath: rawPath)
            }
            throw EdgePinError.invalidRoute(url.absoluteString)

        case "dock":
            guard let rawPath = queryValue("path")?.trimmingCharacters(in: .whitespacesAndNewlines) else {
                throw EdgePinError.invalidRoute(url.absoluteString)
            }
            return try buildFilePathRoute(rawPath: rawPath)

        default:
            throw EdgePinError.invalidRoute(url.absoluteString)
        }
    }
}

/// Persistent store managing pinned Web Workbenches, Local HTML pages, macOS Apps, and managed File/Folder Symlinks.
@MainActor
public final class EdgePinnedDockStore: ObservableObject {
    nonisolated public static var defaultFileURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("EdgeDeck", isDirectory: true)
            .appendingPathComponent("pinned-workbenches.json", isDirectory: false)
    }

    nonisolated public static var defaultLinksDirectoryURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("EdgeDeck", isDirectory: true)
            .appendingPathComponent("PinnedLinks", isDirectory: true)
    }

    public static let shared = EdgePinnedDockStore()

    public let fileURL: URL
    public let linksDirectoryURL: URL
    @Published public private(set) var items: [EdgePinnedItem] = []
    @Published public var highlightedItemID: UUID? = nil

    private var highlightClearTask: Task<Void, Never>?
    private var lastSelfWriteDate: Date?
    private var lastSelfWriteData: Data?

    public init(
        fileURL: URL = EdgePinnedDockStore.defaultFileURL,
        linksDirectoryURL: URL = EdgePinnedDockStore.defaultLinksDirectoryURL
    ) {
        self.fileURL = fileURL.standardizedFileURL
        self.linksDirectoryURL = linksDirectoryURL.standardizedFileURL
        reload()
    }

    public func reload() {
        guard let data = try? Data(contentsOf: fileURL) else {
            if !items.isEmpty {
                items = []
                lastSelfWriteData = nil
            }
            return
        }
        if let lastWrite = lastSelfWriteDate,
           Date().timeIntervalSince(lastWrite) < 2.0,
           data == lastSelfWriteData {
            return
        }
        guard let decoded = try? Self.makeDecoder().decode([EdgePinnedItem].self, from: data) else {
            if !items.isEmpty {
                items = []
                lastSelfWriteData = nil
            }
            return
        }
        let nextItems = decoded.map { raw in
            var copy = raw
            copy.preferredWidth = EdgePinnedItem.clampPreferredWidth(raw.preferredWidth)
            copy.copyCount = max(0, raw.copyCount)
            return copy
        }
        if nextItems != items {
            items = nextItems
            lastSelfWriteData = nil
        }
    }

    @discardableResult
    public func pin(
        urlString: String,
        title: String? = nil,
        side: EdgeDockSide = .left,
        preferredWidth: CGFloat = EdgePinnedItem.defaultPreferredWidth,
        handoff: EdgePinnedHandoffMetadata? = nil
    ) throws -> EdgePinnedItem {
        let resolved = try EdgePinInputResolver.resolve(urlString: urlString, title: title)
        return try insertOrUpdate(
            resolved: resolved,
            explicitTitle: title,
            side: side,
            preferredWidth: preferredWidth,
            handoff: handoff
        )
    }

    /// Temporarily highlights a newly dropped or pinned item so the UI can glow its card and scroll it into view.
    public func highlightTemporarily(_ id: UUID, durationSeconds: TimeInterval = 6.0) {
        highlightClearTask?.cancel()
        highlightedItemID = id
        let clamped = max(0.1, durationSeconds)
        let nanos = UInt64((clamped * 1_000_000_000).rounded())
        highlightClearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: nanos)
            guard !Task.isCancelled, let self else { return }
            if self.highlightedItemID == id {
                self.highlightedItemID = nil
            }
        }
    }

    /// Immediately clears any active drop-landing highlight.
    public func clearHighlight() {
        highlightClearTask?.cancel()
        highlightClearTask = nil
        if highlightedItemID != nil {
            highlightedItemID = nil
        }
    }

    @discardableResult
    public func pin(
        fileURL: URL,
        title: String? = nil,
        side: EdgeDockSide = .left,
        preferFolderLink: Bool = false,
        preferFileLink: Bool = false,
        preferredWidth: CGFloat = EdgePinnedItem.defaultPreferredWidth,
        handoff: EdgePinnedHandoffMetadata? = nil
    ) throws -> EdgePinnedItem {
        let resolved = try EdgePinInputResolver.resolve(
            fileURL: fileURL,
            title: title,
            preferFolderLink: preferFolderLink,
            preferFileLink: preferFileLink
        )
        return try insertOrUpdate(
            resolved: resolved,
            explicitTitle: title,
            side: side,
            preferredWidth: preferredWidth,
            handoff: handoff
        )
    }

    @discardableResult
    public func pin(
        droppedURLs: [URL],
        droppedStrings: [String] = [],
        side: EdgeDockSide = .left,
        destination: EdgeDropDestination? = nil
    ) -> [EdgePinnedItem] {
        var pinnedItems: [EdgePinnedItem] = []
        var seenTargets: Set<String> = []
        let derivedTitles = Self.extractTitlesByURL(from: droppedStrings)
        let preferFilesMode = (destination == .files)

        func applyDestinationTagIfNeeded(to pinned: EdgePinnedItem) -> EdgePinnedItem {
            guard let destination else { return pinned }
            switch destination {
            case .files:
                if pinned.kind != .application && pinned.groupTag?.lowercased() != "files" {
                    update(id: pinned.id, groupTag: "files")
                    return item(for: pinned.id) ?? pinned
                }
                return pinned
            case .workbench:
                if pinned.kind == .localHTML || pinned.kind == .webURL {
                    if pinned.groupTag?.lowercased() == "files" {
                        update(id: pinned.id, groupTag: "web")
                        return item(for: pinned.id) ?? pinned
                    }
                    return pinned
                }
                if pinned.kind != .application && pinned.groupTag?.lowercased() != "web" {
                    update(id: pinned.id, groupTag: "web")
                    return item(for: pinned.id) ?? pinned
                }
                return pinned
            case .staging, .aiApp:
                return pinned
            }
        }

        for url in droppedURLs {
            let result: EdgePinnedItem?
            if url.isFileURL {
                result = try? pin(
                    fileURL: url,
                    side: side,
                    preferFolderLink: preferFilesMode,
                    preferFileLink: preferFilesMode
                )
            } else {
                let rawAbsolute = url.absoluteString
                let isMediaOrWeChat = (url.host.map { EdgeWeChatLinkExtractor.isWeChatHost($0) } ?? false)
                    || EdgeMediaMaterialPlatform.detect(urlString: rawAbsolute) != nil
                let targetURLString = isMediaOrWeChat
                    ? (EdgeWeChatLinkExtractor.cleanURLString(rawAbsolute) ?? rawAbsolute)
                    : rawAbsolute
                let resolvedTitle = derivedTitles[targetURLString]
                    ?? derivedTitles[rawAbsolute]
                    ?? EdgeWeChatLinkExtractor.fallbackTitle(for: url)
                result = try? pin(urlString: targetURLString, title: resolvedTitle, side: side)
            }
            if let pinned = result {
                let tagged = applyDestinationTagIfNeeded(to: pinned)
                if seenTargets.insert("\(tagged.kind.rawValue)::\(tagged.target)").inserted {
                    pinnedItems.append(tagged)
                }
            }
        }

        if pinnedItems.isEmpty {
            for raw in droppedStrings {
                if EdgeWeChatLinkExtractor.extract(from: raw) == nil {
                    let extractedPaths = EdgeLocalPathExtractor.extractExistingPaths(from: raw)
                    if !extractedPaths.isEmpty {
                        for detected in extractedPaths {
                            guard let pinned = try? pin(
                                fileURL: detected.url,
                                side: side,
                                preferFolderLink: preferFilesMode,
                                preferFileLink: preferFilesMode
                            ) else { continue }
                            let tagged = applyDestinationTagIfNeeded(to: pinned)
                            if seenTargets.insert("\(tagged.kind.rawValue)::\(tagged.target)").inserted {
                                pinnedItems.append(tagged)
                            }
                        }
                        continue
                    }
                }
                let pinned: EdgePinnedItem?
                if preferFilesMode,
                   let resolved = try? EdgePinInputResolver.resolve(
                       droppedString: raw,
                       preferFolderLink: true,
                       preferFileLink: true
                   ) {
                    pinned = try? insertOrUpdate(
                        resolved: resolved,
                        explicitTitle: nil,
                        side: side,
                        preferredWidth: EdgePinnedItem.defaultPreferredWidth
                    )
                } else {
                    pinned = pinAutoClassifiedString(raw, side: side)
                }
                guard let pinned else { continue }
                let tagged = applyDestinationTagIfNeeded(to: pinned)
                if seenTargets.insert("\(tagged.kind.rawValue)::\(tagged.target)").inserted {
                    pinnedItems.append(tagged)
                }
            }
        }

        if let first = pinnedItems.first {
            highlightTemporarily(first.id)
        }

        return pinnedItems
    }

    /// Auto-classifies heterogeneous URLs and strings into `.webURL`, `.localHTML`, `.application`,
    /// zero-copy managed symlinks (`.fileLink`/`.folderLink`), or `.textSnippet` for plain strings.
    @discardableResult
    public func pinAutoClassified(
        urls: [URL] = [],
        strings: [String] = [],
        side: EdgeDockSide = .left,
        destination: EdgeDropDestination? = nil
    ) -> [EdgePinnedItem] {
        var pinnedItems: [EdgePinnedItem] = []
        var seenTargets: Set<String> = []
        var seenRawStrings: Set<String> = []
        let derivedTitles = Self.extractTitlesByURL(from: strings)
        let preferFilesMode = (destination == .files)

        func applyDestinationTagIfNeeded(to pinned: EdgePinnedItem) -> EdgePinnedItem {
            guard destination == .files else { return pinned }
            if pinned.kind != .application && pinned.groupTag?.lowercased() != "files" {
                update(id: pinned.id, groupTag: "files")
                return item(for: pinned.id) ?? pinned
            }
            return pinned
        }

        for url in urls {
            seenRawStrings.insert(url.absoluteString)
            if url.isFileURL {
                seenRawStrings.insert(url.path)
                seenRawStrings.insert(url.standardizedFileURL.path)
                seenRawStrings.insert(url.resolvingSymlinksInPath().path)
            }
            let result: EdgePinnedItem?
            if url.isFileURL {
                result = try? pin(
                    fileURL: url,
                    side: side,
                    preferFolderLink: preferFilesMode,
                    preferFileLink: preferFilesMode
                )
            } else {
                let rawAbsolute = url.absoluteString
                let isMediaOrWeChat = (url.host.map { EdgeWeChatLinkExtractor.isWeChatHost($0) } ?? false)
                    || EdgeMediaMaterialPlatform.detect(urlString: rawAbsolute) != nil
                let targetURLString = isMediaOrWeChat
                    ? (EdgeWeChatLinkExtractor.cleanURLString(rawAbsolute) ?? rawAbsolute)
                    : rawAbsolute
                seenRawStrings.insert(targetURLString)
                let resolvedTitle = derivedTitles[targetURLString]
                    ?? derivedTitles[rawAbsolute]
                    ?? EdgeWeChatLinkExtractor.fallbackTitle(for: url)
                result = try? pin(urlString: targetURLString, title: resolvedTitle, side: side)
            }
            if let item = result {
                let tagged = applyDestinationTagIfNeeded(to: item)
                if seenTargets.insert(tagged.target).inserted {
                    pinnedItems.append(tagged)
                }
            }
        }

        for raw in strings {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  !seenRawStrings.contains(trimmed),
                  !seenTargets.contains(trimmed) else {
                continue
            }
            if let extracted = EdgeWeChatLinkExtractor.extract(from: trimmed),
               seenTargets.contains(extracted.urlString) {
                continue
            }
            if EdgeWeChatLinkExtractor.extract(from: trimmed) == nil {
                let extractedPaths = EdgeLocalPathExtractor.extractExistingPaths(from: trimmed)
                if !extractedPaths.isEmpty {
                    for detected in extractedPaths {
                        guard let pinned = try? pin(
                            fileURL: detected.url,
                            side: side,
                            preferFolderLink: preferFilesMode,
                            preferFileLink: preferFilesMode
                        ) else { continue }
                        let tagged = applyDestinationTagIfNeeded(to: pinned)
                        if seenTargets.insert(tagged.target).inserted {
                            pinnedItems.append(tagged)
                        }
                    }
                    continue
                }
            }
            guard let item = pinAutoClassifiedString(trimmed, side: side) else {
                continue
            }
            let tagged = applyDestinationTagIfNeeded(to: item)
            guard seenTargets.insert(tagged.target).inserted else {
                continue
            }
            pinnedItems.append(tagged)
        }

        return pinnedItems
    }

    @discardableResult
    public func pinTextSnippet(
        _ text: String,
        title: String? = nil,
        side: EdgeDockSide = .left
    ) -> EdgePinnedItem? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let resolvedTitle = Self.cleanSnippetTitle(title) ?? Self.deriveSnippetTitle(from: trimmed)
        let resolved = EdgeResolvedPinInput(
            kind: .textSnippet,
            title: resolvedTitle,
            target: trimmed,
            readAccessDirectory: nil,
            iconSymbol: EdgePinnedItemKind.textSnippet.defaultSymbolName,
            faviconURLString: nil
        )
        return try? insertOrUpdate(
            resolved: resolved,
            explicitTitle: title,
            side: side,
            preferredWidth: EdgePinnedItem.defaultPreferredWidth
        )
    }

    /// Batch-pins discovered local AI/Agent apps without duplicates, tagging each with `groupTag = "ai-agent"`.
    /// Returns the number of newly added items.
    @discardableResult
    public func pinAIAgents(
        _ apps: [EdgeDiscoveredAIApp],
        side: EdgeDockSide = .left
    ) -> Int {
        var addedCount = 0
        var didMutate = false

        for app in apps {
            let fileURL = URL(fileURLWithPath: app.appPath)
            guard let resolved = try? EdgePinInputResolver.resolve(fileURL: fileURL, title: app.name),
                  resolved.kind == .application else {
                continue
            }

            if let existingIndex = items.firstIndex(where: {
                $0.kind == .application && $0.target == resolved.target && $0.side == side
            }) {
                if items[existingIndex].groupTag == nil {
                    items[existingIndex].groupTag = "ai-agent"
                    didMutate = true
                }
                continue
            }

            let newItem = EdgePinnedItem(
                id: UUID(),
                kind: .application,
                title: resolved.title,
                target: resolved.target,
                readAccessDirectory: nil,
                managedSymlinkPath: nil,
                iconSymbol: resolved.iconSymbol,
                faviconURLString: nil,
                side: side,
                preferredWidth: EdgePinnedItem.defaultPreferredWidth,
                createdAt: Date(),
                lastOpenedAt: nil,
                copyCount: 0,
                lastCopiedAt: nil,
                groupTag: "ai-agent"
            )
            items.append(newItem)
            addedCount += 1
            didMutate = true
        }

        if didMutate {
            try? persist()
        }
        return addedCount
    }

    /// Pins a verified local CLI agent executable (`agy`, `codex`, `claude`, `kimi`, `botstudio`) without duplication.
    @discardableResult
    public func pinCLIAgent(
        title: String,
        executablePath: String,
        side: EdgeDockSide = .left,
        handoff: EdgePinnedHandoffMetadata? = nil
    ) -> EdgePinnedItem? {
        let trimmedPath = executablePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPath.isEmpty else { return nil }
        let standardized = URL(fileURLWithPath: trimmedPath).standardizedFileURL.path
        var isDir: ObjCBool = false
        let fm = FileManager.default
        guard fm.fileExists(atPath: standardized, isDirectory: &isDir),
              !isDir.boolValue,
              fm.isExecutableFile(atPath: standardized) else {
            return nil
        }

        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle = trimmedTitle.isEmpty
            ? URL(fileURLWithPath: standardized).lastPathComponent
            : trimmedTitle

        if let existingIndex = items.firstIndex(where: {
            $0.kind == .cliAgent && $0.target == standardized && $0.side == side
        }) {
            var existing = items[existingIndex]
            existing.title = resolvedTitle
            existing.groupTag = "cli-agent"
            if let handoff {
                existing.handoff = handoff
            }
            items[existingIndex] = existing
            try? persist()
            return existing
        }

        let item = EdgePinnedItem(
            id: UUID(),
            kind: .cliAgent,
            title: resolvedTitle,
            target: standardized,
            readAccessDirectory: nil,
            managedSymlinkPath: nil,
            iconSymbol: "terminal.fill",
            faviconURLString: nil,
            side: side,
            preferredWidth: EdgePinnedItem.defaultPreferredWidth,
            createdAt: Date(),
            lastOpenedAt: nil,
            copyCount: 0,
            lastCopiedAt: nil,
            groupTag: "cli-agent",
            handoff: handoff
        )
        items.append(item)
        try? persist()
        return item
    }

    @discardableResult
    public func recordCopy(id: UUID, now: Date = Date()) -> EdgePinnedItem? {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return nil }
        items[index].copyCount += 1
        items[index].lastCopiedAt = now
        try? persist()
        return items[index]
    }

    public func sortedItems(
        for side: EdgeDockSide,
        sortMode: EdgePinnedSortMode
    ) -> [EdgePinnedItem] {
        let sideItems = items.filter { $0.side == side }
        switch sortMode {
        case .manual:
            return sideItems
        case .frequency:
            return sideItems.enumerated().sorted { lhs, rhs in
                if lhs.element.copyCount != rhs.element.copyCount {
                    return lhs.element.copyCount > rhs.element.copyCount
                }
                if lhs.element.copyCount > 0 {
                    let lhsDate = lhs.element.lastCopiedAt ?? .distantPast
                    let rhsDate = rhs.element.lastCopiedAt ?? .distantPast
                    if lhsDate != rhsDate {
                        return lhsDate > rhsDate
                    }
                }
                return lhs.offset < rhs.offset
            }.map(\.element)
        }
    }

    public func groupedItems(
        for side: EdgeDockSide,
        sortMode: EdgePinnedSortMode,
        filter: EdgePinnedFilter = .all,
        query: String = ""
    ) -> [(group: EdgePinnedGroup, items: [EdgePinnedItem])] {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = sortedItems(for: side, sortMode: sortMode).filter { item in
            guard filter.matches(item) else { return false }
            guard !trimmedQuery.isEmpty else { return true }
            return item.title.lowercased().contains(trimmedQuery)
                || item.target.lowercased().contains(trimmedQuery)
                || item.subtitleText.lowercased().contains(trimmedQuery)
                || item.resolvedGroup.displayName.lowercased().contains(trimmedQuery)
                || (item.mediaPlatform?.displayName.lowercased().contains(trimmedQuery) ?? false)
                || item.kind.displayName.lowercased().contains(trimmedQuery)
                || item.kind.shortBadge.lowercased().contains(trimmedQuery)
        }

        var buckets: [EdgePinnedGroup: [EdgePinnedItem]] = [:]
        for item in filtered {
            buckets[item.resolvedGroup, default: []].append(item)
        }

        return EdgePinnedGroup.allCases.compactMap { group in
            guard let groupItems = buckets[group], !groupItems.isEmpty else { return nil }
            return (group: group, items: groupItems)
        }
    }

    @discardableResult
    public func apply(_ route: EdgeDockURLRoute) throws -> EdgePinnedItem {
        let result: EdgePinnedItem
        switch route {
        case let .pinWebURL(urlString, side, title, preferredWidth, handoff, groupTag):
            let pinned = try pin(
                urlString: urlString,
                title: title,
                side: side,
                preferredWidth: preferredWidth ?? EdgePinnedItem.defaultPreferredWidth,
                handoff: handoff
            )
            if let groupTag {
                update(id: pinned.id, groupTag: groupTag)
                result = item(for: pinned.id) ?? pinned
            } else {
                result = pinned
            }
        case let .pinFilePath(path, side, title, preferFolderLink, preferredWidth, handoff, groupTag):
            let pinned = try pin(
                fileURL: URL(fileURLWithPath: path),
                title: title,
                side: side,
                preferFolderLink: preferFolderLink,
                preferredWidth: preferredWidth ?? EdgePinnedItem.defaultPreferredWidth,
                handoff: handoff
            )
            if let groupTag {
                update(id: pinned.id, groupTag: groupTag)
                result = item(for: pinned.id) ?? pinned
            } else {
                result = pinned
            }
        }
        highlightTemporarily(result.id)
        return result
    }

    public func unpin(id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        let removed = items.remove(at: index)
        if highlightedItemID == id {
            clearHighlight()
        }
        try? persist()
        if let symlinkPath = removed.managedSymlinkPath {
            removeManagedSymlinkIfSafe(atPath: symlinkPath)
        }
    }

    public func update(
        id: UUID,
        title: String? = nil,
        iconSymbol: String? = nil,
        preferredWidth: CGFloat? = nil,
        side: EdgeDockSide? = nil,
        groupTag: String? = nil,
        launchCommand: String? = nil,
        launchWorkingDirectory: String? = nil
    ) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        var item = items[index]
        if let title {
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty,
               !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
                item.title = String(trimmed.prefix(80))
            }
        }
        if let iconSymbol {
            let trimmed = iconSymbol.trimmingCharacters(in: .whitespacesAndNewlines)
            item.iconSymbol = trimmed.isEmpty ? nil : trimmed
        }
        if let preferredWidth {
            item.preferredWidth = EdgePinnedItem.clampPreferredWidth(preferredWidth)
        }
        if let side {
            item.side = side
        }
        if let groupTag {
            let trimmed = groupTag.trimmingCharacters(in: .whitespacesAndNewlines)
            item.groupTag = trimmed.isEmpty ? nil : trimmed
        }
        if let launchCommand {
            let trimmed = launchCommand.trimmingCharacters(in: .whitespacesAndNewlines)
            item.launchCommand = trimmed.isEmpty ? nil : trimmed
        }
        if let launchWorkingDirectory {
            let trimmed = launchWorkingDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
            item.launchWorkingDirectory = trimmed.isEmpty ? nil : trimmed
        }
        items[index] = item
        try? persist()
    }

    public func updateCustomIcon(id: UUID, path: String?) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].customIconPath = EdgePinnedItem.sanitizeCustomIconPath(path)
        try? persist()
    }

    public func markOpened(id: UUID, at date: Date = Date()) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].lastOpenedAt = date
        try? persist()
    }

    public func move(id: UUID, offset: Int) {
        guard offset != 0, let sourceGlobalIndex = items.firstIndex(where: { $0.id == id }) else {
            return
        }
        let side = items[sourceGlobalIndex].side
        let sameSideIndices = items.indices.filter { items[$0].side == side }
        guard let localPos = sameSideIndices.firstIndex(of: sourceGlobalIndex) else { return }
        let targetLocalPos = min(max(0, localPos + offset), sameSideIndices.count - 1)
        guard targetLocalPos != localPos else { return }

        let targetGlobalIndex = sameSideIndices[targetLocalPos]
        let moved = items.remove(at: sourceGlobalIndex)
        items.insert(moved, at: targetGlobalIndex)
        try? persist()
    }

    public func reorder(fromOffsets source: IndexSet, toOffset destination: Int) {
        let validSource = source.filter { items.indices.contains($0) }.sorted()
        guard !validSource.isEmpty else { return }
        let moving = validSource.map { items[$0] }
        let removedBefore = validSource.filter { $0 < destination }.count
        for index in validSource.reversed() {
            items.remove(at: index)
        }
        let clampedDestination = min(max(0, destination - removedBefore), items.count)
        items.insert(contentsOf: moving, at: clampedDestination)
        try? persist()
    }

    public func item(for id: UUID) -> EdgePinnedItem? {
        items.first(where: { $0.id == id })
    }

    public func items(for side: EdgeDockSide, filter: EdgePinnedFilter = .all) -> [EdgePinnedItem] {
        items.filter { $0.side == side && filter.matches($0) }
    }

    /// Move only metadata. IDs, order, managed links, URLs and usage history
    /// are unchanged. Publish once, after the new index has been saved.
    public func swapVerticalDeckItems() throws {
        let next = items.map { item -> EdgePinnedItem in
            var item = item
            switch item.side {
            case .left: item.side = .right
            case .right: item.side = .left
            case .top: break
            }
            return item
        }
        guard next != items else { return }
        try persist(nextItems: next)
        items = next
    }

    /// Returns the existing pinned file/folder item matching `canonicalPath` on `side` (including items visible in the Files tab).
    public func existingPinnedFileOrFolder(matchingPath rawPath: String, on side: EdgeDockSide) -> EdgePinnedItem? {
        let targetCanonical = URL(fileURLWithPath: rawPath)
            .standardizedFileURL
            .resolvingSymlinksInPath()
            .standardizedFileURL
            .path
        return items.first { item in
            guard item.side == side else { return false }
            guard item.kind == .fileLink || item.kind == .folderLink else { return false }
            let itemCanonical = URL(fileURLWithPath: item.target)
                .standardizedFileURL
                .resolvingSymlinksInPath()
                .standardizedFileURL
                .path
            return itemCanonical == targetCanonical
        }
    }

    public func isTargetAvailable(_ item: EdgePinnedItem) -> Bool {
        let fm = FileManager.default
        var isDir: ObjCBool = false

        switch item.kind {
        case .webURL:
            guard let url = URL(string: item.target) else { return false }
            return EdgePinInputResolver.isAllowedWebURL(url)

        case .localHTML:
            return fm.fileExists(atPath: item.target, isDirectory: &isDir) && !isDir.boolValue

        case .application:
            return fm.fileExists(atPath: item.target, isDirectory: &isDir) && isDir.boolValue

        case .cliAgent:
            return fm.fileExists(atPath: item.target, isDirectory: &isDir)
                && !isDir.boolValue
                && fm.isExecutableFile(atPath: item.target)

        case .fileLink:
            guard fm.fileExists(atPath: item.target, isDirectory: &isDir), !isDir.boolValue else {
                return false
            }
            if let symlinkPath = item.managedSymlinkPath {
                guard Self.isSymbolicLink(atPath: symlinkPath) else { return false }
                var linkDir: ObjCBool = false
                return fm.fileExists(atPath: symlinkPath, isDirectory: &linkDir) && !linkDir.boolValue
            }
            return true

        case .folderLink:
            guard fm.fileExists(atPath: item.target, isDirectory: &isDir), isDir.boolValue else {
                return false
            }
            if let symlinkPath = item.managedSymlinkPath {
                guard Self.isSymbolicLink(atPath: symlinkPath) else { return false }
                var linkDir: ObjCBool = false
                return fm.fileExists(atPath: symlinkPath, isDirectory: &linkDir) && linkDir.boolValue
            }
            return true

        case .textSnippet:
            return !item.target.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    // MARK: - Auto-Classified String Pinning & Storage Management

    @discardableResult
    public func pinAutoClassifiedString(_ raw: String, side: EdgeDockSide = .left) -> EdgePinnedItem? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let lower = trimmed.lowercased()
        if lower.hasPrefix("file://") {
            guard let resolved = try? EdgePinInputResolver.resolve(droppedString: trimmed) else {
                return nil
            }
            return try? insertOrUpdate(
                resolved: resolved,
                explicitTitle: nil,
                side: side,
                preferredWidth: EdgePinnedItem.defaultPreferredWidth
            )
        }

        if trimmed.hasPrefix("/") || trimmed.hasPrefix("~/") {
            guard let resolved = try? EdgePinInputResolver.resolve(droppedString: trimmed) else {
                return nil
            }
            return try? insertOrUpdate(
                resolved: resolved,
                explicitTitle: nil,
                side: side,
                preferredWidth: EdgePinnedItem.defaultPreferredWidth
            )
        }

        if let extracted = EdgeWeChatLinkExtractor.extract(from: trimmed) {
            do {
                let resolved = try EdgePinInputResolver.resolve(
                    urlString: extracted.urlString,
                    title: extracted.title
                )
                return try? insertOrUpdate(
                    resolved: resolved,
                    explicitTitle: extracted.title,
                    side: side,
                    preferredWidth: EdgePinnedItem.defaultPreferredWidth
                )
            } catch EdgePinError.insecureRemoteHTTP {
                return nil
            } catch {
                // Fall through to standard resolution or text snippet fallback.
            }
        }

        do {
            let resolved = try EdgePinInputResolver.resolve(droppedString: trimmed)
            return try? insertOrUpdate(
                resolved: resolved,
                explicitTitle: nil,
                side: side,
                preferredWidth: EdgePinnedItem.defaultPreferredWidth
            )
        } catch EdgePinError.insecureRemoteHTTP {
            return nil
        } catch let EdgePinError.disallowedURLScheme(scheme) {
            let dangerousSchemes: Set<String> = [
                "javascript", "data", "vbscript", "blob", "file", "about", "ftp", "sftp",
            ]
            if dangerousSchemes.contains(scheme.lowercased()) || trimmed.contains("://") {
                return nil
            }
            return pinTextSnippet(trimmed, title: nil, side: side)
        } catch {
            return pinTextSnippet(trimmed, title: nil, side: side)
        }
    }

    private static func extractTitlesByURL(from strings: [String]) -> [String: String] {
        var result: [String: String] = [:]
        for raw in strings {
            guard let extracted = EdgeWeChatLinkExtractor.extract(from: raw),
                  let title = extracted.title?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !title.isEmpty else {
                continue
            }
            if result[extracted.urlString] == nil {
                result[extracted.urlString] = title
            }
        }
        return result
    }

    private static func cleanSnippetTitle(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let collapsed = raw
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !collapsed.isEmpty else { return nil }
        return String(collapsed.prefix(80))
    }

    private static func deriveSnippetTitle(from text: String) -> String {
        let firstLine = text
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first(where: { !$0.isEmpty }) ?? text
        let collapsed = firstLine
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        if collapsed.count <= 42 {
            return collapsed
        }
        return String(collapsed.prefix(41)) + "…"
    }

    private func insertOrUpdate(
        resolved: EdgeResolvedPinInput,
        explicitTitle: String?,
        side: EdgeDockSide,
        preferredWidth: CGFloat,
        handoff: EdgePinnedHandoffMetadata? = nil
    ) throws -> EdgePinnedItem {
        let clampedWidth = EdgePinnedItem.clampPreferredWidth(preferredWidth)

        if let existingIndex = items.firstIndex(where: {
            $0.kind == resolved.kind && $0.target == resolved.target && $0.side == side
        }) {
            var existing = items[existingIndex]
            if let explicitTitle, !explicitTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                existing.title = resolved.title
            }
            existing.preferredWidth = clampedWidth
            if let handoff {
                existing.handoff = handoff
            }
            if existing.kind.usesManagedSymlink {
                let needsLink = existing.managedSymlinkPath.map { !Self.isSymbolicLink(atPath: $0) } ?? true
                if needsLink {
                    existing.managedSymlinkPath = try createManagedSymlink(id: existing.id, targetPath: existing.target)
                }
            }
            items[existingIndex] = existing
            try persist()
            return existing
        }

        let newID = UUID()
        let symlinkPath: String?
        if resolved.kind.usesManagedSymlink {
            symlinkPath = try createManagedSymlink(id: newID, targetPath: resolved.target)
        } else {
            symlinkPath = nil
        }

        let item = EdgePinnedItem(
            id: newID,
            kind: resolved.kind,
            title: resolved.title,
            target: resolved.target,
            readAccessDirectory: resolved.readAccessDirectory,
            managedSymlinkPath: symlinkPath,
            iconSymbol: resolved.iconSymbol,
            faviconURLString: resolved.faviconURLString,
            side: side,
            preferredWidth: clampedWidth,
            createdAt: Date(),
            lastOpenedAt: nil,
            handoff: handoff
        )
        items.append(item)
        do {
            try persist()
        } catch {
            items.removeAll { $0.id == newID }
            if let symlinkPath {
                removeManagedSymlinkIfSafe(atPath: symlinkPath)
            }
            throw error
        }
        return item
    }

    private func createManagedSymlink(id: UUID, targetPath: String) throws -> String {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: linksDirectoryURL, withIntermediateDirectories: true)
        } catch {
            throw EdgePinError.symlinkCreationFailed(error.localizedDescription)
        }

        let resolvedLinksDir = linksDirectoryURL.standardizedFileURL.resolvingSymlinksInPath()
        let safeBase = Self.sanitizedLinkLeafName(from: URL(fileURLWithPath: targetPath).lastPathComponent)
        let leafName = "\(id.uuidString.lowercased())-\(safeBase)"
        let linkURL = resolvedLinksDir.appendingPathComponent(leafName, isDirectory: false)

        guard linkURL.deletingLastPathComponent().path == resolvedLinksDir.path else {
            throw EdgePinError.symlinkCreationFailed("Managed symlink escaped links directory.")
        }

        if Self.isSymbolicLink(atPath: linkURL.path) {
            _ = Darwin.unlink(linkURL.path)
        }

        do {
            try fm.createSymbolicLink(atPath: linkURL.path, withDestinationPath: targetPath)
            return linkURL.path
        } catch {
            throw EdgePinError.symlinkCreationFailed(error.localizedDescription)
        }
    }

    private func removeManagedSymlinkIfSafe(atPath path: String) {
        let resolvedLinksDir = linksDirectoryURL.standardizedFileURL.resolvingSymlinksInPath()
        let linkURL = URL(fileURLWithPath: path).standardizedFileURL
        let resolvedParent = linkURL.deletingLastPathComponent().resolvingSymlinksInPath()
        guard resolvedParent.path == resolvedLinksDir.path else { return }
        guard Self.isSymbolicLink(atPath: linkURL.path) else { return }
        _ = Darwin.unlink(linkURL.path)
    }

    private func persist(nextItems: [EdgePinnedItem]? = nil) throws {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try Self.makeEncoder().encode(nextItems ?? items)
            try data.write(to: fileURL, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
            lastSelfWriteDate = Date()
            lastSelfWriteData = data
        } catch {
            throw EdgePinError.persistenceFailed(error.localizedDescription)
        }
    }

    private static func isSymbolicLink(atPath path: String) -> Bool {
        var st = stat()
        guard Darwin.lstat(path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFLNK
    }

    private static func sanitizedLinkLeafName(from raw: String) -> String {
        let filtered = raw.unicodeScalars.filter { scalar in
            !CharacterSet.controlCharacters.contains(scalar) && scalar != "/" && scalar != ":"
        }
        let text = String(String.UnicodeScalarView(filtered))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text != ".", text != ".." else {
            return "item"
        }
        return String(text.prefix(64))
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

/// Zero-TCC Terminal launcher writer for pinned CLI Agents.
public enum EdgeCLILauncher {
    public static var defaultCacheDirectory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("EdgeDeck", isDirectory: true)
            .appendingPathComponent("CLILaunchers", isDirectory: true)
    }

    /// Validates that `executablePath` is an existing regular executable without control characters,
    /// and writes a `0o700` `.command` script using strict POSIX single-quote escaping.
    public static func writeTerminalCommandScript(
        executablePath: String,
        cacheDirectory: URL = EdgeCLILauncher.defaultCacheDirectory
    ) throws -> URL {
        let trimmed = executablePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains("\0"),
              !trimmed.contains("\n"),
              !trimmed.contains("\r") else {
            throw EdgePinError.invalidRoute("CLI executable path is invalid")
        }

        let standardized = URL(fileURLWithPath: trimmed).standardizedFileURL.path
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: standardized, isDirectory: &isDir),
              !isDir.boolValue,
              fm.isExecutableFile(atPath: standardized) else {
            throw EdgePinError.fileNotFound(standardized)
        }

        let dir = cacheDirectory.standardizedFileURL
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)

        let rawLeaf = URL(fileURLWithPath: standardized).lastPathComponent
        let safeLeaf = rawLeaf.map { ch -> Character in
            ch.isLetter || ch.isNumber || ch == "-" || ch == "_" ? ch : "-"
        }
        let stem = String(safeLeaf).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let filename = "launch-\(stem.isEmpty ? "cli" : stem).command"
        let scriptURL = dir.appendingPathComponent(filename, isDirectory: false)

        let quoted = "'" + standardized.replacingOccurrences(of: "'", with: "'\\''") + "'"
        let body = "#!/bin/sh\nexec \(quoted)\n"
        do {
            try Data(body.utf8).write(to: scriptURL, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)
            return scriptURL
        } catch {
            throw EdgePinError.persistenceFailed(error.localizedDescription)
        }
    }
}
