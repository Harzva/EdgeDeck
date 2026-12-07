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
    case templateNotFound(String)
    case io(String)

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
        case let .templateNotFound(name):
            return "Bundled template not found: \(name)"
        case let .io(message):
            return message
        }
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
        isOfficial: Bool = false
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
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, subtitle, description, version, author, icon, category, tags
        case downloadURL, download_url
        case bundledTemplateName, bundled_template_name
        case sha256, isOfficial, is_official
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
            guard let parsed = URL(string: rawDownload), parsed.scheme?.lowercased() == "https" else {
                throw EdgeMarketplaceError.insecureFeedURL(rawDownload)
            }
            self.downloadURL = rawDownload
        } else {
            self.downloadURL = nil
        }
        self.bundledTemplateName = try container.decodeIfPresent(String.self, forKey: .bundledTemplateName)
            ?? container.decodeIfPresent(String.self, forKey: .bundled_template_name)
        self.sha256 = try container.decodeIfPresent(String.self, forKey: .sha256)
        self.isOfficial = try container.decodeIfPresent(Bool.self, forKey: .isOfficial)
            ?? container.decodeIfPresent(Bool.self, forKey: .is_official)
            ?? false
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
    }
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
    public static let maxFeedBytes: Int = 524_288            // 512 KB
    public static let feedTimeoutSeconds: TimeInterval = 10  // 10 s
    public static let maxArchiveBytes: UInt64 = 10_485_760   // 10 MB
    public static let maxArchiveFileCount: Int = 128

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
            isOfficial: true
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
            isOfficial: true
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
            isOfficial: true
        ),
        EdgeMarketplaceItem(
            id: "multi-home-accounts",
            name: "多 Home 账号管理",
            subtitle: "扫描默认与隔离 Home 多账号，多账号缩进展示 CLI / APP（Google 三按钮）",
            version: "1.0.0",
            author: "EdgeDeck Official",
            icon: "person.2.badge.key.fill",
            category: "ai",
            tags: ["多账号", "Multi-Home", "CLI", "APP", "零TCC"],
            bundledTemplateName: "multi-home-accounts",
            isOfficial: true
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
            isOfficial: true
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
            isOfficial: true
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
            isOfficial: true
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
            isOfficial: true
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
            isOfficial: true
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
            isOfficial: true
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
            isOfficial: true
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
            isOfficial: true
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
            isOfficial: true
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
            isOfficial: true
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
            isOfficial: true
        ),
    ]

    private struct FeedEnvelope: Decodable {
        let items: [EdgeMarketplaceItem]?
        let plugins: [EdgeMarketplaceItem]?
    }

    /// Manually fetches a remote `https://`-only JSON marketplace index (`<= 512 KB`, 10s timeout).
    /// Never called automatically in the background.
    public static func fetchRemoteIndex(
        from url: URL,
        session: URLSession? = nil
    ) async throws -> [EdgeMarketplaceItem] {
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

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await activeSession.data(for: request)
        } catch {
            throw EdgeMarketplaceError.feedFetchFailed(error.localizedDescription)
        }

        if let httpResponse = response as? HTTPURLResponse {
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
        return try decodeFeedJSON(data)
    }

    public static func decodeFeedJSON(_ data: Data) throws -> [EdgeMarketplaceItem] {
        guard data.count <= maxFeedBytes else {
            throw EdgeMarketplaceError.feedResponseTooLarge(data.count)
        }
        let decoder = JSONDecoder()
        if let direct = try? decoder.decode([EdgeMarketplaceItem].self, from: data) {
            return direct
        }
        do {
            let envelope = try decoder.decode(FeedEnvelope.self, from: data)
            if let items = envelope.items { return items }
            if let plugins = envelope.plugins { return plugins }
            throw EdgeMarketplaceError.invalidFeedFormat("missing 'items' array")
        } catch let error as EdgeMarketplaceError {
            throw error
        } catch {
            throw EdgeMarketplaceError.invalidFeedFormat(error.localizedDescription)
        }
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

    /// Preflights, extracts to temp staging, validates `manifest.json`, and installs strictly as UNTRUSTED
    /// into `extensionsDirectory/<manifest.id>/`.
    @discardableResult
    public static func importExtensionArchive(
        from archiveURL: URL,
        into extensionsDirectory: URL = EdgeAppPaths.shared.extensionsDirectory,
        overwriteExisting: Bool = false
    ) throws -> EdgeExtensionDescriptor {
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

        try manager.createDirectory(at: extensionsDirectory, withIntermediateDirectories: true)
        let targetDir = extensionsDirectory.standardizedFileURL
            .appendingPathComponent(manifest.id, isDirectory: true)
        if manager.fileExists(atPath: targetDir.path) {
            if overwriteExisting {
                try manager.removeItem(at: targetDir)
            } else {
                throw EdgeMarketplaceError.io("Extension already exists: \(manifest.id)")
            }
        }
        try manager.copyItem(at: sourceRoot, to: targetDir)
        _ = EdgeExtensionTrustStore.purgePythonBytecodeCaches(in: targetDir)
        return EdgeExtensionDescriptor(rootURL: targetDir, manifest: manifest)
    }

    /// Installs a bundled/official template folder into `extensionsDirectory/<id>/` (strictly untrusted).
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

        try manager.createDirectory(at: extensionsDirectory, withIntermediateDirectories: true)
        let targetDir = extensionsDirectory.standardizedFileURL.appendingPathComponent(manifest.id, isDirectory: true)
        if manager.fileExists(atPath: targetDir.path) {
            if overwriteExisting {
                try manager.removeItem(at: targetDir)
            } else {
                throw EdgeMarketplaceError.io("Extension already exists: \(manifest.id)")
            }
        }
        try manager.copyItem(at: sourceDir, to: targetDir)
        _ = EdgeExtensionTrustStore.purgePythonBytecodeCaches(in: targetDir)
        return EdgeExtensionDescriptor(rootURL: targetDir, manifest: manifest)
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

    private static func locateExtensionRoot(in stagingDir: URL) throws -> URL {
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

    private static func verifyExtractedTreeSafe(at rootURL: URL) throws {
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
