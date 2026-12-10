import AppKit
import CoreGraphics
import Foundation

/// Progressive 3-state tiered expansion lifecycle for EdgeDeck's top-pinned Dynamic Island:
/// - `.compact` (`36–40pt`): Restrained top razor pill with circular character avatar badge & neon ring.
/// - `.peek` (`88–100pt`): Hover liquid expansion revealing the top character skin banner artwork,
///   current skin / tri-edge set header, drop slot & quick-send pills.
/// - `.expanded` (`128–144pt`): Click / drag-in expansion revealing full top skin banner artwork,
///   staged files preview list, expanded quick-send targets & one-click `Top Shelf` trigger.
public enum EdgeDynamicIslandExpansionState: String, CaseIterable, Codable, Identifiable, Sendable {
    /// Restrained top-pinned strip (`36–40pt`) with circular character avatar badge & Drop indicator.
    case compact
    /// Hover fluid liquid expansion (`88–100pt`) revealing top skin banner artwork, Drop slot & quick-send pills.
    case peek
    /// Click / drag-in full expansion (`128–144pt`) with top skin banner, staged files list, quick-send & Top Shelf button.
    case expanded

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .compact: return "贴顶灵动头像条"
        case .peek: return "悬停皮肤展开态"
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

    /// Restrained compact strip height matching the physical notch or macOS top bar (`36–40pt`).
    public var razorCompactHeight: CGFloat {
        if hasHardwareNotch {
            return max(36, min(40, safeAreaTopInset.rounded() + 4))
        }
        return 38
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
                visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875),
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
/// - Strictly increasing tiered heights: `.compact` (`36–40pt`) < `.peek` (`88–100pt`) < `.expanded` (`128–144pt`).
/// - Hardware notch avoidance: centered layouts on MacBook Notch displays preserve `notchCutoutWidth` & `notchCutoutHeight`
///   so interactive controls never collide with the camera housing.
public enum EdgeDynamicIslandGeometry {
    /// Allowed height range for `.compact` (restrained avatar badge pill).
    public static let compactHeightRange: ClosedRange<CGFloat> = 36...40
    /// Allowed height range for `.peek` (hover character skin banner reveal).
    public static let peekHeightRange: ClosedRange<CGFloat> = 88...100
    /// Allowed height range for `.expanded` (full top skin banner + staged files + Top Shelf).
    public static let expandedHeightRange: ClosedRange<CGFloat> = 128...144
    /// Default compact height on standard non-notch displays (`38pt`, within `36–40pt`).
    public static let defaultCompactRazorHeight: CGFloat = 38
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
            if useNotchCutout {
                let baseNotchW = notch.physicalNotchWidth
                let earAllowance: CGFloat
                if telemetry.isTendederoRunning && !telemetry.hasLiveActivity {
                    earAllowance = 112
                } else if telemetry.stashedDropCount > 0 {
                    earAllowance = 232
                } else {
                    earAllowance = 208
                }
                let flareH: CGFloat = 18
                let flareR: CGFloat = 13
                let totalW = min(maxAllowedWidth, (baseNotchW + earAllowance + flareH * 2).rounded())
                let height = min(compactHeightRange.upperBound, max(compactHeightRange.lowerBound, notch.razorCompactHeight))
                let originX = clampOriginX(centerX: targetCenterX, width: totalW, minX: minScreenX, maxX: maxScreenX)
                return EdgeDynamicIslandLayout(
                    state: .compact,
                    frame: CGRect(x: originX, y: topY - height, width: totalW, height: height),
                    flareHeight: flareH,
                    flareReach: flareR,
                    cornerRadius: 17,
                    isMinimizedBreathingStrip: false,
                    notchCutoutWidth: baseNotchW,
                    notchCutoutHeight: height
                )
            } else {
                let shouldMinimize = autoHideOnNonNotch && !telemetry.hasLiveActivity
                if shouldMinimize {
                    let w: CGFloat = 148
                    let h: CGFloat = 8
                    let originX = clampOriginX(centerX: targetCenterX, width: w, minX: minScreenX, maxX: maxScreenX)
                    return EdgeDynamicIslandLayout(
                        state: .compact,
                        frame: CGRect(x: originX, y: topY - h, width: w, height: h),
                        flareHeight: 5,
                        flareReach: 4,
                        cornerRadius: 4,
                        isMinimizedBreathingStrip: true
                    )
                }
                let bodyW: CGFloat = telemetry.isTendederoRunning && !telemetry.hasLiveActivity
                    ? 236
                    : (telemetry.stashedDropCount > 0 ? 328 : 292)
                let flareH: CGFloat = 18
                let totalW = min(maxAllowedWidth, bodyW + flareH * 2)
                let height: CGFloat = defaultCompactRazorHeight
                let originX = clampOriginX(centerX: targetCenterX, width: totalW, minX: minScreenX, maxX: maxScreenX)
                return EdgeDynamicIslandLayout(
                    state: .compact,
                    frame: CGRect(x: originX, y: topY - height, width: totalW, height: height),
                    flareHeight: flareH,
                    flareReach: 13,
                    cornerRadius: 17,
                    isMinimizedBreathingStrip: false
                )
            }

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
