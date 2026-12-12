import AppKit
import CoreGraphics
import Foundation

/// Progressive 3-state tiered expansion lifecycle for EdgeDeck's top-pinned Dynamic Island:
/// - `.compact` (menu-bar height): Restrained top razor pill with circular character avatar badge & neon ring.
/// - `.peek` (`88–100pt`): Hover liquid expansion revealing the top character skin banner artwork,
///   current skin / tri-edge set header, drop slot & quick-send pills.
/// - `.expanded` (`128–144pt`): Click / drag-in expansion revealing full top skin banner artwork,
///   staged files preview list, expanded quick-send targets & one-click `Top Shelf` trigger.
public enum EdgeDynamicIslandExpansionState: String, CaseIterable, Codable, Identifiable, Sendable {
    /// Restrained top-pinned strip (menu-bar height) with circular character avatar badge & Drop indicator.
    case compact
    /// Hover fluid liquid expansion (`88–100pt`) revealing top skin banner artwork, Drop slot & quick-send pills.
    case peek
    /// Click / drag-in full expansion (`128–144pt`) with top skin banner, staged files list, quick-send & Top Shelf button.
    case expanded

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .compact: return "贴顶灵动头像条"
        case .peek: return "触顶预览"
        case .expanded: return "完整空投皮肤工作带"
        }
    }
}

/// Hardware display notch & menu-bar metrics resolved cleanly across MacBook Notch screens and external monitors.
public struct EdgeNotchSpec: Equatable, Sendable {
    public let screenFrame: CGRect
    public let visibleFrame: CGRect
    public let safeAreaTopInset: CGFloat
    public let auxiliaryLeftWidth: CGFloat?
    public let auxiliaryRightWidth: CGFloat?
    public let backingScaleFactor: CGFloat

    public init(
        screenFrame: CGRect,
        visibleFrame: CGRect,
        safeAreaTopInset: CGFloat = 0,
        auxiliaryLeftWidth: CGFloat? = nil,
        auxiliaryRightWidth: CGFloat? = nil,
        backingScaleFactor: CGFloat = 2.0
    ) {
        self.screenFrame = screenFrame
        self.visibleFrame = visibleFrame
        self.safeAreaTopInset = max(0, safeAreaTopInset.isFinite ? safeAreaTopInset : 0)
        self.auxiliaryLeftWidth = auxiliaryLeftWidth.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        self.auxiliaryRightWidth = auxiliaryRightWidth.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        self.backingScaleFactor = max(1.0, backingScaleFactor.isFinite ? backingScaleFactor : 2.0)
    }

    /// True when the screen has a physical camera housing notch (`safeAreaInsets.top > 0` with auxiliary menu bar areas).
    public var hasHardwareNotch: Bool {
        if safeAreaTopInset >= 26,
           let leftW = auxiliaryLeftWidth,
           let rightW = auxiliaryRightWidth {
            let gap = screenFrame.width - leftW - rightW
            return gap >= 120 && gap <= 340
        }
        return safeAreaTopInset >= 28
    }

    /// Width of the physical camera notch cutout (`~184–212pt` on MacBook Air / Pro), or `0` on non-notch displays.
    public var physicalNotchWidth: CGFloat {
        guard hasHardwareNotch else { return 0 }
        if let leftW = auxiliaryLeftWidth, let rightW = auxiliaryRightWidth {
            let computed = screenFrame.width - leftW - rightW
            if computed >= 120 && computed <= 340 {
                return computed.rounded()
            }
        }
        return 192
    }

    /// Horizontal center X of the physical camera notch (or `screenFrame.midX` on standard displays).
    public var notchCenterX: CGFloat {
        if hasHardwareNotch,
           let leftW = auxiliaryLeftWidth,
           let rightW = auxiliaryRightWidth {
            let gap = screenFrame.width - leftW - rightW
            if gap >= 120 && gap <= 340 {
                return (screenFrame.minX + leftW + gap * 0.5).rounded()
            }
        }
        return screenFrame.midX.rounded()
    }

    /// Measure from the top, not the total frame difference (which includes the Dock).
    public var razorCompactHeight: CGFloat {
        let bar = (screenFrame.maxY - visibleFrame.maxY).rounded(.down)
        let inset = max(hasHardwareNotch ? safeAreaTopInset : 0, bar)
        return min(EdgeDynamicIslandGeometry.maxCompactHeight, max(0, inset))
    }

    @MainActor
    public static func resolve(for screen: NSScreen? = nil) -> EdgeNotchSpec {
        let target = screen
            ?? NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
            ?? NSScreen.main
            ?? NSScreen.screens.first

        guard let target else {
            return EdgeNotchSpec(
                screenFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                visibleFrame: CGRect(x: 0, y: 0, width: 1440,
                                     height: 900 - EdgeDynamicIslandGeometry.defaultCompactRazorHeight),
                safeAreaTopInset: 0
            )
        }

        return EdgeNotchSpec(
            screenFrame: target.frame,
            visibleFrame: target.visibleFrame,
            safeAreaTopInset: target.safeAreaInsets.top,
            auxiliaryLeftWidth: target.auxiliaryTopLeftArea?.width,
            auxiliaryRightWidth: target.auxiliaryTopRightArea?.width,
            backingScaleFactor: target.backingScaleFactor
        )
    }
}

/// A horizontal pass along the bezel cancels the entire contact. The pointer
/// has to leave the top band before another dwell can start.
public struct EdgeIslandDwell: Sendable {
    private var dwell = EdgeDwellStateMachine()
    private var contactX: CGFloat?

    public init() {}

    public mutating func move(to point: CGPoint, in frame: CGRect, delayMs: Int) -> EdgeDwellStateMachine.Action {
        guard point.x >= frame.minX, point.x < frame.maxX,
              point.y >= frame.maxY - 2, point.y <= frame.maxY else {
            return reset()
        }
        if let contactX {
            if abs(point.x - contactX) > 8 && dwell.isPointerInside {
                return dwell.pointerExited()
            }
            return .none
        }
        contactX = point.x
        return dwell.pointerEntered(delayMs: delayMs)
    }

    @discardableResult
    public mutating func reset() -> EdgeDwellStateMachine.Action {
        contactX = nil
        return dwell.isPointerInside ? dwell.pointerExited() : .none
    }

    public mutating func complete(generation: UInt64) -> Bool {
        dwell.dwellCompleted(generation: generation) == .fire
    }
}

/// Lightweight stashed drop item held in the flat top Dynamic Island Drop Shelf for 1-click copy, open, or app relay.
public struct EdgeIslandDropItem: Identifiable, Equatable, Codable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case image
        case file
        case url
        case text
    }

    public let id: UUID
    public var kind: Kind
    public var title: String
    /// Local file path (for `.image` / `.file`), URL string (for `.url`), or text snippet (for `.text`).
    public var target: String
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        kind: Kind,
        title: String,
        target: String,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.target = target
        self.createdAt = createdAt
    }

    public var symbolName: String {
        switch kind {
        case .image: return "photo"
        case .file: return "doc"
        case .url: return "link"
        case .text: return "text.quote"
        }
    }

    public var fileURL: URL? {
        switch kind {
        case .image, .file:
            return URL(fileURLWithPath: target)
        case .url:
            return URL(string: target)
        case .text:
            return nil
        }
    }
}

/// Event-driven state snapshot for the flat Drop Dynamic Island (zero background polling timers).
public struct EdgeDynamicIslandTelemetrySnapshot: Equatable, Sendable {
    public var stashedDropCount: Int
    public var isDropTargeted: Bool
    public var isRelayingDrop: Bool
    public var isTendederoRunning: Bool

    public init(
        stashedDropCount: Int = 0,
        isDropTargeted: Bool = false,
        isRelayingDrop: Bool = false,
        isTendederoRunning: Bool = false
    ) {
        self.stashedDropCount = max(0, stashedDropCount)
        self.isDropTargeted = isDropTargeted
        self.isRelayingDrop = isRelayingDrop
        self.isTendederoRunning = isTendederoRunning
    }

    public var hasLiveActivity: Bool {
        isDropTargeted || isRelayingDrop || stashedDropCount > 0
    }
}

/// Architectural metrics (`frame` + G2 concave top-bezel flare & corner radii) for a specific flat Dynamic Island state.
public struct EdgeDynamicIslandLayout: Equatable, Sendable {
    public let state: EdgeDynamicIslandExpansionState
    public let frame: CGRect
    public let flareHeight: CGFloat
    public let flareReach: CGFloat
    public let cornerRadius: CGFloat
    public let isMinimizedBreathingStrip: Bool
    public let notchCutoutWidth: CGFloat
    public let notchCutoutHeight: CGFloat

    /// Usable single-row wing width on each side of the central hardware notch (or full inner body width when `notchCutoutWidth == 0`).
    public var singleSideWingWidth: CGFloat {
        let innerBody = max(0, frame.width - flareHeight * 2)
        if notchCutoutWidth > 0 {
            return max(0, (innerBody - notchCutoutWidth) * 0.5)
        }
        return innerBody
    }

    public func effectiveHorizontalOffset(relativeTo notch: EdgeNotchSpec) -> CGFloat {
        (frame.midX - notch.notchCenterX).rounded()
    }

    public init(
        state: EdgeDynamicIslandExpansionState,
        frame: CGRect,
        flareHeight: CGFloat,
        flareReach: CGFloat,
        cornerRadius: CGFloat,
        isMinimizedBreathingStrip: Bool = false,
        notchCutoutWidth: CGFloat = 0,
        notchCutoutHeight: CGFloat = 0
    ) {
        self.state = state
        self.frame = frame
        self.flareHeight = flareHeight
        self.flareReach = flareReach
        self.cornerRadius = cornerRadius
        self.isMinimizedBreathingStrip = isMinimizedBreathingStrip
        self.notchCutoutWidth = notchCutoutWidth
        self.notchCutoutHeight = notchCutoutHeight
    }
}

/// Pure deterministic layout resolver for EdgeDeck's 3-state top-pinned Dynamic Island.
/// Design invariants:
/// - Always flush `0pt` against `screenFrame.maxY` with G2 concave top-bezel shoulders.
/// - Strictly increasing tiered heights: `.compact` (menu-bar height) < `.peek` (`88–100pt`) < `.expanded` (`128–144pt`).
/// - Hardware notch avoidance: centered layouts on MacBook Notch displays preserve `notchCutoutWidth` & `notchCutoutHeight`
///   so interactive controls never collide with the camera housing.
public enum EdgeDynamicIslandGeometry {
    /// Allowed height range for `.compact` (restrained avatar badge pill).
    public static let compactHeightRange: ClosedRange<CGFloat> = 18...40
    /// Allowed height range for `.peek` (hover character skin banner reveal).
    public static let peekHeightRange: ClosedRange<CGFloat> = 88...100
    /// Allowed height range for `.expanded` (full top skin banner + staged files + Top Shelf).
    public static let expandedHeightRange: ClosedRange<CGFloat> = 128...144
    /// Fallback used when AppKit has no display metrics yet.
    public static let defaultCompactRazorHeight: CGFloat = 25
    /// Default peek height on standard non-notch displays (`94pt`, within `88–100pt`).
    public static let defaultPeekHeight: CGFloat = 94
    /// Default expanded height on standard non-notch displays (`138pt`, within `128–144pt`).
    public static let defaultExpandedHeight: CGFloat = 138
    /// Maximum vertical height ceiling for `.compact` state (`40pt`).
    public static let maxCompactHeight: CGFloat = 40
    /// Maximum vertical height ceiling across all states (`144pt`).
    public static let maxExpandedHeight: CGFloat = 144
    /// Magnetic snap zone around center X (`±12pt`).
    public static let centerSnapThreshold: CGFloat = 12

    public static func resolveLayout(
        state: EdgeDynamicIslandExpansionState,
        notch: EdgeNotchSpec,
        telemetry: EdgeDynamicIslandTelemetrySnapshot = EdgeDynamicIslandTelemetrySnapshot(),
        autoHideOnNonNotch: Bool = false,
        horizontalOffset: CGFloat = 0
    ) -> EdgeDynamicIslandLayout {
        let topY = notch.screenFrame.maxY
        let safeOffset: CGFloat = horizontalOffset.isFinite ? horizontalOffset : 0
        let targetCenterX = (notch.notchCenterX + safeOffset).rounded()
        let useNotchCutout = notch.hasHardwareNotch && abs(safeOffset) < 1
        let minScreenX = notch.screenFrame.minX + 16
        let maxScreenX = notch.screenFrame.maxX - 16
        let maxAllowedWidth = max(180, maxScreenX - minScreenX)

        switch state {
        case .compact:
            let height = notch.razorCompactHeight
            let hiddenBar = height < compactHeightRange.lowerBound
            if hiddenBar || (autoHideOnNonNotch && !notch.hasHardwareNotch && !telemetry.hasLiveActivity) {
                let width: CGFloat = 148
                let h: CGFloat = hiddenBar ? 2 : 8
                let originX = clampOriginX(centerX: targetCenterX, width: width, minX: minScreenX, maxX: maxScreenX)
                return EdgeDynamicIslandLayout(
                    state: .compact,
                    frame: CGRect(x: originX, y: topY - h, width: width, height: h),
                    flareHeight: h / 2, flareReach: h / 2, cornerRadius: h / 2,
                    isMinimizedBreathingStrip: true
                )
            }

            let notchWidth = useNotchCutout ? notch.physicalNotchWidth : 0
            let narrow = telemetry.isTendederoRunning && !telemetry.hasLiveActivity
            let bodyWidth: CGFloat = useNotchCutout
                ? notchWidth + (narrow ? 112 : (telemetry.stashedDropCount > 0 ? 232 : 208))
                : (narrow ? 236 : (telemetry.stashedDropCount > 0 ? 328 : 292))
            let flare = min(18, floor(height * 0.48))
            let width = min(maxAllowedWidth, bodyWidth + flare * 2)
            let originX = clampOriginX(centerX: targetCenterX, width: width, minX: minScreenX, maxX: maxScreenX)
            return EdgeDynamicIslandLayout(
                state: .compact,
                frame: CGRect(x: originX, y: topY - height, width: width, height: height),
                flareHeight: flare,
                flareReach: min(13, floor(height * 0.35)),
                cornerRadius: min(17, floor(height * 0.45)),
                notchCutoutWidth: notchWidth,
                notchCutoutHeight: useNotchCutout ? height : 0
            )

        case .peek:
            // Hover fluid liquid expansion (88–100pt tall) revealing top character skin banner artwork + 2-band controls
            let flareH: CGFloat = 24
            let flareR: CGFloat = 18
            let notchW = useNotchCutout ? notch.physicalNotchWidth : 0
            let bodyW: CGFloat = useNotchCutout ? (notchW + 464) : 604
            let totalW = min(maxAllowedWidth, (bodyW + flareH * 2).rounded())
            let height: CGFloat = useNotchCutout
                ? min(peekHeightRange.upperBound, max(peekHeightRange.lowerBound, notch.razorCompactHeight + 60))
                : defaultPeekHeight
            let originX = clampOriginX(centerX: targetCenterX, width: totalW, minX: minScreenX, maxX: maxScreenX)
            return EdgeDynamicIslandLayout(
                state: .peek,
                frame: CGRect(x: originX, y: topY - height, width: totalW, height: height),
                flareHeight: flareH,
                flareReach: flareR,
                cornerRadius: 22,
                isMinimizedBreathingStrip: false,
                notchCutoutWidth: notchW,
                notchCutoutHeight: useNotchCutout ? notch.razorCompactHeight : 0
            )

        case .expanded:
            // Click / drag-in full expansion (128–144pt tall) with full top skin banner + staged files + quick-send + Top Shelf
            let flareH: CGFloat = 26
            let flareR: CGFloat = 20
            let notchW = useNotchCutout ? notch.physicalNotchWidth : 0
            let bodyW: CGFloat = useNotchCutout ? (notchW + 600) : 768
            let totalW = min(maxAllowedWidth, (bodyW + flareH * 2).rounded())
            let height: CGFloat = useNotchCutout
                ? min(expandedHeightRange.upperBound, max(expandedHeightRange.lowerBound, notch.razorCompactHeight + 104))
                : defaultExpandedHeight
            let originX = clampOriginX(centerX: targetCenterX, width: totalW, minX: minScreenX, maxX: maxScreenX)
            return EdgeDynamicIslandLayout(
                state: .expanded,
                frame: CGRect(x: originX, y: topY - height, width: totalW, height: height),
                flareHeight: flareH,
                flareReach: flareR,
                cornerRadius: 24,
                isMinimizedBreathingStrip: false,
                notchCutoutWidth: notchW,
                notchCutoutHeight: useNotchCutout ? notch.razorCompactHeight : 0
            )
        }
    }

    public static func clampHorizontalOffset(
        _ rawOffset: CGFloat,
        state: EdgeDynamicIslandExpansionState,
        notch: EdgeNotchSpec,
        telemetry: EdgeDynamicIslandTelemetrySnapshot = EdgeDynamicIslandTelemetrySnapshot(),
        autoHideOnNonNotch: Bool = false,
        snapToCenter: Bool = false
    ) -> CGFloat {
        let sanitized: CGFloat = rawOffset.isFinite ? rawOffset : 0
        if snapToCenter && abs(sanitized) <= centerSnapThreshold {
            return 0
        }
        let layout = resolveLayout(
            state: state,
            notch: notch,
            telemetry: telemetry,
            autoHideOnNonNotch: autoHideOnNonNotch,
            horizontalOffset: sanitized
        )
        return layout.effectiveHorizontalOffset(relativeTo: notch)
    }

    private static func clampOriginX(centerX: CGFloat, width: CGFloat, minX: CGFloat, maxX: CGFloat) -> CGFloat {
        let ideal = (centerX - width * 0.5).rounded()
        return min(max(ideal, minX), max(minX, maxX - width))
    }
}
