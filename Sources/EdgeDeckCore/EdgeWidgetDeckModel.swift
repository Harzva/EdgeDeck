import Foundation

/// Top-level category filter tabs for the Right Widget Deck (single-row 6-pill bar matching Left Dock).
public enum EdgeWidgetDeckTab: String, CaseIterable, Codable, Equatable, Hashable, Identifiable, Sendable {
    case all
    case favorites
    case system
    case ai
    case workspace
    case connector

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .all: return "全部"
        case .favorites: return "常用"
        case .system: return "系统"
        case .ai: return "AI"
        case .workspace: return "工具"
        case .connector: return "连接"
        }
    }

    public var symbolName: String {
        switch self {
        case .all: return "square.grid.2x2"
        case .favorites: return "star.fill"
        case .system: return "gauge.with.dots.needle.67percent"
        case .ai: return "cpu"
        case .workspace: return "wrench.and.screwdriver"
        case .connector: return "point.3.connected.trianglepath.dotted"
        }
    }

    public var correspondingCategory: EdgeWidgetCategory? {
        switch self {
        case .system: return .system
        case .ai: return .ai
        case .workspace: return .workspace
        case .connector: return .connector
        case .all, .favorites: return nil
        }
    }

    public static func normalize(_ raw: String?) -> EdgeWidgetDeckTab {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !trimmed.isEmpty else {
            return .all
        }
        switch trimmed {
        case "all":
            return .all
        case "favorites", "favorite", "pinned", "fav":
            return .favorites
        case "system", "monitor", "diagnostics":
            return .system
        case "ai", "compute", "gpu":
            return .ai
        case "workspace", "tools", "tool", "utility", "productivity":
            return .workspace
        case "connector", "connectors", "bridge", "workflow", "network":
            return .connector
        default:
            return .all
        }
    }
}

/// Visual layout mode for the Right Widget Deck body.
public enum EdgeWidgetLayoutMode: String, CaseIterable, Codable, Equatable, Identifiable, Sendable {
    case grid
    case list

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .grid: return "网格"
        case .list: return "列表"
        }
    }

    public var symbolName: String {
        switch self {
        case .grid: return "square.grid.2x2.fill"
        case .list: return "list.bullet"
        }
    }

    public static func normalize(_ raw: String?) -> EdgeWidgetLayoutMode {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              let parsed = EdgeWidgetLayoutMode(rawValue: trimmed) else {
            return .grid
        }
        return parsed
    }
}

/// Functional category partition for right-sidebar widgets and extensions.
/// Guarantees 100% partition completeness with `.workspace` as deterministic fallback.
public enum EdgeWidgetCategory: String, CaseIterable, Codable, Equatable, Hashable, Identifiable, Sendable {
    case system
    case ai
    case workspace
    case connector

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .system: return "系统监控"
        case .ai: return "AI 与算力"
        case .workspace: return "效率工具"
        case .connector: return "连接与桥接"
        }
    }

    public var shortLabel: String {
        switch self {
        case .system: return "系统"
        case .ai: return "AI"
        case .workspace: return "工具"
        case .connector: return "连接"
        }
    }

    public var symbolName: String {
        switch self {
        case .system: return "gauge.with.dots.needle.67percent"
        case .ai: return "cpu"
        case .workspace: return "wrench.and.screwdriver"
        case .connector: return "point.3.connected.trianglepath.dotted"
        }
    }
}

/// Deterministic 5-tier classifier for built-in widgets and user/marketplace extensions.
/// 1. Built-in widget whitelist
/// 2. Optional loose `manifest.categoryRaw`
/// 3. Curated catalog & known local extension IDs
/// 4. Bilingual keyword heuristics (`id` + `name` + `subtitle`)
/// 5. Deterministic `.workspace` fallback (zero orphans)
public enum EdgeWidgetCategoryResolver {
    private static let knownExtensionCategories: [String: EdgeWidgetCategory] = [
        // System & diagnostics
        "system-controls": .system,
        "mac-task-manager": .system,
        "mac-activity-heatmap": .system,
        "mac-spaces-windows": .system,
        "mac-health-doctor": .system,
        // AI & compute
        "agent-quotas": .ai,
        "agent-sessions-radar": .ai,
        "multi-home-accounts": .ai,
        "colab-gpu-monitor": .ai,
        "gpu-servers": .ai,
        // Workspace & productivity tools
        "clipboard-history": .workspace,
        "project-discovery": .workspace,
        "html-workbench-radar": .workspace,
        "github-repo-radar": .workspace,
        "devspace-roots": .workspace,
        "context-press": .workspace,
        "hello-widget": .workspace,
        // Connectors, network & publishing bridges
        "botstudio-bridge": .connector,
        "taskline-bridge": .connector,
        "proxy-rules-radar": .connector,
        "uu-port-hub": .connector,
        "wemediabot": .connector,
        "wx-channels-hub": .connector,
    ]

    public static func category(for builtIn: EdgeStarterWidgetID) -> EdgeWidgetCategory {
        switch builtIn {
        case .systemPulse:
            return .system
        case .quickCapture, .extensions, .starterGuide:
            return .workspace
        }
    }

    public static func category(for manifest: EdgeExtensionManifest) -> EdgeWidgetCategory {
        resolveExtensionCategory(
            id: manifest.id,
            name: manifest.name,
            subtitle: manifest.subtitle,
            manifestCategoryRaw: manifest.categoryRaw
        )
    }

    public static func resolveExtensionCategory(
        id: String,
        name: String = "",
        subtitle: String? = nil,
        manifestCategoryRaw: String? = nil
    ) -> EdgeWidgetCategory {
        // Tier 1: Built-in widget IDs if passed directly
        let normalizedID = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let bareID = normalizedID.hasPrefix("ext:") ? String(normalizedID.dropFirst(4)) : normalizedID
        if let builtIn = EdgeStarterWidgetID(rawValue: bareID) {
            return category(for: builtIn)
        }

        // Tier 2: Explicit loose manifest category string
        if let raw = manifestCategoryRaw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !raw.isEmpty,
           let parsed = parseLooseCategory(raw) {
            return parsed
        }

        // Tier 3: Known extension map & bundled marketplace catalog
        if let known = knownExtensionCategories[bareID] {
            return known
        }
        if let catalogItem = EdgeMarketplaceCatalog.curatedItems.first(where: { $0.id.lowercased() == bareID }),
           let mapped = parseLooseCategory(catalogItem.category) {
            return mapped
        }

        // Tier 4: Bilingual keyword heuristics
        let haystack = "\(bareID) \(name) \(subtitle ?? "")".lowercased()
        if containsAny(haystack, keywords: [
            "gpu", "colab", "quota", "额度", "agent", "智能体", "multi-home", "多 home",
            "ai ", "llm", "model", "算力", "token", "claude", "codex", "gemini",
        ]) {
            return .ai
        }
        if containsAny(haystack, keywords: [
            "system", "系统", "health", "健康", "体检", "task-manager", "任务管理",
            "heatmap", "热力图", "spaces", "多屏", "窗口", "cpu", "memory", "内存", "磁盘",
        ]) {
            return .system
        }
        if containsAny(haystack, keywords: [
            "proxy", "代理", "bridge", "桥", "port", "端口", "组网", "tailscale",
            "wechat", "微信", "视频号", "media", "发布", "botstudio", "taskline", "webhook", "sync",
        ]) {
            return .connector
        }

        // Tier 5: Deterministic fallback
        return .workspace
    }

    public static func parseLooseCategory(_ raw: String) -> EdgeWidgetCategory? {
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch normalized {
        case "system", "monitor", "diagnostics", "hardware", "os":
            return .system
        case "ai", "compute", "gpu", "agent", "agents", "llm", "ml":
            return .ai
        case "connector", "connectors", "workflow", "bridge", "integration", "network", "media", "publish":
            return .connector
        case "workspace", "starter", "productivity", "utility", "tool", "tools", "developer", "dev":
            return .workspace
        default:
            return nil
        }
    }

    private static func containsAny(_ haystack: String, keywords: [String]) -> Bool {
        for keyword in keywords where haystack.contains(keyword) {
            return true
        }
        return false
    }
}

/// Subset-safe relative anchor reordering for filtered category tabs.
/// Moves `draggedID` relative to visible neighbors without corrupting the relative order
/// of hidden widgets belonging to other categories.
public enum EdgeWidgetOrderSplicer {
    public static func spliceReorder(
        draggedID: String,
        beforeTargetID: String?,
        visibleSubsetIDs: [String],
        globalOrderedIDs: [String]
    ) -> [String] {
        guard globalOrderedIDs.contains(draggedID) else {
            return globalOrderedIDs
        }
        if let target = beforeTargetID, target == draggedID {
            return globalOrderedIDs
        }

        var working = globalOrderedIDs
        working.removeAll { $0 == draggedID }

        if let target = beforeTargetID,
           let targetIndex = working.firstIndex(of: target) {
            working.insert(draggedID, at: targetIndex)
            return working
        }

        // Dropped at tail of the visible subset: anchor immediately after the last remaining visible sibling.
        let remainingVisible = visibleSubsetIDs.filter { $0 != draggedID }
        if let lastVisible = remainingVisible.last,
           let lastVisibleIndex = working.firstIndex(of: lastVisible) {
            working.insert(draggedID, at: lastVisibleIndex + 1)
            return working
        }

        working.append(draggedID)
        return working
    }
}

/// Pure 4-level Escape key exit chain for the Right Widget Deck:
/// 1. Clear non-empty search query
/// 2. Exit single-widget full detail focus view
/// 3. Exit inline customize/settings view
/// 4. Hide drawer
public enum EdgeDrawerEscapeAction: Equatable, Sendable {
    case clearSearch
    case exitDetailFocus
    case exitCustomizing
    case closeDrawer

    public static func resolve(
        searchText: String,
        focusedDetailWidgetID: String?,
        isCustomizing: Bool
    ) -> EdgeDrawerEscapeAction {
        if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .clearSearch
        }
        if let focused = focusedDetailWidgetID, !focused.isEmpty {
            return .exitDetailFocus
        }
        if isCustomizing {
            return .exitCustomizing
        }
        return .closeDrawer
    }
}
