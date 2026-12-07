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

    var body: some View {
        let tokens = EdgeChromePalette.tokens(for: appearanceMode, activeSkin: activeSkin, colorScheme: colorScheme)
        let isAIGroup = (group == .aiAgents)

        HStack(spacing: 6) {
            Image(systemName: group.symbolName)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(isAIGroup ? tokens.accent : tokens.tertiaryText)

            Text(group.displayName)
                .font(.system(size: 11, weight: .semibold))
                .tracking(-0.1)
                .foregroundStyle(tokens.secondaryText)

            Text(verbatim: "\(count)")
                .font(.system(size: 10, weight: .medium).monospacedDigit())
                .foregroundStyle(tokens.tertiaryText)
                .padding(.horizontal, 5.5)
                .padding(.vertical, 1)
                .background(
                    Capsule(style: .continuous)
                        .fill(tokens.subtleSurface)
                )

            Rectangle()
                .fill(tokens.hairline)
                .frame(height: 0.75)
        }
        .padding(.horizontal, 6)
        .padding(.top, 4)
        .padding(.bottom, 2)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(group.displayName)，共 \(count) 项")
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

// MARK: - Pinned Item Row

internal struct EdgePinnedItemRow: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    let item: EdgePinnedItem
    let isAvailable: Bool
    let isActive: Bool
    let isRunning: Bool
    let isGroupedView: Bool
    let openWebExternally: Bool
    var sessionBadge: EdgeExtensionAppBadge? = nil
    var serviceHealth: EdgeLocalServiceHealthStatus? = nil
    let onPrimaryAction: () -> Void
    let onQuickCopy: () -> Void
    let onInlinePreview: (() -> Void)?
    let onPopout: (() -> Void)?
    var onLaunchService: (() -> Void)? = nil

    @State private var isHovered = false
    @State private var showCopiedFeedback = false
    @State private var copyFeedbackNonce = 0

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

    private var rowTooltip: String {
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
            case .fileLink, .folderLink:
                return "点击通过受管软链打开 \(item.title)"
            case .textSnippet:
                return "点击一键复制常用文本（自动累计频率）"
            }
        }()

        if let handoff = item.handoff {
            return "\(base)\n\n\(EdgePinnedHandoffFormatter.tooltipDetails(for: handoff))"
        }
        return base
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
        let tokens = EdgeChromePalette.tokens(for: appearanceMode, activeSkin: activeSkin, colorScheme: colorScheme)
        let isDark = tokens.isDark
        let errorColor = EdgeChromePalette.toneColor("error", for: tokens)
        let emerald = EdgeLiveRunningDot.emeraldColor(isDark: isDark)

        HStack(spacing: 8) {
            Button(action: handlePrimaryTap) {
                HStack(spacing: 9) {
                    EdgePinnedItemBadgeIcon(
                        item: item,
                        isAvailable: isAvailable,
                        isRunning: isRunning,
                        sessionBadge: sessionBadge,
                        serviceHealth: serviceHealth,
                        size: 32
                    )

                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title)
                            .font(.system(size: 12.5, weight: .semibold))
                            .tracking(-0.15)
                            .foregroundStyle(tokens.primaryText)
                            .lineLimit(1)

                        subtitleView(tokens: tokens, errorColor: errorColor, emerald: emerald)

                        if let handoff = item.handoff {
                            handoffAttributionBadge(handoff: handoff, tokens: tokens)
                        }
                    }

                    Spacer(minLength: 2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(rowTooltip)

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

                    if !isGroupedView && !isHovered {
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
                .fill(rowBackground(tokens: tokens))
        )
        .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(item.title)，\(item.kind.displayName)")
    }

    @ViewBuilder
    private func subtitleView(tokens: EdgeSkinTokens, errorColor: Color, emerald: Color) -> some View {
        if isMissingFile {
            HStack(spacing: 4) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 9.5))
                Text("原文件缺失")
                    .font(.system(size: 10.5, weight: .medium))
            }
            .foregroundStyle(errorColor)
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
        } else {
            Text(item.subtitleText)
                .font(.system(size: 10.5))
                .foregroundStyle(tokens.secondaryText)
                .lineLimit(1)
                .truncationMode(.middle)
        }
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

    private func handlePrimaryTap() {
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

    private func rowBackground(tokens: EdgeSkinTokens) -> Color {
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
    var sessionBadge: EdgeExtensionAppBadge? = nil
    var serviceHealth: EdgeLocalServiceHealthStatus? = nil
    let onPrimaryAction: () -> Void
    let onQuickCopy: () -> Void

    @State private var isHovered = false
    @State private var showCopiedFeedback = false
    @State private var copyFeedbackNonce = 0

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

        Button(action: handlePrimaryTap) {
            VStack(spacing: 5) {
                EdgePinnedItemBadgeIcon(
                    item: item,
                    isAvailable: isAvailable,
                    isRunning: isRunning,
                    sessionBadge: sessionBadge,
                    serviceHealth: serviceHealth,
                    size: 40
                )
                .frame(width: 46, height: 46)

                Text(item.title)
                    .font(.system(size: 11, weight: .semibold))
                    .tracking(-0.1)
                    .foregroundStyle(tokens.primaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity)

                tileCaption(tokens: tokens, emerald: emerald, errorColor: errorColor)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(
                        isActive
                            ? tokens.selectedRow
                            : (isHovered ? tokens.hoverSurface : tokens.subtleSurface.opacity(tokens.isDark ? 0.72 : 0.82))
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .stroke(
                        isActive ? tokens.accent.opacity(0.45) : tokens.hairline,
                        lineWidth: isActive ? 1.0 : 0.75
                    )
            )
            .scaleEffect(isHovered ? 1.02 : 1.0)
            .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        }
        .buttonStyle(.plain)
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
            withAnimation(.spring(response: 0.20, dampingFraction: 0.85)) {
                isHovered = hovering
            }
        }
        .help(tileTooltip)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(item.title)，\(item.kind.displayName)")
    }

    @ViewBuilder
    private func tileCaption(tokens: EdgeSkinTokens, emerald: Color, errorColor: Color) -> some View {
        if isMissingFile {
            Text("缺失")
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(errorColor)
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
        } else {
            Text(item.kind.shortBadge)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(tokens.tertiaryText)
                .lineLimit(1)
        }
    }

    private var tileTooltip: String {
        let base: String = {
            if activeSessionsCount > 0 {
                return "\(item.title) · \(activeSessionsCount) 个活跃会话\n\(item.subtitleText)"
            }
            return "\(item.title)\n\(item.subtitleText)"
        }()
        if let handoff = item.handoff {
            return "\(base)\n\n\(EdgePinnedHandoffFormatter.tooltipDetails(for: handoff))"
        }
        return base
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

    private func handlePrimaryTap() {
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
    let onEdit: () -> Void
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void
    let onUnpin: () -> Void

    var body: some View {
        Button("快捷复制", action: onQuickCopy)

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
