import AppKit
import EdgeDeckCore
import Foundation

public enum EdgeSearchCategory: String, CaseIterable, Identifiable, Sendable {
    case all
    case pinned
    case layout
    case extensions
    case actions

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .all: return "全部"
        case .pinned: return "工作台与固定项"
        case .layout: return "停靠与窗口"
        case .extensions: return "扩展"
        case .actions: return "快捷动作"
        }
    }

    public var symbolName: String {
        switch self {
        case .all: return "square.grid.2x2"
        case .pinned: return "pin.fill"
        case .layout: return "sidebar.right"
        case .extensions: return "puzzlepiece.extension"
        case .actions: return "bolt.fill"
        }
    }

    public var next: EdgeSearchCategory {
        let all = Self.allCases
        guard let index = all.firstIndex(of: self) else { return .all }
        return all[(index + 1) % all.count]
    }

    public var previous: EdgeSearchCategory {
        let all = Self.allCases
        guard let index = all.firstIndex(of: self) else { return .all }
        return all[(index - 1 + all.count) % all.count]
    }
}

public enum EdgeSearchAction: Equatable, Sendable {
    case switchEdge(EdgeDockSide)
    case toggleSideDeck(EdgeDockSide)
    case toggleDrawer
    case togglePinDrawer
    case setAppearanceMode(EdgeAppearanceMode)
    case selectSkin(skinID: String)
    case resetToDefaultSkin
    case openPluginMarketplace
    case openSkinMarketplace
    case openLogoPackMarketplace
    case openAgentCreator
    case toggleVenomEdge
    case openScreenshotShelf
    case openAICollector
    case togglePinnedSortMode
    case openPinnedItem(itemID: UUID)
    case copyPinnedSnippet(itemID: UUID)
    case openWorkbench(extensionID: String?)
    case createStarterExtension
    case copyAIWidgetPrompt
    case openExtensionsDirectory
    case reloadExtensions
    case refreshAllExtensions
    case runExtensionAction(extensionID: String, actionID: String)
    case trustExtension(extensionID: String)
}

public struct EdgeSearchItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let subtitle: String
    public let category: EdgeSearchCategory
    public let symbolName: String
    public let badge: String?
    public let keywords: [String]
    public let priority: Int
    public let action: EdgeSearchAction

    public init(
        id: String,
        title: String,
        subtitle: String,
        category: EdgeSearchCategory,
        symbolName: String,
        badge: String? = nil,
        keywords: [String] = [],
        priority: Int = 50,
        action: EdgeSearchAction
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.category = category
        self.symbolName = symbolName
        self.badge = badge
        self.keywords = keywords
        self.priority = priority
        self.action = action
    }
}

@MainActor
public struct EdgeQuickSearchActionHandlers {
    public var switchEdge: @MainActor (EdgeDockSide) -> Void
    public var toggleSideDeck: @MainActor (EdgeDockSide) -> Void
    public var toggleDrawer: @MainActor () -> Void
    public var togglePinDrawer: @MainActor () -> Void
    public var setAppearanceMode: @MainActor (EdgeAppearanceMode) -> Void
    public var selectSkin: @MainActor (String) -> Void
    public var resetToDefaultSkin: @MainActor () -> Void
    public var openPluginMarketplace: @MainActor () -> Void
    public var openSkinMarketplace: @MainActor () -> Void
    public var openLogoPackMarketplace: @MainActor () -> Void
    public var openAgentCreator: @MainActor () -> Void
    public var toggleVenomEdge: @MainActor () -> Void
    public var openScreenshotShelf: @MainActor () -> Void
    public var openAICollector: @MainActor () -> Void
    public var togglePinnedSortMode: @MainActor () -> Void
    public var openPinnedItem: @MainActor (UUID) -> Void
    public var copyPinnedSnippet: @MainActor (UUID) -> Void
    public var openWorkbench: @MainActor (String?) -> Void
    public var createStarterExtension: @MainActor () -> Void
    public var copyAIWidgetPrompt: @MainActor () -> Void
    public var openExtensionsDirectory: @MainActor () -> Void
    public var reloadExtensions: @MainActor () -> Void
    public var refreshAllExtensions: @MainActor () -> Void
    public var runExtensionAction: @MainActor (String, String) -> Void
    public var trustExtension: @MainActor (String) -> Void

    public init(
        switchEdge: @escaping @MainActor (EdgeDockSide) -> Void = { _ in },
        toggleSideDeck: @escaping @MainActor (EdgeDockSide) -> Void = { _ in },
        toggleDrawer: @escaping @MainActor () -> Void = {},
        togglePinDrawer: @escaping @MainActor () -> Void = {},
        setAppearanceMode: @escaping @MainActor (EdgeAppearanceMode) -> Void = { _ in },
        selectSkin: @escaping @MainActor (String) -> Void = { _ in },
        resetToDefaultSkin: @escaping @MainActor () -> Void = {},
        openPluginMarketplace: @escaping @MainActor () -> Void = {},
        openSkinMarketplace: @escaping @MainActor () -> Void = {},
        openLogoPackMarketplace: @escaping @MainActor () -> Void = {
            EdgeWorkbenchWindowController.shared.show(section: .skins, skinMarketTab: .logoPacks)
        },
        openAgentCreator: @escaping @MainActor () -> Void = {},
        toggleVenomEdge: @escaping @MainActor () -> Void = {},
        openScreenshotShelf: @escaping @MainActor () -> Void = {},
        openAICollector: @escaping @MainActor () -> Void = {},
        togglePinnedSortMode: @escaping @MainActor () -> Void = {},
        openPinnedItem: @escaping @MainActor (UUID) -> Void = { _ in },
        copyPinnedSnippet: @escaping @MainActor (UUID) -> Void = { itemID in
            _ = EdgeQuickSearchEngine.activatePinnedSnippet(itemID: itemID)
        },
        openWorkbench: @escaping @MainActor (String?) -> Void = { _ in },
        createStarterExtension: @escaping @MainActor () -> Void = {},
        copyAIWidgetPrompt: @escaping @MainActor () -> Void = {},
        openExtensionsDirectory: @escaping @MainActor () -> Void = {},
        reloadExtensions: @escaping @MainActor () -> Void = {},
        refreshAllExtensions: @escaping @MainActor () -> Void = {},
        runExtensionAction: @escaping @MainActor (String, String) -> Void = { _, _ in },
        trustExtension: @escaping @MainActor (String) -> Void = { _ in }
    ) {
        self.switchEdge = switchEdge
        self.toggleSideDeck = toggleSideDeck
        self.toggleDrawer = toggleDrawer
        self.togglePinDrawer = togglePinDrawer
        self.setAppearanceMode = setAppearanceMode
        self.selectSkin = selectSkin
        self.resetToDefaultSkin = resetToDefaultSkin
        self.openPluginMarketplace = openPluginMarketplace
        self.openSkinMarketplace = openSkinMarketplace
        self.openLogoPackMarketplace = openLogoPackMarketplace
        self.openAgentCreator = openAgentCreator
        self.toggleVenomEdge = toggleVenomEdge
        self.openScreenshotShelf = openScreenshotShelf
        self.openAICollector = openAICollector
        self.togglePinnedSortMode = togglePinnedSortMode
        self.openPinnedItem = openPinnedItem
        self.copyPinnedSnippet = copyPinnedSnippet
        self.openWorkbench = openWorkbench
        self.createStarterExtension = createStarterExtension
        self.copyAIWidgetPrompt = copyAIWidgetPrompt
        self.openExtensionsDirectory = openExtensionsDirectory
        self.reloadExtensions = reloadExtensions
        self.refreshAllExtensions = refreshAllExtensions
        self.runExtensionAction = runExtensionAction
        self.trustExtension = trustExtension
    }
}

public enum EdgeQuickSearchEngine {
    @MainActor
    public static func buildItems(
        preferences: EdgeDeckPreferences,
        extensionManager: EdgeExtensionManager,
        pinnedStore: EdgePinnedDockStore = .shared,
        skinStore: EdgeSkinStore = .shared,
        isDrawerVisible: Bool = false
    ) -> [EdgeSearchItem] {
        buildItems(
            dockSide: preferences.dockSide,
            isPinned: preferences.pinned,
            isDrawerVisible: isDrawerVisible,
            extensionItems: extensionManager.items,
            pinnedItems: pinnedStore.items,
            appearanceMode: preferences.appearanceMode,
            skins: skinStore.skins,
            activeSkinID: skinStore.activeSkinID,
            venomEdgeEnabled: preferences.venomEdgeEnabled,
            pinnedSortMode: preferences.pinnedSortMode
        )
    }

    public static func buildItems(
        dockSide: EdgeDockSide,
        isPinned: Bool,
        isDrawerVisible: Bool,
        extensionItems: [EdgeExtensionItem],
        pinnedItems: [EdgePinnedItem] = [],
        appearanceMode: EdgeAppearanceMode = .obsidian,
        skins: [EdgeSkinDefinition] = EdgeSkinPresets.all,
        activeSkinID: String? = nil,
        venomEdgeEnabled: Bool = true,
        pinnedSortMode: EdgePinnedSortMode = .frequency
    ) -> [EdgeSearchItem] {
        var results: [EdgeSearchItem] = []

        results.append(
            EdgeSearchItem(
                id: "layout.deck.left",
                title: "展开左侧工作台甲板",
                subtitle: "打开屏幕左侧工作台与固定项扩展坞（网页 / HTML / 应用 / 文件软链）",
                category: .layout,
                symbolName: "sidebar.left",
                badge: "左侧甲板",
                keywords: ["left", "workspace", "dock", "deck", "左侧", "工作台", "扩展坞", "甲板", "展开左侧", "展开左侧工作台甲板"],
                priority: 122,
                action: .toggleSideDeck(.left)
            )
        )

        results.append(
            EdgeSearchItem(
                id: "layout.deck.right",
                title: "展开右侧组件甲板",
                subtitle: "打开屏幕右侧系统状态、随手记与扩展组件甲板",
                category: .layout,
                symbolName: "sidebar.right",
                badge: "右侧甲板",
                keywords: ["right", "widget", "deck", "drawer", "右侧", "组件", "抽屉", "甲板", "展开右侧", "展开右侧组件甲板"],
                priority: 121,
                action: .toggleSideDeck(.right)
            )
        )

        results.append(
            EdgeSearchItem(
                id: "layout.deck.top",
                title: "展开顶部搁架甲板",
                subtitle: "打开屏幕顶部三栏横向组件搁架",
                category: .layout,
                symbolName: "rectangle.topthird.inset.filled",
                badge: "顶部甲板",
                keywords: ["top", "shelf", "deck", "顶部", "搁架", "甲板", "展开顶部"],
                priority: 111,
                action: .toggleSideDeck(.top)
            )
        )

        results.append(
            EdgeSearchItem(
                id: "layout.toggle-drawer",
                title: isDrawerVisible ? "收起边缘抽屉" : "展开边缘抽屉",
                subtitle: "当前停靠于\(dockSide.displayName)，切换抽屉显示状态",
                category: .layout,
                symbolName: dockSide.symbolName,
                badge: dockSide.displayName,
                keywords: ["drawer", "sidebar", "toggle", "抽屉", "侧边栏", "展开", "收起", "edgedeck"],
                priority: 120,
                action: .toggleDrawer
            )
        )

        results.append(
            EdgeSearchItem(
                id: "layout.toggle-pin",
                title: isPinned ? "取消固定抽屉" : "固定抽屉",
                subtitle: isPinned ? "恢复移出自动收起行为" : "保持抽屉常驻桌面边缘，移开鼠标不自动收起",
                category: .layout,
                symbolName: isPinned ? "pin.slash" : "pin.fill",
                badge: isPinned ? "已固定" : "未固定",
                keywords: ["pin", "unpin", "sticky", "固定", "常驻", "钉住", "取消固定"],
                priority: 112,
                action: .togglePinDrawer
            )
        )

        let edgeMeta: [(side: EdgeDockSide, title: String, subtitle: String, keywords: [String], priority: Int)] = [
            (
                .left,
                "停靠到左侧",
                "将 EdgeDeck 切换为屏幕左边缘竖向抽屉",
                ["left", "dock left", "edge left", "左侧", "左边", "左停靠", "停靠左"],
                108
            ),
            (
                .top,
                "停靠到顶部",
                "将 EdgeDeck 切换为屏幕顶部横向搁架",
                ["top", "shelf", "dock top", "edge top", "顶部", "上方", "顶停靠", "搁架", "横排"],
                107
            ),
            (
                .right,
                "停靠到右侧",
                "将 EdgeDeck 切换为屏幕右边缘竖向抽屉",
                ["right", "dock right", "edge right", "右侧", "右边", "右停靠", "停靠右"],
                106
            ),
        ]

        for entry in edgeMeta {
            let isCurrent = dockSide == entry.side
            results.append(
                EdgeSearchItem(
                    id: "layout.dock.\(entry.side.rawValue)",
                    title: entry.title,
                    subtitle: entry.subtitle,
                    category: .layout,
                    symbolName: entry.side.symbolName,
                    badge: isCurrent ? "当前" : entry.side.displayName,
                    keywords: entry.keywords + [entry.side.rawValue, entry.side.displayName],
                    priority: isCurrent ? entry.priority - 5 : entry.priority,
                    action: .switchEdge(entry.side)
                )
            )
        }

        results.append(
            EdgeSearchItem(
                id: "layout.open-workbench",
                title: "打开扩展工作台",
                subtitle: "在独立窗口浏览并运行所有已安装的 HTML 扩展面板",
                category: .layout,
                symbolName: "macwindow.on.rectangle",
                badge: "\(extensionItems.count) 扩展",
                keywords: ["workbench", "window", "panel", "html", "工作台", "扩展窗口", "面板"],
                priority: 102,
                action: .openWorkbench(extensionID: nil)
            )
        )

        results.append(
            EdgeSearchItem(
                id: "layout.open-screenshot-shelf",
                title: "左侧截图暂存架",
                subtitle: "在左侧工作台甲板直达「截图」晾衣绳暂存架（拖拽传图 / 零 TCC 剪贴板抓取）",
                category: .layout,
                symbolName: "photo.on.rectangle.angled",
                badge: "截图架",
                keywords: ["screenshot", "screenshots", "shelf", "clothesline", "clip", "image", "截图", "截图架", "暂存架", "左侧截图", "左侧截图暂存架", "晾衣绳"],
                priority: 105,
                action: .openScreenshotShelf
            )
        )

        results.append(
            EdgeSearchItem(
                id: "action.open-ai-collector",
                title: "一键收拢本机 AI / 智能体软件",
                subtitle: "扫描本机已安装的 AI 桌面端、编程工具与智能体平台，一键收入左侧工作台甲板",
                category: .actions,
                symbolName: "sparkles.rectangle.stack",
                badge: "AI 收拢",
                keywords: ["ai", "agent", "collector", "dock", "apps", "claude", "codex", "cursor", "一键收拢", "一键收拢本机 AI / 智能体软件", "智能体", "收拢", "ai软件", "左侧甲板"],
                priority: 106,
                action: .openAICollector
            )
        )

        results.append(
            EdgeSearchItem(
                id: "layout.toggle-pinned-sort-mode",
                title: "切换按频率排序",
                subtitle: pinnedSortMode == .frequency
                    ? "当前按复制频率自动置顶；点击切换为手动顺序"
                    : "当前为手动顺序；点击开启按复制频率自动置顶",
                category: .layout,
                symbolName: pinnedSortMode.symbolName,
                badge: pinnedSortMode == .frequency ? "按频率" : "手动",
                keywords: ["sort", "frequency", "manual", "copy", "rank", "pinned", "切换按频率排序", "按频率排序", "复制频率", "频率", "排序", "手动排序"],
                priority: 105,
                action: .togglePinnedSortMode
            )
        )

        results.append(
            EdgeSearchItem(
                id: "action.open-task-manager-workbench",
                title: "打开任务管理器工作台",
                subtitle: "查看应用内存聚合、异常高耗红线预警与后台程序内存透视（零 TCC）",
                category: .actions,
                symbolName: "memorychip",
                badge: "任务管理",
                keywords: ["task", "manager", "memory", "ram", "process", "monitor", "mac-task-manager", "打开任务管理器工作台", "任务管理器", "内存", "后台进程", "异常高耗"],
                priority: 104,
                action: .openWorkbench(extensionID: "mac-task-manager")
            )
        )

        results.append(
            EdgeSearchItem(
                id: "action.open-html-workbench-radar",
                title: "打开 HTML 工作台雷达",
                subtitle: "按自定义关键字扫描 index.html / main.html 与本地工作台，一键打开或钉入左侧",
                category: .actions,
                symbolName: "doc.text.magnifyingglass",
                badge: "HTML 雷达",
                keywords: ["html", "radar", "index.html", "main.html", "workbench", "html-workbench-radar", "打开 HTML 工作台雷达", "HTML 工作台雷达", "工作台雷达", "本地网页"],
                priority: 103,
                action: .openWorkbench(extensionID: "html-workbench-radar")
            )
        )

        results.append(
            EdgeSearchItem(
                id: "action.open-plugin-marketplace",
                title: "打开插件市场",
                subtitle: "浏览精选免编译插件、实时微调 configSchema 参数及导入/导出 .edgedeckext",
                category: .actions,
                symbolName: "square.grid.2x2",
                badge: "插件市场",
                keywords: ["market", "marketplace", "plugin", "plugins", "store", "config", "tweaker", "插件市场", "打开插件市场", "扩展市场", "微调参数"],
                priority: 104,
                action: .openPluginMarketplace
            )
        )

        results.append(
            EdgeSearchItem(
                id: "action.open-skin-marketplace",
                title: "打开皮肤与图标市场",
                subtitle: "切换主题壁纸与纯色材质皮肤、管理 Logo 图标包、实时皮肤工坊与毒液设置",
                category: .actions,
                symbolName: "paintpalette",
                badge: "\(skins.count) 皮肤",
                keywords: ["skin", "skins", "theme", "studio", "marketplace", "appearance", "皮肤与图标市场", "打开皮肤与图标市场", "皮肤市场", "打开皮肤市场", "皮肤工坊", "主题", "壁纸", "毒液"],
                priority: 103,
                action: .openSkinMarketplace
            )
        )

        results.append(
            EdgeSearchItem(
                id: "action.open-logo-pack-marketplace",
                title: "管理 Logo 图标包",
                subtitle: "启用或排序零网络自动匹配图标包、实时测试规则命中、导入导出 .edgelogopack",
                category: .actions,
                symbolName: "app.badge.checkmark",
                badge: "图标包",
                keywords: ["logo", "icon", "icons", "pack", "iconpack", "edgelogopack", "管理 logo 图标包", "图标包", "logo 图标包", "自动匹配图标", "工作台图标"],
                priority: 102,
                action: .openLogoPackMarketplace
            )
        )

        results.append(
            EdgeSearchItem(
                id: "action.open-agent-creator",
                title: "让 Agent 创造小组件",
                subtitle: "生成 < 800 tokens 极简任务包并直发本机 agy / codex / claude / kimi",
                category: .actions,
                symbolName: "sparkles",
                badge: "Agent",
                keywords: ["agent", "ai", "create", "tweak", "codex", "claude", "agy", "kimi", "让 agent 创造", "让 Agent 创造小组件", "创造小组件", "生成插件"],
                priority: 101,
                action: .openAgentCreator
            )
        )

        results.append(
            EdgeSearchItem(
                id: "action.toggle-venom-edge",
                title: "切换毒液边缘液态交互",
                subtitle: venomEdgeEnabled ? "当前已开启（悬停 120Hz 液态磁吸，静止 0% CPU）；点击立即关闭并销毁浮窗" : "当前已关闭（零渲染开销）；点击开启毒液液态边缘磁吸效果",
                category: .actions,
                symbolName: "drop.halffull",
                badge: venomEdgeEnabled ? "已开启" : "已关闭",
                keywords: ["venom", "liquid", "edge", "bulge", "toggle", "毒液", "液态", "边缘", "磁吸", "切换毒液边缘液态交互", "关闭毒液"],
                priority: 99,
                action: .toggleVenomEdge
            )
        )

        results.append(
            EdgeSearchItem(
                id: "action.skin.reset-default",
                title: "恢复默认皮肤 · 曜石纯黑",
                subtitle: "Reset to Default Skin — 立即还原默认曜石纯黑皮肤，防止极端自定义配色不可读",
                category: .actions,
                symbolName: "arrow.counterclockwise",
                badge: "重置皮肤",
                keywords: ["reset", "default", "skin", "reset to default skin", "obsidian", "恢复默认", "默认皮肤", "恢复默认皮肤", "曜石纯黑", "重置皮肤"],
                priority: 97,
                action: .resetToDefaultSkin
            )
        )

        results.append(
            EdgeSearchItem(
                id: "action.create-starter-extension",
                title: "新建示例扩展",
                subtitle: "一键生成免编译示例插件并立即热加载到抽屉与工作台",
                category: .actions,
                symbolName: "plus.square.on.square",
                badge: "零编译",
                keywords: ["scaffold", "starter", "template", "new extension", "create", "新建", "模板", "示例扩展", "创建扩展"],
                priority: 95,
                action: .createStarterExtension
            )
        )

        results.append(
            EdgeSearchItem(
                id: "action.copy-ai-prompt",
                title: "复制 AI 生成扩展提示词",
                subtitle: "复制给 Codex / Claude / Gemini / Cursor / Kimi，30 秒生成专属扩展",
                category: .actions,
                symbolName: "sparkles.rectangle.stack",
                badge: "AI 提示词",
                keywords: ["ai", "prompt", "codex", "claude", "gemini", "cursor", "kimi", "复制提示词", "生成扩展", "widget"],
                priority: 94,
                action: .copyAIWidgetPrompt
            )
        )

        results.append(
            EdgeSearchItem(
                id: "action.open-extensions-dir",
                title: "打开扩展目录",
                subtitle: "在 Finder 中查看 ~/Library/Application Support/EdgeDeck/Extensions",
                category: .actions,
                symbolName: "folder",
                badge: "Finder",
                keywords: ["folder", "finder", "directory", "extensions dir", "扩展目录", "文件夹", "打开目录"],
                priority: 90,
                action: .openExtensionsDirectory
            )
        )

        results.append(
            EdgeSearchItem(
                id: "action.reload-extensions",
                title: "热重载扩展列表",
                subtitle: "重新扫描扩展目录并刷新信任指纹状态",
                category: .actions,
                symbolName: "arrow.clockwise",
                badge: "热重载",
                keywords: ["reload", "rescan", "extensions", "热重载", "重新加载", "扫描扩展"],
                priority: 88,
                action: .reloadExtensions
            )
        )

        results.append(
            EdgeSearchItem(
                id: "action.refresh-all-extensions",
                title: "刷新全部扩展状态",
                subtitle: "重新拉取所有已信任扩展的卡片指标与摘要",
                category: .actions,
                symbolName: "arrow.triangle.2.circlepath",
                badge: "刷新卡片",
                keywords: ["refresh", "sync", "cards", "status", "刷新扩展", "更新状态", "同步"],
                priority: 86,
                action: .refreshAllExtensions
            )
        )

        let resolvedActiveSkinID = activeSkinID ?? EdgeSkinPresets.preset(forLegacyAppearance: appearanceMode).id
        var indexedSkinIDs: Set<String> = []
        for (index, mode) in EdgeAppearanceMode.orderedForPicker.enumerated() {
            if mode != .system {
                indexedSkinIDs.insert(mode.rawValue)
            }
            let isCurrent = (mode == .system) ? (appearanceMode == .system) : (resolvedActiveSkinID == mode.rawValue)
            let extraKeywords: [String] = {
                switch mode {
                case .obsidian: return ["obsidian", "black", "dark", "纯黑", "黑曜石", "曜石"]
                case .midnight: return ["midnight", "blue", "navy", "dark", "深蓝", "午夜", "蓝色"]
                case .graphite: return ["graphite", "titanium", "amber", "gray", "grey", "dark", "石墨", "钛金", "琥珀"]
                case .emerald: return ["emerald", "green", "jade", "dark", "墨绿", "幽谷", "护眼", "绿色"]
                case .amethyst: return ["amethyst", "purple", "violet", "orchid", "dark", "紫晶", "暮夜", "紫色"]
                case .porcelain: return ["porcelain", "light", "white", "浅色", "素瓷", "白色"]
                case .system: return ["system", "auto", "自动", "跟随系统", "系统外观"]
                }
            }()
            results.append(
                EdgeSearchItem(
                    id: "action.skin.\(mode.rawValue)",
                    title: "切换皮肤 · \(mode.displayName)",
                    subtitle: "\(mode.subtitle)（立即应用到左右甲板与快搜）",
                    category: .actions,
                    symbolName: mode.symbolName,
                    badge: isCurrent ? "当前皮肤" : (mode.isDarkSkin ? "深色皮肤" : "外观"),
                    keywords: ["skin", "theme", "appearance", "皮肤", "主题", "外观", "切换皮肤", mode.rawValue, mode.displayName, mode.subtitle] + extraKeywords,
                    priority: isCurrent ? 74 : (82 - index),
                    action: .setAppearanceMode(mode)
                )
            )
        }

        for (offset, skin) in skins.enumerated() where !indexedSkinIDs.contains(skin.id) {
            indexedSkinIDs.insert(skin.id)
            let isCurrent = resolvedActiveSkinID == skin.id
            let extraKeywords: [String] = {
                switch skin.id {
                case "cyber-neon": return ["cyber", "neon", "cyan", "magenta", "赛博", "霓虹"]
                case "forest-moss": return ["forest", "moss", "green", "森林", "苔藓"]
                case "sunset-copper": return ["sunset", "copper", "orange", "gold", "日落", "铜金"]
                case "glacier-aurora": return ["glacier", "aurora", "ice", "light", "冰川", "极光"]
                case "paper-terminal": return ["paper", "terminal", "retro", "light", "纸墨", "终端"]
                default: return [skin.author, "custom", "自定义皮肤"]
                }
            }()
            results.append(
                EdgeSearchItem(
                    id: "action.skin.\(skin.id)",
                    title: "切换皮肤 · \(skin.name)",
                    subtitle: "\(skin.subtitle.isEmpty ? "声明式 JSON 皮肤" : skin.subtitle)（立即应用到所有甲板与毒液边缘）",
                    category: .actions,
                    symbolName: skin.isDark ? "paintpalette.fill" : "sun.max.fill",
                    badge: isCurrent ? "当前皮肤" : (skin.isBuiltIn ? (skin.isDark ? "深色皮肤" : "浅色皮肤") : "自定义皮肤"),
                    keywords: ["skin", "theme", "appearance", "皮肤", "主题", "切换皮肤", skin.id, skin.name, skin.subtitle] + extraKeywords,
                    priority: isCurrent ? 73 : max(50, 75 - offset),
                    action: .selectSkin(skinID: skin.id)
                )
            )
        }

        for pinned in pinnedItems {
            results.append(makePinnedSearchItem(pinned))
        }

        for ext in extensionItems {
            let manifest = ext.descriptor.manifest
            let summaryText = ext.cardSnapshot?.summary
                ?? manifest.subtitle
                ?? "扩展 ID：\(ext.id)"
            let extKeywords = [
                ext.id,
                manifest.name,
                manifest.subtitle ?? "",
                ext.cardSnapshot?.badge ?? "",
                "extension",
                "plugin",
                "扩展",
                "插件",
            ].filter { !$0.isEmpty }

            if ext.isTrusted {
                results.append(
                    EdgeSearchItem(
                        id: "ext.open.\(ext.id)",
                        title: manifest.name,
                        subtitle: summaryText,
                        category: .extensions,
                        symbolName: manifest.icon,
                        badge: ext.cardSnapshot?.badge ?? "扩展",
                        keywords: extKeywords + ["open", "workbench", "打开", "工作台"],
                        priority: 84,
                        action: .openWorkbench(extensionID: ext.id)
                    )
                )
            } else {
                results.append(
                    EdgeSearchItem(
                        id: "ext.trust.\(ext.id)",
                        title: "信任并启用 · \(manifest.name)",
                        subtitle: "首次运行前需确认指纹（\(ext.fingerprintSummary)）",
                        category: .extensions,
                        symbolName: "checkmark.shield",
                        badge: "待信任",
                        keywords: extKeywords + ["trust", "enable", "信任", "启用"],
                        priority: 85,
                        action: .trustExtension(extensionID: ext.id)
                    )
                )
            }

            for action in manifest.actions where action.id != manifest.statusAction {
                results.append(
                    EdgeSearchItem(
                        id: "ext.action.\(ext.id).\(action.id)",
                        title: "\(manifest.name) · \(action.title)",
                        subtitle: ext.isTrusted
                            ? "运行扩展动作 `\(action.id)`"
                            : "需先信任「\(manifest.name)」后再执行动作",
                        category: .extensions,
                        symbolName: action.readOnly ? "doc.text.magnifyingglass" : "play.circle",
                        badge: ext.isTrusted ? "动作" : "未信任",
                        keywords: extKeywords + [action.id, action.title, "run", "action", "执行", "动作"],
                        priority: ext.isTrusted ? 78 : 70,
                        action: ext.isTrusted
                            ? .runExtensionAction(extensionID: ext.id, actionID: action.id)
                            : .trustExtension(extensionID: ext.id)
                    )
                )
            }
        }

        return results
    }

    private static func makePinnedSearchItem(_ item: EdgePinnedItem) -> EdgeSearchItem {
        var keywords: [String] = [
            item.title,
            item.target,
            item.subtitleText,
            item.kind.displayName,
            item.kind.shortBadge,
            item.side.displayName,
            item.side.rawValue,
            "pinned",
            "dock",
            "固定",
            "工作台",
        ]

        switch item.kind {
        case .webURL:
            keywords.append(contentsOf: ["web", "url", "workbench", "网页", "网页工作台"])
            if let url = item.targetURL {
                if let host = url.host, !host.isEmpty {
                    keywords.append(host)
                    if let port = url.port {
                        keywords.append("\(host):\(port)")
                        keywords.append(String(port))
                    }
                }
                if let fragment = url.fragment, !fragment.isEmpty {
                    keywords.append(fragment)
                }
                for component in url.pathComponents where component != "/" && !component.isEmpty {
                    keywords.append(component)
                }
            }

        case .localHTML:
            keywords.append(contentsOf: ["html", "local", "workbench", "本地网页", "本地 html"])
            if let url = item.targetURL {
                let fileName = url.lastPathComponent
                let stem = url.deletingPathExtension().lastPathComponent
                let parent = url.deletingLastPathComponent().lastPathComponent
                keywords.append(contentsOf: [fileName, stem, parent])
            }

        case .application:
            keywords.append(contentsOf: ["app", "application", "launch", "应用", "程序", "启动"])
            if let url = item.targetURL {
                let bundleName = url.lastPathComponent
                let stem = url.deletingPathExtension().lastPathComponent
                keywords.append(contentsOf: [bundleName, stem])
            }

        case .cliAgent:
            keywords.append(contentsOf: ["cli", "terminal", "agent", "终端", "命令行"])
            if let url = item.targetURL {
                let execName = url.lastPathComponent
                let stem = url.deletingPathExtension().lastPathComponent
                keywords.append(contentsOf: [execName, stem])
            }

        case .fileLink:
            keywords.append(contentsOf: ["file", "symlink", "document", "文件", "软链", "快捷方式"])
            if let url = item.targetURL {
                let fileName = url.lastPathComponent
                let stem = url.deletingPathExtension().lastPathComponent
                let parent = url.deletingLastPathComponent().lastPathComponent
                keywords.append(contentsOf: [fileName, stem, parent])
            }

        case .folderLink:
            keywords.append(contentsOf: ["folder", "directory", "dir", "symlink", "文件夹", "目录", "软链"])
            if let url = item.targetURL {
                let folderName = url.lastPathComponent
                let parent = url.deletingLastPathComponent().lastPathComponent
                keywords.append(contentsOf: [folderName, parent])
            }

        case .textSnippet:
            keywords.append(contentsOf: ["snippet", "text", "copy", "clipboard", "paste", "文本", "常用文本", "复制", "剪贴板", "片段"])
            if let tag = item.groupTag, !tag.isEmpty {
                keywords.append(tag)
            }
        }

        let priority: Int = {
            switch item.kind {
            case .webURL, .localHTML:
                return 98
            case .textSnippet:
                return item.copyCount > 0 ? 96 : 92
            case .application, .cliAgent:
                return 93
            case .fileLink, .folderLink:
                return 90
            }
        }()

        let symbol = item.iconSymbol.flatMap { $0.isEmpty ? nil : $0 } ?? item.kind.defaultSymbolName
        let uniqueKeywords = Array(Set(keywords.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }))
        let resolvedAction: EdgeSearchAction = item.kind == .textSnippet
            ? .copyPinnedSnippet(itemID: item.id)
            : .openPinnedItem(itemID: item.id)
        let resolvedBadge: String = {
            if item.copyCount > 0 {
                return "\(item.kind.shortBadge) ×\(item.copyCount)"
            }
            return item.kind.shortBadge
        }()
        let resolvedSubtitle: String = {
            if item.kind == .textSnippet {
                return "\(item.side.displayName)甲板 · 回车一键复制 · \(item.subtitleText)"
            }
            return "\(item.side.displayName)甲板 · \(item.subtitleText)"
        }()

        return EdgeSearchItem(
            id: "pinned.\(item.id.uuidString.lowercased())",
            title: item.title,
            subtitle: resolvedSubtitle,
            category: .pinned,
            symbolName: symbol,
            badge: resolvedBadge,
            keywords: uniqueKeywords,
            priority: priority,
            action: resolvedAction
        )
    }

    public static func filter(
        _ items: [EdgeSearchItem],
        query: String,
        category: EdgeSearchCategory
    ) -> [EdgeSearchItem] {
        let scoped = category == .all ? items : items.filter { $0.category == category }
        let normalizedQuery = normalize(query)
        let tokens = tokenize(normalizedQuery)

        guard !tokens.isEmpty else {
            return scoped.sorted { lhs, rhs in
                if lhs.priority != rhs.priority {
                    return lhs.priority > rhs.priority
                }
                return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            }
        }

        var scored: [(item: EdgeSearchItem, score: Int)] = []
        scored.reserveCapacity(scoped.count)

        for item in scoped {
            if let score = scoreItem(item, normalizedQuery: normalizedQuery, tokens: tokens) {
                scored.append((item, score))
            }
        }

        return scored.sorted { lhs, rhs in
            if lhs.score != rhs.score {
                return lhs.score > rhs.score
            }
            if lhs.item.priority != rhs.item.priority {
                return lhs.item.priority > rhs.item.priority
            }
            return lhs.item.title.localizedCaseInsensitiveCompare(rhs.item.title) == .orderedAscending
        }.map(\.item)
    }

    @MainActor
    public static func execute(
        _ action: EdgeSearchAction,
        handlers: EdgeQuickSearchActionHandlers
    ) {
        switch action {
        case let .switchEdge(side):
            handlers.switchEdge(side)
        case let .toggleSideDeck(side):
            handlers.toggleSideDeck(side)
        case .toggleDrawer:
            handlers.toggleDrawer()
        case .togglePinDrawer:
            handlers.togglePinDrawer()
        case let .setAppearanceMode(mode):
            handlers.setAppearanceMode(mode)
        case let .selectSkin(skinID):
            handlers.selectSkin(skinID)
        case .resetToDefaultSkin:
            handlers.resetToDefaultSkin()
        case .openPluginMarketplace:
            handlers.openPluginMarketplace()
        case .openSkinMarketplace:
            handlers.openSkinMarketplace()
        case .openLogoPackMarketplace:
            handlers.openLogoPackMarketplace()
        case .openAgentCreator:
            handlers.openAgentCreator()
        case .toggleVenomEdge:
            handlers.toggleVenomEdge()
        case .openScreenshotShelf:
            handlers.openScreenshotShelf()
        case .openAICollector:
            handlers.openAICollector()
        case .togglePinnedSortMode:
            handlers.togglePinnedSortMode()
        case let .openPinnedItem(itemID):
            handlers.openPinnedItem(itemID)
        case let .copyPinnedSnippet(itemID):
            handlers.copyPinnedSnippet(itemID)
        case let .openWorkbench(extensionID):
            handlers.openWorkbench(extensionID)
        case .createStarterExtension:
            handlers.createStarterExtension()
        case .copyAIWidgetPrompt:
            handlers.copyAIWidgetPrompt()
        case .openExtensionsDirectory:
            handlers.openExtensionsDirectory()
        case .reloadExtensions:
            handlers.reloadExtensions()
        case .refreshAllExtensions:
            handlers.refreshAllExtensions()
        case let .runExtensionAction(extensionID, actionID):
            handlers.runExtensionAction(extensionID, actionID)
        case let .trustExtension(extensionID):
            handlers.trustExtension(extensionID)
        }
    }

    /// Copies a pinned item's `copyPayload` to the pasteboard and increments its frequency counter in `pinnedStore`.
    @MainActor
    @discardableResult
    public static func activatePinnedSnippet(
        itemID: UUID,
        pinnedStore: EdgePinnedDockStore = .shared,
        pasteboard: NSPasteboard = .general
    ) -> Bool {
        guard let item = pinnedStore.item(for: itemID) else { return false }
        let payload = item.copyPayload
        guard !payload.isEmpty else { return false }
        pasteboard.clearContents()
        pasteboard.setString(payload, forType: .string)
        pinnedStore.recordCopy(id: item.id)
        return true
    }

    private static func scoreItem(
        _ item: EdgeSearchItem,
        normalizedQuery: String,
        tokens: [String]
    ) -> Int? {
        let title = normalize(item.title)
        let subtitle = normalize(item.subtitle)
        let badge = normalize(item.badge ?? "")
        let keywords = item.keywords.map(normalize).filter { !$0.isEmpty }

        var totalScore = 0
        for token in tokens {
            guard let tokenScore = scoreToken(
                token,
                title: title,
                subtitle: subtitle,
                badge: badge,
                keywords: keywords
            ) else {
                return nil
            }
            totalScore += tokenScore
        }

        if title == normalizedQuery {
            totalScore += 320
        } else if title.hasPrefix(normalizedQuery) {
            totalScore += 180
        } else if keywords.contains(normalizedQuery) {
            totalScore += 140
        }

        return totalScore
    }

    private static func scoreToken(
        _ token: String,
        title: String,
        subtitle: String,
        badge: String,
        keywords: [String]
    ) -> Int? {
        if title == token {
            return 1000
        }
        if keywords.contains(token) {
            return title.contains(token) ? 960 : 940
        }
        if title.hasPrefix(token) {
            return 860
        }
        if hasWordPrefix(token, in: title) {
            return 820
        }
        if keywords.contains(where: { $0.hasPrefix(token) }) {
            return title.contains(token) ? 800 : 780
        }
        if title.contains(token) {
            return 720
        }
        if keywords.contains(where: { $0.contains(token) }) {
            return 680
        }
        if !badge.isEmpty, badge.contains(token) {
            return 650
        }
        if subtitle.contains(token) {
            return 610
        }
        if let titleSub = subsequenceScore(token: token, target: title, base: 500, floor: 400) {
            return titleSub
        }
        var bestKeywordSub: Int?
        for keyword in keywords {
            if let sub = subsequenceScore(token: token, target: keyword, base: 430, floor: 330) {
                bestKeywordSub = max(bestKeywordSub ?? 0, sub)
            }
        }
        if let bestKeywordSub {
            return bestKeywordSub
        }
        if let sub = subsequenceScore(token: token, target: subtitle, base: 320, floor: 240) {
            return sub
        }
        return nil
    }

    private static func hasWordPrefix(_ token: String, in text: String) -> Bool {
        let separators = CharacterSet.alphanumerics.inverted
        let parts = text.components(separatedBy: separators).filter { !$0.isEmpty }
        return parts.contains { $0.hasPrefix(token) }
    }

    private static func subsequenceScore(
        token: String,
        target: String,
        base: Int,
        floor: Int
    ) -> Int? {
        guard !token.isEmpty, !target.isEmpty else { return nil }
        var searchIndex = target.startIndex
        var firstMatchOffset: Int?
        var lastMatchOffset = 0
        var offset = 0

        for char in token {
            var found = false
            while searchIndex < target.endIndex {
                let current = target[searchIndex]
                searchIndex = target.index(after: searchIndex)
                if current == char {
                    if firstMatchOffset == nil {
                        firstMatchOffset = offset
                    }
                    lastMatchOffset = offset
                    offset += 1
                    found = true
                    break
                }
                offset += 1
            }
            if !found {
                return nil
            }
        }

        let start = firstMatchOffset ?? 0
        let span = max(0, lastMatchOffset - start + 1 - token.count)
        let penalty = min(base - floor, span * 6 + start * 2)
        return max(floor, base - penalty)
    }

    private static func normalize(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
    }

    private static func tokenize(_ normalized: String) -> [String] {
        normalized
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
            .filter { !$0.isEmpty }
    }
}
