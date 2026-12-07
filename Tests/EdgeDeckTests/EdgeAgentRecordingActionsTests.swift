import CoreGraphics
import EdgeDeckCore
import Foundation
import XCTest
@testable import EdgeDeck

@MainActor
final class EdgeAgentRecordingActionsTests: XCTestCase {
    private static let bundleId = "org.example.edgedeckfixture"

    func testRecordingCanBeStartedStoppedPinnedAndReadAfterRestart() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let ledger = root.appendingPathComponent("recordings.json")
        let fixture = Fixture()
        let controller = EdgeAgentRecordingActions(backend: fixture.backend, receiptStoreURL: ledger)
        let request: [String: Any] = [
            "requestId": UUID().uuidString, "bundleId": Self.bundleId, "durationSeconds": 4, "pinSide": "left",
        ]
        let start = try result(await call(controller, "start", request))
        let id = try XCTUnwrap(start["recordingId"] as? String)
        XCTAssertEqual(start["state"] as? String, "recording")
        XCTAssertEqual(fixture.pending?.capturesSystemAudio, false)
        let retry = try result(await call(controller, "start", request))
        XCTAssertEqual(retry["recordingId"] as? String, id)
        XCTAssertEqual(fixture.startCount, 1)

        let stopped = try result(await call(controller, "stop", ["recordingId": id]))
        XCTAssertEqual(stopped["state"] as? String, "saved")
        XCTAssertEqual(stopped["videoPath"] as? String, fixture.item.videoPath)
        XCTAssertEqual(stopped["pinState"] as? String, "pinned")
        XCTAssertEqual(stopped["pinnedItemId"] as? String, fixture.pinId.uuidString.lowercased())
        XCTAssertEqual(fixture.stopCount, 1)
        XCTAssertEqual(fixture.pinCount, 1)

        let restarted = EdgeAgentRecordingActions(backend: fixture.backend, receiptStoreURL: ledger)
        let recovered = try result(await call(restarted, "status", ["recordingId": id]))
        XCTAssertEqual(recovered["videoPath"] as? String, fixture.item.videoPath)
        let stopRetry = try result(await call(restarted, "stop", ["recordingId": id]))
        XCTAssertEqual(stopRetry["state"] as? String, "saved")
        let startRetry = try result(await call(restarted, "start", request))
        XCTAssertEqual(startRetry["recordingId"] as? String, id)
        XCTAssertEqual(fixture.startCount, 1)
        XCTAssertEqual(fixture.stopCount, 1)
        XCTAssertEqual(fixture.pinCount, 1)
    }

    func testRecordingScopeBindsWindowSelectionAndReceiptAccess() async throws {
        let fixture = Fixture()
        let otherBundle = "org.example.otherfixture"
        fixture.windows.append(Fixture.window(id: 202, bundleId: otherBundle))
        fixture.windows.append(Fixture.window(id: 203))
        let controller = EdgeAgentRecordingActions(backend: fixture.backend)
        let denied = try await call(controller, "list_windows", ["bundleId": otherBundle])
        XCTAssertEqual(errorCode(denied), "RECORDING_NOT_AUTHORIZED")
        let discovered = try result(await call(controller, "list_windows", ["bundleId": Self.bundleId]))
        let windows = try XCTUnwrap(discovered["windows"] as? [[String: Any]])
        XCTAssertEqual(windows.compactMap { $0["windowId"] as? UInt32 }, [201, 203])
        XCTAssertTrue(windows.allSatisfy { $0.keys.count == 3 })

        var request: [String: Any] = ["requestId": UUID().uuidString, "bundleId": Self.bundleId, "durationSeconds": 10]
        let ambiguous = try await call(controller, "start", request)
        XCTAssertEqual(errorCode(ambiguous), "WINDOW_AMBIGUOUS")
        request["windowId"] = 202
        let outOfScope = try await call(controller, "start", request)
        XCTAssertEqual(errorCode(outOfScope), "WINDOW_NOT_FOUND")
        request["windowId"] = 203
        request["capturesSystemAudio"] = true
        let start = try result(await call(controller, "start", request))
        let id = try XCTUnwrap(start["recordingId"] as? String)
        XCTAssertEqual(fixture.pending?.capturesSystemAudio, true)
        let otherOwner = try await call(controller, "stop", ["recordingId": id], principal: "other-client")
        XCTAssertEqual(errorCode(otherOwner), "RECORDING_NOT_FOUND")
        let narrowed = try await call(controller, "status", ["recordingId": id], bundles: [otherBundle])
        XCTAssertEqual(errorCode(narrowed), "RECORDING_NOT_FOUND")
        XCTAssertEqual(fixture.stopCount, 0)
    }

    func testRequiresPermissionAndDoesNotReportAFileBeforeSave() async throws {
        let fixture = Fixture()
        let controller = EdgeAgentRecordingActions(backend: fixture.backend)
        var request: [String: Any] = ["requestId": UUID().uuidString, "bundleId": Self.bundleId, "durationSeconds": 10]
        fixture.permission = false
        let permissionDenied = try await call(controller, "start", request)
        XCTAssertEqual(errorCode(permissionDenied), "SCREEN_RECORDING_PERMISSION_REQUIRED")
        fixture.permission = true
        let start = try result(await call(controller, "start", request))
        XCTAssertNil(start["videoPath"])
        let recordingId = try XCTUnwrap(start["recordingId"] as? String)
        request["durationSeconds"] = 11
        let conflict = try await call(controller, "start", request)
        XCTAssertEqual(errorCode(conflict), "RECORDING_REQUEST_CONFLICT")
        request["requestId"] = UUID().uuidString
        let busy = try await call(controller, "start", request)
        XCTAssertEqual(errorCode(busy), "RECORDING_BUSY")
        fixture.pending?.onFinish(.saved(fixture.item))
        let saved = try result(await call(controller, "status", ["recordingId": recordingId]))
        XCTAssertEqual(saved["videoPath"] as? String, fixture.item.videoPath)
    }

    private func call(
        _ controller: EdgeAgentRecordingActions, _ action: String, _ arguments: [String: Any],
        principal: String = "fixture-client", bundles: Set<String> = [EdgeAgentRecordingActionsTests.bundleId]
    ) async throws -> [String: Any] {
        let body = try JSONSerialization.data(withJSONObject: ["operation": "recording.\(action)", "arguments": arguments])
        let data = await controller.handle(body, principal: principal, allowedBundles: bundles)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func result(_ response: [String: Any]) throws -> [String: Any] {
        XCTAssertEqual(response["ok"] as? Bool, true, String(describing: response))
        return try XCTUnwrap(response["result"] as? [String: Any])
    }

    private func errorCode(_ response: [String: Any]) -> String? {
        (response["error"] as? [String: String])?["code"]
    }

    @MainActor
    private final class Fixture {
        var permission = true
        var pending: EdgeAgentRecordingOptions?
        var startCount = 0
        var stopCount = 0
        var pinCount = 0
        var windows = [Fixture.window(id: 201)]
        let pinId = UUID()
        let item = EdgeRecordingItem(
            videoPath: "/test/fixture.mp4", title: "Recording fixture",
            durationSeconds: 1, fileSizeBytes: 800, width: 320, height: 240
        )

        var backend: EdgeAgentRecordingActions.Backend {
            EdgeAgentRecordingActions.Backend(
                hasPermission: { self.permission }, canStart: { true }, elapsedSeconds: { 1 },
                windows: { _ in self.windows },
                start: { _, options in
                    self.startCount += 1
                    self.pending = options
                    return true
                },
                stop: { id in
                    precondition(self.pending?.recordingId == id)
                    self.stopCount += 1
                    self.pending?.onFinish(.saved(self.item))
                    self.pending = nil
                },
                pin: { _, _, _ in
                    self.pinCount += 1
                    return self.pinId
                }
            )
        }

        static func window(id: CGWindowID, bundleId: String = EdgeAgentRecordingActionsTests.bundleId) -> EdgeRecordableWindow {
            EdgeRecordableWindow(
                windowID: id, pid: 401, appName: "Recording fixture", bundleIdentifier: bundleId,
                windowTitle: "Private test title", frame: CGRect(x: 50, y: 50, width: 320, height: 240)
            )
        }
    }
}
