import AppKit
import EdgeDeckCore
import XCTest
@testable import EdgeDeck

final class EdgeRecordingRecoveryTests: XCTestCase {
    func testOnlyOptionClickSkipsSelectedAutoplay() {
        let direct = EdgeWindowPickerOverlayController.requestsDirectRecording(available:modifiers:)
        XCTAssertTrue(direct(true, [.option]))
        XCTAssertFalse(direct(true, []))
        XCTAssertFalse(direct(true, [.command, .shift]))
        XCTAssertFalse(direct(false, [.option]))
    }

    func testDelayedClockNeedsTwoConsistentReadings() {
        var clock = EdgePlaybackProgressCheck(total: 20)
        XCTAssertFalse(clock.confirms(.init(elapsed: 6, total: 20), after: 6.1))
        XCTAssertFalse(clock.confirms(.init(elapsed: 6, total: 20), after: 6.7))
        XCTAssertTrue(clock.confirms(.init(elapsed: 7, total: 20), after: 7.2))
    }

    func testPlaybackRejectsUnchangedClockSeeksAndSourceChanges() {
        var clock = EdgePlaybackProgressCheck(total: 20)
        XCTAssertFalse(clock.confirms(.init(elapsed: 0, total: 20), after: 1))
        XCTAssertFalse(clock.confirms(.init(elapsed: 2, total: 21), after: 2))
        XCTAssertFalse(clock.confirms(.init(elapsed: 15, total: 20), after: 3))
        XCTAssertFalse(clock.confirms(.init(elapsed: 6, total: 20), after: 6))
        XCTAssertFalse(clock.confirms(.init(elapsed: 10, total: 20), after: 10))
        XCTAssertTrue(clock.confirms(.init(elapsed: 1, total: 20), after: 1))
    }

    @MainActor
    func testUnconfirmedPlaybackSurfacesSpecificReasonAndHidesTransientProgress() {
        let outcome = EdgePlaybackAutoStartOutcome(
            tier: .visualWindowControl, didRestartFromBeginning: false, didConfirmPlayback: false,
            notice: "未能读到播放时间推进"
        )
        XCTAssertEqual(EdgeRecordingStartFailure.playbackReason(outcome), outcome.notice)
        let waiting = EdgePlaybackAutoStartOutcome(
            tier: .passiveMotionWait, didRestartFromBeginning: false, didConfirmPlayback: false,
            notice: EdgePlaybackAutoStarter.passiveWaitNotice
        )
        XCTAssertEqual(EdgeRecordingStartFailure.playbackReason(waiting), "未能确认视频从头播放")
        let noFrame = EdgePlaybackAutoStartOutcome(
            tier: .browserAppleScriptJS, didRestartFromBeginning: true, didConfirmPlayback: true, notice: "已从头开始播放"
        )
        XCTAssertTrue(EdgeRecordingStartFailure.playbackReason(noFrame).contains("首帧"))
    }

    @MainActor
    func testDirectRetryPreservesWindowCapAndAutoplayPreference() throws {
        let suite = "test.record-recovery." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: EdgePlaybackAutoStarter.userDefaultsKey)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer { try? FileManager.default.removeItem(at: root) }
        let prefs = EdgeDeckPreferences(defaults: defaults)
        let store = EdgeScreenRecordingStore(paths: EdgeAppPaths(baseURL: root), preferences: prefs)
        let window = EdgeRecordableWindow(windowID: 14, pid: 99, appName: "Player", windowTitle: "Movie", frame: .zero)
        let manual = EdgeRecordingStartFailure("确认失败", retry: .init(
            window: window, duration: 0, preferences: prefs, store: store
        ))
        let timed = EdgeRecordingStartFailure("确认失败", retry: .init(
            window: window, duration: 90, preferences: prefs, store: store
        ))
        XCTAssertNotEqual(manual.id, timed.id)
        XCTAssertTrue(manual.message.contains("手动停止"))
        XCTAssertTrue(timed.message.contains("1:30"))
        XCTAssertEqual(timed.retry?.duration, 90)
        XCTAssertEqual(timed.retry?.window, window)
        XCTAssertTrue(defaults.bool(forKey: EdgePlaybackAutoStarter.userDefaultsKey))
        XCTAssertNil(EdgeRecordingStartFailure("存储不可用").retry)
    }

    @MainActor
    func testStaleRetryCannotStartOrInterruptPicking() async {
        let engine = EdgeScreenRecorderEngine()
        engine.setPicking(true)
        let result = await engine.recordDirectly(after: UUID())
        XCTAssertFalse(result)
        XCTAssertEqual(engine.state, .picking)
        engine.setPicking(false)
        let stale = await engine.recordDirectly(after: UUID())
        XCTAssertFalse(stale)
        XCTAssertEqual(engine.state, .idle)
    }
}
