import EdgeDeckCore
import Foundation
import XCTest
@testable import EdgeDeck

final class EdgeDeckAGSetRuntimeTests: XCTestCase {
    @MainActor
    func testAppPreferencesAndManualChangesShareTheSameRevision() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let runtime = try fixture.runtime()
        let setting = "deck.right.hover-enabled"
        let original = fixture.preferences.config(for: .right).edgeTriggerEnabled
        let before = try snapshot(call(runtime.host, "read", ["settingId": setting]))
        let revision = try XCTUnwrap(before["revision"] as? String)

        let proposed = try call(runtime.host, "propose", [
            "settingId": setting, "expectedRevision": revision, "value": !original,
        ])
        let proposalID = try XCTUnwrap(proposed["proposalId"] as? String)
        fixture.preferences.setSideEdgeTriggerEnabled(.right, enabled: !original)
        fixture.preferences.setSideEdgeTriggerEnabled(.right, enabled: original)

        let conflict = try call(runtime.host, "apply", ["proposalId": proposalID])
        XCTAssertEqual(conflict["state"] as? String, "conflict")
        let current = try snapshot(call(runtime.host, "read", ["settingId": setting]))
        XCTAssertEqual(current["value"] as? Bool, original)
        XCTAssertNotEqual(current["revision"] as? String, revision)

        let applied = try change(runtime.host, setting: setting, value: !original)
        XCTAssertEqual(applied["state"] as? String, "committed")
        XCTAssertEqual(try snapshot(applied)["activation"] as? String, "effective")
        XCTAssertEqual(fixture.preferences.config(for: .right).edgeTriggerEnabled, !original)
    }

    @MainActor
    func testThemeAndPinnedLayoutUseLiveAppModels() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let runtime = try fixture.runtime()

        _ = try change(runtime.host, setting: "appearance.theme", value: "system")
        XCTAssertEqual(fixture.preferences.appearanceMode, .system)
        let selection = try change(runtime.host, setting: "appearance.theme", value: EdgeSkinPresets.porcelain.id)
        XCTAssertEqual(try snapshot(selection)["activation"] as? String, "effective")
        XCTAssertEqual(fixture.skinStore.activeSkinID, EdgeSkinPresets.porcelain.id)
        XCTAssertNotEqual(fixture.preferences.appearanceMode, .system)

        let layout = try XCTUnwrap(EdgePinnedLayoutMode.allCases.first { $0 != fixture.preferences.pinnedLayoutMode })
        _ = try change(runtime.host, setting: "workbench.pinned-layout", value: layout.rawValue)
        XCTAssertEqual(fixture.preferences.pinnedLayoutMode, layout)
    }

    @MainActor
    func testLocalMCPClientAppliesAndReadsBackARealPreference() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let runtime = try fixture.runtime()
        let server = try EdgeAGSetLocalServer(supportDirectory: fixture.root) { data, principal in
            runtime.host.handle(data, principal: principal)
        }
        defer { server.stop() }
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("skills/edgedeck/scripts/edgedeck-ag-set.py")
        let command = ["python3", "-B", script.path, "--support-dir", fixture.root.path, "--client", "deckai-test"]
        _ = try await Self.run(command + ["grant", "deckai-test"])

        func request(_ operation: String, _ parameters: [String: Any]) async throws -> [String: Any] {
            var call = parameters
            call["protocolVersion"] = "0.1"
            let data = try JSONSerialization.data(withJSONObject: call)
            let text = try XCTUnwrap(String(data: data, encoding: .utf8))
            let bytes = try await Self.run(command + ["call", operation, text])
            let response = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
            XCTAssertEqual(response["ok"] as? Bool, true, String(decoding: bytes, as: UTF8.self))
            return try XCTUnwrap(response["result"] as? [String: Any])
        }

        let address: [String: Any] = ["target": EdgeAGSetHost.target, "settingId": "deck.hover-delay-ms"]
        let original = try await request("read", address)
        let revision = try XCTUnwrap(snapshot(original)["revision"] as? String)
        let proposed = try await request("propose", address.merging([
            "expectedRevision": revision, "value": 317,
        ]) { _, new in new })
        let proposalID = try XCTUnwrap(proposed["proposalId"] as? String)
        let applied = try await request("apply", ["proposalId": proposalID])
        XCTAssertEqual(applied["state"] as? String, "committed")
        XCTAssertEqual(fixture.preferences.edgeTriggerDwellMs, 317)
        let status = try await request("status", ["proposalId": proposalID])
        XCTAssertEqual(try snapshot(status)["value"] as? Int, 317)
    }

    @MainActor
    func testRecordingRequiresAnExplicitScopeBoundToTheCurrentCredential() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let runtime = try fixture.runtime()
        let server = try EdgeAGSetLocalServer(
            supportDirectory: fixture.root,
            recordingHandler: { _, _, bundles in
                (try? JSONSerialization.data(withJSONObject: [
                    "ok": true, "result": ["bundles": bundles.sorted()],
                ])) ?? Data()
            }
        ) { data, principal in
            runtime.host.handle(data, principal: principal)
        }
        defer { server.stop() }

        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("skills/edgedeck/scripts/edgedeck-ag-set.py")
        let client = "rec-test"
        let bundle = "io.edgedeck.recordingfixture"
        let command = ["python3", "-B", script.path, "--support-dir", fixture.root.path, "--client", client]
        let request = command + ["call", "recording.list_windows", #"{"bundleId":"io.edgedeck.recordingfixture"}"#]

        func result(_ command: [String]) async throws -> [String: Any] {
            let data = try await Self.run(command, allowFailure: true)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }

        _ = try await Self.run(command + ["grant", client])
        let denied = try await result(request)
        XCTAssertEqual((denied["error"] as? [String: Any])?["code"] as? String, "RECORDING_NOT_AUTHORIZED")

        _ = try await Self.run(command + ["grant", client, "--record-app", bundle])
        let allowed = try await result(request)
        XCTAssertEqual((allowed["result"] as? [String: Any])?["bundles"] as? [String], [bundle])

        let scopePath = fixture.root.appendingPathComponent("AGSet/recording-clients/\(client).json")
        let oldScope = try Data(contentsOf: scopePath)
        _ = try await Self.run(command + ["revoke", client])
        _ = try await Self.run(command + ["grant", client])
        try oldScope.write(to: scopePath)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: scopePath.path)
        let staleScope = try await result(request)
        XCTAssertEqual((staleScope["error"] as? [String: Any])?["code"] as? String, "RECORDING_NOT_AUTHORIZED")
    }

    @MainActor
    private func change(_ host: EdgeAGSetHost, setting: String, value: Any) throws -> [String: Any] {
        let before = try snapshot(call(host, "read", ["settingId": setting]))
        let revision = try XCTUnwrap(before["revision"])
        let proposal = try call(host, "propose", [
            "settingId": setting, "expectedRevision": revision, "value": value,
        ])
        let id = try XCTUnwrap(proposal["proposalId"])
        return try call(host, "apply", ["proposalId": id])
    }

    @MainActor
    private func call(
        _ host: EdgeAGSetHost, _ operation: String, _ parameters: [String: Any]
    ) throws -> [String: Any] {
        var arguments = parameters
        arguments["protocolVersion"] = "0.1"
        if parameters["settingId"] != nil { arguments["target"] = EdgeAGSetHost.target }
        let request = try JSONSerialization.data(withJSONObject: ["operation": operation, "arguments": arguments])
        let bytes = host.handle(request, principal: "test")
        let response = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        XCTAssertEqual(response["ok"] as? Bool, true, String(decoding: bytes, as: UTF8.self))
        return try XCTUnwrap(response["result"] as? [String: Any])
    }

    private func snapshot(_ result: [String: Any]) throws -> [String: Any] {
        try XCTUnwrap(result["snapshot"] as? [String: Any])
    }

    private static func run(_ arguments: [String], allowFailure: Bool = false) async throws -> Data {
        try await Task.detached {
            let process = Process()
            let pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = arguments
            process.standardOutput = pipe
            process.standardError = pipe
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            if process.terminationStatus != 0 && !allowFailure {
                throw NSError(domain: "EdgeDeckAGSetRuntimeTests", code: Int(process.terminationStatus), userInfo: [
                    NSLocalizedDescriptionKey: String(decoding: data, as: UTF8.self),
                ])
            }
            return data
        }.value
    }

    @MainActor
    private struct Fixture {
        let root: URL
        let preferences: EdgeDeckPreferences
        let skinStore: EdgeSkinStore
        private let suite: String

        init() throws {
            suite = "EdgeDeck.AGSet.\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("ag-\(UUID().uuidString.prefix(8))", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            preferences = EdgeDeckPreferences(defaults: defaults)
            skinStore = EdgeSkinStore(paths: EdgeAppPaths(baseURL: root), preferences: preferences)
        }

        func runtime() throws -> EdgeDeckAGSetRuntime {
            try EdgeDeckAGSetRuntime(
                storageURL: root.appendingPathComponent("settings.json"),
                preferences: preferences,
                skinStore: skinStore
            )
        }

        func cleanUp() {
            preferences.defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
    }
}
