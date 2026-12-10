import AppKit
import Darwin
import Foundation

public enum EdgeMultiHomeRunState: Equatable, Sendable {
    case unknown
    case stopped
    case running
}

public struct EdgeMultiHomeRuntimeSnapshot: Equatable, Sendable {
    fileprivate enum Target: Hashable, Sendable {
        case cli(String)
        case app(String, String)
    }

    struct Status: Equatable, Sendable {
        var runningAccounts: Set<String> = []
        var hasUnattributedProcess = false

        func state(for account: EdgeMultiHomeAccountEntry) -> EdgeMultiHomeRunState {
            if runningAccounts.contains(account.id) { return .running }
            return hasUnattributedProcess ? .unknown : .stopped
        }

        mutating func observe(_ attribution: EdgeMultiHomeRuntimeProbe.Attribution) {
            switch attribution {
            case let .account(id): runningAccounts.insert(id)
            case .unknown: hasUnattributedProcess = true
            case .other: break
            }
        }
    }

    fileprivate var targets: [Target: Status] = [:]

    public init() {}

    public func cliStatus(for account: EdgeMultiHomeAccountEntry) -> EdgeMultiHomeRunState {
        targets[.cli(account.providerKey)]?.state(for: account) ?? .unknown
    }

    public func appStatus(for account: EdgeMultiHomeAccountEntry, target: EdgeMultiHomeAppTarget) -> EdgeMultiHomeRunState {
        targets[.app(account.providerKey, target.id)]?.state(for: account) ?? .unknown
    }

    public var allRunningAccountIDs: Set<String> {
        targets.values.reduce(into: Set<String>()) { result, status in
            result.formUnion(status.runningAccounts)
        }
    }
}

public enum EdgeMultiHomeRuntimeProbe {
    enum Attribution: Equatable {
        case account(String)
        case other
        case unknown
    }

    struct Identity: Equatable {
        var home: String?
        var codexHome: String?
        var userDataDirectory: String?
    }

    private struct RunningApp: Sendable {
        let pid: pid_t
        let bundlePath: String?
        let bundleIdentifier: String?
    }

    @MainActor public static func snapshot(providers: [EdgeMultiHomeProviderGroup]) async -> EdgeMultiHomeRuntimeSnapshot {
        guard !providers.isEmpty else { return EdgeMultiHomeRuntimeSnapshot() }
        let runningApps = NSWorkspace.shared.runningApplications.compactMap { app -> RunningApp? in
            guard !app.isTerminated else { return nil }
            return RunningApp(pid: app.processIdentifier, bundlePath: app.bundleURL?.path, bundleIdentifier: app.bundleIdentifier)
        }
        let scan = Task.detached(priority: .utility) { collect(providers: providers, runningApps: runningApps) }
        return await withTaskCancellationHandler {
            await scan.value
        } onCancel: {
            scan.cancel()
        }
    }

    static func attribution(in provider: EdgeMultiHomeProviderGroup, appTargetID: String? = nil, identity: Identity?) -> Attribution {
        guard let identity else { return .unknown }
        if provider.providerKey == "codex", let codexHome = identity.codexHome {
            guard let path = canonicalPath(codexHome) else { return .unknown }
            let account = provider.accounts.first { entry in
                let expected = entry.usesCodexHomeEnv ? entry.accountPath : entry.accountPath + "/.codex"
                return canonicalPath(expected) == path
            }
            return account.map { .account($0.id) } ?? .other
        }

        if provider.providerKey == "google", appTargetID == "antigravity", let profile = identity.userDataDirectory {
            guard let path = canonicalPath(profile) else { return .unknown }
            let account = provider.accounts.first { entry in
                canonicalPath(entry.accountPath + "/.antigravity-user-data") == path
            }
            return account.map { .account($0.id) } ?? .unknown
        }

        guard let path = canonicalPath(identity.home) else { return .unknown }
        let account = provider.accounts.first { entry in
            !entry.usesCodexHomeEnv && canonicalPath(entry.accountPath) == path
        }
        return account.map { .account($0.id) } ?? .other
    }

    private struct CLITarget {
        let provider: EdgeMultiHomeProviderGroup
        let executable: String
        let names: Set<String>

        init?(provider: EdgeMultiHomeProviderGroup) {
            guard let executable = canonicalPath(provider.cliExecutablePath) else { return nil }
            self.provider = provider
            self.executable = executable
            var names: Set<String> = [provider.cliBinaryName, leaf(executable)]
            if provider.providerKey == "codex" {
                names.formUnion(["codex-aarch64-apple-darwin", "codex-x86_64-apple-darwin"])
            }
            self.names = names
        }

        func matchesNative(_ path: String) -> Bool {
            !path.contains(".app/Contents/") && (path == executable || names.contains(leaf(path)))
        }

        func matchesScript(_ path: String?) -> Bool {
            guard let path = canonicalPath(path), !path.contains(".app/Contents/") else { return false }
            return path == executable
                || (provider.providerKey == "codex" && path.hasSuffix("/node_modules/@openai/codex/bin/codex.js"))
        }
    }

    private static func collect(providers: [EdgeMultiHomeProviderGroup], runningApps: [RunningApp]) -> EdgeMultiHomeRuntimeSnapshot {
        var result = EdgeMultiHomeRuntimeSnapshot()
        let pids = userProcessIDs()
        let userPIDs = Set(pids ?? [])
        let cliTargets = providers.compactMap(CLITarget.init(provider:))
        var argumentReader = ProcessArgumentReader()

        for provider in providers {
            if provider.cliExecutablePath != nil, pids != nil {
                result.targets[.cli(provider.providerKey)] = .init()
            }
            for target in provider.appTargets where target.isInstalled {
                let key = EdgeMultiHomeRuntimeSnapshot.Target.app(provider.providerKey, target.id)
                let bundlePath = canonicalPath(target.bundlePath)
                var status = EdgeMultiHomeRuntimeSnapshot.Status()
                for app in runningApps where (target.bundleIdentifier != nil && app.bundleIdentifier == target.bundleIdentifier)
                    || (bundlePath != nil && canonicalPath(app.bundlePath) == bundlePath) {
                    let identity = userPIDs.contains(app.pid) ? argumentReader.read(pid: app.pid)?.identity() : nil
                    status.observe(attribution(in: provider, appTargetID: target.id, identity: identity))
                }
                result.targets[key] = status
            }
        }

        for pid in cliTargets.isEmpty ? [] : (pids ?? []) {
            guard !Task.isCancelled else { break }
            guard let name = processName(pid) else { continue }
            let namedTargets = cliTargets.filter { $0.names.contains(name) }
            let interpreter = name == "node" || name == "bun" || name.hasPrefix("python")
                || name == "zsh" || name == "bash" || name == "sh"
            guard !namedTargets.isEmpty || interpreter else { continue }
            guard let path = executablePath(pid) else {
                for target in namedTargets { result.targets[.cli(target.provider.providerKey)]?.hasUnattributedProcess = true }
                continue
            }
            guard !path.contains(".app/Contents/") else { continue }
            let arguments = argumentReader.read(pid: pid)
            let targets = interpreter
                ? cliTargets.filter { $0.matchesScript(arguments?.commandArgument) }
                : namedTargets.filter { $0.matchesNative(path) }
            guard !targets.isEmpty, arguments?.isHelper(interpreted: interpreter) != true else { continue }
            for target in targets {
                let attribution = attribution(in: target.provider, identity: arguments?.identity())
                result.targets[.cli(target.provider.providerKey)]?.observe(attribution)
            }
        }
        return result
    }

    private static func canonicalPath(_ path: String?) -> String? {
        guard let path, path.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
    }

    private static func leaf(_ path: String) -> String {
        path.split(separator: "/").last.map(String.init) ?? path
    }

    private static func userProcessIDs() -> [pid_t]? {
        let kind = UInt32(PROC_UID_ONLY)
        let user = geteuid()
        let estimate = proc_listpids(kind, user, nil, 0)
        guard estimate > 0 else { return nil }
        let stride = MemoryLayout<pid_t>.stride
        var capacity = Int(estimate) / stride + 64
        for _ in 0..<3 {
            var pids = [pid_t](repeating: 0, count: capacity)
            let byteCount = pids.withUnsafeMutableBytes { buffer in
                proc_listpids(kind, user, buffer.baseAddress, Int32(buffer.count))
            }
            guard byteCount > 0 else { return nil }
            let count = Int(byteCount) / stride
            if count < capacity { return pids.prefix(count).filter { $0 > 0 } }
            capacity *= 2
        }
        return nil
    }

    private static func processName(_ pid: pid_t) -> String? {
        var bytes = [UInt8](repeating: 0, count: 64)
        let size = bytes.withUnsafeMutableBytes { proc_name(pid, $0.baseAddress, UInt32($0.count)) }
        return size > 0 ? String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self) : nil
    }

    private static func executablePath(_ pid: pid_t) -> String? {
        var bytes = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let size = bytes.withUnsafeMutableBytes { proc_pidpath(pid, $0.baseAddress, UInt32($0.count)) }
        return size > 0 ? String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self) : nil
    }

    private struct ProcessArgumentReader {
        // Only the current query's bytes are inspected. No process metadata leaves the scan.
        private var buffer: [UInt8] = {
            var maximum: Int32 = 0
            var maximumSize = MemoryLayout<Int32>.size
            guard sysctlbyname("kern.argmax", &maximum, &maximumSize, nil, 0) == 0, maximum > 0 else { return [] }
            return [UInt8](repeating: 0, count: Int(maximum))
        }()

        mutating func read(pid: pid_t) -> ProcessArguments? {
            guard !buffer.isEmpty else { return nil }
            var size = buffer.count
            var mib = [CTL_KERN, KERN_PROCARGS2, pid]
            let mibCount = UInt32(mib.count)
            let result = buffer.withUnsafeMutableBytes { sysctl(&mib, mibCount, $0.baseAddress, &size, nil, 0) }
            guard result == 0, size <= buffer.count else { return nil }
            return ProcessArguments(validBytes: buffer.prefix(size))
        }
    }

    struct ProcessArguments {
        private let bytes: ArraySlice<UInt8>
        private let arguments: [Range<Int>]
        private let environmentStart: Int

        init?(bytes: [UInt8]) {
            self.init(validBytes: bytes[...])
        }

        fileprivate init?(validBytes bytes: ArraySlice<UInt8>) {
            let countSize = MemoryLayout<Int32>.size
            guard bytes.count > countSize else { return nil }
            let count = Int(bytes.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
            guard count > 0, count < bytes.count,
                  let executableEnd = bytes[countSize...].firstIndex(of: 0),
                  var start = bytes[(executableEnd + 1)...].firstIndex(where: { $0 != 0 }) else { return nil }
            var arguments: [Range<Int>] = []
            for _ in 0..<count {
                guard let end = bytes[start...].firstIndex(of: 0) else { return nil }
                arguments.append(start..<end)
                start = end + 1
            }
            self.bytes = bytes
            self.arguments = arguments
            self.environmentStart = start
        }

        var commandArgument: String? {
            guard arguments.count > 1, bytes[arguments[1]].first == UInt8(ascii: "/") else { return nil }
            return String(decoding: bytes[arguments[1]], as: UTF8.self)
        }

        func isHelper(interpreted: Bool) -> Bool {
            let subcommand = interpreted ? 2 : 1
            guard arguments.count > subcommand else { return false }
            let value = bytes[arguments[subcommand]]
            return value.elementsEqual("app-server".utf8) || value.elementsEqual("mcp-server".utf8)
        }

        func identity() -> Identity {
            var result = Identity()
            for (argument, range) in arguments.enumerated().dropFirst() {
                let value = bytes[range]
                if value.starts(with: "--user-data-dir=".utf8) {
                    result.userDataDirectory = String(decoding: value.dropFirst("--user-data-dir=".utf8.count), as: UTF8.self)
                } else if value.elementsEqual("--user-data-dir".utf8), argument + 1 < arguments.count {
                    result.userDataDirectory = String(decoding: bytes[arguments[argument + 1]], as: UTF8.self)
                }
            }

            var start = environmentStart
            while start < bytes.count, bytes[start] != 0, let end = bytes[start...].firstIndex(of: 0) {
                let value = bytes[start..<end]
                if value.starts(with: "HOME=".utf8) {
                    result.home = String(decoding: value.dropFirst("HOME=".utf8.count), as: UTF8.self)
                } else if value.starts(with: "CODEX_HOME=".utf8) {
                    result.codexHome = String(decoding: value.dropFirst("CODEX_HOME=".utf8.count), as: UTF8.self)
                }
                start = end + 1
            }
            return result
        }
    }
}
