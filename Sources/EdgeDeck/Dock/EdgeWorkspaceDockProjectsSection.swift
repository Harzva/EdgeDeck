import AppKit
import EdgeDeckCore
import SwiftUI

// MARK: - Left Dock Project Discovery Parsed Model

public struct EdgeLeftDockDiscoveredProject: Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let path: String
    public let displaySubtitle: String
    public let agentBadges: [EdgeExtensionCardRowBadge]
    public let openFinderParams: [String: String]
    public let openTerminalParams: [String: String]

    public init(
        id: String,
        name: String,
        path: String,
        displaySubtitle: String,
        agentBadges: [EdgeExtensionCardRowBadge],
        openFinderParams: [String: String],
        openTerminalParams: [String: String]
    ) {
        self.id = id
        self.name = name
        self.path = path
        self.displaySubtitle = displaySubtitle
        self.agentBadges = agentBadges
        self.openFinderParams = openFinderParams
        self.openTerminalParams = openTerminalParams
    }
}

public enum EdgeLeftDockProjectsParser {
    public static func parse(snapshot: EdgeExtensionCardSnapshot?) -> [EdgeLeftDockDiscoveredProject] {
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

            return EdgeLeftDockDiscoveredProject(
                id: row.id,
                name: row.label,
                path: path,
                displaySubtitle: row.detail ?? path,
                agentBadges: row.badges ?? [],
                openFinderParams: finderParams,
                openTerminalParams: terminalParams
            )
        }
    }
}

// MARK: - Left Dock Project Discovery View

internal struct EdgeWorkspaceDockProjectsSection: View {
    public static let extensionID = "project-discovery"

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    @ObservedObject var extensionManager: EdgeExtensionManager
    @ObservedObject var pinnedStore: EdgePinnedDockStore
    let side: EdgeDockSide
    let searchQuery: String
    let onInvokeAction: @MainActor (String, [String: String]) -> Void
    let onRefresh: @MainActor () -> Void
    let onOpenOverview: @MainActor () -> Void
    let onTogglePinProject: @MainActor (EdgeLeftDockDiscoveredProject) -> Void
    let onTrustExtension: @MainActor () -> Void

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

    private var filteredProjects: [EdgeLeftDockDiscoveredProject] {
        let all = EdgeLeftDockProjectsParser.parse(snapshot: extensionItem?.cardSnapshot)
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
                headerRow(projectCount: filteredProjects.count)

                if let ext = extensionItem {
                    if !ext.isTrusted {
                        untrustedBanner
                    } else if ext.isRefreshingCard && filteredProjects.isEmpty {
                        loadingCard
                    } else if filteredProjects.isEmpty {
                        emptyCard
                    } else {
                        LazyVStack(alignment: .leading, spacing: 6) {
                            ForEach(filteredProjects) { project in
                                projectCard(project)
                            }
                        }
                    }
                } else {
                    missingExtensionCard
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 2)
            .padding(.bottom, 22)
        }
        .scrollIndicators(.hidden)
        .edgeScrollBottomFade(height: 18)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("edgedeck.dock.projects.section")
    }

    private func headerRow(projectCount: Int) -> some View {
        let isBusy = extensionItem?.isRefreshingCard == true || extensionItem?.isRunningAction == true
        return HStack(spacing: 6) {
            Image(systemName: "folder.badge.gearshape")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(tokens.accent)

            Text("本机工程与所用智能体")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(tokens.secondaryText)

            if projectCount > 0 {
                Text(verbatim: "\(projectCount)")
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .foregroundStyle(tokens.tertiaryText)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Capsule(style: .continuous).fill(tokens.subtleSurface))
            }

            Spacer(minLength: 4)

            Button {
                onRefresh()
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
            .help("重新扫描 Codex / Claude / Antigravity / OpenCode / Kimi 工程")
            .accessibilityIdentifier("edgedeck.dock.projects.refresh")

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
        .padding(.horizontal, 2)
    }

    private func projectCard(_ project: EdgeLeftDockDiscoveredProject) -> some View {
        let standardized = URL(fileURLWithPath: project.path).standardizedFileURL.path
        let isPinned = pinnedPaths.contains(standardized)

        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Button {
                    onInvokeAction("open_finder", project.openFinderParams)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "folder.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(tokens.accent)

                        Text(project.name)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(tokens.primaryText)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("点击在访达中打开：\(project.path)")

                HStack(spacing: 3) {
                    Button {
                        onInvokeAction("open_finder", project.openFinderParams)
                    } label: {
                        Text("打开")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(tokens.accent)
                            .padding(.horizontal, 7)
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

            if !project.agentBadges.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(project.agentBadges) { badge in
                            let toneColor = EdgeChromePalette.toneColor(badge.tone, for: tokens)
                            Text(badge.label)
                                .font(.system(size: 9.5, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(toneColor)
                                .padding(.horizontal, 6.5)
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
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(tokens.subtleSurface.opacity(isPinned ? 0.85 : 0.62))
        )
    }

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

    private var loadingCard: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text("正在扫描常用工程与使用的智能体…")
                .font(.system(size: 11.5))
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
                    : "尝试清空搜索词或换用智能体名称筛选。"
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
            Text("可前往顶栏「插件市场」一键下载官方零权限「工程发现」扩展。")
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
