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

enum EdgeAccountColorBar {
    private static let hues: [Double] = [
        0.60, 0.10, 0.73, 0.49, 0.91, 0.02, 0.64,
        0.53, 0.13, 0.80, 0.96, 0.07, 0.57, 0.68,
    ]

    static func hues(for accountIDs: [String]) -> [String: Double] {
        var available = Set(hues.indices)
        var result: [String: Double] = [:]
        // Assign in identity order so searching and reordering do not change the colors.
        for id in Set(accountIDs).sorted() {
            let hash = id.utf8.reduce(UInt64(0xcbf29ce484222325)) { hash, byte in
                (hash ^ UInt64(byte)) &* 0x100000001b3
            }
            let preferred = Int(hash % UInt64(hues.count))
            let slot = hues.indices.lazy.map { (preferred + $0) % hues.count }
                .first(where: available.contains) ?? preferred
            available.remove(slot)
            result[id] = hues[slot]
        }
        return result
    }

    static func color(hue: Double, isDark: Bool) -> Color {
        Color(hue: hue, saturation: isDark ? 0.55 : 0.76, brightness: isDark ? 1 : 0.65)
    }
}

struct EdgeMultiHomeLaunchLabel: View {
    let title: String
    let status: EdgeMultiHomeRunState
    let isInstalled: Bool
    let tokens: EdgeSkinTokens

    var statusText: String {
        guard isInstalled else { return "未安装" }
        switch status {
        case .running: return "正在运行"
        case .stopped: return "未运行"
        case .unknown: return "状态未确认"
        }
    }

    var body: some View {
        HStack(spacing: 3) {
            statusMark
                .frame(width: 5, height: 5)
                .accessibilityHidden(true)
            Text(title)
                .font(.system(size: 9, weight: .semibold))
                .lineLimit(1)
        }
        .fixedSize(horizontal: true, vertical: false)
        .foregroundStyle(isInstalled ? tokens.accent : tokens.tertiaryText)
        .padding(.horizontal, 5)
        .padding(.vertical, 3)
        .background(
            Capsule(style: .continuous)
                .fill(isInstalled ? tokens.accent.opacity(tokens.isDark ? 0.16 : 0.11) : tokens.subtleSurface)
        )
        .opacity(isInstalled ? 1 : 0.55)
    }

    @ViewBuilder
    private var statusMark: some View {
        if !isInstalled {
            Capsule().fill(tokens.tertiaryText).frame(width: 4, height: 1)
        } else {
            switch status {
            case .running:
                Circle().fill(EdgeLiveRunningDot.emeraldColor(isDark: tokens.isDark))
            case .stopped:
                Circle().strokeBorder(tokens.tertiaryText, lineWidth: 1)
            case .unknown:
                Text("?")
                    .font(.system(size: 7, weight: .semibold))
                    .foregroundStyle(tokens.tertiaryText)
            }
        }
    }
}

@MainActor
internal enum EdgeAgentQuotasExtensionBridge {
    static func makeFetcher(
        extensionManager: EdgeExtensionManager
    ) -> EdgeAccountQuotaStore.AgentQuotasLiveFetcher {
        { forceRefresh in
            guard let item = extensionManager.item(for: "agent-quotas"),
                  item.isTrusted else {
                return nil
            }
            let params: [String: Any] = forceRefresh ? ["force": true] : [:]
            guard let raw = try? await extensionManager.invoke(
                extensionID: "agent-quotas",
                actionID: "full-snapshot",
                params: params
            ) else {
                return nil
            }
            return try? JSONSerialization.data(withJSONObject: raw, options: [])
        }
    }
}

@MainActor
internal struct EdgeFusedAIAgentProviderListView: View {
    let allProviders: [EdgeMultiHomeProviderGroup]
    let filteredProviders: [EdgeMultiHomeProviderGroup]
    let runtimeStatus: EdgeMultiHomeRuntimeSnapshot
    let isPanelVisible: Bool
    let side: EdgeDockSide
    @ObservedObject var preferences: EdgeDeckPreferences
    @ObservedObject var runningAppsMonitor: EdgeRunningAppsMonitor
    @ObservedObject var extensionManager: EdgeExtensionManager
    @ObservedObject var appDropCoordinator: EdgeAppDropTargetCoordinator
    @ObservedObject var quotaStore: EdgeAccountQuotaStore
    let onStatusNotice: @MainActor (String) -> Void

    private struct AttentionSyncKey: Equatable {
        let isPanelVisible: Bool
        let accountIDs: [String]
        let runningAccountIDs: Set<String>
        let pinnedAccountIDs: [String]
        let adaptiveEnabled: Bool
    }

    private var visibleAccountPairs: [(provider: EdgeMultiHomeProviderGroup, account: EdgeMultiHomeAccountEntry)] {
        filteredProviders.flatMap { provider in
            let ordered = EdgeAccountQuotaAttentionEngine.orderedAccounts(
                for: provider.accounts,
                pinnedOrder: preferences.pinnedQuotaAccountIDs
            )
            return ordered.map { (provider: provider, account: $0) }
        }
    }

    private var attentionSyncKey: AttentionSyncKey {
        AttentionSyncKey(
            isPanelVisible: isPanelVisible,
            accountIDs: visibleAccountPairs.map(\.account.id),
            runningAccountIDs: runtimeStatus.allRunningAccountIDs,
            pinnedAccountIDs: preferences.pinnedQuotaAccountIDs,
            adaptiveEnabled: preferences.adaptiveQuotaAutoExpandEnabled
        )
    }

    var body: some View {
        let accountIDs = allProviders.filter(\.isMultiAccount).flatMap { $0.accounts.map(\.id) }
        let accountHues = EdgeAccountColorBar.hues(for: accountIDs)
        VStack(alignment: .leading, spacing: 5) {
            ForEach(filteredProviders) { provider in
                EdgeFusedAIAgentProviderCard(
                    provider: provider,
                    accountHues: accountHues,
                    runtimeStatus: runtimeStatus,
                    side: side,
                    preferences: preferences,
                    runningAppsMonitor: runningAppsMonitor,
                    extensionManager: extensionManager,
                    appDropCoordinator: appDropCoordinator,
                    expandedAccountIDs: $quotaStore.expandedAccountIDs,
                    quotaStore: quotaStore,
                    onStatusNotice: onStatusNotice
                )
            }
        }
        .task(id: attentionSyncKey) {
            guard isPanelVisible else { return }
            let pairs = visibleAccountPairs
            guard !pairs.isEmpty else { return }
            quotaStore.recomputeAttention(
                accountIDs: pairs.map(\.account.id),
                pinnedAccountIDs: Set(preferences.pinnedQuotaAccountIDs),
                runningAccountIDs: runtimeStatus.allRunningAccountIDs,
                usageLedger: preferences.quotaAccountUsageLedger,
                adaptiveEnabled: preferences.adaptiveQuotaAutoExpandEnabled
            )
            await quotaStore.refreshExpandedAccountsBounded(
                pairs: pairs,
                force: false,
                agentQuotasFetcher: EdgeAgentQuotasExtensionBridge.makeFetcher(extensionManager: extensionManager)
            )
        }
    }
}

@MainActor
internal struct EdgeFusedAIAgentProviderCard: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    let provider: EdgeMultiHomeProviderGroup
    let accountHues: [String: Double]
    let runtimeStatus: EdgeMultiHomeRuntimeSnapshot
    let side: EdgeDockSide
    @ObservedObject var preferences: EdgeDeckPreferences
    @ObservedObject var runningAppsMonitor: EdgeRunningAppsMonitor
    @ObservedObject var extensionManager: EdgeExtensionManager
    @ObservedObject var appDropCoordinator: EdgeAppDropTargetCoordinator
    @Binding var expandedAccountIDs: Set<String>
    @ObservedObject var quotaStore: EdgeAccountQuotaStore
    let onStatusNotice: @MainActor (String) -> Void

    @State private var isExpanded: Bool = true
    @State private var isHovered: Bool = false

    init(
        provider: EdgeMultiHomeProviderGroup,
        accountHues: [String: Double],
        runtimeStatus: EdgeMultiHomeRuntimeSnapshot,
        side: EdgeDockSide,
        preferences: EdgeDeckPreferences = .shared,
        runningAppsMonitor: EdgeRunningAppsMonitor,
        extensionManager: EdgeExtensionManager,
        appDropCoordinator: EdgeAppDropTargetCoordinator,
        expandedAccountIDs: Binding<Set<String>>,
        quotaStore: EdgeAccountQuotaStore,
        onStatusNotice: @escaping @MainActor (String) -> Void
    ) {
        self.provider = provider
        self.accountHues = accountHues
        self.runtimeStatus = runtimeStatus
        self.side = side
        self._preferences = ObservedObject(wrappedValue: preferences)
        self._runningAppsMonitor = ObservedObject(wrappedValue: runningAppsMonitor)
        self._extensionManager = ObservedObject(wrappedValue: extensionManager)
        self._appDropCoordinator = ObservedObject(wrappedValue: appDropCoordinator)
        self._expandedAccountIDs = expandedAccountIDs
        self._quotaStore = ObservedObject(wrappedValue: quotaStore)
        self.onStatusNotice = onStatusNotice
    }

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

    private var orderedProviderAccounts: [EdgeMultiHomeAccountEntry] {
        EdgeAccountQuotaAttentionEngine.orderedAccounts(
            for: provider.accounts,
            pinnedOrder: preferences.pinnedQuotaAccountIDs
        )
    }

    private func singleAccountRow(account: EdgeMultiHomeAccountEntry) -> some View {
        let badge = sessionBadge
        let activeCount = badge?.activeSessions ?? 0
        let emerald = EdgeLiveRunningDot.emeraldColor(isDark: tokens.isDark)
        let isAccountExpanded = expandedAccountIDs.contains(account.id)
        let isPinned = preferences.isQuotaAccountPinned(account.id)
        let isAutoExpanded = quotaStore.isAutoExpanded(account.id)
        let accountHue = accountHues[account.id]
        let abbreviatedPath = (account.effectiveCLIHomePath as NSString).abbreviatingWithTildeInPath

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                Button {
                    handleAccountRowPrimaryTap(account)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: isAccountExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(isPinned ? tokens.accent : tokens.tertiaryText)
                            .frame(width: 14, height: 26)

                        EdgePinnedItemBadgeIcon(
                            item: syntheticBadgeItem,
                            isAvailable: provider.primaryInstalledAppPath != nil || provider.cliExecutablePath != nil,
                            isRunning: isAnyAppRunning,
                            sessionBadge: badge,
                            size: 32
                        )

                        VStack(alignment: .leading, spacing: 1.5) {
                            HStack(spacing: 4) {
                                Text(provider.displayName)
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(tokens.primaryText)
                                    .lineLimit(1)
                                if isPinned {
                                    Image(systemName: "pin.fill")
                                        .font(.system(size: 8, weight: .semibold))
                                        .foregroundStyle(tokens.accent)
                                        .accessibilityHidden(true)
                                }
                            }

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
                .help(isAccountExpanded
                    ? "点击收起「\(provider.displayName)」额度明细 · 按住 ⌥ 单击在访达打开目录"
                    : "点击展开「\(provider.displayName)」额度明细 · 按住 ⌥ 单击在访达打开目录")
                .accessibilityLabel("\(provider.displayName) 额度明细")
                .accessibilityValue(Text(isAccountExpanded ? "已展开" : "已收起"))
                .accessibilityIdentifier("edgedeck.dock.account.toggle.\(account.id)")

                inlineLaunchCapsules(for: account)
            }
            .padding(.leading, 6)
            .padding(.trailing, 8)
            .padding(.vertical, 6)

            if isAccountExpanded {
                Divider()
                    .overlay(tokens.effectiveHairline)
                    .padding(.leading, 26)
                    .padding(.trailing, 8)

                EdgeAccountQuotaDetailView(
                    accountName: account.name,
                    snapshot: quotaStore.snapshot(for: account.id),
                    isLoading: quotaStore.isLoading(account.id),
                    accountHue: accountHue,
                    isPinned: isPinned,
                    isAutoExpanded: isAutoExpanded,
                    finderPathHint: abbreviatedPath,
                    onTogglePin: {
                        toggleAccountPin(account)
                    },
                    onRevealInFinder: {
                        revealAccountInFinder(account)
                    },
                    onRefresh: {
                        preferences.recordQuotaAccountInteraction(account.id, weight: 0.5)
                        loadQuota(for: account, force: true)
                    }
                )
                .padding(.leading, 26)
                .padding(.trailing, 8)
                .padding(.vertical, 7)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isHovered ? tokens.hoverSurface : tokens.subtleSurface.opacity(isPinned ? 0.72 : 0.58))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(isPinned ? tokens.accent.opacity(tokens.isDark ? 0.28 : 0.20) : .clear, lineWidth: 0.65)
        )
        .contextMenu {
            accountContextMenuItems(for: account, abbreviatedPath: abbreviatedPath)
        }
        .edgeAppDropTarget(
            dropTargetDescriptor,
            coordinator: appDropCoordinator,
            style: .listRow,
            cornerRadius: 10
        )
        .onHover { isHovered = $0 }
        .accessibilityIdentifier("edgedeck.dock.fusedagent.\(provider.providerKey)")
    }

    private var allProviderAccountsExpanded: Bool {
        !provider.accounts.isEmpty && provider.accounts.allSatisfy { expandedAccountIDs.contains($0.id) }
    }

    private func toggleAllProviderAccounts() {
        let accounts = orderedProviderAccounts
        let ids = accounts.map(\.id)
        let pinnedSet = Set(preferences.pinnedQuotaAccountIDs)
        var outcome: (expandedIDsToLoad: [String], keptPinnedCount: Int) = ([], 0)
        withAnimation(.easeOut(duration: 0.16)) {
            outcome = quotaStore.toggleBulkAccounts(ids, pinnedAccountIDs: pinnedSet)
        }
        if outcome.keptPinnedCount > 0 {
            onStatusNotice("已收起临时额度，保留 \(outcome.keptPinnedCount) 个固定额度")
        }
        if !outcome.expandedIDsToLoad.isEmpty {
            let pairs = accounts.map { (provider: provider, account: $0) }
            Task { @MainActor in
                await quotaStore.refreshExpandedAccountsBounded(
                    pairs: pairs,
                    force: false,
                    agentQuotasFetcher: EdgeAgentQuotasExtensionBridge.makeFetcher(extensionManager: extensionManager)
                )
            }
        }
    }

    private var multiAccountParentAndChildren: some View {
        let badge = sessionBadge
        let activeCount = badge?.activeSessions ?? 0
        let emerald = EdgeLiveRunningDot.emeraldColor(isDark: tokens.isDark)

        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Button {
                    withAnimation(.easeOut(duration: 0.16)) {
                        isExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 7) {
                        EdgePinnedItemBadgeIcon(
                            item: syntheticBadgeItem,
                            isAvailable: provider.primaryInstalledAppPath != nil || provider.cliExecutablePath != nil,
                            isRunning: isAnyAppRunning,
                            sessionBadge: badge,
                            size: 32
                        )

                        VStack(alignment: .leading, spacing: 1.5) {
                            HStack(spacing: 4) {
                                Text(provider.displayName)
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(tokens.primaryText)
                                    .lineLimit(1)
                                    .layoutPriority(1)

                                Text("\(provider.accounts.count) 账号")
                                    .font(.system(size: 9, weight: .semibold, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(tokens.accent)
                                    .fixedSize(horizontal: true, vertical: false)
                                    .padding(.horizontal, 4.5)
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

                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if isExpanded {
                    Button {
                        toggleAllProviderAccounts()
                    } label: {
                        HStack(spacing: 2) {
                            Image(systemName: allProviderAccountsExpanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: 7, weight: .bold))
                            Text(allProviderAccountsExpanded ? "收起" : "展开")
                                .font(.system(size: 8.5, weight: .semibold))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .foregroundStyle(allProviderAccountsExpanded ? tokens.accent : tokens.secondaryText)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2.5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(allProviderAccountsExpanded ? tokens.accent.opacity(tokens.isDark ? 0.16 : 0.11) : tokens.subtleSurface)
                        )
                    }
                    .buttonStyle(.plain)
                    .help(allProviderAccountsExpanded
                        ? "一键收起「\(provider.displayName)」全部账号额度"
                        : "一键展开「\(provider.displayName)」全部账号额度")
                    .accessibilityLabel(allProviderAccountsExpanded
                        ? "收起 \(provider.displayName) 全部账号额度"
                        : "展开 \(provider.displayName) 全部账号额度")
                    .accessibilityIdentifier("edgedeck.dock.provider.toggleAll.\(provider.providerKey)")
                }

                Button {
                    withAnimation(.easeOut(duration: 0.16)) {
                        isExpanded.toggle()
                    }
                } label: {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(tokens.tertiaryText)
                        .frame(width: 14, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(isExpanded ? "收起「\(provider.displayName)」账号列表" : "展开「\(provider.displayName)」账号列表")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isHovered ? tokens.hoverSurface : tokens.subtleSurface.opacity(0.66))
            )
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
                    ForEach(orderedProviderAccounts) { account in
                        indentedAccountChildRow(account)
                    }
                }
            }
        }
    }

    private func indentedAccountChildRow(_ account: EdgeMultiHomeAccountEntry) -> some View {
        let hue = accountHues[account.id]
        let barColor = hue.map {
            EdgeAccountColorBar.color(hue: $0, isDark: tokens.isDark)
        } ?? tokens.accent
        let isAccountExpanded = expandedAccountIDs.contains(account.id)
        let isPinned = preferences.isQuotaAccountPinned(account.id)
        let isAutoExpanded = quotaStore.isAutoExpanded(account.id)
        let effectiveCLIPath = account.effectiveCLIHomePath
        let abbreviatedEffectiveCLIPath = (effectiveCLIPath as NSString).abbreviatingWithTildeInPath

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                Button {
                    handleAccountRowPrimaryTap(account)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: isAccountExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(isPinned ? tokens.accent : tokens.tertiaryText)
                            .frame(width: 16, height: 26)

                        Capsule()
                            .fill(barColor)
                            .frame(width: 3, height: 22)
                            .accessibilityHidden(true)

                        VStack(alignment: .leading, spacing: 0.5) {
                            HStack(spacing: 4) {
                                Text(account.name)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(tokens.primaryText)
                                    .lineLimit(1)
                                if isPinned {
                                    Image(systemName: "pin.fill")
                                        .font(.system(size: 7.5, weight: .semibold))
                                        .foregroundStyle(tokens.accent)
                                        .accessibilityHidden(true)
                                }
                                if account.usesCodexHomeEnv {
                                    Text("CODEX_HOME")
                                        .font(.system(size: 8, weight: .bold, design: .monospaced))
                                        .foregroundStyle(tokens.accent)
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                        .padding(.horizontal, 4)
                                        .padding(.vertical, 0.5)
                                        .background(Capsule().fill(tokens.accent.opacity(tokens.isDark ? 0.16 : 0.10)))
                                }
                            }
                            if account.isHarvisLinked {
                                Text("HarvisBar 已同步")
                                    .font(.system(size: 9, weight: .medium))
                                    .foregroundStyle(tokens.accent.opacity(tokens.isDark ? 0.88 : 0.82))
                                    .lineLimit(1)
                            } else {
                                Text(account.displayPath)
                                    .font(.system(size: 9, design: .monospaced))
                                    .foregroundStyle(tokens.tertiaryText)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(isAccountExpanded
                    ? "点击收起「\(account.name)」额度明细 · 按住 ⌥ 单击在访达打开：\(abbreviatedEffectiveCLIPath)"
                    : "点击展开「\(account.name)」额度明细 · 按住 ⌥ 单击在访达打开：\(abbreviatedEffectiveCLIPath)")
                .accessibilityLabel("\(account.name) 额度明细")
                .accessibilityValue(Text(isAccountExpanded ? "已展开" : "已收起"))
                .accessibilityIdentifier("edgedeck.dock.account.toggle.\(account.id)")

                inlineLaunchCapsules(for: account)
            }
            .padding(.leading, 5)
            .padding(.trailing, 7)
            .padding(.vertical, 4)

            if isAccountExpanded {
                Divider()
                    .overlay(tokens.effectiveHairline)
                    .padding(.leading, 26)
                    .padding(.trailing, 8)

                EdgeAccountQuotaDetailView(
                    accountName: account.name,
                    snapshot: quotaStore.snapshot(for: account.id),
                    isLoading: quotaStore.isLoading(account.id),
                    accountHue: hue,
                    isPinned: isPinned,
                    isAutoExpanded: isAutoExpanded,
                    finderPathHint: abbreviatedEffectiveCLIPath,
                    onTogglePin: {
                        toggleAccountPin(account)
                    },
                    onRevealInFinder: {
                        revealAccountInFinder(account)
                    },
                    onRefresh: {
                        preferences.recordQuotaAccountInteraction(account.id, weight: 0.5)
                        loadQuota(for: account, force: true)
                    }
                )
                .padding(.leading, 26)
                .padding(.trailing, 8)
                .padding(.vertical, 7)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(tokens.subtleSurface.opacity(isPinned ? 0.62 : 0.44))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(isPinned ? tokens.accent.opacity(tokens.isDark ? 0.28 : 0.20) : .clear, lineWidth: 0.65)
        )
        .contextMenu {
            accountContextMenuItems(for: account, abbreviatedPath: abbreviatedEffectiveCLIPath)
        }
    }

    @ViewBuilder
    private func accountContextMenuItems(
        for account: EdgeMultiHomeAccountEntry,
        abbreviatedPath: String
    ) -> some View {
        let isPinned = preferences.isQuotaAccountPinned(account.id)
        Button {
            toggleAccountPin(account)
        } label: {
            Label(
                isPinned ? "取消固定额度" : "固定额度（置顶常驻）",
                systemImage: isPinned ? "pin.slash" : "pin.fill"
            )
        }

        Button {
            revealAccountInFinder(account)
        } label: {
            Label("在访达中显示目录", systemImage: "folder")
        }

        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(account.effectiveCLIHomePath, forType: .string)
            onStatusNotice("已复制目录路径：\(abbreviatedPath)")
        } label: {
            Label("复制目录路径", systemImage: "doc.on.doc")
        }

        Button {
            if !expandedAccountIDs.contains(account.id) {
                withAnimation(.easeOut(duration: 0.16)) {
                    _ = quotaStore.toggleAccountExpansion(account.id)
                }
            }
            preferences.recordQuotaAccountInteraction(account.id, weight: 0.5)
            loadQuota(for: account, force: true)
        } label: {
            Label("立即刷新额度", systemImage: "arrow.clockwise")
        }

        Divider()

        Toggle(isOn: $preferences.adaptiveQuotaAutoExpandEnabled) {
            Label("智能自动展开常用额度", systemImage: "sparkles")
        }
    }

    private func handleAccountRowPrimaryTap(_ account: EdgeMultiHomeAccountEntry) {
        if NSEvent.modifierFlags.contains(.option) {
            revealAccountInFinder(account)
            return
        }
        toggleAccountExpansion(account)
    }

    private func revealAccountInFinder(_ account: EdgeMultiHomeAccountEntry) {
        let path = account.effectiveCLIHomePath
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
        let display = (path as NSString).abbreviatingWithTildeInPath
        onStatusNotice("已在访达中打开：\(display)")
    }

    private func toggleAccountPin(_ account: EdgeMultiHomeAccountEntry) {
        let nowPinned: Bool = withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
            let pinned = preferences.togglePinnedQuotaAccount(account.id)
            quotaStore.applyPinnedState(account.id, isPinned: pinned)
            return pinned
        }
        if nowPinned {
            preferences.recordQuotaAccountInteraction(account.id, weight: 1.0)
            loadQuota(for: account, force: false)
            onStatusNotice("已固定「\(account.name)」额度：跨重启常驻并置顶")
        } else {
            onStatusNotice("已取消固定「\(account.name)」额度")
        }
    }

    private func toggleAccountExpansion(_ account: EdgeMultiHomeAccountEntry) {
        var didExpand = false
        withAnimation(.easeOut(duration: 0.16)) {
            didExpand = quotaStore.toggleAccountExpansion(account.id)
        }
        if didExpand {
            preferences.recordQuotaAccountInteraction(account.id, weight: 0.75)
            loadQuota(for: account, force: false)
        }
    }

    private func loadQuota(for account: EdgeMultiHomeAccountEntry, force: Bool) {
        Task { @MainActor in
            await quotaStore.loadIfNeeded(
                for: account,
                provider: provider,
                force: force,
                agentQuotasFetcher: EdgeAgentQuotasExtensionBridge.makeFetcher(extensionManager: extensionManager)
            )
        }
    }

    private func inlineLaunchCapsules(for account: EdgeMultiHomeAccountEntry) -> some View {
        let cliInstalled = provider.cliExecutablePath != nil
        let cliLabel = EdgeMultiHomeLaunchLabel(
            title: provider.cliLabel,
            status: runtimeStatus.cliStatus(for: account),
            isInstalled: cliInstalled,
            tokens: tokens
        )
        return HStack(spacing: 3) {
            Button {
                guard let cliPath = provider.cliExecutablePath else { return }
                do {
                    try EdgeMultiHomeAgentService.launchCLI(account: account, cliExecutablePath: cliPath)
                    preferences.recordQuotaAccountInteraction(account.id, weight: 1.5)
                    onStatusNotice("已在终端拉起 \(provider.cliBinaryName)（\(account.name)）")
                } catch {
                    onStatusNotice(error.localizedDescription)
                }
            } label: {
                cliLabel
            }
            .buttonStyle(.plain)
            .disabled(!cliInstalled)
            .accessibilityLabel("\(account.name) \(provider.cliLabel)")
            .accessibilityValue(Text(cliLabel.statusText))
            .help(cliInstalled
                ? "\(cliLabel.statusText) · 使用账号「\(account.name)」拉起 \(provider.cliBinaryName)"
                : "未检测到 \(provider.cliBinaryName) 命令行工具")

            ForEach(provider.appTargets) { appTarget in
                let installed = appTarget.isInstalled
                let appLabel = EdgeMultiHomeLaunchLabel(
                    title: appTarget.label,
                    status: runtimeStatus.appStatus(for: account, target: appTarget),
                    isInstalled: installed,
                    tokens: tokens
                )
                Button {
                    do {
                        try EdgeMultiHomeAgentService.launchApp(account: account, appTarget: appTarget)
                        preferences.recordQuotaAccountInteraction(account.id, weight: 1.5)
                        onStatusNotice("已拉起 \(appTarget.label == "APP" ? provider.displayName : appTarget.label)（\(account.name)）")
                    } catch {
                        onStatusNotice(error.localizedDescription)
                    }
                } label: {
                    appLabel
                }
                .buttonStyle(.plain)
                .disabled(!installed)
                .accessibilityLabel("\(account.name) \(appTarget.label)")
                .accessibilityValue(Text(appLabel.statusText))
                .help(installed
                    ? "\(appLabel.statusText) · 使用账号「\(account.name)」独立多开 \(appTarget.label)"
                    : "未安装对应桌面应用")
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }
}
