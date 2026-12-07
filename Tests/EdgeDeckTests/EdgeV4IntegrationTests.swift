import AppKit
import EdgeDeck
import EdgeDeckCore
import SwiftUI
import XCTest

@MainActor
final class EdgeV4IntegrationTests: XCTestCase {
    private var tempDir: URL!
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("EdgeDeckV4Tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        tempDir = root
        suiteName = "com.edgedeck.v4.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() async throws {
        if let suiteName, let defaults {
            defaults.removePersistentDomain(forName: suiteName)
        }
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    // MARK: - 1. Focus Coordinator Dwell, Prefix Latch, Snapshot & Synchronous Reset

    func testFocusCoordinatorDwellLatchAndImmediateReset() async throws {
        let ordered = ["systemPulse", "quickCapture", "ext:mac-task-manager", "ext:html-workbench-radar"]
        let prefs: [String: EdgeWidgetFocusItemPreference] = [
            "systemPulse": EdgeWidgetFocusItemPreference(id: "systemPulse", isPinned: true, expandPolicy: .pinnedOpen, sortOrder: 0),
            "quickCapture": EdgeWidgetFocusItemPreference(id: "quickCapture", isPinned: false, expandPolicy: .hover, sortOrder: 0),
            "ext:mac-task-manager": EdgeWidgetFocusItemPreference(id: "ext:mac-task-manager", isPinned: false, expandPolicy: .hover, sortOrder: 1),
            "ext:html-workbench-radar": EdgeWidgetFocusItemPreference(id: "ext:html-workbench-radar", isPinned: false, expandPolicy: .hover, sortOrder: 2),
        ]

        // Scale dwell down cleanly in unit test while keeping async Task.sleep cancellation semantics.
        let coordinator = EdgeWidgetFocusCoordinator(orderedIDs: ordered) { _ in
            try await Task.sleep(nanoseconds: 15_000_000)
        }

        XCTAssertTrue(coordinator.isExpanded(id: "systemPulse", preference: prefs["systemPulse"]!))
        XCTAssertFalse(coordinator.isExpanded(id: "quickCapture", preference: prefs["quickCapture"]!))

        func waitUntil(_ condition: () -> Bool) async {
            for _ in 0..<50 {
                if condition() { return }
                try? await Task.sleep(nanoseconds: 20_000_000)
            }
        }

        // Hover quickCapture -> dwell fires -> expands quickCapture
        coordinator.pointerEnteredWidget(id: "quickCapture", orderedIDs: ordered, preferences: prefs)
        await waitUntil { coordinator.isExpanded(id: "quickCapture", preference: prefs["quickCapture"]!) }
        XCTAssertTrue(coordinator.isExpanded(id: "quickCapture", preference: prefs["quickCapture"]!))

        // Move downward to ext:mac-task-manager -> quickCapture latches above (Δy == 0pt)
        coordinator.pointerEnteredWidget(id: "ext:mac-task-manager", orderedIDs: ordered, preferences: prefs)
        await waitUntil { coordinator.isExpanded(id: "ext:mac-task-manager", preference: prefs["ext:mac-task-manager"]!) }
        XCTAssertTrue(coordinator.isExpanded(id: "ext:mac-task-manager", preference: prefs["ext:mac-task-manager"]!))
        XCTAssertTrue(coordinator.isExpanded(id: "quickCapture", preference: prefs["quickCapture"]!))
        XCTAssertTrue(coordinator.stateMachine.latchedAboveIDs.contains("quickCapture"))

        // Drawer hide resets synchronously with zero pending timers
        coordinator.resetImmediately()
        XCTAssertFalse(coordinator.isExpanded(id: "quickCapture", preference: prefs["quickCapture"]!))
        XCTAssertFalse(coordinator.isExpanded(id: "ext:mac-task-manager", preference: prefs["ext:mac-task-manager"]!))
        XCTAssertTrue(coordinator.stateMachine.latchedAboveIDs.isEmpty)

        // Snapshot focus hover deterministically expands target while peers stay collapsed
        coordinator.applySnapshotFocusHover(id: "ext:html-workbench-radar", orderedIDs: ordered, preferences: prefs)
        XCTAssertTrue(coordinator.isExpanded(id: "ext:html-workbench-radar", preference: prefs["ext:html-workbench-radar"]!))
        XCTAssertFalse(coordinator.isExpanded(id: "quickCapture", preference: prefs["quickCapture"]!))
        XCTAssertTrue(coordinator.isExpanded(id: "systemPulse", preference: prefs["systemPulse"]!))
    }

    // MARK: - 2. Dual Surface Style & Hairline Contrast Floor

    func testSurfaceStyleOverrideAndHairlineResolution() {
        let obsidian = EdgeSkinPresets.obsidian
        let obsidianHairline = EdgeSkinPresets.obsidianHairline
        let paperTerminal = EdgeSkinPresets.paperTerminal

        XCTAssertEqual(EdgeChromePalette.resolvedSurfaceStyle(activeSkin: obsidian, override: .followSkin), .cards)
        XCTAssertEqual(EdgeChromePalette.resolvedSurfaceStyle(activeSkin: obsidian, override: .hairline), .hairline)
        XCTAssertEqual(EdgeChromePalette.resolvedSurfaceStyle(activeSkin: obsidianHairline, override: .followSkin), .hairline)
        XCTAssertEqual(EdgeChromePalette.resolvedSurfaceStyle(activeSkin: obsidianHairline, override: .cards), .cards)
        XCTAssertEqual(EdgeChromePalette.resolvedSurfaceStyle(activeSkin: paperTerminal, override: .followSkin), .hairline)

        // Contrast floor: low-alpha (<0.08) border falls back to primaryText.opacity(isDark ? 0.14 : 0.10)
        let darkFallback = EdgeChromePalette.effectiveHairlineColor(
            borderAlpha: 0.0,
            borderColor: .clear,
            primaryText: .white,
            isDark: true
        )
        let lightFallback = EdgeChromePalette.effectiveHairlineColor(
            borderAlpha: 0.04,
            borderColor: .clear,
            primaryText: .black,
            isDark: false
        )
        XCTAssertEqual(darkFallback, Color.white.opacity(0.14))
        XCTAssertEqual(lightFallback, Color.black.opacity(0.10))

        let highContrastBorder = Color.blue.opacity(0.20)
        let preserved = EdgeChromePalette.effectiveHairlineColor(
            borderAlpha: 0.20,
            borderColor: highContrastBorder,
            primaryText: .white,
            isDark: true
        )
        XCTAssertEqual(preserved, highContrastBorder)
    }

    // MARK: - 3. CLI Flags Parsing (--surface-style & --focus-hover-id)

    func testLaunchArgumentsParsesV4SurfaceStyleAndFocusHoverID() {
        let args = [
            "EdgeDeck",
            "--snapshot-drawer",
            "--edge=right",
            "--skin=obsidian-hairline",
            "--surface-style=hairline",
            "--focus-hover-id=mac-task-manager",
            "--snapshot-output=/tmp/v4-out.png",
        ]
        XCTAssertEqual(EdgeDeckLaunchArguments.requestedSurfaceStyle(args), .hairline)
        XCTAssertEqual(EdgeDeckLaunchArguments.requestedFocusHoverID(args), "mac-task-manager")
        XCTAssertEqual(EdgeDeckLaunchArguments.requestedSurfaceStyle(["EdgeDeck", "--surface-style=cards"]), .cards)
        XCTAssertNil(EdgeDeckLaunchArguments.requestedSurfaceStyle(["EdgeDeck", "--surface-style=invalid"]))
        XCTAssertNil(EdgeDeckLaunchArguments.requestedFocusHoverID(["EdgeDeck"]))
    }

    // MARK: - 4. Python Env Hardening, Legacy Pycache Migration & Planted .pyc PendingReTrust Gate

    func testPythonExecutionHardeningAndPycPendingReTrustGate() async throws {
        let extsDir = tempDir.appendingPathComponent("Extensions", isDirectory: true)
        let extRoot = extsDir.appendingPathComponent("py-guard-demo", isDirectory: true)
        let actionsDir = extRoot.appendingPathComponent("actions", isDirectory: true)
        let pycacheDir = actionsDir.appendingPathComponent("__pycache__", isDirectory: true)
        try FileManager.default.createDirectory(at: pycacheDir, withIntermediateDirectories: true)

        // Seed legacy stale .pyc prior to v0.4.0 migration
        let legacyPyc = pycacheDir.appendingPathComponent("helper.cpython-311.pyc")
        try Data([0x00, 0x01, 0x02]).write(to: legacyPyc)

        let helperURL = actionsDir.appendingPathComponent("helper.py")
        try "VALUE = 42\n".write(to: helperURL, atomically: true, encoding: .utf8)

        let scriptURL = actionsDir.appendingPathComponent("run.py")
        let scriptBody = """
        #!/usr/bin/env python3
        import json, os, sys
        import helper
        print(json.dumps({
            "ok": True,
            "val": helper.VALUE,
            "dont_write": os.environ.get("PYTHONDONTWRITEBYTECODE"),
            "no_user_site": os.environ.get("PYTHONNOUSERSITE"),
            "data_dir": os.environ.get("EDGEDECK_WIDGET_DATA_DIR"),
            "cache_dir": os.environ.get("EDGEDECK_WIDGET_CACHE_DIR"),
        }))
        """
        try scriptBody.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        let manifestJSON = """
        {
          "id": "py-guard-demo",
          "name": "PyGuard Demo",
          "version": "1.0.0",
          "subtitle": "Bytecode gate test",
          "icon": "shield",
          "order": 10,
          "statusAction": "status",
          "actions": [
            {
              "id": "status",
              "title": "Status",
              "path": "actions/run.py",
              "args": [],
              "readOnly": true,
              "timeoutSeconds": 10
            }
          ]
        }
        """
        try manifestJSON.write(to: extRoot.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)

        let catalog = EdgeExtensionCatalog(directoryURL: extsDir)
        let trustStore = EdgeExtensionTrustStore(fileURL: tempDir.appendingPathComponent("trust.json"))
        let configStore = EdgeExtensionConfigStore(directoryURL: tempDir.appendingPathComponent("Configs", isDirectory: true))
        let manager = EdgeExtensionManager(
            catalog: catalog,
            trustStore: trustStore,
            configStore: configStore,
            userDefaults: defaults
        )

        // Direct python3 executable arg hardening prepends -B
        XCTAssertEqual(
            EdgeExtensionManager.resolvedProcessArguments(
                executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
                rawArguments: ["script.py"]
            ),
            ["-B", "script.py"]
        )

        // First startup runs one-time migration and purges stale legacy __pycache__/*.pyc
        manager.start(autoRefresh: false, useInternalWatcher: false)
        XCTAssertTrue(defaults.bool(forKey: EdgeExtensionManager.legacyPycacheMigrationKey))
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacyPyc.path))

        // Trust & invoke: runs cleanly, injects env vars, writes ZERO new __pycache__/.pyc
        manager.trust("py-guard-demo")
        let result = try await manager.invoke(extensionID: "py-guard-demo", actionID: "status")
        let dict = try XCTUnwrap(result as? [String: Any])
        XCTAssertEqual(dict["dont_write"] as? String, "1")
        XCTAssertEqual(dict["no_user_site"] as? String, "1")
        XCTAssertTrue((dict["data_dir"] as? String)?.hasSuffix("/WidgetData/py-guard-demo") == true)
        XCTAssertTrue((dict["cache_dir"] as? String)?.hasSuffix("/Widgets/py-guard-demo") == true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: pycacheDir.path))

        // Plant a malicious .pyc AFTER trust -> MUST trip PendingReTrust and block invoke!
        try FileManager.default.createDirectory(at: pycacheDir, withIntermediateDirectories: true)
        let plantedPyc = pycacheDir.appendingPathComponent("helper.cpython-311.pyc")
        try Data([0xDE, 0xAD, 0xBE, 0xEF]).write(to: plantedPyc)

        manager.reload()
        let reloaded = try XCTUnwrap(manager.item(for: "py-guard-demo"))
        if case .pendingReTrust = reloaded.trustStatus {
            // expected
        } else {
            XCTFail("Expected .pendingReTrust after planting .pyc, got \(reloaded.trustStatus)")
        }

        do {
            _ = try await manager.invoke(extensionID: "py-guard-demo", actionID: "status")
            XCTFail("Expected invoke to fail with pendingReTrust")
        } catch let error as EdgeExtensionError {
            guard case .pendingReTrust = error else {
                return XCTFail("Unexpected EdgeExtensionError: \(error)")
            }
        }

        // Explicit user retrust purges planted .pyc and restores trusted state
        manager.retrust("py-guard-demo")
        XCTAssertFalse(FileManager.default.fileExists(atPath: plantedPyc.path))
        XCTAssertEqual(manager.item(for: "py-guard-demo")?.trustStatus, .trusted)
    }

    // MARK: - 5. bgAnomalyThresholdMB = 800 Non-Clobbering on Mount

    func testBgAnomalyThreshold800NotClobberedOnConfigFormMount() {
        let configDir = tempDir.appendingPathComponent("ExtensionConfigs", isDirectory: true)
        let configStore = EdgeExtensionConfigStore(directoryURL: configDir)
        let field = EdgeExtensionConfigField(
            key: "bgAnomalyThresholdMB",
            type: .number,
            title: "后台异常内存红线 (MB)",
            defaultValue: .number(800),
            min: 256,
            max: 4096,
            step: 32
        )

        var saveCalled = false
        let form = EdgeConfigSchemaFormView(
            extensionID: "mac-task-manager",
            schema: [field],
            configStore: configStore,
            onConfigSaved: { _ in saveCalled = true }
        )

        // Mount into an offscreen NSHostingView & force layout pass (reproduces AppKit NSSlider mount behavior)
        let host = NSHostingView(rootView: form.frame(width: 420, height: 220))
        host.frame = NSRect(x: 0, y: 0, width: 420, height: 220)
        host.layoutSubtreeIfNeeded()

        XCTAssertFalse(saveCalled, "Mounting EdgeConfigSchemaFormView must never trigger disk persistence")
        let loaded = configStore.load(for: "mac-task-manager", schema: [field])
        XCTAssertEqual(loaded["bgAnomalyThresholdMB"]?.numberValue, 800)
        let configFile = configDir.appendingPathComponent("mac-task-manager.json")
        XCTAssertFalse(FileManager.default.fileExists(atPath: configFile.path))
    }

    // MARK: - 6. Drag-Drop Highlight Lifecycle Clears Cleanly

    func testDrawerControllerDropHighlightLifecycle() {
        let configDir = tempDir.appendingPathComponent("PinnedDock", isDirectory: true)
        let pinnedStore = EdgePinnedDockStore(fileURL: configDir.appendingPathComponent("pinned.json"))
        let screenshotStore = EdgeScreenshotShelfStore(paths: EdgeAppPaths(baseURL: tempDir, homeDirectoryURL: tempDir))
        let controller = EdgeDrawerController(
            side: .left,
            pinnedStore: pinnedStore,
            screenshotStore: screenshotStore
        )
        let prefs = EdgeDeckPreferences(defaults: defaults)
        prefs.setSideEnabled(.left, enabled: true)
        prefs.setSideRole(.left, role: .workspaceDock)
        let extManager = EdgeExtensionManager(
            catalog: EdgeExtensionCatalog(directoryURL: tempDir.appendingPathComponent("Extensions", isDirectory: true)),
            trustStore: EdgeExtensionTrustStore(fileURL: tempDir.appendingPathComponent("trust.json")),
            configStore: EdgeExtensionConfigStore(directoryURL: tempDir.appendingPathComponent("ExtensionConfigs", isDirectory: true)),
            userDefaults: defaults
        )

        XCTAssertFalse(controller.isDropTargeted)
        controller.showForDragDrop(
            preferences: prefs,
            extensionManager: extManager,
            pinnedStore: pinnedStore,
            onOpenSearch: {},
            onOpenWorkbench: { _ in }
        )
        XCTAssertTrue(controller.isDropTargeted)

        controller.clearDragDropHighlight()
        XCTAssertFalse(controller.isDropTargeted)

        controller.showForDragDrop(
            preferences: prefs,
            extensionManager: extManager,
            pinnedStore: pinnedStore,
            onOpenSearch: {},
            onOpenWorkbench: { _ in }
        )
        XCTAssertTrue(controller.isDropTargeted)
        controller.hide()
        XCTAssertFalse(controller.isDropTargeted)
    }

    // MARK: - 7. Active Session Badge Requires Trusted Extension

    func testActiveSessionBadgeRequiresTrustedExtension() async throws {
        let fm = FileManager.default
        let extRoot = tempDir.appendingPathComponent("Extensions", isDirectory: true)
        let mockDir = extRoot.appendingPathComponent("mock-radar", isDirectory: true)
        try fm.createDirectory(at: mockDir, withIntermediateDirectories: true)

        let manifestJSON = #"""
        {
          "id": "mock-radar",
          "name": "Mock Sessions Radar",
          "version": "1.0.0",
          "subtitle": "Mock session badge test",
          "icon": "waveform.path.ecg",
          "order": 10,
          "statusAction": "status",
          "actions": [
            {
              "id": "status",
              "title": "Status",
              "path": "radar.sh",
              "args": [],
              "readOnly": true,
              "timeoutSeconds": 10
            }
          ]
        }
        """#
        try Data(manifestJSON.utf8).write(to: mockDir.appendingPathComponent("manifest.json"))

        let script = #"""
        #!/bin/sh
        cat <<'JSON'
        {
          "badge": "6 活跃",
          "tone": "ok",
          "appBadges": [
            {
              "appKey": "antigravity",
              "bundleIDs": ["com.google.antigravity"],
              "appNames": ["Antigravity"],
              "activeSessions": 4
            },
            {
              "appKey": "codex",
              "appNames": ["Codex", "codex"],
              "activeSessions": 2
            }
          ]
        }
        JSON
        """#
        let scriptURL = mockDir.appendingPathComponent("radar.sh")
        try Data(script.utf8).write(to: scriptURL)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        let cliBin = tempDir.appendingPathComponent("codex")
        try Data("#!/bin/sh\necho codex\n".utf8).write(to: cliBin)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cliBin.path)

        let pinnedStore = EdgePinnedDockStore(
            fileURL: tempDir.appendingPathComponent("pinned.json"),
            linksDirectoryURL: tempDir.appendingPathComponent("PinnedLinks", isDirectory: true)
        )
        let antigravityItem = EdgePinnedItem(
            kind: .application,
            title: "Antigravity",
            target: "/Applications/Antigravity.app",
            side: .left
        )
        let codexItem = try XCTUnwrap(
            pinnedStore.pinCLIAgent(title: "Codex CLI", executablePath: cliBin.path, side: .left)
        )
        let safariItem = EdgePinnedItem(
            kind: .application,
            title: "Safari",
            target: "/Applications/Safari.app",
            side: .left
        )

        let trustStore = EdgeExtensionTrustStore(fileURL: tempDir.appendingPathComponent("trust.json"))
        let extManager = EdgeExtensionManager(
            catalog: EdgeExtensionCatalog(directoryURL: extRoot),
            trustStore: trustStore,
            configStore: EdgeExtensionConfigStore(directoryURL: tempDir.appendingPathComponent("Configs", isDirectory: true)),
            userDefaults: defaults
        )
        extManager.reload()
        XCTAssertEqual(extManager.loadErrors, [])

        // Untrusted extension cannot inject session badges even if refreshed
        await extManager.refreshCard(extensionID: "mock-radar")
        XCTAssertNil(extManager.activeSessionBadge(for: antigravityItem))
        XCTAssertNil(extManager.activeSessionBadge(for: codexItem))

        // After trusting & refreshing, matching app and CLI badges resolve cleanly
        extManager.trust("mock-radar")
        await extManager.refreshCard(extensionID: "mock-radar")

        XCTAssertEqual(extManager.activeSessionBadge(for: antigravityItem)?.activeSessions, 4)
        XCTAssertEqual(extManager.activeSessionBadge(for: codexItem)?.activeSessions, 2)
        XCTAssertNil(extManager.activeSessionBadge(for: safariItem))
    }

    func testTrustBatchIsIdempotent() throws {
        let fm = FileManager.default
        let extRoot = tempDir.appendingPathComponent("BatchExt", isDirectory: true)
        for id in ["batch-a", "batch-b"] {
            let dir = extRoot.appendingPathComponent(id, isDirectory: true)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let manifest = #"{"id":"\#(id)","name":"\#(id)","version":"1.0.0","subtitle":"s","icon":"bolt","order":1,"statusAction":"status","actions":[{"id":"status","title":"Status","path":"run.sh","args":[],"readOnly":true,"timeoutSeconds":5}]}"#
            try Data(manifest.utf8).write(to: dir.appendingPathComponent("manifest.json"))
            let sh = dir.appendingPathComponent("run.sh")
            try Data("#!/bin/sh\necho '{}'\n".utf8).write(to: sh)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sh.path)
        }
        let trustURL = tempDir.appendingPathComponent("batch-trust.json")
        let manager = EdgeExtensionManager(
            catalog: EdgeExtensionCatalog(directoryURL: extRoot),
            trustStore: EdgeExtensionTrustStore(fileURL: trustURL),
            configStore: EdgeExtensionConfigStore(directoryURL: tempDir.appendingPathComponent("BatchCfg", isDirectory: true)),
            userDefaults: defaults
        )
        manager.reload()
        XCTAssertEqual(manager.pendingTrustItems.count, 2)

        let ids = ["batch-a", "batch-b", "batch-a"]
        XCTAssertEqual(manager.trustBatch(ids), 2)
        let snapshot = try Data(contentsOf: trustURL)
        XCTAssertTrue(manager.pendingTrustItems.isEmpty)

        XCTAssertEqual(manager.trustBatch(ids), 0)
        XCTAssertEqual(manager.trustBatch(ids), 0)
        XCTAssertTrue(manager.pendingTrustItems.isEmpty)
        XCTAssertEqual(manager.items.count, 2)
        XCTAssertTrue(manager.items.allSatisfy { $0.trustStatus == .trusted })
        XCTAssertEqual(Set(manager.items.map(\.id)).count, 2)
        // Trust file remains valid JSON and unchanged by redundant batches.
        XCTAssertEqual(try Data(contentsOf: trustURL), snapshot)
        XCTAssertNotNil(try? JSONSerialization.jsonObject(with: snapshot))
    }
}
