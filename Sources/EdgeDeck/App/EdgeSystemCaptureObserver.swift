import AppKit
import Darwin

/// Watches only SystemUIServer's direct children. A fork can be announced
/// before exec, so retry the path check briefly without any idle polling.
@MainActor
final class EdgeSystemCaptureObserver {
    private let onBegin: @MainActor (pid_t) -> Void
    private let onEnd: @MainActor (pid_t, Bool) -> Void
    private var parent: DispatchSourceProcess?
    private var exits: DispatchSourceRead?
    private var watching = Set<pid_t>()
    private var running = false
    private var generation = 0

    init(onBegin: @escaping @MainActor (pid_t) -> Void,
         onEnd: @escaping @MainActor (pid_t, Bool) -> Void) {
        self.onBegin = onBegin
        self.onEnd = onEnd
    }

    func start() {
        guard !running else { return }
        running = true
        reconnect()
    }

    func stop() {
        running = false
        disconnect()
    }

    private func disconnect() {
        generation &+= 1
        parent?.cancel()
        parent = nil
        exits?.cancel()
        exits = nil
        let pending = watching
        watching.removeAll()
        for pid in pending { onEnd(pid, false) }
    }

    private func reconnect() {
        guard running else { return }
        disconnect()
        let token = generation
        guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systemuiserver")
            .first(where: { !$0.isTerminated && $0.executableURL?.path ==
                "/System/Library/CoreServices/SystemUIServer.app/Contents/MacOS/SystemUIServer" })?.processIdentifier,
            pid > 0, attach(pid: pid, executable: "/usr/sbin/screencapture") else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                guard let self, self.generation == token else { return }
                self.reconnect()
            }
            return
        }
    }

    private func attach(pid: pid_t, executable: String) -> Bool {
        let fd = kqueue()
        guard fd >= 0 else { return false }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        let token = generation
        let reader = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        reader.setCancelHandler { close(fd) }
        reader.setEventHandler { [weak self] in
            guard let self, self.generation == token else { return }
            var event = kevent()
            var timeout = timespec()
            while self.generation == token, kevent(fd, nil, 0, &event, 1, &timeout) > 0 {
                let child = pid_t(event.ident)
                let success = event.flags & UInt16(EV_ERROR) == 0 &&
                    event.fflags & UInt32(NOTE_EXITSTATUS) != 0 && event.data == 0
                if self.watching.remove(child) != nil { self.onEnd(child, success) }
            }
        }
        exits = reader
        reader.resume()

        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: [.fork, .exit], queue: .main)
        source.setEventHandler { [weak self] in
            guard let self, self.generation == token, let flags = self.parent?.data else { return }
            if flags.contains(.exit) { self.reconnect(); return }
            for delay in [0, 8, 50] {
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delay)) { [weak self] in
                    guard let self, self.generation == token else { return }
                    self.findChildren(of: pid, executable: executable, queue: fd)
                }
            }
        }
        parent = source
        source.resume()
        return true
    }

    private func findChildren(of pid: pid_t, executable: String, queue: Int32) {
        var ids = [pid_t](repeating: 0, count: 128)
        let n = ids.withUnsafeMutableBytes { proc_listchildpids(pid, $0.baseAddress, Int32($0.count)) }
        guard n > 0 else { return }
        for child in ids.prefix(Int(n)) where child > 0 && !watching.contains(child) {
            var path = [UInt8](repeating: 0, count: 4096)
            let size = path.withUnsafeMutableBytes { proc_pidpath(child, $0.baseAddress, UInt32($0.count)) }
            guard size > 0, String(decoding: path.prefix(Int(size)), as: UTF8.self) == executable else { continue }
            var event = kevent(ident: UInt(child), filter: Int16(EVFILT_PROC),
                               flags: UInt16(EV_ADD | EV_ONESHOT),
                               fflags: NOTE_EXIT | UInt32(NOTE_EXITSTATUS), data: 0, udata: nil)
            guard kevent(queue, &event, 1, nil, 0, nil) == 0 else { continue }
            watching.insert(child)
            onBegin(child)
        }
    }
}
