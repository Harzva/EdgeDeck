import AppKit
@testable import EdgeDeck
import EdgeDeckCore
import Foundation
import SwiftUI
import XCTest

final class EdgeV31IntegrationTests: XCTestCase {
    private var tempRoot: URL!
    private var suiteName: String!
    private var isolatedDefaults: UserDefaults!

    override func setUpWithError() throws {
        try super.setUpWithError()
        suiteName = "io.edgedeck.v31.integration.\(UUID().uuidString)"
        isolatedDefaults = UserDefaults(suiteName: suiteName)!
        isolatedDefaults.removePersistentDomain(forName: suiteName)
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("edgedeck-v31-int-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let suiteName {
            isolatedDefaults?.removePersistentDomain(forName: suiteName)
        }
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
        isolatedDefaults = nil
        suiteName = nil
        tempRoot = nil
        try super.tearDownWithError()
    }

    @MainActor
    func testExtensionManagerUninstallEndToEnd() throws {
        let paths = EdgeAppPaths(baseURL: tempRoot)
        try paths.ensureCoreDirectories()
        let catalog = EdgeExtensionCatalog(directoryURL: paths.extensionsDirectory)
        let trustStore = EdgeExtensionTrustStore(fileURL: tempRoot.appendingPathComponent("trust.json"))
        let configStore = EdgeExtensionConfigStore(directoryURL: paths.extensionConfigsDirectory)
        let manager = EdgeExtensionManager(
            catalog: catalog,
            trustStore: trustStore,
            configStore: configStore
        )

        // Stage a minimal valid extension inside isolated Extensions directory.
        let extID = "demo-uninstall-widget"
        func stageExtension() throws -> URL {
            let extDir = paths.extensionsDirectory.appendingPathComponent(extID, isDirectory: true)
            try FileManager.default.createDirectory(at: extDir, withIntermediateDirectories: true)
            let scriptURL = extDir.appendingPathComponent("run.py")
            try "#!/usr/bin/env python3\nprint('{\"badge\":\"OK\"}')\n".write(
                to: scriptURL,
                atomically: true,
                encoding: .utf8
            )
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
            let manifestJSON = """
            {
              "manifestVersion": 2,
              "id": "\(extID)",
              "name": "可卸载测试组件",
              "version": "1.0.0",
              "subtitle": "测试一键卸载闭环",
              "icon": "trash",
              "statusAction": "status",
              "actions": [
                { "id": "status", "title": "刷新", "path": "run.py", "readOnly": true }
              ],
              "configSchema": [
                { "key": "limit", "type": "number", "title": "上限", "default": 5, "min": 1, "max": 20, "step": 1 }
              ]
            }
            """
            try manifestJSON.write(
                to: extDir.appendingPathComponent("manifest.json"),
                atomically: true,
                encoding: .utf8
            )
            return extDir
        }

        let extDir = try stageExtension()
        manager.reloadExtensions()
        XCTAssertEqual(manager.items.count, 1)
        let descriptor = try XCTUnwrap(manager.items.first?.descriptor)

        manager.trust(extID)
        XCTAssertEqual(try trustStore.trustStatus(for: descriptor), .trusted)

        _ = try configStore.save(["limit": .number(12)], for: extID, schema: descriptor.manifest.configSchema)
        let configFileURL = try configStore.configFileURL(for: extID)
        XCTAssertTrue(FileManager.default.fileExists(atPath: configFileURL.path))

        // 1) Uninstall while keeping config.
        try manager.uninstallExtension(id: extID, removeConfig: false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: extDir.path))
        XCTAssertTrue(manager.items.isEmpty)
        XCTAssertEqual(try trustStore.trustStatus(for: descriptor), .untrusted)
        XCTAssertTrue(FileManager.default.fileExists(atPath: configFileURL.path))
        XCTAssertNil(manager.lastBannerError)

        // 2) Re-stage, trust, and uninstall with removeConfig: true.
        _ = try stageExtension()
        manager.reloadExtensions()
        XCTAssertEqual(manager.items.count, 1)
        manager.trust(extID)
        try manager.uninstallExtension(id: extID, removeConfig: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: extDir.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: configFileURL.path))
        XCTAssertTrue(manager.items.isEmpty)
        XCTAssertEqual(try trustStore.trustStatus(for: descriptor), .untrusted)

        // 3) Reject unsafe traversal ID.
        XCTAssertThrowsError(try manager.uninstallExtension(id: "../escape", removeConfig: true))

        // 4) Off-grid numeric defaultValue (e.g. bgAnomalyThresholdMB = 800 with min 256, step 128) is preserved on load.
        let offGridField = EdgeExtensionConfigField(
            key: "bgAnomalyThresholdMB",
            type: .number,
            title: "后台异常内存红线 (MB)",
            defaultValue: .number(800),
            min: 256,
            max: 4096,
            step: 128
        )
        let loadedDefaults = configStore.load(for: "mac-task-manager", schema: [offGridField])
        XCTAssertEqual(loadedDefaults["bgAnomalyThresholdMB"], .number(800))
    }

    @MainActor
    func testQuickSearchTextSnippetCopyFrequencyAndV31Commands() throws {
        let store = EdgePinnedDockStore(
            fileURL: tempRoot.appendingPathComponent("pinned.json"),
            linksDirectoryURL: tempRoot.appendingPathComponent("PinnedLinks", isDirectory: true)
        )
        let snippet = try XCTUnwrap(
            store.pinTextSnippet("swift build -c release --product EdgeDeck", title: "发布构建命令", side: .left)
        )
        XCTAssertEqual(snippet.kind, .textSnippet)
        XCTAssertEqual(snippet.copyCount, 0)

        let items = EdgeQuickSearchEngine.buildItems(
            dockSide: .left,
            isPinned: false,
            isDrawerVisible: false,
            extensionItems: [],
            pinnedItems: store.items,
            appearanceMode: .obsidian,
            skins: EdgeSkinPresets.all,
            activeSkinID: EdgeSkinPresets.obsidian.id,
            venomEdgeEnabled: true,
            pinnedSortMode: .frequency
        )

        let snippetMatches = EdgeQuickSearchEngine.filter(items, query: "发布构建命令", category: .pinned)
        let firstMatch = try XCTUnwrap(snippetMatches.first)
        XCTAssertEqual(firstMatch.action, .copyPinnedSnippet(itemID: snippet.id))

        // Activate snippet via Quick Search using an isolated pasteboard to avoid mutating user clipboard.
        let testPasteboard = NSPasteboard(name: NSPasteboard.Name("io.edgedeck.v31.test.\(UUID().uuidString)"))
        let handlers = EdgeQuickSearchActionHandlers(
            copyPinnedSnippet: { itemID in
                _ = EdgeQuickSearchEngine.activatePinnedSnippet(
                    itemID: itemID,
                    pinnedStore: store,
                    pasteboard: testPasteboard
                )
            }
        )
        EdgeQuickSearchEngine.execute(firstMatch.action, handlers: handlers)
        XCTAssertEqual(testPasteboard.string(forType: .string), "swift build -c release --product EdgeDeck")
        XCTAssertEqual(store.item(for: snippet.id)?.copyCount, 1)

        EdgeQuickSearchEngine.execute(firstMatch.action, handlers: handlers)
        XCTAssertEqual(store.item(for: snippet.id)?.copyCount, 2)

        // Verify all 4 new v3.1 Quick Search commands resolve & execute.
        XCTAssertEqual(
            EdgeQuickSearchEngine.filter(items, query: "一键收拢本机 AI / 智能体软件", category: .all).first?.action,
            .openAICollector
        )
        XCTAssertEqual(
            EdgeQuickSearchEngine.filter(items, query: "切换按频率排序", category: .all).first?.action,
            .togglePinnedSortMode
        )
        XCTAssertEqual(
            EdgeQuickSearchEngine.filter(items, query: "打开任务管理器工作台", category: .all).first?.action,
            .openWorkbench(extensionID: "mac-task-manager")
        )
        XCTAssertEqual(
            EdgeQuickSearchEngine.filter(items, query: "打开 HTML 工作台雷达", category: .all).first?.action,
            .openWorkbench(extensionID: "html-workbench-radar")
        )

        var dispatched: [String] = []
        let v31Handlers = EdgeQuickSearchActionHandlers(
            openAICollector: { dispatched.append("aiCollector") },
            togglePinnedSortMode: { dispatched.append("toggleSort") },
            openWorkbench: { dispatched.append("workbench:\($0 ?? "nil")") }
        )
        EdgeQuickSearchEngine.execute(.openAICollector, handlers: v31Handlers)
        EdgeQuickSearchEngine.execute(.togglePinnedSortMode, handlers: v31Handlers)
        EdgeQuickSearchEngine.execute(.openWorkbench(extensionID: "mac-task-manager"), handlers: v31Handlers)
        EdgeQuickSearchEngine.execute(.openWorkbench(extensionID: "html-workbench-radar"), handlers: v31Handlers)
        XCTAssertEqual(
            dispatched,
            ["aiCollector", "toggleSort", "workbench:mac-task-manager", "workbench:html-workbench-radar"]
        )
    }

    @MainActor
    func testRunningAppsMonitorInitializationAndZeroPolling() throws {
        let monitor = EdgeRunningAppsMonitor(workspace: .shared)
        XCTAssertFalse(monitor.runningAppPaths.isEmpty, "Expected runningAppPaths to populate immediately on init")
        XCTAssertFalse(monitor.runningBundleIDs.isEmpty, "Expected runningBundleIDs to populate immediately on init")

        if let samplePath = monitor.runningAppPaths.first {
            XCTAssertTrue(monitor.isRunning(path: samplePath))
            XCTAssertTrue(monitor.isRunning(appPath: samplePath, bundleIdentifier: nil))
        }
        XCTAssertFalse(monitor.isRunning(path: "/Applications/NonExistent-EdgeDeck-Probe-App.app"))
        XCTAssertFalse(monitor.isRunning(appPath: "/Applications/NonExistent-EdgeDeck-Probe-App.app", bundleIdentifier: "io.edgedeck.nonexistent"))

        // Event-driven zero-polling guarantee: verify source file has no Timer polling calls.
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let iconSupportPath = repoRoot
            .appendingPathComponent("Sources/EdgeDeck/Dock/EdgePinnedIconSupport.swift")
        let source = try String(contentsOf: iconSupportPath, encoding: .utf8)
        XCTAssertFalse(source.contains("Timer.scheduledTimer"))
        XCTAssertFalse(source.contains("Timer.publish"))
        XCTAssertTrue(source.contains("didLaunchApplicationNotification"))
        XCTAssertTrue(source.contains("didTerminateApplicationNotification"))
    }

    @MainActor
    func testWorkspaceDockViewGroupedFrequencyWiringAndLaunchArguments() throws {
        let paths = EdgeAppPaths(baseURL: tempRoot)
        try paths.ensureCoreDirectories()
        let prefs = EdgeDeckPreferences(defaults: isolatedDefaults)
        XCTAssertEqual(prefs.pinnedSortMode, .frequency)
        XCTAssertTrue(prefs.pinnedGroupedView)

        let pinnedStore = EdgePinnedDockStore(
            fileURL: tempRoot.appendingPathComponent("pinned.json"),
            linksDirectoryURL: tempRoot.appendingPathComponent("PinnedLinks", isDirectory: true)
        )
        let webItem = try pinnedStore.pin(urlString: "http://127.0.0.1:8080/dashboard", title: "本地控制台", side: .left)
        let snippetA = try XCTUnwrap(pinnedStore.pinTextSnippet("echo A", title: "片段 A", side: .left))
        let snippetB = try XCTUnwrap(pinnedStore.pinTextSnippet("echo B", title: "片段 B", side: .left))
        let fakeClaudeURL = tempRoot.appendingPathComponent("Claude.app", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeClaudeURL, withIntermediateDirectories: true)
        let fakeAIApp = EdgeDiscoveredAIApp(
            name: "Claude",
            appPath: fakeClaudeURL.path,
            bundleIdentifier: "com.anthropic.claudefordesktop",
            categoryLabel: "AI 桌面"
        )
        let pinnedAICount = pinnedStore.pinAIAgents([fakeAIApp], side: .left)
        XCTAssertEqual(pinnedAICount, 1)

        // Increment copy frequency on snippetB so it rises above snippetA in `.frequency` mode.
        pinnedStore.recordCopy(id: snippetB.id)
        pinnedStore.recordCopy(id: snippetB.id)
        pinnedStore.recordCopy(id: webItem.id)

        let grouped = pinnedStore.groupedItems(for: .left, sortMode: prefs.pinnedSortMode)
        let groupKeys = grouped.map(\.group)
        XCTAssertTrue(groupKeys.contains(.aiAgents))
        XCTAssertTrue(groupKeys.contains(.webWorkbenches))
        XCTAssertTrue(groupKeys.contains(.snippets))

        let snippetGroup = try XCTUnwrap(grouped.first(where: { $0.group == .snippets }))
        XCTAssertEqual(snippetGroup.items.first?.id, snippetB.id)
        XCTAssertEqual(snippetGroup.items.first?.copyCount, 2)
        XCTAssertEqual(snippetGroup.items.last?.id, snippetA.id)

        // Verify preference toggles persist cleanly across re-initialization.
        prefs.pinnedSortMode = .manual
        prefs.pinnedGroupedView = false
        let reloadedPrefs = EdgeDeckPreferences(defaults: isolatedDefaults)
        XCTAssertEqual(reloadedPrefs.pinnedSortMode, .manual)
        XCTAssertFalse(reloadedPrefs.pinnedGroupedView)

        // Instantiate EdgeWorkspaceDockView in both `.list` and `.aiCollector` modes to ensure wiring compiles & hosts cleanly.
        let webState = EdgePinnedWebWorkbenchState()
        let skinStore = EdgeSkinStore(paths: paths, preferences: prefs)
        let screenshotStore = EdgeScreenshotShelfStore(
            paths: paths,
            preferences: prefs,
            systemScreencaptureDefaults: isolatedDefaults
        )
        for mode in [EdgeWorkspaceRailInitialMode.list, .aiCollector] {
            let view = EdgeWorkspaceDockView(
                side: .left,
                preferences: prefs,
                pinnedStore: pinnedStore,
                activeWebState: webState,
                screenshotStore: screenshotStore,
                skinStore: skinStore,
                activeItemID: nil,
                currentBodyWidth: 280,
                initialRailMode: mode,
                onSelectWorkbench: { _ in },
                onCollapseWorkbench: {},
                onLiveResizeWidth: { _ in },
                onCommitResizeWidth: { _ in },
                onPopoutWorkbench: { _ in },
                onDropPayload: { _, _ in false },
                onDropTargetChanged: { _ in },
                onClose: {}
            )
            let hosting = NSHostingView(rootView: view)
            hosting.frame = NSRect(x: 0, y: 0, width: 280, height: 680)
            hosting.layoutSubtreeIfNeeded()
            XCTAssertEqual(hosting.bounds.width, 280)
        }

        // Verify v3.1 launch argument parsers for QA Retina snapshots.
        let args = [
            "EdgeDeck",
            "--snapshot-workspace",
            "--rail-mode=aiCollector",
            "--market-category=system",
            "--market-ext=mac-task-manager",
            "--pin-snippet=快速命令|git status -sb",
            "--seed-copy-counts=0:12,1:5",
        ]
        XCTAssertEqual(EdgeDeckLaunchArguments.requestedRailMode(args), .aiCollector)
        XCTAssertEqual(EdgeDeckLaunchArguments.requestedMarketCategory(args), .system)
        XCTAssertEqual(EdgeDeckLaunchArguments.requestedMarketExtensionID(args), "mac-task-manager")
        XCTAssertEqual(
            EdgeDeckLaunchArguments.snapshotPinSpecs(args),
            [.snippet(title: "快速命令", text: "git status -sb")]
        )
        let seeded = EdgeDeckLaunchArguments.seedCopyCounts(args)
        XCTAssertEqual(seeded.count, 2)
        XCTAssertEqual(seeded[0].index, 0)
        XCTAssertEqual(seeded[0].count, 12)
        XCTAssertEqual(seeded[1].index, 1)
        XCTAssertEqual(seeded[1].count, 5)
    }
}
