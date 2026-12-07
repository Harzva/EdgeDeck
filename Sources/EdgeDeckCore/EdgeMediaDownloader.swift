import Combine
import Foundation

/// Background video downloader for Bilibili / YouTube media materials powered by `yt-dlp` + `ffmpeg`.
@MainActor
public final class EdgeMediaDownloader: ObservableObject {
    public static let shared = EdgeMediaDownloader()

    public enum DownloadState: Equatable, Sendable {
        case idle
        case downloading(progressText: String)
        case completed(filePath: String)
        case failed(message: String)
    }

    @Published public private(set) var statesByItemID: [UUID: DownloadState] = [:]

    private var activeBoxes: [UUID: DownloadProcessBox] = [:]
    private var activeGenerations: [UUID: UInt64] = [:]

    private let ytdlpLocator: @Sendable () -> String?
    private let ffmpegLocator: @Sendable () -> String?

    public init(
        ytdlpLocator: @escaping @Sendable () -> String? = { EdgeMediaDownloader.locateYTDLP() },
        ffmpegLocator: @escaping @Sendable () -> String? = { EdgeMediaDownloader.locateFFmpeg() }
    ) {
        self.ytdlpLocator = ytdlpLocator
        self.ffmpegLocator = ffmpegLocator
    }

    public func state(for itemID: UUID) -> DownloadState {
        statesByItemID[itemID] ?? .idle
    }

    public func resetState(for itemID: UUID) {
        cancel(itemID: itemID)
        statesByItemID.removeValue(forKey: itemID)
    }

    /// Dynamically locates an executable across `~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin`, and `PATH`.
    nonisolated public static func resolveExecutablePath(
        named name: String,
        homeDirectoryURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        environmentPath: String? = ProcessInfo.processInfo.environment["PATH"],
        fileManager: FileManager = .default
    ) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("/") else { return nil }

        var candidates: [String] = [
            homeDirectoryURL
                .appendingPathComponent(".local/bin", isDirectory: true)
                .appendingPathComponent(trimmed, isDirectory: false)
                .standardizedFileURL
                .path,
            "/opt/homebrew/bin/\(trimmed)",
            "/usr/local/bin/\(trimmed)",
        ]

        if let environmentPath, !environmentPath.isEmpty {
            for dir in environmentPath.split(separator: ":") {
                let rawDir = String(dir).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !rawDir.isEmpty else { continue }
                let expandedDir = (rawDir as NSString).expandingTildeInPath
                let candidate = URL(fileURLWithPath: expandedDir, isDirectory: true)
                    .appendingPathComponent(trimmed, isDirectory: false)
                    .standardizedFileURL
                    .path
                if !candidates.contains(candidate) {
                    candidates.append(candidate)
                }
            }
        }

        for path in candidates {
            var isDir: ObjCBool = false
            if fileManager.fileExists(atPath: path, isDirectory: &isDir),
               !isDir.boolValue,
               fileManager.isExecutableFile(atPath: path) {
                return path
            }
        }
        return nil
    }

    nonisolated public static func locateYTDLP() -> String? {
        resolveExecutablePath(named: "yt-dlp")
    }

    nonisolated public static func locateFFmpeg() -> String? {
        resolveExecutablePath(named: "ffmpeg")
    }

    /// Builds a safe `yt-dlp` argument array with `--` separator to prevent argument injection.
    nonisolated public static func buildYTDLPArguments(
        urlString: String,
        outputDirectory: URL,
        ffmpegPath: String?
    ) -> [String] {
        let outputTemplate = outputDirectory
            .standardizedFileURL
            .appendingPathComponent("%(title).60s [%(id)s].%(ext)s", isDirectory: false)
            .path

        var args: [String] = [
            "--no-playlist",
            "--merge-output-format", "mp4",
            "-f", "bv*[ext=mp4]+ba[ext=m4a]/b[ext=mp4]/best",
            "-o", outputTemplate,
        ]

        if let ffmpegPath {
            let trimmedFFmpeg = ffmpegPath.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedFFmpeg.isEmpty {
                let ffmpegDir = URL(fileURLWithPath: trimmedFFmpeg)
                    .standardizedFileURL
                    .deletingLastPathComponent()
                    .path
                args.append(contentsOf: ["--ffmpeg-location", ffmpegDir])
            }
        }

        args.append(contentsOf: [
            "--print", "after_move:filepath",
            "--newline",
            "--",
            urlString,
        ])
        return args
    }

    /// Extracts a concise download progress label from a `yt-dlp` stdout/stderr line.
    nonisolated public static func parseProgressText(from line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if trimmed.contains("[download]") {
            if let regex = downloadPercentRegex {
                let nsLine = trimmed as NSString
                let range = NSRange(location: 0, length: nsLine.length)
                if let match = regex.firstMatch(in: trimmed, options: [], range: range),
                   match.range(at: 1).location != NSNotFound {
                    let percent = nsLine.substring(with: match.range(at: 1))
                    return "下载中 \(percent)%"
                }
            }
            if trimmed.localizedCaseInsensitiveContains("Destination:") {
                return "开始下载…"
            }
        }

        if trimmed.contains("[Merger]") || trimmed.localizedCaseInsensitiveContains("Merging formats") {
            return "正在合并音视频…"
        }

        return nil
    }

    /// Resolves the final downloaded media file path from `yt-dlp --print after_move:filepath` stdout lines.
    nonisolated public static func resolveCompletedFilePath(
        fromStdoutLines lines: [String],
        fileManager: FileManager = .default
    ) -> String? {
        let candidates = lines
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix("[") }

        for candidate in candidates.reversed() {
            var isDir: ObjCBool = false
            if fileManager.fileExists(atPath: candidate, isDirectory: &isDir), !isDir.boolValue {
                return candidate
            }
        }

        for candidate in candidates.reversed() {
            if candidate.hasPrefix("/") {
                return candidate
            }
        }
        return nil
    }

    /// Starts downloading `urlString` off the main thread and publishes live progress updates.
    public func download(
        itemID: UUID,
        urlString: String,
        outputDirectory: URL? = nil
    ) {
        let trimmedURL = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsedURL = URL(string: trimmedURL),
              EdgePinInputResolver.isAllowedWebURL(parsedURL) else {
            statesByItemID[itemID] = .failed(message: "无效的视频链接")
            return
        }

        guard let ytdlpPath = ytdlpLocator() else {
            statesByItemID[itemID] = .failed(message: "未检测到 yt-dlp，可执行 brew install yt-dlp 后重试")
            return
        }

        let targetDir = (outputDirectory ?? EdgeAppPaths.shared.mediaDownloadsDirectory).standardizedFileURL
        do {
            try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
        } catch {
            statesByItemID[itemID] = .failed(message: "无法创建下载目录：\(error.localizedDescription)")
            return
        }

        // Cancel any previous download for the same item.
        let generation = (activeGenerations[itemID] ?? 0) &+ 1
        activeGenerations[itemID] = generation
        activeBoxes.removeValue(forKey: itemID)?.cancel()

        let box = DownloadProcessBox()
        activeBoxes[itemID] = box
        statesByItemID[itemID] = .downloading(progressText: "准备下载…")

        let ffmpegPath = ffmpegLocator()
        let arguments = Self.buildYTDLPArguments(
            urlString: trimmedURL,
            outputDirectory: targetDir,
            ffmpegPath: ffmpegPath
        )

        let homeLocalBin = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/bin", isDirectory: true)
            .standardizedFileURL
            .path

        let onProgress: @Sendable (String) -> Void = { [weak self] progressText in
            guard let strongSelf = self else { return }
            Task { @MainActor in
                guard strongSelf.activeGenerations[itemID] == generation,
                      !box.isCancelled else {
                    return
                }
                strongSelf.statesByItemID[itemID] = .downloading(progressText: progressText)
            }
        }

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let outcome = Self.runYTDLPProcess(
                executablePath: ytdlpPath,
                arguments: arguments,
                homeLocalBin: homeLocalBin,
                box: box,
                onProgress: onProgress
            )

            guard let strongSelf = self else { return }
            Task { @MainActor in
                guard strongSelf.activeGenerations[itemID] == generation else {
                    return
                }
                strongSelf.activeBoxes.removeValue(forKey: itemID)
                if box.isCancelled {
                    strongSelf.statesByItemID[itemID] = .idle
                } else {
                    strongSelf.statesByItemID[itemID] = outcome
                }
            }
        }
    }

    public func cancel(itemID: UUID) {
        activeGenerations[itemID] = (activeGenerations[itemID] ?? 0) &+ 1
        if let box = activeBoxes.removeValue(forKey: itemID) {
            box.cancel()
        }
        if case .downloading = statesByItemID[itemID] {
            statesByItemID[itemID] = .idle
        }
    }

    // MARK: - Background Process Execution

    nonisolated private static let downloadPercentRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(\d{1,3}(?:\.\d+)?)%"#,
        options: []
    )

    nonisolated private static func runYTDLPProcess(
        executablePath: String,
        arguments: [String],
        homeLocalBin: String,
        box: DownloadProcessBox,
        onProgress: @escaping @Sendable (String) -> Void
    ) -> DownloadState {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments

        var env = ProcessInfo.processInfo.environment
        let extraPaths = [homeLocalBin, "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
        let existingPath = env["PATH"] ?? ""
        let existingParts = existingPath.split(separator: ":").map(String.init)
        var mergedPaths: [String] = []
        for entry in extraPaths + existingParts where !entry.isEmpty && !mergedPaths.contains(entry) {
            mergedPaths.append(entry)
        }
        env["PATH"] = mergedPaths.joined(separator: ":")
        process.environment = env

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        guard box.attach(process) else {
            return .idle
        }

        do {
            try process.run()
        } catch {
            return .failed(message: "启动 yt-dlp 失败：\(error.localizedDescription)")
        }

        let stderrCollector = LineBufferBox()
        let stderrGroup = DispatchGroup()
        stderrGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            defer { stderrGroup.leave() }
            Self.drainLines(from: stderrPipe.fileHandleForReading) { line in
                stderrCollector.append(line)
                if let progress = Self.parseProgressText(from: line) {
                    onProgress(progress)
                }
            }
        }

        var stdoutLines: [String] = []
        Self.drainLines(from: stdoutPipe.fileHandleForReading) { line in
            stdoutLines.append(line)
            if let progress = Self.parseProgressText(from: line) {
                onProgress(progress)
            }
        }

        stderrGroup.wait()
        process.waitUntilExit()

        if box.isCancelled {
            return .idle
        }

        if process.terminationStatus == 0,
           let completedPath = Self.resolveCompletedFilePath(fromStdoutLines: stdoutLines) {
            return .completed(filePath: completedPath)
        }

        let stderrLines = stderrCollector.snapshot()
        let errorMessage = Self.extractFailureMessage(
            stderrLines: stderrLines,
            stdoutLines: stdoutLines,
            exitCode: process.terminationStatus
        )
        return .failed(message: errorMessage)
    }

    nonisolated private static func drainLines(
        from handle: FileHandle,
        onLine: (String) -> Void
    ) {
        var buffer = Data()
        while true {
            let chunk = handle.availableData
            if chunk.isEmpty {
                break
            }
            buffer.append(chunk)

            while let newlineIndex = buffer.firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
                let lineData = buffer[..<newlineIndex]
                let nextIndex = buffer.index(after: newlineIndex)
                buffer.removeSubrange(..<nextIndex)
                if let line = String(data: lineData, encoding: .utf8), !line.isEmpty {
                    onLine(line)
                }
            }
        }
        if !buffer.isEmpty, let trailing = String(data: buffer, encoding: .utf8), !trailing.isEmpty {
            onLine(trailing)
        }
    }

    nonisolated private static func extractFailureMessage(
        stderrLines: [String],
        stdoutLines: [String],
        exitCode: Int32
    ) -> String {
        if let explicitError = stderrLines.reversed().first(where: {
            $0.localizedCaseInsensitiveContains("ERROR:")
        }) {
            let cleaned = explicitError
                .replacingOccurrences(of: "ERROR:", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty {
                return String(cleaned.prefix(160))
            }
        }
        if let lastStderr = stderrLines.reversed().first(where: {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) {
            return String(lastStderr.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))
        }
        if exitCode == 0 {
            return "下载完成但未解析到输出文件路径"
        }
        if let lastStdout = stdoutLines.reversed().first(where: {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) {
            return String(lastStdout.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))
        }
        return "yt-dlp 下载失败（退出码 \(exitCode)）"
    }
}

private final class DownloadProcessBox: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false

    func attach(_ process: Process) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if cancelled {
            return false
        }
        self.process = process
        return true
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let running = process
        lock.unlock()
        if let running, running.isRunning {
            running.terminate()
        }
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }
}

private final class LineBufferBox: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []

    func append(_ line: String) {
        lock.lock()
        lines.append(line)
        lock.unlock()
    }

    func snapshot() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return lines
    }
}
