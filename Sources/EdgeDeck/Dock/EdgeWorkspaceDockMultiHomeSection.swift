import AppKit
import EdgeDeckCore
import SwiftUI

// MARK: - Legacy Multi-Home Snapshot Parser (Preserved for Backward Compatibility & Unit Tests)

public struct EdgeLeftDockMultiHomeAccount: Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let homeSummary: String
    public let action: String?
    public let params: [String: String]?
    public let buttons: [EdgeExtensionCardRowButton]

    public init(
        id: String,
        name: String,
        homeSummary: String,
        action: String? = nil,
        params: [String: String]? = nil,
        buttons: [EdgeExtensionCardRowButton] = []
    ) {
        self.id = id
        self.name = name
        self.homeSummary = homeSummary
        self.action = action
        self.params = params
        self.buttons = buttons
    }
}

public struct EdgeLeftDockMultiHomeProvider: Equatable, Identifiable, Sendable {
    public let id: String
    public let providerKey: String
    public let name: String
    public let isMultiAccount: Bool
    public let accounts: [EdgeLeftDockMultiHomeAccount]

    public init(
        id: String,
        providerKey: String,
        name: String,
        isMultiAccount: Bool,
        accounts: [EdgeLeftDockMultiHomeAccount]
    ) {
        self.id = id
        self.providerKey = providerKey
        self.name = name
        self.isMultiAccount = isMultiAccount
        self.accounts = accounts
    }
}

public enum EdgeLeftDockMultiHomeParser {
    public static func parse(snapshot: EdgeExtensionCardSnapshot?) -> [EdgeLeftDockMultiHomeProvider] {
        guard let rows = snapshot?.items, !rows.isEmpty else {
            return []
        }

        var providers: [EdgeLeftDockMultiHomeProvider] = []
        var idx = 0

        while idx < rows.count {
            let row = rows[idx]
            if row.kind == "header" {
                let headerKey = providerKey(fromHeaderID: row.id, fallbackName: row.label)
                var children: [EdgeLeftDockMultiHomeAccount] = []
                var cursor = idx + 1
                while cursor < rows.count, rows[cursor].indented == true, rows[cursor].kind != "header" {
                    let child = rows[cursor]
                    children.append(
                        EdgeLeftDockMultiHomeAccount(
                            id: child.id,
                            name: child.label,
                            homeSummary: child.detail ?? "~",
                            action: child.action,
                            params: child.params,
                            buttons: child.buttons ?? []
                        )
                    )
                    cursor += 1
                }
                if !children.isEmpty {
                    providers.append(
                        EdgeLeftDockMultiHomeProvider(
                            id: row.id,
                            providerKey: headerKey,
                            name: row.label,
                            isMultiAccount: true,
                            accounts: children
                        )
                    )
                }
                idx = cursor
                continue
            }

            let flatKey = providerKey(fromAccountID: row.id, fallbackName: row.label)
            let flatAccount = EdgeLeftDockMultiHomeAccount(
                id: row.id,
                name: row.label,
                homeSummary: row.detail ?? "~",
                action: row.action,
                params: row.params,
                buttons: row.buttons ?? []
            )
            providers.append(
                EdgeLeftDockMultiHomeProvider(
                    id: row.id,
                    providerKey: flatKey,
                    name: row.label,
                    isMultiAccount: false,
                    accounts: [flatAccount]
                )
            )
            idx += 1
        }

        return providers
    }

    private static func providerKey(fromHeaderID id: String, fallbackName: String) -> String {
        if id.hasPrefix("hdr-") {
            return String(id.dropFirst(4)).lowercased()
        }
        return fallbackName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func providerKey(fromAccountID id: String, fallbackName: String) -> String {
        if id.hasPrefix("acct-") {
            let rest = String(id.dropFirst(5))
            if let dash = rest.firstIndex(of: "-") {
                return String(rest[..<dash]).lowercased()
            }
            return rest.lowercased()
        }
        return fallbackName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

// MARK: - In-Place Fused AI Agent Provider Card (1+1 > 2 inside "AI 智能体" Group)

@MainActor
internal struct EdgeFusedAIAgentProviderCard: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    let provider: EdgeMultiHomeProviderGroup
    let side: EdgeDockSide
    @ObservedObject var runningAppsMonitor: EdgeRunningAppsMonitor
    @ObservedObject var extensionManager: EdgeExtensionManager
    @ObservedObject var appDropCoordinator: EdgeAppDropTargetCoordinator
    let onStatusNotice: @MainActor (String) -> Void

    @State private var isExpanded: Bool = true
    @State private var isHovered: Bool = false

    private var tokens: EdgeSkinTokens {
        EdgeChromePalette.tokens(for: appearanceMode, activeSkin: activeSkin, colorScheme: colorScheme)
    }

    private var syntheticBadgeItem: EdgePinnedItem {
        if let appPath = provider.primaryInstalledAppPath {
            return EdgePinnedItem(
                kind: .application,
                title: provider.displayName,
                target: appPath,
                side: side,
                groupTag: "ai-agent"
            )
        }
        return EdgePinnedItem(
            kind: .cliAgent,
            title: provider.displayName,
            target: provider.cliExecutablePath ?? "/usr/bin/env",
            iconSymbol: "terminal.fill",
            side: side,
            groupTag: "ai-agent"
        )
    }

    private var dropTargetDescriptor: EdgeAppDropTargetDescriptor? {
        if let firstInstalled = provider.appTargets.first(where: { $0.isInstalled && $0.bundlePath != nil }),
           let appPath = firstInstalled.bundlePath {
            return EdgeAppDropTargetDescriptor(
                id: "fused-agent-\(provider.providerKey)",
                appName: provider.displayName,
                appPath: appPath,
                bundleIdentifier: firstInstalled.bundleIdentifier
            )
        }
        if let appPath = provider.primaryInstalledAppPath {
            let bid = Bundle(url: URL(fileURLWithPath: appPath))?.bundleIdentifier
            return EdgeAppDropTargetDescriptor(
                id: "fused-agent-\(provider.providerKey)",
                appName: provider.displayName,
                appPath: appPath,
                bundleIdentifier: bid
            )
        }
        return nil
    }

    private var isAnyAppRunning: Bool {
        provider.appTargets.contains { target in
            guard let path = target.bundlePath else { return false }
            return runningAppsMonitor.isRunning(appPath: path, bundleIdentifier: target.bundleIdentifier)
        }
    }

    private var sessionBadge: EdgeExtensionAppBadge? {
        if let direct = extensionManager.activeSessionBadge(for: syntheticBadgeItem) {
            return direct
        }
        for target in provider.appTargets {
            guard let path = target.bundlePath else { continue }
            let probe = EdgePinnedItem(kind: .application, title: target.label, target: path, side: side)
            if let hit = extensionManager.activeSessionBadge(for: probe) {
                return hit
            }
        }
        return nil
    }

    private var subtitleLine: String {
        let activeCount = sessionBadge?.activeSessions ?? 0
        let pathDisplay: String = {
            if let appPath = provider.primaryInstalledAppPath {
                return (appPath as NSString).abbreviatingWithTildeInPath
            }
            if let cliPath = provider.cliExecutablePath {
                return (cliPath as NSString).abbreviatingWithTildeInPath
            }
            return "~"
        }()
        if activeCount > 0 {
            return "● \(activeCount) 活跃 · \(pathDisplay)"
        }
        return pathDisplay
    }

    var body: some View {
        if provider.isMultiAccount {
            multiAccountParentAndChildren
        } else if let single = provider.accounts.first {
            singleAccountRow(account: single)
        }
    }

    private func singleAccountRow(account: EdgeMultiHomeAccountEntry) -> some View {
        let badge = sessionBadge
        let activeCount = badge?.activeSessions ?? 0
        let emerald = EdgeLiveRunningDot.emeraldColor(isDark: tokens.isDark)

        return HStack(spacing: 9) {
            Button {
                handlePrimaryTap(account: account)
            } label: {
                HStack(spacing: 9) {
                    EdgePinnedItemBadgeIcon(
                        item: syntheticBadgeItem,
                        isAvailable: provider.primaryInstalledAppPath != nil || provider.cliExecutablePath != nil,
                        isRunning: isAnyAppRunning,
                        sessionBadge: badge,
                        size: 32
                    )

                    VStack(alignment: .leading, spacing: 1.5) {
                        Text(provider.displayName)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(tokens.primaryText)
                            .lineLimit(1)

                        Text(subtitleLine)
                            .font(.system(size: 10, weight: activeCount > 0 ? .medium : .regular))
                            .foregroundStyle(activeCount > 0 ? emerald : tokens.tertiaryText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("点击启动 \(provider.displayName)")

            inlineLaunchCapsules(for: account)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isHovered ? tokens.hoverSurface : tokens.subtleSurface.opacity(0.58))
        )
        .edgeAppDropTarget(
            dropTargetDescriptor,
            coordinator: appDropCoordinator,
            style: .listRow,
            cornerRadius: 10
        )
        .onHover { isHovered = $0 }
        .accessibilityIdentifier("edgedeck.dock.fusedagent.\(provider.providerKey)")
    }

    private var multiAccountParentAndChildren: some View {
        let badge = sessionBadge
        let activeCount = badge?.activeSessions ?? 0
        let emerald = EdgeLiveRunningDot.emeraldColor(isDark: tokens.isDark)

        return VStack(alignment: .leading, spacing: 3) {
            Button {
                withAnimation(.easeOut(duration: 0.16)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 9) {
                    EdgePinnedItemBadgeIcon(
                        item: syntheticBadgeItem,
                        isAvailable: provider.primaryInstalledAppPath != nil || provider.cliExecutablePath != nil,
                        isRunning: isAnyAppRunning,
                        sessionBadge: badge,
                        size: 32
                    )

                    VStack(alignment: .leading, spacing: 1.5) {
                        HStack(spacing: 5) {
                            Text(provider.displayName)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(tokens.primaryText)
                                .lineLimit(1)

                            Text("\(provider.accounts.count) 账号")
                                .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(tokens.accent)
                                .padding(.horizontal, 5.5)
                                .padding(.vertical, 1)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(tokens.accent.opacity(tokens.isDark ? 0.16 : 0.10))
                                )
                        }

                        Text(subtitleLine)
                            .font(.system(size: 10, weight: activeCount > 0 ? .medium : .regular))
                            .foregroundStyle(activeCount > 0 ? emerald : tokens.tertiaryText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    Spacer(minLength: 4)

                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(tokens.tertiaryText)
                        .frame(width: 16)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(isHovered ? tokens.hoverSurface : tokens.subtleSurface.opacity(0.66))
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .edgeAppDropTarget(
                dropTargetDescriptor,
                coordinator: appDropCoordinator,
                style: .listRow,
                cornerRadius: 10
            )
            .onHover { isHovered = $0 }
            .accessibilityIdentifier("edgedeck.dock.fusedagent.\(provider.providerKey)")

            if isExpanded {
                VStack(alignment: .leading, spacing: 2.5) {
                    ForEach(provider.accounts) { account in
                        indentedAccountChildRow(account)
                    }
                }
            }
        }
    }

    private func indentedAccountChildRow(_ account: EdgeMultiHomeAccountEntry) -> some View {
        HStack(spacing: 6) {
            Text("└")
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(tokens.tertiaryText)
                .frame(width: 11)

            RoundedRectangle(cornerRadius: 1, style: .continuous)
                .fill(tokens.accent.opacity(0.45))
                .frame(width: 2, height: 22)

            Button {
                NSWorkspace.shared.open(URL(fileURLWithPath: account.accountPath))
            } label: {
                VStack(alignment: .leading, spacing: 0.5) {
                    HStack(spacing: 4) {
                        Text(account.name)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(tokens.primaryText)
                            .lineLimit(1)
                        if account.usesCodexHomeEnv {
                            Text("CODEX_HOME")
                                .font(.system(size: 8, weight: .bold, design: .monospaced))
                                .foregroundStyle(tokens.accent)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 0.5)
                                .background(Capsule().fill(tokens.accent.opacity(tokens.isDark ? 0.16 : 0.10)))
                        }
                    }
                    Text(account.displayPath)
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundStyle(tokens.tertiaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("点击在访达中查看此账号隔离目录：\(account.displayPath)")

            inlineLaunchCapsules(for: account)
        }
        .padding(.leading, 11)
        .padding(.trailing, 7)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(tokens.subtleSurface.opacity(0.44))
        )
    }

    private func inlineLaunchCapsules(for account: EdgeMultiHomeAccountEntry) -> some View {
        let cliInstalled = provider.cliExecutablePath != nil
        return HStack(spacing: 3) {
            Button {
                guard let cliPath = provider.cliExecutablePath else { return }
                do {
                    try EdgeMultiHomeAgentService.launchCLI(account: account, cliExecutablePath: cliPath)
                    onStatusNotice("已在终端拉起 \(provider.cliBinaryName)（\(account.name)）")
                } catch {
                    onStatusNotice(error.localizedDescription)
                }
            } label: {
                Text(provider.cliLabel)
                    .font(.system(size: 9, weight: .semibold))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .foregroundStyle(cliInstalled ? tokens.accent : tokens.tertiaryText)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(
                        Capsule(style: .continuous)
                            .fill(cliInstalled ? tokens.accent.opacity(tokens.isDark ? 0.16 : 0.11) : tokens.subtleSurface)
                    )
                    .opacity(cliInstalled ? 1.0 : 0.40)
            }
            .buttonStyle(.plain)
            .disabled(!cliInstalled)
            .help(cliInstalled ? "使用账号「\(account.name)」拉起 \(provider.cliBinaryName)" : "未检测到 \(provider.cliBinaryName) 命令行工具")

            ForEach(provider.appTargets) { appTarget in
                let installed = appTarget.isInstalled
                Button {
                    do {
                        try EdgeMultiHomeAgentService.launchApp(account: account, appTarget: appTarget)
                        onStatusNotice("已拉起 \(appTarget.label == "APP" ? provider.displayName : appTarget.label)（\(account.name)）")
                    } catch {
                        onStatusNotice(error.localizedDescription)
                    }
                } label: {
                    Text(appTarget.label)
                        .font(.system(size: 9, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .foregroundStyle(installed ? tokens.accent : tokens.tertiaryText)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(
                            Capsule(style: .continuous)
                                .fill(installed ? tokens.accent.opacity(tokens.isDark ? 0.16 : 0.11) : tokens.subtleSurface)
                        )
                        .opacity(installed ? 1.0 : 0.40)
                }
                .buttonStyle(.plain)
                .disabled(!installed)
                .help(installed ? "使用账号「\(account.name)」独立多开 \(appTarget.label)" : "未安装对应桌面应用")
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func handlePrimaryTap(account: EdgeMultiHomeAccountEntry) {
        if let firstInstalledApp = provider.appTargets.first(where: \.isInstalled) {
            do {
                try EdgeMultiHomeAgentService.launchApp(account: account, appTarget: firstInstalledApp)
                onStatusNotice("已打开 \(provider.displayName)（\(account.name)）")
            } catch {
                onStatusNotice(error.localizedDescription)
            }
            return
        }
        if let cliPath = provider.cliExecutablePath {
            do {
                try EdgeMultiHomeAgentService.launchCLI(account: account, cliExecutablePath: cliPath)
                onStatusNotice("已在终端打开 \(provider.cliBinaryName)（\(account.name)）")
            } catch {
                onStatusNotice(error.localizedDescription)
            }
        }
    }
}
