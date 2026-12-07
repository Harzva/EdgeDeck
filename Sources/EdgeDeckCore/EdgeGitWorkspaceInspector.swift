import Foundation

// MARK: - 1. Project Git, Agent Marker & Shallow HTML Workbench Enrichment

public struct EdgeProjectGitMetadata: Equatable, Sendable {
    public let branch: String
    public let uncommittedCount: Int
    public let remoteURL: String?
    public let canonicalRepoSlug: String?

    public init(
        branch: String,
        uncommittedCount: Int,
        remoteURL: String? = nil,
        canonicalRepoSlug: String? = nil
    ) {
        self.branch = branch
        self.uncommittedCount = max(0, uncommittedCount)
        self.remoteURL = remoteURL
        self.canonicalRepoSlug = canonicalRepoSlug
    }

    public var isClean: Bool {
        uncommittedCount == 0
    }

    public var badgeLabel: String {
        if isClean {
            return "⎇ \(branch) · ✓"
        }
        return "⎇ \(branch) · ●\(uncommittedCount)"
    }

    public var badgeTone: String {
        isClean ? "ok" : "warn"
    }
}

public struct EdgeProjectWorkbenchHit: Equatable, Sendable {
    public let filePath: String
    public let relativeLabel: String

    public init(filePath: String, relativeLabel: String) {
        self.filePath = filePath
        self.relativeLabel = relativeLabel
    }
}

// MARK: - 2. Online ↔ Local Git Repository Comparison Models

public enum EdgeGitRepoBridgeState: String, CaseIterable, Identifiable, Sendable {
    case all
    case bridged
    case remoteOnly
    case localOnly

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .all: return "全部"
        case .bridged: return "已桥接"
        case .remoteOnly: return "仅线上"
        case .localOnly: return "仅本地"
        }
    }

    public var badgeTone: String {
        switch self {
        case .all: return "neutral"
        case .bridged: return "ok"
        case .remoteOnly: return "accent"
        case .localOnly: return "warn"
        }
    }
}

public struct EdgeGitComparedRepository: Equatable, Identifiable, Sendable {
    public let id: String
    public let displayName: String
    public let canonicalSlug: String?
    public let state: EdgeGitRepoBridgeState
    public let webURL: String?
    public let cloneURL: String?
    public let isPrivate: Bool?
    public let descriptionText: String?
    public let pushedAt: String?
    public let localPaths: [String]
    public let localBranch: String?
    public let uncommittedCount: Int

    public init(
        id: String,
        displayName: String,
        canonicalSlug: String?,
        state: EdgeGitRepoBridgeState,
        webURL: String? = nil,
        cloneURL: String? = nil,
        isPrivate: Bool? = nil,
        descriptionText: String? = nil,
        pushedAt: String? = nil,
        localPaths: [String] = [],
        localBranch: String? = nil,
        uncommittedCount: Int = 0
    ) {
        self.id = id
        self.displayName = displayName
        self.canonicalSlug = canonicalSlug
        self.state = state
        self.webURL = webURL
        self.cloneURL = cloneURL
        self.isPrivate = isPrivate
        self.descriptionText = descriptionText
        self.pushedAt = pushedAt
        self.localPaths = localPaths
        self.localBranch = localBranch
        self.uncommittedCount = max(0, uncommittedCount)
    }

    public var primaryLocalPath: String? {
        localPaths.first
    }
}

public struct EdgeGitRepoComparisonSnapshot: Equatable, Sendable {
    public let repositories: [EdgeGitComparedRepository]
    public let ghAvailable: Bool
    public let ghAuthenticated: Bool
    public let statusNote: String?
    public let sampledAt: Date

    public init(
        repositories: [EdgeGitComparedRepository],
        ghAvailable: Bool,
        ghAuthenticated: Bool,
        statusNote: String? = nil,
        sampledAt: Date = Date()
    ) {
        self.repositories = repositories
        self.ghAvailable = ghAvailable
        self.ghAuthenticated = ghAuthenticated
        self.statusNote = statusNote
        self.sampledAt = sampledAt
    }

    public func filtered(by filter: EdgeGitRepoBridgeState, query: String = "") -> [EdgeGitComparedRepository] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return repositories.filter { repo in
            if filter != .all && repo.state != filter {
                return false
            }
            guard !q.isEmpty else { return true }
            if repo.displayName.lowercased().contains(q) { return true }
            if let slug = repo.canonicalSlug?.lowercased(), slug.contains(q) { return true }
            if let desc = repo.descriptionText?.lowercased(), desc.contains(q) { return true }
            if let branch = repo.localBranch?.lowercased(), branch.contains(q) { return true }
            return repo.localPaths.contains { $0.lowercased().contains(q) }
        }
    }

    public func count(for filter: EdgeGitRepoBridgeState) -> Int {
        if filter == .all { return repositories.count }
        return repositories.filter { $0.state == filter }.count
    }
}

// MARK: - 3. Read-Only Git Identity, Conditional Dir Mapping & SSH Public Key Models

public struct EdgeGHAuthAccount: Equatable, Identifiable, Sendable {
    public var id: String { "\(host)|\(account)" }
    public let host: String
    public let account: String
    public let active: Bool
    public let gitProtocol: String

    public init(host: String, account: String, active: Bool, gitProtocol: String) {
        self.host = host
        self.account = account
        self.active = active
        self.gitProtocol = gitProtocol
    }
}

public struct EdgeGitConditionalMapping: Equatable, Identifiable, Sendable {
    public var id: String { "\(gitDirPattern)|\(includedConfigPath)" }
    public let gitDirPattern: String
    public let includedConfigPath: String
    public let resolvedName: String?
    public let resolvedEmail: String?

    public init(
        gitDirPattern: String,
        includedConfigPath: String,
        resolvedName: String? = nil,
        resolvedEmail: String? = nil
    ) {
        self.gitDirPattern = gitDirPattern
        self.includedConfigPath = includedConfigPath
        self.resolvedName = resolvedName
        self.resolvedEmail = resolvedEmail
    }
}

public struct EdgeSSHPublicKeySummary: Equatable, Identifiable, Sendable {
    public var id: String { filename }
    public let filename: String
    public let algorithm: String
    public let comment: String
    public let fingerprintSHA256: String

    public init(
        filename: String,
        algorithm: String,
        comment: String,
        fingerprintSHA256: String
    ) {
        self.filename = filename
        self.algorithm = algorithm
        self.comment = comment
        self.fingerprintSHA256 = fingerprintSHA256
    }
}

public struct EdgeSSHHostAlias: Equatable, Identifiable, Sendable {
    public var id: String { hostAlias }
    public let hostAlias: String
    public let hostName: String?
    public let user: String?
    public let identityKeyName: String?

    public init(
        hostAlias: String,
        hostName: String? = nil,
        user: String? = nil,
        identityKeyName: String? = nil
    ) {
        self.hostAlias = hostAlias
        self.hostName = hostName
        self.user = user
        self.identityKeyName = identityKeyName
    }
}

public struct EdgeGitIdentityAndKeysSnapshot: Equatable, Sendable {
    public let ghAccounts: [EdgeGHAuthAccount]
    public let ghStatusNote: String?
    public let globalUserName: String?
    public let globalUserEmail: String?
    public let conditionalMappings: [EdgeGitConditionalMapping]
    public let sshPublicKeys: [EdgeSSHPublicKeySummary]
    public let sshHostAliases: [EdgeSSHHostAlias]
    public let sampledAt: Date

    public init(
        ghAccounts: [EdgeGHAuthAccount] = [],
        ghStatusNote: String? = nil,
        globalUserName: String? = nil,
        globalUserEmail: String? = nil,
        conditionalMappings: [EdgeGitConditionalMapping] = [],
        sshPublicKeys: [EdgeSSHPublicKeySummary] = [],
        sshHostAliases: [EdgeSSHHostAlias] = [],
        sampledAt: Date = Date()
    ) {
        self.ghAccounts = ghAccounts
        self.ghStatusNote = ghStatusNote
        self.globalUserName = globalUserName
        self.globalUserEmail = globalUserEmail
        self.conditionalMappings = conditionalMappings
        self.sshPublicKeys = sshPublicKeys
        self.sshHostAliases = sshHostAliases
        self.sampledAt = sampledAt
    }
}

// MARK: - 4. Zero-TCC, Zero-Private-Key Git & Project Inspector

public enum EdgeGitWorkspaceInspector {
    public static let shallowWorkbenchSubdirectories: [String] = [
        "docs", "public", "workbench", "site", "website", "dist",
    ]

    private static let tccProtectedHomeSubdirs: Set<String> = [
        "desktop", "documents", "downloads", "movies", "music", "pictures", "library",
    ]

    private static let safeDevHomeSubdirs: [String] = [
        "Projects", "Developer", "Code", "Workspace", "Work", "Repos", "GitHub", "Builds", "src",
    ]

    /// Canonicalizes GitHub / Git remote URLs (`https://github.com/Owner/Repo.git`, `git@github.com:Owner/Repo.git`,
    /// `ssh://git@github.com/Owner/Repo`) into `Owner/Repo`.
    public static func canonicalRepoSlug(from rawURL: String?) -> String? {
        guard var trimmed = rawURL?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        if trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        if trimmed.lowercased().hasSuffix(".git") {
            trimmed = String(trimmed.dropLast(4))
        }

        // SCP-style SSH: git@github.com:Owner/Repo or git@github-alias:Owner/Repo
        if !trimmed.contains("://"), let colonIdx = trimmed.firstIndex(of: ":") {
            let hostPart = String(trimmed[..<colonIdx]).lowercased()
            let pathPart = String(trimmed[trimmed.index(after: colonIdx)...])
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if hostPart.contains("github") || hostPart.hasPrefix("git@") {
                let comps = pathPart.split(separator: "/").map(String.init)
                if comps.count >= 2 {
                    return "\(comps[comps.count - 2])/\(comps[comps.count - 1])"
                }
            }
        }

        if let url = URL(string: trimmed) {
            let comps = url.path.split(separator: "/").map(String.init)
            if comps.count >= 2 {
                return "\(comps[comps.count - 2])/\(comps[comps.count - 1])"
            }
        }
        return nil
    }

    /// Detects project-root AI agent markers without reading any credentials.
    public static func detectProjectMarkerBadges(at projectURL: URL) -> [(id: String, label: String, tone: String)] {
        let fm = FileManager.default
        let specs: [(marker: String, id: String, label: String, tone: String)] = [
            (".codex", "codex", "Codex", "ok"),
            (".claude", "claude", "Claude", "warn"),
            ("CLAUDE.md", "claude", "Claude", "warn"),
            (".gemini", "antigravity", "Antigravity", "accent"),
            (".opencode", "opencode", "OpenCode", "info"),
            (".kimi", "kimi", "Kimi", "violet"),
            (".kimi-code", "kimi", "Kimi", "violet"),
            ("AGENTS.md", "agents-md", "AGENTS.md", "neutral"),
        ]
        var seen: Set<String> = []
        var found: [(id: String, label: String, tone: String)] = []
        for spec in specs {
            let candidate = projectURL.appendingPathComponent(spec.marker)
            if fm.fileExists(atPath: candidate.path), seen.insert(spec.id).inserted {
                found.append((spec.id, spec.label, spec.tone))
            }
        }
        return found
    }

    /// Shallowly probes project root + 1-level static folders (`docs/`, `public/`, `workbench/`, `site/`, `website/`, `dist/`)
    /// for `index.html`, `*workbench*.html`, or `*dashboard*.html`, skipping `node_modules` and `.git`.
    public static func detectProjectWorkbenchHTML(at projectURL: URL) -> EdgeProjectWorkbenchHit? {
        let fm = FileManager.default
        let rootPath = projectURL.standardizedFileURL.path

        func matchHTML(in dirURL: URL, relPrefix: String) -> EdgeProjectWorkbenchHit? {
            guard let entries = try? fm.contentsOfDirectory(
                at: dirURL,
                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            ) else {
                return nil
            }
            let sorted = entries.sorted { lhs, rhs in
                let lName = lhs.lastPathComponent.lowercased()
                let rName = rhs.lastPathComponent.lowercased()
                let lScore = lName == "index.html" ? 0 : (lName.contains("workbench") ? 1 : 2)
                let rScore = rName == "index.html" ? 0 : (rName.contains("workbench") ? 1 : 2)
                if lScore != rScore { return lScore < rScore }
                return lName < rName
            }
            for item in sorted {
                let vals = try? item.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard vals?.isSymbolicLink != true, vals?.isRegularFile == true else { continue }
                let lower = item.lastPathComponent.lowercased()
                guard lower.hasSuffix(".html") || lower.hasSuffix(".htm") else { continue }
                if lower == "index.html"
                    || lower == "index.htm"
                    || lower.contains("workbench")
                    || lower.contains("dashboard") {
                    let full = item.standardizedFileURL.path
                    guard full.hasPrefix(rootPath + "/") else { continue }
                    let label = relPrefix.isEmpty ? item.lastPathComponent : "\(relPrefix)/\(item.lastPathComponent)"
                    return EdgeProjectWorkbenchHit(filePath: full, relativeLabel: label)
                }
            }
            return nil
        }

        if let rootHit = matchHTML(in: projectURL, relPrefix: "") {
            return rootHit
        }
        for sub in shallowWorkbenchSubdirectories {
            let subURL = projectURL.appendingPathComponent(sub, isDirectory: true)
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: subURL.path, isDirectory: &isDir), isDir.boolValue {
                let vals = try? subURL.resourceValues(forKeys: [.isSymbolicLinkKey])
                guard vals?.isSymbolicLink != true else { continue }
                if let subHit = matchHTML(in: subURL, relPrefix: sub) {
                    return subHit
                }
            }
        }
        return nil
    }

    /// Resolves the effective `.git` directory (supporting both standard `.git/` directories and `.git` worktree files).
    public static func resolveGitDir(for projectURL: URL) -> URL? {
        let dotGit = projectURL.appendingPathComponent(".git")
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dotGit.path, isDirectory: &isDir) else {
            return nil
        }
        if isDir.boolValue {
            let headURL = dotGit.appendingPathComponent("HEAD")
            return FileManager.default.fileExists(atPath: headURL.path) ? dotGit : nil
        }
        guard let raw = try? String(contentsOf: dotGit, encoding: .utf8) else { return nil }
        for line in raw.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.lowercased().hasPrefix("gitdir:") {
                let relOrAbs = trimmed.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
                let resolved = relOrAbs.hasPrefix("/")
                    ? URL(fileURLWithPath: relOrAbs)
                    : projectURL.appendingPathComponent(relOrAbs).standardizedFileURL
                if FileManager.default.fileExists(atPath: resolved.appendingPathComponent("HEAD").path) {
                    return resolved
                }
            }
        }
        return nil
    }

    /// Fast read-only Git metadata inspection (`GIT_TERMINAL_PROMPT=0`, zero network, zero credential prompts).
    public static func inspectGitRepository(
        at projectURL: URL,
        includePorcelainStatus: Bool = true
    ) -> EdgeProjectGitMetadata? {
        guard let gitDir = resolveGitDir(for: projectURL) else { return nil }
        let headURL = gitDir.appendingPathComponent("HEAD")
        guard let rawHead = try? String(contentsOf: headURL, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !rawHead.isEmpty else {
            return nil
        }

        let branch: String
        if rawHead.hasPrefix("ref: refs/heads/") {
            branch = String(rawHead.dropFirst("ref: refs/heads/".count))
        } else if rawHead.hasPrefix("ref: ") {
            branch = URL(fileURLWithPath: String(rawHead.dropFirst("ref: ".count))).lastPathComponent
        } else {
            branch = String(rawHead.prefix(7))
        }

        let commonConfigURL: URL = {
            let commondirFile = gitDir.appendingPathComponent("commondir")
            if let rel = try? String(contentsOf: commondirFile, encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines),
               !rel.isEmpty {
                let common = rel.hasPrefix("/")
                    ? URL(fileURLWithPath: rel)
                    : gitDir.appendingPathComponent(rel).standardizedFileURL
                let candidate = common.appendingPathComponent("config")
                if FileManager.default.fileExists(atPath: candidate.path) {
                    return candidate
                }
            }
            return gitDir.appendingPathComponent("config")
        }()

        let remoteURL = parseOriginRemoteURL(fromGitConfigAt: commonConfigURL)
        let slug = canonicalRepoSlug(from: remoteURL)

        var dirtyCount = 0
        if includePorcelainStatus, FileManager.default.isExecutableFile(atPath: "/usr/bin/git") {
            let out = runBoundedCommand(
                executable: "/usr/bin/git",
                arguments: ["-C", projectURL.path, "status", "--porcelain", "--untracked-files=normal"],
                timeoutSeconds: 1.5
            )
            if out.exitCode == 0 {
                dirtyCount = out.stdout
                    .split(whereSeparator: \.isNewline)
                    .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                    .count
            }
        }

        return EdgeProjectGitMetadata(
            branch: branch,
            uncommittedCount: dirtyCount,
            remoteURL: remoteURL,
            canonicalRepoSlug: slug
        )
    }

    public static func parseOriginRemoteURL(fromGitConfigAt configURL: URL) -> String? {
        guard let content = try? String(contentsOf: configURL, encoding: .utf8) else { return nil }
        var inOriginRemote = false
        var fallbackRemoteURL: String?

        for rawLine in content.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix(";") { continue }
            if line.hasPrefix("[") && line.hasSuffix("]") {
                let lower = line.lowercased()
                inOriginRemote = lower.contains("remote \"origin\"")
                continue
            }
            if let eqIdx = line.firstIndex(of: "=") {
                let key = line[..<eqIdx].trimmingCharacters(in: .whitespaces).lowercased()
                let val = line[line.index(after: eqIdx)...]
                    .trimmingCharacters(in: .whitespaces)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                if key == "url" && !val.isEmpty {
                    if inOriginRemote {
                        return val
                    }
                    if fallbackRemoteURL == nil {
                        fallbackRemoteURL = val
                    }
                }
            }
        }
        return fallbackRemoteURL
    }

    // MARK: - Online ↔ Local Repository Comparison

    public static func buildRepoComparisonSnapshot(
        knownProjectPaths: [String],
        extraScanDirs: [String] = [],
        homeDirectoryURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        ghRepoJSONOverride: String? = nil
    ) -> EdgeGitRepoComparisonSnapshot {
        let localPaths = discoverSafeLocalGitRepoPaths(
            seedPaths: knownProjectPaths,
            extraScanDirs: extraScanDirs,
            homeDirectoryURL: homeDirectoryURL
        )

        struct LocalEntry {
            let path: String
            let name: String
            let meta: EdgeProjectGitMetadata
        }

        var localEntries: [LocalEntry] = []
        for path in localPaths {
            let url = URL(fileURLWithPath: path)
            if let meta = inspectGitRepository(at: url, includePorcelainStatus: true) {
                localEntries.append(LocalEntry(path: path, name: url.lastPathComponent, meta: meta))
            }
        }

        let ghAvailable: Bool
        let ghAuthenticated: Bool
        let statusNote: String?
        let remoteRepos: [ParsedRemoteRepo]

        if let overrideJSON = ghRepoJSONOverride {
            ghAvailable = true
            ghAuthenticated = true
            statusNote = nil
            remoteRepos = parseGHRepoListJSON(overrideJSON)
        } else if let ghBin = resolveGHExecutable(homeDirectoryURL: homeDirectoryURL) {
            ghAvailable = true
            let res = runBoundedCommand(
                executable: ghBin,
                arguments: [
                    "repo", "list", "--limit", "100",
                    "--json", "nameWithOwner,url,isPrivate,pushedAt,description",
                ],
                timeoutSeconds: 4.5
            )
            if res.exitCode == 0 {
                ghAuthenticated = true
                statusNote = nil
                remoteRepos = parseGHRepoListJSON(res.stdout)
            } else {
                ghAuthenticated = false
                statusNote = "gh 未登录或网络离线，当前仅展示本机 Git 仓库（可在终端执行 gh auth login）"
                remoteRepos = []
            }
        } else {
            ghAvailable = false
            ghAuthenticated = false
            statusNote = "未检测到 GitHub CLI（gh），当前展示本机 Git 仓库"
            remoteRepos = []
        }

        var localBySlug: [String: [LocalEntry]] = [:]
        var sluglessLocals: [LocalEntry] = []
        for item in localEntries {
            if let slug = item.meta.canonicalRepoSlug {
                localBySlug[slug.lowercased(), default: []].append(item)
            } else {
                sluglessLocals.append(item)
            }
        }

        var merged: [EdgeGitComparedRepository] = []
        var matchedSlugKeys: Set<String> = []

        for remote in remoteRepos {
            let key = remote.nameWithOwner.lowercased()
            if let locals = localBySlug[key], !locals.isEmpty {
                matchedSlugKeys.insert(key)
                let primary = locals[0]
                let maxDirty = locals.map(\.meta.uncommittedCount).max() ?? 0
                merged.append(
                    EdgeGitComparedRepository(
                        id: "bridged:\(key)",
                        displayName: remote.nameWithOwner,
                        canonicalSlug: remote.nameWithOwner,
                        state: .bridged,
                        webURL: remote.url,
                        cloneURL: "https://github.com/\(remote.nameWithOwner).git",
                        isPrivate: remote.isPrivate,
                        descriptionText: remote.descriptionText,
                        pushedAt: remote.pushedAt,
                        localPaths: locals.map(\.path),
                        localBranch: primary.meta.branch,
                        uncommittedCount: maxDirty
                    )
                )
            } else {
                merged.append(
                    EdgeGitComparedRepository(
                        id: "remote:\(key)",
                        displayName: remote.nameWithOwner,
                        canonicalSlug: remote.nameWithOwner,
                        state: .remoteOnly,
                        webURL: remote.url,
                        cloneURL: "https://github.com/\(remote.nameWithOwner).git",
                        isPrivate: remote.isPrivate,
                        descriptionText: remote.descriptionText,
                        pushedAt: remote.pushedAt
                    )
                )
            }
        }

        for (key, locals) in localBySlug where !matchedSlugKeys.contains(key) {
            guard let primary = locals.first else { continue }
            let slug = primary.meta.canonicalRepoSlug ?? primary.name
            let webURL: String? = {
                guard let raw = primary.meta.remoteURL else { return nil }
                if raw.lowercased().contains("github.com"), let s = primary.meta.canonicalRepoSlug {
                    return "https://github.com/\(s)"
                }
                return raw.hasPrefix("https://") ? raw : nil
            }()
            merged.append(
                EdgeGitComparedRepository(
                    id: "local-slug:\(key)",
                    displayName: slug,
                    canonicalSlug: primary.meta.canonicalRepoSlug,
                    state: .localOnly,
                    webURL: webURL,
                    localPaths: locals.map(\.path),
                    localBranch: primary.meta.branch,
                    uncommittedCount: locals.map(\.meta.uncommittedCount).max() ?? 0
                )
            )
        }

        for local in sluglessLocals {
            merged.append(
                EdgeGitComparedRepository(
                    id: "local-path:\(local.path)",
                    displayName: local.name,
                    canonicalSlug: nil,
                    state: .localOnly,
                    localPaths: [local.path],
                    localBranch: local.meta.branch,
                    uncommittedCount: local.meta.uncommittedCount
                )
            )
        }

        merged.sort { lhs, rhs in
            let order: (EdgeGitRepoBridgeState) -> Int = { st in
                switch st {
                case .bridged: return 0
                case .localOnly: return 1
                case .remoteOnly: return 2
                case .all: return 3
                }
            }
            let lo = order(lhs.state)
            let ro = order(rhs.state)
            if lo != ro { return lo < ro }
            return lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
        }

        return EdgeGitRepoComparisonSnapshot(
            repositories: merged,
            ghAvailable: ghAvailable,
            ghAuthenticated: ghAuthenticated,
            statusNote: statusNote
        )
    }

    // MARK: - Strictly Read-Only Identity & SSH Public Key Inspector (Zero Private Key Reads)

    public static func inspectIdentityAndKeys(
        homeDirectoryURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        ghAuthStatusOverride: String? = nil,
        fingerprintResolver: ((URL) -> String?)? = nil
    ) -> EdgeGitIdentityAndKeysSnapshot {
        let home = homeDirectoryURL.standardizedFileURL

        // 1. GitHub CLI login state (NEVER --show-token, plus explicit token redaction)
        let ghAccounts: [EdgeGHAuthAccount]
        let ghStatusNote: String?
        if let overrideText = ghAuthStatusOverride {
            ghAccounts = parseGHAuthStatusOutput(overrideText)
            ghStatusNote = ghAccounts.isEmpty ? "未检测到已登录的 GitHub CLI 账号" : nil
        } else if let ghBin = resolveGHExecutable(homeDirectoryURL: home) {
            let res = runBoundedCommand(
                executable: ghBin,
                arguments: ["auth", "status"],
                timeoutSeconds: 3.0
            )
            let combined = sanitizeSensitiveTokens("\(res.stdout)\n\(res.stderr)")
            let parsed = parseGHAuthStatusOutput(combined)
            ghAccounts = parsed
            ghStatusNote = parsed.isEmpty ? "GitHub CLI 尚未登录（可在终端运行 gh auth login）" : nil
        } else {
            ghAccounts = []
            ghStatusNote = "本机未安装 GitHub CLI（gh）"
        }

        // 2. ~/.gitconfig global user & conditional [includeIf "gitdir:..."] mappings
        let gitconfigURL = home.appendingPathComponent(".gitconfig")
        let parsedGitConfig = parseGitConfigIdentityAndIncludes(
            at: gitconfigURL,
            homeDirectoryURL: home
        )

        // 3. ~/.ssh/*.pub ONLY (STRICTLY NEVER read private keys!) + ~/.ssh/config Host blocks
        let sshDir = home.appendingPathComponent(".ssh", isDirectory: true)
        let publicKeys = scanSSHPublicKeysOnly(
            in: sshDir,
            fingerprintResolver: fingerprintResolver
        )
        let hostAliases = parseSSHConfigHostAliases(at: sshDir.appendingPathComponent("config"))

        return EdgeGitIdentityAndKeysSnapshot(
            ghAccounts: ghAccounts,
            ghStatusNote: ghStatusNote,
            globalUserName: parsedGitConfig.userName,
            globalUserEmail: parsedGitConfig.userEmail,
            conditionalMappings: parsedGitConfig.mappings,
            sshPublicKeys: publicKeys,
            sshHostAliases: hostAliases
        )
    }

    public static func parseGHAuthStatusOutput(_ raw: String) -> [EdgeGHAuthAccount] {
        let clean = sanitizeSensitiveTokens(raw)
        let lines = clean.split(whereSeparator: \.isNewline).map {
            $0.trimmingCharacters(in: .whitespaces)
        }

        var accounts: [EdgeGHAuthAccount] = []
        var currentHost = "github.com"
        var pendingAccount: String?
        var pendingActive = true
        var pendingProto = "https"

        func flushPending() {
            guard let acct = pendingAccount, !acct.isEmpty else { return }
            accounts.append(
                EdgeGHAuthAccount(
                    host: currentHost,
                    account: acct,
                    active: pendingActive,
                    gitProtocol: pendingProto
                )
            )
            pendingAccount = nil
            pendingActive = false
            pendingProto = "https"
        }

        for line in lines {
            if !line.contains(" ") && line.contains(".") && !line.hasPrefix("-") && !line.hasPrefix("✓") {
                flushPending()
                currentHost = line
                continue
            }
            if let range = line.range(of: "Logged in to ") {
                flushPending()
                let rest = String(line[range.upperBound...])
                let parts = rest.split(separator: " ").map(String.init)
                if let hostCandidate = parts.first, hostCandidate.contains(".") {
                    currentHost = hostCandidate
                }
                if let acctIdx = parts.firstIndex(of: "account"), acctIdx + 1 < parts.count {
                    pendingAccount = parts[acctIdx + 1].trimmingCharacters(in: CharacterSet(charactersIn: "()"))
                } else if let asIdx = parts.firstIndex(of: "as"), asIdx + 1 < parts.count {
                    pendingAccount = parts[asIdx + 1].trimmingCharacters(in: CharacterSet(charactersIn: "()"))
                }
                pendingActive = !line.lowercased().contains("inactive")
                continue
            }
            let lower = line.lowercased()
            if lower.contains("active account:") {
                pendingActive = lower.contains("true")
            } else if lower.contains("git operations protocol:") {
                if let colon = line.firstIndex(of: ":") {
                    let proto = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                    if !proto.isEmpty { pendingProto = proto }
                }
            }
        }
        flushPending()
        return accounts
    }

    public static func sanitizeSensitiveTokens(_ raw: String) -> String {
        let patterns = [
            #"gh[pousr]_[A-Za-z0-9_]{12,}"#,
            #"github_pat_[A-Za-z0-9_]{12,}"#,
            #"sk-[A-Za-z0-9_-]{16,}"#,
        ]
        var text = raw
        for pat in patterns {
            if let re = try? NSRegularExpression(pattern: pat) {
                let nsRange = NSRange(location: 0, length: (text as NSString).length)
                text = re.stringByReplacingMatches(in: text, range: nsRange, withTemplate: "[REDACTED]")
            }
        }
        return text
    }

    public static func parseGitConfigIdentityAndIncludes(
        at gitconfigURL: URL,
        homeDirectoryURL: URL
    ) -> (userName: String?, userEmail: String?, mappings: [EdgeGitConditionalMapping]) {
        guard let content = try? String(contentsOf: gitconfigURL, encoding: .utf8) else {
            return (nil, nil, [])
        }
        var userName: String?
        var userEmail: String?
        var mappings: [EdgeGitConditionalMapping] = []

        enum Section {
            case none
            case user
            case includeIf(pattern: String)
        }
        var section: Section = .none

        for rawLine in content.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix(";") { continue }
            if line.hasPrefix("[") && line.hasSuffix("]") {
                let inner = String(line.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
                if inner.lowercased() == "user" {
                    section = .user
                } else if inner.lowercased().hasPrefix("includeif") {
                    if let firstQuote = inner.firstIndex(of: "\""),
                       let lastQuote = inner.lastIndex(of: "\""),
                       firstQuote < lastQuote {
                        let quoted = String(inner[inner.index(after: firstQuote)..<lastQuote])
                        let cleanedPattern = quoted
                            .replacingOccurrences(of: "gitdir/i:", with: "")
                            .replacingOccurrences(of: "gitdir:", with: "")
                        section = .includeIf(pattern: cleanedPattern)
                    } else {
                        section = .none
                    }
                } else {
                    section = .none
                }
                continue
            }

            guard let eqIdx = line.firstIndex(of: "=") else { continue }
            let key = line[..<eqIdx].trimmingCharacters(in: .whitespaces).lowercased()
            let val = line[line.index(after: eqIdx)...]
                .trimmingCharacters(in: .whitespaces)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\""))

            switch section {
            case .user:
                if key == "name", !val.isEmpty { userName = val }
                if key == "email", !val.isEmpty { userEmail = val }
            case let .includeIf(pattern):
                if key == "path", !val.isEmpty {
                    let expanded: URL = {
                        if val.hasPrefix("~/") {
                            return homeDirectoryURL.appendingPathComponent(String(val.dropFirst(2)))
                        }
                        if val.hasPrefix("/") {
                            return URL(fileURLWithPath: val)
                        }
                        return gitconfigURL.deletingLastPathComponent().appendingPathComponent(val)
                    }()
                    let sub = parseSimpleGitUserBlock(at: expanded)
                    let displayPath = val.hasPrefix(homeDirectoryURL.path)
                        ? "~" + val.dropFirst(homeDirectoryURL.path.count)
                        : val
                    mappings.append(
                        EdgeGitConditionalMapping(
                            gitDirPattern: pattern,
                            includedConfigPath: displayPath,
                            resolvedName: sub.name,
                            resolvedEmail: sub.email
                        )
                    )
                }
            case .none:
                break
            }
        }
        return (userName, userEmail, mappings)
    }

    /// Reads ONLY `*.pub` files inside `~/.ssh` — strictly rejects any file without a `.pub` extension!
    public static func scanSSHPublicKeysOnly(
        in sshDirectoryURL: URL,
        fingerprintResolver: ((URL) -> String?)? = nil
    ) -> [EdgeSSHPublicKeySummary] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: sshDirectoryURL,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var summaries: [EdgeSSHPublicKeySummary] = []
        for url in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            // HARD SECURITY INVARIANT: ONLY inspect files whose extension is strictly `.pub`.
            guard url.pathExtension.lowercased() == "pub" else { continue }
            let vals = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard vals?.isSymbolicLink != true, vals?.isRegularFile == true else { continue }
            guard let raw = try? String(contentsOf: url, encoding: .utf8) else { continue }
            guard let firstLine = raw.split(whereSeparator: \.isNewline).first else { continue }
            let parts = firstLine.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard parts.count >= 2 else { continue }
            let algo = String(parts[0])
            guard algo.hasPrefix("ssh-") || algo.hasPrefix("ecdsa-") || algo.hasPrefix("sk-") else {
                continue
            }
            let comment = parts.count >= 3 ? String(parts[2]).trimmingCharacters(in: .whitespaces) : "—"
            let fp = fingerprintResolver?(url) ?? computeSSHKeyFingerprint(pubFileURL: url) ?? "SHA256:—"
            summaries.append(
                EdgeSSHPublicKeySummary(
                    filename: url.lastPathComponent,
                    algorithm: algo,
                    comment: comment,
                    fingerprintSHA256: fp
                )
            )
        }
        return summaries
    }

    public static func parseSSHConfigHostAliases(at configURL: URL) -> [EdgeSSHHostAlias] {
        guard let content = try? String(contentsOf: configURL, encoding: .utf8) else {
            return []
        }
        var results: [EdgeSSHHostAlias] = []
        var currentHosts: [String] = []
        var hostName: String?
        var user: String?
        var identityLeaf: String?

        func flush() {
            for alias in currentHosts where alias != "*" && !alias.contains("*") && !alias.contains("?") {
                results.append(
                    EdgeSSHHostAlias(
                        hostAlias: alias,
                        hostName: hostName,
                        user: user,
                        identityKeyName: identityLeaf
                    )
                )
            }
            currentHosts = []
            hostName = nil
            user = nil
            identityLeaf = nil
        }

        for rawLine in content.split(whereSeparator: \.isNewline) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            let tokens = trimmed.split(maxSplits: 1, whereSeparator: { $0 == " " || $0 == "\t" || $0 == "=" })
            guard tokens.count == 2 else { continue }
            let key = tokens[0].lowercased()
            let val = tokens[1].trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\""))

            if key == "host" {
                flush()
                currentHosts = val.split(whereSeparator: \.isWhitespace).map(String.init)
            } else if key == "hostname" {
                hostName = val
            } else if key == "user" {
                user = val
            } else if key == "identityfile" {
                // Expose ONLY the key leaf filename — never open or read the private key!
                identityLeaf = URL(fileURLWithPath: (val as NSString).expandingTildeInPath).lastPathComponent
            }
        }
        flush()
        return results
    }

    // MARK: - Private Helpers

    private struct ParsedRemoteRepo {
        let nameWithOwner: String
        let url: String
        let isPrivate: Bool
        let pushedAt: String?
        let descriptionText: String?
    }

    private static func parseGHRepoListJSON(_ rawJSON: String) -> [ParsedRemoteRepo] {
        guard let data = rawJSON.data(using: .utf8),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return []
        }
        var out: [ParsedRemoteRepo] = []
        for item in arr {
            guard let nameWithOwner = (item["nameWithOwner"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                  !nameWithOwner.isEmpty else {
                continue
            }
            let url = (item["url"] as? String) ?? "https://github.com/\(nameWithOwner)"
            let isPrivate = (item["isPrivate"] as? Bool) ?? false
            let pushedAt = item["pushedAt"] as? String
            let desc = (item["description"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            out.append(
                ParsedRemoteRepo(
                    nameWithOwner: nameWithOwner,
                    url: url,
                    isPrivate: isPrivate,
                    pushedAt: pushedAt,
                    descriptionText: (desc?.isEmpty == false) ? desc : nil
                )
            )
        }
        return out
    }

    private static func parseSimpleGitUserBlock(at url: URL) -> (name: String?, email: String?) {
        guard let content = try? String(contentsOf: url, encoding: .utf8) else { return (nil, nil) }
        var inUser = false
        var name: String?
        var email: String?
        for rawLine in content.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix(";") { continue }
            if line.hasPrefix("[") && line.hasSuffix("]") {
                inUser = line.dropFirst().dropLast().trimmingCharacters(in: .whitespaces).lowercased() == "user"
                continue
            }
            if inUser, let eq = line.firstIndex(of: "=") {
                let k = line[..<eq].trimmingCharacters(in: .whitespaces).lowercased()
                let v = line[line.index(after: eq)...]
                    .trimmingCharacters(in: .whitespaces)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                if k == "name", !v.isEmpty { name = v }
                if k == "email", !v.isEmpty { email = v }
            }
        }
        return (name, email)
    }

    private static func computeSSHKeyFingerprint(pubFileURL: URL) -> String? {
        guard pubFileURL.pathExtension.lowercased() == "pub",
              FileManager.default.isExecutableFile(atPath: "/usr/bin/ssh-keygen") else {
            return nil
        }
        let res = runBoundedCommand(
            executable: "/usr/bin/ssh-keygen",
            arguments: ["-lf", pubFileURL.path],
            timeoutSeconds: 1.5
        )
        guard res.exitCode == 0 else { return nil }
        for token in res.stdout.split(whereSeparator: \.isWhitespace) {
            if token.hasPrefix("SHA256:") || token.hasPrefix("MD5:") {
                return String(token)
            }
        }
        return nil
    }

    private static func resolveGHExecutable(homeDirectoryURL: URL) -> String? {
        let fm = FileManager.default
        let candidates = [
            "/opt/homebrew/bin/gh",
            "/usr/local/bin/gh",
            homeDirectoryURL.appendingPathComponent(".local/bin/gh").path,
            "/usr/bin/gh",
        ]
        for path in candidates where fm.isExecutableFile(atPath: path) {
            return path
        }
        if let envPath = ProcessInfo.processInfo.environment["PATH"] {
            for dir in envPath.split(separator: ":") {
                let cand = URL(fileURLWithPath: String(dir)).appendingPathComponent("gh").path
                if fm.isExecutableFile(atPath: cand) {
                    return cand
                }
            }
        }
        return nil
    }

    private static func discoverSafeLocalGitRepoPaths(
        seedPaths: [String],
        extraScanDirs: [String],
        homeDirectoryURL: URL
    ) -> [String] {
        let fm = FileManager.default
        let homeStd = homeDirectoryURL.standardizedFileURL.path
        var seen: Set<String> = []
        var result: [String] = []

        func isTCCProtected(_ path: String) -> Bool {
            guard path.hasPrefix(homeStd + "/") else { return false }
            let rel = path.dropFirst(homeStd.count + 1)
            if let firstSeg = rel.split(separator: "/").first {
                return tccProtectedHomeSubdirs.contains(firstSeg.lowercased())
            }
            return false
        }

        func addRepoIfValid(_ url: URL) {
            let std = url.standardizedFileURL.path
            guard !isTCCProtected(std) else { return }
            guard resolveGitDir(for: url) != nil else { return }
            if seen.insert(std).inserted {
                result.append(std)
            }
        }

        for raw in seedPaths {
            addRepoIfValid(URL(fileURLWithPath: (raw as NSString).expandingTildeInPath))
        }

        var roots: [URL] = []
        for sub in safeDevHomeSubdirs {
            roots.append(homeDirectoryURL.appendingPathComponent(sub, isDirectory: true))
        }
        for rawExtra in extraScanDirs {
            let expanded = (rawExtra as NSString).expandingTildeInPath
            roots.append(URL(fileURLWithPath: expanded, isDirectory: true))
        }
        let volumesURL = URL(fileURLWithPath: "/Volumes", isDirectory: true)
        if let vols = try? fm.contentsOfDirectory(at: volumesURL, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles]) {
            for vol in vols {
                let vals = try? vol.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard vals?.isDirectory == true, vals?.isSymbolicLink != true else { continue }
                for sub in ["Builds", "Projects", "Developer"] {
                    roots.append(vol.appendingPathComponent(sub, isDirectory: true))
                }
            }
        }

        var scannedDirs = 0
        for root in roots {
            let rootStd = root.standardizedFileURL.path
            guard !isTCCProtected(rootStd) else { continue }
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: rootStd, isDirectory: &isDir), isDir.boolValue else { continue }
            if resolveGitDir(for: root) != nil {
                addRepoIfValid(root)
                continue
            }
            guard let level1 = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles]) else {
                continue
            }
            for child in level1.prefix(80) {
                scannedDirs += 1
                if scannedDirs > 360 { break }
                let vals = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard vals?.isDirectory == true, vals?.isSymbolicLink != true else { continue }
                if resolveGitDir(for: child) != nil {
                    addRepoIfValid(child)
                }
            }
        }
        return result
    }

    private static func runBoundedCommand(
        executable: String,
        arguments: [String],
        timeoutSeconds: TimeInterval
    ) -> (exitCode: Int32, stdout: String, stderr: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        var env = ProcessInfo.processInfo.environment
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GH_PROMPT_DISABLED"] = "1"
        env["LC_ALL"] = "C.UTF-8"
        proc.environment = env

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        proc.standardInput = FileHandle.nullDevice

        let done = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in done.signal() }

        do {
            try proc.run()
        } catch {
            return (127, "", error.localizedDescription)
        }

        if done.wait(timeout: .now() + timeoutSeconds) == .timedOut {
            proc.terminate()
            _ = done.wait(timeout: .now() + 0.3)
            return (124, "", "Timed out")
        }

        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        return (
            proc.terminationStatus,
            String(data: outData, encoding: .utf8) ?? "",
            String(data: errData, encoding: .utf8) ?? ""
        )
    }
}
