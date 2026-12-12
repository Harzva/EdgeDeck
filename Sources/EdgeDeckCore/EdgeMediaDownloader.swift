import AVFoundation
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

    private let mediaPaths: EdgeAppPaths
    private let ytdlpLocator: @Sendable () -> String?
    private let ffmpegLocator: @Sendable () -> String?

    public init(
        paths: EdgeAppPaths = .shared,
        ytdlpLocator: @escaping @Sendable () -> String? = { EdgeMediaDownloader.locateYTDLP() },
        ffmpegLocator: @escaping @Sendable () -> String? = { EdgeMediaDownloader.locateFFmpeg() }
    ) {
        self.mediaPaths = paths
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

        let ffmpegPath = ffmpegPath?.trimmingCharacters(in: .whitespacesAndNewlines)
        let compatibleMP4 = "b[ext=mp4][vcodec^=avc]"
        var args = ["--no-playlist", "--no-simulate", "-o", outputTemplate]
        if let ffmpegPath, !ffmpegPath.isEmpty {
            let ffmpegDir = URL(fileURLWithPath: ffmpegPath)
                .standardizedFileURL
                .deletingLastPathComponent()
                .path
            // AVPlayer on some Macs can only play the audio from an AV1 MP4.
            let compatibleStreams = "bv[ext=mp4][vcodec^=avc]+ba[ext=m4a]"
            args.append(contentsOf: [
                "-f", "\(compatibleStreams)/\(compatibleMP4)/bv*+ba/b",
                "-S", "vcodec:h264,acodec:aac",
                "--merge-output-format", "mp4",
                "--remux-video", "mp4",
                "--ffmpeg-location", ffmpegDir,
            ])
        } else {
            args.append(contentsOf: ["-f", "\(compatibleMP4)/b[ext=mp4]"])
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
        fileManager: FileManager = .default,
        outputDirectory: URL? = nil
    ) -> String? {
        let outputDirectoryPath = outputDirectory?.resolvingSymlinksInPath().path
        for line in lines.reversed() {
            let candidate = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard candidate.hasPrefix("/") else { continue }
            let url = URL(fileURLWithPath: candidate).resolvingSymlinksInPath()
            if let outputDirectoryPath, url.deletingLastPathComponent().path != outputDirectoryPath { continue }
            guard fileManager.fileExists(atPath: url.path),
                  (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            return url.path
        }
        return nil
    }

    /// Starts downloading `urlString` off the main thread and publishes live progress updates.
    public func download(
        itemID: UUID,
        urlString: String,
        outputDirectory: URL? = nil
    ) {
        cancel(itemID: itemID)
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

        let paths = mediaPaths
        let targetDir = ((paths.hasMediaLocation ? nil : outputDirectory) ?? paths.mediaDownloadsDirectory).standardizedFileURL
        // Keep partial files and outdated downloads out of yt-dlp's output cache.
        let stagingDir = targetDir.appendingPathComponent(".edgedeck-\(UUID().uuidString)", isDirectory: true)
        do {
            try paths.ensureMediaDirectory(stagingDir)
        } catch {
            statesByItemID[itemID] = .failed(message: "无法创建下载目录：\(error.localizedDescription)")
            return
        }

        let box = DownloadProcessBox()
        activeBoxes[itemID] = box
        statesByItemID[itemID] = .downloading(progressText: "准备下载…")

        let ffmpegPath = ffmpegLocator()
        let arguments = Self.buildYTDLPArguments(
            urlString: trimmedURL,
            outputDirectory: stagingDir,
            ffmpegPath: ffmpegPath
        )

        let homeLocalBin = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/bin", isDirectory: true)
            .standardizedFileURL
            .path

        let onProgress: @Sendable (String) -> Void = { [weak self] progressText in
            guard let strongSelf = self else { return }
            Task { @MainActor in
                guard strongSelf.activeBoxes[itemID] === box else { return }
                strongSelf.statesByItemID[itemID] = .downloading(progressText: progressText)
            }
        }

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let outcome = Self.runYTDLPProcess(
                executablePath: ytdlpPath,
                arguments: arguments,
                outputDirectory: stagingDir,
                homeLocalBin: homeLocalBin,
                box: box,
                onProgress: onProgress
            )

            Task { @MainActor [weak self] in
                defer { try? FileManager.default.removeItem(at: stagingDir) }
                guard let self, self.activeBoxes[itemID] === box else { return }
                if case let .completed(filePath) = outcome {
                    self.statesByItemID[itemID] = .downloading(progressText: "正在校验视频…")
                    let url = URL(fileURLWithPath: filePath)
                    let validationError = await Self.previewValidationError(for: url)
                    guard self.activeBoxes[itemID] === box else { return }
                    if let validationError {
                        self.statesByItemID[itemID] = .failed(message: validationError)
                    } else if paths.hasMediaLocation && (targetDir != paths.mediaDownloadsDirectory ||
                               (try? paths.validateMediaStorage()) == nil) {
                        self.statesByItemID[itemID] = .failed(message: EdgeMediaError.unavailable.localizedDescription)
                    } else {
                        self.statesByItemID[itemID] = Self.saveVerifiedVideo(at: url, to: targetDir)
                    }
                } else {
                    self.statesByItemID[itemID] = outcome
                }
                self.activeBoxes.removeValue(forKey: itemID)
            }
        }
    }

    public func cancel(itemID: UUID) {
        if let box = activeBoxes.removeValue(forKey: itemID) {
            box.cancel()
        }
        if case .downloading = statesByItemID[itemID] {
            statesByItemID[itemID] = .idle
        }
    }

    nonisolated private static func previewValidationError(for url: URL) async -> String? {
        let asset = AVURLAsset(url: url)
        do {
            guard !(try await asset.loadTracks(withMediaType: .video)).isEmpty else {
                return "下载结果缺少视频轨道，请重试"
            }
            guard try await asset.load(.isPlayable) else {
                return "下载的视频编码无法在当前 Mac 上预览"
            }
            let generator = AVAssetImageGenerator(asset: asset)
            generator.maximumSize = CGSize(width: 320, height: 320)
            _ = try await generator.image(at: .zero)
            return nil
        } catch {
            return "无法读取下载文件的视频画面，请重试"
        }
    }

    nonisolated private static func saveVerifiedVideo(at source: URL, to directory: URL) -> DownloadState {
        let baseName = source.deletingPathExtension().lastPathComponent
        let fileExtension = source.pathExtension
        var destination = directory.appendingPathComponent(source.lastPathComponent)
        var suffix = 2
        while true {
            do {
                try FileManager.default.moveItem(at: source, to: destination)
                return .completed(filePath: destination.path)
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                // Keep previously downloaded files intact, including incompatible copies.
                destination = directory.appendingPathComponent("\(baseName) (\(suffix))")
                    .appendingPathExtension(fileExtension)
                suffix += 1
            } catch {
                return .failed(message: "无法保存下载的视频：\(error.localizedDescription)")
            }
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
        outputDirectory: URL,
        homeLocalBin: String,
        box: DownloadProcessBox,
        onProgress: @escaping @Sendable (String) -> Void
    ) -> DownloadState {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = ["--ignore-config", "--no-cache-dir"] + arguments

        var env = ProcessInfo.processInfo.environment
        let extraPaths = [homeLocalBin, "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
        let existingPath = env["PATH"] ?? ""
        let existingParts = existingPath.split(separator: ":").map(String.init)
        var mergedPaths: [String] = []
        for entry in extraPaths + existingParts where !entry.isEmpty && !mergedPaths.contains(entry) {
            mergedPaths.append(entry)
        }
        env["PATH"] = mergedPaths.joined(separator: ":")
        env["TMPDIR"] = outputDirectory.path
        env["TMP"] = outputDirectory.path
        env["TEMP"] = outputDirectory.path
        process.environment = env

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        do {
            guard try box.launch(process) else { return .idle }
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
           let completedPath = Self.resolveCompletedFilePath(fromStdoutLines: stdoutLines, outputDirectory: outputDirectory) {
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

    func launch(_ process: Process) throws -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if cancelled {
            return false
        }
        try process.run()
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
