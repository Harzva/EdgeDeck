import AppKit
import EdgeDeckCore
import SwiftUI

// MARK: - Focus-Mode Coordinator (Pure Swift Concurrency Task.sleep, Zero Polling Timers)

/// Drives the right-sidebar Focus-Mode Monotonic Prefix Latch state machine on `@MainActor`
/// using structured `Task.sleep` cancellation (zero background polling, zero idle CPU).
@MainActor
public final class EdgeWidgetFocusCoordinator: ObservableObject {
    @Published public private(set) var stateMachine: EdgeWidgetFocusStateMachine
    @Published public private(set) var forcedHoverID: String?

    private var pendingTask: Task<Void, Never>?
    private let sleepNanoseconds: @Sendable (UInt64) async throws -> Void
    private var latestOrderedIDs: [String] = []
    private var latestPreferences: [String: EdgeWidgetFocusItemPreference] = [:]

    public init(
        orderedIDs: [String] = [],
        sleepNanoseconds: @escaping @Sendable (UInt64) async throws -> Void = {
            try await Task.sleep(nanoseconds: $0)
        }
    ) {
        self.stateMachine = EdgeWidgetFocusStateMachine(orderedIDs: orderedIDs)
        self.sleepNanoseconds = sleepNanoseconds
        self.latestOrderedIDs = orderedIDs
    }

    public func isExpanded(id: String, preference: EdgeWidgetFocusItemPreference) -> Bool {
        if forcedHoverID == id {
            return true
        }
        return stateMachine.isExpanded(id: id, preference: preference)
    }

    public func isTransientlyExpanded(id: String) -> Bool {
        forcedHoverID == id
            || stateMachine.activeHoverID == id
            || stateMachine.latchedAboveIDs.contains(id)
    }

    public func pointerEnteredWidget(
        id: String,
        orderedIDs: [String],
        preferences: [String: EdgeWidgetFocusItemPreference]
    ) {
        latestOrderedIDs = orderedIDs
        latestPreferences = preferences
        if forcedHoverID != nil && forcedHoverID != id {
            forcedHoverID = nil
        }
        let action = stateMachine.pointerEnteredWidget(
            id: id,
            orderedIDs: orderedIDs,
            preferences: preferences
        )
        handle(action)
    }

    public func pointerExitedWidget(id: String) {
        let action = stateMachine.pointerExitedWidget(id: id)
        handle(action)
    }

    public func pointerExitedContainer() {
        let action = stateMachine.pointerExitedContainer()
        handle(action)
    }

    /// Toggles explicit click expansion on a `.hover` widget cleanly without waiting for dwell.
    public func toggleClickExpand(
        id: String,
        orderedIDs: [String],
        preferences: [String: EdgeWidgetFocusItemPreference]
    ) {
        latestOrderedIDs = orderedIDs
        latestPreferences = preferences
        let pref = preferences[id] ?? EdgeWidgetFocusItemPreference(id: id)
        guard pref.expandPolicy == .hover else { return }

        pendingTask?.cancel()
        pendingTask = nil

        if isExpanded(id: id, preference: pref) {
            if forcedHoverID == id {
                forcedHoverID = nil
            }
            if stateMachine.activeHoverID == id || stateMachine.latchedAboveIDs.contains(id) {
                _ = stateMachine.resetImmediately()
            }
        } else {
            forcedHoverID = id
        }
    }

    /// Deterministically expands a single hover-policy widget for Retina visual QA (`--focus-hover-id`).
    public func applySnapshotFocusHover(
        id: String?,
        orderedIDs: [String],
        preferences: [String: EdgeWidgetFocusItemPreference]
    ) {
        pendingTask?.cancel()
        pendingTask = nil
        latestOrderedIDs = orderedIDs
        latestPreferences = preferences
        _ = stateMachine.resetImmediately()
        forcedHoverID = id
    }

    public func unlatchOffscreenAbove(id: String) {
        _ = stateMachine.unlatchOffscreenAbove(id: id)
    }

    /// Synchronously collapses all transient hover/latched widgets and cancels any pending tasks.
    /// Call immediately when the drawer hides so reopen starts spotless with zero stale timers.
    public func resetImmediately() {
        pendingTask?.cancel()
        pendingTask = nil
        forcedHoverID = nil
        _ = stateMachine.resetImmediately()
    }

    private func handle(_ action: EdgeWidgetFocusAction) {
        switch action {
        case .none:
            break

        case .cancelTimers:
            pendingTask?.cancel()
            pendingTask = nil

        case let .scheduleHoverDwell(id, generation, delayMs):
            pendingTask?.cancel()
            let sleeper = sleepNanoseconds
            let nanos = UInt64(max(0, delayMs)) * 1_000_000
            pendingTask = Task { @MainActor [weak self] in
                do {
                    try await sleeper(nanos)
                } catch {
                    return
                }
                guard !Task.isCancelled, let self else { return }
                let ordered = self.latestOrderedIDs
                let prefs = self.latestPreferences
                let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.20)) {
                    _ = self.stateMachine.hoverDwellFired(
                        id: id,
                        generation: generation,
                        orderedIDs: ordered,
                        preferences: prefs
                    )
                }
            }

        case let .scheduleExitGrace(generation, delayMs):
            pendingTask?.cancel()
            let sleeper = sleepNanoseconds
            let nanos = UInt64(max(0, delayMs)) * 1_000_000
            pendingTask = Task { @MainActor [weak self] in
                do {
                    try await sleeper(nanos)
                } catch {
                    return
                }
                guard !Task.isCancelled, let self else { return }
                let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.20)) {
                    _ = self.stateMachine.exitGraceFired(generation: generation)
                }
            }
        }
    }
}

// MARK: - Focus-Mode Widget Row (Zero Accordions, Zero Left Chevron/Triangle)

/// High-density Focus-Mode widget row supporting both `.cards` and `.hairline` (极简三线框) surfaces:
/// - Compact `36–38pt` 1-line summary header: `[14pt icon] [title] [8pt pin mark] ... [metric]`
/// - Hovering the header smoothly reveals ONLY 2 ghost buttons: `[固定/悬停]` + `[Pin 置顶]`
/// - Expanded body transitions with `.easeOut(duration: 0.20)` and includes a subtle mini-bar with `[↑]` / `[↓]`
/// - Full right-click `.contextMenu` for policy toggle, pin toggle, and intra-partition reorder.
public struct EdgeFocusWidgetRow<ExpandedContent: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin
    @Environment(\.edgeSurfaceStyle) private var surfaceStyle

    public let widgetID: String
    public let symbol: String
    public let title: String
    public let metricText: String
    public let metricTone: String?
    public let preference: EdgeWidgetFocusItemPreference
    public let isExpanded: Bool
    public let showTopDivider: Bool
    public let showBottomDivider: Bool
    public let canMoveUp: Bool
    public let canMoveDown: Bool
    public let onHoverChange: @MainActor (Bool) -> Void
    public let onClickHeader: @MainActor () -> Void
    public let onToggleExpandPolicy: @MainActor () -> Void
    public let onTogglePin: @MainActor () -> Void
    public let onMoveUp: @MainActor () -> Void
    public let onMoveDown: @MainActor () -> Void
    private let expandedContent: (_ isExpanded: Bool) -> ExpandedContent

    @State private var isHeaderHovered = false

    public init(
        widgetID: String,
        symbol: String,
        title: String,
        metricText: String,
        metricTone: String? = nil,
        preference: EdgeWidgetFocusItemPreference,
        isExpanded: Bool,
        showTopDivider: Bool = false,
        showBottomDivider: Bool = true,
        canMoveUp: Bool,
        canMoveDown: Bool,
        onHoverChange: @escaping @MainActor (Bool) -> Void,
        onClickHeader: @escaping @MainActor () -> Void,
        onToggleExpandPolicy: @escaping @MainActor () -> Void,
        onTogglePin: @escaping @MainActor () -> Void,
        onMoveUp: @escaping @MainActor () -> Void,
        onMoveDown: @escaping @MainActor () -> Void,
        @ViewBuilder expandedContent: @escaping (_ isExpanded: Bool) -> ExpandedContent
    ) {
        self.widgetID = widgetID
        self.symbol = symbol
        self.title = title
        self.metricText = metricText
        self.metricTone = metricTone
        self.preference = preference
        self.isExpanded = isExpanded
        self.showTopDivider = showTopDivider
        self.showBottomDivider = showBottomDivider
        self.canMoveUp = canMoveUp
        self.canMoveDown = canMoveDown
        self.onHoverChange = onHoverChange
        self.onClickHeader = onClickHeader
        self.onToggleExpandPolicy = onToggleExpandPolicy
        self.onTogglePin = onTogglePin
        self.onMoveUp = onMoveUp
        self.onMoveDown = onMoveDown
        self.expandedContent = expandedContent
    }

    private var tokens: EdgeSkinTokens {
        EdgeChromePalette.tokens(
            for: appearanceMode,
            activeSkin: activeSkin,
            colorScheme: colorScheme
        )
    }

    public var body: some View {
        let tokens = self.tokens
        let hoverTint: Color = {
            guard surfaceStyle == .hairline, isHeaderHovered else { return .clear }
            return tokens.primaryText.opacity(tokens.isDark ? 0.055 : 0.048)
        }()

        EdgeDeckSectionContainer(
            cornerRadius: isExpanded ? EdgeArchitecturalMetrics.defaultInnerCardRadius : 13,
            cardPadding: isExpanded ? 12 : 0,
            hairlineHorizontalPadding: 12,
            hairlineVerticalPadding: isExpanded ? 8 : 0,
            isFocused: isHeaderHovered,
            isExpanded: isExpanded,
            showTopDivider: showTopDivider,
            showBottomDivider: showBottomDivider,
            dividerInset: 12
        ) {
            VStack(alignment: .leading, spacing: isExpanded ? 8 : 0) {
                compactHeaderRow(tokens: tokens)
                    .padding(.horizontal, surfaceStyle == .cards && !isExpanded ? 11 : 0)

                if isExpanded {
                    expandedContent(true)
                        .transition(.opacity)

                    expandedMiniFooterBar(tokens: tokens)
                }
            }
        }
        .background(hoverTint)
        .contentShape(Rectangle())
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.14)) {
                isHeaderHovered = hovering
            }
            onHoverChange(hovering)
        }
        .contextMenu {
            Button(preference.expandPolicy == .pinnedOpen ? "切换为悬停展开" : "切换为固定展开") {
                onToggleExpandPolicy()
            }
            Button(preference.isPinned ? "取消置顶" : "置顶到顶部") {
                onTogglePin()
            }
            Divider()
            Button("上移") {
                onMoveUp()
            }
            .disabled(!canMoveUp)
            Button("下移") {
                onMoveDown()
            }
            .disabled(!canMoveDown)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("edgedeck.focus.row.\(widgetID)")
    }

    private func compactHeaderRow(tokens: EdgeSkinTokens) -> some View {
        let metricColor: Color = {
            if let metricTone, !metricTone.isEmpty {
                return EdgeChromePalette.toneColor(metricTone, for: tokens)
            }
            return tokens.secondaryText
        }()

        return HStack(spacing: 7) {
            Button(action: onClickHeader) {
                HStack(spacing: 7) {
                    Image(systemName: symbol)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(tokens.accent)
                        .frame(width: 16, height: 16)

                    Text(title)
                        .font(.system(size: 12, weight: isExpanded ? .semibold : .medium))
                        .tracking(-0.15)
                        .foregroundStyle(tokens.primaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    if preference.isPinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 8, weight: .semibold))
                            .foregroundStyle(tokens.accent.opacity(0.75))
                            .help("已置顶")
                    }

                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isHeaderHovered {
                HStack(spacing: 3) {
                    Button(action: onToggleExpandPolicy) {
                        Image(systemName: preference.expandPolicy == .pinnedOpen ? "lock.fill" : "hand.point.up.left")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(
                                preference.expandPolicy == .pinnedOpen ? tokens.accent : tokens.secondaryText
                            )
                            .frame(width: 22, height: 22)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(
                                        preference.expandPolicy == .pinnedOpen
                                            ? tokens.accent.opacity(tokens.isDark ? 0.18 : 0.12)
                                            : tokens.subtleSurface
                                    )
                            )
                    }
                    .buttonStyle(.plain)
                    .help(preference.expandPolicy == .pinnedOpen ? "固定展开（点击切换为悬停展开）" : "悬停展开（点击切换为固定展开）")
                    .accessibilityIdentifier("edgedeck.focus.policy.\(widgetID)")

                    Button(action: onTogglePin) {
                        Image(systemName: preference.isPinned ? "pin.fill" : "pin")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(preference.isPinned ? tokens.accent : tokens.secondaryText)
                            .frame(width: 22, height: 22)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(
                                        preference.isPinned
                                            ? tokens.accent.opacity(tokens.isDark ? 0.18 : 0.12)
                                            : tokens.subtleSurface
                                    )
                            )
                    }
                    .buttonStyle(.plain)
                    .help(preference.isPinned ? "取消置顶" : "置顶到顶部")
                    .accessibilityIdentifier("edgedeck.focus.pin.\(widgetID)")
                }
                .transition(.opacity)
            } else if !metricText.isEmpty {
                Text(metricText)
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(metricColor)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .transition(.opacity)
            }
        }
        .frame(minHeight: isExpanded ? 24 : 36)
    }

    private func expandedMiniFooterBar(tokens: EdgeSkinTokens) -> some View {
        HStack(spacing: 6) {
            Text(preference.expandPolicy == .pinnedOpen ? "固定展开" : "悬停聚焦")
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(tokens.tertiaryText)

            if preference.isPinned {
                Text("· 已置顶")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(tokens.accent.opacity(0.85))
            }

            Spacer(minLength: 4)

            if canMoveUp || canMoveDown {
                HStack(spacing: 2) {
                    Button(action: onMoveUp) {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(canMoveUp ? tokens.secondaryText : tokens.tertiaryText.opacity(0.35))
                            .frame(width: 18, height: 18)
                    }
                    .buttonStyle(.plain)
                    .disabled(!canMoveUp)
                    .help("分区内上移")

                    Button(action: onMoveDown) {
                        Image(systemName: "arrow.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(canMoveDown ? tokens.secondaryText : tokens.tertiaryText.opacity(0.35))
                            .frame(width: 18, height: 18)
                    }
                    .buttonStyle(.plain)
                    .disabled(!canMoveDown)
                    .help("分区内下移")
                }
            }
        }
        .padding(.top, 2)
    }
}
