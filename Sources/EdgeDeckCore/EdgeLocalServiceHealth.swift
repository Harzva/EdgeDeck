import Foundation
import Network

/// Reachability & launch lifecycle state for localhost / LAN `.webURL` workbenches.
public enum EdgeLocalServiceHealthStatus: String, Equatable, Sendable {
    case unknown
    case checking
    case online
    case offline
    case launching
}

/// Zero-TCC, event/demand-driven TCP loopback probe using Network.framework (`NWConnection`).
public enum EdgeLocalServiceProbe {
    /// Extracts `(host, port)` strictly for local loopback / `.local` URLs so external sites are never probed unprompted.
    public static func loopbackEndpoint(for urlString: String) -> (host: String, port: UInt16)? {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let rawHost = url.host?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawHost.isEmpty else {
            return nil
        }

        let loweredHost = rawHost.lowercased()
        let isLocal = loweredHost == "127.0.0.1"
            || loweredHost == "localhost"
            || loweredHost == "::1"
            || loweredHost == "0.0.0.0"
            || loweredHost.hasSuffix(".local")
        guard isLocal else { return nil }

        let resolvedHost = (loweredHost == "0.0.0.0" || loweredHost == "localhost") ? "127.0.0.1" : rawHost
        let rawPort = url.port ?? (scheme == "https" ? 443 : 80)
        guard (1...65_535).contains(rawPort) else { return nil }
        return (resolvedHost, UInt16(rawPort))
    }

    /// Performs a fast one-shot TCP handshake check against a local host & port.
    public static func checkTCP(
        host: String,
        port: UInt16,
        timeoutSeconds: Double = 0.65
    ) async -> Bool {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            return false
        }
        let nwHost = NWEndpoint.Host(host)
        let queue = DispatchQueue(label: "io.edgedeck.probe.\(host).\(port)", qos: .utility)
        let connection = NWConnection(host: nwHost, port: nwPort, using: .tcp)

        return await withCheckedContinuation { continuation in
            let gate = ProbeContinuationGate(continuation: continuation, connection: connection)

            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    gate.finish(with: true)
                case .failed, .cancelled:
                    gate.finish(with: false)
                default:
                    break
                }
            }
            connection.start(queue: queue)

            let delayNs = UInt64(max(0.15, min(timeoutSeconds, 5.0)) * 1_000_000_000)
            queue.asyncAfter(deadline: .now() + .nanoseconds(Int(delayNs))) {
                gate.finish(with: false)
            }
        }
    }
}

private final class ProbeContinuationGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Bool, Never>?
    private weak var connection: NWConnection?

    init(continuation: CheckedContinuation<Bool, Never>, connection: NWConnection) {
        self.continuation = continuation
        self.connection = connection
    }

    func finish(with result: Bool) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()

        guard let pending else { return }
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        pending.resume(returning: result)
    }
}

/// Launches detached local service commands silently into a per-item log file without Terminal popups or TCC prompts.
public enum EdgeLocalServiceLauncher {
    public enum LaunchError: Error, Equatable, LocalizedError, Sendable {
        case emptyCommand
        case workingDirectoryMissing(String)
        case processFailed(String)

        public var errorDescription: String? {
            switch self {
            case .emptyCommand:
                return "尚未配置后台启动命令"
            case let .workingDirectoryMissing(path):
                return "启动工作目录不存在：\(path)"
            case let .processFailed(detail):
                return "后台拉起失败：\(detail)"
            }
        }
    }

    public static func logsDirectoryURL(homeDirectoryPath: String = NSHomeDirectory()) -> URL {
        URL(fileURLWithPath: homeDirectoryPath, isDirectory: true)
            .appendingPathComponent("Library/Caches/EdgeDeck/ServiceLogs", isDirectory: true)
            .standardizedFileURL
    }

    public static func logFileURL(
        for itemID: UUID,
        homeDirectoryPath: String = NSHomeDirectory()
    ) -> URL {
        logsDirectoryURL(homeDirectoryPath: homeDirectoryPath)
            .appendingPathComponent("\(itemID.uuidString).log", isDirectory: false)
    }

    @discardableResult
    public static func launchDetached(
        itemID: UUID,
        command: String,
        workingDirectory: String?,
        homeDirectoryPath: String = NSHomeDirectory()
    ) throws -> URL {
        let trimmedCommand = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedCommand.isEmpty else {
            throw LaunchError.emptyCommand
        }

        let logsDir = logsDirectoryURL(homeDirectoryPath: homeDirectoryPath)
        try FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)
        let logURL = logFileURL(for: itemID, homeDirectoryPath: homeDirectoryPath)

        let timestamp = ISO8601DateFormatter().string(from: Date())
        let header = "[\(timestamp)] EdgeDeck detached launch: \(trimmedCommand)\n"
        try Data(header.utf8).write(to: logURL, options: .atomic)

        let logHandle = try FileHandle(forWritingTo: logURL)
        try logHandle.seekToEnd()

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lc", trimmedCommand]

        var env = ProcessInfo.processInfo.environment
        env["HOME"] = homeDirectoryPath
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        env["TERM"] = "dumb"
        process.environment = env

        if let rawDir = workingDirectory?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawDir.isEmpty {
            let expanded = (rawDir as NSString).expandingTildeInPath
            let dirURL = URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: dirURL.path, isDirectory: &isDir),
                  isDir.boolValue else {
                try? logHandle.close()
                throw LaunchError.workingDirectoryMissing(dirURL.path)
            }
            process.currentDirectoryURL = dirURL
        }

        process.standardInput = FileHandle.nullDevice
        process.standardOutput = logHandle
        process.standardError = logHandle

        do {
            try process.run()
        } catch {
            try? logHandle.close()
            throw LaunchError.processFailed(error.localizedDescription)
        }
        try? logHandle.close()
        return logURL
    }
}
