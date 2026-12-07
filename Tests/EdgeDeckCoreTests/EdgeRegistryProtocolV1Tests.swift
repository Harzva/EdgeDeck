import CryptoKit
import EdgeDeckCore
import Foundation
import XCTest

private final class MockRegistryV1Store: @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)
    private let lock = NSLock()
    private var handlers: [String: Handler] = [:]

    func setHandler(for host: String, _ handler: @escaping Handler) {
        lock.lock()
        handlers[host] = handler
        lock.unlock()
    }

    func removeHandler(for host: String) {
        lock.lock()
        handlers.removeValue(forKey: host)
        lock.unlock()
    }

    func handler(for host: String) -> Handler? {
        lock.lock()
        defer { lock.unlock() }
        return handlers[host]
    }
}

private final class MockRegistryV1URLProtocol: URLProtocol {
    static let store = MockRegistryV1Store()

    override class func canInit(with request: URLRequest) -> Bool {
        guard let host = request.url?.host else { return false }
        return store.handler(for: host) != nil
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let host = request.url?.host,
              let handler = Self.store.handler(for: host) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !data.isEmpty {
                client?.urlProtocol(self, didLoad: data)
            }
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

final class EdgeRegistryProtocolV1Tests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("edgedeck-v1-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
        try super.tearDownWithError()
    }

    // MARK: - 1. Feed Decoding, Legacy Compat, Protocol v2 & Non-HTTPS Rejections

    func testDecodeRegistryFeedJSONEnvelopeLegacyCompatAndSecurityRejections() throws {
        let v1JSON = """
        {
          "protocolVersion": 1,
          "registryId": "edgedeck-official",
          "name": "EdgeDeck Official Registry",
          "generatedAt": "2026-12-07T08:00:00Z",
          "publicKey": "ed25519:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=",
          "items": [
            {
              "id": "demo-ext",
              "name": "Demo Extension",
              "subtitle": "Registry v1 sample",
              "version": "1.2.0",
              "author": "EdgeDeck",
              "minHostVersion": "0.3.0",
              "channel": "stable",
              "homepage": "https://edgedeck.example/demo",
              "repository": "https://github.com/example/demo",
              "license": "MIT",
              "mirrors": ["https://mirror.example/demo.edgedeckext"],
              "treeSha256": "\(String(repeating: "a", count: 64))",
              "signature": "ed25519:BBBB",
              "platforms": ["darwin-arm64", "darwin-universal"],
              "artifacts": {
                "darwin-universal": {
                  "url": "https://cdn.example/demo-1.2.0.edgedeckext",
                  "mirrors": ["https://mirror2.example/demo-1.2.0.edgedeckext"],
                  "format": "zip",
                  "sizeBytes": 4096,
                  "sha256": "\(String(repeating: "b", count: 64))",
                  "treeSha256": "\(String(repeating: "c", count: 64))",
                  "signature": "ed25519:CCCC"
                }
              }
            }
          ]
        }
        """
        let feed = try EdgeMarketplaceCatalog.decodeRegistryFeedJSON(Data(v1JSON.utf8))
        XCTAssertEqual(feed.protocolVersion, 1)
        XCTAssertEqual(feed.registryId, "edgedeck-official")
        XCTAssertEqual(feed.name, "EdgeDeck Official Registry")
        XCTAssertEqual(feed.publicKey, "ed25519:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=")
        XCTAssertEqual(feed.items.count, 1)
        let item = try XCTUnwrap(feed.items.first)
        XCTAssertEqual(item.minHostVersion, "0.3.0")
        XCTAssertEqual(item.mirrors, ["https://mirror.example/demo.edgedeckext"])
        XCTAssertEqual(item.artifacts["darwin-universal"]?.mirrors, ["https://mirror2.example/demo-1.2.0.edgedeckext"])
        XCTAssertEqual(item.artifacts["darwin-universal"]?.treeSha256, String(repeating: "c", count: 64))

        // Legacy bare JSON array compatibility.
        let bareArrayJSON = """
        [
          {
            "id": "legacy-bare",
            "name": "Legacy Bare",
            "version": "1.0.0",
            "downloadURL": "https://cdn.example/legacy.edgedeckext"
          }
        ]
        """
        let bareFeed = try EdgeMarketplaceCatalog.decodeRegistryFeedJSON(Data(bareArrayJSON.utf8))
        XCTAssertEqual(bareFeed.protocolVersion, 1)
        XCTAssertEqual(bareFeed.items.map(\.id), ["legacy-bare"])

        // Legacy { "items": [...] } envelope without protocolVersion.
        let legacyEnvelopeJSON = """
        { "items": [{ "id": "legacy-env", "name": "Legacy Env", "version": "1.0.0" }] }
        """
        let legacyEnvFeed = try EdgeMarketplaceCatalog.decodeRegistryFeedJSON(Data(legacyEnvelopeJSON.utf8))
        XCTAssertEqual(legacyEnvFeed.protocolVersion, 1)
        XCTAssertEqual(legacyEnvFeed.items.map(\.id), ["legacy-env"])

        // Reject protocolVersion: 2 even if future items have an incompatible shape.
        let futureV2JSON = """
        { "protocolVersion": 2, "items": [{ "futureFieldOnly": true }] }
        """
        XCTAssertThrowsError(try EdgeMarketplaceCatalog.decodeRegistryFeedJSON(Data(futureV2JSON.utf8))) { error in
            XCTAssertEqual(error as? EdgeMarketplaceError, .unsupportedProtocolVersion(2))
        }

        // Reject non-HTTPS mirror URL inside artifact.
        let insecureArtifactMirrorJSON = """
        {
          "protocolVersion": 1,
          "items": [{
            "id": "bad-mirror",
            "name": "Bad Mirror",
            "version": "1.0.0",
            "artifacts": {
              "any": {
                "url": "https://cdn.example/ok.edgedeckext",
                "mirrors": ["http://insecure.example/bad.edgedeckext"],
                "sha256": "\(String(repeating: "1", count: 64))"
              }
            }
          }]
        }
        """
        XCTAssertThrowsError(try EdgeMarketplaceCatalog.decodeRegistryFeedJSON(Data(insecureArtifactMirrorJSON.utf8))) { error in
            XCTAssertEqual(error as? EdgeMarketplaceError, .insecureFeedURL("http://insecure.example/bad.edgedeckext"))
        }

        // Reject non-HTTPS artifact primary URL.
        let insecureArtifactURLJSON = """
        {
          "protocolVersion": 1,
          "items": [{
            "id": "bad-artifact-url",
            "name": "Bad Artifact URL",
            "version": "1.0.0",
            "artifacts": {
              "any": {
                "url": "http://insecure.example/ok.edgedeckext",
                "sha256": "\(String(repeating: "1", count: 64))"
              }
            }
          }]
        }
        """
        XCTAssertThrowsError(try EdgeMarketplaceCatalog.decodeRegistryFeedJSON(Data(insecureArtifactURLJSON.utf8))) { error in
            XCTAssertEqual(error as? EdgeMarketplaceError, .insecureFeedURL("http://insecure.example/ok.edgedeckext"))
        }

        // Reject non-HTTPS downloadURL even in legacy bare JSON array.
        let insecureBareArrayJSON = """
        [{ "id": "bad-bare", "name": "Bad Bare", "downloadURL": "http://insecure.example/x.zip" }]
        """
        XCTAssertThrowsError(try EdgeMarketplaceCatalog.decodeRegistryFeedJSON(Data(insecureBareArrayJSON.utf8))) { error in
            XCTAssertEqual(error as? EdgeMarketplaceError, .insecureFeedURL("http://insecure.example/x.zip"))
        }
    }

    // MARK: - 2. Artifact Resolution Priority & Legacy Synthesis

    func testResolvedArtifactPlatformPriorityLegacySynthesisAndNil() {
        let arm = EdgeRegistryArtifact(url: "https://cdn.example/arm.zip", sha256: "aaa")
        let uni = EdgeRegistryArtifact(url: "https://cdn.example/uni.zip", sha256: "bbb")
        let any = EdgeRegistryArtifact(url: "https://cdn.example/any.zip", sha256: "ccc")
        let x64 = EdgeRegistryArtifact(url: "https://cdn.example/x64.zip", sha256: "ddd")

        let allItem = EdgeMarketplaceItem(
            id: "multi",
            name: "Multi",
            subtitle: "",
            artifacts: ["darwin-arm64": arm, "darwin-universal": uni, "any": any]
        )
        XCTAssertEqual(allItem.resolvedArtifact(for: "darwin-arm64"), arm)
        XCTAssertEqual(allItem.resolvedArtifact(for: "darwin-x86_64"), uni)

        let anyOnlyItem = EdgeMarketplaceItem(
            id: "any-only",
            name: "Any",
            subtitle: "",
            artifacts: ["any": any]
        )
        XCTAssertEqual(anyOnlyItem.resolvedArtifact(for: "darwin-arm64"), any)

        let x64OnlyItem = EdgeMarketplaceItem(
            id: "x64-only",
            name: "x64",
            subtitle: "",
            artifacts: ["darwin-x86_64": x64]
        )
        XCTAssertNil(x64OnlyItem.resolvedArtifact(for: "darwin-arm64"))

        // Legacy downloadURL synthesis when artifacts map is empty.
        let legacyItem = EdgeMarketplaceItem(
            id: "legacy",
            name: "Legacy",
            subtitle: "",
            downloadURL: "https://cdn.example/legacy.zip",
            sha256: "deadbeef",
            mirrors: ["https://mirror.example/legacy.zip"],
            treeSha256: "feedface",
            sizeBytes: 1234,
            signature: "ed25519:SIG"
        )
        let synthesized = legacyItem.resolvedArtifact(for: "darwin-arm64")
        XCTAssertEqual(synthesized?.url, "https://cdn.example/legacy.zip")
        XCTAssertEqual(synthesized?.mirrors, ["https://mirror.example/legacy.zip"])
        XCTAssertEqual(synthesized?.sha256, "deadbeef")
        XCTAssertEqual(synthesized?.treeSha256, "feedface")
        XCTAssertEqual(synthesized?.signature, "ed25519:SIG")
        XCTAssertEqual(synthesized?.sizeBytes, 1234)
    }

    // MARK: - 3. Compatibility Checks (SemVer Host + Platform)

    func testCheckCompatibilityHostSemVerAndPlatform() {
        let item = EdgeMarketplaceItem(
            id: "compat-ext",
            name: "Compat",
            subtitle: "",
            minHostVersion: "0.4.0",
            artifacts: [
                "darwin-arm64": EdgeRegistryArtifact(url: "https://cdn.example/a.zip", sha256: "abc")
            ]
        )
        XCTAssertEqual(
            EdgeRegistryProtocolV1.checkCompatibility(item: item, hostVersion: "0.4.0", platform: "darwin-arm64"),
            .compatible
        )
        XCTAssertEqual(
            EdgeRegistryProtocolV1.checkCompatibility(item: item, hostVersion: "0.3.0", platform: "darwin-arm64"),
            .incompatibleHost(required: "0.4.0", current: "0.3.0")
        )
        XCTAssertEqual(
            EdgeRegistryProtocolV1.checkCompatibility(item: item, hostVersion: "0.5.0", platform: "darwin-x86_64"),
            .unsupportedPlatform(current: "darwin-x86_64", available: ["darwin-arm64"])
        )

        let platformsOnlyItem = EdgeMarketplaceItem(
            id: "plat-ext",
            name: "Plat",
            subtitle: "",
            platforms: ["darwin-x86_64"]
        )
        XCTAssertEqual(
            EdgeRegistryProtocolV1.checkCompatibility(item: platformsOnlyItem, hostVersion: "0.3.0", platform: "darwin-arm64"),
            .unsupportedPlatform(current: "darwin-arm64", available: ["darwin-x86_64"])
        )
    }

    // MARK: - 4. Canonical Signing Message & Ed25519 Signature Verification

    func testCanonicalSigningMessageAndEd25519SignatureVerification() throws {
        let withTree = EdgeRegistryProtocolV1.canonicalSigningMessage(
            id: "hello-widget",
            version: "1.2.3",
            archiveSHA256: "ABCDEF01",
            treeSHA256: "9988AABB"
        )
        XCTAssertEqual(
            String(data: withTree, encoding: .utf8),
            "edgedeck-ext-v1\nhello-widget\n1.2.3\nabcdef01\n9988aabb"
        )

        let withoutTree = EdgeRegistryProtocolV1.canonicalSigningMessage(
            id: "hello-widget",
            version: "1.2.3",
            archiveSHA256: "ABCDEF01",
            treeSHA256: nil
        )
        XCTAssertEqual(
            String(data: withoutTree, encoding: .utf8),
            "edgedeck-ext-v1\nhello-widget\n1.2.3\nabcdef01\n"
        )

        let privateKey = Curve25519.Signing.PrivateKey()
        let otherKey = Curve25519.Signing.PrivateKey()
        let sigData = try privateKey.signature(for: withTree)
        let pubField = "ed25519:\(privateKey.publicKey.rawRepresentation.base64EncodedString())"
        let sigField = "ed25519:\(sigData.base64EncodedString())"

        XCTAssertTrue(EdgeRegistryProtocolV1.verifyEd25519Signature(sigField, message: withTree, publicKeyField: pubField))
        // Also works without the "ed25519:" prefix.
        XCTAssertTrue(
            EdgeRegistryProtocolV1.verifyEd25519Signature(
                sigData.base64EncodedString(),
                message: withTree,
                publicKeyField: privateKey.publicKey.rawRepresentation.base64EncodedString()
            )
        )
        // Tampered payload rejected.
        XCTAssertFalse(EdgeRegistryProtocolV1.verifyEd25519Signature(sigField, message: withoutTree, publicKeyField: pubField))
        // Wrong public key rejected.
        let wrongPubField = "ed25519:\(otherKey.publicKey.rawRepresentation.base64EncodedString())"
        XCTAssertFalse(EdgeRegistryProtocolV1.verifyEd25519Signature(sigField, message: withTree, publicKeyField: wrongPubField))
        // Malformed lengths rejected.
        XCTAssertFalse(EdgeRegistryProtocolV1.verifyEd25519Signature("ed25519:AAAA", message: withTree, publicKeyField: pubField))
    }

    // MARK: - 5. Local Archive Verification, Atomic Swap, Config Preservation & Rollback

    func testInstallOrUpgradeFromLocalArchiveVerificationAtomicSwapAndRollback() throws {
        let extensionsDir = tempRoot.appendingPathComponent("Extensions", isDirectory: true)
        let configsDir = tempRoot.appendingPathComponent("ExtensionConfigs", isDirectory: true)
        let trustURL = tempRoot.appendingPathComponent("extensions-trust.json", isDirectory: false)
        try FileManager.default.createDirectory(at: extensionsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: configsDir, withIntermediateDirectories: true)
        let trustStore = EdgeExtensionTrustStore(fileURL: trustURL)

        let builtV1 = try buildSignedExtensionArchive(id: "atomic-demo", version: "1.0.0", body: "v1-payload")
        let builtV2 = try buildSignedExtensionArchive(id: "atomic-demo", version: "1.1.0", body: "v2-payload")

        // 5a) Pre-extract archive SHA-256 mismatch rejected BEFORE ZIP parsing/extraction.
        let notAZip = tempRoot.appendingPathComponent("corrupt.edgedeckext", isDirectory: false)
        try Data("not a zip at all".utf8).write(to: notAZip)
        XCTAssertThrowsError(
            try EdgeRegistryProtocolV1.installOrUpgradeFromLocalArchive(
                archiveURL: notAZip,
                expectedArchiveSHA256: String(repeating: "0", count: 64),
                into: extensionsDir,
                extensionConfigsDirectory: configsDir,
                trustStore: trustStore
            )
        ) { error in
            guard case .checksumMismatch = error as? EdgeMarketplaceError else {
                return XCTFail("Expected checksumMismatch before extraction, got \(error)")
            }
        }

        // 5b) Post-extract treeSha256 mismatch rejected BEFORE swap.
        XCTAssertThrowsError(
            try EdgeRegistryProtocolV1.installOrUpgradeFromLocalArchive(
                archiveURL: builtV1.archiveURL,
                expectedExtensionID: "atomic-demo",
                expectedArchiveSHA256: builtV1.archiveSHA256,
                expectedTreeSHA256: String(repeating: "f", count: 64),
                into: extensionsDir,
                extensionConfigsDirectory: configsDir,
                trustStore: trustStore
            )
        ) { error in
            guard case .treeChecksumMismatch = error as? EdgeMarketplaceError else {
                return XCTFail("Expected treeChecksumMismatch, got \(error)")
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: extensionsDir.appendingPathComponent("atomic-demo").path))

        // 5c) Tampered Ed25519 signature rejected.
        let wrongKey = Curve25519.Signing.PrivateKey()
        let wrongPubKeyField = "ed25519:\(wrongKey.publicKey.rawRepresentation.base64EncodedString())"
        XCTAssertThrowsError(
            try EdgeRegistryProtocolV1.installOrUpgradeFromLocalArchive(
                archiveURL: builtV1.archiveURL,
                expectedExtensionID: "atomic-demo",
                expectedArchiveSHA256: builtV1.archiveSHA256,
                expectedTreeSHA256: builtV1.treeSHA256,
                expectedSignature: builtV1.signatureField,
                registryPublicKey: wrongPubKeyField,
                into: extensionsDir,
                extensionConfigsDirectory: configsDir,
                trustStore: trustStore
            )
        ) { error in
            guard case .signatureVerificationFailed = error as? EdgeMarketplaceError else {
                return XCTFail("Expected signatureVerificationFailed, got \(error)")
            }
        }

        // 5d) Fresh signed install of v1.0.0 succeeds.
        let installResult = try EdgeRegistryProtocolV1.installOrUpgradeFromLocalArchive(
            archiveURL: builtV1.archiveURL,
            expectedExtensionID: "atomic-demo",
            expectedArchiveSHA256: builtV1.archiveSHA256,
            expectedTreeSHA256: builtV1.treeSHA256,
            expectedSignature: builtV1.signatureField,
            registryPublicKey: builtV1.publicKeyField,
            into: extensionsDir,
            extensionConfigsDirectory: configsDir,
            trustStore: trustStore
        )
        XCTAssertTrue(installResult.signatureVerified)
        XCTAssertFalse(installResult.wasUpgrade)
        XCTAssertNil(installResult.previousVersion)
        XCTAssertEqual(installResult.newVersion, "1.0.0")

        // Trust v1.0.0 and write user config file in ExtensionConfigs/<id>.json.
        try trustStore.trust(installResult.descriptor)
        XCTAssertEqual(try trustStore.trustStatus(for: installResult.descriptor), .trusted)
        let configURL = configsDir.appendingPathComponent("atomic-demo.json", isDirectory: false)
        let originalConfigData = Data("{\"refreshSeconds\":42,\"userNote\":\"keep-me\"}".utf8)
        try originalConfigData.write(to: configURL)

        // 5e) Simulated failure during atomic swap rolls back v1.0.0 intact with zero debris!
        enum SimulatedSwapError: Error { case diskFull }
        XCTAssertThrowsError(
            try EdgeRegistryProtocolV1.installOrUpgradeFromLocalArchive(
                archiveURL: builtV2.archiveURL,
                expectedExtensionID: "atomic-demo",
                expectedArchiveSHA256: builtV2.archiveSHA256,
                expectedTreeSHA256: builtV2.treeSHA256,
                expectedSignature: builtV2.signatureField,
                registryPublicKey: builtV2.publicKeyField,
                into: extensionsDir,
                extensionConfigsDirectory: configsDir,
                trustStore: trustStore,
                simulatedFailureHookForTesting: { throw SimulatedSwapError.diskFull }
            )
        ) { error in
            guard case .atomicSwapFailed = error as? EdgeMarketplaceError else {
                return XCTFail("Expected atomicSwapFailed, got \(error)")
            }
        }

        // Verify v1.0.0 is still intact on disk, trust was NOT revoked, and zero stage/backup debris remains.
        let installedDir = extensionsDir.appendingPathComponent("atomic-demo", isDirectory: true)
        let restoredPayload = try String(contentsOf: installedDir.appendingPathComponent("index.html"), encoding: .utf8)
        XCTAssertTrue(restoredPayload.contains("v1-payload"))
        let entriesAfterRollback = try FileManager.default.contentsOfDirectory(atPath: extensionsDir.path)
        XCTAssertEqual(entriesAfterRollback, ["atomic-demo"])

        // 5f) Atomic upgrade v1.0.0 -> v1.1.0 succeeds, preserves ExtensionConfigs verbatim, and revokes trust.
        let upgradeResult = try EdgeRegistryProtocolV1.installOrUpgradeFromLocalArchive(
            archiveURL: builtV2.archiveURL,
            expectedExtensionID: "atomic-demo",
            expectedArchiveSHA256: builtV2.archiveSHA256,
            expectedTreeSHA256: builtV2.treeSHA256,
            expectedSignature: builtV2.signatureField,
            registryPublicKey: builtV2.publicKeyField,
            into: extensionsDir,
            extensionConfigsDirectory: configsDir,
            trustStore: trustStore
        )
        XCTAssertTrue(upgradeResult.wasUpgrade)
        XCTAssertEqual(upgradeResult.previousVersion, "1.0.0")
        XCTAssertEqual(upgradeResult.newVersion, "1.1.0")
        XCTAssertTrue(upgradeResult.signatureVerified)
        XCTAssertTrue(upgradeResult.preservedConfig)
        XCTAssertEqual(try Data(contentsOf: configURL), originalConfigData)
        XCTAssertEqual(try trustStore.trustStatus(for: upgradeResult.descriptor), .untrusted)
        let upgradedPayload = try String(contentsOf: installedDir.appendingPathComponent("index.html"), encoding: .utf8)
        XCTAssertTrue(upgradedPayload.contains("v2-payload"))
        let entriesAfterUpgrade = try FileManager.default.contentsOfDirectory(atPath: extensionsDir.path)
        XCTAssertEqual(entriesAfterUpgrade, ["atomic-demo"])
    }

    // MARK: - 6. Mirror Failover Download (503 -> 200) & fetchRemoteFeed

    func testDownloadAndInstallOrUpgradeMirrorFailover() async throws {
        let extensionsDir = tempRoot.appendingPathComponent("Extensions", isDirectory: true)
        let configsDir = tempRoot.appendingPathComponent("ExtensionConfigs", isDirectory: true)
        let trustStore = EdgeExtensionTrustStore(fileURL: tempRoot.appendingPathComponent("trust.json"))
        try FileManager.default.createDirectory(at: extensionsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: configsDir, withIntermediateDirectories: true)

        let built = try buildSignedExtensionArchive(id: "mirror-demo", version: "2.0.0", body: "mirror-ok")
        let archiveBytes = try Data(contentsOf: built.archiveURL)

        let primaryHost = "primary-\(UUID().uuidString.lowercased()).example"
        let mirrorHost = "mirror-\(UUID().uuidString.lowercased()).example"
        let primaryURL = URL(string: "https://\(primaryHost)/mirror-demo.edgedeckext")!
        let mirrorURL = URL(string: "https://\(mirrorHost)/mirror-demo.edgedeckext")!

        MockRegistryV1URLProtocol.store.setHandler(for: primaryHost) { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 503,
                httpVersion: "HTTP/1.1",
                headerFields: nil
            )!
            return (response, Data("service unavailable".utf8))
        }
        MockRegistryV1URLProtocol.store.setHandler(for: mirrorHost) { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Length": "\(archiveBytes.count)"]
            )!
            return (response, archiveBytes)
        }
        defer {
            MockRegistryV1URLProtocol.store.removeHandler(for: primaryHost)
            MockRegistryV1URLProtocol.store.removeHandler(for: mirrorHost)
        }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockRegistryV1URLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        let item = EdgeMarketplaceItem(
            id: "mirror-demo",
            name: "Mirror Demo",
            subtitle: "Failover test",
            version: "2.0.0",
            minHostVersion: "0.3.0",
            artifacts: [
                "darwin-universal": EdgeRegistryArtifact(
                    url: primaryURL.absoluteString,
                    mirrors: [mirrorURL.absoluteString],
                    sha256: built.archiveSHA256,
                    treeSha256: built.treeSHA256,
                    signature: built.signatureField
                )
            ]
        )

        let result = try await EdgeRegistryProtocolV1.downloadAndInstallOrUpgrade(
            item: item,
            into: extensionsDir,
            extensionConfigsDirectory: configsDir,
            trustStore: trustStore,
            registryPublicKey: built.publicKeyField,
            hostVersion: "0.3.0",
            platform: "darwin-arm64",
            session: session
        )
        XCTAssertEqual(result.usedSourceURL, mirrorURL)
        XCTAssertTrue(result.signatureVerified)
        XCTAssertEqual(result.newVersion, "2.0.0")
        XCTAssertEqual(result.archiveSHA256, built.archiveSHA256)
        XCTAssertEqual(result.treeFingerprint.treeSHA256, built.treeSHA256)
    }

    // MARK: - Helpers

    private struct BuiltSignedArchive {
        let archiveURL: URL
        let archiveSHA256: String
        let treeSHA256: String
        let publicKeyField: String
        let signatureField: String
    }

    private func buildSignedExtensionArchive(
        id: String,
        version: String,
        body: String
    ) throws -> BuiltSignedArchive {
        let workDir = tempRoot.appendingPathComponent("build-\(id)-\(version)-\(UUID().uuidString)", isDirectory: true)
        let extDir = workDir.appendingPathComponent(id, isDirectory: true)
        try FileManager.default.createDirectory(at: extDir, withIntermediateDirectories: true)

        let manifestJSON = """
        {
          "schemaVersion": 2,
          "id": "\(id)",
          "name": "Test \(id)",
          "version": "\(version)",
          "entry": "index.html",
          "actions": []
        }
        """
        try Data(manifestJSON.utf8).write(to: extDir.appendingPathComponent("manifest.json", isDirectory: false))
        try Data("<!doctype html><html><body>\(body)</body></html>".utf8)
            .write(to: extDir.appendingPathComponent("index.html", isDirectory: false))

        let archiveURL = workDir.appendingPathComponent("\(id)-\(version).edgedeckext", isDirectory: false)
        try EdgeMarketplaceCatalog.exportExtensionArchive(extensionDirectory: extDir, to: archiveURL)

        let archiveSHA256 = try EdgeRegistryProtocolV1.computeArchiveSHA256(at: archiveURL)
        let manifest = try JSONDecoder().decode(
            EdgeExtensionManifest.self,
            from: Data(contentsOf: extDir.appendingPathComponent("manifest.json"))
        )
        let tempStore = EdgeExtensionTrustStore(fileURL: workDir.appendingPathComponent("ephemeral-trust.json"))
        let fp = try tempStore.fingerprint(for: EdgeExtensionDescriptor(rootURL: extDir, manifest: manifest))
        let treeSHA256 = try XCTUnwrap(fp.treeSHA256)

        let privateKey = Curve25519.Signing.PrivateKey()
        let message = EdgeRegistryProtocolV1.canonicalSigningMessage(
            id: id,
            version: version,
            archiveSHA256: archiveSHA256,
            treeSHA256: treeSHA256
        )
        let signature = try privateKey.signature(for: message)
        return BuiltSignedArchive(
            archiveURL: archiveURL,
            archiveSHA256: archiveSHA256,
            treeSHA256: treeSHA256,
            publicKeyField: "ed25519:\(privateKey.publicKey.rawRepresentation.base64EncodedString())",
            signatureField: "ed25519:\(signature.base64EncodedString())"
        )
    }
}
