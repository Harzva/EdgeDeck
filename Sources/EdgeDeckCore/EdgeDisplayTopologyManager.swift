import AppKit
import Combine
import CoreGraphics
import Foundation

/// Geometry is expressed in AppKit global desktop coordinates (points, y-up).
/// The persisted ID identifies a physical display, not its current arrangement.
public struct EdgeDisplayDescriptor: Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let frame: CGRect
    public let visibleFrame: CGRect
    public let isPrimary: Bool
    public let backingScaleFactor: CGFloat

    public init(id: String, name: String, frame: CGRect, visibleFrame: CGRect? = nil,
                isPrimary: Bool = false, backingScaleFactor: CGFloat = 1) {
        self.id = id
        self.name = name
        self.frame = frame
        self.visibleFrame = visibleFrame ?? frame
        self.isPrimary = isPrimary
        self.backingScaleFactor = backingScaleFactor
    }
}

public struct EdgeDisplayPlacement: Equatable, Sendable {
    public let display: EdgeDisplayDescriptor
    public let side: EdgeDockSide
    public let exposedIntervals: [ClosedRange<CGFloat>]
    public let requestedDisplayID: String?
    public var isUsingFallback: Bool { requestedDisplayID.map { $0 != display.id } ?? false }

    /// Only the largest reachable segment gets a sensor in v1: retain one
    /// lightweight sensor per logical side, not a panel per display/segment.
    public var triggerVisibleFrame: CGRect? {
        let v = display.visibleFrame
        let axis = side.isVertical ? v.minY...v.maxY : v.minX...v.maxX
        let minimum: CGFloat = side.isVertical ? 40 : 80
        let spans = exposedIntervals.compactMap { interval -> ClosedRange<CGFloat>? in
            let lower = max(axis.lowerBound, interval.lowerBound)
            let upper = min(axis.upperBound, interval.upperBound)
            guard upper - lower >= minimum else { return nil }
            return lower...upper
        }
        guard let span = spans.max(by: {
            let a = $0.upperBound - $0.lowerBound, b = $1.upperBound - $1.lowerBound
            return a == b ? $0.lowerBound > $1.lowerBound : a < b
        }) else { return nil }
        if side.isVertical {
            return CGRect(x: v.minX, y: span.lowerBound, width: v.width, height: span.upperBound - span.lowerBound)
        }
        return CGRect(x: span.lowerBound, y: v.minY, width: span.upperBound - span.lowerBound, height: v.height)
    }

    public var hasSharedBoundary: Bool {
        let f = display.frame
        let length = side.isVertical ? f.height : f.width
        return exposedIntervals.reduce(CGFloat.zero) { $0 + $1.upperBound - $1.lowerBound } < length - 0.01
    }

    public func sensorFrame(thickness: CGFloat) -> CGRect? {
        guard let v = triggerVisibleFrame else { return nil }
        // Clamp after rounding and corner exclusion, so a sensor never extends
        // across the boundary of a short or fractional exposed segment.
        let candidate = EdgePanelGeometry.sensorFrame(for: side, visibleFrame: v, thickness: thickness)
        let clipped = candidate.intersection(v)
        return clipped.isEmpty || clipped.isNull ? nil : clipped
    }

    /// Used by the island: a clickable strip must not occupy a shared seam.
    public func permitsTopStrip(_ frame: CGRect) -> Bool {
        side == .top && exposedIntervals.contains {
            frame.minX >= $0.lowerBound && frame.maxX <= $0.upperBound
        }
    }
}

/// Pure topology resolver; no mouse, AppKit window state, permission, or I/O.
public struct EdgeDisplayTopology: Equatable, Sendable {
    public let displays: [EdgeDisplayDescriptor]

    public init(displays: [EdgeDisplayDescriptor]) {
        // Mirrored displays share desktop geometry. Represent that geometry once,
        // preferring the primary and then a deterministic ID.
        let sorted = displays.filter {
            !$0.frame.isNull && !$0.frame.isInfinite && $0.frame.width > 0 && $0.frame.height > 0
                && !$0.visibleFrame.isEmpty && !$0.visibleFrame.isInfinite
        }.sorted {
            if $0.isPrimary != $1.isPrimary { return $0.isPrimary }
            return $0.id < $1.id
        }
        var seenIDs = Set<String>(), seenFrames: [CGRect] = []
        self.displays = sorted.filter {
            guard seenIDs.insert($0.id).inserted, !seenFrames.contains($0.frame) else { return false }
            seenFrames.append($0.frame)
            return true
        }.sorted {
            if $0.frame.minX != $1.frame.minX { return $0.frame.minX < $1.frame.minX }
            if $0.frame.maxY != $1.frame.maxY { return $0.frame.maxY > $1.frame.maxY }
            return $0.id < $1.id
        }
    }

    public func exposedIntervals(for display: EdgeDisplayDescriptor, side: EdgeDockSide) -> [ClosedRange<CGFloat>] {
        let f = display.frame
        let full = side.isVertical ? f.minY...f.maxY : f.minX...f.maxX
        var intervals = [full]
        // Check actual physical adjacency, not visibleFrame (which excludes the
        // Dock/menu bar). A 0.5-point tolerance covers fractional arrangements.
        let epsilon: CGFloat = 0.5
        for other in displays where other.id != display.id {
            let n = other.frame
            let blocks: Bool
            switch side {
            case .left: blocks = n.minX < f.minX && n.maxX >= f.minX - epsilon
            case .right: blocks = n.maxX > f.maxX && n.minX <= f.maxX + epsilon
            case .top: blocks = n.maxY > f.maxY && n.minY <= f.maxY + epsilon
            }
            guard blocks else { continue }
            let lower = side.isVertical ? n.minY : n.minX
            let upper = side.isVertical ? n.maxY : n.maxX
            intervals = intervals.flatMap { span -> [ClosedRange<CGFloat>] in
                let l = max(span.lowerBound, lower), u = min(span.upperBound, upper)
                guard u > l else { return [span] }
                var result: [ClosedRange<CGFloat>] = []
                if l > span.lowerBound { result.append(span.lowerBound...l) }
                if u < span.upperBound { result.append(u...span.upperBound) }
                return result
            }
        }
        return intervals
    }

    public func placement(for side: EdgeDockSide, displayID: String? = nil) -> EdgeDisplayPlacement? {
        func route(_ display: EdgeDisplayDescriptor) -> EdgeDisplayPlacement {
            EdgeDisplayPlacement(display: display, side: side,
                exposedIntervals: exposedIntervals(for: display, side: side), requestedDisplayID: displayID)
        }
        if let displayID, let bound = displays.first(where: { $0.id == displayID }) { return route(bound) }
        // Top stays on the physical primary display whenever it has a usable
        // exterior segment. Left/right select the outermost global coordinates.
        let ordered = displays.sorted { a, b in
            if side == .top && a.isPrimary != b.isPrimary { return a.isPrimary }
            let ac: CGFloat, bc: CGFloat
            switch side {
            case .left: ac = -a.frame.minX; bc = -b.frame.minX
            case .right: ac = a.frame.maxX; bc = b.frame.maxX
            case .top: ac = a.frame.maxY; bc = b.frame.maxY
            }
            if ac != bc { return ac > bc }
            if a.isPrimary != b.isPrimary { return a.isPrimary }
            return a.id < b.id
        }
        let candidates = ordered.map(route)
        return candidates.first(where: { $0.triggerVisibleFrame != nil }) ?? candidates.first
    }

    public func intersectsOtherDisplay(_ frame: CGRect, excluding displayID: String) -> Bool {
        displays.contains { $0.id != displayID && !$0.frame.intersection(frame).isEmpty }
    }
}

/// One event-driven source of truth for all three edges, their sensors and island.
/// Never follows the mouse or scans displays in a frame/timer callback.
@MainActor
public final class EdgeDisplayTopologyManager: ObservableObject {
    public static let shared = EdgeDisplayTopologyManager()
    public static let didChangeNotification = Notification.Name("EdgeDeck.displayTopologyChanged")
    @Published public private(set) var topology = EdgeDisplayTopology(displays: [])
    private var screens: [String: NSScreen] = [:]
    private var observer: NSObjectProtocol?

    private init() {
        refresh()
        observer = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refresh() }
        }
    }

    public func refresh() {
        let mainID = CGMainDisplayID()
        var nextScreens: [String: NSScreen] = [:]
        var descriptors: [EdgeDisplayDescriptor] = []
        for screen in NSScreen.screens {
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { continue }
            let displayID = number.uint32Value
            let uuid = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue()
            var id = uuid.map { CFUUIDCreateString(nil, $0) as String } ?? "display-\(displayID)"
            if nextScreens[id] != nil { id += "-\(displayID)" }
            nextScreens[id] = screen
            descriptors.append(EdgeDisplayDescriptor(id: id, name: screen.localizedName,
                frame: screen.frame, visibleFrame: screen.visibleFrame,
                isPrimary: displayID == mainID, backingScaleFactor: screen.backingScaleFactor))
        }
        let next = EdgeDisplayTopology(displays: descriptors)
        screens = nextScreens
        guard next != topology else { return }
        topology = next
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    public func placement(for side: EdgeDockSide, preferences: EdgeDeckPreferences?) -> EdgeDisplayPlacement? {
        topology.placement(for: side, displayID: preferences?.displayBinding(for: side))
    }

    public func screen(for side: EdgeDockSide, preferences: EdgeDeckPreferences?) -> NSScreen? {
        placement(for: side, preferences: preferences).flatMap { screens[$0.display.id] }
    }
}
