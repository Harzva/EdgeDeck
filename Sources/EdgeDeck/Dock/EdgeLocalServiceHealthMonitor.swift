import EdgeDeckCore
import Foundation

/// Event/demand-driven health monitor for pinned localhost `.webURL` services.
/// Zero background polling timers — probes only on drawer open, tab focus, item changes,
/// manual recheck, or bounded 3-shot verification immediately after a detached launch.
@MainActor
public final class EdgeLocalServiceHealthMonitor: ObservableObject {
    public static let shared = EdgeLocalServiceHealthMonitor()

    @Published public private(set) var statusByItemID: [UUID: EdgeLocalServiceHealthStatus] = [:]
    @Published public private(set) var lastCheckedAt: [UUID: Date] = [:]

    private var refreshTask: Task<Void, Never>?
    private var launchVerifyTasks: [UUID: Task<Void, Never>] = [:]

    public init() {}

    public func status(for item: EdgePinnedItem) -> EdgeLocalServiceHealthStatus? {
        guard item.kind == .webURL,
              EdgeLocalServiceProbe.loopbackEndpoint(for: item.target) != nil else {
            return nil
        }
        return statusByItemID[item.id] ?? .unknown
    }

    public func refresh(items: [EdgePinnedItem], force: Bool = false) {
        let targets: [(UUID, String, UInt16)] = items.compactMap { item in
            guard item.kind == .webURL,
                  let endpoint = EdgeLocalServiceProbe.loopbackEndpoint(for: item.target) else {
                return nil
            }
            if !force,
               let checked = lastCheckedAt[item.id],
               Date().timeIntervalSince(checked) < 8.0,
               let existing = statusByItemID[item.id],
               existing != .unknown {
                return nil
            }
            return (item.id, endpoint.host, endpoint.port)
        }

        guard !targets.isEmpty else { return }

        for (id, _, _) in targets {
            if statusByItemID[id] == nil || statusByItemID[id] == .unknown {
                statusByItemID[id] = .checking
            }
        }

        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            let results: [(UUID, Bool)] = await withTaskGroup(of: (UUID, Bool).self) { group in
                for (id, host, port) in targets {
                    group.addTask {
                        let ok = await EdgeLocalServiceProbe.checkTCP(host: host, port: port)
                        return (id, ok)
                    }
                }
                var collected: [(UUID, Bool)] = []
                for await pair in group {
                    collected.append(pair)
                }
                return collected
            }
            guard !Task.isCancelled, let self else { return }
            let now = Date()
            for (id, isOnline) in results {
                self.lastCheckedAt[id] = now
                if self.statusByItemID[id] != .launching || isOnline {
                    self.statusByItemID[id] = isOnline ? .online : .offline
                }
            }
        }
    }

    @discardableResult
    public func launchAndVerify(
        item: EdgePinnedItem,
        onOnline: (@MainActor () -> Void)? = nil
    ) throws -> URL {
        let logURL = try EdgeLocalServiceLauncher.launchDetached(
            itemID: item.id,
            command: item.launchCommand ?? "",
            workingDirectory: item.launchWorkingDirectory
        )
        statusByItemID[item.id] = .launching
        launchVerifyTasks[item.id]?.cancel()

        guard let endpoint = EdgeLocalServiceProbe.loopbackEndpoint(for: item.target) else {
            return logURL
        }

        let itemID = item.id
        launchVerifyTasks[itemID] = Task { [weak self] in
            let delaysNs: [UInt64] = [
                1_200_000_000,
                1_800_000_000,
                3_000_000_000,
            ]
            for delay in delaysNs {
                try? await Task.sleep(nanoseconds: delay)
                guard !Task.isCancelled else { return }
                let ok = await EdgeLocalServiceProbe.checkTCP(host: endpoint.host, port: endpoint.port)
                guard !Task.isCancelled, let self else { return }
                self.lastCheckedAt[itemID] = Date()
                if ok {
                    self.statusByItemID[itemID] = .online
                    self.launchVerifyTasks.removeValue(forKey: itemID)
                    onOnline?()
                    return
                }
            }
            guard !Task.isCancelled, let self else { return }
            self.lastCheckedAt[itemID] = Date()
            self.statusByItemID[itemID] = .offline
            self.launchVerifyTasks.removeValue(forKey: itemID)
        }
        return logURL
    }
}
