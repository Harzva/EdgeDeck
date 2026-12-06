import CoreGraphics
import Foundation

/// Supported screen edges where EdgeDeck can dock its floating drawer.
public enum EdgeDockSide: String, CaseIterable, Codable, Identifiable, Sendable {
    case left
    case right
    case top

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .left: return "左侧"
        case .right: return "右侧"
        case .top: return "顶部"
        }
    }

    public var symbolName: String {
        switch self {
        case .left: return "sidebar.left"
        case .right: return "sidebar.right"
        case .top: return "rectangle.topthird.inset.filled"
        }
    }

    public var snapPromptTitle: String {
        switch self {
        case .left: return "停靠到左侧"
        case .right: return "停靠到右侧"
        case .top: return "停靠到顶部"
        }
    }

    public var isHorizontal: Bool {
        self == .top
    }

    public var isVertical: Bool {
        self == .left || self == .right
    }
}

/// Functional role assigned to an independent screen edge deck.
public enum EdgeSideRole: String, CaseIterable, Codable, Identifiable, Sendable {
    case workspaceDock
    case widgetDeck

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .workspaceDock: return "工作台与扩展坞"
        case .widgetDeck: return "组件与扩展甲板"
        }
    }

    public var symbolName: String {
        switch self {
        case .workspaceDock: return "macwindow.on.rectangle"
        case .widgetDeck: return "square.grid.2x2"
        }
    }
}

/// Independent per-edge deck configuration supporting dual/multi-side workspaces and widget decks.
public struct EdgeSideConfig: Codable, Equatable, Sendable {
    public static let expandedWidthRange: ClosedRange<CGFloat> = 320...1200
    public static let railWidthRange: ClosedRange<CGFloat> = 260...440
    public static let topRailWidthRange: ClosedRange<CGFloat> = 320...1200
    public static let defaultRailWidth: CGFloat = 328

    public var enabled: Bool
    public var role: EdgeSideRole
    public var edgeTriggerEnabled: Bool
    public var pinned: Bool
    public var expandedWidth: CGFloat
    public var railWidth: CGFloat

    public init(
        enabled: Bool,
        role: EdgeSideRole,
        edgeTriggerEnabled: Bool = true,
        pinned: Bool = false,
        expandedWidth: CGFloat = 356,
        railWidth: CGFloat = EdgeSideConfig.defaultRailWidth
    ) {
        self.enabled = enabled
        self.role = role
        self.edgeTriggerEnabled = edgeTriggerEnabled
        self.pinned = pinned
        self.expandedWidth = Self.clampExpandedWidth(expandedWidth)
        self.railWidth = Self.clamp(railWidth, to: 260...1200, fallback: Self.defaultRailWidth)
    }

    private enum CodingKeys: String, CodingKey {
        case enabled
        case role
        case edgeTriggerEnabled
        case pinned
        case expandedWidth
        case railWidth
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        let role = try container.decodeIfPresent(EdgeSideRole.self, forKey: .role) ?? .widgetDeck
        let edgeTriggerEnabled = try container.decodeIfPresent(Bool.self, forKey: .edgeTriggerEnabled) ?? true
        let pinned = try container.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
        let expandedWidth = try container.decodeIfPresent(CGFloat.self, forKey: .expandedWidth) ?? 356
        let railWidth = try container.decodeIfPresent(CGFloat.self, forKey: .railWidth) ?? Self.defaultRailWidth
        self.init(
            enabled: enabled,
            role: role,
            edgeTriggerEnabled: edgeTriggerEnabled,
            pinned: pinned,
            expandedWidth: expandedWidth,
            railWidth: railWidth
        )
    }

    public static func defaultConfig(for side: EdgeDockSide) -> EdgeSideConfig {
        switch side {
        case .left:
            return EdgeSideConfig(
                enabled: true,
                role: .workspaceDock,
                edgeTriggerEnabled: true,
                pinned: false,
                expandedWidth: 780,
                railWidth: 328
            )
        case .right:
            return EdgeSideConfig(
                enabled: true,
                role: .widgetDeck,
                edgeTriggerEnabled: true,
                pinned: false,
                expandedWidth: 356,
                railWidth: 356
            )
        case .top:
            return EdgeSideConfig(
                enabled: false,
                role: .widgetDeck,
                edgeTriggerEnabled: true,
                pinned: false,
                expandedWidth: 820,
                railWidth: 820
            )
        }
    }

    public func clamped(for side: EdgeDockSide) -> EdgeSideConfig {
        let railRange = side.isVertical ? Self.railWidthRange : Self.topRailWidthRange
        let defaultRail = Self.defaultConfig(for: side).railWidth
        return EdgeSideConfig(
            enabled: enabled,
            role: role,
            edgeTriggerEnabled: edgeTriggerEnabled,
            pinned: pinned,
            expandedWidth: Self.clampExpandedWidth(expandedWidth),
            railWidth: Self.clamp(railWidth, to: railRange, fallback: defaultRail)
        )
    }

    public static func clampExpandedWidth(_ value: CGFloat) -> CGFloat {
        clamp(value, to: expandedWidthRange, fallback: 356)
    }

    public static func clampRailWidth(_ value: CGFloat, for side: EdgeDockSide = .left) -> CGFloat {
        let range = side.isVertical ? railWidthRange : topRailWidthRange
        return clamp(value, to: range, fallback: defaultConfig(for: side).railWidth)
    }

    private static func clamp(
        _ value: CGFloat,
        to range: ClosedRange<CGFloat>,
        fallback: CGFloat
    ) -> CGFloat {
        guard value.isFinite else { return fallback }
        return min(max(value, range.lowerBound), range.upperBound)
    }
}
