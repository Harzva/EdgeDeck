import AppKit
import Combine
import EdgeDeckCore
import Foundation

/// Event-driven active app duration monitor powered exclusively by `NSWorkspace` notifications
/// and `NSApplication.willTerminateNotification`. Zero polling timers, zero TCC permissions, 0.0% idle CPU.
@MainActor
public final class EdgeMacActivityMonitor {
    public static let shared = EdgeMacActivityMonitor()

    public let store: EdgeMacActivityStore
    private let workspace: NSWorkspace

    private var cancellables: Set<AnyCancellable> = []
    private var started = false
    private var isPausedForIdle = false
    private var currentAppName: String?
    private var currentBundleID: String?
    private var currentSegmentStart: Date?

    public init(
        store: EdgeMacActivityStore = EdgeMacActivityStore(),
        workspace: NSWorkspace = .shared
    ) {
        self.store = store
        self.workspace = workspace
    }

    public func start() {
        guard !started else { return }
        started = true
        isPausedForIdle = false
        captureFrontmostApp(at: Date())

        let wsCenter = workspace.notificationCenter
        wsCenter.publisher(for: NSWorkspace.didActivateApplicationNotification)
            .sink { [weak self] note in
                let activated = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                Task { @MainActor [weak self] in
                    self?.handleDidActivate(activated, at: Date())
                }
            }
            .store(in: &cancellables)

        for pauseName in [
            NSWorkspace.willSleepNotification,
            NSWorkspace.screensDidSleepNotification,
            NSWorkspace.sessionDidResignActiveNotification,
        ] {
            wsCenter.publisher(for: pauseName)
                .sink { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.pauseRecording(at: Date())
                    }
                }
                .store(in: &cancellables)
        }

        for resumeName in [
            NSWorkspace.didWakeNotification,
            NSWorkspace.screensDidWakeNotification,
            NSWorkspace.sessionDidBecomeActiveNotification,
        ] {
            wsCenter.publisher(for: resumeName)
                .sink { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.resumeRecording(at: Date())
                    }
                }
                .store(in: &cancellables)
        }

        NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)
            .sink { [weak self] _ in
                self?.flushNow()
            }
            .store(in: &cancellables)
    }

    public func stop() {
        flushNow()
        cancellables.removeAll()
        started = false
        currentAppName = nil
        currentBundleID = nil
        currentSegmentStart = nil
    }

    /// Flushes elapsed seconds up to `now` cleanly to disk so extension reads reflect live usage.
    public func flushNow(at now: Date = Date()) {
        guard started, !isPausedForIdle else { return }
        store.reloadIfModifiedExternally()
        commitElapsed(until: now, restartSegment: true)
    }

    public func syncAfterExternalClear(at now: Date = Date()) {
        store.reload()
        currentSegmentStart = isPausedForIdle ? nil : now
    }

    private func handleDidActivate(_ app: NSRunningApplication?, at now: Date) {
        guard started else { return }
        if !isPausedForIdle {
            commitElapsed(until: now, restartSegment: false)
        }
        if let app {
            currentAppName = app.localizedName ?? app.bundleURL?.deletingPathExtension().lastPathComponent
            currentBundleID = app.bundleIdentifier ?? ""
            currentSegmentStart = isPausedForIdle ? nil : now
        } else {
            captureFrontmostApp(at: now)
        }
    }

    private func pauseRecording(at now: Date) {
        guard started, !isPausedForIdle else { return }
        commitElapsed(until: now, restartSegment: false)
        isPausedForIdle = true
        currentSegmentStart = nil
    }

    private func resumeRecording(at now: Date) {
        guard started else { return }
        isPausedForIdle = false
        captureFrontmostApp(at: now)
    }

    private func captureFrontmostApp(at now: Date) {
        if let front = workspace.frontmostApplication {
            currentAppName = front.localizedName ?? front.bundleURL?.deletingPathExtension().lastPathComponent
            currentBundleID = front.bundleIdentifier ?? ""
        } else {
            currentAppName = nil
            currentBundleID = nil
        }
        currentSegmentStart = isPausedForIdle ? nil : now
    }

    private func commitElapsed(until now: Date, restartSegment: Bool) {
        if let name = currentAppName,
           let start = currentSegmentStart,
           now > start {
            let recorded = store.recordSegment(
                appName: name,
                bundleID: currentBundleID ?? "",
                start: start,
                end: now
            )
            if recorded > 0 {
                try? store.save()
            }
        }
        currentSegmentStart = restartSegment ? now : nil
    }
}
