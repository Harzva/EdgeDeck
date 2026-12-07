import CryptoKit
import Darwin
import Dispatch
import EdgeDeckCore
import Foundation

/// Serves EdgeDeck tools on the current user's private Unix socket. Each request verifies
/// its credential. Recording additionally requires an explicit application scope.
final class EdgeAGSetLocalServer {
    typealias Handler = @MainActor @Sendable (Data, String) -> Data
    typealias RecordingHandler = @MainActor @Sendable (Data, String, Set<String>) async -> Data
    typealias WorkflowHandler = @MainActor @Sendable (Data, EdgeAgentActionAccess) async -> Data

    private static let maxRequestSize = 128 * 1024
    private let source: DispatchSourceRead
    private let connections: Connections

    init(
        supportDirectory: URL,
        recordingHandler: RecordingHandler? = nil,
        workflowHandler: WorkflowHandler? = nil,
        handle: @escaping Handler
    ) throws {
        let directory = supportDirectory.appendingPathComponent("AGSet", isDirectory: true)
        let clients = directory.appendingPathComponent("clients", isDirectory: true)
        let recordingClients = directory.appendingPathComponent("recording-clients", isDirectory: true)
        let socketPath = directory.appendingPathComponent("s").path
        let lockPath = directory.appendingPathComponent("server.lock").path
        var address = try Self.socketAddress(path: socketPath)
        try FileManager.default.createDirectory(at: supportDirectory, withIntermediateDirectories: true)
        try Self.ensurePrivateDirectory(directory.path)
        try Self.ensurePrivateDirectory(clients.path)

        let lock = Darwin.open(lockPath, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0o600)
        guard lock >= 0 else { throw Self.systemError() }
        var handedOff = false
        defer { if !handedOff { Darwin.close(lock) } }
        guard Self.isPrivateFile(lock), flock(lock, LOCK_EX | LOCK_NB) == 0 else {
            throw POSIXError(.EACCES)
        }

        var existing = stat()
        if lstat(socketPath, &existing) == 0 {
            guard existing.st_uid == geteuid(), existing.st_mode & S_IFMT == S_IFSOCK,
                  unlink(socketPath) == 0 else { throw POSIXError(.EACCES) }
        } else if errno != ENOENT {
            throw Self.systemError()
        }

        let listener = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard listener >= 0 else { throw Self.systemError() }
        var bound = false
        defer {
            if !handedOff {
                Darwin.close(listener)
                if bound { unlink(socketPath) }
            }
        }
        guard fcntl(listener, F_SETFD, FD_CLOEXEC) == 0,
              fcntl(listener, F_SETFL, O_NONBLOCK) == 0 else { throw Self.systemError() }
        let bindResult = withUnsafePointer(to: &address) { socketAddress in
            socketAddress.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindResult == 0 else { throw Self.systemError() }
        bound = true
        guard chmod(socketPath, 0o600) == 0, listen(listener, 8) == 0 else { throw Self.systemError() }

        let queue = DispatchQueue(label: "io.edgedeck.ag-set", qos: .utility)
        let capacity = DispatchSemaphore(value: 8)
        let connections = Connections()
        let source = DispatchSource.makeReadSource(fileDescriptor: listener, queue: queue)
        source.setEventHandler {
            Self.acceptRequest(
                listener, clients: clients, recordingClients: recordingClients,
                capacity: capacity, connections: connections, handle: handle,
                recordingHandler: recordingHandler, workflowHandler: workflowHandler
            )
        }
        source.setCancelHandler {
            Darwin.close(listener)
            unlink(socketPath)
            Darwin.close(lock)
        }
        self.source = source
        self.connections = connections
        handedOff = true
        source.resume()
    }

    deinit {
        stop()
    }

    func stop() {
        connections.stop()
        source.cancel()
    }

    private final class Connections: @unchecked Sendable {
        private let lock = NSLock()
        private var descriptors = Set<Int32>()
        private var stopped = false

        var isStopped: Bool {
            lock.lock()
            defer { lock.unlock() }
            return stopped
        }

        func admit(_ descriptor: Int32) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard !stopped else { return false }
            descriptors.insert(descriptor)
            return true
        }

        func finish(_ descriptor: Int32) {
            lock.lock()
            descriptors.remove(descriptor)
            lock.unlock()
            Darwin.close(descriptor)
        }

        func stop() {
            lock.lock()
            defer { lock.unlock() }
            guard !stopped else { return }
            stopped = true
            // Unblock any read or write. Each worker retains ownership of closing its descriptor.
            for descriptor in descriptors { shutdown(descriptor, SHUT_RDWR) }
        }
    }

    private struct Request: Sendable {
        let principalName: String
        let credential: String
        let isRecording: Bool
        let isWorkflow: Bool
        let command: Data

        init?(_ data: Data) {
            guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  Set(object.keys) == ["client", "credential", "operation", "arguments"],
                  let name = object["client"] as? String, Self.isClientName(name),
                  let credential = object["credential"] as? String, Self.isToken(credential),
                  let operation = object["operation"] as? String,
                  let arguments = object["arguments"] as? [String: Any],
                  let command = try? JSONSerialization.data(withJSONObject: [
                    "operation": operation, "arguments": arguments,
                  ] as [String: Any]) else { return nil }
            self.principalName = name
            self.credential = credential
            self.isRecording = operation.hasPrefix("recording.")
            self.isWorkflow = operation.hasPrefix("actions.") || operation.hasPrefix("workflow.")
            self.command = command
        }

        func credentialHash(clients: URL) -> String? {
            let location = clients.appendingPathComponent(principalName + ".key").path
            guard let token = EdgeAGSetLocalServer.readCredential(location),
                  zip(token.utf8, credential.utf8).reduce(0, { $0 | ($1.0 ^ $1.1) }) == 0 else { return nil }
            return SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
        }

        func recordingScope(directory: URL, credentialHash: String) -> Set<String> {
            guard EdgeAGSetLocalServer.isPrivateDirectory(directory.path) else { return [] }
            let path = directory.appendingPathComponent(principalName + ".json").path
            guard let data = EdgeAGSetLocalServer.readPrivateFile(path, limit: 16_384),
                  let grant = try? JSONDecoder().decode(RecordingGrant.self, from: data),
                  grant.credentialHash == credentialHash,
                  (1...64).contains(grant.bundles.count) else {
                return []
            }
            return Set(grant.bundles)
        }

        private static func isClientName(_ value: String) -> Bool {
            let bytes = value.utf8
            guard (1...63).contains(bytes.count), let first = bytes.first, isLowerAlphanumeric(first) else {
                return false
            }
            return bytes.allSatisfy { isLowerAlphanumeric($0) || $0 == 45 }
        }

        static func isToken(_ value: String) -> Bool {
            value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
        }

        private static func isLowerAlphanumeric(_ byte: UInt8) -> Bool {
            (48...57).contains(byte) || (97...122).contains(byte)
        }
    }

    private struct RecordingGrant: Decodable {
        let credentialHash: String
        let bundles: [String]
    }

    private static func acceptRequest(
        _ listener: Int32,
        clients: URL,
        recordingClients: URL,
        capacity: DispatchSemaphore,
        connections: Connections,
        handle: @escaping Handler,
        recordingHandler: RecordingHandler?,
        workflowHandler: WorkflowHandler?
    ) {
        let descriptor = Darwin.accept(listener, nil, nil)
        guard descriptor >= 0 else { return }
        guard capacity.wait(timeout: .now()) == .success else {
            Darwin.close(descriptor)
            return
        }

        var uid: uid_t = 0
        var gid: gid_t = 0
        guard getpeereid(descriptor, &uid, &gid) == 0, uid == geteuid(), configure(descriptor),
              connections.admit(descriptor) else {
            Darwin.close(descriptor)
            capacity.signal()
            return
        }

        DispatchQueue.global(qos: .utility).async {
            guard let data = receive(descriptor), let request = Request(data) else {
                send(error(.invalidRequest), over: descriptor)
                connections.finish(descriptor)
                capacity.signal()
                return
            }
            Task { @MainActor in
                let response: Data
                if !connections.isStopped, let hash = request.credentialHash(clients: clients) {
                    let principal = "local:\(request.principalName):\(hash)"
                    if request.isRecording {
                        let allowedBundles = request.recordingScope(directory: recordingClients, credentialHash: hash)
                        if let recordingHandler, !allowedBundles.isEmpty {
                            response = await recordingHandler(request.command, principal, allowedBundles)
                        } else {
                            response = error(.recordingNotAuthorized)
                        }
                    } else if request.isWorkflow {
                        if let workflowHandler {
                            let access = EdgeAgentActionAccess(principal: principal) {
                                guard !connections.isStopped,
                                      request.credentialHash(clients: clients) == hash else { return nil }
                                return request.recordingScope(directory: recordingClients, credentialHash: hash)
                            }
                            response = await workflowHandler(request.command, access)
                        } else {
                            response = error(.workflowNotAvailable)
                        }
                    } else {
                        response = handle(request.command, principal)
                    }
                } else {
                    response = error(.unavailable)
                }
                DispatchQueue.global(qos: .utility).async {
                    send(response, over: descriptor)
                    connections.finish(descriptor)
                    capacity.signal()
                }
            }
        }
    }

    private static func configure(_ descriptor: Int32) -> Bool {
        var timeout = timeval(tv_sec: 3, tv_usec: 0)
        var noSignal: Int32 = 1
        return fcntl(descriptor, F_SETFD, FD_CLOEXEC) == 0 && fcntl(descriptor, F_SETFL, 0) == 0 &&
            setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size)) == 0 &&
            setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0 &&
            setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0
    }

    private static func receive(_ descriptor: Int32) -> Data? {
        let deadline = DispatchTime.now() + .seconds(3)
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 8192)
        while DispatchTime.now() < deadline {
            let count = buffer.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress, $0.count) }
            if count == 0 { return data }
            if count < 0 && errno == EINTR { continue }
            guard count > 0, data.count + count <= maxRequestSize else { return nil }
            data.append(contentsOf: buffer.prefix(count))
        }
        return nil
    }

    private static func send(_ data: Data, over descriptor: Int32) {
        let deadline = DispatchTime.now() + .seconds(3)
        data.withUnsafeBytes { buffer in
            guard let start = buffer.baseAddress else { return }
            var offset = 0
            while offset < buffer.count, DispatchTime.now() < deadline {
                let count = Darwin.write(descriptor, start.advanced(by: offset), buffer.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { return }
                offset += count
            }
        }
    }

    private enum RequestError: String {
        case invalidRequest = "INVALID_REQUEST"
        case unavailable = "UNAVAILABLE"
        case recordingNotAuthorized = "RECORDING_NOT_AUTHORIZED"
        case workflowNotAvailable = "BACKEND_UNAVAILABLE"
    }

    private static func error(_ error: RequestError) -> Data {
        let message: String
        switch error {
        case .invalidRequest: message = "Invalid local request."
        case .unavailable: message = "No active grant for this client."
        case .recordingNotAuthorized: message = "The client does not have an active recording grant."
        case .workflowNotAvailable: message = "The EdgeDeck workflow service is unavailable."
        }
        return Data("{\"protocolVersion\":\"0.1\",\"ok\":false,\"error\":{\"code\":\"\(error.rawValue)\",\"message\":\"\(message)\"}}".utf8)
    }

    private static func socketAddress(path: String) throws -> sockaddr_un {
        var address = sockaddr_un()
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { throw POSIXError(.ENAMETOOLONG) }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        return address
    }

    private static func ensurePrivateDirectory(_ path: String) throws {
        if mkdir(path, 0o700) != 0 && errno != EEXIST { throw systemError() }
        guard isPrivateDirectory(path) else { throw POSIXError(.EACCES) }
    }

    private static func isPrivateDirectory(_ path: String) -> Bool {
        var attributes = stat()
        return lstat(path, &attributes) == 0 && attributes.st_uid == geteuid() &&
            attributes.st_mode & S_IFMT == S_IFDIR && attributes.st_mode & 0o777 == 0o700
    }

    private static func isPrivateFile(_ descriptor: Int32) -> Bool {
        var attributes = stat()
        return fstat(descriptor, &attributes) == 0 && attributes.st_uid == geteuid() &&
            attributes.st_mode & S_IFMT == S_IFREG && attributes.st_mode & 0o777 == 0o600
    }

    private static func readCredential(_ path: String) -> String? {
        guard let data = readPrivateFile(path, limit: 64), let token = String(data: data, encoding: .utf8),
              Request.isToken(token) else { return nil }
        return token
    }

    private static func readPrivateFile(_ path: String, limit: Int) -> Data? {
        let file = Darwin.open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard file >= 0 else { return nil }
        defer { Darwin.close(file) }
        guard isPrivateFile(file) else { return nil }
        var buffer = [UInt8](repeating: 0, count: limit + 1)
        let count = buffer.withUnsafeMutableBytes { Darwin.read(file, $0.baseAddress, $0.count) }
        guard count > 0, count <= limit else { return nil }
        return Data(buffer.prefix(count))
    }

    private static func systemError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}
