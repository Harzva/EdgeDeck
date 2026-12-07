import AppKit
import CoreGraphics
import Foundation

/// Progressive 3-state single-row horizontal expansion lifecycle for EdgeDeck's flat top Dynamic Island
/// (Option A: Flush Bezel Razor Strip, strictly `<= 42pt` vertical height across all states).
public enum EdgeDynamicIslandExpansionState: String, CaseIterable, Codable, Identifiable, Sendable {
    /// Flush 28pt (or hardware-notch-aligned) razor strip with minimal Drop readiness indicator.
    case compact
    /// Hover / drag-over single-row horizontal expansion (~490–560pt wide, <= 38pt tall) with active Drop slot & quick-relay targets.
    case peek
    /// Click-expanded single-row wide horizontal ribbon (~710–760pt wide, <= 42pt tall) with Drop slot, recent stashed drops & relay chips.
    case expanded

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .compact: return "贴顶极薄刃条"
        case .peek: return "单行空投展开"
        case .expanded: return "宽幅空投工作带"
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

    /// Flush razor height matching the physical notch or macOS menu bar strip (`28–36pt`).
    public var razorCompactHeight: CGFloat {
        if hasHardwareNotch {
            return max(28, min(36, safeAreaTopInset.rounded()))
        }
        return 28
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

/// Pure deterministic layout resolver for the Pure Option A Flush Razor Dynamic Island.
/// Hard design invariant: ALL states remain strictly single-row flat (`frame.height <= 42pt`),
/// flush `0pt` against `screenFrame.maxY`, expanding ONLY horizontally.
public enum EdgeDynamicIslandGeometry {
    /// Hard vertical height ceiling guaranteed across `.compact`, `.peek`, and `.expanded`.
    public static let maxFlatHeight: CGFloat = 42
    /// Default compact razor height on standard non-notch displays.
    public static let defaultCompactRazorHeight: CGFloat = 28

    public static func resolveLayout(
        state: EdgeDynamicIslandExpansionState,
        notch: EdgeNotchSpec,
        telemetry: EdgeDynamicIslandTelemetrySnapshot = EdgeDynamicIslandTelemetrySnapshot(),
        autoHideOnNonNotch: Bool = false
    ) -> EdgeDynamicIslandLayout {
        let topY = notch.screenFrame.maxY
        let centerX = notch.notchCenterX
        let minScreenX = notch.screenFrame.minX + 16
        let maxScreenX = notch.screenFrame.maxX - 16
        let maxAllowedWidth = max(180, maxScreenX - minScreenX)

        switch state {
        case .compact:
            if notch.hasHardwareNotch {
                let baseNotchW = notch.physicalNotchWidth
                let earAllowance: CGFloat
                if telemetry.isTendederoRunning && !telemetry.hasLiveActivity {
                    earAllowance = 64
                } else if telemetry.stashedDropCount > 0 {
                    earAllowance = 156
                } else {
                    earAllowance = 136
                }
                let flareH: CGFloat = 14
                let flareR: CGFloat = 10
                let totalW = min(maxAllowedWidth, (baseNotchW + earAllowance + flareH * 2).rounded())
                let height = min(maxFlatHeight, notch.razorCompactHeight)
                let originX = clampOriginX(centerX: centerX, width: totalW, minX: minScreenX, maxX: maxScreenX)
                return EdgeDynamicIslandLayout(
                    state: .compact,
                    frame: CGRect(x: originX, y: topY - height, width: totalW, height: height),
                    flareHeight: flareH,
                    flareReach: flareR,
                    cornerRadius: 13,
                    isMinimizedBreathingStrip: false,
                    notchCutoutWidth: baseNotchW,
                    notchCutoutHeight: height
                )
            } else {
                let shouldMinimize = autoHideOnNonNotch && !telemetry.hasLiveActivity
                if shouldMinimize {
                    let w: CGFloat = 112
                    let h: CGFloat = 6
                    let originX = clampOriginX(centerX: centerX, width: w, minX: minScreenX, maxX: maxScreenX)
                    return EdgeDynamicIslandLayout(
                        state: .compact,
                        frame: CGRect(x: originX, y: topY - h, width: w, height: h),
                        flareHeight: 4,
                        flareReach: 3,
                        cornerRadius: 3,
                        isMinimizedBreathingStrip: true
                    )
                }
                let bodyW: CGFloat = telemetry.isTendederoRunning && !telemetry.hasLiveActivity
                    ? 172
                    : (telemetry.stashedDropCount > 0 ? 236 : 204)
                let flareH: CGFloat = 14
                let totalW = min(maxAllowedWidth, bodyW + flareH * 2)
                let height: CGFloat = defaultCompactRazorHeight
                let originX = clampOriginX(centerX: centerX, width: totalW, minX: minScreenX, maxX: maxScreenX)
                return EdgeDynamicIslandLayout(
                    state: .compact,
                    frame: CGRect(x: originX, y: topY - height, width: totalW, height: height),
                    flareHeight: flareH,
                    flareReach: 10,
                    cornerRadius: 13,
                    isMinimizedBreathingStrip: false
                )
            }

        case .peek:
            // Strictly single-row flat horizontal expansion (36pt tall on standard screens, <= 38pt on notch screens)
            let flareH: CGFloat = 18
            let flareR: CGFloat = 13
            let notchW = notch.hasHardwareNotch ? notch.physicalNotchWidth : 0
            let bodyW: CGFloat = notch.hasHardwareNotch ? (notchW + 372) : 492
            let totalW = min(maxAllowedWidth, (bodyW + flareH * 2).rounded())
            let height: CGFloat = notch.hasHardwareNotch
                ? min(38, max(36, notch.razorCompactHeight + 2))
                : 36
            let originX = clampOriginX(centerX: centerX, width: totalW, minX: minScreenX, maxX: maxScreenX)
            return EdgeDynamicIslandLayout(
                state: .peek,
                frame: CGRect(x: originX, y: topY - height, width: totalW, height: height),
                flareHeight: flareH,
                flareReach: flareR,
                cornerRadius: 16,
                isMinimizedBreathingStrip: false,
                notchCutoutWidth: notchW,
                notchCutoutHeight: notch.hasHardwareNotch ? notch.razorCompactHeight : 0
            )

        case .expanded:
            // Strictly single-row wide horizontal ribbon (40pt tall on standard screens, hard capped at <= 42pt!)
            let flareH: CGFloat = 20
            let flareR: CGFloat = 15
            let notchW = notch.hasHardwareNotch ? notch.physicalNotchWidth : 0
            let bodyW: CGFloat = notch.hasHardwareNotch ? (notchW + 568) : 716
            let totalW = min(maxAllowedWidth, (bodyW + flareH * 2).rounded())
            let height: CGFloat = notch.hasHardwareNotch
                ? min(maxFlatHeight, max(40, notch.razorCompactHeight + 4))
                : 40
            let originX = clampOriginX(centerX: centerX, width: totalW, minX: minScreenX, maxX: maxScreenX)
            return EdgeDynamicIslandLayout(
                state: .expanded,
                frame: CGRect(x: originX, y: topY - height, width: totalW, height: height),
                flareHeight: flareH,
                flareReach: flareR,
                cornerRadius: 18,
                isMinimizedBreathingStrip: false,
                notchCutoutWidth: notchW,
                notchCutoutHeight: notch.hasHardwareNotch ? notch.razorCompactHeight : 0
            )
        }
    }

    private static func clampOriginX(centerX: CGFloat, width: CGFloat, minX: CGFloat, maxX: CGFloat) -> CGFloat {
        let ideal = (centerX - width * 0.5).rounded()
        return min(max(ideal, minX), max(minX, maxX - width))
    }
}
