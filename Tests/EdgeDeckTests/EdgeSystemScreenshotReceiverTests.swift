import AppKit
import EdgeDeckCore
import ImageIO
import XCTest
@testable import EdgeDeck

final class EdgeSystemScreenshotReceiverTests: XCTestCase {
    private func png(comment: String?) throws -> Data {
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ))
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
        var properties: [CFString: Any] = [:]
        if let comment { properties[kCGImagePropertyExifDictionary] = [kCGImagePropertyExifUserComment: comment] }
        CGImageDestinationAddImage(destination, try XCTUnwrap(rep.cgImage), properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    func testRequiresCompletePNGWithNativeMarker() throws {
        let valid = try png(comment: "Screenshot")
        XCTAssertTrue(EdgeSystemScreenshotReceiver.isSystemScreenshot(valid))
        XCTAssertFalse(EdgeSystemScreenshotReceiver.isSystemScreenshot(try png(comment: nil)))
        XCTAssertFalse(EdgeSystemScreenshotReceiver.isSystemScreenshot(try png(comment: "not a Screenshot")))
        XCTAssertFalse(EdgeSystemScreenshotReceiver.isSystemScreenshot(valid.prefix(24)))
    }

    @MainActor
    func testOnlyOneFreshSuccessfulCaptureCanReachTheShelf() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let media = root.appendingPathComponent("Media", isDirectory: true)
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        let paths = EdgeAppPaths(baseURL: root.appendingPathComponent("Local"), homeDirectoryURL: root)
        try paths.configureMediaLocation(at: media)
        let suite = "io.edgedeck.test.receiver.\(UUID())"
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        prefs.set("clipboard", forKey: "target-screenshot")
        let store = EdgeScreenshotShelfStore(paths: paths, preferences: EdgeDeckPreferences(defaults: prefs),
                                             systemScreencaptureDefaults: prefs)
        var events = 0
        store.refreshNow()
        store.onNewScreenshotsDetected = { events += $0.count }
        let receiver = EdgeSystemScreenshotReceiver(store: store, defaults: prefs, board: board)
        let shot = try png(comment: "Screenshot")
        func put(_ data: Data, extra: [NSPasteboard.PasteboardType] = []) {
            board.declareTypes([.png] + extra, owner: nil)
            XCTAssertTrue(board.setData(data, forType: .png))
        }
        receiver.begin(1)
        put(shot)
        receiver.finish(1, success: true) // opt-in off
        prefs.set(true, forKey: EdgeSystemScreenshotReceiver.enabledKey)
        receiver.begin(2)
        receiver.finish(2, success: true) // old content
        receiver.begin(3)
        put(shot)
        receiver.finish(3, success: false)
        receiver.begin(4)
        put(shot)
        put(shot)
        receiver.finish(4, success: true)
        receiver.begin(5)
        put(shot, extra: [.init("org.nspasteboard.ConcealedType")])
        receiver.finish(5, success: true)
        receiver.begin(6)
        put(try png(comment: nil))
        receiver.finish(6, success: true)
        receiver.begin(7)
        receiver.begin(8)
        put(shot)
        receiver.finish(7, success: true)
        receiver.finish(8, success: true)
        prefs.set("file", forKey: "target-screenshot")
        receiver.begin(9)
        put(shot)
        receiver.finish(9, success: true)
        XCTAssertEqual(events, 0)
        XCTAssertTrue(store.items.isEmpty)
        prefs.set("clipboard", forKey: "target-screenshot")
        receiver.begin(10)
        put(shot)
        let count = board.changeCount
        receiver.finish(10, success: true)
        receiver.finish(10, success: true)
        store.refreshNow()
        XCTAssertEqual(events, 1)
        XCTAssertEqual(store.items.count, 1)
        let item = try XCTUnwrap(store.items.first)
        XCTAssertEqual(item.url.deletingLastPathComponent().path, media.appendingPathComponent("Screenshots/System").path)
        XCTAssertEqual(try Data(contentsOf: item.url), shot)
        XCTAssertEqual(board.changeCount, count)
        try FileManager.default.moveItem(at: media, to: root.appendingPathComponent("Disconnected"))
        XCTAssertThrowsError(try store.saveSystemScreenshotPNG(shot))
        XCTAssertFalse(FileManager.default.fileExists(atPath: media.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.baseURL.appendingPathComponent("Screenshots/System").path))
        XCTAssertEqual(store.items.count, 1)
    }
}
