import AppKit
import Combine
import EdgeDeckCore
import ImageIO

/// Opt-in for Macs where the system screenshot process cannot write to the
/// selected volume. The user chooses Clipboard in macOS. Never watch general
/// clipboard changes or install a keyboard event tap.
@MainActor
final class EdgeSystemScreenshotReceiver {
    static let enabledKey = "EdgeDeck.saveSystemClipboardScreenshots"

    private let store: EdgeScreenshotShelfStore
    private let defaults: UserDefaults
    private let board: NSPasteboard
    private var starts: [pid_t: Int] = [:]
    private var defaultsObserver: AnyCancellable?
    private lazy var observer = EdgeSystemCaptureObserver(
        onBegin: { [weak self] in self?.begin($0) },
        onEnd: { [weak self] in self?.finish($0, success: $1) }
    )

    init(store: EdgeScreenshotShelfStore, defaults: UserDefaults = .standard, board: NSPasteboard = .general) {
        self.store = store
        self.defaults = defaults
        self.board = board
    }

    private var receiving: Bool {
        guard defaults.bool(forKey: Self.enabledKey), store.paths.hasMediaLocation,
              let config = store.systemScreencaptureDefaults else { return false }
        return (config.string(forKey: "target-screenshot") ?? config.string(forKey: "target")) == "clipboard"
    }

    func start() {
        updateObservation()
        defaultsObserver = NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification, object: defaults)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in self?.updateObservation() }
            }
    }

    func stop() {
        defaultsObserver = nil
        starts.removeAll()
        observer.stop()
    }

    private func updateObservation() {
        if defaults.bool(forKey: Self.enabledKey) {
            observer.start()
        } else {
            starts.removeAll()
            observer.stop()
        }
    }

    func begin(_ pid: pid_t) {
        guard receiving else { return }
        starts[pid] = board.changeCount
        // Multiple simultaneous captures have ambiguous pasteboard ownership.
        if starts.count > 1 {
            for key in starts.keys { starts[key] = -1 }
        }
    }

    func finish(_ pid: pid_t, success: Bool) {
        guard let before = starts.removeValue(forKey: pid), success, before >= 0, receiving,
              board.changeCount == before &+ 1,
              let items = board.pasteboardItems, items.count == 1,
              // No files, transient/concealed markers, text, copied images with
              // other representations, or content from an earlier capture.
              items[0].types == [.png], let data = items[0].data(forType: .png),
              Self.isSystemScreenshot(data), board.changeCount == before &+ 1 else { return }
        do {
            try store.saveSystemScreenshotPNG(data)
        } catch {
            // Keep the native image intact. The shelf also shows the storage error.
            let alert = NSAlert()
            alert.messageText = "截图已复制，未保存到磁盘"
            alert.informativeText = error.localizedDescription
            alert.addButton(withTitle: "知道了")
            alert.runModal()
        }
    }

    nonisolated static func isSystemScreenshot(_ data: Data) -> Bool {
        guard data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) == 1, CGImageSourceGetStatus(source) == .statusComplete,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any] else { return false }
        return exif[kCGImagePropertyExifUserComment] as? String == "Screenshot"
    }
}
