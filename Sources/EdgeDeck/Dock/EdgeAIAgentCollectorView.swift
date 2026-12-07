import AppKit
import EdgeDeckCore
import SwiftUI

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
