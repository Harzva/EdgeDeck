import Foundation
import XCTest
@testable import EdgeDeckCore

final class EdgeVerticalDeckSwapTests: XCTestCase {
    @MainActor
    func testRoleSwapPreservesPhysicalEdgesAndRestoresAfterTwoSwaps() throws {
        let suite = "EdgeDeck.VerticalSwap.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = EdgeDeckPreferences(defaults: defaults)
        preferences.setSideRailWidth(.left, width: 298)
        preferences.setSideRailWidth(.right, width: 389)
        preferences.setSideExpandedWidth(.left, width: 910)
        preferences.setSideExpandedWidth(.right, width: 480)
        preferences.setSidePinned(.left, pinned: true)
        preferences.setSideEnabled(.right, enabled: false)
        preferences.setSideEdgeTriggerEnabled(.left, enabled: false)
        preferences.setDisplayBinding(for: .left, displayID: "display-left")
        preferences.setDisplayBinding(for: .right, displayID: "display-right")
        let before = preferences.sideConfigs
        let bindings = preferences.displayBindings
        let skinOverrides = preferences.edgeSkinOverrides
        let islandEnabled = preferences.dynamicIslandEnabled
        let dockSide = preferences.dockSide

        preferences.swapVerticalDeckRoles()
        let left = preferences.config(for: .left)
        let right = preferences.config(for: .right)
        XCTAssertEqual(left.role, .widgetDeck)
        XCTAssertEqual(right.role, .workspaceDock)
        XCTAssertEqual(left.railWidth, 389)
        XCTAssertEqual(right.railWidth, 298)
        XCTAssertEqual(right.expandedWidth, 910)
        XCTAssertTrue(left.enabled)
        XCTAssertFalse(right.enabled)
        XCTAssertTrue(left.pinned)
        XCTAssertFalse(left.edgeTriggerEnabled)
        XCTAssertEqual(preferences.config(for: .top), before[.top])
        XCTAssertEqual(preferences.displayBindings, bindings)
        XCTAssertEqual(preferences.edgeSkinOverrides, skinOverrides)
        XCTAssertEqual(preferences.dynamicIslandEnabled, islandEnabled)
        XCTAssertEqual(preferences.dockSide, dockSide)
        XCTAssertNil(preferences.preferredWorkspaceSide(), "A closed workspace must not be automatically re-enabled")
        XCTAssertEqual(EdgeDeckPreferences(defaults: defaults).sideConfigs, preferences.sideConfigs)

        preferences.swapVerticalDeckRoles()
        XCTAssertEqual(preferences.sideConfigs, before)
        XCTAssertEqual(preferences.preferredWorkspaceSide(), .left)
        XCTAssertEqual(EdgeDeckPreferences(defaults: defaults).sideConfigs, before)
    }

    @MainActor
    func testWorkspaceRoutingFollowsSwappedRole() throws {
        let suite = "EdgeDeck.VerticalSwapRoute.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = EdgeDeckPreferences(defaults: defaults)
        XCTAssertEqual(preferences.preferredWorkspaceSide(), .left)
        preferences.swapVerticalDeckRoles()
        XCTAssertEqual(preferences.preferredWorkspaceSide(), .right)
        preferences.swapVerticalDeckRoles()
        XCTAssertEqual(preferences.preferredWorkspaceSide(), .left)
    }

    @MainActor
    func testFixedItemsMoveWithoutChangingTheirIdentityOrMetadata() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("pins.json")
        let links = root.appendingPathComponent("links")
        let seed = EdgePinnedDockStore(fileURL: file, linksDirectoryURL: links)
        _ = try seed.pin(urlString: "https://example.com/left", title: "Left", side: .left, preferredWidth: 850)
        _ = try seed.pin(urlString: "https://example.com/right", title: "Right", side: .right)
        _ = try seed.pin(urlString: "https://example.com/top", title: "Top", side: .top)
        // Compare the persisted baseline, whose dates use the pre-existing
        // ISO8601 whole-second representation. Also verify exact file recovery.
        let originalData = try Data(contentsOf: file)
        let store = EdgePinnedDockStore(fileURL: file, linksDirectoryURL: links)
        let original = store.items
        try store.swapVerticalDeckItems()
        let swapped = store.items
        XCTAssertEqual(swapped.map(\.id), original.map(\.id))
        XCTAssertEqual(swapped.map(\.side), original.map { $0.side == .left ? .right : ($0.side == .right ? .left : .top) })
        for (old, new) in zip(original, swapped) {
            var expected = old
            expected.side = new.side
            XCTAssertEqual(expected, new)
        }
        XCTAssertEqual(EdgePinnedDockStore(fileURL: file, linksDirectoryURL: links).items, swapped)
        try store.swapVerticalDeckItems()
        XCTAssertEqual(store.items, original)
        XCTAssertEqual(EdgePinnedDockStore(fileURL: file, linksDirectoryURL: links).items, original)
        XCTAssertEqual(try Data(contentsOf: file), originalData)
    }

    @MainActor
    func testPinPersistenceFailureLeavesInMemoryItemsUnchanged() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("pins.json")
        let store = EdgePinnedDockStore(fileURL: file, linksDirectoryURL: root.appendingPathComponent("links"))
        _ = try store.pin(urlString: "https://example.com/test", side: .left)
        let before = store.items
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        XCTAssertThrowsError(try store.swapVerticalDeckItems())
        XCTAssertEqual(store.items, before)
    }
}
