import Foundation
import EdgeDeckCore
import XCTest
@testable import EdgeDeck

final class EdgeScreenshotMediaFilterTests: XCTestCase {
    private func staged(_ name: String, kind: EdgeStagingItemKind, pinned: Bool = false) -> EdgeStagingItem {
        let root = URL(fileURLWithPath: "/tmp/edgedeck-media-filter-fixture", isDirectory: true)
        return EdgeStagingItem(kind: kind, filename: name, fileURL: root.appendingPathComponent(name), sandboxDirectoryURL: root, isPinned: pinned)
    }
    private func screenshot(_ source: EdgeScreenshotSource) -> EdgeScreenshotItem {
        EdgeScreenshotItem(url: URL(fileURLWithPath: "/tmp/\(source.rawValue).png"), source: source, fileSizeBytes: 10, modifiedAt: Date(), pixelWidth: 1, pixelHeight: 1)
    }
    func testExactlyThreePrimaryMediaFiltersInDisplayOrder() {
        XCTAssertEqual(EdgeScreenshotFilter.allCases.map(\.displayName), ["全部", "图片", "视频"])
        let items = [staged("still.png", kind: .image), staged("animated.gif", kind: .image), staged("clip.mp4", kind: .file), staged("movie.mov", kind: .file), staged("sound.mp3", kind: .file), staged("document.html", kind: .html), staged("notes.txt", kind: .textSnippet)]
        XCTAssertEqual(items.filter { EdgeScreenshotFilter.images.includes($0) }.map(\.filename), ["still.png", "animated.gif"])
        XCTAssertEqual(items.filter { EdgeScreenshotFilter.recordings.includes($0) }.map(\.filename), ["clip.mp4", "movie.mov"])
        XCTAssertEqual(EdgeScreenshotFilter.all.count(images: 4, staged: items, recordings: 2), 13)
        XCTAssertEqual(EdgeScreenshotFilter.images.count(images: 4, staged: items, recordings: 2), 6)
        XCTAssertEqual(EdgeScreenshotFilter.recordings.count(images: 4, staged: items, recordings: 2), 4)
    }
    func testRecorderNavigationDoesNotChangeMediaFilter() {
        var state = EdgeScreenshotShelfNavigation(filter: .images)
        state.openRecorder()
        XCTAssertTrue(state.isRecorderPresented)
        XCTAssertEqual(state.filter, .images)
        state.closeRecorder()
        XCTAssertFalse(state.isRecorderPresented)
        XCTAssertEqual(state.filter, .images)
        state.openRecorder()
        state.browse(.recordings)
        XCTAssertFalse(state.isRecorderPresented)
        XCTAssertEqual(state.filter, .recordings)
        XCTAssertFalse(EdgeRecorderPanelMode.library.showsCaptureControls)
        XCTAssertTrue(EdgeRecorderPanelMode.library.showsSavedVideos)
        XCTAssertTrue(EdgeRecorderPanelMode.capture.showsCaptureControls)
        XCTAssertFalse(EdgeRecorderPanelMode.capture.showsSavedVideos)
    }

    func testSourceTagsAreDerivedWithoutChangingStoredItems() {
        XCTAssertTrue(EdgeScreenshotSmartTag.screenshots.includes(screenshot(.systemNonTCC), tagIDs: []))
        XCTAssertFalse(EdgeScreenshotSmartTag.screenshots.includes(screenshot(.imported), tagIDs: []))
        XCTAssertTrue(EdgeScreenshotSmartTag.imported.includes(screenshot(.imported), tagIDs: []))
        XCTAssertTrue(EdgeScreenshotSmartTag.pinned.includes(screenshot(.pinned), tagIDs: []))
        XCTAssertTrue(EdgeScreenshotSmartTag.pinned.includes(screenshot(.imported), tagIDs: ["existing-user-tag"]))
        XCTAssertFalse(EdgeScreenshotSmartTag.pinned.includes(screenshot(.imported), tagIDs: []))
        XCTAssertTrue(EdgeScreenshotSmartTag.imported.includes(staged("clip.mp4", kind: .file)))
        XCTAssertFalse(EdgeScreenshotSmartTag.screenshots.includes(staged("still.png", kind: .image)))
        XCTAssertTrue(EdgeScreenshotSmartTag.pinned.includes(staged("still.png", kind: .image, pinned: true)))
    }
}
