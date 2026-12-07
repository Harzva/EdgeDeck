import CoreFoundation
import EdgeDeckCore
import Foundation

/// Adapts the App's existing native operations to the shared Agent action catalog.
@MainActor
final class EdgeDeckWorkflowActions {
    private enum Action: String, CaseIterable {
        case pin = "dock.pin"
        case listWindows = "recording.list_windows"
        case startRecording = "recording.start"
        case recordingStatus = "recording.status"
        case stopRecording = "recording.stop"
        case waitForRecording = "recording.wait"
        case listSettings = "settings.catalog"
        case getSetting = "settings.get"
        case setSetting = "settings.set"

        var requiresRecordingGrant: Bool {
            switch self {
            case .pin, .listSettings, .getSetting, .setSetting: false
            default: true
            }
        }

        var readOnly: Bool {
            switch self {
            case .listWindows, .recordingStatus, .waitForRecording, .listSettings, .getSetting: true
            default: false
            }
        }
    }

    private struct Description {
        let title: String
        let inputs: [String: Any]
        let requiredInputs: [String]
        let outputSchema: [String: Any]
    }

    private let settings: EdgeAGSetHost
    private let recording: EdgeAgentRecordingActions
    private let pinnedStore: EdgePinnedDockStore

    init(settings: EdgeAGSetHost, recording: EdgeAgentRecordingActions, pinnedStore: EdgePinnedDockStore) {
        self.settings = settings
        self.recording = recording
        self.pinnedStore = pinnedStore
    }

    func catalog(_ access: EdgeAgentActionAccess) throws -> [[String: Any]] {
        let bundles = try authorizedBundles(access)
        return Action.allCases
            .filter { !$0.requiresRecordingGrant || !bundles.isEmpty }
            .map { action in
                let description = Self.describe(action, bundles: bundles)
                return [
                    "id": action.rawValue,
                    "title": description.title,
                    "readOnly": action.readOnly,
                    "inputSchema": Self.object(description.inputs, required: description.requiredInputs),
                    "outputSchema": description.outputSchema,
                ]
            }
    }

    func invoke(
        _ id: String,
        arguments: [String: Any],
        access: EdgeAgentActionAccess
    ) async throws -> [String: Any] {
        let bundles = try authorizedBundles(access)
        guard let action = Action(rawValue: id) else {
            throw EdgeAgentActionFailure(code: "ACTION_NOT_FOUND", message: "This EdgeDeck action is not available.")
        }
        if action.requiresRecordingGrant, bundles.isEmpty {
            throw EdgeAgentActionFailure(
                code: "RECORDING_NOT_AUTHORIZED", message: "This client has no recording grant."
            )
        }
        let description = Self.describe(action, bundles: bundles)
        let keys = Set(arguments.keys)
        guard keys.isSubset(of: description.inputs.keys),
              Set(description.requiredInputs).isSubset(of: keys) else {
            throw Self.invalidArguments
        }
        switch action {
        case .pin:
            return try pin(arguments)
        case .listSettings:
            return try settingCall("catalog", arguments: [:], principal: access.principal)
        case .getSetting:
            let settingId = try Self.settingID(arguments)
            return try readSetting(settingId, principal: access.principal)
        case .setSetting:
            return try setSetting(arguments, principal: access.principal)
        case .waitForRecording:
            return try await waitForRecording(arguments, access: access)
        case .startRecording:
            var start = arguments
            if start["requestId"] == nil { start["requestId"] = UUID().uuidString.lowercased() }
            let receipt = try await recordingCall(action, arguments: start, access: access)
            try Self.checkRecordingFailure(receipt)
            return receipt
        case .stopRecording:
            let receipt = try await recordingCall(action, arguments: arguments, access: access)
            try Self.checkRecordingFailure(receipt)
            return receipt
        case .listWindows, .recordingStatus:
            return try await recordingCall(action, arguments: arguments, access: access)
        }
    }

    private func recordingCall(
        _ action: Action,
        arguments: [String: Any],
        access: EdgeAgentActionAccess
    ) async throws -> [String: Any] {
        let bundles = try authorizedBundles(access)
        guard !bundles.isEmpty else {
            throw EdgeAgentActionFailure(
                code: "RECORDING_NOT_AUTHORIZED", message: "This client has no recording grant."
            )
        }
        let payload = try Self.payload(operation: action.rawValue, arguments: arguments)
        let data = await recording.handle(payload, principal: access.principal, allowedBundles: bundles)
        // A long recording call can suspend with a previously valid grant. Check before releasing the receipt.
        guard try authorizedBundles(access) == bundles else {
            throw EdgeAgentActionFailure(
                code: "RECORDING_NOT_AUTHORIZED", message: "The client's recording grant changed during the action."
            )
        }
        return try Self.result(data)
    }

    private func waitForRecording(_ arguments: [String: Any], access: EdgeAgentActionAccess) async throws -> [String: Any] {
        guard let id = arguments["recordingId"] as? String, UUID(uuidString: id) != nil else {
            throw Self.invalidArguments
        }
        let timeout: Int
        if let raw = arguments["timeoutSeconds"] {
            guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  let seconds = Int(exactly: number.doubleValue), (1...3_660).contains(seconds) else {
                throw Self.invalidArguments
            }
            timeout = seconds
        } else {
            timeout = 120
        }

        let identifier = ["recordingId": id]
        let deadline = ContinuousClock.now + .seconds(timeout)
        while true {
            try Task.checkCancellation()
            let receipt = try await recordingCall(.recordingStatus, arguments: identifier, access: access)
            try Self.checkRecordingFailure(receipt)
            if receipt["state"] as? String == "saved" {
                let path = receipt["videoPath"] as? String
                guard let path, path.hasPrefix("/") else { throw Self.invalidReceipt }
                return receipt
            }
            guard ContinuousClock.now < deadline else {
                throw EdgeAgentActionFailure(
                    code: "RECORDING_WAIT_TIMEOUT", message: "The recording is still active. Check its original recording ID."
                )
            }
            try await Task.sleep(for: .milliseconds(300))
        }
    }

    private func readSetting(_ settingId: String, principal: String) throws -> [String: Any] {
        try settingCall(
            "read", arguments: ["target": EdgeAGSetHost.target, "settingId": settingId], principal: principal
        )
    }

    private func setSetting(_ arguments: [String: Any], principal: String) throws -> [String: Any] {
        let settingId = try Self.settingID(arguments)
        guard let value = arguments["value"] else { throw Self.invalidArguments }
        let revision: String
        if let expectedRevision = arguments["expectedRevision"] {
            guard let provided = expectedRevision as? String, (1...128).contains(provided.count) else {
                throw Self.invalidArguments
            }
            revision = provided
        } else {
            let snapshot = try readSetting(settingId, principal: principal)["snapshot"] as? [String: Any]
            guard let observed = snapshot?["revision"] as? String else { throw Self.invalidReceipt }
            revision = observed
        }
        let proposal = try settingCall("propose", arguments: [
            "target": EdgeAGSetHost.target, "settingId": settingId, "expectedRevision": revision, "value": value,
        ], principal: principal)
        guard let id = proposal["proposalId"] as? String, proposal["state"] as? String == "ready" else {
            throw Self.invalidReceipt
        }
        var receipt = try settingCall("apply", arguments: ["proposalId": id], principal: principal)
        guard receipt["state"] as? String == "committed" else {
            if receipt["state"] as? String == "conflict" {
                throw EdgeAgentActionFailure(code: "REVISION_CONFLICT", message: "The setting changed before it could be applied.")
            }
            throw EdgeAgentActionFailure(code: "SETTING_NOT_COMMITTED", message: "EdgeDeck did not commit the setting change.")
        }
        guard let snapshot = receipt["snapshot"] as? [String: Any], snapshot["activation"] is String else {
            throw Self.invalidReceipt
        }
        receipt["settingId"] = settingId
        return receipt
    }

    private func settingCall(_ operation: String, arguments: [String: Any], principal: String) throws -> [String: Any] {
        var arguments = arguments
        arguments["protocolVersion"] = "0.1"
        let payload = try Self.payload(operation: operation, arguments: arguments)
        return try Self.result(settings.handle(payload, principal: principal))
    }

    private func pin(_ arguments: [String: Any]) throws -> [String: Any] {
        guard let path = arguments["filePath"] as? String, path.hasPrefix("/"),
              path.utf8.count <= 4_096, !path.utf8.contains(0) else {
            throw Self.invalidArguments
        }
        let title: String?
        if let supplied = arguments["title"] {
            guard let value = supplied as? String, value.count <= 256 else { throw Self.invalidArguments }
            title = value
        } else {
            title = nil
        }
        let side: EdgeDockSide
        if let supplied = arguments["side"] {
            guard let value = supplied as? String, let requested = EdgeDockSide(rawValue: value) else {
                throw Self.invalidArguments
            }
            side = requested
        } else {
            side = .left
        }

        let file = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: file.path) else {
            throw EdgeAgentActionFailure(code: "PIN_FILE_NOT_FOUND", message: "The requested local file or folder does not exist.")
        }
        do {
            let item = try pinnedStore.pin(
                fileURL: file, title: title, side: side,
                handoff: EdgePinnedHandoffMetadata(sourceAgent: "DeckAI", summaryNote: "EdgeDeck Agent pin")
            )
            var result: [String: Any] = [
                "itemId": item.id.uuidString.lowercased(), "filePath": item.target,
                "side": item.side.rawValue, "title": item.title, "kind": item.kind.rawValue,
            ]
            if let link = item.managedSymlinkPath { result["managedLinkPath"] = link }
            return result
        } catch {
            throw EdgeAgentActionFailure(code: "PIN_FAILED", message: "EdgeDeck could not pin the requested item.")
        }
    }

    private func authorizedBundles(_ access: EdgeAgentActionAccess) throws -> Set<String> {
        guard !access.principal.isEmpty, let bundles = access.currentRecordingBundles() else {
            throw EdgeAgentActionFailure(code: "UNAVAILABLE", message: "No active grant for this client.")
        }
        return bundles
    }

    private static var invalidArguments: EdgeAgentActionFailure {
        EdgeAgentActionFailure(code: "INVALID_ACTION_ARGUMENTS", message: "The action arguments do not match its catalog schema.")
    }

    private static var invalidReceipt: EdgeAgentActionFailure {
        EdgeAgentActionFailure(code: "ACTION_RECEIPT_INVALID", message: "EdgeDeck could not read the action receipt.")
    }

    private static func settingID(_ arguments: [String: Any]) throws -> String {
        guard let id = arguments["settingId"] as? String, (1...128).contains(id.count) else {
            throw invalidArguments
        }
        return id
    }

    private static func checkRecordingFailure(_ receipt: [String: Any]) throws {
        if let state = receipt["state"] as? String, ["failed", "cancelled"].contains(state) {
            throw EdgeAgentActionFailure(
                code: state == "failed" ? "RECORDING_FAILED" : "RECORDING_CANCELLED",
                message: receipt["message"] as? String ?? "The recording did not produce a saved video."
            )
        }
    }

    private static func payload(operation: String, arguments: [String: Any]) throws -> Data {
        let request: [String: Any] = ["operation": operation, "arguments": arguments]
        guard let data = try? JSONSerialization.data(withJSONObject: request) else { throw invalidArguments }
        return data
    }

    private static func result(_ data: Data) throws -> [String: Any] {
        guard let response = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let ok = response["ok"] as? Bool else { throw invalidReceipt }
        if ok, let result = response["result"] as? [String: Any] { return result }
        if !ok, let error = response["error"] as? [String: String],
           let code = error["code"], let message = error["message"] {
            throw EdgeAgentActionFailure(code: code, message: message)
        }
        throw invalidReceipt
    }

    private static func describe(_ action: Action, bundles: Set<String>) -> Description {
        let string = ["type": "string"]
        let uuid = ["type": "string", "format": "uuid"]
        let number = ["type": "number"]
        let integer = ["type": "integer"]
        let side: [String: Any] = ["type": "string", "enum": EdgeDockSide.allCases.map(\.rawValue)]
        let bundle: [String: Any] = ["type": "string", "enum": bundles.sorted()]
        let settingValue = ["type": ["boolean", "integer", "string"]]
        let snapshot = object([
            "value": settingValue, "revision": string, "activation": string,
        ], required: ["value", "revision", "activation"])
        let recordingProperties: [String: Any] = [
            "recordingId": uuid, "requestId": uuid, "bundleId": string, "windowId": integer,
            "state": ["enum": ["starting", "recording", "finishing", "saved", "failed", "cancelled"]],
            "requestedDurationSeconds": integer, "capturesSystemAudio": ["type": "boolean"],
            "elapsedSeconds": integer, "videoPath": string, "durationSeconds": number, "fileSizeBytes": integer,
            "width": integer, "height": integer, "pinSide": side, "pinState": string, "pinnedItemId": uuid,
            "message": string,
        ]
        let recordingSchema = object(recordingProperties, required: ["recordingId", "state"])

        switch action {
        case .pin:
            return Description(
                title: "Pin a local file or folder",
                inputs: [
                    "filePath": ["type": "string", "pattern": "^/", "maxLength": 4096],
                    "side": side, "title": ["type": "string", "maxLength": 256],
                ],
                requiredInputs: ["filePath"],
                outputSchema: object([
                    "itemId": uuid, "filePath": string, "side": side, "title": string,
                    "kind": string, "managedLinkPath": string,
                ], required: ["itemId", "filePath", "side", "title", "kind"])
            )
        case .listWindows:
            let window = object(["windowId": integer, "width": number, "height": number], required: ["windowId", "width", "height"])
            return Description(
                title: "List visible windows of an authorized application",
                inputs: ["bundleId": bundle], requiredInputs: ["bundleId"],
                outputSchema: object(["windows": ["type": "array", "items": window]], required: ["windows"])
            )
        case .startRecording:
            let crop = object([
                "x": ["type": "number", "minimum": 0], "y": ["type": "number", "minimum": 0],
                "width": ["type": "number", "minimum": 16], "height": ["type": "number", "minimum": 16],
            ], required: ["x", "y", "width", "height"])
            return Description(
                title: "Start recording an authorized application window",
                inputs: [
                    "bundleId": bundle,
                    "windowId": ["type": "integer", "minimum": 1, "maximum": 4_294_967_295],
                    "durationSeconds": ["type": "integer", "minimum": 1, "maximum": 3600],
                    "crop": crop, "capturesSystemAudio": ["type": "boolean"], "pinSide": side,
                    "requestId": [
                        "type": "string", "format": "uuid",
                        "description": "Omit this in reusable workflows to generate a fresh ID. For direct retries, pass the same caller-generated ID.",
                    ],
                ],
                requiredInputs: ["bundleId", "durationSeconds"], outputSchema: recordingSchema
            )
        case .recordingStatus, .stopRecording:
            return Description(
                title: action == .recordingStatus ? "Read a recording receipt" : "Stop a recording",
                inputs: ["recordingId": uuid], requiredInputs: ["recordingId"], outputSchema: recordingSchema
            )
        case .waitForRecording:
            return Description(
                title: "Wait for a recording to save",
                inputs: [
                    "recordingId": uuid,
                    "timeoutSeconds": ["type": "integer", "minimum": 1, "maximum": 3660, "default": 120],
                ],
                requiredInputs: ["recordingId"],
                outputSchema: object(recordingProperties, required: ["recordingId", "state", "videoPath"])
            )
        case .listSettings:
            return Description(
                title: "Discover authorized EdgeDeck settings", inputs: [:], requiredInputs: [],
                outputSchema: object(["targets": ["type": "array"]], required: ["targets"])
            )
        case .getSetting:
            return Description(
                title: "Read an EdgeDeck setting and its revision",
                inputs: ["settingId": ["type": "string", "maxLength": 128]], requiredInputs: ["settingId"],
                outputSchema: object([
                    "target": ["type": "object"], "settingId": string, "snapshot": snapshot,
                ], required: ["target", "settingId", "snapshot"])
            )
        case .setSetting:
            return Description(
                title: "Commit an EdgeDeck setting change",
                inputs: [
                    "settingId": ["type": "string", "maxLength": 128], "value": settingValue,
                    "expectedRevision": ["type": "string", "maxLength": 128],
                ],
                requiredInputs: ["settingId", "value"],
                outputSchema: object([
                    "settingId": string, "state": ["const": "committed"], "proposalId": uuid, "snapshot": snapshot,
                ], required: ["settingId", "state", "proposalId", "snapshot"])
            )
        }
    }

    private static func object(_ properties: [String: Any], required: [String]) -> [String: Any] {
        ["type": "object", "properties": properties, "required": required, "additionalProperties": false]
    }
}
