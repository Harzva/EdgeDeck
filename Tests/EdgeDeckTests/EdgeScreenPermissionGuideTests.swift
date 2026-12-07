import AppKit
import EdgeDeckCore
import XCTest
@testable import EdgeDeck

final class EdgeScreenPermissionGuideTests: XCTestCase {
    @MainActor
    func testSystemRelaunchResumesOnlyRecentAuthorizationOnce() throws {
        let suite = "EdgeDeck.grant-test." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let now = Date()
        EdgePermissionManager.markRecorderAuthorization(defaults: defaults, now: now)
        XCTAssertTrue(EdgePermissionManager.takeRecentRecorderAuthorization(defaults: defaults, now: now))
        XCTAssertFalse(EdgePermissionManager.takeRecentRecorderAuthorization(defaults: defaults, now: now))
        EdgePermissionManager.markRecorderAuthorization(defaults: defaults, now: now.addingTimeInterval(-3600))
        XCTAssertFalse(EdgePermissionManager.takeRecentRecorderAuthorization(defaults: defaults, now: now))
    }

    @MainActor
    func testReopeningAfterRemovalShowsTheGuideAgain() {
        _ = NSApplication.shared
        var permissionGranted = true
        let guide = EdgePermissionDragGuideController { kind in
            XCTAssertEqual(kind, .screenRecording)
            return permissionGranted
        }
        defer { guide.dismiss() }

        guide.show(for: .screenRecording, isReauthorizing: true, onGranted: {
            XCTFail("An existing grant must leave the reauthorization card available to drag.")
        })
        XCTAssertTrue(guide.isVisible)
        guide.dismiss()
        XCTAssertFalse(guide.isVisible)

        permissionGranted = false
        guide.show(for: .screenRecording, onGranted: {
            XCTFail("Removing the old entry must not count as a new grant.")
        })
        XCTAssertTrue(guide.isVisible)
    }

    @MainActor
    func testReauthorizationCompletesAfterRevocationThenGrant() async throws {
        _ = NSApplication.shared
        var observations: [Bool] = []
        let guide = EdgePermissionDragGuideController { _ in
            // Existing grant on open, followed by removal and reapproval on successive checks.
            let granted = observations.count != 1
            observations.append(granted)
            return granted
        }
        defer { guide.dismiss() }

        var grantCount = 0
        guide.show(for: .screenRecording, isReauthorizing: true, onGranted: { grantCount += 1 })
        XCTAssertEqual(grantCount, 0)
        XCTAssertTrue(guide.isVisible)

        let deadline = ContinuousClock.now + .seconds(8)
        while grantCount == 0, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(observations, [true, false, true])
        XCTAssertEqual(grantCount, 1)
    }
}
