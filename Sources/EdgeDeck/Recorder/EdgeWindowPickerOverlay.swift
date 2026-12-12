import AppKit
import CoreGraphics
import SwiftUI

// MARK: - Interactive Screen / Window Highlight Picker Overlay

@MainActor
public final class EdgeWindowPickerOverlayController {
    public static let shared = EdgeWindowPickerOverlayController()

    private var panels: [NSPanel] = []
    private var keyMonitor: Any?
    private var windows: [EdgeRecordableWindow] = []
    private var onSelectHandler: (@MainActor (EdgeRecordingTarget, Bool) -> Void)?
    private var onCancelHandler: (@MainActor () -> Void)?
    private var primaryDesktopHeight: CGFloat = 0

    public private(set) var isPresenting: Bool = false

    public init() {}

    public static func displayID(for screen: NSScreen) -> CGDirectDisplayID {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
    }

    /// Frontmost window (lowest zIndex) containing `point` (CG global, top-left origin).
    public nonisolated static func frontmostWindow(at point: CGPoint, in windows: [EdgeRecordableWindow]) -> EdgeRecordableWindow? {
        windows.filter { $0.frame.contains(point) }.min { $0.zIndex < $1.zIndex }
    }

    nonisolated static func requestsDirectRecording(available: Bool, modifiers: NSEvent.ModifierFlags) -> Bool {
        available && modifiers.contains(.option)
    }

    /// Converts a bottom-left-origin (AppKit) view rect into a display-local top-left-origin rect.
    public nonisolated static func displayLocalRect(fromViewRect rect: CGRect, viewHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: viewHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    public func present(
        windows: [EdgeRecordableWindow],
        onSelect: @escaping @MainActor (EdgeRecordableWindow) -> Void,
        onCancel: @escaping @MainActor () -> Void
    ) {
        present(windows: windows, onSelectTarget: { target in
            if case let .window(win) = target { onSelect(win) }
        }, onCancel: onCancel)
    }

    public func present(
        windows: [EdgeRecordableWindow],
        initialHighlightedWindow: EdgeRecordableWindow? = nil,
        onSelectTarget: @escaping @MainActor (EdgeRecordingTarget) -> Void,
        onCancel: @escaping @MainActor () -> Void
    ) {
        present(windows: windows, initialHighlightedWindow: initialHighlightedWindow,
                offersDirectRecording: false, onPick: { target, _ in onSelectTarget(target) }, onCancel: onCancel)
    }

    func present(
        windows: [EdgeRecordableWindow],
        initialHighlightedWindow: EdgeRecordableWindow? = nil,
        offersDirectRecording: Bool,
        onPick: @escaping @MainActor (EdgeRecordingTarget, Bool) -> Void,
        onCancel: @escaping @MainActor () -> Void
    ) {
        dismiss(notifyCancel: false)

        let onScreenWindows = windows.filter { $0.isOnScreen && $0.frame.width >= 80 && $0.frame.height >= 60 }

        // CGWindow / SCWindow coordinates use primary display top-left origin (Y down).
        let primaryHeight = NSScreen.screens.first(where: { $0.frame.origin == .zero })?.frame.height
            ?? NSScreen.main?.frame.height
            ?? 1080
        self.primaryDesktopHeight = primaryHeight
        self.windows = onScreenWindows
        self.onSelectHandler = onPick
        self.onCancelHandler = onCancel
        self.isPresenting = true

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            if event.keyCode == 53 { // Escape
                Task { @MainActor in
                    self?.dismiss(notifyCancel: true)
                }
                return nil
            }
            return event
        }

        for screen in NSScreen.screens {
            let panel = NSPanel(
                contentRect: screen.frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.level = .screenSaver
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.ignoresMouseEvents = false
            panel.acceptsMouseMovedEvents = true
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            panel.hidesOnDeactivate = false

            let canvas = EdgeWindowPickerCanvasView(frame: NSRect(origin: .zero, size: screen.frame.size))
            canvas.screenFrame = screen.frame
            canvas.primaryDesktopHeight = primaryHeight
            canvas.windows = onScreenWindows
            canvas.displayID = Self.displayID(for: screen)
            canvas.displayName = screen.localizedName
            canvas.initialHighlight = initialHighlightedWindow
            canvas.showBanner = (screen == NSScreen.main || screen == NSScreen.screens.first)
            canvas.offersDirectRecording = offersDirectRecording
            canvas.onSelect = { [weak self] target, direct in
                guard let self else { return }
                let select = self.onSelectHandler
                self.dismiss(notifyCancel: false)
                select?(target, direct)
            }
            canvas.onCancel = { [weak self] in
                self?.dismiss(notifyCancel: true)
            }

            panel.contentView = canvas
            panel.setFrame(screen.frame, display: true)
            panel.orderFrontRegardless()
            panels.append(panel)
        }

        NSCursor.crosshair.push()
    }

    public func dismiss(notifyCancel: Bool = false) {
        if isPresenting {
            NSCursor.pop()
        }
        isPresenting = false
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        for panel in panels {
            panel.orderOut(nil)
        }
        panels.removeAll()
        let cancel = onCancelHandler
        onSelectHandler = nil
        onCancelHandler = nil
        windows = []
        if notifyCancel {
            cancel?()
        }
    }
}

private enum EdgePickerHandle: Int, CaseIterable { case bl, b, br, r, tr, t, tl, l }

private final class EdgeWindowPickerCanvasView: NSView {
    var screenFrame: NSRect = .zero
    var primaryDesktopHeight: CGFloat = 0
    var windows: [EdgeRecordableWindow] = []
    var showBanner: Bool = true
    var offersDirectRecording = false
    var displayID: CGDirectDisplayID = CGMainDisplayID()
    var displayName: String = "Screen"
    var initialHighlight: EdgeRecordableWindow? { didSet { hoveredWindow = initialHighlight } }
    var onSelect: (@MainActor (EdgeRecordingTarget, Bool) -> Void)?
    var onCancel: (@MainActor () -> Void)?

    private enum Interaction {
        case none
        case creating(origin: NSPoint)
        case moving(offset: NSSize)
        case resizing(handle: EdgePickerHandle, original: NSRect)
    }

    private let accent = NSColor(calibratedRed: 0.22, green: 0.74, blue: 0.97, alpha: 1)
    private var trackingArea: NSTrackingArea?
    private var hoveredWindow: EdgeRecordableWindow?
    private var invalidSelection = false
    private var selection: NSRect?
    private var adjusting = false
    private var interaction: Interaction = .none
    private var downPoint: NSPoint = .zero
    private var toolbarButtons: [(title: String, rect: NSRect)] = []

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    // MARK: Geometry

    private func handleRects(for r: NSRect) -> [(EdgePickerHandle, NSRect)] {
        let s: CGFloat = 10
        func box(_ x: CGFloat, _ y: CGFloat) -> NSRect { NSRect(x: x - s / 2, y: y - s / 2, width: s, height: s) }
        return [
            (.bl, box(r.minX, r.minY)), (.b, box(r.midX, r.minY)), (.br, box(r.maxX, r.minY)),
            (.r, box(r.maxX, r.midY)), (.tr, box(r.maxX, r.maxY)), (.t, box(r.midX, r.maxY)),
            (.tl, box(r.minX, r.maxY)), (.l, box(r.minX, r.midY)),
        ]
    }

    private func clampedRect(_ a: NSPoint, _ b: NSPoint) -> NSRect {
        let x0 = min(max(min(a.x, b.x), 0), bounds.width)
        let x1 = min(max(max(a.x, b.x), 0), bounds.width)
        let y0 = min(max(min(a.y, b.y), 0), bounds.height)
        let y1 = min(max(max(a.y, b.y), 0), bounds.height)
        return NSRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    private func localRect(forCGFrame cgFrame: CGRect) -> NSRect {
        let appKitY = primaryDesktopHeight - cgFrame.origin.y - cgFrame.height
        return NSRect(
            x: cgFrame.origin.x - screenFrame.origin.x,
            y: appKitY - screenFrame.origin.y,
            width: cgFrame.width,
            height: cgFrame.height
        )
    }

    // MARK: Events

    override func mouseMoved(with event: NSEvent) {
        guard !adjusting else { return }
        updateHover(screenLocation: NSEvent.mouseLocation)
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        downPoint = p
        invalidSelection = false
        if adjusting, let sel = selection {
            for button in toolbarButtons where button.rect.contains(p) {
                performToolbar(button.title)
                return
            }
            for (handle, rect) in handleRects(for: sel) where rect.insetBy(dx: -4, dy: -4).contains(p) {
                interaction = .resizing(handle: handle, original: sel)
                return
            }
            if sel.contains(p) {
                interaction = .moving(offset: NSSize(width: p.x - sel.minX, height: p.y - sel.minY))
                return
            }
            adjusting = false
            selection = nil
        }
        let click = event.window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
        updateHover(screenLocation: click)
        interaction = .creating(origin: p)
    }

    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        switch interaction {
        case .none:
            break
        case let .creating(origin):
            if hypot(p.x - origin.x, p.y - origin.y) >= 6 || selection != nil {
                selection = clampedRect(origin, p)
            }
        case let .moving(offset):
            guard var sel = selection else { break }
            sel.origin.x = min(max(p.x - offset.width, 0), bounds.width - sel.width)
            sel.origin.y = min(max(p.y - offset.height, 0), bounds.height - sel.height)
            selection = sel
        case let .resizing(handle, original):
            var minX = original.minX, maxX = original.maxX, minY = original.minY, maxY = original.maxY
            switch handle {
            case .l, .tl, .bl: minX = p.x
            case .r, .tr, .br: maxX = p.x
            default: break
            }
            switch handle {
            case .b, .bl, .br: minY = p.y
            case .t, .tl, .tr: maxY = p.y
            default: break
            }
            selection = clampedRect(NSPoint(x: minX, y: minY), NSPoint(x: maxX, y: maxY))
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        defer { interaction = .none; needsDisplay = true }
        switch interaction {
        case let .creating(origin):
            if hypot(p.x - origin.x, p.y - origin.y) < 6 {
                selection = nil
                if let hoveredWindow {
                    let direct = EdgeWindowPickerOverlayController.requestsDirectRecording(
                        available: offersDirectRecording, modifiers: event.modifierFlags
                    )
                    onSelect?(.window(hoveredWindow), direct)
                } else {
                    onCancel?()
                }
            } else if let sel = selection, sel.width >= 16, sel.height >= 16 {
                adjusting = true
            } else {
                selection = nil
                invalidSelection = true
            }
        case .moving, .resizing:
            if let sel = selection, sel.width < 16 || sel.height < 16 {
                selection = NSRect(x: sel.minX, y: sel.minY, width: max(sel.width, 16), height: max(sel.height, 16))
            }
        case .none:
            break
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        onCancel?()
    }

    private func performToolbar(_ title: String) {
        switch title {
        case "开始录制":
            guard let sel = selection else { return }
            let crop = EdgeWindowPickerOverlayController.displayLocalRect(fromViewRect: sel, viewHeight: bounds.height)
            onSelect?(.display(displayID: displayID, name: displayName, cropRect: crop), false)
        case "重选":
            selection = nil
            adjusting = false
            needsDisplay = true
        default:
            onCancel?()
        }
    }

    private func updateHover(screenLocation: NSPoint) {
        let cgPoint = CGPoint(x: screenLocation.x, y: primaryDesktopHeight - screenLocation.y)
        let match = EdgeWindowPickerOverlayController.frontmostWindow(at: cgPoint, in: windows)
        if match?.windowID != hoveredWindow?.windowID {
            hoveredWindow = match
            needsDisplay = true
        }
    }

    // MARK: Drawing

    private func drawScrim(hole: NSRect?) {
        let path = NSBezierPath(rect: bounds)
        if let hole { path.appendRect(hole) }
        path.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.34).setFill()
        path.fill()
    }

    private func drawPill(_ text: String, at y: CGFloat) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12.5, weight: .semibold),
            .foregroundColor: NSColor.white,
        ]
        let textSize = (text as NSString).size(withAttributes: attrs)
        let w = min(bounds.width - 48, textSize.width + 32)
        let rect = NSRect(x: (bounds.width - w) / 2, y: y, width: w, height: 34)
        let path = NSBezierPath(roundedRect: rect, xRadius: 17, yRadius: 17)
        NSColor(calibratedWhite: 0.05, alpha: 0.88).setFill()
        path.fill()
        NSColor.white.withAlphaComponent(0.18).setStroke()
        path.lineWidth = 1
        path.stroke()
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byTruncatingTail
        (text as NSString).draw(
            in: rect.insetBy(dx: 16, dy: (rect.height - textSize.height) / 2),
            withAttributes: attrs.merging([.paragraphStyle: style]) { _, new in new }
        )
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        toolbarButtons = []

        if let sel = selection, sel.width > 0, sel.height > 0 {
            drawScrim(hole: sel)
            accent.setStroke()
            let border = NSBezierPath(rect: sel)
            border.lineWidth = 2
            border.stroke()

            if adjusting {
                for (_, r) in handleRects(for: sel) {
                    let h = NSBezierPath(roundedRect: r, xRadius: 2, yRadius: 2)
                    NSColor.white.setFill()
                    h.fill()
                    accent.setStroke()
                    h.lineWidth = 1.5
                    h.stroke()
                }
            }

            let badge = "\(Int(sel.width.rounded())) × \(Int(sel.height.rounded()))"
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold),
                .foregroundColor: NSColor.white,
            ]
            let sz = (badge as NSString).size(withAttributes: attrs)
            let badgeRect = NSRect(x: sel.minX, y: min(sel.maxY + 6, bounds.height - 24), width: sz.width + 16, height: 22)
            NSColor(calibratedWhite: 0.05, alpha: 0.9).setFill()
            NSBezierPath(roundedRect: badgeRect, xRadius: 6, yRadius: 6).fill()
            (badge as NSString).draw(at: NSPoint(x: badgeRect.minX + 8, y: badgeRect.minY + 4), withAttributes: attrs)

            if adjusting { drawToolbar(below: sel) }
            return
        }

        if let hoveredWindow {
            let target = localRect(forCGFrame: hoveredWindow.frame)
            drawScrim(hole: target.intersection(bounds))
            if target.intersects(bounds) {
                let path = NSBezierPath(roundedRect: target.insetBy(dx: 1.5, dy: 1.5), xRadius: 10, yRadius: 10)
                accent.withAlphaComponent(0.14).setFill()
                path.fill()
                path.lineWidth = 2.5
                accent.withAlphaComponent(0.96).setStroke()
                path.stroke()
            }
        } else {
            drawScrim(hole: nil)
        }

        if showBanner || invalidSelection {
            let text: String
            if invalidSelection {
                text = "选区太小，请单击录制窗口，或框选至少 16 × 16 点的区域"
            } else if let hoveredWindow {
                let click = offersDirectRecording && EdgePlaybackAutoStarter.shouldArmPreRoll(for: hoveredWindow)
                    ? "单击从头录制  ·  ⌥ 单击直接录制" : "单击录制窗口"
                text = "\(click)  ·  拖拽框选  ·  Esc 取消  ·  \(hoveredWindow.appName) · \(hoveredWindow.displayTitle) (\(hoveredWindow.formattedDimensions))"
            } else {
                text = "单击点选窗口，或拖拽框选任意区域录屏  ·  Esc 或右键取消"
            }
            drawPill(text, at: bounds.height - 74)
        }
    }

    private func drawToolbar(below sel: NSRect) {
        let titles = ["开始录制", "重选", "取消"]
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12.5, weight: .semibold),
            .foregroundColor: NSColor.white,
        ]
        let widths = titles.map { ($0 as NSString).size(withAttributes: attrs).width + 28 }
        let total = widths.reduce(0, +) + CGFloat(titles.count + 1) * 6
        var bar = NSRect(x: sel.maxX - total, y: sel.minY - 52, width: total, height: 42)
        if bar.minY < 8 { bar.origin.y = min(sel.maxY + 34, bounds.height - 50) }
        bar.origin.x = min(max(bar.minX, 8), bounds.width - total - 8)
        NSColor(calibratedWhite: 0.07, alpha: 0.94).setFill()
        let bg = NSBezierPath(roundedRect: bar, xRadius: 12, yRadius: 12)
        bg.fill()
        NSColor.white.withAlphaComponent(0.16).setStroke()
        bg.lineWidth = 1
        bg.stroke()
        var x = bar.minX + 6
        for (i, title) in titles.enumerated() {
            let r = NSRect(x: x, y: bar.minY + 6, width: widths[i], height: 30)
            if i == 0 {
                accent.setFill()
                NSBezierPath(roundedRect: r, xRadius: 8, yRadius: 8).fill()
            }
            let a: [NSAttributedString.Key: Any] = [
                .font: attrs[.font]!,
                .foregroundColor: i == 0 ? NSColor.black : NSColor.white,
            ]
            let ts = (title as NSString).size(withAttributes: a)
            (title as NSString).draw(at: NSPoint(x: r.minX + (r.width - ts.width) / 2, y: r.minY + (r.height - ts.height) / 2), withAttributes: a)
            toolbarButtons.append((title, r))
            x += widths[i] + 6
        }
    }
}
