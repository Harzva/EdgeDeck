import AppKit
@testable import EdgeDeck
@testable import EdgeDeckCore
import Foundation
import SwiftUI
import XCTest

final class EdgeClipboardPathDockTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("edgedeck-clipboard-ui-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
        tempRoot = nil
        try super.tearDownWithError()
    }

    @MainActor
    func testClipboardPathViewsRenderCleanlyInDarkAndLight() throws {
        let dir1 = tempRoot.appendingPathComponent("edgedeck-widget-market-zh", isDirectory: true)
        let dir2 = tempRoot.appendingPathComponent("second-folder", isDirectory: true)
        try FileManager.default.createDirectory(at: dir1, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dir2, withIntermediateDirectories: true)

        let single = EdgeLocalPathExtractor.extractExistingPaths(from: dir1.path)
        let multi = EdgeLocalPathExtractor.extractExistingPaths(from: "\(dir1.path)\n\(dir2.path)")
        XCTAssertEqual(single.count, 1)
        XCTAssertEqual(multi.count, 2)

        for (scheme, appearance) in [(ColorScheme.dark, EdgeAppearanceMode.obsidian), (.light, .porcelain)] {
            for (paths, autoOn) in [(single, false), (multi, true)] {
                let host = NSHostingView(
                    rootView: VStack(spacing: 8) {
                        EdgeClipboardPathDetectionCard(
                            paths: paths,
                            autoPinEnabled: .constant(autoOn),
                            onPinAll: {},
                            onDismiss: {}
                        )
                        EdgeSearchBarPathQuickPinBar(
                            paths: paths,
                            onPin: {}
                        )
                    }
                    .frame(width: 304)
                    .environment(\.colorScheme, scheme)
                    .environment(\.edgeAppearanceMode, appearance)
                )
                host.frame = NSRect(x: 0, y: 0, width: 304, height: 220)
                host.layoutSubtreeIfNeeded()
                XCTAssertGreaterThan(host.fittingSize.height, 30)
            }
        }
    }

    @MainActor
    func testExternalDropWithRepeatedPathStringsPinsToFilesAndHighlights() throws {
        let targetDir = tempRoot.appendingPathComponent("edgedeck-widget-market-zh", isDirectory: true)
        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)

        let suiteName = "io.edgedeck.tests.dropcontroller.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let prefs = EdgeDeckPreferences(defaults: defaults)
        let store = EdgePinnedDockStore(
            fileURL: tempRoot.appendingPathComponent("pinned.json"),
            linksDirectoryURL: tempRoot.appendingPathComponent("PinnedLinks", isDirectory: true)
        )
        let controller = EdgeDrawerController(side: .left, pinnedStore: store)
        controller.attachPreferences(prefs)

        let repeated = "\(targetDir.path)/ \(targetDir.path)/"
        let handled = controller.handleExternalDrop(urls: [], strings: [repeated], destination: .files)

        XCTAssertTrue(handled)
        XCTAssertEqual(controller.lastDropDestination, .files)
        XCTAssertNotNil(store.highlightedItemID)

        let items = store.items(for: .left, filter: .files)
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items.first?.kind, .folderLink)
        XCTAssertEqual(items.first?.groupTag, "files")
        XCTAssertEqual(items.first?.id, store.highlightedItemID)
    }
}
