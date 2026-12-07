import CoreGraphics
import EdgeDeckCore
import Foundation
import XCTest
@testable import EdgeDeck

final class EdgeAgentRecordingEngineTests: XCTestCase {
    @MainActor
    func testAgentCaptureRejectsDisplayAndKeepsInteractivePickerState() async throws {
        let recorder = EdgeScreenRecorderEngine()
        let fixture = try RecordingFixture()
        defer { fixture.cleanup() }
        var completions: [EdgeAgentRecordingCompletion] = []
        let options = EdgeAgentRecordingOptions(recordingId: UUID(), durationSeconds: 2) {
            completions.append($0)
        }

        let displayStarted = await recorder.startRecording(
            target: .display(displayID: 1, name: "Fixture display", cropRect: nil),
            preferences: fixture.preferences,
            store: fixture.store,
            agentOptions: options
        )
        XCTAssertFalse(displayStarted)
        XCTAssertEqual(completions.count, 1)
        XCTAssertEqual(recorder.state, .idle)

        recorder.setPicking(true)
        let windowStarted = await recorder.startRecording(
            target: .window(fixture.window),
            preferences: fixture.preferences,
            store: fixture.store,
            agentOptions: options
        )
        XCTAssertFalse(windowStarted)
        XCTAssertEqual(completions.count, 2)
        XCTAssertEqual(recorder.state, .picking)
    }

    @MainActor
    func testAgentCaptureNeverWidensAnOutOfBoundsRegion() async throws {
        let recorder = EdgeScreenRecorderEngine()
        let fixture = try RecordingFixture()
        defer { fixture.cleanup() }
        var completion: EdgeAgentRecordingCompletion?
        let started = await recorder.startRecording(
            target: .window(fixture.window),
            preferences: fixture.preferences,
            store: fixture.store,
            agentOptions: EdgeAgentRecordingOptions(
                recordingId: UUID(),
                durationSeconds: 2,
                cropRect: CGRect(x: 350, y: 20, width: 100, height: 80)
            ) { completion = $0 }
        )

        XCTAssertFalse(started)
        XCTAssertEqual(completion, .failed("录制区域须位于窗口内，宽高至少为 16 点"))
        XCTAssertEqual(recorder.state, .idle)
        XCTAssertTrue(fixture.store.items.isEmpty)
    }

    func testWindowCropUsesTheActualContentBoundsAndRoundsInward() throws {
        let crop = try XCTUnwrap(EdgeAgentWindowCrop(
            rect: CGRect(x: 20.25, y: 40.25, width: 80, height: 60),
            windowSize: CGSize(width: 400, height: 260)
        ))
        let contentRect = CGRect(x: 5, y: 10, width: 200, height: 130)
        XCTAssertEqual(
            crop.pixelRect(
                contentRect: contentRect,
                contentScale: 0.5,
                displayScale: 2,
                bufferSize: CGSize(width: 430, height: 290)
            ),
            CGRect(x: 31, y: 61, width: 79, height: 59)
        )
        XCTAssertNil(crop.pixelRect(
            contentRect: CGRect(x: 5, y: 10, width: 190, height: 130),
            contentScale: 0.5,
            displayScale: 2,
            bufferSize: CGSize(width: 430, height: 290)
        ))
    }

    @MainActor
    private struct RecordingFixture {
        let root: URL
        let suite: String
        let preferences: EdgeDeckPreferences
        let store: EdgeScreenRecordingStore
        let window = EdgeRecordableWindow(
            windowID: 42,
            pid: 123,
            appName: "Fixture",
            bundleIdentifier: "io.edgedeck.recording-fixture",
            windowTitle: "",
            frame: CGRect(x: 0, y: 0, width: 400, height: 260)
        )

        init() throws {
            let fixtureID = UUID().uuidString
            root = FileManager.default.temporaryDirectory.appendingPathComponent("edge-agent-recorder-\(fixtureID)")
            suite = "EdgeDeck.AgentRecorder.\(fixtureID)"
            preferences = EdgeDeckPreferences(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
            store = EdgeScreenRecordingStore(paths: EdgeAppPaths(baseURL: root), preferences: preferences)
        }

        func cleanup() {
            preferences.defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
    }
}
