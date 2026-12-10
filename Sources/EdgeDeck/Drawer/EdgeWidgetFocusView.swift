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
    /// Pure session-only single-widget detail focus ID (never persisted to disk).
    @Published public var focusedDetailWidgetID: String?
    /// Pure session-only search query shared with the Esc exit chain.
    @Published public var searchText: String = ""
    /// Session-only customize/settings mode flag shared with the Esc exit chain.
    @Published public var isCustomizing: Bool = false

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

    /// Opens a single widget in full-width, full-height focus detail view.
    public func openDetailFocus(id: String) {
        pendingTask?.cancel()
        pendingTask = nil
        forcedHoverID = nil
        isCustomizing = false
        focusedDetailWidgetID = id
    }

    /// Exits single-widget focus detail view cleanly back to the Bento deck / list.
    public func exitDetailFocus() {
        focusedDetailWidgetID = nil
    }

    /// Executes the 4-level Escape exit chain:
    /// 1. Clear search query -> 2. Exit detail focus -> 3. Exit customize -> 4. Signal drawer close.
    /// Returns `true` if handled internally, `false` if the drawer controller should hide the panel.
    public func handleEscapeKey() -> Bool {
        switch EdgeDrawerEscapeAction.resolve(
            searchText: searchText,
            focusedDetailWidgetID: focusedDetailWidgetID,
            isCustomizing: isCustomizing
        ) {
        case .clearSearch:
            searchText = ""
            return true
        case .exitDetailFocus:
            focusedDetailWidgetID = nil
            return true
        case .exitCustomizing:
            isCustomizing = false
            return true
        case .closeDrawer:
            return false
        }
    }

    /// Synchronously collapses all transient hover/latched widgets and cancels any pending tasks.
    /// Call immediately when bulk-collapsing or resetting hover focus.
    public func resetImmediately() {
        pendingTask?.cancel()
        pendingTask = nil
        forcedHoverID = nil
        focusedDetailWidgetID = nil
        _ = stateMachine.resetImmediately()
    }

    /// Full session reset called when the drawer panel hides so reopen starts cleanly at the deck.
    public func resetForDrawerHide() {
        searchText = ""
        isCustomizing = false
        resetImmediately()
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

// MARK: - Focus-Mode Widget Row (Pure Click-to-Expand, Zero Hover-Expand, Zero Accordions)

/// High-density widget row supporting both `.cards` and `.hairline` (极简三线框) surfaces:
/// - Compact `36pt` 1-line summary header: `[drag handle] [14pt icon] [title] [top-pin mark] ... [metric]`
/// - Hovering the header only updates subtle tint and reveals 1 unambiguous top-pin (`arrow.up.to.line`) button
/// - Pure click-to-expand with `.easeOut(duration: 0.20)` and zero hover-expand timers
/// - Full right-click `.contextMenu` for expand/collapse, top-pin toggle, reorder, and bulk collapse.
public struct EdgeFocusWidgetRow<ExpandedContent: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin
    @Environment(\.edgeSurfaceStyle) private var surfaceStyle

    public let widgetID: String
    public let symbol: String
    public let logoImage: NSImage?
    public let title: String
    public let metricText: String
    public let metricTone: String?
    public let preference: EdgeWidgetFocusItemPreference
    public let isExpanded: Bool
    public let showTopDivider: Bool
    public let showBottomDivider: Bool
    public let canMoveUp: Bool
    public let canMoveDown: Bool
    public let onClickHeader: @MainActor () -> Void
    public let onTogglePin: @MainActor () -> Void
    public let onMoveUp: @MainActor () -> Void
    public let onMoveDown: @MainActor () -> Void
    public let onCollapseAll: @MainActor () -> Void
    public let onCollapseUnpinned: @MainActor () -> Void
    public let onOpenDetailFocus: (@MainActor () -> Void)?
    private let expandedContent: (_ isExpanded: Bool) -> ExpandedContent

    @State private var isHeaderHovered = false

    public init(
        widgetID: String,
        symbol: String,
        logoImage: NSImage? = nil,
        title: String,
        metricText: String,
        metricTone: String? = nil,
        preference: EdgeWidgetFocusItemPreference,
        isExpanded: Bool,
        showTopDivider: Bool = false,
        showBottomDivider: Bool = true,
        canMoveUp: Bool,
        canMoveDown: Bool,
        onClickHeader: @escaping @MainActor () -> Void,
        onTogglePin: @escaping @MainActor () -> Void,
        onMoveUp: @escaping @MainActor () -> Void,
        onMoveDown: @escaping @MainActor () -> Void,
        onCollapseAll: @escaping @MainActor () -> Void = {},
        onCollapseUnpinned: @escaping @MainActor () -> Void = {},
        onOpenDetailFocus: (@MainActor () -> Void)? = nil,
        @ViewBuilder expandedContent: @escaping (_ isExpanded: Bool) -> ExpandedContent
    ) {
        self.widgetID = widgetID
        self.symbol = symbol
        self.logoImage = logoImage
        self.title = title
        self.metricText = metricText
        self.metricTone = metricTone
        self.preference = preference
        self.isExpanded = isExpanded
        self.showTopDivider = showTopDivider
        self.showBottomDivider = showBottomDivider
        self.canMoveUp = canMoveUp
        self.canMoveDown = canMoveDown
        self.onClickHeader = onClickHeader
        self.onTogglePin = onTogglePin
        self.onMoveUp = onMoveUp
        self.onMoveDown = onMoveDown
        self.onCollapseAll = onCollapseAll
        self.onCollapseUnpinned = onCollapseUnpinned
        self.onOpenDetailFocus = onOpenDetailFocus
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
                }
            }
        }
        .background(hoverTint)
        .contentShape(Rectangle())
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.14)) {
                isHeaderHovered = hovering
            }
        }
        .contextMenu {
            if let onOpenDetailFocus {
                Button("专注全卡查看") {
                    onOpenDetailFocus()
                }
            }
            Button(isExpanded ? "收起卡片" : "展开卡片") {
                onClickHeader()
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
            Divider()
            Button("全部收起") {
                onCollapseAll()
            }
            Button("仅保留置顶展开") {
                onCollapseUnpinned()
            }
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

        return HStack(spacing: 6) {
            Button(action: onClickHeader) {
                HStack(spacing: 6) {
                    Image(systemName: "line.3.horizontal")
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(tokens.secondaryText.opacity(isHeaderHovered ? 0.85 : 0.32))
                        .frame(width: 11, height: 14)

                    if let logoImage {
                        Image(nsImage: logoImage)
                            .interpolation(.high)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 17, height: 17)
                    } else {
                        Image(systemName: symbol)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(tokens.accent)
                            .frame(width: 14, height: 14)
                    }

                    Text(title)
                        .font(.system(size: 12, weight: isExpanded ? .semibold : .medium))
                        .tracking(-0.15)
                        .foregroundStyle(tokens.primaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    if preference.isPinned {
                        Image(systemName: "arrow.up.to.line")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(tokens.accent.opacity(0.8))
                            .help("已置顶")
                    }

                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isHeaderHovered {
                Button(action: onTogglePin) {
                    Image(systemName: "arrow.up.to.line")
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
}
