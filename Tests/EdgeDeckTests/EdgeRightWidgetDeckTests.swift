import AppKit
@testable import EdgeDeck
import EdgeDeckCore
import XCTest

@MainActor
final class EdgeRightWidgetDeckTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        suiteName = "io.edgedeck.tests.rightdeck.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() async throws {
        if let suiteName {
            defaults?.removePersistentDomain(forName: suiteName)
        }
        defaults = nil
        suiteName = nil
    }

    func testFocusCoordinatorFourLevelEscapeChainAndReset() {
        let coordinator = EdgeWidgetFocusCoordinator(orderedIDs: ["systemPulse", "quickCapture"])
        coordinator.searchText = "cpu"
        coordinator.openDetailFocus(id: "systemPulse")
        coordinator.isCustomizing = true

        // Level 1: Clear search
        XCTAssertTrue(coordinator.handleEscapeKey())
        XCTAssertEqual(coordinator.searchText, "")
        XCTAssertEqual(coordinator.focusedDetailWidgetID, "systemPulse")
        XCTAssertTrue(coordinator.isCustomizing)

        // Level 2: Exit detail focus
        XCTAssertTrue(coordinator.handleEscapeKey())
        XCTAssertNil(coordinator.focusedDetailWidgetID)
        XCTAssertTrue(coordinator.isCustomizing)

        // Level 3: Exit customize
        XCTAssertTrue(coordinator.handleEscapeKey())
        XCTAssertFalse(coordinator.isCustomizing)

        // Level 4: Close drawer (returns false)
        XCTAssertFalse(coordinator.handleEscapeKey())

        // resetImmediately synchronously clears focusedDetailWidgetID
        coordinator.openDetailFocus(id: "quickCapture")
        XCTAssertEqual(coordinator.focusedDetailWidgetID, "quickCapture")
        coordinator.resetImmediately()
        XCTAssertNil(coordinator.focusedDetailWidgetID)

        // resetForDrawerHide clears all session state (searchText, isCustomizing, detailFocus)
        coordinator.searchText = "gpu"
        coordinator.isCustomizing = true
        coordinator.openDetailFocus(id: "systemPulse")
        coordinator.resetForDrawerHide()
        XCTAssertEqual(coordinator.searchText, "")
        XCTAssertFalse(coordinator.isCustomizing)
        XCTAssertNil(coordinator.focusedDetailWidgetID)
    }

    func testQuickCaptureDraftPersistsInStoreAcrossViewTransitions() {
        let store = QuickCaptureStore(defaults: defaults, storageKey: "test.draft.\(UUID().uuidString)")
        store.draftText = "Remember to verify Bento grid layout"
        XCTAssertEqual(store.draftText, "Remember to verify Bento grid layout")
        XCTAssertNotNil(store.addText(store.draftText))
        store.draftText = ""
        XCTAssertEqual(store.items.count, 1)
    }

    func testLaunchArgumentsParsesWidgetLayoutTabAndDetailFocus() {
        let args = [
            "EdgeDeck",
            "--snapshot-drawer",
            "--edge=right",
            "--widget-layout=grid",
            "--widget-tab=ai",
            "--widget-focus=mac-task-manager",
        ]
        XCTAssertEqual(EdgeDeckLaunchArguments.requestedWidgetLayout(args), .grid)
        XCTAssertEqual(EdgeDeckLaunchArguments.requestedWidgetTab(args), .ai)
        XCTAssertEqual(EdgeDeckLaunchArguments.requestedWidgetDetailFocusID(args), "mac-task-manager")
        XCTAssertNil(EdgeDeckLaunchArguments.requestedWidgetLayout(["EdgeDeck", "--widget-layout=invalid"]))
        XCTAssertNil(EdgeDeckLaunchArguments.requestedWidgetTab(["EdgeDeck"]))
        XCTAssertNil(EdgeDeckLaunchArguments.requestedWidgetDetailFocusID(["EdgeDeck"]))
    }

    func testVisualCheckFocusHoverForcesListAndAllTabForV4Compatibility() throws {
        let prefs = EdgeDeckPreferences(defaults: defaults)
        prefs.lastSelectedWidgetTabRaw = "ai"
        prefs.widgetLayoutMode = .grid

        let tempDir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("EdgeRightDeckTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let manager = EdgeExtensionManager(
            catalog: EdgeExtensionCatalog(directoryURL: tempDir),
            trustStore: EdgeExtensionTrustStore(fileURL: tempDir.appendingPathComponent("trust.json")),
            configStore: EdgeExtensionConfigStore(directoryURL: tempDir.appendingPathComponent("configs", isDirectory: true))
        )
        let controller = EdgeDrawerController(
            side: .right,
            systemPulseModel: SystemPulseModel(),
            quickCaptureStore: QuickCaptureStore(defaults: defaults, storageKey: "test.vc.\(UUID().uuidString)")
        )
        controller.presentForVisualCheck(
            side: .right,
            appearance: NSAppearance(named: .darkAqua),
            focusHoverID: "quickCapture",
            preferences: prefs,
            extensionManager: manager,
            onOpenSearch: {},
            onOpenWorkbench: { _ in }
        )

        XCTAssertEqual(controller.visualCheckWidgetLayoutOverride, .list)
        XCTAssertEqual(controller.visualCheckWidgetTabOverride, .all)
        XCTAssertEqual(controller.focusCoordinator.forcedHoverID, "quickCapture")
        controller.hide()
    }
}
