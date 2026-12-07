import AppKit
import CoreGraphics
import EdgeDeckCore
import Foundation
@preconcurrency import ScreenCaptureKit

/// Runs window capture using an already authenticated local Agent grant.
@MainActor
final class EdgeAgentRecordingActions {
    struct Backend {
        var hasPermission: @MainActor () -> Bool
        var canStart: @MainActor () -> Bool
        var elapsedSeconds: @MainActor () -> Int
        var windows: @MainActor (String) async throws -> [EdgeRecordableWindow]
        var start: @MainActor (EdgeRecordableWindow, EdgeAgentRecordingOptions) async -> Bool
        var stop: @MainActor (UUID) async -> Void
        var pin: @MainActor (EdgeRecordingItem, EdgeDockSide, UUID) throws -> UUID
    }

    private enum Failure: String, Error {
        case invalidRequest = "INVALID_REQUEST"
        case unauthorized = "RECORDING_NOT_AUTHORIZED"
        case permissionRequired = "SCREEN_RECORDING_PERMISSION_REQUIRED"
        case busy = "RECORDING_BUSY"
        case windowNotFound = "WINDOW_NOT_FOUND"
        case windowAmbiguous = "WINDOW_AMBIGUOUS"
        case invalidCrop = "INVALID_CROP"
        case notFound = "RECORDING_NOT_FOUND"
        case requestConflict = "RECORDING_REQUEST_CONFLICT"
        case unavailable = "RECORDING_UNAVAILABLE"

        var message: String {
            switch self {
            case .invalidRequest: "The recording command or its arguments are invalid."
            case .unauthorized: "This client has no recording grant for the requested application."
            case .permissionRequired: "Allow EdgeDeck in macOS Screen & System Audio Recording settings."
            case .busy: "EdgeDeck is already starting, recording, or finishing a capture."
            case .windowNotFound: "No matching visible window was found."
            case .windowAmbiguous: "More than one window matched. List windows and provide a windowId."
            case .invalidCrop: "The crop must fit the selected window and measure at least 16 by 16 points."
            case .notFound: "There is no accessible recording with that ID."
            case .requestConflict: "This client already used the requestId with different recording arguments."
            case .unavailable: "EdgeDeck could not verify the recording request or save its receipt."
            }
        }
    }

    private enum State: String, Codable {
        case starting, recording, finishing, saved, failed, cancelled

        var isActive: Bool { self == .starting || self == .recording || self == .finishing }
    }

    private struct Envelope: Decodable {
        let operation: String
    }

    private struct WindowList: Decodable {
        let bundleId: String
    }

    private struct RecordingLookup: Decodable {
        let recordingId: UUID
    }

    private struct StartOptions: Codable, Equatable {
        let requestId: UUID
        let bundleId: String
        let windowId: CGWindowID?
        let durationSeconds: Int
        let crop: Crop?
        let pinSide: EdgeDockSide?
        let capturesSystemAudio: Bool?

        struct Crop: Codable, Equatable {
            let x: CGFloat
            let y: CGFloat
            let width: CGFloat
            let height: CGFloat

            var rect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
        }
    }

    private struct Receipt: Codable {
        let id: UUID
        let principal: String
        let options: StartOptions
        let windowId: CGWindowID
        var state: State
        var recording: EdgeRecordingItem? = nil
        var pinnedItemId: UUID? = nil
        var failure: String? = nil

        func response(elapsedSeconds: Int) -> [String: Any] {
            var result: [String: Any] = [
                "recordingId": id.uuidString.lowercased(),
                "requestId": options.requestId.uuidString.lowercased(),
                "bundleId": options.bundleId,
                "windowId": windowId,
                "requestedDurationSeconds": options.durationSeconds,
                "capturesSystemAudio": options.capturesSystemAudio ?? false,
                "elapsedSeconds": elapsedSeconds,
                "state": state.rawValue,
            ]
            if let failure { result["message"] = failure }
            if let recording {
                result["videoPath"] = recording.videoPath
                result["durationSeconds"] = recording.durationSeconds
                result["fileSizeBytes"] = recording.fileSizeBytes
                result["width"] = recording.width
                result["height"] = recording.height
            }
            if let pinSide = options.pinSide {
                result["pinSide"] = pinSide.rawValue
                if let pinnedItemId {
                    result["pinState"] = "pinned"
                    result["pinnedItemId"] = pinnedItemId.uuidString.lowercased()
                } else if state == .saved {
                    result["pinState"] = "failed"
                }
            }
            return result
        }
    }

    private let backend: Backend
    private let receiptStoreURL: URL?
    private var receipts: [UUID: Receipt] = [:]
    private var activeRecordingId: UUID?
    private var isResolvingWindow = false
    private var receiptStoreReadable = true

    convenience init(
        recorder: EdgeScreenRecorderEngine = .shared,
        preferences: EdgeDeckPreferences = .shared,
        recordingStore: EdgeScreenRecordingStore = .shared,
        pinnedStore: EdgePinnedDockStore,
        receiptStoreURL: URL? = nil
    ) {
        self.init(backend: Backend(
            hasPermission: EdgeScreenRecorderEngine.hasScreenRecordingPermission,
            canStart: { recorder.state == .idle },
            elapsedSeconds: { recorder.elapsedSeconds },
            windows: Self.visibleWindows,
            start: { window, options in
                await recorder.startRecording(
                    target: .window(window), preferences: preferences,
                    store: recordingStore, agentOptions: options
                )
            },
            stop: { id in await recorder.stopAgentRecording(recordingId: id) },
            pin: { item, side, id in
                try pinnedStore.pin(
                    fileURL: item.videoURL, title: item.title, side: side,
                    handoff: EdgePinnedHandoffMetadata(
                        sourceAgent: "DeckAI", sessionID: id.uuidString.lowercased(),
                        summaryNote: "EdgeDeck window recording"
                    )
                ).id
            }
        ), receiptStoreURL: receiptStoreURL)
    }

    init(backend: Backend, receiptStoreURL: URL? = nil) {
        self.backend = backend
        self.receiptStoreURL = receiptStoreURL
        guard let receiptStoreURL else { return }
        do {
            let data = try Data(contentsOf: receiptStoreURL)
            receipts = try JSONDecoder().decode([UUID: Receipt].self, from: data)
            for id in Array(receipts.keys) where receipts[id]?.state.isActive == true {
                receipts[id]?.state = .failed
                receipts[id]?.failure = "EdgeDeck exited before this recording finished."
            }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return
        } catch {
            receiptStoreReadable = false
        }
    }

    func handle(_ data: Data, principal: String, allowedBundles: Set<String>) async -> Data {
        do {
            guard !principal.isEmpty, !allowedBundles.isEmpty else { throw Failure.unauthorized }
            guard let envelope = try? JSONDecoder().decode(Envelope.self, from: data),
                  let raw = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  Set(raw.keys) == ["operation", "arguments"],
                  let arguments = raw["arguments"] as? [String: Any] else { throw Failure.invalidRequest }
            let result: [String: Any]
            switch envelope.operation {
            case "recording.list_windows":
                let input: WindowList = try Self.decode(arguments, keys: ["bundleId"])
                try checkBundle(input.bundleId, allowed: allowedBundles)
                let windows = try await windows(for: input.bundleId)
                result = ["windows": windows.map { window in
                    ["windowId": window.windowID, "width": window.frame.width, "height": window.frame.height]
                }]
            case "recording.start":
                let input: StartOptions = try Self.decode(arguments, keys: [
                    "requestId", "bundleId", "windowId", "durationSeconds", "crop", "pinSide", "capturesSystemAudio",
                ])
                try checkBundle(input.bundleId, allowed: allowedBundles)
                result = try await start(input, principal: principal)
            case "recording.status", "recording.stop":
                let input: RecordingLookup = try Self.decode(arguments, keys: ["recordingId"])
                result = try await find(
                    input.recordingId, principal: principal, allowedBundles: allowedBundles,
                    stop: envelope.operation == "recording.stop"
                )
            default:
                throw Failure.invalidRequest
            }
            return Self.response(["ok": true, "result": result])
        } catch let failure as Failure {
            return Self.response(["ok": false, "error": ["code": failure.rawValue, "message": failure.message]])
        } catch {
            return Self.response(["ok": false, "error": [
                "code": Failure.unavailable.rawValue, "message": Failure.unavailable.message,
            ]])
        }
    }

    private func start(_ input: StartOptions, principal: String) async throws -> [String: Any] {
        guard (1...3600).contains(input.durationSeconds), input.windowId != 0 else { throw Failure.invalidRequest }
        if let receipt = receipts.values.first(where: { $0.principal == principal && $0.options.requestId == input.requestId }) {
            guard receipt.options == input else { throw Failure.requestConflict }
            return response(receipt)
        }
        guard !isResolvingWindow, activeRecordingId == nil, backend.canStart() else { throw Failure.busy }
        isResolvingWindow = true
        defer { isResolvingWindow = false }

        let available = try await windows(for: input.bundleId)
        let selected = available.filter { input.windowId == nil || $0.windowID == input.windowId }
        guard let window = selected.first else { throw Failure.windowNotFound }
        guard selected.count == 1 else { throw Failure.windowAmbiguous }
        if let crop = input.crop?.rect {
            let bounds = CGRect(origin: .zero, size: window.frame.size)
            guard crop.width >= 16, crop.height >= 16, bounds.contains(crop) else { throw Failure.invalidCrop }
        }
        guard backend.canStart() else { throw Failure.busy }

        let id = UUID()
        let receipt = Receipt(id: id, principal: principal, options: input, windowId: window.windowID, state: .starting)
        receipts[id] = receipt
        do {
            try persist()
        } catch {
            receipts.removeValue(forKey: id)
            throw error
        }
        activeRecordingId = id
        let started = await backend.start(window, EdgeAgentRecordingOptions(
            recordingId: id, durationSeconds: input.durationSeconds, cropRect: input.crop?.rect,
            capturesSystemAudio: input.capturesSystemAudio ?? false,
            onFinish: { [weak self] outcome in self?.finished(id: id, outcome: outcome) }
        ))
        if receipts[id]?.state == .starting {
            if started {
                receipts[id]?.state = .recording
            } else {
                finished(id: id, outcome: .failed("EdgeDeck could not start capture for the selected window."))
            }
        }
        // The starting receipt is already durable. It also guards a retry if this write fails.
        try? persist()
        return response(receipts[id] ?? receipt)
    }

    private func find(
        _ id: UUID, principal: String, allowedBundles: Set<String>, stop: Bool
    ) async throws -> [String: Any] {
        guard let receipt = receipts[id], receipt.principal == principal,
              allowedBundles.contains(receipt.options.bundleId) else { throw Failure.notFound }
        if stop, activeRecordingId == id, receipt.state == .recording {
            receipts[id]?.state = .finishing
            await backend.stop(id)
        }
        return response(receipts[id] ?? receipt)
    }

    private func windows(for bundleId: String) async throws -> [EdgeRecordableWindow] {
        guard backend.hasPermission() else { throw Failure.permissionRequired }
        do {
            return try await backend.windows(bundleId).filter { $0.isOnScreen && $0.bundleIdentifier == bundleId }
        } catch {
            guard backend.hasPermission() else { throw Failure.permissionRequired }
            throw Failure.unavailable
        }
    }

    private func checkBundle(_ bundleId: String, allowed: Set<String>) throws {
        guard !bundleId.isEmpty else { throw Failure.invalidRequest }
        guard allowed.contains(bundleId) else { throw Failure.unauthorized }
    }

    private func finished(id: UUID, outcome: EdgeAgentRecordingCompletion) {
        guard activeRecordingId == id, var receipt = receipts[id], receipt.state.isActive else { return }
        activeRecordingId = nil
        switch outcome {
        case let .saved(item):
            receipt.state = .saved
            receipt.recording = item
            if let side = receipt.options.pinSide { receipt.pinnedItemId = try? backend.pin(item, side, id) }
        case let .failed(message):
            receipt.state = .failed
            receipt.failure = message
        case .cancelled:
            receipt.state = .cancelled
        }
        receipts[id] = receipt
        try? persist()
    }

    private func response(_ receipt: Receipt) -> [String: Any] {
        let elapsed = activeRecordingId == receipt.id ? backend.elapsedSeconds() : 0
        return receipt.response(elapsedSeconds: elapsed)
    }

    private func persist() throws {
        guard receiptStoreReadable else { throw Failure.unavailable }
        guard let receiptStoreURL else { return }
        let directory = receiptStoreURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let attributes = try FileManager.default.attributesOfItem(atPath: directory.path)
        guard attributes[.type] as? FileAttributeType == .typeDirectory,
              let mode = attributes[.posixPermissions] as? Int, mode & 0o077 == 0 else { throw Failure.unavailable }
        try JSONEncoder().encode(receipts).write(to: receiptStoreURL, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: receiptStoreURL.path)
    }

    private static func visibleWindows(bundleId: String) async throws -> [EdgeRecordableWindow] {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let currentPID = ProcessInfo.processInfo.processIdentifier
        return content.windows.compactMap { window in
            guard let owner = window.owningApplication, owner.bundleIdentifier == bundleId,
                  owner.processID != currentPID, window.isOnScreen, window.windowLayer == 0,
                  window.frame.width >= 16, window.frame.height >= 16 else { return nil }
            return EdgeRecordableWindow(
                windowID: window.windowID, pid: owner.processID, appName: owner.applicationName,
                bundleIdentifier: bundleId, windowTitle: "", frame: window.frame
            )
        }.sorted { $0.windowID < $1.windowID }
    }

    private static func decode<Input: Decodable>(_ arguments: [String: Any], keys: Set<String>) throws -> Input {
        guard Set(arguments.keys).isSubset(of: keys), let data = try? JSONSerialization.data(withJSONObject: arguments),
              let input = try? JSONDecoder().decode(Input.self, from: data) else { throw Failure.invalidRequest }
        return input
    }

    private static func response(_ object: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data(
            #"{"ok":false,"error":{"code":"RECORDING_UNAVAILABLE","message":"EdgeDeck could not encode the recording response."}}"#.utf8
        )
    }
}
