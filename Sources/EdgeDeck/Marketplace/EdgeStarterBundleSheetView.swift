import AppKit
import EdgeDeckCore
import SwiftUI

/// Default-checked 5 Zero-TCC Starter Bundle recommendation modal/sheet.
/// Left column presents the 5 recommended starter extensions (uninstalled items checked by default,
/// installed items marked with an emerald `已安装` badge); right column shows a live interactive
/// Swivora showcase stage and 3 concrete usage manual bullets for the focused item.
@MainActor
public struct EdgeStarterBundleSheetView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    @ObservedObject public var extensionManager: EdgeExtensionManager
    public let starterItems: [EdgeMarketplaceItem]
    public let onInstallSelected: @MainActor ([EdgeMarketplaceItem]) -> Void
    public let onSkip: @MainActor () -> Void

    @State private var selectedIDs: Set<String>
    @State private var focusedItemID: String

    public init(
        extensionManager: EdgeExtensionManager,
        starterItems: [EdgeMarketplaceItem] = EdgeMarketplaceCatalog.recommendedStarterItems,
        onInstallSelected: @escaping @MainActor ([EdgeMarketplaceItem]) -> Void,
        onSkip: @escaping @MainActor () -> Void
    ) {
        self.extensionManager = extensionManager
        self.starterItems = starterItems
        self.onInstallSelected = onInstallSelected
        self.onSkip = onSkip

        let uninstalledIDs = Set(
            starterItems
                .filter { extensionManager.item(for: $0.id) == nil }
                .map(\.id)
        )
        self._selectedIDs = State(initialValue: uninstalledIDs)
        self._focusedItemID = State(initialValue: starterItems.first?.id ?? "system-controls")
    }

    private var tokens: EdgeSkinTokens {
        if let activeSkin {
            return EdgeChromePalette.tokens(for: activeSkin)
        }
        return EdgeChromePalette.tokens(for: appearanceMode, colorScheme: colorScheme)
    }

    private var effectiveColorScheme: ColorScheme {
        tokens.isDark ? .dark : .light
    }

    private var uninstalledStarterItems: [EdgeMarketplaceItem] {
        starterItems.filter { extensionManager.item(for: $0.id) == nil }
    }

    private var selectedOrderedItems: [EdgeMarketplaceItem] {
        starterItems.filter {
            selectedIDs.contains($0.id) && extensionManager.item(for: $0.id) == nil
        }
    }

    private var focusedItem: EdgeMarketplaceItem? {
        starterItems.first(where: { $0.id == focusedItemID }) ?? starterItems.first
    }

    public var body: some View {
        let okColor = EdgeChromePalette.toneColor("ok", for: effectiveColorScheme)

        VStack(alignment: .leading, spacing: 14) {
            headerSection(okColor: okColor)

            Divider()
                .overlay(tokens.hairline)

            HStack(alignment: .top, spacing: 16) {
                leftChecklistColumn(okColor: okColor)
                    .frame(width: 288)

                rightLiveManualColumn(okColor: okColor)
                    .frame(maxWidth: .infinity)
            }

            Divider()
                .overlay(tokens.hairline)

            footerActionBar
        }
        .padding(20)
        .frame(width: 820)
        .background(
            LinearGradient(
                colors: [tokens.shellTop, tokens.shellBottom],
                startPoint: .top,
                endPoint: .bottom
            )
        )
        .accessibilityIdentifier("edgedeck.marketplace.starterSheet")
    }

    private func headerSection(okColor: Color) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(tokens.accent.opacity(tokens.isDark ? 0.22 : 0.12))
                    .frame(width: 40, height: 40)
                Image(systemName: "sparkles.rectangle.stack.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(tokens.accent)
            }

            VStack(alignment: .leading, spacing: 3.5) {
                HStack(spacing: 7) {
                    Text("新手推荐套装 · 5 款零权限必备组件")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(tokens.primaryText)

                    Text("0 TCC 弹窗 · 0.0% 静止 CPU")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(okColor)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2.5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(okColor.opacity(tokens.isDark ? 0.18 : 0.11))
                        )
                }

                Text("我们为你默认勾选了 5 款最常用、纯本地运行且无需任何隐私授权的官方组件。点击左侧任一条目可在右侧预览交互与用法，也可按需取消勾选。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(tokens.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)
        }
    }

    private func leftChecklistColumn(okColor: Color) -> some View {
        let uninstalled = uninstalledStarterItems
        let allUninstalledSelected = !uninstalled.isEmpty && uninstalled.allSatisfy { selectedIDs.contains($0.id) }

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("推荐安装清单（\(starterItems.count)）")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(tokens.secondaryText)

                Spacer()

                if !uninstalled.isEmpty {
                    Button {
                        if allUninstalledSelected {
                            selectedIDs.removeAll()
                        } else {
                            selectedIDs = Set(uninstalled.map(\.id))
                        }
                    } label: {
                        Text(allUninstalledSelected ? "取消全选" : "全选未安装")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(tokens.accent)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("edgedeck.marketplace.starter.toggleAll")
                }
            }

            VStack(spacing: 6) {
                ForEach(starterItems) { item in
                    starterRow(item: item, okColor: okColor)
                }
            }
        }
    }

    private func starterRow(item: EdgeMarketplaceItem, okColor: Color) -> some View {
        let installed = extensionManager.item(for: item.id)
        let isInstalled = (installed != nil)
        let isChecked = isInstalled || selectedIDs.contains(item.id)
        let isFocused = (focusedItem?.id == item.id)

        return HStack(spacing: 9) {
            Button {
                guard !isInstalled else {
                    focusedItemID = item.id
                    return
                }
                if selectedIDs.contains(item.id) {
                    selectedIDs.remove(item.id)
                } else {
                    selectedIDs.insert(item.id)
                }
                focusedItemID = item.id
            } label: {
                Image(systemName: isChecked ? "checkmark.square.fill" : "square")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(
                        isInstalled
                            ? okColor
                            : (isChecked ? tokens.accent : tokens.tertiaryText)
                    )
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isInstalled)
            .accessibilityIdentifier("edgedeck.marketplace.starter.check.\(item.id)")

            Button {
                focusedItemID = item.id
            } label: {
                HStack(spacing: 9) {
                    EdgeExtensionLogoView(
                        extensionID: item.id,
                        bundledTemplateName: item.bundledTemplateName,
                        rootURL: installed?.descriptor.rootURL,
                        logoFileName: installed?.descriptor.manifest.logo,
                        fallbackSymbol: item.icon,
                        accentColor: tokens.accent,
                        size: 30,
                        framed: true
                    )

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Text(item.name)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(tokens.primaryText)
                                .lineLimit(1)

                            Spacer(minLength: 2)

                            if isInstalled {
                                Text("已安装")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(okColor)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(
                                        Capsule(style: .continuous)
                                            .fill(okColor.opacity(tokens.isDark ? 0.18 : 0.12))
                                    )
                            }
                        }

                        Text(item.showcase?.headline ?? item.subtitle)
                            .font(.system(size: 10))
                            .foregroundStyle(tokens.secondaryText)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("edgedeck.marketplace.starter.focus.\(item.id)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(isFocused ? tokens.selectedRow : tokens.subtleSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(
                    isFocused ? tokens.accent.opacity(0.55) : tokens.hairline,
                    lineWidth: isFocused ? 1.1 : 0.75
                )
        )
    }

    @ViewBuilder
    private func rightLiveManualColumn(okColor: Color) -> some View {
        if let active = focusedItem {
            let installed = extensionManager.item(for: active.id)
            VStack(alignment: .leading, spacing: 11) {
                EdgePluginShowcaseStageView(
                    item: active,
                    installedRootURL: installed?.descriptor.rootURL,
                    logoFileName: installed?.descriptor.manifest.logo,
                    stageHeight: 200
                )

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Text(active.showcase?.badge ?? "官方推荐 · 零权限")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(okColor)
                            .padding(.horizontal, 7.5)
                            .padding(.vertical, 2.5)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(okColor.opacity(tokens.isDark ? 0.16 : 0.10))
                            )

                        Text(active.name)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(tokens.secondaryText)
                    }

                    Text(active.showcase?.headline ?? active.name)
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(tokens.primaryText)
                        .fixedSize(horizontal: false, vertical: true)

                    if let story = active.showcase?.story, !story.isEmpty {
                        Text(story)
                            .font(.system(size: 11))
                            .foregroundStyle(tokens.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                if let highlights = active.showcase?.highlights, !highlights.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(highlights.enumerated()), id: \.offset) { _, point in
                            HStack(alignment: .top, spacing: 7) {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(tokens.accent)
                                    .padding(.top, 1.5)

                                (
                                    Text(point.title + "。")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundColor(tokens.primaryText)
                                    +
                                    Text(" " + point.detail)
                                        .font(.system(size: 11))
                                        .foregroundColor(tokens.secondaryText)
                                )
                                .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(tokens.subtleSurface)
                    )
                }
            }
        }
    }

    private var footerActionBar: some View {
        let pendingItems = selectedOrderedItems
        let allInstalled = uninstalledStarterItems.isEmpty

        return HStack(spacing: 10) {
            HStack(spacing: 5) {
                Image(systemName: "checkmark.shield.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(tokens.accent)
                Text("官方内置组件将自动记录 SHA-256 指纹，后续若脚本变动仍自动触发重审保护")
                    .font(.system(size: 10.5))
                    .foregroundStyle(tokens.tertiaryText)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            Button {
                onSkip()
            } label: {
                Text(allInstalled ? "关闭" : "暂不安装，先逛市场")
            }
            .buttonStyle(EdgeTextActionButtonStyle())
            .accessibilityIdentifier("edgedeck.marketplace.starter.skip")

            if !allInstalled {
                Button {
                    onInstallSelected(pendingItems)
                } label: {
                    Label(
                        "安装并启用已选（\(pendingItems.count)）",
                        systemImage: "arrow.down.circle.fill"
                    )
                }
                .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                .disabled(pendingItems.isEmpty)
                .accessibilityIdentifier("edgedeck.marketplace.starter.installSelected")
            }
        }
    }
}
