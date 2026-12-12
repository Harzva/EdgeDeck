import AppKit
import SwiftUI
import XCTest
@testable import EdgeDeck
@testable import EdgeDeckCore

@MainActor
final class EdgeDynamicIslandTriEdgeTests: XCTestCase {

    func testIslandTracksEntryAndExitWithoutArmingMotionPreview() throws {
        _ = NSApplication.shared
        let view = EdgeDynamicIslandContainerView(frame: NSRect(x: 0, y: 0, width: 320, height: 30))
        view.updateTrackingAreas()
        let tracking = try XCTUnwrap(view.trackingAreas.first { $0.owner === view })
        XCTAssertTrue(tracking.options.contains(.mouseEnteredAndExited))
        XCTAssertFalse(tracking.options.contains(.mouseMoved))
        XCTAssertTrue(view.registeredDraggedTypes.contains(.fileURL))
    }

    func testIslandAcceptsTheFirstClickWhileAnotherAppIsActive() {
        _ = NSApplication.shared
        let view = EdgeDynamicIslandHostingView(rootView: AnyView(EmptyView()))
        XCTAssertTrue(view.acceptsFirstMouse(for: nil))
    }

    func testIslandFocalAvatarAndBannerCropsFollowAlignmentAcrossTriEdgeTopSkins() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let bundledRoot = repoRoot.appendingPathComponent("bundled-skins", isDirectory: true)
        let suiteName = "io.edgedeck.tests.island-triedge.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("edgedeck-island-triedge-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let paths = EdgeAppPaths(baseURL: tempRoot, homeDirectoryURL: tempRoot)
        let prefs = EdgeDeckPreferences(defaults: defaults)
        prefs.triEdgeSkinLinkingEnabled = true

        let store = EdgeSkinStore(paths: paths, preferences: prefs, bundledSearchRoots: [bundledRoot])
        let cache = EdgeSkinBackgroundCache()

        // Verify 3 distinct tri-edge sets resolve their top partner skins and produce crisp focal crops
        let pairs: [(base: String, expectedTop: String, expectedSet: String)] = [
            ("ninja-gale-spiral", "kakashi-chidori-mist", "木叶第七班"),
            ("nezha-lotus-flame", "yangjian-celestial-eye", "国漫神话封神"),
            ("hanli-jade-sword", "yinyue-silver-fox", "凡人青元仙途"),
        ]

        for pair in pairs {
            store.selectSkin(id: pair.base)
            let topSkin = store.resolvedSkin(for: .top)
            XCTAssertEqual(topSkin.id, pair.expectedTop)
            XCTAssertEqual(store.triEdgeSet(containing: pair.base)?.setName, pair.expectedSet)

            let avatar = try XCTUnwrap(cache.islandAvatarImage(for: topSkin, skinStore: store))
            let banner = try XCTUnwrap(cache.islandBannerImage(for: topSkin, skinStore: store))

            // Avatar crop must be square (aspect ~1:1) for the circular badge
            XCTAssertGreaterThan(avatar.size.width, 40)
            XCTAssertEqual(avatar.size.width, avatar.size.height, accuracy: 2.0)

            // Banner crop must be wider than tall (unclipped character hero frame)
            XCTAssertGreaterThan(banner.size.width, banner.size.height)
        }

        // Skin without background image cleanly returns nil so view renders gradient fallback emblem
        XCTAssertNil(cache.islandAvatarImage(for: EdgeSkinPresets.obsidian, skinStore: store))
        XCTAssertNil(cache.islandBannerImage(for: EdgeSkinPresets.obsidian, skinStore: store))
    }
}
