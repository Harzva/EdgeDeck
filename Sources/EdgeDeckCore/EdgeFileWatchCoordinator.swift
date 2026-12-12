import AppKit
import Combine
import CoreServices
import Foundation

/// Typed event categories emitted by the single-stream FSEvents bus.
public enum EdgeFileWatchCategory: String, Hashable, CaseIterable, Sendable {
    case extensions
    case skins
    case iconPacks
    case screenshots
    case pinnedDock
}

private final class EdgeFSEventCallbackBox: @unchecked Sendable {
    let onPaths: @Sendable ([String]) -> Void

    init(onPaths: @escaping @Sendable ([String]) -> Void) {
        self.onPaths = onPaths
    }
}

private func edgeFSEventRetain(_ info: UnsafeRawPointer?) -> UnsafeRawPointer? {
    guard let info else { return nil }
    let retained = Unmanaged<EdgeFSEventCallbackBox>.fromOpaque(info).retain()
    return UnsafeRawPointer(retained.toOpaque())
}

private func edgeFSEventRelease(_ info: UnsafeRawPointer?) {
    guard let info else { return }
    Unmanaged<EdgeFSEventCallbackBox>.fromOpaque(info).release()
}

private func edgeFSEventCallback(
    _ streamRef: ConstFSEventStreamRef,
    _ clientCallBackInfo: UnsafeMutableRawPointer?,
    _ numEvents: Int,
    _ eventPaths: UnsafeMutableRawPointer,
    _ eventFlags: UnsafePointer<FSEventStreamEventFlags>,
    _ eventIds: UnsafePointer<FSEventStreamEventId>
) {
    guard let clientCallBackInfo, numEvents > 0 else { return }
    let box = Unmanaged<EdgeFSEventCallbackBox>.fromOpaque(clientCallBackInfo).takeUnretainedValue()
    let cfArray = Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue()
    guard let paths = cfArray as? [String], !paths.isEmpty else { return }
    box.onPaths(paths)
}

/// Thread-safe RAII wrapper around a single `FSEventStreamRef`.
private final class EdgeFSEventStreamHandle: @unchecked Sendable {
    private let lock = NSLock()
    private var stream: FSEventStreamRef?

    func replace(
        pathsToWatch: [String],
        latency: CFTimeInterval,
        queue: DispatchQueue,
        onPaths: @escaping @Sendable ([String]) -> Void
    ) -> Bool {
        stop()
        guard !pathsToWatch.isEmpty else { return false }

        let box = EdgeFSEventCallbackBox(onPaths: onPaths)
        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagFileEvents
                | kFSEventStreamCreateFlagNoDefer
                | kFSEventStreamCreateFlagUseCFTypes
        )
        let created: FSEventStreamRef? = withExtendedLifetime(box) {
            var context = FSEventStreamContext(
                version: 0,
                info: Unmanaged.passUnretained(box).toOpaque(),
                retain: edgeFSEventRetain,
                release: edgeFSEventRelease,
                copyDescription: nil
            )
            return FSEventStreamCreate(
                kCFAllocatorDefault,
                edgeFSEventCallback,
                &context,
                pathsToWatch as CFArray,
                FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                latency,
                flags
            )
        }
        guard let created else {
            return false
        }

        FSEventStreamSetDispatchQueue(created, queue)
        guard FSEventStreamStart(created) else {
            FSEventStreamInvalidate(created)
            FSEventStreamRelease(created)
            return false
        }

        lock.lock()
        stream = created
        lock.unlock()
        return true
    }

    func stop() {
        lock.lock()
        let active = stream
        stream = nil
        lock.unlock()

        guard let active else { return }
        FSEventStreamStop(active)
        FSEventStreamInvalidate(active)
        FSEventStreamRelease(active)
    }

    deinit {
        stop()
    }
}

/// Unified single-stream kernel file watcher covering `Extensions/`, `Skins/`, and active
/// non-TCC / user-authorized screenshot directories with 0.0% idle CPU and debounced `@MainActor` dispatch.
@MainActor
public final class EdgeFileWatchCoordinator: ObservableObject {
    public static let shared = EdgeFileWatchCoordinator()

    public let paths: EdgeAppPaths
    public let latency: CFTimeInterval
    public let debounceInterval: TimeInterval

    @Published public private(set) var isRunning: Bool = false
    @Published public private(set) var watchedDirectories: [EdgeFileWatchCategory: [URL]] = [:]

    private let subject = PassthroughSubject<Set<EdgeFileWatchCategory>, Never>()
    public var eventsPublisher: AnyPublisher<Set<EdgeFileWatchCategory>, Never> {
        subject.eraseToAnyPublisher()
    }

    private let queue = DispatchQueue(label: "io.edgedeck.fsevents.coordinator", qos: .utility)
    private let streamHandle = EdgeFSEventStreamHandle()
    private var debounceTask: Task<Void, Never>?
    private var pendingCategories: Set<EdgeFileWatchCategory> = []
    private var onChangeHandler: (@MainActor (Set<EdgeFileWatchCategory>) -> Void)?
    private var nonTCCScreenshotDirs: [URL] = []
    private var authorizedScreenshotDirs: [URL] = []
    private var volumeObserver: AnyCancellable?

    public init(
        paths: EdgeAppPaths = .shared,
        latency: CFTimeInterval = 0.25,
        debounceInterval: TimeInterval = 0.25
    ) {
        self.paths = paths
        self.latency = max(0.05, latency)
        self.debounceInterval = max(0.05, debounceInterval)
    }

    /// Starts the single FSEventStream. Non-TCC screenshot directories are filtered through
    /// `paths.isTCCProtectedDirectory` to prevent silent cold-start TCC prompts; pass folders
    /// explicitly granted via `NSOpenPanel` in `authorizedScreenshotDirectories`.
    public func start(
        screenshotDirectories: [URL] = [],
        authorizedScreenshotDirectories: [URL] = [],
        currentScreenshotDirectories: (@MainActor () -> (nonTCC: [URL], authorized: [URL]))? = nil,
        onChange: (@MainActor (Set<EdgeFileWatchCategory>) -> Void)? = nil
    ) {
        self.onChangeHandler = onChange
        self.nonTCCScreenshotDirs = screenshotDirectories
        self.authorizedScreenshotDirs = authorizedScreenshotDirectories
        let workspace = NSWorkspace.shared.notificationCenter
        volumeObserver = NotificationCenter.default.publisher(for: .edgeMediaLocationDidChange)
            .merge(with: workspace.publisher(for: NSWorkspace.didMountNotification),
                   workspace.publisher(for: NSWorkspace.didUnmountNotification))
            .debounce(for: .milliseconds(100), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                // Re-evaluate bookmarks and system paths even if the stream started offline.
                if let directories = currentScreenshotDirectories?() {
                    self.nonTCCScreenshotDirs = directories.nonTCC
                    self.authorizedScreenshotDirs = directories.authorized
                }
                self.rebuildStream()
                self.enqueue([.screenshots])
            }
        rebuildStream()
    }

    public func updateScreenshotDirectories(
        nonTCC: [URL],
        authorized: [URL] = []
    ) {
        self.nonTCCScreenshotDirs = nonTCC
        self.authorizedScreenshotDirs = authorized
        if isRunning {
            rebuildStream()
        }
    }

    public func stop() {
        volumeObserver = nil
        debounceTask?.cancel()
        debounceTask = nil
        pendingCategories.removeAll()
        streamHandle.stop()
        isRunning = false
    }

    private func rebuildStream() {
        try? paths.ensureCoreDirectories()

        var screenshotRoots: [URL] = [
            paths.screenshotsStagingDirectory,
            paths.screenshotsPinnedDirectory,
            paths.screenshotsImportedDirectory,
        ]
        if paths.hasMediaLocation {
            screenshotRoots.append(paths.systemScreenshotsDirectory)
            for directory in screenshotRoots {
                try? paths.ensureMediaDirectory(directory)
            }
        }
        if FileManager.default.fileExists(atPath: paths.tendederoScreenshotsDirectory.path),
           !paths.isTCCProtectedDirectory(paths.tendederoScreenshotsDirectory) {
            screenshotRoots.append(paths.tendederoScreenshotsDirectory)
        }
        for dir in nonTCCScreenshotDirs where !paths.isTCCProtectedDirectory(dir) {
            screenshotRoots.append(dir.standardizedFileURL)
        }
        for dir in authorizedScreenshotDirs {
            screenshotRoots.append(dir.standardizedFileURL)
        }

        if paths.hasMediaLocation, (try? paths.validateMediaStorage()) == nil {
            screenshotRoots.removeAll()
        }
        let uniqueScreenshots = Self.deduplicateURLs(screenshotRoots)
            .filter { FileManager.default.fileExists(atPath: $0.path) }

        let rootsByCategory: [EdgeFileWatchCategory: [URL]] = [
            .extensions: [paths.extensionsDirectory.standardizedFileURL],
            .skins: [paths.skinsDirectory.standardizedFileURL],
            .iconPacks: [paths.iconPacksDirectory.standardizedFileURL],
            .screenshots: uniqueScreenshots,
            .pinnedDock: [paths.baseURL.standardizedFileURL],
        ]
        watchedDirectories = rootsByCategory

        var watchPaths: [String] = []
        var seen: Set<String> = []
        for category in EdgeFileWatchCategory.allCases {
            for url in rootsByCategory[category] ?? [] {
                let resolved = url.standardizedFileURL.resolvingSymlinksInPath().path
                if seen.insert(resolved).inserted {
                    watchPaths.append(resolved)
                }
            }
        }

        let started = streamHandle.replace(
            pathsToWatch: watchPaths,
            latency: latency,
            queue: queue
        ) { [weak self] changedPaths in
            let categories = Self.classify(changedPaths: changedPaths, rootsByCategory: rootsByCategory)
            guard !categories.isEmpty else { return }
            Task { @MainActor [weak self] in
                self?.enqueue(categories)
            }
        }
        isRunning = started
    }

    private func enqueue(_ categories: Set<EdgeFileWatchCategory>) {
        pendingCategories.formUnion(categories)
        debounceTask?.cancel()
        let delayNanos = UInt64((debounceInterval * 1_000_000_000).rounded())
        debounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delayNanos)
            guard !Task.isCancelled, let self else { return }
            let batch = self.pendingCategories
            self.pendingCategories.removeAll()
            guard !batch.isEmpty else { return }
            self.subject.send(batch)
            self.onChangeHandler?(batch)
        }
    }

    private nonisolated static let pinnedDockFilename = "pinned-workbenches.json"

    public nonisolated static func classify(
        changedPaths: [String],
        rootsByCategory: [EdgeFileWatchCategory: [URL]]
    ) -> Set<EdgeFileWatchCategory> {
        var directoryRoots: [(EdgeFileWatchCategory, String)] = []
        var pinnedDockExactPaths: Set<String> = []

        for (category, urls) in rootsByCategory {
            if category == .pinnedDock {
                for url in urls {
                    let standardized = url.standardizedFileURL
                    let targetFileURL: URL = standardized.lastPathComponent == pinnedDockFilename
                        ? standardized
                        : standardized.appendingPathComponent(pinnedDockFilename, isDirectory: false)
                    pinnedDockExactPaths.insert(normalizePath(targetFileURL.path))
                    let resolvedParent = targetFileURL.deletingLastPathComponent().resolvingSymlinksInPath()
                    let resolvedFileURL = resolvedParent.appendingPathComponent(
                        targetFileURL.lastPathComponent,
                        isDirectory: false
                    )
                    pinnedDockExactPaths.insert(normalizePath(resolvedFileURL.path))
                }
            } else {
                for url in urls {
                    let lexical = normalizePath(url.standardizedFileURL.path)
                    let resolved = normalizePath(url.standardizedFileURL.resolvingSymlinksInPath().path)
                    directoryRoots.append((category, lexical))
                    if resolved != lexical {
                        directoryRoots.append((category, resolved))
                    }
                }
            }
        }

        var matched: Set<EdgeFileWatchCategory> = []
        for rawPath in changedPaths {
            let normalized = normalizePath(rawPath)
            if pinnedDockExactPaths.contains(normalized) {
                matched.insert(.pinnedDock)
            }
            for (category, root) in directoryRoots {
                if normalized == root || normalized.hasPrefix(root + "/") {
                    matched.insert(category)
                }
            }
        }
        return matched
    }

    private nonisolated static func deduplicateURLs(_ urls: [URL]) -> [URL] {
        var seen: Set<String> = []
        var result: [URL] = []
        for url in urls {
            let key = normalizePath(url.standardizedFileURL.path)
            if seen.insert(key).inserted {
                result.append(url.standardizedFileURL)
            }
        }
        return result
    }

    private nonisolated static func normalizePath(_ raw: String) -> String {
        var path = (raw as NSString).standardizingPath
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        return path
    }
}
