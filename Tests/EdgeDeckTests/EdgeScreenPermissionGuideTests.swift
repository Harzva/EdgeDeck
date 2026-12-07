import AppKit
import EdgeDeckCore
import XCTest
@testable import EdgeDeck

final class EdgeScreenPermissionGuideTests: XCTestCase {
    @MainActor
    private final class StateBox<T>: @unchecked Sendable {
        var value: T
        init(_ value: T) { self.value = value }
    }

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
        let permissionGranted = StateBox(true)
        let guide = EdgePermissionDragGuideController { kind in
            XCTAssertEqual(kind, .screenRecording)
            return permissionGranted.value
        }
        defer { guide.dismiss() }

        guide.show(for: .screenRecording, isReauthorizing: true, onGranted: {
            XCTFail("An existing grant must leave the reauthorization card available to drag.")
        })
        XCTAssertTrue(guide.isVisible)
        guide.dismiss()
        XCTAssertFalse(guide.isVisible)

        permissionGranted.value = false
        guide.show(for: .screenRecording, onGranted: {
            XCTFail("Removing the old entry must not count as a new grant.")
        })
        XCTAssertTrue(guide.isVisible)
    }

    @MainActor
    func testReauthorizationCompletesAfterRevocationThenGrant() async throws {
        _ = NSApplication.shared
        let observations = StateBox<[Bool]>([])
        let guide = EdgePermissionDragGuideController { _ in
            // Existing grant on open, followed by removal and reapproval on successive checks.
            let granted = observations.value.count != 1
            observations.value.append(granted)
            return granted
        }
        defer { guide.dismiss() }

        let grantCount = StateBox(0)
        guide.show(for: .screenRecording, isReauthorizing: true, onGranted: { grantCount.value += 1 })
        XCTAssertEqual(grantCount.value, 0)
        XCTAssertTrue(guide.isVisible)

        let deadline = ContinuousClock.now + .seconds(8)
        while grantCount.value == 0, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(observations.value, [true, false, true])
        XCTAssertEqual(grantCount.value, 1)
    }
}
