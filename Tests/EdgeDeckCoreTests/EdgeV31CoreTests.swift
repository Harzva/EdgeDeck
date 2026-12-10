import Darwin
import Foundation
import XCTest
@testable import EdgeDeckCore

final class EdgeV31CoreTests: XCTestCase {
    private func makeTempRoot(_ label: String) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("edgedeck-v31-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func isSymlink(atPath path: String) -> Bool {
        var st = stat()
        guard Darwin.lstat(path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFLNK
    }

    private func makeFixtureApp(
        in directory: URL,
        folderName: String,
        bundleIdentifier: String?,
        displayName: String? = nil
    ) throws -> URL {
        let appURL = directory.appendingPathComponent(folderName, isDirectory: true)
        let contentsDir = appURL.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contentsDir, withIntermediateDirectories: true)
        var plist: [String: Any] = [:]
        if let bundleIdentifier {
            plist["CFBundleIdentifier"] = bundleIdentifier
        }
        if let displayName {
            plist["CFBundleDisplayName"] = displayName
        }
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: contentsDir.appendingPathComponent("Info.plist"))
        return appURL
    }

    // MARK: - 1. Copy Frequency Sorting & Legacy JSON Compatibility

    @MainActor
    func testCopyCountFrequencyAndManualSortingWithPersistence() throws {
        let root = try makeTempRoot("sort")
        defer { try? FileManager.default.removeItem(at: root) }

        let storeFile = root.appendingPathComponent("pinned.json")
        let linksDir = root.appendingPathComponent("PinnedLinks", isDirectory: true)
        let store = EdgePinnedDockStore(fileURL: storeFile, linksDirectoryURL: linksDir)

        let a = try store.pin(urlString: "https://a.example.com", title: "A", side: .left)
        let b = try store.pin(urlString: "https://b.example.com", title: "B", side: .left)
        let c = try store.pin(urlString: "https://c.example.com", title: "C", side: .left)
        let d = try store.pin(urlString: "https://d.example.com", title: "D", side: .left)

        // When copyCount == 0 for all items, .frequency preserves manual order.
        XCTAssertEqual(store.sortedItems(for: .left, sortMode: .manual).map(\.id), [a.id, b.id, c.id, d.id])
        XCTAssertEqual(store.sortedItems(for: .left, sortMode: .frequency).map(\.id), [a.id, b.id, c.id, d.id])

        let t1 = Date(timeIntervalSince1970: 1_700_000_100)
        let t2 = Date(timeIntervalSince1970: 1_700_000_200)
        let t3 = Date(timeIntervalSince1970: 1_700_000_300)

        let copiedC = try XCTUnwrap(store.recordCopy(id: c.id, now: t1))
        XCTAssertEqual(copiedC.copyCount, 1)
        XCTAssertEqual(copiedC.lastCopiedAt, t1)

        _ = store.recordCopy(id: b.id, now: t1)
        let copiedB = try XCTUnwrap(store.recordCopy(id: b.id, now: t2))
        XCTAssertEqual(copiedB.copyCount, 2)
        XCTAssertEqual(copiedB.lastCopiedAt, t2)

        _ = store.recordCopy(id: d.id, now: t3)
        XCTAssertNil(store.recordCopy(id: UUID(), now: t3))

        let e = try store.pin(urlString: "https://e.example.com", title: "E", side: .left)

        // Frequency order: b (2) -> d (1, t3) -> c (1, t1) -> a (0, manual #0) -> e (0, manual #4)
        XCTAssertEqual(
            store.sortedItems(for: .left, sortMode: .frequency).map(\.id),
            [b.id, d.id, c.id, a.id, e.id]
        )
        // Manual order unchanged.
        XCTAssertEqual(
            store.sortedItems(for: .left, sortMode: .manual).map(\.id),
            [a.id, b.id, c.id, d.id, e.id]
        )

        // Persisted atomically across store reloads.
        let reloaded = EdgePinnedDockStore(fileURL: storeFile, linksDirectoryURL: linksDir)
        XCTAssertEqual(reloaded.item(for: b.id)?.copyCount, 2)
        XCTAssertEqual(reloaded.item(for: b.id)?.lastCopiedAt, t2)
        XCTAssertEqual(reloaded.item(for: d.id)?.copyCount, 1)
        XCTAssertEqual(reloaded.item(for: a.id)?.copyCount, 0)
        XCTAssertEqual(
            reloaded.sortedItems(for: .left, sortMode: .frequency).map(\.id),
            [b.id, d.id, c.id, a.id, e.id]
        )
    }

    @MainActor
    func testLegacyJSONDecodesCleanlyWithZeroCopyCountDefault() throws {
        let root = try makeTempRoot("legacy-json")
        defer { try? FileManager.default.removeItem(at: root) }

        let storeFile = root.appendingPathComponent("pinned-workbenches.json")
        let itemID = UUID()
        let legacyJSON = """
        [
          {
            "createdAt": "2026-11-01T10:00:00Z",
            "id": "\(itemID.uuidString)",
            "kind": "webURL",
            "preferredWidth": 820,
            "side": "left",
            "target": "https://legacy.example.com/app",
            "title": "Legacy Workbench"
          }
        ]
        """
        try Data(legacyJSON.utf8).write(to: storeFile)

        let store = EdgePinnedDockStore(
            fileURL: storeFile,
            linksDirectoryURL: root.appendingPathComponent("PinnedLinks", isDirectory: true)
        )
        XCTAssertEqual(store.items.count, 1)
        let decoded = try XCTUnwrap(store.item(for: itemID))
        XCTAssertEqual(decoded.copyCount, 0)
        XCTAssertNil(decoded.lastCopiedAt)
        XCTAssertNil(decoded.groupTag)
        XCTAssertEqual(decoded.copyPayload, "https://legacy.example.com/app")
        XCTAssertEqual(decoded.resolvedGroup, .webWorkbenches)
    }

    // MARK: - 2. Text Snippets & Auto-Classification (Zero-Copy Symlinks)

    @MainActor
    func testTextSnippetAndAutoClassificationWithZeroCopySymlinks() throws {
        let root = try makeTempRoot("autoclassify")
        defer { try? FileManager.default.removeItem(at: root) }

        let store = EdgePinnedDockStore(
            fileURL: root.appendingPathComponent("pinned.json"),
            linksDirectoryURL: root.appendingPathComponent("PinnedLinks", isDirectory: true)
        )

        // Blank snippets rejected; valid multiline snippet trimmed and deduplicated.
        XCTAssertNil(store.pinTextSnippet("   \n\t  "))
        let snippet1 = try XCTUnwrap(store.pinTextSnippet("  Line one prompt\nLine two detail  "))
        XCTAssertEqual(snippet1.kind, .textSnippet)
        XCTAssertEqual(snippet1.target, "Line one prompt\nLine two detail")
        XCTAssertEqual(snippet1.copyPayload, "Line one prompt\nLine two detail")
        XCTAssertEqual(snippet1.title, "Line one prompt")
        XCTAssertEqual(snippet1.resolvedGroup, .snippets)
        XCTAssertNil(snippet1.targetURL)
        XCTAssertTrue(store.isTargetAvailable(snippet1))
        XCTAssertTrue(EdgePinnedFilter.all.matches(.textSnippet))
        XCTAssertFalse(EdgePinnedFilter.files.matches(.textSnippet))

        let dupSnippet = try XCTUnwrap(store.pinTextSnippet("Line one prompt\nLine two detail", title: "Custom Prompt"))
        XCTAssertEqual(dupSnippet.id, snippet1.id)
        XCTAssertEqual(dupSnippet.title, "Custom Prompt")

        // Fixture HTML, .app, regular file, and folder.
        let htmlFile = root.appendingPathComponent("dashboard.html")
        try "<html><body>Hi</body></html>".write(to: htmlFile, atomically: true, encoding: .utf8)

        let regularFile = root.appendingPathComponent("spec.md")
        try "original-content".write(to: regularFile, atomically: true, encoding: .utf8)

        let folder = root.appendingPathComponent("workspace-docs", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let cursorApp = try makeFixtureApp(in: root, folderName: "Cursor.app", bundleIdentifier: "com.cursor.ide")
        let safariApp = try makeFixtureApp(in: root, folderName: "Safari.app", bundleIdentifier: "com.apple.Safari")

        let pinned = store.pinAutoClassified(
            urls: [
                try XCTUnwrap(URL(string: "https://docs.example.org")),
                htmlFile,
                cursorApp,
                safariApp,
                regularFile,
                folder,
            ],
            strings: [
                "Review Swift 6 strict concurrency changes",
                "key:value",
                "javascript:alert(1)",
                "http://insecure.example.com",
                "/definitely/nonexistent/file.txt",
            ],
            side: .left
        )

        let byKind = Dictionary(grouping: pinned, by: \.kind)
        XCTAssertEqual(byKind[.webURL]?.count, 1)
        XCTAssertEqual(byKind[.localHTML]?.count, 1)
        XCTAssertEqual(byKind[.application]?.count, 2)
        XCTAssertEqual(byKind[.fileLink]?.count, 1)
        XCTAssertEqual(byKind[.folderLink]?.count, 1)
        XCTAssertEqual(byKind[.textSnippet]?.count, 2)

        // Verify zero-copy managed symlinks for file & folder.
        let pinnedFile = try XCTUnwrap(byKind[.fileLink]?.first)
        let fileSymlink = try XCTUnwrap(pinnedFile.managedSymlinkPath)
        XCTAssertTrue(isSymlink(atPath: fileSymlink))
        XCTAssertEqual(
            try FileManager.default.destinationOfSymbolicLink(atPath: fileSymlink),
            regularFile.resolvingSymlinksInPath().path
        )

        let pinnedFolder = try XCTUnwrap(byKind[.folderLink]?.first)
        let folderSymlink = try XCTUnwrap(pinnedFolder.managedSymlinkPath)
        XCTAssertTrue(isSymlink(atPath: folderSymlink))

        // Verify AI vs regular App classification.
        let pinnedCursor = try XCTUnwrap(byKind[.application]?.first { $0.title == "Cursor" })
        let pinnedSafari = try XCTUnwrap(byKind[.application]?.first { $0.title == "Safari" })
        XCTAssertEqual(pinnedCursor.resolvedGroup, .aiAgents)
        XCTAssertEqual(pinnedSafari.resolvedGroup, .apps)

        // Plain string drop via pin(droppedURLs:droppedStrings:) becomes .textSnippet,
        // while Finder URL + filename mirror does NOT create a spurious snippet.
        let textDrop = store.pin(droppedURLs: [], droppedStrings: ["Standalone dropped prompt"], side: .right)
        XCTAssertEqual(textDrop.count, 1)
        XCTAssertEqual(textDrop[0].kind, .textSnippet)

        let fileDrop = store.pin(droppedURLs: [regularFile], droppedStrings: [regularFile.path, "spec.md"], side: .right)
        XCTAssertEqual(fileDrop.count, 1)
        XCTAssertEqual(fileDrop[0].kind, .fileLink)
    }

    // MARK: - 3. Local AI App Discovery, Batch Pinning & Grouped Rail

    @MainActor
    func testDiscoverLocalAIAppsSortingBatchPinningAndGrouping() throws {
        let root = try makeTempRoot("ai-discovery")
        defer { try? FileManager.default.removeItem(at: root) }

        let dir1 = root.appendingPathComponent("Apps1", isDirectory: true)
        let dir2 = root.appendingPathComponent("Apps2", isDirectory: true)
        try FileManager.default.createDirectory(at: dir1, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dir2, withIntermediateDirectories: true)

        let cursorApp = try makeFixtureApp(in: dir1, folderName: "Cursor.app", bundleIdentifier: "com.cursor.ide", displayName: "Cursor")
        let claudeApp = try makeFixtureApp(in: dir1, folderName: "Claude.app", bundleIdentifier: "com.anthropic.claudefordesktop", displayName: "Claude")
        let agyApp = try makeFixtureApp(in: dir2, folderName: "Antigravity.app", bundleIdentifier: "com.google.antigravity", displayName: "Antigravity")
        _ = try makeFixtureApp(in: dir1, folderName: "Notes.app", bundleIdentifier: "com.apple.Notes", displayName: "Notes")
        _ = try makeFixtureApp(in: dir1, folderName: "Poetry.app", bundleIdentifier: "com.example.poetry", displayName: "Poetry")
        _ = try makeFixtureApp(in: dir1, folderName: "January.app", bundleIdentifier: "com.example.january", displayName: "January")
        // Duplicate symlink pointing to Cursor.app in dir2 must be deduplicated.
        try FileManager.default.createSymbolicLink(
            at: dir2.appendingPathComponent("Cursor.app"),
            withDestinationURL: cursorApp
        )

        // Positive & negative product classification checks.
        for known in [
            "Antigravity", "Codex", "Claude", "ChatGPT", "Gemini", "Cursor", "Windsurf",
            "Kimi", "Bot Studio", "OpenBot", "WorkBuddy", "CodeBuddy", "Ollama",
            "LM Studio", "Cherry Studio", "Poe", "Perplexity", "Jan", "Trae", "Zed",
            "Kiro", "Qoder", "Doubao", "DeepSeek", "Raycast",
        ] {
            XCTAssertTrue(EdgeLocalDiscovery.isAIAgentApp(name: known), "Expected AI match for \(known)")
            XCTAssertNotNil(EdgeLocalDiscovery.aiAppCategoryLabel(name: known), "Expected category for \(known)")
        }
        for nonAI in ["Safari", "Finder", "Notes", "Poetry", "January", "Customized"] {
            XCTAssertFalse(EdgeLocalDiscovery.isAIAgentApp(name: nonAI), "Unexpected AI match for \(nonAI)")
        }

        let discovered = EdgeLocalDiscovery.discoverLocalAIApps(
            searchDirectories: [dir1, dir2],
            dockAppPaths: [claudeApp.path],
            runningAppPaths: [cursorApp.path],
            runningBundleIDs: ["com.google.antigravity"]
        )

        XCTAssertEqual(discovered.count, 3)
        // Running apps sorted alphabetically first (Antigravity, Cursor), then non-running (Claude).
        XCTAssertEqual(discovered.map(\.name), ["Antigravity", "Cursor", "Claude"])
        XCTAssertEqual(discovered.map(\.isRunning), [true, true, false])
        XCTAssertEqual(discovered.map(\.inSystemDock), [false, false, true])
        XCTAssertEqual(discovered[0].appPath, agyApp.standardizedFileURL.path)
        XCTAssertEqual(discovered[0].id, discovered[0].appPath)

        // Batch pin AI agents without duplicates.
        let store = EdgePinnedDockStore(
            fileURL: root.appendingPathComponent("pinned.json"),
            linksDirectoryURL: root.appendingPathComponent("PinnedLinks", isDirectory: true)
        )
        XCTAssertEqual(store.pinAIAgents(discovered, side: .left), 3)
        XCTAssertEqual(store.pinAIAgents(discovered, side: .left), 0)
        XCTAssertTrue(store.items.allSatisfy { $0.groupTag == "ai-agent" && $0.resolvedGroup == .aiAgents })

        // Grouped view returns non-empty groups in canonical order and respects filter & query.
        _ = try store.pin(urlString: "https://hub.example.com", title: "Hub", side: .left)
        _ = store.pinTextSnippet("Quick git diff summary", title: "Diff Prompt", side: .left)

        let groupedAll = store.groupedItems(for: .left, sortMode: .frequency, filter: .all, query: "")
        XCTAssertEqual(groupedAll.map(\.group), [.aiAgents, .webWorkbenches, .snippets])
        XCTAssertEqual(groupedAll[0].items.count, 3)

        let groupedQuery = store.groupedItems(for: .left, sortMode: .frequency, filter: .all, query: "cursor")
        XCTAssertEqual(groupedQuery.map(\.group), [.aiAgents])
        XCTAssertEqual(groupedQuery[0].items.map(\.title), ["Cursor"])

        let groupedWebOnly = store.groupedItems(for: .left, sortMode: .frequency, filter: .web, query: "")
        XCTAssertEqual(groupedWebOnly.map(\.group), [.webWorkbenches])
    }

    // MARK: - 4. Marketplace Categories, Curated Catalog & 1-Click Safe Uninstall

    func testMarketplaceCategoriesCuratedCatalogAndSafeUninstall() throws {
        // 17 official widgets (multi-home-accounts promoted to built-in Left-Dock Multi-Home fusion; botstudio-bridge and devspace-roots added).
        let curated = EdgeMarketplaceCatalog.curatedItems
        XCTAssertEqual(curated.count, 17)
        XCTAssertFalse(curated.contains(where: { $0.id == "multi-home-accounts" }))
        XCTAssertTrue(curated.contains(where: { $0.id == "botstudio-bridge" && $0.category == "connector" }))
        XCTAssertTrue(curated.contains(where: { $0.id == "clipboard-history" && $0.category == "workspace" }))
        XCTAssertTrue(curated.contains(where: { $0.id == "github-repo-radar" && $0.category == "workspace" }))
        XCTAssertTrue(curated.contains(where: { $0.id == "mac-spaces-windows" && $0.category == "system" }))
        XCTAssertTrue(curated.contains(where: { $0.id == "project-discovery" && $0.category == "workspace" }))
        XCTAssertTrue(curated.contains(where: { $0.id == "context-press" && $0.category == "workspace" }))
        XCTAssertTrue(curated.contains(where: { $0.id == "devspace-roots" && $0.category == "workspace" }))
        XCTAssertEqual(Set(curated.map(\.id)).count, curated.count)
        XCTAssertTrue(curated.contains(where: { $0.id == "mac-activity-heatmap" && $0.category == "system" }))
        XCTAssertTrue(curated.contains(where: { $0.id == "proxy-rules-radar" && $0.category == "connector" }))
        XCTAssertTrue(curated.contains(where: { $0.id == "agent-sessions-radar" && $0.category == "connector" }))
        XCTAssertTrue(curated.allSatisfy(\.isOfficial))

        let ctxPress = try XCTUnwrap(curated.first { $0.id == "context-press" })
        XCTAssertEqual(ctxPress.name, "ContextPress 选题工坊")
        XCTAssertEqual(ctxPress.category, "workspace")
        XCTAssertEqual(ctxPress.icon, "doc.text.magnifyingglass")
        XCTAssertEqual(ctxPress.bundledTemplateName, "context-press")
        XCTAssertTrue(EdgeMarketplaceCategory.workspace.matches(ctxPress.category))

        let taskMgr = try XCTUnwrap(curated.first { $0.id == "mac-task-manager" })
        XCTAssertEqual(taskMgr.name, "任务管理器")
        XCTAssertEqual(taskMgr.category, "system")
        XCTAssertEqual(taskMgr.icon, "memorychip")
        XCTAssertEqual(taskMgr.bundledTemplateName, "mac-task-manager")
        XCTAssertTrue(EdgeMarketplaceCategory.system.matches(taskMgr.category))

        let htmlRadar = try XCTUnwrap(curated.first { $0.id == "html-workbench-radar" })
        XCTAssertEqual(htmlRadar.name, "HTML 工作台雷达")
        XCTAssertEqual(htmlRadar.category, "workspace")
        XCTAssertEqual(htmlRadar.icon, "doc.text.magnifyingglass")
        XCTAssertEqual(htmlRadar.bundledTemplateName, "html-workbench-radar")
        XCTAssertTrue(EdgeMarketplaceCategory.workspace.matches(htmlRadar.category))

        XCTAssertTrue(EdgeMarketplaceCategory.all.matches("anything"))
        XCTAssertTrue(EdgeMarketplaceCategory.ai.matches("ai"))
        XCTAssertTrue(EdgeMarketplaceCategory.ai.matches("developer"))
        XCTAssertFalse(EdgeMarketplaceCategory.ai.matches("system"))
        XCTAssertTrue(EdgeMarketplaceCategory.connector.matches("connector"))
        XCTAssertTrue(EdgeMarketplaceCategory.connector.matches("workflow"))
        XCTAssertTrue(EdgeMarketplaceCategory.workspace.matches("starter"))

        // Safe uninstall tests.
        let root = try makeTempRoot("uninstall")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = EdgeAppPaths(baseURL: root, homeDirectoryURL: root)
        try paths.ensureCoreDirectories()

        let trustStore = EdgeExtensionTrustStore(fileURL: paths.extensionTrustFileURL)
        let configStore = EdgeExtensionConfigStore(directoryURL: paths.extensionConfigsDirectory)

        // 1) Uninstall with removeConfig = false keeps config and revokes trust.
        let extDir1 = try EdgeExtensionScaffolder.createStarterExtension(
            in: paths.extensionsDirectory,
            id: "demo-keep-cfg",
            name: "Demo Keep Config"
        )
        let catalog = EdgeExtensionCatalog(directoryURL: paths.extensionsDirectory)
        let desc1 = try XCTUnwrap(try catalog.reload().first { $0.id == "demo-keep-cfg" })
        try trustStore.trust(desc1)
        XCTAssertTrue(try trustStore.isTrusted(desc1))
        _ = try configStore.save(["token": .string("keep-me")], for: "demo-keep-cfg", schema: [
            EdgeExtensionConfigField(key: "token", type: .string, title: "Token", defaultValue: .string("")),
        ])
        let cfgURL1 = paths.extensionConfigFileURL(for: "demo-keep-cfg")
        XCTAssertTrue(FileManager.default.fileExists(atPath: cfgURL1.path))

        try EdgeMarketplaceCatalog.uninstallExtension(
            id: "demo-keep-cfg",
            extensionsDirectory: paths.extensionsDirectory,
            extensionConfigsDirectory: paths.extensionConfigsDirectory,
            trustStore: trustStore,
            removeConfig: false
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: extDir1.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: cfgURL1.path))
        // Recreate descriptor on disk to verify trust was actually revoked.
        _ = try EdgeExtensionScaffolder.createStarterExtension(in: paths.extensionsDirectory, id: "demo-keep-cfg", name: "Demo Keep Config")
        let desc1After = try XCTUnwrap(try catalog.reload().first { $0.id == "demo-keep-cfg" })
        XCTAssertEqual(try trustStore.trustStatus(for: desc1After), .untrusted)

        // 2) Uninstall with removeConfig = true removes both directory and config JSON.
        try trustStore.trust(desc1After)
        try EdgeMarketplaceCatalog.uninstallExtension(
            id: "demo-keep-cfg",
            extensionsDirectory: paths.extensionsDirectory,
            extensionConfigsDirectory: paths.extensionConfigsDirectory,
            trustStore: trustStore,
            removeConfig: true
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: extDir1.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: cfgURL1.path))

        // 3) Missing extension throws extensionNotFound.
        XCTAssertThrowsError(
            try EdgeMarketplaceCatalog.uninstallExtension(
                id: "does-not-exist",
                extensionsDirectory: paths.extensionsDirectory,
                extensionConfigsDirectory: paths.extensionConfigsDirectory,
                trustStore: trustStore
            )
        ) { err in
            XCTAssertEqual(err as? EdgeExtensionError, .extensionNotFound("does-not-exist"))
        }

        // 4) Path traversal & escaping symlink rejected with archivePathTraversal.
        let outsideDir = root.appendingPathComponent("ProtectedOutside", isDirectory: true)
        try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        for badID in ["../ProtectedOutside", "..", "a/b", ".hidden"] {
            XCTAssertThrowsError(
                try EdgeMarketplaceCatalog.uninstallExtension(
                    id: badID,
                    extensionsDirectory: paths.extensionsDirectory,
                    extensionConfigsDirectory: paths.extensionConfigsDirectory,
                    trustStore: trustStore
                )
            ) { err in
                XCTAssertEqual(err as? EdgeMarketplaceError, .archivePathTraversal(badID))
            }
        }
        let symlinkExt = paths.extensionsDirectory.appendingPathComponent("escape-link")
        try FileManager.default.createSymbolicLink(at: symlinkExt, withDestinationURL: outsideDir)
        XCTAssertThrowsError(
            try EdgeMarketplaceCatalog.uninstallExtension(
                id: "escape-link",
                extensionsDirectory: paths.extensionsDirectory,
                extensionConfigsDirectory: paths.extensionConfigsDirectory,
                trustStore: trustStore
            )
        ) { err in
            XCTAssertEqual(err as? EdgeMarketplaceError, .archivePathTraversal("escape-link"))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: outsideDir.path))
    }

    // MARK: - 5. Preferences Persistence for Pinned Sort Mode & Grouped View

    @MainActor
    func testPreferencesPersistsPinnedSortModeAndGroupedView() throws {
        let suite = "io.edgedeck.v31.prefs.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let prefs = EdgeDeckPreferences(defaults: defaults)
        XCTAssertEqual(prefs.pinnedSortMode, .frequency)
        XCTAssertTrue(prefs.pinnedGroupedView)

        prefs.pinnedSortMode = .manual
        prefs.pinnedGroupedView = false

        let reloaded = EdgeDeckPreferences(defaults: defaults)
        XCTAssertEqual(reloaded.pinnedSortMode, .manual)
        XCTAssertFalse(reloaded.pinnedGroupedView)
    }

    func testDiscoverLocalAIAppsLiveZeroTCCInvariants() {
        let apps = EdgeLocalDiscovery.discoverLocalAIApps()
        let ids = apps.map(\.id)
        XCTAssertEqual(ids.count, Set(ids).count, "Discovered AI apps must be deduplicated by path")

        var seenNotRunning = false
        for app in apps {
            XCTAssertFalse(app.name.isEmpty)
            XCTAssertFalse(app.categoryLabel.isEmpty)
            XCTAssertTrue(FileManager.default.fileExists(atPath: app.appPath))
            if !app.isRunning {
                seenNotRunning = true
            } else {
                XCTAssertFalse(seenNotRunning, "Running apps must be sorted before non-running apps")
            }
        }
    }
}
