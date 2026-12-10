import CoreGraphics
import EdgeDeckCore
import Foundation
import XCTest
@testable import EdgeDeck

@MainActor
final class EdgeDeckWorkflowActionsTests: XCTestCase {
    func testDiscoveryReflectsCurrentGrantsAndFixedActionTakesNoArguments() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let permitted = try fixture.actions.catalog(fixture.recordingAccess)
        XCTAssertEqual(permitted.count, 9)
        let start = try XCTUnwrap(permitted.first { $0["id"] as? String == "recording.start" })
        let startInputs = try XCTUnwrap(start["inputSchema"] as? [String: Any])
        XCTAssertEqual(startInputs["required"] as? [String], ["bundleId", "durationSeconds"])
        let properties = try XCTUnwrap(startInputs["properties"] as? [String: Any])
        let bundle = try XCTUnwrap(properties["bundleId"] as? [String: Any])
        XCTAssertEqual(bundle["enum"] as? [String], [Fixture.bundleID])

        let normal = try fixture.actions.catalog(fixture.normalAccess)
        XCTAssertEqual(Set(normal.compactMap { $0["id"] as? String }), [
            "dock.pin", "settings.catalog", "settings.get", "settings.set",
        ])
        let settings = try await fixture.actions.invoke("settings.catalog", arguments: [:], access: fixture.normalAccess)
        XCTAssertNotNil(settings["targets"])
        await assertError("INVALID_ACTION_ARGUMENTS") {
            try await fixture.actions.invoke("settings.catalog", arguments: ["unexpected": true], access: fixture.normalAccess)
        }
        await assertError("RECORDING_NOT_AUTHORIZED") {
            try await fixture.actions.invoke(
                "recording.list_windows", arguments: ["bundleId": Fixture.bundleID], access: fixture.normalAccess
            )
        }
    }

    func testSettingsChangesReturnCommittedSnapshotsAndPinUsesNativeStore() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let arguments: [String: Any] = ["settingId": "demo.enabled", "value": true]
        let first = try await fixture.actions.invoke(
            "settings.get", arguments: ["settingId": "demo.enabled"], access: fixture.normalAccess
        )
        let original = try XCTUnwrap(first["snapshot"] as? [String: Any])
        XCTAssertEqual(original["value"] as? Bool, false)
        let receipt = try await fixture.actions.invoke("settings.set", arguments: arguments, access: fixture.normalAccess)
        XCTAssertEqual(receipt["state"] as? String, "committed")
        XCTAssertEqual(receipt["settingId"] as? String, "demo.enabled")
        let changed = try XCTUnwrap(receipt["snapshot"] as? [String: Any])
        XCTAssertEqual(changed["value"] as? Bool, true)
        XCTAssertEqual(changed["activation"] as? String, "effective")
        XCTAssertTrue(fixture.setting.enabled)

        let stale = try XCTUnwrap(original["revision"] as? String)
        await assertError("REVISION_CONFLICT") {
            try await fixture.actions.invoke("settings.set", arguments: [
                "settingId": "demo.enabled", "value": false, "expectedRevision": stale,
            ], access: fixture.normalAccess)
        }
        XCTAssertTrue(fixture.setting.enabled)

        let file = fixture.directory.appendingPathComponent("recording.mp4")
        try Data("test".utf8).write(to: file)
        let pin = try await fixture.actions.invoke("dock.pin", arguments: [
            "filePath": file.path, "title": "Workflow recording", "side": "right",
        ], access: fixture.normalAccess)
        XCTAssertEqual(pin["filePath"] as? String, file.resolvingSymlinksInPath().path)
        XCTAssertEqual(pin["side"] as? String, "right")
        XCTAssertEqual(pin["kind"] as? String, "fileLink")
        let linkPath = try XCTUnwrap(pin["managedLinkPath"] as? String)
        XCTAssertEqual(fixture.pins.items.first?.handoff?.sourceAgent, "DeckAI")
        XCTAssertEqual(fixture.pins.items.first?.id.uuidString.lowercased(), pin["itemId"] as? String)
        XCTAssertEqual(URL(fileURLWithPath: linkPath).resolvingSymlinksInPath(), file.resolvingSymlinksInPath())
    }

    func testRecordingGeneratesNewIDsForReusableStepsAndReusesExplicitRetryIDs() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let arguments: [String: Any] = ["bundleId": Fixture.bundleID, "durationSeconds": 3]
        let first = try await fixture.actions.invoke("recording.start", arguments: arguments, access: fixture.recordingAccess)
        let firstID = try XCTUnwrap(first["recordingId"] as? String)
        let firstRequest = try XCTUnwrap(first["requestId"] as? String)
        let completion = Task { @MainActor in
            try await Task.sleep(for: .milliseconds(80))
            fixture.recorder.finish(.saved(fixture.recorder.item))
        }
        defer { completion.cancel() }
        let saved = try await fixture.actions.invoke(
            "recording.wait", arguments: ["recordingId": firstID, "timeoutSeconds": 3], access: fixture.recordingAccess
        )
        try await completion.value
        XCTAssertEqual(saved["state"] as? String, "saved")
        XCTAssertEqual(saved["videoPath"] as? String, fixture.recorder.item.videoPath)

        let second = try await fixture.actions.invoke("recording.start", arguments: arguments, access: fixture.recordingAccess)
        let secondID = try XCTUnwrap(second["recordingId"] as? String)
        let secondRequest = try XCTUnwrap(second["requestId"] as? String)
        XCTAssertNotEqual(secondID, firstID)
        XCTAssertNotEqual(secondRequest, firstRequest)

        let retry = try await fixture.actions.invoke(
            "recording.start", arguments: arguments.merging(["requestId": secondRequest]) { _, new in new },
            access: fixture.recordingAccess
        )
        XCTAssertEqual(retry["recordingId"] as? String, secondID)
        XCTAssertEqual(fixture.recorder.startCount, 2)

        fixture.recorder.finish(.failed("Fixture failed"))
        let failed = try await fixture.actions.invoke(
            "recording.status", arguments: ["recordingId": secondID], access: fixture.recordingAccess
        )
        XCTAssertEqual(failed["state"] as? String, "failed")
        await assertError("RECORDING_FAILED") {
            try await fixture.actions.invoke("recording.stop", arguments: ["recordingId": secondID], access: fixture.recordingAccess)
        }
        await assertError("RECORDING_FAILED") {
            try await fixture.actions.invoke("recording.wait", arguments: ["recordingId": secondID], access: fixture.recordingAccess)
        }
    }

    private func assertError(_ code: String, action: @MainActor () async throws -> [String: Any]) async {
        do {
            _ = try await action()
            XCTFail("Expected \(code)")
        } catch let error as EdgeAgentActionFailure {
            XCTAssertEqual(error.code, code)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    @MainActor
    private final class Fixture {
        nonisolated static let bundleID = "org.example.edgedeck.fixture"
        let directory: URL
        let setting: SettingFixture
        let recorder: RecorderFixture
        let pins: EdgePinnedDockStore
        let actions: EdgeDeckWorkflowActions

        init() throws {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let setting = SettingFixture()
            let recorder = RecorderFixture()
            let settings = try EdgeAGSetHost(storageURL: root.appendingPathComponent("settings.json"), settings: [
                EdgeAGSetSetting(
                    id: "demo.enabled", title: "Demo enabled",
                    schema: { ["type": "boolean"] },
                    accepts: { value in if case .boolean = value { return true } else { return false } },
                    read: { .boolean(setting.enabled) },
                    project: { value in
                        guard case let .boolean(enabled) = value else { return .unknown }
                        setting.enabled = enabled
                        return .effective
                    }
                ),
            ])
            let pins = EdgePinnedDockStore(
                fileURL: root.appendingPathComponent("pins.json"),
                linksDirectoryURL: root.appendingPathComponent("links", isDirectory: true)
            )
            self.directory = root
            self.setting = setting
            self.recorder = recorder
            self.pins = pins
            self.actions = EdgeDeckWorkflowActions(
                settings: settings, recording: EdgeAgentRecordingActions(backend: recorder.backend), pinnedStore: pins
            )
        }

        var normalAccess: EdgeAgentActionAccess {
            EdgeAgentActionAccess(principal: "test-owner", validate: { [] })
        }

        var recordingAccess: EdgeAgentActionAccess {
            EdgeAgentActionAccess(principal: "test-owner", validate: { [Self.bundleID] })
        }

        func remove() { try? FileManager.default.removeItem(at: directory) }
    }

    @MainActor
    private final class SettingFixture {
        var enabled = false
    }

    @MainActor
    private final class RecorderFixture {
        let item = EdgeRecordingItem(
            videoPath: "/fixture/recording.mp4", title: "Fixture", durationSeconds: 1,
            fileSizeBytes: 1, width: 320, height: 240
        )
        var startCount = 0
        private var pending: EdgeAgentRecordingOptions?

        var backend: EdgeAgentRecordingActions.Backend {
            EdgeAgentRecordingActions.Backend(
                hasPermission: { true },
                canStart: { self.pending == nil },
                elapsedSeconds: { 1 },
                windows: { _ in
                    [
                        EdgeRecordableWindow(
                            windowID: 2, pid: 4, appName: "Fixture", bundleIdentifier: Fixture.bundleID,
                            windowTitle: "", frame: CGRect(x: 0, y: 0, width: 320, height: 240)
                        ),
                    ]
                },
                start: { _, options in
                    self.startCount += 1
                    self.pending = options
                    return true
                },
                stop: { _ in self.finish(.saved(self.item)) },
                pin: { _, _, _ in UUID() }
            )
        }

        func finish(_ outcome: EdgeAgentRecordingCompletion) {
            let options = pending
            pending = nil
            options?.onFinish(outcome)
        }
    }
}
