import EdgeDeckCore
import SwiftUI

/// Session-scoped state; the initial choice is never installed on appearance.
@MainActor
final class EdgeFirstRunStarterModel: ObservableObject {
    @Published private(set) var showsStarter: Bool
    @Published private(set) var selectedIDs: Set<String>
    @Published private(set) var isInstalling = false
    @Published private(set) var installedIDs: Set<String>
    @Published private(set) var installedCount = 0
    @Published private(set) var totalCount = 0
    @Published private(set) var activeName: String?
    @Published private(set) var errorMessage: String?
    let items = EdgeMarketplaceCatalog.recommendedStarterItems

    init(offer: Bool, installedIDs: Set<String>) {
        self.installedIDs = installedIDs
        showsStarter = offer && !EdgeMarketplaceCatalog.recommendedStarterIDs.allSatisfy(installedIDs.contains)
        selectedIDs = Set(EdgeMarketplaceCatalog.recommendedStarterIDs).subtracting(installedIDs)
    }

    func toggle(_ id: String) {
        guard !isInstalling, !installedIDs.contains(id), EdgeMarketplaceCatalog.recommendedStarterIDs.contains(id) else { return }
        if selectedIDs.contains(id) { selectedIDs.remove(id) } else { selectedIDs.insert(id) }
    }

    func skip(preferences: EdgeDeckPreferences) {
        guard !isInstalling else { return }
        preferences.hasDismissedStarterBundlePrompt = true
        showsStarter = false
    }

    /// Install one reviewed local template at a time. Give SwiftUI a chance to
    /// present progress before each bounded file-copy/fingerprint operation.
    func install(preferences: EdgeDeckPreferences, manager: EdgeExtensionManager, templateRoot: URL? = nil) async {
        guard showsStarter, !isInstalling else { return }
        let pending = items.filter { selectedIDs.contains($0.id) && manager.item(for: $0.id) == nil }
        guard !pending.isEmpty else { return }
        isInstalling = true
        errorMessage = nil
        installedCount = 0
        totalCount = pending.count
        defer {
            isInstalling = false
            activeName = nil
            manager.reload()
        }
        // Production must use the signed bundle, not arbitrary developer CWD templates.
        guard let root = templateRoot ?? Bundle.main.resourceURL?.appendingPathComponent("extensions-examples", isDirectory: true) else {
            errorMessage = "找不到内置推荐组件。可稍后在插件市场安装。"
            return
        }
        do {
            for item in pending {
                try Task.checkCancellation()
                activeName = item.name
                try await Task.sleep(for: .milliseconds(35))
                let installed = try EdgeMarketplaceCatalog.installAndTrustOfficialStarterItems(
                    [item], fromSearchRoots: [root], into: manager.catalog.directoryURL, trustStore: manager.trustStore
                )
                guard !installed.isEmpty else {
                    // A concurrent/manual install is not implicitly trusted.
                    // Re-read the existing item before reporting a success.
                    manager.reload()
                    guard manager.item(for: item.id)?.isTrusted == true else {
                        throw CocoaError(.fileWriteUnknown)
                    }
                    installedIDs.insert(item.id)
                    selectedIDs.remove(item.id)
                    installedCount += 1
                    continue
                }
                installedIDs.insert(item.id)
                installedCount += 1
                selectedIDs.remove(item.id)
            }
            preferences.hasDismissedStarterBundlePrompt = true
            showsStarter = false
        } catch {
            errorMessage = "安装未全部完成。已成功安装的组件会保留，可重试或稍后安装。"
        }
        // Card discovery is independent of the onboarding transition.
        Task { @MainActor in await manager.refreshAllCards() }
    }
}

struct EdgeFirstRunStarterView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var model: EdgeFirstRunStarterModel
    @ObservedObject var preferences: EdgeDeckPreferences
    @ObservedObject var extensionManager: EdgeExtensionManager
    let onClose: @MainActor () -> Void

    private var tokens: EdgeSkinTokens {
        EdgeChromePalette.tokens(for: appearanceMode, activeSkin: activeSkin, colorScheme: colorScheme)
    }
    private var pendingCount: Int {
        model.items.filter { model.selectedIDs.contains($0.id) && extensionManager.item(for: $0.id) == nil }.count
    }

    var body: some View {
        EdgeGlassShell(orientation: .floating, cornerRadius: 24, showsShadow: false) {
            VStack(alignment: .leading, spacing: 15) {
                HStack {
                    Text("开始使用 EdgeDeck")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(tokens.secondaryText)
                    Spacer()
                    Text("1 / 2")
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(tokens.secondaryText)
                    Button(action: onClose) { Image(systemName: "xmark") }
                        .buttonStyle(EdgeIconButtonStyle(size: 26))
                        .disabled(model.isInstalling)
                        .accessibilityLabel("关闭引导")
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text("选择你的第一组组件")
                        .font(.system(size: 25, weight: .semibold))
                        .tracking(-0.7)
                        .foregroundStyle(tokens.primaryText)
                    Text("五个日常工具，按需安装。不会自动安装账号、Bot 或其他进阶连接器。")
                        .font(.system(size: 12))
                        .foregroundStyle(tokens.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(spacing: 5) {
                    ForEach(model.items) { item in
                        let installed = extensionManager.item(for: item.id) != nil || model.installedIDs.contains(item.id)
                        let selected = model.selectedIDs.contains(item.id)
                        Button {
                            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { model.toggle(item.id) }
                        } label: {
                            HStack(spacing: 11) {
                                Image(systemName: item.icon)
                                    .font(.system(size: 17, weight: .medium))
                                    .foregroundStyle(tokens.accent)
                                    .frame(width: 33, height: 33)
                                    .background(RoundedRectangle(cornerRadius: 9).fill(tokens.subtleSurface))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.name)
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(tokens.primaryText)
                                    Text(shortDescription(item.id))
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(tokens.secondaryText)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 4)
                                if installed {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(tokens.secondaryText)
                                } else {
                                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                        .font(.system(size: 17, weight: .medium))
                                        .foregroundStyle(selected ? tokens.accent : tokens.tertiaryText)
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(RoundedRectangle(cornerRadius: 11).fill(selected ? tokens.selectedRow : tokens.subtleSurface))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(model.isInstalling || extensionManager.item(for: item.id) != nil)
                        .accessibilityIdentifier("edgedeck.onboarding.starter.\(item.id)")
                        .accessibilityValue(installed ? "已安装" : (selected ? "已选择" : "未选择"))
                    }
                }
                if model.isInstalling {
                    VStack(alignment: .leading, spacing: 4) {
                        ProgressView(value: Double(model.installedCount), total: Double(max(1, model.totalCount)))
                        Text("正在安装 \(model.activeName ?? "推荐组件") · \(model.installedCount)/\(model.totalCount)")
                            .font(.system(size: 11))
                            .foregroundStyle(tokens.secondaryText)
                    }
                } else if let error = model.errorMessage {
                    Text(error).font(.system(size: 11)).foregroundStyle(tokens.secondaryText)
                } else {
                    Label("从本机官方模板安装，不请求系统权限；可随时在插件市场卸载。", systemImage: "checkmark.shield")
                        .font(.system(size: 10.5))
                        .foregroundStyle(tokens.secondaryText)
                }
                Spacer(minLength: 0)
                HStack {
                    Button("暂不安装") { model.skip(preferences: preferences) }
                        .buttonStyle(EdgeTextActionButtonStyle())
                        .disabled(model.isInstalling)
                        .accessibilityIdentifier("edgedeck.onboarding.starter.skip")
                    Spacer()
                    Button {
                        Task { @MainActor in await model.install(preferences: preferences, manager: extensionManager) }
                    } label: {
                        Label(model.isInstalling ? "安装中…" : "安装所选 \(pendingCount) 项并继续", systemImage: "arrow.right")
                    }
                    .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                    .disabled(model.isInstalling || pendingCount == 0)
                    .accessibilityIdentifier("edgedeck.onboarding.starter.install")
                }
            }
            .padding(24)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("edgedeck.onboarding.starterPage")
    }

    private func shortDescription(_ id: String) -> String {
        switch id {
        case "system-controls": return "防休眠、Finder 与常用系统开关"
        case "clipboard-history": return "快速找回刚才复制的内容"
        case "mac-task-manager": return "查看应用资源占用与后台进程"
        case "mac-spaces-windows": return "多屏、桌面空间与窗口切换"
        case "mac-activity-heatmap": return "在本机查看使用与专注节律"
        default: return "官方推荐组件"
        }
    }
}
