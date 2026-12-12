import Foundation

/// Lightweight app state stays local. Media follows the independently selected volume.
/// Supports injectable `baseURL` and `homeDirectoryURL` for deterministic, isolated tests.
public struct EdgeAppPaths: Equatable, Sendable {
    public static let shared = EdgeAppPaths()

    public let baseURL: URL
    public let homeDirectoryURL: URL

    public init(
        baseURL: URL? = nil,
        homeDirectoryURL: URL = FileManager.default.homeDirectoryForCurrentUser
    ) {
        let normalizedHome = homeDirectoryURL.standardizedFileURL
        self.homeDirectoryURL = normalizedHome
        if let baseURL {
            self.baseURL = baseURL.standardizedFileURL
        } else {
            let appSupport = FileManager.default.urls(
                for: .applicationSupportDirectory,
                in: .userDomainMask
            ).first ?? normalizedHome.appendingPathComponent("Library/Application Support", isDirectory: true)
            self.baseURL = appSupport
                .appendingPathComponent("EdgeDeck", isDirectory: true)
                .standardizedFileURL
        }
    }

    public var extensionsDirectory: URL {
        baseURL.appendingPathComponent("Extensions", isDirectory: true)
    }

    public var extensionConfigsDirectory: URL {
        baseURL.appendingPathComponent("ExtensionConfigs", isDirectory: true)
    }

    public var extensionTrustFileURL: URL {
        baseURL.appendingPathComponent("extensions-trust.json", isDirectory: false)
    }

    public var skinsDirectory: URL {
        baseURL.appendingPathComponent("Skins", isDirectory: true)
    }

    public var iconPacksDirectory: URL {
        baseURL.appendingPathComponent("IconPacks", isDirectory: true)
    }

    public var screenshotsDirectory: URL {
        mediaRootURL.appendingPathComponent("Screenshots", isDirectory: true)
    }

    public var screenshotsStagingDirectory: URL {
        screenshotsDirectory.appendingPathComponent("Staging", isDirectory: true)
    }

    public var systemScreenshotsDirectory: URL {
        screenshotsDirectory.appendingPathComponent("System", isDirectory: true)
    }

    public var screenshotsImportedDirectory: URL {
        screenshotsDirectory.appendingPathComponent("Imported", isDirectory: true)
    }

    public var screenshotsPinnedDirectory: URL {
        screenshotsDirectory.appendingPathComponent("Pinned", isDirectory: true)
    }

    public var recordingsDirectory: URL {
        mediaRootURL.appendingPathComponent("Recordings", isDirectory: true)
    }

    public var mediaDownloadsDirectory: URL {
        mediaRootURL.appendingPathComponent("MediaDownloads", isDirectory: true)
    }

    public var dropRelayDirectory: URL {
        mediaRootURL.appendingPathComponent("DropRelay", isDirectory: true)
    }

    /// Managed Staging Shelf root on the active media volume.
    /// Each staged item receives its own `<item-uuid>/` sandbox folder so `WKWebView` read access is strictly scoped.
    public var stagingDirectory: URL {
        mediaRootURL.appendingPathComponent("Staging", isDirectory: true)
    }

    public func stagingItemDirectory(for itemID: UUID) -> URL {
        stagingDirectory.appendingPathComponent(itemID.uuidString, isDirectory: true)
    }

    public var schemasDirectory: URL {
        baseURL.appendingPathComponent("Schemas", isDirectory: true)
    }

    public var tendederoScreenshotsDirectory: URL {
        homeDirectoryURL
            .appendingPathComponent("Library/Application Support/Tendedero/Screenshots", isDirectory: true)
            .standardizedFileURL
    }

    public func extensionDirectory(for extensionID: String) -> URL {
        extensionsDirectory.appendingPathComponent(extensionID, isDirectory: true)
    }

    public func extensionConfigFileURL(for extensionID: String) -> URL {
        extensionConfigsDirectory.appendingPathComponent("\(extensionID).json", isDirectory: false)
    }

    public func skinDirectory(for skinID: String) -> URL {
        skinsDirectory.appendingPathComponent(skinID, isDirectory: true)
    }

    public func skinFileURL(for skinID: String) -> URL {
        skinDirectory(for: skinID).appendingPathComponent("skin.json", isDirectory: false)
    }

    public func iconPackDirectory(for packID: String) -> URL {
        iconPacksDirectory.appendingPathComponent(packID, isDirectory: true)
    }

    public func iconPackManifestURL(for packID: String) -> URL {
        iconPackDirectory(for: packID).appendingPathComponent("pack.json", isDirectory: false)
    }

    /// Creates the canonical EdgeDeck directory tree if missing. Never touches TCC-protected folders.
    public func ensureCoreDirectories(fileManager: FileManager = .default) throws {
        let directories = [
            baseURL,
            extensionsDirectory,
            extensionConfigsDirectory,
            skinsDirectory,
            iconPacksDirectory,
            schemasDirectory,
        ]
        for directory in directories {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        // Starting the app and working with preferences must not require an attached drive.
        guard !hasMediaLocation else { return }
        for directory in [
            screenshotsStagingDirectory,
            screenshotsImportedDirectory,
            screenshotsPinnedDirectory,
            stagingDirectory,
            recordingsDirectory,
            mediaDownloadsDirectory,
        ] {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        }
    }

    /// Reads the configured macOS screencapture location without accessing the folder itself.
    /// Defaults to `~/Desktop` when unset, matching macOS behavior.
    public func systemScreencaptureLocation(
        defaults: UserDefaults? = UserDefaults(suiteName: "com.apple.screencapture")
    ) -> URL {
        if let raw = (defaults?.string(forKey: "location-screenshot") ?? defaults?.string(forKey: "location"))?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty {
            let expanded = (raw as NSString).expandingTildeInPath
            return URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL
        }
        return homeDirectoryURL.appendingPathComponent("Desktop", isDirectory: true).standardizedFileURL
    }

    /// Returns true if `url` is `~/Desktop`, `~/Documents`, `~/Downloads`, or any descendant thereof.
    /// Cold-start code MUST check this predicate before scanning any directory so zero TCC prompts occur.
    public func isTCCProtectedDirectory(_ url: URL) -> Bool {
        Self.isTCCProtectedDirectory(url, homeDirectoryURL: homeDirectoryURL)
    }

    public static func isTCCProtectedDirectory(
        _ url: URL,
        homeDirectoryURL: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> Bool {
        guard url.isFileURL else { return false }
        let protectedNames = ["Desktop", "Documents", "Downloads"]

        let candidatePaths = [
            normalizePath(url.standardizedFileURL.path),
            normalizePath(url.standardizedFileURL.resolvingSymlinksInPath().path),
        ]
        let homeRoots = Set([
            normalizePath(homeDirectoryURL.standardizedFileURL.path),
            normalizePath(homeDirectoryURL.standardizedFileURL.resolvingSymlinksInPath().path),
        ])

        for homeRoot in homeRoots {
            for name in protectedNames {
                let protectedRoot = normalizePath((homeRoot as NSString).appendingPathComponent(name))
                for candidate in candidatePaths {
                    if candidate == protectedRoot || candidate.hasPrefix(protectedRoot + "/") {
                        return true
                    }
                }
            }
        }
        return false
    }

    private static func normalizePath(_ raw: String) -> String {
        var path = (raw as NSString).standardizingPath
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        return path.lowercased()
    }
}
