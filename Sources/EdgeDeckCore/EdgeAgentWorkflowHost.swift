import Darwin
import Foundation

/// The transport supplies a credential-bound identity and a fresh authorization check.
public struct EdgeAgentActionAccess: Sendable {
    public let principal: String
    private let validate: @Sendable () -> Set<String>?

    public init(principal: String, validate: @escaping @Sendable () -> Set<String>?) {
        self.principal = principal
        self.validate = validate
    }

    public func currentRecordingBundles() -> Set<String>? { validate() }
}

public struct EdgeAgentActionFailure: Error, Codable, Equatable, Sendable {
    public let code: String
    public let message: String

    public init(code: String, message: String) {
        self.code = code
        self.message = message
    }
}

@MainActor
public final class EdgeAgentWorkflowHost {
    private typealias Object = [String: JSONValue]

    private indirect enum JSONValue: Codable, Equatable {
        case object(Object)
        case array([JSONValue])
        case string(String)
        case boolean(Bool)
        case integer(Int64)
        case number(Double)
        case null

        init(from decoder: any Decoder) throws {
            let value = try decoder.singleValueContainer()
            if value.decodeNil() {
                self = .null
            } else if let object = try? value.decode(Object.self) {
                self = .object(object)
            } else if let array = try? value.decode([JSONValue].self) {
                self = .array(array)
            } else if let string = try? value.decode(String.self) {
                self = .string(string)
            } else if let boolean = try? value.decode(Bool.self) {
                self = .boolean(boolean)
            } else if let integer = try? value.decode(Int64.self) {
                self = .integer(integer)
            } else {
                self = .number(try value.decode(Double.self))
            }
        }

        func encode(to encoder: any Encoder) throws {
            var value = encoder.singleValueContainer()
            switch self {
            case let .object(item): try value.encode(item)
            case let .array(item): try value.encode(item)
            case let .string(item): try value.encode(item)
            case let .boolean(item): try value.encode(item)
            case let .integer(item): try value.encode(item)
            case let .number(item): try value.encode(item)
            case .null: try value.encodeNil()
            }
        }

        var foundation: Any {
            switch self {
            case let .object(item): item.mapValues(\.foundation)
            case let .array(item): item.map(\.foundation)
            case let .string(item): item
            case let .boolean(item): item
            case let .integer(item): NSNumber(value: item)
            case let .number(item): NSNumber(value: item)
            case .null: NSNull()
            }
        }

        var string: String? {
            guard case let .string(value) = self else { return nil }
            return value
        }
    }

    private enum Mode: String, Codable { case dynamic, fixed = "static" }

    private struct Step: Codable, Equatable {
        let id: String
        let action: String
        let args: Object
        let fixed: Bool?

        static let fields: Set<String> = ["id", "action", "args", "fixed"]
    }

    private struct Workflow: Codable {
        let workflowId: String
        let title: String
        let mode: Mode
        let inputs: Object
        let steps: [Step]

        static let fields: Set<String> = ["workflowId", "title", "mode", "inputs", "steps"]

        var recordsWindows: Bool { steps.contains { $0.action.hasPrefix("recording.") } }
    }

    private struct Recipe: Codable {
        let fileID: UUID
        let owner: String
        let revision: String
        let workflow: Workflow
    }

    private enum State: String, Codable {
        case queued, running, pending, succeeded, failed, interrupted

        var isActive: Bool { self == .queued || self == .running }
    }

    private struct StepReceipt: Codable {
        let id: String
        let action: String
        var state: State = .pending
        var result: Object?
        var error: EdgeAgentActionFailure?
    }

    private struct Run: Codable {
        let id: UUID
        let owner: String
        let requestId: UUID
        let workflowId: String
        let revision: String
        let overrides: Object
        let recordingBundles: Set<String>
        let createdAt: Date
        var state: State = .queued
        var steps: [StepReceipt]
        var error: EdgeAgentActionFailure?
    }

    private struct Envelope: Decodable {
        let operation: String
        let arguments: Object
    }

    private struct Invocation: Decodable {
        let action: String
        let args: Object
    }

    private struct SaveRequest: Decodable {
        let workflow: Workflow
        let expectedRevision: String?
    }

    private struct WorkflowLookup: Decodable { let workflowId: String }
    private struct RunLookup: Decodable { let runId: UUID }

    private struct RunRequest: Decodable {
        let workflowId: String
        let requestId: UUID
        let overrides: Object?
    }

    private struct RecipeKey: Hashable {
        let owner: String
        let id: String
    }

    private struct RequestKey: Hashable {
        let owner: String
        let id: UUID
    }

    private static let maxRecipes = 128
    private static let maxRuns = 256
    private static let receiptRetention: TimeInterval = 7 * 24 * 60 * 60
    private static let maxActiveRuns = 8
    private static let maxSteps = 24
    private static let maxStepResultBytes = 12 * 1024
    private static let maxRecipeBytes = 24 * 1024
    private static let maxReceiptBytes = 384 * 1024
    private static let maxRequestBytes = 64 * 1024

    private static let invalid = EdgeAgentActionFailure(
        code: "INVALID_REQUEST", message: "Workflow arguments are invalid."
    )
    private static let unavailable = EdgeAgentActionFailure(
        code: "WORKFLOW_UNAVAILABLE", message: "EdgeDeck could not read or persist workflow data."
    )
    private static let unauthorized = EdgeAgentActionFailure(
        code: "UNAVAILABLE", message: "This action or workflow is unavailable to the current client."
    )
    private static let interrupted = EdgeAgentActionFailure(
        code: "WORKFLOW_INTERRUPTED", message: "EdgeDeck exited while this run was active. Check existing action receipts before starting a new run."
    )

    private let directory: URL
    private let catalog: @MainActor (EdgeAgentActionAccess) throws -> [[String: Any]]
    private let invoke: @MainActor (String, [String: Any], EdgeAgentActionAccess) async throws -> [String: Any]
    private var recipes: [RecipeKey: Recipe] = [:]
    private var runs: [UUID: Run] = [:]
    private var runIDs: [RequestKey: UUID] = [:]
    private var loaded = false

    public init(
        storageDirectory: URL,
        catalog: @escaping @MainActor (EdgeAgentActionAccess) throws -> [[String: Any]],
        invoke: @escaping @MainActor (String, [String: Any], EdgeAgentActionAccess) async throws -> [String: Any]
    ) {
        directory = storageDirectory
        self.catalog = catalog
        self.invoke = invoke
    }

    public func handle(_ data: Data, access: EdgeAgentActionAccess) async -> Data {
        do {
            guard data.count <= Self.maxRequestBytes,
                  let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  Set(raw.keys) == ["operation", "arguments"] else { throw Self.invalid }
            let envelope = try Self.decode(Envelope.self, from: data)
            _ = try authorized(access)
            let result = try await handle(envelope, access: access)
            return try Self.response(["ok": true, "result": result], limit: Self.maxReceiptBytes)
        } catch let error as EdgeAgentActionFailure {
            return Self.errorResponse(error)
        } catch {
            return Self.errorResponse(Self.unavailable)
        }
    }

    private func handle(_ envelope: Envelope, access: EdgeAgentActionAccess) async throws -> [String: Any] {
        let args = envelope.arguments
        switch envelope.operation {
        case "actions.catalog":
            guard args.isEmpty else { throw Self.invalid }
            return ["actions": try catalog(access)]
        case "actions.invoke":
            let request: Invocation = try Self.arguments(args, keys: ["action", "args"])
            let scope = try authorized(access)
            return try await perform(
                request.action, args: request.args, access: access,
                requiredScope: request.action.hasPrefix("recording.") ? scope : []
            )
        case "workflow.save", "workflow.list", "workflow.get", "workflow.run", "workflow.status":
            try load()
        default:
            throw Self.invalid
        }

        switch envelope.operation {
        case "workflow.save":
            let request: SaveRequest = try Self.arguments(args, keys: ["workflow", "expectedRevision"])
            try validateWorkflowShape(args["workflow"])
            return try save(request, access: access)
        case "workflow.list":
            guard args.isEmpty else { throw Self.invalid }
            let rows = recipes.values.filter { $0.owner == access.principal }.sorted {
                $0.workflow.workflowId < $1.workflow.workflowId
            }.map { recipe in
                [
                    "workflowId": recipe.workflow.workflowId, "title": recipe.workflow.title,
                    "mode": recipe.workflow.mode.rawValue, "revision": recipe.revision,
                    "stepCount": recipe.workflow.steps.count,
                ] as [String: Any]
            }
            return ["workflows": rows]
        case "workflow.get":
            let request: WorkflowLookup = try Self.arguments(args, keys: ["workflowId"])
            guard let recipe = recipes[RecipeKey(owner: access.principal, id: request.workflowId)] else {
                throw Self.unauthorized
            }
            return try recipeResult(recipe)
        case "workflow.run":
            let request: RunRequest = try Self.arguments(args, keys: ["workflowId", "requestId", "overrides"])
            return try start(request, access: access)
        case "workflow.status":
            let request: RunLookup = try Self.arguments(args, keys: ["runId"])
            guard let run = runs[request.runId], run.owner == access.principal else { throw Self.unauthorized }
            _ = try authorized(access, requiredScope: run.recordingBundles)
            return try runResult(run)
        default:
            throw Self.invalid
        }
    }

    private func save(_ request: SaveRequest, access: EdgeAgentActionAccess) throws -> [String: Any] {
        let workflow = request.workflow
        let key = RecipeKey(owner: access.principal, id: workflow.workflowId)
        let old = recipes[key]
        if let old {
            guard request.expectedRevision == old.revision else {
                throw EdgeAgentActionFailure(code: "REVISION_CONFLICT", message: "Read the current workflow revision before editing.")
            }
            guard old.workflow.mode == .dynamic else {
                throw EdgeAgentActionFailure(code: "WORKFLOW_FIXED", message: "Save a new workflow ID to adapt a static workflow.")
            }
            let replacements = workflow.steps.map { ($0.id, $0) }
            for step in old.workflow.steps where step.fixed == true {
                guard replacements.contains(where: { $0.0 == step.id && $0.1 == step }) else {
                    throw EdgeAgentActionFailure(code: "WORKFLOW_FIXED_STEP", message: "This edit changes a fixed step.")
                }
            }
        } else {
            guard request.expectedRevision == nil else {
                throw EdgeAgentActionFailure(code: "REVISION_CONFLICT", message: "The workflow has no current revision.")
            }
            guard recipes.count < Self.maxRecipes else { throw capacityFailure() }
        }

        try validate(workflow, access: access)
        let recipe = Recipe(
            fileID: old?.fileID ?? UUID(), owner: access.principal,
            revision: UUID().uuidString.lowercased(), workflow: workflow
        )
        try persist(recipe, at: file("recipe", recipe.fileID), limit: Self.maxRecipeBytes)
        recipes[key] = recipe
        return try recipeResult(recipe)
    }

    private func start(_ request: RunRequest, access: EdgeAgentActionAccess) throws -> [String: Any] {
        let overrides = request.overrides ?? [:]
        let key = RequestKey(owner: access.principal, id: request.requestId)
        if let id = runIDs[key], let run = runs[id] {
            guard run.workflowId == request.workflowId, run.overrides == overrides else {
                throw EdgeAgentActionFailure(
                    code: "WORKFLOW_REQUEST_CONFLICT", message: "This request ID already refers to another workflow or set of inputs."
                )
            }
            _ = try authorized(access, requiredScope: run.recordingBundles)
            return try runResult(run)
        }

        guard let recipe = recipes[RecipeKey(owner: access.principal, id: request.workflowId)] else {
            throw Self.unauthorized
        }
        let workflow = recipe.workflow
        if workflow.mode == .fixed, !overrides.isEmpty {
            throw EdgeAgentActionFailure(code: "WORKFLOW_FIXED", message: "A static workflow uses its saved inputs.")
        }
        guard Set(overrides.keys).isSubset(of: Set(workflow.inputs.keys)) else { throw Self.invalid }
        try validate(workflow, access: access)
        try pruneOldReceipts()
        guard runs.count < Self.maxRuns,
              runs.values.lazy.filter({ $0.state.isActive }).count < Self.maxActiveRuns else {
            throw capacityFailure()
        }
        let scope = try authorized(access)
        guard !workflow.recordsWindows || !scope.isEmpty else { throw Self.unauthorized }
        let run = Run(
            id: UUID(), owner: access.principal, requestId: request.requestId, workflowId: workflow.workflowId,
            revision: recipe.revision, overrides: overrides,
            recordingBundles: workflow.recordsWindows ? scope : [],
            createdAt: Date(), steps: workflow.steps.map { StepReceipt(id: $0.id, action: $0.action) }
        )
        try store(run)
        runIDs[key] = run.id
        let inputs = workflow.inputs.merging(overrides) { _, override in override }
        Task { [weak self] in
            await self?.execute(run.id, workflow: workflow, inputs: inputs, access: access)
        }
        return try runResult(run)
    }

    private func execute(_ id: UUID, workflow: Workflow, inputs: Object, access: EdgeAgentActionAccess) async {
        guard var run = runs[id] else { return }
        var outputs: [String: Object] = [:]
        var current: Int?
        do {
            run.state = .running
            try store(run)
            for (index, step) in workflow.steps.enumerated() {
                _ = try authorized(access, requiredScope: run.recordingBundles)
                current = index
                let args = try step.args.mapValues { try resolve($0, inputs: inputs, outputs: outputs) }
                run.steps[index].state = .running
                try store(run)
                let raw = try await perform(step.action, args: args, access: access, requiredScope: run.recordingBundles)
                let result = try Self.decode(Object.self, from: Self.response(raw, limit: Self.maxStepResultBytes))
                run.steps[index].state = .succeeded
                run.steps[index].result = result
                try store(run)
                outputs[step.id] = result
                current = nil
            }
            run.state = .succeeded
            try store(run)
        } catch {
            let failure = (error as? EdgeAgentActionFailure) ?? Self.unavailable
            run.state = .failed
            run.error = failure
            if let current {
                run.steps[current].state = .failed
                run.steps[current].error = failure
                run.steps[current].result = nil
            }
            // Keep the live outcome available after an I/O failure. The durable running
            // receipt is never replayed and becomes interrupted if the app restarts.
            runs[id] = run
            try? store(run)
        }
    }

    private func perform(
        _ action: String, args: Object, access: EdgeAgentActionAccess, requiredScope: Set<String>
    ) async throws -> [String: Any] {
        _ = try authorized(access, requiredScope: requiredScope)
        guard try actionIDs(access).contains(action) else { throw Self.unauthorized }
        let result = try await invoke(action, args.mapValues(\.foundation), access)
        _ = try authorized(access, requiredScope: requiredScope)
        return result
    }

    private func authorized(_ access: EdgeAgentActionAccess, requiredScope: Set<String> = []) throws -> Set<String> {
        guard !access.principal.isEmpty, let current = access.currentRecordingBundles(),
              requiredScope.isSubset(of: current) else {
            throw Self.unauthorized
        }
        return current
    }

    private func actionIDs(_ access: EdgeAgentActionAccess) throws -> Set<String> {
        Set(try catalog(access).compactMap { $0["id"] as? String })
    }

    private func validateWorkflowShape(_ value: JSONValue?) throws {
        guard case let .object(workflow) = value, Set(workflow.keys).isSubset(of: Workflow.fields),
              case let .array(steps) = workflow["steps"] else { throw Self.invalid }
        for step in steps {
            guard case let .object(fields) = step, Set(fields.keys).isSubset(of: Step.fields) else {
                throw Self.invalid
            }
        }
    }

    private func validate(_ workflow: Workflow, access: EdgeAgentActionAccess) throws {
        guard Self.isIdentifier(workflow.workflowId), (1...160).contains(workflow.title.count),
              !workflow.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              workflow.inputs.count <= 32, workflow.inputs.keys.allSatisfy(Self.isIdentifier),
              (1...Self.maxSteps).contains(workflow.steps.count) else { throw Self.invalid }
        let actions = try actionIDs(access)
        let inputs = Set(workflow.inputs.keys)
        var earlier = Set<String>()
        for step in workflow.steps {
            guard Self.isIdentifier(step.id), !earlier.contains(step.id) else { throw Self.invalid }
            guard actions.contains(step.action) else { throw Self.unauthorized }
            try validateReferences(.object(step.args), inputs: inputs, earlier: earlier)
            earlier.insert(step.id)
        }
    }

    private enum Reference {
        case input(String)
        case step(String, [Substring])
    }

    private func reference(_ object: Object) throws -> Reference? {
        if let value = object["$input"] {
            guard object.count == 1, let name = value.string, Self.isIdentifier(name) else { throw Self.invalid }
            return .input(name)
        }
        if let value = object["$step"] {
            guard object.count == 2, let step = value.string, Self.isIdentifier(step),
                  let path = object["path"]?.string, path.utf8.count <= 240 else { throw Self.invalid }
            let parts = path.isEmpty ? [] : path.split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count <= 16, parts.allSatisfy({ !$0.isEmpty }) else { throw Self.invalid }
            return .step(step, parts)
        }
        return nil
    }

    private func validateReferences(_ value: JSONValue, inputs: Set<String>, earlier: Set<String>, depth: Int = 0) throws {
        guard depth <= 20 else { throw Self.invalid }
        switch value {
        case let .object(object):
            if let reference = try reference(object) {
                switch reference {
                case let .input(name): guard inputs.contains(name) else { throw Self.invalid }
                case let .step(id, _): guard earlier.contains(id) else { throw Self.invalid }
                }
            } else {
                for child in object.values {
                    try validateReferences(child, inputs: inputs, earlier: earlier, depth: depth + 1)
                }
            }
        case let .array(array):
            for child in array {
                try validateReferences(child, inputs: inputs, earlier: earlier, depth: depth + 1)
            }
        default: return
        }
    }

    private func resolve(_ value: JSONValue, inputs: Object, outputs: [String: Object]) throws -> JSONValue {
        switch value {
        case let .object(object):
            switch try reference(object) {
            case let .input(name):
                guard let input = inputs[name] else { throw missingReference() }
                return input
            case let .step(id, path):
                guard let output = outputs[id] else { throw missingReference() }
                var resolved = JSONValue.object(output)
                for part in path {
                    switch resolved {
                    case let .object(values):
                        guard let next = values[String(part)] else { throw missingReference() }
                        resolved = next
                    case let .array(values):
                        guard let index = Int(part), values.indices.contains(index) else { throw missingReference() }
                        resolved = values[index]
                    default: throw missingReference()
                    }
                }
                return resolved
            case nil:
                return .object(try object.mapValues { try resolve($0, inputs: inputs, outputs: outputs) })
            }
        case let .array(array):
            return .array(try array.map { try resolve($0, inputs: inputs, outputs: outputs) })
        default:
            return value
        }
    }

    private func load() throws {
        guard !loaded else { return }
        do {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
            )
            let info = try FileManager.default.attributesOfItem(atPath: directory.path)
            guard info[.type] as? FileAttributeType == .typeDirectory,
                  info[.ownerAccountID] as? NSNumber == NSNumber(value: geteuid()),
                  let mode = info[.posixPermissions] as? NSNumber, mode.intValue == 0o700 else {
                throw Self.unavailable
            }
            var restoredRecipes: [RecipeKey: Recipe] = [:]
            var restoredRuns: [UUID: Run] = [:]
            var restoredIDs: [RequestKey: UUID] = [:]
            for url in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
                let name = url.lastPathComponent
                guard url.pathExtension == "json" else { continue }
                if name.hasPrefix("recipe-") {
                    let recipe: Recipe = try read(Recipe.self, at: url, limit: Self.maxRecipeBytes)
                    let key = RecipeKey(owner: recipe.owner, id: recipe.workflow.workflowId)
                    guard name == file("recipe", recipe.fileID).lastPathComponent, restoredRecipes.count < Self.maxRecipes,
                          restoredRecipes.updateValue(recipe, forKey: key) == nil else { throw Self.unavailable }
                } else if name.hasPrefix("run-") {
                    var run: Run = try read(Run.self, at: url, limit: Self.maxReceiptBytes)
                    guard name == file("run", run.id).lastPathComponent,
                          restoredRuns.count < Self.maxRuns else { throw Self.unavailable }
                    if run.state.isActive {
                        run.state = .interrupted
                        run.error = Self.interrupted
                        for index in run.steps.indices where run.steps[index].state == .running {
                            run.steps[index].state = .interrupted
                            run.steps[index].error = Self.interrupted
                        }
                        try persist(run, at: url, limit: Self.maxReceiptBytes)
                    }
                    let key = RequestKey(owner: run.owner, id: run.requestId)
                    guard restoredIDs.updateValue(run.id, forKey: key) == nil else { throw Self.unavailable }
                    restoredRuns[run.id] = run
                }
            }
            recipes = restoredRecipes
            runs = restoredRuns
            runIDs = restoredIDs
            loaded = true
        } catch {
            throw Self.unavailable
        }
    }

    private func pruneOldReceipts() throws {
        let cutoff = Date().addingTimeInterval(-Self.receiptRetention)
        let expired = runs.values.filter { !$0.state.isActive && $0.createdAt < cutoff }
        for run in expired {
            try FileManager.default.removeItem(at: file("run", run.id))
            runs.removeValue(forKey: run.id)
            runIDs.removeValue(forKey: RequestKey(owner: run.owner, id: run.requestId))
        }
    }

    private func store(_ run: Run) throws {
        try persist(run, at: file("run", run.id), limit: Self.maxReceiptBytes)
        runs[run.id] = run
    }

    private func file(_ kind: String, _ id: UUID) -> URL {
        directory.appendingPathComponent("\(kind)-\(id.uuidString.lowercased()).json")
    }

    private func read<Value: Decodable>(_ type: Value.Type, at url: URL, limit: Int) throws -> Value {
        let info = try FileManager.default.attributesOfItem(atPath: url.path)
        guard info[.type] as? FileAttributeType == .typeRegular,
              info[.ownerAccountID] as? NSNumber == NSNumber(value: geteuid()),
              let mode = info[.posixPermissions] as? NSNumber, mode.intValue == 0o600,
              let size = info[.size] as? NSNumber, (1...limit).contains(size.intValue) else {
            throw Self.unavailable
        }
        return try JSONDecoder().decode(type, from: Data(contentsOf: url))
    }

    private func persist<Value: Encodable>(_ value: Value, at url: URL, limit: Int) throws {
        let data = try JSONEncoder().encode(value)
        guard data.count <= limit else {
            throw EdgeAgentActionFailure(code: "WORKFLOW_LIMIT", message: "The workflow data exceeds its size limit.")
        }
        let staging = directory.appendingPathComponent(".workflow-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: staging) }
        try data.write(to: staging, options: .withoutOverwriting)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: staging.path)
        let handle = try FileHandle(forWritingTo: staging)
        defer { try? handle.close() }
        try handle.synchronize()
        guard rename(staging.path, url.path) == 0 else { throw Self.unavailable }
    }

    private func recipeResult(_ recipe: Recipe) throws -> [String: Any] {
        ["workflow": try Self.foundation(recipe.workflow), "revision": recipe.revision]
    }

    private func runResult(_ run: Run) throws -> [String: Any] {
        var result: [String: Any] = [
            "runId": run.id.uuidString.lowercased(), "workflowId": run.workflowId, "revision": run.revision,
            "state": run.state.rawValue, "steps": try Self.foundation(run.steps),
        ]
        if let failure = run.error { result["error"] = try Self.foundation(failure) }
        return result
    }

    private func capacityFailure() -> EdgeAgentActionFailure {
        EdgeAgentActionFailure(code: "WORKFLOW_LIMIT", message: "EdgeDeck has reached its workflow or active run limit.")
    }

    private func missingReference() -> EdgeAgentActionFailure {
        EdgeAgentActionFailure(code: "WORKFLOW_REFERENCE_MISSING", message: "An earlier action did not return the referenced output.")
    }

    nonisolated private static func isIdentifier(_ value: String) -> Bool {
        let bytes = value.utf8
        func alphanumeric(_ byte: UInt8) -> Bool {
            (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
        }
        guard (1...80).contains(bytes.count), let first = bytes.first, alphanumeric(first) else { return false }
        return bytes.allSatisfy { alphanumeric($0) || $0 == 45 || $0 == 95 }
    }

    private static func decode<Value: Decodable>(_ type: Value.Type, from data: Data) throws -> Value {
        guard let decoded = try? JSONDecoder().decode(type, from: data) else { throw invalid }
        return decoded
    }

    private static func arguments<Value: Decodable>(_ object: Object, keys: Set<String>) throws -> Value {
        guard Set(object.keys).isSubset(of: keys) else { throw invalid }
        return try decode(Value.self, from: JSONEncoder().encode(object))
    }

    private static func foundation<Value: Encodable>(_ value: Value) throws -> Any {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(value))
    }

    private static func response(_ value: [String: Any], limit: Int) throws -> Data {
        let data = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
        guard data.count <= limit else {
            throw EdgeAgentActionFailure(code: "WORKFLOW_LIMIT", message: "The action response is too large.")
        }
        return data
    }

    private static func errorResponse(_ failure: EdgeAgentActionFailure) -> Data {
        (try? response(["ok": false, "error": ["code": failure.code, "message": failure.message]], limit: 8_192))
            ?? Data(#"{"ok":false,"error":{"code":"WORKFLOW_UNAVAILABLE","message":"EdgeDeck could not encode the response."}}"#.utf8)
    }
}
