import AppKit
import EdgeDeckCore
import XCTest

final class EdgeScreenshotStorageTests: XCTestCase {
    @MainActor
    private func withShelf(
        _ test: (EdgeScreenshotShelfStore, URL, URL, Data) throws -> Void
    ) throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("EdgeScreenshotStorage-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let media = root.appendingPathComponent("Media", isDirectory: true)
        let custom = root.appendingPathComponent("Custom", isDirectory: true)
        let local = root.appendingPathComponent("Local", isDirectory: true)
        for directory in [media, custom, local] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let paths = EdgeAppPaths(baseURL: local, homeDirectoryURL: root)
        try paths.configureMediaLocation(at: media)
        let suite = "io.edgedeck.test.screenshot-storage.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let system = media.appendingPathComponent("Screenshots/System", isDirectory: true)
        try paths.ensureMediaDirectory(system)
        defaults.set(system.path, forKey: "location")
        let store = EdgeScreenshotShelfStore(
            paths: paths,
            preferences: EdgeDeckPreferences(defaults: defaults),
            systemScreencaptureDefaults: defaults
        )
        store.authorizeCustomImportedFolder(custom, storeBookmark: false)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ))
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        try test(store, media, custom, png)
    }

    @MainActor
    func testSystemAndCustomSourcesDoNotChangeManagedDestinations() throws {
        try withShelf { store, media, custom, png in
            let system = store.systemScreencaptureDirectory.appendingPathComponent("system.png")
            let source = custom.appendingPathComponent("custom.png")
            try png.write(to: system)
            try png.write(to: source)
            store.refreshNow()
            XCTAssertTrue(store.items.contains { $0.url == system && $0.source == .systemNonTCC })
            let readOnlyItem = try XCTUnwrap(store.items.first { $0.url == source })
            XCTAssertThrowsError(try store.deleteScreenshot(readOnlyItem))
            let imported = try store.stageDroppedImageURLs([source, system], applyAutoCopy: false)
            XCTAssertEqual(imported.count, 2)
            XCTAssertTrue(imported.allSatisfy { $0.url.path.hasPrefix(media.path + "/Screenshots/Imported/Batch-") })
            let pasteboard = NSPasteboard.withUniqueName()
            defer { pasteboard.releaseGlobally() }
            XCTAssertTrue(pasteboard.setData(png, forType: .png))
            let staged = try store.captureFromPasteboard(pasteboard)
            XCTAssertEqual(staged.url.deletingLastPathComponent(), store.paths.screenshotsStagingDirectory)
            XCTAssertTrue(EdgeScreenshotShelfStore.copyScreenshotToPasteboard(staged, pasteboard: pasteboard))
            XCTAssertNotNil(pasteboard.data(forType: .png))
            let pin = try store.pinScreenshot(staged)
            XCTAssertEqual(pin.url.deletingLastPathComponent(), store.paths.screenshotsPinnedDirectory)
            XCTAssertEqual(try Data(contentsOf: pin.url), png)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: custom.path), ["custom.png"])
            XCTAssertEqual(try Data(contentsOf: source), png)
        }
    }

    @MainActor
    func testMissingRootBlocksWritesAndPreservesHistoryAcrossRestart() throws {
        try withShelf { store, media, custom, png in
            let source = custom.appendingPathComponent("source.png")
            try png.write(to: source)
            let imported = try XCTUnwrap(store.stageDroppedImageURLs([source], applyAutoCopy: false).first)
            let pin = try store.pinScreenshot(imported)
            let before = store.items
            let order = store.customOrderIDs
            let local = store.paths.baseURL
            let metadata = local.appendingPathComponent("Screenshots/.shelf-metadata.json")
            let metadataBefore = try Data(contentsOf: metadata)
            let offline = media.deletingLastPathComponent().appendingPathComponent("Detached", isDirectory: true)
            try FileManager.default.moveItem(at: media, to: offline)
            store.refreshNow()
            XCTAssertEqual(store.items, before)
            XCTAssertNotNil(store.lastErrorMessage)
            let pasteboard = NSPasteboard.withUniqueName()
            defer { pasteboard.releaseGlobally() }
            XCTAssertTrue(pasteboard.setData(png, forType: .png))
            XCTAssertThrowsError(try store.captureFromPasteboard(pasteboard))
            XCTAssertThrowsError(try store.stageDroppedImageURLs([source], applyAutoCopy: false))
            XCTAssertThrowsError(try store.unpinScreenshot(pin))
            XCTAssertThrowsError(try store.deleteScreenshot(pin))
            XCTAssertEqual(try Data(contentsOf: metadata), metadataBefore)
            XCTAssertFalse(FileManager.default.fileExists(atPath: media.path))
            for name in ["Staging", "Pinned", "Imported"] {
                XCTAssertFalse(FileManager.default.fileExists(atPath: local.appendingPathComponent("Screenshots/" + name).path))
            }
            let reopened = EdgeScreenshotShelfStore(
                paths: store.paths, preferences: store.preferences, systemScreencaptureDefaults: store.systemScreencaptureDefaults
            )
            reopened.refreshNow()
            XCTAssertEqual(reopened.items.map(\.id), before.map(\.id))
            XCTAssertEqual(reopened.customOrderIDs, order)
            try FileManager.default.moveItem(at: offline, to: media)
            reopened.refreshNow()
            XCTAssertNil(reopened.lastErrorMessage)
            XCTAssertEqual(reopened.pinnedItems.map(\.id), [pin.id])
            XCTAssertEqual(try reopened.unpinScreenshot(pin)?.id, imported.id)
        }
    }
}
