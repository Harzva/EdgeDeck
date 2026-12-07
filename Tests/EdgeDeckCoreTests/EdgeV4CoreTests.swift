import XCTest
@testable import EdgeDeckCore

final class EdgeV4CoreTests: XCTestCase {

    // MARK: - 1. Monotonic Prefix Latch Focus State Machine & Two-Partition Ordering

    func testFocusStateMachineMonotonicPrefixLatchDownwardAndUpward() {
        let ordered = ["w0", "w1", "w2", "w3"]
        let prefs: [String: EdgeWidgetFocusItemPreference] = [
            "w0": EdgeWidgetFocusItemPreference(id: "w0", isPinned: false, expandPolicy: .hover, sortOrder: 0),
            "w1": EdgeWidgetFocusItemPreference(id: "w1", isPinned: false, expandPolicy: .hover, sortOrder: 1),
            "w2": EdgeWidgetFocusItemPreference(id: "w2", isPinned: false, expandPolicy: .hover, sortOrder: 2),
            "w3": EdgeWidgetFocusItemPreference(id: "w3", isPinned: false, expandPolicy: .hover, sortOrder: 3),
        ]

        var sm = EdgeWidgetFocusStateMachine(orderedIDs: ordered)
        XCTAssertFalse(sm.isExpanded(id: "w0", preference: prefs["w0"]!))

        // 1) Initial hover schedules 125ms dwell; fast sweep cancels without expanding
        let fastEnter = sm.pointerEnteredWidget(id: "w0", orderedIDs: ordered, preferences: prefs)
        guard case let .scheduleHoverDwell(fastID, fastGen, fastDelay) = fastEnter else {
            return XCTFail("Expected initial dwell schedule, got \(fastEnter)")
        }
        XCTAssertEqual(fastID, "w0")
        XCTAssertEqual(fastDelay, EdgeWidgetFocusStateMachine.initialHoverDwellMs)
        XCTAssertEqual(sm.pointerExitedWidget(id: "w0"), .cancelTimers)
        XCTAssertFalse(sm.hoverDwellFired(id: "w0", generation: fastGen, orderedIDs: ordered, preferences: prefs))
        XCTAssertNil(sm.activeHoverID)

        // 2) Dwell completes on w0 -> expanded
        guard case let .scheduleHoverDwell(_, gen0, delay0) = sm.pointerEnteredWidget(
            id: "w0", orderedIDs: ordered, preferences: prefs
        ) else {
            return XCTFail("Expected dwell for w0")
        }
        XCTAssertEqual(delay0, 125)
        XCTAssertTrue(sm.hoverDwellFired(id: "w0", generation: gen0, orderedIDs: ordered, preferences: prefs))
        XCTAssertEqual(sm.activeHoverID, "w0")
        XCTAssertTrue(sm.latchedAboveIDs.isEmpty)
        XCTAssertTrue(sm.isExpanded(id: "w0", preference: prefs["w0"]!))

        // 3) Move downward w0 -> w1: switch dwell 80ms, w0 latches above (Δy == 0pt for w1)
        guard case let .scheduleHoverDwell(_, gen1, delay1) = sm.pointerEnteredWidget(
            id: "w1", orderedIDs: ordered, preferences: prefs
        ) else {
            return XCTFail("Expected switch dwell for w1")
        }
        XCTAssertEqual(delay1, EdgeWidgetFocusStateMachine.switchHoverDwellMs)
        XCTAssertTrue(sm.hoverDwellFired(id: "w1", generation: gen1, orderedIDs: ordered, preferences: prefs))
        XCTAssertEqual(sm.activeHoverID, "w1")
        XCTAssertEqual(sm.latchedAboveIDs, ["w0"])
        XCTAssertTrue(sm.isExpanded(id: "w0", preference: prefs["w0"]!))
        XCTAssertTrue(sm.isExpanded(id: "w1", preference: prefs["w1"]!))

        // 4) Move downward w1 -> w2: both w0 and w1 latched above
        guard case let .scheduleHoverDwell(_, gen2, delay2) = sm.pointerEnteredWidget(
            id: "w2", orderedIDs: ordered, preferences: prefs
        ) else {
            return XCTFail("Expected switch dwell for w2")
        }
        XCTAssertEqual(delay2, 80)
        XCTAssertTrue(sm.hoverDwellFired(id: "w2", generation: gen2, orderedIDs: ordered, preferences: prefs))
        XCTAssertEqual(sm.activeHoverID, "w2")
        XCTAssertEqual(sm.latchedAboveIDs, ["w0", "w1"])

        // 5) Move upward w2 -> w1: w2 collapses, w0 stays latched above (Δy == 0pt for w1)
        guard case let .scheduleHoverDwell(_, genUp1, _) = sm.pointerEnteredWidget(
            id: "w1", orderedIDs: ordered, preferences: prefs
        ) else {
            return XCTFail("Expected upward switch dwell for w1")
        }
        XCTAssertTrue(sm.hoverDwellFired(id: "w1", generation: genUp1, orderedIDs: ordered, preferences: prefs))
        XCTAssertEqual(sm.activeHoverID, "w1")
        XCTAssertEqual(sm.latchedAboveIDs, ["w0"])
        XCTAssertFalse(sm.isExpanded(id: "w2", preference: prefs["w2"]!))

        // 6) Move downward to w3, then jump upward to w0 -> collapses w1, w2, w3
        guard case let .scheduleHoverDwell(_, gen3, _) = sm.pointerEnteredWidget(
            id: "w3", orderedIDs: ordered, preferences: prefs
        ) else { return XCTFail() }
        XCTAssertTrue(sm.hoverDwellFired(id: "w3", generation: gen3, orderedIDs: ordered, preferences: prefs))
        XCTAssertEqual(sm.latchedAboveIDs, ["w0", "w1"])

        // Offscreen unlatch of w0 silently removes only w0
        XCTAssertTrue(sm.unlatchOffscreenAbove(id: "w0"))
        XCTAssertFalse(sm.unlatchOffscreenAbove(id: "w0"))
        XCTAssertEqual(sm.latchedAboveIDs, ["w1"])
        XCTAssertEqual(sm.activeHoverID, "w3")

        guard case let .scheduleHoverDwell(_, genTop, _) = sm.pointerEnteredWidget(
            id: "w0", orderedIDs: ordered, preferences: prefs
        ) else { return XCTFail() }
        XCTAssertTrue(sm.hoverDwellFired(id: "w0", generation: genTop, orderedIDs: ordered, preferences: prefs))
        XCTAssertEqual(sm.activeHoverID, "w0")
        XCTAssertTrue(sm.latchedAboveIDs.isEmpty)
    }

    func testFocusStateMachineExitGracePinnedOpenAndSyncReset() {
        let ordered = ["pulse", "a", "b"]
        let prefs: [String: EdgeWidgetFocusItemPreference] = [
            "pulse": EdgeWidgetFocusItemPreference(id: "pulse", isPinned: true, expandPolicy: .pinnedOpen, sortOrder: 0),
            "a": EdgeWidgetFocusItemPreference(id: "a", isPinned: false, expandPolicy: .hover, sortOrder: 0),
            "b": EdgeWidgetFocusItemPreference(id: "b", isPinned: false, expandPolicy: .hover, sortOrder: 1),
        ]

        var sm = EdgeWidgetFocusStateMachine(orderedIDs: ordered)
        XCTAssertTrue(sm.isExpanded(id: "pulse", preference: prefs["pulse"]!))
        // Entering pinnedOpen when nothing transient is open schedules no timer
        XCTAssertEqual(sm.pointerEnteredWidget(id: "pulse", orderedIDs: ordered, preferences: prefs), .none)

        // Expand a then b
        guard case let .scheduleHoverDwell(_, gA, _) = sm.pointerEnteredWidget(id: "a", orderedIDs: ordered, preferences: prefs) else {
            return XCTFail()
        }
        sm.hoverDwellFired(id: "a", generation: gA, orderedIDs: ordered, preferences: prefs)
        guard case let .scheduleHoverDwell(_, gB, _) = sm.pointerEnteredWidget(id: "b", orderedIDs: ordered, preferences: prefs) else {
            return XCTFail()
        }
        sm.hoverDwellFired(id: "b", generation: gB, orderedIDs: ordered, preferences: prefs)
        XCTAssertEqual(sm.latchedAboveIDs, ["a"])
        XCTAssertEqual(sm.activeHoverID, "b")

        // Pointer exits container -> 200ms exit grace
        guard case let .scheduleExitGrace(exitGen, exitDelay) = sm.pointerExitedContainer() else {
            return XCTFail("Expected exit grace schedule")
        }
        XCTAssertEqual(exitDelay, EdgeWidgetFocusStateMachine.exitGraceMs)

        // Re-entering active row cancels exit grace; stale exitGen is ignored
        XCTAssertEqual(sm.pointerEnteredWidget(id: "b", orderedIDs: ordered, preferences: prefs), .cancelTimers)
        XCTAssertFalse(sm.exitGraceFired(generation: exitGen))
        XCTAssertEqual(sm.activeHoverID, "b")

        // Exit again and let grace fire
        guard case let .scheduleExitGrace(exitGen2, _) = sm.pointerExitedContainer() else {
            return XCTFail()
        }
        XCTAssertTrue(sm.exitGraceFired(generation: exitGen2))
        XCTAssertNil(sm.activeHoverID)
        XCTAssertTrue(sm.latchedAboveIDs.isEmpty)

        // Drawer-hide synchronous reset clears everything immediately
        guard case let .scheduleHoverDwell(_, gA2, _) = sm.pointerEnteredWidget(id: "a", orderedIDs: ordered, preferences: prefs) else {
            return XCTFail()
        }
        sm.hoverDwellFired(id: "a", generation: gA2, orderedIDs: ordered, preferences: prefs)
        XCTAssertEqual(sm.resetImmediately(), .cancelTimers)
        XCTAssertNil(sm.activeHoverID)
        XCTAssertNil(sm.pendingHoverID)
        XCTAssertTrue(sm.latchedAboveIDs.isEmpty)
        XCTAssertTrue(sm.isExpanded(id: "pulse", preference: prefs["pulse"]!))
    }

    func testTwoPartitionOrderingPinToggleAndIntraPartitionReorder() {
        let allIDs = ["systemPulse", "quickCapture", "mac-task-manager", "html-workbench-radar"]
        var prefs: [String: EdgeWidgetFocusItemPreference] = [
            "systemPulse": EdgeWidgetFocusItemPreference(id: "systemPulse", isPinned: true, expandPolicy: .pinnedOpen, sortOrder: 0),
            "quickCapture": EdgeWidgetFocusItemPreference(id: "quickCapture", isPinned: false, expandPolicy: .hover, sortOrder: 0),
            "mac-task-manager": EdgeWidgetFocusItemPreference(id: "mac-task-manager", isPinned: false, expandPolicy: .hover, sortOrder: 1),
            "html-workbench-radar": EdgeWidgetFocusItemPreference(id: "html-workbench-radar", isPinned: false, expandPolicy: .hover, sortOrder: 2),
        ]

        // Pin html-workbench-radar -> joins Pinned partition right after systemPulse
        prefs = EdgeWidgetOrdering.togglePin(id: "html-workbench-radar", allIDs: allIDs, preferences: prefs, defaultOrder: allIDs)
        XCTAssertEqual(
            EdgeWidgetOrdering.orderedIDs(allIDs: allIDs, preferences: prefs, defaultOrder: allIDs),
            ["systemPulse", "html-workbench-radar", "quickCapture", "mac-task-manager"]
        )

        // Move within Pinned partition: html-workbench-radar up -> swaps with systemPulse
        XCTAssertTrue(EdgeWidgetOrdering.canMove(id: "html-workbench-radar", direction: -1, allIDs: allIDs, preferences: prefs))
        XCTAssertFalse(EdgeWidgetOrdering.canMove(id: "html-workbench-radar", direction: 1, allIDs: allIDs, preferences: prefs))
        prefs = EdgeWidgetOrdering.move(id: "html-workbench-radar", direction: -1, allIDs: allIDs, preferences: prefs)
        XCTAssertEqual(
            EdgeWidgetOrdering.orderedIDs(allIDs: allIDs, preferences: prefs, defaultOrder: allIDs),
            ["html-workbench-radar", "systemPulse", "quickCapture", "mac-task-manager"]
        )

        // Strict partition boundary: moving last Pinned down or first Unpinned up is a no-op
        XCTAssertFalse(EdgeWidgetOrdering.canMove(id: "systemPulse", direction: 1, allIDs: allIDs, preferences: prefs))
        XCTAssertFalse(EdgeWidgetOrdering.canMove(id: "quickCapture", direction: -1, allIDs: allIDs, preferences: prefs))
        let beforeBoundary = EdgeWidgetOrdering.orderedIDs(allIDs: allIDs, preferences: prefs, defaultOrder: allIDs)
        prefs = EdgeWidgetOrdering.move(id: "systemPulse", direction: 1, allIDs: allIDs, preferences: prefs)
        prefs = EdgeWidgetOrdering.move(id: "quickCapture", direction: -1, allIDs: allIDs, preferences: prefs)
        XCTAssertEqual(
            EdgeWidgetOrdering.orderedIDs(allIDs: allIDs, preferences: prefs, defaultOrder: allIDs),
            beforeBoundary
        )

        // Intra-partition move in Unpinned: mac-task-manager up -> swaps with quickCapture
        prefs = EdgeWidgetOrdering.move(id: "mac-task-manager", direction: -1, allIDs: allIDs, preferences: prefs)
        XCTAssertEqual(
            EdgeWidgetOrdering.orderedIDs(allIDs: allIDs, preferences: prefs, defaultOrder: allIDs),
            ["html-workbench-radar", "systemPulse", "mac-task-manager", "quickCapture"]
        )

        // Toggle expand policy preserves partition
        prefs = EdgeWidgetOrdering.toggleExpandPolicy(id: "mac-task-manager", preferences: prefs)
        XCTAssertEqual(prefs["mac-task-manager"]?.expandPolicy, .pinnedOpen)
        XCTAssertEqual(prefs["mac-task-manager"]?.isPinned, false)
    }

    @MainActor
    func testPreferencesSurfaceStyleOverrideAndWidgetFocusPersistence() throws {
        let suiteName = "EdgeV4CoreTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            return XCTFail("Failed to allocate isolated UserDefaults suite")
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let prefs = EdgeDeckPreferences(defaults: defaults)
        XCTAssertEqual(prefs.surfaceStyleOverride, .followSkin)
        XCTAssertEqual(prefs.widgetFocusPreference(for: EdgeStarterWidgetID.systemPulse.rawValue).isPinned, true)
        XCTAssertEqual(prefs.widgetFocusPreference(for: EdgeStarterWidgetID.systemPulse.rawValue).expandPolicy, .pinnedOpen)
        XCTAssertEqual(prefs.widgetFocusPreference(for: "mac-task-manager").isPinned, false)
        XCTAssertEqual(prefs.widgetFocusPreference(for: "mac-task-manager").expandPolicy, .hover)

        let allIDs = ["systemPulse", "quickCapture", "mac-task-manager"]
        prefs.surfaceStyleOverride = .hairline
        prefs.setWidgetPinned("mac-task-manager", isPinned: true, allIDs: allIDs)
        prefs.setWidgetExpandPolicy("mac-task-manager", policy: .pinnedOpen)
        prefs.moveWidget("mac-task-manager", delta: -1, allIDs: allIDs)

        let reloaded = EdgeDeckPreferences(defaults: defaults)
        XCTAssertEqual(reloaded.surfaceStyleOverride, .hairline)
        XCTAssertEqual(reloaded.widgetFocusPreference(for: "mac-task-manager").isPinned, true)
        XCTAssertEqual(reloaded.widgetFocusPreference(for: "mac-task-manager").expandPolicy, .pinnedOpen)
        XCTAssertEqual(
            reloaded.orderedWidgetIDs(from: allIDs),
            ["mac-task-manager", "systemPulse", "quickCapture"]
        )
    }

    // MARK: - 2. Dual Surface Style & Skin JSON v1 Backward Compatibility

    func testSkinSurfaceStyleV1BackwardCompatAndThreeStateOverride() throws {
        // 12 curated presets: 2 native hairline (paper-terminal & obsidian-hairline), 10 cards
        XCTAssertEqual(EdgeSkinPresets.all.count, 12)
        XCTAssertEqual(EdgeSkinPresets.paperTerminal.material.surfaceStyle, .hairline)
        XCTAssertEqual(EdgeSkinPresets.paperTerminal.material.resolvedSurfaceStyle, .hairline)
        XCTAssertEqual(EdgeSkinPresets.obsidianHairline.id, "obsidian-hairline")
        XCTAssertEqual(EdgeSkinPresets.obsidianHairline.name, "曜石三线")
        XCTAssertEqual(EdgeSkinPresets.obsidianHairline.material.surfaceStyle, .hairline)
        XCTAssertEqual(EdgeSkinPresets.obsidian.material.surfaceStyle, nil)
        XCTAssertEqual(EdgeSkinPresets.obsidian.material.resolvedSurfaceStyle, .cards)

        // 3-state override precedence: override ?? skin.material.surfaceStyle ?? .cards
        XCTAssertEqual(EdgeSkinPresets.obsidian.effectiveSurfaceStyle(override: .followSkin), .cards)
        XCTAssertEqual(EdgeSkinPresets.obsidian.effectiveSurfaceStyle(override: .hairline), .hairline)
        XCTAssertEqual(EdgeSkinPresets.obsidian.effectiveSurfaceStyle(override: .cards), .cards)
        XCTAssertEqual(EdgeSkinPresets.paperTerminal.effectiveSurfaceStyle(override: .followSkin), .hairline)
        XCTAssertEqual(EdgeSkinPresets.paperTerminal.effectiveSurfaceStyle(override: .cards), .cards)
        XCTAssertEqual(EdgeSkinPresets.paperTerminal.effectiveSurfaceStyle(override: .hairline), .hairline)

        // Legacy v1 JSON missing surfaceStyle -> nil -> resolved .cards
        let v1MissingJSON = """
        {
          "schemaVersion": 1,
          "id": "legacy-v1-skin",
          "name": "Legacy V1",
          "isDark": true,
          "palette": {
            "baseHex": "#06060A",
            "surfaceHex": "#13131A",
            "elevatedHex": "#1A1A22",
            "accentHex": "#6E9BFF",
            "accentSecondaryHex": "#9B7BFF",
            "primaryTextHex": "#F7F7FA",
            "secondaryTextHex": "#9A9AA6"
          },
          "material": {
            "style": "hudWindow",
            "baseTintOpacity": 0.92,
            "rimOpacity": 0.14,
            "hairlineOpacity": 0.10
          }
        }
        """
        let decodedV1 = try EdgeSkinSanitizer.decodeSkinJSON(from: Data(v1MissingJSON.utf8)).skin
        XCTAssertNil(decodedV1.material.surfaceStyle)
        XCTAssertEqual(decodedV1.material.resolvedSurfaceStyle, .cards)

        // Unknown enum value in future skin -> safely decodes to nil -> .cards (never throws!)
        let unknownEnumJSON = v1MissingJSON.replacingOccurrences(
            of: "\"hairlineOpacity\": 0.10",
            with: "\"hairlineOpacity\": 0.10, \"surfaceStyle\": \"holographic-future\""
        )
        let decodedUnknown = try EdgeSkinSanitizer.decodeSkinJSON(from: Data(unknownEnumJSON.utf8)).skin
        XCTAssertNil(decodedUnknown.material.surfaceStyle)
        XCTAssertEqual(decodedUnknown.material.resolvedSurfaceStyle, .cards)

        // Explicit hairline survives decode + sanitizer round-trip
        let hairlineJSON = v1MissingJSON.replacingOccurrences(
            of: "\"hairlineOpacity\": 0.10",
            with: "\"hairlineOpacity\": 0.10, \"surfaceStyle\": \"hairline\""
        )
        let decodedHairline = try EdgeSkinSanitizer.decodeSkinJSON(from: Data(hairlineJSON.utf8)).skin
        XCTAssertEqual(decodedHairline.material.surfaceStyle, .hairline)
        XCTAssertEqual(decodedHairline.material.resolvedSurfaceStyle, .hairline)
    }

    // MARK: - 3. Python Bytecode Trust-Chain Hardening

    func testTreeSHA256IgnoresOnlyDSStoreAndAppleDoubleWhilePlantedPycTripsPendingReTrust() throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("edgedeck-v4-trust-\(UUID().uuidString)", isDirectory: true)
        let extDir = tempRoot.appendingPathComponent("py-demo", isDirectory: true)
        let trustFile = tempRoot.appendingPathComponent("extensions-trust.json")
        try fm.createDirectory(at: extDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let manifestJSON = """
        {
          "schemaVersion": 2,
          "id": "py-demo",
          "name": "Python Demo",
          "version": "1.0.0",
          "entry": "index.html",
          "actions": [
            { "id": "status", "title": "Status", "path": "widget.py", "readOnly": true }
          ]
        }
        """
        try manifestJSON.write(to: extDir.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
        try "<html></html>".write(to: extDir.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
        try "#!/usr/bin/env python3\nprint('{}')\n".write(
            to: extDir.appendingPathComponent("widget.py"),
            atomically: true,
            encoding: .utf8
        )

        let descriptors = try EdgeExtensionCatalog.discover(in: tempRoot)
        guard let descriptor = descriptors.first else {
            return XCTFail("Expected discovered py-demo descriptor")
        }

        let trustStore = EdgeExtensionTrustStore(fileURL: trustFile)
        XCTAssertEqual(try trustStore.trustStatus(for: descriptor), .untrusted)
        try trustStore.trust(descriptor)
        XCTAssertEqual(try trustStore.trustStatus(for: descriptor), .trusted)
        let baselineHash = try trustStore.fingerprint(for: descriptor).combinedHash

        // Non-executable macOS metadata (.DS_Store and AppleDouble ._*) MUST be ignored
        try Data([0x00, 0x05, 0x16, 0x07]).write(to: extDir.appendingPathComponent(".DS_Store"))
        try Data([0x00, 0x05, 0x16, 0x07]).write(to: extDir.appendingPathComponent("._widget.py"))
        XCTAssertEqual(try trustStore.trustStatus(for: descriptor), .trusted)
        XCTAssertEqual(try trustStore.fingerprint(for: descriptor).combinedHash, baselineHash)

        // Planted .pyc inside __pycache__ MUST IMMEDIATELY trigger .pendingReTrust (NEVER silently deleted!)
        let pycacheDir = extDir.appendingPathComponent("__pycache__", isDirectory: true)
        try fm.createDirectory(at: pycacheDir, withIntermediateDirectories: true)
        let plantedPyc = pycacheDir.appendingPathComponent("widget.cpython-312.pyc")
        try Data("MALICIOUS_BYTECODE".utf8).write(to: plantedPyc)

        let statusAfterPyc = try trustStore.trustStatus(for: descriptor)
        guard case let .pendingReTrust(prevHash, newHash) = statusAfterPyc else {
            return XCTFail("Planted .pyc MUST trigger pendingReTrust, got \(statusAfterPyc)")
        }
        XCTAssertEqual(prevHash, baselineHash)
        XCTAssertNotEqual(prevHash, newHash)
        XCTAssertTrue(fm.fileExists(atPath: plantedPyc.path), "Verification MUST NOT silently delete planted .pyc")

        // Also plant a stray .pyo file outside __pycache__
        let strayPyo = extDir.appendingPathComponent("helper.pyo")
        try Data("STRAY_PYO".utf8).write(to: strayPyo)

        // Explicit purge removes __pycache__ and *.pyc/*.pyo while preserving source files
        let removedCount = EdgeExtensionTrustStore.purgePythonBytecodeCaches(in: extDir)
        XCTAssertEqual(removedCount, 2)
        XCTAssertFalse(fm.fileExists(atPath: pycacheDir.path))
        XCTAssertFalse(fm.fileExists(atPath: strayPyo.path))
        XCTAssertTrue(fm.fileExists(atPath: extDir.appendingPathComponent("widget.py").path))
        XCTAssertEqual(EdgeExtensionTrustStore.purgePythonBytecodeCaches(in: extDir), 0)

        // After explicit purge, tree returns to baseline trusted state
        XCTAssertEqual(try trustStore.trustStatus(for: descriptor), .trusted)

        // Planted .pyc again -> explicit retrust purges caches and re-establishes trust cleanly
        try fm.createDirectory(at: pycacheDir, withIntermediateDirectories: true)
        try Data("BYTECODE_2".utf8).write(to: plantedPyc)
        if case .pendingReTrust = try trustStore.trustStatus(for: descriptor) {
            try trustStore.retrust(descriptor, purgeBytecodeCaches: true)
            XCTAssertFalse(fm.fileExists(atPath: pycacheDir.path))
            XCTAssertEqual(try trustStore.trustStatus(for: descriptor), .trusted)
        } else {
            XCTFail("Expected pendingReTrust before retrust")
        }

        // Planted native .so extension MUST ALSO trip pendingReTrust and is NOT purged by bytecode cleaner
        let plantedSO = extDir.appendingPathComponent("native.so")
        try Data([0xCF, 0xFA, 0xED, 0xFE]).write(to: plantedSO)
        guard case .pendingReTrust = try trustStore.trustStatus(for: descriptor) else {
            return XCTFail("Planted .so MUST trigger pendingReTrust")
        }
    }

    // MARK: - 4. Official Extension Manifest Fixes

    func testOfficialExtensionManifestFixes() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let taskMgrURL = repoRoot.appendingPathComponent("extensions-examples/mac-task-manager/manifest.json")
        let taskMgrManifest = try JSONDecoder().decode(EdgeExtensionManifest.self, from: Data(contentsOf: taskMgrURL))
        guard let bgField = taskMgrManifest.configSchema.first(where: { $0.key == "bgAnomalyThresholdMB" }) else {
            return XCTFail("Missing bgAnomalyThresholdMB field")
        }
        XCTAssertEqual(bgField.min, 256)
        XCTAssertEqual(bgField.max, 4096)
        XCTAssertEqual(bgField.step, 32)
        XCTAssertEqual(bgField.defaultValue, .number(800))
        XCTAssertEqual(Int(800 - 256) % 32, 0)

        let radarURL = repoRoot.appendingPathComponent("extensions-examples/html-workbench-radar/manifest.json")
        let radarManifest = try JSONDecoder().decode(EdgeExtensionManifest.self, from: Data(contentsOf: radarURL))
        guard let scanField = radarManifest.configSchema.first(where: { $0.key == "scanDirectories" }) else {
            return XCTFail("Missing scanDirectories field")
        }
        XCTAssertEqual(scanField.defaultValue, .string("~/Projects,~/Developer"))
    }

    // MARK: - 5. AppBadges, Dock Grid Mode & CLI Agents

    func testAppBadgesDecodeAndMatching() throws {
        let camelJSON = #"""
        {
          "badge": "6 活跃会话",
          "tone": "ok",
          "summary": "正在追踪活跃智能体",
          "appBadges": [
            {
              "appKey": "antigravity",
              "bundleIDs": ["com.google.antigravity"],
              "appNames": ["Antigravity"],
              "activeSessions": 3,
              "label": "3",
              "tone": "ok"
            },
            {
              "appKey": "clamped",
              "appNames": ["ClampedCLI"],
              "activeSessions": -5
            }
          ]
        }
        """#
        let camelSnapshot = try JSONDecoder().decode(EdgeExtensionCardSnapshot.self, from: Data(camelJSON.utf8))
        let camelBadges = try XCTUnwrap(camelSnapshot.appBadges)
        XCTAssertEqual(camelBadges.count, 2)
        XCTAssertEqual(camelBadges[0].appKey, "antigravity")
        XCTAssertEqual(camelBadges[0].activeSessions, 3)
        XCTAssertTrue(camelBadges[0].matches(title: "Any", targetPath: "/Applications/Other.app", bundleIdentifier: "com.google.antigravity"))
        XCTAssertTrue(camelBadges[0].matches(title: "Antigravity IDE", targetPath: "/Applications/Antigravity.app", bundleIdentifier: nil))
        XCTAssertFalse(camelBadges[0].matches(title: "Safari", targetPath: "/Applications/Safari.app", bundleIdentifier: "com.apple.Safari"))
        XCTAssertEqual(camelBadges[1].activeSessions, 0)
        XCTAssertEqual(camelBadges[1].label, "0")

        let snakeJSON = #"""
        {
          "app_badges": [
            {
              "app_key": "codex",
              "bundle_ids": ["com.openai.codex"],
              "app_names": ["Codex", "codex"],
              "active_sessions": 6
            }
          ]
        }
        """#
        let snakeSnapshot = try JSONDecoder().decode(EdgeExtensionCardSnapshot.self, from: Data(snakeJSON.utf8))
        let snakeBadge = try XCTUnwrap(snakeSnapshot.appBadges?.first)
        XCTAssertEqual(snakeBadge.appKey, "codex")
        XCTAssertEqual(snakeBadge.activeSessions, 6)
        XCTAssertTrue(snakeBadge.matches(title: "Codex CLI", targetPath: "/usr/local/bin/codex", bundleIdentifier: nil))
    }

    @MainActor
    func testPinnedLayoutModePersistence() {
        let suite = "EdgeV4LayoutMode.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let prefs1 = EdgeDeckPreferences(defaults: defaults)
        XCTAssertEqual(prefs1.pinnedLayoutMode, .list)
        prefs1.pinnedLayoutMode = .grid

        let prefs2 = EdgeDeckPreferences(defaults: defaults)
        XCTAssertEqual(prefs2.pinnedLayoutMode, .grid)
    }

    @MainActor
    func testCLIAgentPinningGroupFilterAndLauncher() throws {
        let tempRoot = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("EdgeV4CLITests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let binURL = tempRoot.appendingPathComponent("codex-test-cli")
        try Data("#!/bin/sh\necho ok\n".utf8).write(to: binURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binURL.path)

        let store = EdgePinnedDockStore(
            fileURL: tempRoot.appendingPathComponent("pinned.json"),
            linksDirectoryURL: tempRoot.appendingPathComponent("Links", isDirectory: true)
        )
        let pinned = try XCTUnwrap(
            store.pinCLIAgent(title: "Codex CLI", executablePath: binURL.path, side: .left)
        )
        XCTAssertEqual(pinned.kind, .cliAgent)
        XCTAssertEqual(EdgePinnedGroup.classify(pinned), .cliAgents)
        XCTAssertTrue(EdgePinnedFilter.apps.matches(pinned.kind))
        XCTAssertTrue(store.isTargetAvailable(pinned))

        let cacheDir = tempRoot.appendingPathComponent("Scripts", isDirectory: true)
        let commandURL = try EdgeCLILauncher.writeTerminalCommandScript(
            executablePath: binURL.path,
            cacheDirectory: cacheDir
        )
        XCTAssertEqual(commandURL.pathExtension, "command")
        let attrs = try FileManager.default.attributesOfItem(atPath: commandURL.path)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o700)
        let scriptContents = try String(contentsOf: commandURL, encoding: .utf8)
        XCTAssertTrue(scriptContents.contains(binURL.path))
    }

    // MARK: - 5. v0.5 Reorder / Collapse / Handoff / Watch / Dedup / ShareX

    private func pref(_ id: String, pinned: Bool, order: Int, policy: EdgeWidgetExpandPolicy = .hover) -> EdgeWidgetFocusItemPreference {
        EdgeWidgetFocusItemPreference(id: id, isPinned: pinned, expandPolicy: policy, sortOrder: order)
    }

    func testWidgetReorderIntraAndCrossPartitionAndCollapseAll() {
        let ids = ["p0", "p1", "u0", "u1"]
        let prefs = [
            "p0": pref("p0", pinned: true, order: 0, policy: .pinnedOpen),
            "p1": pref("p1", pinned: true, order: 1, policy: .pinnedOpen),
            "u0": pref("u0", pinned: false, order: 0),
            "u1": pref("u1", pinned: false, order: 1),
        ]

        let intra = EdgeWidgetOrdering.reorder(draggedID: "p1", beforeTargetID: "p0", allIDs: ids, preferences: prefs)
        XCTAssertEqual(EdgeWidgetOrdering.orderedIDs(allIDs: ids, preferences: intra), ["p1", "p0", "u0", "u1"])
        XCTAssertTrue(intra["p1"]!.isPinned)

        let cross = EdgeWidgetOrdering.reorder(draggedID: "u1", beforeTargetID: "p0", allIDs: ids, preferences: prefs, allowCrossPartition: true)
        XCTAssertTrue(cross["u1"]!.isPinned)
        XCTAssertEqual(EdgeWidgetOrdering.orderedIDs(allIDs: ids, preferences: cross).first, "u1")

        let denied = EdgeWidgetOrdering.reorder(draggedID: "u1", beforeTargetID: "p0", allIDs: ids, preferences: prefs, allowCrossPartition: false)
        XCTAssertEqual(denied, prefs)

        let collapsedAll = EdgeWidgetOrdering.collapseAll(allIDs: ids, preferences: prefs)
        XCTAssertTrue(collapsedAll.values.allSatisfy { $0.expandPolicy == .hover })

        let keepPinned = EdgeWidgetOrdering.collapseAll(allIDs: ids, preferences: prefs, keepPinnedOpen: true)
        XCTAssertEqual(keepPinned["p0"]?.expandPolicy, .pinnedOpen)
        XCTAssertEqual(keepPinned["u0"]?.expandPolicy, .hover)
    }

    @MainActor func testPinnedHandoffCodableBackwardCompatAndPythonCLIInterop() throws {
        let meta = EdgePinnedHandoffMetadata(
            sourceAgent: "codex", sessionID: "s1", projectName: "demo", projectPath: "/tmp/demo",
            handedOffAt: Date(timeIntervalSince1970: 1_700_000_000), summaryNote: "note"
        )
        let item = EdgePinnedItem(kind: .webURL, title: "T", target: "https://example.com", side: .left, handoff: meta)
        let enc = JSONEncoder()
        let decoded = try JSONDecoder().decode(EdgePinnedItem.self, from: try enc.encode(item))
        XCTAssertEqual(decoded.handoff, meta)

        // Backward compatible: strip `handoff` key.
        var obj = try XCTUnwrap(JSONSerialization.jsonObject(with: try enc.encode(item)) as? [String: Any])
        obj.removeValue(forKey: "handoff")
        let legacy = try JSONDecoder().decode(EdgePinnedItem.self, from: try JSONSerialization.data(withJSONObject: obj))
        XCTAssertNil(legacy.handoff)
        XCTAssertEqual(legacy.target, "https://example.com")

        // Python CLI -> Swift store interop.
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let script = repoRoot.appendingPathComponent("skills/edgedeck/scripts/edgedeck-handoff.py")
        let storeDir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("EdgeDeckPyInterop-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: storeDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: storeDir) }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        proc.arguments = ["python3", "-B", script.path, "pin", "https://example.com/work",
                          "--store-dir", storeDir.path, "--agent", "codex", "--session", "sess-42",
                          "--project", "demo", "--note", "hello", "--side", "left"]
        var env = ProcessInfo.processInfo.environment
        env["PYTHONDONTWRITEBYTECODE"] = "1"
        proc.environment = env
        let out = Pipe()
        proc.standardOutput = out
        proc.standardError = out
        try proc.run()
        proc.waitUntilExit()
        XCTAssertEqual(proc.terminationStatus, 0, String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "")

        let storeFile = storeDir.appendingPathComponent("pinned-workbenches.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: storeFile.path))
        let store = EdgePinnedDockStore(
            fileURL: storeFile,
            linksDirectoryURL: storeDir.appendingPathComponent("PinnedLinks", isDirectory: true)
        )
        let pinned = try XCTUnwrap(store.items.first { $0.target.contains("example.com/work") })
        XCTAssertEqual(pinned.side, .left)
        XCTAssertEqual(pinned.handoff?.sourceAgent, "codex")
        XCTAssertEqual(pinned.handoff?.sessionID, "sess-42")
        XCTAssertEqual(pinned.handoff?.projectName, "demo")
        XCTAssertEqual(pinned.handoff?.summaryNote, "hello")
    }

    func testFileWatchClassifyPinnedDockStrictMatch() {
        let base = URL(fileURLWithPath: "/tmp/EdgeDeckWatchBase", isDirectory: true)
        let roots: [EdgeFileWatchCategory: [URL]] = [
            .pinnedDock: [base],
            .extensions: [base.appendingPathComponent("Extensions", isDirectory: true)],
            .skins: [base.appendingPathComponent("Skins", isDirectory: true)],
        ]
        XCTAssertEqual(
            EdgeFileWatchCoordinator.classify(changedPaths: [base.appendingPathComponent("pinned-workbenches.json").path], rootsByCategory: roots),
            [.pinnedDock]
        )
        let ext = EdgeFileWatchCoordinator.classify(changedPaths: [base.appendingPathComponent("Extensions/foo/manifest.json").path], rootsByCategory: roots)
        XCTAssertFalse(ext.contains(.pinnedDock))
        let skin = EdgeFileWatchCoordinator.classify(changedPaths: [base.appendingPathComponent("Skins/x/skin.json").path], rootsByCategory: roots)
        XCTAssertFalse(skin.contains(.pinnedDock))
        let other = EdgeFileWatchCoordinator.classify(changedPaths: [base.appendingPathComponent("Extensions/pinned-workbenches.json").path], rootsByCategory: roots)
        XCTAssertFalse(other.contains(.pinnedDock))
    }

    func testDockDeduplicatorCanonicalPathMatchingLeftApplicationsOnly() {
        let left = EdgePinnedItem(kind: .application, title: "Safari", target: "/Applications/Safari.app", side: .left)
        let right = EdgePinnedItem(kind: .application, title: "Notes", target: "/Applications/Notes.app", side: .right)
        let web = EdgePinnedItem(kind: .webURL, title: "Web", target: "https://example.com", side: .left)
        let dock = [
            EdgeDiscoveredDockApp(id: "1", name: "Safari", appPath: "/Applications/./Safari.app/"),
            EdgeDiscoveredDockApp(id: "2", name: "Notes", appPath: "/Applications/Notes.app"),
            EdgeDiscoveredDockApp(id: "3", name: "Mail", appPath: "/Applications/Mail.app"),
        ]
        let dups = EdgeDockDeduplicator.duplicateDockApps(pinnedLeftApps: [left, right, web], dockApps: dock)
        XCTAssertEqual(dups.map(\.name), ["Safari"])
        XCTAssertTrue(EdgeDockDeduplicator.duplicateDockApps(pinnedLeftApps: [], dockApps: dock).isEmpty)
    }

    @MainActor func testShareXScreenshotTogglesPersist() throws {
        let suite = "com.edgedeck.v5.sharex.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let first = EdgeDeckPreferences(defaults: defaults)
        XCTAssertTrue(first.autoCopyNewScreenshotToClipboard)
        XCTAssertTrue(first.autoRevealDrawerOnNewScreenshot)
        first.autoCopyNewScreenshotToClipboard = false
        first.autoRevealDrawerOnNewScreenshot = false

        let second = EdgeDeckPreferences(defaults: defaults)
        XCTAssertFalse(second.autoCopyNewScreenshotToClipboard)
        XCTAssertFalse(second.autoRevealDrawerOnNewScreenshot)
    }

    // MARK: - v0.6 Layered Image Stacks, Auto-Copy Modes, Service Health & Heatmap

    @MainActor func testLayeredImageStacksAndMediaAutoCopyModes() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("edgedeck-v6-stacks-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let suite = "com.edgedeck.v6.media.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let prefs = EdgeDeckPreferences(defaults: defaults)
        XCTAssertEqual(prefs.screenshotAutoCopyMode, .image)
        XCTAssertEqual(prefs.importedImageAutoCopyMode, .none)
        prefs.screenshotAutoCopyMode = .filePath
        XCTAssertTrue(prefs.autoCopyNewScreenshotToClipboard)
        prefs.screenshotAutoCopyMode = .none
        XCTAssertFalse(prefs.autoCopyNewScreenshotToClipboard)
        prefs.importedImageAutoCopyMode = .filePath

        let reloadedPrefs = EdgeDeckPreferences(defaults: defaults)
        XCTAssertEqual(reloadedPrefs.screenshotAutoCopyMode, .none)
        XCTAssertEqual(reloadedPrefs.importedImageAutoCopyMode, .filePath)

        let paths = EdgeAppPaths(baseURL: root, homeDirectoryURL: root)
        try paths.ensureCoreDirectories()
        let store = EdgeScreenshotShelfStore(paths: paths, preferences: prefs)

        // Create 3 valid 1x1 PNGs in a source folder.
        let srcDir = root.appendingPathComponent("Src", isDirectory: true)
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
        let pngBase64 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+X2ZkAAAAASUVORK5CYII="
        let pngData = try XCTUnwrap(Data(base64Encoded: pngBase64))
        var urls: [URL] = []
        for idx in 1...3 {
            let u = srcDir.appendingPathComponent("img-\(idx).png")
            try pngData.write(to: u)
            urls.append(u)
        }

        // Single image stays unstacked.
        let single = try store.stageDroppedImageURLs([urls[0]])
        XCTAssertEqual(single.count, 1)
        XCTAssertNil(single[0].batchID)
        XCTAssertEqual(single[0].source, .imported)

        // Multiple dropped images form a layered stack in Imported/Batch-*.
        let batch = try store.stageDroppedImageURLs(Array(urls[1...2]))
        XCTAssertEqual(batch.count, 2)
        let batchID = try XCTUnwrap(batch[0].batchID)
        XCTAssertEqual(batch[1].batchID, batchID)

        let entries = EdgeScreenshotShelfStore.groupIntoShelfEntries(store.importedItems)
        XCTAssertTrue(entries.contains { entry in
            if case let .stack(id, _, stackItems) = entry {
                return id == batchID && stackItems.count == 2
            }
            return false
        })

        // Copy paths with "; " strictly writes .string only to custom pasteboard.
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        XCTAssertTrue(EdgeScreenshotShelfStore.copyPathsToPasteboard(batch, pasteboard: pb))
        let copiedStr = pb.string(forType: .string)
        XCTAssertEqual(copiedStr, batch.map { $0.url.standardizedFileURL.path }.joined(separator: "; "))
        XCTAssertNil(pb.data(forType: .png))

        // Copy multiple images writes multiple NSURLs cleanly.
        XCTAssertTrue(EdgeScreenshotShelfStore.copyImagesToPasteboard(batch, pasteboard: pb))
        let pbURLs = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        XCTAssertEqual(pbURLs?.count, 2)
    }

    func testLoopbackEndpointProbeLaunchCommandAndWorkbenchDiscovery() throws {
        let ep1 = EdgeLocalServiceProbe.loopbackEndpoint(for: "http://127.0.0.1:3847/panel")
        XCTAssertEqual(ep1?.host, "127.0.0.1")
        XCTAssertEqual(ep1?.port, 3847)

        let ep2 = EdgeLocalServiceProbe.loopbackEndpoint(for: "http://localhost:5678")
        XCTAssertEqual(ep2?.host, "127.0.0.1")
        XCTAssertEqual(ep2?.port, 5678)

        XCTAssertNil(EdgeLocalServiceProbe.loopbackEndpoint(for: "https://example.com"))

        // Pinned item launchCommand persistence roundtrip
        let original = EdgePinnedItem(
            kind: .webURL,
            title: "WeMediaBot",
            target: "http://127.0.0.1:3847",
            launchCommand: "npm run start",
            launchWorkingDirectory: "/tmp"
        )
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(EdgePinnedItem.self, from: data)
        XCTAssertEqual(decoded.launchCommand, "npm run start")
        XCTAssertEqual(decoded.launchWorkingDirectory, "/tmp")

        // Local workbench discovery by custom keywords (idx / 工作台 / html)
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("edgedeck-v6-wb-\(UUID().uuidString)", isDirectory: true)
        let proj = root.appendingPathComponent("DemoProject", isDirectory: true)
        try FileManager.default.createDirectory(at: proj, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try "<title>BotStudio · 素材工作台</title>".write(
            to: proj.appendingPathComponent("idx.html"),
            atomically: true,
            encoding: .utf8
        )
        try "<title>Ignored</title>".write(
            to: proj.appendingPathComponent("notes.txt"),
            atomically: true,
            encoding: .utf8
        )
        let nm = proj.appendingPathComponent("node_modules", isDirectory: true)
        try FileManager.default.createDirectory(at: nm, withIntermediateDirectories: true)
        try "<title>Vendor</title>".write(
            to: nm.appendingPathComponent("idx.html"),
            atomically: true,
            encoding: .utf8
        )

        let found = EdgeLocalDiscovery.discoverLocalWorkbenches(
            roots: [root],
            keywords: ["idx"],
            maxDepth: 4,
            maxResults: 20
        )
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found[0].title, "BotStudio · 素材工作台")
        XCTAssertEqual(found[0].matchedKeyword, "idx")
    }

    func testMacActivityStoreAndHeatmapCardSnapshotDecoding() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("edgedeck-v6-act-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let ledgerURL = root.appendingPathComponent("activity.json")
        let store = EdgeMacActivityStore(fileURL: ledgerURL)

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let d1Start = cal.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 23, minute: 50))!
        let d1End = cal.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 0, minute: 10))!
        let recorded = store.recordSegment(appName: "Arc", bundleID: "company.thebrowser.Browser", start: d1Start, end: d1End, calendar: cal)
        XCTAssertEqual(recorded, 1200)
        try store.save()

        let reloaded = EdgeMacActivityStore(fileURL: ledgerURL)
        let ledger = reloaded.currentLedger()
        XCTAssertEqual(ledger.days["2026-12-06"]?.totalSeconds, 600)
        XCTAssertEqual(ledger.days["2026-12-07"]?.totalSeconds, 600)

        // Single uninterrupted segment is capped at maxSingleSegmentSeconds (3600s)
        let capped = reloaded.recordSegment(
            appName: "Cursor",
            bundleID: "com.cursor",
            start: d1End,
            end: d1End.addingTimeInterval(10_000),
            calendar: cal
        )
        XCTAssertEqual(capped, Int(EdgeMacActivityStore.maxSingleSegmentSeconds))

        // CardSnapshot heatmap decoding
        let json = """
        {
          "badge": "2h 10m",
          "summary": "Test",
          "heatmap": {
            "weeks": 8,
            "days": [
              {
                "date": "2026-12-07",
                "weekday": 0,
                "seconds": 7800,
                "level": 3,
                "title": "Monday, 7 Dec",
                "durationLabel": "2h 10m",
                "topApps": [{"name": "Arc", "seconds": 4800, "label": "1h 20m"}]
              }
            ],
            "months": [{"column": 0, "label": "Dec"}],
            "selectedDate": "2026-12-07",
            "currentStreak": 1,
            "bestStreak": 3,
            "productiveDays": 5
          }
        }
        """
        let snap = try JSONDecoder().decode(EdgeExtensionCardSnapshot.self, from: Data(json.utf8))
        XCTAssertEqual(snap.heatmap?.weeks, 8)
        XCTAssertEqual(snap.heatmap?.days.first?.topApps?.first?.name, "Arc")
    }
}
