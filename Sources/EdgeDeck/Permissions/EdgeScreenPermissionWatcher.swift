import SwiftUI

/// The drawer is nonactivating. Observe its actual visibility while waiting for the system grant.
struct EdgeScreenPermissionWatcher: NSViewRepresentable {
    let onGranted: @MainActor () -> Void

    func makeNSView(context: Context) -> WatchView { WatchView() }
    func updateNSView(_ view: WatchView, context: Context) { view.onGranted = onGranted }
    static func dismantleNSView(_ view: WatchView, coordinator: ()) { view.stop() }

    @MainActor
    final class WatchView: NSView {
        var onGranted: (@MainActor () -> Void)?
        private var task: Task<Void, Never>?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard let window else { return }
            NotificationCenter.default.addObserver(self, selector: #selector(updateVisibility),
                                                   name: NSWindow.didChangeOcclusionStateNotification, object: window)
            updateVisibility()
        }

        @objc private func updateVisibility() {
            task?.cancel()
            task = nil
            guard window?.occlusionState.contains(.visible) == true else { return }
            task = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    if EdgeScreenRecorderEngine.hasScreenRecordingPermission(), let action = self?.onGranted {
                        action()
                        return
                    }
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                }
            }
        }

        func stop() {
            task?.cancel()
            task = nil
            NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        }
    }
}
