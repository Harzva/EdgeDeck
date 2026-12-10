import AppKit
import EdgeDeckCore
import SwiftUI

// MARK: - Flat Group Header (Non-Collapsible)

internal struct EdgePinnedGroupHeader: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    let group: EdgePinnedGroup
    let count: Int
    var titleOverride: String? = nil
    var symbolOverride: String? = nil
    var multiHomeDiscoveryEnabled: Binding<Bool>? = nil
    var adaptiveQuotaAutoExpandEnabled: Binding<Bool>? = nil
    var allAccountQuotasExpanded: Bool = false
    var onToggleAllAccountQuotas: (@MainActor () -> Void)? = nil

    var body: some View {
        let tokens = EdgeChromePalette.tokens(for: appearanceMode, activeSkin: activeSkin, colorScheme: colorScheme)
        let displayTitle = titleOverride ?? group.displayName
        let displaySymbol = symbolOverride ?? group.symbolName
        let isHighlightedGroup = (group == .aiAgents || group == .mediaMaterials || symbolOverride == "folder.fill")

        HStack(spacing: 4) {
            Image(systemName: displaySymbol)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(isHighlightedGroup ? tokens.accent : tokens.tertiaryText)

            Text(displayTitle)
                .font(.system(size: 11, weight: .semibold))
                .tracking(-0.1)
                .foregroundStyle(tokens.secondaryText)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .layoutPriority(2)

            Text(verbatim: "\(count)")
                .font(.system(size: 10, weight: .medium).monospacedDigit())
                .foregroundStyle(tokens.tertiaryText)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(
                    Capsule(style: .continuous)
                        .fill(tokens.subtleSurface)
                )

            Rectangle()
                .fill(tokens.hairline)
                .frame(minWidth: 2, maxWidth: .infinity, maxHeight: 0.75)

            if group == .aiAgents, let adaptiveBinding = adaptiveQuotaAutoExpandEnabled {
                let isAdaptiveOn = adaptiveBinding.wrappedValue
                Button {
                    withAnimation(.easeOut(duration: 0.16)) {
                        adaptiveBinding.wrappedValue.toggle()
                    }
                } label: {
                    Image(systemName: isAdaptiveOn ? "sparkles" : "hand.tap")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(isAdaptiveOn ? tokens.accent : tokens.tertiaryText)
                        .frame(width: 20, height: 18)
                        .background(
                            Capsule(style: .continuous)
                                .fill(isAdaptiveOn ? tokens.accent.opacity(tokens.isDark ? 0.16 : 0.11) : tokens.subtleSurface)
                        )
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(isAdaptiveOn
                    ? "智能自适应展开：已开启（自动展开最多 2 个主力/运行中账号，手动固定后自动退让）· 点击切为纯手动模式"
                    : "纯手动模式：仅展开你手动点亮 📌 固定或点击的账号 · 点击开启智能自适应展开")
                .accessibilityLabel(isAdaptiveOn ? "切换为纯手动展开额度" : "开启智能自适应展开额度")
                .accessibilityIdentifier("edgedeck.dock.toggle.adaptiveQuotaAutoExpand")
            }

            if group == .aiAgents, let onToggleAllAccountQuotas {
                let isAllExpanded = allAccountQuotasExpanded
                Button {
                    onToggleAllAccountQuotas()
                } label: {
                    HStack(spacing: 2.5) {
                        Image(systemName: isAllExpanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 8, weight: .bold))
                        Text(isAllExpanded ? "收起额度" : "展开额度")
                            .font(.system(size: 9, weight: .semibold))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .foregroundStyle(isAllExpanded ? tokens.accent : tokens.secondaryText)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        Capsule(style: .continuous)
                            .fill(isAllExpanded ? tokens.accent.opacity(tokens.isDark ? 0.16 : 0.11) : tokens.subtleSurface)
                    )
                }
                .buttonStyle(.plain)
                .help(isAllExpanded ? "一键收起全部账号的额度明细" : "一键展开全部账号的额度明细")
                .accessibilityLabel(isAllExpanded ? "收起全部账号额度" : "展开全部账号额度")
                .accessibilityIdentifier("edgedeck.dock.toggle.allAccountQuotas")
            }

            if group == .aiAgents, let multiHomeBinding = multiHomeDiscoveryEnabled {
                let isOn = multiHomeBinding.wrappedValue
                Button {
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.92)) {
                        multiHomeBinding.wrappedValue.toggle()
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: isOn ? "person.2.fill" : "person.2")
                            .font(.system(size: 8.5, weight: .semibold))
                        Text(isOn ? "多开发现" : "单实例")
                            .font(.system(size: 9, weight: .semibold))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .foregroundStyle(isOn ? tokens.accent : tokens.tertiaryText)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        Capsule(style: .continuous)
                            .fill(isOn ? tokens.accent.opacity(tokens.isDark ? 0.16 : 0.11) : tokens.subtleSurface)
                    )
                }
                .buttonStyle(.plain)
                .help(isOn ? "已开启智能体多开发现（原地融合多账号 CLI/APP），点击切换为普通单层列表" : "点击开启智能体多开发现（自动识别 Google / Codex / Claude / Kimi / OpenCode 多账号）")
                .accessibilityIdentifier("edgedeck.dock.toggle.multiHomeDiscovery")
            }
        }
        .padding(.horizontal, 6)
        .padding(.top, 4)
        .padding(.bottom, 2)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(displayTitle)，共 \(count) 项")
    }
}

// MARK: - Handoff Provenance Formatting

private enum EdgePinnedHandoffFormatter {
    static func inlineSummary(for handoff: EdgePinnedHandoffMetadata) -> String {
        let agent = handoff.sourceAgent.trimmingCharacters(in: .whitespacesAndNewlines)
        let project = handoff.projectName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !project.isEmpty {
            return "来自 \(agent) · \(project)"
        }
        return "来自 \(agent)"
    }

    static func tooltipDetails(for handoff: EdgePinnedHandoffMetadata) -> String {
        var lines: [String] = []
        let agent = handoff.sourceAgent.trimmingCharacters(in: .whitespacesAndNewlines)
        lines.append("来源 Agent：\(agent)")
        if let sessionID = handoff.sessionID?.trimmingCharacters(in: .whitespacesAndNewlines),
           !sessionID.isEmpty {
            lines.append("会话 ID：\(sessionID)")
        }
        let projectName = handoff.projectName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let projectPath = handoff.projectPath?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !projectName.isEmpty && !projectPath.isEmpty {
            let shortPath = (projectPath as NSString).abbreviatingWithTildeInPath
            lines.append("所属工程：\(projectName)（\(shortPath)）")
        } else if !projectName.isEmpty {
            lines.append("所属工程：\(projectName)")
        } else if !projectPath.isEmpty {
            let shortPath = (projectPath as NSString).abbreviatingWithTildeInPath
            lines.append("所属工程：\(shortPath)")
        }
        lines.append("交接时间：\(formatTimestamp(handoff.handedOffAt))")
        if let note = handoff.summaryNote?.trimmingCharacters(in: .whitespacesAndNewlines),
           !note.isEmpty {
            lines.append("备注：\(note)")
        }
        return lines.joined(separator: "\n")
    }

    private static func formatTimestamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }
}

// MARK: - Media Material Platform Styling & Live Download Pill

private enum EdgeMediaPlatformStyling {
    static func accentColor(for platform: EdgeMediaMaterialPlatform, tokens: EdgeSkinTokens) -> Color {
        let isDark = tokens.isDark
        switch platform {
        case .bilibili:
            return isDark
                ? Color(red: 0.984, green: 0.447, blue: 0.600)
                : Color(red: 0.855, green: 0.235, blue: 0.435)
        case .wechatChannels, .wechatArticle:
            return isDark
                ? Color(red: 0.204, green: 0.827, blue: 0.506)
                : Color(red: 0.027, green: 0.620, blue: 0.310)
        case .youtube:
            return isDark
                ? Color(red: 0.973, green: 0.443, blue: 0.443)
                : Color(red: 0.820, green: 0.145, blue: 0.145)
        case .xiaohongshu:
            return isDark
                ? Color(red: 0.980, green: 0.380, blue: 0.430)
                : Color(red: 0.840, green: 0.160, blue: 0.240)
        case .douyin:
            return tokens.accent
        }
    }
}

private struct EdgeMediaDownloadingPill: View {
    let label: String
    let fullProgressText: String
    let accent: Color
    let isDark: Bool
    let onCancel: () -> Void

    @State private var isHovered = false
    @State private var isPulsing = false

    var body: some View {
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        Button(action: onCancel) {
            HStack(spacing: 4) {
                if isHovered {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 9.5, weight: .semibold))
                } else {
                    Circle()
                        .fill(accent)
                        .frame(width: 5.5, height: 5.5)
                        .opacity(isPulsing ? 0.35 : 1.0)
                }

                Text(isHovered ? "取消" : label)
                    .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .foregroundStyle(accent)
            .padding(.horizontal, 7)
            .frame(height: 22)
            .background(
                Capsule(style: .continuous)
                    .fill(accent.opacity(isDark ? 0.22 : 0.14))
            )
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 0.75).repeatForever(autoreverses: true)) {
                isPulsing = true
            }
        }
        .help("\(fullProgressText)（点击取消下载）")
    }
}

// MARK: - Pinned Item Row

internal struct EdgePinnedItemRow: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    @ObservedObject private var mediaDownloader = EdgeMediaDownloader.shared

    let item: EdgePinnedItem
    let isAvailable: Bool
    let isActive: Bool
    let isRunning: Bool
    var isHighlighted: Bool = false
    let isGroupedView: Bool
    let openWebExternally: Bool
    var sessionBadge: EdgeExtensionAppBadge? = nil
    var serviceHealth: EdgeLocalServiceHealthStatus? = nil
    let onPrimaryAction: () -> Void
    let onQuickCopy: () -> Void
    var onRevealInFinder: (() -> Void)? = nil
    let onInlinePreview: (() -> Void)?
    let onPopout: (() -> Void)?
    var onLaunchService: (() -> Void)? = nil
    var onDownloadMedia: (() -> Void)? = nil
    var onCancelMediaDownload: (() -> Void)? = nil
    var onOpenDownloadedMedia: ((String) -> Void)? = nil
    var onRecordMedia: (() -> Void)? = nil
    var liveWeChatWindows: [EdgeRecordableWindow] = []
    var onRefreshWeChatWindows: (() -> Void)? = nil
    var onRecordSpecificWindow: ((EdgeRecordableWindow) -> Void)? = nil

    @State private var showWeChatWindows = false
    @State private var isHovered = false
    @State private var showCopiedFeedback = false
    @State private var copyFeedbackNonce = 0
    @State private var folderSnapshot: EdgeFolderCoverSnapshot?
    @State private var folderSnapshotTarget: String?

    private var folderCoverTaskID: String {
        guard item.kind == .folderLink else { return "" }
        return "\(item.id.uuidString)|\(item.target)|\(isAvailable)"
    }

    private var isMissingFile: Bool {
        !isAvailable && item.kind != .webURL && item.kind != .textSnippet
    }

    private var badgeText: String {
        if isMissingFile {
            return "缺失"
        }
        switch item.kind {
        case .webURL: return openWebExternally ? "Web ↗" : "Web"
        case .localHTML: return openWebExternally ? "HTML ↗" : "HTML"
        case .application: return "应用"
        case .cliAgent: return "CLI"
        case .fileLink: return "软链"
        case .folderLink: return "目录"
        case .textSnippet: return "文本"
        }
    }

    private func rowTooltip(folderSnapshot: EdgeFolderCoverSnapshot?) -> String {
        let base: String = {
            switch item.kind {
            case .webURL, .localHTML:
                return openWebExternally
                    ? "点击在系统默认浏览器打开（右键或点击预览图标可侧边内置预览）"
                    : "点击在侧边内置预览（右键可在外部浏览器打开）"
            case .application:
                if let count = sessionBadge?.activeSessions, count > 0 {
                    return "正在运行（\(count) 个活跃会话）· 点击切换至 \(item.title)"
                }
                return isRunning
                    ? "正在运行 · 点击切换至 \(item.title)"
                    : "点击启动或切换至 \(item.title)"
            case .cliAgent:
                if let count = sessionBadge?.activeSessions, count > 0 {
                    return "\(count) 个活跃会话 · 点击在 Terminal 中启动 \(item.title)"
                }
                return "点击在 Terminal 中启动 \(item.title)"
            case .folderLink:
                let summary = folderSnapshot?.digest.summaryLabel.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !summary.isEmpty {
                    return "\(summary)\n点击打开文件夹 · ⌥+点击打开所在目录"
                }
                return "点击打开文件夹 · ⌥+点击打开所在目录"
            case .fileLink:
                return "点击通过受管软链打开 \(item.title) · ⌥+点击打开所在目录"
            case .textSnippet:
                return "点击一键复制常用文本（自动累计频率）"
            }
        }()

        let platformPrefixed: String = {
            if let platform = item.mediaPlatform {
                return "\(platform.displayName) · \(base)"
            }
            return base
        }()

        if let handoff = item.handoff {
            return "\(platformPrefixed)\n\n\(EdgePinnedHandoffFormatter.tooltipDetails(for: handoff))"
        }
        return platformPrefixed
    }

    private var copyTooltip: String {
        switch item.kind {
        case .webURL: return "快捷复制网址（累计使用频率）"
        case .textSnippet: return "快捷复制文本内容（累计使用频率）"
        case .localHTML, .application, .cliAgent, .fileLink, .folderLink:
            return "快捷复制路径（累计使用频率）"
        }
    }

    var body: some View {
        VStack(spacing: 2) {
            rowContent
            if item.mediaPlatform?.prefersWindowRecording == true, showWeChatWindows {
                weChatWindowsSubList
            }
        }
        .task(id: folderCoverTaskID) {
            guard item.kind == .folderLink else { return }
            let target = item.target
            let loaded = await EdgeFolderCoverStore.shared.loadCover(for: target)
            if !Task.isCancelled {
                folderSnapshotTarget = target
                folderSnapshot = loaded
            }
        }
    }

    @ViewBuilder
    private var weChatWindowsSubList: some View {
        let tokens = EdgeChromePalette.tokens(for: appearanceMode, activeSkin: activeSkin, colorScheme: colorScheme)
        let tint = tokens.isDark
            ? Color(red: 0.980, green: 0.443, blue: 0.443)
            : Color(red: 0.840, green: 0.160, blue: 0.200)
        VStack(alignment: .leading, spacing: 3) {
            if liveWeChatWindows.isEmpty {
                Text("当前没有打开的微信独立窗口（视频号 / 公众号 / 独立聊天窗）")
                    .font(.system(size: 10))
                    .foregroundStyle(tokens.secondaryText)
                    .padding(.vertical, 2)
            }
            ForEach(liveWeChatWindows) { win in
                HStack(spacing: 6) {
                    Image(systemName: "arrow.turn.down.right")
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(tokens.secondaryText)
                    RoundedRectangle(cornerRadius: 1, style: .continuous)
                        .fill(tint.opacity(0.55))
                        .frame(width: 2, height: 16)
                    Text(win.displayTitle)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(tokens.primaryText)
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    Text(win.formattedDimensions)
                        .font(.system(size: 9.5))
                        .foregroundStyle(tokens.secondaryText)
                        .lineLimit(1)
                    Button {
                        onRecordSpecificWindow?(win)
                    } label: {
                        Text("录制")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(tint)
                            .padding(.horizontal, 8)
                            .frame(height: 20)
                            .background(Capsule(style: .continuous).fill(tint.opacity(tokens.isDark ? 0.18 : 0.11)))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("录制窗口 \(win.displayTitle)")
                }
            }
            HStack(spacing: 10) {
                Button("刷新窗口") { onRefreshWeChatWindows?() }
                Button("自由框选录屏") { onRecordMedia?() }
                Spacer(minLength: 0)
            }
            .buttonStyle(.plain)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(tokens.accent)
            .padding(.top, 2)
        }
        .padding(.leading, 30)
        .padding(.trailing, 10)
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var rowContent: some View {
        let tokens = EdgeChromePalette.tokens(for: appearanceMode, activeSkin: activeSkin, colorScheme: colorScheme)
        let isDark = tokens.isDark
        let errorColor = EdgeChromePalette.toneColor("error", for: tokens)
        let emerald = EdgeLiveRunningDot.emeraldColor(isDark: isDark)
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let effectiveFolderSnapshot: EdgeFolderCoverSnapshot? = item.kind == .folderLink
            ? (folderSnapshotTarget == item.target
                ? folderSnapshot
                : EdgeFolderCoverStore.shared.cachedSnapshot(for: item.target))
            : nil

        HStack(spacing: 8) {
            HStack(spacing: 9) {
                if item.kind == .folderLink {
                    EdgeFolderRowMiniCoverView(
                        snapshot: effectiveFolderSnapshot,
                        isAvailable: isAvailable,
                        tokens: tokens,
                        size: 32,
                        usesManagedSymlink: item.kind.usesManagedSymlink
                    )
                } else {
                    EdgePinnedItemBadgeIcon(
                        item: item,
                        isAvailable: isAvailable,
                        isRunning: isRunning,
                        sessionBadge: sessionBadge,
                        serviceHealth: serviceHealth,
                        size: 32
                    )
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(item.title)
                            .font(.system(size: 12.5, weight: .semibold))
                            .tracking(-0.15)
                            .foregroundStyle(tokens.primaryText)
                            .lineLimit(1)

                        if isHighlighted {
                            Text("新固定")
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 5.5)
                                .padding(.vertical, 2)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(emerald)
                                )
                                .fixedSize(horizontal: true, vertical: false)
                                .transition(
                                    reduceMotion
                                        ? .opacity
                                        : .scale(scale: 0.85).combined(with: .opacity)
                                )
                                .accessibilityIdentifier("edgedeck.dock.badge.newlyPinned")
                        }
                    }

                    subtitleView(
                        tokens: tokens,
                        errorColor: errorColor,
                        emerald: emerald,
                        folderSnapshot: effectiveFolderSnapshot
                    )

                    if let handoff = item.handoff {
                        handoffAttributionBadge(handoff: handoff, tokens: tokens)
                    }
                }

                Spacer(minLength: 2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .overlay {
                EdgeUniversalDragSurface(
                    accentColor: NSColor(tokens.accent),
                    tooltipText: rowTooltip(folderSnapshot: effectiveFolderSnapshot),
                    resolvePayload: { optionPressed in
                        EdgeUniversalDragPayload.forPinnedItems([item], optionKeyPressed: optionPressed)
                    },
                    onTap: { modifiers in
                        handlePrimaryTap(modifiers: modifiers)
                    }
                )
            }

            HStack(spacing: 4) {
                if item.kind == .webURL,
                   let onLaunchService,
                   serviceHealth == .offline || (isHovered && item.launchCommand != nil) {
                    let hasCommand = (item.launchCommand?.isEmpty == false)
                    let launchTint = hasCommand ? emerald : tokens.accent
                    Button(action: onLaunchService) {
                        Image(systemName: serviceHealth == .launching ? "hourglass" : "play.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(launchTint)
                            .frame(width: 24, height: 24)
                            .background(
                                Circle()
                                    .fill(launchTint.opacity(isDark ? 0.18 : 0.12))
                            )
                    }
                    .buttonStyle(.plain)
                    .help(hasCommand ? "后台拉起服务：\(item.launchCommand!)" : "配置后台启动命令")
                    .accessibilityLabel(hasCommand ? "后台拉起 \(item.title)" : "配置启动命令 \(item.title)")
                }

                if let workflowCommand = item.effectiveWorkflowCommand {
                    EdgePinnedWorkflowTriggerButton(
                        item: item,
                        workflowCommand: workflowCommand,
                        tokens: tokens,
                        emerald: emerald,
                        errorColor: errorColor
                    )
                }

                if isHovered, openWebExternally, let onInlinePreview {
                    Button(action: onInlinePreview) {
                        Image(systemName: "sidebar.left")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .buttonStyle(EdgeIconButtonStyle(size: 22))
                    .help("在侧边内置预览")
                }

                if isHovered, let onPopout {
                    Button(action: onPopout) {
                        Image(systemName: "arrow.up.forward.square")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(EdgeIconButtonStyle(size: 22))
                    .help("在独立窗口预览")
                }

                if isMissingFile {
                    Text("缺失")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(errorColor)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2.5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(errorColor.opacity(isDark ? 0.18 : 0.12))
                        )
                } else {
                    if let platform = item.mediaPlatform {
                        if platform.supportsDirectDownload {
                            mediaDownloadActionPill(
                                state: mediaDownloader.state(for: item.id),
                                tokens: tokens,
                                emerald: emerald,
                                errorColor: errorColor
                            )
                        } else if platform.prefersWindowRecording {
                            weChatWindowTogglePill(tokens: tokens)
                            mediaRecordActionPill(tokens: tokens)
                        }
                    }

                    if item.copyCount > 0 {
                        Text(verbatim: "×\(item.copyCount)")
                            .font(.system(size: 10, weight: .semibold).monospacedDigit())
                            .foregroundStyle(tokens.accent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(tokens.accent.opacity(isDark ? 0.16 : 0.11))
                            )
                            .help(Text(verbatim: "已快捷复制 \(item.copyCount) 次"))
                    }

                    if item.kind == .folderLink,
                       !isHovered,
                       let digest = effectiveFolderSnapshot?.digest,
                       digest.itemCount > 0,
                       digest.semanticKind != .brokenLink {
                        Text(verbatim: digest.badgeCountText)
                            .font(.system(size: 9.5, weight: .semibold, design: .rounded).monospacedDigit())
                            .foregroundStyle(tokens.secondaryText)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(tokens.subtleSurface)
                            )
                    } else if !isGroupedView && !isHovered && item.mediaPlatform == nil {
                        Text(badgeText)
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(tokens.secondaryText)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2.5)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(tokens.subtleSurface)
                            )
                    }

                    Button {
                        triggerCopyFeedback()
                        onQuickCopy()
                    } label: {
                        Image(systemName: showCopiedFeedback ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 10, weight: showCopiedFeedback ? .bold : .medium))
                            .foregroundStyle(
                                showCopiedFeedback
                                    ? emerald
                                    : (isHovered ? tokens.primaryText : tokens.secondaryText.opacity(0.86))
                            )
                            .frame(width: 24, height: 24)
                            .background(
                                Circle()
                                    .fill(
                                        showCopiedFeedback
                                            ? emerald.opacity(isDark ? 0.18 : 0.12)
                                            : (isHovered ? tokens.hoverSurface : tokens.subtleSurface.opacity(0.65))
                                    )
                            )
                    }
                    .buttonStyle(.plain)
                    .help(copyTooltip)
                    .accessibilityLabel("快捷复制 \(item.title)")
                }
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7.5)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(rowBackground(tokens: tokens, highlightColor: emerald))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(
                    isHighlighted ? emerald : Color.clear,
                    lineWidth: isHighlighted ? 1.8 : 0
                )
                .allowsHitTesting(false)
        )
        .shadow(
            color: isHighlighted ? emerald.opacity(isDark ? 0.40 : 0.25) : .clear,
            radius: isHighlighted ? 7 : 0,
            y: 0
        )
        .animation(
            reduceMotion
                ? .easeOut(duration: 0.14)
                : .spring(response: 0.32, dampingFraction: 0.76),
            value: isHighlighted
        )
        .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(item.title)，\(item.kind.displayName)")
    }

    @ViewBuilder
    private func subtitleView(
        tokens: EdgeSkinTokens,
        errorColor: Color,
        emerald: Color,
        folderSnapshot: EdgeFolderCoverSnapshot?
    ) -> some View {
        if isMissingFile || (item.kind == .folderLink && folderSnapshot?.digest.semanticKind == .brokenLink) {
            HStack(spacing: 4) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 9.5))
                Text(item.kind == .folderLink ? "目录已失效" : "原文件缺失")
                    .font(.system(size: 10.5, weight: .medium))
            }
            .foregroundStyle(errorColor)
            .lineLimit(1)
        } else if item.kind == .folderLink,
                  let summary = folderSnapshot?.digest.summaryLabel,
                  !summary.isEmpty {
            HStack(spacing: 4) {
                Text(summary)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(tokens.secondaryText)
                    .lineLimit(1)
                    .layoutPriority(1)
                if !item.subtitleText.isEmpty {
                    Text("·")
                        .font(.system(size: 10.5))
                        .foregroundStyle(tokens.tertiaryText)
                    Text(item.subtitleText)
                        .font(.system(size: 10.5))
                        .foregroundStyle(tokens.tertiaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .lineLimit(1)
        } else if item.kind == .webURL, let serviceHealth,
                  serviceHealth == .online || serviceHealth == .offline || serviceHealth == .launching {
            let dotColor: Color = {
                switch serviceHealth {
                case .online: return emerald
                case .offline: return EdgeLiveRunningDot.offlineRedColor(isDark: tokens.isDark)
                case .launching: return EdgeLiveRunningDot.launchingAmberColor(isDark: tokens.isDark)
                case .unknown, .checking: return tokens.tertiaryText
                }
            }()
            let statusWord: String = {
                switch serviceHealth {
                case .online: return "在线"
                case .offline: return "离线"
                case .launching: return "拉起中…"
                case .unknown, .checking: return ""
                }
            }()
            HStack(spacing: 4) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 6, height: 6)
                Text(statusWord)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(dotColor)
                Text("·")
                    .font(.system(size: 10.5))
                    .foregroundStyle(tokens.tertiaryText)
                Text(item.subtitleText)
                    .font(.system(size: 10.5))
                    .foregroundStyle(tokens.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .lineLimit(1)
        } else if (item.kind == .application && (isRunning || (sessionBadge?.activeSessions ?? 0) > 0))
            || (item.kind == .cliAgent && (sessionBadge?.activeSessions ?? 0) > 0) {
            let activeCount = sessionBadge?.activeSessions ?? 0
            HStack(spacing: 4) {
                Circle()
                    .fill(emerald)
                    .frame(width: 5, height: 5)
                Text(activeCount > 0 ? "\(activeCount) 活跃" : "运行中")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(emerald)
                Text("·")
                    .font(.system(size: 10.5))
                    .foregroundStyle(tokens.tertiaryText)
                Text(item.subtitleText)
                    .font(.system(size: 10.5))
                    .foregroundStyle(tokens.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .lineLimit(1)
        } else if let platform = item.mediaPlatform {
            let platformTint = EdgeMediaPlatformStyling.accentColor(for: platform, tokens: tokens)
            HStack(spacing: 4) {
                Text(platform.displayName)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(platformTint)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(
                        Capsule(style: .continuous)
                            .fill(platformTint.opacity(tokens.isDark ? 0.18 : 0.11))
                    )
                    .fixedSize(horizontal: true, vertical: false)

                Text(item.subtitleText)
                    .font(.system(size: 10.5))
                    .foregroundStyle(tokens.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .lineLimit(1)
        } else {
            Text(item.subtitleText)
                .font(.system(size: 10.5))
                .foregroundStyle(tokens.secondaryText)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    @ViewBuilder
    private func mediaDownloadActionPill(
        state: EdgeMediaDownloader.DownloadState,
        tokens: EdgeSkinTokens,
        emerald: Color,
        errorColor: Color
    ) -> some View {
        let isDark = tokens.isDark
        switch state {
        case .idle:
            Button {
                if let onDownloadMedia {
                    onDownloadMedia()
                } else {
                    mediaDownloader.download(itemID: item.id, urlString: item.target)
                }
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 9.5, weight: .semibold))
                    Text("下载")
                        .font(.system(size: 10, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .foregroundStyle(tokens.accent)
                .padding(.horizontal, 7)
                .frame(height: 22)
                .background(
                    Capsule(style: .continuous)
                        .fill(tokens.accent.opacity(isDark ? 0.18 : 0.12))
                )
            }
            .buttonStyle(.plain)
            .help("下载「\(item.title)」到本地 MP4")
            .accessibilityLabel("下载 \(item.title)")
            .accessibilityIdentifier("edgedeck.dock.media.download")

        case let .downloading(progressText):
            EdgeMediaDownloadingPill(
                label: Self.compactDownloadProgress(progressText),
                fullProgressText: progressText,
                accent: tokens.accent,
                isDark: isDark
            ) {
                if let onCancelMediaDownload {
                    onCancelMediaDownload()
                } else {
                    mediaDownloader.cancel(itemID: item.id)
                }
            }
            .accessibilityLabel("取消下载 \(item.title)")
            .accessibilityIdentifier("edgedeck.dock.media.downloading")

        case let .completed(filePath):
            Button {
                if let onOpenDownloadedMedia {
                    onOpenDownloadedMedia(filePath)
                } else {
                    let url = URL(fileURLWithPath: filePath)
                    if FileManager.default.fileExists(atPath: url.path) {
                        EdgeMediaPreviewWindowController.shared.preview(url: url, title: item.title)
                    }
                }
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 9.5, weight: .semibold))
                    Text("已下载")
                        .font(.system(size: 10, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .foregroundStyle(emerald)
                .padding(.horizontal, 7)
                .frame(height: 22)
                .background(
                    Capsule(style: .continuous)
                        .fill(emerald.opacity(isDark ? 0.20 : 0.12))
                )
            }
            .buttonStyle(.plain)
            .help("已下载 · 点击快速预览（右键可在访达显示或复制路径）\n\(filePath)")
            .accessibilityLabel("预览已下载视频 \(item.title)")
            .accessibilityIdentifier("edgedeck.dock.media.downloaded")

        case let .failed(message):
            Button {
                if let onDownloadMedia {
                    onDownloadMedia()
                } else {
                    mediaDownloader.download(itemID: item.id, urlString: item.target)
                }
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "arrow.clockwise.circle.fill")
                        .font(.system(size: 9.5, weight: .semibold))
                    Text("重试")
                        .font(.system(size: 10, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .foregroundStyle(errorColor)
                .padding(.horizontal, 7)
                .frame(height: 22)
                .background(
                    Capsule(style: .continuous)
                        .fill(errorColor.opacity(isDark ? 0.18 : 0.12))
                )
            }
            .buttonStyle(.plain)
            .help("下载失败：\(message)\n点击重试")
            .accessibilityLabel("重试下载 \(item.title)")
            .accessibilityIdentifier("edgedeck.dock.media.retry")
        }
    }

    private func weChatWindowTogglePill(tokens: EdgeSkinTokens) -> some View {
        Button {
            showWeChatWindows.toggle()
            if showWeChatWindows { onRefreshWeChatWindows?() }
        } label: {
            HStack(spacing: 2) {
                Text(liveWeChatWindows.isEmpty ? "窗口" : "窗口 (\(liveWeChatWindows.count))")
                    .font(.system(size: 10, weight: .semibold))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                Image(systemName: showWeChatWindows ? "chevron.up" : "chevron.down")
                    .font(.system(size: 8, weight: .bold))
            }
            .foregroundStyle(tokens.secondaryText)
            .padding(.horizontal, 7)
            .frame(height: 22)
            .background(Capsule(style: .continuous).fill(tokens.subtleSurface.opacity(0.8)))
        }
        .buttonStyle(.plain)
        .help("展开当前打开的微信独立窗口，可单独录制")
        .accessibilityIdentifier("edgedeck.dock.media.windows")
    }

    private func mediaRecordActionPill(tokens: EdgeSkinTokens) -> some View {
        let tint = tokens.isDark
            ? Color(red: 0.980, green: 0.443, blue: 0.443)
            : Color(red: 0.840, green: 0.160, blue: 0.200)
        return Button {
            onRecordMedia?()
        } label: {
            HStack(spacing: 3) {
                Image(systemName: "record.circle.fill")
                    .font(.system(size: 9.5, weight: .semibold))
                Text("录制")
                    .font(.system(size: 10, weight: .semibold))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .foregroundStyle(tint)
            .padding(.horizontal, 7)
            .frame(height: 22)
            .background(
                Capsule(style: .continuous)
                    .fill(tint.opacity(tokens.isDark ? 0.18 : 0.11))
            )
        }
        .buttonStyle(.plain)
        .help("定位微信窗口或拖拽框选区域录屏")
        .accessibilityLabel("录制 \(item.title)")
        .accessibilityIdentifier("edgedeck.dock.media.record")
    }

    private static func compactDownloadProgress(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("下载中 ") {
            return String(trimmed.dropFirst("下载中 ".count))
        }
        if trimmed.contains("合并") {
            return "合并中"
        }
        if trimmed.contains("准备") {
            return "准备中"
        }
        if trimmed.contains("开始") {
            return "下载中"
        }
        return trimmed.isEmpty ? "下载中" : trimmed
    }

    private func handoffAttributionBadge(
        handoff: EdgePinnedHandoffMetadata,
        tokens: EdgeSkinTokens
    ) -> some View {
        HStack(spacing: 3.5) {
            Image(systemName: "arrow.turn.down.right")
                .font(.system(size: 8, weight: .semibold))
                .foregroundStyle(tokens.accent.opacity(0.9))
            Text(EdgePinnedHandoffFormatter.inlineSummary(for: handoff))
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(tokens.accent)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.horizontal, 5.5)
        .padding(.vertical, 1.5)
        .background(
            Capsule(style: .continuous)
                .fill(tokens.accent.opacity(tokens.isDark ? 0.14 : 0.09))
        )
    }

    private func handlePrimaryTap(modifiers: NSEvent.ModifierFlags = NSEvent.modifierFlags) {
        if (item.kind == .folderLink || item.kind == .fileLink),
           modifiers.contains(.option),
           let onRevealInFinder {
            onRevealInFinder()
            return
        }
        if item.kind == .textSnippet {
            triggerCopyFeedback()
        }
        onPrimaryAction()
    }

    private func triggerCopyFeedback() {
        copyFeedbackNonce &+= 1
        let expectedNonce = copyFeedbackNonce
        withAnimation(.easeOut(duration: 0.14)) {
            showCopiedFeedback = true
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.25))
            if copyFeedbackNonce == expectedNonce {
                withAnimation(.easeOut(duration: 0.18)) {
                    showCopiedFeedback = false
                }
            }
        }
    }

    private func rowBackground(tokens: EdgeSkinTokens, highlightColor: Color) -> Color {
        if isHighlighted {
            return highlightColor.opacity(tokens.isDark ? 0.15 : 0.10)
        }
        if isActive {
            return tokens.selectedRow
        }
        if isHovered {
            return tokens.hoverSurface
        }
        return .clear
    }
}

// MARK: - Pinned Grid Icon Wall Tile

internal struct EdgePinnedGridTile: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    let item: EdgePinnedItem
    let isAvailable: Bool
    let isActive: Bool
    let isRunning: Bool
    var isHighlighted: Bool = false
    var sessionBadge: EdgeExtensionAppBadge? = nil
    var serviceHealth: EdgeLocalServiceHealthStatus? = nil
    let onPrimaryAction: () -> Void
    let onQuickCopy: () -> Void
    var onRevealInFinder: (() -> Void)? = nil

    @State private var isHovered = false
    @State private var showCopiedFeedback = false
    @State private var copyFeedbackNonce = 0
    @State private var folderSnapshot: EdgeFolderCoverSnapshot?
    @State private var folderSnapshotTarget: String?

    private var folderCoverTaskID: String {
        guard item.kind == .folderLink else { return "" }
        return "\(item.id.uuidString)|\(item.target)|\(isAvailable)"
    }

    private var isMissingFile: Bool {
        !isAvailable && item.kind != .webURL && item.kind != .textSnippet
    }

    private var activeSessionsCount: Int {
        sessionBadge?.activeSessions ?? 0
    }

    var body: some View {
        let tokens = EdgeChromePalette.tokens(for: appearanceMode, activeSkin: activeSkin, colorScheme: colorScheme)
        let emerald = EdgeLiveRunningDot.emeraldColor(isDark: tokens.isDark)
        let errorColor = EdgeChromePalette.toneColor("error", for: tokens)
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let effectiveFolderSnapshot: EdgeFolderCoverSnapshot? = item.kind == .folderLink
            ? (folderSnapshotTarget == item.target
                ? folderSnapshot
                : EdgeFolderCoverStore.shared.cachedSnapshot(for: item.target))
            : nil

        VStack(spacing: 5) {
            if item.kind == .folderLink {
                EdgeFolderCoverView(
                    snapshot: effectiveFolderSnapshot,
                    isAvailable: isAvailable,
                    isHovered: isHovered,
                    tokens: tokens,
                    usesManagedSymlink: item.kind.usesManagedSymlink,
                    suppressesTopRightBadge: isHighlighted
                )
            } else {
                EdgePinnedItemBadgeIcon(
                    item: item,
                    isAvailable: isAvailable,
                    isRunning: isRunning,
                    sessionBadge: sessionBadge,
                    serviceHealth: serviceHealth,
                    size: 40
                )
                .frame(width: 46, height: 46)
            }

            Text(item.title)
                .font(.system(size: 11, weight: .semibold))
                .tracking(-0.1)
                .foregroundStyle(tokens.primaryText)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity)

            tileCaption(
                tokens: tokens,
                emerald: emerald,
                errorColor: errorColor,
                folderSnapshot: effectiveFolderSnapshot
            )
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(
                    isHighlighted
                        ? emerald.opacity(tokens.isDark ? 0.16 : 0.10)
                        : (isActive
                            ? tokens.selectedRow
                            : (isHovered ? tokens.hoverSurface : tokens.subtleSurface.opacity(tokens.isDark ? 0.72 : 0.82)))
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(
                    isHighlighted
                        ? emerald
                        : (isActive ? tokens.accent.opacity(0.45) : tokens.hairline),
                    lineWidth: isHighlighted ? 1.8 : (isActive ? 1.0 : 0.75)
                )
        )
        .shadow(
            color: isHighlighted ? emerald.opacity(tokens.isDark ? 0.42 : 0.26) : .clear,
            radius: isHighlighted ? 8 : 0,
            y: 0
        )
        .scaleEffect(isHighlighted && !reduceMotion ? 1.025 : (isHovered ? 1.02 : 1.0))
        .animation(
            reduceMotion
                ? .easeOut(duration: 0.14)
                : .spring(response: 0.32, dampingFraction: 0.74),
            value: isHighlighted
        )
        .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay {
            EdgeUniversalDragSurface(
                accentColor: NSColor(tokens.accent),
                excludedTopLeftSize: (isHovered || showCopiedFeedback) ? CGSize(width: 28, height: 28) : .zero,
                tooltipText: tileTooltip(folderSnapshot: effectiveFolderSnapshot),
                resolvePayload: { optionPressed in
                    EdgeUniversalDragPayload.forPinnedItems([item], optionKeyPressed: optionPressed)
                },
                onTap: { modifiers in
                    handlePrimaryTap(modifiers: modifiers)
                }
            )
        }
        .overlay(alignment: .topTrailing) {
            if isHighlighted {
                Text("新固定")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(
                        Capsule(style: .continuous)
                            .fill(emerald)
                    )
                    .padding(4)
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .scale(scale: 0.85).combined(with: .opacity)
                    )
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("edgedeck.dock.badge.newlyPinned")
            }
        }
        .overlay(alignment: .topLeading) {
            if isHovered || showCopiedFeedback {
                Button(action: handleQuickCopyTap) {
                    Image(systemName: showCopiedFeedback ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(showCopiedFeedback ? emerald : tokens.secondaryText)
                        .frame(width: 18, height: 18)
                        .background(
                            Circle()
                                .fill(tokens.isDark ? tokens.cardTop.opacity(0.95) : Color.white.opacity(0.95))
                        )
                        .overlay(
                            Circle()
                                .stroke(tokens.hairline, lineWidth: 0.75)
                        )
                }
                .buttonStyle(.plain)
                .padding(5)
                .help("快捷复制")
                .transition(.opacity)
            }
        }
        .onHover { hovering in
            let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            withAnimation(
                reduceMotion
                    ? .easeOut(duration: 0.12)
                    : .spring(response: 0.22, dampingFraction: 0.82)
            ) {
                isHovered = hovering
            }
        }
        .task(id: folderCoverTaskID) {
            guard item.kind == .folderLink else { return }
            let target = item.target
            let loaded = await EdgeFolderCoverStore.shared.loadCover(for: target)
            if !Task.isCancelled {
                folderSnapshotTarget = target
                folderSnapshot = loaded
            }
        }
        .help(tileTooltip(folderSnapshot: effectiveFolderSnapshot))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(item.title)，\(item.kind.displayName)")
    }

    @ViewBuilder
    private func tileCaption(
        tokens: EdgeSkinTokens,
        emerald: Color,
        errorColor: Color,
        folderSnapshot: EdgeFolderCoverSnapshot?
    ) -> some View {
        if isMissingFile || (item.kind == .folderLink && folderSnapshot?.digest.semanticKind == .brokenLink) {
            Text(item.kind == .folderLink ? (folderSnapshot?.digest.summaryLabel ?? "目录已失效") : "缺失")
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(errorColor)
                .lineLimit(1)
        } else if item.kind == .folderLink {
            let summary = folderSnapshot?.digest.summaryLabel.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            Text(summary.isEmpty ? "目录" : summary)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(summary.isEmpty ? tokens.tertiaryText : tokens.secondaryText)
                .lineLimit(1)
                .truncationMode(.tail)
        } else if item.kind == .webURL, let serviceHealth,
                  serviceHealth == .online || serviceHealth == .offline || serviceHealth == .launching {
            let dotColor: Color = {
                switch serviceHealth {
                case .online: return emerald
                case .offline: return EdgeLiveRunningDot.offlineRedColor(isDark: tokens.isDark)
                case .launching: return EdgeLiveRunningDot.launchingAmberColor(isDark: tokens.isDark)
                case .unknown, .checking: return tokens.tertiaryText
                }
            }()
            let word: String = {
                switch serviceHealth {
                case .online: return "在线"
                case .offline: return "离线"
                case .launching: return "拉起中"
                case .unknown, .checking: return ""
                }
            }()
            HStack(spacing: 3) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 4.5, height: 4.5)
                Text(word)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(dotColor)
            }
            .lineLimit(1)
        } else if activeSessionsCount > 0 {
            HStack(spacing: 3) {
                Circle()
                    .fill(emerald)
                    .frame(width: 4.5, height: 4.5)
                Text("\(activeSessionsCount) 活跃")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(emerald)
            }
            .lineLimit(1)
        } else if item.kind == .application && isRunning {
            HStack(spacing: 3) {
                Circle()
                    .fill(emerald)
                    .frame(width: 4.5, height: 4.5)
                Text("运行中")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(emerald)
            }
            .lineLimit(1)
        } else if item.copyCount > 0 {
            Text("\(item.kind.shortBadge) ×\(item.copyCount)")
                .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(tokens.accent)
                .lineLimit(1)
        } else if let platform = item.mediaPlatform {
            Text(platform.displayName)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(EdgeMediaPlatformStyling.accentColor(for: platform, tokens: tokens))
                .lineLimit(1)
        } else {
            Text(item.kind.shortBadge)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(tokens.tertiaryText)
                .lineLimit(1)
        }
    }

    private func tileTooltip(folderSnapshot: EdgeFolderCoverSnapshot?) -> String {
        let base: String = {
            if item.kind == .folderLink {
                let summary = folderSnapshot?.digest.summaryLabel.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let headline = summary.isEmpty ? item.title : "\(item.title) · \(summary)"
                return "\(headline)\n\(item.subtitleText)\n点击打开文件夹 · ⌥+点击打开所在目录"
            }
            if item.kind == .fileLink {
                return "\(item.title)\n\(item.subtitleText)\n点击打开文件 · ⌥+点击打开所在目录"
            }
            if activeSessionsCount > 0 {
                return "\(item.title) · \(activeSessionsCount) 个活跃会话\n\(item.subtitleText)"
            }
            return "\(item.title)\n\(item.subtitleText)"
        }()
        let platformPrefixed: String = {
            if let platform = item.mediaPlatform {
                return "\(platform.displayName) · \(base)"
            }
            return base
        }()

        if let handoff = item.handoff {
            return "\(platformPrefixed)\n\n\(EdgePinnedHandoffFormatter.tooltipDetails(for: handoff))"
        }
        return platformPrefixed
    }

    private func handoffAttributionBadge(
        handoff: EdgePinnedHandoffMetadata,
        tokens: EdgeSkinTokens
    ) -> some View {
        HStack(spacing: 3.5) {
            Image(systemName: "arrow.turn.down.right")
                .font(.system(size: 8, weight: .semibold))
                .foregroundStyle(tokens.accent.opacity(0.9))
            Text(EdgePinnedHandoffFormatter.inlineSummary(for: handoff))
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(tokens.accent)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.horizontal, 5.5)
        .padding(.vertical, 1.5)
        .background(
            Capsule(style: .continuous)
                .fill(tokens.accent.opacity(tokens.isDark ? 0.14 : 0.09))
        )
    }

    private func handlePrimaryTap(modifiers: NSEvent.ModifierFlags = NSEvent.modifierFlags) {
        if (item.kind == .folderLink || item.kind == .fileLink),
           modifiers.contains(.option),
           let onRevealInFinder {
            onRevealInFinder()
            return
        }
        if item.kind == .textSnippet {
            triggerCopyFeedback()
        }
        onPrimaryAction()
    }

    private func handleQuickCopyTap() {
        triggerCopyFeedback()
        onQuickCopy()
    }

    private func triggerCopyFeedback() {
        copyFeedbackNonce &+= 1
        let expectedNonce = copyFeedbackNonce
        withAnimation(.easeOut(duration: 0.14)) {
            showCopiedFeedback = true
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.25))
            if copyFeedbackNonce == expectedNonce {
                withAnimation(.easeOut(duration: 0.18)) {
                    showCopiedFeedback = false
                }
            }
        }
    }
}

// MARK: - Pinned Item Context Menu

internal struct EdgePinnedItemContextMenu: View {
    let item: EdgePinnedItem
    let openWebInExternalBrowserByDefault: Bool
    let onQuickCopy: () -> Void
    let onActivate: () -> Void
    let onOpenInExternalBrowser: () -> Void
    let onOpenInlineWorkbench: () -> Void
    let onPopoutWorkbench: () -> Void
    let onReloadWorkbench: () -> Void
    let onRevealInFinder: () -> Void
    let onCopySymlinkPath: (String) -> Void
    var onCopyHandoffSessionID: ((String) -> Void)? = nil
    var onOpenHandoffProject: ((String) -> Void)? = nil
    var serviceHealth: EdgeLocalServiceHealthStatus? = nil
    var onLaunchService: (() -> Void)? = nil
    var onRecheckHealth: (() -> Void)? = nil
    var onOpenServiceLog: (() -> Void)? = nil
    var mediaDownloadState: EdgeMediaDownloader.DownloadState? = nil
    var onDownloadMedia: (() -> Void)? = nil
    var onCancelMediaDownload: (() -> Void)? = nil
    var onPreviewDownloadedMedia: ((String) -> Void)? = nil
    var onRevealDownloadedMedia: ((String) -> Void)? = nil
    var onCopyDownloadedMediaPath: ((String) -> Void)? = nil
    var onRecordMedia: (() -> Void)? = nil
    let onEdit: () -> Void
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void
    let onUnpin: () -> Void

    var body: some View {
        Button("快捷复制", action: onQuickCopy)

        if let platform = item.mediaPlatform {
            if platform.supportsDirectDownload {
                Divider()
                switch mediaDownloadState ?? .idle {
                case let .completed(filePath):
                    if let onPreviewDownloadedMedia {
                        Button("快速预览已下载视频") {
                            onPreviewDownloadedMedia(filePath)
                        }
                    }
                    if let onRevealDownloadedMedia {
                        Button("在访达显示已下载视频") {
                            onRevealDownloadedMedia(filePath)
                        }
                    }
                    if let onCopyDownloadedMediaPath {
                        Button("复制已下载视频路径") {
                            onCopyDownloadedMediaPath(filePath)
                        }
                    }
                    if let onDownloadMedia {
                        Button("重新下载", action: onDownloadMedia)
                    }
                case .downloading:
                    if let onCancelMediaDownload {
                        Button("取消下载", action: onCancelMediaDownload)
                    }
                case .idle, .failed:
                    if let onDownloadMedia {
                        Button("下载视频", action: onDownloadMedia)
                    }
                }
            } else if platform.prefersWindowRecording, let onRecordMedia {
                Divider()
                Button("录制窗口", action: onRecordMedia)
            }
        }

        if item.kind.isEmbeddedWorkbench {
            Divider()
            if openWebInExternalBrowserByDefault {
                Button("在外部浏览器打开", action: onOpenInExternalBrowser)
                Button("在侧边内置预览", action: onOpenInlineWorkbench)
            } else {
                Button("在侧边内置预览", action: onOpenInlineWorkbench)
                Button("在外部浏览器打开", action: onOpenInExternalBrowser)
            }
            Button("在独立窗口预览", action: onPopoutWorkbench)
            Button("刷新内置预览", action: onReloadWorkbench)
            if item.kind == .webURL, let onLaunchService {
                Divider()
                let hasCommand = (item.launchCommand?.isEmpty == false)
                Button(hasCommand ? "后台拉起服务" : "配置启动命令…", action: onLaunchService)
                if let onRecheckHealth, serviceHealth != nil {
                    Button("重新检测在线状态", action: onRecheckHealth)
                }
                if let onOpenServiceLog, hasCommand {
                    Button("查看启动日志", action: onOpenServiceLog)
                }
            }
            if item.kind == .localHTML {
                Button("访达中显示", action: onRevealInFinder)
            }
        } else if item.kind == .folderLink {
            Divider()
            Button("打开文件夹", action: onActivate)
            Button("打开所在目录", action: onRevealInFinder)
            if let symlinkPath = item.managedSymlinkPath {
                Button("复制软链路径") {
                    onCopySymlinkPath(symlinkPath)
                }
            }
        } else if item.kind != .textSnippet {
            Divider()
            Button("打开", action: onActivate)
            Button("访达中显示", action: onRevealInFinder)
            if item.kind.usesManagedSymlink, let symlinkPath = item.managedSymlinkPath {
                Button("复制软链路径") {
                    onCopySymlinkPath(symlinkPath)
                }
            }
        }

        if let handoff = item.handoff {
            let trimmedSessionID = handoff.sessionID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let trimmedProjectPath = handoff.projectPath?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let hasSessionAction = !trimmedSessionID.isEmpty && onCopyHandoffSessionID != nil
            let hasProjectAction = !trimmedProjectPath.isEmpty && onOpenHandoffProject != nil

            if hasSessionAction || hasProjectAction {
                Divider()
                if hasSessionAction, let onCopyHandoffSessionID {
                    Button("复制来源会话 ID") {
                        onCopyHandoffSessionID(trimmedSessionID)
                    }
                }
                if hasProjectAction, let onOpenHandoffProject {
                    Button("在访达打开所属工程") {
                        onOpenHandoffProject(trimmedProjectPath)
                    }
                }
            }
        }

        Divider()

        Button(item.kind.isEmbeddedWorkbench ? "编辑名称与宽度" : "编辑", action: onEdit)
        Button("上移", action: onMoveUp)
        Button("下移", action: onMoveDown)

        Divider()

        Button("取消固定", role: .destructive, action: onUnpin)
    }
}

// MARK: - Draggable 6pt Vertical Resize Handle (AppKit Screen-Space Tracking)

internal struct EdgeVerticalResizeHandle: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin
    let side: EdgeDockSide
    let currentWidth: CGFloat
    let onLiveResize: @MainActor (CGFloat) -> Void
    let onCommitResize: @MainActor (CGFloat) -> Void

    @State private var isHovered = false
    @State private var isDragging = false

    var body: some View {
        let tokens = EdgeChromePalette.tokens(for: appearanceMode, activeSkin: activeSkin, colorScheme: colorScheme)
        ZStack {
            Capsule(style: .continuous)
                .fill(
                    isDragging
                        ? tokens.accent
                        : (isHovered
                            ? tokens.secondaryText.opacity(0.85)
                            : tokens.tertiaryText.opacity(0.32))
                )
                .frame(width: isDragging ? 3.5 : 2.5, height: isDragging ? 52 : (isHovered ? 42 : 28))
                .animation(.spring(response: 0.22, dampingFraction: 1.0), value: isHovered)
                .animation(.spring(response: 0.20, dampingFraction: 1.0), value: isDragging)

            EdgeResizeHandleMouseBridge(
                side: side,
                currentWidth: currentWidth,
                isHovered: $isHovered,
                isDragging: $isDragging,
                onLiveResize: onLiveResize,
                onCommitResize: onCommitResize
            )
        }
        .frame(width: 6)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .help("左右拖动调整工作台宽度（420–1200 pt）")
    }
}

private struct EdgeResizeHandleMouseBridge: NSViewRepresentable {
    let side: EdgeDockSide
    let currentWidth: CGFloat
    @Binding var isHovered: Bool
    @Binding var isDragging: Bool
    let onLiveResize: @MainActor (CGFloat) -> Void
    let onCommitResize: @MainActor (CGFloat) -> Void

    func makeNSView(context: Context) -> EdgeResizeHandleNSView {
        let view = EdgeResizeHandleNSView()
        sync(view)
        return view
    }

    func updateNSView(_ nsView: EdgeResizeHandleNSView, context: Context) {
        sync(nsView)
    }

    private func sync(_ view: EdgeResizeHandleNSView) {
        view.side = side
        view.currentWidthProvider = { currentWidth }
        view.onHoverChange = { hovered in
            if isHovered != hovered { isHovered = hovered }
        }
        view.onDragChange = { dragging in
            if isDragging != dragging { isDragging = dragging }
        }
        view.onLiveResize = onLiveResize
        view.onCommitResize = onCommitResize
    }
}

@MainActor
private final class EdgeResizeHandleNSView: NSView {
    var side: EdgeDockSide = .left
    var currentWidthProvider: (() -> CGFloat)?
    var onHoverChange: (@MainActor (Bool) -> Void)?
    var onDragChange: (@MainActor (Bool) -> Void)?
    var onLiveResize: (@MainActor (CGFloat) -> Void)?
    var onCommitResize: (@MainActor (CGFloat) -> Void)?

    private var trackingArea: NSTrackingArea?
    private var startMouseX: CGFloat?
    private var startWidth: CGFloat = EdgePinnedItem.defaultPreferredWidth
    private var latestWidth: CGFloat = EdgePinnedItem.defaultPreferredWidth

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .resizeLeftRight)
    }

    override func mouseEntered(with event: NSEvent) {
        onHoverChange?(true)
        NSCursor.resizeLeftRight.set()
    }

    override func mouseExited(with event: NSEvent) {
        if startMouseX == nil {
            onHoverChange?(false)
            NSCursor.arrow.set()
        }
    }

    override func mouseDown(with event: NSEvent) {
        startMouseX = NSEvent.mouseLocation.x
        let base = currentWidthProvider?() ?? EdgePinnedItem.defaultPreferredWidth
        startWidth = base
        latestWidth = base
        onDragChange?(true)
        NSCursor.resizeLeftRight.set()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let startMouseX else { return }
        let deltaX = NSEvent.mouseLocation.x - startMouseX
        let signedDelta = (side == .left) ? deltaX : -deltaX
        let target = EdgePinnedItem.clampPreferredWidth((startWidth + signedDelta).rounded())
        latestWidth = target
        onLiveResize?(target)
    }

    override func mouseUp(with event: NSEvent) {
        guard startMouseX != nil else { return }
        startMouseX = nil
        onDragChange?(false)
        NSCursor.arrow.set()
        onCommitResize?(latestWidth)
    }
}

// MARK: - Expanded Web Workbench Chrome (Compact Switcher Rail + Toolbar + Resize Handle)

internal struct EdgeWorkspaceExpandedWorkbenchView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    let side: EdgeDockSide
    let activeItem: EdgePinnedItem
    let sortedSideItems: [EdgePinnedItem]
    let currentBodyWidth: CGFloat
    let widthPresets: [CGFloat]
    let isSidePinned: Bool
    @ObservedObject var pinnedStore: EdgePinnedDockStore
    @ObservedObject var activeWebState: EdgePinnedWebWorkbenchState
    @ObservedObject var runningAppsMonitor: EdgeRunningAppsMonitor
    @ObservedObject var appDropCoordinator: EdgeAppDropTargetCoordinator
    @Binding var reloadNonce: Int

    let onActivateItem: (EdgePinnedItem) -> Void
    let onCollapseWorkbench: () -> Void
    let onOpenAddFlow: () -> Void
    let onOpenSettings: () -> Void
    let onTogglePinned: () -> Void
    let onLiveResizeWidth: @MainActor (CGFloat) -> Void
    let onCommitResizeWidth: @MainActor (CGFloat) -> Void
    let onPopoutWorkbench: (EdgePinnedItem) -> Void
    let onOpenExternallyOrReveal: (EdgePinnedItem) -> Void
    let onCopyAddress: (String) -> Void
    let onEditItem: (EdgePinnedItem) -> Void
    var serviceHealth: EdgeLocalServiceHealthStatus? = nil
    var onLaunchService: ((EdgePinnedItem) -> Void)? = nil
    let contextMenuForItem: (EdgePinnedItem) -> EdgePinnedItemContextMenu

    private var tokens: EdgeSkinTokens {
        EdgeChromePalette.tokens(for: appearanceMode, activeSkin: activeSkin, colorScheme: colorScheme)
    }

    var body: some View {
        let isLeftDocked = side == .left
        ZStack(alignment: isLeftDocked ? .trailing : .leading) {
            HStack(spacing: 0) {
                if isLeftDocked {
                    compactSwitcherRail
                    Rectangle()
                        .fill(tokens.hairline)
                        .frame(width: 1)
                    workbenchMainColumn
                } else {
                    workbenchMainColumn
                    Rectangle()
                        .fill(tokens.hairline)
                        .frame(width: 1)
                    compactSwitcherRail
                }
            }

            if side.isVertical {
                EdgeVerticalResizeHandle(
                    side: side,
                    currentWidth: currentBodyWidth,
                    onLiveResize: onLiveResizeWidth,
                    onCommitResize: { committed in
                        pinnedStore.update(id: activeItem.id, preferredWidth: committed)
                        onCommitResizeWidth(committed)
                    }
                )
            }
        }
    }

    private var compactSwitcherRail: some View {
        VStack(spacing: 8) {
            Button(action: onCollapseWorkbench) {
                Image(systemName: "sidebar.left")
                    .font(.system(size: 13, weight: .semibold))
            }
            .buttonStyle(EdgeIconButtonStyle(size: 34))
            .help("收起回列表")

            Divider()
                .overlay(tokens.hairline)
                .padding(.horizontal, 10)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 8) {
                    ForEach(sortedSideItems) { item in
                        let isSelected = item.id == activeItem.id
                        let isAvailable = pinnedStore.isTargetAvailable(item)
                        let isRunning = item.kind == .application && runningAppsMonitor.isRunning(path: item.target)
                        Button {
                            onActivateItem(item)
                        } label: {
                            ZStack(alignment: side == .left ? .leading : .trailing) {
                                EdgePinnedItemBadgeIcon(
                                    item: item,
                                    isAvailable: isAvailable,
                                    isRunning: isRunning,
                                    size: 32
                                )
                                .frame(width: 40, height: 40)
                                .background(
                                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                                        .fill(isSelected ? tokens.hoverSurface : Color.clear)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                                        .strokeBorder(
                                            isSelected ? tokens.activePillFill.opacity(0.85) : Color.clear,
                                            lineWidth: 1.5
                                        )
                                )

                                if isSelected {
                                    Capsule(style: .continuous)
                                        .fill(tokens.activePillFill)
                                        .frame(width: 3, height: 18)
                                        .offset(x: side == .left ? -6 : 6)
                                }
                            }
                            .frame(width: 56)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .edgeAppDropTarget(
                            isAvailable ? EdgeAppDropTargetDescriptor(pinnedItem: item) : nil,
                            coordinator: appDropCoordinator,
                            style: .compactRailIcon,
                            cornerRadius: 11,
                            clipsToScrollViewport: false
                        )
                        .help("\(item.title)（\(item.kind.shortBadge)）")
                        .contextMenu {
                            contextMenuForItem(item)
                        }
                    }
                }
                .padding(.vertical, 4)
            }
            .scrollIndicators(.hidden)

            Divider()
                .overlay(tokens.hairline)
                .padding(.horizontal, 10)

            Button {
                onCollapseWorkbench()
                onOpenAddFlow()
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 13, weight: .semibold))
            }
            .buttonStyle(EdgeDockCircleButtonStyle(size: 32))
            .help("固定新的工作台或文件")

            Button {
                onCollapseWorkbench()
                onOpenSettings()
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 12.5, weight: .medium))
            }
            .buttonStyle(EdgeIconButtonStyle(size: 30))
            .help("甲板设置")
        }
        .padding(.vertical, 6)
        .frame(width: 56)
    }

    private var workbenchMainColumn: some View {
        VStack(spacing: 0) {
            workbenchToolbar

            ZStack(alignment: .top) {
                EdgePinnedWebWorkbenchView(
                    item: activeItem,
                    state: activeWebState,
                    reloadNonce: reloadNonce
                )

                if activeWebState.isLoading
                    && activeWebState.estimatedProgress > 0
                    && activeWebState.estimatedProgress < 1 {
                    GeometryReader { proxy in
                        Rectangle()
                            .fill(tokens.accent)
                            .frame(width: max(20, proxy.size.width * activeWebState.estimatedProgress), height: 2)
                            .animation(.easeOut(duration: 0.16), value: activeWebState.estimatedProgress)
                    }
                    .frame(height: 2)
                }

                if let errorText = activeWebState.loadError {
                    workbenchErrorOverlay(message: errorText)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(tokens.hairline, lineWidth: 0.75)
                    .allowsHitTesting(false)
            )
            .padding(.leading, side == .left ? 8 : 10)
            .padding(.trailing, side == .left ? 10 : 8)
            .padding(.top, 4)
            .padding(.bottom, 10)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var workbenchToolbar: some View {
        HStack(spacing: 6) {
            HStack(spacing: 1) {
                Button {
                    activeWebState.goBack()
                } label: {
                    Image(systemName: "chevron.left")
                }
                .buttonStyle(EdgeIconButtonStyle(size: 25))
                .disabled(!activeWebState.canGoBack)
                .opacity(activeWebState.canGoBack ? 1 : 0.34)
                .help("后退")

                Button {
                    activeWebState.goForward()
                } label: {
                    Image(systemName: "chevron.right")
                }
                .buttonStyle(EdgeIconButtonStyle(size: 25))
                .disabled(!activeWebState.canGoForward)
                .opacity(activeWebState.canGoForward ? 1 : 0.34)
                .help("前进")

                Button {
                    if activeWebState.isLoading {
                        activeWebState.stopLoading()
                    } else {
                        activeWebState.reload()
                    }
                } label: {
                    Image(systemName: activeWebState.isLoading ? "xmark" : "arrow.clockwise")
                }
                .buttonStyle(EdgeIconButtonStyle(size: 25))
                .help(activeWebState.isLoading ? "停止加载" : "刷新页面")
            }

            Button {
                onCopyAddress(activeWebState.effectiveDisplayURLString)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: activeItem.kind == .localHTML ? "doc.richtext" : "globe")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(tokens.tertiaryText)
                    Text(activeItem.title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(tokens.primaryText)
                        .lineLimit(1)
                    Text(activeItem.subtitleText)
                        .font(.system(size: 10.5))
                        .foregroundStyle(tokens.tertiaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .padding(.horizontal, 10)
                .frame(height: 26)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    Capsule(style: .continuous)
                        .fill(tokens.pillFill)
                )
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(tokens.pillBorder, lineWidth: 0.75)
                        .allowsHitTesting(false)
                )
            }
            .buttonStyle(.plain)
            .help("点击复制当前工作台地址")

            if currentBodyWidth >= 560 {
                HStack(spacing: 3) {
                    ForEach(widthPresets, id: \.self) { preset in
                        let isSelected = abs(currentBodyWidth - preset) <= 45
                        Button {
                            pinnedStore.update(id: activeItem.id, preferredWidth: preset)
                            onCommitResizeWidth(preset)
                        } label: {
                            Text(verbatim: "\(Int(preset))")
                                .font(.system(size: 10, weight: isSelected ? .semibold : .medium).monospacedDigit())
                                .foregroundStyle(isSelected ? tokens.activePillText : tokens.secondaryText)
                                .padding(.horizontal, 6.5)
                                .frame(height: 21)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(isSelected ? tokens.activePillFill : tokens.subtleSurface)
                                )
                        }
                        .buttonStyle(.plain)
                        .help(Text(verbatim: "切换工作台宽度至 \(Int(preset))pt"))
                    }
                }
            }

            HStack(spacing: 2) {
                Button {
                    onPopoutWorkbench(activeItem)
                } label: {
                    Image(systemName: "arrow.up.forward.square")
                }
                .buttonStyle(EdgeIconButtonStyle(size: 25))
                .help("弹出独立窗口")

                Button {
                    onOpenExternallyOrReveal(activeItem)
                } label: {
                    Image(systemName: activeItem.kind == .localHTML ? "folder" : "safari")
                }
                .buttonStyle(EdgeIconButtonStyle(size: 25))
                .help(activeItem.kind == .localHTML ? "在 Finder 中显示原文件" : "在外部浏览器打开")

                Button(action: onTogglePinned) {
                    Image(systemName: isSidePinned ? "pin.fill" : "pin")
                }
                .buttonStyle(EdgeIconButtonStyle(isActive: isSidePinned, size: 25))
                .help(isSidePinned ? "取消固定甲板" : "固定甲板")

                Button(action: onCollapseWorkbench) {
                    Image(systemName: "chevron.left.to.line")
                }
                .buttonStyle(EdgeIconButtonStyle(size: 25))
                .help("收起回列表")
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 4)
        .padding(.bottom, 6)
    }

    private func workbenchErrorOverlay(message: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(EdgeChromePalette.toneColor("warn", for: tokens))
            Text("「\(activeItem.title)」暂时无法加载")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(tokens.primaryText)
            Text(message)
                .font(.system(size: 11.5))
                .foregroundStyle(tokens.secondaryText)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 340)
            HStack(spacing: 8) {
                Button("重试加载") {
                    reloadNonce &+= 1
                }
                .buttonStyle(EdgeTextActionButtonStyle(prominent: true))

                if activeItem.kind == .webURL, let onLaunchService {
                    let hasCommand = (activeItem.launchCommand?.isEmpty == false)
                    Button(hasCommand ? "后台拉起服务" : "配置启动命令") {
                        onLaunchService(activeItem)
                    }
                    .buttonStyle(EdgeTextActionButtonStyle())
                }

                Button(activeItem.kind == .localHTML ? "在 Finder 中显示" : "在外部浏览器打开") {
                    onOpenExternallyOrReveal(activeItem)
                }
                .buttonStyle(EdgeTextActionButtonStyle())

                Button("编辑设置") {
                    onEditItem(activeItem)
                    onCollapseWorkbench()
                }
                .buttonStyle(EdgeTextActionButtonStyle())
            }
        }
        .padding(22)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            (tokens.isDark ? tokens.shellBottom : Color.white)
                .opacity(0.95)
        )
    }
}
