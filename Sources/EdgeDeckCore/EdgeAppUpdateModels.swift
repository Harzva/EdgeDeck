import Foundation

// MARK: - SemVer & Version Comparison

/// Semantic Version (SemVer 2.0.0) parser and comparator supporting optional `v` prefix,
/// partial versions (`0.8`), prerelease tags (`0.8.0-beta.1`), and build metadata (`+42`).
public struct EdgeAppSemVer: Equatable, Hashable, Comparable, Sendable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int
    public let prerelease: [String]
    public let buildMetadata: String?

    public init(
        major: Int,
        minor: Int = 0,
        patch: Int = 0,
        prerelease: [String] = [],
        buildMetadata: String? = nil
    ) {
        self.major = max(0, major)
        self.minor = max(0, minor)
        self.patch = max(0, patch)
        self.prerelease = prerelease
        self.buildMetadata = buildMetadata
    }

    public init?(_ raw: String) {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            trimmed.removeFirst()
        }
        guard !trimmed.isEmpty else { return nil }

        // Separate build metadata (+...)
        var buildPart: String?
        if let plusIdx = trimmed.firstIndex(of: "+") {
            let meta = String(trimmed[trimmed.index(after: plusIdx)...])
            guard !meta.isEmpty else { return nil }
            buildPart = meta
            trimmed = String(trimmed[..<plusIdx])
        }

        // Separate prerelease (-...)
        var preParts: [String] = []
        if let dashIdx = trimmed.firstIndex(of: "-") {
            let preRaw = String(trimmed[trimmed.index(after: dashIdx)...])
            guard !preRaw.isEmpty else { return nil }
            let split = preRaw.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
            guard !split.contains(where: { $0.isEmpty }) else { return nil }
            preParts = split
            trimmed = String(trimmed[..<dashIdx])
        }

        let coreParts = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(coreParts.count) else { return nil }

        var numbers: [Int] = []
        numbers.reserveCapacity(3)
        for part in coreParts {
            guard !part.isEmpty, part.allSatisfy(\.isASCII), part.allSatisfy(\.isNumber),
                  let value = Int(part), value >= 0 else {
                return nil
            }
            numbers.append(value)
        }

        self.major = numbers[0]
        self.minor = numbers.count > 1 ? numbers[1] : 0
        self.patch = numbers.count > 2 ? numbers[2] : 0
        self.prerelease = preParts
        self.buildMetadata = buildPart
    }

    public var isPrerelease: Bool {
        !prerelease.isEmpty
    }

    public var normalizedString: String {
        var base = "\(major).\(minor).\(patch)"
        if !prerelease.isEmpty {
            base += "-" + prerelease.joined(separator: ".")
        }
        return base
    }

    public var description: String {
        if let buildMetadata, !buildMetadata.isEmpty {
            return "\(normalizedString)+\(buildMetadata)"
        }
        return normalizedString
    }

    /// SemVer 2.0.0 equality ignores build metadata so `Equatable` is consistent with `Comparable`.
    public static func == (lhs: EdgeAppSemVer, rhs: EdgeAppSemVer) -> Bool {
        lhs.major == rhs.major
            && lhs.minor == rhs.minor
            && lhs.patch == rhs.patch
            && lhs.prerelease == rhs.prerelease
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(major)
        hasher.combine(minor)
        hasher.combine(patch)
        hasher.combine(prerelease)
    }

    public static func < (lhs: EdgeAppSemVer, rhs: EdgeAppSemVer) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }

        // No prerelease has higher precedence than a prerelease.
        if lhs.prerelease.isEmpty && rhs.prerelease.isEmpty { return false }
        if lhs.prerelease.isEmpty { return false }
        if rhs.prerelease.isEmpty { return true }

        let count = min(lhs.prerelease.count, rhs.prerelease.count)
        for idx in 0..<count {
            let lPart = lhs.prerelease[idx]
            let rPart = rhs.prerelease[idx]
            if lPart == rPart { continue }

            let lNum = Int(lPart)
            let rNum = Int(rPart)
            switch (lNum, rNum) {
            case let (l?, r?):
                return l < r
            case (_?, nil):
                // Numeric identifiers always have lower precedence than non-numeric identifiers.
                return true
            case (nil, _?):
                return false
            case (nil, nil):
                return lPart < rPart
            }
        }
        return lhs.prerelease.count < rhs.prerelease.count
    }

    /// Compares two app versions (short version + optional build number).
    /// Returns `.orderedDescending` when `candidate` is newer than `current`.
    public static func compareVersion(
        candidateVersion: String,
        candidateBuild: String?,
        currentVersion: String,
        currentBuild: String?
    ) -> ComparisonResult {
        if let candSemVer = EdgeAppSemVer(candidateVersion),
           let currSemVer = EdgeAppSemVer(currentVersion) {
            if candSemVer > currSemVer { return .orderedDescending }
            if candSemVer < currSemVer { return .orderedAscending }
        } else {
            let trimmedCand = candidateVersion.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedCurr = currentVersion.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedCand != trimmedCurr {
                return trimmedCand.compare(trimmedCurr, options: .numeric)
            }
        }

        return compareBuildNumber(candidateBuild, currentBuild)
    }

    public static func compareBuildNumber(_ lhs: String?, _ rhs: String?) -> ComparisonResult {
        let lTrim = lhs?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let rTrim = rhs?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if lTrim.isEmpty || rTrim.isEmpty { return .orderedSame }
        if let lInt = Int(lTrim), let rInt = Int(rTrim) {
            if lInt > rInt { return .orderedDescending }
            if lInt < rInt { return .orderedAscending }
            return .orderedSame
        }
        return lTrim.compare(rTrim, options: .numeric)
    }

    public static func isNewer(
        candidateVersion: String,
        candidateBuild: String? = nil,
        thanCurrentVersion currentVersion: String,
        currentBuild: String? = nil
    ) -> Bool {
        compareVersion(
            candidateVersion: candidateVersion,
            candidateBuild: candidateBuild,
            currentVersion: currentVersion,
            currentBuild: currentBuild
        ) == .orderedDescending
    }
}

// MARK: - Release Info & Update State

public struct EdgeAppReleaseInfo: Equatable, Codable, Identifiable, Sendable {
    public var id: String {
        "\(version)-\(buildNumber ?? "0")"
    }

    public let version: String
    public let buildNumber: String?
    public let title: String?
    public let releaseNotesSummary: String
    public let releaseURL: URL?
    public let downloadURL: URL?
    public let edSignature: String?
    public let contentLength: Int64?
    public let minimumSystemVersion: String?
    public let publishedAt: Date?

    public init(
        version: String,
        buildNumber: String? = nil,
        title: String? = nil,
        releaseNotesSummary: String = "",
        releaseURL: URL? = nil,
        downloadURL: URL? = nil,
        edSignature: String? = nil,
        contentLength: Int64? = nil,
        minimumSystemVersion: String? = nil,
        publishedAt: Date? = nil
    ) {
        let cleaned = version
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"^[vV]"#, with: "", options: .regularExpression)
        self.version = cleaned
        self.buildNumber = buildNumber?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmptyOrNil
        self.title = title?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmptyOrNil
        self.releaseNotesSummary = releaseNotesSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        self.releaseURL = releaseURL
        self.downloadURL = downloadURL
        self.edSignature = edSignature?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmptyOrNil
        self.contentLength = contentLength
        self.minimumSystemVersion = minimumSystemVersion?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmptyOrNil
        self.publishedAt = publishedAt
    }

    public var displayVersion: String {
        "v\(version)"
    }

    public var semVer: EdgeAppSemVer? {
        EdgeAppSemVer(version)
    }

    public var isPrerelease: Bool {
        semVer?.isPrerelease ?? false
    }

    public var formattedByteSize: String? {
        guard let contentLength, contentLength > 0 else { return nil }
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useMB, .useKB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: contentLength)
    }
}

public enum EdgeAppUpdateState: Equatable, Sendable {
    case idle
    case checking
    case upToDate(checkedAt: Date?)
    case available(EdgeAppReleaseInfo)
    case installing
    case failed(String)

    public var isChecking: Bool {
        if case .checking = self { return true }
        return false
    }

    public var isInstalling: Bool {
        if case .installing = self { return true }
        return false
    }

    public var availableRelease: EdgeAppReleaseInfo? {
        if case let .available(info) = self { return info }
        return nil
    }
}

// MARK: - App Update Runtime Environment Guard

public enum EdgeAppUpdateEnvironment: Sendable {
    public static let defaultFeedURLString = "https://github.com/Harzva/EdgeDeck/releases/latest/download/appcast.xml"
    public static let defaultReleasesPageURLString = "https://github.com/Harzva/EdgeDeck/releases/latest"
    public static let defaultGitHubLatestReleaseAPIURLString = "https://api.github.com/repos/Harzva/EdgeDeck/releases/latest"
    public static let defaultBundleIdentifier = "io.edgedeck.app"

    private static let placeholderTokens: [String] = [
        "REPLACE_WITH",
        "YOUR_",
        "PLACEHOLDER",
        "__SU_",
        "CHANGEME",
        "TODO",
    ]

    public struct EligibilityReport: Equatable, Sendable {
        public let canStartSparkle: Bool
        public let reason: String
        public let feedURL: URL?
        public let publicEDKey: String?
        public let isAppBundle: Bool
        public let isAutomatedOrCLI: Bool

        public init(
            canStartSparkle: Bool,
            reason: String,
            feedURL: URL?,
            publicEDKey: String?,
            isAppBundle: Bool,
            isAutomatedOrCLI: Bool
        ) {
            self.canStartSparkle = canStartSparkle
            self.reason = reason
            self.feedURL = feedURL
            self.publicEDKey = publicEDKey
            self.isAppBundle = isAppBundle
            self.isAutomatedOrCLI = isAutomatedOrCLI
        }
    }

    /// Evaluates whether the current process is eligible to instantiate Sparkle's updater controller.
    /// Guarantees zero cold-start modal popups and zero crashes in XCTest, `--cli`, `--snapshot-*`,
    /// `swift run`, and unsigned local development runs lacking an EdDSA public key.
    public static func evaluate(
        bundleURL: URL = Bundle.main.bundleURL,
        infoDictionary: [String: Any]? = Bundle.main.infoDictionary,
        arguments: [String] = ProcessInfo.processInfo.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> EligibilityReport {
        let isTest = environment["XCTestConfigurationFilePath"] != nil
            || environment["XCTestBundlePath"] != nil
            || environment["XCTestSessionIdentifier"] != nil
            || environment["EDGEDECK_DISABLE_SPARKLE"] == "1"

        let isCLIOrSnapshot = arguments.contains("--cli")
            || arguments.contains(where: { $0.hasPrefix("--snapshot-") })
            || arguments.contains(where: { $0.hasPrefix("--snapshot-output=") })

        let isAutomated = isTest || isCLIOrSnapshot
        let isApp = bundleURL.pathExtension.lowercased() == "app"

        let rawFeed = infoDictionary?["SUFeedURL"] as? String
        let validFeed = validatedFeedURL(rawFeed)

        let rawKey = (infoDictionary?["SUPublicEDKey"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let hasValidKey = isValidPublicEDKey(rawKey)

        if isAutomated {
            return EligibilityReport(
                canStartSparkle: false,
                reason: isTest ? "自动化测试环境已跳过 Sparkle" : "CLI / 截图快照模式已跳过 Sparkle",
                feedURL: validFeed,
                publicEDKey: hasValidKey ? rawKey : nil,
                isAppBundle: isApp,
                isAutomatedOrCLI: true
            )
        }

        if !isApp {
            return EligibilityReport(
                canStartSparkle: false,
                reason: "非 .app 安装包运行（开发调试模式）",
                feedURL: validFeed,
                publicEDKey: hasValidKey ? rawKey : nil,
                isAppBundle: false,
                isAutomatedOrCLI: false
            )
        }

        guard let validFeed else {
            return EligibilityReport(
                canStartSparkle: false,
                reason: "未配置有效的 HTTPS 更新源 (SUFeedURL)",
                feedURL: nil,
                publicEDKey: hasValidKey ? rawKey : nil,
                isAppBundle: true,
                isAutomatedOrCLI: false
            )
        }

        guard hasValidKey, let rawKey else {
            return EligibilityReport(
                canStartSparkle: false,
                reason: "当前构建未内置 EdDSA 公钥（本地自签版将跳转 GitHub Release 下载）",
                feedURL: validFeed,
                publicEDKey: nil,
                isAppBundle: true,
                isAutomatedOrCLI: false
            )
        }

        return EligibilityReport(
            canStartSparkle: true,
            reason: "Sparkle 2 原生自动更新已就绪",
            feedURL: validFeed,
            publicEDKey: rawKey,
            isAppBundle: true,
            isAutomatedOrCLI: false
        )
    }

    public static func canStartSparkle(
        bundleURL: URL = Bundle.main.bundleURL,
        infoDictionary: [String: Any]? = Bundle.main.infoDictionary,
        arguments: [String] = ProcessInfo.processInfo.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        evaluate(
            bundleURL: bundleURL,
            infoDictionary: infoDictionary,
            arguments: arguments,
            environment: environment
        ).canStartSparkle
    }

    public static func isAutomatedOrCLIProcess(
        arguments: [String] = ProcessInfo.processInfo.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        evaluate(
            bundleURL: URL(fileURLWithPath: "/Applications/EdgeDeck.app"),
            infoDictionary: nil,
            arguments: arguments,
            environment: environment
        ).isAutomatedOrCLI
    }

    /// Strictly requires HTTPS URL with a valid host and zero template placeholders.
    public static func validatedFeedURL(_ raw: String?) -> URL? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        let upper = trimmed.uppercased()
        if placeholderTokens.contains(where: { upper.contains($0) }) {
            return nil
        }
        guard let components = URLComponents(string: trimmed),
              components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty,
              let url = components.url else {
            return nil
        }
        return url
    }

    /// Validates a Sparkle 2 Ed25519 public key (base64-encoded 32-byte key, no placeholders).
    public static func isValidPublicEDKey(_ raw: String?) -> Bool {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return false
        }
        let upper = trimmed.uppercased()
        if placeholderTokens.contains(where: { upper.contains($0) }) {
            return false
        }
        guard let decoded = Data(base64Encoded: trimmed), decoded.count == 32 else {
            return false
        }
        // Reject all-zero dummy keys.
        return decoded.contains(where: { $0 != 0 })
    }

    public static func currentMacOSVersion() -> EdgeAppSemVer {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return EdgeAppSemVer(
            major: os.majorVersion,
            minor: os.minorVersion,
            patch: os.patchVersion
        )
    }

    public static func currentAppVersion(
        infoDictionary: [String: Any]? = Bundle.main.infoDictionary
    ) -> (version: String, build: String?) {
        let shortVersion = (infoDictionary?["CFBundleShortVersionString"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nonEmptyOrNil ?? "0.0.0-dev"
        let build = (infoDictionary?["CFBundleVersion"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nonEmptyOrNil
        return (shortVersion, build)
    }

    public static func currentAppVersionDisplay(infoDictionary: [String: Any]? = Bundle.main.infoDictionary) -> String {
        let current = currentAppVersion(infoDictionary: infoDictionary)
        let version = current.version.hasPrefix("v") ? current.version : "v\(current.version)"
        return current.build.map { "\(version) · Build \($0)" } ?? version
    }
}

// MARK: - Appcast XML & GitHub Release Parser

public enum EdgeAppcastParserError: Error, Equatable, Sendable, LocalizedError {
    case emptyData
    case malformedXML(String)

    public var errorDescription: String? {
        switch self {
        case .emptyData:
            return "更新源内容为空"
        case let .malformedXML(detail):
            return "更新源 XML 格式无效：\(detail)"
        }
    }
}

/// Pure, thread-safe parser for Sparkle 2 `appcast.xml` feeds and GitHub Releases API JSON fallback.
public enum EdgeAppcastParser: Sendable {
    public static func parseItems(from data: Data) throws -> [EdgeAppReleaseInfo] {
        guard !data.isEmpty else {
            throw EdgeAppcastParserError.emptyData
        }
        let delegate = AppcastXMLDelegate()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = false
        parser.delegate = delegate
        let success = parser.parse()
        if !success || delegate.parseError != nil {
            let reason = delegate.parseError?.localizedDescription
                ?? parser.parserError?.localizedDescription
                ?? "未知解析错误"
            throw EdgeAppcastParserError.malformedXML(reason)
        }
        return delegate.items
    }

    public static func latestCompatibleRelease(
        from data: Data,
        currentOSVersion: EdgeAppSemVer? = EdgeAppUpdateEnvironment.currentMacOSVersion(),
        includePrereleases: Bool = false
    ) throws -> EdgeAppReleaseInfo? {
        let items = try parseItems(from: data)
        let eligible = items.filter { item in
            if !includePrereleases && item.isPrerelease {
                return false
            }
            if let minOSString = item.minimumSystemVersion,
               let minOS = EdgeAppSemVer(minOSString),
               let currentOSVersion,
               currentOSVersion < minOS {
                return false
            }
            return true
        }

        return eligible.max { lhs, rhs in
            let cmp = EdgeAppSemVer.compareVersion(
                candidateVersion: lhs.version,
                candidateBuild: lhs.buildNumber,
                currentVersion: rhs.version,
                currentBuild: rhs.buildNumber
            )
            if cmp != .orderedSame {
                return cmp == .orderedAscending
            }
            let lhsDate = lhs.publishedAt ?? .distantPast
            let rhsDate = rhs.publishedAt ?? .distantPast
            return lhsDate < rhsDate
        }
    }

    /// Parses GitHub's `/repos/{owner}/{repo}/releases/latest` JSON payload as a read-only fallback
    /// when `appcast.xml` has not yet been published or on ad-hoc dev builds.
    public static func parseGitHubLatestRelease(from data: Data) -> EdgeAppReleaseInfo? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        if (object["draft"] as? Bool) == true {
            return nil
        }
        guard let tagName = (object["tag_name"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !tagName.isEmpty else {
            return nil
        }
        let name = object["name"] as? String
        let body = sanitizeReleaseNotes(object["body"] as? String ?? "")
        let htmlURL = EdgeAppUpdateEnvironment.validatedFeedURL(object["html_url"] as? String)
        let publishedAt = parseDate(object["published_at"] as? String)

        var downloadURL: URL?
        var contentLength: Int64?
        if let assets = object["assets"] as? [[String: Any]] {
            // Prefer .zip (Sparkle archive) then .dmg
            let preferred = assets.first(where: {
                (($0["name"] as? String)?.lowercased().hasSuffix(".zip") ?? false)
                    && EdgeAppUpdateEnvironment.validatedFeedURL($0["browser_download_url"] as? String) != nil
            }) ?? assets.first(where: {
                (($0["name"] as? String)?.lowercased().hasSuffix(".dmg") ?? false)
                    && EdgeAppUpdateEnvironment.validatedFeedURL($0["browser_download_url"] as? String) != nil
            })
            if let preferred {
                downloadURL = EdgeAppUpdateEnvironment.validatedFeedURL(preferred["browser_download_url"] as? String)
                if let sizeNum = preferred["size"] as? NSNumber {
                    contentLength = sizeNum.int64Value
                }
            }
        }

        return EdgeAppReleaseInfo(
            version: tagName,
            buildNumber: nil,
            title: name,
            releaseNotesSummary: body,
            releaseURL: htmlURL,
            downloadURL: downloadURL,
            edSignature: nil,
            contentLength: contentLength,
            minimumSystemVersion: nil,
            publishedAt: publishedAt
        )
    }

    /// Converts HTML or Markdown release notes into clean, concise plain-text highlights.
    public static func sanitizeReleaseNotes(_ raw: String, maxLength: Int = 420) -> String {
        guard !raw.isEmpty else { return "" }
        var text = raw

        // Preserve list breaks and line breaks before stripping HTML tags.
        let breakReplacements: [(String, String)] = [
            (#"(?i)<\s*br\s*/?\s*>"#, "\n"),
            (#"(?i)</\s*p\s*>"#, "\n"),
            (#"(?i)</\s*li\s*>"#, "\n"),
            (#"(?i)<\s*li[^>]*>"#, "• "),
            (#"(?i)</\s*h[1-6]\s*>"#, "\n"),
        ]
        for (pattern, replacement) in breakReplacements {
            text = text.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }

        // Strip remaining HTML tags.
        text = text.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)

        // Decode common HTML entities.
        let entities: [(String, String)] = [
            ("&amp;", "&"),
            ("&lt;", "<"),
            ("&gt;", ">"),
            ("&quot;", "\""),
            ("&#39;", "'"),
            ("&apos;", "'"),
            ("&nbsp;", " "),
        ]
        for (entity, replacement) in entities {
            text = text.replacingOccurrences(of: entity, with: replacement)
        }

        // Normalize lines and strip Markdown heading prefixes.
        let lines = text
            .components(separatedBy: .newlines)
            .map { line -> String in
                var cleaned = line.trimmingCharacters(in: .whitespacesAndNewlines)
                cleaned = cleaned.replacingOccurrences(of: #"^#{1,6}\s+"#, with: "", options: .regularExpression)
                cleaned = cleaned.replacingOccurrences(of: #"^[-*]\s+"#, with: "• ", options: .regularExpression)
                return cleaned
            }
            .filter { !$0.isEmpty }

        let joined = lines.joined(separator: "\n")
        if joined.count <= maxLength {
            return joined
        }
        let cutoffIndex = joined.index(joined.startIndex, offsetBy: maxLength)
        return String(joined[..<cutoffIndex]).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }

    fileprivate static func parseDate(_ raw: String?) -> Date? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }

        let rfc2822Formats = [
            "EEE, dd MMM yyyy HH:mm:ss Z",
            "EEE, d MMM yyyy HH:mm:ss Z",
            "EEE, dd MMM yyyy HH:mm:ss zzz",
            "dd MMM yyyy HH:mm:ss Z",
        ]
        for format in rfc2822Formats {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = format
            if let date = formatter.date(from: trimmed) {
                return date
            }
        }

        let isoWithFractional = ISO8601DateFormatter()
        isoWithFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = isoWithFractional.date(from: trimmed) {
            return date
        }

        let isoBasic = ISO8601DateFormatter()
        isoBasic.formatOptions = [.withInternetDateTime]
        return isoBasic.date(from: trimmed)
    }
}

// MARK: - XMLParser Delegate

private final class AppcastXMLDelegate: NSObject, XMLParserDelegate {
    private struct MutableItem {
        var title: String = ""
        var shortVersionString: String = ""
        var buildVersion: String = ""
        var descriptionText: String = ""
        var linkText: String = ""
        var releaseNotesLinkText: String = ""
        var minimumSystemVersion: String = ""
        var channel: String = ""
        var pubDateText: String = ""
        var enclosureURL: URL?
        var edSignature: String?
        var contentLength: Int64?
        var isIncompatibleOS: Bool = false
    }

    var items: [EdgeAppReleaseInfo] = []
    var parseError: Error?

    private var currentItem: MutableItem?
    private var currentElement: String = ""
    private var currentTextBuffer: String = ""

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let lower = elementName.lowercased()
        currentElement = lower
        currentTextBuffer = ""

        if lower == "item" {
            currentItem = MutableItem()
            return
        }

        guard var item = currentItem else { return }

        if lower == "enclosure" {
            if let osRaw = attributeDict["sparkle:os"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               !osRaw.isEmpty,
               osRaw != "macos",
               osRaw != "osx" {
                item.isIncompatibleOS = true
            }
            if let rawURL = attributeDict["url"] {
                item.enclosureURL = EdgeAppUpdateEnvironment.validatedFeedURL(rawURL)
            }
            if let sig = attributeDict["sparkle:edSignature"]?.trimmingCharacters(in: .whitespacesAndNewlines),
               !sig.isEmpty {
                item.edSignature = sig
            }
            if let lenStr = attributeDict["length"], let len = Int64(lenStr), len >= 0 {
                item.contentLength = len
            }
            if let attrShort = attributeDict["sparkle:shortVersionString"]?.trimmingCharacters(in: .whitespacesAndNewlines),
               !attrShort.isEmpty {
                item.shortVersionString = attrShort
            }
            if let attrVer = attributeDict["sparkle:version"]?.trimmingCharacters(in: .whitespacesAndNewlines),
               !attrVer.isEmpty {
                item.buildVersion = attrVer
            }
            if let attrMinOS = attributeDict["sparkle:minimumSystemVersion"]?.trimmingCharacters(in: .whitespacesAndNewlines),
               !attrMinOS.isEmpty {
                item.minimumSystemVersion = attrMinOS
            }
            currentItem = item
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard currentItem != nil else { return }
        currentTextBuffer.append(string)
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        guard currentItem != nil, let str = String(data: CDATABlock, encoding: .utf8) else { return }
        currentTextBuffer.append(str)
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let lower = elementName.lowercased()
        guard var item = currentItem else { return }

        let value = currentTextBuffer.trimmingCharacters(in: .whitespacesAndNewlines)

        switch lower {
        case "title":
            if !value.isEmpty { item.title = value }
        case "sparkle:shortversionstring":
            if !value.isEmpty { item.shortVersionString = value }
        case "sparkle:version":
            if !value.isEmpty { item.buildVersion = value }
        case "sparkle:minimumsystemversion":
            if !value.isEmpty { item.minimumSystemVersion = value }
        case "sparkle:channel":
            if !value.isEmpty { item.channel = value }
        case "description":
            if !value.isEmpty { item.descriptionText = value }
        case "link":
            if !value.isEmpty { item.linkText = value }
        case "sparkle:releasenoteslink":
            if !value.isEmpty { item.releaseNotesLinkText = value }
        case "pubdate":
            if !value.isEmpty { item.pubDateText = value }
        case "item":
            finalize(item)
            currentItem = nil
            currentElement = ""
            currentTextBuffer = ""
            return
        default:
            break
        }

        currentItem = item
        currentElement = ""
        currentTextBuffer = ""
    }

    func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) {
        self.parseError = parseError
    }

    private func finalize(_ item: MutableItem) {
        guard !item.isIncompatibleOS else { return }

        // Skip non-default channels (e.g. beta) unless encoded as prerelease version.
        var resolvedVersion = item.shortVersionString.nonEmptyOrNil ?? item.buildVersion.nonEmptyOrNil ?? ""
        guard !resolvedVersion.isEmpty else { return }

        if !item.channel.isEmpty,
           let parsed = EdgeAppSemVer(resolvedVersion),
           !parsed.isPrerelease {
            resolvedVersion = "\(parsed.normalizedString)-\(item.channel)"
        }

        // Only accept items that either have a valid HTTPS enclosure URL or a valid HTTPS release URL.
        let releaseURL = EdgeAppUpdateEnvironment.validatedFeedURL(item.releaseNotesLinkText)
            ?? EdgeAppUpdateEnvironment.validatedFeedURL(item.linkText)
        guard item.enclosureURL != nil || releaseURL != nil else { return }

        let notes = EdgeAppcastParser.sanitizeReleaseNotes(item.descriptionText)
        let release = EdgeAppReleaseInfo(
            version: resolvedVersion,
            buildNumber: item.buildVersion.nonEmptyOrNil,
            title: item.title.nonEmptyOrNil,
            releaseNotesSummary: notes,
            releaseURL: releaseURL,
            downloadURL: item.enclosureURL,
            edSignature: item.edSignature,
            contentLength: item.contentLength,
            minimumSystemVersion: item.minimumSystemVersion.nonEmptyOrNil,
            publishedAt: EdgeAppcastParser.parseDate(item.pubDateText)
        )
        items.append(release)
    }
}

private extension String {
    var nonEmptyOrNil: String? {
        isEmpty ? nil : self
    }
}
