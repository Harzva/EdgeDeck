import Foundation
import XCTest
@testable import EdgeDeckCore

final class EdgeLogoPackTests: XCTestCase {
    private func makeTempRoot(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("edgedeck-logopack-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeIsolatedDefaults(_ label: String) throws -> (UserDefaults, String) {
        let suite = "io.edgedeck.logopack.\(label).\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        return (defaults, suite)
    }

    private func writePack(
        in parentDir: URL,
        pack: EdgeLogoPackDefinition,
        iconBytesByFile: [String: Data]
    ) throws -> URL {
        let packDir = parentDir.appendingPathComponent(pack.id, isDirectory: true)
        try FileManager.default.createDirectory(at: packDir, withIntermediateDirectories: true)
        for (relPath, data) in iconBytesByFile {
            let fileURL = packDir.appendingPathComponent(relPath, isDirectory: false)
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: fileURL)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let manifestData = try encoder.encode(pack)
        try manifestData.write(to: packDir.appendingPathComponent("pack.json"))
        return packDir
    }

    func testPathsWatcherPreferencesAndPinnedCustomIconBackwardCompat() throws {
        let root = try makeTempRoot("infra")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = EdgeAppPaths(baseURL: root, homeDirectoryURL: root)
        try paths.ensureCoreDirectories()

        var isDir: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.iconPacksDirectory.path, isDirectory: &isDir))
        XCTAssertTrue(isDir.boolValue)

        let roots: [EdgeFileWatchCategory: [URL]] = [
            .extensions: [paths.extensionsDirectory],
            .skins: [paths.skinsDirectory],
            .iconPacks: [paths.iconPacksDirectory],
            .screenshots: [paths.screenshotsStagingDirectory],
            .pinnedDock: [paths.baseURL],
        ]
        let changedIconPackFile = paths.iconPackManifestURL(for: "demo-pack").path
        let classified = EdgeFileWatchCoordinator.classify(
            changedPaths: [changedIconPackFile],
            rootsByCategory: roots
        )
        XCTAssertEqual(classified, [.iconPacks])

        // Legacy pinned item JSON without customIconPath decodes cleanly
        let legacyJSON = """
        {
          "id": "11111111-1111-1111-1111-111111111111",
          "kind": "webURL",
          "title": "DeepSeek Harness",
          "target": "http://127.0.0.1:3080",
          "side": "left",
          "preferredWidth": 780,
          "createdAt": "2026-12-08T00:00:00Z",
          "copyCount": 0
        }
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(EdgePinnedItem.self, from: Data(legacyJSON.utf8))
        XCTAssertNil(decoded.customIconPath)
    }

    @MainActor
    func testPinnedDockStoreUpdateCustomIconPersists() throws {
        let root = try makeTempRoot("pinned-custom-icon")
        defer { try? FileManager.default.removeItem(at: root) }
        let fileURL = root.appendingPathComponent("pinned-workbenches.json")
        let linksDir = root.appendingPathComponent("PinnedLinks", isDirectory: true)

        let store = EdgePinnedDockStore(fileURL: fileURL, linksDirectoryURL: linksDir)
        let pinned = try store.pin(urlString: "http://127.0.0.1:3080", title: "DSH", side: .left)
        XCTAssertNil(pinned.customIconPath)

        store.updateCustomIcon(id: pinned.id, path: "/tmp/custom-dsh.png")
        XCTAssertEqual(store.item(for: pinned.id)?.customIconPath, "/tmp/custom-dsh.png")

        let reloaded = EdgePinnedDockStore(fileURL: fileURL, linksDirectoryURL: linksDir)
        XCTAssertEqual(reloaded.item(for: pinned.id)?.customIconPath, "/tmp/custom-dsh.png")

        reloaded.updateCustomIcon(id: pinned.id, path: nil)
        XCTAssertNil(reloaded.item(for: pinned.id)?.customIconPath)
    }

    func testMatcherAllFiveTiersLoopbackNormalizationAndTieBreaking() throws {
        let iconBase = URL(fileURLWithPath: "/tmp/fake-pack")
        let packA = EdgeLogoPackDefinition(
            id: "pack-a",
            name: "Pack A",
            entries: [
                EdgeLogoPackEntry(
                    id: "dsh-hostport",
                    name: "DSH Exact",
                    iconFile: "icons/dsh.png",
                    match: EdgeLogoMatchRule(hostPorts: ["localhost:3080"])
                ),
                EdgeLogoPackEntry(
                    id: "bilibili-domain",
                    name: "Bilibili",
                    iconFile: "icons/bili.png",
                    match: EdgeLogoMatchRule(domains: ["bilibili.com"])
                ),
                EdgeLogoPackEntry(
                    id: "sub-domain",
                    name: "Subdomain Specific",
                    iconFile: "icons/sub.png",
                    match: EdgeLogoMatchRule(domains: ["live.bilibili.com"])
                ),
                EdgeLogoPackEntry(
                    id: "glob-rule",
                    name: "WeChat Video Glob",
                    iconFile: "icons/wx.png",
                    match: EdgeLogoMatchRule(urlPatterns: ["*changfengbox.top/wechatVideo*"])
                ),
                EdgeLogoPackEntry(
                    id: "port-only",
                    name: "Port 5199",
                    iconFile: "icons/port.png",
                    match: EdgeLogoMatchRule(ports: [5199])
                ),
                EdgeLogoPackEntry(
                    id: "path-kw",
                    name: "WatchPaw Local",
                    iconFile: "icons/watchpaw.png",
                    match: EdgeLogoMatchRule(pathKeywords: ["watchpaw"])
                ),
                EdgeLogoPackEntry(
                    id: "title-kw",
                    name: "Codex CLI",
                    iconFile: "icons/codex.png",
                    match: EdgeLogoMatchRule(titleKeywords: ["codex"])
                ),
                EdgeLogoPackEntry(
                    id: "tie-first",
                    name: "Tie First",
                    iconFile: "icons/t1.png",
                    match: EdgeLogoMatchRule(titleKeywords: ["alpha"])
                ),
                EdgeLogoPackEntry(
                    id: "tie-second",
                    name: "Tie Second",
                    iconFile: "icons/t2.png",
                    match: EdgeLogoMatchRule(titleKeywords: ["alpha"])
                ),
                EdgeLogoPackEntry(
                    id: "boosted-entry",
                    name: "Boosted",
                    iconFile: "icons/boost.png",
                    match: EdgeLogoMatchRule(titleKeywords: ["beta"], priorityBoost: 999)
                ),
            ]
        )

        let packB = EdgeLogoPackDefinition(
            id: "pack-b",
            name: "Pack B",
            entries: [
                EdgeLogoPackEntry(
                    id: "pack-b-tie",
                    name: "Pack B Tie",
                    iconFile: "icons/b.png",
                    match: EdgeLogoMatchRule(titleKeywords: ["alpha"])
                ),
                EdgeLogoPackEntry(
                    id: "unboosted-beta",
                    name: "Unboosted Beta",
                    iconFile: "icons/ub.png",
                    match: EdgeLogoMatchRule(titleKeywords: ["beta"], priorityBoost: 0)
                ),
            ]
        )

        let indexedA = EdgeLogoPackMatcher.IndexedPack(
            pack: packA,
            iconURLsByEntryID: Dictionary(uniqueKeysWithValues: packA.entries.map {
                ($0.id, iconBase.appendingPathComponent($0.iconFile))
            })
        )
        let indexedB = EdgeLogoPackMatcher.IndexedPack(
            pack: packB,
            iconURLsByEntryID: Dictionary(uniqueKeysWithValues: packB.entries.map {
                ($0.id, iconBase.appendingPathComponent($0.iconFile))
            })
        )
        let matcher = EdgeLogoPackMatcher(indexedPacks: [indexedA, indexedB])

        // Tier 5: loopback normalization (127.0.0.1, [::1], 0.0.0.0 all match localhost:3080)
        for host in ["127.0.0.1", "localhost", "[::1]", "0.0.0.0"] {
            let item = EdgePinnedItem(kind: .webURL, title: "DSH", target: "http://\(host):3080/chat")
            let res = try XCTUnwrap(matcher.match(for: item))
            XCTAssertEqual(res.entry.id, "dsh-hostport")
            XCTAssertEqual(res.score, 500)
        }

        // Tier 4: www stripping & longer subdomain wins
        let wwwBili = EdgePinnedItem(kind: .webURL, title: "B站", target: "https://www.bilibili.com/video/BV1")
        let resBili = try XCTUnwrap(matcher.match(for: wwwBili))
        XCTAssertEqual(resBili.entry.id, "bilibili-domain")
        XCTAssertEqual(resBili.score, 400 + "bilibili.com".count)

        let liveBili = EdgePinnedItem(kind: .webURL, title: "直播", target: "https://live.bilibili.com/123")
        let resLive = try XCTUnwrap(matcher.match(for: liveBili))
        XCTAssertEqual(resLive.entry.id, "sub-domain")
        XCTAssertEqual(resLive.score, 400 + "live.bilibili.com".count)

        // Tier 3: case-insensitive wildcard glob (zero regex)
        let wxItem = EdgePinnedItem(kind: .webURL, title: "视频号", target: "https://changfengbox.top/wechatvideo/home")
        let resWX = try XCTUnwrap(matcher.match(for: wxItem))
        XCTAssertEqual(resWX.entry.id, "glob-rule")
        XCTAssertEqual(resWX.score, 300 + "changfengbox.top/wechatVideo".count)

        // Tier 3: port match on loopback/LAN only (not public internet)
        let lanPort = EdgePinnedItem(kind: .webURL, title: "TalkCraft", target: "http://192.168.1.20:5199/")
        let resPort = try XCTUnwrap(matcher.match(for: lanPort))
        XCTAssertEqual(resPort.entry.id, "port-only")
        XCTAssertEqual(resPort.score, 300)

        let publicPort = EdgePinnedItem(kind: .webURL, title: "Public", target: "https://example.org:5199/")
        XCTAssertNil(matcher.match(for: publicPort))

        // Tier 2: pathKeywords on localHTML
        let localHTML = EdgePinnedItem(kind: .localHTML, title: "素材工作台", target: "/tmp/WatchPaw/index.html")
        let resLocal = try XCTUnwrap(matcher.match(for: localHTML))
        XCTAssertEqual(resLocal.entry.id, "path-kw")
        XCTAssertEqual(resLocal.score, 200 + "watchpaw".count)

        // Tier 1: titleKeywords on cliAgent (checks executable name too)
        let cliItem = EdgePinnedItem(kind: .cliAgent, title: "AI Helper", target: "/usr/local/bin/codex")
        let resCLI = try XCTUnwrap(matcher.match(for: cliItem))
        XCTAssertEqual(resCLI.entry.id, "title-kw")
        XCTAssertEqual(resCLI.score, 100 + "codex".count)

        // .application excluded by default, allowed when explicitly requested
        let appItem = EdgePinnedItem(kind: .application, title: "Codex App", target: "/Applications/Codex.app")
        XCTAssertNil(matcher.match(for: appItem))
        XCTAssertEqual(matcher.match(for: appItem, includeApplications: true)?.entry.id, "title-kw")

        // Tie-break: earlier enabled pack & earlier entry wins
        let tieItem = EdgePinnedItem(kind: .textSnippet, title: "Alpha Test", target: "snippet")
        let resTie = try XCTUnwrap(matcher.match(for: tieItem))
        XCTAssertEqual(resTie.packID, "pack-a")
        XCTAssertEqual(resTie.entry.id, "tie-first")

        // Priority boost clamped to +50
        let boostItem = EdgePinnedItem(kind: .textSnippet, title: "Beta Test", target: "snippet")
        let resBoost = try XCTUnwrap(matcher.match(for: boostItem))
        XCTAssertEqual(resBoost.entry.id, "boosted-entry")
        XCTAssertEqual(resBoost.score, 100 + "beta".count + 50)
    }

    @MainActor
    func testLogoPackStoreToggleReorderPreviewAndArchiveRoundtrip() throws {
        let root = try makeTempRoot("store")
        defer { try? FileManager.default.removeItem(at: root) }
        let (defaults, suite) = try makeIsolatedDefaults("store")
        defer { defaults.removePersistentDomain(forName: suite) }

        let bundledRoot = root.appendingPathComponent("bundled-icon-packs", isDirectory: true)
        let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

        let ecoPack = EdgeLogoPackDefinition(
            id: "edgedeck-ecosystem",
            name: "EdgeDeck Ecosystem",
            subtitle: "Local workbenches",
            category: "ecosystem",
            enabledByDefault: true,
            entries: [
                EdgeLogoPackEntry(
                    id: "dsh",
                    name: "DeepSeek Harness",
                    iconFile: "icons/dsh.png",
                    badgeStyle: EdgeLogoBadgeStyle(backgroundHex: "#101A36", paddingRatio: 0.14, cornerStyle: "rounded"),
                    match: EdgeLogoMatchRule(hostPorts: ["localhost:3080"], titleKeywords: ["deepseek"])
                ),
            ]
        )
        let webPack = EdgeLogoPackDefinition(
            id: "popular-web-dev",
            name: "Popular Web & Dev",
            subtitle: "Common web apps",
            category: "web-dev",
            enabledByDefault: true,
            entries: [
                EdgeLogoPackEntry(
                    id: "dsh-alt",
                    name: "DSH Alt",
                    iconFile: "icons/dsh-alt.png",
                    match: EdgeLogoMatchRule(hostPorts: ["localhost:3080"])
                ),
                EdgeLogoPackEntry(
                    id: "github",
                    name: "GitHub",
                    iconFile: "icons/github.png",
                    match: EdgeLogoMatchRule(domains: ["github.com"])
                ),
            ]
        )

        _ = try writePack(in: bundledRoot, pack: ecoPack, iconBytesByFile: ["icons/dsh.png": pngBytes])
        _ = try writePack(
            in: bundledRoot,
            pack: webPack,
            iconBytesByFile: ["icons/dsh-alt.png": pngBytes, "icons/github.png": pngBytes]
        )

        let paths = EdgeAppPaths(baseURL: root.appendingPathComponent("AppSupport"), homeDirectoryURL: root)
        let prefs = EdgeDeckPreferences(defaults: defaults)
        let store = EdgeLogoPackStore(paths: paths, preferences: prefs, bundledSearchRoots: [bundledRoot])

        XCTAssertEqual(store.enabledPackCount, 2)
        XCTAssertEqual(store.totalEnabledEntryCount, 3)
        XCTAssertEqual(store.enabledPackIDs, ["edgedeck-ecosystem", "popular-web-dev"])
        XCTAssertFalse(prefs.hasCustomizedIconPacks)

        let dshItem = EdgePinnedItem(kind: .webURL, title: "DSH", target: "http://127.0.0.1:3080")
        XCTAssertEqual(store.match(for: dshItem)?.packID, "edgedeck-ecosystem")
        XCTAssertEqual(store.matchPreview(urlOrTitle: "github.com/Harzva/EdgeDeck")?.entry.id, "github")

        // Move popular-web-dev above edgedeck-ecosystem -> tie-break flips immediately
        let revBeforeMove = store.revision
        store.movePack(id: "popular-web-dev", direction: -1)
        XCTAssertGreaterThan(store.revision, revBeforeMove)
        XCTAssertTrue(prefs.hasCustomizedIconPacks)
        XCTAssertEqual(store.enabledPackIDs, ["popular-web-dev", "edgedeck-ecosystem"])
        XCTAssertEqual(store.match(for: dshItem)?.packID, "popular-web-dev")

        // Disable both packs -> no match
        store.setPackEnabled("popular-web-dev", enabled: false)
        XCTAssertEqual(store.match(for: dshItem)?.packID, "edgedeck-ecosystem")
        store.setPackEnabled("edgedeck-ecosystem", enabled: false)
        XCTAssertNil(store.match(for: dshItem))
        XCTAssertEqual(store.enabledPackCount, 0)

        // Bundled pack cannot be deleted directly
        XCTAssertThrowsError(try store.deleteUserPack(id: "edgedeck-ecosystem")) { err in
            XCTAssertEqual(err as? EdgeLogoPackError, .bundledPackReadOnly("edgedeck-ecosystem"))
        }

        // Export & import as user pack
        let exportURL = root.appendingPathComponent("custom-export.edgelogopack")
        let customSourceRoot = root.appendingPathComponent("custom-src", isDirectory: true)
        let customPack = EdgeLogoPackDefinition(
            id: "my-custom-logos",
            name: "My Custom Logos",
            enabledByDefault: true,
            entries: [
                EdgeLogoPackEntry(
                    id: "notion",
                    name: "Notion",
                    iconFile: "icons/notion.png",
                    match: EdgeLogoMatchRule(domains: ["notion.so"])
                ),
            ]
        )
        let customDir = try writePack(in: customSourceRoot, pack: customPack, iconBytesByFile: ["icons/notion.png": pngBytes])
        _ = try EdgePureDataArchive.createArchive(directory: customDir, to: exportURL)

        let imported = try store.importPackArchive(from: exportURL)
        XCTAssertEqual(imported.id, "my-custom-logos")
        XCTAssertFalse(imported.isBundled)
        XCTAssertTrue(store.isPackEnabled("my-custom-logos"))
        XCTAssertEqual(store.matchPreview(urlOrTitle: "https://www.notion.so/team")?.entry.id, "notion")

        // Export from store and delete user pack
        let roundtripZip = root.appendingPathComponent("roundtrip.edgelogopack")
        _ = try store.exportPackArchive(id: "my-custom-logos", to: roundtripZip)
        XCTAssertTrue(FileManager.default.fileExists(atPath: roundtripZip.path))

        try store.deleteUserPack(id: "my-custom-logos")
        XCTAssertNil(store.pack(for: "my-custom-logos"))
    }

    func testValidatorRejectsOversizedManifestOversizedIconAndSymlinks() throws {
        let root = try makeTempRoot("security")
        defer { try? FileManager.default.removeItem(at: root) }

        // 1. Oversized pack.json (> 256 KB)
        let hugeData = Data(repeating: UInt8(ascii: " "), count: EdgeLogoPackValidator.maxPackJSONBytes + 1)
        XCTAssertThrowsError(try EdgeLogoPackValidator.decodePackJSON(from: hugeData)) { err in
            XCTAssertEqual(err as? EdgeLogoPackError, .fileTooLarge(hugeData.count))
        }

        // 2. Oversized icon (> 512 KB)
        let packDir = root.appendingPathComponent("oversized-icon-pack", isDirectory: true)
        let bigIcon = Data(repeating: 0x01, count: EdgeLogoPackValidator.maxIconFileBytes + 1)
        let packDef = EdgeLogoPackDefinition(
            id: "oversized-icon-pack",
            name: "Oversized Icon Pack",
            entries: [
                EdgeLogoPackEntry(
                    id: "big",
                    name: "Big",
                    iconFile: "icons/big.png",
                    match: EdgeLogoMatchRule(domains: ["example.com"])
                ),
            ]
        )
        _ = try writePack(in: root, pack: packDef, iconBytesByFile: ["icons/big.png": bigIcon])
        XCTAssertThrowsError(try EdgeLogoPackValidator.loadPack(from: packDir, isBundled: false)) { err in
            XCTAssertEqual(err as? EdgeLogoPackError, .iconTooLarge(bigIcon.count))
        }

        // 3. Symlink icon rejected
        let symPackDir = root.appendingPathComponent("symlink-pack", isDirectory: true)
        let symIcons = symPackDir.appendingPathComponent("icons", isDirectory: true)
        try FileManager.default.createDirectory(at: symIcons, withIntermediateDirectories: true)
        let outside = root.appendingPathComponent("outside.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: outside)
        try FileManager.default.createSymbolicLink(at: symIcons.appendingPathComponent("evil.png"), withDestinationURL: outside)
        let symDef = EdgeLogoPackDefinition(
            id: "symlink-pack",
            name: "Symlink Pack",
            entries: [
                EdgeLogoPackEntry(
                    id: "evil",
                    name: "Evil",
                    iconFile: "icons/evil.png",
                    match: EdgeLogoMatchRule(domains: ["example.com"])
                ),
            ]
        )
        try JSONEncoder().encode(symDef).write(to: symPackDir.appendingPathComponent("pack.json"))
        XCTAssertThrowsError(try EdgeLogoPackValidator.loadPack(from: symPackDir, isBundled: false)) { err in
            XCTAssertEqual(err as? EdgeLogoPackError, .invalidIconPath("icons/evil.png"))
        }

        // 4. Static CLI validation supports icon-pack auto-detection
        let validPackDir = try writePack(
            in: root,
            pack: EdgeLogoPackDefinition(
                id: "cli-valid-pack",
                name: "CLI Valid Pack",
                entries: [
                    EdgeLogoPackEntry(
                        id: "ok",
                        name: "OK",
                        iconFile: "icons/ok.png",
                        match: EdgeLogoMatchRule(domains: ["example.com"])
                    ),
                ]
            ),
            iconBytesByFile: ["icons/ok.png": Data([0x89, 0x50, 0x4E, 0x47])]
        )
        let report = EdgeHeadlessCLIEngine.validateIconPack(at: validPackDir)
        XCTAssertTrue(report.isValid)
        XCTAssertEqual(report.targetKind, "icon-pack")
    }
}
