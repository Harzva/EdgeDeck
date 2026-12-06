import EdgeDeckCore
import Foundation
import SwiftUI
import WebKit
import XCTest
@testable import EdgeDeck

final class EdgeDrawerUITests: XCTestCase {
    private var suiteName: String!
    private var isolatedDefaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "io.edgedeck.tests.ui.\(UUID().uuidString)"
        isolatedDefaults = UserDefaults(suiteName: suiteName)!
        isolatedDefaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() {
        if let suiteName {
            isolatedDefaults?.removePersistentDomain(forName: suiteName)
        }
        isolatedDefaults = nil
        suiteName = nil
        super.tearDown()
    }

    // MARK: - SystemPulseSampler

    func testSystemPulseSamplerReturnsBoundedMetricsWithoutSubprocesses() {
        let sampler = SystemPulseSampler(volumePath: "/")
        let first = sampler.sample()
        let second = sampler.sample()

        for snap in [first, second] {
            XCTAssertGreaterThanOrEqual(snap.cpuUsageRatio, 0.0)
            XCTAssertLessThanOrEqual(snap.cpuUsageRatio, 1.0)
            XCTAssertGreaterThanOrEqual(snap.cpuLoad1m, 0.0)
            XCTAssertGreaterThanOrEqual(snap.processorCount, 1)

            XCTAssertGreaterThanOrEqual(snap.memoryUsedRatio, 0.0)
            XCTAssertLessThanOrEqual(snap.memoryUsedRatio, 1.0)
            XCTAssertGreaterThan(snap.memoryTotalBytes, 0)

            XCTAssertGreaterThanOrEqual(snap.diskFreeRatio, 0.0)
            XCTAssertLessThanOrEqual(snap.diskFreeRatio, 1.0)
            XCTAssertGreaterThan(snap.diskTotalBytes, 0)

            XCTAssertTrue(snap.cpuPercentText.hasSuffix("%"))
            XCTAssertTrue(snap.memoryPercentText.hasSuffix("%"))
            XCTAssertTrue(snap.diskFreePercentText.hasSuffix("%"))
            XCTAssertFalse(snap.cpuDetailText.isEmpty)
            XCTAssertFalse(snap.memoryDetailText.isEmpty)
            XCTAssertFalse(snap.diskDetailText.isEmpty)
        }
    }

    func testSystemPulseSamplerHandlesInvalidVolumeGracefully() {
        let sampler = SystemPulseSampler(volumePath: "/nonexistent-edgedeck-volume-\(UUID().uuidString)")
        let snap = sampler.sample()
        XCTAssertEqual(snap.diskFreeRatio, 0.0)
        XCTAssertEqual(snap.diskFreeBytes, 0)
    }

    // MARK: - QuickCaptureStore

    @MainActor
    func testQuickCaptureStorePersistsClassifiesAndDeduplicates() {
        let key = "test.quickCapture.\(UUID().uuidString)"
        let store = QuickCaptureStore(defaults: isolatedDefaults, storageKey: key)
        XCTAssertTrue(store.items.isEmpty)

        // Blank entries are ignored.
        XCTAssertNil(store.addText("   \n\t  "))
        XCTAssertTrue(store.items.isEmpty)

        // Note, HTTPS URL, and local file URL are classified accurately.
        let note = store.addText("Remember to review top-edge glass bevel")
        let link = store.addText("https://swivora.app/features")
        let file = store.addFileURL(URL(fileURLWithPath: "/tmp/demo-screenshot.png"))

        XCTAssertEqual(note?.kind, .note)
        XCTAssertEqual(link?.kind, .url)
        XCTAssertEqual(file?.kind, .file)
        XCTAssertEqual(file?.title, "demo-screenshot.png")
        XCTAssertEqual(store.items.count, 3)
        XCTAssertEqual(store.items.first?.kind, .file)

        // Re-adding an existing note deduplicates and promotes it to the top.
        let promoted = store.addText("  Remember to review top-edge glass bevel  ")
        XCTAssertEqual(store.items.count, 3)
        XCTAssertEqual(store.items.first?.id, note?.id)
        XCTAssertEqual(promoted?.id, note?.id)

        // Persists cleanly across store reloads.
        let reloaded = QuickCaptureStore(defaults: isolatedDefaults, storageKey: key)
        XCTAssertEqual(reloaded.items.count, 3)
        XCTAssertEqual(reloaded.items.map(\.kind), [.note, .file, .url])

        // Single removal & clearAll persist properly.
        if let firstID = reloaded.items.first?.id {
            reloaded.remove(id: firstID)
        }
        XCTAssertEqual(reloaded.items.count, 2)

        reloaded.clearAll()
        let afterClear = QuickCaptureStore(defaults: isolatedDefaults, storageKey: key)
        XCTAssertTrue(afterClear.items.isEmpty)
    }

    @MainActor
    func testQuickCaptureStoreEnforcesMaxItemCap() {
        let key = "test.quickCapture.cap.\(UUID().uuidString)"
        let store = QuickCaptureStore(defaults: isolatedDefaults, storageKey: key)
        for index in 0..<(QuickCaptureStore.maxItems + 10) {
            store.addText("Item #\(index)")
        }
        XCTAssertEqual(store.items.count, QuickCaptureStore.maxItems)
        XCTAssertEqual(store.items.first?.payload, "Item #\(QuickCaptureStore.maxItems + 9)")
    }

    // MARK: - EdgeDrawerController & Glass Orientation Invariants

    @MainActor
    func testEdgeDrawerControllerEdgeSwitchingInvariants() {
        let prefs = EdgeDeckPreferences(defaults: isolatedDefaults)
        let captureStore = QuickCaptureStore(defaults: isolatedDefaults, storageKey: "test.ctrl.capture")
        let controller = EdgeDrawerController(
            systemPulseModel: SystemPulseModel(),
            quickCaptureStore: captureStore
        )

        XCTAssertFalse(controller.isVisible)
        XCTAssertEqual(controller.currentDockSide, .right)

        controller.attachPreferences(prefs)
        XCTAssertEqual(controller.currentDockSide, prefs.dockSide)

        // Switching through all 3 supported edges syncs both controller and preferences.
        controller.snap(to: .left)
        XCTAssertEqual(controller.currentDockSide, .left)
        XCTAssertEqual(prefs.dockSide, .left)

        controller.snap(to: .top)
        XCTAssertEqual(controller.currentDockSide, .top)
        XCTAssertEqual(prefs.dockSide, .top)

        controller.snap(to: .right)
        XCTAssertEqual(controller.currentDockSide, .right)
        XCTAssertEqual(prefs.dockSide, .right)

        // Glass orientation tracks dock side symmetrically.
        XCTAssertEqual(EdgeGlassOrientation(dockSide: .left), .left)
        XCTAssertEqual(EdgeGlassOrientation(dockSide: .right), .right)
        XCTAssertEqual(EdgeGlassOrientation(dockSide: .top), .top)

        // Snapshot export fails cleanly when panel has not been presented.
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("edgedeck-not-presented-\(UUID().uuidString).png")
        XCTAssertThrowsError(try controller.writeVisualCheckSnapshotPNG(to: tempURL)) { error in
            XCTAssertEqual(
                (error as? EdgeDrawerSnapshotError)?.localizedDescription,
                EdgeDrawerSnapshotError.panelNotPresented.localizedDescription
            )
        }
    }

    // MARK: - 5 Dark Skins Palette & Memory Registry / Hibernation

    func testAllCuratedSkinsResolveDistinctCohesiveTokens() {
        for skin in EdgeAppearanceMode.darkSkins {
            let tokens = EdgeChromePalette.tokens(for: skin, colorScheme: .light)
            XCTAssertEqual(tokens.resolvedSkin, skin)
            XCTAssertTrue(tokens.isDark, "\(skin.rawValue) must resolve as dark regardless of ambient colorScheme")
        }

        let porcelain = EdgeChromePalette.tokens(for: .porcelain, colorScheme: .dark)
        XCTAssertEqual(porcelain.resolvedSkin, .porcelain)
        XCTAssertFalse(porcelain.isDark)

        let systemDark = EdgeChromePalette.tokens(for: .system, colorScheme: .dark)
        XCTAssertEqual(systemDark.resolvedSkin, .obsidian)
        XCTAssertTrue(systemDark.isDark)

        let systemLight = EdgeChromePalette.tokens(for: .system, colorScheme: .light)
        XCTAssertEqual(systemLight.resolvedSkin, .porcelain)
        XCTAssertFalse(systemLight.isDark)
    }

    @MainActor
    func testMemoryRegistryTracksWebViewsAndInvokesReclaimHandlers() {
        let registry = EdgeMemoryRegistry()
        XCTAssertEqual(registry.activeWebViewCount, 0)

        let webView = WKWebView(frame: .zero)
        registry.registerWebView(webView)
        XCTAssertEqual(registry.activeWebViewCount, 1)

        var reclaimed = false
        let handlerID = UUID()
        registry.registerReclaimHandler(id: handlerID) {
            reclaimed = true
            registry.unregisterWebView(webView)
        }

        let snapshot = registry.reclaimIdleMemory()
        XCTAssertTrue(reclaimed)
        XCTAssertEqual(registry.activeWebViewCount, 0)
        XCTAssertEqual(snapshot.activeWebViewCount, 0)
        XCTAssertGreaterThan(snapshot.physicalFootprintBytes, 0)
        registry.unregisterReclaimHandler(id: handlerID)

        let pulseModel = SystemPulseModel(memoryRegistry: registry)
        XCTAssertGreaterThan(pulseModel.selfFootprint.physicalFootprintBytes, 0)
        pulseModel.reclaimIdleMemory()
        XCTAssertEqual(pulseModel.selfFootprint.activeWebViewCount, 0)
    }

    @MainActor
    func testDrawerControllerHibernatesHiddenWorkbenchAfterIdleDelay() async {
        let prefs = EdgeDeckPreferences(defaults: isolatedDefaults)
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("edgedeck-hibernation-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let pinnedStore = EdgePinnedDockStore(
            fileURL: tempRoot.appendingPathComponent("pinned.json"),
            linksDirectoryURL: tempRoot.appendingPathComponent("PinnedLinks", isDirectory: true)
        )
        let webItem = try? pinnedStore.pin(urlString: "http://127.0.0.1:5678", title: "n8n", side: .left)
        XCTAssertNotNil(webItem)

        let controller = EdgeDrawerController(side: .left, pinnedStore: pinnedStore)
        controller.attachPreferences(prefs)
        controller.idleHibernationDelay = .milliseconds(40)

        if let webItem {
            controller.expandWorkbench(webItem)
            XCTAssertEqual(controller.activeWorkbenchItemID, webItem.id)

            // Hidden drawer schedules idle hibernation and clears activeWorkbenchItemID automatically.
            controller.hide()
            try? await Task.sleep(for: .milliseconds(160))
            XCTAssertNil(controller.activeWorkbenchItemID)
        }
    }
}
