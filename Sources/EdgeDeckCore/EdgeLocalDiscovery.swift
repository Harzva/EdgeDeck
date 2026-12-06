import AppKit
import Darwin
import Foundation
import os

/// A macOS application or folder discovered from the user's Dock preferences plist.
public struct EdgeDiscoveredDockApp: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let appPath: String
    public let isFolder: Bool

    public init(id: String, name: String, appPath: String, isFolder: Bool = false) {
        self.id = id
        self.name = name
        self.appPath = appPath
        self.isFolder = isFolder
    }
}

/// A live local HTTP web workbench discovered on loopback (`127.0.0.1`).
public struct EdgeDiscoveredWebService: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let urlString: String
    public let port: Int
    public let processName: String

    public init(id: String, title: String, urlString: String, port: Int, processName: String) {
        self.id = id
        self.title = title
        self.urlString = urlString
        self.port = port
        self.processName = processName
    }
}

/// A locally installed AI / Agent desktop application discovered via zero-TCC `/Applications` & `~/Applications` scan.
public struct EdgeDiscoveredAIApp: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let appPath: String
    public let bundleIdentifier: String?
    public let categoryLabel: String
    public let isRunning: Bool
    public let inSystemDock: Bool

    public init(
        id: String? = nil,
        name: String,
        appPath: String,
        bundleIdentifier: String? = nil,
        categoryLabel: String,
        isRunning: Bool = false,
        inSystemDock: Bool = false
    ) {
        let normalizedPath = EdgeLocalDiscovery.normalizeAppPath(appPath)
        self.id = id ?? normalizedPath
        self.name = name
        self.appPath = normalizedPath
        self.bundleIdentifier = bundleIdentifier
        self.categoryLabel = categoryLabel
        self.isRunning = isRunning
        self.inSystemDock = inSystemDock
    }
}

/// Universal, read-only local discovery engine for macOS Dock apps, local AI apps, and running loopback web workbenches.
public struct EdgeLocalDiscovery: Sendable {
    private static let lsofExecutablePath = "/usr/sbin/lsof"
    private static let defaultLsofTimeout: TimeInterval = 2.0
    private static let maxHTMLScanBytes = 65_536
    private static let maxTitleLength = 120

    private static let ignoredProcessNames: Set<String> = [
        "adb",
        "airplayxpchelper",
        "controlce",
        "controlcenter",
        "mdnsresponder",
        "netsimd",
        "qemu-syst",
        "rapportd",
        "sharingd",
        "ssh",
    ]

    public static var defaultDockPlistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Preferences/com.apple.dock.plist", isDirectory: false)
    }

    // MARK: - Dock App Discovery

    /// Reads `com.apple.dock.plist` (`persistent-apps`) in read-only mode (zero TCC permissions),
    /// percent-decodes `file://` URLs, strips trailing slashes, verifies paths exist on disk, and deduplicates by path.
    public static func discoverDockApps(
        plistURL: URL = defaultDockPlistURL
    ) -> [EdgeDiscoveredDockApp] {
        guard let data = try? Data(contentsOf: plistURL),
              let rawPlist = try? PropertyListSerialization.propertyList(
                  from: data,
                  options: [],
                  format: nil
              ) as? [String: Any],
              let persistentApps = rawPlist["persistent-apps"] as? [[String: Any]] else {
            return []
        }

        let fm = FileManager.default
        var seenPaths: Set<String> = []
        var results: [EdgeDiscoveredDockApp] = []

        for item in persistentApps {
            guard let tileData = item["tile-data"] as? [String: Any],
                  let fileData = tileData["file-data"] as? [String: Any],
                  let rawURLString = fileData["_CFURLString"] as? String,
                  let normalizedPath = decodeDockFilePath(rawURLString) else {
                continue
            }

            guard seenPaths.insert(normalizedPath).inserted else { continue }

            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: normalizedPath, isDirectory: &isDir) else { continue }

            let fileURL = URL(fileURLWithPath: normalizedPath)
            let isAppBundle = fileURL.pathExtension.lowercased() == "app"
            let isFolder = isDir.boolValue && !isAppBundle

            let rawLabel = (tileData["file-label"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let fallbackName = isFolder
                ? fileURL.lastPathComponent
                : fileURL.deletingPathExtension().lastPathComponent
            let displayName = (rawLabel?.isEmpty == false) ? rawLabel! : fallbackName

            results.append(
                EdgeDiscoveredDockApp(
                    id: normalizedPath,
                    name: displayName,
                    appPath: normalizedPath,
                    isFolder: isFolder
                )
            )
        }

        return results
    }

    // MARK: - Local AI & Agent Application Discovery

    private struct AIAppSignature: Sendable {
        let categoryLabel: String
        let exactNames: Set<String>
        let tokenKeywords: [String]
        let substringKeywords: [String]
        let bundleIDSubstrings: [String]
    }

    private static let aiAppSignatures: [AIAppSignature] = [
        // AI Coding & IDE
        AIAppSignature(
            categoryLabel: "AI 编程",
            exactNames: ["antigravity"],
            tokenKeywords: ["antigravity"],
            substringKeywords: ["antigravity"],
            bundleIDSubstrings: ["antigravity"]
        ),
        AIAppSignature(
            categoryLabel: "AI 编程",
            exactNames: ["codex"],
            tokenKeywords: ["codex"],
            substringKeywords: [],
            bundleIDSubstrings: ["openai.codex", ".codex"]
        ),
        AIAppSignature(
            categoryLabel: "AI 编程",
            exactNames: ["cursor", "cursor ide", "cursor nightly"],
            tokenKeywords: [],
            substringKeywords: [],
            bundleIDSubstrings: ["com.todesktop.230313mzl4w4u92", "com.cursor.", ".cursor."]
        ),
        AIAppSignature(
            categoryLabel: "AI 编程",
            exactNames: ["windsurf"],
            tokenKeywords: ["windsurf"],
            substringKeywords: ["windsurf"],
            bundleIDSubstrings: ["exafunction.windsurf", "codeium.windsurf", ".windsurf"]
        ),
        AIAppSignature(
            categoryLabel: "AI 编程",
            exactNames: ["codebuddy", "code buddy"],
            tokenKeywords: ["codebuddy"],
            substringKeywords: ["codebuddy", "code buddy"],
            bundleIDSubstrings: ["codebuddy"]
        ),
        AIAppSignature(
            categoryLabel: "AI 编程",
            exactNames: ["trae", "trae cn", "trae ide"],
            tokenKeywords: ["trae"],
            substringKeywords: [],
            bundleIDSubstrings: ["com.trae.", "cn.trae.", "bytedance.trae", "icube.trae"]
        ),
        AIAppSignature(
            categoryLabel: "AI 编程",
            exactNames: ["zed", "zed preview", "zed nightly"],
            tokenKeywords: [],
            substringKeywords: [],
            bundleIDSubstrings: ["dev.zed."]
        ),
        AIAppSignature(
            categoryLabel: "AI 编程",
            exactNames: ["kiro", "kiro ide"],
            tokenKeywords: ["kiro"],
            substringKeywords: [],
            bundleIDSubstrings: ["dev.kiro.", "amazon.kiro", "aws.kiro"]
        ),
        AIAppSignature(
            categoryLabel: "AI 编程",
            exactNames: ["qoder", "qoder ide"],
            tokenKeywords: ["qoder"],
            substringKeywords: ["qoder"],
            bundleIDSubstrings: ["qoder"]
        ),

        // Agent Platforms & Local Model Runtimes
        AIAppSignature(
            categoryLabel: "智能体平台",
            exactNames: ["bot studio", "botstudio"],
            tokenKeywords: ["botstudio"],
            substringKeywords: ["bot studio", "botstudio"],
            bundleIDSubstrings: ["botstudio", "bot-studio", "bot.studio"]
        ),
        AIAppSignature(
            categoryLabel: "智能体平台",
            exactNames: ["openbot", "open bot"],
            tokenKeywords: ["openbot"],
            substringKeywords: ["openbot"],
            bundleIDSubstrings: ["openbot"]
        ),
        AIAppSignature(
            categoryLabel: "智能体平台",
            exactNames: ["workbuddy", "work buddy"],
            tokenKeywords: ["workbuddy"],
            substringKeywords: ["workbuddy", "work buddy"],
            bundleIDSubstrings: ["workbuddy"]
        ),
        AIAppSignature(
            categoryLabel: "智能体平台",
            exactNames: ["ollama"],
            tokenKeywords: ["ollama"],
            substringKeywords: ["ollama"],
            bundleIDSubstrings: ["ollama"]
        ),
        AIAppSignature(
            categoryLabel: "智能体平台",
            exactNames: ["lm studio", "lmstudio"],
            tokenKeywords: ["lmstudio"],
            substringKeywords: ["lm studio", "lmstudio"],
            bundleIDSubstrings: ["lmstudio", "elementlabs.lmstudio"]
        ),
        AIAppSignature(
            categoryLabel: "智能体平台",
            exactNames: ["cherry studio", "cherrystudio"],
            tokenKeywords: ["cherrystudio"],
            substringKeywords: ["cherry studio", "cherrystudio"],
            bundleIDSubstrings: ["cherrystudio", "cherry-studio", "kangfenmao.cherry"]
        ),
        AIAppSignature(
            categoryLabel: "智能体平台",
            exactNames: ["jan"],
            tokenKeywords: [],
            substringKeywords: [],
            bundleIDSubstrings: ["jan.ai.", "ai.jan."]
        ),
        AIAppSignature(
            categoryLabel: "智能体平台",
            exactNames: ["raycast"],
            tokenKeywords: ["raycast"],
            substringKeywords: ["raycast"],
            bundleIDSubstrings: ["com.raycast."]
        ),

        // AI Desktop Assistants
        AIAppSignature(
            categoryLabel: "AI 桌面",
            exactNames: ["claude", "claude desktop", "claude code"],
            tokenKeywords: ["claude"],
            substringKeywords: [],
            bundleIDSubstrings: ["com.anthropic."]
        ),
        AIAppSignature(
            categoryLabel: "AI 桌面",
            exactNames: ["chatgpt"],
            tokenKeywords: ["chatgpt"],
            substringKeywords: ["chatgpt"],
            bundleIDSubstrings: ["com.openai.chat"]
        ),
        AIAppSignature(
            categoryLabel: "AI 桌面",
            exactNames: ["gemini", "google gemini"],
            tokenKeywords: ["gemini"],
            substringKeywords: [],
            bundleIDSubstrings: ["com.google.gemini", "com.google.android.apps.bard", ".gemini"]
        ),
        AIAppSignature(
            categoryLabel: "AI 桌面",
            exactNames: ["kimi", "kimi desktop", "kimi code"],
            tokenKeywords: ["kimi"],
            substringKeywords: [],
            bundleIDSubstrings: ["moonshot", ".kimi"]
        ),
        AIAppSignature(
            categoryLabel: "AI 桌面",
            exactNames: ["poe"],
            tokenKeywords: [],
            substringKeywords: [],
            bundleIDSubstrings: ["com.quora.poe", ".poe."]
        ),
        AIAppSignature(
            categoryLabel: "AI 桌面",
            exactNames: ["perplexity"],
            tokenKeywords: ["perplexity"],
            substringKeywords: ["perplexity"],
            bundleIDSubstrings: ["perplexity"]
        ),
        AIAppSignature(
            categoryLabel: "AI 桌面",
            exactNames: ["doubao", "豆包"],
            tokenKeywords: ["doubao"],
            substringKeywords: ["doubao", "豆包"],
            bundleIDSubstrings: ["doubao"]
        ),
        AIAppSignature(
            categoryLabel: "AI 桌面",
            exactNames: ["deepseek"],
            tokenKeywords: ["deepseek"],
            substringKeywords: ["deepseek"],
            bundleIDSubstrings: ["deepseek"]
        ),
    ]

    public static func isAIAgentApp(
        name: String,
        bundleIdentifier: String? = nil,
        path: String? = nil
    ) -> Bool {
        if aiAppCategoryLabel(name: name, bundleIdentifier: bundleIdentifier) != nil {
            return true
        }
        if let path, !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let url = URL(fileURLWithPath: path)
            let stem = url.pathExtension.lowercased() == "app"
                ? url.deletingPathExtension().lastPathComponent
                : url.lastPathComponent
            if !stem.isEmpty && stem.caseInsensitiveCompare(name) != .orderedSame {
                return aiAppCategoryLabel(name: stem, bundleIdentifier: bundleIdentifier) != nil
            }
        }
        return false
    }

    public static func aiAppCategoryLabel(
        name: String,
        bundleIdentifier: String? = nil
    ) -> String? {
        let normalizedName = normalizeMatchText(name)
        let nameTokens = Set(tokenizeMatchText(normalizedName))
        let normalizedBundleID = bundleIdentifier?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? ""

        for signature in aiAppSignatures {
            if !normalizedBundleID.isEmpty,
               signature.bundleIDSubstrings.contains(where: { normalizedBundleID.contains($0) }) {
                return signature.categoryLabel
            }
            if !normalizedName.isEmpty {
                if signature.exactNames.contains(normalizedName) {
                    return signature.categoryLabel
                }
                if !signature.tokenKeywords.isEmpty,
                   signature.tokenKeywords.contains(where: { nameTokens.contains($0) }) {
                    return signature.categoryLabel
                }
                if !signature.substringKeywords.isEmpty,
                   signature.substringKeywords.contains(where: { normalizedName.contains($0) }) {
                    return signature.categoryLabel
                }
            }
        }
        return nil
    }

    /// Zero-TCC read-only scan of `/Applications` and `~/Applications` (or custom `searchDirectories`)
    /// discovering installed AI/Agent apps, reading `Info.plist` metadata, deduplicating by path,
    /// marking `isRunning` & `inSystemDock`, and sorting running-first then alphabetical.
    public static func discoverLocalAIApps(
        searchDirectories: [URL]? = nil,
        dockAppPaths: Set<String>? = nil,
        runningAppPaths: Set<String>? = nil,
        runningBundleIDs: Set<String>? = nil
    ) -> [EdgeDiscoveredAIApp] {
        let fm = FileManager.default
        let directories: [URL] = searchDirectories ?? [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true),
        ]

        let resolvedDockPaths: Set<String> = {
            if let dockAppPaths {
                return expandedNormalizedPathSet(dockAppPaths)
            }
            return expandedNormalizedPathSet(Set(discoverDockApps().map(\.appPath)))
        }()

        let resolvedRunningPaths: Set<String>
        let resolvedRunningBundleIDs: Set<String>
        if runningAppPaths == nil && runningBundleIDs == nil {
            let running = NSWorkspace.shared.runningApplications
            resolvedRunningPaths = expandedNormalizedPathSet(
                Set(running.compactMap { $0.bundleURL?.path })
            )
            resolvedRunningBundleIDs = Set(
                running.compactMap { $0.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                    .filter { !$0.isEmpty }
            )
        } else {
            resolvedRunningPaths = expandedNormalizedPathSet(runningAppPaths ?? [])
            resolvedRunningBundleIDs = Set(
                (runningBundleIDs ?? [])
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                    .filter { !$0.isEmpty }
            )
        }

        var seenCanonicalPaths: Set<String> = []
        var discovered: [EdgeDiscoveredAIApp] = []

        for directory in directories {
            guard let children = try? fm.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }

            for child in children {
                guard child.pathExtension.lowercased() == "app" else { continue }
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: child.path, isDirectory: &isDir), isDir.boolValue else {
                    continue
                }

                let normalizedPath = normalizeAppPath(child.standardizedFileURL.path)
                let canonicalPath = normalizeAppPath(child.standardizedFileURL.resolvingSymlinksInPath().path)
                guard seenCanonicalPaths.insert(canonicalPath).inserted else { continue }

                let info = readAppBundleInfo(at: child)
                let stemName = child.deletingPathExtension().lastPathComponent
                let displayName = info.displayName ?? stemName
                let bundleID = info.bundleIdentifier

                guard let categoryLabel = aiAppCategoryLabel(name: displayName, bundleIdentifier: bundleID)
                    ?? aiAppCategoryLabel(name: stemName, bundleIdentifier: bundleID) else {
                    continue
                }

                let inSystemDock = resolvedDockPaths.contains(normalizedPath)
                    || resolvedDockPaths.contains(canonicalPath)
                let isRunningByPath = resolvedRunningPaths.contains(normalizedPath)
                    || resolvedRunningPaths.contains(canonicalPath)
                let isRunningByBundle = bundleID.map { resolvedRunningBundleIDs.contains($0.lowercased()) } ?? false
                let isRunning = isRunningByPath || isRunningByBundle

                discovered.append(
                    EdgeDiscoveredAIApp(
                        id: normalizedPath,
                        name: displayName,
                        appPath: normalizedPath,
                        bundleIdentifier: bundleID,
                        categoryLabel: categoryLabel,
                        isRunning: isRunning,
                        inSystemDock: inSystemDock
                    )
                )
            }
        }

        return discovered.sorted { lhs, rhs in
            if lhs.isRunning != rhs.isRunning {
                return lhs.isRunning
            }
            let cmp = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if cmp != .orderedSame {
                return cmp == .orderedAscending
            }
            return lhs.appPath < rhs.appPath
        }
    }

    internal static func normalizeAppPath(_ raw: String) -> String {
        var standardized = URL(fileURLWithPath: raw).standardizedFileURL.path
        while standardized.count > 1 && standardized.hasSuffix("/") {
            standardized.removeLast()
        }
        return standardized
    }

    private static func expandedNormalizedPathSet(_ paths: Set<String>) -> Set<String> {
        var result: Set<String> = []
        result.reserveCapacity(paths.count * 2)
        for raw in paths {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let normalized = normalizeAppPath(trimmed)
            result.insert(normalized)
            let resolved = normalizeAppPath(URL(fileURLWithPath: normalized).resolvingSymlinksInPath().path)
            result.insert(resolved)
        }
        return result
    }

    private static func readAppBundleInfo(at appURL: URL) -> (bundleIdentifier: String?, displayName: String?) {
        let infoPlistURL = appURL
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("Info.plist", isDirectory: false)
        guard let data = try? Data(contentsOf: infoPlistURL),
              let plist = try? PropertyListSerialization.propertyList(
                  from: data,
                  options: [],
                  format: nil
              ) as? [String: Any] else {
            return (nil, nil)
        }
        let rawBundleID = (plist["CFBundleIdentifier"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let bundleID = (rawBundleID?.isEmpty == false) ? rawBundleID : nil

        let rawDisplay = (plist["CFBundleDisplayName"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let rawName = (plist["CFBundleName"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName: String?
        if let rawDisplay, !rawDisplay.isEmpty {
            displayName = rawDisplay
        } else if let rawName, !rawName.isEmpty {
            displayName = rawName
        } else {
            displayName = nil
        }
        return (bundleID, displayName)
    }

    private static func normalizeMatchText(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed.hasSuffix(".app") {
            trimmed = String(trimmed.dropLast(4))
        }
        return trimmed
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static func tokenizeMatchText(_ normalized: String) -> [String] {
        normalized
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
    }

    // MARK: - Listening Port Parsing

    /// Pure parser for `lsof -nP -iTCP -sTCP:LISTEN` output extracting loopback/wildcard TCP listeners
    /// (`127.0.0.1:<port>`, `[::1]:<port>`, `*:<port>`), skipping privileged (`< 1024`) and high ephemeral (`>= 49152`) ports,
    /// and deduplicating by port in ascending order.
    public static func parseListeningLoopbackPorts(
        from lsofOutput: String
    ) -> [(port: Int, processName: String)] {
        var byPort: [Int: String] = [:]

        for rawLine in lsofOutput.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty,
                  !line.hasPrefix("COMMAND"),
                  !line.contains("->") else {
                continue
            }

            let tokens = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard tokens.count >= 9,
                  let tcpIndex = tokens.firstIndex(of: "TCP"),
                  tcpIndex + 1 < tokens.count else {
                continue
            }

            let endpoint = tokens[tcpIndex + 1]
            let hasListenTag = tokens.dropFirst(tcpIndex + 2).contains("(LISTEN)")
            let isTerminalEndpoint = tcpIndex + 1 == tokens.count - 1
            guard hasListenTag || isTerminalEndpoint else { continue }

            guard let colonIndex = endpoint.lastIndex(of: ":") else { continue }
            let host = String(endpoint[..<colonIndex]).lowercased()
            let portString = String(endpoint[endpoint.index(after: colonIndex)...])

            guard host == "127.0.0.1" || host == "[::1]" || host == "*" || host == "localhost",
                  let port = Int(portString),
                  port >= 1024 && port < 49152 else {
                continue
            }

            if byPort[port] == nil {
                let decodedProcess = unescapeLsofCommand(tokens[0])
                byPort[port] = decodedProcess.isEmpty ? "local" : decodedProcess
            }
        }

        return byPort.keys.sorted().compactMap { port in
            byPort[port].map { (port: port, processName: $0) }
        }
    }

    /// Prioritized port bands for local web servers and developer workbenches.
    public static func isCandidateWebPort(_ port: Int) -> Bool {
        (3000...9999).contains(port) || (18000...19999).contains(port)
    }

    // MARK: - HTML Title Extraction & Probe Evaluation

    /// Pure HTML `<title>` extractor supporting attributes, multiline text, and standard HTML entities.
    public static func extractHTMLTitle(from html: String) -> String? {
        var searchStart = html.startIndex

        while let openRange = html.range(
            of: "<title",
            options: [.caseInsensitive],
            range: searchStart..<html.endIndex
        ) {
            let afterTag = openRange.upperBound
            guard afterTag < html.endIndex else { return nil }
            let boundaryChar = html[afterTag]
            guard boundaryChar == ">" || boundaryChar.isWhitespace else {
                searchStart = afterTag
                continue
            }

            guard let closeBracket = html[afterTag...].firstIndex(of: ">") else {
                return nil
            }
            let contentStart = html.index(after: closeBracket)
            guard let endRange = html.range(
                of: "</title",
                options: [.caseInsensitive],
                range: contentStart..<html.endIndex
            ) else {
                return nil
            }

            let rawInner = String(html[contentStart..<endRange.lowerBound])
            let decoded = decodeHTMLEntities(rawInner)
            let collapsed = decoded
                .components(separatedBy: .whitespacesAndNewlines)
                .filter { !$0.isEmpty }
                .joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !collapsed.isEmpty else { return nil }
            return String(collapsed.prefix(maxTitleLength))
        }

        return nil
    }

    /// Evaluates a loopback HTTP probe response and converts genuine HTML/web services into `EdgeDiscoveredWebService`.
    public static func evaluateProbeResponse(
        port: Int,
        processName: String,
        statusCode: Int,
        contentType: String?,
        bodyData: Data,
        urlString: String? = nil
    ) -> EdgeDiscoveredWebService? {
        guard (200...399).contains(statusCode) else { return nil }

        let snippetData = bodyData.prefix(maxHTMLScanBytes)
        let bodyString = String(decoding: snippetData, as: UTF8.self)
        let extractedTitle = extractHTMLTitle(from: bodyString)

        let normalizedCT = contentType?.lowercased() ?? ""
        let isHTMLContentType = normalizedCT.contains("text/html") || normalizedCT.contains("application/xhtml+xml")
        let trimmedPrefix = bodyString
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .prefix(64)
            .lowercased()
        let looksLikeHTML = trimmedPrefix.hasPrefix("<!doctype html") || trimmedPrefix.hasPrefix("<html")

        guard isHTMLContentType || extractedTitle != nil || looksLikeHTML else {
            return nil
        }

        let resolvedURL = urlString ?? "http://127.0.0.1:\(port)"
        let resolvedTitle = extractedTitle ?? friendlyFallbackTitle(processName: processName, port: port)
        return EdgeDiscoveredWebService(
            id: resolvedURL,
            title: resolvedTitle,
            urlString: resolvedURL,
            port: port,
            processName: processName
        )
    }

    // MARK: - Live Loopback Web Service Discovery

    /// Scans local listening TCP ports once via `/usr/sbin/lsof` (2s hard timeout) and probes candidate web ports
    /// over direct loopback HTTP (`connectionProxyDictionary = [:]`, bypassing system proxy).
    public static func discoverRunningWebServices(
        timeoutPerPort: TimeInterval = 0.45
    ) async -> [EdgeDiscoveredWebService] {
        let clampedTimeout = min(max(timeoutPerPort, 0.1), 5.0)
        let lsofOutput = await runLsofListening(timeout: defaultLsofTimeout)
        let candidates = parseListeningLoopbackPorts(from: lsofOutput)
            .filter { entry in
                isCandidateWebPort(entry.port)
                    && !ignoredProcessNames.contains(entry.processName.lowercased())
            }

        guard !candidates.isEmpty else { return [] }

        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.timeoutIntervalForRequest = clampedTimeout
        config.timeoutIntervalForResource = clampedTimeout
        config.waitsForConnectivity = false
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpMaximumConnectionsPerHost = 2

        let delegate = LoopbackOnlyRedirectDelegate()
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        return await withTaskGroup(of: EdgeDiscoveredWebService?.self) { group in
            for candidate in candidates {
                group.addTask {
                    await probeLoopbackPort(
                        candidate.port,
                        processName: candidate.processName,
                        timeout: clampedTimeout,
                        session: session
                    )
                }
            }

            var discovered: [EdgeDiscoveredWebService] = []
            for await result in group {
                if let service = result {
                    discovered.append(service)
                }
            }
            return discovered.sorted { $0.port < $1.port }
        }
    }

    // MARK: - Private Helpers

    private static func probeLoopbackPort(
        _ port: Int,
        processName: String,
        timeout: TimeInterval,
        session: URLSession
    ) async -> EdgeDiscoveredWebService? {
        let targets: [(probe: String, canonical: String)] = [
            ("http://127.0.0.1:\(port)/", "http://127.0.0.1:\(port)"),
            ("http://[::1]:\(port)/", "http://localhost:\(port)"),
        ]

        for (index, target) in targets.enumerated() {
            guard let url = URL(string: target.probe) else { continue }
            var request = URLRequest(
                url: url,
                cachePolicy: .reloadIgnoringLocalAndRemoteCacheData,
                timeoutInterval: timeout
            )
            request.httpMethod = "GET"
            request.setValue("text/html,application/xhtml+xml;q=0.9,*/*;q=0.1", forHTTPHeaderField: "Accept")

            do {
                let (data, response) = try await session.data(for: request)
                guard let httpResponse = response as? HTTPURLResponse else { return nil }
                return evaluateProbeResponse(
                    port: port,
                    processName: processName,
                    statusCode: httpResponse.statusCode,
                    contentType: httpResponse.value(forHTTPHeaderField: "Content-Type"),
                    bodyData: data,
                    urlString: target.canonical
                )
            } catch let error as URLError where index == 0 && error.code == .cannotConnectToHost {
                // Retry IPv6 loopback for dev servers (e.g. Vite) that bind only `[::1]`.
                continue
            } catch {
                return nil
            }
        }
        return nil
    }

    private static func runLsofListening(timeout: TimeInterval) async -> String {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let output = runLsofListeningSync(timeout: timeout)
                continuation.resume(returning: output)
            }
        }
    }

    private static func runLsofListeningSync(timeout: TimeInterval) -> String {
        guard FileManager.default.isExecutableFile(atPath: lsofExecutablePath) else {
            return ""
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: lsofExecutablePath)
        process.arguments = ["-nP", "-iTCP", "-sTCP:LISTEN"]

        let stdoutPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            return ""
        }

        let pid = process.processIdentifier
        let finished = OSAllocatedUnfairLock(initialState: false)
        let clampedTimeout = min(max(timeout, 0.25), 5.0)

        let timeoutWork = DispatchWorkItem {
            let isDone = finished.withLock { $0 }
            guard !isDone, pid > 0 else { return }
            _ = Darwin.kill(pid, SIGTERM)
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.2) {
                let isNowDone = finished.withLock { $0 }
                if !isNowDone {
                    _ = Darwin.kill(pid, SIGKILL)
                }
            }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + clampedTimeout, execute: timeoutWork)

        let data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        finished.withLock { $0 = true }
        timeoutWork.cancel()

        return String(decoding: data, as: UTF8.self)
    }

    private static func decodeDockFilePath(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let decodedPath: String
        if trimmed.hasPrefix("file://") {
            if let url = URL(string: trimmed), url.isFileURL {
                decodedPath = url.path
            } else {
                var stripped = String(trimmed.dropFirst("file://".count))
                if stripped.lowercased().hasPrefix("localhost/") {
                    stripped = String(stripped.dropFirst("localhost".count))
                }
                decodedPath = stripped.removingPercentEncoding ?? stripped
            }
        } else if trimmed.hasPrefix("/") {
            decodedPath = trimmed
        } else {
            return nil
        }

        guard decodedPath.hasPrefix("/") else { return nil }
        var standardized = URL(fileURLWithPath: decodedPath).standardizedFileURL.path
        while standardized.count > 1 && standardized.hasSuffix("/") {
            standardized.removeLast()
        }
        return standardized
    }

    private static func unescapeLsofCommand(_ raw: String) -> String {
        var bytes: [UInt8] = []
        let utf8 = Array(raw.utf8)
        var i = 0
        while i < utf8.count {
            if utf8[i] == UInt8(ascii: "\\"),
               i + 3 < utf8.count,
               utf8[i + 1] == UInt8(ascii: "x"),
               let hexStr = String(bytes: utf8[(i + 2)...(i + 3)], encoding: .ascii),
               let byte = UInt8(hexStr, radix: 16) {
                bytes.append(byte)
                i += 4
            } else {
                bytes.append(utf8[i])
                i += 1
            }
        }
        return String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func friendlyFallbackTitle(processName: String, port: Int) -> String {
        let cleaned = processName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return "Web :\(port)" }
        let lower = cleaned.lowercased()
        let label: String
        if lower == "node" {
            label = "Node"
        } else if lower.hasPrefix("python") {
            label = "Python"
        } else {
            label = cleaned
        }
        return "\(label) :\(port)"
    }

    private static func decodeHTMLEntities(_ input: String) -> String {
        guard input.contains("&") else { return input }
        var output = input
        let named: [(String, String)] = [
            ("&nbsp;", " "),
            ("&quot;", "\""),
            ("&apos;", "'"),
            ("&#39;", "'"),
            ("&#x27;", "'"),
            ("&lt;", "<"),
            ("&gt;", ">"),
            ("&mdash;", "—"),
            ("&ndash;", "–"),
        ]
        for (entity, replacement) in named {
            output = output.replacingOccurrences(of: entity, with: replacement, options: .caseInsensitive)
        }
        // Decode remaining numeric character references (&#NNN; and &#xHHH;) before &amp;.
        if output.contains("&#"),
           let regex = try? NSRegularExpression(pattern: "&#(x[0-9A-Fa-f]+|[0-9]+);") {
            let nsOutput = output as NSString
            let matches = regex.matches(in: output, range: NSRange(location: 0, length: nsOutput.length))
            for match in matches.reversed() {
                let codeStr = nsOutput.substring(with: match.range(at: 1))
                let scalarValue: UInt32?
                if codeStr.hasPrefix("x") || codeStr.hasPrefix("X") {
                    scalarValue = UInt32(codeStr.dropFirst(), radix: 16)
                } else {
                    scalarValue = UInt32(codeStr, radix: 10)
                }
                if let scalarValue, let scalar = UnicodeScalar(scalarValue),
                   let swiftRange = Range(match.range, in: output) {
                    output.replaceSubrange(swiftRange, with: String(scalar))
                }
            }
        }
        return output.replacingOccurrences(of: "&amp;", with: "&", options: .caseInsensitive)
    }
}

private final class LoopbackOnlyRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        guard let host = request.url?.host?.lowercased(),
              host == "127.0.0.1" || host == "localhost" || host == "::1" || host == "[::1]" else {
            return nil
        }
        return request
    }
}
