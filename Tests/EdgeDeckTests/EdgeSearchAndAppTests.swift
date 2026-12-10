import AppKit
@testable import EdgeDeck
import EdgeDeckCore
import Foundation
import XCTest

@MainActor
final class EdgeSearchAndAppTests: XCTestCase {
    func testRankingPrecedenceExactOverPrefixOverSubstringOverSubsequence() {
        let items: [EdgeSearchItem] = [
            EdgeSearchItem(
                id: "subseq",
                title: "d-o-c-k helper",
                subtitle: "subsequence",
                category: .layout,
                symbolName: "sparkles",
                priority: 100,
                action: .toggleDrawer
            ),
            EdgeSearchItem(
                id: "substring",
                title: "my dock panel",
                subtitle: "substring",
                category: .layout,
                symbolName: "sparkles",
                priority: 100,
                action: .toggleDrawer
            ),
            EdgeSearchItem(
                id: "prefix",
                title: "dock left",
                subtitle: "prefix",
                category: .layout,
                symbolName: "sparkles",
                priority: 100,
                action: .toggleDrawer
            ),
            EdgeSearchItem(
                id: "exact",
                title: "dock",
                subtitle: "exact",
                category: .layout,
                symbolName: "sparkles",
                priority: 100,
                action: .toggleDrawer
            ),
        ]

        let ranked = EdgeQuickSearchEngine.filter(items, query: "dock", category: .all)
        XCTAssertEqual(ranked.map(\.id), ["exact", "prefix", "substring", "subseq"])
    }

    func testMultiTokenChineseAndEnglishQueries() {
        let items = EdgeQuickSearchEngine.buildItems(
            dockSide: .right,
            isPinned: false,
            isDrawerVisible: false,
            extensionItems: [makeSampleExtensionItem(trusted: true)]
        )

        let topDock = EdgeQuickSearchEngine.filter(items, query: "顶部 停靠", category: .all)
        XCTAssertEqual(topDock.first?.id, "layout.dock.top")

        let leftDeck = EdgeQuickSearchEngine.filter(items, query: "左侧 工作台", category: .all)
        XCTAssertEqual(leftDeck.first?.id, "layout.deck.left")

        let aiPrompt = EdgeQuickSearchEngine.filter(items, query: "ai prompt", category: .all)
        XCTAssertEqual(aiPrompt.first?.id, "action.copy-ai-prompt")

        let extAction = EdgeQuickSearchEngine.filter(items, query: "示例 动作", category: .extensions)
        XCTAssertTrue(extAction.contains(where: { $0.id == "ext.action.demo-ext.ping" }))
    }

    func testQuickSearchIndexesPinnedWebHTMLAppAndFileItems() {
        let webID = UUID()
        let htmlID = UUID()
        let appID = UUID()
        let fileID = UUID()
        let folderID = UUID()

        let pinned: [EdgePinnedItem] = [
            EdgePinnedItem(
                id: webID,
                kind: .webURL,
                title: "WeMediaBot",
                target: "http://127.0.0.1:3847/#overview",
                side: .left
            ),
            EdgePinnedItem(
                id: htmlID,
                kind: .localHTML,
                title: "EdgeDeck 主页",
                target: "/tmp/edgedeck-fixture/website/index.html",
                readAccessDirectory: "/tmp/edgedeck-fixture/website",
                side: .left
            ),
            EdgePinnedItem(
                id: appID,
                kind: .application,
                title: "WorkBuddy",
                target: "/Applications/WorkBuddy.app",
                side: .left
            ),
            EdgePinnedItem(
                id: fileID,
                kind: .fileLink,
                title: "README.md",
                target: "/tmp/edgedeck-fixture/README.md",
                managedSymlinkPath: "/tmp/PinnedLinks/readme-link",
                side: .left
            ),
            EdgePinnedItem(
                id: folderID,
                kind: .folderLink,
                title: "DesignAssets",
                target: "/tmp/DesignAssets",
                managedSymlinkPath: "/tmp/PinnedLinks/assets-link",
                side: .left
            ),
        ]

        let items = EdgeQuickSearchEngine.buildItems(
            dockSide: .right,
            isPinned: false,
            isDrawerVisible: false,
            extensionItems: [],
            pinnedItems: pinned
        )

        let pinnedOnly = EdgeQuickSearchEngine.filter(items, query: "", category: .pinned)
        XCTAssertEqual(pinnedOnly.count, 5)
        XCTAssertTrue(pinnedOnly.allSatisfy { $0.category == .pinned })

        let webMatch = EdgeQuickSearchEngine.filter(items, query: "wemediabot", category: .all)
        XCTAssertEqual(webMatch.first?.action, .openPinnedItem(itemID: webID))

        let htmlMatch = EdgeQuickSearchEngine.filter(items, query: "主页 html", category: .pinned)
        XCTAssertEqual(htmlMatch.first?.action, .openPinnedItem(itemID: htmlID))

        let appMatch = EdgeQuickSearchEngine.filter(items, query: "workbuddy", category: .all)
        XCTAssertEqual(appMatch.first?.action, .openPinnedItem(itemID: appID))

        let fileMatch = EdgeQuickSearchEngine.filter(items, query: "readme 软链", category: .all)
        XCTAssertEqual(fileMatch.first?.action, .openPinnedItem(itemID: fileID))

        let folderMatch = EdgeQuickSearchEngine.filter(items, query: "designassets", category: .pinned)
        XCTAssertEqual(folderMatch.first?.action, .openPinnedItem(itemID: folderID))
    }

    func testCategoryFilteringAndCycling() {
        XCTAssertEqual(EdgeSearchCategory.all.next, .pinned)
        XCTAssertEqual(EdgeSearchCategory.pinned.next, .layout)
        XCTAssertEqual(EdgeSearchCategory.layout.next, .extensions)
        XCTAssertEqual(EdgeSearchCategory.extensions.next, .actions)
        XCTAssertEqual(EdgeSearchCategory.actions.next, .all)
        XCTAssertEqual(EdgeSearchCategory.all.previous, .actions)

        let items = EdgeQuickSearchEngine.buildItems(
            dockSide: .left,
            isPinned: true,
            isDrawerVisible: true,
            extensionItems: [makeSampleExtensionItem(trusted: false)]
        )

        let layoutOnly = EdgeQuickSearchEngine.filter(items, query: "", category: .layout)
        XCTAssertTrue(layoutOnly.allSatisfy { $0.category == .layout })
        XCTAssertTrue(layoutOnly.contains(where: { $0.id == "layout.deck.left" }))
        XCTAssertTrue(layoutOnly.contains(where: { $0.id == "layout.deck.right" }))
        XCTAssertTrue(layoutOnly.contains(where: { $0.id == "layout.dock.left" }))
        XCTAssertTrue(layoutOnly.contains(where: { $0.id == "layout.dock.top" }))
        XCTAssertTrue(layoutOnly.contains(where: { $0.id == "layout.dock.right" }))

        let extOnly = EdgeQuickSearchEngine.filter(items, query: "", category: .extensions)
        XCTAssertTrue(extOnly.contains(where: { $0.id == "ext.trust.demo-ext" }))
    }

    func testExecuteDispatchesAllSearchActions() {
        let pinnedID = UUID()
        var events: [String] = []
        let handlers = EdgeQuickSearchActionHandlers(
            switchEdge: { events.append("edge:\($0.rawValue)") },
            toggleSideDeck: { events.append("deck:\($0.rawValue)") },
            toggleDrawer: { events.append("toggleDrawer") },
            togglePinDrawer: { events.append("togglePin") },
            openPinnedItem: { events.append("pinned:\($0.uuidString)") },
            openWorkbench: { events.append("workbench:\($0 ?? "all")") },
            createStarterExtension: { events.append("scaffold") },
            copyAIWidgetPrompt: { events.append("copyPrompt") },
            openExtensionsDirectory: { events.append("openDir") },
            reloadExtensions: { events.append("reload") },
            refreshAllExtensions: { events.append("refreshAll") },
            runExtensionAction: { events.append("run:\($0)/\($1)") },
            trustExtension: { events.append("trust:\($0)") }
        )

        let actions: [EdgeSearchAction] = [
            .switchEdge(.left),
            .switchEdge(.top),
            .switchEdge(.right),
            .toggleSideDeck(.left),
            .toggleSideDeck(.right),
            .toggleDrawer,
            .togglePinDrawer,
            .openPinnedItem(itemID: pinnedID),
            .openWorkbench(extensionID: nil),
            .openWorkbench(extensionID: "hello"),
            .createStarterExtension,
            .copyAIWidgetPrompt,
            .openExtensionsDirectory,
            .reloadExtensions,
            .refreshAllExtensions,
            .runExtensionAction(extensionID: "hello", actionID: "ping"),
            .trustExtension(extensionID: "hello"),
        ]

        for action in actions {
            EdgeQuickSearchEngine.execute(action, handlers: handlers)
        }

        XCTAssertEqual(events, [
            "edge:left",
            "edge:top",
            "edge:right",
            "deck:left",
            "deck:right",
            "toggleDrawer",
            "togglePin",
            "pinned:\(pinnedID.uuidString)",
            "workbench:all",
            "workbench:hello",
            "scaffold",
            "copyPrompt",
            "openDir",
            "reload",
            "refreshAll",
            "run:hello/ping",
            "trust:hello",
        ])
    }

    func testQuickSearchViewModelNavigationAndGeometry() {
        let vm = EdgeQuickSearchViewModel()
        let items = EdgeQuickSearchEngine.buildItems(
            dockSide: .right,
            isPinned: false,
            isDrawerVisible: false,
            extensionItems: []
        )
        var executedID: String?
        var dismissed = false
        vm.onExecuteItem = { executedID = $0.id }
        vm.onDismiss = { dismissed = true }

        vm.load(items: items)
        XCTAssertEqual(vm.selectedIndex, 0)
        vm.moveSelectionDown()
        XCTAssertEqual(vm.selectedIndex, 1)
        vm.moveSelectionUp()
        XCTAssertEqual(vm.selectedIndex, 0)
        vm.cycleNextCategory()
        XCTAssertEqual(vm.selectedCategory, .pinned)
        vm.cycleNextCategory()
        XCTAssertEqual(vm.selectedCategory, .layout)
        vm.cyclePreviousCategory()
        XCTAssertEqual(vm.selectedCategory, .pinned)
        vm.cyclePreviousCategory()
        XCTAssertEqual(vm.selectedCategory, .all)
        vm.executeSelected()
        XCTAssertEqual(executedID, vm.results.first?.id)
        vm.dismiss()
        XCTAssertTrue(dismissed)

        let screenFrame = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let panelFrame = EdgeQuickSearchGeometry.panelFrame(for: screenFrame)
        XCTAssertEqual(panelFrame.width, 580)
        XCTAssertEqual(panelFrame.height, 440)
        XCTAssertEqual(panelFrame.midX, screenFrame.midX, accuracy: 1.0)
        XCTAssertGreaterThanOrEqual(panelFrame.minY, 16)
    }

    func testImplicitPinFollowsCurrentWorkspaceButExplicitSideWins() {
        let implicit = URL(string: "edgedeck://workbench/pin?url=https://example.com")!
        let explicit = URL(string: "edgedeck://workbench/pin?url=https://example.com&side=left")!
        XCTAssertEqual(EdgeDeckURLRoute.parse(implicit, defaultWorkspaceSide: .right),
                       .dockPin(.pinWebURL(urlString: "https://example.com", side: .right, title: nil, preferredWidth: nil)))
        XCTAssertEqual(EdgeDeckURLRoute.parse(explicit, defaultWorkspaceSide: .right),
                       .dockPin(.pinWebURL(urlString: "https://example.com", side: .left, title: nil, preferredWidth: nil)))
        XCTAssertNil(EdgeDeckURLRoute.parse(implicit, defaultWorkspaceSide: nil))
    }

    func testURLRoutesParsingDualSideAndPinCommands() {
        XCTAssertEqual(EdgeDeckURLRoute.parse(URL(string: "edgedeck://drawer/toggle")!), .drawerToggle(side: nil))
        XCTAssertEqual(EdgeDeckURLRoute.parse(URL(string: "edgedeck://drawer/toggle?side=left")!), .drawerToggle(side: .left))
        XCTAssertEqual(EdgeDeckURLRoute.parse(URL(string: "edgedeck://drawer/open")!), .drawerOpen(side: nil))
        XCTAssertEqual(EdgeDeckURLRoute.parse(URL(string: "edgedeck://drawer/open?side=right")!), .drawerOpen(side: .right))
        XCTAssertEqual(EdgeDeckURLRoute.parse(URL(string: "edgedeck://drawer/close")!), .drawerClose(side: nil))
        XCTAssertEqual(EdgeDeckURLRoute.parse(URL(string: "edgedeck://drawer/close?side=top")!), .drawerClose(side: .top))
        XCTAssertEqual(EdgeDeckURLRoute.parse(URL(string: "edgedeck://drawer/dock/left")!), .drawerDock(.left))
        XCTAssertEqual(EdgeDeckURLRoute.parse(URL(string: "edgedeck://drawer/dock/top")!), .drawerDock(.top))
        XCTAssertEqual(EdgeDeckURLRoute.parse(URL(string: "edgedeck://drawer/dock/right")!), .drawerDock(.right))
        XCTAssertEqual(EdgeDeckURLRoute.parse(URL(string: "edgedeck://search/toggle")!), .searchToggle)
        XCTAssertEqual(EdgeDeckURLRoute.parse(URL(string: "edgedeck://search/open")!), .searchOpen)
        XCTAssertEqual(EdgeDeckURLRoute.parse(URL(string: "edgedeck://search/close")!), .searchClose)

        let pinWebURL = URL(string: "edgedeck://workbench/pin?url=http://127.0.0.1:3847/%23overview&side=left&title=WeMediaBot&width=880")!
        XCTAssertEqual(
            EdgeDeckURLRoute.parse(pinWebURL),
            .dockPin(.pinWebURL(
                urlString: "http://127.0.0.1:3847/#overview",
                side: .left,
                title: "WeMediaBot",
                preferredWidth: 880
            ))
        )

        let pinDockURL = URL(string: "edgedeck://dock/pin?path=/Applications/WorkBuddy.app&side=left&title=WorkBuddy")!
        XCTAssertEqual(
            EdgeDeckURLRoute.parse(pinDockURL),
            .dockPin(.pinFilePath(
                path: "/Applications/WorkBuddy.app",
                side: .left,
                title: "WorkBuddy",
                preferFolderLink: false,
                preferredWidth: nil
            ))
        )

        let extURL = URL(string: "edgedeck://ext/open/hello-widget")!
        XCTAssertEqual(EdgeDeckURLRoute.parse(extURL), .extensionRoute(extURL))

        XCTAssertNil(EdgeDeckURLRoute.parse(URL(string: "https://example.com")!))
        XCTAssertNil(EdgeDeckURLRoute.parse(URL(string: "edgedeck://drawer/dock/bottom")!))
        XCTAssertNil(EdgeDeckURLRoute.parse(URL(string: "edgedeck://drawer/toggle?side=bottom")!))
        XCTAssertNil(EdgeDeckURLRoute.parse(URL(string: "edgedeck://workbench/pin?url=javascript:alert(1)")!))
        XCTAssertNil(EdgeDeckURLRoute.parse(URL(string: "edgedeck://unknown/foo")!))
    }

    func testLaunchArgumentsParsingIncludingWorkspaceAndPersonaFlags() {
        let drawerArgs = [
            "EdgeDeck",
            "--snapshot-drawer",
            "--edge=top",
            "--appearance=dark",
            "--assistant-name=Harvis",
            "--user-nickname=浩",
            "--snapshot-output=/tmp/out.png",
            "--extensions-dir=/tmp/exts",
        ]
        XCTAssertTrue(EdgeDeckLaunchArguments.isSnapshotMode(drawerArgs))
        XCTAssertTrue(EdgeDeckLaunchArguments.isDrawerSnapshot(drawerArgs))
        XCTAssertFalse(EdgeDeckLaunchArguments.isWorkspaceSnapshot(drawerArgs))
        XCTAssertFalse(EdgeDeckLaunchArguments.isSearchSnapshot(drawerArgs))
        XCTAssertEqual(EdgeDeckLaunchArguments.requestedEdge(drawerArgs), .top)
        XCTAssertEqual(EdgeDeckLaunchArguments.requestedAppearance(drawerArgs)?.name, .darkAqua)
        XCTAssertEqual(EdgeDeckLaunchArguments.assistantName(drawerArgs), "Harvis")
        XCTAssertEqual(EdgeDeckLaunchArguments.userNickname(drawerArgs), "浩")
        XCTAssertEqual(EdgeDeckLaunchArguments.snapshotOutputURL(drawerArgs)?.path, "/tmp/out.png")
        XCTAssertEqual(EdgeDeckLaunchArguments.extensionsDirectoryURL(drawerArgs)?.path, "/tmp/exts")

        let workspaceArgs = [
            "EdgeDeck",
            "--snapshot-workspace",
            "--edge=left",
            "--appearance=dark",
            "--pin-url=WeMediaBot|http://127.0.0.1:3847/#overview",
            "--pin-url=n8n|http://127.0.0.1:5678",
            "--pin-html=EdgeDeck 主页|/tmp/edgedeck-fixture/website/index.html",
            "--pin-app=/Applications/WorkBuddy.app",
            "--pin-file=/tmp/edgedeck-fixture/README.md",
            "--open-index=1",
            "--width=880",
            "--wait-ms=2500",
            "--snapshot-output=/tmp/ws.png",
        ]
        XCTAssertTrue(EdgeDeckLaunchArguments.isSnapshotMode(workspaceArgs))
        XCTAssertTrue(EdgeDeckLaunchArguments.isWorkspaceSnapshot(workspaceArgs))
        XCTAssertFalse(EdgeDeckLaunchArguments.isDrawerSnapshot(workspaceArgs))
        XCTAssertEqual(EdgeDeckLaunchArguments.requestedEdge(workspaceArgs), .left)
        XCTAssertEqual(EdgeDeckLaunchArguments.openIndex(workspaceArgs), 1)
        XCTAssertEqual(EdgeDeckLaunchArguments.requestedWidth(workspaceArgs), 880)
        XCTAssertEqual(EdgeDeckLaunchArguments.waitMilliseconds(workspaceArgs), 2500)
        XCTAssertEqual(
            EdgeDeckLaunchArguments.snapshotPinSpecs(workspaceArgs),
            [
                .url(title: "WeMediaBot", value: "http://127.0.0.1:3847/#overview"),
                .url(title: "n8n", value: "http://127.0.0.1:5678"),
                .html(title: "EdgeDeck 主页", path: "/tmp/edgedeck-fixture/website/index.html"),
                .app(title: nil, path: "/Applications/WorkBuddy.app"),
                .file(title: nil, path: "/tmp/edgedeck-fixture/README.md"),
            ]
        )

        let searchArgs = [
            "EdgeDeck",
            "--snapshot-search",
            "--appearance=light",
            "--query=停靠",
            "--snapshot-output=/tmp/search.png",
        ]
        XCTAssertTrue(EdgeDeckLaunchArguments.isSnapshotMode(searchArgs))
        XCTAssertTrue(EdgeDeckLaunchArguments.isSearchSnapshot(searchArgs))
        XCTAssertEqual(EdgeDeckLaunchArguments.requestedAppearance(searchArgs)?.name, .aqua)
        XCTAssertEqual(EdgeDeckLaunchArguments.searchQuery(searchArgs), "停靠")
        XCTAssertFalse(EdgeDeckLaunchArguments.isSnapshotMode(["EdgeDeck"]))
        XCTAssertEqual(EdgeDeckLaunchArguments.requestedAppearance(["EdgeDeck", "--appearance=obsidian"])?.name, .darkAqua)
        XCTAssertEqual(EdgeDeckLaunchArguments.requestedAppearance(["EdgeDeck", "--appearance=porcelain"])?.name, .aqua)
        XCTAssertNil(EdgeDeckLaunchArguments.requestedAppearance(["EdgeDeck", "--appearance=system"]))
        XCTAssertEqual(EdgeDeckLaunchArguments.requestedRailMode(["EdgeDeck", "--rail-mode=add"]), .add)
        XCTAssertEqual(EdgeDeckLaunchArguments.requestedRailMode(["EdgeDeck", "--rail-mode=settings"]), .settings)
        XCTAssertEqual(EdgeDeckLaunchArguments.requestedRailMode(["EdgeDeck"]), .list)

        for skin in EdgeAppearanceMode.orderedForPicker {
            let args = ["EdgeDeck", "--snapshot-drawer", "--skin=\(skin.rawValue)"]
            XCTAssertTrue(EdgeDeckLaunchArguments.hasExplicitSkinArgument(args))
            XCTAssertEqual(EdgeDeckLaunchArguments.requestedSkin(args), skin)
            XCTAssertEqual(EdgeDeckLaunchArguments.requestedAppearance(args)?.name, skin.nsAppearanceName)
        }
        XCTAssertEqual(
            EdgeDeckLaunchArguments.requestedSkin(["EdgeDeck", "--snapshot-workspace", "--skin=emerald"]),
            .emerald
        )
        XCTAssertEqual(
            EdgeDeckLaunchArguments.requestedSkin(["EdgeDeck", "--snapshot-search", "--skin=amethyst"]),
            .amethyst
        )
    }

    func testSystemProxyEnvironmentParsingAndNoProxyDefaults() {
        let clashSettings: [String: Any] = [
            "HTTPEnable": 1,
            "HTTPProxy": "127.0.0.1",
            "HTTPPort": 7890,
            "HTTPSEnable": 1,
            "HTTPSProxy": "127.0.0.1",
            "HTTPSPort": 7890,
            "SOCKSEnable": 1,
            "SOCKSProxy": "127.0.0.1",
            "SOCKSPort": 7891,
        ]
        let env = EdgeExtensionManager.proxyEnvironment(from: clashSettings)
        XCTAssertEqual(env["HTTP_PROXY"], "http://127.0.0.1:7890")
        XCTAssertEqual(env["http_proxy"], "http://127.0.0.1:7890")
        XCTAssertEqual(env["HTTPS_PROXY"], "http://127.0.0.1:7890")
        XCTAssertEqual(env["https_proxy"], "http://127.0.0.1:7890")
        XCTAssertEqual(env["ALL_PROXY"], "socks5://127.0.0.1:7891")
        XCTAssertEqual(env["all_proxy"], "socks5://127.0.0.1:7891")
        XCTAssertEqual(env["NO_PROXY"], "localhost,127.0.0.1,::1,.local")
        XCTAssertEqual(env["no_proxy"], "localhost,127.0.0.1,::1,.local")

        let httpOnlySettings: [String: Any] = [
            "HTTPEnable": 1,
            "HTTPProxy": "::1",
            "HTTPPort": 8080,
            "HTTPSEnable": 0,
            "HTTPSProxy": "127.0.0.1",
            "HTTPSPort": 8080,
        ]
        let httpOnlyEnv = EdgeExtensionManager.proxyEnvironment(from: httpOnlySettings)
        XCTAssertEqual(httpOnlyEnv["HTTP_PROXY"], "http://[::1]:8080")
        XCTAssertNil(httpOnlyEnv["HTTPS_PROXY"])
        XCTAssertEqual(httpOnlyEnv["ALL_PROXY"], "http://[::1]:8080")
        XCTAssertEqual(httpOnlyEnv["NO_PROXY"], "localhost,127.0.0.1,::1,.local")

        let disabledEnv = EdgeExtensionManager.proxyEnvironment(from: [
            "HTTPEnable": 0,
            "HTTPProxy": "127.0.0.1",
            "HTTPPort": 7890,
        ])
        XCTAssertTrue(disabledEnv.isEmpty)
        XCTAssertTrue(EdgeExtensionManager.proxyEnvironment(from: nil).isEmpty)
    }

    func testAppearanceModeResolutionAcrossDrawerAndQuickSearch() throws {
        let suiteName = "io.edgedeck.test.appearance.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let prefs = EdgeDeckPreferences(defaults: defaults)
        XCTAssertEqual(prefs.appearanceMode, .obsidian)

        let leftDrawer = EdgeDrawerController(side: .left)
        leftDrawer.attachPreferences(prefs)
        XCTAssertEqual(leftDrawer.resolvedAppearance()?.name, .darkAqua)
        XCTAssertEqual(
            EdgeQuickSearchController.resolveAppearance(explicit: nil, preferences: prefs)?.name,
            .darkAqua
        )

        prefs.appearanceMode = .porcelain
        XCTAssertEqual(leftDrawer.resolvedAppearance()?.name, .aqua)
        XCTAssertEqual(
            EdgeQuickSearchController.resolveAppearance(explicit: nil, preferences: prefs)?.name,
            .aqua
        )

        prefs.appearanceMode = .system
        XCTAssertNil(leftDrawer.resolvedAppearance())
        XCTAssertNil(EdgeQuickSearchController.resolveAppearance(explicit: nil, preferences: prefs))

        let explicitDark = NSAppearance(named: .darkAqua)
        XCTAssertEqual(
            EdgeQuickSearchController.resolveAppearance(explicit: explicitDark, preferences: prefs)?.name,
            .darkAqua
        )

        for darkSkin in EdgeAppearanceMode.darkSkins {
            prefs.appearanceMode = darkSkin
            XCTAssertEqual(leftDrawer.resolvedAppearanceMode(), darkSkin)
            XCTAssertEqual(leftDrawer.resolvedAppearance()?.name, .darkAqua)
            XCTAssertEqual(
                EdgeQuickSearchController.resolveAppearance(explicit: nil, preferences: prefs)?.name,
                .darkAqua
            )
        }
    }

    func testQuickSearchIncludesAllSevenSkinCommandsAndDispatchesSwitch() {
        let items = EdgeQuickSearchEngine.buildItems(
            dockSide: .right,
            isPinned: false,
            isDrawerVisible: false,
            extensionItems: [],
            pinnedItems: [],
            appearanceMode: .obsidian
        )

        for mode in EdgeAppearanceMode.orderedForPicker {
            let match = items.first(where: { $0.id == "action.skin.\(mode.rawValue)" })
            XCTAssertNotNil(match, "Missing Quick Search command for skin \(mode.rawValue)")
            XCTAssertEqual(match?.title, "切换皮肤 · \(mode.displayName)")
            XCTAssertEqual(match?.action, .setAppearanceMode(mode))
        }

        let midnightResults = EdgeQuickSearchEngine.filter(items, query: "午夜深蓝", category: .all)
        XCTAssertEqual(midnightResults.first?.action, .setAppearanceMode(.midnight))

        let graphiteResults = EdgeQuickSearchEngine.filter(items, query: "graphite", category: .actions)
        XCTAssertEqual(graphiteResults.first?.action, .setAppearanceMode(.graphite))

        let emeraldResults = EdgeQuickSearchEngine.filter(items, query: "幽谷墨绿", category: .all)
        XCTAssertEqual(emeraldResults.first?.action, .setAppearanceMode(.emerald))

        var appliedModes: [EdgeAppearanceMode] = []
        let handlers = EdgeQuickSearchActionHandlers(
            setAppearanceMode: { appliedModes.append($0) }
        )
        EdgeQuickSearchEngine.execute(.setAppearanceMode(.amethyst), handlers: handlers)
        EdgeQuickSearchEngine.execute(.setAppearanceMode(.graphite), handlers: handlers)
        XCTAssertEqual(appliedModes, [.amethyst, .graphite])
    }

    func testPersonaNameDefaultsAndCoordinatorDualSideIndependence() throws {
        let suiteName = "io.edgedeck.test.persona.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("edgedeck-coord-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let prefs = EdgeDeckPreferences(defaults: defaults)
        XCTAssertEqual(prefs.assistantName, EdgeDeckPreferences.defaultAssistantName)
        XCTAssertEqual(prefs.userNickname, "")
        XCTAssertNil(prefs.greetingText())

        XCTAssertTrue(prefs.setAssistantName("Harvis"))
        XCTAssertTrue(prefs.setUserNickname("浩"))
        XCTAssertEqual(prefs.assistantName, "Harvis")
        XCTAssertEqual(prefs.userNickname, "浩")
        XCTAssertTrue(prefs.greetingText()?.contains("浩") == true)
        XCTAssertFalse(prefs.setAssistantName("   "))
        XCTAssertEqual(prefs.assistantName, "Harvis")

        prefs.resetPersonaNames()
        XCTAssertEqual(prefs.assistantName, "EdgeDeck")
        XCTAssertEqual(prefs.userNickname, "")
        XCTAssertNil(prefs.greetingText())

        let pinnedStore = EdgePinnedDockStore(
            fileURL: tempRoot.appendingPathComponent("pinned.json"),
            linksDirectoryURL: tempRoot.appendingPathComponent("PinnedLinks", isDirectory: true)
        )
        let extManager = EdgeExtensionManager(
            catalog: EdgeExtensionCatalog(directoryURL: tempRoot.appendingPathComponent("Extensions", isDirectory: true)),
            trustStore: EdgeExtensionTrustStore(fileURL: tempRoot.appendingPathComponent("trust.json"))
        )
        let coordinator = EdgeDeckCoordinator(
            preferences: prefs,
            extensionManager: extManager,
            pinnedStore: pinnedStore
        )
        defer { coordinator.stopRuntime() }

        XCTAssertEqual(coordinator.controller(for: .left).fixedSide, .left)
        XCTAssertEqual(coordinator.controller(for: .right).fixedSide, .right)
        XCTAssertEqual(coordinator.controller(for: .top).fixedSide, .top)
        XCTAssertTrue(coordinator.controller(for: .left) !== coordinator.controller(for: .right))

        let route = try EdgeDockURLRouter.parse(
            URL(string: "edgedeck://workbench/pin?url=http://127.0.0.1:5678&side=left&title=n8n&width=860")!
        )
        let pinned = try pinnedStore.apply(route)
        XCTAssertEqual(pinned.title, "n8n")
        XCTAssertEqual(pinned.side, .left)
        XCTAssertEqual(pinned.preferredWidth, 860)
    }

    func testWorkbenchBridgeInjectsEdgeDeckAndHarvisCompatibility() {
        let item = makeSampleExtensionItem(trusted: true)
        let script = EdgeWorkbenchBridgeScript.makeUserScriptSource(for: item.descriptor)
        XCTAssertTrue(script.contains("window.edgedeck = bridge;"))
        XCTAssertTrue(script.contains("window.harvis = bridge;"))
        XCTAssertTrue(script.contains("invoke(action, params = {})"))
        XCTAssertTrue(script.contains(item.id))
    }

    func testExtensionManagerScaffoldInvokeRefreshAndRevoke() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("edgedeck-ext-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let extDir = tempRoot.appendingPathComponent("Extensions", isDirectory: true)
        let trustFile = tempRoot.appendingPathComponent("trust.json")
        let manager = EdgeExtensionManager(
            catalog: EdgeExtensionCatalog(directoryURL: extDir),
            trustStore: EdgeExtensionTrustStore(fileURL: trustFile)
        )

        let createdURL = try manager.scaffoldStarterExtension(openFinder: false)
        let createdID = createdURL.lastPathComponent

        XCTAssertEqual(manager.items.count, 1)
        XCTAssertEqual(manager.items.first?.id, createdID)
        XCTAssertEqual(manager.items.first?.isTrusted, true)

        await manager.refreshCard(extensionID: createdID)
        XCTAssertNotNil(manager.item(for: createdID)?.cardSnapshot)

        let prompt = manager.aiExtensionPromptText
        XCTAssertTrue(prompt.contains("manifest.json"))
        XCTAssertTrue(prompt.contains("EDGEDECK_EXT_ID"))
        XCTAssertTrue(prompt.contains("window.edgedeck.invoke"))

        manager.revoke(createdID)
        XCTAssertEqual(manager.item(for: createdID)?.isTrusted, false)

        let firstActionID = try XCTUnwrap(manager.item(for: createdID)?.descriptor.manifest.actions.first?.id)
        do {
            _ = try await manager.invoke(extensionID: createdID, actionID: firstActionID)
            XCTFail("Expected untrusted extension invoke to fail")
        } catch let error as EdgeExtensionError {
            XCTAssertEqual(error, .notTrusted(createdID))
        }
    }

    private func makeSampleExtensionItem(trusted: Bool) -> EdgeExtensionItem {
        let manifest = EdgeExtensionManifest(
            id: "demo-ext",
            name: "示例扩展",
            version: "1.0.0",
            subtitle: "演示卡片与快捷动作",
            icon: "sparkles",
            entry: "panel/index.html",
            statusAction: "status",
            quickActionIDs: ["ping"],
            hasWorkbench: true,
            actions: [
                EdgeExtensionAction(
                    id: "status",
                    title: "状态",
                    executablePath: "actions/demo.py",
                    readOnly: true
                ),
                EdgeExtensionAction(
                    id: "ping",
                    title: "测试动作",
                    executablePath: "actions/demo.py",
                    allowURLTrigger: true
                ),
            ]
        )
        let descriptor = EdgeExtensionDescriptor(
            rootURL: URL(fileURLWithPath: "/tmp/demo-ext", isDirectory: true),
            manifest: manifest
        )
        return EdgeExtensionItem(
            descriptor: descriptor,
            isTrusted: trusted,
            fingerprintSummary: "abcd1234",
            cardSnapshot: trusted
                ? EdgeExtensionCardSnapshot(badge: "在线", tone: "ok", summary: "运行正常")
                : nil
        )
    }
}
