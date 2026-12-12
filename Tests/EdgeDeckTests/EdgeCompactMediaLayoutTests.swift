import AppKit
import EdgeDeckCore
import SwiftUI
import XCTest
@testable import EdgeDeck

@MainActor
final class EdgeCompactMediaLayoutTests: XCTestCase {
    // Size the real controls in points, independent of desktop resolution.
    // Restrict the height budget to the ordinary state, never error/status text.
    func testShortcutPairAndThreeRecordingActionsFitNormalSidebar() throws {
        _ = NSApplication.shared
        let domain = "io.edgedeck.test.rows.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let prefs = EdgeDeckPreferences(defaults: defaults)
        let tmp = ProcessInfo.processInfo.environment["TMPDIR"] ?? NSTemporaryDirectory()
        let root = URL(fileURLWithPath: tmp, isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let paths = EdgeAppPaths(baseURL: root, homeDirectoryURL: root)
        defer { try? FileManager.default.removeItem(at: root) }
        try paths.ensureCoreDirectories()
        let video = paths.recordingsDirectory.appendingPathComponent("Fixture.mp4")
        try Data([0]).write(to: video)
        let clips = EdgeScreenRecordingStore(paths: paths, preferences: prefs)
        clips.addRecording(EdgeRecordingItem(videoPath: video.path, title: "Recorder QA", durationSeconds: 3,
                                             fileSizeBytes: 281670, width: 620, height: 352))
        let engine = EdgeScreenRecorderEngine()
        for width: CGFloat in [304, 280, 250] {
            let keySize = NSHostingView(rootView: EdgeCaptureShortcutRows(preferences: prefs)
                .frame(width: width)).fittingSize
            let library = EdgeScreenRecorderPanelView(
                mode: .library, preferences: prefs, recordingStore: clips, recorder: engine,
                onLaunchWindowPicker: {}, onStatusFeedback: { _, _ in }
            )
            let listSize = NSHostingView(rootView: library.frame(width: width)).fittingSize
            XCTAssertEqual(clips.items.count, 1)
            XCTAssertEqual(keySize.width, width, accuracy: 1)
            XCTAssertEqual(listSize.width, width, accuracy: 1)
            XCTAssertGreaterThan(keySize.height, 35)
            XCTAssertGreaterThan(listSize.height, 75)
            // Reject a return to two stacked shortcut rows and three full button rows.
            XCTAssertLessThan(keySize.height, 104, "Shortcut groups at \(width) pt")
            XCTAssertLessThan(listSize.height, 115, "Single recording card and heading at \(width) pt")
        }
    }
}
