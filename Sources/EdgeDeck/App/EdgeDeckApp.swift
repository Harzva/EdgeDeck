import AppKit
import Combine
import Darwin
import EdgeDeckCore
import os
import SwiftUI

public enum EdgeSnapshotPinSpec: Equatable, Sendable {
    case url(title: String?, value: String)
    case html(title: String?, path: String)
    case app(title: String?, path: String)
    case file(title: String?, path: String)
    case snippet(title: String?, text: String)
}

public enum EdgeDeckLaunchArguments {
    public static let cliFlag = "--cli"
    public static let snapshotDrawerFlag = "--snapshot-drawer"
    public static let snapshotWorkspaceFlag = "--snapshot-workspace"
    public static let snapshotSearchFlag = "--snapshot-search"
    public static let snapshotVenomFlag = "--snapshot-venom"
    public static let snapshotPerimeterVenomFlag = "--snapshot-perimeter-venom"
    public static let snapshotIslandFlag = "--snapshot-island"
    public static let islandStatePrefix = "--island-state="
    public static let islandNotchFlag = "--island-notch"
    public static let snapshotScreenshotsFlag = "--snapshot-screenshots"
    public static let snapshotMarketFlag = "--snapshot-market"
    public static let snapshotSkinsFlag = "--snapshot-skins"
    public static let snapshotAgentFlag = "--snapshot-agent"
    public static let edgePrefix = "--edge="
    public static let appearancePrefix = "--appearance="
    public static let skinPrefix = "--skin="
    public static let surfaceStylePrefix = "--surface-style="
    public static let focusHoverIDPrefix = "--focus-hover-id="
    public static let widgetLayoutPrefix = "--widget-layout="
    public static let widgetTabPrefix = "--widget-tab="
    public static let widgetFocusPrefix = "--widget-focus="
    public static let snapshotOutputPrefix = "--snapshot-output="
    public static let queryPrefix = "--query="
    public static let extensionsDirPrefix = "--extensions-dir="
    public static let screenshotsDirPrefix = "--screenshots-dir="
    public static let marketTabPrefix = "--market-tab="
    public static let skinMarketTabPrefix = "--skin-market-tab="
    public static let marketCategoryPrefix = "--market-category="
    public static let marketExtPrefix = "--market-ext="
    public static let marketViewPrefix = "--market-view="
    public static let marketStarterSheetFlag = "--market-starter-sheet"
    public static let pinURLPrefix = "--pin-url="
    public static let pinHTMLPrefix = "--pin-html="
    public static let pinAppPrefix = "--pin-app="
    public static let pinFilePrefix = "--pin-file="
    public static let pinSnippetPrefix = "--pin-snippet="
    public static let seedCopyCountsPrefix = "--seed-copy-counts="
    public static let openIndexPrefix = "--open-index="
    public static let widthPrefix = "--width="
    public static let waitMsPrefix = "--wait-ms="
    public static let assistantNamePrefix = "--assistant-name="
    public static let userNicknamePrefix = "--user-nickname="
    public static let railModePrefix = "--rail-mode="
    public static let dockLayoutPrefix = "--dock-layout="
    public static let dockTabPrefix = "--dock-tab="
    public static let publicAIOnlyFlag = "--public-ai-only"
    public static let openWorkbenchFlag = "--open-workbench"

    public static func isSnapshotMode(_ arguments: [String]) -> Bool {
        arguments.contains(snapshotDrawerFlag)
            || arguments.contains(snapshotWorkspaceFlag)
            || arguments.contains(snapshotSearchFlag)
            || arguments.contains(snapshotVenomFlag)
            || arguments.contains(snapshotPerimeterVenomFlag)
            || arguments.contains(snapshotIslandFlag)
            || arguments.contains(snapshotScreenshotsFlag)
            || arguments.contains(snapshotMarketFlag)
            || arguments.contains(snapshotSkinsFlag)
            || arguments.contains(snapshotAgentFlag)
            || snapshotOutputURL(arguments) != nil
    }

    public static func isDrawerSnapshot(_ arguments: [String]) -> Bool {
        arguments.contains(snapshotDrawerFlag)
    }

    public static func isWorkspaceSnapshot(_ arguments: [String]) -> Bool {
        arguments.contains(snapshotWorkspaceFlag)
    }

    public static func isSearchSnapshot(_ arguments: [String]) -> Bool {
        arguments.contains(snapshotSearchFlag)
    }

    public static func isVenomSnapshot(_ arguments: [String]) -> Bool {
        arguments.contains(snapshotVenomFlag)
    }

    public static func isPerimeterVenomSnapshot(_ arguments: [String]) -> Bool {
        arguments.contains(snapshotPerimeterVenomFlag)
    }

    public static func isIslandSnapshot(_ arguments: [String]) -> Bool {
        arguments.contains(snapshotIslandFlag)
    }

    public static func requestedIslandState(_ arguments: [String]) -> EdgeDynamicIslandExpansionState {
        guard let raw = value(after: islandStatePrefix, in: arguments)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased(),
              let parsed = EdgeDynamicIslandExpansionState(rawValue: raw) else {
            return .compact
        }
        return parsed
    }

    public static func isIslandHardwareNotch(_ arguments: [String]) -> Bool {
        arguments.contains(islandNotchFlag)
    }

    public static func isScreenshotsSnapshot(_ arguments: [String]) -> Bool {
        arguments.contains(snapshotScreenshotsFlag)
    }

    public static func isMarketSnapshot(_ arguments: [String]) -> Bool {
        arguments.contains(snapshotMarketFlag)
    }

    public static func isSkinsSnapshot(_ arguments: [String]) -> Bool {
        arguments.contains(snapshotSkinsFlag)
    }

    public static func isAgentSnapshot(_ arguments: [String]) -> Bool {
        arguments.contains(snapshotAgentFlag)
    }

    public static func requestedEdge(_ arguments: [String]) -> EdgeDockSide? {
        guard let raw = value(after: edgePrefix, in: arguments)?.lowercased() else {
            return nil
        }
        return EdgeDockSide(rawValue: raw)
    }

    public static func hasExplicitAppearanceArgument(_ arguments: [String]) -> Bool {
        value(after: appearancePrefix, in: arguments) != nil
    }

    public static func hasExplicitSkinArgument(_ arguments: [String]) -> Bool {
        value(after: skinPrefix, in: arguments) != nil
    }

    public static func requestedSkinID(_ arguments: [String]) -> String? {
        guard let raw = value(after: skinPrefix, in: arguments)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        return raw
    }

    public static func requestedSurfaceStyle(_ arguments: [String]) -> EdgeSurfaceStyle? {
        guard let raw = value(after: surfaceStylePrefix, in: arguments)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased(),
              !raw.isEmpty else {
            return nil
        }
        return EdgeSurfaceStyle(rawValue: raw)
    }

    public static func requestedFocusHoverID(_ arguments: [String]) -> String? {
        guard let raw = value(after: focusHoverIDPrefix, in: arguments)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        return raw
    }

    public static func requestedWidgetLayout(_ arguments: [String]) -> EdgeWidgetLayoutMode? {
        guard let raw = value(after: widgetLayoutPrefix, in: arguments)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased(),
              !raw.isEmpty else {
            return nil
        }
        return EdgeWidgetLayoutMode(rawValue: raw)
    }

    public static func requestedWidgetTab(_ arguments: [String]) -> EdgeWidgetDeckTab? {
        guard let raw = value(after: widgetTabPrefix, in: arguments)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased(),
              !raw.isEmpty else {
            return nil
        }
        return EdgeWidgetDeckTab.normalize(raw)
    }

    public static func requestedWidgetDetailFocusID(_ arguments: [String]) -> String? {
        guard let raw = value(after: widgetFocusPrefix, in: arguments)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        return raw
    }

    public static func isPublicAIOnly(_ arguments: [String]) -> Bool {
        arguments.contains(publicAIOnlyFlag)
    }

    public static func requestedSkin(_ arguments: [String]) -> EdgeAppearanceMode? {
        if let rawSkin = value(after: skinPrefix, in: arguments)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           let parsed = parseAppearanceMode(rawSkin) {
            return parsed
        }
        if let rawAppearance = value(after: appearancePrefix, in: arguments)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           let parsed = parseAppearanceMode(rawAppearance) {
            return parsed
        }
        return nil
    }

    public static func requestedAppearance(_ arguments: [String]) -> NSAppearance? {
        if let rawSkin = value(after: skinPrefix, in: arguments)?.trimmingCharacters(in: .whitespacesAndNewlines) {
            let lowered = rawSkin.lowercased()
            if let skin = parseAppearanceMode(lowered) {
                return skin.nsAppearanceName.flatMap { NSAppearance(named: $0) }
            }
            if let preset = EdgeSkinPresets.preset(id: rawSkin) ?? EdgeSkinPresets.preset(id: lowered) {
                return NSAppearance(named: preset.isDark ? .darkAqua : .aqua)
            }
        }
        guard let raw = value(after: appearancePrefix, in: arguments)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else {
            return nil
        }
        if let skin = parseAppearanceMode(raw) {
            return skin.nsAppearanceName.flatMap { NSAppearance(named: $0) }
        }
        return nil
    }

    public static func screenshotsDirectoryURL(_ arguments: [String]) -> URL? {
        guard let raw = value(after: screenshotsDirPrefix, in: arguments), !raw.isEmpty else {
            return nil
        }
        return URL(fileURLWithPath: raw, isDirectory: true)
    }

    public static func requestedMarketTab(_ arguments: [String]) -> EdgeMarketplaceTab? {
        guard let raw = value(after: marketTabPrefix, in: arguments)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else {
            return nil
        }
        return EdgeMarketplaceTab(rawValue: raw)
    }

    public static func requestedSkinMarketTab(_ arguments: [String]) -> EdgeAppearanceMarketTab? {
        guard let raw = value(after: skinMarketTabPrefix, in: arguments)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        if let exact = EdgeAppearanceMarketTab(rawValue: raw) {
            return exact
        }
        switch raw.lowercased() {
        case "skins", "skin", "themes", "theme":
            return .skins
        case "wallpaper", "desktop-wallpapers":
            return .wallpapers
        case "suite", "theme-suites":
            return .suites
        case "logopacks", "logo-packs", "logo_packs", "logos", "icons", "iconpacks", "icon-packs":
            return .logoPacks
        default:
            return nil
        }
    }

    public static func requestedMarketCategory(_ arguments: [String]) -> EdgeMarketplaceCategory? {
        guard let raw = value(after: marketCategoryPrefix, in: arguments)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased(),
              !raw.isEmpty else {
            return nil
        }
        if let direct = EdgeMarketplaceCategory(rawValue: raw) {
            return direct
        }
        switch raw {
        case "all", "全部":
            return .all
        case "ai", "agent", "compute", "gpu":
            return .ai
        case "workspace", "workbench", "工作台":
            return .workspace
        case "system", "monitor", "系统":
            return .system
        case "connector", "bridge", "连接器":
            return .connector
        default:
            return nil
        }
    }

    public static func requestedMarketExtensionID(_ arguments: [String]) -> String? {
        guard let raw = value(after: marketExtPrefix, in: arguments)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        return raw
    }

    public static func requestedMarketViewMode(_ arguments: [String]) -> EdgeMarketplaceViewMode? {
        guard let raw = value(after: marketViewPrefix, in: arguments)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased(),
              !raw.isEmpty else {
            return nil
        }
        return EdgeMarketplaceViewMode(rawValue: raw)
    }

    public static func isMarketStarterSheetRequested(_ arguments: [String]) -> Bool {
        arguments.contains(marketStarterSheetFlag)
    }

    private static func parseAppearanceMode(_ raw: String) -> EdgeAppearanceMode? {
        switch raw {
        case "dark", "obsidian":
            return .obsidian
        case "midnight":
            return .midnight
        case "graphite":
            return .graphite
        case "emerald":
            return .emerald
        case "amethyst":
            return .amethyst
        case "light", "porcelain":
            return .porcelain
        case "system":
            return .system
        default:
            return nil
        }
    }

    public static func requestedRailMode(_ arguments: [String]) -> EdgeWorkspaceRailInitialMode {
        guard let raw = value(after: railModePrefix, in: arguments)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return .list
        }
        if let exact = EdgeWorkspaceRailInitialMode(rawValue: raw) {
            return exact
        }
        let lowered = raw.lowercased()
        if let lowerMatch = EdgeWorkspaceRailInitialMode(rawValue: lowered) {
            return lowerMatch
        }
        switch lowered {
        case "projects", "project", "proj":
            return .projects
        case "aicollector", "ai-collector", "ai_collector", "ai":
            return .aiCollector
        case "workbenchcollector", "workbench-collector", "workbench_collector", "wb":
            return .workbenchCollector
        default:
            return .list
        }
    }

    public static func requestedDockLayout(_ arguments: [String]) -> EdgePinnedLayoutMode? {
        guard let raw = value(after: dockLayoutPrefix, in: arguments)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased(),
              !raw.isEmpty else {
            return nil
        }
        return EdgePinnedLayoutMode(rawValue: raw)
    }

    public static func requestedDockTabRaw(_ arguments: [String]) -> String? {
        guard let raw = value(after: dockTabPrefix, in: arguments)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased(),
              !raw.isEmpty else {
            return nil
        }
        switch raw {
        case "workbench", "workbenches", "工作台":
            return "web"
        default:
            guard EdgeDeckPreferences.validDockTabRawValues.contains(raw) else {
                return nil
            }
            return raw
        }
    }

    public static func snapshotOutputURL(_ arguments: [String]) -> URL? {
        guard let raw = value(after: snapshotOutputPrefix, in: arguments), !raw.isEmpty else {
            return nil
        }
        return URL(fileURLWithPath: raw)
    }

    public static func searchQuery(_ arguments: [String]) -> String {
        value(after: queryPrefix, in: arguments) ?? ""
    }

    public static func extensionsDirectoryURL(_ arguments: [String]) -> URL? {
        guard let raw = value(after: extensionsDirPrefix, in: arguments), !raw.isEmpty else {
            return nil
        }
        return URL(fileURLWithPath: raw, isDirectory: true)
    }

    public static func snapshotPinSpecs(_ arguments: [String]) -> [EdgeSnapshotPinSpec] {
        var specs: [EdgeSnapshotPinSpec] = []
        for arg in arguments {
            if arg.hasPrefix(pinURLPrefix) {
                let raw = String(arg.dropFirst(pinURLPrefix.count))
                let parsed = splitTitleAndValue(raw)
                if !parsed.value.isEmpty {
                    specs.append(.url(title: parsed.title, value: parsed.value))
                }
            } else if arg.hasPrefix(pinHTMLPrefix) {
                let raw = String(arg.dropFirst(pinHTMLPrefix.count))
                let parsed = splitTitleAndValue(raw)
                if !parsed.value.isEmpty {
                    specs.append(.html(title: parsed.title, path: parsed.value))
                }
            } else if arg.hasPrefix(pinAppPrefix) {
                let raw = String(arg.dropFirst(pinAppPrefix.count))
                let parsed = splitTitleAndValue(raw)
                if !parsed.value.isEmpty {
                    specs.append(.app(title: parsed.title, path: parsed.value))
                }
            } else if arg.hasPrefix(pinFilePrefix) {
                let raw = String(arg.dropFirst(pinFilePrefix.count))
                let parsed = splitTitleAndValue(raw)
                if !parsed.value.isEmpty {
                    specs.append(.file(title: parsed.title, path: parsed.value))
                }
            } else if arg.hasPrefix(pinSnippetPrefix) {
                let raw = String(arg.dropFirst(pinSnippetPrefix.count))
                let parsed = splitTitleAndValue(raw)
                if !parsed.value.isEmpty {
                    specs.append(.snippet(title: parsed.title, text: parsed.value))
                }
            }
        }
        return specs
    }

    public static func seedCopyCounts(_ arguments: [String]) -> [(index: Int, count: Int)] {
        guard let raw = value(after: seedCopyCountsPrefix, in: arguments)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return []
        }
        var parsed: [(index: Int, count: Int)] = []
        for entry in raw.split(separator: ",") {
            let parts = entry.split(separator: ":")
            guard parts.count == 2,
                  let idx = Int(parts[0].trimmingCharacters(in: .whitespaces)),
                  let count = Int(parts[1].trimmingCharacters(in: .whitespaces)),
                  idx >= 0, count > 0 else {
                continue
            }
            parsed.append((index: idx, count: min(count, 99)))
        }
        return parsed
    }

    public static func openIndex(_ arguments: [String]) -> Int? {
        guard let raw = value(after: openIndexPrefix, in: arguments),
              let parsed = Int(raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              parsed >= 0 else {
            return nil
        }
        return parsed
    }

    public static func requestedWidth(_ arguments: [String]) -> CGFloat? {
        guard let raw = value(after: widthPrefix, in: arguments),
              let parsed = Double(raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              parsed.isFinite, parsed > 0 else {
            return nil
        }
        return CGFloat(parsed)
    }

    public static func waitMilliseconds(_ arguments: [String]) -> Int? {
        guard let raw = value(after: waitMsPrefix, in: arguments),
              let parsed = Int(raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              parsed >= 0 else {
            return nil
        }
        return parsed
    }

    public static func assistantName(_ arguments: [String]) -> String? {
        guard let raw = value(after: assistantNamePrefix, in: arguments) else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public static func userNickname(_ arguments: [String]) -> String? {
        guard let raw = value(after: userNicknamePrefix, in: arguments) else {
            return nil
        }
        return raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func value(after prefix: String, in arguments: [String]) -> String? {
        guard let arg = arguments.first(where: { $0.hasPrefix(prefix) }) else {
            return nil
        }
        return String(arg.dropFirst(prefix.count))
    }

    private static func splitTitleAndValue(_ raw: String) -> (title: String?, value: String) {
        if let pipeIndex = raw.firstIndex(of: "|") {
            let titlePart = raw[..<pipeIndex].trimmingCharacters(in: .whitespacesAndNewlines)
            let valuePart = raw[raw.index(after: pipeIndex)...].trimmingCharacters(in: .whitespacesAndNewlines)
            return (titlePart.isEmpty ? nil : titlePart, valuePart)
        }
        return (nil, raw.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

public enum EdgeDeckURLRoute: Equatable, Sendable {
    case drawerToggle(side: EdgeDockSide? = nil)
    case drawerOpen(side: EdgeDockSide? = nil)
    case drawerClose(side: EdgeDockSide? = nil)
    case drawerDock(EdgeDockSide)
    case dockPin(EdgeDockURLRoute)
    case searchToggle
    case searchOpen
    case searchClose
    case reloadAll
    case extensionRoute(URL)

    public static func parse(_ url: URL, defaultWorkspaceSide: EdgeDockSide? = .left) -> EdgeDeckURLRoute? {
        guard url.scheme?.lowercased() == "edgedeck",
              let host = url.host?.lowercased() else {
            return nil
        }

        if host == "reload" {
            let trimmedPath = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard trimmedPath.isEmpty, url.query == nil, url.fragment == nil else { return nil }
            return .reloadAll
        }

        if host == "ext" {
            return .extensionRoute(url)
        }

        if host == "workbench" || host == "dock" {
            guard let dockRoute = try? EdgeDockURLRouter.parse(url, defaultSide: defaultWorkspaceSide) else {
                return nil
            }
            return .dockPin(dockRoute)
        }

        let components = url.path
            .split(separator: "/", omittingEmptySubsequences: true)
            .map { String($0).lowercased() }

        switch host {
        case "drawer":
            let verb = components.first ?? "toggle"
            switch verb {
            case "toggle", "open", "close":
                guard components.count <= 1 else { return nil }
                let parsedSide: EdgeDockSide?
                do {
                    parsedSide = try parseOptionalSideQuery(from: url)
                } catch {
                    return nil
                }
                switch verb {
                case "toggle": return .drawerToggle(side: parsedSide)
                case "open": return .drawerOpen(side: parsedSide)
                case "close": return .drawerClose(side: parsedSide)
                default: return nil
                }
            case "dock":
                guard components.count == 2,
                      let side = EdgeDockSide(rawValue: components[1]) else {
                    return nil
                }
                return .drawerDock(side)
            default:
                return nil
            }
        case "search":
            let verb = components.first ?? "toggle"
            guard components.count <= 1 else { return nil }
            switch verb {
            case "toggle": return .searchToggle
            case "open": return .searchOpen
            case "close": return .searchClose
            default: return nil
            }
        default:
            return nil
        }
    }

    private enum SideQueryError: Error {
        case invalidSide
    }

    private static func parseOptionalSideQuery(from url: URL) throws -> EdgeDockSide? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let raw = components.queryItems?.first(where: { $0.name.lowercased() == "side" })?.value else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return nil }
        guard let side = EdgeDockSide(rawValue: trimmed) else {
            throw SideQueryError.invalidSide
        }
        return side
    }
}

enum EdgeDeckSingleInstance {
    static func existingApplication(
        bundleIdentifier: String? = Bundle.main.bundleIdentifier,
        currentProcessIdentifier: pid_t = ProcessInfo.processInfo.processIdentifier
    ) -> NSRunningApplication? {
        guard let bundleIdentifier, !bundleIdentifier.isEmpty else { return nil }
        return NSRunningApplication
            .runningApplications(withBundleIdentifier: bundleIdentifier)
            .first { app in
                app.processIdentifier != currentProcessIdentifier && !app.isTerminated
            }
    }
}

@MainActor
final class EdgeDeckCoordinator: ObservableObject {
    static let shared = EdgeDeckCoordinator()

    let preferences: EdgeDeckPreferences
    let extensionManager: EdgeExtensionManager
    let pinnedStore: EdgePinnedDockStore
    let skinStore: EdgeSkinStore
    let logoPackStore: EdgeLogoPackStore
    let screenshotStore: EdgeScreenshotShelfStore
    let fileWatchCoordinator: EdgeFileWatchCoordinator
    let paths: EdgeAppPaths

    @Published private(set) var visibleSides: Set<EdgeDockSide> = []

    private(set) var drawerControllers: [EdgeDockSide: EdgeDrawerController]
    private(set) var venomControllers: [EdgeDockSide: EdgeVenomOverlayController]
    private var hoverSensors: [EdgeDockSide: EdgeHoverSensor]
    private lazy var systemScreenshots = EdgeSystemScreenshotReceiver(store: screenshotStore)
    private lazy var imageDropArc = EdgeImageDropArcController(screenshotStore: screenshotStore, paths: paths)
    private let hotkeyManager = EdgeGlobalHotkeyManager()
    private var cancellables: Set<AnyCancellable> = []
    private var screenshotHighlightClearTask: Task<Void, Never>?
    private var agentSettings: EdgeDeckAGSetRuntime?
    private var agentSettingsServer: EdgeAGSetLocalServer?
    private var started = false
    private static let agentLogger = Logger(subsystem: "io.edgedeck.app", category: "Agent")

    init(
        preferences: EdgeDeckPreferences = .shared,
        extensionManager: EdgeExtensionManager = .shared,
        pinnedStore: EdgePinnedDockStore = .shared,
        skinStore: EdgeSkinStore = .shared,
        logoPackStore: EdgeLogoPackStore = .shared,
        screenshotStore: EdgeScreenshotShelfStore = .shared,
        fileWatchCoordinator: EdgeFileWatchCoordinator = .shared,
        paths: EdgeAppPaths = .shared
    ) {
        self.preferences = preferences
        self.extensionManager = extensionManager
        self.pinnedStore = pinnedStore
        self.skinStore = skinStore
        self.logoPackStore = logoPackStore
        self.screenshotStore = screenshotStore
        self.fileWatchCoordinator = fileWatchCoordinator
        self.paths = paths

        var controllers: [EdgeDockSide: EdgeDrawerController] = [:]
        var sensors: [EdgeDockSide: EdgeHoverSensor] = [:]
        var venoms: [EdgeDockSide: EdgeVenomOverlayController] = [:]
        let initialSkin = skinStore.activeSkin
        for side in EdgeDockSide.allCases {
            controllers[side] = EdgeDrawerController(
                side: side,
                pinnedStore: pinnedStore,
                skinStore: skinStore,
                screenshotStore: screenshotStore
            )
            sensors[side] = EdgeHoverSensor(side: side)
            venoms[side] = EdgeVenomOverlayController(
                side: side,
                skin: initialSkin,
                isEnabled: preferences.venomEdgeEnabled
            )
        }
        self.drawerControllers = controllers
        self.hoverSensors = sensors
        self.venomControllers = venoms
    }

    var drawerController: EdgeDrawerController {
        controller(for: preferences.dockSide)
    }

    var isAnyDrawerVisible: Bool {
        !visibleSides.isEmpty || drawerControllers.values.contains(where: \.isVisible)
    }

    func controller(for side: EdgeDockSide) -> EdgeDrawerController {
        if let existing = drawerControllers[side] {
            return existing
        }
        let created = EdgeDrawerController(
            side: side,
            pinnedStore: pinnedStore,
            skinStore: skinStore,
            screenshotStore: screenshotStore
        )
        drawerControllers[side] = created
        return created
    }

    func hoverSensor(for side: EdgeDockSide) -> EdgeHoverSensor {
        if let existing = hoverSensors[side] {
            return existing
        }
        let created = EdgeHoverSensor(side: side)
        hoverSensors[side] = created
        return created
    }

    func venomController(for side: EdgeDockSide) -> EdgeVenomOverlayController {
        if let existing = venomControllers[side] {
            return existing
        }
        let created = EdgeVenomOverlayController(
            side: side,
            skin: skinStore.activeSkin,
            isEnabled: preferences.venomEdgeEnabled
        )
        venomControllers[side] = created
        return created
    }

    func isDrawerVisible(on side: EdgeDockSide) -> Bool {
        visibleSides.contains(side) || drawerControllers[side]?.isVisible == true
    }

    func startRuntime() {
        guard !started else { return }
        started = true
        EdgeDisplayTopologyManager.shared.refresh()

        _ = try? EdgeAgentBridge.syncSchemas(to: paths.schemasDirectory)
        EdgeFinderServiceInstaller.installIfNeeded()
        skinStore.reload()
        logoPackStore.reload()
        applyActiveThemeToRuntime()

        cancellables.removeAll()
        preferences.$appearanceMode
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] _ in
                Task { @MainActor in self?.applyActiveThemeToRuntime() }
            }
            .store(in: &cancellables)

        preferences.$activeSkinID
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] _ in
                Task { @MainActor in self?.applyActiveThemeToRuntime() }
            }
            .store(in: &cancellables)

        preferences.$edgeSkinOverrides
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] _ in
                Task { @MainActor in self?.applyActiveThemeToRuntime() }
            }
            .store(in: &cancellables)

        skinStore.$skins
            .dropFirst()
            .sink { [weak self] _ in
                Task { @MainActor in self?.applyActiveThemeToRuntime() }
            }
            .store(in: &cancellables)

        preferences.$venomEdgeEnabled
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] enabled in
                Task { @MainActor in
                    guard let self else { return }
                    for side in EdgeDockSide.allCases {
                        self.venomControllers[side]?.setEnabled(enabled)
                    }
                }
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: EdgeDisplayTopologyManager.didChangeNotification)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    for side in EdgeDockSide.allCases { self.venomControllers[side]?.tearDown() }
                    self.imageDropArc.resetFeedback()
                }
            }
            .store(in: &cancellables)
        preferences.$displayBindings
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    for side in EdgeDockSide.allCases { self.venomControllers[side]?.tearDown() }
                    self.imageDropArc.resetFeedback()
                }
            }
            .store(in: &cancellables)

        for side in EdgeDockSide.allCases {
            let sideController = controller(for: side)
            let sideSensor = hoverSensor(for: side)
            if side == .left {
                sideSensor.onPresentDragSurface = { [weak self] pasteboard in
                    self?.imageDropArc.surface(for: pasteboard)
                }
            }
            let sideVenom = venomController(for: side)
            sideVenom.setEnabled(preferences.venomEdgeEnabled)
            sideVenom.updateSkin(skinStore.activeSkin)

            sideController.attachPreferences(preferences)
            sideController.onVisibilityChange = { [weak self] visible in
                guard let self else { return }
                self.hoverSensors[side]?.setPaused(visible)
                self.venomControllers[side]?.setSuppressed(visible)
                if side == .top {
                    EdgeDynamicIslandController.shared.setSuppressedByTopDrawer(visible)
                }
                if visible {
                    self.visibleSides.insert(side)
                    EdgeClipboardHistoryMonitor.shared.captureIfChanged()
                } else {
                    self.visibleSides.remove(side)
                }
                self.pushAsideSideVisibilityChanged()
            }
            sideSensor.start(
                preferences: preferences,
                onTrigger: { [weak self] in
                    self?.openDrawer(on: side)
                },
                onDragHoverEdge: { [weak self] draggedSide in
                    self?.handleEdgeDragHover(on: draggedSide)
                },
                onDropURLsOrStrings: { [weak self] droppedSide, urls, strings in
                    self?.handleEdgeDrop(on: droppedSide, urls: urls, strings: strings) ?? false
                },
                onHoverPointerMoved: { [weak self] movedSide, screenPoint, isInside in
                    guard let self else { return }
                    let placement = EdgeDisplayTopologyManager.shared.placement(for: movedSide, preferences: self.preferences)
                    self.venomControllers[movedSide]?.updatePointer(
                        screenPoint: screenPoint,
                        isInside: isInside && placement?.triggerVisibleFrame != nil,
                        routedVisibleFrame: placement?.triggerVisibleFrame,
                        routedScreenScale: placement?.display.backingScaleFactor
                    )
                }
            )
        }

        screenshotStore.refreshNow()
        screenshotStore.onNewScreenshotsDetected = { [weak self] newItems in
            self?.handleNewScreenshotsDetected(newItems)
        }

        startFileWatchCoordinator()
        systemScreenshots.start()
        EdgeMacActivityMonitor.shared.start()
        EdgeClipboardHistoryMonitor.shared.start()
        extensionManager.onBeforeInvoke = { extID, actionID in
            if extID == EdgeMacActivityStore.extensionID && actionID != "clear_history" {
                EdgeMacActivityMonitor.shared.flushNow()
            }
            if extID == EdgeClipboardHistoryStore.extensionID
                && !Self.clipboardMutatingActions.contains(actionID) {
                EdgeClipboardHistoryMonitor.shared.captureIfChanged()
            }
        }
        extensionManager.onAfterInvoke = { extID, actionID in
            if extID == EdgeMacActivityStore.extensionID && actionID == "clear_history" {
                EdgeMacActivityMonitor.shared.syncAfterExternalClear()
            }
            if extID == EdgeClipboardHistoryStore.extensionID
                && Self.clipboardMutatingActions.contains(actionID) {
                EdgeClipboardHistoryMonitor.shared.syncAfterExternalMutation()
            }
        }
        EdgeScreenRecorderEngine.shared.$state
            .sink { [weak self] _ in
                Task { @MainActor in
                    guard self != nil else { return }
                    EdgeRecordingHUDController.shared.sync(
                        engine: EdgeScreenRecorderEngine.shared,
                        onStop: {
                            Task { @MainActor in
                                await EdgeScreenRecorderEngine.shared.stopRecording(cancelled: false)
                            }
                        },
                        onCancel: {
                            Task { @MainActor in
                                await EdgeScreenRecorderEngine.shared.stopRecording(cancelled: true)
                            }
                        }
                    )
                }
            }
            .store(in: &cancellables)

        EdgeScreenRecorderEngine.shared.onRecordingFinished = { [weak self] _ in
            guard let self else { return }
            if self.preferences.autoRevealDrawerOnNewScreenshot {
                EdgeScreenRecorderEngine.shared.revealRecorderOnShelfAppearance = false
                EdgeScreenRecorderEngine.shared.revealVideosOnShelfAppearance = true
                self.openScreenshotShelf()
                NotificationCenter.default.post(
                    name: EdgeScreenRecorderEngine.didFinishRecordingRevealNotification,
                    object: nil
                )
            }
        }

        EdgeDynamicIslandController.shared.start(
            preferences: preferences,
            pinnedStore: pinnedStore,
            skinStore: skinStore,
            screenshotStore: screenshotStore,
            onOpenFullShelf: { [weak self] in
                self?.openScreenshotShelf()
            },
            onOpenTopShelf: { [weak self] in
                self?.openDrawer(on: .top)
            }
        )
        startPushAsideManager()
        extensionManager.start(autoRefresh: true, useInternalWatcher: false)
        EdgeAppUpdateManager.shared.start(
            preferences: preferences,
            autoCheckEnabled: preferences.autoCheckAppUpdates
        )
        preferences.$autoCheckAppUpdates
            .dropFirst()
            .removeDuplicates()
            .sink { enabled in
                Task { @MainActor in
                    EdgeAppUpdateManager.shared.setAutomaticChecksEnabled(enabled)
                }
            }
            .store(in: &cancellables)
        preferences.$screenshotAuthorizedFolderPath
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] _ in
                Task { @MainActor in
                    self?.syncFileWatchScreenshotDirectories()
                }
            }
            .store(in: &cancellables)
        EdgeMarketplaceUpdateCoordinator.shared.onMetadataPersisted = { [weak self] etag, checkedAt in
            guard let self else { return }
            self.preferences.marketplaceIndexETag = etag
            self.preferences.lastMarketplaceUpdateCheckAt = checkedAt
        }
        EdgeMarketplaceUpdateCoordinator.shared.scheduleStartupCheck(
            extensionManager: extensionManager,
            preferences: preferences
        )
        hotkeyManager.start(
            preferences: preferences,
            onToggleDrawer: { [weak self] in
                self?.toggleDrawer()
            },
            onToggleSearch: { [weak self] in
                self?.toggleSearch()
            },
            onToggleRecord: { [weak self] in
                self?.toggleQuickWindowRecording()
            }
        )

        startAgentSettings()
        syncBundledAgentSkill()
    }

    private func startAgentSettings() {
        do {
            let runtime = try EdgeDeckAGSetRuntime(
                storageURL: paths.baseURL.appendingPathComponent("agent-settings.json"),
                preferences: preferences,
                skinStore: skinStore,
                permissionManager: .shared,
                hotkeys: hotkeyManager,
                applyAppearance: { [weak self] in self?.applyActiveThemeToRuntime() }
            )
            let recordingActions = EdgeAgentRecordingActions(
                preferences: preferences,
                pinnedStore: pinnedStore,
                receiptStoreURL: paths.baseURL.appendingPathComponent("AGSet/recordings.json")
            )
            let actions = EdgeDeckWorkflowActions(
                settings: runtime.host, recording: recordingActions, pinnedStore: pinnedStore
            )
            let workflows = EdgeAgentWorkflowHost(
                storageDirectory: paths.baseURL.appendingPathComponent("AGSet/workflows", isDirectory: true),
                catalog: { try actions.catalog($0) },
                invoke: { try await actions.invoke($0, arguments: $1, access: $2) }
            )
            let server = try EdgeAGSetLocalServer(
                supportDirectory: paths.baseURL,
                recordingHandler: { data, principal, bundles in
                    await recordingActions.handle(data, principal: principal, allowedBundles: bundles)
                },
                workflowHandler: { data, access in
                    await workflows.handle(data, access: access)
                }
            ) { data, principal in
                runtime.host.handle(data, principal: principal)
            }
            agentSettings = runtime
            agentSettingsServer = server
        } catch {
            Self.agentLogger.error("Could not start AG Set: \(String(describing: error), privacy: .private)")
        }
    }

    private func syncBundledAgentSkill() {
        guard let resources = Bundle.main.resourceURL else { return }
        let bundledSkill = resources.appendingPathComponent("skills/edgedeck", isDirectory: true)
        let managedRoot = paths.baseURL.appendingPathComponent("AgentSkills", isDirectory: true)
        Task.detached(priority: .utility) {
            do {
                _ = try EdgeBundledAgentSkills.sync(bundledSkill: bundledSkill, managedRoot: managedRoot)
            } catch {
                Logger(subsystem: "io.edgedeck.app", category: "Agent")
                    .error("Could not update the managed Agent skill: \(String(describing: error), privacy: .private)")
            }
        }
    }

    func stopRuntime() {
        started = false
        agentSettingsServer?.stop()
        agentSettingsServer = nil
        agentSettings = nil
        cancellables.removeAll()
        screenshotHighlightClearTask?.cancel()
        screenshotHighlightClearTask = nil
        systemScreenshots.stop()
        screenshotStore.onNewScreenshotsDetected = nil
        fileWatchCoordinator.stop()
        hotkeyManager.stop()
        EdgeWindowPickerOverlayController.shared.dismiss(notifyCancel: false)
        EdgeRecordingHUDController.shared.hide()
        EdgeScreenRecorderEngine.shared.onRecordingFinished = nil
        EdgePermissionDragGuideController.shared.dismiss()
        EdgeDynamicIslandController.shared.stop()
        imageDropArc.resetFeedback()
        EdgeMarketplaceUpdateCoordinator.shared.cancelScheduledStartupCheck()
        for side in EdgeDockSide.allCases {
            hoverSensors[side]?.stop()
            venomControllers[side]?.tearDown()
            drawerControllers[side]?.hide()
        }
        visibleSides.removeAll()
        EdgeMacActivityMonitor.shared.stop()
        EdgeClipboardHistoryMonitor.shared.stop()
        EdgePushAsideManager.shared.stop()
        extensionManager.onBeforeInvoke = nil
        extensionManager.onAfterInvoke = nil
        extensionManager.stop()
        EdgeQuickSearchController.shared.hide()
    }

    // MARK: - Push-Aside (Zero Cold-Start TCC, Event-Driven)

    /// Clipboard-history extension actions that mutate the on-disk ledger themselves.
    static let clipboardMutatingActions: Set<String> = ["clear_all", "clear_unpinned", "delete_item", "toggle_pin"]

    /// First pinned AND visible vertical side (`.left` preferred, then `.right`).
    func pushAsidePinnedVisibleSide() -> EdgeDockSide? {
        for side in [EdgeDockSide.left, .right] {
            let cfg = preferences.config(for: side)
            if cfg.enabled && cfg.pinned && isDrawerVisible(on: side) {
                return side
            }
        }
        return nil
    }

    func pushAsideReservedWidth(for side: EdgeDockSide) -> CGFloat {
        guard let sideController = drawerControllers[side] else { return 0 }
        if let panel = sideController.panel, panel.isVisible {
            return panel.frame.width
        }
        return sideController.currentBodyWidth
    }

    func isPushAsideActive() -> Bool {
        preferences.pinBehaviorMode == .pushAside && pushAsidePinnedVisibleSide() != nil
    }

    private func startPushAsideManager() {
        EdgePushAsideManager.shared.start(
            sideProvider: { [weak self] in
                self?.pushAsidePinnedVisibleSide() ?? .right
            },
            reservedWidthProvider: { [weak self] in
                guard let self, let side = self.pushAsidePinnedVisibleSide() else { return 0 }
                return self.pushAsideReservedWidth(for: side)
            },
            isEnabledProvider: { [weak self] in
                self?.isPushAsideActive() ?? false
            },
            screenProvider: { [weak self] in
                guard let self, let side = self.pushAsidePinnedVisibleSide() else { return nil }
                return self.drawerControllers[side]?.panel?.screen
            }
        )

        preferences.$pinBehaviorMode
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] _ in
                Task { @MainActor in self?.adjustPushAsideNowIfNeeded() }
            }
            .store(in: &cancellables)

        preferences.$sideConfigs
            .dropFirst()
            .map { configs in
                [EdgeDockSide.left, .right].map { configs[$0]?.pinned ?? false }
            }
            .removeDuplicates()
            .sink { [weak self] _ in
                Task { @MainActor in self?.adjustPushAsideNowIfNeeded() }
            }
            .store(in: &cancellables)
    }

    private func pushAsideSideVisibilityChanged() {
        guard started else { return }
        adjustPushAsideNowIfNeeded()
    }

    /// Re-checks trust silently (never prompts) and nudges the frontmost window clear of the pinned panel.
    func adjustPushAsideNowIfNeeded() {
        guard started, isPushAsideActive(), EdgePushAsideManager.isAccessibilityTrusted() else { return }
        EdgePushAsideManager.shared.adjustFrontmostWindowNow()
    }

    func applyAppAppearance(for mode: EdgeAppearanceMode) {
        if mode == .system {
            NSApp?.appearance = nil
            return
        }
        let skin = skinStore.skin(for: preferences.activeSkinID)
            ?? EdgeSkinPresets.preset(id: preferences.activeSkinID)
            ?? EdgeSkinPresets.preset(forLegacyAppearance: mode)
        NSApp?.appearance = NSAppearance(named: skin.isDark ? .darkAqua : .aqua)
    }

    func applyActiveThemeToRuntime() {
        applyAppAppearance(for: preferences.appearanceMode)
        for side in EdgeDockSide.allCases {
            let sideSkin = skinStore.resolvedSkin(for: side)
            venomControllers[side]?.updateSkin(sideSkin)
            drawerControllers[side]?.refreshActiveSkin()
        }
        EdgeDynamicIslandController.shared.refreshAppearance()
    }

    func reloadAllResources() {
        skinStore.reload()
        EdgeSkinBackgroundCache.shared.purge()
        logoPackStore.reload()
        EdgePinnedIconCache.shared.purgeLogoPackIcons()
        applyActiveThemeToRuntime()
        pinnedStore.reload()
        extensionManager.reload()
        Task { @MainActor [weak self] in
            await self?.extensionManager.refreshAllCards()
        }
        screenshotStore.scheduleRefresh()
    }

    func syncFileWatchScreenshotDirectories() {
        let nonTCC = nonTCCScreenshotWatchDirectories()
        let authorized = [
            screenshotStore.authorizedFolderURL,
            screenshotStore.customImportedFolderURL,
        ].compactMap { $0 }
        fileWatchCoordinator.updateScreenshotDirectories(nonTCC: nonTCC, authorized: authorized)
    }

    private func startFileWatchCoordinator() {
        let nonTCC = nonTCCScreenshotWatchDirectories()
        let authorized = [
            screenshotStore.authorizedFolderURL,
            screenshotStore.customImportedFolderURL,
        ].compactMap { $0 }
        fileWatchCoordinator.start(
            screenshotDirectories: nonTCC,
            authorizedScreenshotDirectories: authorized,
            currentScreenshotDirectories: { [weak self] in
                guard let self else { return ([], []) }
                return (
                    self.nonTCCScreenshotWatchDirectories(),
                    [self.screenshotStore.authorizedFolderURL, self.screenshotStore.customImportedFolderURL].compactMap { $0 }
                )
            }
        ) { [weak self] categories in
            guard let self else { return }
            if categories.contains(.skins) {
                self.skinStore.reload()
                EdgeSkinBackgroundCache.shared.purge()
                self.applyActiveThemeToRuntime()
            }
            if categories.contains(.iconPacks) {
                self.logoPackStore.reload()
                EdgePinnedIconCache.shared.purgeLogoPackIcons()
            }
            if categories.contains(.extensions) {
                self.extensionManager.reload()
                Task { @MainActor [weak self] in
                    await self?.extensionManager.refreshAllCards()
                }
            }
            if categories.contains(.screenshots) {
                self.screenshotStore.scheduleRefresh()
            }
            if categories.contains(.pinnedDock) {
                self.pinnedStore.reload()
            }
        }
    }

    private func handleNewScreenshotsDetected(_ newItems: [EdgeScreenshotItem]) {
        guard let latest = newItems.first else { return }

        switch preferences.screenshotAutoCopyMode {
        case .image:
            // The OS put this screenshot on the clipboard already. In particular,
            // never overwrite a newer copy while the volume is being indexed.
            if screenshotStore.incomingSystemScreenshot == nil {
                _ = EdgeScreenshotShelfStore.copyImagesToPasteboard(newItems)
            }
        case .filePath:
            _ = EdgeScreenshotShelfStore.copyPathsToPasteboard(newItems)
        case .none:
            break
        }

        EdgePostCaptureActionCoordinator.shared.handleNewScreenshotsDetected(newItems)

        if preferences.autoRevealDrawerOnNewScreenshot {
            screenshotStore.highlightedScreenshotID = latest.id
            EdgeDynamicIslandController.shared.notifyNewScreenshotCaptured(filename: latest.filename)
            guard let targetSide = preferredScreenshotDrawerSide() else { return }
            controller(for: targetSide).revealScreenshotsTab(
                highlightedID: latest.id,
                preferences: preferences,
                extensionManager: extensionManager,
                pinnedStore: pinnedStore,
                skinStore: skinStore,
                screenshotStore: screenshotStore,
                onOpenSearch: { [weak self] in
                    self?.openSearch()
                },
                onOpenWorkbench: { [weak self] extensionID in
                    self?.openWorkbench(extensionID: extensionID)
                },
                onOpenHub: { [weak self] section in
                    self?.openHub(section: section)
                },
                onScreenshotFolderChanged: { [weak self] in
                    self?.syncFileWatchScreenshotDirectories()
                }
            )
            scheduleClearScreenshotHighlight(for: latest.id)
        }
    }

    private func preferredScreenshotDrawerSide() -> EdgeDockSide? {
        preferences.preferredWorkspaceSide()
    }

    private func scheduleClearScreenshotHighlight(for screenshotID: String) {
        screenshotHighlightClearTask?.cancel()
        screenshotHighlightClearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(6000))
            guard !Task.isCancelled, let self else { return }
            if self.screenshotStore.highlightedScreenshotID == screenshotID {
                self.screenshotStore.highlightedScreenshotID = nil
            }
        }
    }

    private func nonTCCScreenshotWatchDirectories() -> [URL] {
        var dirs: [URL] = []
        let sysDir = screenshotStore.systemScreencaptureDirectory
        if !paths.isTCCProtectedDirectory(sysDir),
           FileManager.default.fileExists(atPath: sysDir.path) {
            dirs.append(sysDir)
        }
        let importedDir = screenshotStore.effectiveImportedDirectory
        if !paths.isTCCProtectedDirectory(importedDir),
           FileManager.default.fileExists(atPath: importedDir.path) {
            dirs.append(importedDir)
        }
        return dirs
    }

    func openDrawer(
        on side: EdgeDockSide? = nil,
        initialRailMode: EdgeWorkspaceRailInitialMode? = nil
    ) {
        let targetSide = side ?? preferences.dockSide
        if !preferences.config(for: targetSide).enabled {
            preferences.setSideEnabled(targetSide, enabled: true)
        }
        controller(for: targetSide).show(
            preferences: preferences,
            extensionManager: extensionManager,
            pinnedStore: pinnedStore,
            skinStore: skinStore,
            screenshotStore: screenshotStore,
            initialRailMode: initialRailMode,
            onOpenSearch: { [weak self] in
                self?.openSearch()
            },
            onOpenWorkbench: { [weak self] extensionID in
                self?.openWorkbench(extensionID: extensionID)
            },
            onOpenHub: { [weak self] section in
                self?.openHub(section: section)
            },
            onScreenshotFolderChanged: { [weak self] in
                self?.syncFileWatchScreenshotDirectories()
            }
        )
    }

    func openScreenshotShelf() {
        guard let targetSide = preferredScreenshotDrawerSide() else { return }
        controller(for: targetSide).revealScreenshotsTab(
            highlightedID: nil,
            preferences: preferences,
            extensionManager: extensionManager,
            pinnedStore: pinnedStore,
            skinStore: skinStore,
            screenshotStore: screenshotStore,
            onOpenSearch: { [weak self] in
                self?.openSearch()
            },
            onOpenWorkbench: { [weak self] extensionID in
                self?.openWorkbench(extensionID: extensionID)
            },
            onOpenHub: { [weak self] section in
                self?.openHub(section: section)
            },
            onScreenshotFolderChanged: { [weak self] in
                self?.syncFileWatchScreenshotDirectories()
            }
        )
    }

    func openAICollector() {
        guard let side = preferences.preferredWorkspaceSide() else { return }
        openDrawer(on: side, initialRailMode: .aiCollector)
    }

    /// Native arrangement command shared by both deck headers.
    /// Display binding, enabled and pinned state remain attached to the edge.
    func swapVerticalDecks() -> String? {
        let controllers = [drawerControllers[.left], drawerControllers[.right]].compactMap { $0 }
        guard controllers.allSatisfy({ $0.canExchangeVerticalRole }),
              !EdgeScreenshotInternalDragState.shared.isDragging,
              !EdgeOutboundDragState.shared.isDragging else {
            return "请先收起已展开的网页工作台或完成当前拖拽，再互换左右甲板。"
        }
        // A pin-index write failure must not change the deck roles.
        do { try pinnedStore.swapVerticalDeckItems() }
        catch { return "未能保存固定项，本次互换未执行。" }
        controllers.forEach { $0.prepareVerticalRoleExchange() }
        preferences.swapVerticalDeckRoles()
        for side in [EdgeDockSide.left, .right] {
            venomControllers[side]?.tearDown()
            hoverSensors[side]?.updateGeometry()
        }
        controllers.forEach { $0.finishVerticalRoleExchange() }
        adjustPushAsideNowIfNeeded()
        return nil
    }

    func toggleQuickWindowRecording() {
        EdgeScreenRecorderEngine.shared.toggleInteractiveWindowRecording(
            preferences: preferences,
            store: .shared,
            onPermissionMissing: { [weak self] in
                EdgeScreenRecorderEngine.shared.revealVideosOnShelfAppearance = false
                EdgeScreenRecorderEngine.shared.revealRecorderOnShelfAppearance = true
                self?.openScreenshotShelf()
                NotificationCenter.default.post(
                    name: EdgeScreenRecorderEngine.didRequestRecorderRevealNotification,
                    object: nil
                )
            }
        )
    }

    func updateRecordingShortcut(_ chord: EdgeCaptureShortcut?) -> String? {
        hotkeyManager.updateRecordingShortcut(chord, preferences: preferences)
    }

    func beginRecordingShortcutEdit() { hotkeyManager.beginRecordingShortcutEdit() }
    func endRecordingShortcutEdit() { hotkeyManager.endRecordingShortcutEdit(preferences: preferences) }

    func togglePinnedSortMode() {
        preferences.pinnedSortMode = (preferences.pinnedSortMode == .frequency) ? .manual : .frequency
    }

    func closeDrawer(on side: EdgeDockSide? = nil) {
        if let side {
            controller(for: side).hide()
        } else {
            let primary = controller(for: preferences.dockSide)
            if primary.isVisible {
                primary.hide()
            } else {
                for side in EdgeDockSide.allCases {
                    drawerControllers[side]?.hide()
                }
            }
        }
    }

    func toggleDrawer(on side: EdgeDockSide? = nil) {
        let targetSide = side ?? preferences.dockSide
        if isDrawerVisible(on: targetSide) {
            closeDrawer(on: targetSide)
        } else {
            openDrawer(on: targetSide)
        }
    }

    func dockDrawer(to side: EdgeDockSide) {
        preferences.setSideEnabled(side, enabled: true)
        preferences.dockSide = side
        if isDrawerVisible(on: side) {
            controller(for: side).snap(to: side)
        }
    }

    func openPinnedItem(_ itemID: UUID) {
        guard let item = pinnedStore.item(for: itemID) else { return }
        if item.kind == .textSnippet {
            _ = EdgeQuickSearchEngine.activatePinnedSnippet(itemID: item.id, pinnedStore: pinnedStore)
            return
        }
        if !preferences.config(for: item.side).enabled {
            preferences.setSideEnabled(item.side, enabled: true)
        }
        controller(for: item.side).openPinnedItem(
            item,
            preferences: preferences,
            extensionManager: extensionManager,
            pinnedStore: pinnedStore,
            skinStore: skinStore,
            screenshotStore: screenshotStore,
            onOpenSearch: { [weak self] in
                self?.openSearch()
            },
            onOpenWorkbench: { [weak self] extensionID in
                self?.openWorkbench(extensionID: extensionID)
            },
            onOpenHub: { [weak self] section in
                self?.openHub(section: section)
            },
            onScreenshotFolderChanged: { [weak self] in
                self?.syncFileWatchScreenshotDirectories()
            }
        )
    }

    func handleEdgeDragHover(on side: EdgeDockSide) {
        let cfg = preferences.config(for: side)
        guard cfg.enabled, cfg.role == .workspaceDock else { return }
        controller(for: side).showForDragDrop(
            preferences: preferences,
            extensionManager: extensionManager,
            pinnedStore: pinnedStore,
            onOpenSearch: { [weak self] in
                self?.openSearch()
            },
            onOpenWorkbench: { [weak self] extensionID in
                self?.openWorkbench(extensionID: extensionID)
            }
        )
    }

    @discardableResult
    func handleEdgeDrop(on side: EdgeDockSide, urls: [URL], strings: [String]) -> Bool {
        let cfg = preferences.config(for: side)
        guard cfg.enabled, cfg.role == .workspaceDock else { return false }
        let sideController = controller(for: side)
        if !sideController.isVisible {
            openDrawer(on: side)
        }
        return sideController.handleExternalDrop(urls: urls, strings: strings)
    }

    func openWorkbench(extensionID: String? = nil) {
        if let extensionID,
           extensionManager.item(for: extensionID) == nil {
            let fallbackCategory: EdgeMarketplaceCategory = {
                if let item = EdgeMarketplaceCatalog.curatedItems.first(where: { $0.id == extensionID }) {
                    for category in EdgeMarketplaceCategory.allCases where category != .all {
                        if category.matches(item.category) {
                            return category
                        }
                    }
                }
                return .all
            }()
            openHub(
                section: .marketplace,
                marketplaceTab: .curated,
                marketplaceCategory: fallbackCategory
            )
            return
        }
        openHub(section: .workbench, extensionID: extensionID)
    }

    func openHub(
        section: EdgeHubSection,
        extensionID: String? = nil,
        marketplaceTab: EdgeMarketplaceTab? = nil,
        marketplaceCategory: EdgeMarketplaceCategory? = nil,
        marketplaceViewMode: EdgeMarketplaceViewMode? = nil,
        skinMarketTab: EdgeAppearanceMarketTab = .skins,
        presentStarterSheet: Bool = false,
        agentMode: EdgeAgentTaskMode? = nil,
        agentGoal: String? = nil
    ) {
        EdgeWorkbenchWindowController.shared.show(
            extensionManager: extensionManager,
            preferences: preferences,
            skinStore: skinStore,
            fileWatchCoordinator: fileWatchCoordinator,
            paths: paths,
            selectedExtensionID: extensionID,
            section: section,
            marketplaceTab: marketplaceTab,
            marketplaceCategory: marketplaceCategory,
            marketplaceViewMode: marketplaceViewMode,
            skinMarketTab: skinMarketTab,
            presentStarterSheet: presentStarterSheet,
            agentMode: agentMode,
            agentGoal: agentGoal
        )
    }

    func makeSearchHandlers() -> EdgeQuickSearchActionHandlers {
        EdgeQuickSearchActionHandlers(
            switchEdge: { [weak self] side in
                guard let self else { return }
                self.dockDrawer(to: side)
                if !self.isDrawerVisible(on: side) {
                    self.openDrawer(on: side)
                }
            },
            toggleSideDeck: { [weak self] side in
                self?.toggleDrawer(on: side)
            },
            toggleDrawer: { [weak self] in
                self?.toggleDrawer()
            },
            togglePinDrawer: { [weak self] in
                self?.preferences.pinned.toggle()
            },
            setAppearanceMode: { [weak self] mode in
                self?.preferences.appearanceMode = mode
            },
            selectSkin: { [weak self] skinID in
                self?.skinStore.selectSkin(id: skinID)
            },
            resetToDefaultSkin: { [weak self] in
                self?.skinStore.resetToDefaultSkin()
            },
            openPluginMarketplace: { [weak self] in
                self?.openHub(section: .marketplace, marketplaceTab: .curated)
            },
            openSkinMarketplace: { [weak self] in
                self?.openHub(section: .skins, skinMarketTab: .skins)
            },
            openLogoPackMarketplace: { [weak self] in
                self?.openHub(section: .skins, skinMarketTab: .logoPacks)
            },
            openAgentCreator: { [weak self] in
                self?.openHub(section: .agentStudio, agentMode: .createExtension)
            },
            toggleVenomEdge: { [weak self] in
                self?.preferences.venomEdgeEnabled.toggle()
            },
            openScreenshotShelf: { [weak self] in
                self?.openScreenshotShelf()
            },
            openAICollector: { [weak self] in
                self?.openAICollector()
            },
            togglePinnedSortMode: { [weak self] in
                self?.togglePinnedSortMode()
            },
            openPinnedItem: { [weak self] itemID in
                self?.openPinnedItem(itemID)
            },
            copyPinnedSnippet: { [weak self] itemID in
                guard let self else { return }
                _ = EdgeQuickSearchEngine.activatePinnedSnippet(
                    itemID: itemID,
                    pinnedStore: self.pinnedStore
                )
            },
            openWorkbench: { [weak self] extensionID in
                self?.openWorkbench(extensionID: extensionID)
            },
            createStarterExtension: { [weak self] in
                guard let self else { return }
                if let url = try? self.extensionManager.scaffoldStarterExtension(openFinder: true) {
                    self.openWorkbench(extensionID: url.lastPathComponent)
                }
            },
            copyAIWidgetPrompt: { [weak self] in
                self?.extensionManager.copyAIExtensionPromptToPasteboard()
            },
            openExtensionsDirectory: { [weak self] in
                self?.extensionManager.openExtensionsDirectory()
            },
            reloadExtensions: { [weak self] in
                self?.reloadAllResources()
            },
            refreshAllExtensions: { [weak self] in
                guard let self else { return }
                Task { await self.extensionManager.refreshAllCards() }
            },
            runExtensionAction: { [weak self] extensionID, actionID in
                guard let self else { return }
                Task {
                    _ = try? await self.extensionManager.invoke(
                        extensionID: extensionID,
                        actionID: actionID
                    )
                }
            },
            trustExtension: { [weak self] extensionID in
                self?.extensionManager.trust(extensionID)
            }
        )
    }

    @discardableResult
    func reclaimIdleMemory() -> EdgeSelfFootprintSnapshot {
        EdgeMemoryRegistry.shared.reclaimIdleMemory()
    }

    func openSearch() {
        EdgeQuickSearchController.shared.show(
            preferences: preferences,
            extensionManager: extensionManager,
            pinnedStore: pinnedStore,
            skinStore: skinStore,
            isDrawerVisible: isAnyDrawerVisible,
            handlers: makeSearchHandlers()
        )
    }

    func closeSearch() {
        EdgeQuickSearchController.shared.hide()
    }

    func toggleSearch() {
        EdgeQuickSearchController.shared.toggle(
            preferences: preferences,
            extensionManager: extensionManager,
            pinnedStore: pinnedStore,
            skinStore: skinStore,
            isDrawerVisible: isAnyDrawerVisible,
            handlers: makeSearchHandlers()
        )
    }

    @discardableResult
    func handleURL(_ url: URL) -> Bool {
        guard let route = EdgeDeckURLRoute.parse(url, defaultWorkspaceSide: preferences.preferredWorkspaceSide()) else { return false }
        switch route {
        case let .drawerToggle(side):
            toggleDrawer(on: side)
        case let .drawerOpen(side):
            openDrawer(on: side)
        case let .drawerClose(side):
            closeDrawer(on: side)
        case let .drawerDock(side):
            dockDrawer(to: side)
            if !isDrawerVisible(on: side) {
                openDrawer(on: side)
            }
        case let .dockPin(dockRoute):
            guard let item = try? pinnedStore.apply(dockRoute) else {
                return false
            }
            // Explicit pin destinations stay explicit; never silently enable a
            // disabled physical edge or open a widget deck as a workspace.
            let config = preferences.config(for: item.side)
            if config.enabled && config.role == .workspaceDock {
                openDrawer(on: item.side)
                controller(for: item.side).notifyExternalPin(item)
            }
        case .searchToggle:
            toggleSearch()
        case .searchOpen:
            openSearch()
        case .searchClose:
            closeSearch()
        case .reloadAll:
            reloadAllResources()
        case let .extensionRoute(extURL):
            extensionManager.handleURL(extURL) { [weak self] extensionID in
                self?.openWorkbench(extensionID: extensionID)
            }
        }
        return true
    }

    func runVisualSnapshotMode(arguments: [String]) {
        let suiteName = "io.edgedeck.snapshot.\(UUID().uuidString)"
        let isolatedDefaults = UserDefaults(suiteName: suiteName) ?? .standard
        let snapshotPreferences = EdgeDeckPreferences(defaults: isolatedDefaults)
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("edgedeck-snapshot-\(UUID().uuidString)", isDirectory: true)
        let snapshotPaths = EdgeAppPaths(baseURL: tempRoot, homeDirectoryURL: tempRoot)
        try? snapshotPaths.ensureCoreDirectories()
        _ = try? EdgeAgentBridge.syncSchemas(to: snapshotPaths.schemasDirectory)

        let snapshotSkinStore = EdgeSkinStore(paths: snapshotPaths, preferences: snapshotPreferences)
        EdgeLogoPackStore.shared.reload()
        let resolvedSkin: EdgeSkinDefinition = {
            if let requestedID = EdgeDeckLaunchArguments.requestedSkinID(arguments) {
                if let match = snapshotSkinStore.skin(for: requestedID)
                    ?? EdgeSkinPresets.preset(id: requestedID)
                    ?? EdgeSkinPresets.preset(id: requestedID.lowercased()) {
                    snapshotSkinStore.selectSkin(id: match.id)
                    return match
                }
            }
            if let requestedMode = EdgeDeckLaunchArguments.requestedSkin(arguments) {
                snapshotPreferences.appearanceMode = requestedMode
                return EdgeSkinPresets.preset(forLegacyAppearance: requestedMode)
            }
            return snapshotSkinStore.activeSkin
        }()

        let explicitAppearance = EdgeDeckLaunchArguments.hasExplicitAppearanceArgument(arguments)
            || EdgeDeckLaunchArguments.hasExplicitSkinArgument(arguments)
        let appearance: NSAppearance? = explicitAppearance
            ? (EdgeDeckLaunchArguments.requestedAppearance(arguments)
                ?? NSAppearance(named: resolvedSkin.isDark ? .darkAqua : .aqua))
            : NSAppearance(named: resolvedSkin.isDark ? .darkAqua : .aqua)
        NSApp.appearance = appearance

        let outputURL = EdgeDeckLaunchArguments.snapshotOutputURL(arguments)
        let wantVenom = EdgeDeckLaunchArguments.isVenomSnapshot(arguments)
        let wantPerimeterVenom = EdgeDeckLaunchArguments.isPerimeterVenomSnapshot(arguments)
        let wantIsland = EdgeDeckLaunchArguments.isIslandSnapshot(arguments)
        let wantScreenshots = EdgeDeckLaunchArguments.isScreenshotsSnapshot(arguments)
        let wantMarket = EdgeDeckLaunchArguments.isMarketSnapshot(arguments)
        let wantSkins = EdgeDeckLaunchArguments.isSkinsSnapshot(arguments)
        let wantAgent = EdgeDeckLaunchArguments.isAgentSnapshot(arguments)
        let wantSearch = EdgeDeckLaunchArguments.isSearchSnapshot(arguments)
        let wantWorkspace = EdgeDeckLaunchArguments.isWorkspaceSnapshot(arguments) || wantScreenshots
        let wantHub = wantMarket || wantSkins || wantAgent
        let wantDrawer = EdgeDeckLaunchArguments.isDrawerSnapshot(arguments)
            || (!wantVenom && !wantPerimeterVenom && !wantIsland && !wantSearch && !wantWorkspace && !wantHub)

        if wantVenom || wantPerimeterVenom || wantIsland {
            let side = EdgeDeckLaunchArguments.requestedEdge(arguments) ?? .right
            guard let outputURL else {
                isolatedDefaults.removePersistentDomain(forName: suiteName)
                try? FileManager.default.removeItem(at: tempRoot)
                Darwin.exit(EXIT_FAILURE)
            }
            do {
                if wantIsland {
                    let topSkin = snapshotSkinStore.resolvedSkin(
                        for: .top,
                        baseSkinID: resolvedSkin.id,
                        triEdgeLinkingEnabled: snapshotPreferences.triEdgeSkinLinkingEnabled
                    )
                    let triSetName = snapshotSkinStore.triEdgeSet(containing: resolvedSkin.id)?.setName
                    try EdgeDynamicIslandController.renderSnapshot(
                        state: EdgeDeckLaunchArguments.requestedIslandState(arguments),
                        hasHardwareNotch: EdgeDeckLaunchArguments.isIslandHardwareNotch(arguments),
                        skin: topSkin,
                        skinStore: snapshotSkinStore,
                        triEdgeSetName: triSetName,
                        outputURL: outputURL
                    )
                } else if wantPerimeterVenom {
                    try EdgePerimeterVenomController.renderSnapshot(
                        side: side,
                        skin: resolvedSkin,
                        outputURL: outputURL
                    )
                } else {
                    try EdgeVenomOverlayController.renderSnapshot(
                        side: side,
                        skin: resolvedSkin,
                        outputURL: outputURL
                    )
                }
                isolatedDefaults.removePersistentDomain(forName: suiteName)
                try? FileManager.default.removeItem(at: tempRoot)
                Darwin.exit(EXIT_SUCCESS)
            } catch {
                isolatedDefaults.removePersistentDomain(forName: suiteName)
                try? FileManager.default.removeItem(at: tempRoot)
                FileHandle.standardError.write(Data("EdgeDeck direct snapshot failed: \(error.localizedDescription)\n".utf8))
                Darwin.exit(EXIT_FAILURE)
            }
        }

        let edge = EdgeDeckLaunchArguments.requestedEdge(arguments) ?? (wantWorkspace ? .left : .right)
        snapshotPreferences.dockSide = edge
        snapshotPreferences.pinned = true
        snapshotPreferences.setSideEnabled(edge, enabled: true)
        snapshotPreferences.setSidePinned(edge, pinned: true)
        if wantWorkspace {
            snapshotPreferences.setSideRole(edge, role: .workspaceDock)
        } else if wantDrawer {
            snapshotPreferences.setSideRole(edge, role: .widgetDeck)
        }

        if let name = EdgeDeckLaunchArguments.assistantName(arguments) {
            _ = snapshotPreferences.setAssistantName(name)
        }
        if let nickname = EdgeDeckLaunchArguments.userNickname(arguments) {
            _ = snapshotPreferences.setUserNickname(nickname)
        }

        let trustFileURL = tempRoot.appendingPathComponent("trust.json")
        let snapshotConfigStore = EdgeExtensionConfigStore(directoryURL: snapshotPaths.extensionConfigsDirectory)
        let snapshotExtManager: EdgeExtensionManager
        let wantStarterSheetSnapshot = EdgeDeckLaunchArguments.isMarketStarterSheetRequested(arguments)
        let resolvedExtDir: URL? = EdgeDeckLaunchArguments.extensionsDirectoryURL(arguments)
            ?? ((wantMarket && !wantStarterSheetSnapshot) ? EdgePluginMarketplaceView.defaultBundledTemplateSearchRoots().first(where: { FileManager.default.fileExists(atPath: $0.path) }) : nil)

        if let customDir = resolvedExtDir {
            let catalog = EdgeExtensionCatalog(directoryURL: customDir)
            let discovered = (try? EdgeExtensionCatalog.discover(in: customDir)) ?? []
            let pretrusted = Set(discovered.map(\.id))
            let trustStore = EdgeExtensionTrustStore(fileURL: trustFileURL, pretrustedIDs: pretrusted)
            snapshotExtManager = EdgeExtensionManager(
                catalog: catalog,
                trustStore: trustStore,
                configStore: snapshotConfigStore
            )
        } else {
            let catalog = EdgeExtensionCatalog(directoryURL: snapshotPaths.extensionsDirectory)
            let trustStore = EdgeExtensionTrustStore(fileURL: trustFileURL)
            snapshotExtManager = EdgeExtensionManager(
                catalog: catalog,
                trustStore: trustStore,
                configStore: snapshotConfigStore
            )
        }
        snapshotExtManager.reload()

        let snapshotScreenshotStore = EdgeScreenshotShelfStore(
            paths: snapshotPaths,
            preferences: snapshotPreferences,
            systemScreencaptureDefaults: isolatedDefaults
        )
        if wantScreenshots {
            Self.populateSnapshotScreenshots(
                into: snapshotPaths,
                sourceDir: EdgeDeckLaunchArguments.screenshotsDirectoryURL(arguments)
            )
            snapshotScreenshotStore.refreshNow()
        }

        let snapshotPinnedStore = EdgePinnedDockStore(
            fileURL: tempRoot.appendingPathComponent("pinned-workbenches.json"),
            linksDirectoryURL: tempRoot.appendingPathComponent("PinnedLinks", isDirectory: true)
        )
        for spec in EdgeDeckLaunchArguments.snapshotPinSpecs(arguments) {
            do {
                switch spec {
                case let .url(title, value):
                    _ = try snapshotPinnedStore.pin(urlString: value, title: title, side: edge)
                case let .html(title, path):
                    _ = try snapshotPinnedStore.pin(fileURL: URL(fileURLWithPath: path), title: title, side: edge)
                case let .app(title, path):
                    _ = try snapshotPinnedStore.pin(fileURL: URL(fileURLWithPath: path), title: title, side: edge)
                case let .file(title, path):
                    _ = try snapshotPinnedStore.pin(
                        fileURL: URL(fileURLWithPath: path),
                        title: title,
                        side: edge,
                        preferFolderLink: true
                    )
                case let .snippet(title, text):
                    _ = snapshotPinnedStore.pinTextSnippet(text, title: title, side: edge)
                }
            } catch {
                let message = "EdgeDeck snapshot pin warning: \(error.localizedDescription)\n"
                FileHandle.standardError.write(Data(message.utf8))
            }
        }

        let seededSideItems = snapshotPinnedStore.items(for: edge)
        for seed in EdgeDeckLaunchArguments.seedCopyCounts(arguments) {
            guard seededSideItems.indices.contains(seed.index) else { continue }
            let targetID = seededSideItems[seed.index].id
            for _ in 0..<seed.count {
                snapshotPinnedStore.recordCopy(id: targetID)
            }
        }

        let requestedSurfaceStyle = EdgeDeckLaunchArguments.requestedSurfaceStyle(arguments)
        let requestedFocusHoverID = EdgeDeckLaunchArguments.requestedFocusHoverID(arguments)
        if let requestedSurfaceStyle {
            snapshotPreferences.surfaceStyleOverride = requestedSurfaceStyle == .hairline ? .hairline : .cards
        }
        if let requestedDockLayout = EdgeDeckLaunchArguments.requestedDockLayout(arguments) {
            snapshotPreferences.pinnedLayoutMode = requestedDockLayout
        }
        if let requestedDockTab = EdgeDeckLaunchArguments.requestedDockTabRaw(arguments) {
            snapshotPreferences.lastSelectedDockTabRaw = requestedDockTab
        }

        let snapshotDrawer = EdgeDrawerController(
            side: edge,
            quickCaptureStore: QuickCaptureStore(defaults: isolatedDefaults),
            pinnedStore: snapshotPinnedStore,
            skinStore: snapshotSkinStore,
            screenshotStore: snapshotScreenshotStore
        )
        let snapshotWatcher = EdgeFileWatchCoordinator(paths: snapshotPaths)

        Task { @MainActor in
            if !snapshotExtManager.items.isEmpty && !wantHub {
                await snapshotExtManager.refreshAllCards()
            }

            if wantHub {
                let section: EdgeHubSection = wantMarket ? .marketplace : (wantSkins ? .skins : .agentStudio)
                let marketTab = EdgeDeckLaunchArguments.requestedMarketTab(arguments)
                    ?? (wantStarterSheetSnapshot ? .curated : .installed)
                let marketCategory = EdgeDeckLaunchArguments.requestedMarketCategory(arguments) ?? .all
                let marketViewMode = EdgeDeckLaunchArguments.requestedMarketViewMode(arguments) ?? .showcase
                let skinMarketTab = EdgeDeckLaunchArguments.requestedSkinMarketTab(arguments) ?? .skins
                let requestedExtID = EdgeDeckLaunchArguments.requestedMarketExtensionID(arguments)
                let preferredExtID = requestedExtID.flatMap { extID in
                    snapshotExtManager.items.first(where: { $0.id == extID })?.id
                }
                    ?? snapshotExtManager.items.first(where: { $0.id == "system-controls" })?.id
                    ?? snapshotExtManager.items.first?.id
                EdgeWorkbenchWindowController.shared.presentHubForVisualCheck(
                    section: section,
                    marketplaceTab: marketTab,
                    marketplaceCategory: marketCategory,
                    marketplaceViewMode: marketViewMode,
                    skinMarketTab: skinMarketTab,
                    presentStarterSheet: wantStarterSheetSnapshot,
                    selectedExtensionID: preferredExtID,
                    agentMode: .createExtension,
                    agentGoal: "做一个零 TCC 权限的系统快捷与待办雷达小组件，带 3 个可调参数",
                    skin: resolvedSkin,
                    preferences: snapshotPreferences,
                    extensionManager: snapshotExtManager,
                    skinStore: snapshotSkinStore,
                    fileWatchCoordinator: snapshotWatcher,
                    paths: wantAgent ? .shared : snapshotPaths
                )
            } else if wantSearch {
                EdgeQuickSearchController.shared.presentForVisualCheck(
                    initialQuery: EdgeDeckLaunchArguments.searchQuery(arguments),
                    appearance: appearance,
                    activeSkin: resolvedSkin,
                    preferences: snapshotPreferences,
                    extensionManager: snapshotExtManager,
                    pinnedStore: snapshotPinnedStore,
                    skinStore: snapshotSkinStore,
                    isDrawerVisible: false,
                    handlers: EdgeQuickSearchActionHandlers()
                )
            } else if wantWorkspace {
                let railMode: EdgeWorkspaceRailInitialMode = wantScreenshots
                    ? .screenshots
                    : EdgeDeckLaunchArguments.requestedRailMode(arguments)
                let sideItems = snapshotPinnedStore.items(for: edge)
                let activeItemID: UUID? = {
                    guard railMode == .list,
                          let idx = EdgeDeckLaunchArguments.openIndex(arguments),
                          sideItems.indices.contains(idx) else {
                        return nil
                    }
                    return sideItems[idx].id
                }()
                let waitMs = EdgeDeckLaunchArguments.waitMilliseconds(arguments)
                    ?? (activeItemID != nil ? 2200 : (wantScreenshots ? 1200 : ((railMode == .add || railMode == .aiCollector) ? 1800 : 500)))
                await snapshotDrawer.presentWorkspaceForVisualCheck(
                    side: edge,
                    appearance: appearance,
                    appearanceMode: snapshotPreferences.appearanceMode,
                    skin: resolvedSkin,
                    preferences: snapshotPreferences,
                    pinnedStore: snapshotPinnedStore,
                    extensionManager: snapshotExtManager,
                    skinStore: snapshotSkinStore,
                    screenshotStore: snapshotScreenshotStore,
                    activeItemID: activeItemID,
                    expandedWidth: EdgeDeckLaunchArguments.requestedWidth(arguments),
                    waitMilliseconds: waitMs,
                    initialRailMode: railMode,
                    publicAIOnly: EdgeDeckLaunchArguments.isPublicAIOnly(arguments),
                    onOpenHub: { _ in }
                )
            } else if wantDrawer {
                snapshotDrawer.presentForVisualCheck(
                    side: edge,
                    appearance: appearance,
                    appearanceMode: snapshotPreferences.appearanceMode,
                    skin: resolvedSkin,
                    surfaceStyleOverride: requestedSurfaceStyle,
                    focusHoverID: requestedFocusHoverID,
                    widgetLayoutOverride: EdgeDeckLaunchArguments.requestedWidgetLayout(arguments),
                    widgetTabOverride: EdgeDeckLaunchArguments.requestedWidgetTab(arguments),
                    widgetDetailFocusID: EdgeDeckLaunchArguments.requestedWidgetDetailFocusID(arguments),
                    bodyWidthOverride: EdgeDeckLaunchArguments.requestedWidth(arguments),
                    preferences: snapshotPreferences,
                    extensionManager: snapshotExtManager,
                    skinStore: snapshotSkinStore,
                    onOpenSearch: {},
                    onOpenWorkbench: { _ in }
                )
            }

            guard let outputURL else { return }

            if !wantWorkspace {
                let settleMs = EdgeDeckLaunchArguments.waitMilliseconds(arguments) ?? (wantDrawer ? 900 : 750)
                try? await Task.sleep(for: .milliseconds(settleMs))
            }

            do {
                if wantHub {
                    try EdgeWorkbenchWindowController.shared.writeVisualCheckSnapshotPNG(to: outputURL)
                } else if wantSearch {
                    try EdgeQuickSearchController.shared.writeVisualCheckSnapshotPNG(to: outputURL)
                } else {
                    try snapshotDrawer.writeVisualCheckSnapshotPNG(to: outputURL)
                }
                isolatedDefaults.removePersistentDomain(forName: suiteName)
                try? FileManager.default.removeItem(at: tempRoot)
                Darwin.exit(EXIT_SUCCESS)
            } catch {
                isolatedDefaults.removePersistentDomain(forName: suiteName)
                try? FileManager.default.removeItem(at: tempRoot)
                let message = "EdgeDeck snapshot failed: \(error.localizedDescription)\n"
                FileHandle.standardError.write(Data(message.utf8))
                Darwin.exit(EXIT_FAILURE)
            }
        }
    }

    private static func populateSnapshotScreenshots(into paths: EdgeAppPaths, sourceDir: URL?) {
        let fm = FileManager.default
        if let sourceDir,
           let entries = try? fm.contentsOfDirectory(at: sourceDir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
            var copied = 0
            for entry in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let resolved = entry.resolvingSymlinksInPath()
                let isDir = (try? resolved.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                guard !isDir,
                      EdgeScreenshotShelfStore.supportedExtensions.contains(resolved.pathExtension.lowercased()) else {
                    continue
                }
                let targetFolder = copied == 0 ? paths.screenshotsPinnedDirectory : paths.screenshotsStagingDirectory
                let dest = targetFolder.appendingPathComponent(entry.lastPathComponent)
                try? fm.removeItem(at: dest)
                try? fm.copyItem(at: resolved, to: dest)
                copied += 1
            }
            if copied > 0 { return }
        }

        let specs: [(name: String, pinned: Bool, top: NSColor, bottom: NSColor, title: String)] = [
            ("EdgeDeck-Architecture.png", true, NSColor(calibratedRed: 0.11, green: 0.24, blue: 0.56, alpha: 1), NSColor(calibratedRed: 0.06, green: 0.10, blue: 0.22, alpha: 1), "System Architecture"),
            ("UI-Spec-Preview.png", false, NSColor(calibratedRed: 0.08, green: 0.42, blue: 0.38, alpha: 1), NSColor(calibratedRed: 0.04, green: 0.14, blue: 0.18, alpha: 1), "Glass Spec"),
            ("Terminal-Benchmark.png", false, NSColor(calibratedRed: 0.28, green: 0.14, blue: 0.46, alpha: 1), NSColor(calibratedRed: 0.10, green: 0.07, blue: 0.18, alpha: 1), "19.8 MB Idle"),
            ("Release-Notes-v030.png", false, NSColor(calibratedRed: 0.55, green: 0.26, blue: 0.14, alpha: 1), NSColor(calibratedRed: 0.18, green: 0.10, blue: 0.08, alpha: 1), "v0.3.0 Notes"),
        ]
        for spec in specs {
            let folder = spec.pinned ? paths.screenshotsPinnedDirectory : paths.screenshotsStagingDirectory
            let dest = folder.appendingPathComponent(spec.name)
            writeSyntheticTestScreenshotPNG(to: dest, top: spec.top, bottom: spec.bottom, label: spec.title)
        }

        // Seed a synthetic multi-image layered stack in Imported/ for Retina QA.
        // Two of the three layers are tall portrait (300x480) so the fan-stack containment
        // inside the fixed outer thumbnail box is strictly exercised.
        let batchDir = paths.screenshotsImportedDirectory.appendingPathComponent("Batch-Snapshot-01", isDirectory: true)
        try? fm.createDirectory(at: batchDir, withIntermediateDirectories: true)
        let portrait = NSSize(width: 300, height: 480)
        let landscape = NSSize(width: 480, height: 300)
        let stackSpecs: [(String, NSColor, NSColor, String, NSSize)] = [
            ("WeChat-01.png", NSColor(calibratedRed: 0.16, green: 0.34, blue: 0.62, alpha: 1), NSColor(calibratedRed: 0.08, green: 0.16, blue: 0.30, alpha: 1), "Layer 1", portrait),
            ("WeChat-02.png", NSColor(calibratedRed: 0.86, green: 0.52, blue: 0.18, alpha: 1), NSColor(calibratedRed: 0.38, green: 0.14, blue: 0.10, alpha: 1), "Layer 2", portrait),
            ("WeChat-03.png", NSColor(calibratedRed: 0.24, green: 0.55, blue: 0.40, alpha: 1), NSColor(calibratedRed: 0.08, green: 0.20, blue: 0.16, alpha: 1), "Layer 3", landscape),
        ]
        for (name, top, bottom, label, size) in stackSpecs {
            writeSyntheticTestScreenshotPNG(to: batchDir.appendingPathComponent(name), top: top, bottom: bottom, label: label, size: size)
        }
    }

    private static func writeSyntheticTestScreenshotPNG(
        to url: URL,
        top: NSColor,
        bottom: NSColor,
        label: String,
        size: NSSize = NSSize(width: 480, height: 300)
    ) {
        let w = size.width
        let h = size.height
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(w),
            pixelsHigh: Int(h),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return }
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = ctx
            NSGradient(starting: top, ending: bottom)?.draw(in: NSRect(x: 0, y: 0, width: w, height: h), angle: -90)
            let inset: CGFloat = 24
            let panel = NSRect(x: inset, y: 32, width: w - inset * 2, height: h - 80)
            NSColor.white.withAlphaComponent(0.14).setFill()
            NSBezierPath(roundedRect: panel, xRadius: 16, yRadius: 16).fill()
            NSColor.white.withAlphaComponent(0.24).setFill()
            let inner = panel.insetBy(dx: 18, dy: 18)
            let topBlockHeight = min(66, inner.height * 0.32)
            let halfWidth = (inner.width - 14) / 2
            NSBezierPath(roundedRect: NSRect(x: inner.minX, y: inner.maxY - topBlockHeight, width: halfWidth, height: topBlockHeight), xRadius: 10, yRadius: 10).fill()
            NSBezierPath(roundedRect: NSRect(x: inner.minX + halfWidth + 14, y: inner.maxY - topBlockHeight, width: halfWidth, height: topBlockHeight), xRadius: 10, yRadius: 10).fill()
            NSBezierPath(roundedRect: NSRect(x: inner.minX, y: inner.minY, width: inner.width, height: max(40, inner.height - topBlockHeight - 18)), xRadius: 10, yRadius: 10).fill()
            if h > w {
                // Portrait: add horizontal stripe pattern so stacked layers are visually distinct.
                NSColor.white.withAlphaComponent(0.10).setFill()
                var stripeY = inner.minY + 14
                while stripeY < inner.maxY - topBlockHeight - 30 {
                    NSBezierPath(roundedRect: NSRect(x: inner.minX + 14, y: stripeY, width: inner.width - 28, height: 10), xRadius: 5, yRadius: 5).fill()
                    stripeY += 26
                }
            }
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 22, weight: .semibold),
                .foregroundColor: NSColor.white.withAlphaComponent(0.92),
            ]
            (label as NSString).draw(at: NSPoint(x: inset + 18, y: h - 38), withAttributes: attrs)
            ctx.flushGraphics()
        }
        NSGraphicsContext.restoreGraphicsState()
        if let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: url, options: .atomic)
        }
    }
}

@MainActor
final class EdgeDeckAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        let arguments = ProcessInfo.processInfo.arguments
        NSApp.setActivationPolicy(.accessory)

        if EdgeDeckLaunchArguments.isSnapshotMode(arguments) {
            EdgeDeckCoordinator.shared.runVisualSnapshotMode(arguments: arguments)
            return
        }

        if let existing = EdgeDeckSingleInstance.existingApplication() {
            existing.activate(options: [])
            NSApp.terminate(nil)
            return
        }

        EdgeDeckCoordinator.shared.startRuntime()
        if EdgePermissionManager.takeRecentRecorderAuthorization() {
            EdgeScreenRecorderEngine.shared.revealRecorderOnShelfAppearance = true
            EdgeDeckCoordinator.shared.openScreenshotShelf()
        }
        EdgePermissionOnboardingWindowController.shared.showIfNeeded(
            hasCompletedOnboarding: EdgeDeckPreferences.shared.hasCompletedPermissionOnboarding,
            preferences: EdgeDeckPreferences.shared,
            skinStore: EdgeSkinStore.shared,
            screenshotStore: EdgeScreenshotShelfStore.shared,
            arguments: arguments,
            onScreenshotFolderChanged: {
                EdgeDeckCoordinator.shared.syncFileWatchScreenshotDirectories()
            },
            onComplete: {
                EdgeDeckPreferences.shared.hasCompletedPermissionOnboarding = true
            }
        )

        if arguments.contains(EdgeDeckLaunchArguments.openWorkbenchFlag) {
            EdgeDeckCoordinator.shared.openWorkbench()
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            _ = EdgeDeckCoordinator.shared.handleURL(url)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        EdgeDeckCoordinator.shared.stopRuntime()
    }
}

@main
@MainActor
enum EdgeDeckBootstrap {
    static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if let cliIndex = arguments.firstIndex(of: EdgeDeckLaunchArguments.cliFlag) {
            let cliArgs = Array(arguments.dropFirst(cliIndex + 1))
            let result = EdgeHeadlessCLIEngine.run(arguments: cliArgs)
            if !result.stdout.isEmpty {
                FileHandle.standardOutput.write(Data(result.stdout.utf8))
            }
            if !result.stderr.isEmpty {
                FileHandle.standardError.write(Data(result.stderr.utf8))
            }
            Darwin.exit(result.exitCode)
        }
        EdgeDeckApp.main()
    }
}

struct EdgeDeckApp: App {
    @NSApplicationDelegateAdaptor(EdgeDeckAppDelegate.self) private var appDelegate
    @ObservedObject private var preferences = EdgeDeckPreferences.shared
    @ObservedObject private var extensionManager = EdgeExtensionManager.shared
    @ObservedObject private var pinnedStore = EdgePinnedDockStore.shared
    @ObservedObject private var skinStore = EdgeSkinStore.shared
    @ObservedObject private var coordinator = EdgeDeckCoordinator.shared

    var body: some Scene {
        MenuBarExtra(preferences.assistantName, systemImage: "sidebar.right") {
            EdgeMenuBarPopoverView(
                preferences: preferences,
                extensionManager: extensionManager,
                pinnedStore: pinnedStore,
                skinStore: skinStore,
                coordinator: coordinator
            )
            .environment(\.edgeAppearanceMode, preferences.appearanceMode)
            .environment(\.edgeActiveSkin, preferences.appearanceMode == .system ? nil : skinStore.activeSkin)
            .environment(
                \.edgeSurfaceStyle,
                EdgeChromePalette.resolvedSurfaceStyle(
                    activeSkin: preferences.appearanceMode == .system ? nil : skinStore.activeSkin,
                    override: preferences.surfaceStyleOverride
                )
            )
            .onOpenURL { url in
                _ = EdgeDeckCoordinator.shared.handleURL(url)
            }
        }
        .menuBarExtraStyle(.window)
    }
}
