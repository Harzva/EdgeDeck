import Foundation

/// Shared `UserDefaults` persistence keys for marketplace auto-update metadata.
/// Kept in `EdgeDeckCore` so `EdgeDeckPreferences` and `EdgeMarketplaceUpdateCoordinator` stay in sync.
public enum EdgeMarketplaceUpdatePersistenceKeys {
    public static let officialMarketplaceFeedEnabled = "EdgeDeck.officialMarketplaceFeedEnabled"
    public static let marketplaceIndexETag = "EdgeDeck.marketplaceIndexETag"
    public static let lastMarketplaceUpdateCheckAt = "EdgeDeck.lastMarketplaceUpdateCheckAt"
}

/// Semantic Version (`major.minor.patch[-prerelease][+build]`) parser and strict weak-order comparator
/// with deterministic fallback for non-SemVer version strings.
public struct EdgePluginVersion: Equatable, Hashable, Comparable, Codable, CustomStringConvertible, Sendable {
    public let rawValue: String
    public let major: Int
    public let minor: Int
    public let patch: Int
    public let coreComponents: [Int]
    public let prerelease: [String]
    public let buildMetadata: String?
    public let isSemVer: Bool

    private let fallbackKey: String

    public init(_ rawValue: String) {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        self.rawValue = trimmed
        self.fallbackKey = trimmed.lowercased()

        guard !trimmed.isEmpty else {
            self.major = 0
            self.minor = 0
            self.patch = 0
            self.coreComponents = [0, 0, 0]
            self.prerelease = []
            self.buildMetadata = nil
            self.isSemVer = false
            return
        }

        // Strip a single optional leading "v"/"V" only when followed by an ASCII digit.
        var working = trimmed
        if (working.hasPrefix("v") || working.hasPrefix("V")),
           let second = working.dropFirst().first,
           second.isASCII, second.isNumber {
            working = String(working.dropFirst())
        }

        // Split build metadata (+...). Per SemVer 2.0.0, build metadata does not affect precedence.
        let buildParts = working.split(separator: "+", maxSplits: 1, omittingEmptySubsequences: false)
        let withoutBuild = String(buildParts[0])
        let parsedBuild: String? = buildParts.count > 1 ? String(buildParts[1]) : nil

        // Split prerelease (-...).
        let preParts = withoutBuild.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let coreString = String(preParts[0])
        let parsedPrerelease: [String]
        if preParts.count > 1 {
            let preRaw = String(preParts[1])
            let identifiers = preRaw.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
            if identifiers.isEmpty || identifiers.contains(where: \.isEmpty) {
                self.major = 0
                self.minor = 0
                self.patch = 0
                self.coreComponents = [0, 0, 0]
                self.prerelease = []
                self.buildMetadata = nil
                self.isSemVer = false
                return
            }
            parsedPrerelease = identifiers
        } else {
            parsedPrerelease = []
        }

        // Parse dot-separated numeric core components.
        let coreTokens = coreString.split(separator: ".", omittingEmptySubsequences: false)
        var parsedCore: [Int] = []
        parsedCore.reserveCapacity(max(3, coreTokens.count))
        var validCore = !coreTokens.isEmpty
        for token in coreTokens {
            guard !token.isEmpty,
                  token.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let number = Int(token),
                  number >= 0 else {
                validCore = false
                break
            }
            parsedCore.append(number)
        }

        guard validCore else {
            self.major = 0
            self.minor = 0
            self.patch = 0
            self.coreComponents = [0, 0, 0]
            self.prerelease = []
            self.buildMetadata = nil
            self.isSemVer = false
            return
        }

        while parsedCore.count < 3 {
            parsedCore.append(0)
        }
        while parsedCore.count > 3 && parsedCore.last == 0 {
            parsedCore.removeLast()
        }

        self.major = parsedCore[0]
        self.minor = parsedCore[1]
        self.patch = parsedCore[2]
        self.coreComponents = parsedCore
        self.prerelease = parsedPrerelease
        self.buildMetadata = parsedBuild
        self.isSemVer = true
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self.init(raw)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public var description: String {
        rawValue
    }

    public static func == (lhs: EdgePluginVersion, rhs: EdgePluginVersion) -> Bool {
        guard lhs.isSemVer == rhs.isSemVer else { return false }
        if lhs.isSemVer {
            return lhs.coreComponents == rhs.coreComponents && lhs.prerelease == rhs.prerelease
        }
        return lhs.fallbackKey == rhs.fallbackKey
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(isSemVer)
        if isSemVer {
            hasher.combine(coreComponents)
            hasher.combine(prerelease)
        } else {
            hasher.combine(fallbackKey)
        }
    }

    public static func < (lhs: EdgePluginVersion, rhs: EdgePluginVersion) -> Bool {
        if lhs.isSemVer != rhs.isSemVer {
            return !lhs.isSemVer && rhs.isSemVer
        }
        if !lhs.isSemVer {
            return lhs.fallbackKey < rhs.fallbackKey
        }

        let maxCount = max(lhs.coreComponents.count, rhs.coreComponents.count)
        for index in 0..<maxCount {
            let leftPart = index < lhs.coreComponents.count ? lhs.coreComponents[index] : 0
            let rightPart = index < rhs.coreComponents.count ? rhs.coreComponents[index] : 0
            if leftPart != rightPart {
                return leftPart < rightPart
            }
        }

        // Release version > prerelease version.
        if lhs.prerelease.isEmpty && rhs.prerelease.isEmpty {
            return false
        }
        if lhs.prerelease.isEmpty {
            return false
        }
        if rhs.prerelease.isEmpty {
            return true
        }

        let shared = min(lhs.prerelease.count, rhs.prerelease.count)
        for index in 0..<shared {
            let lID = lhs.prerelease[index]
            let rID = rhs.prerelease[index]
            if lID == rID { continue }
            let lNum = Self.parseNumericIdentifier(lID)
            let rNum = Self.parseNumericIdentifier(rID)
            switch (lNum, rNum) {
            case let (.some(a), .some(b)):
                return a < b
            case (.some, .none):
                return true
            case (.none, .some):
                return false
            case (.none, .none):
                return lID < rID
            }
        }
        return lhs.prerelease.count < rhs.prerelease.count
    }

    private static func parseNumericIdentifier(_ token: String) -> Int? {
        guard !token.isEmpty, token.allSatisfy({ $0.isASCII && $0.isNumber }) else {
            return nil
        }
        return Int(token)
    }
}

/// Represents a detected newer version available for an installed plugin.
public struct EdgeMarketplaceAvailableUpdate: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let installedVersion: String
    public let availableVersion: String
    public let changelog: String?
    public let catalogItem: EdgeMarketplaceItem
    public let isOfficialVerified: Bool

    public init(
        id: String,
        name: String,
        installedVersion: String,
        availableVersion: String,
        changelog: String? = nil,
        catalogItem: EdgeMarketplaceItem,
        isOfficialVerified: Bool
    ) {
        self.id = id
        self.name = name
        self.installedVersion = installedVersion
        self.availableVersion = availableVersion
        self.changelog = changelog
        self.catalogItem = catalogItem
        self.isOfficialVerified = isOfficialVerified
    }
}

/// Deterministically merges curated built-in marketplace entries with remote feed items,
/// selecting higher SemVer versions (or equal-version remote entries carrying `downloadURL` + `sha256`).
public enum EdgeMarketplaceCatalogMerger {
    public static func merge(
        curated: [EdgeMarketplaceItem],
        remote: [EdgeMarketplaceItem]
    ) -> [EdgeMarketplaceItem] {
        var orderedIDs: [String] = []
        var itemsByID: [String: EdgeMarketplaceItem] = [:]

        func upsert(_ incoming: EdgeMarketplaceItem) {
            guard let existing = itemsByID[incoming.id] else {
                orderedIDs.append(incoming.id)
                itemsByID[incoming.id] = incoming
                return
            }
            if shouldPrefer(incoming: incoming, over: existing) {
                itemsByID[incoming.id] = mergeWinningItem(incoming, fallback: existing)
            }
        }

        for item in curated {
            upsert(item)
        }
        for item in remote {
            upsert(item)
        }

        return orderedIDs.compactMap { itemsByID[$0] }
    }

    private static func shouldPrefer(
        incoming: EdgeMarketplaceItem,
        over existing: EdgeMarketplaceItem
    ) -> Bool {
        let incomingVersion = EdgePluginVersion(incoming.version)
        let existingVersion = EdgePluginVersion(existing.version)

        if incomingVersion != existingVersion {
            return incomingVersion > existingVersion
        }

        // Equal versions: prefer remote item that provides downloadURL + non-empty sha256
        // when existing lacks one, while never allowing an unverified non-official item
        // to shadow an official curated entry at the same version.
        let incomingHasVerifiedDownload = hasVerifiedRemoteArchive(incoming)
        let existingHasVerifiedDownload = hasVerifiedRemoteArchive(existing)
        if incomingHasVerifiedDownload && !existingHasVerifiedDownload {
            if existing.isOfficial && !incoming.isOfficial {
                return false
            }
            return true
        }
        return false
    }

    private static func hasVerifiedRemoteArchive(_ item: EdgeMarketplaceItem) -> Bool {
        guard let download = item.downloadURL?.trimmingCharacters(in: .whitespacesAndNewlines),
              !download.isEmpty,
              let sha = item.sha256?.trimmingCharacters(in: .whitespacesAndNewlines),
              !sha.isEmpty else {
            return false
        }
        return true
    }

    private static func mergeWinningItem(
        _ winner: EdgeMarketplaceItem,
        fallback: EdgeMarketplaceItem
    ) -> EdgeMarketplaceItem {
        EdgeMarketplaceItem(
            id: winner.id,
            name: winner.name.isEmpty ? fallback.name : winner.name,
            subtitle: winner.subtitle.isEmpty ? fallback.subtitle : winner.subtitle,
            version: winner.version,
            author: winner.author.isEmpty ? fallback.author : winner.author,
            icon: winner.icon.isEmpty ? fallback.icon : winner.icon,
            category: winner.category.isEmpty ? fallback.category : winner.category,
            tags: winner.tags.isEmpty ? fallback.tags : winner.tags,
            downloadURL: winner.downloadURL,
            bundledTemplateName: winner.bundledTemplateName ?? fallback.bundledTemplateName,
            sha256: winner.sha256,
            isOfficial: winner.isOfficial,
            isRecommendedDefault: winner.isRecommendedDefault || fallback.isRecommendedDefault,
            showcase: winner.showcase ?? fallback.showcase,
            changelog: winner.changelog ?? fallback.changelog,
            updatedAt: winner.updatedAt ?? fallback.updatedAt
        )
    }
}

/// Computes available plugin updates by comparing installed extension manifests against the merged catalog.
public enum EdgeMarketplaceUpdatePlanner {
    /// True only when an official feed item carries a non-empty SHA-256 checksum,
    /// or when an official update comes directly from a bundled newer template.
    public static func isOfficialVerified(_ item: EdgeMarketplaceItem) -> Bool {
        guard item.isOfficial else { return false }
        if let download = item.downloadURL?.trimmingCharacters(in: .whitespacesAndNewlines),
           !download.isEmpty {
            let sha = item.sha256?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return !sha.isEmpty
        }
        return item.bundledTemplateName != nil
    }

    public static func availableUpdates(
        installed: [EdgeExtensionDescriptor],
        catalog: [EdgeMarketplaceItem]
    ) -> [EdgeMarketplaceAvailableUpdate] {
        let mergedCatalog = EdgeMarketplaceCatalogMerger.merge(curated: [], remote: catalog)
        let catalogByID = Dictionary(uniqueKeysWithValues: mergedCatalog.map { ($0.id, $0) })

        var updates: [EdgeMarketplaceAvailableUpdate] = []
        for descriptor in installed {
            guard let item = catalogByID[descriptor.id] else { continue }
            let hasDownload = !(item.downloadURL?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            let hasBundled = !(item.bundledTemplateName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            guard hasDownload || hasBundled else { continue }

            let installedVer = EdgePluginVersion(descriptor.manifest.version)
            let catalogVer = EdgePluginVersion(item.version)
            guard catalogVer > installedVer else { continue }

            let displayName = item.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? descriptor.manifest.name
                : item.name
            updates.append(
                EdgeMarketplaceAvailableUpdate(
                    id: descriptor.id,
                    name: displayName,
                    installedVersion: descriptor.manifest.version,
                    availableVersion: item.version,
                    changelog: item.changelog,
                    catalogItem: item,
                    isOfficialVerified: isOfficialVerified(item)
                )
            )
        }

        return updates.sorted { lhs, rhs in
            let order = lhs.id.localizedCaseInsensitiveCompare(rhs.id)
            if order != .orderedSame {
                return order == .orderedAscending
            }
            return lhs.id < rhs.id
        }
    }
}

/// Pure stale-check policy to avoid background polling timers and unnecessary network traffic.
public enum EdgeMarketplaceStalePolicy {
    public static let defaultIntervalSeconds: TimeInterval = 21_600 // 6 hours

    public static func shouldCheck(
        lastCheckedAt: Date?,
        now: Date = Date(),
        intervalSeconds: TimeInterval = defaultIntervalSeconds
    ) -> Bool {
        guard let lastCheckedAt else { return true }
        guard intervalSeconds > 0 else { return true }
        return now.timeIntervalSince(lastCheckedAt) >= intervalSeconds
    }
}
