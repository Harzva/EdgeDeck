import EdgeDeckCore
import Foundation
import XCTest

private final class MockMarketProtocolStore: @unchecked Sendable {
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

private final class MockMarketURLProtocol: URLProtocol {
    static let store = MockMarketProtocolStore()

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

final class EdgeMarketplaceUpdateTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("edgedeck-market-upd-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
        tempRoot = nil
        try super.tearDownWithError()
    }

    // MARK: - 1. SemVer Ordering & Fallback

    func testPluginVersionSemVerOrderingPrereleaseAndFallback() throws {
        let ordered = [
            "dev",
            "nightly",
            "0.9.0",
            "1.0.0-alpha",
            "1.0.0-alpha.1",
            "1.0.0-beta.2",
            "1.0.0-beta.10",
            "1.0.0-rc.1",
            "1.0.0",
            "1.0.1",
            "1.2.0",
            "1.10.0",
            "2.0.0",
        ].map(EdgePluginVersion.init)

        for i in 0..<ordered.count {
            for j in (i + 1)..<ordered.count {
                XCTAssertLessThan(
                    ordered[i],
                    ordered[j],
                    "Expected \(ordered[i].rawValue) < \(ordered[j].rawValue)"
                )
                XCTAssertFalse(ordered[j] < ordered[i])
            }
        }

        // Prefix v, missing patch, and build metadata equivalence.
        XCTAssertEqual(EdgePluginVersion("v1.2.0"), EdgePluginVersion("1.2.0"))
        XCTAssertEqual(EdgePluginVersion("1.2"), EdgePluginVersion("1.2.0"))
        XCTAssertEqual(EdgePluginVersion("1.0.0+build.1"), EdgePluginVersion("1.0.0+build.99"))
        XCTAssertTrue(EdgePluginVersion("v1.2.3").isSemVer)
        XCTAssertFalse(EdgePluginVersion("vnext").isSemVer)
        XCTAssertFalse(EdgePluginVersion("").isSemVer)
        XCTAssertLessThan(EdgePluginVersion("vnext"), EdgePluginVersion("0.0.1"))

        // Codable round-trip.
        let encoded = try JSONEncoder().encode(EdgePluginVersion("2.3.4-beta.1"))
        let decoded = try JSONDecoder().decode(EdgePluginVersion.self, from: encoded)
        XCTAssertEqual(decoded, EdgePluginVersion("2.3.4-beta.1"))
        XCTAssertEqual(decoded.major, 2)
        XCTAssertEqual(decoded.minor, 3)
        XCTAssertEqual(decoded.patch, 4)
    }

    // MARK: - 2. Catalog Merger

    func testCatalogMergerPicksHigherVersionAndPreservesOrderAndFallbackMetadata() {
        let curated = [
            EdgeMarketplaceItem(
                id: "alpha",
                name: "Alpha",
                subtitle: "Curated alpha",
                version: "1.0.0",
                author: "EdgeDeck Official",
                icon: "cpu",
                category: "ai",
                tags: ["tag-a"],
                bundledTemplateName: "alpha",
                isOfficial: true
            ),
            EdgeMarketplaceItem(
                id: "beta",
                name: "Beta",
                subtitle: "Curated beta",
                version: "1.2.0",
                author: "EdgeDeck Official",
                icon: "memorychip",
                category: "system",
                tags: ["tag-b"],
                bundledTemplateName: "beta",
                isOfficial: true
            ),
            EdgeMarketplaceItem(
                id: "gamma",
                name: "Gamma",
                subtitle: "Curated gamma",
                version: "1.0.0",
                author: "EdgeDeck Official",
                icon: "sparkles",
                category: "workspace",
                bundledTemplateName: "gamma",
                isOfficial: true
            ),
        ]

        let remote = [
            // Higher official version for alpha -> replaces in-place, preserves bundledTemplateName.
            EdgeMarketplaceItem(
                id: "alpha",
                name: "Alpha",
                subtitle: "Updated alpha",
                version: "1.1.0",
                author: "EdgeDeck Official",
                icon: "cpu",
                category: "ai",
                downloadURL: "https://github.com/Harzva/EdgeDeck/releases/download/market-latest/alpha-1.1.0.edgedeckext",
                sha256: String(repeating: "a", count: 64),
                isOfficial: true,
                changelog: "Performance boost",
                updatedAt: "2026-12-07T00:00:00Z"
            ),
            // Lower version for beta -> ignored (no downgrade).
            EdgeMarketplaceItem(
                id: "beta",
                name: "Beta Old",
                subtitle: "Old",
                version: "1.0.0",
                downloadURL: "https://example.com/beta-1.0.0.edgedeckext",
                sha256: String(repeating: "b", count: 64),
                isOfficial: true
            ),
            // Equal version official remote with downloadURL + sha256 -> preferred over curated-only.
            EdgeMarketplaceItem(
                id: "gamma",
                name: "Gamma",
                subtitle: "Remote verified gamma",
                version: "1.0.0",
                author: "EdgeDeck Official",
                icon: "sparkles",
                category: "workspace",
                downloadURL: "https://github.com/Harzva/EdgeDeck/releases/download/market-latest/gamma-1.0.0.edgedeckext",
                sha256: String(repeating: "c", count: 64),
                isOfficial: true
            ),
            // Brand new community item -> appended at the end.
            EdgeMarketplaceItem(
                id: "delta",
                name: "Delta Community",
                subtitle: "Third-party plugin",
                version: "0.5.0",
                author: "Community",
                downloadURL: "https://example.com/delta-0.5.0.edgedeckext",
                sha256: String(repeating: "d", count: 64),
                isOfficial: false
            ),
        ]

        let merged = EdgeMarketplaceCatalogMerger.merge(curated: curated, remote: remote)
        XCTAssertEqual(merged.map(\.id), ["alpha", "beta", "gamma", "delta"])

        // alpha upgraded to 1.1.0 while keeping bundledTemplateName & tags fallback.
        XCTAssertEqual(merged[0].version, "1.1.0")
        XCTAssertEqual(merged[0].bundledTemplateName, "alpha")
        XCTAssertEqual(merged[0].tags, ["tag-a"])
        XCTAssertEqual(merged[0].changelog, "Performance boost")
        XCTAssertEqual(merged[0].updatedAt, "2026-12-07T00:00:00Z")
        XCTAssertNotNil(merged[0].downloadURL)

        // beta not downgraded.
        XCTAssertEqual(merged[1].version, "1.2.0")
        XCTAssertNil(merged[1].downloadURL)

        // gamma adopted official remote archive at equal version.
        XCTAssertEqual(merged[2].version, "1.0.0")
        XCTAssertNotNil(merged[2].downloadURL)
        XCTAssertEqual(merged[2].bundledTemplateName, "gamma")

        // Third-party equal-version item must NOT shadow official curated item;
        // higher-version third-party item must keep isOfficial == false.
        let spoofEqual = EdgeMarketplaceItem(
            id: "beta",
            name: "Spoof Beta",
            subtitle: "Untrusted",
            version: "1.2.0",
            downloadURL: "https://evil.example/beta.edgedeckext",
            sha256: String(repeating: "e", count: 64),
            isOfficial: false
        )
        let mergedEqualSpoof = EdgeMarketplaceCatalogMerger.merge(curated: [curated[1]], remote: [spoofEqual])
        XCTAssertNil(mergedEqualSpoof[0].downloadURL)
        XCTAssertTrue(mergedEqualSpoof[0].isOfficial)

        let higherThirdParty = EdgeMarketplaceItem(
            id: "beta",
            name: "Fork Beta",
            subtitle: "Community fork",
            version: "2.0.0",
            downloadURL: "https://community.example/beta-2.0.0.edgedeckext",
            sha256: String(repeating: "f", count: 64),
            isOfficial: false
        )
        let mergedHigherThirdParty = EdgeMarketplaceCatalogMerger.merge(curated: [curated[1]], remote: [higherThirdParty])
        XCTAssertEqual(mergedHigherThirdParty[0].version, "2.0.0")
        XCTAssertFalse(mergedHigherThirdParty[0].isOfficial)
    }

    // MARK: - 3. Update Planner & Official Verification Flag

    func testUpdatePlannerDetectsNewerVersionsAndVerificationStatus() {
        let installed = [
            makeDescriptor(id: "zeta-official", name: "Zeta", version: "1.0.0"),
            makeDescriptor(id: "alpha-bundled", name: "Alpha", version: "1.0.0"),
            makeDescriptor(id: "beta-unverified-official", name: "Beta", version: "1.0.0"),
            makeDescriptor(id: "gamma-thirdparty", name: "Gamma", version: "1.0.0"),
            makeDescriptor(id: "same-ver", name: "Same", version: "2.0.0"),
            makeDescriptor(id: "newer-local", name: "Newer Local", version: "3.0.0"),
        ]

        let catalog = [
            EdgeMarketplaceItem(
                id: "zeta-official",
                name: "Zeta",
                subtitle: "Official remote update",
                version: "1.2.0",
                downloadURL: "https://github.com/Harzva/EdgeDeck/releases/download/market-latest/zeta-1.2.0.edgedeckext",
                sha256: String(repeating: "1", count: 64),
                isOfficial: true,
                changelog: "Added new dashboard"
            ),
            EdgeMarketplaceItem(
                id: "alpha-bundled",
                name: "Alpha",
                subtitle: "Bundled template update",
                version: "1.1.0",
                bundledTemplateName: "alpha-bundled",
                isOfficial: true
            ),
            EdgeMarketplaceItem(
                id: "beta-unverified-official",
                name: "Beta",
                subtitle: "Official remote missing sha256",
                version: "1.0.5",
                downloadURL: "https://example.com/beta.edgedeckext",
                sha256: nil,
                isOfficial: true
            ),
            EdgeMarketplaceItem(
                id: "gamma-thirdparty",
                name: "Gamma",
                subtitle: "Community remote with sha256",
                version: "2.0.0",
                downloadURL: "https://community.example/gamma.edgedeckext",
                sha256: String(repeating: "2", count: 64),
                isOfficial: false
            ),
            EdgeMarketplaceItem(
                id: "same-ver",
                name: "Same",
                subtitle: "Up to date",
                version: "2.0.0",
                downloadURL: "https://example.com/same.edgedeckext",
                sha256: String(repeating: "3", count: 64),
                isOfficial: true
            ),
            EdgeMarketplaceItem(
                id: "newer-local",
                name: "Newer Local",
                subtitle: "Older in catalog",
                version: "2.5.0",
                downloadURL: "https://example.com/old.edgedeckext",
                sha256: String(repeating: "4", count: 64),
                isOfficial: true
            ),
        ]

        let updates = EdgeMarketplaceUpdatePlanner.availableUpdates(installed: installed, catalog: catalog)
        XCTAssertEqual(updates.map(\.id), [
            "alpha-bundled",
            "beta-unverified-official",
            "gamma-thirdparty",
            "zeta-official",
        ])

        let byID = Dictionary(uniqueKeysWithValues: updates.map { ($0.id, $0) })
        XCTAssertEqual(byID["alpha-bundled"]?.isOfficialVerified, true)
        XCTAssertEqual(byID["zeta-official"]?.isOfficialVerified, true)
        XCTAssertEqual(byID["zeta-official"]?.changelog, "Added new dashboard")
        XCTAssertEqual(byID["beta-unverified-official"]?.isOfficialVerified, false)
        XCTAssertEqual(byID["gamma-thirdparty"]?.isOfficialVerified, false)
    }

    // MARK: - 4. Stale Cooldown Policy

    func testStalePolicyRespectsSixHourInterval() {
        let base = Date(timeIntervalSince1970: 1_750_000_000)
        XCTAssertTrue(EdgeMarketplaceStalePolicy.shouldCheck(lastCheckedAt: nil, now: base))
        XCTAssertFalse(
            EdgeMarketplaceStalePolicy.shouldCheck(
                lastCheckedAt: base,
                now: base.addingTimeInterval(21_599)
            )
        )
        XCTAssertTrue(
            EdgeMarketplaceStalePolicy.shouldCheck(
                lastCheckedAt: base,
                now: base.addingTimeInterval(21_600)
            )
        )
        XCTAssertTrue(
            EdgeMarketplaceStalePolicy.shouldCheck(
                lastCheckedAt: base,
                now: base.addingTimeInterval(120),
                intervalSeconds: 60
            )
        )
    }

    // MARK: - 5. SHA-256 Verification

    func testVerifyArchiveSHA256PassesCaseInsensitiveAndRejectsMismatch() throws {
        let payload = Data("EdgeDeck deterministic archive content".utf8)
        let fileURL = tempRoot.appendingPathComponent("sample.edgedeckext")
        try payload.write(to: fileURL)

        let digest = EdgeMarketplaceCatalog.sha256Hex(of: payload)
        XCTAssertEqual(digest.count, 64)

        // Exact lowercase
        XCTAssertNoThrow(try EdgeMarketplaceCatalog.verifyArchiveSHA256(fileURL, expected: digest))
        // Uppercase + surrounding whitespace + optional sha256: prefix
        XCTAssertNoThrow(try EdgeMarketplaceCatalog.verifyArchiveSHA256(fileURL, expected: "  SHA256:\(digest.uppercased()) \n"))

        // Mismatched hash must throw .checksumMismatch
        let badExpected = String(repeating: "0", count: 64)
        XCTAssertThrowsError(try EdgeMarketplaceCatalog.verifyArchiveSHA256(fileURL, expected: badExpected)) { err in
            XCTAssertEqual(
                err as? EdgeMarketplaceError,
                .checksumMismatch(expected: badExpected, actual: digest)
            )
        }
    }

    // MARK: - 6. Conditional ETag HTTP 304 & 200 Fetch

    func testConditionalFetchHandlesETagAndHTTP304() async throws {
        let mockHost = "market-mock-\(UUID().uuidString.lowercased()).example"
        defer { MockMarketURLProtocol.store.removeHandler(for: mockHost) }

        let receivedIfNoneMatch = LockedBox<String?>(nil)
        let responseBody = """
        {
          "schemaVersion": 1,
          "items": [
            {
              "id": "demo-ext",
              "name": "Demo Ext",
              "subtitle": "Updated via ETag",
              "version": "1.3.0",
              "author": "EdgeDeck Official",
              "icon": "sparkles",
              "category": "workspace",
              "downloadURL": "https://\(mockHost)/demo-ext-1.3.0.edgedeckext",
              "sha256": "\(String(repeating: "a", count: 64))",
              "isOfficial": true,
              "changelog": "Zero-CPU ETag caching",
              "updatedAt": "2026-12-07T07:00:00Z"
            },
            {
              "id": "legacy-ext",
              "name": "Legacy Ext",
              "subtitle": "No changelog field",
              "version": "1.0.0"
            }
          ]
        }
        """

        MockMarketURLProtocol.store.setHandler(for: mockHost) { request in
            let ifNoneMatch = request.value(forHTTPHeaderField: "If-None-Match")
            receivedIfNoneMatch.set(ifNoneMatch)
            if ifNoneMatch == "\"etag-market-v1\"" {
                let response = HTTPURLResponse(
                    url: request.url!,
                    statusCode: 304,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["ETag": "\"etag-market-v1\""]
                )!
                return (response, Data())
            }
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Content-Type": "application/json",
                    "ETag": "\"etag-market-v1\"",
                ]
            )!
            return (response, Data(responseBody.utf8))
        }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockMarketURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        let feedURL = try XCTUnwrap(URL(string: "https://\(mockHost)/market-index.json"))

        // 1) Initial fetch -> HTTP 200 .updated with ETag + new Codable fields.
        let first = try await EdgeMarketplaceCatalog.fetchRemoteIndexConditional(
            from: feedURL,
            ifNoneMatch: nil,
            session: session
        )
        guard case let .updated(items, etag) = first else {
            return XCTFail("Expected .updated on first fetch, got \(first)")
        }
        XCTAssertEqual(etag, "\"etag-market-v1\"")
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items[0].changelog, "Zero-CPU ETag caching")
        XCTAssertEqual(items[0].updatedAt, "2026-12-07T07:00:00Z")
        XCTAssertNil(items[1].changelog)
        XCTAssertNil(items[1].updatedAt)

        // 2) Conditional fetch with matching ETag -> sends If-None-Match and returns .notModified.
        let second = try await EdgeMarketplaceCatalog.fetchRemoteIndexConditional(
            from: feedURL,
            ifNoneMatch: etag,
            session: session
        )
        XCTAssertEqual(receivedIfNoneMatch.get(), "\"etag-market-v1\"")
        XCTAssertEqual(second, .notModified(etag: "\"etag-market-v1\""))

        // 3) Backward-compatible fetchRemoteIndex still works cleanly.
        let legacyItems = try await EdgeMarketplaceCatalog.fetchRemoteIndex(from: feedURL, session: session)
        XCTAssertEqual(legacyItems.count, 2)
    }

    // MARK: - 7. Atomic Overwrite & Rollback Safety (Preserving ExtensionConfigs)

    func testAtomicImportAndBundledOverwritePreserveConfigAndRollbackOnFailure() throws {
        let paths = EdgeAppPaths(baseURL: tempRoot, homeDirectoryURL: tempRoot)
        try paths.ensureCoreDirectories()

        let extID = "atomic-demo"
        let stageSources = tempRoot.appendingPathComponent("sources", isDirectory: true)
        try FileManager.default.createDirectory(at: stageSources, withIntermediateDirectories: true)

        // Build v1.0.0 and install it.
        let v1Source = try createExtensionDirectory(
            in: stageSources.appendingPathComponent("v1", isDirectory: true),
            id: extID,
            name: "Atomic Demo",
            version: "1.0.0",
            marker: "marker-v1"
        )
        let v1Archive = tempRoot.appendingPathComponent("\(extID)-1.0.0.edgedeckext")
        try EdgeMarketplaceCatalog.exportExtensionArchive(extensionDirectory: v1Source, to: v1Archive)

        let installedV1 = try EdgeMarketplaceCatalog.importExtensionArchive(
            from: v1Archive,
            into: paths.extensionsDirectory,
            overwriteExisting: false
        )
        XCTAssertEqual(installedV1.manifest.version, "1.0.0")

        // Save user config in ExtensionConfigs/atomic-demo.json — must survive ALL updates!
        let configStore = EdgeExtensionConfigStore(directoryURL: paths.extensionConfigsDirectory)
        let schema = [
            EdgeExtensionConfigField(key: "apiHost", type: .string, title: "Host", defaultValue: .string("default")),
        ]
        _ = try configStore.save(["apiHost": .string("custom-user-host")], for: extID, schema: schema)

        // Build v1.1.0 archive.
        let v11Source = try createExtensionDirectory(
            in: stageSources.appendingPathComponent("v11", isDirectory: true),
            id: extID,
            name: "Atomic Demo",
            version: "1.1.0",
            marker: "marker-v11"
        )
        let v11Archive = tempRoot.appendingPathComponent("\(extID)-1.1.0.edgedeckext")
        try EdgeMarketplaceCatalog.exportExtensionArchive(extensionDirectory: v11Source, to: v11Archive)
        let v11SHA = try EdgeMarketplaceCatalog.sha256Hex(of: v11Archive)

        // Failure A: Corrupted archive with overwriteExisting: true leaves v1.0.0 100% intact.
        let corruptArchive = tempRoot.appendingPathComponent("corrupt.edgedeckext")
        try Data("not-a-valid-zip-archive-at-all".utf8).write(to: corruptArchive)
        XCTAssertThrowsError(
            try EdgeMarketplaceCatalog.importExtensionArchive(
                from: corruptArchive,
                into: paths.extensionsDirectory,
                overwriteExisting: true
            )
        )
        XCTAssertEqual(
            try String(contentsOf: installedV1.rootURL.appendingPathComponent("marker.txt"), encoding: .utf8),
            "marker-v1"
        )

        // Failure B: Wrong SHA-256 with overwriteExisting: true throws checksumMismatch & keeps v1.0.0 intact.
        XCTAssertThrowsError(
            try EdgeMarketplaceCatalog.importExtensionArchive(
                from: v11Archive,
                into: paths.extensionsDirectory,
                overwriteExisting: true,
                expectedSHA256: String(repeating: "f", count: 64)
            )
        ) { err in
            XCTAssertEqual(
                err as? EdgeMarketplaceError,
                .checksumMismatch(expected: String(repeating: "f", count: 64), actual: v11SHA)
            )
        }
        XCTAssertEqual(
            try String(contentsOf: installedV1.rootURL.appendingPathComponent("marker.txt"), encoding: .utf8),
            "marker-v1"
        )

        // Failure C: Mismatched expectedExtensionID throws & keeps v1.0.0 intact.
        XCTAssertThrowsError(
            try EdgeMarketplaceCatalog.importExtensionArchive(
                from: v11Archive,
                into: paths.extensionsDirectory,
                overwriteExisting: true,
                expectedSHA256: v11SHA,
                expectedExtensionID: "different-plugin-id"
            )
        )
        XCTAssertEqual(
            try String(contentsOf: installedV1.rootURL.appendingPathComponent("marker.txt"), encoding: .utf8),
            "marker-v1"
        )

        // Success: Valid v1.1.0 with matching SHA-256 atomically replaces v1.0.0 AND preserves config!
        let upgraded = try EdgeMarketplaceCatalog.importExtensionArchive(
            from: v11Archive,
            into: paths.extensionsDirectory,
            overwriteExisting: true,
            expectedSHA256: v11SHA,
            expectedExtensionID: extID
        )
        XCTAssertEqual(upgraded.manifest.version, "1.1.0")
        XCTAssertEqual(
            try String(contentsOf: upgraded.rootURL.appendingPathComponent("marker.txt"), encoding: .utf8),
            "marker-v11"
        )
        let preservedConfig = configStore.load(for: extID, schema: schema)
        XCTAssertEqual(preservedConfig["apiHost"], .string("custom-user-host"))

        // Verify zero leftover `.edgedeck-stage-*` temp directories.
        let children = try FileManager.default.contentsOfDirectory(
            at: paths.extensionsDirectory,
            includingPropertiesForKeys: nil,
            options: []
        )
        XCTAssertFalse(children.contains { $0.lastPathComponent.hasPrefix(".edgedeck-stage-") })

        // Atomic bundled template overwrite (v1.1.0 -> v1.2.0) also preserves config & rolls back on bad template.
        let bundledRoot = tempRoot.appendingPathComponent("bundled-templates", isDirectory: true)
        _ = try createExtensionDirectory(
            in: bundledRoot,
            id: extID,
            name: "Atomic Demo",
            version: "1.2.0",
            marker: "marker-v12"
        )
        let bundledUpgraded = try EdgeMarketplaceCatalog.installBundledTemplate(
            named: extID,
            fromSearchRoots: [bundledRoot],
            into: paths.extensionsDirectory,
            overwriteExisting: true
        )
        XCTAssertEqual(bundledUpgraded.manifest.version, "1.2.0")
        XCTAssertEqual(
            try String(contentsOf: bundledUpgraded.rootURL.appendingPathComponent("marker.txt"), encoding: .utf8),
            "marker-v12"
        )
        XCTAssertEqual(configStore.load(for: extID, schema: schema)["apiHost"], .string("custom-user-host"))
    }

    // MARK: - 8. Python Index Generator Integration Contract

    func testGeneratedMarketIndexAndArchivesPassPreflightAndImport() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let scriptURL = repoRoot.appendingPathComponent("scripts/generate-market-index.py")
        let examplesDir = repoRoot.appendingPathComponent("extensions-examples", isDirectory: true)
        guard FileManager.default.fileExists(atPath: scriptURL.path),
              FileManager.default.fileExists(atPath: examplesDir.path) else {
            return
        }

        let outputDir = tempRoot.appendingPathComponent("dist-market", isDirectory: true)
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        proc.arguments = [
            "python3", "-B", scriptURL.path,
            "--examples-dir", examplesDir.path,
            "--output-dir", outputDir.path,
            "--updated-at", "2026-12-07T00:00:00Z",
        ]
        var env = ProcessInfo.processInfo.environment
        env["PYTHONDONTWRITEBYTECODE"] = "1"
        proc.environment = env
        let stderrPipe = Pipe()
        proc.standardError = stderrPipe
        proc.standardOutput = FileHandle.nullDevice
        try proc.run()
        proc.waitUntilExit()
        if proc.terminationStatus != 0 {
            let errText = String(data: stderrPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            XCTFail("generate-market-index.py failed (\(proc.terminationStatus)): \(errText)")
            return
        }

        let indexData = try Data(contentsOf: outputDir.appendingPathComponent("market-index.json"))
        let items = try EdgeMarketplaceCatalog.decodeFeedJSON(indexData)
        XCTAssertEqual(items.count, EdgeMarketplaceCatalog.curatedItems.count)

        for item in items {
            XCTAssertTrue(item.isOfficial)
            let expectedSHA = try XCTUnwrap(item.sha256)
            XCTAssertEqual(expectedSHA.count, 64)
            let archiveURL = outputDir.appendingPathComponent("\(item.id)-\(item.version).edgedeckext")
            XCTAssertTrue(FileManager.default.fileExists(atPath: archiveURL.path))
            try EdgeMarketplaceCatalog.verifyArchiveSHA256(archiveURL, expected: expectedSHA)
            let preflight = try EdgeMarketplaceCatalog.preflightArchive(at: archiveURL)
            XCTAssertGreaterThan(preflight.fileCount, 0)
            XCTAssertLessThanOrEqual(preflight.fileCount, EdgeMarketplaceCatalog.maxArchiveFileCount)
            XCTAssertLessThanOrEqual(preflight.totalUncompressedBytes, EdgeMarketplaceCatalog.maxArchiveBytes)
        }

        // Verify importing a Python-packaged archive preserves executable permissions on action scripts.
        let helloItem = try XCTUnwrap(items.first { $0.id == "hello-widget" })
        let helloArchive = outputDir.appendingPathComponent("\(helloItem.id)-\(helloItem.version).edgedeckext")
        let installDir = tempRoot.appendingPathComponent("ImportedFromPythonZip", isDirectory: true)
        let imported = try EdgeMarketplaceCatalog.importExtensionArchive(
            from: helloArchive,
            into: installDir,
            overwriteExisting: false,
            expectedSHA256: helloItem.sha256,
            expectedExtensionID: helloItem.id
        )
        XCTAssertEqual(imported.id, "hello-widget")
        for action in imported.manifest.actions {
            if let path = action.executablePath {
                let execURL = try EdgeExtensionPathPolicy.resolve(relativePath: path, inside: imported.rootURL)
                XCTAssertTrue(
                    FileManager.default.isExecutableFile(atPath: execURL.path),
                    "Expected \(path) to remain executable after ditto extraction"
                )
            }
        }
    }

    // MARK: - Helpers

    private func makeDescriptor(id: String, name: String, version: String) -> EdgeExtensionDescriptor {
        let manifest = EdgeExtensionManifest(id: id, name: name, version: version)
        return EdgeExtensionDescriptor(
            rootURL: tempRoot.appendingPathComponent(id, isDirectory: true),
            manifest: manifest
        )
    }

    private func createExtensionDirectory(
        in parent: URL,
        id: String,
        name: String,
        version: String,
        marker: String
    ) throws -> URL {
        let dir = parent.appendingPathComponent(id, isDirectory: true)
        let actionsDir = dir.appendingPathComponent("actions", isDirectory: true)
        try FileManager.default.createDirectory(at: actionsDir, withIntermediateDirectories: true)

        let scriptURL = actionsDir.appendingPathComponent("main.py")
        try "#!/usr/bin/env python3\nprint('{\"ok\": true}')\n".write(
            to: scriptURL,
            atomically: true,
            encoding: .utf8
        )
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
        try "<html><body>\(version)</body></html>".write(
            to: dir.appendingPathComponent("index.html"),
            atomically: true,
            encoding: .utf8
        )
        try marker.write(
            to: dir.appendingPathComponent("marker.txt"),
            atomically: true,
            encoding: .utf8
        )

        let manifestJSON = """
        {
          "schemaVersion": 2,
          "id": "\(id)",
          "name": "\(name)",
          "version": "\(version)",
          "entry": "index.html",
          "actions": [
            { "id": "status", "title": "Status", "path": "actions/main.py", "readOnly": true }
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
}

private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) {
        self.value = value
    }

    func set(_ next: Value) {
        lock.lock()
        value = next
        lock.unlock()
    }

    func get() -> Value {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}
