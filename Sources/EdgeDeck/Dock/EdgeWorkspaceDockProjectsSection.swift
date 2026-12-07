import AppKit
import EdgeDeckCore
import SwiftUI

// MARK: - Left Dock Project Sub-View Mode

public enum EdgeProjectsDockSubView: String, CaseIterable, Identifiable, Sendable {
    case localProjects
    case gitRepositories
    case identityAndKeys

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .localProjects: return "本机工程"
        case .gitRepositories: return "Git 仓库"
        case .identityAndKeys: return "账号与密钥"
        }
    }

    public var symbolName: String {
        switch self {
        case .localProjects: return "folder.badge.gearshape"
        case .gitRepositories: return "point.3.connected.trianglepath.dotted"
        case .identityAndKeys: return "key.radiowaves.forward"
        }
    }
}

// MARK: - Left Dock Project Discovery Parsed & Enriched Model

public struct EdgeLeftDockDiscoveredProject: Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let path: String
    public let displaySubtitle: String
    public let agentBadges: [EdgeExtensionCardRowBadge]
    public let agentCount: Int
    public let gitMetadata: EdgeProjectGitMetadata?
    public let workbenchHit: EdgeProjectWorkbenchHit?
    public let openFinderParams: [String: String]
    public let openTerminalParams: [String: String]

    public init(
        id: String,
        name: String,
        path: String,
        displaySubtitle: String,
        agentBadges: [EdgeExtensionCardRowBadge],
        agentCount: Int = 0,
        gitMetadata: EdgeProjectGitMetadata? = nil,
        workbenchHit: EdgeProjectWorkbenchHit? = nil,
        openFinderParams: [String: String],
        openTerminalParams: [String: String]
    ) {
        self.id = id
        self.name = name
        self.path = path
        self.displaySubtitle = displaySubtitle
        self.agentBadges = agentBadges
        self.agentCount = max(0, agentCount)
        self.gitMetadata = gitMetadata
        self.workbenchHit = workbenchHit
        self.openFinderParams = openFinderParams
        self.openTerminalParams = openTerminalParams
    }
}

public enum EdgeLeftDockProjectsParser {
    private static let nonAgentBadgePrefixes: [String] = ["⎇ ", "工作台", "git 工程"]

    public static func parse(
        snapshot: EdgeExtensionCardSnapshot?,
        enrichFromDisk: Bool = true
    ) -> [EdgeLeftDockDiscoveredProject] {
        guard let rows = snapshot?.items, !rows.isEmpty else {
            return []
        }

        return rows.compactMap { row in
            let finderParams = row.buttons?.first(where: { $0.action == "open_finder" })?.params
                ?? row.params
                ?? [:]
            let terminalParams = row.buttons?.first(where: { $0.action == "open_terminal" })?.params
                ?? finderParams
            let path = finderParams["path"] ?? row.id
            guard !path.isEmpty else { return nil }

            let projectURL = URL(fileURLWithPath: path)
            var mergedAgents: [EdgeExtensionCardRowBadge] = []
            var seenAgentRoots: Set<String> = []

            for badge in (row.badges ?? []) {
                let low = badge.label.lowercased()
                if nonAgentBadgePrefixes.contains(where: { low.hasPrefix($0) || low == $0 }) {
                    continue
                }
                let rootKey = low.split(separator: "·").first?.trimmingCharacters(in: .whitespaces) ?? low
                if seenAgentRoots.insert(rootKey).inserted {
                    mergedAgents.append(badge)
                }
            }

            var gitMeta: EdgeProjectGitMetadata?
            if let branch = row.params?["gitBranch"], !branch.isEmpty {
                let dirty = Int(row.params?["gitDirtyCount"] ?? "0") ?? 0
                let remote = row.params?["gitRemote"]
                let slug = row.params?["gitRepoSlug"] ?? EdgeGitWorkspaceInspector.canonicalRepoSlug(from: remote)
                gitMeta = EdgeProjectGitMetadata(
                    branch: branch,
                    uncommittedCount: dirty,
                    remoteURL: remote,
                    canonicalRepoSlug: slug
                )
            }

            var workbench: EdgeProjectWorkbenchHit?
            if let wbPath = row.params?["workbenchPath"], !wbPath.isEmpty {
                let wbLabel = row.params?["workbenchLabel"] ?? URL(fileURLWithPath: wbPath).lastPathComponent
                workbench = EdgeProjectWorkbenchHit(filePath: wbPath, relativeLabel: wbLabel)
            }

            if enrichFromDisk && FileManager.default.fileExists(atPath: path) {
                for marker in EdgeGitWorkspaceInspector.detectProjectMarkerBadges(at: projectURL) {
                    let key = marker.label.lowercased()
                    if seenAgentRoots.insert(key).inserted {
                        mergedAgents.append(EdgeExtensionCardRowBadge(label: marker.label, tone: marker.tone))
                    }
                }
                if gitMeta == nil {
                    gitMeta = EdgeGitWorkspaceInspector.inspectGitRepository(
                        at: projectURL,
                        includePorcelainStatus: false
                    )
                }
                if workbench == nil {
                    workbench = EdgeGitWorkspaceInspector.detectProjectWorkbenchHTML(at: projectURL)
                }
            }

            let realAgentCount = mergedAgents.filter {
                let l = $0.label.lowercased()
                return l != "git 工程" && l != "agents.md"
            }.count

            return EdgeLeftDockDiscoveredProject(
                id: row.id,
                name: row.label,
                path: path,
                displaySubtitle: row.detail ?? path,
                agentBadges: mergedAgents,
                agentCount: realAgentCount,
                gitMetadata: gitMeta,
                workbenchHit: workbench,
                openFinderParams: finderParams,
                openTerminalParams: terminalParams
            )
        }
    }
}

// MARK: - Left Dock Unified Projects & Git Section View

@MainActor
internal struct EdgeWorkspaceDockProjectsSection: View {
    public static let extensionID = "project-discovery"

    private static let twoColumnGrid: [GridItem] = [
        GridItem(.flexible(), spacing: 7),
        GridItem(.flexible(), spacing: 7),
    ]

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    @ObservedObject var preferences: EdgeDeckPreferences
    @ObservedObject var extensionManager: EdgeExtensionManager
    @ObservedObject var pinnedStore: EdgePinnedDockStore
    let side: EdgeDockSide
    let searchQuery: String
    let onInvokeAction: @MainActor (String, [String: String]) -> Void
    let onRefresh: @MainActor () -> Void
    let onOpenOverview: @MainActor () -> Void
    let onTogglePinProject: @MainActor (EdgeLeftDockDiscoveredProject) -> Void
    let onPreviewWorkbench: @MainActor (EdgeLeftDockDiscoveredProject, EdgeProjectWorkbenchHit) -> Void
    let onStatusNotice: @MainActor (String) -> Void
    let onTrustExtension: @MainActor () -> Void

    @State private var activeSubView: EdgeProjectsDockSubView = .localProjects
    @State private var selectedRepoFilter: EdgeGitRepoBridgeState = .all
    @State private var repoSnapshot: EdgeGitRepoComparisonSnapshot?
    @State private var isLoadingRepos: Bool = false
    @State private var identitySnapshot: EdgeGitIdentityAndKeysSnapshot?
    @State private var isLoadingIdentity: Bool = false
    @State private var liveGitCache: [String: EdgeProjectGitMetadata] = [:]

    private var tokens: EdgeSkinTokens {
        EdgeChromePalette.tokens(for: appearanceMode, activeSkin: activeSkin, colorScheme: colorScheme)
    }

    private var extensionItem: EdgeExtensionItem? {
        extensionManager.item(for: Self.extensionID)
    }

    private var pinnedPaths: Set<String> {
        Set(
            pinnedStore.items(for: side)
                .filter { $0.kind == .folderLink }
                .map { URL(fileURLWithPath: $0.target).standardizedFileURL.path }
        )
    }

    private var parsedProjects: [EdgeLeftDockDiscoveredProject] {
        EdgeLeftDockProjectsParser.parse(snapshot: extensionItem?.cardSnapshot, enrichFromDisk: true)
    }

    private var filteredProjects: [EdgeLeftDockDiscoveredProject] {
        let all = parsedProjects
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered: [EdgeLeftDockDiscoveredProject]
        if q.isEmpty {
            filtered = all
        } else {
            filtered = all.filter { proj in
                if proj.name.lowercased().contains(q)
                    || proj.path.lowercased().contains(q)
                    || proj.displaySubtitle.lowercased().contains(q) {
                    return true
                }
                if let branch = resolvedGitMeta(for: proj)?.branch.lowercased(), branch.contains(q) {
                    return true
                }
                if proj.workbenchHit != nil && ("工作台".contains(q) || "workbench".contains(q) || "html".contains(q)) {
                    return true
                }
                return proj.agentBadges.contains { $0.label.lowercased().contains(q) }
            }
        }
        let pinned = pinnedPaths
        return filtered.sorted { lhs, rhs in
            let lPinned = pinned.contains(URL(fileURLWithPath: lhs.path).standardizedFileURL.path)
            let rPinned = pinned.contains(URL(fileURLWithPath: rhs.path).standardizedFileURL.path)
            if lPinned != rPinned {
                return lPinned && !rPinned
            }
            return false
        }
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 8) {
                subViewSegmentedBar
                headerRow

                switch activeSubView {
                case .localProjects:
                    localProjectsContent
                case .gitRepositories:
                    gitRepositoriesContent
                case .identityAndKeys:
                    identityAndKeysContent
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 2)
            .padding(.bottom, 22)
        }
        .scrollIndicators(.hidden)
        .edgeScrollBottomFade(height: 18)
        .onAppear {
            refreshPorcelainGitStatusesAsync()
        }
        .onChange(of: extensionItem?.cardSnapshot?.updatedAt) { _ in
            refreshPorcelainGitStatusesAsync()
        }
        .onChange(of: activeSubView) { next in
            switch next {
            case .localProjects:
                refreshPorcelainGitStatusesAsync()
            case .gitRepositories:
                if repoSnapshot == nil && !isLoadingRepos {
                    reloadRepoComparison()
                }
            case .identityAndKeys:
                if identitySnapshot == nil && !isLoadingIdentity {
                    reloadIdentityAndKeys()
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("edgedeck.dock.projects.section")
    }

    // MARK: - Sub-View Switcher & Header

    private var subViewSegmentedBar: some View {
        HStack(spacing: 4) {
            ForEach(EdgeProjectsDockSubView.allCases) { mode in
                let selected = activeSubView == mode
                Button {
                    withAnimation(.spring(response: 0.22, dampingFraction: 0.95)) {
                        activeSubView = mode
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: mode.symbolName)
                            .font(.system(size: 9.5, weight: .semibold))
                        Text(mode.displayName)
                            .font(.system(size: 10.5, weight: selected ? .semibold : .medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(selected ? tokens.activePillText : tokens.secondaryText)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .background(
                        Capsule(style: .continuous)
                            .fill(selected ? tokens.activePillFill : tokens.subtleSurface)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("edgedeck.dock.projects.subview.\(mode.rawValue)")
            }
        }
    }

    private var headerRow: some View {
        let isGrid = preferences.projectsLayoutMode == .grid
        let isBusy: Bool = {
            switch activeSubView {
            case .localProjects:
                return extensionItem?.isRefreshingCard == true || extensionItem?.isRunningAction == true
            case .gitRepositories:
                return isLoadingRepos
            case .identityAndKeys:
                return isLoadingIdentity
            }
        }()

        let countValue: Int = {
            switch activeSubView {
            case .localProjects:
                return filteredProjects.count
            case .gitRepositories:
                return repoSnapshot?.filtered(by: selectedRepoFilter, query: searchQuery).count ?? 0
            case .identityAndKeys:
                return (identitySnapshot?.sshPublicKeys.count ?? 0) + (identitySnapshot?.ghAccounts.count ?? 0)
            }
        }()

        return HStack(spacing: 6) {
            Text(headerTitle)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(tokens.secondaryText)
                .lineLimit(1)

            if countValue > 0 {
                Text(verbatim: "\(countValue)")
                    .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(tokens.tertiaryText)
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 1)
                    .background(Capsule(style: .continuous).fill(tokens.subtleSurface))
            }

            Spacer(minLength: 4)

            if activeSubView != .identityAndKeys {
                Button {
                    withAnimation(.spring(response: 0.22, dampingFraction: 0.92)) {
                        preferences.projectsLayoutMode = isGrid ? .list : .grid
                    }
                } label: {
                    HStack(spacing: 2.5) {
                        Image(systemName: isGrid ? "square.grid.2x2.fill" : "list.bullet")
                            .font(.system(size: 8.5, weight: .semibold))
                        Text(isGrid ? "网格" : "列表")
                            .font(.system(size: 9.5, weight: .semibold))
                    }
                    .foregroundStyle(isGrid ? tokens.accent : tokens.secondaryText)
                    .padding(.horizontal, 6)
                    .frame(height: 22)
                    .background(
                        Capsule(style: .continuous)
                            .fill(isGrid ? tokens.accent.opacity(tokens.isDark ? 0.15 : 0.10) : tokens.subtleSurface)
                    )
                }
                .buttonStyle(.plain)
                .help(isGrid ? "切换为单列详细列表" : "切换为双列紧凑网格")
                .accessibilityIdentifier("edgedeck.dock.projects.layoutToggle")
            }

            Button {
                switch activeSubView {
                case .localProjects:
                    onRefresh()
                    refreshPorcelainGitStatusesAsync(force: true)
                case .gitRepositories:
                    reloadRepoComparison()
                case .identityAndKeys:
                    reloadIdentityAndKeys()
                }
            } label: {
                Group {
                    if isBusy {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.7)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 10, weight: .semibold))
                    }
                }
                .foregroundStyle(tokens.secondaryText)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isBusy)
            .help("刷新当前工程/Git 视图数据")
            .accessibilityIdentifier("edgedeck.dock.projects.refresh")

            if activeSubView == .localProjects {
                Button {
                    onOpenOverview()
                } label: {
                    Image(systemName: "macwindow")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(tokens.secondaryText)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("在完整工作台总览全部工程与智能体分布")
                .accessibilityIdentifier("edgedeck.dock.projects.overview")
            }
        }
        .padding(.horizontal, 2)
    }

    private var headerTitle: String {
        switch activeSubView {
        case .localProjects: return "智能体 · Git · 工作台聚合"
        case .gitRepositories: return "GitHub 线上 ↔ 本机仓库对照"
        case .identityAndKeys: return "只读身份 · 目录映射 · 公钥指纹"
        }
    }

    // MARK: - Sub-View 1: Local Projects (List + 2-Column Compact Grid)

    @ViewBuilder
    private var localProjectsContent: some View {
        if let ext = extensionItem {
            if !ext.isTrusted {
                untrustedBanner
            } else if ext.isRefreshingCard && filteredProjects.isEmpty {
                loadingCard(text: "正在扫描常用工程、Git 状态与工作台入口…")
            } else if filteredProjects.isEmpty {
                emptyCard
            } else if preferences.projectsLayoutMode == .grid {
                LazyVGrid(columns: Self.twoColumnGrid, spacing: 7) {
                    ForEach(filteredProjects) { project in
                        projectCompactGridTile(project)
                    }
                }
            } else {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(filteredProjects) { project in
                        projectListCard(project)
                    }
                }
            }
        } else {
            missingExtensionCard
        }
    }

    private func resolvedGitMeta(for project: EdgeLeftDockDiscoveredProject) -> EdgeProjectGitMetadata? {
        liveGitCache[project.path] ?? project.gitMetadata
    }

    private func projectListCard(_ project: EdgeLeftDockDiscoveredProject) -> some View {
        let standardized = URL(fileURLWithPath: project.path).standardizedFileURL.path
        let isPinned = pinnedPaths.contains(standardized)
        let gitMeta = resolvedGitMeta(for: project)
        let cyanTone = Color(red: 0.220, green: 0.741, blue: 0.973)

        return VStack(alignment: .leading, spacing: 5.5) {
            HStack(spacing: 6) {
                Button {
                    onInvokeAction("open_finder", project.openFinderParams)
                } label: {
                    HStack(spacing: 5.5) {
                        Image(systemName: "folder.fill")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(tokens.accent)

                        Text(project.name)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(tokens.primaryText)
                            .lineLimit(1)

                        if project.agentCount > 0 {
                            Text("\(project.agentCount) AI")
                                .font(.system(size: 9, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(tokens.accent)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(tokens.accent.opacity(tokens.isDark ? 0.16 : 0.10))
                                )
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("点击在访达中打开：\(project.path)")

                HStack(spacing: 3) {
                    if let wb = project.workbenchHit {
                        Button {
                            onPreviewWorkbench(project, wb)
                        } label: {
                            Text("工作台")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(cyanTone)
                                .padding(.horizontal, 6.5)
                                .padding(.vertical, 3)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(cyanTone.opacity(tokens.isDark ? 0.18 : 0.12))
                                )
                        }
                        .buttonStyle(.plain)
                        .help("一键预览本地工作台：\(wb.relativeLabel)")
                    }

                    Button {
                        onInvokeAction("open_finder", project.openFinderParams)
                    } label: {
                        Text("打开")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(tokens.accent)
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 3)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(tokens.accent.opacity(tokens.isDark ? 0.16 : 0.11))
                            )
                    }
                    .buttonStyle(.plain)
                    .help("一键打开工程文件夹")

                    Button {
                        onInvokeAction("open_terminal", project.openTerminalParams)
                    } label: {
                        Image(systemName: "terminal")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(tokens.secondaryText)
                            .frame(width: 22, height: 22)
                            .background(Circle().fill(tokens.subtleSurface))
                    }
                    .buttonStyle(.plain)
                    .help("在 Terminal 中打开此工程")

                    Button {
                        onTogglePinProject(project)
                    } label: {
                        Image(systemName: isPinned ? "pin.fill" : "pin")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(isPinned ? tokens.accent : tokens.tertiaryText)
                            .frame(width: 22, height: 22)
                            .background(
                                Circle().fill(
                                    isPinned
                                        ? tokens.accent.opacity(tokens.isDark ? 0.18 : 0.12)
                                        : tokens.subtleSurface
                                )
                            )
                    }
                    .buttonStyle(.plain)
                    .help(isPinned ? "已固定到侧栏（点击取消固定）" : "固定到左侧常用列表")
                }
                .fixedSize(horizontal: true, vertical: false)
            }

            Text(project.displaySubtitle)
                .font(.system(size: 9.5, design: .monospaced))
                .foregroundStyle(tokens.tertiaryText)
                .lineLimit(1)
                .truncationMode(.middle)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    if let gitMeta {
                        let gitColor = EdgeChromePalette.toneColor(gitMeta.badgeTone, for: tokens)
                        Text(gitMeta.badgeLabel)
                            .font(.system(size: 9, weight: .semibold, design: .monospaced))
                            .foregroundStyle(gitColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(gitColor.opacity(tokens.isDark ? 0.16 : 0.11))
                            )
                    }

                    if let wb = project.workbenchHit {
                        Text("◈ \(wb.relativeLabel)")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(cyanTone)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(cyanTone.opacity(tokens.isDark ? 0.15 : 0.10))
                            )
                    }

                    ForEach(project.agentBadges) { badge in
                        let toneColor = EdgeChromePalette.toneColor(badge.tone, for: tokens)
                        Text(badge.label)
                            .font(.system(size: 9, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(toneColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(toneColor.opacity(tokens.isDark ? 0.16 : 0.11))
                            )
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(tokens.subtleSurface.opacity(isPinned ? 0.88 : 0.64))
        )
    }

    private func projectCompactGridTile(_ project: EdgeLeftDockDiscoveredProject) -> some View {
        let standardized = URL(fileURLWithPath: project.path).standardizedFileURL.path
        let isPinned = pinnedPaths.contains(standardized)
        let gitMeta = resolvedGitMeta(for: project)
        let cyanTone = Color(red: 0.220, green: 0.741, blue: 0.973)

        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Image(systemName: "folder.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(tokens.accent)
                Text(project.name)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(tokens.primaryText)
                    .lineLimit(1)
                Spacer(minLength: 2)
                if project.agentCount > 0 {
                    Text("\(project.agentCount)")
                        .font(.system(size: 9, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(tokens.accent)
                        .padding(.horizontal, 4.5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(tokens.accent.opacity(tokens.isDark ? 0.16 : 0.11)))
                }
            }

            if let gitMeta {
                let gitColor = EdgeChromePalette.toneColor(gitMeta.badgeTone, for: tokens)
                Text(gitMeta.badgeLabel)
                    .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(gitColor)
                    .lineLimit(1)
            } else {
                Text((project.path as NSString).abbreviatingWithTildeInPath)
                    .font(.system(size: 8.5, design: .monospaced))
                    .foregroundStyle(tokens.tertiaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            HStack(spacing: 3) {
                ForEach(Array(project.agentBadges.prefix(2))) { badge in
                    let c = EdgeChromePalette.toneColor(badge.tone, for: tokens)
                    Text(badge.label.components(separatedBy: " · ").first ?? badge.label)
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(c)
                        .padding(.horizontal, 4.5)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(c.opacity(tokens.isDark ? 0.16 : 0.10)))
                        .lineLimit(1)
                }
                if project.agentBadges.count > 2 {
                    Text("+\(project.agentBadges.count - 2)")
                        .font(.system(size: 8.5, weight: .medium))
                        .foregroundStyle(tokens.tertiaryText)
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: 4) {
                Button {
                    onInvokeAction("open_finder", project.openFinderParams)
                } label: {
                    Text("目录")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(tokens.accent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2.5)
                        .background(Capsule().fill(tokens.accent.opacity(tokens.isDark ? 0.16 : 0.10)))
                }
                .buttonStyle(.plain)

                if let wb = project.workbenchHit {
                    Button {
                        onPreviewWorkbench(project, wb)
                    } label: {
                        Text("工作台")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(cyanTone)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2.5)
                            .background(Capsule().fill(cyanTone.opacity(tokens.isDark ? 0.18 : 0.11)))
                    }
                    .buttonStyle(.plain)
                }

                Spacer(minLength: 0)

                Button {
                    onInvokeAction("open_terminal", project.openTerminalParams)
                } label: {
                    Image(systemName: "terminal")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(tokens.secondaryText)
                        .frame(width: 20, height: 20)
                        .background(Circle().fill(tokens.subtleSurface))
                }
                .buttonStyle(.plain)

                Button {
                    onTogglePinProject(project)
                } label: {
                    Image(systemName: isPinned ? "pin.fill" : "pin")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(isPinned ? tokens.accent : tokens.tertiaryText)
                        .frame(width: 20, height: 20)
                        .background(Circle().fill(tokens.subtleSurface))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(8.5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(tokens.subtleSurface.opacity(isPinned ? 0.88 : 0.64))
        )
    }

    // MARK: - Sub-View 2: Online ↔ Local Git Repository Comparison

    @ViewBuilder
    private var gitRepositoriesContent: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 4) {
                ForEach(EdgeGitRepoBridgeState.allCases) { filter in
                    let active = selectedRepoFilter == filter
                    let count = repoSnapshot?.count(for: filter) ?? 0
                    Button {
                        selectedRepoFilter = filter
                    } label: {
                        HStack(spacing: 3) {
                            Text(filter.displayName)
                                .font(.system(size: 10, weight: active ? .semibold : .medium))
                            if repoSnapshot != nil {
                                Text("\(count)")
                                    .font(.system(size: 9, weight: .semibold, design: .rounded))
                                    .monospacedDigit()
                                    .opacity(0.8)
                            }
                        }
                        .foregroundStyle(active ? tokens.activePillText : tokens.secondaryText)
                        .padding(.horizontal, 7.5)
                        .padding(.vertical, 4)
                        .background(
                            Capsule(style: .continuous)
                                .fill(active ? tokens.activePillFill : tokens.subtleSurface)
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("edgedeck.dock.git.filter.\(filter.rawValue)")
                }
                Spacer(minLength: 0)
            }

            if let note = repoSnapshot?.statusNote, !note.isEmpty {
                Text(note)
                    .font(.system(size: 10))
                    .foregroundStyle(tokens.tertiaryText)
                    .padding(.horizontal, 4)
            }

            if isLoadingRepos && repoSnapshot == nil {
                loadingCard(text: "正在只读对照 GitHub 线上仓库与本机克隆目录…")
            } else if let snap = repoSnapshot {
                let items = snap.filtered(by: selectedRepoFilter, query: searchQuery)
                if items.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("当前筛选下暂无匹配的 Git 仓库")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(tokens.primaryText)
                        Text("可切换上方「全部 / 已桥接 / 仅线上 / 仅本地」胶囊查看。")
                            .font(.system(size: 10.5))
                            .foregroundStyle(tokens.secondaryText)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(tokens.subtleSurface))
                } else if preferences.projectsLayoutMode == .grid {
                    LazyVGrid(columns: Self.twoColumnGrid, spacing: 7) {
                        ForEach(items) { repo in
                            gitRepoCard(repo, compact: true)
                        }
                    }
                } else {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(items) { repo in
                            gitRepoCard(repo, compact: false)
                        }
                    }
                }
            }
        }
    }

    private func gitRepoCard(_ repo: EdgeGitComparedRepository, compact: Bool) -> some View {
        let stateColor = EdgeChromePalette.toneColor(repo.state.badgeTone, for: tokens)

        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Text(repo.displayName)
                    .font(.system(size: compact ? 11 : 11.5, weight: .semibold))
                    .foregroundStyle(tokens.primaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer(minLength: 3)

                Text(repo.state.displayName)
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(stateColor)
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 1.5)
                    .background(
                        Capsule(style: .continuous)
                            .fill(stateColor.opacity(tokens.isDark ? 0.16 : 0.11))
                    )
            }

            if !compact, let localPath = repo.primaryLocalPath {
                Text((localPath as NSString).abbreviatingWithTildeInPath)
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(tokens.tertiaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
            } else if !compact, let desc = repo.descriptionText {
                Text(desc)
                    .font(.system(size: 10))
                    .foregroundStyle(tokens.secondaryText)
                    .lineLimit(1)
            }

            HStack(spacing: 5) {
                if let branch = repo.localBranch {
                    let branchClean = repo.uncommittedCount == 0
                    let branchTone = EdgeChromePalette.toneColor(branchClean ? "ok" : "warn", for: tokens)
                    Text(branchClean ? "⎇ \(branch) · ✓" : "⎇ \(branch) · ●\(repo.uncommittedCount)")
                        .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(branchTone)
                        .lineLimit(1)
                } else if let priv = repo.isPrivate {
                    Text(priv ? "Private" : "Public")
                        .font(.system(size: 8.5, weight: .medium))
                        .foregroundStyle(tokens.tertiaryText)
                }

                Spacer(minLength: 4)

                if let webURLStr = repo.webURL, let webURL = URL(string: webURLStr) {
                    Button {
                        NSWorkspace.shared.open(webURL)
                    } label: {
                        Text("GitHub")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(tokens.accent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(tokens.accent.opacity(tokens.isDark ? 0.15 : 0.10)))
                    }
                    .buttonStyle(.plain)
                }

                if let localPath = repo.primaryLocalPath {
                    Button {
                        NSWorkspace.shared.open(URL(fileURLWithPath: localPath))
                    } label: {
                        Text("目录")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(tokens.primaryText)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(tokens.subtleSurface))
                    }
                    .buttonStyle(.plain)

                    if !compact {
                        Button {
                            openTerminal(at: localPath)
                        } label: {
                            Image(systemName: "terminal")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(tokens.secondaryText)
                                .frame(width: 20, height: 20)
                                .background(Circle().fill(tokens.subtleSurface))
                        }
                        .buttonStyle(.plain)
                        .help("在终端打开此仓库")
                    }
                } else if let cloneURL = repo.cloneURL {
                    Button {
                        let cmd = "git clone \(cloneURL)"
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(cmd, forType: .string)
                        onStatusNotice("已复制克隆命令：\(cmd)")
                    } label: {
                        Text("复制 Clone")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(tokens.accent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(tokens.subtleSurface))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 9.5)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(tokens.subtleSurface.opacity(0.68))
        )
    }

    // MARK: - Sub-View 3: Read-Only Identity, Directory Mappings & SSH Public Keys

    @ViewBuilder
    private var identityAndKeysContent: some View {
        if isLoadingIdentity && identitySnapshot == nil {
            loadingCard(text: "正在只读核验 GitHub 登录态、Git 身份映射与 SSH 公钥指纹…")
        } else if let snap = identitySnapshot {
            VStack(alignment: .leading, spacing: 8) {
                // 1. GitHub CLI Accounts
                identityCardContainer(title: "GitHub CLI 登录态", symbol: "person.badge.shield.checkmark") {
                    if snap.ghAccounts.isEmpty {
                        Text(snap.ghStatusNote ?? "尚未登录 GitHub CLI")
                            .font(.system(size: 10.5))
                            .foregroundStyle(tokens.tertiaryText)
                    } else {
                        ForEach(snap.ghAccounts) { acct in
                            let okColor = EdgeChromePalette.toneColor(acct.active ? "ok" : "neutral", for: tokens)
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(okColor)
                                    .frame(width: 6, height: 6)
                                Text(acct.account)
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(tokens.primaryText)
                                Text("· \(acct.host)")
                                    .font(.system(size: 10))
                                    .foregroundStyle(tokens.tertiaryText)
                                Spacer()
                                Text(acct.gitProtocol.uppercased())
                                    .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                                    .foregroundStyle(tokens.accent)
                                    .padding(.horizontal, 5.5)
                                    .padding(.vertical, 1.5)
                                    .background(Capsule().fill(tokens.accent.opacity(tokens.isDark ? 0.15 : 0.10)))
                                if acct.active {
                                    Text("Active")
                                        .font(.system(size: 8.5, weight: .semibold))
                                        .foregroundStyle(okColor)
                                        .padding(.horizontal, 5.5)
                                        .padding(.vertical, 1.5)
                                        .background(Capsule().fill(okColor.opacity(tokens.isDark ? 0.16 : 0.10)))
                                }
                            }
                        }
                    }
                }

                // 2. Git Global Identity & Conditional Directory Mappings
                identityCardContainer(title: "Git 作者身份与多目录映射", symbol: "person.text.rectangle") {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text("全局默认")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(tokens.tertiaryText)
                            Spacer()
                            Text("\(snap.globalUserName ?? "未设置") · \(snap.globalUserEmail ?? "—")")
                                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                .foregroundStyle(tokens.primaryText)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }

                        if !snap.conditionalMappings.isEmpty {
                            Divider().overlay(tokens.hairline)
                            Text("目录级条件身份（includeIf）")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(tokens.secondaryText)
                                .padding(.top, 2)

                            ForEach(snap.conditionalMappings) { mapping in
                                VStack(alignment: .leading, spacing: 1.5) {
                                    HStack(spacing: 5) {
                                        Text(mapping.gitDirPattern)
                                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                            .foregroundStyle(tokens.accent)
                                            .lineLimit(1)
                                        Spacer()
                                        Text(mapping.includedConfigPath)
                                            .font(.system(size: 9, design: .monospaced))
                                            .foregroundStyle(tokens.tertiaryText)
                                            .lineLimit(1)
                                    }
                                    if mapping.resolvedName != nil || mapping.resolvedEmail != nil {
                                        Text("→ \(mapping.resolvedName ?? "—") (\(mapping.resolvedEmail ?? "—"))")
                                            .font(.system(size: 9.5, design: .monospaced))
                                            .foregroundStyle(tokens.secondaryText)
                                            .lineLimit(1)
                                    }
                                }
                                .padding(.vertical, 2)
                            }
                        }
                    }
                }

                // 3. SSH Public Keys (*.pub ONLY) & Host Aliases
                identityCardContainer(title: "SSH 公钥指纹（零私钥只读）", symbol: "key.fill") {
                    if snap.sshPublicKeys.isEmpty {
                        Text("~/.ssh 下暂未发现 *.pub 公钥文件")
                            .font(.system(size: 10.5))
                            .foregroundStyle(tokens.tertiaryText)
                    } else {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(snap.sshPublicKeys) { key in
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 5) {
                                        Text(key.filename)
                                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                            .foregroundStyle(tokens.primaryText)
                                        Text(key.algorithm)
                                            .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                                            .foregroundStyle(tokens.accent)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(Capsule().fill(tokens.accent.opacity(tokens.isDark ? 0.15 : 0.10)))
                                        Spacer()
                                        Button {
                                            NSPasteboard.general.clearContents()
                                            NSPasteboard.general.setString(key.fingerprintSHA256, forType: .string)
                                            onStatusNotice("已复制公钥指纹：\(key.filename)")
                                        } label: {
                                            Text("复制指纹")
                                                .font(.system(size: 8.5, weight: .semibold))
                                                .foregroundStyle(tokens.secondaryText)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    Text(key.fingerprintSHA256)
                                        .font(.system(size: 9, design: .monospaced))
                                        .foregroundStyle(tokens.secondaryText)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    if key.comment != "—" {
                                        Text("注释：\(key.comment)")
                                            .font(.system(size: 9))
                                            .foregroundStyle(tokens.tertiaryText)
                                            .lineLimit(1)
                                    }
                                }
                                .padding(.vertical, 2)
                            }
                        }
                    }

                    if !snap.sshHostAliases.isEmpty {
                        Divider().overlay(tokens.hairline).padding(.vertical, 2)
                        Text("~/.ssh/config Host 别名映射")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(tokens.secondaryText)
                        ForEach(snap.sshHostAliases) { alias in
                            HStack(spacing: 5) {
                                Text(alias.hostAlias)
                                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(tokens.accent)
                                Text("→ \(alias.hostName ?? "—")")
                                    .font(.system(size: 9.5, design: .monospaced))
                                    .foregroundStyle(tokens.secondaryText)
                                    .lineLimit(1)
                                Spacer()
                                if let keyName = alias.identityKeyName {
                                    Text(keyName)
                                        .font(.system(size: 9, design: .monospaced))
                                        .foregroundStyle(tokens.tertiaryText)
                                        .lineLimit(1)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func identityCardContainer<Content: View>(
        title: String,
        symbol: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(tokens.accent)
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(tokens.primaryText)
                Spacer()
            }
            content()
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(tokens.subtleSurface.opacity(0.68))
        )
    }

    // MARK: - Async Loaders & Terminal Helper

    private func refreshPorcelainGitStatusesAsync(force: Bool = false) {
        let paths = parsedProjects.map(\.path)
        guard !paths.isEmpty else { return }
        let existingKeys = Set(liveGitCache.keys)
        let targets = force ? paths : paths.filter { !existingKeys.contains($0) }
        guard !targets.isEmpty else { return }

        Task.detached(priority: .utility) {
            var updates: [String: EdgeProjectGitMetadata] = [:]
            for p in targets.prefix(36) {
                let url = URL(fileURLWithPath: p)
                if let meta = EdgeGitWorkspaceInspector.inspectGitRepository(
                    at: url,
                    includePorcelainStatus: true
                ) {
                    updates[p] = meta
                }
            }
            guard !updates.isEmpty else { return }
            let resolvedUpdates = updates
            await MainActor.run {
                for (k, v) in resolvedUpdates {
                    liveGitCache[k] = v
                }
            }
        }
    }

    private func reloadRepoComparison() {
        guard !isLoadingRepos else { return }
        isLoadingRepos = true
        let seedPaths = parsedProjects.map(\.path)
        let extraDirs = preferences.workbenchScanDirectories
        Task.detached(priority: .userInitiated) {
            let snap = EdgeGitWorkspaceInspector.buildRepoComparisonSnapshot(
                knownProjectPaths: seedPaths,
                extraScanDirs: extraDirs
            )
            await MainActor.run {
                repoSnapshot = snap
                isLoadingRepos = false
            }
        }
    }

    private func reloadIdentityAndKeys() {
        guard !isLoadingIdentity else { return }
        isLoadingIdentity = true
        Task.detached(priority: .userInitiated) {
            let snap = EdgeGitWorkspaceInspector.inspectIdentityAndKeys()
            await MainActor.run {
                identitySnapshot = snap
                isLoadingIdentity = false
            }
        }
    }

    private func openTerminal(at path: String) {
        let terminalURL = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        let folderURL = URL(fileURLWithPath: path)
        if FileManager.default.fileExists(atPath: terminalURL.path) {
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = true
            NSWorkspace.shared.open([folderURL], withApplicationAt: terminalURL, configuration: cfg)
        } else {
            NSWorkspace.shared.open(folderURL)
        }
    }

    // MARK: - Banners & Empty States

    private var untrustedBanner: some View {
        let warn = EdgeChromePalette.toneColor("warn", for: tokens)
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Circle().fill(warn).frame(width: 6, height: 6)
                Text("「工程发现」扩展待确认信任")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(tokens.primaryText)
            }
            Text("只读扫描本机 Codex / Claude / Antigravity / OpenCode / Kimi 会话与安全工程目录（零 TCC）。")
                .font(.system(size: 10.5))
                .foregroundStyle(tokens.secondaryText)
            Button("信任并启用工程发现") {
                onTrustExtension()
            }
            .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(warn.opacity(tokens.isDark ? 0.13 : 0.08))
        )
    }

    private func loadingCard(text: String) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(text)
                .font(.system(size: 11))
                .foregroundStyle(tokens.secondaryText)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(tokens.subtleSurface))
    }

    private var emptyCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(searchQuery.isEmpty ? "暂未发现本地工程" : "没有匹配的工程")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tokens.primaryText)
            Text(
                searchQuery.isEmpty
                    ? "点击右上角刷新重新扫描，或在扩展工作台中补充 extraScanDirs。"
                    : "尝试清空搜索词或换用智能体/分支名称筛选。"
            )
            .font(.system(size: 11))
            .foregroundStyle(tokens.secondaryText)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(tokens.subtleSurface))
    }

    private var missingExtensionCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("尚未安装「工程发现」扩展")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tokens.primaryText)
            Text("可前往顶栏「插件市场」一键下载官方零权限「工程发现」扩展，或直接切换上方「Git 仓库 / 账号与密钥」免扩展查看。")
                .font(.system(size: 11))
                .foregroundStyle(tokens.secondaryText)
            Button("打开插件市场") {
                onOpenOverview()
            }
            .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(tokens.subtleSurface))
    }
}
