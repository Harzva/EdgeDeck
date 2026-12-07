import AppKit
import Carbon
import CoreGraphics
import Foundation
import XCTest
@testable import EdgeDeckCore

final class EdgeDeckCoreTests: XCTestCase {
    private let screenFrame = CGRect(x: 0, y: 25, width: 1512, height: 920)

    // MARK: - EdgeDockSide

    func testDockSideMetadata() {
        XCTAssertEqual(EdgeDockSide.left.displayName, "左侧")
        XCTAssertEqual(EdgeDockSide.right.displayName, "右侧")
        XCTAssertEqual(EdgeDockSide.top.displayName, "顶部")
        XCTAssertTrue(EdgeDockSide.left.isVertical)
        XCTAssertTrue(EdgeDockSide.right.isVertical)
        XCTAssertFalse(EdgeDockSide.top.isVertical)
        XCTAssertTrue(EdgeDockSide.top.isHorizontal)
        XCTAssertFalse(EdgeDockSide.left.isHorizontal)
        XCTAssertEqual(EdgeDockSide.top.snapPromptTitle, "停靠到顶部")
    }

    // MARK: - EdgeFlingSnapEngine

    func testFlingLeftRightTopVelocityResolution() {
        let center = CGPoint(x: screenFrame.midX, y: screenFrame.midY)

        let flingLeft = EdgeFlingSnapEngine.resolve(
            EdgeFlingInput(pointerLocation: center, velocity: CGVector(dx: -620, dy: 40), visibleFrame: screenFrame, currentSide: .right)
        )
        XCTAssertEqual(flingLeft.targetSide, .left)
        XCTAssertTrue(flingLeft.triggeredByFling)
        XCTAssertGreaterThanOrEqual(flingLeft.confidence, 0.65)

        let flingRight = EdgeFlingSnapEngine.resolve(
            EdgeFlingInput(pointerLocation: center, velocity: CGVector(dx: 540, dy: -60), visibleFrame: screenFrame, currentSide: .left)
        )
        XCTAssertEqual(flingRight.targetSide, .right)
        XCTAssertTrue(flingRight.triggeredByFling)

        // AppKit screen coordinates: +Y is UP.
        let flingTop = EdgeFlingSnapEngine.resolve(
            EdgeFlingInput(pointerLocation: center, velocity: CGVector(dx: 30, dy: 580), visibleFrame: screenFrame, currentSide: .right)
        )
        XCTAssertEqual(flingTop.targetSide, .top)
        XCTAssertTrue(flingTop.triggeredByFling)
    }

    func testDownwardFlingFallsBackToProximity() {
        let nearLeft = CGPoint(x: screenFrame.minX + 80, y: screenFrame.midY)
        let result = EdgeFlingSnapEngine.resolve(
            EdgeFlingInput(pointerLocation: nearLeft, velocity: CGVector(dx: 0, dy: -680), visibleFrame: screenFrame, currentSide: .right)
        )
        XCTAssertEqual(result.targetSide, .left)
        XCTAssertFalse(result.triggeredByFling)
    }

    func testProximitySnapAndCenterDeadZone() {
        let nearLeft = CGPoint(x: screenFrame.minX + 90, y: screenFrame.midY)
        let leftResult = EdgeFlingSnapEngine.resolve(
            EdgeFlingInput(pointerLocation: nearLeft, velocity: .zero, visibleFrame: screenFrame, currentSide: .right)
        )
        XCTAssertEqual(leftResult.targetSide, .left)
        XCTAssertFalse(leftResult.triggeredByFling)

        let nearTop = CGPoint(x: screenFrame.midX, y: screenFrame.maxY - 60)
        let topResult = EdgeFlingSnapEngine.resolve(
            EdgeFlingInput(pointerLocation: nearTop, velocity: .zero, visibleFrame: screenFrame, currentSide: .left)
        )
        XCTAssertEqual(topResult.targetSide, .top)
        XCTAssertFalse(topResult.triggeredByFling)

        let center = CGPoint(x: screenFrame.midX, y: screenFrame.midY)
        let deadZone = EdgeFlingSnapEngine.resolve(
            EdgeFlingInput(pointerLocation: center, velocity: CGVector(dx: 40, dy: 20), visibleFrame: screenFrame, currentSide: .left)
        )
        XCTAssertEqual(deadZone.targetSide, .left)
        XCTAssertFalse(deadZone.triggeredByFling)
    }

    func testAppleExponentialDecayMomentumProjection() {
        // Apple WWDC Designing Fluid Interfaces: project(v, d) = (v / 1000) * d / (1 - d)
        let projected1000 = EdgeFlingSnapEngine.project(velocity: 1000, decelerationRate: 0.992)
        XCTAssertEqual(projected1000, 124.0, accuracy: 0.001)
        XCTAssertEqual(EdgeFlingSnapEngine.project(velocity: 0), 0.0, accuracy: 0.0001)
        XCTAssertEqual(EdgeFlingSnapEngine.project(velocity: .nan), 0.0, accuracy: 0.0001)

        // Sub-threshold gentle flick near top bezel projects past screenFrame.maxY and triggers top snap.
        let nearTop = CGPoint(x: screenFrame.midX, y: screenFrame.maxY - 24)
        let gentleTop = EdgeFlingSnapEngine.resolve(
            EdgeFlingInput(pointerLocation: nearTop, velocity: CGVector(dx: 0, dy: 260), visibleFrame: screenFrame, currentSide: .right)
        )
        XCTAssertEqual(gentleTop.targetSide, .top)
        XCTAssertTrue(gentleTop.triggeredByFling)

        // Sub-threshold flick just outside the 0.28 snap zone projects cleanly across the left zone boundary.
        let outsideLeftZone = CGPoint(x: screenFrame.minX + 448, y: screenFrame.midY)
        let gentleLeft = EdgeFlingSnapEngine.resolve(
            EdgeFlingInput(pointerLocation: outsideLeftZone, velocity: CGVector(dx: -320, dy: 0), visibleFrame: screenFrame, currentSide: .right)
        )
        XCTAssertEqual(gentleLeft.targetSide, .left)
    }

    // MARK: - EdgePanelGeometry & Architectural Curve Metrics

    func testOpenClosedPreviewAndSensorFrames() {
        for side in EdgeDockSide.allCases {
            let open = EdgePanelGeometry.openFrame(for: side, visibleFrame: screenFrame)
            let closed = EdgePanelGeometry.closedFrame(for: side, openFrame: open)
            let preview = EdgePanelGeometry.snapPreviewFrame(for: side, visibleFrame: screenFrame)
            let sensor = EdgePanelGeometry.sensorFrame(for: side, visibleFrame: screenFrame)

            XCTAssertTrue(screenFrame.contains(open), "open frame for \(side) must fit visibleFrame")
            XCTAssertEqual(open, preview)
            XCTAssertTrue(screenFrame.contains(sensor), "sensor frame for \(side) must stay inside visibleFrame")

            switch side {
            case .left:
                // 0pt flush against left screen bezel
                XCTAssertEqual(open.minX, screenFrame.minX)
                XCTAssertEqual(open.width, EdgePanelGeometry.defaultVerticalWidth)
                XCTAssertGreaterThanOrEqual(open.height, 200 + EdgePanelGeometry.defaultFlareRadius * 2)
                XCTAssertLessThan(closed.maxX, screenFrame.minX)
                XCTAssertEqual(sensor.minX, screenFrame.minX)
                XCTAssertEqual(sensor.width, 3)
                XCTAssertEqual(sensor.minY, screenFrame.minY + 44)
            case .right:
                // 0pt flush against right screen bezel
                XCTAssertEqual(open.maxX, screenFrame.maxX)
                XCTAssertEqual(open.width, EdgePanelGeometry.defaultVerticalWidth)
                XCTAssertGreaterThanOrEqual(open.height, 200 + EdgePanelGeometry.defaultFlareRadius * 2)
                XCTAssertGreaterThan(closed.minX, screenFrame.maxX)
                XCTAssertEqual(sensor.maxX, screenFrame.maxX)
                XCTAssertEqual(sensor.width, 3)
            case .top:
                // 0pt flush against top bezel (directly beneath menu bar) with 2*flareRadius reserved horizontally
                XCTAssertEqual(open.maxY, screenFrame.maxY)
                XCTAssertEqual(open.width, EdgePanelGeometry.defaultTopSize.width + EdgePanelGeometry.defaultFlareRadius * 2)
                XCTAssertEqual(open.height, EdgePanelGeometry.defaultTopSize.height)
                XCTAssertGreaterThan(closed.minY, screenFrame.maxY)
                XCTAssertEqual(sensor.maxY, screenFrame.maxY)
                XCTAssertEqual(sensor.height, 3)
                XCTAssertEqual(sensor.minX, screenFrame.minX + 44)
            }
        }
    }

    func testGeometryClampsOnCompactDisplay() {
        let compact = CGRect(x: 0, y: 0, width: 640, height: 420)
        let topOpen = EdgePanelGeometry.openFrame(for: .top, visibleFrame: compact)
        XCTAssertEqual(topOpen.maxY, compact.maxY)
        XCTAssertLessThanOrEqual(topOpen.width, compact.width - EdgePanelGeometry.defaultAxisMargin * 2)
        XCTAssertTrue(compact.contains(topOpen))
    }

    func testArchitecturalCurveMetricsConcentricityAndClamping() {
        // Apple concentricity invariant: outer 28pt - outerPad 12pt == innerCard 16pt
        XCTAssertEqual(
            EdgeArchitecturalMetrics.defaultOuterCornerRadius - EdgeArchitecturalMetrics.defaultOuterPadding,
            EdgeArchitecturalMetrics.defaultInnerCardRadius
        )

        let metrics = EdgeArchitecturalMetrics()
        let verticalSafe = metrics.safeContentRect(for: .right, in: CGRect(x: 0, y: 0, width: 356, height: 804))
        XCTAssertEqual(verticalSafe.width, 356)
        XCTAssertEqual(verticalSafe.height, 804 - metrics.flareRadius * 2)

        let topSafe = metrics.safeContentRect(for: .top, in: CGRect(x: 0, y: 0, width: 872, height: 308))
        XCTAssertEqual(topSafe.width, 872 - metrics.flareRadius * 2)
        XCTAssertEqual(topSafe.height, 308)

        let tinyClamped = metrics.clamped(for: .right, in: CGSize(width: 40, height: 60))
        XCTAssertLessThanOrEqual(2 * (tinyClamped.flareRadius + tinyClamped.outerCornerRadius), 60.001)
        XCTAssertLessThanOrEqual(tinyClamped.flareRadius + tinyClamped.outerCornerRadius, 40.001)
    }

    // MARK: - EdgeDwellStateMachine

    func testDwellStateMachineLifecycle() {
        var machine = EdgeDwellStateMachine()

        guard case let .scheduleDwell(gen1, delay) = machine.pointerEntered(delayMs: 180) else {
            return XCTFail("Expected scheduleDwell")
        }
        XCTAssertEqual(delay, 180)
        XCTAssertEqual(machine.dwellCompleted(generation: gen1 - 1), .none)
        XCTAssertEqual(machine.dwellCompleted(generation: gen1), .fire)
        // Re-firing the same generation is ignored.
        XCTAssertEqual(machine.dwellCompleted(generation: gen1), .none)

        guard case let .scheduleDwell(gen2, _) = machine.pointerEntered(delayMs: 20) else {
            return XCTFail("Expected clamped scheduleDwell")
        }
        XCTAssertEqual(machine.pointerExited(), .cancelDwell)
        XCTAssertEqual(machine.dwellCompleted(generation: gen2), .none)

        // Pausing cancels pending dwell and blocks new schedules until unpaused.
        guard case let .scheduleDwell(gen3, _) = machine.pointerEntered(delayMs: 250) else {
            return XCTFail("Expected scheduleDwell")
        }
        XCTAssertEqual(machine.setPaused(true), .cancelDwell)
        XCTAssertEqual(machine.dwellCompleted(generation: gen3), .none)
        XCTAssertEqual(machine.pointerEntered(delayMs: 180), .none)
        XCTAssertEqual(machine.setPaused(false), .none)
    }

    // MARK: - EdgeDeckPreferences & Carbon Presets

    @MainActor
    func testPreferencesPersistenceClampingAndWidgetOrder() {
        let suiteName = "io.edgedeck.tests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            return XCTFail("Unable to create isolated UserDefaults")
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let prefs = EdgeDeckPreferences(defaults: defaults)
        XCTAssertEqual(prefs.dockSide, .right)
        XCTAssertTrue(prefs.edgeTriggerEnabled)
        XCTAssertEqual(prefs.edgeTriggerDwellMs, 180)
        XCTAssertFalse(prefs.pinned)
        XCTAssertTrue(prefs.ambientEdgeIndicator)
        XCTAssertEqual(prefs.drawerShortcut, .controlOptionE)
        XCTAssertEqual(prefs.searchShortcut, .controlOptionSpace)
        XCTAssertEqual(prefs.widgetOrder, EdgeStarterWidgetID.defaultOrder)

        prefs.dockSide = .top
        prefs.edgeTriggerDwellMs = 20
        XCTAssertEqual(prefs.edgeTriggerDwellMs, 80)
        prefs.edgeTriggerDwellMs = 1500
        XCTAssertEqual(prefs.edgeTriggerDwellMs, 800)
        prefs.edgeTriggerDwellMs = 240
        prefs.pinned = true
        prefs.drawerShortcut = .controlOptionRightBracket
        prefs.searchShortcut = .optionShiftSpace
        prefs.moveWidget(.quickCapture, direction: -1)
        prefs.setWidgetVisible(.starterGuide, visible: false)

        let reloaded = EdgeDeckPreferences(defaults: defaults)
        XCTAssertEqual(reloaded.dockSide, .top)
        XCTAssertEqual(reloaded.edgeTriggerDwellMs, 240)
        XCTAssertTrue(reloaded.pinned)
        XCTAssertEqual(reloaded.drawerShortcut, .controlOptionRightBracket)
        XCTAssertEqual(reloaded.searchShortcut, .optionShiftSpace)
        XCTAssertEqual(reloaded.widgetOrder.first, .quickCapture)
        XCTAssertFalse(reloaded.isWidgetVisible(.starterGuide))
        XCTAssertEqual(reloaded.visibleWidgetOrder, [.quickCapture, .systemPulse, .extensions])

        reloaded.resetWidgets()
        XCTAssertEqual(reloaded.widgetOrder, EdgeStarterWidgetID.defaultOrder)
        XCTAssertTrue(reloaded.hiddenWidgetIDs.isEmpty)
    }

    @MainActor
    func testPermissionsAndUpdatePreferencesPersistence() {
        let suiteName = "io.edgedeck.tests.prefs.updates.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            return XCTFail("Unable to create isolated UserDefaults")
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let prefs = EdgeDeckPreferences(defaults: defaults)
        XCTAssertFalse(prefs.hasCompletedPermissionOnboarding)
        XCTAssertTrue(prefs.autoCheckAppUpdates)
        XCTAssertTrue(prefs.officialMarketplaceFeedEnabled)
        XCTAssertNil(prefs.marketplaceIndexETag)
        XCTAssertNil(prefs.lastMarketplaceUpdateCheckAt)

        let checkedAt = Date(timeIntervalSince1970: 1_780_000_000)
        prefs.hasCompletedPermissionOnboarding = true
        prefs.autoCheckAppUpdates = false
        prefs.officialMarketplaceFeedEnabled = false
        prefs.marketplaceIndexETag = "\"etag-v123\""
        prefs.lastMarketplaceUpdateCheckAt = checkedAt

        let reloaded = EdgeDeckPreferences(defaults: defaults)
        XCTAssertTrue(reloaded.hasCompletedPermissionOnboarding)
        XCTAssertFalse(reloaded.autoCheckAppUpdates)
        XCTAssertFalse(reloaded.officialMarketplaceFeedEnabled)
        XCTAssertEqual(reloaded.marketplaceIndexETag, "\"etag-v123\"")
        XCTAssertEqual(reloaded.lastMarketplaceUpdateCheckAt, checkedAt)

        reloaded.marketplaceIndexETag = nil
        reloaded.lastMarketplaceUpdateCheckAt = nil
        let cleared = EdgeDeckPreferences(defaults: defaults)
        XCTAssertNil(cleared.marketplaceIndexETag)
        XCTAssertNil(cleared.lastMarketplaceUpdateCheckAt)
    }

    func testCarbonHotkeyPresetCodesMatchHIToolbox() {
        XCTAssertEqual(EdgeHotkeyPreset.controlOptionE.carbonKeyCode, UInt32(kVK_ANSI_E))
        XCTAssertEqual(EdgeHotkeyPreset.controlOptionD.carbonKeyCode, UInt32(kVK_ANSI_D))
        XCTAssertEqual(EdgeHotkeyPreset.controlOptionRightBracket.carbonKeyCode, UInt32(kVK_ANSI_RightBracket))
        XCTAssertEqual(EdgeHotkeyPreset.controlOptionSpace.carbonKeyCode, UInt32(kVK_Space))
        XCTAssertEqual(EdgeHotkeyPreset.optionShiftSpace.carbonKeyCode, UInt32(kVK_Space))
        XCTAssertEqual(EdgeHotkeyPreset.controlOptionK.carbonKeyCode, UInt32(kVK_ANSI_K))
        XCTAssertNil(EdgeHotkeyPreset.disabled.carbonKeyCode)

        XCTAssertEqual(EdgeHotkeyPreset.controlOptionE.carbonModifiers, UInt32(controlKey | optionKey))
        XCTAssertEqual(EdgeHotkeyPreset.optionShiftSpace.carbonModifiers, UInt32(optionKey | shiftKey))
        XCTAssertEqual(EdgeHotkeyPreset.disabled.carbonModifiers, 0)
    }

    // MARK: - EdgeExtensionEngine (Path Policy, Compatibility, Trust, URL Router, Scaffolder)

    func testExtensionPathPolicyBlocksTraversalAndSymlinkEscape() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("edgedeck-path-test-\(UUID().uuidString)", isDirectory: true)
        let extDir = tempRoot.appendingPathComponent("demo-ext", isDirectory: true)
        let outsideFile = tempRoot.appendingPathComponent("secret.txt")
        try FileManager.default.createDirectory(at: extDir, withIntermediateDirectories: true)
        try "secret".write(to: outsideFile, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        XCTAssertThrowsError(try EdgeExtensionPathPolicy.resolve(relativePath: "../secret.txt", inside: extDir))
        XCTAssertThrowsError(try EdgeExtensionPathPolicy.resolve(relativePath: "/etc/passwd", inside: extDir))
        XCTAssertThrowsError(try EdgeExtensionPathPolicy.resolve(relativePath: "", inside: extDir))

        let symlinkURL = extDir.appendingPathComponent("escape.py")
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: outsideFile)
        XCTAssertThrowsError(try EdgeExtensionPathPolicy.resolve(relativePath: "escape.py", inside: extDir))

        let safeURL = try EdgeExtensionPathPolicy.resolve(relativePath: "actions/ok.py", inside: extDir)
        XCTAssertTrue(safeURL.path.hasPrefix(extDir.resolvingSymlinksInPath().path + "/"))
    }

    func testCompatibleManifestAndSnapshotDecoding() throws {
        let manifestJSON = """
        {
          "id": "mac-health-doctor",
          "name": "本机健康体检",
          "version": "1.0.0",
          "icon": "stethoscope",
          "order": 5,
          "entry": "panel/index.html",
          "pinTo": ["overview", "tools"],
          "statusAction": "popover-summary",
          "quickActionIDs": ["quick-audit"],
          "actions": [
            { "id": "popover-summary", "title": "卡片摘要", "path": "actions/health.py", "readOnly": true, "timeoutSeconds": 5 },
            { "id": "quick-audit", "title": "一键体检", "path": "actions/health.py", "allowURLTrigger": true }
          ]
        }
        """
        let manifest = try JSONDecoder().decode(EdgeExtensionManifest.self, from: Data(manifestJSON.utf8))
        XCTAssertEqual(manifest.id, "mac-health-doctor")
        XCTAssertEqual(manifest.pinTo, ["overview", "tools"])
        XCTAssertEqual(manifest.statusAction, "popover-summary")
        XCTAssertEqual(manifest.actions.count, 2)
        XCTAssertTrue(manifest.actions[1].allowURLTrigger)

        let snapshotJSON = """
        {
          "badge": "健康",
          "tone": "ok",
          "summary": "系统运行正常",
          "metrics": [{ "label": "问题", "value": "0", "tone": "ok" }],
          "rows": [{ "label": "内存", "detail": "充裕", "tone": "ok" }],
          "updated_at": "12:00:00"
        }
        """
        let snapshot = try JSONDecoder().decode(EdgeExtensionCardSnapshot.self, from: Data(snapshotJSON.utf8))
        XCTAssertEqual(snapshot.badge, "健康")
        XCTAssertEqual(snapshot.items?.count, 1)
        XCTAssertEqual(snapshot.items?.first?.label, "内存")
        XCTAssertEqual(snapshot.updatedAt, "12:00:00")
    }

    func testScaffolderTrustTamperDetectionAndURLRouter() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("edgedeck-ext-test-\(UUID().uuidString)", isDirectory: true)
        let extDir = tempRoot.appendingPathComponent("Extensions", isDirectory: true)
        let trustFile = tempRoot.appendingPathComponent("trust.json")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let firstURL = try EdgeExtensionScaffolder.createStarterExtension(in: extDir)
        let secondURL = try EdgeExtensionScaffolder.createStarterExtension(in: extDir)
        XCTAssertEqual(firstURL.lastPathComponent, "my-first-widget")
        XCTAssertEqual(secondURL.lastPathComponent, "my-first-widget-2")

        let catalog = EdgeExtensionCatalog(directoryURL: extDir)
        let descriptors = try catalog.reload()
        XCTAssertEqual(descriptors.count, 2)
        let descriptor = try XCTUnwrap(catalog.descriptor(for: "my-first-widget"))

        let trustStore = EdgeExtensionTrustStore(fileURL: trustFile)
        XCTAssertFalse(try trustStore.isTrusted(descriptor))

        let runRoute = try EdgeExtensionURLRouter.parse(try XCTUnwrap(URL(string: "edgedeck://ext/run/my-first-widget/ping")))
        XCTAssertEqual(runRoute, .run(extensionID: "my-first-widget", actionID: "ping"))
        XCTAssertThrowsError(try EdgeExtensionURLRouter.authorize(runRoute, catalog: catalog, trustStore: trustStore))

        try trustStore.trust(descriptor)
        XCTAssertTrue(try trustStore.isTrusted(descriptor))
        XCTAssertNoThrow(try EdgeExtensionURLRouter.authorize(runRoute, catalog: catalog, trustStore: trustStore))

        // Action without allowURLTrigger must still be blocked.
        let summaryRoute = try EdgeExtensionURLRouter.parse(try XCTUnwrap(URL(string: "edgedeck://ext/run/my-first-widget/summary")))
        XCTAssertThrowsError(try EdgeExtensionURLRouter.authorize(summaryRoute, catalog: catalog, trustStore: trustStore))

        // Execute scaffolded Python script directly to verify valid EdgeExtensionCardSnapshot JSON.
        let scriptURL = descriptor.rootURL.appendingPathComponent("actions/widget.py")
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        proc.arguments = ["python3", scriptURL.path, "summary"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        try proc.run()
        proc.waitUntilExit()
        XCTAssertEqual(proc.terminationStatus, 0)
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        let card = try JSONDecoder().decode(EdgeExtensionCardSnapshot.self, from: output)
        XCTAssertEqual(card.badge, "就绪")
        XCTAssertEqual(card.metrics?.count, 2)

        // Modifying the executable invalidates trust (tamper detection).
        try "# tampered\n".write(to: scriptURL, atomically: true, encoding: .utf8)
        XCTAssertFalse(try trustStore.isTrusted(descriptor))

        // Malformed URL routes rejected.
        XCTAssertThrowsError(try EdgeExtensionURLRouter.parse(try XCTUnwrap(URL(string: "edgedeck://ext/open/demo?evil=1"))))
        XCTAssertThrowsError(try EdgeExtensionURLRouter.parse(try XCTUnwrap(URL(string: "https://ext/reload"))))
    }

    // MARK: - v0.2 Multi-Side Config, Liquid-Meniscus Metrics, Persona Naming & Per-Side Sensor

    func testSideRoleAndSideConfigDefaultsAndClamping() {
        XCTAssertEqual(EdgeSideRole.workspaceDock.displayName, "工作台与扩展坞")
        XCTAssertEqual(EdgeSideRole.widgetDeck.displayName, "组件与扩展甲板")

        let leftDefault = EdgeSideConfig.defaultConfig(for: .left)
        XCTAssertTrue(leftDefault.enabled)
        XCTAssertEqual(leftDefault.role, .workspaceDock)
        XCTAssertEqual(leftDefault.expandedWidth, 780)
        XCTAssertEqual(leftDefault.railWidth, 328)

        let rightDefault = EdgeSideConfig.defaultConfig(for: .right)
        XCTAssertTrue(rightDefault.enabled)
        XCTAssertEqual(rightDefault.role, .widgetDeck)
        XCTAssertEqual(rightDefault.expandedWidth, 356)
        XCTAssertEqual(rightDefault.railWidth, 356)

        let topDefault = EdgeSideConfig.defaultConfig(for: .top)
        XCTAssertFalse(topDefault.enabled)
        XCTAssertEqual(topDefault.role, .widgetDeck)
        XCTAssertEqual(topDefault.expandedWidth, 820)
        XCTAssertEqual(topDefault.railWidth, 820)

        let extreme = EdgeSideConfig(
            enabled: true,
            role: .workspaceDock,
            edgeTriggerEnabled: true,
            pinned: false,
            expandedWidth: 2400,
            railWidth: 900
        )
        let clampedLeft = extreme.clamped(for: .left)
        XCTAssertEqual(clampedLeft.expandedWidth, 1200)
        XCTAssertEqual(clampedLeft.railWidth, 440)

        let tiny = EdgeSideConfig(
            enabled: true,
            role: .workspaceDock,
            edgeTriggerEnabled: true,
            pinned: false,
            expandedWidth: 100,
            railWidth: 100
        )
        XCTAssertEqual(tiny.clamped(for: .left).expandedWidth, 320)
        XCTAssertEqual(tiny.clamped(for: .left).railWidth, 260)
        XCTAssertEqual(tiny.clamped(for: .top).railWidth, 320)
    }

    func testLiquidMeniscusMetricsAndResizableOpenFrame() {
        XCTAssertEqual(EdgeArchitecturalMetrics.flareHeight, 46)
        XCTAssertEqual(EdgeArchitecturalMetrics.flareReach, 34)
        XCTAssertEqual(EdgeArchitecturalMetrics.outerCornerRadius, 30)
        XCTAssertEqual(EdgeArchitecturalMetrics.outerPadding, 12)
        XCTAssertEqual(EdgeArchitecturalMetrics.innerCardCornerRadius, 18)

        let metrics = EdgeArchitecturalMetrics()
        XCTAssertEqual(metrics.flareHeight, 46)
        XCTAssertEqual(metrics.flareReach, 34)
        XCTAssertEqual(metrics.flareRadius, 46)
        XCTAssertEqual(metrics.outerCornerRadius, 30)
        XCTAssertEqual(metrics.innerCardCornerRadius, 18)

        let expandedLeft = EdgePanelGeometry.openFrame(
            for: .left,
            visibleFrame: screenFrame,
            bodyWidth: 880
        )
        XCTAssertEqual(expandedLeft.minX, screenFrame.minX)
        XCTAssertEqual(expandedLeft.width, 880)
        XCTAssertTrue(screenFrame.contains(expandedLeft))

        let compactScreen = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let clampedLeft = EdgePanelGeometry.openFrame(
            for: .left,
            visibleFrame: compactScreen,
            bodyWidth: 1200
        )
        XCTAssertEqual(clampedLeft.minX, 0)
        XCTAssertEqual(clampedLeft.width, 964)

        let expandedRight = EdgePanelGeometry.openFrame(
            for: .right,
            visibleFrame: screenFrame,
            bodyWidth: 640
        )
        XCTAssertEqual(expandedRight.maxX, screenFrame.maxX)
        XCTAssertEqual(expandedRight.width, 640)
    }

    @MainActor
    func testPersonaNamingSanitizationPersistenceAndGreetings() throws {
        let suiteName = "io.edgedeck.persona.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let prefs = EdgeDeckPreferences(defaults: defaults)
        XCTAssertEqual(prefs.assistantName, "EdgeDeck")
        XCTAssertEqual(prefs.userNickname, "")
        XCTAssertNil(prefs.greetingText())

        XCTAssertTrue(prefs.setAssistantName("  NovaDeck  "))
        XCTAssertEqual(prefs.assistantName, "NovaDeck")
        XCTAssertFalse(prefs.setAssistantName("   "))
        XCTAssertFalse(prefs.setAssistantName("Bad\u{0007}Name"))
        XCTAssertFalse(prefs.setAssistantName("Line1\nLine2"))
        XCTAssertEqual(prefs.assistantName, "NovaDeck")

        prefs.assistantName = ""
        XCTAssertEqual(prefs.assistantName, "NovaDeck")

        let overlong = String(repeating: "A", count: 55)
        XCTAssertTrue(prefs.setAssistantName(overlong))
        XCTAssertEqual(prefs.assistantName.count, 40)

        XCTAssertTrue(prefs.setAssistantName("Pulse"))
        XCTAssertTrue(prefs.setUserNickname("  阿明  "))
        XCTAssertEqual(prefs.userNickname, "阿明")
        XCTAssertFalse(prefs.setUserNickname("Bad\nNick"))
        XCTAssertEqual(prefs.userNickname, "阿明")

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        func dateAt(hour: Int) throws -> Date {
            try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 6, day: 1, hour: hour, minute: 30)))
        }
        XCTAssertEqual(prefs.greetingText(for: try dateAt(hour: 8), calendar: calendar), "早上好，阿明")
        XCTAssertEqual(prefs.greetingText(for: try dateAt(hour: 12), calendar: calendar), "中午好，阿明")
        XCTAssertEqual(prefs.greetingText(for: try dateAt(hour: 15), calendar: calendar), "下午好，阿明")
        XCTAssertEqual(prefs.greetingText(for: try dateAt(hour: 20), calendar: calendar), "晚上好，阿明")
        XCTAssertEqual(prefs.greetingText(for: try dateAt(hour: 2), calendar: calendar), "夜深了，阿明")

        let reloaded = EdgeDeckPreferences(defaults: defaults)
        XCTAssertEqual(reloaded.assistantName, "Pulse")
        XCTAssertEqual(reloaded.userNickname, "阿明")

        reloaded.resetPersonaNames()
        XCTAssertEqual(reloaded.assistantName, "EdgeDeck")
        XCTAssertEqual(reloaded.userNickname, "")
        XCTAssertNil(reloaded.greetingText())
    }

    @MainActor
    func testMultiSidePreferencesIndependenceAndPersistence() throws {
        let suiteName = "io.edgedeck.multiside.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let prefs = EdgeDeckPreferences(defaults: defaults)
        XCTAssertEqual(prefs.enabledSides, [.left, .right])
        XCTAssertEqual(prefs.config(for: .left).role, .workspaceDock)
        XCTAssertEqual(prefs.config(for: .right).role, .widgetDeck)
        XCTAssertFalse(prefs.config(for: .top).enabled)

        prefs.setSidePinned(.left, pinned: true)
        XCTAssertTrue(prefs.config(for: .left).pinned)
        XCTAssertFalse(prefs.config(for: .right).pinned)
        XCTAssertFalse(prefs.pinned)

        prefs.setSideExpandedWidth(.left, width: 920)
        XCTAssertEqual(prefs.config(for: .left).expandedWidth, 920)
        prefs.setSideExpandedWidth(.left, width: 2000)
        XCTAssertEqual(prefs.config(for: .left).expandedWidth, 1200)
        prefs.setSideExpandedWidth(.left, width: 100)
        XCTAssertEqual(prefs.config(for: .left).expandedWidth, 320)
        prefs.setSideExpandedWidth(.left, width: 860)

        prefs.setSideEnabled(.top, enabled: true)
        XCTAssertEqual(prefs.enabledSides, [.left, .right, .top])

        prefs.setSidePinned(.right, pinned: true)
        XCTAssertTrue(prefs.pinned)

        let reloaded = EdgeDeckPreferences(defaults: defaults)
        XCTAssertEqual(reloaded.enabledSides, [.left, .right, .top])
        XCTAssertTrue(reloaded.config(for: .left).pinned)
        XCTAssertEqual(reloaded.config(for: .left).expandedWidth, 860)
        XCTAssertTrue(reloaded.config(for: .right).pinned)
        XCTAssertTrue(reloaded.pinned)
    }

    @MainActor
    func testPerSideHoverSensorAndPasteboardExtractor() {
        let leftSensor = EdgeHoverSensor(side: .left)
        let rightSensor = EdgeHoverSensor(side: .right)
        XCTAssertEqual(leftSensor.fixedSide, .left)
        XCTAssertEqual(leftSensor.activeSide, .left)
        XCTAssertEqual(rightSensor.fixedSide, .right)
        XCTAssertEqual(rightSensor.activeSide, .right)
        XCTAssertEqual(Set(leftSensor.registeredDraggedTypes), Set(EdgePasteboardDropExtractor.supportedTypes))
        XCTAssertTrue(Set(leftSensor.registeredDraggedTypes).isSuperset(of: [.URL, .fileURL, .string]))

        let pasteboard = NSPasteboard(name: .init("io.edgedeck.test.pb.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("https://example.com/workbench", forType: .URL)
        pasteboard.setString("https://example.com/workbench", forType: .string)

        XCTAssertTrue(EdgePasteboardDropExtractor.canAccept(pasteboard))
        let extracted = EdgePasteboardDropExtractor.extract(from: pasteboard)
        XCTAssertEqual(extracted.urls.map(\.absoluteString), ["https://example.com/workbench"])
        XCTAssertEqual(extracted.strings, ["https://example.com/workbench"])
    }

    // MARK: - v0.2.2 Curated 5 Dark Skins, Appearance Metadata & Vertical Concave Flare Margins

    @MainActor
    func testAppearanceModeMetadataDefaultAndPersistence() throws {
        let expectedOrder: [EdgeAppearanceMode] = [
            .obsidian, .midnight, .graphite, .emerald, .amethyst, .porcelain, .system,
        ]
        XCTAssertEqual(EdgeAppearanceMode.allCases, expectedOrder)
        XCTAssertEqual(EdgeAppearanceMode.orderedForPicker, expectedOrder)
        XCTAssertEqual(
            EdgeAppearanceMode.darkSkins,
            [.obsidian, .midnight, .graphite, .emerald, .amethyst]
        )

        // Verify exact curated metadata and backward-compatible raw values.
        XCTAssertEqual(EdgeAppearanceMode.obsidian.rawValue, "obsidian")
        XCTAssertEqual(EdgeAppearanceMode.obsidian.displayName, "曜石纯黑")
        XCTAssertEqual(EdgeAppearanceMode.obsidian.subtitle, "零缝隙黑边融合")
        XCTAssertTrue(EdgeAppearanceMode.obsidian.isDarkSkin)
        XCTAssertEqual(EdgeAppearanceMode.obsidian.swatchSurfaceHex, 0x06060A)
        XCTAssertEqual(EdgeAppearanceMode.obsidian.swatchAccentHex, 0x6E9BFF)
        XCTAssertEqual(EdgeAppearanceMode.obsidian.nsAppearanceName, .darkAqua)

        XCTAssertEqual(EdgeAppearanceMode.midnight.displayName, "午夜深蓝")
        XCTAssertEqual(EdgeAppearanceMode.midnight.subtitle, "深邃午夜铝感")
        XCTAssertTrue(EdgeAppearanceMode.midnight.isDarkSkin)
        XCTAssertEqual(EdgeAppearanceMode.midnight.swatchSurfaceHex, 0x081020)
        XCTAssertEqual(EdgeAppearanceMode.midnight.swatchAccentHex, 0x5EA8FF)
        XCTAssertEqual(EdgeAppearanceMode.midnight.nsAppearanceName, .darkAqua)

        XCTAssertEqual(EdgeAppearanceMode.graphite.displayName, "钛金石墨")
        XCTAssertEqual(EdgeAppearanceMode.graphite.subtitle, "温润钛黑琥珀")
        XCTAssertTrue(EdgeAppearanceMode.graphite.isDarkSkin)
        XCTAssertEqual(EdgeAppearanceMode.graphite.swatchSurfaceHex, 0x15171C)
        XCTAssertEqual(EdgeAppearanceMode.graphite.swatchAccentHex, 0xE5A95C)
        XCTAssertEqual(EdgeAppearanceMode.graphite.nsAppearanceName, .darkAqua)

        XCTAssertEqual(EdgeAppearanceMode.emerald.displayName, "幽谷墨绿")
        XCTAssertEqual(EdgeAppearanceMode.emerald.subtitle, "护眼松石深绿")
        XCTAssertTrue(EdgeAppearanceMode.emerald.isDarkSkin)
        XCTAssertEqual(EdgeAppearanceMode.emerald.swatchSurfaceHex, 0x071512)
        XCTAssertEqual(EdgeAppearanceMode.emerald.swatchAccentHex, 0x34D399)
        XCTAssertEqual(EdgeAppearanceMode.emerald.nsAppearanceName, .darkAqua)

        XCTAssertEqual(EdgeAppearanceMode.amethyst.displayName, "暮夜紫晶")
        XCTAssertEqual(EdgeAppearanceMode.amethyst.subtitle, "极光暗紫质感")
        XCTAssertTrue(EdgeAppearanceMode.amethyst.isDarkSkin)
        XCTAssertEqual(EdgeAppearanceMode.amethyst.swatchSurfaceHex, 0x120B20)
        XCTAssertEqual(EdgeAppearanceMode.amethyst.swatchAccentHex, 0xB27CFF)
        XCTAssertEqual(EdgeAppearanceMode.amethyst.nsAppearanceName, .darkAqua)

        XCTAssertEqual(EdgeAppearanceMode.porcelain.rawValue, "porcelain")
        XCTAssertEqual(EdgeAppearanceMode.porcelain.displayName, "素瓷浅色")
        XCTAssertEqual(EdgeAppearanceMode.porcelain.subtitle, "通透磨砂瓷白")
        XCTAssertFalse(EdgeAppearanceMode.porcelain.isDarkSkin)
        XCTAssertEqual(EdgeAppearanceMode.porcelain.swatchSurfaceHex, 0xF5F6FA)
        XCTAssertEqual(EdgeAppearanceMode.porcelain.swatchAccentHex, 0x3B5BFF)
        XCTAssertEqual(EdgeAppearanceMode.porcelain.nsAppearanceName, .aqua)

        XCTAssertEqual(EdgeAppearanceMode.system.rawValue, "system")
        XCTAssertEqual(EdgeAppearanceMode.system.displayName, "跟随系统")
        XCTAssertEqual(EdgeAppearanceMode.system.subtitle, "自动匹配外观")
        XCTAssertFalse(EdgeAppearanceMode.system.isDarkSkin)
        XCTAssertEqual(EdgeAppearanceMode.system.swatchSurfaceHex, 0x7A7A88)
        XCTAssertEqual(EdgeAppearanceMode.system.swatchAccentHex, 0x5B8CFF)
        XCTAssertNil(EdgeAppearanceMode.system.nsAppearanceName)

        let suiteName = "io.edgedeck.appearance.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let prefs = EdgeDeckPreferences(defaults: defaults)
        XCTAssertEqual(prefs.appearanceMode, .obsidian)

        for skin in EdgeAppearanceMode.orderedForPicker {
            prefs.appearanceMode = skin
            let reloaded = EdgeDeckPreferences(defaults: defaults)
            XCTAssertEqual(reloaded.appearanceMode, skin)
        }

        defaults.set("invalid_mode", forKey: "EdgeDeck.appearanceMode")
        let fallbackPrefs = EdgeDeckPreferences(defaults: defaults)
        XCTAssertEqual(fallbackPrefs.appearanceMode, .obsidian)
    }

    func testRecommendedVerticalMarginAndFlareBreathingRoom() {
        // screenFrame height is 920 -> round(920 * 0.08) = 74
        XCTAssertEqual(EdgePanelGeometry.recommendedVerticalMargin(for: screenFrame, bodyWidth: 328), 74)
        XCTAssertEqual(EdgePanelGeometry.recommendedVerticalMargin(for: screenFrame, bodyWidth: 440), 74)
        XCTAssertEqual(EdgePanelGeometry.recommendedVerticalMargin(for: screenFrame, bodyWidth: 441), 24)
        XCTAssertEqual(EdgePanelGeometry.recommendedVerticalMargin(for: screenFrame, bodyWidth: 880), 24)

        let shortScreen = CGRect(x: 0, y: 0, width: 1280, height: 600)
        XCTAssertEqual(EdgePanelGeometry.recommendedVerticalMargin(for: shortScreen, bodyWidth: 328), 52)

        let narrowLeft = EdgePanelGeometry.openFrame(for: .left, visibleFrame: screenFrame, bodyWidth: 328)
        XCTAssertEqual(narrowLeft.minX, screenFrame.minX)
        XCTAssertEqual(narrowLeft.width, 328)
        XCTAssertEqual(narrowLeft.height, screenFrame.height - 148)
        XCTAssertEqual(narrowLeft.minY, screenFrame.minY + 74)
        XCTAssertEqual(narrowLeft.maxY, screenFrame.maxY - 74)

        let expandedLeft = EdgePanelGeometry.openFrame(for: .left, visibleFrame: screenFrame, bodyWidth: 880)
        XCTAssertEqual(expandedLeft.height, screenFrame.height - 48)
        XCTAssertEqual(expandedLeft.minY, screenFrame.minY + 24)
        XCTAssertEqual(expandedLeft.maxY, screenFrame.maxY - 24)

        // Backward-compatible explicit axisMargin override works on both overloads.
        let explicitResizable = EdgePanelGeometry.openFrame(
            for: .left,
            visibleFrame: screenFrame,
            bodyWidth: 328,
            axisMargin: 12
        )
        XCTAssertEqual(explicitResizable.height, screenFrame.height - 24)

        let explicitVertical = EdgePanelGeometry.openFrame(
            for: .right,
            visibleFrame: screenFrame,
            verticalWidth: 356,
            axisMargin: 16
        )
        XCTAssertEqual(explicitVertical.height, screenFrame.height - 32)
    }
}
