import CryptoKit
import Foundation

public extension EdgeRegistryArtifact {
    /// Ordered list of HTTPS candidate URLs (primary URL followed by mirrors).
    var candidateURLs: [URL] {
        var result: [URL] = []
        var seen: Set<String> = []
        for raw in [url] + mirrors {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  seen.insert(trimmed).inserted,
                  let parsed = URL(string: trimmed),
                  parsed.scheme?.lowercased() == "https",
                  let host = parsed.host,
                  !host.isEmpty else {
                continue
            }
            result.append(parsed)
        }
        return result
    }
}

public extension EdgeMarketplaceItem {
    /// Resolves the best matching artifact for `platform` (`platform` -> `"darwin-universal"` -> `"any"`).
    /// Falls back to synthesizing an artifact from top-level `downloadURL` when `artifacts` is empty.
    func resolvedArtifact(
        for platform: String = EdgeRegistryProtocolV1.currentPlatformIdentifier
    ) -> EdgeRegistryArtifact? {
        if !artifacts.isEmpty {
            for key in [platform, "darwin-universal", "any"] {
                if let match = artifacts[key] {
                    return match
                }
            }
            return nil
        }
        guard let rawURL = downloadURL?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawURL.isEmpty else {
            return nil
        }
        return EdgeRegistryArtifact(
            url: rawURL,
            mirrors: mirrors,
            format: "zip",
            sizeBytes: sizeBytes,
            sha256: sha256?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            treeSha256: treeSha256,
            signature: signature
        )
    }
}

public enum EdgeRegistryCompatibilityStatus: Equatable, Sendable {
    case compatible
    case incompatibleHost(required: String, current: String)
    case unsupportedPlatform(current: String, available: [String])
}

public struct EdgeRegistryUpgradeResult: Equatable, Sendable {
    public let descriptor: EdgeExtensionDescriptor
    public let previousVersion: String?
    public let newVersion: String
    public let archiveSHA256: String
    public let treeFingerprint: EdgeExtensionFingerprint
    public let signatureVerified: Bool
    public let usedSourceURL: URL?
    public let preservedConfig: Bool
    public let wasUpgrade: Bool

    public init(
        descriptor: EdgeExtensionDescriptor,
        previousVersion: String?,
        newVersion: String,
        archiveSHA256: String,
        treeFingerprint: EdgeExtensionFingerprint,
        signatureVerified: Bool,
        usedSourceURL: URL?,
        preservedConfig: Bool,
        wasUpgrade: Bool
    ) {
        self.descriptor = descriptor
        self.previousVersion = previousVersion
        self.newVersion = newVersion
        self.archiveSHA256 = archiveSHA256
        self.treeFingerprint = treeFingerprint
        self.signatureVerified = signatureVerified
        self.usedSourceURL = usedSourceURL
        self.preservedConfig = preservedConfig
        self.wasUpgrade = wasUpgrade
    }
}

/// EdgeDeck Registry Protocol v1: compatibility gating, Ed25519 signature verification,
/// mirror-failover downloads, and atomic same-volume install/upgrade with rollback.
public enum EdgeRegistryProtocolV1 {
    public static var currentPlatformIdentifier: String {
        #if arch(arm64)
        return "darwin-arm64"
        #else
        return "darwin-x86_64"
        #endif
    }

    public static var currentHostVersion: String {
        if let raw = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return "0.3.0"
    }

    public static func checkCompatibility(
        item: EdgeMarketplaceItem,
        hostVersion: String = currentHostVersion,
        platform: String = currentPlatformIdentifier
    ) -> EdgeRegistryCompatibilityStatus {
        if let minHost = item.minHostVersion?.trimmingCharacters(in: .whitespacesAndNewlines),
           !minHost.isEmpty,
           EdgePluginVersion(hostVersion) < EdgePluginVersion(minHost) {
            return .incompatibleHost(required: minHost, current: hostVersion)
        }

        if !item.artifacts.isEmpty {
            if item.resolvedArtifact(for: platform) == nil {
                return .unsupportedPlatform(
                    current: platform,
                    available: Array(item.artifacts.keys).sorted()
                )
            }
        } else if !item.platforms.isEmpty {
            let allowed = Set(item.platforms.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) })
            if !allowed.contains(platform) && !allowed.contains("darwin-universal") && !allowed.contains("any") {
                return .unsupportedPlatform(current: platform, available: item.platforms)
            }
        }

        return .compatible
    }

    /// Canonical Ed25519 signing payload (UTF-8, strictly no trailing newline).
    public static func canonicalSigningMessage(
        id: String,
        version: String,
        archiveSHA256: String,
        treeSHA256: String?
    ) -> Data {
        let payload = "edgedeck-ext-v1\n\(id)\n\(version)\n\(archiveSHA256.lowercased())\n\(treeSHA256?.lowercased() ?? "")"
        return Data(payload.utf8)
    }

    /// Verifies an Ed25519 signature (`"ed25519:<base64>"` or raw base64) against `publicKeyField`.
    public static func verifyEd25519Signature(
        _ signatureField: String,
        message: Data,
        publicKeyField: String
    ) -> Bool {
        guard let pubKeyBytes = decodeEd25519Base64(publicKeyField, expectedByteCount: 32),
              let sigBytes = decodeEd25519Base64(signatureField, expectedByteCount: 64) else {
            return false
        }
        guard let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: pubKeyBytes) else {
            return false
        }
        return publicKey.isValidSignature(sigBytes, for: message)
    }

    public static func computeArchiveSHA256(at url: URL) throws -> String {
        try EdgeMarketplaceCatalog.sha256Hex(of: url)
    }

    /// Verifies, extracts, fingerprints, optionally verifies Ed25519 signature, and atomically swaps
    /// a local extension archive into `extensionsDirectory/<id>/` with full rollback on failure.
    @discardableResult
    public static func installOrUpgradeFromLocalArchive(
        archiveURL: URL,
        expectedExtensionID: String? = nil,
        expectedVersion: String? = nil,
        expectedArchiveSHA256: String? = nil,
        expectedTreeSHA256: String? = nil,
        expectedSignature: String? = nil,
        registryPublicKey: String? = nil,
        into extensionsDirectory: URL = EdgeAppPaths.shared.extensionsDirectory,
        extensionConfigsDirectory: URL? = EdgeAppPaths.shared.extensionConfigsDirectory,
        trustStore: EdgeExtensionTrustStore? = nil,
        allowOverwrite: Bool = true,
        simulatedFailureHookForTesting: (() throws -> Void)? = nil
    ) throws -> EdgeRegistryUpgradeResult {
        let archiveSHA256 = try computeArchiveSHA256(at: archiveURL)
        if let expectedArchive = normalizeSHA256(expectedArchiveSHA256), !expectedArchive.isEmpty {
            guard archiveSHA256 == expectedArchive else {
                throw EdgeMarketplaceError.checksumMismatch(expected: expectedArchive, actual: archiveSHA256)
            }
        }

        _ = try EdgeMarketplaceCatalog.preflightArchive(at: archiveURL)

        let manager = FileManager.default
        let tempStaging = manager.temporaryDirectory
            .appendingPathComponent("edgedeck-v1-extract-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: tempStaging, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: tempStaging) }

        try extractZipArchive(archiveURL, to: tempStaging)

        let macosxMeta = tempStaging.appendingPathComponent("__MACOSX", isDirectory: true)
        if manager.fileExists(atPath: macosxMeta.path) {
            try? manager.removeItem(at: macosxMeta)
        }

        try EdgeMarketplaceCatalog.verifyExtractedTreeSafe(at: tempStaging)
        let sourceRoot = try EdgeMarketplaceCatalog.locateExtensionRoot(in: tempStaging)
        let manifestURL = sourceRoot.appendingPathComponent("manifest.json", isDirectory: false)
        let manifestData = try Data(contentsOf: manifestURL)
        let manifest: EdgeExtensionManifest
        do {
            manifest = try JSONDecoder().decode(EdgeExtensionManifest.self, from: manifestData)
            try EdgeExtensionPathPolicy.validate(manifest: manifest, rootURL: sourceRoot)
        } catch {
            throw EdgeMarketplaceError.manifestMissingOrInvalid(error.localizedDescription)
        }

        if let expectedExtensionID, !expectedExtensionID.isEmpty, manifest.id != expectedExtensionID {
            throw EdgeMarketplaceError.manifestMissingOrInvalid(
                "archive manifest id '\(manifest.id)' does not match expected '\(expectedExtensionID)'"
            )
        }
        if let expectedVersion, !expectedVersion.isEmpty, manifest.version != expectedVersion {
            throw EdgeMarketplaceError.manifestMissingOrInvalid(
                "archive manifest version '\(manifest.version)' does not match expected '\(expectedVersion)'"
            )
        }

        _ = EdgeExtensionTrustStore.purgePythonBytecodeCaches(in: sourceRoot)

        let stagedDescriptor = EdgeExtensionDescriptor(rootURL: sourceRoot, manifest: manifest)
        let fingerprintStore = trustStore ?? EdgeExtensionTrustStore(
            fileURL: tempStaging.appendingPathComponent(".ephemeral-trust.json", isDirectory: false)
        )
        let treeFingerprint = try fingerprintStore.fingerprint(for: stagedDescriptor)

        let normalizedExpectedTree = normalizeSHA256(expectedTreeSHA256)
        let signingTreeSHA256: String?
        if let expectedTree = normalizedExpectedTree, !expectedTree.isEmpty {
            let actualTree = treeFingerprint.treeSHA256 ?? ""
            guard actualTree == expectedTree else {
                throw EdgeMarketplaceError.treeChecksumMismatch(
                    expected: expectedTree,
                    actual: actualTree
                )
            }
            signingTreeSHA256 = expectedTree
        } else {
            signingTreeSHA256 = nil
        }

        var signatureVerified = false
        let trimmedSig = expectedSignature?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let trimmedPubKey = registryPublicKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmedSig.isEmpty && !trimmedPubKey.isEmpty {
            let message = canonicalSigningMessage(
                id: manifest.id,
                version: manifest.version,
                archiveSHA256: archiveSHA256,
                treeSHA256: signingTreeSHA256
            )
            guard verifyEd25519Signature(trimmedSig, message: message, publicKeyField: trimmedPubKey) else {
                throw EdgeMarketplaceError.signatureVerificationFailed(
                    "invalid Ed25519 signature for \(manifest.id)@\(manifest.version)"
                )
            }
            signatureVerified = true
        }

        // Atomic same-volume swap with rollback (never touches ExtensionConfigs/<id>.json).
        let resolvedExtensionsDir = extensionsDirectory.standardizedFileURL
        try manager.createDirectory(at: resolvedExtensionsDir, withIntermediateDirectories: true)
        let targetDir = resolvedExtensionsDir.appendingPathComponent(manifest.id, isDirectory: true)
        let targetExists = manager.fileExists(atPath: targetDir.path)

        if targetExists && !allowOverwrite {
            throw EdgeMarketplaceError.io("Extension already exists: \(manifest.id)")
        }

        let previousVersion: String? = targetExists ? readInstalledVersion(at: targetDir) : nil
        let swapToken = UUID().uuidString
        let sameVolumeStage = resolvedExtensionsDir
            .appendingPathComponent(".edgedeck-stage-\(manifest.id)-\(swapToken)", isDirectory: true)

        do {
            try manager.copyItem(at: sourceRoot, to: sameVolumeStage)
            _ = EdgeExtensionTrustStore.purgePythonBytecodeCaches(in: sameVolumeStage)
        } catch {
            try? manager.removeItem(at: sameVolumeStage)
            throw EdgeMarketplaceError.atomicSwapFailed("failed to stage extension: \(error.localizedDescription)")
        }

        if targetExists {
            let backupDir = resolvedExtensionsDir
                .appendingPathComponent(".edgedeck-backup-\(manifest.id)-\(swapToken)", isDirectory: true)
            do {
                try manager.moveItem(at: targetDir, to: backupDir)
            } catch {
                try? manager.removeItem(at: sameVolumeStage)
                throw EdgeMarketplaceError.atomicSwapFailed("failed to back up existing extension: \(error.localizedDescription)")
            }

            do {
                try simulatedFailureHookForTesting?()
                try manager.moveItem(at: sameVolumeStage, to: targetDir)
            } catch {
                if manager.fileExists(atPath: targetDir.path) {
                    try? manager.removeItem(at: targetDir)
                }
                try? manager.moveItem(at: backupDir, to: targetDir)
                try? manager.removeItem(at: sameVolumeStage)
                throw EdgeMarketplaceError.atomicSwapFailed(error.localizedDescription)
            }
            try? manager.removeItem(at: backupDir)
        } else {
            do {
                try simulatedFailureHookForTesting?()
                try manager.moveItem(at: sameVolumeStage, to: targetDir)
            } catch {
                try? manager.removeItem(at: sameVolumeStage)
                throw EdgeMarketplaceError.atomicSwapFailed(error.localizedDescription)
            }
        }

        if let trustStore {
            try trustStore.revoke(extensionID: manifest.id)
        }

        let preservedConfig: Bool
        if let configsDir = extensionConfigsDirectory {
            let configFile = configsDir.standardizedFileURL.appendingPathComponent("\(manifest.id).json", isDirectory: false)
            preservedConfig = manager.fileExists(atPath: configFile.path)
        } else {
            preservedConfig = false
        }

        return EdgeRegistryUpgradeResult(
            descriptor: EdgeExtensionDescriptor(rootURL: targetDir, manifest: manifest),
            previousVersion: previousVersion,
            newVersion: manifest.version,
            archiveSHA256: archiveSHA256,
            treeFingerprint: treeFingerprint,
            signatureVerified: signatureVerified,
            usedSourceURL: nil,
            preservedConfig: preservedConfig,
            wasUpgrade: targetExists
        )
    }

    /// Checks host/platform compatibility, downloads from primary URL or mirrors with failover,
    /// and performs verified atomic install/upgrade.
    @discardableResult
    public static func downloadAndInstallOrUpgrade(
        item: EdgeMarketplaceItem,
        into extensionsDirectory: URL = EdgeAppPaths.shared.extensionsDirectory,
        extensionConfigsDirectory: URL? = EdgeAppPaths.shared.extensionConfigsDirectory,
        trustStore: EdgeExtensionTrustStore? = nil,
        registryPublicKey: String? = nil,
        hostVersion: String = currentHostVersion,
        platform: String = currentPlatformIdentifier,
        requireChecksumForUpgrade: Bool = true,
        session: URLSession? = nil
    ) async throws -> EdgeRegistryUpgradeResult {
        switch checkCompatibility(item: item, hostVersion: hostVersion, platform: platform) {
        case .compatible:
            break
        case let .incompatibleHost(required, current):
            throw EdgeMarketplaceError.incompatibleHostVersion(required: required, current: current)
        case let .unsupportedPlatform(current, _):
            throw EdgeMarketplaceError.unsupportedPlatform(current)
        }

        guard let artifact = item.resolvedArtifact(for: platform) else {
            throw EdgeMarketplaceError.unsupportedPlatform(platform)
        }

        let targetDir = extensionsDirectory.standardizedFileURL.appendingPathComponent(item.id, isDirectory: true)
        let targetExists = FileManager.default.fileExists(atPath: targetDir.path)
        let normalizedSHA = artifact.sha256.trimmingCharacters(in: .whitespacesAndNewlines)
        if targetExists && requireChecksumForUpgrade && normalizedSHA.isEmpty {
            throw EdgeMarketplaceError.checksumMismatch(expected: "<required-sha256>", actual: "<missing>")
        }

        let candidates = artifact.candidateURLs
        guard !candidates.isEmpty else {
            throw EdgeMarketplaceError.insecureFeedURL(artifact.url)
        }

        let ownedSession: URLSession?
        let activeSession: URLSession
        if let session {
            ownedSession = nil
            activeSession = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 20
            config.timeoutIntervalForResource = 60
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            let created = URLSession(configuration: config)
            ownedSession = created
            activeSession = created
        }
        defer { ownedSession?.invalidateAndCancel() }

        var downloadedData: Data?
        var usedURL: URL?
        var failures: [String] = []

        for candidate in candidates {
            var request = URLRequest(url: candidate, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
            request.httpMethod = "GET"
            do {
                let (data, response) = try await activeSession.data(for: request)
                if let http = response as? HTTPURLResponse {
                    guard (200...299).contains(http.statusCode) else {
                        failures.append("\(candidate.absoluteString): HTTP \(http.statusCode)")
                        continue
                    }
                    if http.expectedContentLength > Int64(EdgeMarketplaceCatalog.maxArchiveBytes) {
                        throw EdgeMarketplaceError.archiveTooLarge(UInt64(http.expectedContentLength))
                    }
                }
                if UInt64(data.count) > EdgeMarketplaceCatalog.maxArchiveBytes {
                    throw EdgeMarketplaceError.archiveTooLarge(UInt64(data.count))
                }
                downloadedData = data
                usedURL = candidate
                break
            } catch let error as EdgeMarketplaceError {
                throw error
            } catch {
                failures.append("\(candidate.absoluteString): \(error.localizedDescription)")
            }
        }

        guard let payload = downloadedData, let sourceURL = usedURL else {
            throw EdgeMarketplaceError.downloadFailed(failures.joined(separator: "; "))
        }

        let tempArchive = FileManager.default.temporaryDirectory
            .appendingPathComponent("edgedeck-dl-\(item.id)-\(UUID().uuidString).zip", isDirectory: false)
        try payload.write(to: tempArchive, options: .atomic)
        defer { try? FileManager.default.removeItem(at: tempArchive) }

        let result = try installOrUpgradeFromLocalArchive(
            archiveURL: tempArchive,
            expectedExtensionID: item.id,
            expectedVersion: nil,
            expectedArchiveSHA256: normalizedSHA.isEmpty ? nil : normalizedSHA,
            expectedTreeSHA256: artifact.treeSha256 ?? item.treeSha256,
            expectedSignature: artifact.signature ?? item.signature,
            registryPublicKey: registryPublicKey,
            into: extensionsDirectory,
            extensionConfigsDirectory: extensionConfigsDirectory,
            trustStore: trustStore,
            allowOverwrite: true
        )

        return EdgeRegistryUpgradeResult(
            descriptor: result.descriptor,
            previousVersion: result.previousVersion,
            newVersion: result.newVersion,
            archiveSHA256: result.archiveSHA256,
            treeFingerprint: result.treeFingerprint,
            signatureVerified: result.signatureVerified,
            usedSourceURL: sourceURL,
            preservedConfig: result.preservedConfig,
            wasUpgrade: result.wasUpgrade
        )
    }

    // MARK: - Private Helpers

    private static func normalizeSHA256(_ raw: String?) -> String? {
        guard let raw else { return nil }
        var normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if normalized.hasPrefix("sha256:") {
            normalized = String(normalized.dropFirst("sha256:".count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return normalized
    }

    private static func decodeEd25519Base64(_ field: String, expectedByteCount: Int) -> Data? {
        var trimmed = field.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasPrefix("ed25519:") {
            trimmed = String(trimmed.dropFirst("ed25519:".count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !trimmed.isEmpty,
              let decoded = Data(base64Encoded: trimmed),
              decoded.count == expectedByteCount else {
            return nil
        }
        return decoded
    }

    private static func readInstalledVersion(at extensionDirectory: URL) -> String? {
        let manifestURL = extensionDirectory.appendingPathComponent("manifest.json", isDirectory: false)
        guard let data = try? Data(contentsOf: manifestURL),
              let manifest = try? JSONDecoder().decode(EdgeExtensionManifest.self, from: data) else {
            return nil
        }
        return manifest.version
    }

    private static func extractZipArchive(_ archiveURL: URL, to destination: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-x", "-k", archiveURL.standardizedFileURL.path, destination.path]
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
    }
}
