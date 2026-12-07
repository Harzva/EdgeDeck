import XCTest
@testable import EdgeDeck

final class EdgePlayerDurationClockTests: XCTestCase {
    func testRecognizesWholePlayerLabelsOnly() throws {
        let reading = try XCTUnwrap(EdgePlayerTime(" 01：02：03 ／ 1:10:01 "))
        XCTAssertEqual(reading.elapsed, 3723)
        XCTAssertEqual(reading.total, 4201)
        XCTAssertEqual(EdgePlayerTime.format(reading.total), "1:10:01")
        for label in ["12:34", "10:00 / 9:00", "0:00 / 0:00", "0:66 / 1:20",
                      "字幕 0:10 / 0:20", "0:10 / 0:20 / 0:30", "0:1 / 0:20"] {
            XCTAssertNil(EdgePlayerTime(label), label)
        }
    }

    func testMidwayRecordingUsesRemainingSecondsWhenControlsFade() throws {
        var tracker = EdgePlayerClockTracker()
        tracker.observe(EdgePlayerTime("0:12 / 0:20"), at: 10)
        XCTAssertNil(tracker.deadline)
        tracker.observe(EdgePlayerTime("0:13 / 0:20"), at: 11)
        let deadline = try XCTUnwrap(tracker.deadline)
        XCTAssertEqual(deadline, 18.75, accuracy: 0.01)
        tracker.observe(nil, at: 11.5)
        XCTAssertFalse(tracker.shouldStop(at: 18))
        XCTAssertTrue(tracker.shouldStop(at: 18.8))
    }

    func testPausedOrStaleReadingDoesNotArmOrFinishRecording() {
        var tracker = EdgePlayerClockTracker()
        tracker.observe(EdgePlayerTime("0:18 / 0:20"), at: 0)
        tracker.observe(EdgePlayerTime("0:18 / 0:20"), at: 2)
        XCTAssertNil(tracker.deadline)
        tracker.observe(EdgePlayerTime("0:19 / 0:20"), at: 3)
        XCTAssertNotNil(tracker.deadline)
        tracker.observe(EdgePlayerTime("0:19 / 0:20"), at: 4.5)
        XCTAssertFalse(tracker.shouldStop(at: 4.9))
        tracker.observe(EdgePlayerTime("0:19 / 0:20"), at: 5)
        XCTAssertNil(tracker.deadline)
        tracker.observe(EdgePlayerTime("0:20 / 0:20"), at: 5.6)
        XCTAssertTrue(tracker.shouldStop(at: 6.5))

        tracker = EdgePlayerClockTracker()
        tracker.observe(EdgePlayerTime("0:04 / 0:20"), at: 0)
        tracker.observe(EdgePlayerTime("0:05 / 0:20"), at: 1)
        XCTAssertFalse(tracker.shouldStop(at: 3.2))
        XCTAssertNil(tracker.deadline)
    }

    func testSeekOrNewTotalRequiresFreshPlaybackEvidence() {
        var tracker = EdgePlayerClockTracker()
        tracker.observe(EdgePlayerTime("0:04 / 0:30"), at: 0)
        tracker.observe(EdgePlayerTime("0:05 / 0:30"), at: 1)
        XCTAssertNotNil(tracker.deadline)
        tracker.observe(EdgePlayerTime("0:24 / 0:30"), at: 1.5)
        XCTAssertNil(tracker.deadline)
        tracker.observe(EdgePlayerTime("0:23 / 0:30"), at: 2)
        XCTAssertNil(tracker.deadline)
        tracker.observe(EdgePlayerTime("0:24 / 0:30"), at: 3)
        XCTAssertNotNil(tracker.deadline)
        tracker.observe(EdgePlayerTime("0:25 / 0:35"), at: 4)
        XCTAssertNil(tracker.deadline)
        tracker.observe(nil, at: 5)
        tracker.observe(EdgePlayerTime("0:26 / 0:35"), at: 12)
        XCTAssertNil(tracker.deadline)
    }

    func testConfirmedEndSurvivesImmediateReplayBeforeTimerTick() {
        var tracker = EdgePlayerClockTracker()
        tracker.observe(EdgePlayerTime("0:18 / 0:20"), at: 0)
        tracker.observe(EdgePlayerTime("0:19 / 0:20"), at: 1)
        tracker.observe(EdgePlayerTime("0:20 / 0:20"), at: 2)
        tracker.observe(EdgePlayerTime("0:00 / 0:20"), at: 2.1)
        XCTAssertTrue(tracker.shouldStop(at: 2.2))
    }

    func testContinuousNearEndWrapFinishesWithoutTerminalLabel() {
        var tracker = EdgePlayerClockTracker()
        tracker.observe(EdgePlayerTime("0:18 / 0:20"), at: 0)
        tracker.observe(EdgePlayerTime("0:19 / 0:20"), at: 1)
        tracker.observe(EdgePlayerTime("0:19 / 0:20"), at: 1.5)
        XCTAssertFalse(tracker.shouldStop(at: 1.5))
        tracker.observe(EdgePlayerTime("0:00 / 0:20"), at: 2)
        XCTAssertTrue(tracker.shouldStop(at: 2))
    }

    func testOnlyContinuousNormalCadenceWrapsConfirmAnEnding() {
        for (last, restart, delay) in [("0:18", "0:00", 1.0), ("0:19", "0:02", 1.0),
                                      ("0:19", "0:00", 0.2), ("0:19", "0:00", 2.1)] {
            var tracker = EdgePlayerClockTracker()
            tracker.observe(EdgePlayerTime("0:17 / 0:20"), at: 0)
            tracker.observe(EdgePlayerTime(last + " / 0:20"), at: 2)
            tracker.observe(EdgePlayerTime(restart + " / 0:20"), at: 2 + delay)
            XCTAssertFalse(tracker.shouldStop(at: 3 + delay))
        }
        var tracker = EdgePlayerClockTracker()
        tracker.observe(EdgePlayerTime("0:18 / 0:20"), at: 0)
        tracker.observe(EdgePlayerTime("0:19 / 0:20"), at: 1)
        tracker.observe(nil, at: 1.5)
        tracker.observe(EdgePlayerTime("0:00 / 0:20"), at: 2)
        XCTAssertFalse(tracker.shouldStop(at: 2.5))
    }
}
