import AppKit
import Combine
import Foundation

/// Pure state machine managing hover-dwell timing without any polling timers.
public struct EdgeDwellStateMachine: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        case none
        case scheduleDwell(generation: UInt64, delayMs: Int)
        case cancelDwell
        case fire
    }

    public private(set) var isPointerInside: Bool = false
    public private(set) var isPaused: Bool
    public private(set) var generation: UInt64 = 0

    public init(isPaused: Bool = false) {
        self.isPaused = isPaused
    }

    public mutating func pointerEntered(delayMs: Int) -> Action {
        isPointerInside = true
        guard !isPaused else { return .none }
        generation &+= 1
        let clampedDelay = min(max(delayMs, EdgeDeckPreferences.dwellRange.lowerBound), EdgeDeckPreferences.dwellRange.upperBound)
        return .scheduleDwell(generation: generation, delayMs: clampedDelay)
    }

    public mutating func pointerExited() -> Action {
        isPointerInside = false
        generation &+= 1
        return .cancelDwell
    }

    public mutating func setPaused(_ paused: Bool) -> Action {
        guard isPaused != paused else { return .none }
        isPaused = paused
        if paused {
            generation &+= 1
            return .cancelDwell
        }
        return .none
    }

    public mutating func dwellCompleted(generation completedGeneration: UInt64) -> Action {
        guard !isPaused, isPointerInside, completedGeneration == generation else {
            return .none
        }
        generation &+= 1
        return .fire
    }
}

/// Deterministic extractor for URLs, file URLs, and text strings dragged onto EdgeDeck screen edges.
public enum EdgePasteboardDropExtractor {
    public static var supportedTypes: [NSPasteboard.PasteboardType] {
        [.URL, .fileURL, .string]
    }

    @MainActor
    public static func canAccept(_ pasteboard: NSPasteboard) -> Bool {
        pasteboard.availableType(from: supportedTypes) != nil
    }

    @MainActor
    public static func extract(from pasteboard: NSPasteboard) -> (urls: [URL], strings: [String]) {
        var urls: [URL] = []
        var seenURLs: Set<String> = []
        var strings: [String] = []
        var seenStrings: Set<String> = []

        func appendURL(_ url: URL) {
            let key = url.isFileURL ? url.standardizedFileURL.path : url.absoluteString
            if seenURLs.insert(key).inserted {
                urls.append(url)
            }
        }

        func appendString(_ raw: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            if seenStrings.insert(trimmed).inserted {
                strings.append(trimmed)
            }
        }

        if let readURLs = pasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL] {
            for url in readURLs {
                appendURL(url)
            }
        }

        for item in pasteboard.pasteboardItems ?? [] {
            if let rawFile = item.string(forType: .fileURL),
               let fileURL = URL(string: rawFile)?.standardizedFileURL,
               fileURL.isFileURL {
                appendURL(fileURL)
            }
            if let rawURL = item.string(forType: .URL),
               let parsed = URL(string: rawURL.trimmingCharacters(in: .whitespacesAndNewlines)) {
                appendURL(parsed)
            }
            if let rawText = item.string(forType: .string) {
                appendString(rawText)
            }
        }

        if let readStrings = pasteboard.readObjects(forClasses: [NSString.self], options: nil) as? [String] {
            for text in readStrings {
                appendString(text)
            }
        }

        return (urls, strings)
    }
}

/// Adaptive per-side or legacy 3-edge (`left`, `right`, `top`) transparent hover & drag-to-pin sensor
/// with zero polling timers.
@MainActor
public final class EdgeHoverSensor {
    public let fixedSide: EdgeDockSide?

    public var onDragHoverEdge: (@MainActor (EdgeDockSide) -> Void)? {
        didSet { updateVisibility() }
    }

    public var onDragExitEdge: (@MainActor (EdgeDockSide) -> Void)?

    public var onDropURLsOrStrings: (@MainActor (EdgeDockSide, [URL], [String]) -> Bool)? {
        didSet { updateVisibility() }
    }

    public var onHoverPointerMoved: (@MainActor (EdgeDockSide, CGPoint, Bool) -> Void)?

    public var activeSide: EdgeDockSide {
        fixedSide ?? preferences?.dockSide ?? .right
    }

    private var panel: NSPanel?
    private var trackingView: EdgeSensorTrackingView?
    private var stateMachine = EdgeDwellStateMachine()
    private var dwellTask: Task<Void, Never>?
    private var preferences: EdgeDeckPreferences?
    private var onTrigger: (@MainActor () -> Void)?
    private var cancellables: Set<AnyCancellable> = []
    private var screenObserver: NSObjectProtocol?

    public init(side: EdgeDockSide? = nil) {
        self.fixedSide = side
    }

    public func start(
        preferences: EdgeDeckPreferences,
        onTrigger: @escaping @MainActor () -> Void,
        onDragHoverEdge: (@MainActor (EdgeDockSide) -> Void)? = nil,
        onDropURLsOrStrings: (@MainActor (EdgeDockSide, [URL], [String]) -> Bool)? = nil,
        onHoverPointerMoved: (@MainActor (EdgeDockSide, CGPoint, Bool) -> Void)? = nil
    ) {
        let resolvedDragHover = onDragHoverEdge ?? self.onDragHoverEdge
        let resolvedDragExit = self.onDragExitEdge
        let resolvedDrop = onDropURLsOrStrings ?? self.onDropURLsOrStrings
        let resolvedHoverPointerMoved = onHoverPointerMoved ?? self.onHoverPointerMoved

        stop()

        self.preferences = preferences
        self.onTrigger = onTrigger
        self.onDragHoverEdge = resolvedDragHover
        self.onDragExitEdge = resolvedDragExit
        self.onDropURLsOrStrings = resolvedDrop
        self.onHoverPointerMoved = resolvedHoverPointerMoved
        self.stateMachine = EdgeDwellStateMachine(isPaused: false)

        ensurePanel()
        updateGeometry()

        preferences.$dockSide
            .sink { [weak self] _ in self?.updateGeometry() }
            .store(in: &cancellables)

        preferences.$edgeTriggerEnabled
            .sink { [weak self] _ in self?.updateGeometry() }
            .store(in: &cancellables)

        preferences.$sideConfigs
            .sink { [weak self] _ in self?.updateGeometry() }
            .store(in: &cancellables)

        preferences.$ambientEdgeIndicator
            .sink { [weak self] _ in self?.updateGeometry() }
            .store(in: &cancellables)

        preferences.$venomEdgeEnabled
            .sink { [weak self] _ in self?.updateGeometry() }
            .store(in: &cancellables)

        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.updateGeometry()
            }
        }
    }

    public func stop() {
        cancelDwellTask()
        cancellables.removeAll()
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }
        panel?.orderOut(nil)
        panel = nil
        trackingView = nil
        preferences = nil
        onTrigger = nil
        stateMachine = EdgeDwellStateMachine()
    }

    public func setPaused(_ paused: Bool) {
        let action = stateMachine.setPaused(paused)
        if action == .cancelDwell {
            cancelDwellTask()
        }
        updateVisibility()
    }

    public func updateGeometry() {
        guard let preferences else { return }
        guard let screen = targetScreen() else {
            panel?.orderOut(nil)
            return
        }

        ensurePanel()
        let side = activeSide
        let showAmbient = preferences.ambientEdgeIndicator && isHoverTriggerEnabled
        let thickness: CGFloat = (preferences.venomEdgeEnabled && isHoverTriggerEnabled)
            ? 5
            : ((showAmbient || acceptsEdgeDrag) ? 4 : 3)
        let frame = EdgePanelGeometry.sensorFrame(
            for: side,
            visibleFrame: screen.visibleFrame,
            thickness: thickness
        )
        panel?.setFrame(frame, display: true)
        trackingView?.configure(
            side: side,
            showAmbientIndicator: showAmbient
        )
        updateVisibility()
    }

    /// Registered drag types on the sensor strip (for testing and diagnostics).
    public var registeredDraggedTypes: [NSPasteboard.PasteboardType] {
        trackingView?.registeredDraggedTypes ?? EdgePasteboardDropExtractor.supportedTypes
    }

    private var isSideEnabled: Bool {
        guard let preferences else { return false }
        if let fixedSide {
            return preferences.config(for: fixedSide).enabled
        }
        return true
    }

    private var isHoverTriggerEnabled: Bool {
        guard let preferences else { return false }
        if let fixedSide {
            let cfg = preferences.config(for: fixedSide)
            return cfg.enabled && cfg.edgeTriggerEnabled
        }
        return preferences.edgeTriggerEnabled
    }

    private var acceptsEdgeDrag: Bool {
        onDragHoverEdge != nil || onDropURLsOrStrings != nil
    }

    private func updateVisibility() {
        guard let panel else { return }
        if isSideEnabled && !stateMachine.isPaused && (isHoverTriggerEnabled || acceptsEdgeDrag) {
            panel.orderFrontRegardless()
        } else {
            cancelDwellTask()
            if stateMachine.isPointerInside {
                _ = stateMachine.pointerExited()
                onHoverPointerMoved?(activeSide, NSEvent.mouseLocation, false)
            }
            panel.orderOut(nil)
        }
    }

    private func ensurePanel() {
        guard panel == nil else { return }
        let sensorPanel = NSPanel(
            contentRect: CGRect(x: 0, y: 0, width: 4, height: 120),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        sensorPanel.level = .statusBar
        sensorPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        sensorPanel.isOpaque = false
        sensorPanel.backgroundColor = .clear
        sensorPanel.hasShadow = false
        sensorPanel.hidesOnDeactivate = false
        sensorPanel.ignoresMouseEvents = false

        let view = EdgeSensorTrackingView(
            onEnter: { [weak self] point in self?.handlePointerEntered(at: point) },
            onMoved: { [weak self] point in self?.handlePointerMoved(at: point) },
            onExit: { [weak self] point in self?.handlePointerExited(at: point) },
            onDragHover: { [weak self] in self?.handleDragHoverEntered() },
            onDragExit: { [weak self] in self?.handleDragHoverExited() },
            onDropPayload: { [weak self] urls, strings in
                self?.handleDropPayload(urls: urls, strings: strings) ?? false
            }
        )
        sensorPanel.contentView = view
        self.panel = sensorPanel
        self.trackingView = view
    }

    private func handlePointerEntered(at screenPoint: CGPoint) {
        guard let preferences, isHoverTriggerEnabled else { return }
        onHoverPointerMoved?(activeSide, screenPoint, true)
        switch stateMachine.pointerEntered(delayMs: preferences.edgeTriggerDwellMs) {
        case let .scheduleDwell(generation, delayMs):
            cancelDwellTask()
            dwellTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(delayMs))
                guard !Task.isCancelled, let self else { return }
                if self.stateMachine.dwellCompleted(generation: generation) == .fire {
                    self.onTrigger?()
                }
            }
        case .cancelDwell:
            cancelDwellTask()
        case .none, .fire:
            break
        }
    }

    private func handlePointerMoved(at screenPoint: CGPoint) {
        guard isHoverTriggerEnabled, !stateMachine.isPaused else { return }
        onHoverPointerMoved?(activeSide, screenPoint, true)
    }

    private func handlePointerExited(at screenPoint: CGPoint) {
        onHoverPointerMoved?(activeSide, screenPoint, false)
        if stateMachine.pointerExited() == .cancelDwell {
            cancelDwellTask()
        }
    }

    private func handleDragHoverEntered() {
        guard isSideEnabled else { return }
        cancelDwellTask()
        onDragHoverEdge?(activeSide)
    }

    private func handleDragHoverExited() {
        onDragExitEdge?(activeSide)
    }

    private func handleDropPayload(urls: [URL], strings: [String]) -> Bool {
        guard isSideEnabled else { return false }
        return onDropURLsOrStrings?(activeSide, urls, strings) ?? false
    }

    private func cancelDwellTask() {
        dwellTask?.cancel()
        dwellTask = nil
    }

    private func targetScreen() -> NSScreen? {
        let mouseLocation = NSEvent.mouseLocation
        if let containing = NSScreen.screens.first(where: { $0.frame.contains(mouseLocation) }) {
            return containing
        }
        return NSScreen.main ?? NSScreen.screens.first
    }
}

/// Transparent view tracking edge hover entry/exit via `NSTrackingArea`, accepting edge drag-to-pin drops
/// via `NSDraggingDestination`, and drawing an optional subtle edge pill.
@MainActor
private final class EdgeSensorTrackingView: NSView {
    private let onEnter: @MainActor (CGPoint) -> Void
    private let onMoved: @MainActor (CGPoint) -> Void
    private let onExit: @MainActor (CGPoint) -> Void
    private let onDragHover: @MainActor () -> Void
    private let onDragExit: @MainActor () -> Void
    private let onDropPayload: @MainActor ([URL], [String]) -> Bool

    private var trackingAreaRef: NSTrackingArea?
    private var side: EdgeDockSide = .right
    private var showAmbientIndicator: Bool = true
    private var isHovered: Bool = false
    private var isDragHovered: Bool = false

    init(
        onEnter: @escaping @MainActor (CGPoint) -> Void,
        onMoved: @escaping @MainActor (CGPoint) -> Void,
        onExit: @escaping @MainActor (CGPoint) -> Void,
        onDragHover: @escaping @MainActor () -> Void,
        onDragExit: @escaping @MainActor () -> Void,
        onDropPayload: @escaping @MainActor ([URL], [String]) -> Bool
    ) {
        self.onEnter = onEnter
        self.onMoved = onMoved
        self.onExit = onExit
        self.onDragHover = onDragHover
        self.onDragExit = onDragExit
        self.onDropPayload = onDropPayload
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        registerForDraggedTypes(EdgePasteboardDropExtractor.supportedTypes)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(side: EdgeDockSide, showAmbientIndicator: Bool) {
        self.side = side
        self.showAmbientIndicator = showAmbientIndicator
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
        onEnter(NSEvent.mouseLocation)
    }

    override func mouseMoved(with event: NSEvent) {
        guard isHovered else { return }
        onMoved(NSEvent.mouseLocation)
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
        onExit(NSEvent.mouseLocation)
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard EdgePasteboardDropExtractor.canAccept(sender.draggingPasteboard) else {
            return []
        }
        isDragHovered = true
        needsDisplay = true
        onDragHover()
        return .copy
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        EdgePasteboardDropExtractor.canAccept(sender.draggingPasteboard) ? .copy : []
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        isDragHovered = false
        needsDisplay = true
        onDragExit()
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        EdgePasteboardDropExtractor.canAccept(sender.draggingPasteboard)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        isDragHovered = false
        needsDisplay = true
        let payload = EdgePasteboardDropExtractor.extract(from: sender.draggingPasteboard)
        guard !payload.urls.isEmpty || !payload.strings.isEmpty else {
            return false
        }
        return onDropPayload(payload.urls, payload.strings)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.clear.setFill()
        dirtyRect.fill()

        guard showAmbientIndicator || isDragHovered else { return }

        let active = isHovered || isDragHovered
        let thickness: CGFloat = isDragHovered ? 3 : 2
        let pillRect: NSRect
        switch side {
        case .left:
            let pillHeight = min(isDragHovered ? 96 : 68, max(28, bounds.height * 0.12))
            pillRect = NSRect(x: 1, y: bounds.midY - pillHeight / 2, width: thickness, height: pillHeight)
        case .right:
            let pillHeight = min(isDragHovered ? 96 : 68, max(28, bounds.height * 0.12))
            pillRect = NSRect(x: max(0, bounds.maxX - thickness - 1), y: bounds.midY - pillHeight / 2, width: thickness, height: pillHeight)
        case .top:
            let pillWidth = min(isDragHovered ? 104 : 76, max(32, bounds.width * 0.10))
            pillRect = NSRect(x: bounds.midX - pillWidth / 2, y: max(0, bounds.maxY - thickness - 1), width: pillWidth, height: thickness)
        }

        let alpha: CGFloat = isDragHovered ? 0.92 : (isHovered ? 0.75 : 0.32)
        let color = active ? NSColor.controlAccentColor.withAlphaComponent(alpha) : NSColor.labelColor.withAlphaComponent(alpha)
        color.setFill()
        NSBezierPath(roundedRect: pillRect, xRadius: thickness / 2, yRadius: thickness / 2).fill()
    }
}
