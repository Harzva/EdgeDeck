import AppKit
@testable import EdgeDeck
import EdgeDeckCore
import Foundation
import XCTest

final class EdgeV3IntegrationTests: XCTestCase {
    private var tempRoot: URL!
    private var suiteName: String!
    private var isolatedDefaults: UserDefaults!

    override func setUpWithError() throws {
        try super.setUpWithError()
        suiteName = "io.edgedeck.v3.integration.\(UUID().uuidString)"
        isolatedDefaults = UserDefaults(suiteName: suiteName)!
        isolatedDefaults.removePersistentDomain(forName: suiteName)
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("edgedeck-v3-int-\(UUID().uuidString)", isDirectory: true)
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
    func testSkinStoreToEdgeChromePaletteResolutionAcrossAll11PresetsAndCustomSkin() throws {
        let paths = EdgeAppPaths(baseURL: tempRoot)
        let prefs = EdgeDeckPreferences(defaults: isolatedDefaults)
        let store = EdgeSkinStore(paths: paths, preferences: prefs)

        let expectedBaseCount = EdgeSkinPresets.all.count + store.bundledSkins.count
        XCTAssertEqual(store.skins.count, expectedBaseCount)
        XCTAssertEqual(store.activeSkinID, EdgeSkinPresets.obsidian.id)

        for preset in EdgeSkinPresets.all {
            store.selectSkin(id: preset.id)
            XCTAssertEqual(prefs.activeSkinID, preset.id)
            let tokens = EdgeChromePalette.tokens(for: store.activeSkin)
            XCTAssertEqual(tokens.skinID, preset.id)
            XCTAssertEqual(tokens.isDark, preset.isDark)
            XCTAssertEqual(tokens.materialStyle, preset.material.style)
            XCTAssertEqual(tokens.baseTintOpacity, preset.material.baseTintOpacity, accuracy: 0.001)
            XCTAssertEqual(tokens.liquid, preset.liquid)
        }

        let custom = EdgeSkinDefinition(
            id: "aurora-slate",
            name: "极光青岩",
            subtitle: "自定义测试皮肤",
            author: "QA",
            isDark: true,
            palette: EdgeSkinPalette(
                baseHex: "#0B111C",
                surfaceHex: "#131C2E",
                elevatedHex: "#1B2840",
                accentHex: "#38BDF8",
                accentSecondaryHex: "#818CF8",
                primaryTextHex: "#F0F6FC",
                secondaryTextHex: "#94A3B8"
            ),
            material: EdgeSkinMaterial(style: .sidebar, baseTintOpacity: 0.90, rimOpacity: 0.22, hairlineOpacity: 0.12),
            liquid: EdgeSkinLiquid(bulgeIntensity: 1.15, bulgeSpread: 1.05, glowOpacity: 0.45),
            isBuiltIn: false
        )
        let saved = try store.saveCustomSkin(custom)
        store.selectSkin(id: saved.id)
        XCTAssertEqual(store.skins.count, expectedBaseCount + 1)
        XCTAssertEqual(store.activeSkin.id, "aurora-slate")
        let customTokens = EdgeChromePalette.tokens(for: store.activeSkin)
        XCTAssertEqual(customTokens.skinID, "aurora-slate")
        XCTAssertEqual(customTokens.material, .sidebar)

        store.resetToDefaultSkin()
        XCTAssertEqual(store.activeSkinID, EdgeSkinPresets.obsidian.id)
        XCTAssertEqual(prefs.activeSkinID, EdgeSkinPresets.obsidian.id)
    }

    @MainActor
    func testQuickSearchIncludesResetToDefaultSkinAll11SkinsAndV3Commands() {
        var customSkin = EdgeSkinPresets.cyberNeon
        customSkin.id = "midnight-coral"
        customSkin.name = "珊瑚午夜"
        customSkin.isBuiltIn = false

        let items = EdgeQuickSearchEngine.buildItems(
            dockSide: .right,
            isPinned: false,
            isDrawerVisible: false,
            extensionItems: [],
            pinnedItems: [],
            appearanceMode: .obsidian,
            skins: EdgeSkinPresets.all + [customSkin],
            activeSkinID: "obsidian",
            venomEdgeEnabled: true
        )

        let resetResults = EdgeQuickSearchEngine.filter(items, query: "Reset to Default Skin", category: .all)
        XCTAssertEqual(resetResults.first?.action, .resetToDefaultSkin)

        let cyberResults = EdgeQuickSearchEngine.filter(items, query: "cyber-neon", category: .all)
        XCTAssertEqual(cyberResults.first?.action, .selectSkin(skinID: "cyber-neon"))

        let customResults = EdgeQuickSearchEngine.filter(items, query: "珊瑚午夜", category: .all)
        XCTAssertEqual(customResults.first?.action, .selectSkin(skinID: "midnight-coral"))

        for skin in EdgeSkinPresets.all {
            XCTAssertTrue(
                items.contains(where: { $0.id == "action.skin.\(skin.id)" }),
                "Missing Quick Search command for built-in skin \(skin.id)"
            )
        }

        XCTAssertEqual(EdgeQuickSearchEngine.filter(items, query: "打开插件市场", category: .all).first?.action, .openPluginMarketplace)
        XCTAssertEqual(EdgeQuickSearchEngine.filter(items, query: "打开皮肤市场", category: .all).first?.action, .openSkinMarketplace)
        XCTAssertEqual(EdgeQuickSearchEngine.filter(items, query: "让 Agent 创造小组件", category: .all).first?.action, .openAgentCreator)
        XCTAssertEqual(EdgeQuickSearchEngine.filter(items, query: "切换毒液边缘液态交互", category: .all).first?.action, .toggleVenomEdge)
        XCTAssertEqual(EdgeQuickSearchEngine.filter(items, query: "左侧截图暂存架", category: .all).first?.action, .openScreenshotShelf)

        var dispatched: [String] = []
        let handlers = EdgeQuickSearchActionHandlers(
            selectSkin: { dispatched.append("skin:\($0)") },
            resetToDefaultSkin: { dispatched.append("resetSkin") },
            openPluginMarketplace: { dispatched.append("market") },
            openSkinMarketplace: { dispatched.append("skins") },
            openAgentCreator: { dispatched.append("agent") },
            toggleVenomEdge: { dispatched.append("venom") },
            openScreenshotShelf: { dispatched.append("screenshots") }
        )
        let v3Actions: [EdgeSearchAction] = [
            .selectSkin(skinID: "cyber-neon"),
            .resetToDefaultSkin,
            .openPluginMarketplace,
            .openSkinMarketplace,
            .openAgentCreator,
            .toggleVenomEdge,
            .openScreenshotShelf,
        ]
        for action in v3Actions {
            EdgeQuickSearchEngine.execute(action, handlers: handlers)
        }
        XCTAssertEqual(dispatched, ["skin:cyber-neon", "resetSkin", "market", "skins", "agent", "venom", "screenshots"])
    }

    @MainActor
    func testVenomOverlayControllerDisableTeardownAndZeroResidueSettle() throws {
        @MainActor final class FlagBox {
            var reduceMotion = false
            var tendederoRunning = false
        }
        let flags = FlagBox()
        let visibleFrame = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let controller = EdgeVenomOverlayController(
            side: .right,
            skin: EdgeSkinPresets.cyberNeon,
            isEnabled: true,
            reduceMotionProvider: { flags.reduceMotion },
            tendederoRunningProvider: { flags.tendederoRunning }
        )
        defer { controller.tearDown() }

        XCTAssertFalse(controller.isOverlayVisible)
        XCTAssertFalse(controller.isAnimating)
        XCTAssertFalse(controller.hasAllocatedPanel)

        controller.updatePointer(screenPoint: CGPoint(x: 1439, y: 450), isInside: true)
        XCTAssertTrue(controller.hasAllocatedPanel)
        XCTAssertTrue(controller.isAnimating)

        controller.setEnabled(false)
        XCTAssertFalse(controller.hasAllocatedPanel)
        XCTAssertFalse(controller.isOverlayVisible)
        XCTAssertFalse(controller.isAnimating)
        XCTAssertTrue(controller.springState.isSettled)

        controller.setEnabled(true)
        controller.updatePointer(screenPoint: CGPoint(x: 1439, y: 450), isInside: true)
        controller.stepForTesting(dt: 1.0 / 60.0, mouseLocation: CGPoint(x: 1439, y: 450), visibleFrame: visibleFrame)
        XCTAssertGreaterThan(controller.springState.amplitude, 0)

        controller.pointerExited()
        for _ in 0..<180 {
            controller.stepForTesting(dt: 1.0 / 60.0, mouseLocation: CGPoint(x: 700, y: 450), visibleFrame: visibleFrame)
            if controller.springState.isSettled { break }
        }
        XCTAssertTrue(controller.springState.isSettled)
        XCTAssertFalse(controller.isOverlayVisible)
        XCTAssertFalse(controller.isAnimating)

        // Reduce Motion tears down immediately
        flags.reduceMotion = true
        controller.updatePointer(screenPoint: CGPoint(x: 1439, y: 450), isInside: true)
        XCTAssertFalse(controller.hasAllocatedPanel)
        XCTAssertFalse(controller.isAnimating)

        // Top edge suppressed when Tendedero is running
        flags.reduceMotion = false
        flags.tendederoRunning = true
        let topController = EdgeVenomOverlayController(
            side: .top,
            skin: EdgeSkinPresets.obsidian,
            isEnabled: true,
            reduceMotionProvider: { flags.reduceMotion },
            tendederoRunningProvider: { flags.tendederoRunning }
        )
        defer { topController.tearDown() }
        topController.updatePointer(screenPoint: CGPoint(x: 720, y: 899), isInside: true)
        XCTAssertFalse(topController.hasAllocatedPanel)
        XCTAssertFalse(topController.isAnimating)

        // Deterministic Retina PNG snapshot works cleanly
        let snapURL = tempRoot.appendingPathComponent("venom-test.png")
        try EdgeVenomOverlayController.renderSnapshot(
            side: .right,
            skin: EdgeSkinPresets.cyberNeon,
            outputURL: snapURL
        )
        let attrs = try FileManager.default.attributesOfItem(atPath: snapURL.path)
        XCTAssertGreaterThan((attrs[.size] as? Int) ?? 0, 1024)
    }

    @MainActor
    func testExtensionManagerInjectsConfigAndHostPIDAndEnforcesPendingReTrustGate() async throws {
        let paths = EdgeAppPaths(baseURL: tempRoot)
        try paths.ensureCoreDirectories()
        let extID = "env-config-probe"
        let extDir = paths.extensionDirectory(for: extID)
        let actionsDir = extDir.appendingPathComponent("actions", isDirectory: true)
        let panelDir = extDir.appendingPathComponent("panel", isDirectory: true)
        try FileManager.default.createDirectory(at: actionsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: panelDir, withIntermediateDirectories: true)

        let manifestJSON = """
        {
          "schemaVersion": 2,
          "id": "\(extID)",
          "name": "Config Probe",
          "version": "1.0.0",
          "entry": "panel/index.html",
          "statusAction": "probe",
          "hasWorkbench": true,
          "actions": [
            { "id": "probe", "title": "Probe", "path": "actions/probe.py", "readOnly": true, "timeoutSeconds": 8 }
          ],
          "configSchema": [
            { "key": "intervalMinutes", "type": "number", "title": "Interval", "defaultValue": 30, "min": 5, "max": 120, "step": 5 },
            { "key": "label", "type": "string", "title": "Label", "defaultValue": "default-label", "maxLength": 64 }
          ]
        }
        """
        try manifestJSON.write(to: extDir.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)

        let scriptURL = actionsDir.appendingPathComponent("probe.py")
        let scriptBody = """
        #!/usr/bin/env python3
        import json, os
        print(json.dumps({
          "configPath": os.environ.get("EDGEDECK_EXT_CONFIG_PATH", ""),
          "configJSON": os.environ.get("EDGEDECK_EXT_CONFIG_JSON", ""),
          "hostPID": os.environ.get("EDGEDECK_HOST_PID", "")
        }))
        """
        try scriptBody.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
        try "<html><body>ok</body></html>".write(to: panelDir.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)

        let configStore = EdgeExtensionConfigStore(directoryURL: paths.extensionConfigsDirectory)
        let manager = EdgeExtensionManager(
            catalog: EdgeExtensionCatalog(directoryURL: paths.extensionsDirectory),
            trustStore: EdgeExtensionTrustStore(fileURL: paths.extensionTrustFileURL),
            configStore: configStore
        )
        manager.reload()
        XCTAssertEqual(manager.item(for: extID)?.trustStatus, .untrusted)

        let descriptor = try XCTUnwrap(manager.catalog.descriptor(for: extID))
        try configStore.save(["intervalMinutes": .number(45), "label": .string("tuned")], for: descriptor)
        manager.trust(extID)
        XCTAssertEqual(manager.item(for: extID)?.trustStatus, .trusted)

        let raw = try await manager.invoke(extensionID: extID, actionID: "probe")
        let dict = try XCTUnwrap(raw as? [String: Any])
        XCTAssertEqual(dict["hostPID"] as? String, String(ProcessInfo.processInfo.processIdentifier))
        XCTAssertEqual(dict["configPath"] as? String, paths.extensionConfigFileURL(for: extID).path)
        let injectedJSON = try XCTUnwrap(dict["configJSON"] as? String)
        XCTAssertTrue(injectedJSON.contains("45"))
        XCTAssertTrue(injectedJSON.contains("tuned"))

        // Bridge exposes getConfig() and runAction() while pinned WebView stays zero-script
        let bridgeSource = EdgeWorkbenchBridgeScript.makeUserScriptSource(for: descriptor, configJSON: injectedJSON)
        XCTAssertTrue(bridgeSource.contains("getConfig()"))
        XCTAssertTrue(bridgeSource.contains("runAction(action, params = {})"))
        XCTAssertTrue(EdgePinnedWebWorkbenchView.makeWebViewConfiguration().userContentController.userScripts.isEmpty)

        // Editing config preserves trust
        try configStore.save(["intervalMinutes": .number(60), "label": .string("tuned-2")], for: descriptor)
        manager.reload()
        XCTAssertEqual(manager.item(for: extID)?.trustStatus, .trusted)

        // Mutating 1 byte of script triggers PendingReTrust and blocks execution
        try (scriptBody + "\n# changed\n").write(to: scriptURL, atomically: true, encoding: .utf8)
        manager.reload()
        if case .pendingReTrust = manager.item(for: extID)?.trustStatus {
            // expected
        } else {
            XCTFail("Expected pendingReTrust after modifying script byte, got \(String(describing: manager.item(for: extID)?.trustStatus))")
        }
        XCTAssertEqual(manager.item(for: extID)?.isTrusted, false)

        do {
            _ = try await manager.invoke(extensionID: extID, actionID: "probe")
            XCTFail("Expected invoke to fail with pendingReTrust")
        } catch let error as EdgeExtensionError {
            XCTAssertEqual(error, .pendingReTrust(extID))
        }
    }

    @MainActor
    func testOpenWebInExternalBrowserDefaultsTrueAndV3LaunchArgsAndReloadURL() {
        let prefs = EdgeDeckPreferences(defaults: isolatedDefaults)
        XCTAssertTrue(prefs.openWebInExternalBrowserByDefault)

        prefs.openWebInExternalBrowserByDefault = false
        let reloaded = EdgeDeckPreferences(defaults: isolatedDefaults)
        XCTAssertFalse(reloaded.openWebInExternalBrowserByDefault)

        XCTAssertEqual(EdgeDeckURLRoute.parse(URL(string: "edgedeck://reload")!), .reloadAll)

        let v3Flags = [
            "--snapshot-venom",
            "--snapshot-screenshots",
            "--snapshot-market",
            "--snapshot-skins",
            "--snapshot-agent",
        ]
        for flag in v3Flags {
            XCTAssertTrue(EdgeDeckLaunchArguments.isSnapshotMode(["EdgeDeck", flag]))
        }
        XCTAssertEqual(
            EdgeDeckLaunchArguments.requestedSkinID(["EdgeDeck", "--snapshot-drawer", "--skin=cyber-neon"]),
            "cyber-neon"
        )
        XCTAssertEqual(
            EdgeDeckLaunchArguments.requestedAppearance(["EdgeDeck", "--snapshot-drawer", "--skin=cyber-neon"])?.name,
            .darkAqua
        )
        XCTAssertEqual(
            EdgeDeckLaunchArguments.requestedAppearance(["EdgeDeck", "--snapshot-drawer", "--skin=glacier-aurora"])?.name,
            .aqua
        )
    }
}
