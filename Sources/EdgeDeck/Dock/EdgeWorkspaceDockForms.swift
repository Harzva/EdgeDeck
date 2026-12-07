import AppKit
import EdgeDeckCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - One-Click Local AI & Agent Apps Collector

public struct EdgeAIAgentCollectorView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    public let side: EdgeDockSide
    @ObservedObject public var pinnedStore: EdgePinnedDockStore
    @ObservedObject public var runningAppsMonitor: EdgeRunningAppsMonitor
    public let publicAIOnly: Bool
    public let onStatusNotice: @MainActor (String) -> Void
    public let onDone: @MainActor () -> Void

    @State private var discoveredApps: [EdgeDiscoveredAIApp]
    @State private var detectedCLIs: [EdgeDetectedCLIAgent]
    @State private var dockApps: [EdgeDiscoveredDockApp]
    @State private var hasLoaded: Bool
    @State private var didJustCollectAll: Bool = false

    private static let publicShowcaseAIAppNames: Set<String> = [
        "antigravity",
        "chatgpt",
        "claude",
        "codex",
        "cursor",
        "gemini",
        "github copilot",
        "lm studio",
        "ollama",
        "perplexity",
        "poe",
        "raycast",
        "windsurf",
        "zed",
    ]

    public init(
        side: EdgeDockSide,
        pinnedStore: EdgePinnedDockStore,
        runningAppsMonitor: EdgeRunningAppsMonitor = .shared,
        publicAIOnly: Bool = false,
        onStatusNotice: @escaping @MainActor (String) -> Void,
        onDone: @escaping @MainActor () -> Void
    ) {
        self.side = side
        self.pinnedStore = pinnedStore
        self.runningAppsMonitor = runningAppsMonitor
        self.publicAIOnly = publicAIOnly
        self.onStatusNotice = onStatusNotice
        self.onDone = onDone
        let discoveredDockApps = EdgeLocalDiscovery.discoverDockApps()
        let dockPaths = Set(discoveredDockApps.map(\.appPath))
        let initialApps = Self.filterDiscoveredApps(
            EdgeLocalDiscovery.discoverLocalAIApps(
                dockAppPaths: dockPaths,
                runningAppPaths: runningAppsMonitor.runningAppPaths,
                runningBundleIDs: runningAppsMonitor.runningBundleIDs
            ),
            publicAIOnly: publicAIOnly
        )
        self._discoveredApps = State(initialValue: initialApps)
        self._detectedCLIs = State(initialValue: publicAIOnly ? [] : EdgeAgentTaskBriefGenerator.detectInstalledAgents())
        self._dockApps = State(initialValue: discoveredDockApps)
        self._hasLoaded = State(initialValue: true)
    }

    private static func filterDiscoveredApps(
        _ apps: [EdgeDiscoveredAIApp],
        publicAIOnly: Bool
    ) -> [EdgeDiscoveredAIApp] {
        guard publicAIOnly else { return apps }
        return apps.filter { app in
            app.appPath.hasPrefix("/Applications/")
                && publicShowcaseAIAppNames.contains(app.name.lowercased())
        }
    }

    private var tokens: EdgeSkinTokens {
        EdgeChromePalette.tokens(for: appearanceMode, activeSkin: activeSkin, colorScheme: colorScheme)
    }

    private var inDockCount: Int {
        discoveredApps.filter(\.inSystemDock).count
    }

    private var runningCount: Int {
        discoveredApps.filter { isAppRunning($0) }.count
    }

    private var unpinnedApps: [EdgeDiscoveredAIApp] {
        discoveredApps.filter { existingPinnedItem(for: $0) == nil }
    }

    private var unpinnedCLIs: [EdgeDetectedCLIAgent] {
        detectedCLIs.filter { existingPinnedCLI(for: $0) == nil }
    }

    private var totalUnpinnedCount: Int {
        unpinnedApps.count + unpinnedCLIs.count
    }

    private var totalDiscoveredCount: Int {
        discoveredApps.count + detectedCLIs.count
    }

    public var body: some View {
        let emerald = EdgeLiveRunningDot.emeraldColor(isDark: tokens.isDark)

        VStack(alignment: .leading, spacing: 10) {
            summaryHeaderCard(emerald: emerald)
                .padding(.horizontal, 12)
                .padding(.top, 8)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 6) {
                    if discoveredApps.isEmpty && detectedCLIs.isEmpty {
                        emptyDiscoveryCard
                    } else {
                        ForEach(discoveredApps) { app in
                            aiAppRowCard(app: app, emerald: emerald)
                        }

                        if !detectedCLIs.isEmpty {
                            HStack(spacing: 5) {
                                Image(systemName: "terminal.fill")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(tokens.accent)
                                Text("本机 AI 终端 CLI")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(tokens.primaryText)
                                Text(verbatim: "(\(detectedCLIs.count))")
                                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                                    .foregroundStyle(tokens.tertiaryText)
                                Spacer(minLength: 4)
                                Text("点击直开 Terminal")
                                    .font(.system(size: 10))
                                    .foregroundStyle(tokens.tertiaryText)
                            }
                            .padding(.top, discoveredApps.isEmpty ? 0 : 8)
                            .padding(.bottom, 2)

                            ForEach(detectedCLIs) { cli in
                                cliAgentRowCard(cli: cli, emerald: emerald)
                            }
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 8)
                .padding(.bottom, 18)
            }
            .scrollIndicators(.hidden)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            if !hasLoaded {
                reloadDiscoveredApps(manual: false)
            }
        }
        .onChange(of: runningAppsMonitor.runningAppPaths) { _ in
            reloadDiscoveredApps(manual: false)
        }
        .onChange(of: runningAppsMonitor.runningBundleIDs) { _ in
            reloadDiscoveredApps(manual: false)
        }
    }

    private func summaryHeaderCard(emerald: Color) -> some View {
        let collectButtonTitle = "全部一键收入\(side.displayName)甲板"
        let allCollected = totalDiscoveredCount > 0 && totalUnpinnedCount == 0
        let warningColor = EdgeChromePalette.toneColor("warning", for: tokens)

        return EdgeGlassCard(cornerRadius: EdgeArchitecturalMetrics.innerCardCornerRadius, padding: 13) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(tokens.accent)
                    Text("一键收拢本机 AI / 智能体与 CLI")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(tokens.primaryText)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button("刷新") {
                        reloadDiscoveredApps(manual: true)
                    }
                    .buttonStyle(EdgeTextActionButtonStyle())
                }

                if totalDiscoveredCount > 0 {
                    HStack(spacing: 6) {
                        Text(
                            verbatim: "发现 \(discoveredApps.count) 款桌面 AI · \(detectedCLIs.count) 个终端 CLI · \(inDockCount) 款在底部 Dock"
                        )
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(tokens.primaryText.opacity(0.90))
                        .fixedSize(horizontal: false, vertical: true)
                    }

                    if runningCount > 0 {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(emerald)
                                .frame(width: 6, height: 6)
                            Text(verbatim: "其中 \(runningCount) 款正在运行（图标带实时绿点）")
                                .font(.system(size: 10.5))
                                .foregroundStyle(tokens.secondaryText)
                        }
                    }
                }

                HStack(alignment: .top, spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(warningColor)
                        .padding(.top, 1.5)
                    Text(
                        didJustCollectAll || allCollected
                            ? "已全部收入\(side.displayName)甲板。请用下方按钮收拢或从访达「应用程序」拖入；勿直接从 macOS 底部 Dock 往外拖，否则系统会直接移除底部图标。"
                            : "防误删提示：勿直接从 macOS 底部 Dock 往外拖（系统会直接移除底部图标）；请用下方一键收拢，或从访达「应用程序」拖入。"
                    )
                    .font(.system(size: 10.5))
                    .foregroundStyle(didJustCollectAll || allCollected ? emerald : tokens.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                }

                if totalUnpinnedCount > 0 {
                    Button {
                        collectAllApps()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "tray.and.arrow.down.fill")
                                .font(.system(size: 11, weight: .semibold))
                            Text(collectButtonTitle)
                                .font(.system(size: 12, weight: .semibold))
                            Spacer(minLength: 4)
                            Text(verbatim: "+\(totalUnpinnedCount)")
                                .font(.system(size: 10.5, weight: .bold).monospacedDigit())
                                .padding(.horizontal, 6.5)
                                .padding(.vertical, 2)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(Color.white.opacity(0.20))
                                )
                        }
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(tokens.accent)
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("edgedeck.dock.aiCollector.collectAll")
                } else if totalDiscoveredCount > 0 {
                    HStack(spacing: 8) {
                        HStack(spacing: 5) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 11.5, weight: .semibold))
                            Text(verbatim: "全部 \(totalDiscoveredCount) 项已收入\(side.displayName)甲板")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .foregroundStyle(emerald)

                        Spacer(minLength: 4)

                        Button("查看分组列表") {
                            onDone()
                        }
                        .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                    }
                }

                EdgeDockDeduplicateActionStrip(
                    pinnedLeftApps: pinnedStore.items(for: .left),
                    dockApps: dockApps,
                    onRefreshDockApps: {
                        reloadDiscoveredApps(manual: false)
                    },
                    onStatusNotice: onStatusNotice
                )
            }
        }
    }

    private var emptyDiscoveryCard: some View {
        EdgeGlassCard(cornerRadius: EdgeArchitecturalMetrics.innerCardCornerRadius, padding: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(tokens.secondaryText)
                    Text("暂未自动发现已知 AI / 智能体应用")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(tokens.primaryText)
                }
                Text("已只读扫描 /Applications 与 ~/Applications（零额外系统权限）。你也可以点击「重新扫描」或回到固定表单手动添加任意 .app。")
                    .font(.system(size: 11))
                    .foregroundStyle(tokens.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func aiAppRowCard(app: EdgeDiscoveredAIApp, emerald: Color) -> some View {
        let existingItem = existingPinnedItem(for: app)
        let isPinned = existingItem != nil
        let running = isAppRunning(app)
        let categoryColor = categoryTint(for: app.categoryLabel)
        let collectLabel = "收进\(side.displayName)"

        return HStack(spacing: 9) {
            ZStack(alignment: .bottomTrailing) {
                Image(nsImage: EdgePinnedIconCache.shared.fileIcon(forPath: app.appPath))
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 34, height: 34)

                if running {
                    EdgeLiveRunningDot(
                        size: 9,
                        ringWidth: 1.8,
                        ringColor: tokens.isDark ? tokens.shellBottom : Color.white
                    )
                    .offset(x: 2, y: 2)
                }
            }

            VStack(alignment: .leading, spacing: 3.5) {
                HStack(spacing: 5) {
                    Text(app.name)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(tokens.primaryText)
                        .lineLimit(1)

                    if running {
                        Text("运行中")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(emerald)
                    }
                }

                HStack(spacing: 4) {
                    Text(app.categoryLabel)
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(categoryColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            Capsule(style: .continuous)
                                .fill(categoryColor.opacity(tokens.isDark ? 0.18 : 0.11))
                        )

                    if app.inSystemDock {
                        Text("底部 Dock")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(tokens.secondaryText)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(tokens.hoverSurface)
                            )
                    }
                }
            }

            Spacer(minLength: 4)

            if let existingItem {
                Button {
                    pinnedStore.unpin(id: existingItem.id)
                    onStatusNotice("已移出「\(app.name)」")
                } label: {
                    HStack(spacing: 3.5) {
                        Image(systemName: "checkmark")
                            .font(.system(size: 9, weight: .bold))
                        Text("已收纳")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    .foregroundStyle(emerald)
                    .padding(.horizontal, 8.5)
                    .padding(.vertical, 4.5)
                    .background(
                        Capsule(style: .continuous)
                            .fill(emerald.opacity(tokens.isDark ? 0.16 : 0.11))
                    )
                }
                .buttonStyle(.plain)
                .help("点击取消收纳「\(app.name)」")
            } else {
                Button(collectLabel) {
                    let added = pinnedStore.pinAIAgents([app], side: side)
                    if added > 0 {
                        onStatusNotice("已收进「\(app.name)」到\(side.displayName)甲板")
                    } else {
                        onStatusNotice("「\(app.name)」已在\(side.displayName)甲板")
                    }
                }
                .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                .help("将 \(app.name) 收入\(side.displayName)甲板「AI 智能体」分组")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8.5)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isPinned ? emerald.opacity(tokens.isDark ? 0.08 : 0.05) : tokens.subtleSurface)
        )
    }

    private func reloadDiscoveredApps(manual: Bool) {
        hasLoaded = true
        let latestDockApps = EdgeLocalDiscovery.discoverDockApps()
        dockApps = latestDockApps
        let dockPaths = Set(latestDockApps.map(\.appPath))
        let found = Self.filterDiscoveredApps(
            EdgeLocalDiscovery.discoverLocalAIApps(
                dockAppPaths: dockPaths,
                runningAppPaths: runningAppsMonitor.runningAppPaths,
                runningBundleIDs: runningAppsMonitor.runningBundleIDs
            ),
            publicAIOnly: publicAIOnly
        )
        discoveredApps = found
        detectedCLIs = publicAIOnly ? [] : EdgeAgentTaskBriefGenerator.detectInstalledAgents()
        if manual {
            onStatusNotice((found.isEmpty && detectedCLIs.isEmpty) ? "暂未发现本机 AI / 智能体与 CLI" : "已刷新，发现 \(found.count) 款桌面 AI 与 \(detectedCLIs.count) 个 CLI")
        }
    }

    private func collectAllApps() {
        var added = pinnedStore.pinAIAgents(discoveredApps, side: side)
        for cli in detectedCLIs where existingPinnedCLI(for: cli) == nil {
            if pinnedStore.pinCLIAgent(title: cli.displayName, executablePath: cli.executableURL.path, side: side) != nil {
                added += 1
            }
        }
        didJustCollectAll = true
        if added > 0 {
            onStatusNotice("已一键收入 \(added) 项 AI 工具，可放心清理底部 Dock")
        } else {
            onStatusNotice("发现的 AI 软件与 CLI 已全部收纳")
        }
    }

    @ViewBuilder
    private func cliAgentRowCard(cli: EdgeDetectedCLIAgent, emerald: Color) -> some View {
        let existing = existingPinnedCLI(for: cli)
        let isPinned = existing != nil

        HStack(spacing: 9) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(red: 0.14, green: 0.72, blue: 0.56).opacity(tokens.isDark ? 0.30 : 0.18),
                                Color(red: 0.24, green: 0.48, blue: 0.96).opacity(tokens.isDark ? 0.24 : 0.12),
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                Image(systemName: "terminal.fill")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(tokens.isDark ? Color(red: 0.46, green: 0.92, blue: 0.74) : Color(red: 0.08, green: 0.52, blue: 0.38))
            }
            .frame(width: 28, height: 28)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(cli.displayName)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(tokens.primaryText)
                        .lineLimit(1)
                    Text("CLI")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(tokens.accent)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(
                            Capsule(style: .continuous)
                                .fill(tokens.accent.opacity(tokens.isDark ? 0.16 : 0.10))
                        )
                }

                Text(cli.executableURL.path)
                    .font(.system(size: 10))
                    .foregroundStyle(tokens.tertiaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 4)

            if isPinned {
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 10.5))
                    Text("已收纳")
                        .font(.system(size: 10.5, weight: .medium))
                }
                .foregroundStyle(emerald)
                .padding(.horizontal, 6)
            } else {
                Button("收进\(side.displayName)") {
                    if pinnedStore.pinCLIAgent(
                        title: cli.displayName,
                        executablePath: cli.executableURL.path,
                        side: side
                    ) != nil {
                        onStatusNotice("已将 \(cli.displayName) CLI 收入\(side.displayName)甲板")
                    }
                }
                .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                .help("将 \(cli.displayName) 收入\(side.displayName)甲板「AI 终端 CLI」分组")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isPinned ? emerald.opacity(tokens.isDark ? 0.08 : 0.05) : tokens.subtleSurface)
        )
    }

    private func existingPinnedCLI(for cli: EdgeDetectedCLIAgent) -> EdgePinnedItem? {
        let canonical = cli.executableURL.standardizedFileURL.resolvingSymlinksInPath().path
        return pinnedStore.items(for: side).first { item in
            guard item.kind == .cliAgent else { return false }
            let itemPath = URL(fileURLWithPath: item.target)
                .standardizedFileURL
                .resolvingSymlinksInPath()
                .path
            return itemPath == canonical
        }
    }

    private func isAppRunning(_ app: EdgeDiscoveredAIApp) -> Bool {
        app.isRunning || runningAppsMonitor.isRunning(appPath: app.appPath, bundleIdentifier: app.bundleIdentifier)
    }

    private func existingPinnedItem(for app: EdgeDiscoveredAIApp) -> EdgePinnedItem? {
        let canonicalAppPath = URL(fileURLWithPath: app.appPath)
            .standardizedFileURL
            .resolvingSymlinksInPath()
            .path
        return pinnedStore.items(for: side).first { item in
            guard item.kind == .application else { return false }
            let itemPath = URL(fileURLWithPath: item.target)
                .standardizedFileURL
                .resolvingSymlinksInPath()
                .path
            return itemPath == canonicalAppPath
        }
    }

    private func categoryTint(for label: String) -> Color {
        switch label {
        case "AI 编程":
            return tokens.isDark
                ? Color(red: 0.48, green: 0.72, blue: 1.00)
                : Color(red: 0.16, green: 0.44, blue: 0.88)
        case "智能体平台":
            return tokens.isDark
                ? Color(red: 0.78, green: 0.60, blue: 1.00)
                : Color(red: 0.46, green: 0.24, blue: 0.82)
        default: // AI 桌面
            return tokens.isDark
                ? Color(red: 0.32, green: 0.84, blue: 0.76)
                : Color(red: 0.08, green: 0.56, blue: 0.50)
        }
    }
}

// MARK: - macOS Dock Deduplication & Backup Restore Strip

internal struct EdgeDockDeduplicateActionStrip: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    let pinnedLeftApps: [EdgePinnedItem]
    let dockApps: [EdgeDiscoveredDockApp]
    let onRefreshDockApps: () -> Void
    let onStatusNotice: ((String) -> Void)?

    @State private var showConfirmation: Bool = false
    @State private var isWorking: Bool = false
    @State private var latestBackupURL: URL? = nil
    @State private var localNotice: String? = nil
    @State private var localNoticeIsError: Bool = false

    private var backupDirectory: URL {
        EdgeAppPaths.shared.baseURL.appendingPathComponent("Backups", isDirectory: true)
    }

    private var duplicateDockApps: [EdgeDiscoveredDockApp] {
        EdgeDockDeduplicator.duplicateDockApps(
            pinnedLeftApps: pinnedLeftApps,
            dockApps: dockApps
        )
    }

    var body: some View {
        let tokens = EdgeChromePalette.tokens(for: appearanceMode, activeSkin: activeSkin, colorScheme: colorScheme)
        let warningColor = EdgeChromePalette.toneColor("warning", for: tokens)
        let errorColor = EdgeChromePalette.toneColor("error", for: tokens)
        let okColor = EdgeChromePalette.toneColor("ok", for: tokens)
        let duplicates = duplicateDockApps

        VStack(alignment: .leading, spacing: 6) {
            if !duplicates.isEmpty || latestBackupURL != nil {
                Divider()
                    .overlay(tokens.hairline)
                    .padding(.vertical, 2)
            }

            if !duplicates.isEmpty && !showConfirmation {
                Button {
                    localNotice = nil
                    withAnimation(.easeOut(duration: 0.16)) {
                        showConfirmation = true
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "dock.arrow.down.rectangle")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text("一键精简底部 Dock（\(duplicates.count) 款重复）")
                            .lineLimit(1)
                    }
                }
                .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                .disabled(isWorking)
                .help("将已收纳至左侧甲板的应用从 macOS 底部 Dock 安全移出（自动保留恢复备份）")
                .accessibilityIdentifier("edgedeck.dock.deduplicate.trigger")
            }

            if showConfirmation && !duplicates.isEmpty {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(alignment: .top, spacing: 5) {
                        Image(systemName: "exclamationmark.shield.fill")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(warningColor)
                            .padding(.top, 1)
                        VStack(alignment: .leading, spacing: 2.5) {
                            Text("确认从 macOS 底部 Dock 移出以下 \(duplicates.count) 款已收纳应用？")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(tokens.primaryText)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(duplicates.map(\.name).joined(separator: "、"))
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(tokens.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                            Text("操作前会自动备份当前 Dock 配置，仅移除底部图标，绝不删除任何 App。")
                                .font(.system(size: 10))
                                .foregroundStyle(tokens.tertiaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    HStack(spacing: 8) {
                        Button(isWorking ? "正在精简..." : "确认移出底部 Dock") {
                            performDeduplicate(duplicates)
                        }
                        .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                        .disabled(isWorking)
                        .accessibilityIdentifier("edgedeck.dock.deduplicate.confirm")

                        Button("取消") {
                            withAnimation(.easeOut(duration: 0.14)) {
                                showConfirmation = false
                            }
                        }
                        .buttonStyle(EdgeTextActionButtonStyle())
                        .disabled(isWorking)
                        .accessibilityIdentifier("edgedeck.dock.deduplicate.cancel")

                        Spacer(minLength: 0)
                    }
                }
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(warningColor.opacity(tokens.isDark ? 0.14 : 0.09))
                )
            }

            if let backupURL = latestBackupURL {
                HStack(spacing: 6) {
                    Button {
                        performRestore(from: backupURL)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.uturn.backward.circle")
                                .font(.system(size: 10.5, weight: .medium))
                            Text("恢复上次 Dock 备份")
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(EdgeTextActionButtonStyle())
                    .disabled(isWorking)
                    .help("从最近一次备份恢复 macOS 底部程序坞：\(backupURL.lastPathComponent)")
                    .accessibilityIdentifier("edgedeck.dock.deduplicate.restore")

                    Spacer(minLength: 0)
                }
            }

            if let localNotice, !localNotice.isEmpty {
                Text(localNotice)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(localNoticeIsError ? errorColor : okColor)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear {
            refreshBackupAvailability()
        }
        .onChange(of: dockApps) { _ in
            refreshBackupAvailability()
            if duplicateDockApps.isEmpty {
                showConfirmation = false
            }
        }
    }

    private func refreshBackupAvailability() {
        latestBackupURL = EdgeDockDeduplicator.latestBackupURL(in: backupDirectory)
    }

    private func performDeduplicate(_ targets: [EdgeDiscoveredDockApp]) {
        guard !isWorking else { return }
        let pathsToRemove = Set(targets.map(\.appPath))
        let backupDir = backupDirectory
        isWorking = true
        localNotice = nil

        Task { @MainActor in
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try EdgeDockDeduplicator.deduplicateDockApps(
                        removingPaths: pathsToRemove,
                        backupDirectory: backupDir,
                        restartDock: true
                    )
                }.value
                isWorking = false
                showConfirmation = false
                refreshBackupAvailability()
                onRefreshDockApps()
                let message = result.removedCount > 0
                    ? "已从底部 Dock 移出 \(result.removedCount) 款重复应用（已自动备份）"
                    : "底部 Dock 无需移出重复应用"
                localNoticeIsError = false
                localNotice = message
                onStatusNotice?(message)
            } catch {
                isWorking = false
                refreshBackupAvailability()
                let message = "精简底部 Dock 失败：\(error.localizedDescription)"
                localNoticeIsError = true
                localNotice = message
                onStatusNotice?(message)
            }
        }
    }

    private func performRestore(from backupURL: URL) {
        guard !isWorking else { return }
        isWorking = true
        localNotice = nil

        Task { @MainActor in
            do {
                try await Task.detached(priority: .userInitiated) {
                    try EdgeDockDeduplicator.restoreBackup(from: backupURL, restartDock: true)
                }.value
                isWorking = false
                refreshBackupAvailability()
                onRefreshDockApps()
                let message = "已恢复上次 macOS 底部 Dock 备份"
                localNoticeIsError = false
                localNotice = message
                onStatusNotice?(message)
            } catch {
                isWorking = false
                refreshBackupAvailability()
                let message = "恢复 Dock 备份失败：\(error.localizedDescription)"
                localNoticeIsError = true
                localNotice = message
                onStatusNotice?(message)
            }
        }
    }
}

// MARK: - macOS Dock 1-Click Import Discovery Card

internal struct EdgeDockAppsDiscoveryCard: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    @ObservedObject var pinnedStore: EdgePinnedDockStore
    let dockApps: [EdgeDiscoveredDockApp]
    @ObservedObject var runningAppsMonitor: EdgeRunningAppsMonitor
    let isPinned: (EdgeDiscoveredDockApp) -> Bool
    let onRefresh: () -> Void
    let onPinApp: (EdgeDiscoveredDockApp) -> Void
    var onStatusNotice: ((String) -> Void)? = nil

    var body: some View {
        let tokens = EdgeChromePalette.tokens(for: appearanceMode, activeSkin: activeSkin, colorScheme: colorScheme)
        let accent = tokens.accent
        let okColor = EdgeChromePalette.toneColor("ok", for: tokens)

        EdgeGlassCard(cornerRadius: EdgeArchitecturalMetrics.innerCardCornerRadius, padding: 12) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text("从底部程序坞 (Dock) 一键固定")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(tokens.primaryText)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button("刷新", action: onRefresh)
                        .buttonStyle(EdgeTextActionButtonStyle())
                }

                HStack(alignment: .top, spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(EdgeChromePalette.toneColor("warning", for: tokens))
                        .padding(.top, 1.5)
                    Text("防误删提示：请勿直接从 macOS 底部程序坞往外拖（系统会直接移除底部图标）；请点下方图标一键固定，或从访达「应用程序」拖入。")
                        .font(.system(size: 10.5))
                        .foregroundStyle(tokens.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if dockApps.isEmpty {
                    Text("未读取到底部程序坞应用，可点击下方「选择 macOS 应用」添加。")
                        .font(.system(size: 11))
                        .foregroundStyle(tokens.tertiaryText)
                        .padding(.vertical, 2)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 8) {
                            ForEach(dockApps) { app in
                                let pinned = isPinned(app)
                                let running = !app.isFolder && runningAppsMonitor.isRunning(path: app.appPath)
                                Button {
                                    onPinApp(app)
                                } label: {
                                    VStack(spacing: 4) {
                                        ZStack {
                                            Image(nsImage: EdgePinnedIconCache.shared.fileIcon(forPath: app.appPath))
                                                .resizable()
                                                .interpolation(.high)
                                                .aspectRatio(contentMode: .fit)
                                                .frame(width: 34, height: 34)
                                                .overlay(alignment: .topTrailing) {
                                                    ZStack {
                                                        Circle()
                                                            .fill(tokens.isDark ? tokens.cardTop : Color.white)
                                                        Image(systemName: pinned ? "checkmark.circle.fill" : "plus.circle.fill")
                                                            .font(.system(size: 12, weight: .semibold))
                                                            .foregroundStyle(pinned ? okColor : accent)
                                                    }
                                                    .frame(width: 14, height: 14)
                                                    .offset(x: 3, y: -2)
                                                }
                                                .overlay(alignment: .bottomTrailing) {
                                                    if running {
                                                        EdgeLiveRunningDot(
                                                            size: 8,
                                                            ringWidth: 1.6,
                                                            ringColor: tokens.isDark ? tokens.shellBottom : Color.white
                                                        )
                                                        .offset(x: 2, y: 2)
                                                    }
                                                }
                                        }

                                        Text(app.name)
                                            .font(.system(size: 10, weight: .medium))
                                            .foregroundStyle(pinned ? tokens.secondaryText : tokens.primaryText)
                                            .lineLimit(1)
                                            .truncationMode(.tail)
                                    }
                                    .frame(width: 56)
                                    .padding(.vertical, 5)
                                    .padding(.horizontal, 2)
                                    .background(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .fill(
                                                pinned
                                                    ? okColor.opacity(tokens.isDark ? 0.12 : 0.08)
                                                    : tokens.subtleSurface
                                            )
                                    )
                                    .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .help(pinned ? "已固定：\(app.name)" : "点击一键固定 \(app.name)")
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .scrollIndicators(.hidden)
                }

                EdgeDockDeduplicateActionStrip(
                    pinnedLeftApps: pinnedStore.items(for: .left),
                    dockApps: dockApps,
                    onRefreshDockApps: onRefresh,
                    onStatusNotice: onStatusNotice
                )
            }
        }
    }
}

// MARK: - Local Running Web Services Discovery Card

internal struct EdgeRunningWebServicesDiscoveryCard: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    let discoveredServices: [EdgeDiscoveredWebService]
    let isScanningServices: Bool
    let isPinned: (EdgeDiscoveredWebService) -> Bool
    let onScan: () -> Void
    let onPinAll: () -> Void
    let onPinService: (EdgeDiscoveredWebService) -> Void

    var body: some View {
        let tokens = EdgeChromePalette.tokens(for: appearanceMode, activeSkin: activeSkin, colorScheme: colorScheme)
        let accent = tokens.accent
        let okColor = EdgeChromePalette.toneColor("ok", for: tokens)
        let unpinnedServices = discoveredServices.filter { !isPinned($0) }

        EdgeGlassCard(cornerRadius: EdgeArchitecturalMetrics.innerCardCornerRadius, padding: 12) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text("本机运行中的网页工作台")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(tokens.primaryText)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button(isScanningServices ? "扫描中..." : "扫描本机服务", action: onScan)
                        .buttonStyle(EdgeTextActionButtonStyle())
                        .disabled(isScanningServices)
                }

                if !unpinnedServices.isEmpty {
                    HStack(spacing: 6) {
                        Text(verbatim: "已发现 \(discoveredServices.count) 个运行中的本地服务")
                            .font(.system(size: 10.5))
                            .foregroundStyle(tokens.tertiaryText)
                        Spacer(minLength: 4)
                        Button("全部固定", action: onPinAll)
                            .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                    }
                }

                if isScanningServices && discoveredServices.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text("正在扫描本机监听的 HTTP 工作台...")
                            .font(.system(size: 11))
                            .foregroundStyle(tokens.secondaryText)
                    }
                    .padding(.vertical, 4)
                } else if discoveredServices.isEmpty {
                    Text("暂未发现本机运行中的网页工作台，可点击「扫描本机服务」刷新或下方手动输入网址。")
                        .font(.system(size: 11))
                        .foregroundStyle(tokens.tertiaryText)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(discoveredServices.enumerated()), id: \.element.id) { index, service in
                            let pinned = isPinned(service)
                            if index > 0 {
                                Divider()
                                    .overlay(tokens.hairline)
                                    .padding(.vertical, 5)
                            }
                            HStack(spacing: 8) {
                                Image(systemName: "globe")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(pinned ? okColor : accent)
                                    .frame(width: 18)

                                VStack(alignment: .leading, spacing: 1.5) {
                                    Text(service.title)
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(tokens.primaryText)
                                        .lineLimit(1)
                                    Text(verbatim: ":\(service.port) · \(service.processName)")
                                        .font(.system(size: 10.5).monospacedDigit())
                                        .foregroundStyle(tokens.secondaryText)
                                        .lineLimit(1)
                                }

                                Spacer(minLength: 4)

                                if pinned {
                                    HStack(spacing: 3) {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 9.5, weight: .bold))
                                        Text("已固定")
                                            .font(.system(size: 10.5, weight: .medium))
                                    }
                                    .foregroundStyle(okColor)
                                } else {
                                    Button("固定") {
                                        onPinService(service)
                                    }
                                    .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Inline Add Pinned Item Form

internal enum EdgeLocalPickMode {
    case localHTML
    case application
    case fileOrFolder
}

internal struct EdgeWorkspaceInlineAddView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    let side: EdgeDockSide
    @ObservedObject var pinnedStore: EdgePinnedDockStore
    let dockApps: [EdgeDiscoveredDockApp]
    let discoveredServices: [EdgeDiscoveredWebService]
    let isScanningServices: Bool
    @ObservedObject var runningAppsMonitor: EdgeRunningAppsMonitor
    let widthPresets: [CGFloat]

    let isDockAppPinned: (EdgeDiscoveredDockApp) -> Bool
    let isWebServicePinned: (EdgeDiscoveredWebService) -> Bool
    let onOpenAICollector: () -> Void
    let onRefreshDockApps: () -> Void
    let onPinDockApp: (EdgeDiscoveredDockApp) -> Void
    let onScanServices: () -> Void
    let onPinAllServices: () -> Void
    let onPinService: (EdgeDiscoveredWebService) -> Void
    let onAddedItem: (String) -> Void
    var onStatusNotice: ((String) -> Void)? = nil

    @State private var draftURL: String = ""
    @State private var draftTitle: String = ""
    @State private var draftWidth: CGFloat = EdgePinnedItem.defaultPreferredWidth
    @State private var addErrorMessage: String?

    var body: some View {
        let tokens = EdgeChromePalette.tokens(for: appearanceMode, activeSkin: activeSkin, colorScheme: colorScheme)

        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 12) {
                EdgeGlassCard(cornerRadius: EdgeArchitecturalMetrics.innerCardCornerRadius, padding: 12) {
                    localPickerRow(
                        title: "一键收拢本机 AI / 智能体软件",
                        subtitle: "自动发现本机 AI 应用与运行状态，释放底部 Dock 空间",
                        symbol: "sparkles",
                        tokens: tokens,
                        action: onOpenAICollector
                    )
                }

                EdgeDockAppsDiscoveryCard(
                    pinnedStore: pinnedStore,
                    dockApps: dockApps,
                    runningAppsMonitor: runningAppsMonitor,
                    isPinned: isDockAppPinned,
                    onRefresh: onRefreshDockApps,
                    onPinApp: onPinDockApp,
                    onStatusNotice: onStatusNotice
                )

                EdgeRunningWebServicesDiscoveryCard(
                    discoveredServices: discoveredServices,
                    isScanningServices: isScanningServices,
                    isPinned: isWebServicePinned,
                    onScan: onScanServices,
                    onPinAll: onPinAllServices,
                    onPinService: onPinService
                )

                EdgeGlassCard(cornerRadius: EdgeArchitecturalMetrics.innerCardCornerRadius, padding: 13) {
                    VStack(alignment: .leading, spacing: 9) {
                        Text("固定网页工作台")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(tokens.primaryText)

                        TextField("网址（如 http://127.0.0.1:5678 或 https://...）", text: $draftURL)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(EdgeChromePalette.inputBackground(for: colorScheme))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .strokeBorder(EdgeChromePalette.inputBorder(for: colorScheme), lineWidth: 0.85)
                            )

                        TextField("显示名称（可选，留空自动识别）", text: $draftTitle)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(EdgeChromePalette.inputBackground(for: colorScheme))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .strokeBorder(EdgeChromePalette.inputBorder(for: colorScheme), lineWidth: 0.85)
                            )

                        HStack(spacing: 6) {
                            Text("展开宽度")
                                .font(.system(size: 11.5))
                                .foregroundStyle(tokens.secondaryText)
                            Spacer()
                            ForEach(widthPresets, id: \.self) { preset in
                                let active = abs(draftWidth - preset) < 1
                                Button {
                                    draftWidth = preset
                                } label: {
                                    Text(verbatim: "\(Int(preset))")
                                }
                                .buttonStyle(.plain)
                                .font(.system(size: 11, weight: active ? .semibold : .medium).monospacedDigit())
                                .foregroundStyle(active ? tokens.activePillText : tokens.secondaryText)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3.5)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(active ? tokens.activePillFill : tokens.subtleSurface)
                                )
                            }
                        }

                        if let addErrorMessage {
                            Text(addErrorMessage)
                                .font(.system(size: 11))
                                .foregroundStyle(EdgeChromePalette.toneColor("error", for: tokens))
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        HStack {
                            Spacer()
                            Button("固定此网页", action: submitDraftURL)
                                .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                        }
                    }
                }

                EdgeGlassCard(cornerRadius: EdgeArchitecturalMetrics.innerCardCornerRadius, padding: 13) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("从本地添加（零拷贝）")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(tokens.primaryText)
                            .padding(.bottom, 2)

                        localPickerRow(
                            title: "选择本地 HTML 或网页目录",
                            subtitle: "只读沙盒隔离，仅授权所在目录",
                            symbol: "doc.richtext",
                            tokens: tokens
                        ) {
                            pickLocalItem(mode: .localHTML)
                        }

                        Divider().overlay(tokens.hairline)

                        localPickerRow(
                            title: "选择 macOS 应用（.app）",
                            subtitle: "点击即可快速唤起或激活",
                            symbol: "app.dashed",
                            tokens: tokens
                        ) {
                            pickLocalItem(mode: .application)
                        }

                        Divider().overlay(tokens.hairline)

                        localPickerRow(
                            title: "选择文件或文件夹（受管软链）",
                            subtitle: "零拷贝软链引用，取消固定绝不删原件",
                            symbol: "link",
                            tokens: tokens
                        ) {
                            pickLocalItem(mode: .fileOrFolder)
                        }
                    }
                }

                Text("提示：也可以直接把浏览器网址、.webloc、HTML 文件、应用、文本或任意文件/文件夹拖入面板，或点击「粘剪贴板」自动分类固定。")
                    .font(.system(size: 11))
                    .foregroundStyle(tokens.tertiaryText)
                    .padding(.horizontal, 4)
            }
            .padding(12)
        }
        .scrollIndicators(.hidden)
    }

    private func localPickerRow(
        title: String,
        subtitle: String,
        symbol: String,
        tokens: EdgeSkinTokens,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(tokens.accent)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 1.5) {
                    Text(title)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(tokens.primaryText)
                    Text(subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(tokens.secondaryText)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(tokens.tertiaryText)
            }
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func submitDraftURL() {
        let trimmed = draftURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            addErrorMessage = "请输入网页地址（支持 http://127.0.0.1、localhost、局域网地址或 https://）。"
            return
        }
        let normalized = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
        do {
            let titleArg = draftTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            let created = try pinnedStore.pin(
                urlString: normalized,
                title: titleArg.isEmpty ? nil : titleArg,
                side: side,
                preferredWidth: draftWidth
            )
            addErrorMessage = nil
            onAddedItem("已固定「\(created.title)」")
        } catch {
            addErrorMessage = error.localizedDescription
        }
    }

    private func pickLocalItem(mode: EdgeLocalPickMode) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.level = .modalPanel

        switch mode {
        case .localHTML:
            panel.prompt = "固定 HTML"
            panel.message = "选择本地 .html 文件或包含 index.html 的站点目录"
            panel.canChooseFiles = true
            panel.canChooseDirectories = true
            panel.allowedContentTypes = [.html]
        case .application:
            panel.prompt = "固定应用"
            panel.message = "选择 macOS 应用程序（.app）"
            panel.canChooseFiles = true
            panel.canChooseDirectories = false
            panel.treatsFilePackagesAsDirectories = false
            panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
            panel.allowedContentTypes = [.applicationBundle]
        case .fileOrFolder:
            panel.prompt = "建立软链固定"
            panel.message = "选择文件或文件夹（零拷贝受管软链，取消固定不删原件）"
            panel.canChooseFiles = true
            panel.canChooseDirectories = true
        }

        NSApplication.shared.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let selectedURL = panel.url else { return }

        do {
            let preferFolder = (mode == .fileOrFolder)
            let pinned = try pinnedStore.pin(
                fileURL: selectedURL,
                side: side,
                preferFolderLink: preferFolder
            )
            addErrorMessage = nil
            onAddedItem("已固定「\(pinned.title)」")
        } catch {
            addErrorMessage = error.localizedDescription
        }
    }
}

// MARK: - Inline Edit Pinned Item Form

internal struct EdgeWorkspaceInlineEditView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    let itemID: UUID
    @ObservedObject var pinnedStore: EdgePinnedDockStore
    @ObservedObject var runningAppsMonitor: EdgeRunningAppsMonitor
    let widthPresets: [CGFloat]
    let onCancel: () -> Void
    let onSaved: (String) -> Void

    @State private var editTitle: String
    @State private var editWidth: CGFloat
    @State private var editLaunchCommand: String
    @State private var editLaunchWorkingDirectory: String

    init(
        itemID: UUID,
        pinnedStore: EdgePinnedDockStore,
        runningAppsMonitor: EdgeRunningAppsMonitor,
        widthPresets: [CGFloat],
        onCancel: @escaping () -> Void,
        onSaved: @escaping (String) -> Void
    ) {
        self.itemID = itemID
        self.pinnedStore = pinnedStore
        self.runningAppsMonitor = runningAppsMonitor
        self.widthPresets = widthPresets
        self.onCancel = onCancel
        self.onSaved = onSaved
        let existing = pinnedStore.item(for: itemID)
        self._editTitle = State(initialValue: existing?.title ?? "")
        self._editWidth = State(initialValue: existing?.preferredWidth ?? EdgePinnedItem.defaultPreferredWidth)
        self._editLaunchCommand = State(initialValue: existing?.launchCommand ?? "")
        self._editLaunchWorkingDirectory = State(initialValue: existing?.launchWorkingDirectory ?? "")
    }

    var body: some View {
        let tokens = EdgeChromePalette.tokens(for: appearanceMode, activeSkin: activeSkin, colorScheme: colorScheme)

        ScrollView(.vertical, showsIndicators: false) {
            if let item = pinnedStore.item(for: itemID) {
                let running = item.kind == .application && runningAppsMonitor.isRunning(path: item.target)
                EdgeGlassCard(cornerRadius: EdgeArchitecturalMetrics.innerCardCornerRadius, padding: 14) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 8) {
                            EdgePinnedItemBadgeIcon(
                                item: item,
                                isAvailable: pinnedStore.isTargetAvailable(item),
                                isRunning: running,
                                size: 28
                            )
                            VStack(alignment: .leading, spacing: 1) {
                                Text("\(item.kind.displayName) · \(item.resolvedGroup.displayName)")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(tokens.secondaryText)
                                Text(item.subtitleText)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(tokens.tertiaryText)
                                    .lineLimit(1)
                            }
                        }

                        VStack(alignment: .leading, spacing: 5) {
                            Text("显示名称")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(tokens.secondaryText)
                            TextField("显示名称", text: $editTitle)
                                .textFieldStyle(.plain)
                                .font(.system(size: 12.5))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .fill(EdgeChromePalette.inputBackground(for: colorScheme))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .strokeBorder(EdgeChromePalette.inputBorder(for: colorScheme), lineWidth: 0.85)
                                )
                        }

                        if item.kind.isEmbeddedWorkbench {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text("记住的工作台宽度")
                                        .font(.system(size: 11.5, weight: .medium))
                                        .foregroundStyle(tokens.secondaryText)
                                    Spacer()
                                    Text(verbatim: "\(Int(editWidth.rounded())) pt")
                                        .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                                        .foregroundStyle(tokens.primaryText)
                                }
                                Slider(value: $editWidth, in: 420...1200, step: 10)
                                HStack(spacing: 6) {
                                    ForEach(widthPresets, id: \.self) { preset in
                                        Button {
                                            editWidth = preset
                                        } label: {
                                            Text(verbatim: "\(Int(preset)) pt")
                                        }
                                        .buttonStyle(EdgeTextActionButtonStyle(prominent: abs(editWidth - preset) < 15))
                                    }
                                }
                            }

                            VStack(alignment: .leading, spacing: 5) {
                                Text("后台拉起命令（离线时一键启动）")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(tokens.secondaryText)
                                TextField("例如：npm run dev -- --port 3847 或 n8n start", text: $editLaunchCommand)
                                    .textFieldStyle(.plain)
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                                    .background(
                                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                                            .fill(EdgeChromePalette.inputBackground(for: colorScheme))
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                                            .strokeBorder(EdgeChromePalette.inputBorder(for: colorScheme), lineWidth: 0.85)
                                    )

                                HStack(spacing: 6) {
                                    TextField("可选工作目录（例如 ~/Projects/app）", text: $editLaunchWorkingDirectory)
                                        .textFieldStyle(.plain)
                                        .font(.system(size: 11))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(
                                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                                .fill(EdgeChromePalette.inputBackground(for: colorScheme))
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                                .strokeBorder(EdgeChromePalette.inputBorder(for: colorScheme), lineWidth: 0.85)
                                        )

                                    Button("选目录") {
                                        let panel = NSOpenPanel()
                                        panel.title = "选择服务启动工作目录"
                                        panel.canChooseDirectories = true
                                        panel.canChooseFiles = false
                                        panel.allowsMultipleSelection = false
                                        if panel.runModal() == .OK, let url = panel.url {
                                            editLaunchWorkingDirectory = url.standardizedFileURL.path
                                        }
                                    }
                                    .buttonStyle(EdgeTextActionButtonStyle())
                                }
                            }
                        } else if item.copyCount > 0 {
                            HStack(spacing: 6) {
                                Text("快捷复制次数")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(tokens.secondaryText)
                                Spacer()
                                Text(verbatim: "×\(item.copyCount)")
                                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(tokens.accent)
                            }
                        }

                        HStack {
                            Button("取消", action: onCancel)
                                .buttonStyle(EdgeTextActionButtonStyle())
                            Spacer()
                            Button("保存") {
                                pinnedStore.update(
                                    id: itemID,
                                    title: editTitle,
                                    preferredWidth: item.kind.isEmbeddedWorkbench ? editWidth : nil,
                                    launchCommand: item.kind.isEmbeddedWorkbench ? editLaunchCommand : nil,
                                    launchWorkingDirectory: item.kind.isEmbeddedWorkbench ? editLaunchWorkingDirectory : nil
                                )
                                onSaved("已保存修改")
                            }
                            .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                        }
                    }
                }
                .padding(12)
            } else {
                Text("该项目已不存在。")
                    .font(.system(size: 12))
                    .foregroundStyle(tokens.secondaryText)
                    .padding(16)
            }
        }
        .scrollIndicators(.hidden)
    }
}

// MARK: - Inline Dock Settings View

internal struct EdgeWorkspaceInlineSettingsView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    let side: EdgeDockSide
    @ObservedObject var preferences: EdgeDeckPreferences
    @ObservedObject var pinnedStore: EdgePinnedDockStore
    @ObservedObject var skinStore: EdgeSkinStore
    @ObservedObject var memoryRegistry: EdgeMemoryRegistry
    let onOpenHub: (@MainActor (EdgeHubSection) -> Void)?
    let onStatusNotice: @MainActor (String) -> Void

    private var sideConfig: EdgeSideConfig {
        preferences.config(for: side)
    }

    var body: some View {
        let tokens = EdgeChromePalette.tokens(for: appearanceMode, activeSkin: activeSkin, colorScheme: colorScheme)
        let selfSnap = memoryRegistry.latestSnapshot
        let healthColor = EdgeChromePalette.footprintHealthColor(
            selfSnap.health,
            for: appearanceMode,
            colorScheme: colorScheme
        )

        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 10) {
                EdgeGlassCard(cornerRadius: EdgeArchitecturalMetrics.innerCardCornerRadius, padding: 13) {
                    let openStudioAction: (@MainActor () -> Void)? = onOpenHub.map { handler in
                        { @MainActor in handler(.skins) }
                    }
                    VStack(alignment: .leading, spacing: 9) {
                        EdgeSkinCompactPickerSection(
                            preferences: preferences,
                            skinStore: skinStore,
                            onOpenSkinStudio: openStudioAction
                        )

                        if let onOpenHub {
                            Divider().overlay(tokens.hairline)
                            HStack(spacing: 6) {
                                Button("插件市场") {
                                    onOpenHub(.marketplace)
                                }
                                .buttonStyle(EdgeTextActionButtonStyle(prominent: true))

                                Button("让 Agent 创造") {
                                    onOpenHub(.agentStudio)
                                }
                                .buttonStyle(EdgeTextActionButtonStyle())

                                Spacer()
                            }
                        }
                    }
                }

                EdgeGlassCard(cornerRadius: EdgeArchitecturalMetrics.innerCardCornerRadius, padding: 13) {
                    VStack(alignment: .leading, spacing: 9) {
                        HStack(spacing: 6) {
                            Text("EdgeDeck 自身内存")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(tokens.primaryText)
                            Spacer(minLength: 4)
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(healthColor)
                                    .frame(width: 6, height: 6)
                                Text(selfSnap.formattedFootprint)
                                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(tokens.primaryText)
                                Text("· \(selfSnap.health.displayLabel)")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(tokens.secondaryText)
                            }
                        }

                        Text(
                            selfSnap.activeWebViewCount > 0
                                ? "当前挂载 \(selfSnap.activeWebViewCount) 个网页工作台；隐藏后 3 分钟将自动休眠释放，登录态 Cookie 完整保留。"
                                : "无闲置网页进程常驻，仅在展开网页工作台时按需挂载。"
                        )
                        .font(.system(size: 10.5))
                        .foregroundStyle(tokens.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)

                        HStack(spacing: 8) {
                            Button("释放闲置网页内存") {
                                let updated = memoryRegistry.reclaimIdleMemory()
                                onStatusNotice("已释放闲置内存 · 当前 \(updated.formattedFootprint)")
                            }
                            .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                            .accessibilityIdentifier("edgedeck.dock.reclaim")

                            Spacer()

                            Button("刷新读数") {
                                _ = memoryRegistry.refreshSnapshot()
                            }
                            .buttonStyle(EdgeTextActionButtonStyle())
                        }
                    }
                }

                EdgeGlassCard(cornerRadius: EdgeArchitecturalMetrics.innerCardCornerRadius, padding: 13) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("\(side.displayName)工作台甲板")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(tokens.primaryText)

                        settingsToggleRow("启用\(side.displayName)甲板", tokens: tokens, isOn: Binding(
                            get: { sideConfig.enabled },
                            set: { preferences.setSideEnabled(side, enabled: $0) }
                        ))

                        settingsToggleRow("边缘贴边呼出", tokens: tokens, isOn: Binding(
                            get: { sideConfig.edgeTriggerEnabled },
                            set: { preferences.setSideEdgeTriggerEnabled(side, enabled: $0) }
                        ))

                        settingsToggleRow("固定甲板（移开不收起）", tokens: tokens, isOn: Binding(
                            get: { sideConfig.pinned },
                            set: { preferences.setSidePinned(side, pinned: $0) }
                        ))

                        Divider().overlay(tokens.hairline)

                        settingsToggleRow("按分类分组显示", tokens: tokens, isOn: $preferences.pinnedGroupedView)

                        settingsToggleRow("按复制频率自动置顶", tokens: tokens, isOn: Binding(
                            get: { preferences.pinnedSortMode == .frequency },
                            set: { preferences.pinnedSortMode = $0 ? .frequency : .manual }
                        ))

                        Divider().overlay(tokens.hairline)

                        VStack(alignment: .leading, spacing: 4) {
                            settingsToggleRow(
                                "网页默认在外部浏览器打开",
                                tokens: tokens,
                                isOn: $preferences.openWebInExternalBrowserByDefault
                            )
                            Text("点击网页或本地 HTML 直接由系统默认浏览器打开，零 WebKit 内存占用；右键可随时切换侧边内置预览。")
                                .font(.system(size: 10.5))
                                .foregroundStyle(tokens.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        settingsToggleRow("毒液边缘液态交互", tokens: tokens, isOn: $preferences.venomEdgeEnabled)

                        Divider().overlay(tokens.hairline)

                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("受管软链目录")
                                    .font(.system(size: 12))
                                    .foregroundStyle(tokens.primaryText)
                                Text("取消固定仅移除软链，绝不触碰原始文件")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(tokens.secondaryText)
                            }
                            Spacer()
                            Button("在 Finder 打开") {
                                try? FileManager.default.createDirectory(
                                    at: pinnedStore.linksDirectoryURL,
                                    withIntermediateDirectories: true
                                )
                                NSWorkspace.shared.open(pinnedStore.linksDirectoryURL)
                            }
                            .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                        }
                    }
                }
            }
            .padding(12)
        }
        .scrollIndicators(.hidden)
    }

    private func settingsToggleRow(_ title: String, tokens: EdgeSkinTokens, isOn: Binding<Bool>) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(tokens.primaryText)
            Spacer()
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
    }
}

// MARK: - One-Click Local Web Services & Project HTML Workbenches Collector

public struct EdgeWorkbenchCollectorView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    public let side: EdgeDockSide
    @ObservedObject public var preferences: EdgeDeckPreferences
    @ObservedObject public var pinnedStore: EdgePinnedDockStore
    public let discoveredServices: [EdgeDiscoveredWebService]
    public let isScanningServices: Bool
    public let onScanServices: @MainActor () -> Void
    public let onStatusNotice: @MainActor (String) -> Void
    public let onDone: @MainActor () -> Void

    @State private var keywordDraft: String = ""
    @State private var discoveredWorkbenches: [EdgeDiscoveredWorkbench] = []
    @State private var isScanningWorkbenches: Bool = false

    private static let presetKeywords = ["html", "idx", "index", "工作台", "dashboard", "素材"]

    public init(
        side: EdgeDockSide,
        preferences: EdgeDeckPreferences,
        pinnedStore: EdgePinnedDockStore,
        discoveredServices: [EdgeDiscoveredWebService],
        isScanningServices: Bool,
        onScanServices: @escaping @MainActor () -> Void,
        onStatusNotice: @escaping @MainActor (String) -> Void,
        onDone: @escaping @MainActor () -> Void
    ) {
        self.side = side
        self.preferences = preferences
        self.pinnedStore = pinnedStore
        self.discoveredServices = discoveredServices
        self.isScanningServices = isScanningServices
        self.onScanServices = onScanServices
        self.onStatusNotice = onStatusNotice
        self.onDone = onDone
    }

    private var tokens: EdgeSkinTokens {
        EdgeChromePalette.tokens(for: appearanceMode, activeSkin: activeSkin, colorScheme: colorScheme)
    }

    private var unpinnedServices: [EdgeDiscoveredWebService] {
        discoveredServices.filter { !isServicePinned($0) }
    }

    private var unpinnedWorkbenches: [EdgeDiscoveredWorkbench] {
        discoveredWorkbenches.filter { !isWorkbenchPinned($0) }
    }

    private var totalUnpinnedCount: Int {
        unpinnedServices.count + unpinnedWorkbenches.count
    }

    public var body: some View {
        let emerald = EdgeLiveRunningDot.emeraldColor(isDark: tokens.isDark)

        VStack(alignment: .leading, spacing: 10) {
            headerCard(emerald: emerald)
                .padding(.horizontal, 12)
                .padding(.top, 8)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 10) {
                    keywordsConfigCard
                    directoriesConfigCard
                    runningServicesSection(emerald: emerald)
                    projectWorkbenchesSection
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 18)
            }
            .scrollIndicators(.hidden)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            rescanAll()
        }
        .onChange(of: preferences.workbenchKeywords) { _ in
            rescanProjectWorkbenches()
        }
        .onChange(of: preferences.workbenchScanDirectories) { _ in
            rescanProjectWorkbenches()
        }
    }

    private func headerCard(emerald: Color) -> some View {
        EdgeGlassCard(cornerRadius: EdgeArchitecturalMetrics.innerCardCornerRadius, padding: 13) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "globe")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(tokens.accent)
                    Text("一键收拢工作台")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(tokens.primaryText)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button {
                        rescanAll()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    .buttonStyle(EdgeIconButtonStyle(size: 24))
                    .help("重新扫描本地服务与工程 HTML")
                }

                Text("自动发现本机运行中的 Web 服务，并按自定义关键字扫描自选工程目录中的 HTML / IDX 工作台。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(tokens.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 6) {
                    Button(totalUnpinnedCount > 0 ? "收拢全部 (\(totalUnpinnedCount))" : "已全部固定") {
                        collectAll()
                    }
                    .buttonStyle(EdgeTextActionButtonStyle(prominent: totalUnpinnedCount > 0))
                    .disabled(totalUnpinnedCount == 0)

                    Spacer(minLength: 4)

                    if !discoveredServices.isEmpty {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(emerald)
                                .frame(width: 5.5, height: 5.5)
                            Text(verbatim: "\(discoveredServices.count) 服务在线")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(emerald)
                        }
                    }
                }
            }
        }
    }

    private var keywordsConfigCard: some View {
        EdgeGlassCard(cornerRadius: EdgeArchitecturalMetrics.innerCardCornerRadius, padding: 12) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text("过滤关键字")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(tokens.primaryText)
                    Spacer(minLength: 4)
                    Text("匹配文件名、目录或 <title>")
                        .font(.system(size: 9.5))
                        .foregroundStyle(tokens.tertiaryText)
                }

                if !preferences.workbenchKeywords.isEmpty {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 66), spacing: 5)], alignment: .leading, spacing: 5) {
                        ForEach(preferences.workbenchKeywords, id: \.self) { kw in
                            HStack(spacing: 4) {
                                Text(kw)
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(tokens.primaryText)
                                    .lineLimit(1)
                                Spacer(minLength: 2)
                                Button {
                                    preferences.workbenchKeywords.removeAll { $0.caseInsensitiveCompare(kw) == .orderedSame }
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 8.5, weight: .bold))
                                        .foregroundStyle(tokens.tertiaryText)
                                }
                                .buttonStyle(.plain)
                                .help("移除关键字「\(kw)」")
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(tokens.subtleSurface)
                            )
                        }
                    }
                }

                HStack(spacing: 6) {
                    TextField("输入关键字回车添加（如 html / idx / 工作台）", text: $keywordDraft)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(EdgeChromePalette.inputBackground(for: colorScheme))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(EdgeChromePalette.inputBorder(for: colorScheme), lineWidth: 0.85)
                        )
                        .onSubmit {
                            addKeywordFromDraft()
                        }

                    Button("添加") {
                        addKeywordFromDraft()
                    }
                    .buttonStyle(EdgeTextActionButtonStyle())
                    .disabled(keywordDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        Text("预设：")
                            .font(.system(size: 9.5))
                            .foregroundStyle(tokens.tertiaryText)
                        ForEach(Self.presetKeywords, id: \.self) { preset in
                            let active = preferences.workbenchKeywords.contains {
                                $0.caseInsensitiveCompare(preset) == .orderedSame
                            }
                            Button {
                                if !active {
                                    preferences.workbenchKeywords.append(preset)
                                }
                            } label: {
                                Text(active ? "✓ \(preset)" : "+ \(preset)")
                                    .font(.system(size: 9.5, weight: .medium))
                                    .foregroundStyle(active ? tokens.accent : tokens.secondaryText)
                                    .padding(.horizontal, 6.5)
                                    .padding(.vertical, 3)
                                    .background(
                                        Capsule(style: .continuous)
                                            .fill(active ? tokens.accent.opacity(tokens.isDark ? 0.16 : 0.11) : tokens.subtleSurface)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private var directoriesConfigCard: some View {
        EdgeGlassCard(cornerRadius: EdgeArchitecturalMetrics.innerCardCornerRadius, padding: 12) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    Text("工程扫描目录")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(tokens.primaryText)
                    Spacer(minLength: 4)
                    Button("+ 添加工程目录") {
                        pickProjectDirectory()
                    }
                    .buttonStyle(EdgeTextActionButtonStyle(prominent: preferences.workbenchScanDirectories.isEmpty))
                }

                if preferences.workbenchScanDirectories.isEmpty {
                    Text("尚未选择工程目录。点击右上角「+ 添加工程目录」后，将按上方关键字发现所有匹配的 HTML 工作台（零冷启动权限弹窗）。")
                        .font(.system(size: 10.5))
                        .foregroundStyle(tokens.tertiaryText)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    VStack(spacing: 4) {
                        ForEach(preferences.workbenchScanDirectories, id: \.self) { dir in
                            HStack(spacing: 6) {
                                Image(systemName: "folder.fill")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(tokens.accent)
                                Text((dir as NSString).abbreviatingWithTildeInPath)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(tokens.primaryText)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer(minLength: 4)
                                Button {
                                    preferences.workbenchScanDirectories.removeAll { $0 == dir }
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 11))
                                        .foregroundStyle(tokens.tertiaryText)
                                }
                                .buttonStyle(.plain)
                                .help("移除目录")
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(tokens.subtleSurface)
                            )
                        }
                    }
                }
            }
        }
    }

    private func runningServicesSection(emerald: Color) -> some View {
        let okColor = EdgeChromePalette.toneColor("ok", for: tokens)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: "bolt.horizontal.circle.fill")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(emerald)
                Text("运行中的本地 Web 服务")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(tokens.primaryText)
                Text(verbatim: "(\(discoveredServices.count))")
                    .font(.system(size: 10.5).monospacedDigit())
                    .foregroundStyle(tokens.tertiaryText)
                Spacer(minLength: 4)
                if isScanningServices {
                    ProgressView().controlSize(.mini).scaleEffect(0.75)
                }
            }

            if discoveredServices.isEmpty {
                Text("当前未检测到本机监听端口上的 HTTP 工作台。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(tokens.tertiaryText)
                    .padding(.vertical, 4)
            } else {
                ForEach(discoveredServices) { service in
                    let pinned = isServicePinned(service)
                    EdgeGlassCard(cornerRadius: 11, padding: 10) {
                        HStack(spacing: 8) {
                            Circle()
                                .fill(emerald)
                                .frame(width: 7, height: 7)
                            VStack(alignment: .leading, spacing: 1.5) {
                                Text(service.title)
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(tokens.primaryText)
                                    .lineLimit(1)
                                Text(verbatim: "\(service.urlString) · \(service.processName)")
                                    .font(.system(size: 10))
                                    .foregroundStyle(tokens.secondaryText)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 4)
                            if pinned {
                                Text("已固定")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(okColor)
                            } else {
                                Button("固定") {
                                    pinService(service)
                                }
                                .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                            }
                        }
                    }
                }
            }
        }
    }

    private var projectWorkbenchesSection: some View {
        let okColor = EdgeChromePalette.toneColor("ok", for: tokens)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: "doc.richtext")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(tokens.accent)
                Text("命中的工程 HTML 工作台")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(tokens.primaryText)
                Text(verbatim: "(\(discoveredWorkbenches.count))")
                    .font(.system(size: 10.5).monospacedDigit())
                    .foregroundStyle(tokens.tertiaryText)
                Spacer(minLength: 4)
                if isScanningWorkbenches {
                    ProgressView().controlSize(.mini).scaleEffect(0.75)
                }
            }

            if discoveredWorkbenches.isEmpty {
                Text(preferences.workbenchScanDirectories.isEmpty ? "添加工程目录后将在此展示匹配结果。" : "所选目录中暂未命中当前关键字的 HTML 文件。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(tokens.tertiaryText)
                    .padding(.vertical, 4)
            } else {
                ForEach(discoveredWorkbenches) { wb in
                    let pinned = isWorkbenchPinned(wb)
                    EdgeGlassCard(cornerRadius: 11, padding: 10) {
                        HStack(spacing: 8) {
                            Image(systemName: "doc.text.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(pinned ? okColor : tokens.accent)
                                .frame(width: 18)

                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 5) {
                                    Text(wb.title)
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .foregroundStyle(tokens.primaryText)
                                        .lineLimit(1)
                                    Text("命中 \(wb.matchedKeyword)")
                                        .font(.system(size: 9, weight: .semibold))
                                        .foregroundStyle(tokens.accent)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1.5)
                                        .background(
                                            Capsule(style: .continuous)
                                                .fill(tokens.accent.opacity(tokens.isDark ? 0.16 : 0.11))
                                        )
                                }
                                Text((wb.filePath as NSString).abbreviatingWithTildeInPath)
                                    .font(.system(size: 10))
                                    .foregroundStyle(tokens.secondaryText)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }

                            Spacer(minLength: 4)

                            if pinned {
                                Text("已固定")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(okColor)
                            } else {
                                Button("固定") {
                                    pinWorkbench(wb)
                                }
                                .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                            }
                        }
                    }
                }
            }
        }
    }

    private func addKeywordFromDraft() {
        let trimmed = keywordDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if !preferences.workbenchKeywords.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            preferences.workbenchKeywords.append(trimmed)
        }
        keywordDraft = ""
    }

    private func pickProjectDirectory() {
        let panel = NSOpenPanel()
        panel.title = "选择工程目录"
        panel.message = "EdgeDeck 将按你的关键字发现目录中的 HTML / IDX 工作台文件。"
        panel.prompt = "选择目录"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK {
            for url in panel.urls {
                let path = url.standardizedFileURL.path
                if !preferences.workbenchScanDirectories.contains(path) {
                    preferences.workbenchScanDirectories.append(path)
                }
            }
        }
    }

    private func rescanAll() {
        onScanServices()
        rescanProjectWorkbenches()
    }

    private func rescanProjectWorkbenches() {
        let roots = preferences.workbenchScanDirectories.map { URL(fileURLWithPath: $0, isDirectory: true) }
        let keywords = preferences.workbenchKeywords
        guard !roots.isEmpty, !keywords.isEmpty else {
            discoveredWorkbenches = []
            return
        }
        isScanningWorkbenches = true
        Task.detached(priority: .userInitiated) {
            let found = EdgeLocalDiscovery.discoverLocalWorkbenches(roots: roots, keywords: keywords)
            await MainActor.run {
                self.discoveredWorkbenches = found
                self.isScanningWorkbenches = false
            }
        }
    }

    private func isServicePinned(_ service: EdgeDiscoveredWebService) -> Bool {
        pinnedStore.items(for: side).contains { item in
            guard item.kind == .webURL,
                  let ep = EdgeLocalServiceProbe.loopbackEndpoint(for: item.target) else {
                return false
            }
            return Int(ep.port) == service.port
        }
    }

    private func isWorkbenchPinned(_ wb: EdgeDiscoveredWorkbench) -> Bool {
        pinnedStore.items(for: side).contains { item in
            guard item.kind == .localHTML else { return false }
            let resolved = URL(fileURLWithPath: item.target).standardizedFileURL.resolvingSymlinksInPath().path
            return resolved == wb.filePath
        }
    }

    private func pinService(_ service: EdgeDiscoveredWebService) {
        if let created = try? pinnedStore.pin(urlString: service.urlString, title: service.title, side: side) {
            onStatusNotice("已固定工作台「\(created.title)」")
        }
    }

    private func pinWorkbench(_ wb: EdgeDiscoveredWorkbench) {
        if let created = try? pinnedStore.pin(fileURL: URL(fileURLWithPath: wb.filePath), title: wb.title, side: side) {
            onStatusNotice("已固定 HTML 工作台「\(created.title)」")
        }
    }

    private func collectAll() {
        var added = 0
        for service in unpinnedServices {
            if (try? pinnedStore.pin(urlString: service.urlString, title: service.title, side: side)) != nil {
                added += 1
            }
        }
        for wb in unpinnedWorkbenches {
            if (try? pinnedStore.pin(fileURL: URL(fileURLWithPath: wb.filePath), title: wb.title, side: side)) != nil {
                added += 1
            }
        }
        onStatusNotice(added > 0 ? "已一键收拢 \(added) 个工作台" : "工作台均已收拢")
        onDone()
    }
}
