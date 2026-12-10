import Foundation

/// Expansion behavior for an individual right-hand drawer widget in Focus Mode.
public enum EdgeWidgetExpandPolicy: String, CaseIterable, Codable, Equatable, Identifiable, Sendable {
    case hover
    case pinnedOpen

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .hover: return "已收起"
        case .pinnedOpen: return "已展开"
        }
    }
}

/// Persisted per-widget Focus Mode configuration (pin partition, expansion policy, intra-partition order).
public struct EdgeWidgetFocusItemPreference: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var isPinned: Bool
    public var expandPolicy: EdgeWidgetExpandPolicy
    public var sortOrder: Int

    public init(
        id: String,
        isPinned: Bool = false,
        expandPolicy: EdgeWidgetExpandPolicy = .hover,
        sortOrder: Int = 0
    ) {
        self.id = id
        self.isPinned = isPinned
        self.expandPolicy = expandPolicy
        self.sortOrder = sortOrder
    }
}

/// Explicit timer/side-effect instruction emitted by `EdgeWidgetFocusStateMachine`.
public enum EdgeWidgetFocusAction: Equatable, Sendable {
    case none
    case scheduleHoverDwell(id: String, generation: UInt64, delayMs: Int)
    case scheduleExitGrace(generation: UInt64, delayMs: Int)
    case cancelTimers
}

/// Pure, headless Monotonic Prefix Latch state machine for zero-jump (`Δy == 0pt`) right-sidebar focus mode.
public struct EdgeWidgetFocusStateMachine: Equatable, Sendable {
    public static let initialHoverDwellMs: Int = 125
    public static let switchHoverDwellMs: Int = 80
    public static let exitGraceMs: Int = 200

    public private(set) var activeHoverID: String?
    public private(set) var pendingHoverID: String?
    public private(set) var latchedAboveIDs: Set<String>
    public private(set) var orderedIDs: [String]
    public private(set) var timerGeneration: UInt64
    public private(set) var isExitGracePending: Bool

    public init(orderedIDs: [String] = []) {
        self.activeHoverID = nil
        self.pendingHoverID = nil
        self.latchedAboveIDs = []
        self.orderedIDs = orderedIDs
        self.timerGeneration = 0
        self.isExitGracePending = false
    }

    public var hasAnyTransientOpen: Bool {
        activeHoverID != nil || !latchedAboveIDs.isEmpty
    }

    public func isExpanded(id: String, preference: EdgeWidgetFocusItemPreference) -> Bool {
        preference.expandPolicy == .pinnedOpen
            || activeHoverID == id
            || latchedAboveIDs.contains(id)
    }

    public mutating func pointerEnteredWidget(
        id: String,
        orderedIDs: [String],
        preferences: [String: EdgeWidgetFocusItemPreference]
    ) -> EdgeWidgetFocusAction {
        syncOrderedIDs(orderedIDs)
        guard orderedIDs.contains(id) else {
            return cancelPendingIfNeeded()
        }

        if pendingHoverID == id && !isExitGracePending {
            return .none
        }

        if activeHoverID == id {
            return cancelPendingIfNeeded()
        }

        let targetIsPinnedOpen = preferences[id]?.expandPolicy == .pinnedOpen
        if targetIsPinnedOpen && !hasAnyTransientOpen {
            return cancelPendingIfNeeded()
        }

        let delayMs = hasAnyTransientOpen ? Self.switchHoverDwellMs : Self.initialHoverDwellMs
        timerGeneration &+= 1
        pendingHoverID = id
        isExitGracePending = false
        return .scheduleHoverDwell(id: id, generation: timerGeneration, delayMs: delayMs)
    }

    public mutating func pointerExitedWidget(id: String) -> EdgeWidgetFocusAction {
        guard pendingHoverID == id else { return .none }
        timerGeneration &+= 1
        pendingHoverID = nil
        return .cancelTimers
    }

    @discardableResult
    public mutating func hoverDwellFired(
        id: String,
        generation: UInt64,
        orderedIDs: [String],
        preferences: [String: EdgeWidgetFocusItemPreference]
    ) -> Bool {
        guard generation == timerGeneration, pendingHoverID == id else {
            return false
        }
        pendingHoverID = nil
        isExitGracePending = false
        syncOrderedIDs(orderedIDs)

        guard let newIndex = orderedIDs.firstIndex(of: id) else {
            return false
        }

        if let oldActive = activeHoverID,
           let oldIndex = orderedIDs.firstIndex(of: oldActive),
           newIndex > oldIndex,
           preferences[oldActive]?.expandPolicy != .pinnedOpen {
            // Moving downward: keep previous active widget latched above so newly hovered card has Δy == 0pt.
            latchedAboveIDs.insert(oldActive)
        }

        // Maintain monotonic prefix invariant: only transient widgets strictly above newIndex stay latched.
        latchedAboveIDs = latchedAboveIDs.filter { latchedID in
            guard let idx = orderedIDs.firstIndex(of: latchedID) else { return false }
            return idx < newIndex
        }

        let targetIsPinnedOpen = preferences[id]?.expandPolicy == .pinnedOpen
        activeHoverID = targetIsPinnedOpen ? nil : id
        return true
    }

    @discardableResult
    public mutating func unlatchOffscreenAbove(id: String) -> Bool {
        latchedAboveIDs.remove(id) != nil
    }

    public mutating func pointerExitedContainer() -> EdgeWidgetFocusAction {
        guard hasAnyTransientOpen else {
            return cancelPendingIfNeeded()
        }
        timerGeneration &+= 1
        pendingHoverID = nil
        isExitGracePending = true
        return .scheduleExitGrace(generation: timerGeneration, delayMs: Self.exitGraceMs)
    }

    @discardableResult
    public mutating func exitGraceFired(generation: UInt64) -> Bool {
        guard generation == timerGeneration, isExitGracePending else {
            return false
        }
        isExitGracePending = false
        pendingHoverID = nil
        activeHoverID = nil
        latchedAboveIDs.removeAll()
        return true
    }

    @discardableResult
    public mutating func resetImmediately() -> EdgeWidgetFocusAction {
        timerGeneration &+= 1
        activeHoverID = nil
        pendingHoverID = nil
        latchedAboveIDs.removeAll()
        isExitGracePending = false
        return .cancelTimers
    }

    private mutating func syncOrderedIDs(_ orderedIDs: [String]) {
        self.orderedIDs = orderedIDs
        let validSet = Set(orderedIDs)
        latchedAboveIDs = latchedAboveIDs.intersection(validSet)
        if let active = activeHoverID, !validSet.contains(active) {
            activeHoverID = nil
        }
    }

    private mutating func cancelPendingIfNeeded() -> EdgeWidgetFocusAction {
        guard pendingHoverID != nil || isExitGracePending else {
            return .none
        }
        timerGeneration &+= 1
        pendingHoverID = nil
        isExitGracePending = false
        return .cancelTimers
    }
}

/// Pure two-partition ordering (`[Pinned] + [Unpinned]`) and intra-partition mutation helpers.
public enum EdgeWidgetOrdering {
    /// Maximum number of pinned Hero cards simultaneously expanded full-width in Bento Grid mode.
    public static let maxPinnedHeroExpanded: Int = 2

    /// Returns `[Pinned sorted by sortOrder] + [Unpinned sorted by sortOrder]`.
    public static func orderedIDs(
        allIDs: [String],
        preferences: [String: EdgeWidgetFocusItemPreference],
        defaultOrder: [String] = []
    ) -> [String] {
        let (pinned, unpinned) = partitions(
            allIDs: allIDs,
            preferences: preferences,
            defaultOrder: defaultOrder
        )
        return pinned + unpinned
    }

    /// Pure mutation: toggles `isPinned` for `id` (or sets an explicit value) and normalizes
    /// contiguous `sortOrder` values within both Pinned and Unpinned partitions.
    public static func togglePin(
        id: String,
        allIDs: [String],
        preferences: [String: EdgeWidgetFocusItemPreference],
        defaultOrder: [String] = []
    ) -> [String: EdgeWidgetFocusItemPreference] {
        let currentlyPinned = preferences[id]?.isPinned ?? false
        return setPinned(
            id: id,
            isPinned: !currentlyPinned,
            allIDs: allIDs,
            preferences: preferences,
            defaultOrder: defaultOrder
        )
    }

    /// Pure mutation: sets `isPinned` for `id`, placing newly pinned items at the end of Pinned
    /// and newly unpinned items at the start of Unpinned, with contiguous intra-partition `sortOrder`.
    public static func setPinned(
        id: String,
        isPinned: Bool,
        allIDs: [String],
        preferences: [String: EdgeWidgetFocusItemPreference],
        defaultOrder: [String] = []
    ) -> [String: EdgeWidgetFocusItemPreference] {
        var result = preferences
        let scopeIDs = deduplicated(allIDs + [id])
        var (pinned, unpinned) = partitions(
            allIDs: scopeIDs,
            preferences: result,
            defaultOrder: defaultOrder
        )

        let existing = result[id] ?? EdgeWidgetFocusItemPreference(
            id: id,
            isPinned: false,
            expandPolicy: .hover,
            sortOrder: 0
        )

        if existing.isPinned == isPinned && result[id] != nil {
            return result
        }

        pinned.removeAll { $0 == id }
        unpinned.removeAll { $0 == id }
        if isPinned {
            pinned.append(id)
        } else {
            unpinned.insert(id, at: 0)
        }

        var updatedItem = existing
        updatedItem.isPinned = isPinned
        result[id] = updatedItem

        normalizeSortOrders(pinned: pinned, unpinned: unpinned, into: &result)
        return result
    }

    /// Pure mutation: toggles `expandPolicy` between `.hover` and `.pinnedOpen`.
    public static func toggleExpandPolicy(
        id: String,
        preferences: [String: EdgeWidgetFocusItemPreference]
    ) -> [String: EdgeWidgetFocusItemPreference] {
        let current = preferences[id] ?? EdgeWidgetFocusItemPreference(
            id: id,
            isPinned: false,
            expandPolicy: .hover,
            sortOrder: preferences.count
        )
        let nextPolicy: EdgeWidgetExpandPolicy = current.expandPolicy == .pinnedOpen ? .hover : .pinnedOpen
        return setExpandPolicy(id: id, policy: nextPolicy, preferences: preferences)
    }

    /// Pure mutation: sets `expandPolicy` for `id` without altering partition or order.
    public static func setExpandPolicy(
        id: String,
        policy: EdgeWidgetExpandPolicy,
        preferences: [String: EdgeWidgetFocusItemPreference]
    ) -> [String: EdgeWidgetFocusItemPreference] {
        var result = preferences
        var item = result[id] ?? EdgeWidgetFocusItemPreference(
            id: id,
            isPinned: false,
            expandPolicy: policy,
            sortOrder: preferences.count
        )
        item.expandPolicy = policy
        result[id] = item
        return result
    }

    /// Checks whether `id` can move in `direction` (`< 0` up, `> 0` down) inside its own partition.
    public static func canMove(
        id: String,
        direction: Int,
        allIDs: [String],
        preferences: [String: EdgeWidgetFocusItemPreference],
        defaultOrder: [String] = []
    ) -> Bool {
        guard direction != 0 else { return false }
        let (pinned, unpinned) = partitions(
            allIDs: allIDs,
            preferences: preferences,
            defaultOrder: defaultOrder
        )
        let isPinned = preferences[id]?.isPinned ?? false
        let list = isPinned ? pinned : unpinned
        guard let index = list.firstIndex(of: id) else { return false }
        let target = min(max(index + direction, 0), list.count - 1)
        return target != index
    }

    /// Pure mutation: moves `id` by `direction` (`< 0` up, `> 0` down) strictly within its own partition
    /// (`Pinned` or `Unpinned`). Never crosses the partition boundary.
    public static func move(
        id: String,
        direction: Int,
        allIDs: [String],
        preferences: [String: EdgeWidgetFocusItemPreference],
        defaultOrder: [String] = []
    ) -> [String: EdgeWidgetFocusItemPreference] {
        guard direction != 0 else { return preferences }
        var result = preferences
        var (pinned, unpinned) = partitions(
            allIDs: allIDs,
            preferences: result,
            defaultOrder: defaultOrder
        )
        let isPinned = result[id]?.isPinned ?? false

        if isPinned {
            guard let index = pinned.firstIndex(of: id) else { return result }
            let target = min(max(index + direction, 0), pinned.count - 1)
            guard target != index else { return result }
            let moved = pinned.remove(at: index)
            pinned.insert(moved, at: target)
        } else {
            guard let index = unpinned.firstIndex(of: id) else { return result }
            let target = min(max(index + direction, 0), unpinned.count - 1)
            guard target != index else { return result }
            let moved = unpinned.remove(at: index)
            unpinned.insert(moved, at: target)
        }

        normalizeSortOrders(pinned: pinned, unpinned: unpinned, into: &result)
        return result
    }

    /// Pure mutation: moves `draggedID` immediately before `beforeTargetID` (or to the end when `beforeTargetID == nil`).
    /// When `allowCrossPartition == true`, moving before an item in the other partition updates `isPinned` to match the target,
    /// and `beforeTargetID == nil` moves `draggedID` to the end of the Unpinned partition.
    /// When `allowCrossPartition == false`, cross-partition drops are ignored and `beforeTargetID == nil` moves to the end of
    /// `draggedID`'s current partition.
    public static func reorder(
        draggedID: String,
        beforeTargetID: String?,
        allIDs: [String],
        preferences: [String: EdgeWidgetFocusItemPreference],
        defaultOrder: [String] = [],
        allowCrossPartition: Bool = true
    ) -> [String: EdgeWidgetFocusItemPreference] {
        if let beforeTargetID, draggedID == beforeTargetID {
            return preferences
        }

        var result = preferences
        var (pinned, unpinned) = partitions(
            allIDs: allIDs,
            preferences: result,
            defaultOrder: defaultOrder
        )

        let draggedWasPinned: Bool
        if pinned.contains(draggedID) {
            draggedWasPinned = true
        } else if unpinned.contains(draggedID) {
            draggedWasPinned = false
        } else {
            return preferences
        }

        if let targetID = beforeTargetID {
            let targetIsPinned: Bool
            if pinned.contains(targetID) {
                targetIsPinned = true
            } else if unpinned.contains(targetID) {
                targetIsPinned = false
            } else {
                return preferences
            }

            if !allowCrossPartition && targetIsPinned != draggedWasPinned {
                return preferences
            }

            if draggedWasPinned {
                pinned.removeAll { $0 == draggedID }
            } else {
                unpinned.removeAll { $0 == draggedID }
            }

            if targetIsPinned {
                guard let targetIndex = pinned.firstIndex(of: targetID) else { return preferences }
                pinned.insert(draggedID, at: targetIndex)
            } else {
                guard let targetIndex = unpinned.firstIndex(of: targetID) else { return preferences }
                unpinned.insert(draggedID, at: targetIndex)
            }
        } else {
            let destinationIsPinned = allowCrossPartition ? false : draggedWasPinned
            if draggedWasPinned {
                pinned.removeAll { $0 == draggedID }
            } else {
                unpinned.removeAll { $0 == draggedID }
            }

            if destinationIsPinned {
                pinned.append(draggedID)
            } else {
                unpinned.append(draggedID)
            }
        }

        normalizeSortOrders(pinned: pinned, unpinned: unpinned, into: &result)
        return result
    }

    /// Pure mutation: collapses widgets in `allIDs` to `.hover` (`"已收起"`).
    /// When `keepPinnedOpen == true`, widgets with `isPinned == true` retain their existing `expandPolicy`.
    public static func collapseAll(
        allIDs: [String],
        preferences: [String: EdgeWidgetFocusItemPreference],
        keepPinnedOpen: Bool = false
    ) -> [String: EdgeWidgetFocusItemPreference] {
        var result = preferences
        let scope = allIDs.isEmpty ? result.keys.sorted() : deduplicated(allIDs)
        var nextUnpinnedOrder = result.values
            .filter { !$0.isPinned }
            .map(\.sortOrder)
            .max()
            .map { $0 + 1 } ?? 0

        for id in scope {
            if var existing = result[id] {
                if !(keepPinnedOpen && existing.isPinned) {
                    existing.expandPolicy = .hover
                }
                result[id] = existing
            } else {
                result[id] = EdgeWidgetFocusItemPreference(
                    id: id,
                    isPinned: false,
                    expandPolicy: .hover,
                    sortOrder: nextUnpinnedOrder
                )
                nextUnpinnedOrder += 1
            }
        }
        return result
    }

    /// Single-open accordion helper: expands `id` to `.pinnedOpen` and collapses all other
    /// unpinned widgets to `.hover` so a vertical list never balloons uncontrollably.
    public static func setExclusiveExpand(
        id: String,
        allIDs: [String],
        preferences: [String: EdgeWidgetFocusItemPreference]
    ) -> [String: EdgeWidgetFocusItemPreference] {
        var result = preferences
        let scope = deduplicated(allIDs + Array(result.keys) + [id])
        let targetIsPinned = result[id]?.isPinned ?? false

        for itemID in scope where itemID != id {
            if var existing = result[itemID], existing.expandPolicy == .pinnedOpen {
                if !existing.isPinned {
                    existing.expandPolicy = .hover
                    result[itemID] = existing
                }
            }
        }

        if var existing = result[id] {
            existing.expandPolicy = .pinnedOpen
            result[id] = existing
        } else {
            let nextOrder = result.values
                .filter { $0.isPinned == targetIsPinned }
                .map(\.sortOrder)
                .max()
                .map { $0 + 1 } ?? 0
            result[id] = EdgeWidgetFocusItemPreference(
                id: id,
                isPinned: targetIsPinned,
                expandPolicy: .pinnedOpen,
                sortOrder: nextOrder
            )
        }
        return result
    }

    /// Enforces a strict upper bound on simultaneously expanded pinned Hero cards,
    /// preserving `preferredKeepID` (typically the newly expanded widget) and collapsing
    /// the oldest/lowest-priority overflow Hero back to a compact tile.
    public static func enforcePinnedHeroLimit(
        orderedIDs: [String],
        preferences: [String: EdgeWidgetFocusItemPreference],
        preferredKeepID: String? = nil,
        maxExpanded: Int = EdgeWidgetOrdering.maxPinnedHeroExpanded
    ) -> [String: EdgeWidgetFocusItemPreference] {
        let limit = max(1, maxExpanded)
        var result = preferences
        let expandedPinnedIDs = orderedIDs.filter { itemID in
            guard let pref = result[itemID] else { return false }
            return pref.isPinned && pref.expandPolicy == .pinnedOpen
        }
        guard expandedPinnedIDs.count > limit else { return result }

        var keepSet: Set<String> = []
        if let preferredKeepID, expandedPinnedIDs.contains(preferredKeepID) {
            keepSet.insert(preferredKeepID)
        }
        for itemID in expandedPinnedIDs where keepSet.count < limit {
            keepSet.insert(itemID)
        }
        for itemID in expandedPinnedIDs where !keepSet.contains(itemID) {
            if var pref = result[itemID] {
                pref.expandPolicy = .hover
                result[itemID] = pref
            }
        }
        return result
    }

    /// Applies an externally spliced global ordering (e.g. from `EdgeWidgetOrderSplicer`)
    /// while preserving each item's `isPinned` partition and normalizing contiguous `sortOrder`.
    public static func applyGlobalOrder(
        _ newGlobalOrder: [String],
        preferences: [String: EdgeWidgetFocusItemPreference]
    ) -> [String: EdgeWidgetFocusItemPreference] {
        var result = preferences
        let unique = deduplicated(newGlobalOrder)
        let pinned = unique.filter { result[$0]?.isPinned == true }
        let unpinned = unique.filter { result[$0]?.isPinned != true }
        normalizeSortOrders(pinned: pinned, unpinned: unpinned, into: &result)
        return result
    }

    private static func partitions(
        allIDs: [String],
        preferences: [String: EdgeWidgetFocusItemPreference],
        defaultOrder: [String]
    ) -> (pinned: [String], unpinned: [String]) {
        let unique = deduplicated(allIDs)
        var defaultRank: [String: Int] = [:]
        for (idx, item) in defaultOrder.enumerated() where defaultRank[item] == nil {
            defaultRank[item] = idx
        }
        var inputRank: [String: Int] = [:]
        for (idx, item) in unique.enumerated() {
            inputRank[item] = idx
        }

        let comparator: (String, String) -> Bool = { lhs, rhs in
            let lhsOrder = preferences[lhs]?.sortOrder ?? Int.max
            let rhsOrder = preferences[rhs]?.sortOrder ?? Int.max
            if lhsOrder != rhsOrder {
                return lhsOrder < rhsOrder
            }
            let lhsDefault = defaultRank[lhs] ?? Int.max
            let rhsDefault = defaultRank[rhs] ?? Int.max
            if lhsDefault != rhsDefault {
                return lhsDefault < rhsDefault
            }
            let lhsInput = inputRank[lhs] ?? Int.max
            let rhsInput = inputRank[rhs] ?? Int.max
            if lhsInput != rhsInput {
                return lhsInput < rhsInput
            }
            return lhs < rhs
        }

        let pinned = unique.filter { preferences[$0]?.isPinned == true }.sorted(by: comparator)
        let unpinned = unique.filter { preferences[$0]?.isPinned != true }.sorted(by: comparator)
        return (pinned, unpinned)
    }

    private static func normalizeSortOrders(
        pinned: [String],
        unpinned: [String],
        into map: inout [String: EdgeWidgetFocusItemPreference]
    ) {
        for (idx, itemID) in pinned.enumerated() {
            var pref = map[itemID] ?? EdgeWidgetFocusItemPreference(
                id: itemID,
                isPinned: true,
                expandPolicy: .hover,
                sortOrder: idx
            )
            pref.isPinned = true
            pref.sortOrder = idx
            map[itemID] = pref
        }
        for (idx, itemID) in unpinned.enumerated() {
            var pref = map[itemID] ?? EdgeWidgetFocusItemPreference(
                id: itemID,
                isPinned: false,
                expandPolicy: .hover,
                sortOrder: idx
            )
            pref.isPinned = false
            pref.sortOrder = idx
            map[itemID] = pref
        }
    }

    private static func deduplicated(_ ids: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for id in ids where seen.insert(id).inserted {
            result.append(id)
        }
        return result
    }
}
