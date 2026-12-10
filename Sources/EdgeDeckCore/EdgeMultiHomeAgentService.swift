import AppKit
import Foundation

public struct EdgeMultiHomeAppTarget: Equatable, Identifiable, Sendable {
    public let id: String
    public let label: String
    public let bundlePath: String?
    public let bundleIdentifier: String?

    public init(
        id: String,
        label: String,
        bundlePath: String?,
        bundleIdentifier: String? = nil
    ) {
        self.id = id
        self.label = label
        self.bundlePath = bundlePath
        self.bundleIdentifier = bundleIdentifier
    }

    public var isInstalled: Bool {
        bundlePath != nil
    }
}

public struct EdgeMultiHomeAccountEntry: Equatable, Identifiable, Sendable {
    public var id: String { "\(providerKey)|\(accountPath)" }
    public let providerKey: String
    public let name: String
    public let accountPath: String
    public let displayPath: String
    public let isDefault: Bool
    public let usesCodexHomeEnv: Bool
    public let cliHomePath: String?
    public let antigravityHomePath: String?
    public let antigravityUserDataPath: String?
    public let geminiDesktopHomePath: String?
    public let isHarvisLinked: Bool

    public init(
        providerKey: String,
        name: String,
        accountPath: String,
        displayPath: String,
        isDefault: Bool,
        usesCodexHomeEnv: Bool = false,
        cliHomePath: String? = nil,
        antigravityHomePath: String? = nil,
        antigravityUserDataPath: String? = nil,
        geminiDesktopHomePath: String? = nil,
        isHarvisLinked: Bool = false
    ) {
        self.providerKey = providerKey
        self.name = name
        self.accountPath = accountPath
        self.displayPath = displayPath
        self.isDefault = isDefault
        self.usesCodexHomeEnv = usesCodexHomeEnv
        self.cliHomePath = cliHomePath
        self.antigravityHomePath = antigravityHomePath
        self.antigravityUserDataPath = antigravityUserDataPath
        self.geminiDesktopHomePath = geminiDesktopHomePath
        self.isHarvisLinked = isHarvisLinked
    }

    public var effectiveCLIHomePath: String {
        cliHomePath ?? accountPath
    }

    public var effectiveAntigravityHomePath: String {
        antigravityHomePath ?? accountPath
    }

    public var effectiveAntigravityUserDataPath: String {
        antigravityUserDataPath
            ?? URL(fileURLWithPath: effectiveAntigravityHomePath, isDirectory: true)
                .appendingPathComponent(".antigravity-user-data", isDirectory: true)
                .path
    }

    public var effectiveGeminiDesktopHomePath: String {
        geminiDesktopHomePath ?? effectiveCLIHomePath
    }
}

public struct EdgeHarvisGoogleProfile: Equatable, Sendable {
    public let aliasKey: String
    public let emailAliasKey: String?
    public let displayName: String
    public let cliHomePath: String?
    public let antigravityHomePath: String?
    public let antigravityUserDataPath: String?
    public let geminiDesktopHomePath: String?
    public let discoverableWhenAbsent: Bool
}

public struct EdgeMultiHomeProviderGroup: Equatable, Identifiable, Sendable {
    public var id: String { providerKey }
    public let providerKey: String
    public let displayName: String
    public let cliBinaryName: String
    public let cliLabel: String
    public let cliExecutablePath: String?
    public let appTargets: [EdgeMultiHomeAppTarget]
    public let accounts: [EdgeMultiHomeAccountEntry]

    public init(
        providerKey: String,
        displayName: String,
        cliBinaryName: String,
        cliLabel: String,
        cliExecutablePath: String?,
        appTargets: [EdgeMultiHomeAppTarget],
        accounts: [EdgeMultiHomeAccountEntry]
    ) {
        self.providerKey = providerKey
        self.displayName = displayName
        self.cliBinaryName = cliBinaryName
        self.cliLabel = cliLabel
        self.cliExecutablePath = cliExecutablePath
        self.appTargets = appTargets
        self.accounts = accounts
    }

    public var isMultiAccount: Bool {
        accounts.count >= 2
    }

    public var primaryInstalledAppPath: String? {
        appTargets.first(where: { $0.bundlePath != nil })?.bundlePath
    }

    public var absorbedAppPaths: Set<String> {
        Set(
            appTargets.compactMap { target in
                guard let path = target.bundlePath else { return nil }
                return URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
            }
        )
    }
}

/// Native zero-TCC Multi-Home discovery & true multi-instance launcher for AI Agents.
public enum EdgeMultiHomeAgentService {
    public static let providerOrder: [String] = ["google", "codex", "claude", "kimi", "opencode"]

    private static let tccProtectedNames: Set<String> = [
        "desktop", "documents", "downloads", "movies", "music", "pictures",
    ]

    private static let cliSearchRelDirs: [String] = [
        ".local/bin", ".kimi-code/bin", ".opencode/bin", ".bun/bin", ".cargo/bin",
        ".claude/local", ".npm-global/bin", ".antigravity/bin",
    ]

    private static let systemBinDirs: [String] = [
        "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin",
    ]

    private struct ProviderSpec {
        let key: String
        let displayName: String
        let cliBinary: String
        let cliLabel: String
        let markers: [String]
        let isolatedRoots: [String]
    }

    private static let specs: [ProviderSpec] = [
        ProviderSpec(
            key: "google",
            displayName: "Google Antigravity",
            cliBinary: "agy",
            cliLabel: "AGY CLI",
            markers: [".gemini", ".agy", ".antigravity"],
            isolatedRoots: [".gemini-accounts", ".agy-accounts", ".antigravity-accounts"]
        ),
        ProviderSpec(
            key: "codex",
            displayName: "Codex",
            cliBinary: "codex",
            cliLabel: "CLI",
            markers: [".codex"],
            isolatedRoots: [".codex-managed-agent/accounts", ".codex-accounts"]
        ),
        ProviderSpec(
            key: "claude",
            displayName: "Claude",
            cliBinary: "claude",
            cliLabel: "CLI",
            markers: [".claude", ".claude.json"],
            isolatedRoots: [".claude-accounts"]
        ),
        ProviderSpec(
            key: "kimi",
            displayName: "Kimi",
            cliBinary: "kimi",
            cliLabel: "CLI",
            markers: [".kimi", ".kimi-code"],
            isolatedRoots: [".kimi-accounts"]
        ),
        ProviderSpec(
            key: "opencode",
            displayName: "OpenCode",
            cliBinary: "opencode",
            cliLabel: "CLI",
            markers: [".opencode", ".config/opencode"],
            isolatedRoots: [".opencode-accounts"]
        ),
    ]

    // MARK: - Discovery

    public static func discoverProviders(
        extraDirectoriesRaw: String = "",
        homeDirectoryURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        applicationDirectories: [URL]? = nil
    ) -> [EdgeMultiHomeProviderGroup] {
        let home = homeDirectoryURL.standardizedFileURL.resolvingSymlinksInPath()
        let appDirs = applicationDirectories ?? [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            home.appendingPathComponent("Applications", isDirectory: true),
        ]

        let extraRoots = parseSafeExtraRoots(extraDirectoriesRaw, homeURL: home)
        var groups: [EdgeMultiHomeProviderGroup] = []

        for spec in specs {
            let cliPath = resolveCLIExecutable(named: spec.cliBinary, homeURL: home)
            let appTargets = resolveAppTargets(for: spec.key, appDirs: appDirs, useWorkspaceFallback: applicationDirectories == nil)
            let anyAppInstalled = appTargets.contains(where: \.isInstalled)
            let hasDefaultMarkers = spec.markers.contains { markerExists(at: home, marker: $0) }

            var accounts: [EdgeMultiHomeAccountEntry] = []
            var seenPaths: Set<String> = []
            let harvisProfiles = (spec.key == "google") ? discoverHarvisGoogleProfiles(homeURL: home) : []
            var matchedProfileAliases: Set<String> = []

            func matchingHarvisProfile(for name: String) -> EdgeHarvisGoogleProfile? {
                guard spec.key == "google" else { return nil }
                let alias = normalizedGoogleAliasKey(name)
                guard !alias.isEmpty else { return nil }
                return harvisProfiles.first { profile in
                    profile.aliasKey == alias || profile.emailAliasKey == alias
                }
            }

            func appendAccount(url: URL, name: String, isDefault: Bool) {
                let canon = url.standardizedFileURL.resolvingSymlinksInPath()
                guard isSafeInsideHome(canon, homeURL: home) else { return }
                guard seenPaths.insert(canon.path).inserted else { return }
                let usesCodexEnv = (spec.key == "codex" && !isDefault && detectsDirectCodexHomeLayout(at: canon))
                let matchedProfile = isDefault ? nil : matchingHarvisProfile(for: name)
                if let matchedProfile {
                    matchedProfileAliases.insert(matchedProfile.aliasKey)
                }
                accounts.append(
                    EdgeMultiHomeAccountEntry(
                        providerKey: spec.key,
                        name: name,
                        accountPath: canon.path,
                        displayPath: abbreviatePath(canon.path, homePath: home.path),
                        isDefault: isDefault,
                        usesCodexHomeEnv: usesCodexEnv,
                        cliHomePath: matchedProfile?.cliHomePath,
                        antigravityHomePath: matchedProfile?.antigravityHomePath,
                        antigravityUserDataPath: matchedProfile?.antigravityUserDataPath,
                        geminiDesktopHomePath: matchedProfile?.geminiDesktopHomePath,
                        isHarvisLinked: matchedProfile != nil
                    )
                )
            }

            if cliPath != nil || anyAppInstalled || hasDefaultMarkers {
                appendAccount(url: home, name: "默认", isDefault: true)
            }

            for relRoot in spec.isolatedRoots {
                let rootURL = home.appendingPathComponent(relRoot, isDirectory: true)
                guard isSafeInsideHome(rootURL, homeURL: home) else { continue }
                for child in listSafeChildDirectories(of: rootURL, homeURL: home) {
                    appendAccount(url: child, name: child.lastPathComponent, isDefault: false)
                }
            }

            for extraRoot in extraRoots {
                let candidates = [extraRoot] + listSafeChildDirectories(of: extraRoot, homeURL: home)
                for cand in candidates {
                    let canon = cand.standardizedFileURL.resolvingSymlinksInPath()
                    guard canon.path != home.path, isSafeInsideHome(canon, homeURL: home) else { continue }
                    let matchesProvider: Bool = {
                        if spec.markers.contains(where: { markerExists(at: canon, marker: $0) }) {
                            return true
                        }
                        if spec.key == "codex" && detectsDirectCodexHomeLayout(at: canon) {
                            return true
                        }
                        return false
                    }()
                    if matchesProvider {
                        appendAccount(url: canon, name: canon.lastPathComponent, isDefault: false)
                    }
                }
            }

            if spec.key == "google" {
                for profile in harvisProfiles where profile.discoverableWhenAbsent {
                    guard !matchedProfileAliases.contains(profile.aliasKey) else { continue }
                    guard let primaryPath = profile.antigravityHomePath
                        ?? profile.cliHomePath
                        ?? profile.geminiDesktopHomePath else {
                        continue
                    }
                    let primaryURL = URL(fileURLWithPath: primaryPath, isDirectory: true)
                    let canon = primaryURL.standardizedFileURL.resolvingSymlinksInPath()
                    guard canon.path != home.path,
                          isSafeAccountDirectory(primaryURL, homeURL: home, allowUserOwnedVolume: true),
                          seenPaths.insert(canon.path).inserted else {
                        continue
                    }
                    matchedProfileAliases.insert(profile.aliasKey)
                    accounts.append(
                        EdgeMultiHomeAccountEntry(
                            providerKey: spec.key,
                            name: profile.displayName,
                            accountPath: canon.path,
                            displayPath: abbreviatePath(canon.path, homePath: home.path),
                            isDefault: false,
                            usesCodexHomeEnv: false,
                            cliHomePath: profile.cliHomePath,
                            antigravityHomePath: profile.antigravityHomePath,
                            antigravityUserDataPath: profile.antigravityUserDataPath,
                            geminiDesktopHomePath: profile.geminiDesktopHomePath,
                            isHarvisLinked: true
                        )
                    )
                }
            }

            guard !accounts.isEmpty else { continue }
            accounts.sort { lhs, rhs in
                if lhs.isDefault != rhs.isDefault { return lhs.isDefault && !rhs.isDefault }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }

            let resolvedTitle: String = {
                if spec.key == "codex",
                   let appPath = appTargets.first?.bundlePath {
                    let stem = URL(fileURLWithPath: appPath).deletingPathExtension().lastPathComponent
                    if stem.lowercased() == "chatgpt" {
                        return "Codex"
                    }
                }
                return spec.displayName
            }()

            groups.append(
                EdgeMultiHomeProviderGroup(
                    providerKey: spec.key,
                    displayName: resolvedTitle,
                    cliBinaryName: spec.cliBinary,
                    cliLabel: spec.cliLabel,
                    cliExecutablePath: cliPath,
                    appTargets: appTargets,
                    accounts: accounts
                )
            )
        }

        return groups
    }

    /// Detects whether a directory is a direct `CODEX_HOME` directory (containing `auth.json`,
    /// `.codex-global-state.sqlite`, `config.toml`, or `sessions/` directly at root rather than `.codex/`).
    public static func detectsDirectCodexHomeLayout(at accountURL: URL) -> Bool {
        let fm = FileManager.default
        if fm.fileExists(atPath: accountURL.appendingPathComponent(".codex").path) {
            return false
        }
        let directMarkers = [
            "auth.json",
            ".codex-global-state.sqlite",
            "config.toml",
            "sessions",
            "version.json",
        ]
        return directMarkers.contains { marker in
            fm.fileExists(atPath: accountURL.appendingPathComponent(marker).path)
        }
    }

    // MARK: - Dynamic App Resolution (Fixes Codex.app vs ChatGPT.app com.openai.codex)

    public static func resolveCodexDesktopBundle(
        appDirs: [URL],
        useWorkspaceFallback: Bool = true
    ) -> (path: String, bundleID: String?)? {
        let fm = FileManager.default
        // 1. Check explicit Codex.app first across appDirs
        for dir in appDirs {
            let codexCandidate = dir.appendingPathComponent("Codex.app", isDirectory: true)
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: codexCandidate.path, isDirectory: &isDir), isDir.boolValue {
                let bid = Bundle(url: codexCandidate)?.bundleIdentifier
                return (codexCandidate.standardizedFileURL.path, bid ?? "com.openai.codex")
            }
        }
        // 2. Check ChatGPT.app when its bundleIdentifier is com.openai.codex or com.openai.chat
        for dir in appDirs {
            let chatCandidate = dir.appendingPathComponent("ChatGPT.app", isDirectory: true)
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: chatCandidate.path, isDirectory: &isDir), isDir.boolValue {
                let bid = Bundle(url: chatCandidate)?.bundleIdentifier?.lowercased()
                if bid == "com.openai.codex" || bid == "com.openai.chat" || bid == nil {
                    return (chatCandidate.standardizedFileURL.path, bid)
                }
            }
        }
        // 3. LaunchServices bundle ID lookup for com.openai.codex
        if useWorkspaceFallback,
           let wsURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.openai.codex") {
            return (wsURL.standardizedFileURL.path, "com.openai.codex")
        }
        return nil
    }

    private static func resolveAppTargets(
        for providerKey: String,
        appDirs: [URL],
        useWorkspaceFallback: Bool
    ) -> [EdgeMultiHomeAppTarget] {
        func findBundle(named bundleName: String, fallbackBundleID: String?) -> (String, String?)? {
            let fm = FileManager.default
            for dir in appDirs {
                let cand = dir.appendingPathComponent(bundleName, isDirectory: true)
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: cand.path, isDirectory: &isDir), isDir.boolValue {
                    return (cand.standardizedFileURL.path, Bundle(url: cand)?.bundleIdentifier ?? fallbackBundleID)
                }
            }
            if useWorkspaceFallback,
               let bid = fallbackBundleID,
               let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid) {
                return (url.standardizedFileURL.path, bid)
            }
            return nil
        }

        switch providerKey {
        case "google":
            let ag = findBundle(named: "Antigravity.app", fallbackBundleID: "com.google.antigravity")
            let gm = findBundle(named: "Gemini.app", fallbackBundleID: nil)
            return [
                EdgeMultiHomeAppTarget(id: "antigravity", label: "Antigravity", bundlePath: ag?.0, bundleIdentifier: ag?.1),
                EdgeMultiHomeAppTarget(id: "gemini", label: "Gemini", bundlePath: gm?.0, bundleIdentifier: gm?.1),
            ]
        case "codex":
            let codex = resolveCodexDesktopBundle(appDirs: appDirs, useWorkspaceFallback: useWorkspaceFallback)
            return [
                EdgeMultiHomeAppTarget(id: "codex", label: "APP", bundlePath: codex?.path, bundleIdentifier: codex?.bundleID),
            ]
        case "claude":
            let cl = findBundle(named: "Claude.app", fallbackBundleID: "com.anthropic.claudefordesktop")
            return [
                EdgeMultiHomeAppTarget(id: "claude", label: "APP", bundlePath: cl?.0, bundleIdentifier: cl?.1),
            ]
        case "kimi":
            let km = findBundle(named: "Kimi.app", fallbackBundleID: nil)
            return [
                EdgeMultiHomeAppTarget(id: "kimi", label: "APP", bundlePath: km?.0, bundleIdentifier: km?.1),
            ]
        case "opencode":
            let oc = findBundle(named: "OpenCode.app", fallbackBundleID: nil)
            return [
                EdgeMultiHomeAppTarget(id: "opencode", label: "APP", bundlePath: oc?.0, bundleIdentifier: oc?.1),
            ]
        default:
            return []
        }
    }

    // MARK: - True Multi-Instance Launch Builders (Deterministic & Unit-Testable)

    /// Builds exact `/usr/bin/open` arguments for launching an isolated or default desktop AI Agent instance.
    public static func buildAppLaunchArguments(
        account: EdgeMultiHomeAccountEntry,
        appTarget: EdgeMultiHomeAppTarget,
        realHomeURL: URL = FileManager.default.homeDirectoryForCurrentUser
    ) throws -> [String] {
        let home = realHomeURL.standardizedFileURL.resolvingSymlinksInPath()
        let rawAcctURL = URL(fileURLWithPath: account.accountPath, isDirectory: true)
        guard isSafeAccountDirectory(rawAcctURL, homeURL: home, allowUserOwnedVolume: account.isHarvisLinked) else {
            throw EdgePinError.invalidRoute("拒绝：账号目录必须位于当前用户 HOME 内且不含受保护 TCC 目录")
        }
        let acctURL = rawAcctURL.standardizedFileURL.resolvingSymlinksInPath()
        guard let bundlePath = appTarget.bundlePath, !bundlePath.isEmpty else {
            throw EdgePinError.fileNotFound(appTarget.label)
        }

        if account.isDefault || acctURL.path == home.path {
            return ["/usr/bin/open", "-a", bundlePath]
        }

        if account.providerKey == "codex" && account.usesCodexHomeEnv {
            // Direct CODEX_HOME layout (e.g. ~/.codex-managed-agent/accounts/<acct>/auth.json):
            // inject CODEX_HOME while keeping real HOME intact so macOS Keychain & preferences stay valid.
            return [
                "/usr/bin/open",
                "-n",
                "--env", "CODEX_HOME=\(acctURL.path)",
                "--env", "HOME=\(home.path)",
                "-a", bundlePath,
            ]
        }

        if account.providerKey == "google" && appTarget.id == "antigravity" {
            let rawAGHome = URL(fileURLWithPath: account.effectiveAntigravityHomePath, isDirectory: true)
            let rawAGUserData = URL(fileURLWithPath: account.effectiveAntigravityUserDataPath, isDirectory: true)
            guard isSafeAccountDirectory(rawAGHome, homeURL: home, allowUserOwnedVolume: account.isHarvisLinked),
                  isSafeAccountDirectory(rawAGUserData, homeURL: home, allowUserOwnedVolume: account.isHarvisLinked) else {
                throw EdgePinError.invalidRoute("拒绝：Antigravity 账号目录越界或位于 TCC 目录")
            }
            let agHome = rawAGHome.standardizedFileURL.resolvingSymlinksInPath()
            let agUserData = rawAGUserData.standardizedFileURL.resolvingSymlinksInPath()
            return [
                "/usr/bin/open",
                "-n",
                "--env", "HOME=\(agHome.path)",
                "-a", bundlePath,
                "--args",
                "--user-data-dir=\(agUserData.path)",
            ]
        }

        if account.providerKey == "google" && appTarget.id == "gemini" {
            let rawGMHome = URL(fileURLWithPath: account.effectiveGeminiDesktopHomePath, isDirectory: true)
            guard isSafeAccountDirectory(rawGMHome, homeURL: home, allowUserOwnedVolume: account.isHarvisLinked) else {
                throw EdgePinError.invalidRoute("拒绝：Gemini 账号目录越界或位于 TCC 目录")
            }
            let gmHome = rawGMHome.standardizedFileURL.resolvingSymlinksInPath()
            return [
                "/usr/bin/open",
                "-n",
                "--env", "HOME=\(gmHome.path)",
                "--env", "CFFIXED_USER_HOME=\(gmHome.path)",
                "-a", bundlePath,
            ]
        }

        return [
            "/usr/bin/open",
            "-n",
            "--env", "HOME=\(acctURL.path)",
            "-a", bundlePath,
        ]
    }

    /// Writes a `0o700` `.command` Terminal launcher for an isolated or default CLI agent account.
    public static func writeCLILauncherScript(
        account: EdgeMultiHomeAccountEntry,
        cliExecutablePath: String,
        realHomeURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        cacheDirectory: URL = EdgeCLILauncher.defaultCacheDirectory
    ) throws -> URL {
        let home = realHomeURL.standardizedFileURL.resolvingSymlinksInPath()
        let rawAcctURL = URL(fileURLWithPath: account.accountPath, isDirectory: true)
        guard isSafeAccountDirectory(rawAcctURL, homeURL: home, allowUserOwnedVolume: account.isHarvisLinked) else {
            throw EdgePinError.invalidRoute("拒绝：账号目录越界或位于 TCC 目录")
        }
        let acctURL = rawAcctURL.standardizedFileURL.resolvingSymlinksInPath()
        guard FileManager.default.isExecutableFile(atPath: cliExecutablePath) else {
            throw EdgePinError.fileNotFound(cliExecutablePath)
        }

        let fm = FileManager.default
        try fm.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)

        let safeProvider = account.providerKey.filter { $0.isLetter || $0.isNumber || $0 == "-" }
        let safeAcct = account.name.map { ch -> Character in
            ch.isLetter || ch.isNumber || ch == "-" || ch == "_" ? ch : "-"
        }
        let acctSlug = String(safeAcct).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let scriptURL = cacheDirectory.appendingPathComponent(
            "multihome-\(safeProvider)-\(acctSlug.isEmpty ? "default" : acctSlug).command"
        )

        func shellQuote(_ s: String) -> String {
            "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }

        let envLines: String
        if account.isDefault || acctURL.path == home.path {
            envLines = "export HOME=\(shellQuote(home.path))\n"
        } else if account.providerKey == "codex" && account.usesCodexHomeEnv {
            envLines = "export HOME=\(shellQuote(home.path))\nexport CODEX_HOME=\(shellQuote(acctURL.path))\n"
        } else if account.providerKey == "google" {
            let rawCLIHome = URL(fileURLWithPath: account.effectiveCLIHomePath, isDirectory: true)
            guard isSafeAccountDirectory(rawCLIHome, homeURL: home, allowUserOwnedVolume: account.isHarvisLinked) else {
                throw EdgePinError.invalidRoute("拒绝：Google CLI 账号目录越界或位于 TCC 目录")
            }
            let cliHome = rawCLIHome.standardizedFileURL.resolvingSymlinksInPath()
            envLines = "export HOME=\(shellQuote(cliHome.path))\nexport CFFIXED_USER_HOME=\(shellQuote(cliHome.path))\n"
        } else {
            envLines = "export HOME=\(shellQuote(acctURL.path))\n"
        }

        let script = """
        #!/bin/zsh
        \(envLines)exec \(shellQuote(cliExecutablePath))
        """
        try Data(script.utf8).write(to: scriptURL, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)
        return scriptURL
    }

    public static func launchApp(
        account: EdgeMultiHomeAccountEntry,
        appTarget: EdgeMultiHomeAppTarget,
        realHomeURL: URL = FileManager.default.homeDirectoryForCurrentUser
    ) throws {
        let args = try buildAppLaunchArguments(account: account, appTarget: appTarget, realHomeURL: realHomeURL)
        guard let openBin = args.first else { return }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: openBin)
        proc.arguments = Array(args.dropFirst())
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try proc.run()
        proc.waitUntilExit()
        if proc.terminationStatus != 0 {
            throw EdgePinError.invalidRoute("启动 \(appTarget.label) 失败（退出码 \(proc.terminationStatus)）")
        }
    }

    public static func launchCLI(
        account: EdgeMultiHomeAccountEntry,
        cliExecutablePath: String,
        realHomeURL: URL = FileManager.default.homeDirectoryForCurrentUser
    ) throws {
        let scriptURL = try writeCLILauncherScript(
            account: account,
            cliExecutablePath: cliExecutablePath,
            realHomeURL: realHomeURL
        )
        NSWorkspace.shared.open(scriptURL)
    }

    // MARK: - Path Safety & HarvisBar Google Bridge Helpers

    public static func isSafeInsideHome(_ candidateURL: URL, homeURL: URL) -> Bool {
        let homeStd = homeURL.standardizedFileURL.resolvingSymlinksInPath().path
        let candStd = candidateURL.standardizedFileURL.resolvingSymlinksInPath().path
        if candStd == homeStd { return true }
        guard candStd.hasPrefix(homeStd + "/") else { return false }
        let rel = candStd.dropFirst(homeStd.count + 1)
        if let firstPart = rel.split(separator: "/").first {
            if tccProtectedNames.contains(firstPart.lowercased()) {
                return false
            }
        }
        return true
    }

    public static func isSafeAccountDirectory(
        _ candidateURL: URL,
        homeURL: URL,
        allowUserOwnedVolume: Bool = false
    ) -> Bool {
        let rawPath = candidateURL.path
        guard !rawPath.isEmpty,
              !rawPath.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              !candidateURL.pathComponents.contains("..") else {
            return false
        }
        if isSafeInsideHome(candidateURL, homeURL: homeURL) {
            return true
        }
        guard allowUserOwnedVolume else { return false }
        let fm = FileManager.default
        if let vals = try? candidateURL.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey]) {
            if vals.isSymbolicLink == true {
                return false
            }
        }
        let std = candidateURL.standardizedFileURL.resolvingSymlinksInPath()
        guard std.path.hasPrefix("/Volumes/"), std.pathComponents.count >= 4 else {
            return false
        }
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: std.path, isDirectory: &isDir), isDir.boolValue else {
            return false
        }
        guard let attrs = try? fm.attributesOfItem(atPath: std.path),
              (attrs[.ownerAccountID] as? NSNumber)?.uint32Value == getuid() else {
            return false
        }
        return true
    }

    public static func normalizedGoogleAliasKey(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return "" }
        if let at = trimmed.firstIndex(of: "@") {
            trimmed = String(trimmed[..<at])
        }
        let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "·•(（/:"))
        let token = trimmed
            .components(separatedBy: separators)
            .first(where: { !$0.isEmpty }) ?? ""
        if token.isEmpty || ["默认", "default", "system", "系统账号"].contains(token) {
            return ""
        }
        return token
    }

    public static func discoverHarvisGoogleProfiles(
        homeURL: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [EdgeHarvisGoogleProfile] {
        struct HarvisGoogleAccountRecord: Decodable {
            let name: String
            let email: String?
            let antigravityHome: String
            let antigravityUserData: String
            let geminiDesktopHome: String
            let agyCLIHome: String
        }
        struct HarvisGeminiHomeRecord: Decodable {
            let id: String?
            let name: String
            let cliHome: String
            let desktopHome: String
        }

        let stdHome = homeURL.standardizedFileURL.resolvingSymlinksInPath()

        func validatedDir(_ path: String?) -> String? {
            guard let raw = path?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty,
                  raw.hasPrefix("/") else {
                return nil
            }
            let url = URL(fileURLWithPath: raw, isDirectory: true)
            var isDir: ObjCBool = false
            let std = url.standardizedFileURL.resolvingSymlinksInPath()
            guard FileManager.default.fileExists(atPath: std.path, isDirectory: &isDir),
                  isDir.boolValue,
                  isSafeAccountDirectory(url, homeURL: stdHome, allowUserOwnedVolume: true) else {
                return nil
            }
            return std.path
        }

        // Source 1: Explicit HarvisBar GoogleAccounts registry (when present)
        let googleAccountsFile = stdHome.appendingPathComponent(
            "Library/Application Support/HarvisBar/GoogleAccounts/accounts.json",
            isDirectory: false
        )
        if let data = readSafeLocalFile(at: googleAccountsFile, maxBytes: 524_288),
           let records = try? JSONDecoder().decode([HarvisGoogleAccountRecord].self, from: data) {
            var profiles: [EdgeHarvisGoogleProfile] = []
            for record in records {
                let cliPath = validatedDir(record.agyCLIHome)
                let agHomePath = validatedDir(record.antigravityHome)
                let agUserDataPath = validatedDir(record.antigravityUserData)
                let gmDesktopPath = validatedDir(record.geminiDesktopHome)

                // Skip default system home entry
                if (cliPath == nil || cliPath == stdHome.path),
                   (agHomePath == nil || agHomePath == stdHome.path) {
                    continue
                }

                let alias = normalizedGoogleAliasKey(record.name)
                let emailAlias = record.email.map(normalizedGoogleAliasKey).flatMap { $0.isEmpty ? nil : $0 }
                let resolvedAlias = alias.isEmpty ? (emailAlias ?? "") : alias
                guard !resolvedAlias.isEmpty else { continue }

                let cleanName = record.name.trimmingCharacters(in: .whitespacesAndNewlines)
                profiles.append(
                    EdgeHarvisGoogleProfile(
                        aliasKey: resolvedAlias,
                        emailAliasKey: emailAlias,
                        displayName: cleanName.isEmpty ? resolvedAlias : cleanName,
                        cliHomePath: cliPath,
                        antigravityHomePath: agHomePath,
                        antigravityUserDataPath: agUserDataPath,
                        geminiDesktopHomePath: gmDesktopPath,
                        discoverableWhenAbsent: true
                    )
                )
            }
            return profiles
        }

        // Source 2: HarvisBar bootstrap assembly (GeminiHomes/homes.json + gcloud + Antigravity Google)
        let gcloudEmail = readGcloudDefaultAccountEmail(homeURL: stdHome)
        let gcloudAlias = gcloudEmail.map(normalizedGoogleAliasKey).flatMap { $0.isEmpty ? nil : $0 }

        let agGoogleRoot = stdHome.appendingPathComponent("Library/Application Support/Antigravity Google", isDirectory: true)
        let agHomeDir = validatedDir(agGoogleRoot.appendingPathComponent("home", isDirectory: true).path)
        let agUserDataDir = validatedDir(agGoogleRoot.appendingPathComponent("user-data", isDirectory: true).path)

        let geminiHomesFile = stdHome.appendingPathComponent(
            "Library/Application Support/HarvisBar/GeminiHomes/homes.json",
            isDirectory: false
        )
        var profiles: [EdgeHarvisGoogleProfile] = []
        var matchedGcloudAlias = false

        if let data = readSafeLocalFile(at: geminiHomesFile, maxBytes: 524_288),
           let records = try? JSONDecoder().decode([HarvisGeminiHomeRecord].self, from: data) {
            for record in records {
                let alias = normalizedGoogleAliasKey(record.name)
                guard !alias.isEmpty else { continue }

                let validCLI = validatedDir(record.cliHome)
                let validDesktop = validatedDir(record.desktopHome)
                guard validCLI != nil || validDesktop != nil else { continue }

                let pairsPrimaryBootstrap = (gcloudAlias != nil && alias == gcloudAlias && agUserDataDir != nil)
                if pairsPrimaryBootstrap {
                    matchedGcloudAlias = true
                }

                profiles.append(
                    EdgeHarvisGoogleProfile(
                        aliasKey: alias,
                        emailAliasKey: pairsPrimaryBootstrap ? gcloudAlias : nil,
                        displayName: alias,
                        cliHomePath: validCLI ?? validDesktop,
                        antigravityHomePath: pairsPrimaryBootstrap ? agHomeDir : nil,
                        antigravityUserDataPath: pairsPrimaryBootstrap ? agUserDataDir : nil,
                        geminiDesktopHomePath: validDesktop ?? validCLI,
                        discoverableWhenAbsent: pairsPrimaryBootstrap
                    )
                )
            }
        }

        if let gcloudAlias, !matchedGcloudAlias, let agUserDataDir {
            profiles.append(
                EdgeHarvisGoogleProfile(
                    aliasKey: gcloudAlias,
                    emailAliasKey: gcloudAlias,
                    displayName: gcloudAlias,
                    cliHomePath: agHomeDir,
                    antigravityHomePath: agHomeDir,
                    antigravityUserDataPath: agUserDataDir,
                    geminiDesktopHomePath: agHomeDir,
                    discoverableWhenAbsent: true
                )
            )
        }

        return profiles
    }

    private static func readSafeLocalFile(at fileURL: URL, maxBytes: Int) -> Data? {
        let fm = FileManager.default
        guard let values = try? fileURL.resourceValues(
            forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey]
        ),
              values.isSymbolicLink != true,
              values.isRegularFile == true,
              let size = values.fileSize,
              size > 0,
              size <= maxBytes,
              let attrs = try? fm.attributesOfItem(atPath: fileURL.path),
              (attrs[.ownerAccountID] as? NSNumber)?.uint32Value == getuid() else {
            return nil
        }
        return try? Data(contentsOf: fileURL)
    }

    private static func readGcloudDefaultAccountEmail(homeURL: URL) -> String? {
        let configFile = homeURL.appendingPathComponent(".config/gcloud/configurations/config_default", isDirectory: false)
        guard let data = readSafeLocalFile(at: configFile, maxBytes: 65_536),
              let content = String(data: data, encoding: .utf8) else {
            return nil
        }
        var inCoreSection = false
        for rawLine in content.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !line.hasPrefix("#"), !line.hasPrefix(";") else { continue }
            if line.hasPrefix("[") && line.hasSuffix("]") {
                inCoreSection = line.lowercased() == "[core]"
                continue
            }
            guard inCoreSection else { continue }
            let parts = line.split(separator: "=", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let key = parts[0].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if key == "account" {
                let value = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
                if value.contains("@"), value.count <= 320 {
                    return value
                }
            }
        }
        return nil
    }

    private static func parseSafeExtraRoots(_ raw: String, homeURL: URL) -> [URL] {
        let separators = CharacterSet(charactersIn: ",;\n")
        var result: [URL] = []
        for token in raw.components(separatedBy: separators) {
            let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
                continue
            }
            let expanded: URL
            if trimmed == "~" {
                expanded = homeURL
            } else if trimmed.hasPrefix("~/") {
                expanded = homeURL.appendingPathComponent(String(trimmed.dropFirst(2)), isDirectory: true)
            } else if trimmed.hasPrefix("/") {
                expanded = URL(fileURLWithPath: trimmed, isDirectory: true)
            } else {
                continue
            }
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: expanded.path, isDirectory: &isDir),
               isDir.boolValue,
               isSafeInsideHome(expanded, homeURL: homeURL) {
                result.append(expanded)
            }
        }
        return result
    }

    private static func listSafeChildDirectories(of rootURL: URL, homeURL: URL) -> [URL] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: rootURL,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        var out: [URL] = []
        for item in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let vals = try? item.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard vals?.isSymbolicLink != true, vals?.isDirectory == true else { continue }
            guard isSafeInsideHome(item, homeURL: homeURL) else { continue }
            out.append(item)
            if out.count >= 40 { break }
        }
        return out
    }

    private static func markerExists(at baseURL: URL, marker: String) -> Bool {
        FileManager.default.fileExists(atPath: baseURL.appendingPathComponent(marker).path)
    }

    private static func resolveCLIExecutable(named binaryName: String, homeURL: URL) -> String? {
        let fm = FileManager.default
        var searchDirs = cliSearchRelDirs.map { homeURL.appendingPathComponent($0).path }
        searchDirs.append(contentsOf: systemBinDirs)
        if let envPath = ProcessInfo.processInfo.environment["PATH"] {
            for part in envPath.split(separator: ":") where !part.isEmpty {
                searchDirs.append(String(part))
            }
        }
        for dir in searchDirs {
            let cand = URL(fileURLWithPath: dir).appendingPathComponent(binaryName).path
            if fm.isExecutableFile(atPath: cand) {
                return cand
            }
        }
        return nil
    }

    private static func abbreviatePath(_ path: String, homePath: String) -> String {
        if path == homePath { return "~" }
        let prefix = homePath.hasSuffix("/") ? homePath : (homePath + "/")
        if path.hasPrefix(prefix) {
            return "~/" + path.dropFirst(prefix.count)
        }
        return path
    }

    // MARK: - In-Place Fusion Deduplication (1+1 > 2 inside "AI 智能体")

    /// Canonical `.app` bundle paths absorbed into fused Multi-Home provider cards when discovery is enabled.
    public static func absorbedBundlePaths(
        from providers: [EdgeMultiHomeProviderGroup]
    ) -> Set<String> {
        var paths: Set<String> = []
        for provider in providers {
            paths.formUnion(provider.absorbedAppPaths)
        }
        return paths
    }

    /// Lowercased `.app` bundle leaf names (e.g. `claude.app`, `chatgpt.app`, `antigravity.app`) absorbed by active providers.
    public static func absorbedBundleLeafNames(
        from providers: [EdgeMultiHomeProviderGroup]
    ) -> Set<String> {
        var names: Set<String> = []
        for provider in providers {
            for target in provider.appTargets {
                guard let path = target.bundlePath else { continue }
                let leaf = URL(fileURLWithPath: path).lastPathComponent.lowercased()
                if leaf.hasSuffix(".app") {
                    names.insert(leaf)
                }
            }
        }
        return names
    }

    /// Returns `true` when `item` is a desktop `.app` already represented by a fused Multi-Home provider card.
    /// When `enabled == false`, always returns `false` so the original single-layer `AI 智能体` list renders unchanged.
    public static func isItemAbsorbed(
        _ item: EdgePinnedItem,
        by providers: [EdgeMultiHomeProviderGroup],
        enabled: Bool
    ) -> Bool {
        guard enabled, item.kind == .application, !providers.isEmpty else {
            return false
        }
        let targetURL = URL(fileURLWithPath: item.target).standardizedFileURL.resolvingSymlinksInPath()
        if absorbedBundlePaths(from: providers).contains(targetURL.path) {
            return true
        }
        let leaf = targetURL.lastPathComponent.lowercased()
        if leaf.hasSuffix(".app"), absorbedBundleLeafNames(from: providers).contains(leaf) {
            return true
        }
        return false
    }

    /// Filters out pinned `.application` items absorbed by fused Multi-Home provider cards when `enabled == true`.
    public static func filterDeduplicatedItems(
        _ items: [EdgePinnedItem],
        providers: [EdgeMultiHomeProviderGroup],
        enabled: Bool
    ) -> [EdgePinnedItem] {
        guard enabled, !providers.isEmpty else { return items }
        let absorbedPaths = absorbedBundlePaths(from: providers)
        let absorbedLeaves = absorbedBundleLeafNames(from: providers)
        return items.filter { item in
            guard item.kind == .application else { return true }
            let targetURL = URL(fileURLWithPath: item.target).standardizedFileURL.resolvingSymlinksInPath()
            if absorbedPaths.contains(targetURL.path) {
                return false
            }
            let leaf = targetURL.lastPathComponent.lowercased()
            if leaf.hasSuffix(".app"), absorbedLeaves.contains(leaf) {
                return false
            }
            return true
        }
    }
}
