import CoreFoundation
import Darwin
import Foundation

public enum EdgeAGSetValue: Codable, Equatable, Sendable {
    case boolean(Bool)
    case integer(Int)
    case string(String)

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Bool.self) {
            self = .boolean(value)
        } else if let value = try? container.decode(Int.self) {
            self = .integer(value)
        } else {
            self = .string(try container.decode(String.self))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .boolean(let value): try container.encode(value)
        case .integer(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        }
    }

    fileprivate init?(json: Any) {
        switch json {
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                self = .boolean(number.boolValue)
            } else if abs(number.doubleValue) <= 9_007_199_254_740_991,
                      let integer = Int(exactly: number.doubleValue) {
                self = .integer(integer)
            } else {
                return nil
            }
        case let string as String:
            self = .string(string)
        default:
            return nil
        }
    }

    fileprivate var json: Any {
        switch self {
        case .boolean(let value): return value
        case .integer(let value): return value
        case .string(let value): return value
        }
    }
}

public enum EdgeAGSetActivation: String, Codable, Equatable, Sendable {
    case effective
    case pending
    case restartRequired = "restart_required"
    case unknown
}

public enum EdgeAGSetPermission: Equatable, Sendable {
    case read
    case write
}

@MainActor
public struct EdgeAGSetSetting {
    public let id: String
    fileprivate let title: String
    fileprivate let schema: @MainActor () -> [String: Any]
    fileprivate let accepts: @MainActor (EdgeAGSetValue) -> Bool
    fileprivate let read: @MainActor () -> EdgeAGSetValue
    fileprivate let project: (@MainActor (EdgeAGSetValue) -> EdgeAGSetActivation)?
    fileprivate let activation: (@MainActor () -> EdgeAGSetActivation)?

    public init(
        id: String,
        title: String,
        schema: @escaping @MainActor () -> [String: Any],
        accepts: @escaping @MainActor (EdgeAGSetValue) -> Bool,
        read: @escaping @MainActor () -> EdgeAGSetValue,
        project: (@MainActor (EdgeAGSetValue) -> EdgeAGSetActivation)? = nil,
        activation: (@MainActor () -> EdgeAGSetActivation)? = nil
    ) {
        self.id = id
        self.title = title
        self.schema = schema
        self.accepts = accepts
        self.read = read
        self.project = project
        self.activation = activation
    }
}

/// A live single-writer AG Set 0.1 host. The transport passes the verified caller identity separately
/// from the request. The ledger commits the value, revision and receipt before projecting onto the App.
@MainActor
public final class EdgeAGSetHost {
    public static let target = ["appId": "edgedeck", "scope": "app"]

    private enum Failure: String, Error {
        case invalidRequest = "INVALID_REQUEST"
        case unsupportedVersion = "UNSUPPORTED_VERSION"
        case unavailable = "UNAVAILABLE"
        case readOnly = "READ_ONLY"
        case invalidValue = "INVALID_VALUE"
        case revisionConflict = "REVISION_CONFLICT"
        case backendUnavailable = "BACKEND_UNAVAILABLE"

        var message: String {
            switch self {
            case .invalidRequest: return "The AG Set request is malformed."
            case .unsupportedVersion: return "The supported protocol version is 0.1."
            case .unavailable: return "The requested target, setting, or proposal is unavailable."
            case .readOnly: return "The requested setting is read-only."
            case .invalidValue: return "The value does not match the setting schema."
            case .revisionConflict: return "The setting changed. Read it again before proposing a new value."
            case .backendUnavailable: return "EdgeDeck could not verify the setting or persist the operation."
            }
        }
    }

    private enum ProposalState: String, Codable {
        case ready
        case expired
        case conflict
        case denied
        case committed
    }

    private struct Snapshot: Codable, Equatable {
        let value: EdgeAGSetValue
        let revision: String
        var activation: EdgeAGSetActivation

        var json: [String: Any] {
            ["value": value.json, "revision": revision, "activation": activation.rawValue]
        }
    }

    private struct Proposal: Codable {
        let principal: String
        let settingID: String
        let expectedRevision: String
        let value: EdgeAGSetValue
        let expiresAt: Int64
        var state: ProposalState = .ready
        var receipt: Snapshot?
    }

    private struct Ledger: Codable {
        var settings: [String: Snapshot] = [:]
        var proposals: [String: Proposal] = [:]
    }

    private let storageURL: URL
    private let settings: [String: EdgeAGSetSetting]
    private let authorize: @MainActor (String, String, EdgeAGSetPermission) -> Bool
    private let now: @MainActor () -> Date
    private var ledger: Ledger
    private var projectingSettingIDs: Set<String> = []
    private var unsavedManualChanges: [String: Snapshot] = [:]

    public init(
        storageURL: URL,
        settings: [EdgeAGSetSetting],
        authorize: @escaping @MainActor (String, String, EdgeAGSetPermission) -> Bool = { _, _, _ in true },
        now: @escaping @MainActor () -> Date = { Date() }
    ) throws {
        self.storageURL = storageURL
        self.authorize = authorize
        self.now = now
        var registered: [String: EdgeAGSetSetting] = [:]
        for setting in settings {
            guard Self.isSettingID(setting.id), !setting.title.isEmpty,
                  setting.title.count <= 160, registered[setting.id] == nil else {
                throw Failure.invalidRequest
            }
            registered[setting.id] = setting
        }
        self.settings = registered
        do {
            ledger = try JSONDecoder().decode(Ledger.self, from: Data(contentsOf: storageURL))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            ledger = Ledger()
        }
        try restore()
    }

    /// Observers supply the new value synchronously, even if the user subsequently changes it back.
    public func recordManualChange(
        settingID: String,
        value: EdgeAGSetValue,
        activation: EdgeAGSetActivation = .effective
    ) throws {
        guard !projectingSettingIDs.contains(settingID) else { return }
        guard let setting = settings[settingID], setting.accepts(value) else { throw Failure.invalidValue }
        unsavedManualChanges[settingID] = Snapshot(value: value, revision: Self.revision(), activation: activation)
        try flushManualChanges()
    }

    public func handle(_ data: Data, principal: String) -> Data {
        let response: [String: Any]
        do {
            guard !principal.isEmpty else { throw Failure.unavailable }
            guard let request = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  Set(request.keys) == ["operation", "arguments"],
                  let operation = request["operation"] as? String,
                  let arguments = request["arguments"] as? [String: Any],
                  let version = arguments["protocolVersion"] as? String else {
                throw Failure.invalidRequest
            }
            guard version == "0.1" else { throw Failure.unsupportedVersion }
            let result = try process(operation: operation, arguments: arguments, principal: principal)
            response = ["protocolVersion": "0.1", "ok": true, "result": result]
        } catch let failure as Failure {
            response = Self.errorResponse(failure)
        } catch {
            response = Self.errorResponse(.backendUnavailable)
        }
        return (try? JSONSerialization.data(withJSONObject: response, options: [.sortedKeys])) ??
            Data(#"{"protocolVersion":"0.1","ok":false,"error":{"code":"BACKEND_UNAVAILABLE","message":"EdgeDeck could not encode its response."}}"#.utf8)
    }

    private func process(operation: String, arguments: [String: Any], principal: String) throws -> [String: Any] {
        switch operation {
        case "catalog":
            guard Set(arguments.keys).isSubset(of: ["protocolVersion", "target"]) else { throw Failure.invalidRequest }
            if let requested = arguments["target"] {
                guard try isEdgeDeckTarget(requested) else { return ["targets": [] as [[String: Any]]] }
            }
            return catalog(principal: principal)
        case "read":
            guard Set(arguments.keys) == ["protocolVersion", "target", "settingId"] else {
                throw Failure.invalidRequest
            }
            let setting = try settingForRequest(arguments, principal: principal)
            let snapshot = try currentSnapshot(setting)
            return ["target": Self.target, "settingId": setting.id, "snapshot": snapshot.json]
        case "propose":
            guard Set(arguments.keys) == ["protocolVersion", "target", "settingId", "expectedRevision", "value"],
                  let revision = arguments["expectedRevision"] as? String,
                  (1...128).contains(revision.count) else {
                throw Failure.invalidRequest
            }
            let setting = try settingForRequest(arguments, principal: principal)
            guard setting.project != nil else { throw Failure.readOnly }
            guard authorize(principal, setting.id, .write) else { throw Failure.unavailable }
            guard let rawValue = arguments["value"], let value = EdgeAGSetValue(json: rawValue),
                  setting.accepts(value) else { throw Failure.invalidValue }
            return try propose(setting: setting, principal: principal, revision: revision, value: value)
        case "apply", "status":
            guard Set(arguments.keys) == ["protocolVersion", "proposalId"],
                  let id = arguments["proposalId"] as? String, Self.isProposalID(id) else {
                throw Failure.invalidRequest
            }
            return try resolve(id: id, principal: principal, apply: operation == "apply")
        default:
            throw Failure.invalidRequest
        }
    }

    private func catalog(principal: String) -> [String: Any] {
        let descriptors: [[String: Any]] = settings.values.sorted { $0.id < $1.id }.compactMap { setting in
            guard authorize(principal, setting.id, .read) else { return nil }
            return [
                "settingId": setting.id,
                "title": setting.title,
                "valueSchema": setting.schema(),
                "writable": setting.project != nil && authorize(principal, setting.id, .write),
                "confirmation": "none",
            ]
        }
        let targets: [[String: Any]] = descriptors.isEmpty ? [] : [
            ["target": Self.target, "title": "EdgeDeck", "settings": descriptors],
        ]
        return ["targets": targets]
    }

    private func settingForRequest(_ arguments: [String: Any], principal: String) throws -> EdgeAGSetSetting {
        guard let target = arguments["target"],
              let settingID = arguments["settingId"] as? String, Self.isSettingID(settingID) else {
            throw Failure.invalidRequest
        }
        guard try isEdgeDeckTarget(target), let setting = settings[settingID],
              authorize(principal, settingID, .read) else { throw Failure.unavailable }
        return setting
    }

    private func propose(setting: EdgeAGSetSetting, principal: String, revision: String, value: EdgeAGSetValue) throws -> [String: Any] {
        let snapshot = try currentSnapshot(setting)
        guard revision == snapshot.revision else { throw Failure.revisionConflict }
        let id = Self.revision()
        let currentTime = milliseconds()
        let expiresAt = currentTime + 10 * 60 * 1_000
        var next = ledger
        let retainedSince = currentTime - 7 * 24 * 60 * 60 * 1_000
        next.proposals = next.proposals.filter { $0.value.expiresAt >= retainedSince }
        next.proposals[id] = Proposal(
            principal: principal,
            settingID: setting.id,
            expectedRevision: revision,
            value: value,
            expiresAt: expiresAt
        )
        try persist(next)
        return [
            "proposalId": id, "state": ProposalState.ready.rawValue, "target": Self.target,
            "settingId": setting.id, "before": snapshot.json, "proposedValue": value.json, "expiresAt": expiresAt,
        ]
    }

    private func resolve(id: String, principal: String, apply: Bool) throws -> [String: Any] {
        guard var proposal = ledger.proposals[id], proposal.principal == principal,
              let setting = settings[proposal.settingID], authorize(principal, setting.id, .read) else {
            throw Failure.unavailable
        }
        guard proposal.state == .ready else { return outcome(id: id, proposal: proposal) }
        if milliseconds() >= proposal.expiresAt {
            proposal.state = .expired
            var next = ledger
            next.proposals[id] = proposal
            try persist(next)
            return outcome(id: id, proposal: proposal)
        }
        guard apply else { return outcome(id: id, proposal: proposal) }

        let current = try currentSnapshot(setting)
        var next = ledger
        if milliseconds() >= proposal.expiresAt {
            proposal.state = .expired
        } else if setting.project == nil || !authorize(principal, setting.id, .write) || !setting.accepts(proposal.value) {
            proposal.state = .denied
        } else if current.revision != proposal.expectedRevision {
            proposal.state = .conflict
        } else {
            let snapshot = Snapshot(value: proposal.value, revision: Self.revision(), activation: .pending)
            proposal.receipt = snapshot
            proposal.state = .committed
            next.settings[setting.id] = snapshot
        }
        next.proposals[id] = proposal
        try persist(next)
        if var snapshot = proposal.receipt {
            snapshot.activation = project(snapshot.value, via: setting)
            var projected = ledger
            projected.settings[setting.id] = snapshot
            proposal.receipt = snapshot
            projected.proposals[id] = proposal
            // A failed follow-up write leaves a valid receipt at its already-persisted pending state.
            try? persist(projected)
        }
        return outcome(id: id, proposal: ledger.proposals[id] ?? proposal)
    }

    private func outcome(id: String, proposal: Proposal) -> [String: Any] {
        var result: [String: Any] = ["proposalId": id, "state": proposal.state.rawValue]
        if proposal.state == .committed {
            if let receipt = proposal.receipt, receipt.value == proposal.value, receipt.revision != proposal.expectedRevision {
                result["snapshot"] = receipt.json
            } else {
                result["state"] = "unknown"
            }
        }
        return result
    }

    private func currentSnapshot(_ setting: EdgeAGSetSetting) throws -> Snapshot {
        try flushManualChanges()
        guard var snapshot = ledger.settings[setting.id] else { throw Failure.backendUnavailable }
        let stored = snapshot
        let liveValue = setting.read()
        if setting.project == nil || !setting.accepts(snapshot.value) || snapshot.activation == .effective {
            guard setting.accepts(liveValue) else { throw Failure.backendUnavailable }
            if snapshot.value != liveValue {
                snapshot = Snapshot(
                    value: liveValue, revision: Self.revision(), activation: setting.activation?() ?? .effective
                )
            }
        }
        if liveValue == snapshot.value, let activation = setting.activation {
            snapshot.activation = activation()
        }
        if snapshot != stored {
            var next = ledger
            next.settings[setting.id] = snapshot
            try persist(next)
        }
        return snapshot
    }

    private func restore() throws {
        var next = ledger
        for setting in settings.values.sorted(by: { $0.id < $1.id }) {
            let live = setting.read()
            if var stored = next.settings[setting.id], setting.project != nil, setting.accepts(stored.value) {
                if live != stored.value {
                    stored.activation = project(stored.value, via: setting)
                } else {
                    stored.activation = setting.activation?() ?? .effective
                }
                next.settings[setting.id] = stored
            } else if next.settings[setting.id]?.value != live {
                guard setting.accepts(live) else { throw Failure.backendUnavailable }
                next.settings[setting.id] = Snapshot(
                    value: live, revision: Self.revision(), activation: setting.activation?() ?? .effective
                )
            }
        }
        try persist(next)
    }

    private func project(_ value: EdgeAGSetValue, via setting: EdgeAGSetSetting) -> EdgeAGSetActivation {
        guard let project = setting.project else { return .unknown }
        projectingSettingIDs.insert(setting.id)
        defer { projectingSettingIDs.remove(setting.id) }
        let activation = project(value)
        if activation == .effective, setting.read() != value { return .unknown }
        return activation
    }

    private func flushManualChanges() throws {
        guard !unsavedManualChanges.isEmpty else { return }
        var next = ledger
        next.settings.merge(unsavedManualChanges) { _, new in new }
        try persist(next)
        unsavedManualChanges.removeAll(keepingCapacity: true)
    }

    private func persist(_ next: Ledger) throws {
        let directory = storageURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let temporary = directory.appendingPathComponent(".ag-set-\(Self.revision()).tmp")
        defer { try? FileManager.default.removeItem(at: temporary) }
        let data = try JSONEncoder().encode(next)
        let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw Failure.backendUnavailable }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
        defer { try? file.close() }
        try file.write(contentsOf: data)
        try file.synchronize()
        guard rename(temporary.path, storageURL.path) == 0 else { throw Failure.backendUnavailable }
        ledger = next
    }

    private func milliseconds() -> Int64 {
        Int64(now().timeIntervalSince1970 * 1_000)
    }

    private func isEdgeDeckTarget(_ raw: Any) throws -> Bool {
        guard let target = raw as? [String: String], let appID = target["appId"],
              appID.range(of: #"^[a-z][a-z0-9-]{0,62}$"#, options: .regularExpression) != nil,
              let scope = target["scope"] else { throw Failure.invalidRequest }
        if scope == "app" {
            guard Set(target.keys) == ["appId", "scope"] else { throw Failure.invalidRequest }
            return target == Self.target
        }
        guard ["account", "workspace", "device"].contains(scope), Set(target.keys) == ["appId", "scope", "targetId"],
              let targetID = target["targetId"], targetID.range(of: #"^[A-Za-z0-9][A-Za-z0-9_.:-]{0,127}$"#, options: .regularExpression) != nil else {
            throw Failure.invalidRequest
        }
        return false
    }

    private static func errorResponse(_ failure: Failure) -> [String: Any] {
        ["protocolVersion": "0.1", "ok": false, "error": ["code": failure.rawValue, "message": failure.message]]
    }

    private static func isSettingID(_ value: String) -> Bool {
        value.count <= 128 && value.range(of: #"^[a-z][a-z0-9-]*(\.[a-z][a-z0-9-]*)+$"#, options: .regularExpression) != nil
    }

    private static func isProposalID(_ value: String) -> Bool {
        value.count == 36 && value.range(
            of: #"^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$"#,
            options: .regularExpression
        ) != nil
    }

    private static func revision() -> String { UUID().uuidString.lowercased() }
}
