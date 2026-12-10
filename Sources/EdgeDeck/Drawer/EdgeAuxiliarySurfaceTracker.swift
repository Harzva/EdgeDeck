import AppKit
import Foundation
import SwiftUI

internal enum EdgeAuxiliarySurfaceEvent: Sendable {
    case entered(CGPoint)
    case exited(CGPoint)
    case changed
}

/// Zero-TCC registry tracking EdgeDeck's own auxiliary surfaces (SwiftUI `.popover`, sheets, overlays)
/// by live `NSWindow` references rather than private window class strings.
@MainActor
internal final class EdgeAuxiliarySurfaceRegistry {
    internal struct SurfaceSnapshot {
        let window: NSWindow
        let frame: CGRect
        let supportsCopyRoundTrip: Bool
        let createdAt: TimeInterval
        let isPointerInside: Bool
    }

    private final class Entry {
        let id: UUID
        weak var surfaceWindow: NSWindow?
        weak var parentWindow: NSWindow?
        var supportsCopyRoundTrip: Bool
        let createdAt: TimeInterval
        var isPointerInside: Bool

        init(
            id: UUID,
            surfaceWindow: NSWindow,
            parentWindow: NSWindow?,
            supportsCopyRoundTrip: Bool,
            createdAt: TimeInterval,
            isPointerInside: Bool
        ) {
            self.id = id
            self.surfaceWindow = surfaceWindow
            self.parentWindow = parentWindow
            self.supportsCopyRoundTrip = supportsCopyRoundTrip
            self.createdAt = createdAt
            self.isPointerInside = isPointerInside
        }
    }

    private final class Listener {
        let token: UUID
        weak var panel: NSWindow?
        let callback: @MainActor (EdgeAuxiliarySurfaceEvent) -> Void

        init(token: UUID, panel: NSWindow, callback: @escaping @MainActor (EdgeAuxiliarySurfaceEvent) -> Void) {
            self.token = token
            self.panel = panel
            self.callback = callback
        }
    }

    static let shared = EdgeAuxiliarySurfaceRegistry()

    private var entries: [UUID: Entry] = [:]
    private var listeners: [UUID: Listener] = [:]

    private init() {}

    @discardableResult
    func registerListener(
        for panel: NSWindow,
        callback: @escaping @MainActor (EdgeAuxiliarySurfaceEvent) -> Void
    ) -> UUID {
        pruneDeadState()
        let token = UUID()
        listeners[token] = Listener(token: token, panel: panel, callback: callback)
        return token
    }

    func unregisterListener(token: UUID?) {
        guard let token else { return }
        listeners.removeValue(forKey: token)
        pruneDeadState()
    }

    func registerSurface(
        id: UUID,
        surfaceWindow: NSWindow,
        supportsCopyRoundTrip: Bool,
        isPointerInside: Bool
    ) {
        pruneDeadState()
        let parent = surfaceWindow.parent ?? surfaceWindow.sheetParent
        if let existing = entries[id] {
            existing.surfaceWindow = surfaceWindow
            if existing.parentWindow == nil {
                existing.parentWindow = parent
            }
            existing.supportsCopyRoundTrip = supportsCopyRoundTrip
            existing.isPointerInside = isPointerInside
        } else {
            entries[id] = Entry(
                id: id,
                surfaceWindow: surfaceWindow,
                parentWindow: parent,
                supportsCopyRoundTrip: supportsCopyRoundTrip,
                createdAt: ProcessInfo.processInfo.systemUptime,
                isPointerInside: isPointerInside
            )
        }
        notifyListeners(for: surfaceWindow, fallbackParent: parent, event: .changed)
    }

    func updatePointerInside(id: UUID, isInside: Bool, cursor: CGPoint) {
        pruneDeadState()
        guard let entry = entries[id] else { return }
        entry.isPointerInside = isInside
        guard let win = entry.surfaceWindow else { return }
        notifyListeners(
            for: win,
            fallbackParent: entry.parentWindow,
            event: isInside ? .entered(cursor) : .exited(cursor)
        )
    }

    func unregisterSurface(id: UUID) {
        guard let removed = entries.removeValue(forKey: id) else {
            pruneDeadState()
            return
        }
        if let win = removed.surfaceWindow {
            notifyListeners(for: win, fallbackParent: removed.parentWindow, event: .changed)
        } else if let parent = removed.parentWindow {
            notifyPanelListeners(panel: parent, event: .changed)
        } else {
            for listener in listeners.values {
                listener.callback(.changed)
            }
        }
        pruneDeadState()
    }

    func activeSurfaces(for panel: NSWindow) -> [SurfaceSnapshot] {
        pruneDeadState()
        var snapshots: [SurfaceSnapshot] = []
        for entry in entries.values {
            guard let win = entry.surfaceWindow,
                  win !== panel,
                  win.isVisible,
                  win.alphaValue > 0.01,
                  !win.ignoresMouseEvents,
                  belongsToPanel(win, cachedParent: entry.parentWindow, panel: panel) else {
                continue
            }
            snapshots.append(
                SurfaceSnapshot(
                    window: win,
                    frame: win.frame,
                    supportsCopyRoundTrip: entry.supportsCopyRoundTrip,
                    createdAt: entry.createdAt,
                    isPointerInside: entry.isPointerInside
                )
            )
        }
        return snapshots
    }

    func isPointerInsideAnyTrackedSurface(for panel: NSWindow) -> Bool {
        activeSurfaces(for: panel).contains(where: \.isPointerInside)
    }

    private func belongsToPanel(_ surfaceWindow: NSWindow, cachedParent: NSWindow?, panel: NSWindow) -> Bool {
        if surfaceWindow.parent === panel || surfaceWindow.sheetParent === panel || cachedParent === panel {
            return true
        }
        if panel.childWindows?.contains(where: { $0 === surfaceWindow }) == true {
            return true
        }
        return false
    }

    private func notifyListeners(for surfaceWindow: NSWindow, fallbackParent: NSWindow?, event: EdgeAuxiliarySurfaceEvent) {
        for listener in listeners.values {
            guard let panel = listener.panel else { continue }
            if belongsToPanel(surfaceWindow, cachedParent: fallbackParent, panel: panel) {
                listener.callback(event)
            }
        }
    }

    private func notifyPanelListeners(panel: NSWindow, event: EdgeAuxiliarySurfaceEvent) {
        for listener in listeners.values where listener.panel === panel {
            listener.callback(event)
        }
    }

    private func pruneDeadState() {
        entries = entries.filter { $0.value.surfaceWindow != nil }
        listeners = listeners.filter { $0.value.panel != nil }
    }
}

@MainActor
private final class EdgeAuxiliaryTrackingNSView: NSView {
    fileprivate let trackerID = UUID()
    var supportsCopyRoundTrip: Bool
    private var trackingAreaRef: NSTrackingArea?

    init(supportsCopyRoundTrip: Bool) {
        self.supportsCopyRoundTrip = supportsCopyRoundTrip
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        let id = trackerID
        Task { @MainActor in
            EdgeAuxiliarySurfaceRegistry.shared.unregisterSurface(id: id)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let win = window else {
            EdgeAuxiliarySurfaceRegistry.shared.unregisterSurface(id: trackerID)
            return
        }
        let isInside = win.isVisible && win.frame.contains(NSEvent.mouseLocation)
        EdgeAuxiliarySurfaceRegistry.shared.registerSurface(
            id: trackerID,
            surfaceWindow: win,
            supportsCopyRoundTrip: supportsCopyRoundTrip,
            isPointerInside: isInside
        )
    }

    override func mouseEntered(with event: NSEvent) {
        EdgeAuxiliarySurfaceRegistry.shared.updatePointerInside(
            id: trackerID,
            isInside: true,
            cursor: NSEvent.mouseLocation
        )
    }

    override func mouseExited(with event: NSEvent) {
        EdgeAuxiliarySurfaceRegistry.shared.updatePointerInside(
            id: trackerID,
            isInside: false,
            cursor: NSEvent.mouseLocation
        )
    }
}

/// Zero-TCC `NSViewRepresentable` wrapper allowing SwiftUI popovers and auxiliary overlays
/// to report exact window geometry, `activeAlways` hover tracking, and copy round-trip capability.
internal struct EdgeAuxiliarySurfaceTracker: NSViewRepresentable {
    var supportsCopyRoundTrip: Bool = false

    func makeNSView(context: Context) -> NSView {
        EdgeAuxiliaryTrackingNSView(supportsCopyRoundTrip: supportsCopyRoundTrip)
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let trackingView = nsView as? EdgeAuxiliaryTrackingNSView else { return }
        trackingView.supportsCopyRoundTrip = supportsCopyRoundTrip
        if let win = trackingView.window {
            EdgeAuxiliarySurfaceRegistry.shared.registerSurface(
                id: trackingView.trackerID,
                surfaceWindow: win,
                supportsCopyRoundTrip: supportsCopyRoundTrip,
                isPointerInside: win.isVisible && win.frame.contains(NSEvent.mouseLocation)
            )
        }
    }
}

internal extension View {
    func edgeTrackAuxiliarySurface(supportsCopyRoundTrip: Bool = false) -> some View {
        background(EdgeAuxiliarySurfaceTracker(supportsCopyRoundTrip: supportsCopyRoundTrip))
    }
}
