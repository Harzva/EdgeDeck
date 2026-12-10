import AppKit
import XCTest
@testable import EdgeDeckCore

final class EdgeDesktopSuiteTests: XCTestCase {
    @MainActor func testComponentsCanBeAppliedIndependentlyAndSuitesPersist() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let bundled = dir.appendingPathComponent("bundled")
        let wp = bundled.appendingPathComponent("wallpapers")
        try FileManager.default.createDirectory(at: wp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let suite = "io.edgedeck.desktop-suite.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let path = EdgeAppPaths(baseURL: dir.appendingPathComponent("profile"))
        let old = EdgeSkinPresets.all
        XCTAssertGreaterThanOrEqual(old.count, 4)
        let config = """
        {"schemaVersion":1,"sets":[
          {"setId":"legacy","setName":"Legacy","edges":{"left":"\(old[1].id)","right":"\(old[2].id)","top":"\(old[3].id)"}},
          {"setId":"desktop-fixture","setName":"Fixture","edges":{"left":"\(old[2].id)","right":"\(old[3].id)","top":"\(old[1].id)"},"wallpaper":{"id":"fixture","name":"Fixture wallpaper"}}
        ],"desktopWallpapers":[{"id":"standalone","name":"Standalone"},{"id":"missing","name":"Missing"},{"id":"symlink","name":"Symlink"},{"id":"../outside","name":"Traversal"}]}
        """
        try Data(config.utf8).write(to: bundled.appendingPathComponent("tri-edge-sets.json"))
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 40,
                    bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB,
                    bytesPerRow: 0, bitsPerPixel: 0))
        let pixelData = try XCTUnwrap(bitmap.bitmapData)
        memset(pixelData, 80, bitmap.bytesPerRow * 40)
        let jpeg = try XCTUnwrap(bitmap.representation(using: .jpeg, properties: [:]))
        let jpg = wp.appendingPathComponent("fixture.jpg")
        try jpeg.write(to: jpg)
        try jpeg.write(to: wp.appendingPathComponent("standalone.jpg"))
        try FileManager.default.createSymbolicLink(at: wp.appendingPathComponent("symlink.jpg"), withDestinationURL: jpg)
        let prefs = EdgeDeckPreferences(defaults: defaults)
        let store = EdgeSkinStore(paths: path, preferences: prefs, bundledSearchRoots: [bundled])
        XCTAssertEqual(store.triEdgeSets.count, 2)
        XCTAssertNil(store.triEdgeSets[0].wallpaper)
        XCTAssertEqual(store.desktopWallpapers.map(\.id), ["fixture", "standalone"])
        let set = store.triEdgeSets[1]

        let baseline = EdgeDockSide.allCases.map { store.resolvedSkinID(for: $0) }
        let enabled = EdgeDockSide.allCases.map { prefs.config(for: $0).enabled }
        XCTAssertTrue(store.selectEdgeSkin(id: set.edges.left, for: .left))
        XCTAssertEqual(store.resolvedSkinID(for: .left), set.edges.left)
        XCTAssertEqual(store.resolvedSkinID(for: .right), baseline[1])
        XCTAssertEqual(store.resolvedSkinID(for: .top), baseline[2])
        XCTAssertFalse(store.selectEdgeSkin(id: "invalid", for: .right))
        XCTAssertTrue(store.applySetEdges(set))
        let applied = EdgeDockSide.allCases.map { set.edges.skinID(for: $0) }
        XCTAssertEqual(EdgeDockSide.allCases.map { store.resolvedSkinID(for: $0) }, applied)
        XCTAssertEqual(EdgeDockSide.allCases.map { prefs.config(for: $0).enabled }, enabled)
        let future = EdgeDeckPreferences(defaults: defaults)
        let reloaded = EdgeSkinStore(paths: path, preferences: future, bundledSearchRoots: [bundled])
        XCTAssertEqual(EdgeDockSide.allCases.map { reloaded.resolvedSkinID(for: $0) }, applied)
        XCTAssertFalse(FileManager.default.fileExists(atPath: path.baseURL.appendingPathComponent("DesktopWallpapers").path))
        let wallpaper = try XCTUnwrap(set.wallpaper)
        let source = try XCTUnwrap(store.desktopWallpaperURL(for: wallpaper))
        let local = try EdgeDesktopWallpaperFiles.prepare(source, in: path.baseURL)
        XCTAssertEqual(try Data(contentsOf: local), jpeg)
        XCTAssertEqual(try EdgeDesktopWallpaperFiles.prepare(source, in: path.baseURL), local)
        XCTAssertNotNil(EdgeDesktopWallpaperFiles.thumbnail(for: source))
        store.resetToDefaultSkin()
        XCTAssertTrue(prefs.edgeSkinOverrides.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: local.path))
    }
}
