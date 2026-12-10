import AppKit
import EdgeDeckCore
import Foundation
import XCTest

final class EdgeScreenshotShelfInteractionTests: XCTestCase {
    private func makeTempRoot(_ name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("EdgeScreenshotShelfInteractionTests-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makePNGData(width: Int, height: Int) throws -> Data {
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ), let data = rep.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "EdgeScreenshotShelfInteractionTests", code: 1)
        }
        return data
    }

    @MainActor
    private func makeIsolatedStore(
        root: URL
    ) throws -> (store: EdgeScreenshotShelfStore, paths: EdgeAppPaths, defaultsSuite: String, scSuite: String) {
        let fakeHome = root.appendingPathComponent("Home", isDirectory: true)
        let appBase = fakeHome.appendingPathComponent("Library/Application Support/EdgeDeck", isDirectory: true)
        let paths = EdgeAppPaths(baseURL: appBase, homeDirectoryURL: fakeHome)
        try paths.ensureCoreDirectories()

        let suite = "io.edgedeck.shelf.int.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let scSuite = "io.edgedeck.shelf.sc.\(UUID().uuidString)"
        let scDefaults = try XCTUnwrap(UserDefaults(suiteName: scSuite))
        let prefs = EdgeDeckPreferences(defaults: defaults)
        let store = EdgeScreenshotShelfStore(paths: paths, preferences: prefs, systemScreencaptureDefaults: scDefaults)
        return (store, paths, suite, scSuite)
    }

    @MainActor
    func testPinDeduplicatesOriginAndUnpinRestoresWithoutLosingFiles() throws {
        let tempRoot = try makeTempRoot("pin-unpin")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let env = try makeIsolatedStore(root: tempRoot)
        defer {
            UserDefaults.standard.removePersistentDomain(forName: env.defaultsSuite)
            UserDefaults.standard.removePersistentDomain(forName: env.scSuite)
        }

        let importedDir = env.paths.screenshotsImportedDirectory
        let shotA = importedDir.appendingPathComponent("alpha.png")
        let shotB = importedDir.appendingPathComponent("beta.png")
        try makePNGData(width: 120, height: 80).write(to: shotA)
        try makePNGData(width: 160, height: 90).write(to: shotB)

        // Make shotA older than shotB so we also verify pinned-first overrides recency.
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-3600)],
            ofItemAtPath: shotA.path
        )
        try FileManager.default.setAttributes(
            [.modificationDate: Date()],
            ofItemAtPath: shotB.path
        )

        env.store.refreshNow()
        XCTAssertEqual(env.store.items.map(\.filename), ["beta.png", "alpha.png"])

        let alpha = try XCTUnwrap(env.store.items.first(where: { $0.filename == "alpha.png" }))
        let pinnedAlpha = try env.store.pinScreenshot(alpha)
        XCTAssertTrue(pinnedAlpha.isPinned)

        // Original copy must be deduplicated, and pinned item must sort first.
        XCTAssertEqual(env.store.items.count, 2)
        XCTAssertEqual(env.store.items.map(\.filename), ["alpha.png", "beta.png"])
        XCTAssertTrue(env.store.items[0].isPinned)
        XCTAssertFalse(env.store.items[1].isPinned)

        let entries = EdgeScreenshotShelfStore.groupIntoShelfEntries(
            env.store.items,
            customOrderIDs: env.store.customOrderIDs
        )
        XCTAssertEqual(entries.map(\.allItems.first?.filename), ["alpha.png", "beta.png"])

        // Unpinning when original still exists removes Pinned/ duplicate and restores origin.
        let unpinned = try env.store.unpinScreenshot(pinnedAlpha)
        XCTAssertNotNil(unpinned)
        XCTAssertFalse(try XCTUnwrap(unpinned).isPinned)
        XCTAssertFalse(FileManager.default.fileExists(atPath: pinnedAlpha.url.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: shotA.path))
        XCTAssertEqual(env.store.items.count, 2)
        XCTAssertEqual(env.store.items.filter(\.isPinned).count, 0)

        // Unpinning when origin was removed moves pinned file safely into Staging/ so no image is lost.
        let beta = try XCTUnwrap(env.store.items.first(where: { $0.filename == "beta.png" }))
        let pinnedBeta = try env.store.pinScreenshot(beta)
        try FileManager.default.removeItem(at: shotB)
        let rescuedBeta = try env.store.unpinScreenshot(pinnedBeta)
        XCTAssertNotNil(rescuedBeta)
        XCTAssertEqual(rescuedBeta?.source, .staging)
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(rescuedBeta).url.path))
    }

    @MainActor
    func testMoveItemReordersWithinZoneAndCrossesPinBoundaryPersistingOrder() throws {
        let tempRoot = try makeTempRoot("reorder")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let env = try makeIsolatedStore(root: tempRoot)
        defer {
            UserDefaults.standard.removePersistentDomain(forName: env.defaultsSuite)
            UserDefaults.standard.removePersistentDomain(forName: env.scSuite)
        }

        let stagingDir = env.paths.screenshotsStagingDirectory
        let names = ["first.png", "second.png", "third.png"]
        for (idx, name) in names.enumerated() {
            let url = stagingDir.appendingPathComponent(name)
            try makePNGData(width: 100 + idx * 10, height: 100).write(to: url)
            try FileManager.default.setAttributes(
                [.modificationDate: Date().addingTimeInterval(Double(-idx * 60))],
                ofItemAtPath: url.path
            )
        }

        env.store.refreshNow()
        XCTAssertEqual(env.store.items.map(\.filename), ["first.png", "second.png", "third.png"])

        // Move "third.png" into "first.png" slot.
        let third = try XCTUnwrap(env.store.items.first(where: { $0.filename == "third.png" }))
        let first = try XCTUnwrap(env.store.items.first(where: { $0.filename == "first.png" }))
        let moveOutcome = try env.store.moveItem(sourceID: third.id, toTargetID: first.id)
        XCTAssertEqual(moveOutcome?.pinStateChanged, false)
        XCTAssertEqual(env.store.items.map(\.filename), ["third.png", "first.png", "second.png"])

        // Cross-zone drag: pin "first.png", then drag "second.png" onto pinned "first.png".
        let pinnedFirst = try env.store.pinScreenshot(first)
        let second = try XCTUnwrap(env.store.items.first(where: { $0.filename == "second.png" }))
        let crossOutcome = try env.store.moveItem(sourceID: second.id, toTargetID: pinnedFirst.id)
        XCTAssertEqual(crossOutcome?.pinStateChanged, true)
        XCTAssertEqual(crossOutcome?.movedItem.isPinned, true)
        XCTAssertEqual(env.store.items.map(\.filename), ["second.png", "first.png", "third.png"])

        // Reload a fresh store instance from disk and verify custom order survives restart.
        let defaults2 = try XCTUnwrap(UserDefaults(suiteName: env.defaultsSuite))
        let scDefaults2 = try XCTUnwrap(UserDefaults(suiteName: env.scSuite))
        let reloaded = EdgeScreenshotShelfStore(
            paths: env.paths,
            preferences: EdgeDeckPreferences(defaults: defaults2),
            systemScreencaptureDefaults: scDefaults2
        )
        reloaded.refreshNow()
        XCTAssertEqual(reloaded.items.map(\.filename), ["second.png", "first.png", "third.png"])
    }
}
