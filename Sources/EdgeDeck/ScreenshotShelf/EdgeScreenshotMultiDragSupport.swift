import AppKit
import EdgeDeckCore
import SwiftUI

// MARK: - Shared Internal & Outbound Drag States

/// Broadcasts active outbound drags originating from EdgeDeck cards (Staging Shelf or permanent 工作台/文件)
/// so the window-level `DropCoordinatorView` never pops an inbound drop overlay over our own drag source.
@MainActor
public final class EdgeOutboundDragState: ObservableObject {
    public static let shared = EdgeOutboundDragState()

    @Published public private(set) var isDragging: Bool = false
    public private(set) var dragStartedAt: TimeInterval = 0
    private var buttonReleasedAt: TimeInterval? = nil
    private var activeTokens: Set<UUID> = []

    public init() {}

    @discardableResult
    public func beginDrag() -> UUID {
        let token = UUID()
        activeTokens.insert(token)
        buttonReleasedAt = nil
        if !isDragging {
            dragStartedAt = ProcessInfo.processInfo.systemUptime
            isDragging = true
        }
        return token
    }

    public func endDrag(token: UUID) {
        activeTokens.remove(token)
        if activeTokens.isEmpty {
            buttonReleasedAt = nil
            if isDragging {
                isDragging = false
                dragStartedAt = 0
            }
        }
    }

    public func clearIfStale(
        now: TimeInterval = ProcessInfo.processInfo.systemUptime,
        maxIdleAfterRelease: TimeInterval = 0.45,
        pressedMouseButtons: Int = NSEvent.pressedMouseButtons
    ) {
        guard isDragging else {
            buttonReleasedAt = nil
            return
        }
        if pressedMouseButtons != 0 {
            buttonReleasedAt = nil
            return
        }
        guard let releasedAt = buttonReleasedAt else {
            buttonReleasedAt = now
            return
        }
        if (now - releasedAt) > maxIdleAfterRelease {
            reset()
        }
    }

    public func reset() {
        activeTokens.removeAll()
        buttonReleasedAt = nil
        if isDragging {
            isDragging = false
        }
        dragStartedAt = 0
    }
}

/// Broadcasts active internal screenshot drag sessions so the left-edge Tag Intent Rail
/// and card reorder drop targets stay synchronized without reflowing the grid.
@MainActor
public final class EdgeScreenshotInternalDragState: ObservableObject {
    public static let shared = EdgeScreenshotInternalDragState()

    @Published public private(set) var isDragging: Bool = false
    @Published public private(set) var draggedItems: [EdgeScreenshotItem] = []
    @Published public private(set) var hoveredReorderTargetID: String? = nil

    public private(set) var dragStartedAt: TimeInterval = 0
    private var buttonReleasedAt: TimeInterval? = nil
    private var activeSessionID: UUID?

    public init() {}

    @discardableResult
    public func beginDrag(items: [EdgeScreenshotItem]) -> UUID {
        let token = UUID()
        activeSessionID = token
        draggedItems = items
        hoveredReorderTargetID = nil
        buttonReleasedAt = nil
        dragStartedAt = items.isEmpty ? 0 : ProcessInfo.processInfo.systemUptime
        isDragging = !items.isEmpty
        return token
    }

    public func isDraggingItem(id: String) -> Bool {
        isDragging && draggedItems.contains(where: { $0.id == id })
    }

    public func setHoveredReorderTarget(_ id: String?) {
        if hoveredReorderTargetID != id {
            hoveredReorderTargetID = id
        }
    }

    public func clearIfStale(
        now: TimeInterval = ProcessInfo.processInfo.systemUptime,
        maxIdleAfterRelease: TimeInterval = 0.45,
        pressedMouseButtons: Int = NSEvent.pressedMouseButtons
    ) {
        guard isDragging else {
            buttonReleasedAt = nil
            return
        }
        if pressedMouseButtons != 0 {
            buttonReleasedAt = nil
            return
        }
        guard let releasedAt = buttonReleasedAt else {
            buttonReleasedAt = now
            return
        }
        if (now - releasedAt) > maxIdleAfterRelease {
            endDrag()
        }
    }

    public func endDrag(sessionID: UUID? = nil) {
        if let sessionID, let activeSessionID, sessionID != activeSessionID {
            return
        }
        activeSessionID = nil
        buttonReleasedAt = nil
        isDragging = false
        draggedItems = []
        hoveredReorderTargetID = nil
        dragStartedAt = 0
    }
}

// MARK: - Universal Native AppKit Outbound Drag Source (Staging Shelf + Permanent 工作台/文件)

public struct EdgeUniversalDragPayload {
    public let writers: [NSPasteboardWriting]
    public let previewImage: NSImage?
    public let previewTitle: String
    public let itemCount: Int
    public let stagingStore: EdgeStagingShelfStore?
    public let stagedItemIDs: [UUID]

    public init(
        writers: [NSPasteboardWriting],
        previewImage: NSImage? = nil,
        previewTitle: String,
        itemCount: Int? = nil,
        stagingStore: EdgeStagingShelfStore? = nil,
        stagedItemIDs: [UUID] = []
    ) {
        self.writers = writers
        self.previewImage = previewImage
        self.previewTitle = previewTitle
        self.itemCount = itemCount ?? writers.count
        self.stagingStore = stagingStore
        self.stagedItemIDs = stagedItemIDs
    }

    /// Convenience builder for single or multi-select Staging Shelf items.
    /// Writes PURE `[NSURL]` (`public.file-url`) by default for on-disk items (including `.html`),
    /// attaching `public.html` / `public.utf8-plain-text` only when `optionKeyPressed == true` or for `.textSnippet`.
    @MainActor
    public static func forStagingItems(
        _ items: [EdgeStagingItem],
        stagingStore: EdgeStagingShelfStore,
        previewThumbnail: NSImage? = nil,
        optionKeyPressed: Bool
    ) -> EdgeUniversalDragPayload? {
        let readyItems = items.filter(\.isReady)
        guard !readyItems.isEmpty else { return nil }
        let writers = EdgeOutboundDragPayloadBuilder.pasteboardWriters(
            for: readyItems,
            optionKeyPressed: optionKeyPressed
        )
        guard !writers.isEmpty else { return nil }
        let lead = readyItems[0]
        let preview = previewThumbnail ?? {
            if lead.isImage {
                return stagingStore.loadThumbnail(for: lead) ?? NSWorkspace.shared.icon(forFile: lead.fileURL.path)
            }
            return NSWorkspace.shared.icon(forFile: lead.fileURL.path)
        }()
        return EdgeUniversalDragPayload(
            writers: writers,
            previewImage: preview,
            previewTitle: lead.filename,
            itemCount: readyItems.count,
            stagingStore: stagingStore,
            stagedItemIDs: readyItems.map(\.id)
        )
    }

    /// Convenience builder for permanent 工作台 / 文件 (`EdgePinnedItem`) cards.
    /// Writes PURE `[NSURL]` (`public.file-url`) by default for on-disk files (including `.localHTML`),
    /// attaching `public.html` / `public.utf8-plain-text` only when `optionKeyPressed == true` or for `.textSnippet`.
    @MainActor
    public static func forPinnedItems(
        _ items: [EdgePinnedItem],
        previewIcon: NSImage? = nil,
        optionKeyPressed: Bool
    ) -> EdgeUniversalDragPayload? {
        guard !items.isEmpty else { return nil }
        let writers = EdgeOutboundDragPayloadBuilder.pasteboardWriters(
            for: items,
            optionKeyPressed: optionKeyPressed
        )
        guard !writers.isEmpty else { return nil }
        let lead = items[0]
        let preview = previewIcon ?? {
            if let fileURL = EdgeOutboundDragPayloadBuilder.resolvePinnedFileURL(for: lead) {
                return EdgePinnedIconCache.shared.fileIcon(forPath: fileURL.path)
            }
            return NSImage(systemSymbolName: lead.kind.defaultSymbolName, accessibilityDescription: lead.title)
        }()
        return EdgeUniversalDragPayload(
            writers: writers,
            previewImage: preview,
            previewTitle: lead.title,
            itemCount: items.count,
            stagingStore: nil,
            stagedItemIDs: []
        )
    }
}

/// SwiftUI wrapper around AppKit `DragSourceView` (`NSDraggingSource`) supporting single and multi-select
/// `[NSDraggingItem]` on both Staging Shelf cards and permanent 工作台/文件 cards.
public struct EdgeUniversalDragSurface: NSViewRepresentable {
    public let accentColor: NSColor
    public var excludedTopLeftSize: CGSize = .zero
    public var excludedTopRightSize: CGSize = .zero
    public var excludedTrailingWidth: CGFloat = 0
    public var tooltipText: String? = nil
    public let resolvePayload: @MainActor (_ optionKeyPressed: Bool) -> EdgeUniversalDragPayload?
    public let onTap: @MainActor (NSEvent.ModifierFlags) -> Void

    public init(
        accentColor: NSColor,
        excludedTopLeftSize: CGSize = .zero,
        excludedTopRightSize: CGSize = .zero,
        excludedTrailingWidth: CGFloat = 0,
        tooltipText: String? = nil,
        resolvePayload: @escaping @MainActor (_ optionKeyPressed: Bool) -> EdgeUniversalDragPayload?,
        onTap: @escaping @MainActor (NSEvent.ModifierFlags) -> Void
    ) {
        self.accentColor = accentColor
        self.excludedTopLeftSize = excludedTopLeftSize
        self.excludedTopRightSize = excludedTopRightSize
        self.excludedTrailingWidth = excludedTrailingWidth
        self.tooltipText = tooltipText
        self.resolvePayload = resolvePayload
        self.onTap = onTap
    }

    public func makeNSView(context: Context) -> DragSourceView {
        let view = DragSourceView()
        updateNSView(view, context: context)
        return view
    }

    public func updateNSView(_ nsView: DragSourceView, context: Context) {
        nsView.accentColor = accentColor
        nsView.excludedTopLeftSize = excludedTopLeftSize
        nsView.excludedTopRightSize = excludedTopRightSize
        nsView.excludedTrailingWidth = excludedTrailingWidth
        nsView.toolTip = tooltipText
        nsView.resolvePayload = resolvePayload
        nsView.onTap = onTap
    }
}

/// AppKit `NSDraggingSource` wrapper supporting single and multi-select `[NSDraggingItem]`,
/// click-vs-drag threshold disambiguation, clean scroll/right-click pass-through, and
/// `EdgeStagingShelfStore` `activeDragRefCount` lock acquisition/release.
@MainActor
public final class DragSourceView: NSView, NSDraggingSource {
    public var accentColor: NSColor = NSColor(srgbRed: 0.31, green: 0.42, blue: 1.0, alpha: 1.0)
    public var excludedTopLeftSize: CGSize = .zero
    public var excludedTopRightSize: CGSize = .zero
    public var excludedTrailingWidth: CGFloat = 0
    public var resolvePayload: (@MainActor (_ optionKeyPressed: Bool) -> EdgeUniversalDragPayload?)?
    public var onTap: (@MainActor (NSEvent.ModifierFlags) -> Void)?

    private static let dragThresholdPoints: CGFloat = 4.0

    private var mouseDownPoint: NSPoint?
    private var mouseDownEvent: NSEvent?
    private var didStartDrag: Bool = false
    private var outboundStateToken: UUID?
    private weak var lockedStagingStore: EdgeStagingShelfStore?
    private var stagingDragLockToken: UUID?

    public override var mouseDownCanMoveWindow: Bool { false }

    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    public override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }

        if excludedTrailingWidth > 0, local.x >= bounds.maxX - excludedTrailingWidth {
            return nil
        }

        if excludedTopLeftSize.width > 0, excludedTopLeftSize.height > 0 {
            let excludedRect = isFlipped
                ? NSRect(x: 0, y: 0, width: excludedTopLeftSize.width, height: excludedTopLeftSize.height)
                : NSRect(
                    x: 0,
                    y: bounds.height - excludedTopLeftSize.height,
                    width: excludedTopLeftSize.width,
                    height: excludedTopLeftSize.height
                )
            if excludedRect.contains(local) {
                return nil
            }
        }

        if excludedTopRightSize.width > 0, excludedTopRightSize.height > 0 {
            let excludedRect = isFlipped
                ? NSRect(
                    x: bounds.width - excludedTopRightSize.width,
                    y: 0,
                    width: excludedTopRightSize.width,
                    height: excludedTopRightSize.height
                )
                : NSRect(
                    x: bounds.width - excludedTopRightSize.width,
                    y: bounds.height - excludedTopRightSize.height,
                    width: excludedTopRightSize.width,
                    height: excludedTopRightSize.height
                )
            if excludedRect.contains(local) {
                return nil
            }
        }

        return self
    }

    public override func scrollWheel(with event: NSEvent) {
        super.scrollWheel(with: event)
    }

    public override func rightMouseDown(with event: NSEvent) {
        super.rightMouseDown(with: event)
    }

    public override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            super.mouseDown(with: event)
            return
        }
        mouseDownPoint = convert(event.locationInWindow, from: nil)
        mouseDownEvent = event
        didStartDrag = false
    }

    public override func mouseDragged(with event: NSEvent) {
        guard !didStartDrag, window != nil, let startPoint = mouseDownPoint else { return }
        let localPoint = convert(event.locationInWindow, from: nil)
        let distance = hypot(localPoint.x - startPoint.x, localPoint.y - startPoint.y)
        guard distance >= Self.dragThresholdPoints else { return }

        let optionPressed = event.modifierFlags.contains(.option)
            || (mouseDownEvent?.modifierFlags.contains(.option) == true)
        guard let payload = resolvePayload?(optionPressed), !payload.writers.isEmpty else { return }

        let draggingItems = Self.buildDraggingItems(
            payload: payload,
            accentColor: accentColor,
            anchorPoint: localPoint
        )
        guard !draggingItems.isEmpty else { return }

        didStartDrag = true
        acquireDragLocks(for: payload)

        let session = beginDraggingSession(
            with: draggingItems,
            event: mouseDownEvent ?? event,
            source: self
        )
        session.animatesToStartingPositionsOnCancelOrFail = true
        session.draggingFormation = .none
    }

    public override func mouseUp(with event: NSEvent) {
        let startedDrag = didStartDrag
        let hadMouseDown = mouseDownPoint != nil
        mouseDownPoint = nil
        mouseDownEvent = nil
        didStartDrag = false

        guard !startedDrag, hadMouseDown else { return }
        let localPoint = convert(event.locationInWindow, from: nil)
        guard bounds.insetBy(dx: -8, dy: -8).contains(localPoint) else { return }
        onTap?(event.modifierFlags)
    }

    // MARK: - Drag Lock Lifecycle

    /// Acquires outbound UI drag suppression and `EdgeStagingShelfStore` drag-refcount locks.
    internal func acquireDragLocks(for payload: EdgeUniversalDragPayload) {
        releaseDragLocks()
        outboundStateToken = EdgeOutboundDragState.shared.beginDrag()
        if let store = payload.stagingStore, !payload.stagedItemIDs.isEmpty {
            lockedStagingStore = store
            stagingDragLockToken = store.acquireDragLock(for: payload.stagedItemIDs)
        }
    }

    /// Releases outbound UI drag suppression and starts the 60s post-drag grace period on `EdgeStagingShelfStore`.
    internal func releaseDragLocks(now: Date = Date()) {
        if let token = outboundStateToken {
            outboundStateToken = nil
            EdgeOutboundDragState.shared.endDrag(token: token)
        }
        if let lockToken = stagingDragLockToken, let store = lockedStagingStore {
            stagingDragLockToken = nil
            lockedStagingStore = nil
            store.releaseDragLock(token: lockToken, now: now)
        }
    }

    // MARK: - NSDraggingSource

    public func draggingSession(
        _ session: NSDraggingSession,
        sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        [.copy]
    }

    public func ignoreModifierKeys(for session: NSDraggingSession) -> Bool {
        true
    }

    public func draggingSession(
        _ session: NSDraggingSession,
        endedAt screenPoint: NSPoint,
        operation: NSDragOperation
    ) {
        didStartDrag = false
        mouseDownPoint = nil
        mouseDownEvent = nil
        releaseDragLocks()
    }

    // MARK: - Dragging Item & Preview Construction

    public static func buildDraggingItems(
        payload: EdgeUniversalDragPayload,
        accentColor: NSColor = NSColor(srgbRed: 0.31, green: 0.42, blue: 1.0, alpha: 1.0),
        anchorPoint: NSPoint = .zero
    ) -> [NSDraggingItem] {
        guard !payload.writers.isEmpty else { return [] }
        let leadImage = renderDragBadgePreview(
            icon: payload.previewImage,
            title: payload.previewTitle,
            totalCount: max(payload.itemCount, payload.writers.count),
            accentColor: accentColor
        )
        let leadSize = leadImage.size
        let leadFrame = NSRect(
            x: anchorPoint.x - leadSize.width * 0.5,
            y: anchorPoint.y - leadSize.height * 0.5,
            width: leadSize.width,
            height: leadSize.height
        )
        let transparentPixel = NSImage(size: NSSize(width: 1, height: 1))

        var items: [NSDraggingItem] = []
        items.reserveCapacity(payload.writers.count)
        for (index, writer) in payload.writers.enumerated() {
            let draggingItem = NSDraggingItem(pasteboardWriter: writer)
            if index == 0 {
                draggingItem.setDraggingFrame(leadFrame, contents: leadImage)
            } else {
                draggingItem.setDraggingFrame(
                    NSRect(x: anchorPoint.x, y: anchorPoint.y, width: 1, height: 1),
                    contents: transparentPixel
                )
            }
            items.append(draggingItem)
        }
        return items
    }

    private static func renderDragBadgePreview(
        icon: NSImage?,
        title: String,
        totalCount: Int,
        accentColor: NSColor
    ) -> NSImage {
        let displayTitle: String = {
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count > 22 else { return trimmed.isEmpty ? "项目" : trimmed }
            return String(trimmed.prefix(21)) + "…"
        }()
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11.5, weight: .semibold),
            .foregroundColor: NSColor.white,
        ]
        let titleNS = displayTitle as NSString
        let titleSize = titleNS.size(withAttributes: titleAttrs)

        let iconSize: CGFloat = 24
        let pillHeight: CGFloat = 38
        let pillWidth = min(220, max(96, 12 + iconSize + 8 + ceil(titleSize.width) + 14))
        let extraTop: CGFloat = totalCount > 1 ? 10 : 4
        let extraRight: CGFloat = totalCount > 1 ? 14 : 4
        let canvasSize = NSSize(width: pillWidth + extraRight + 8, height: pillHeight + extraTop + 8)

        let image = NSImage(size: canvasSize)
        image.lockFocus()
        defer { image.unlockFocus() }

        let pillRect = NSRect(x: 4, y: 4, width: pillWidth, height: pillHeight)
        let radius: CGFloat = 11

        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.32)
        shadow.shadowBlurRadius = 6
        shadow.shadowOffset = NSSize(width: 0, height: -2)
        shadow.set()

        let bgPath = NSBezierPath(roundedRect: pillRect, xRadius: radius, yRadius: radius)
        NSColor(srgbRed: 0.12, green: 0.13, blue: 0.17, alpha: 0.92).setFill()
        bgPath.fill()
        NSGraphicsContext.restoreGraphicsState()

        let borderPath = NSBezierPath(roundedRect: pillRect.insetBy(dx: 0.5, dy: 0.5), xRadius: radius - 0.5, yRadius: radius - 0.5)
        NSColor.white.withAlphaComponent(0.24).setStroke()
        borderPath.lineWidth = 1.0
        borderPath.stroke()

        let iconRect = NSRect(
            x: pillRect.minX + 9,
            y: pillRect.midY - iconSize * 0.5,
            width: iconSize,
            height: iconSize
        )
        if let icon {
            NSGraphicsContext.saveGraphicsState()
            let clip = NSBezierPath(roundedRect: iconRect, xRadius: 5, yRadius: 5)
            clip.addClip()
            icon.draw(in: iconRect)
            NSGraphicsContext.restoreGraphicsState()
        }

        let textRect = NSRect(
            x: iconRect.maxX + 7,
            y: pillRect.midY - titleSize.height * 0.5,
            width: pillRect.maxX - (iconRect.maxX + 16),
            height: titleSize.height + 2
        )
        titleNS.draw(in: textRect, withAttributes: titleAttrs)

        if totalCount > 1 {
            let countText = "\(totalCount) 项" as NSString
            let countAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 10, weight: .bold),
                .foregroundColor: NSColor.white,
            ]
            let countSize = countText.size(withAttributes: countAttrs)
            let badgeW = max(30, ceil(countSize.width) + 10)
            let badgeH: CGFloat = 19
            let badgeRect = NSRect(
                x: pillRect.maxX - badgeW * 0.55,
                y: pillRect.maxY - badgeH * 0.55,
                width: badgeW,
                height: badgeH
            )
            let badgePath = NSBezierPath(roundedRect: badgeRect, xRadius: badgeH * 0.5, yRadius: badgeH * 0.5)
            accentColor.setFill()
            badgePath.fill()

            let badgeOrigin = NSPoint(
                x: badgeRect.midX - countSize.width * 0.5,
                y: badgeRect.midY - countSize.height * 0.5
            )
            countText.draw(at: badgeOrigin, withAttributes: countAttrs)
        }

        return image
    }
}

// MARK: - Native AppKit Multi-Image Drag Surface

/// Transparent AppKit interaction layer over a screenshot card thumbnail that:
/// - distinguishes clicks from drags using a 4pt movement threshold;
/// - initiates a native multi-item `NSDraggingSession` writing `.fileURL` for every dragged item;
/// - renders a crisp rounded thumbnail drag preview with an `"N 张"` pill badge when dragging > 1 item;
/// - forwards scroll wheel and right-click events cleanly so `LazyVGrid` scrolling and `.contextMenu` stay native.
struct EdgeScreenshotMultiDragSurface: NSViewRepresentable {
    let dragState: EdgeScreenshotInternalDragState
    let thumbnail: NSImage?
    let accentColor: NSColor
    var excludedTopLeftSize: CGSize = .zero
    var excludedBottomHeight: CGFloat = 0
    var excludedTrailingWidth: CGFloat = 0
    var fallbackThumbnailProvider: (@MainActor () -> NSImage?)? = nil
    let resolveDragItems: @MainActor () -> [EdgeScreenshotItem]
    let onTap: @MainActor (NSEvent.ModifierFlags) -> Void

    func makeNSView(context: Context) -> EdgeScreenshotMultiDragNSView {
        let view = EdgeScreenshotMultiDragNSView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ nsView: EdgeScreenshotMultiDragNSView, context: Context) {
        nsView.dragState = dragState
        nsView.previewThumbnail = thumbnail
        nsView.accentColor = accentColor
        nsView.excludedTopLeftSize = excludedTopLeftSize
        nsView.excludedBottomHeight = excludedBottomHeight
        nsView.excludedTrailingWidth = excludedTrailingWidth
        nsView.fallbackThumbnailProvider = fallbackThumbnailProvider
        nsView.resolveDragItems = resolveDragItems
        nsView.onTap = onTap
    }
}

final class EdgeScreenshotMultiDragNSView: NSView, NSDraggingSource {
    weak var dragState: EdgeScreenshotInternalDragState?
    var previewThumbnail: NSImage?
    var accentColor: NSColor = NSColor(srgbRed: 0.31, green: 0.42, blue: 1.0, alpha: 1.0)
    var excludedTopLeftSize: CGSize = .zero
    var excludedBottomHeight: CGFloat = 0
    var excludedTrailingWidth: CGFloat = 0
    var fallbackThumbnailProvider: (@MainActor () -> NSImage?)?
    var resolveDragItems: (@MainActor () -> [EdgeScreenshotItem])?
    var onTap: (@MainActor (NSEvent.ModifierFlags) -> Void)?

    private static let dragThresholdPoints: CGFloat = 5.5

    private var mouseDownPoint: NSPoint?
    private var mouseDownEvent: NSEvent?
    private var didStartDrag: Bool = false
    private var activeSessionID: UUID?
    private var outboundStateToken: UUID?

    override var mouseDownCanMoveWindow: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    private func releaseDragState() {
        didStartDrag = false
        mouseDownPoint = nil
        mouseDownEvent = nil
        let token = activeSessionID
        activeSessionID = nil
        dragState?.endDrag(sessionID: token)
        if let outboundToken = outboundStateToken {
            outboundStateToken = nil
            EdgeOutboundDragState.shared.endDrag(token: outboundToken)
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil && (didStartDrag || outboundStateToken != nil || activeSessionID != nil) {
            releaseDragState()
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }
        if excludedTrailingWidth > 0, local.x >= bounds.maxX - excludedTrailingWidth {
            return nil
        }
        if excludedBottomHeight > 0 {
            let inBottomStrip = isFlipped
                ? (local.y >= bounds.height - excludedBottomHeight)
                : (local.y <= excludedBottomHeight)
            if inBottomStrip {
                return nil
            }
        }
        if excludedTopLeftSize.width > 0, excludedTopLeftSize.height > 0 {
            let excludedRect = isFlipped
                ? NSRect(x: 0, y: 0, width: excludedTopLeftSize.width, height: excludedTopLeftSize.height)
                : NSRect(
                    x: 0,
                    y: bounds.height - excludedTopLeftSize.height,
                    width: excludedTopLeftSize.width,
                    height: excludedTopLeftSize.height
                )
            if excludedRect.contains(local) {
                return nil
            }
        }
        return self
    }

    override func scrollWheel(with event: NSEvent) {
        super.scrollWheel(with: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        super.rightMouseDown(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            super.mouseDown(with: event)
            return
        }
        mouseDownPoint = convert(event.locationInWindow, from: nil)
        mouseDownEvent = event
        didStartDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard !didStartDrag, window != nil, let startPoint = mouseDownPoint else { return }
        let localPoint = convert(event.locationInWindow, from: nil)
        let distance = hypot(localPoint.x - startPoint.x, localPoint.y - startPoint.y)
        guard distance >= Self.dragThresholdPoints else { return }

        guard let items = resolveDragItems?(), !items.isEmpty else { return }

        let draggingItems = buildDraggingItems(for: items, anchorPoint: localPoint)
        guard !draggingItems.isEmpty else { return }

        didStartDrag = true
        outboundStateToken = EdgeOutboundDragState.shared.beginDrag()
        activeSessionID = dragState?.beginDrag(items: items)

        let session = beginDraggingSession(
            with: draggingItems,
            event: mouseDownEvent ?? event,
            source: self
        )
        session.animatesToStartingPositionsOnCancelOrFail = true
        session.draggingFormation = .none
    }

    override func mouseUp(with event: NSEvent) {
        let startedDrag = didStartDrag
        let hadMouseDown = mouseDownPoint != nil
        mouseDownPoint = nil
        mouseDownEvent = nil
        didStartDrag = false

        guard !startedDrag, hadMouseDown else { return }
        let localPoint = convert(event.locationInWindow, from: nil)
        guard bounds.insetBy(dx: -8, dy: -8).contains(localPoint) else { return }
        onTap?(event.modifierFlags)
    }

    // MARK: - NSDraggingSource

    func draggingSession(
        _ session: NSDraggingSession,
        sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        switch context {
        case .withinApplication:
            return [.move, .copy]
        case .outsideApplication:
            return [.copy]
        @unknown default:
            return [.copy]
        }
    }

    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool {
        true
    }

    func draggingSession(
        _ session: NSDraggingSession,
        endedAt screenPoint: NSPoint,
        operation: NSDragOperation
    ) {
        releaseDragState()
    }

    // MARK: - Multi-Item Dragging Construction & Preview Rendering

    private func buildDraggingItems(
        for items: [EdgeScreenshotItem],
        anchorPoint: NSPoint
    ) -> [NSDraggingItem] {
        let totalCount = items.count
        let resolvedBase = previewThumbnail
            ?? fallbackThumbnailProvider?()
            ?? NSWorkspace.shared.icon(forFile: items[0].url.path)
        let leadImage = renderLeadPreviewImage(
            baseImage: resolvedBase,
            totalCount: totalCount,
            accentColor: accentColor
        )
        let leadSize = leadImage.size
        let leadOrigin = NSPoint(
            x: anchorPoint.x - leadSize.width * 0.5,
            y: anchorPoint.y - leadSize.height * 0.5
        )
        let leadFrame = NSRect(origin: leadOrigin, size: leadSize)

        let transparentPixel = NSImage(size: NSSize(width: 1, height: 1))
        var result: [NSDraggingItem] = []
        result.reserveCapacity(totalCount)

        for (index, item) in items.enumerated() {
            let draggingItem = NSDraggingItem(pasteboardWriter: item.url as NSURL)
            if index == 0 {
                draggingItem.setDraggingFrame(leadFrame, contents: leadImage)
            } else {
                let hiddenFrame = NSRect(x: anchorPoint.x, y: anchorPoint.y, width: 1, height: 1)
                draggingItem.setDraggingFrame(hiddenFrame, contents: transparentPixel)
            }
            result.append(draggingItem)
        }

        return result
    }

    private func renderLeadPreviewImage(
        baseImage: NSImage,
        totalCount: Int,
        accentColor: NSColor
    ) -> NSImage {
        let thumbSize = NSSize(width: 82, height: 62)
        let stackExtra: CGFloat = totalCount > 1 ? 6 : 0
        let badgeExtraTop: CGFloat = totalCount > 1 ? 10 : 4
        let badgeExtraRight: CGFloat = totalCount > 1 ? 18 : 4
        let canvasSize = NSSize(
            width: thumbSize.width + badgeExtraRight + stackExtra + 8,
            height: thumbSize.height + badgeExtraTop + stackExtra + 8
        )

        return NSImage(size: canvasSize, flipped: false) { [weak self] _ in
            let thumbRect = NSRect(
                x: 4,
                y: 4 + stackExtra,
                width: thumbSize.width,
                height: thumbSize.height
            )
            let cornerRadius: CGFloat = 10

            if totalCount >= 3 {
                let backRect2 = thumbRect.offsetBy(dx: 6, dy: -6)
                let backPath2 = NSBezierPath(roundedRect: backRect2, xRadius: cornerRadius, yRadius: cornerRadius)
                NSColor(white: 0.22, alpha: 0.55).setFill()
                backPath2.fill()
                NSColor.white.withAlphaComponent(0.45).setStroke()
                backPath2.lineWidth = 1.0
                backPath2.stroke()
            }
            if totalCount >= 2 {
                let backRect1 = thumbRect.offsetBy(dx: 3, dy: -3)
                let backPath1 = NSBezierPath(roundedRect: backRect1, xRadius: cornerRadius, yRadius: cornerRadius)
                NSColor(white: 0.18, alpha: 0.72).setFill()
                backPath1.fill()
                NSColor.white.withAlphaComponent(0.62).setStroke()
                backPath1.lineWidth = 1.0
                backPath1.stroke()
            }

            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.32)
            shadow.shadowBlurRadius = 6
            shadow.shadowOffset = NSSize(width: 0, height: -2)
            shadow.set()

            let cardPath = NSBezierPath(roundedRect: thumbRect, xRadius: cornerRadius, yRadius: cornerRadius)
            NSColor(white: 0.14, alpha: 0.92).setFill()
            cardPath.fill()
            NSGraphicsContext.restoreGraphicsState()

            NSGraphicsContext.saveGraphicsState()
            cardPath.addClip()
            self?.drawAspectFill(image: baseImage, in: thumbRect)
            NSGraphicsContext.restoreGraphicsState()

            let borderPath = NSBezierPath(
                roundedRect: thumbRect.insetBy(dx: 0.75, dy: 0.75),
                xRadius: cornerRadius - 0.5,
                yRadius: cornerRadius - 0.5
            )
            NSColor.white.withAlphaComponent(0.88).setStroke()
            borderPath.lineWidth = 1.5
            borderPath.stroke()

            if totalCount > 1 {
                let badgeText = "\(totalCount) 张" as NSString
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 10.5, weight: .bold),
                    .foregroundColor: NSColor.white,
                ]
                let textSize = badgeText.size(withAttributes: attrs)
                let pillWidth = max(32, ceil(textSize.width) + 12)
                let pillHeight: CGFloat = 20
                let pillRect = NSRect(
                    x: thumbRect.maxX - pillWidth * 0.55,
                    y: thumbRect.maxY - pillHeight * 0.55,
                    width: pillWidth,
                    height: pillHeight
                )

                NSGraphicsContext.saveGraphicsState()
                let pillShadow = NSShadow()
                pillShadow.shadowColor = NSColor.black.withAlphaComponent(0.30)
                pillShadow.shadowBlurRadius = 4
                pillShadow.shadowOffset = NSSize(width: 0, height: -1)
                pillShadow.set()

                let pillPath = NSBezierPath(
                    roundedRect: pillRect,
                    xRadius: pillHeight * 0.5,
                    yRadius: pillHeight * 0.5
                )
                accentColor.setFill()
                pillPath.fill()
                NSGraphicsContext.restoreGraphicsState()

                let pillBorder = NSBezierPath(
                    roundedRect: pillRect.insetBy(dx: 0.5, dy: 0.5),
                    xRadius: (pillHeight - 1) * 0.5,
                    yRadius: (pillHeight - 1) * 0.5
                )
                NSColor.white.withAlphaComponent(0.75).setStroke()
                pillBorder.lineWidth = 1.0
                pillBorder.stroke()

                let textOrigin = NSPoint(
                    x: pillRect.midX - textSize.width * 0.5,
                    y: pillRect.midY - textSize.height * 0.5
                )
                badgeText.draw(at: textOrigin, withAttributes: attrs)
            }
            return true
        }
    }

    private func drawAspectFill(image: NSImage, in targetRect: NSRect) {
        let srcSize = image.size
        guard srcSize.width > 0, srcSize.height > 0 else {
            image.draw(in: targetRect)
            return
        }
        let scale = max(targetRect.width / srcSize.width, targetRect.height / srcSize.height)
        let drawWidth = srcSize.width * scale
        let drawHeight = srcSize.height * scale
        let drawRect = NSRect(
            x: targetRect.midX - drawWidth * 0.5,
            y: targetRect.midY - drawHeight * 0.5,
            width: drawWidth,
            height: drawHeight
        )
        image.draw(
            in: drawRect,
            from: NSRect(origin: .zero, size: srcSize),
            operation: .sourceOver,
            fraction: 1.0
        )
    }
}

// MARK: - Card-to-Card Reorder DropDelegate

@MainActor
struct EdgeScreenshotReorderDropDelegate: DropDelegate {
    let targetItem: EdgeScreenshotItem
    let dragState: EdgeScreenshotInternalDragState
    let onReorder: @MainActor (EdgeScreenshotItem, EdgeScreenshotItem) -> Void

    func validateDrop(info: DropInfo) -> Bool {
        dragState.isDragging
            && dragState.draggedItems.count == 1
            && dragState.draggedItems[0].id != targetItem.id
    }

    func dropEntered(info: DropInfo) {
        guard validateDrop(info: info) else { return }
        dragState.setHoveredReorderTarget(targetItem.id)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: validateDrop(info: info) ? .move : .copy)
    }

    func dropExited(info: DropInfo) {
        if dragState.hoveredReorderTargetID == targetItem.id {
            dragState.setHoveredReorderTarget(nil)
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        guard validateDrop(info: info), let source = dragState.draggedItems.first else {
            dragState.setHoveredReorderTarget(nil)
            return false
        }
        dragState.setHoveredReorderTarget(nil)
        onReorder(source, targetItem)
        return true
    }
}

// MARK: - Hosting NSWindow Accessor

/// Captures the hosting `NSWindow` weakly so scoped monitors only fire when this shelf's
/// window is visible and targeted.
struct EdgeScreenshotWindowAccessor: NSViewRepresentable {
    let onWindowResolved: @MainActor (NSWindow?) -> Void

    func makeNSView(context: Context) -> EdgeScreenshotWindowObserverNSView {
        let view = EdgeScreenshotWindowObserverNSView()
        view.onWindowResolved = onWindowResolved
        return view
    }

    func updateNSView(_ nsView: EdgeScreenshotWindowObserverNSView, context: Context) {
        nsView.onWindowResolved = onWindowResolved
        nsView.reportWindowIfChanged()
    }
}

final class EdgeScreenshotWindowObserverNSView: NSView {
    var onWindowResolved: (@MainActor (NSWindow?) -> Void)?
    private weak var lastReportedWindow: NSWindow?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        reportWindowIfChanged()
    }

    func reportWindowIfChanged() {
        guard lastReportedWindow !== window else { return }
        lastReportedWindow = window
        onWindowResolved?(window)
    }
}

// MARK: - Scoped Keyboard Monitor (Esc & ⌘A without hijacking other windows or text fields)

/// Lightweight local keyDown monitor for Screenshot Shelf selection shortcuts (`Esc` and `⌘A`).
/// Strictly scoped to the shelf's own visible hosting `NSWindow`, and never hijacks `⌘A` or
/// non-editor `Esc` when a text input (`NSText` / `NSTextView` / `NSTextField`) is active.
@MainActor
final class EdgeScreenshotKeyboardMonitor: ObservableObject {
    private nonisolated(unsafe) var monitorToken: Any?
    private weak var hostWindow: NSWindow?
    private var shouldHandle: (@MainActor () -> Bool)?
    private var onEscape: (@MainActor (_ isTextInputActive: Bool) -> Bool)?
    private var onSelectAll: (@MainActor () -> Bool)?

    init() {}

    func attachWindow(_ window: NSWindow?) {
        self.hostWindow = window
    }

    func update(
        shouldHandle: @escaping @MainActor () -> Bool,
        onEscape: @escaping @MainActor (_ isTextInputActive: Bool) -> Bool,
        onSelectAll: @escaping @MainActor () -> Bool
    ) {
        self.shouldHandle = shouldHandle
        self.onEscape = onEscape
        self.onSelectAll = onSelectAll
        installIfNeeded()
    }

    func stop() {
        if let token = monitorToken {
            NSEvent.removeMonitor(token)
            monitorToken = nil
        }
        shouldHandle = nil
        onEscape = nil
        onSelectAll = nil
    }

    deinit {
        if let token = monitorToken {
            NSEvent.removeMonitor(token)
            monitorToken = nil
        }
    }

    private func installIfNeeded() {
        guard monitorToken == nil else { return }
        monitorToken = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard Thread.isMainThread else { return event }
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self, self.shouldHandle?() == true else { return false }
                guard let hostWindow = self.hostWindow,
                      hostWindow.isVisible,
                      (event.window === hostWindow || NSApp.keyWindow === hostWindow) else {
                    return false
                }

                let textInputActive = Self.isTextInputActive(in: hostWindow)
                let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

                if event.keyCode == 53, modifiers.isEmpty {
                    return self.onEscape?(textInputActive) ?? false
                }

                guard !textInputActive else { return false }

                if modifiers == .command,
                   event.charactersIgnoringModifiers?.lowercased() == "a" {
                    return self.onSelectAll?() ?? false
                }
                return false
            }
            return handled ? nil : event
        }
    }

    private static func isTextInputActive(in hostWindow: NSWindow) -> Bool {
        let responder = hostWindow.firstResponder ?? NSApp.keyWindow?.firstResponder
        guard let responder else { return false }
        return responder is NSTextView || responder is NSTextField || responder is NSText
    }
}
