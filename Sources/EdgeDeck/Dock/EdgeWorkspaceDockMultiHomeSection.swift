import AppKit
import EdgeDeckCore
import SwiftUI

// MARK: - Left Dock Multi-Home Parsed Model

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

// MARK: - Provider Icon Cache (Real Installed macOS App Icon with SF Symbol Fallback)

@MainActor
private final class EdgeMultiHomeAppIconCache {
    static let shared = EdgeMultiHomeAppIconCache()

    private var iconsByProvider: [String: NSImage] = [:]
    private var missingProviders: Set<String> = []

    func appIcon(for providerKey: String) -> NSImage? {
        let key = providerKey.lowercased()
        if let cached = iconsByProvider[key] {
            return cached
        }
        if missingProviders.contains(key) {
            return nil
        }

        let appNames: [String]
        switch key {
        case "google": appNames = ["Antigravity.app", "Gemini.app"]
        case "claude": appNames = ["Claude.app"]
        case "codex": appNames = ["Codex.app", "ChatGPT.app"]
        case "kimi": appNames = ["Kimi.app"]
        case "opencode": appNames = ["OpenCode.app"]
        default: appNames = []
        }

        let userApps = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
        let roots = [URL(fileURLWithPath: "/Applications", isDirectory: true), userApps]
        for root in roots {
            for bundleName in appNames {
                let candidate = root.appendingPathComponent(bundleName, isDirectory: true)
                if FileManager.default.fileExists(atPath: candidate.path) {
                    let icon = NSWorkspace.shared.icon(forFile: candidate.path)
                    icon.size = NSSize(width: 24, height: 24)
                    iconsByProvider[key] = icon
                    return icon
                }
            }
        }
        missingProviders.insert(key)
        return nil
    }

    static func fallbackSymbol(for providerKey: String) -> String {
        switch providerKey.lowercased() {
        case "google": return "sparkles"
        case "claude": return "brain.head.profile"
        case "codex": return "terminal.fill"
        case "kimi": return "moon.stars.fill"
        case "opencode": return "chevron.left.forwardslash.chevron.right"
        default: return "cpu"
        }
    }
}

// MARK: - Left Dock Multi-Home Agent Account Manager Section

internal struct EdgeWorkspaceDockMultiHomeSection: View {
    public static let extensionID = "multi-home-accounts"

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    @ObservedObject var extensionManager: EdgeExtensionManager
    let searchQuery: String
    let onInvokeAction: @MainActor (String, [String: String]) -> Void
    let onRefresh: @MainActor () -> Void
    let onManageHomes: @MainActor () -> Void
    let onTrustExtension: @MainActor () -> Void

    @State private var collapsedProviderIDs: Set<String> = []

    private var tokens: EdgeSkinTokens {
        EdgeChromePalette.tokens(for: appearanceMode, activeSkin: activeSkin, colorScheme: colorScheme)
    }

    private var extensionItem: EdgeExtensionItem? {
        extensionManager.item(for: Self.extensionID)
    }

    private var allProviders: [EdgeLeftDockMultiHomeProvider] {
        EdgeLeftDockMultiHomeParser.parse(snapshot: extensionItem?.cardSnapshot)
    }

    private var filteredProviders: [EdgeLeftDockMultiHomeProvider] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return allProviders }
        return allProviders.compactMap { provider in
            if provider.name.lowercased().contains(q) || provider.providerKey.contains(q) {
                return provider
            }
            let matchingAccounts = provider.accounts.filter {
                $0.name.lowercased().contains(q) || $0.homeSummary.lowercased().contains(q)
            }
            guard !matchingAccounts.isEmpty else { return nil }
            return EdgeLeftDockMultiHomeProvider(
                id: provider.id,
                providerKey: provider.providerKey,
                name: provider.name,
                isMultiAccount: provider.isMultiAccount,
                accounts: matchingAccounts
            )
        }
    }

    var body: some View {
        let queryEmpty = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if let extItem = extensionItem, (!filteredProviders.isEmpty || (!extItem.isTrusted && queryEmpty) || (extItem.isRefreshingCard && queryEmpty)) {
            let totalAccounts = filteredProviders.reduce(0) { $0 + $1.accounts.count }

            VStack(alignment: .leading, spacing: 4) {
                sectionHeader(totalAccounts: totalAccounts, isRefreshing: extItem.isRefreshingCard || extItem.isRunningAction)

                if !extItem.isTrusted {
                    untrustedBanner
                } else if filteredProviders.isEmpty {
                    Text("正在扫描默认与隔离 Home 账号…")
                        .font(.system(size: 11))
                        .foregroundStyle(tokens.tertiaryText)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                } else {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(filteredProviders) { provider in
                            if provider.isMultiAccount {
                                multiAccountGroup(provider)
                            } else if let single = provider.accounts.first {
                                singleAccountFlatRow(provider: provider, account: single)
                            }
                        }
                    }
                }
            }
            .padding(.bottom, 6)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("edgedeck.dock.multihome.section")
        }
    }

    private func sectionHeader(totalAccounts: Int, isRefreshing: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "person.2.badge.key.fill")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(tokens.accent)

            Text("多 Home 智能体")
                .font(.system(size: 11, weight: .semibold))
                .tracking(-0.1)
                .foregroundStyle(tokens.secondaryText)

            if totalAccounts > 0 {
                Text(verbatim: "\(totalAccounts)")
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                    .foregroundStyle(tokens.tertiaryText)
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 1)
                    .background(
                        Capsule(style: .continuous)
                            .fill(tokens.subtleSurface)
                    )
            }

            Rectangle()
                .fill(tokens.hairline)
                .frame(height: 0.75)

            Button {
                onRefresh()
            } label: {
                Group {
                    if isRefreshing {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.7)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 9.5, weight: .semibold))
                    }
                }
                .foregroundStyle(tokens.secondaryText)
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isRefreshing)
            .help("重新扫描默认 Home 与隔离账号目录")
            .accessibilityIdentifier("edgedeck.dock.multihome.refresh")

            Button {
                onManageHomes()
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(tokens.secondaryText)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("配置额外扫描 Home 目录或打开多 Home 工作台")
            .accessibilityIdentifier("edgedeck.dock.multihome.manage")
        }
        .padding(.horizontal, 6)
        .padding(.top, 4)
        .padding(.bottom, 2)
    }

    private var untrustedBanner: some View {
        let warn = EdgeChromePalette.toneColor("warn", for: tokens)
        return HStack(spacing: 8) {
            Circle()
                .fill(warn)
                .frame(width: 6, height: 6)
            Text("「多 Home 账号管理」待信任")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(tokens.primaryText)
                .lineLimit(1)
            Spacer(minLength: 4)
            Button("信任并启用") {
                onTrustExtension()
            }
            .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(warn.opacity(tokens.isDark ? 0.14 : 0.09))
        )
    }

    private func multiAccountGroup(_ provider: EdgeLeftDockMultiHomeProvider) -> some View {
        let isExpanded = !collapsedProviderIDs.contains(provider.id)

        return VStack(alignment: .leading, spacing: 2.5) {
            Button {
                withAnimation(.easeOut(duration: 0.16)) {
                    if isExpanded {
                        collapsedProviderIDs.insert(provider.id)
                    } else {
                        collapsedProviderIDs.remove(provider.id)
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    providerIconView(providerKey: provider.providerKey)

                    Text(provider.name)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(tokens.primaryText)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    Text("\(provider.accounts.count)")
                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(tokens.secondaryText)

                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(tokens.tertiaryText)
                        .frame(width: 12)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5.5)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(tokens.subtleSurface.opacity(0.65))
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("edgedeck.dock.multihome.provider.\(provider.providerKey)")

            if isExpanded {
                VStack(alignment: .leading, spacing: 2.5) {
                    ForEach(provider.accounts) { account in
                        indentedAccountRow(account)
                    }
                }
            }
        }
    }

    private func indentedAccountRow(_ account: EdgeLeftDockMultiHomeAccount) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "arrow.turn.down.right")
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(tokens.tertiaryText)
                .frame(width: 10)

            RoundedRectangle(cornerRadius: 1, style: .continuous)
                .fill(tokens.accent.opacity(0.50))
                .frame(width: 2, height: 22)

            Button {
                if let action = account.action, !action.isEmpty {
                    onInvokeAction(action, account.params ?? [:])
                }
            } label: {
                VStack(alignment: .leading, spacing: 0.5) {
                    Text(account.name)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(tokens.primaryText)
                        .lineLimit(1)
                    Text(account.homeSummary)
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundStyle(tokens.tertiaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("点击在访达打开账号 Home：\(account.homeSummary)")

            launchButtonsStrip(account.buttons)
        }
        .padding(.leading, 10)
        .padding(.trailing, 7)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(tokens.subtleSurface.opacity(0.45))
        )
    }

    private func singleAccountFlatRow(
        provider: EdgeLeftDockMultiHomeProvider,
        account: EdgeLeftDockMultiHomeAccount
    ) -> some View {
        HStack(spacing: 7) {
            providerIconView(providerKey: provider.providerKey)

            Button {
                if let action = account.action, !action.isEmpty {
                    onInvokeAction(action, account.params ?? [:])
                }
            } label: {
                VStack(alignment: .leading, spacing: 1) {
                    Text(provider.name)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(tokens.primaryText)
                        .lineLimit(1)
                    Text(account.homeSummary)
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(tokens.tertiaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("点击在访达打开默认 Home：\(account.homeSummary)")

            launchButtonsStrip(account.buttons)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5.5)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(tokens.subtleSurface.opacity(0.60))
        )
        .accessibilityIdentifier("edgedeck.dock.multihome.flat.\(provider.providerKey)")
    }

    private func launchButtonsStrip(_ buttons: [EdgeExtensionCardRowButton]) -> some View {
        HStack(spacing: 3) {
            ForEach(buttons) { btn in
                Button {
                    onInvokeAction(btn.action, btn.params ?? [:])
                } label: {
                    Text(btn.label)
                        .font(.system(size: 9, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .foregroundStyle(btn.enabled ? tokens.accent : tokens.tertiaryText)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 3)
                        .background(
                            Capsule(style: .continuous)
                                .fill(btn.enabled ? tokens.accent.opacity(tokens.isDark ? 0.16 : 0.11) : tokens.subtleSurface)
                        )
                        .opacity(btn.enabled ? 1.0 : 0.42)
                }
                .buttonStyle(.plain)
                .disabled(!btn.enabled)
                .help(btn.enabled ? "使用该账号独立 Home 启动 \(btn.label)" : "\(btn.label) 未安装")
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func providerIconView(providerKey: String) -> some View {
        Group {
            if let nsImage = EdgeMultiHomeAppIconCache.shared.appIcon(for: providerKey) {
                Image(nsImage: nsImage)
                    .interpolation(.high)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 22, height: 22)
                    .clipShape(RoundedRectangle(cornerRadius: 5.5, style: .continuous))
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(tokens.accent.opacity(tokens.isDark ? 0.18 : 0.11))
                        .frame(width: 22, height: 22)
                    Image(systemName: EdgeMultiHomeAppIconCache.fallbackSymbol(for: providerKey))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(tokens.accent)
                }
            }
        }
    }
}
