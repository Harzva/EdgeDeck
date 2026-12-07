import EdgeDeckCore
import Foundation
import XCTest

final class EdgeAGSetHostTests: XCTestCase {
    @MainActor
    func testCatalogValidationAndPermissionScope() async throws {
        try withTemporaryLedger { storage in
            let limit = DelayLimit()
            let host = try EdgeAGSetHost(
                storageURL: storage,
                settings: [
                    EdgeAGSetSetting(id: "appearance.delay", title: "Delay", schema: {
                        ["type": "integer", "minimum": 80, "maximum": limit.maximum]
                    }, accepts: { value in
                        guard case .integer(let integer) = value else { return false }
                        return (80...limit.maximum).contains(integer)
                    }, read: { .integer(180) }, project: { _ in .unknown }),
                    EdgeAGSetSetting(
                        id: "permission.recording", title: "Recording", schema: { ["type": "boolean"] },
                        accepts: { value in
                            guard case .boolean = value else { return false }
                            return true
                        }, read: { .boolean(false) }
                    ),
                ],
                authorize: { principal, setting, permission in
                    if principal == "reader" {
                        return setting == "appearance.delay" && permission == .read
                    }
                    return principal == "owner"
                }
            )
            let targets = try XCTUnwrap(try success(host, "catalog")["targets"] as? [[String: Any]])
            XCTAssertEqual(targets.first?["target"] as? [String: String], EdgeAGSetHost.target)
            var descriptors = try XCTUnwrap(targets.first?["settings"] as? [[String: Any]])
            XCTAssertEqual(descriptors.compactMap { $0["settingId"] as? String }, ["appearance.delay", "permission.recording"])
            XCTAssertEqual(descriptors.compactMap { $0["writable"] as? Bool }, [true, false])
            limit.maximum = 500
            let readerTargets = try XCTUnwrap(try success(host, "catalog", principal: "reader")["targets"] as? [[String: Any]])
            descriptors = try XCTUnwrap(readerTargets.first?["settings"] as? [[String: Any]])
            XCTAssertEqual(descriptors.count, 1)
            XCTAssertEqual(descriptors[0]["writable"] as? Bool, false)
            XCTAssertEqual((descriptors[0]["valueSchema"] as? [String: Any])?["maximum"] as? Int, 500)

            let snapshot = try read(host, setting: "appearance.delay")
            let revision = try XCTUnwrap(snapshot["revision"] as? String)
            for malformedValue in [true as Any, "180", 80.5, 501, NSNull()] {
                let response = try call(host, "propose", settingArgs("appearance.delay", [
                    "expectedRevision": revision, "value": malformedValue,
                ]))
                XCTAssertEqual(errorCode(response), "INVALID_VALUE")
            }
            let readOnly = try call(host, "propose", settingArgs("permission.recording", ["expectedRevision": revision, "value": true]))
            XCTAssertEqual(errorCode(readOnly), "READ_ONLY")
            let unsupported = try call(host, "catalog", ["protocolVersion": "0.2"])
            XCTAssertEqual(errorCode(unsupported), "UNSUPPORTED_VERSION")
            let forged = try call(host, "read", settingArgs("appearance.delay", ["principal": "owner"]), principal: "reader")
            XCTAssertEqual(errorCode(forged), "INVALID_REQUEST")
            let unauthorized = try call(host, "read", settingArgs("permission.recording"), principal: "reader")
            XCTAssertEqual(errorCode(unauthorized), "UNAVAILABLE")

            let removedOption = try propose(host, from: snapshot, value: 495)
            limit.maximum = 450
            let denied = try success(host, "apply", ["proposalId": removedOption])
            XCTAssertEqual(denied["state"] as? String, "denied")
            XCTAssertEqual(try read(host)["value"] as? Int, 180)
        }
    }

    @MainActor
    private final class DelayLimit {
        var maximum = 800
    }

    @MainActor
    func testCommitIsIdempotentAcrossRestartAndReceiptsAreHistorical() async throws {
        try withTemporaryLedger { storage in
            let live = Delay()
            let host = try EdgeAGSetHost(storageURL: storage, settings: [live.setting])
            let first = try propose(host, from: read(host), value: 300)
            XCTAssertEqual(try success(host, "status", ["proposalId": first])["state"] as? String, "ready")
            XCTAssertEqual(errorCode(try call(host, "apply", ["proposalId": first], principal: "other")), "UNAVAILABLE")
            let initial = try success(host, "apply", ["proposalId": first])
            XCTAssertEqual(initial["state"] as? String, "committed")
            let initialSnapshot = try XCTUnwrap(initial["snapshot"] as? [String: Any])
            XCTAssertEqual(initialSnapshot["activation"] as? String, "effective")
            XCTAssertEqual(initialSnapshot["value"] as? Int, 300)
            XCTAssertEqual(live.value, 300)
            XCTAssertEqual(live.numberOfProjections, 1)

            let recovered = Delay()
            let restarted = try EdgeAGSetHost(storageURL: storage, settings: [recovered.setting])
            XCTAssertEqual(recovered.value, 300)
            XCTAssertEqual(recovered.numberOfProjections, 1)
            let repeated = try success(restarted, "apply", ["proposalId": first])
            XCTAssertEqual(recovered.numberOfProjections, 1)
            XCTAssertEqual((repeated["snapshot"] as? [String: Any])?["revision"] as? String, initialSnapshot["revision"] as? String)

            let second = try propose(restarted, from: read(restarted), value: 450)
            XCTAssertEqual(try success(restarted, "apply", ["proposalId": second])["state"] as? String, "committed")
            XCTAssertEqual(try read(restarted)["value"] as? Int, 450)
            let historical = try success(restarted, "status", ["proposalId": first])
            XCTAssertEqual((historical["snapshot"] as? [String: Any])?["value"] as? Int, 300)
        }
    }

    @MainActor
    func testManualChangeAndReversionInvalidateOldProposals() async throws {
        try withTemporaryLedger { storage in
            let live = Delay()
            let host = try EdgeAGSetHost(storageURL: storage, settings: [live.setting])
            let initialSnapshot = try read(host)
            let oldProposal = try propose(host, from: initialSnapshot, value: 360)

            for value in [250, 180] {
                // Mirrors the UI's synchronous publisher, which reports the incoming value before assignment.
                try host.recordManualChange(settingID: "appearance.delay", value: .integer(value))
                live.value = value
            }
            let current = try read(host)
            XCTAssertEqual(current["value"] as? Int, initialSnapshot["value"] as? Int)
            XCTAssertNotEqual(current["revision"] as? String, initialSnapshot["revision"] as? String)
            XCTAssertEqual(try success(host, "apply", ["proposalId": oldProposal])["state"] as? String, "conflict")
            XCTAssertEqual(try success(host, "status", ["proposalId": oldProposal])["state"] as? String, "conflict")
            XCTAssertEqual(live.numberOfProjections, 0)
        }
    }

    @MainActor
    func testApplyChecksExpiryAuthorizationAndActualActivation() async throws {
        try withTemporaryLedger { storage in
            let live = Delay()
            var now = Date(timeIntervalSince1970: 1_700_000_000)
            var allowWrite = true
            let host = try EdgeAGSetHost(
                storageURL: storage, settings: [live.setting],
                authorize: { _, _, permission in permission == .read || allowWrite }, now: { now }
            )

            let denied = try propose(host, from: read(host), value: 200)
            allowWrite = false
            XCTAssertEqual(try success(host, "apply", ["proposalId": denied])["state"] as? String, "denied")
            allowWrite = true
            let expired = try propose(host, from: read(host), value: 250)
            now.addTimeInterval(600)
            XCTAssertEqual(try success(host, "apply", ["proposalId": expired])["state"] as? String, "expired")
            now.addTimeInterval(-600)
            XCTAssertEqual(try success(host, "status", ["proposalId": expired])["state"] as? String, "expired")
            XCTAssertEqual(live.numberOfProjections, 0)

            live.useRuntime = false
            let pendingLive = try propose(host, from: read(host), value: 300)
            let outcome = try success(host, "apply", ["proposalId": pendingLive])
            XCTAssertEqual(outcome["state"] as? String, "committed")
            XCTAssertEqual((outcome["snapshot"] as? [String: Any])?["activation"] as? String, "unknown")
            XCTAssertEqual(try read(host)["value"] as? Int, 300)
            XCTAssertEqual(live.value, 180)
        }
    }

    @MainActor
    func testPersistenceFailureDoesNotProjectAndSameProposalCanBeRetried() async throws {
        try withTemporaryLedger { storage in
            let live = Delay()
            let host = try EdgeAGSetHost(storageURL: storage, settings: [live.setting])
            let proposal = try propose(host, from: read(host), value: 320)
            try FileManager.default.removeItem(at: storage)
            try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: false)
            let failed = try call(host, "apply", ["proposalId": proposal])
            XCTAssertEqual(errorCode(failed), "BACKEND_UNAVAILABLE")
            XCTAssertEqual(live.numberOfProjections, 0)
            XCTAssertEqual(try success(host, "status", ["proposalId": proposal])["state"] as? String, "ready")

            try FileManager.default.removeItem(at: storage)
            XCTAssertEqual(try success(host, "apply", ["proposalId": proposal])["state"] as? String, "committed")
            XCTAssertEqual(live.value, 320)
        }
    }

    @MainActor
    private final class Delay {
        var value = 180
        var numberOfProjections = 0
        var useRuntime = true

        var setting: EdgeAGSetSetting {
            EdgeAGSetSetting(id: "appearance.delay", title: "Delay", schema: {
                ["type": "integer", "minimum": 80, "maximum": 800]
            }, accepts: { value in
                guard case .integer(let delay) = value else { return false }
                return (80...800).contains(delay)
            }, read: { .integer(self.value) }, project: { value in
                guard case .integer(let delay) = value else { return .unknown }
                if self.useRuntime { self.value = delay }
                self.numberOfProjections += 1
                return .effective
            })
        }
    }

    @MainActor
    private func withTemporaryLedger(_ work: (URL) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("edgedeck-ag-set-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try work(directory.appendingPathComponent("ledger.json"))
    }

    @MainActor
    private func settingArgs(_ setting: String, _ arguments: [String: Any] = [:]) -> [String: Any] {
        arguments.merging(["target": EdgeAGSetHost.target, "settingId": setting]) { value, _ in value }
    }

    @MainActor
    private func call(
        _ host: EdgeAGSetHost, _ operation: String, _ arguments: [String: Any] = [:], principal: String = "owner"
    ) throws -> [String: Any] {
        let args = arguments.merging(["protocolVersion": "0.1"]) { value, _ in value }
        let request = try JSONSerialization.data(withJSONObject: ["operation": operation, "arguments": args])
        let response = host.handle(request, principal: principal)
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: response) as? [String: Any])
    }

    @MainActor
    private func success(
        _ host: EdgeAGSetHost, _ operation: String, _ arguments: [String: Any] = [:], principal: String = "owner"
    ) throws -> [String: Any] {
        let response = try call(host, operation, arguments, principal: principal)
        XCTAssertEqual(response["ok"] as? Bool, true, "\(response)")
        return try XCTUnwrap(response["result"] as? [String: Any])
    }

    private func errorCode(_ response: [String: Any]) -> String? {
        (response["error"] as? [String: Any])?["code"] as? String
    }

    @MainActor
    private func read(_ host: EdgeAGSetHost, setting: String = "appearance.delay") throws -> [String: Any] {
        try XCTUnwrap(try success(host, "read", settingArgs(setting))["snapshot"] as? [String: Any])
    }

    @MainActor
    private func propose(_ host: EdgeAGSetHost, from before: [String: Any], value: Int) throws -> String {
        let revision = try XCTUnwrap(before["revision"] as? String)
        let result = try success(host, "propose", settingArgs("appearance.delay", ["expectedRevision": revision, "value": value]))
        XCTAssertEqual(result["state"] as? String, "ready")
        return try XCTUnwrap(result["proposalId"] as? String)
    }
}
