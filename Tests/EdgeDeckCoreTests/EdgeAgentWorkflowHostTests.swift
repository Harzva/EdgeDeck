import EdgeDeckCore
import Foundation
import XCTest

final class EdgeAgentWorkflowHostTests: XCTestCase {
    @MainActor
    func testDynamicRecipeReferencesOutputAndReusesOverridesAfterAnEdit() async throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let host = fixture.host()
        let access = access("creator", scope: [Fixture.bundle])
        let catalog = try await result(host, access, "actions.catalog")
        let actions = try XCTUnwrap(catalog["actions"] as? [[String: Any]])
        XCTAssertTrue(actions.contains { $0["id"] as? String == "recording.start" })

        var steps = [
            step("target", "recording.list_windows", ["bundleId": Fixture.bundle], fixed: true),
            step("record", "recording.start", [
                "bundleId": Fixture.bundle, "windowId": ["$step": "target", "path": "windows.0.windowId"],
                "durationSeconds": ["$input": "seconds"],
            ]),
            step("handoff", "dock.pin", ["filePath": ["$step": "record", "path": "videoPath"]]),
        ]
        let initial = try await result(host, access, "workflow.save", ["workflow": recipe(steps: steps)])
        let revision = try XCTUnwrap(initial["revision"] as? String)
        let first = try await start(host, access, seconds: 12)
        let finished = try await wait(host, access, first)
        XCTAssertEqual(finished["state"] as? String, "succeeded")
        XCTAssertEqual(fixture.backend.calls.map(\.name), ["recording.list_windows", "recording.start", "dock.pin"])
        XCTAssertEqual(fixture.backend.calls[1].args["durationSeconds"] as? Int, 12)
        XCTAssertEqual(fixture.backend.calls[1].args["windowId"] as? Int, 17)
        XCTAssertEqual(fixture.backend.calls[2].args["filePath"] as? String, "/owned/movie.mp4")

        steps[2] = step("handoff", "settings.get", ["settingId": "dock.side"])
        let edited = try await result(host, access, "workflow.save", [
            "workflow": recipe(steps: steps), "expectedRevision": revision,
        ])
        XCTAssertNotEqual(edited["revision"] as? String, revision)
        let second = try await start(host, access, seconds: 20)
        let afterEdit = try await wait(host, access, second)
        XCTAssertEqual(afterEdit["state"] as? String, "succeeded")
        XCTAssertEqual(fixture.backend.calls[4].args["durationSeconds"] as? Int, 20)
        XCTAssertEqual(fixture.backend.calls.last?.name, "settings.get")
        let saved = try await result(host, access, "workflow.get", ["workflowId": "demo"])
        let originalInputs = try XCTUnwrap((saved["workflow"] as? [String: Any])?["inputs"] as? [String: Any])
        XCTAssertEqual(originalInputs["seconds"] as? Int, 8)
    }

    @MainActor
    func testStaticPlanAndFixedStepsKeepTheirSavedConfiguration() async throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let host = fixture.host()
        let access = access("creator")
        let fixedStep = step("fixed", "settings.get", ["settingId": "dock.side"], fixed: true)
        let initial = try await result(host, access, "workflow.save", ["workflow": recipe(steps: [fixedStep])])
        let revision = try XCTUnwrap(initial["revision"] as? String)
        let replaced = try await error(host, access, "workflow.save", [
            "workflow": recipe(steps: [step("fixed", "dock.pin", ["filePath": "/owned/a.pdf"])]),
            "expectedRevision": revision,
        ])
        XCTAssertEqual(replaced, "WORKFLOW_FIXED_STEP")

        let staticPlan = recipe(steps: [fixedStep], id: "static-example", mode: "static")
        let locked = try await result(host, access, "workflow.save", ["workflow": staticPlan])
        let stale = try await error(host, access, "workflow.save", [
            "workflow": staticPlan, "expectedRevision": try XCTUnwrap(locked["revision"]),
        ])
        XCTAssertEqual(stale, "WORKFLOW_FIXED")
        let rejected = try await error(host, access, "workflow.run", [
            "workflowId": "static-example", "requestId": UUID().uuidString, "overrides": ["seconds": 6],
        ])
        XCTAssertEqual(rejected, "WORKFLOW_FIXED")
        let run = try await result(host, access, "workflow.run", [
            "workflowId": "static-example", "requestId": UUID().uuidString,
        ])
        let completed = try await wait(host, access, run)
        XCTAssertEqual(completed["state"] as? String, "succeeded")
        XCTAssertEqual(fixture.backend.calls.map(\.name), ["settings.get"])
    }

    @MainActor
    func testRunPinsItsRevisionAndRequestDoesNotRepeatTheSideEffectAcrossRestart() async throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let host = fixture.host()
        let access = access("creator")
        let fetch = step("before", "settings.get", ["settingId": "dock.side"])
        let original = recipe(steps: [fetch, step("after", "dock.pin", ["filePath": "/owned/a.pdf"])])
        let stored = try await result(host, access, "workflow.save", ["workflow": original])
        let revision = try XCTUnwrap(stored["revision"] as? String)
        fixture.backend.pauseNextCall = true
        let request = UUID().uuidString
        let running = try await result(host, access, "workflow.run", ["workflowId": "demo", "requestId": request])
        for _ in 0..<100 where fixture.backend.resumeCall == nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertNotNil(fixture.backend.resumeCall)
        let replacement = recipe(steps: [fetch, step("after", "settings.get", ["settingId": "dock.pin"])])
        let rejected = try await error(host, access, "workflow.save", ["workflow": replacement, "expectedRevision": UUID().uuidString])
        XCTAssertEqual(rejected, "REVISION_CONFLICT")
        let next = try await result(host, access, "workflow.save", ["workflow": replacement, "expectedRevision": revision])
        XCTAssertNotEqual(next["revision"] as? String, revision)
        fixture.backend.resumeCall?.resume()
        fixture.backend.resumeCall = nil
        let completed = try await wait(host, access, running)
        XCTAssertEqual(completed["revision"] as? String, revision)
        XCTAssertEqual(fixture.backend.calls.last?.name, "dock.pin")

        let resumed = fixture.host()
        let replay = try await result(resumed, access, "workflow.run", ["workflowId": "demo", "requestId": request])
        XCTAssertEqual(replay["runId"] as? String, running["runId"] as? String)
        XCTAssertEqual(replay["state"] as? String, "succeeded")
        XCTAssertEqual(fixture.backend.calls.count, 2)
        let current = try await result(resumed, access, "workflow.get", ["workflowId": "demo"])
        XCTAssertEqual(current["revision"] as? String, next["revision"] as? String)
    }

    @MainActor
    func testRecordingsRequireCurrentScopeAndOwnerWithoutHidingOrdinaryRuns() async throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let host = fixture.host()
        let grant = Grant([Fixture.bundle])
        let access = EdgeAgentActionAccess(principal: "creator") { grant.current }
        _ = try await result(host, access, "workflow.save", ["workflow": recipe(steps: [
            step("record", "recording.start", ["bundleId": Fixture.bundle]),
        ])])
        _ = try await result(host, access, "workflow.save", ["workflow": recipe(steps: [
            step("setting", "settings.get", ["settingId": "dock.side"]),
        ], id: "ordinary")])
        let recording = try await start(host, access, seconds: 4)
        _ = try await wait(host, access, recording)
        let ordinary = try await result(host, access, "workflow.run", [
            "workflowId": "ordinary", "requestId": UUID().uuidString,
        ])
        _ = try await wait(host, access, ordinary)
        let recordedID = try XCTUnwrap(recording["runId"] as? String)
        let ordinaryID = try XCTUnwrap(ordinary["runId"] as? String)
        let forbidden = try await error(host, self.access("other", scope: [Fixture.bundle]), "workflow.status", ["runId": recordedID])
        XCTAssertEqual(forbidden, "UNAVAILABLE")
        grant.current = []
        let narrowed = try await error(host, access, "workflow.status", ["runId": recordedID])
        XCTAssertEqual(narrowed, "UNAVAILABLE")
        let accessible = try await result(host, access, "workflow.status", ["runId": ordinaryID])
        XCTAssertEqual(accessible["state"] as? String, "succeeded")
        grant.current = nil
        let revoked = try await error(host, access, "workflow.status", ["runId": ordinaryID])
        XCTAssertEqual(revoked, "UNAVAILABLE")
    }

    @MainActor
    func testInvalidDependenciesAndInterruptedRunsDoNotExecuteAgain() async throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let host = fixture.host()
        let access = access("creator")
        let forward = recipe(steps: [
            step("pin", "dock.pin", ["filePath": ["$step": "later", "path": "value"]]),
            step("later", "settings.get"),
        ])
        let rejected = try await error(host, access, "workflow.save", ["workflow": forward])
        XCTAssertEqual(rejected, "INVALID_REQUEST")

        let failsAtRuntime = recipe(steps: [
            step("read", "settings.get"),
            step("pin", "dock.pin", ["filePath": ["$step": "read", "path": "missing.path"]]),
        ])
        _ = try await result(host, access, "workflow.save", ["workflow": failsAtRuntime])
        let running = try await start(host, access, seconds: 4)
        let failed = try await wait(host, access, running)
        XCTAssertEqual((failed["error"] as? [String: Any])?["code"] as? String, "WORKFLOW_REFERENCE_MISSING")
        XCTAssertEqual(fixture.backend.calls.map(\.name), ["settings.get"])

        let id = try XCTUnwrap(running["runId"] as? String)
        let file = fixture.storage.appendingPathComponent("run-\(id).json")
        var persisted = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        persisted["state"] = "running"
        var steps = try XCTUnwrap(persisted["steps"] as? [[String: Any]])
        steps[1]["state"] = "running"
        persisted["steps"] = steps
        try JSONSerialization.data(withJSONObject: persisted).write(to: file)
        let restored = try await result(fixture.host(), access, "workflow.status", ["runId": id])
        XCTAssertEqual(restored["state"] as? String, "interrupted")
        XCTAssertEqual(fixture.backend.calls.count, 1)
    }

    private func access(_ name: String, scope: Set<String> = []) -> EdgeAgentActionAccess {
        EdgeAgentActionAccess(principal: name) { scope }
    }

    private func recipe(
        steps: [[String: Any]], id: String = "demo", mode: String = "dynamic"
    ) -> [String: Any] {
        ["workflowId": id, "title": id, "mode": mode, "inputs": ["seconds": 8], "steps": steps]
    }

    private func step(
        _ id: String, _ action: String, _ args: [String: Any] = [:], fixed: Bool = false
    ) -> [String: Any] {
        ["id": id, "action": action, "args": args, "fixed": fixed]
    }

    @MainActor
    private func start(
        _ host: EdgeAgentWorkflowHost, _ access: EdgeAgentActionAccess, seconds: Int
    ) async throws -> [String: Any] {
        try await result(host, access, "workflow.run", [
            "workflowId": "demo", "requestId": UUID().uuidString, "overrides": ["seconds": seconds],
        ])
    }

    @MainActor
    private func wait(
        _ host: EdgeAgentWorkflowHost, _ access: EdgeAgentActionAccess, _ run: [String: Any]
    ) async throws -> [String: Any] {
        let id = try XCTUnwrap(run["runId"] as? String)
        for _ in 0..<100 {
            let next = try await result(host, access, "workflow.status", ["runId": id])
            if next["state"] as? String != "queued", next["state"] as? String != "running" { return next }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw EdgeAgentActionFailure(code: "TEST_TIMEOUT", message: "The workflow did not finish.")
    }

    @MainActor
    private func result(
        _ host: EdgeAgentWorkflowHost, _ access: EdgeAgentActionAccess, _ op: String, _ args: [String: Any] = [:]
    ) async throws -> [String: Any] {
        let response = try await call(host, access, op, args)
        XCTAssertEqual(response["ok"] as? Bool, true, "\(response)")
        return try XCTUnwrap(response["result"] as? [String: Any])
    }

    @MainActor
    private func error(
        _ host: EdgeAgentWorkflowHost, _ access: EdgeAgentActionAccess, _ op: String, _ args: [String: Any]
    ) async throws -> String {
        let response = try await call(host, access, op, args)
        XCTAssertEqual(response["ok"] as? Bool, false, "\(response)")
        return try XCTUnwrap((response["error"] as? [String: Any])?["code"] as? String)
    }

    @MainActor
    private func call(
        _ host: EdgeAgentWorkflowHost, _ access: EdgeAgentActionAccess, _ op: String, _ args: [String: Any]
    ) async throws -> [String: Any] {
        let data = try JSONSerialization.data(withJSONObject: ["operation": op, "arguments": args])
        let bytes = await host.handle(data, access: access)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
    }

    private final class Grant: @unchecked Sendable {
        private let lock = NSLock()
        private var bundles: Set<String>?

        init(_ bundles: Set<String>?) { self.bundles = bundles }

        var current: Set<String>? {
            get { lock.withLock { bundles } }
            set { lock.withLock { bundles = newValue } }
        }
    }

    @MainActor
    private struct Fixture {
        static let bundle = "io.edgedeck.recordingfixture"
        let storage = FileManager.default.temporaryDirectory.appendingPathComponent("workflow-\(UUID().uuidString)")
        let backend = Backend()

        func host() -> EdgeAgentWorkflowHost {
            EdgeAgentWorkflowHost(storageDirectory: storage, catalog: { access in
                var ids = ["dock.pin", "settings.get"]
                if access.currentRecordingBundles()?.isEmpty == false {
                    ids += ["recording.list_windows", "recording.start"]
                }
                return ids.map { ["id": $0] }
            }, invoke: backend.invoke)
        }

        func cleanUp() { try? FileManager.default.removeItem(at: storage) }
    }

    @MainActor
    private final class Backend {
        var calls: [(name: String, args: [String: Any])] = []
        var pauseNextCall = false
        var resumeCall: CheckedContinuation<Void, Never>?

        func invoke(_ action: String, _ args: [String: Any], _ access: EdgeAgentActionAccess) async throws -> [String: Any] {
            calls.append((action, args))
            if pauseNextCall {
                pauseNextCall = false
                await withCheckedContinuation { resumeCall = $0 }
            }
            switch action {
            case "recording.list_windows": return ["windows": [["windowId": 17]]]
            case "recording.start": return ["videoPath": "/owned/movie.mp4"]
            case "dock.pin": return ["pinned": true]
            case "settings.get": return ["value": "left"]
            default: throw EdgeAgentActionFailure(code: "TEST_ACTION", message: "Unexpected action.")
            }
        }
    }
}
