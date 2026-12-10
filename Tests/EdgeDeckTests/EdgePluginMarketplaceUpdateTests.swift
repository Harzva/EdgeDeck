import CryptoKit
import EdgeDeck
import EdgeDeckCore
import Foundation
import XCTest

private final class MockMarketplaceUIProtocolStore: @unchecked Sendable {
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

private final class MockMarketplaceUIURLProtocol: URLProtocol {
    static let store = MockMarketplaceUIProtocolStore()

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

@MainActor
final class EdgePluginMarketplaceUpdateTests: XCTestCase {
    private var tempRoot: URL!
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var registeredHosts: [String] = []

    override func setUp() async throws {
        // XCTestCase has no custom asynchronous setup; keep fixture creation on the main actor.
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("edgedeck-ui-market-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        suiteName = "com.edgedeck.ui.market.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        registeredHosts = []
    }

    override func tearDown() async throws {
        for host in registeredHosts {
            MockMarketplaceUIURLProtocol.store.removeHandler(for: host)
        }
        registeredHosts = []
        if let suiteName, let defaults {
            defaults.removePersistentDomain(forName: suiteName)
        }
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
    }

    // MARK: - Helpers

    private func makeMockSession(host: String, handler: @escaping MockMarketplaceUIProtocolStore.Handler) -> URLSession {
        MockMarketplaceUIURLProtocol.store.setHandler(for: host, handler)
        registeredHosts.append(host)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockMarketplaceUIURLProtocol.self]
        return URLSession(configuration: config)
    }

    private func makeIsolatedEnvironment() throws -> (EdgeAppPaths, EdgeExtensionManager, EdgeDeckPreferences) {
        let paths = EdgeAppPaths(baseURL: tempRoot)
        try paths.ensureCoreDirectories()
        let catalog = EdgeExtensionCatalog(directoryURL: paths.extensionsDirectory)
        let trustStore = EdgeExtensionTrustStore(fileURL: paths.extensionTrustFileURL)
        let configStore = EdgeExtensionConfigStore(directoryURL: paths.extensionConfigsDirectory)
        let manager = EdgeExtensionManager(
            catalog: catalog,
            trustStore: trustStore,
            configStore: configStore,
            userDefaults: defaults
        )
        let preferences = EdgeDeckPreferences(defaults: defaults)
        return (paths, manager, preferences)
    }

    private func writeExtensionFolder(
        id: String,
        name: String,
        version: String,
        into parentDir: URL
    ) throws -> URL {
        let dir = parentDir.appendingPathComponent(id, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let actionsDir = dir.appendingPathComponent("actions", isDirectory: true)
        try FileManager.default.createDirectory(at: actionsDir, withIntermediateDirectories: true)

        let scriptURL = actionsDir.appendingPathComponent("main.py")
        let script = "#!/usr/bin/env python3\nprint('{\"ok\": true, \"version\": \"\(version)\"}')\n"
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        let manifestJSON = """
        {
          "id": "\(id)",
          "name": "\(name)",
          "version": "\(version)",
          "subtitle": "Test plugin \(version)",
          "icon": "sparkles",
          "actions": [
            {
              "id": "run",
              "title": "Run",
              "path": "actions/main.py",
              "readOnly": true,
              "timeoutSeconds": 10
            }
          ]
        }
        """
        try manifestJSON.write(
            to: dir.appendingPathComponent("manifest.json"),
            atomically: true,
            encoding: .utf8
        )
        return dir
    }

    // MARK: - 1. Registry v1 Public Key Tracking, ETag 304 & V1 Merge Preservation

    func testRegistryV1FeedPublicKeyTrackingETag304AndV1MergePreservation() async throws {
        let (paths, manager, preferences) = try makeIsolatedEnvironment()
        _ = try writeExtensionFolder(
            id: "system-controls",
            name: "系统快捷控制",
            version: "1.0.0",
            into: paths.extensionsDirectory
        )
        manager.reload()

        let privateKey = Curve25519.Signing.PrivateKey()
        let pubKeyField = "ed25519:\(privateKey.publicKey.rawRepresentation.base64EncodedString())"
        let dummySHA = String(repeating: "a", count: 64)
        let dummyTree = String(repeating: "b", count: 64)
        let dummySig = "ed25519:\(Data(repeating: 0x11, count: 64).base64EncodedString())"
        let host = "registry-v1-\(UUID().uuidString.lowercased()).test"
        let feedURL = URL(string: "https://\(host)/index.json")!

        let feedPayload = """
        {
          "protocolVersion": 1,
          "registryId": "io.edgedeck.official",
          "name": "EdgeDeck Official",
          "generatedAt": "2026-12-07T00:00:00Z",
          "publicKey": "\(pubKeyField)",
          "items": [
            {
              "id": "system-controls",
              "name": "系统快捷控制",
              "subtitle": "Registry v1 updated build",
              "version": "1.2.0",
              "author": "EdgeDeck Official",
              "icon": "slider.horizontal.3",
              "category": "system",
              "isOfficial": true,
              "minHostVersion": "0.3.0",
              "releaseNotes": "新增代理诊断与零权限优化",
              "artifacts": {
                "darwin-universal": {
                  "url": "https://\(host)/system-controls-1.2.0.edgedeckext",
                  "mirrors": ["https://mirror.\(host)/system-controls-1.2.0.edgedeckext"],
                  "format": "zip",
                  "sha256": "\(dummySHA)",
                  "treeSha256": "\(dummyTree)",
                  "signature": "\(dummySig)"
                }
              }
            }
          ]
        }
        """

        let session = makeMockSession(host: host) { request in
            if request.value(forHTTPHeaderField: "If-None-Match") == "\"etag-v1\"" {
                let resp = HTTPURLResponse(
                    url: request.url!,
                    statusCode: 304,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["ETag": "\"etag-v1\""]
                )!
                return (resp, Data())
            }
            let resp = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json", "ETag": "\"etag-v1\""]
            )!
            return (resp, Data(feedPayload.utf8))
        }

        let coordinator = EdgeMarketplaceUpdateCoordinator(
            urlSession: session,
            officialFeedURL: feedURL,
            fallbackFeedURL: nil,
            cacheFileURL: tempRoot.appendingPathComponent("official-cache.json"),
            hostVersion: "0.3.0",
            platform: "darwin-arm64"
        )

        await coordinator.checkForUpdates(extensionManager: manager, preferences: preferences, force: true)

        XCTAssertNil(coordinator.lastError)
        XCTAssertEqual(coordinator.officialRegistryPublicKey, pubKeyField)
        XCTAssertEqual(coordinator.registryPublicKey(for: "system-controls"), pubKeyField)
        XCTAssertEqual(coordinator.lastETag, "\"etag-v1\"")

        let mergedItem = try XCTUnwrap(coordinator.mergedCatalogItems.first(where: { $0.id == "system-controls" }))
        XCTAssertEqual(mergedItem.version, "1.2.0")
        XCTAssertEqual(mergedItem.bundledTemplateName, "system-controls")
        XCTAssertEqual(mergedItem.minHostVersion, "0.3.0")
        XCTAssertEqual(mergedItem.artifacts["darwin-universal"]?.mirrors.count, 1)
        XCTAssertEqual(mergedItem.artifacts["darwin-universal"]?.treeSha256, dummyTree)
        XCTAssertTrue(coordinator.hasDeclaredSignature(for: mergedItem))

        XCTAssertEqual(coordinator.availableUpdates.count, 1)
        XCTAssertEqual(coordinator.availableUpdates.first?.availableVersion, "1.2.0")
        XCTAssertTrue(coordinator.availableUpdates.first?.isOfficialVerified == true)

        // Second check sends If-None-Match and receives HTTP 304 -> cached items & publicKey survive!
        await coordinator.checkForUpdates(extensionManager: manager, preferences: preferences, force: true)
        XCTAssertEqual(coordinator.officialRegistryPublicKey, pubKeyField)
        XCTAssertEqual(coordinator.registryPublicKey(for: "system-controls"), pubKeyField)
        XCTAssertEqual(coordinator.availableUpdates.count, 1)
    }

    // MARK: - 2. Compatibility Gating (minHostVersion & unsupportedPlatform)

    func testCompatibilityGatingDisablesIncompatibleHostAndUnsupportedPlatformUpdates() async throws {
        let (paths, manager, preferences) = try makeIsolatedEnvironment()
        _ = try writeExtensionFolder(id: "host-gated", name: "Host Gated", version: "1.0.0", into: paths.extensionsDirectory)
        _ = try writeExtensionFolder(id: "arch-gated", name: "Arch Gated", version: "1.0.0", into: paths.extensionsDirectory)
        manager.reload()

        let host = "compat-\(UUID().uuidString.lowercased()).test"
        let feedURL = URL(string: "https://\(host)/index.json")!
        let sha = String(repeating: "c", count: 64)
        let feedJSON = """
        {
          "protocolVersion": 1,
          "registryId": "io.edgedeck.official",
          "name": "EdgeDeck Official",
          "generatedAt": "2026-12-07T00:00:00Z",
          "items": [
            {
              "id": "host-gated",
              "name": "Host Gated",
              "subtitle": "Needs newer host",
              "version": "2.0.0",
              "author": "EdgeDeck Official",
              "category": "workspace",
              "isOfficial": true,
              "minHostVersion": "0.9.0",
              "downloadURL": "https://\(host)/host-gated-2.0.0.edgedeckext",
              "sha256": "\(sha)"
            },
            {
              "id": "arch-gated",
              "name": "Arch Gated",
              "subtitle": "Intel only",
              "version": "2.0.0",
              "author": "EdgeDeck Official",
              "category": "workspace",
              "isOfficial": true,
              "artifacts": {
                "darwin-x86_64": {
                  "url": "https://\(host)/arch-gated-2.0.0.edgedeckext",
                  "format": "zip",
                  "sha256": "\(sha)"
                }
              }
            }
          ]
        }
        """
        let session = makeMockSession(host: host) { request in
            let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
            return (resp, Data(feedJSON.utf8))
        }

        let coordinator = EdgeMarketplaceUpdateCoordinator(
            urlSession: session,
            officialFeedURL: feedURL,
            fallbackFeedURL: nil,
            cacheFileURL: tempRoot.appendingPathComponent("compat-cache.json"),
            hostVersion: "0.3.0",
            platform: "darwin-arm64"
        )

        await coordinator.checkForUpdates(extensionManager: manager, preferences: preferences, force: true)

        // Incompatible items must NOT be queued into actionable availableUpdates.
        XCTAssertTrue(coordinator.availableUpdates.isEmpty)

        let hostItem = try XCTUnwrap(coordinator.mergedCatalogItems.first(where: { $0.id == "host-gated" }))
        let hostStatus = coordinator.compatibilityStatus(for: hostItem)
        XCTAssertEqual(hostStatus, .incompatibleHost(required: "0.9.0", current: "0.3.0"))
        XCTAssertEqual(EdgePluginMarketplaceView.compatibilityWarningBadgeText(for: hostStatus), "需 EdgeDeck v0.9.0+")
        XCTAssertTrue(
            EdgePluginMarketplaceView.compatibilityDetailMessage(for: hostStatus, availableVersion: "2.0.0")?
                .contains("EdgeDeck v0.9.0+") == true
        )

        let archItem = try XCTUnwrap(coordinator.mergedCatalogItems.first(where: { $0.id == "arch-gated" }))
        let archStatus = coordinator.compatibilityStatus(for: archItem)
        XCTAssertEqual(archStatus, .unsupportedPlatform(current: "darwin-arm64", available: ["darwin-x86_64"]))
        XCTAssertEqual(EdgePluginMarketplaceView.compatibilityWarningBadgeText(for: archStatus), "不支持当前平台")

        // Attempting to force-update an incompatible item fails cleanly with incompatibleHostVersion.
        let syntheticUpdate = EdgeMarketplaceAvailableUpdate(
            id: hostItem.id,
            name: hostItem.name,
            installedVersion: "1.0.0",
            availableVersion: "2.0.0",
            catalogItem: hostItem,
            isOfficialVerified: true
        )
        let result = await coordinator.updateSingle(syntheticUpdate, extensionManager: manager)
        switch result {
        case .success:
            XCTFail("Expected incompatibleHostVersion failure")
        case let .failure(error):
            XCTAssertEqual(error as? EdgeMarketplaceError, .incompatibleHostVersion(required: "0.9.0", current: "0.3.0"))
        }
    }

    // MARK: - 3. Signed Mirror-Failover Atomic Upgrade & Origin Label

    func testSignedMirrorFailoverAtomicUpgradeRecordsSignatureVerifiedAndPreservesConfig() async throws {
        let (paths, manager, preferences) = try makeIsolatedEnvironment()
        let pluginID = "signed-widget"
        _ = try writeExtensionFolder(id: pluginID, name: "Signed Widget", version: "1.0.0", into: paths.extensionsDirectory)

        // Write user config that MUST survive atomic upgrade verbatim.
        let configURL = paths.extensionConfigFileURL(for: pluginID)
        let originalConfig = #"{"refreshSeconds": 45, "customNote": "keep-me"}"#
        try originalConfig.write(to: configURL, atomically: true, encoding: .utf8)
        manager.reload()

        // Build v1.1.0 extension archive in a separate staging directory.
        let buildRoot = tempRoot.appendingPathComponent("build-v110", isDirectory: true)
        let v110Dir = try writeExtensionFolder(id: pluginID, name: "Signed Widget", version: "1.1.0", into: buildRoot)
        let archiveURL = tempRoot.appendingPathComponent("\(pluginID)-1.1.0.edgedeckext")
        try EdgeMarketplaceCatalog.exportExtensionArchive(extensionDirectory: v110Dir, to: archiveURL)
        let archiveData = try Data(contentsOf: archiveURL)
        let archiveSHA = try EdgeRegistryProtocolV1.computeArchiveSHA256(at: archiveURL)

        let v110Manifest = try JSONDecoder().decode(
            EdgeExtensionManifest.self,
            from: Data(contentsOf: v110Dir.appendingPathComponent("manifest.json"))
        )
        let v110Descriptor = EdgeExtensionDescriptor(rootURL: v110Dir, manifest: v110Manifest)
        let treeSHA = try XCTUnwrap(manager.trustStore.fingerprint(for: v110Descriptor).treeSHA256)

        // Sign canonical v1 payload with Curve25519.
        let privateKey = Curve25519.Signing.PrivateKey()
        let pubKeyField = "ed25519:\(privateKey.publicKey.rawRepresentation.base64EncodedString())"
        let signingPayload = EdgeRegistryProtocolV1.canonicalSigningMessage(
            id: pluginID,
            version: "1.1.0",
            archiveSHA256: archiveSHA,
            treeSHA256: treeSHA
        )
        let signatureBytes = try privateKey.signature(for: signingPayload)
        let signatureField = "ed25519:\(signatureBytes.base64EncodedString())"

        let host = "signed-mirror-\(UUID().uuidString.lowercased()).test"
        let feedURL = URL(string: "https://\(host)/index.json")!
        let primaryArchiveURL = "https://\(host)/primary/\(pluginID)-1.1.0.edgedeckext"
        let mirrorArchiveURL = "https://\(host)/mirror/\(pluginID)-1.1.0.edgedeckext"

        let feedJSON = """
        {
          "protocolVersion": 1,
          "registryId": "io.edgedeck.official",
          "name": "EdgeDeck Official",
          "generatedAt": "2026-12-07T00:00:00Z",
          "publicKey": "\(pubKeyField)",
          "items": [
            {
              "id": "\(pluginID)",
              "name": "Signed Widget",
              "subtitle": "Signed v1.1.0",
              "version": "1.1.0",
              "author": "EdgeDeck Official",
              "category": "workspace",
              "isOfficial": true,
              "minHostVersion": "0.3.0",
              "artifacts": {
                "any": {
                  "url": "\(primaryArchiveURL)",
                  "mirrors": ["\(mirrorArchiveURL)"],
                  "format": "zip",
                  "sha256": "\(archiveSHA)",
                  "treeSha256": "\(treeSHA)",
                  "signature": "\(signatureField)"
                }
              }
            }
          ]
        }
        """

        let session = makeMockSession(host: host) { request in
            let path = request.url?.path ?? ""
            if path == "/index.json" {
                let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (resp, Data(feedJSON.utf8))
            }
            if path.hasPrefix("/primary/") {
                let resp = HTTPURLResponse(url: request.url!, statusCode: 503, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (resp, Data())
            }
            if path.hasPrefix("/mirror/") {
                let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (resp, archiveData)
            }
            let resp = HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!
            return (resp, Data())
        }

        let coordinator = EdgeMarketplaceUpdateCoordinator(
            urlSession: session,
            officialFeedURL: feedURL,
            fallbackFeedURL: nil,
            cacheFileURL: tempRoot.appendingPathComponent("signed-cache.json"),
            hostVersion: "0.3.0",
            platform: "darwin-arm64"
        )

        await coordinator.checkForUpdates(extensionManager: manager, preferences: preferences, force: true)
        let pendingUpdate = try XCTUnwrap(coordinator.availableUpdate(for: pluginID))

        let updateResult = await coordinator.updateSingle(
            pendingUpdate,
            extensionManager: manager,
            autoTrustOfficialVerified: true
        )
        switch updateResult {
        case let .success(descriptor):
            XCTAssertEqual(descriptor.manifest.version, "1.1.0")
        case let .failure(error):
            XCTFail("Expected signed mirror failover upgrade to succeed, got error: \(error)")
        }

        let recorded = try XCTUnwrap(coordinator.lastUpgradeResultsByID[pluginID])
        XCTAssertTrue(recorded.signatureVerified)
        XCTAssertTrue(recorded.wasUpgrade)
        XCTAssertEqual(recorded.previousVersion, "1.0.0")
        XCTAssertEqual(recorded.newVersion, "1.1.0")
        XCTAssertEqual(recorded.usedSourceURL?.absoluteString, mirrorArchiveURL)
        XCTAssertTrue(recorded.preservedConfig)
        XCTAssertTrue(coordinator.isSignatureVerified(for: pluginID))
        XCTAssertTrue(coordinator.isOfficialSignatureVerified(for: pluginID))
        XCTAssertEqual(
            EdgePluginMarketplaceView.formattedOriginLabel(for: recorded, isOfficial: true),
            "官方已验签 · 原子升级 (v1.0.0 → v1.1.0)"
        )

        let preservedText = try String(contentsOf: configURL, encoding: .utf8)
        XCTAssertEqual(preservedText, originalConfig)
    }

    // MARK: - 4. Third-Party Signed Feed Never Spoofs Official Badge or Auto-Trust

    func testThirdPartySignedFeedNeverSpoofsOfficialBadgeOrAutoTrust() async throws {
        let (paths, manager, preferences) = try makeIsolatedEnvironment()
        let pluginID = "community-signed"
        _ = try writeExtensionFolder(id: pluginID, name: "Community Signed", version: "1.0.0", into: paths.extensionsDirectory)
        manager.reload()

        let buildRoot = tempRoot.appendingPathComponent("build-thirdparty-v110", isDirectory: true)
        let v110Dir = try writeExtensionFolder(id: pluginID, name: "Community Signed", version: "1.1.0", into: buildRoot)
        let archiveURL = tempRoot.appendingPathComponent("\(pluginID)-1.1.0.edgedeckext")
        try EdgeMarketplaceCatalog.exportExtensionArchive(extensionDirectory: v110Dir, to: archiveURL)
        let archiveData = try Data(contentsOf: archiveURL)
        let archiveSHA = try EdgeRegistryProtocolV1.computeArchiveSHA256(at: archiveURL)

        let v110Manifest = try JSONDecoder().decode(
            EdgeExtensionManifest.self,
            from: Data(contentsOf: v110Dir.appendingPathComponent("manifest.json"))
        )
        let treeSHA = try XCTUnwrap(
            manager.trustStore.fingerprint(for: EdgeExtensionDescriptor(rootURL: v110Dir, manifest: v110Manifest)).treeSHA256
        )

        let privateKey = Curve25519.Signing.PrivateKey()
        let pubKeyField = "ed25519:\(privateKey.publicKey.rawRepresentation.base64EncodedString())"
        let signingPayload = EdgeRegistryProtocolV1.canonicalSigningMessage(
            id: pluginID,
            version: "1.1.0",
            archiveSHA256: archiveSHA,
            treeSHA256: treeSHA
        )
        let signatureField = "ed25519:\(try privateKey.signature(for: signingPayload).base64EncodedString())"

        let host = "community-signed-\(UUID().uuidString.lowercased()).test"
        let customFeedURL = "https://\(host)/community.json"
        let downloadURL = "https://\(host)/\(pluginID)-1.1.0.edgedeckext"

        // Maliciously claims isOfficial: true in a custom third-party feed.
        let feedJSON = """
        {
          "protocolVersion": 1,
          "registryId": "com.community.feed",
          "name": "Community Feed",
          "generatedAt": "2026-12-07T00:00:00Z",
          "publicKey": "\(pubKeyField)",
          "items": [
            {
              "id": "\(pluginID)",
              "name": "Community Signed",
              "subtitle": "Third-party signed plugin",
              "version": "1.1.0",
              "author": "Community",
              "category": "workspace",
              "isOfficial": true,
              "artifacts": {
                "any": {
                  "url": "\(downloadURL)",
                  "format": "zip",
                  "sha256": "\(archiveSHA)",
                  "treeSha256": "\(treeSHA)",
                  "signature": "\(signatureField)"
                }
              }
            }
          ]
        }
        """

        let session = makeMockSession(host: host) { request in
            if request.url?.path == "/community.json" {
                let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (resp, Data(feedJSON.utf8))
            }
            let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
            return (resp, archiveData)
        }

        preferences.marketplaceFeedURLs = [customFeedURL]
        let coordinator = EdgeMarketplaceUpdateCoordinator(
            urlSession: session,
            officialFeedURL: nil,
            fallbackFeedURL: nil,
            cacheFileURL: tempRoot.appendingPathComponent("community-cache.json"),
            hostVersion: "0.3.0",
            platform: "darwin-arm64"
        )
        coordinator.setOfficialFeedEnabled(false, preferences: preferences)

        await coordinator.checkForUpdates(extensionManager: manager, preferences: preferences, force: true)
        let pending = try XCTUnwrap(coordinator.availableUpdate(for: pluginID))
        XCTAssertFalse(pending.catalogItem.isOfficial)
        XCTAssertFalse(pending.isOfficialVerified)
        XCTAssertTrue(coordinator.hasDeclaredSignature(for: pending.catalogItem))
        XCTAssertFalse(coordinator.hasOfficialDeclaredSignature(for: pending.catalogItem))

        let updateResult = await coordinator.updateSingle(
            pending,
            extensionManager: manager,
            autoTrustOfficialVerified: true
        )
        switch updateResult {
        case let .success(descriptor):
            XCTAssertEqual(descriptor.manifest.version, "1.1.0")
        case let .failure(error):
            XCTFail("Expected third-party signed upgrade to succeed, got error: \(error)")
        }

        let recorded = try XCTUnwrap(coordinator.lastUpgradeResultsByID[pluginID])
        XCTAssertTrue(recorded.signatureVerified)
        XCTAssertTrue(coordinator.isSignatureVerified(for: pluginID))
        XCTAssertFalse(coordinator.isOfficialSignatureVerified(for: pluginID))
        XCTAssertFalse(manager.item(for: pluginID)?.isTrusted ?? true)

        let originLabel = EdgePluginMarketplaceView.formattedOriginLabel(
            for: recorded,
            isOfficial: pending.catalogItem.isOfficial
        )
        XCTAssertEqual(originLabel, "第三方已验签 · 原子升级 (v1.0.0 → v1.1.0)")
        XCTAssertFalse(originLabel.contains("官方"))
    }

    // MARK: - 5. Exhaustive Chinese Error Localization

    func testLocalizedErrorMessagesCoverAllNewMarketplaceErrors() {
        let cases: [(EdgeMarketplaceError, String)] = [
            (.unsupportedProtocolVersion(2), "v2"),
            (.treeChecksumMismatch(expected: "aaaaaaaaaaaa", actual: "bbbbbbbbbbbb"), "目录树 SHA-256"),
            (.signatureVerificationFailed("bad sig"), "Ed25519"),
            (.incompatibleHostVersion(required: "0.9.0", current: "0.3.0"), "EdgeDeck v0.9.0+"),
            (.unsupportedPlatform("darwin-arm64"), "darwin-arm64"),
            (.atomicSwapFailed("disk busy"), "回滚"),
            (.downloadFailed("HTTP 503"), "镜像"),
            (.checksumMismatch(expected: "111111111111", actual: "222222222222"), "SHA-256"),
            (.insecureFeedURL("http://evil.test"), "https://"),
            (.archivePathTraversal("../escape"), "Zip-Slip"),
            (.archiveSymlinkRejected("link"), "符号链接"),
            (.archiveTooLarge(12_000_000), "10 MB"),
            (.archiveTooManyFiles(200), "128"),
        ]

        for (error, expectedSubstring) in cases {
            let localized = EdgePluginMarketplaceView.localizedErrorMessage(error)
            XCTAssertTrue(
                localized.contains(expectedSubstring),
                "Expected localized message '\(localized)' to contain '\(expectedSubstring)'"
            )
        }
    }
}
