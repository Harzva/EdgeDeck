import EdgeDeckCore
import Foundation
import XCTest

final class EdgeWidgetDeckModelTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "io.edgedeck.tests.widgetdeck.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() {
        if let suiteName {
            defaults?.removePersistentDomain(forName: suiteName)
        }
        defaults = nil
        suiteName = nil
        super.tearDown()
    }

    // MARK: - 1. Tab & Layout Mode Normalization

    func testTabAndLayoutNormalizationFallbacks() {
        XCTAssertEqual(EdgeWidgetDeckTab.allCases.count, 6)
        XCTAssertEqual(EdgeWidgetDeckTab.normalize("all"), .all)
        XCTAssertEqual(EdgeWidgetDeckTab.normalize("favorites"), .favorites)
        XCTAssertEqual(EdgeWidgetDeckTab.normalize("pinned"), .favorites)
        XCTAssertEqual(EdgeWidgetDeckTab.normalize("system"), .system)
        XCTAssertEqual(EdgeWidgetDeckTab.normalize("ai"), .ai)
        XCTAssertEqual(EdgeWidgetDeckTab.normalize("workspace"), .workspace)
        XCTAssertEqual(EdgeWidgetDeckTab.normalize("tools"), .workspace)
        XCTAssertEqual(EdgeWidgetDeckTab.normalize("connector"), .connector)
        XCTAssertEqual(EdgeWidgetDeckTab.normalize("unknown-future-tab"), .all)
        XCTAssertEqual(EdgeWidgetDeckTab.normalize(nil), .all)

        XCTAssertEqual(EdgeWidgetLayoutMode.normalize("grid"), .grid)
        XCTAssertEqual(EdgeWidgetLayoutMode.normalize("list"), .list)
        XCTAssertEqual(EdgeWidgetLayoutMode.normalize("bogus"), .grid)
        XCTAssertEqual(EdgeWidgetLayoutMode.normalize(nil), .grid)
    }

    // MARK: - 2. 5-Tier Deterministic Category Resolver & Loose Manifest Decoding

    func testCategoryResolverCoversBuiltInsAllKnownExtensionsAndFallbacks() throws {
        // Tier 1: Built-in widgets
        XCTAssertEqual(EdgeWidgetCategoryResolver.category(for: .systemPulse), .system)
        XCTAssertEqual(EdgeWidgetCategoryResolver.category(for: .quickCapture), .workspace)
        XCTAssertEqual(EdgeWidgetCategoryResolver.category(for: .starterGuide), .workspace)
        XCTAssertEqual(EdgeWidgetCategoryResolver.category(for: .extensions), .workspace)

        // Tier 2: Loose manifest.categoryRaw JSON decoding (valid + unknown future value never crashes)
        let validJSON = """
        {"id":"custom-monitor","name":"Custom","version":"1.0.0","category":"system","actions":[]}
        """.data(using: .utf8)!
        let validManifest = try JSONDecoder().decode(EdgeExtensionManifest.self, from: validJSON)
        XCTAssertEqual(validManifest.categoryRaw, "system")
        XCTAssertEqual(EdgeWidgetCategoryResolver.category(for: validManifest), .system)

        let unknownCategoryJSON = """
        {"id":"future-gadget","name":"Future Gadget","version":"1.0.0","category":"quantum_v99","actions":[]}
        """.data(using: .utf8)!
        let unknownManifest = try JSONDecoder().decode(EdgeExtensionManifest.self, from: unknownCategoryJSON)
        XCTAssertEqual(unknownManifest.categoryRaw, "quantum_v99")
        XCTAssertEqual(EdgeWidgetCategoryResolver.category(for: unknownManifest), .workspace)

        // Tier 3: Representative coverage across all 21 real local extensions
        let expected: [(String, EdgeWidgetCategory)] = [
            ("system-controls", .system),
            ("mac-task-manager", .system),
            ("mac-activity-heatmap", .system),
            ("mac-spaces-windows", .system),
            ("mac-health-doctor", .system),
            ("agent-quotas", .ai),
            ("agent-sessions-radar", .ai),
            ("multi-home-accounts", .ai),
            ("colab-gpu-monitor", .ai),
            ("gpu-servers", .ai),
            ("clipboard-history", .workspace),
            ("project-discovery", .workspace),
            ("html-workbench-radar", .workspace),
            ("github-repo-radar", .workspace),
            ("devspace-roots", .workspace),
            ("context-press", .workspace),
            ("botstudio-bridge", .connector),
            ("taskline-bridge", .connector),
            ("proxy-rules-radar", .connector),
            ("uu-port-hub", .connector),
            ("wemediabot", .connector),
            ("wx-channels-hub", .connector),
        ]
        for (extID, category) in expected {
            XCTAssertEqual(
                EdgeWidgetCategoryResolver.resolveExtensionCategory(id: extID),
                category,
                "Unexpected category for \(extID)"
            )
        }

        // Tier 4: Bilingual keyword heuristics
        XCTAssertEqual(
            EdgeWidgetCategoryResolver.resolveExtensionCategory(id: "x1", name: "本地 GPU 显存监控"),
            .ai
        )
        XCTAssertEqual(
            EdgeWidgetCategoryResolver.resolveExtensionCategory(id: "x2", name: "代理规则分流面板"),
            .connector
        )
        XCTAssertEqual(
            EdgeWidgetCategoryResolver.resolveExtensionCategory(id: "x3", name: "本机健康巡检"),
            .system
        )

        // Tier 5: Deterministic fallback to .workspace
        XCTAssertEqual(
            EdgeWidgetCategoryResolver.resolveExtensionCategory(id: "mystery-box", name: "Mystery"),
            .workspace
        )
    }

    // MARK: - 3. Subset-Safe Relative Anchor Splicer

    func testOrderSplicerPreservesHiddenCategoriesRelativeOrder() {
        let global = ["sys-1", "ai-1", "tool-1", "ai-2", "conn-1", "ai-3", "sys-2"]
        let aiSubset = ["ai-1", "ai-2", "ai-3"]

        // Move ai-3 before ai-1 inside the AI subset
        let movedBefore = EdgeWidgetOrderSplicer.spliceReorder(
            draggedID: "ai-3",
            beforeTargetID: "ai-1",
            visibleSubsetIDs: aiSubset,
            globalOrderedIDs: global
        )
        XCTAssertEqual(movedBefore, ["sys-1", "ai-3", "ai-1", "tool-1", "ai-2", "conn-1", "sys-2"])
        // Verify non-AI items kept exact relative order
        XCTAssertEqual(
            movedBefore.filter { !$0.hasPrefix("ai-") },
            ["sys-1", "tool-1", "conn-1", "sys-2"]
        )

        // Move ai-1 to tail of the AI subset (should land immediately after ai-3, BEFORE sys-2)
        let movedTail = EdgeWidgetOrderSplicer.spliceReorder(
            draggedID: "ai-1",
            beforeTargetID: nil,
            visibleSubsetIDs: aiSubset,
            globalOrderedIDs: global
        )
        XCTAssertEqual(movedTail, ["sys-1", "tool-1", "ai-2", "conn-1", "ai-3", "ai-1", "sys-2"])
    }

    // MARK: - 4. Single-Open Accordion & Pinned Hero Cap

    func testExclusiveExpandAndPinnedHeroLimit() {
        let allIDs = ["systemPulse", "quickCapture", "ext:a", "ext:b", "ext:c"]
        var prefs: [String: EdgeWidgetFocusItemPreference] = [
            "systemPulse": EdgeWidgetFocusItemPreference(id: "systemPulse", isPinned: true, expandPolicy: .pinnedOpen, sortOrder: 0),
            "quickCapture": EdgeWidgetFocusItemPreference(id: "quickCapture", isPinned: false, expandPolicy: .pinnedOpen, sortOrder: 0),
            "ext:a": EdgeWidgetFocusItemPreference(id: "ext:a", isPinned: false, expandPolicy: .hover, sortOrder: 1),
        ]

        // Expanding ext:a in single-expand mode collapses unpinned quickCapture but preserves pinned systemPulse
        prefs = EdgeWidgetOrdering.setExclusiveExpand(id: "ext:a", allIDs: allIDs, preferences: prefs)
        XCTAssertEqual(prefs["systemPulse"]?.expandPolicy, .pinnedOpen)
        XCTAssertEqual(prefs["quickCapture"]?.expandPolicy, .hover)
        XCTAssertEqual(prefs["ext:a"]?.expandPolicy, .pinnedOpen)

        // Hero cap: 3 pinned+expanded cards get trimmed to maxPinnedHeroExpanded (2), keeping preferredKeepID
        var heroPrefs: [String: EdgeWidgetFocusItemPreference] = [
            "systemPulse": EdgeWidgetFocusItemPreference(id: "systemPulse", isPinned: true, expandPolicy: .pinnedOpen, sortOrder: 0),
            "quickCapture": EdgeWidgetFocusItemPreference(id: "quickCapture", isPinned: true, expandPolicy: .pinnedOpen, sortOrder: 1),
            "ext:a": EdgeWidgetFocusItemPreference(id: "ext:a", isPinned: true, expandPolicy: .pinnedOpen, sortOrder: 2),
        ]
        heroPrefs = EdgeWidgetOrdering.enforcePinnedHeroLimit(
            orderedIDs: allIDs,
            preferences: heroPrefs,
            preferredKeepID: "ext:a",
            maxExpanded: EdgeWidgetOrdering.maxPinnedHeroExpanded
        )
        let expandedCount = heroPrefs.values.filter { $0.isPinned && $0.expandPolicy == .pinnedOpen }.count
        XCTAssertEqual(expandedCount, EdgeWidgetOrdering.maxPinnedHeroExpanded)
        XCTAssertEqual(heroPrefs["ext:a"]?.expandPolicy, .pinnedOpen)
    }

    // MARK: - 5. 4-Level Escape Chain

    func testFourLevelEscapeActionResolution() {
        XCTAssertEqual(
            EdgeDrawerEscapeAction.resolve(searchText: "gpu", focusedDetailWidgetID: "ext:a", isCustomizing: true),
            .clearSearch
        )
        XCTAssertEqual(
            EdgeDrawerEscapeAction.resolve(searchText: "   ", focusedDetailWidgetID: "ext:a", isCustomizing: true),
            .exitDetailFocus
        )
        XCTAssertEqual(
            EdgeDrawerEscapeAction.resolve(searchText: "", focusedDetailWidgetID: nil, isCustomizing: true),
            .exitCustomizing
        )
        XCTAssertEqual(
            EdgeDrawerEscapeAction.resolve(searchText: "", focusedDetailWidgetID: nil, isCustomizing: false),
            .closeDrawer
        )
    }

    // MARK: - 6. Backward-Compatible Preferences Persistence

    @MainActor
    func testPreferencesBackwardCompatibleDefaultsAndPersistence() {
        // Fresh/legacy defaults with none of the new keys set
        let prefs = EdgeDeckPreferences(defaults: defaults)
        XCTAssertEqual(prefs.lastSelectedWidgetTabRaw, "all")
        XCTAssertEqual(prefs.widgetLayoutMode, .grid)
        XCTAssertTrue(prefs.widgetGroupedView)
        XCTAssertTrue(prefs.widgetSingleExpand)

        // Mutate & verify persistence across reload
        prefs.lastSelectedWidgetTabRaw = "ai"
        prefs.widgetLayoutMode = .list
        prefs.widgetGroupedView = false
        prefs.widgetSingleExpand = false

        let reloaded = EdgeDeckPreferences(defaults: defaults)
        XCTAssertEqual(reloaded.lastSelectedWidgetTabRaw, "ai")
        XCTAssertEqual(reloaded.widgetLayoutMode, .list)
        XCTAssertFalse(reloaded.widgetGroupedView)
        XCTAssertFalse(reloaded.widgetSingleExpand)

        // Invalid raw tab normalizes cleanly back to "all"
        reloaded.lastSelectedWidgetTabRaw = "not-a-valid-tab"
        XCTAssertEqual(reloaded.lastSelectedWidgetTabRaw, "all")
    }
}
