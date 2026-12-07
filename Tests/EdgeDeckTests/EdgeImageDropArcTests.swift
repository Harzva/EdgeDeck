import AppKit
import EdgeDeckCore
import UniformTypeIdentifiers
import XCTest
@testable import EdgeDeck

final class EdgeImageDropArcTests: XCTestCase {
    @MainActor
    func testImageMenuUsesAdvertisedTypesWithoutReadingPixels() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        pasteboard.declareTypes([.png], owner: nil)
        XCTAssertTrue(EdgeImageDropArcController.offersImageActions(for: pasteboard))

        pasteboard.declareTypes([.string], owner: nil)
        pasteboard.setString("A text drag", forType: .string)
        XCTAssertFalse(EdgeImageDropArcController.offersImageActions(for: pasteboard))
    }

    @MainActor
    func testImageMenuPreservesOrdinaryFileAndMixedDrags() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let image = NSURL(fileURLWithPath: "/example/image.jpeg")
        let document = NSURL(fileURLWithPath: "/example/document.pdf")

        XCTAssertTrue(pasteboard.writeObjects([image]))
        XCTAssertTrue(EdgeImageDropArcController.offersImageActions(for: pasteboard))

        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.writeObjects([image, document]))
        XCTAssertFalse(EdgeImageDropArcController.offersImageActions(for: pasteboard))
    }

    @MainActor
    func testOfferedActionsDistinguishImageAndDocumentPromises() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let delegate = TestPromiseDelegate()
        let image = NSFilePromiseProvider(fileType: UTType.jpeg.identifier, delegate: delegate)
        let document = NSFilePromiseProvider(fileType: UTType.pdf.identifier, delegate: delegate)

        XCTAssertTrue(pasteboard.writeObjects([image]))
        XCTAssertTrue(EdgeImageDropArcController.offersImageActions(for: pasteboard))

        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.writeObjects([document]))
        XCTAssertFalse(EdgeImageDropArcController.offersImageActions(for: pasteboard))
    }

    @MainActor
    func testDropUsesTheReleasePositionAndOnlyOffersAvailableActions() {
        let size = EdgeImageDropArcView.panelSize
        let savePoint = center(of: .saveImage, in: size)
        let claudePoint = center(of: .attachToClaude, in: size)
        let neutral = CGPoint(x: 0, y: size.height / 2)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        var drops: [EdgeImageDropAction] = []
        let arc = EdgeImageDropArcSurface(actions: [.saveImage, .attachToClaude]) { action, _, _ in
            drops.append(action)
            return true
        }

        XCTAssertLessThan(savePoint.y, claudePoint.y)
        XCTAssertFalse(arc.updateDrag(at: CGPoint(x: 12, y: neutral.y - 3)))
        XCTAssertFalse(arc.updateDrag(at: CGPoint(x: 12, y: neutral.y + 3)))
        XCTAssertFalse(arc.updateDrag(at: CGPoint(x: size.width * 0.70, y: neutral.y)))
        XCTAssertTrue(arc.updateDrag(at: claudePoint))
        XCTAssertTrue(drops.isEmpty)
        XCTAssertFalse(arc.performDrop(pasteboard, at: neutral))
        XCTAssertTrue(arc.performDrop(pasteboard, at: savePoint))
        XCTAssertEqual(drops, [.saveImage])

        let saveOnly = EdgeImageDropArcSurface(actions: [.saveImage]) { _, _, _ in true }
        XCTAssertFalse(saveOnly.updateDrag(at: claudePoint))
        XCTAssertFalse(saveOnly.performDrop(pasteboard, at: claudePoint))
        XCTAssertTrue(saveOnly.performDrop(pasteboard, at: savePoint))
    }

    @MainActor
    func testRawImageDroppedOnSaveReachesTheImageShelf() async throws {
        _ = NSApplication.shared
        let name = "io.edgedeck.tests.image-arc.\(UUID().uuidString)"
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        let paths = EdgeAppPaths(baseURL: root, homeDirectoryURL: root)
        let prefs = EdgeDeckPreferences(defaults: defaults)
        let store = EdgeScreenshotShelfStore(paths: paths, preferences: prefs)
        let controller = EdgeImageDropArcController(screenshotStore: store, paths: paths)
        let pasteboard = NSPasteboard.withUniqueName()
        defer {
            controller.resetFeedback()
            pasteboard.releaseGlobally()
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: root)
        }

        let base64 = "iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAYAAABytg0kAAAAFElEQVR4nGOQifj/3yXv+38GGAMAVQQKNT9DjCAAAAAASUVORK5CYII="
        let image = try XCTUnwrap(Data(base64Encoded: base64))
        pasteboard.declareTypes([.png], owner: nil)
        XCTAssertTrue(pasteboard.setData(image, forType: .png))

        let arc = try XCTUnwrap(controller.surface(for: pasteboard))
        let savePoint = center(of: .saveImage, in: arc.size)
        XCTAssertTrue(arc.performDrop(pasteboard, at: savePoint))

        for _ in 0..<30 where store.importedItems.isEmpty {
            try await Task.sleep(for: .milliseconds(20))
        }
        let saved = try XCTUnwrap(store.importedItems.first)
        XCTAssertEqual(store.importedItems.count, 1)
        XCTAssertTrue(saved.url.path.hasPrefix(store.effectiveImportedDirectory.path + "/"))
        XCTAssertEqual(saved.url.pathExtension, "png")
    }

    @MainActor
    private func center(of action: EdgeImageDropAction, in size: CGSize) -> CGPoint {
        let bounds = EdgeImageDropArcView.path(for: action, in: size).boundingRect
        return CGPoint(x: bounds.midX, y: bounds.midY)
    }
}

private final class TestPromiseDelegate: NSObject, NSFilePromiseProviderDelegate {
    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        "fixture.\(UTType(fileType)?.preferredFilenameExtension ?? "dat")"
    }

    nonisolated func filePromiseProvider(
        _ filePromiseProvider: NSFilePromiseProvider,
        writePromiseTo url: URL,
        completionHandler: @escaping (Error?) -> Void
    ) {
        XCTFail("Hover must not request the promised file")
        completionHandler(CocoaError(.userCancelled))
    }
}
