import Foundation
import Combine
import CoreGraphics
import EdgeDeckCore

/// Owns cleanup jobs independently of the recorder panel's lifetime.
@MainActor
final class EdgeRecordingCleanupCenter: ObservableObject {
    static let shared = EdgeRecordingCleanupCenter()
    typealias Runner = @Sendable (URL, URL, [String]) throws -> String?

    private enum Job {
        case working, ready(URL), failed(String)
    }
    @Published private var jobs: [URL: Job] = [:]
    private var completionObservers: [UUID: @MainActor (URL, Result<URL, Error>) -> Void] = [:]
    private let queue = DispatchQueue(label: "io.edgedeck.recording-cleanup", qos: .utility)
    private let runner: Runner
    private let paths: EdgeAppPaths
    private let defaults: UserDefaults
    private static let summaryKey = "EdgeDeck.recordingCleanupSummaries"
    private static let editedOutputs = "EdgeDeck.manualCleanRecordingOutputs"

    init(defaults: UserDefaults = .standard, paths: EdgeAppPaths = .shared, runner: Runner? = nil) {
        self.paths = paths
        self.defaults = defaults
        self.runner = runner ?? { try EdgeRecordingCleanupCenter.runBundledTool($0, $1, $2, paths: paths) }
    }

    func isWorking(_ source: URL) -> Bool {
        if case .working = jobs[source.standardizedFileURL] { return true }
        return false
    }

    func error(for source: URL) -> String? {
        if case let .failed(message) = jobs[source.standardizedFileURL] { return message }
        return nil
    }

    @discardableResult
    func addCompletionObserver(_ observer: @escaping @MainActor (URL, Result<URL, Error>) -> Void) -> UUID {
        let id = UUID()
        completionObservers[id] = observer
        return id
    }

    func removeCompletionObserver(_ id: UUID) {
        completionObservers.removeValue(forKey: id)
    }

    private func notifyCompletion(source: URL, result: Result<URL, Error>) {
        for observer in completionObservers.values {
            observer(source, result)
        }
    }

    func output(for source: URL) -> URL? {
        let key = source.standardizedFileURL
        if case let .ready(url) = jobs[key], Self.isUsable(url, for: key) { return url }
        if let saved = defaults.dictionary(forKey: Self.editedOutputs)?[key.path] as? String {
            if saved.hasPrefix("/") {
                let url = URL(fileURLWithPath: saved)
                if Self.isUsable(url, for: key) { return url }
            } else {
                // Previous releases kept the filename relative to its source movie.
                let url = key.deletingLastPathComponent().appendingPathComponent(saved)
                if url.lastPathComponent == saved, Self.isUsable(url, for: key) { return url }
            }
        }
        let url = Self.destination(for: key)
        return Self.isUsable(url, for: key) ? url : nil
    }

    func summary(for source: URL) -> String? {
        guard let output = output(for: source),
              let info = defaults.dictionary(forKey: Self.summaryKey)?[source.standardizedFileURL.path] as? [String: String],
              info["name"] == output.lastPathComponent else { return nil }
        switch info["mode"] {
        case "outer_frame": return "已裁外框"
        case "replay_tail": return "已去重复尾段"
        case "outer_frame_and_replay": return "已裁边并去重播"
        case "reviewed_recipe": return "已修补并裁切"
        case "manual": return "已按选区导出"
        default: return nil
        }
    }

    func clean(_ source: URL, regenerate: Bool = false) {
        guard regenerate || output(for: source) == nil else { return }
        enqueue(source, arguments: [])
    }

    func clean(_ source: URL, crop: CGRect, keep: ClosedRange<Double>) {
        guard !isWorking(source) else { return }
        let components = [crop.minX, crop.minY, crop.width, crop.height]
        guard components.allSatisfy({ $0.isFinite && $0 >= 0 && $0 < CGFloat(Int32.max) }),
              crop.width >= 2, crop.height >= 2, keep.lowerBound.isFinite, keep.upperBound.isFinite,
              keep.lowerBound >= 0, keep.upperBound > keep.lowerBound else {
            jobs[source.standardizedFileURL] = .failed("请选择有效的画面和起止时间。")
            return
        }
        let x = Int(crop.minX), y = Int(crop.minY)
        let width = Int(crop.width) / 2 * 2, height = Int(crop.height) / 2 * 2
        enqueue(source, arguments: ["--crop", "\(x),\(y),\(width),\(height)",
                                    "--keep", "\(keep.lowerBound),\(keep.upperBound)"])
    }

    private func enqueue(_ source: URL, arguments: [String]) {
        let key = source.standardizedFileURL
        guard !isWorking(key) else { return }
        jobs[key] = .working
        let run = runner
        let paths = self.paths
        let folder = paths.hasMediaLocation ? paths.recordingCleanupDirectory : key.deletingLastPathComponent()
        queue.async { [weak self] in
            do {
                if paths.hasMediaLocation {
                    try paths.validateMediaStorage()
                    let size = try key.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                    try paths.ensureMediaDirectory(folder, requiredBytes: Int64(size))
                }
                // Resolve collisions inside the serial queue so simultaneous jobs
                // with the same source filename never share an output.
                var candidate = Self.destination(for: key, folder: folder)
                var suffix = 2
                while FileManager.default.fileExists(atPath: candidate.path) {
                    candidate = Self.destination(for: key, folder: folder, suffix: suffix)
                    suffix += 1
                }
                let resultURL = candidate
                let mode: String?
                do {
                    mode = try run(key, resultURL, arguments)
                } catch {
                    try paths.validateMediaStorage()
                    throw error
                }
                try paths.validateMediaStorage()
                guard Self.isUsable(resultURL, for: key) else {
                    throw CleanupFailure("净版文件未完成，请重试。")
                }
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.jobs[key] = .ready(resultURL)
                    if let mode {
                        var summaries = self.defaults.dictionary(forKey: Self.summaryKey) ?? [:]
                        summaries[key.path] = ["name": resultURL.lastPathComponent, "mode": mode]
                        self.defaults.set(summaries, forKey: Self.summaryKey)
                    }
                    if resultURL != Self.destination(for: key) {
                        var saved = self.defaults.dictionary(forKey: Self.editedOutputs) ?? [:]
                        saved[key.path] = resultURL.path
                        self.defaults.set(saved, forKey: Self.editedOutputs)
                    }
                    self.notifyCompletion(source: key, result: .success(resultURL))
                }
            } catch {
                let message = error.localizedDescription
                let failure = error
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.jobs[key] = .failed(message)
                    self.notifyCompletion(source: key, result: .failure(failure))
                }
            }
        }
    }

    private nonisolated static func destination(for source: URL, folder: URL? = nil, suffix: Int? = nil) -> URL {
        let number = suffix.map { "_\($0)" } ?? ""
        let name = source.deletingPathExtension().lastPathComponent + "_净版" + number + ".mp4"
        return (folder ?? source.deletingLastPathComponent()).appendingPathComponent(name)
    }

    private nonisolated static func isUsable(_ url: URL, for source: URL) -> Bool {
        guard let attrs = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]),
              attrs.isRegularFile == true, attrs.isSymbolicLink != true, (attrs.fileSize ?? 0) > 0,
              let sourceDate = try? source.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
              let outputDate = attrs.contentModificationDate else { return false }
        return outputDate >= sourceDate
    }

    private struct CleanupFailure: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    nonisolated static func runBundledTool(
        _ source: URL, _ output: URL, _ arguments: [String], paths: EdgeAppPaths = .shared
    ) throws -> String? {
        guard let resources = Bundle.main.resourceURL else { throw CleanupFailure("无法定位应用资源。") }
        let script = resources.appendingPathComponent("skills/edgedeck/scripts/recording-cleanup/run.py")
        guard FileManager.default.isReadableFile(atPath: script.path) else {
            throw CleanupFailure("此版本缺少录屏净化工具，请使用完整的 EdgeDeck 应用包。")
        }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        task.arguments = ["-B", script.path, source.path, output.path] + arguments
        var environment = ProcessInfo.processInfo.environment
        let localBin = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin").path
        environment["PATH"] = [localBin, "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", environment["PATH"] ?? ""].joined(separator: ":")
        if paths.hasMediaLocation {
            let workspace = paths.mediaTemporaryDirectory
            let cache = paths.recordingCleanupDirectory.appendingPathComponent("uv-cache", isDirectory: true)
            try paths.ensureMediaDirectory(output.deletingLastPathComponent())
            try paths.ensureMediaDirectory(workspace)
            try paths.ensureMediaDirectory(cache)
            environment["TMPDIR"] = workspace.path
            environment["UV_CACHE_DIR"] = cache.path
            environment["EDGEDECK_CLEANUP_WORK"] = workspace.path
        }
        environment["UV_OFFLINE"] = "1"
        environment["PYTHONDONTWRITEBYTECODE"] = "1"
        task.environment = environment
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = pipe
        try task.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        struct Receipt: Decodable { let status: String; let message: String?; let output: String?; let mode: String? }
        let lines = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline)
        let receipt = lines.reversed().compactMap { try? JSONDecoder().decode(Receipt.self, from: Data($0.utf8)) }.first
        guard task.terminationStatus == 0, receipt?.status == "cleaned",
              receipt?.output.map({ URL(fileURLWithPath: $0).standardizedFileURL }) == output.standardizedFileURL else {
            throw CleanupFailure(receipt?.message ?? "净屏未能完成。请确认 FFmpeg 可用，然后重试。")
        }
        return receipt?.mode
    }
}
