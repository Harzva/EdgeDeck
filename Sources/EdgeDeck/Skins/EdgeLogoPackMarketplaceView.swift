import AppKit
import EdgeDeckCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Logo Pack Marketplace View (Pure-Data Declarative Icon Packs)

/// Unified visual browser, priority manager, live auto-match tester, and `.edgelogopack`
/// importer/exporter for EdgeDeck's zero-network Logo Pack system.
/// Strictly zero timers/polling; icon tiles are downsampled lazily via `EdgePinnedIconCache`.
public struct EdgeLogoPackMarketplaceView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var envActiveSkin

    @ObservedObject public var logoPackStore: EdgeLogoPackStore
    @ObservedObject public var pinnedStore: EdgePinnedDockStore

    @State private var testQuery: String = ""
    @State private var filterQuery: String = ""
    @State private var collapsedPackIDs: Set<String> = []
    @State private var statusMessage: String?
    @State private var isStatusError: Bool = false

    private static let exampleQueries: [String] = [
        "127.0.0.1:3080",
        "127.0.0.1:3847",
        "bilibili.com",
        "weixin.qq.com",
        "BotStudio · 素材工作台",
    ]

    private static let iconGridColumns: [GridItem] = [
        GridItem(.adaptive(minimum: 132, maximum: 184), spacing: 8),
    ]

    @MainActor
    public init(
        logoPackStore: EdgeLogoPackStore = .shared,
        pinnedStore: EdgePinnedDockStore = .shared
    ) {
        self.logoPackStore = logoPackStore
        self.pinnedStore = pinnedStore
    }

    private var resolvedTokens: EdgeChromeTokens {
        EdgeChromePalette.tokens(
            for: appearanceMode,
            activeSkin: envActiveSkin ?? EdgeSkinStore.shared.activeSkin,
            colorScheme: colorScheme
        )
    }

    /// Computes live match coverage across current pinned workbench items (re-evaluated on `logoPackStore.revision`).
    private var pinnedMatchCoverage: (matched: Int, total: Int) {
        _ = logoPackStore.revision
        let items = pinnedStore.items
        guard !items.isEmpty else { return (0, 0) }
        var matched = 0
        for item in items {
            if logoPackStore.match(for: item) != nil {
                matched += 1
            }
        }
        return (matched, items.count)
    }

    private var normalizedFilterQuery: String {
        filterQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private var trimmedTestQuery: String {
        testQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var liveTestMatch: EdgeLogoMatchResult? {
        _ = logoPackStore.revision
        let q = trimmedTestQuery
        guard !q.isEmpty else { return nil }
        let kind = Self.inferredPreviewKind(for: q)
        if let primary = logoPackStore.matchPreview(urlOrTitle: q, kind: kind) {
            return primary
        }
        if kind != .localHTML, let fallback = logoPackStore.matchPreview(urlOrTitle: q, kind: .localHTML) {
            return fallback
        }
        return nil
    }

    public var body: some View {
        let tokens = resolvedTokens

        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 12) {
                headerSummaryCard(tokens: tokens)
                statusBannerIfNeeded(tokens: tokens)
                liveAutoMatchTesterCard(tokens: tokens)
                packFilterBar(tokens: tokens)
                packListSection(tokens: tokens)
                loadErrorsNoticeIfNeeded(tokens: tokens)
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 4)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("edgedeck.logoPacks.root")
    }

    // MARK: - 1. Header & Status Summary

    private func headerSummaryCard(tokens: EdgeChromeTokens) -> some View {
        let coverage = pinnedMatchCoverage
        let okColor = EdgeChromePalette.toneColor("ok", for: tokens)

        return EdgeGlassCard(cornerRadius: EdgeArchitecturalMetrics.innerCardCornerRadius, padding: 14) {
            VStack(alignment: .leading, spacing: 11) {
                HStack(alignment: .top, spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [
                                        tokens.accent.opacity(tokens.isDark ? 0.28 : 0.16),
                                        tokens.accentSecondary.opacity(tokens.isDark ? 0.18 : 0.10),
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                        Image(systemName: "app.badge.checkmark")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(tokens.accent)
                    }
                    .frame(width: 34, height: 34)

                    VStack(alignment: .leading, spacing: 3) {
                        Text("Logo 图标包 · 零网络自动匹配")
                            .font(.system(size: 13.5, weight: .semibold))
                            .tracking(-0.2)
                            .foregroundStyle(tokens.primaryText)

                        Text("为本地端口服务、HTML 工作台、CLI 工具与常用网页即时匹配专属图标，启用或调序后已固定项原地热更新，无需重新拖拽。")
                            .font(.system(size: 11))
                            .foregroundStyle(tokens.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 8)
                }

                // Live metrics strip
                HStack(spacing: 8) {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(logoPackStore.enabledPackCount > 0 ? okColor : tokens.tertiaryText)
                            .frame(width: 6, height: 6)
                        Text("已启用 \(logoPackStore.enabledPackCount) 个图标包 · 共 \(logoPackStore.totalEnabledEntryCount) 个自动匹配图标")
                            .font(.system(size: 11, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(tokens.primaryText)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4.5)
                    .background(
                        Capsule(style: .continuous)
                            .fill(tokens.subtleSurface)
                    )
                    .accessibilityIdentifier("edgedeck.logoPacks.summaryStats")

                    HStack(spacing: 5) {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(tokens.accent)
                        if coverage.total > 0 {
                            Text("当前工作台已自动匹配 \(coverage.matched) / \(coverage.total) 项")
                                .font(.system(size: 11, weight: .medium))
                                .monospacedDigit()
                                .foregroundStyle(tokens.secondaryText)
                        } else {
                            Text("当前工作台暂无固定项 · 拖入即自动匹配")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(tokens.secondaryText)
                        }
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4.5)
                    .background(
                        Capsule(style: .continuous)
                            .fill(tokens.accent.opacity(tokens.isDark ? 0.14 : 0.09))
                    )
                    .accessibilityIdentifier("edgedeck.logoPacks.liveImpact")

                    Spacer(minLength: 0)
                }

                Divider().overlay(tokens.hairline)

                // Action bar
                HStack(spacing: 8) {
                    Button {
                        importLogoPackArchive()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "square.and.arrow.down")
                            Text("导入图标包 (.edgelogopack)")
                        }
                    }
                    .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                    .accessibilityIdentifier("edgedeck.logoPacks.import")

                    Button {
                        openIconPacksDirectory()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "folder")
                            Text("打开目录")
                        }
                    }
                    .buttonStyle(EdgeTextActionButtonStyle())
                    .accessibilityIdentifier("edgedeck.logoPacks.openDir")

                    Button {
                        rescanIconPacks()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.clockwise")
                            Text("重新扫描")
                        }
                    }
                    .buttonStyle(EdgeTextActionButtonStyle())
                    .accessibilityIdentifier("edgedeck.logoPacks.reload")

                    if logoPackStore.preferences.hasCustomizedIconPacks {
                        Button("恢复默认启用") {
                            logoPackStore.resetEnabledPacksToDefaults()
                            EdgePinnedIconCache.shared.purgeLogoPackIcons()
                            showStatus("已恢复默认图标包启用状态与优先级", isError: false)
                        }
                        .buttonStyle(EdgeTextActionButtonStyle())
                        .accessibilityIdentifier("edgedeck.logoPacks.resetDefaults")
                    }

                    Spacer(minLength: 0)

                    Text("纯静态数据 · 零执行代码")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(tokens.tertiaryText)
                }
            }
        }
    }

    // MARK: - 2. Live Auto-Match Tester Bar

    private func liveAutoMatchTesterCard(tokens: EdgeChromeTokens) -> some View {
        EdgeGlassCard(cornerRadius: EdgeArchitecturalMetrics.innerCardCornerRadius, padding: 13) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 6) {
                    Image(systemName: "wand.and.stars")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(tokens.accent)
                    Text("实时自动匹配试测")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(tokens.primaryText)
                    Spacer(minLength: 4)
                    Text("优先级：Host+Port > 域名 > URL 模式/端口 > 路径 > 关键词")
                        .font(.system(size: 10))
                        .foregroundStyle(tokens.tertiaryText)
                        .lineLimit(1)
                }

                // Search / test input capsule
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(tokens.tertiaryText)

                    TextField(
                        "输入网址、本地端口或工作台名称测试自动匹配，例如 127.0.0.1:3847 或 bilibili.com",
                        text: $testQuery
                    )
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(tokens.primaryText)
                    .accessibilityIdentifier("edgedeck.logoPacks.testerInput")

                    if !testQuery.isEmpty {
                        Button {
                            testQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(tokens.tertiaryText)
                        }
                        .buttonStyle(.plain)
                        .help("清空试测内容")
                    }
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(tokens.pillFill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(tokens.pillBorder, lineWidth: 0.8)
                        .allowsHitTesting(false)
                )

                // Quick example chips
                HStack(spacing: 6) {
                    Text("快捷试测")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(tokens.tertiaryText)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 5) {
                            ForEach(Self.exampleQueries, id: \.self) { sample in
                                let isActive = trimmedTestQuery == sample
                                Button {
                                    testQuery = sample
                                } label: {
                                    Text(sample)
                                        .font(.system(size: 10.5, weight: isActive ? .semibold : .medium, design: sample.contains(":") || sample.contains(".") ? .monospaced : .default))
                                        .foregroundStyle(isActive ? tokens.activePillText : tokens.secondaryText)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3.5)
                                        .background(
                                            Capsule(style: .continuous)
                                                .fill(isActive ? tokens.activePillFill : tokens.subtleSurface)
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                // Live match result pill
                if !trimmedTestQuery.isEmpty {
                    liveMatchResultBanner(tokens: tokens)
                }
            }
        }
    }

    @ViewBuilder
    private func liveMatchResultBanner(tokens: EdgeChromeTokens) -> some View {
        if let match = liveTestMatch {
            let packName = logoPackStore.pack(for: match.packID)?.name ?? match.packID
            let parsedTier = Self.describeMatchedBy(match.matchedBy)
            let okColor = EdgeChromePalette.toneColor("ok", for: tokens)

            HStack(spacing: 10) {
                EdgeLogoPackTileIconView(
                    iconURL: match.iconURL,
                    badgeStyle: match.entry.badgeStyle,
                    size: 34,
                    tokens: tokens
                )

                VStack(alignment: .leading, spacing: 2.5) {
                    HStack(spacing: 6) {
                        Text(match.entry.name)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(tokens.primaryText)

                        Text(parsedTier.tierLabel)
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(okColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(okColor.opacity(tokens.isDark ? 0.18 : 0.12))
                            )

                        if !parsedTier.ruleDetail.isEmpty {
                            Text(parsedTier.ruleDetail)
                                .font(.system(size: 10, weight: .medium, design: .monospaced))
                                .foregroundStyle(tokens.secondaryText)
                                .lineLimit(1)
                        }
                    }

                    Text("来自「\(packName)」· 匹配分 \(match.score)")
                        .font(.system(size: 10.5))
                        .monospacedDigit()
                        .foregroundStyle(tokens.secondaryText)
                }

                Spacer(minLength: 4)

                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(okColor)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(okColor.opacity(tokens.isDark ? 0.11 : 0.075))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(okColor.opacity(tokens.isDark ? 0.30 : 0.22), lineWidth: 0.75)
                    .allowsHitTesting(false)
            )
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("edgedeck.logoPacks.testerResult.hit")
        } else {
            HStack(spacing: 8) {
                Image(systemName: "info.circle")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(tokens.tertiaryText)
                Text("未命中，将回退至网站 Favicon 或默认图标")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(tokens.secondaryText)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(tokens.subtleSurface)
            )
            .accessibilityIdentifier("edgedeck.logoPacks.testerResult.miss")
        }
    }

    // MARK: - 3. Local Showcase Filter Bar

    private func packFilterBar(tokens: EdgeChromeTokens) -> some View {
        let totalIcons = logoPackStore.packs.reduce(0) { $0 + $1.entries.count }
        let matchedCount = logoPackStore.orderedPacks.reduce(0) { partial, pack in
            partial + filteredEntries(for: pack).count
        }

        return HStack(spacing: 8) {
            Text("已安装图标包")
                .font(.system(size: 12.5, weight: .semibold))
                .tracking(-0.15)
                .foregroundStyle(tokens.primaryText)

            Text("\(logoPackStore.packs.count) 个包 · \(normalizedFilterQuery.isEmpty ? "\(totalIcons)" : "\(matchedCount)/\(totalIcons)") 图标")
                .font(.system(size: 10, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(tokens.secondaryText)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Capsule(style: .continuous).fill(tokens.subtleSurface))

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                Image(systemName: "line.3.horizontal.decrease.circle")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(tokens.tertiaryText)

                TextField("筛选图标名称、域名或端口...", text: $filterQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundStyle(tokens.primaryText)
                    .frame(width: 186)

                if !filterQuery.isEmpty {
                    Button {
                        filterQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(tokens.tertiaryText)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(tokens.pillFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(tokens.pillBorder, lineWidth: 0.7)
                    .allowsHitTesting(false)
            )
        }
        .padding(.top, 2)
    }

    // MARK: - 4. Ordered Pack List & Lazy Visual Icon Grid

    private func packListSection(tokens: EdgeChromeTokens) -> some View {
        let packs = logoPackStore.orderedPacks
        return Group {
            if packs.isEmpty {
                EdgeGlassCard(cornerRadius: EdgeArchitecturalMetrics.innerCardCornerRadius, padding: 18) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("尚未发现可用的 Logo 图标包")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(tokens.primaryText)
                        Text("点击上方「导入图标包 (.edgelogopack)」或将自定义图标包放入 IconPacks/ 目录后点击「重新扫描」。")
                            .font(.system(size: 11))
                            .foregroundStyle(tokens.secondaryText)
                    }
                }
            } else {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(packs) { pack in
                        packCard(pack: pack, tokens: tokens)
                    }
                }
            }
        }
    }

    private func packCard(pack: EdgeLogoPackDefinition, tokens: EdgeChromeTokens) -> some View {
        let isEnabled = logoPackStore.isPackEnabled(pack.id)
        let priorityIndex = logoPackStore.enabledPackIDs.firstIndex(of: pack.id)
        let canMoveUp = logoPackStore.canMovePack(id: pack.id, direction: -1)
        let canMoveDown = logoPackStore.canMovePack(id: pack.id, direction: 1)
        let visibleEntries = filteredEntries(for: pack)
        let isSearching = !normalizedFilterQuery.isEmpty
        let isExpanded = isSearching || !collapsedPackIDs.contains(pack.id)

        return EdgeGlassCard(cornerRadius: EdgeArchitecturalMetrics.innerCardCornerRadius, padding: 13) {
            VStack(alignment: .leading, spacing: 10) {
                // Pack header row
                HStack(alignment: .center, spacing: 8) {
                    // Priority indicator pill
                    if let priorityIndex {
                        Text("#\(priorityIndex + 1)")
                            .font(.system(size: 10, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(tokens.activePillText)
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 2.5)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(tokens.activePillFill)
                            )
                    } else {
                        Text("已停用")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(tokens.tertiaryText)
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 2.5)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(tokens.subtleSurface)
                            )
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(pack.name)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(isEnabled ? tokens.primaryText : tokens.secondaryText)
                                .lineLimit(1)

                            Text(pack.isBundled ? "内置" : "自定义")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(pack.isBundled ? tokens.secondaryText : tokens.accent)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(
                                            pack.isBundled
                                                ? tokens.subtleSurface
                                                : tokens.accent.opacity(tokens.isDark ? 0.18 : 0.12)
                                        )
                                )

                            Text("v\(pack.version)")
                                .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                                .foregroundStyle(tokens.tertiaryText)

                            Text("\(pack.entries.count) 图标")
                                .font(.system(size: 9.5, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(tokens.secondaryText)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(tokens.subtleSurface)
                                )
                        }

                        HStack(spacing: 6) {
                            if !pack.subtitle.isEmpty {
                                Text(pack.subtitle)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(tokens.secondaryText)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                            Text("· \(pack.author)")
                                .font(.system(size: 10))
                                .foregroundStyle(tokens.tertiaryText)
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 6)

                    // Priority reorder controls
                    HStack(spacing: 3) {
                        Button {
                            logoPackStore.movePack(id: pack.id, direction: -1)
                        } label: {
                            Image(systemName: "arrow.up")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .buttonStyle(EdgeIconButtonStyle(size: 24))
                        .disabled(!canMoveUp)
                        .opacity(canMoveUp ? 1.0 : 0.32)
                        .help("提高匹配优先级")
                        .accessibilityIdentifier("edgedeck.logoPacks.moveUp.\(pack.id)")

                        Button {
                            logoPackStore.movePack(id: pack.id, direction: 1)
                        } label: {
                            Image(systemName: "arrow.down")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .buttonStyle(EdgeIconButtonStyle(size: 24))
                        .disabled(!canMoveDown)
                        .opacity(canMoveDown ? 1.0 : 0.32)
                        .help("降低匹配优先级")
                        .accessibilityIdentifier("edgedeck.logoPacks.moveDown.\(pack.id)")

                        Button {
                            exportLogoPackArchive(pack)
                        } label: {
                            Image(systemName: "square.and.arrow.up")
                                .font(.system(size: 10.5, weight: .medium))
                        }
                        .buttonStyle(EdgeIconButtonStyle(size: 24))
                        .help("导出为 .edgelogopack")
                        .accessibilityIdentifier("edgedeck.logoPacks.export.\(pack.id)")

                        Button {
                            revealPackInFinder(pack)
                        } label: {
                            Image(systemName: "folder")
                                .font(.system(size: 10.5, weight: .medium))
                        }
                        .buttonStyle(EdgeIconButtonStyle(size: 24))
                        .help("在 Finder 中显示图标包目录")
                        .accessibilityIdentifier("edgedeck.logoPacks.reveal.\(pack.id)")

                        if !pack.isBundled {
                            Button {
                                deleteUserPack(pack)
                            } label: {
                                Image(systemName: "trash")
                                    .font(.system(size: 10.5, weight: .medium))
                            }
                            .buttonStyle(EdgeIconButtonStyle(size: 24))
                            .help("删除自定义图标包「\(pack.name)」")
                            .accessibilityIdentifier("edgedeck.logoPacks.delete.\(pack.id)")
                        }

                        Toggle(
                            "",
                            isOn: Binding(
                                get: { logoPackStore.isPackEnabled(pack.id) },
                                set: { enabled in
                                    logoPackStore.setPackEnabled(pack.id, enabled: enabled)
                                }
                            )
                        )
                        .toggleStyle(.switch)
                        .labelsHidden()
                        .controlSize(.small)
                        .padding(.leading, 4)
                        .accessibilityIdentifier("edgedeck.logoPacks.toggle.\(pack.id)")
                    }
                }

                // Expand / collapse & filtered count row
                HStack(spacing: 6) {
                    Button {
                        if collapsedPackIDs.contains(pack.id) {
                            collapsedPackIDs.remove(pack.id)
                        } else {
                            collapsedPackIDs.insert(pack.id)
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                                .font(.system(size: 9.5, weight: .semibold))
                            Text(
                                isExpanded
                                    ? "收起图标预览"
                                    : "展开全部 \(pack.entries.count) 个图标"
                            )
                            .font(.system(size: 10.5, weight: .medium))
                        }
                        .foregroundStyle(tokens.secondaryText)
                    }
                    .buttonStyle(.plain)
                    .disabled(isSearching)

                    if isSearching {
                        Text("· 命中 \(visibleEntries.count) / \(pack.entries.count)")
                            .font(.system(size: 10, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(tokens.accent)
                    }

                    Spacer(minLength: 0)

                    Text("点击任意图标可填入上方试测栏")
                        .font(.system(size: 9.5))
                        .foregroundStyle(tokens.tertiaryText)
                }

                // Lazy visual icon grid
                if isExpanded {
                    if visibleEntries.isEmpty {
                        Text("当前筛选条件下此图标包无匹配条目")
                            .font(.system(size: 11))
                            .foregroundStyle(tokens.tertiaryText)
                            .padding(.vertical, 6)
                    } else {
                        LazyVGrid(columns: Self.iconGridColumns, spacing: 8) {
                            ForEach(visibleEntries) { entry in
                                logoEntryTile(packID: pack.id, entry: entry, isPackEnabled: isEnabled, tokens: tokens)
                            }
                        }
                        .opacity(isEnabled ? 1.0 : 0.62)
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("edgedeck.logoPacks.card.\(pack.id)")
    }

    private func logoEntryTile(
        packID: String,
        entry: EdgeLogoPackEntry,
        isPackEnabled: Bool,
        tokens: EdgeChromeTokens
    ) -> some View {
        let iconURL = logoPackStore.iconURL(for: packID, iconFile: entry.iconFile)
        let triggerHint = Self.conciseTriggerHint(for: entry.match)
        let probeSample = Self.probeString(for: entry)

        return Button {
            testQuery = probeSample
        } label: {
            HStack(spacing: 8) {
                EdgeLogoPackTileIconView(
                    iconURL: iconURL,
                    badgeStyle: entry.badgeStyle,
                    size: 36,
                    tokens: tokens
                )

                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.name)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(isPackEnabled ? tokens.primaryText : tokens.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Text(triggerHint)
                        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(tokens.tertiaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(tokens.cardTop)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(tokens.hairline, lineWidth: 0.65)
                    .allowsHitTesting(false)
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .help("\(entry.name)\n触发条件：\(triggerHint)\n点击填入实时试测栏")
    }

    // MARK: - Status & Load Errors

    @ViewBuilder
    private func statusBannerIfNeeded(tokens: EdgeChromeTokens) -> some View {
        if let statusMessage, !statusMessage.isEmpty {
            let tint = isStatusError
                ? EdgeChromePalette.toneColor("error", for: tokens)
                : EdgeChromePalette.toneColor("ok", for: tokens)

            HStack(spacing: 7) {
                Image(systemName: isStatusError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(tint)

                Text(statusMessage)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(tokens.primaryText)
                    .lineLimit(2)

                Spacer(minLength: 4)

                Button {
                    self.statusMessage = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .semibold))
                }
                .buttonStyle(EdgeIconButtonStyle(size: 20))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(tint.opacity(tokens.isDark ? 0.14 : 0.10))
            )
        }
    }

    @ViewBuilder
    private func loadErrorsNoticeIfNeeded(tokens: EdgeChromeTokens) -> some View {
        if !logoPackStore.loadErrors.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("图标包加载提示（\(logoPackStore.loadErrors.count)）")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(EdgeChromePalette.toneColor("warn", for: tokens))
                ForEach(Array(logoPackStore.loadErrors.prefix(4).enumerated()), id: \.offset) { _, message in
                    Text(message)
                        .font(.system(size: 10))
                        .foregroundStyle(tokens.secondaryText)
                        .lineLimit(2)
                }
            }
            .padding(.horizontal, 4)
        }
    }

    // MARK: - Actions

    private func importLogoPackArchive() {
        let panel = NSOpenPanel()
        panel.title = "导入 EdgeDeck Logo 图标包"
        panel.prompt = "导入"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        var allowed: [UTType] = [.zip]
        if let packType = UTType(filenameExtension: "edgelogopack") {
            allowed.insert(packType, at: 0)
        }
        panel.allowedContentTypes = allowed

        guard panel.runModal() == .OK, let sourceURL = panel.url else { return }
        do {
            let imported = try logoPackStore.importPackArchive(from: sourceURL)
            EdgePinnedIconCache.shared.purgeLogoPackIcons()
            showStatus("已导入图标包「\(imported.name)」（\(imported.entries.count) 个图标）", isError: false)
        } catch {
            showStatus("导入图标包失败：\(error.localizedDescription)", isError: true)
        }
    }

    private func exportLogoPackArchive(_ pack: EdgeLogoPackDefinition) {
        let panel = NSSavePanel()
        panel.title = "导出 Logo 图标包"
        panel.prompt = "导出"
        panel.canCreateDirectories = true
        var allowed: [UTType] = [.zip]
        if let packType = UTType(filenameExtension: "edgelogopack") {
            allowed.insert(packType, at: 0)
        }
        panel.allowedContentTypes = allowed
        panel.nameFieldStringValue = "\(pack.id).edgelogopack"

        guard panel.runModal() == .OK, let destinationURL = panel.url else { return }
        do {
            let exported = try logoPackStore.exportPackArchive(id: pack.id, to: destinationURL)
            showStatus("已导出图标包：\(exported.lastPathComponent)", isError: false)
        } catch {
            showStatus("导出图标包失败：\(error.localizedDescription)", isError: true)
        }
    }

    private func revealPackInFinder(_ pack: EdgeLogoPackDefinition) {
        if let dir = logoPackStore.packDirectoryURL(for: pack.id) {
            NSWorkspace.shared.activateFileViewerSelecting([dir])
        } else {
            openIconPacksDirectory()
        }
    }

    private func deleteUserPack(_ pack: EdgeLogoPackDefinition) {
        do {
            try logoPackStore.deleteUserPack(id: pack.id)
            EdgePinnedIconCache.shared.purgeLogoPackIcons()
            showStatus("已删除自定义图标包「\(pack.name)」", isError: false)
        } catch {
            showStatus("删除图标包失败：\(error.localizedDescription)", isError: true)
        }
    }

    private func openIconPacksDirectory() {
        try? logoPackStore.paths.ensureCoreDirectories()
        NSWorkspace.shared.open(EdgeAppPaths.shared.iconPacksDirectory)
    }

    private func rescanIconPacks() {
        logoPackStore.reload()
        EdgePinnedIconCache.shared.purgeLogoPackIcons()
        showStatus("已重新扫描：发现 \(logoPackStore.packs.count) 个图标包（已启用 \(logoPackStore.enabledPackCount) 个）", isError: false)
    }

    private func showStatus(_ message: String, isError: Bool) {
        statusMessage = message
        isStatusError = isError
    }

    // MARK: - Helpers

    private func filteredEntries(for pack: EdgeLogoPackDefinition) -> [EdgeLogoPackEntry] {
        let q = normalizedFilterQuery
        guard !q.isEmpty else { return pack.entries }
        return pack.entries.filter { entry in
            if entry.name.lowercased().contains(q) || entry.id.lowercased().contains(q) {
                return true
            }
            let m = entry.match
            if (m.hostPorts ?? []).contains(where: { $0.lowercased().contains(q) }) { return true }
            if (m.domains ?? []).contains(where: { $0.lowercased().contains(q) }) { return true }
            if (m.urlPatterns ?? []).contains(where: { $0.lowercased().contains(q) }) { return true }
            if (m.ports ?? []).contains(where: { String($0).contains(q) }) { return true }
            if (m.pathKeywords ?? []).contains(where: { $0.lowercased().contains(q) }) { return true }
            if (m.titleKeywords ?? []).contains(where: { $0.lowercased().contains(q) }) { return true }
            return false
        }
    }

    private static func inferredPreviewKind(for input: String) -> EdgePinnedItemKind {
        let lower = input.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            return .webURL
        }
        if lower.hasPrefix("/") || lower.hasPrefix("~/") || lower.hasSuffix(".html") || lower.hasSuffix(".htm") {
            return .localHTML
        }
        return .webURL
    }

    private static func describeMatchedBy(_ raw: String) -> (tierLabel: String, ruleDetail: String) {
        let parts = raw.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        let prefix = parts.first.map(String.init) ?? raw
        let detail = parts.count > 1 ? String(parts[1]) : ""
        switch prefix {
        case "hostPort":
            return ("Host+Port", detail)
        case "domain":
            return ("域名", detail)
        case "urlPattern":
            return ("URL 模式", detail)
        case "port":
            return ("本地端口", detail.isEmpty ? "" : ":\(detail)")
        case "pathKeyword":
            return ("路径", detail)
        case "titleKeyword":
            return ("关键词", detail)
        default:
            return ("规则匹配", detail)
        }
    }

    private static func conciseTriggerHint(for rule: EdgeLogoMatchRule) -> String {
        if let firstHP = rule.hostPorts?.first {
            if let colon = firstHP.lastIndex(of: ":") {
                return String(firstHP[colon...])
            }
            return firstHP
        }
        if let firstDomain = rule.domains?.first {
            return firstDomain
        }
        if let firstPort = rule.ports?.first {
            return ":\(firstPort)"
        }
        if let firstPattern = rule.urlPatterns?.first {
            return firstPattern
        }
        if let firstTitle = rule.titleKeywords?.first {
            return firstTitle
        }
        if let firstPath = rule.pathKeywords?.first {
            return firstPath
        }
        return "通用规则"
    }

    private static func probeString(for entry: EdgeLogoPackEntry) -> String {
        if let hp = entry.match.hostPorts?.first { return hp }
        if let domain = entry.match.domains?.first { return domain }
        if let port = entry.match.ports?.first { return "127.0.0.1:\(port)" }
        if let title = entry.match.titleKeywords?.first { return title }
        if let path = entry.match.pathKeywords?.first { return "/\(path)/index.html" }
        return entry.name
    }
}

// MARK: - Lightweight Downsampled Logo Pack Tile Icon View

private struct EdgeLogoPackTileIconView: View {
    let iconURL: URL?
    let badgeStyle: EdgeLogoBadgeStyle?
    let size: CGFloat
    let tokens: EdgeChromeTokens

    var body: some View {
        let isFullBleed = badgeStyle?.cornerStyle == "fullBleed"
        let paddingRatio = isFullBleed ? 0.0 : (badgeStyle?.paddingRatio ?? EdgeLogoBadgeStyle.defaultPaddingRatio)
        let cornerRadius = size * 0.25
        let bgColor: Color = {
            if let hex = badgeStyle?.backgroundHex {
                return EdgeChromePalette.color(hexString: hex)
            }
            return tokens.isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.045)
        }()

        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(bgColor)

            if let iconURL, let nsImage = EdgePinnedIconCache.shared.logoPackIcon(at: iconURL) {
                Image(nsImage: nsImage)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: isFullBleed ? .fill : .fit)
                    .padding(size * paddingRatio)
            } else {
                Image(systemName: "app.badge.checkmark")
                    .font(.system(size: size * 0.42, weight: .semibold))
                    .foregroundStyle(tokens.tertiaryText)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(
                    tokens.isDark ? Color.white.opacity(0.12) : Color.black.opacity(0.08),
                    lineWidth: 0.7
                )
                .allowsHitTesting(false)
        )
    }
}
