import AppKit
import EdgeDeckCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Inline Add Pinned Item Form

internal enum EdgeLocalPickMode {
    case localHTML
    case application
    case fileOrFolder
}

internal struct EdgeWorkspaceInlineAddView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    let side: EdgeDockSide
    @ObservedObject var pinnedStore: EdgePinnedDockStore
    let dockApps: [EdgeDiscoveredDockApp]
    let discoveredServices: [EdgeDiscoveredWebService]
    let isScanningServices: Bool
    @ObservedObject var runningAppsMonitor: EdgeRunningAppsMonitor
    let widthPresets: [CGFloat]

    let isDockAppPinned: (EdgeDiscoveredDockApp) -> Bool
    let isWebServicePinned: (EdgeDiscoveredWebService) -> Bool
    let onOpenAICollector: () -> Void
    let onRefreshDockApps: () -> Void
    let onPinDockApp: (EdgeDiscoveredDockApp) -> Void
    let onScanServices: () -> Void
    let onPinAllServices: () -> Void
    let onPinService: (EdgeDiscoveredWebService) -> Void
    let onAddedItem: (String) -> Void
    var onStatusNotice: ((String) -> Void)? = nil

    @State private var draftURL: String = ""
    @State private var draftTitle: String = ""
    @State private var draftWidth: CGFloat = EdgePinnedItem.defaultPreferredWidth
    @State private var addErrorMessage: String?

    var body: some View {
        let tokens = EdgeChromePalette.tokens(for: appearanceMode, activeSkin: activeSkin, colorScheme: colorScheme)

        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 12) {
                EdgeGlassCard(cornerRadius: EdgeArchitecturalMetrics.innerCardCornerRadius, padding: 12) {
                    localPickerRow(
                        title: "一键收拢本机 AI / 智能体软件",
                        subtitle: "自动发现本机 AI 应用与运行状态，释放底部 Dock 空间",
                        symbol: "sparkles",
                        tokens: tokens,
                        action: onOpenAICollector
                    )
                }

                EdgeDockAppsDiscoveryCard(
                    pinnedStore: pinnedStore,
                    side: side,
                    dockApps: dockApps,
                    runningAppsMonitor: runningAppsMonitor,
                    isPinned: isDockAppPinned,
                    onRefresh: onRefreshDockApps,
                    onPinApp: onPinDockApp,
                    onStatusNotice: onStatusNotice
                )

                EdgeRunningWebServicesDiscoveryCard(
                    discoveredServices: discoveredServices,
                    isScanningServices: isScanningServices,
                    isPinned: isWebServicePinned,
                    onScan: onScanServices,
                    onPinAll: onPinAllServices,
                    onPinService: onPinService
                )

                EdgeGlassCard(cornerRadius: EdgeArchitecturalMetrics.innerCardCornerRadius, padding: 13) {
                    VStack(alignment: .leading, spacing: 9) {
                        Text("固定网页或本地路径")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(tokens.primaryText)

                        TextField("网址或本地路径（如 http://127.0.0.1:5678 或 /Volumes/...）", text: $draftURL)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(EdgeChromePalette.inputBackground(for: colorScheme))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .strokeBorder(EdgeChromePalette.inputBorder(for: colorScheme), lineWidth: 0.85)
                            )

                        TextField("显示名称（可选，留空自动识别）", text: $draftTitle)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(EdgeChromePalette.inputBackground(for: colorScheme))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .strokeBorder(EdgeChromePalette.inputBorder(for: colorScheme), lineWidth: 0.85)
                            )

                        HStack(spacing: 6) {
                            Text("展开宽度")
                                .font(.system(size: 11.5))
                                .foregroundStyle(tokens.secondaryText)
                            Spacer()
                            ForEach(widthPresets, id: \.self) { preset in
                                let active = abs(draftWidth - preset) < 1
                                Button {
                                    draftWidth = preset
                                } label: {
                                    Text(verbatim: "\(Int(preset))")
                                }
                                .buttonStyle(.plain)
                                .font(.system(size: 11, weight: active ? .semibold : .medium).monospacedDigit())
                                .foregroundStyle(active ? tokens.activePillText : tokens.secondaryText)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3.5)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(active ? tokens.activePillFill : tokens.subtleSurface)
                                )
                            }
                        }

                        if let addErrorMessage {
                            Text(addErrorMessage)
                                .font(.system(size: 11))
                                .foregroundStyle(EdgeChromePalette.toneColor("error", for: tokens))
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        HStack {
                            Spacer()
                            Button("固定此网址 / 路径", action: submitDraftURL)
                                .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                        }
                    }
                }

                EdgeGlassCard(cornerRadius: EdgeArchitecturalMetrics.innerCardCornerRadius, padding: 13) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("从本地添加（零拷贝）")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(tokens.primaryText)
                            .padding(.bottom, 2)

                        localPickerRow(
                            title: "选择本地 HTML 或网页目录",
                            subtitle: "只读沙盒隔离，仅授权所在目录",
                            symbol: "doc.richtext",
                            tokens: tokens
                        ) {
                            pickLocalItem(mode: .localHTML)
                        }

                        Divider().overlay(tokens.hairline)

                        localPickerRow(
                            title: "选择 macOS 应用（.app）",
                            subtitle: "点击即可快速唤起或激活",
                            symbol: "app.dashed",
                            tokens: tokens
                        ) {
                            pickLocalItem(mode: .application)
                        }

                        Divider().overlay(tokens.hairline)

                        localPickerRow(
                            title: "选择文件或文件夹（受管软链）",
                            subtitle: "零拷贝软链引用，取消固定绝不删原件",
                            symbol: "link",
                            tokens: tokens
                        ) {
                            pickLocalItem(mode: .fileOrFolder)
                        }
                    }
                }

                Text("提示：也可以直接把浏览器网址、.webloc、HTML 文件、应用、文本或任意文件/文件夹拖入面板，或点击「粘剪贴板」自动分类固定。")
                    .font(.system(size: 11))
                    .foregroundStyle(tokens.tertiaryText)
                    .padding(.horizontal, 4)
            }
            .padding(12)
        }
        .scrollIndicators(.hidden)
    }

    private func localPickerRow(
        title: String,
        subtitle: String,
        symbol: String,
        tokens: EdgeSkinTokens,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(tokens.accent)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 1.5) {
                    Text(title)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(tokens.primaryText)
                    Text(subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(tokens.secondaryText)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(tokens.tertiaryText)
            }
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func submitDraftURL() {
        let trimmed = draftURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            addErrorMessage = "请输入网页地址（支持 http://127.0.0.1、localhost、局域网地址或 https://）或本地路径。"
            return
        }
        let titleArg = draftTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let localPaths = EdgeLocalPathExtractor.extractExistingPaths(from: trimmed)
        if !localPaths.isEmpty {
            if localPaths.count == 1 {
                do {
                    let created = try pinnedStore.pin(
                        fileURL: localPaths[0].url,
                        title: titleArg.isEmpty ? nil : titleArg,
                        side: side,
                        preferFolderLink: false,
                        preferredWidth: draftWidth
                    )
                    pinnedStore.highlightTemporarily(created.id)
                    addErrorMessage = nil
                    onAddedItem("已固定「\(created.title)」")
                } catch {
                    addErrorMessage = error.localizedDescription
                }
                return
            }
            let pinned = pinnedStore.pin(
                droppedURLs: localPaths.map(\.url),
                side: side,
                destination: .files
            )
            addErrorMessage = nil
            onAddedItem("已固定 \(pinned.count) 个本地路径")
            return
        }
        if trimmed.hasPrefix("/") || trimmed.hasPrefix("~/") || trimmed.lowercased().hasPrefix("file://") {
            addErrorMessage = "未找到该本地路径，请确认目录存在或外置存储已挂载。"
            return
        }
        let normalized = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
        do {
            let created = try pinnedStore.pin(
                urlString: normalized,
                title: titleArg.isEmpty ? nil : titleArg,
                side: side,
                preferredWidth: draftWidth
            )
            addErrorMessage = nil
            onAddedItem("已固定「\(created.title)」")
        } catch {
            addErrorMessage = error.localizedDescription
        }
    }

    private func pickLocalItem(mode: EdgeLocalPickMode) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.level = .modalPanel

        switch mode {
        case .localHTML:
            panel.prompt = "固定 HTML"
            panel.message = "选择本地 .html 文件或包含 index.html 的站点目录"
            panel.canChooseFiles = true
            panel.canChooseDirectories = true
            panel.allowedContentTypes = [.html]
        case .application:
            panel.prompt = "固定应用"
            panel.message = "选择 macOS 应用程序（.app）"
            panel.canChooseFiles = true
            panel.canChooseDirectories = false
            panel.treatsFilePackagesAsDirectories = false
            panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
            panel.allowedContentTypes = [.applicationBundle]
        case .fileOrFolder:
            panel.prompt = "建立软链固定"
            panel.message = "选择文件或文件夹（零拷贝受管软链，取消固定不删原件）"
            panel.canChooseFiles = true
            panel.canChooseDirectories = true
        }

        NSApplication.shared.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let selectedURL = panel.url else { return }

        do {
            let preferFolder = (mode == .fileOrFolder)
            let pinned = try pinnedStore.pin(
                fileURL: selectedURL,
                side: side,
                preferFolderLink: preferFolder
            )
            addErrorMessage = nil
            onAddedItem("已固定「\(pinned.title)」")
        } catch {
            addErrorMessage = error.localizedDescription
        }
    }
}

// MARK: - Inline Edit Pinned Item Form

internal struct EdgeWorkspaceInlineEditView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    let itemID: UUID
    @ObservedObject var pinnedStore: EdgePinnedDockStore
    @ObservedObject var runningAppsMonitor: EdgeRunningAppsMonitor
    let widthPresets: [CGFloat]
    let onCancel: () -> Void
    let onSaved: (String) -> Void

    @State private var editTitle: String
    @State private var editWidth: CGFloat
    @State private var editLaunchCommand: String
    @State private var editLaunchWorkingDirectory: String

    init(
        itemID: UUID,
        pinnedStore: EdgePinnedDockStore,
        runningAppsMonitor: EdgeRunningAppsMonitor,
        widthPresets: [CGFloat],
        onCancel: @escaping () -> Void,
        onSaved: @escaping (String) -> Void
    ) {
        self.itemID = itemID
        self.pinnedStore = pinnedStore
        self.runningAppsMonitor = runningAppsMonitor
        self.widthPresets = widthPresets
        self.onCancel = onCancel
        self.onSaved = onSaved
        let existing = pinnedStore.item(for: itemID)
        self._editTitle = State(initialValue: existing?.title ?? "")
        self._editWidth = State(initialValue: existing?.preferredWidth ?? EdgePinnedItem.defaultPreferredWidth)
        self._editLaunchCommand = State(initialValue: existing?.launchCommand ?? "")
        self._editLaunchWorkingDirectory = State(initialValue: existing?.launchWorkingDirectory ?? "")
    }

    var body: some View {
        let tokens = EdgeChromePalette.tokens(for: appearanceMode, activeSkin: activeSkin, colorScheme: colorScheme)

        ScrollView(.vertical, showsIndicators: false) {
            if let item = pinnedStore.item(for: itemID) {
                let running = item.kind == .application && runningAppsMonitor.isRunning(path: item.target)
                EdgeGlassCard(cornerRadius: EdgeArchitecturalMetrics.innerCardCornerRadius, padding: 14) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 8) {
                            EdgePinnedItemBadgeIcon(
                                item: item,
                                isAvailable: pinnedStore.isTargetAvailable(item),
                                isRunning: running,
                                size: 28
                            )
                            VStack(alignment: .leading, spacing: 1) {
                                Text("\(item.kind.displayName) · \(item.resolvedGroup.displayName)")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(tokens.secondaryText)
                                Text(item.subtitleText)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(tokens.tertiaryText)
                                    .lineLimit(1)
                            }
                        }

                        VStack(alignment: .leading, spacing: 5) {
                            Text("显示名称")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(tokens.secondaryText)
                            TextField("显示名称", text: $editTitle)
                                .textFieldStyle(.plain)
                                .font(.system(size: 12.5))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .fill(EdgeChromePalette.inputBackground(for: colorScheme))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .strokeBorder(EdgeChromePalette.inputBorder(for: colorScheme), lineWidth: 0.85)
                                )
                        }

                        if item.kind.isEmbeddedWorkbench {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text("记住的工作台宽度")
                                        .font(.system(size: 11.5, weight: .medium))
                                        .foregroundStyle(tokens.secondaryText)
                                    Spacer()
                                    Text(verbatim: "\(Int(editWidth.rounded())) pt")
                                        .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                                        .foregroundStyle(tokens.primaryText)
                                }
                                Slider(value: $editWidth, in: 420...1200, step: 10)
                                HStack(spacing: 6) {
                                    ForEach(widthPresets, id: \.self) { preset in
                                        Button {
                                            editWidth = preset
                                        } label: {
                                            Text(verbatim: "\(Int(preset)) pt")
                                        }
                                        .buttonStyle(EdgeTextActionButtonStyle(prominent: abs(editWidth - preset) < 15))
                                    }
                                }
                            }

                            VStack(alignment: .leading, spacing: 5) {
                                Text("后台拉起命令（离线时一键启动）")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(tokens.secondaryText)
                                TextField("例如：npm run dev -- --port 3847 或 n8n start", text: $editLaunchCommand)
                                    .textFieldStyle(.plain)
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                                    .background(
                                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                                            .fill(EdgeChromePalette.inputBackground(for: colorScheme))
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                                            .strokeBorder(EdgeChromePalette.inputBorder(for: colorScheme), lineWidth: 0.85)
                                    )

                                HStack(spacing: 6) {
                                    TextField("可选工作目录（例如 ~/Projects/app）", text: $editLaunchWorkingDirectory)
                                        .textFieldStyle(.plain)
                                        .font(.system(size: 11))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(
                                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                                .fill(EdgeChromePalette.inputBackground(for: colorScheme))
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                                .strokeBorder(EdgeChromePalette.inputBorder(for: colorScheme), lineWidth: 0.85)
                                        )

                                    Button("选目录") {
                                        let panel = NSOpenPanel()
                                        panel.title = "选择服务启动工作目录"
                                        panel.canChooseDirectories = true
                                        panel.canChooseFiles = false
                                        panel.allowsMultipleSelection = false
                                        if panel.runModal() == .OK, let url = panel.url {
                                            editLaunchWorkingDirectory = url.standardizedFileURL.path
                                        }
                                    }
                                    .buttonStyle(EdgeTextActionButtonStyle())
                                }
                            }
                        } else if item.copyCount > 0 {
                            HStack(spacing: 6) {
                                Text("快捷复制次数")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(tokens.secondaryText)
                                Spacer()
                                Text(verbatim: "×\(item.copyCount)")
                                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(tokens.accent)
                            }
                        }

                        HStack {
                            Button("取消", action: onCancel)
                                .buttonStyle(EdgeTextActionButtonStyle())
                            Spacer()
                            Button("保存") {
                                pinnedStore.update(
                                    id: itemID,
                                    title: editTitle,
                                    preferredWidth: item.kind.isEmbeddedWorkbench ? editWidth : nil,
                                    launchCommand: item.kind.isEmbeddedWorkbench ? editLaunchCommand : nil,
                                    launchWorkingDirectory: item.kind.isEmbeddedWorkbench ? editLaunchWorkingDirectory : nil
                                )
                                onSaved("已保存修改")
                            }
                            .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                        }
                    }
                }
                .padding(12)
            } else {
                Text("该项目已不存在。")
                    .font(.system(size: 12))
                    .foregroundStyle(tokens.secondaryText)
                    .padding(16)
            }
        }
        .scrollIndicators(.hidden)
    }
}

// MARK: - Inline Dock Settings View

internal struct EdgeWorkspaceInlineSettingsView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    let side: EdgeDockSide
    @ObservedObject var preferences: EdgeDeckPreferences
    @ObservedObject var pinnedStore: EdgePinnedDockStore
    @ObservedObject var skinStore: EdgeSkinStore
    @ObservedObject var memoryRegistry: EdgeMemoryRegistry
    @ObservedObject private var appUpdater = EdgeAppUpdateManager.shared
    let onOpenHub: (@MainActor (EdgeHubSection) -> Void)?
    var onOpenLogoPackMarket: (@MainActor () -> Void)? = nil
    var onScreenshotFolderChanged: (@MainActor () -> Void)? = nil
    let onStatusNotice: @MainActor (String) -> Void

    private var sideConfig: EdgeSideConfig {
        preferences.config(for: side)
    }

    var body: some View {
        let tokens = EdgeChromePalette.tokens(for: appearanceMode, activeSkin: activeSkin, colorScheme: colorScheme)
        let selfSnap = memoryRegistry.latestSnapshot
        let healthColor = EdgeChromePalette.footprintHealthColor(
            selfSnap.health,
            for: appearanceMode,
            colorScheme: colorScheme
        )

        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 10) {
                EdgeGlassCard(cornerRadius: EdgeArchitecturalMetrics.innerCardCornerRadius, padding: 13) {
                    let openStudioAction: (@MainActor () -> Void)? = onOpenHub.map { handler in
                        { @MainActor in handler(.skins) }
                    }
                    VStack(alignment: .leading, spacing: 9) {
                        EdgeDisplayBindingMenu(preferences: preferences)
                        Divider().overlay(tokens.hairline)
                        EdgeSkinCompactPickerSection(
                            preferences: preferences,
                            skinStore: skinStore,
                            onOpenSkinStudio: openStudioAction
                        )

                        if onOpenHub != nil || onOpenLogoPackMarket != nil {
                            Divider().overlay(tokens.hairline)
                            HStack(spacing: 6) {
                                if let onOpenLogoPackMarket {
                                    Button("Logo 图标包") {
                                        onOpenLogoPackMarket()
                                    }
                                    .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                                    .accessibilityIdentifier("edgedeck.dock.settings.logoPacks")
                                }

                                if let onOpenHub {
                                    Button("插件市场") {
                                        onOpenHub(.marketplace)
                                    }
                                    .buttonStyle(EdgeTextActionButtonStyle(prominent: onOpenLogoPackMarket == nil))

                                    Button("Agent 创造") {
                                        onOpenHub(.agentStudio)
                                    }
                                    .buttonStyle(EdgeTextActionButtonStyle())
                                }

                                Spacer()
                            }
                        }
                    }
                }

                EdgeGlassCard(cornerRadius: EdgeArchitecturalMetrics.innerCardCornerRadius, padding: 13) {
                    VStack(alignment: .leading, spacing: 9) {
                        HStack(spacing: 6) {
                            Text("EdgeDeck 自身内存")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(tokens.primaryText)
                            Spacer(minLength: 4)
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(healthColor)
                                    .frame(width: 6, height: 6)
                                Text(selfSnap.formattedFootprint)
                                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(tokens.primaryText)
                                Text("· \(selfSnap.health.displayLabel)")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(tokens.secondaryText)
                            }
                        }

                        Text(
                            selfSnap.activeWebViewCount > 0
                                ? "当前挂载 \(selfSnap.activeWebViewCount) 个网页工作台；隐藏后 3 分钟将自动休眠释放，登录态 Cookie 完整保留。"
                                : "无闲置网页进程常驻，仅在展开网页工作台时按需挂载。"
                        )
                        .font(.system(size: 10.5))
                        .foregroundStyle(tokens.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)

                        HStack(spacing: 8) {
                            Button("释放闲置网页内存") {
                                let updated = memoryRegistry.reclaimIdleMemory()
                                onStatusNotice("已释放闲置内存 · 当前 \(updated.formattedFootprint)")
                            }
                            .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                            .accessibilityIdentifier("edgedeck.dock.reclaim")

                            Spacer()

                            Button("刷新读数") {
                                _ = memoryRegistry.refreshSnapshot()
                            }
                            .buttonStyle(EdgeTextActionButtonStyle())
                        }
                    }
                }

                EdgePermissionsSettingsCardView(
                    preferences: preferences,
                    skinStore: skinStore,
                    onScreenshotFolderChanged: onScreenshotFolderChanged,
                    onOpenOnboarding: {
                        EdgePermissionOnboardingWindowController.shared.show(
                            preferences: preferences,
                            skinStore: skinStore,
                            onScreenshotFolderChanged: onScreenshotFolderChanged,
                            onComplete: {
                                preferences.hasCompletedPermissionOnboarding = true
                            }
                        )
                    },
                    onStatusNotice: onStatusNotice
                )

                EdgeMediaLocationSettingsCardView()

                EdgeAppUpdateSettingsRow(
                    updateManager: appUpdater,
                    autoCheckEnabled: $preferences.autoCheckAppUpdates
                )

                EdgeGlassCard(cornerRadius: EdgeArchitecturalMetrics.innerCardCornerRadius, padding: 13) {
                    VStack(alignment: .leading, spacing: 9) {
                        HStack(spacing: 6) {
                            Image(systemName: "person.2.badge.gearshape")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(tokens.accent)
                            Text("智能体多开发现")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(tokens.primaryText)
                            Spacer()
                            Toggle("", isOn: $preferences.multiHomeAgentDiscoveryEnabled)
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .controlSize(.small)
                        }

                        Text("自动在「AI 智能体」分组内原地识别 Google、Codex、Claude、Kimi、OpenCode 隔离账号目录，保留原装图标与活跃角标并支持一键真多开。")
                            .font(.system(size: 10.5))
                            .foregroundStyle(tokens.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)

                        if preferences.multiHomeAgentDiscoveryEnabled {
                            Divider()
                                .overlay(tokens.effectiveHairline)

                            HStack(spacing: 6) {
                                Image(systemName: "sparkles")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(tokens.accent)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("智能自适应展开常用额度")
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .foregroundStyle(tokens.primaryText)
                                    Text("结合运行态、7 天频次与低余量压力自动展开最多 2 个账号；手动点亮 📌 固定后自动退让，关闭即切纯手动模式。")
                                        .font(.system(size: 10))
                                        .foregroundStyle(tokens.secondaryText)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: 6)
                                Toggle("", isOn: $preferences.adaptiveQuotaAutoExpandEnabled)
                                    .labelsHidden()
                                    .toggleStyle(.switch)
                                    .controlSize(.small)
                            }

                            TextField(
                                "自定义多开扫描父目录（可选，逗号或分号分隔）",
                                text: $preferences.multiHomeExtraDirectories
                            )
                            .textFieldStyle(.plain)
                            .font(.system(size: 11, design: .monospaced))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(EdgeChromePalette.inputBackground(for: colorScheme))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(EdgeChromePalette.inputBorder(for: colorScheme), lineWidth: 0.8)
                            )
                        }
                    }
                }

                EdgeGlassCard(cornerRadius: EdgeArchitecturalMetrics.innerCardCornerRadius, padding: 13) {
                    VStack(alignment: .leading, spacing: 10) {
                        Group {
                            Text("\(side.displayName)工作台甲板")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(tokens.primaryText)

                            EdgeAdaptivePairLayout(spacing: 14) {
                                settingsToggleRow("启用\(side.displayName)甲板", tokens: tokens, isOn: Binding(
                                    get: { sideConfig.enabled },
                                    set: { preferences.setSideEnabled(side, enabled: $0) }
                                ))
                                settingsToggleRow("边缘贴边呼出", tokens: tokens, isOn: Binding(
                                    get: { sideConfig.edgeTriggerEnabled },
                                    set: { preferences.setSideEdgeTriggerEnabled(side, enabled: $0) }
                                ))
                            }

                            settingsToggleRow("固定甲板（移开不收起）", tokens: tokens, isOn: Binding(
                                get: { sideConfig.pinned },
                                set: { preferences.setSidePinned(side, pinned: $0) }
                            ))

                            Divider().overlay(tokens.hairline)

                            EdgeAdaptivePairLayout(spacing: 14) {
                                settingsToggleRow("按分类分组显示", tokens: tokens, isOn: $preferences.pinnedGroupedView)
                                settingsToggleRow("按复制频率自动置顶", tokens: tokens, isOn: Binding(
                                    get: { preferences.pinnedSortMode == .frequency },
                                    set: { preferences.pinnedSortMode = $0 ? .frequency : .manual }
                                ))
                            }

                            settingsToggleRow("进入文件栏自动收藏剪贴板路径", tokens: tokens, isOn: $preferences.autoPinClipboardPathsInFilesTab)
                        }

                        Group {
                            Divider().overlay(tokens.hairline)

                            VStack(alignment: .leading, spacing: 4) {
                                settingsToggleRow(
                                    "网页默认在外部浏览器打开",
                                    tokens: tokens,
                                    isOn: $preferences.openWebInExternalBrowserByDefault
                                )
                                Text("点击网页或本地 HTML 直接由系统默认浏览器打开，零 WebKit 内存占用；右键可随时切换侧边内置预览。")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(tokens.secondaryText)
                                    .fixedSize(horizontal: false, vertical: true)
                            }

                            EdgeAdaptivePairLayout(spacing: 14) {
                                settingsToggleRow("毒液边缘液态交互", tokens: tokens, isOn: $preferences.venomEdgeEnabled)
                                settingsToggleRow("面板外沿三边毒液效果", tokens: tokens, isOn: $preferences.perimeterVenomEnabled)
                            }

                            if preferences.venomEdgeEnabled && preferences.perimeterVenomEnabled {
                                EdgePerimeterVenomTuningControlsView(
                                    preferences: preferences,
                                    compact: false
                                )
                                .padding(.vertical, 4)
                            }

                            settingsToggleRow("顶部空投灵动岛（贴合菜单栏）", tokens: tokens, isOn: $preferences.dynamicIslandEnabled)

                            if preferences.dynamicIslandEnabled {
                                Text("顶到屏幕上沿并停留 \(preferences.edgeTriggerDwellMs) 毫秒预览，点击或拖入文件直接展开。")
                                    .font(.system(size: 10))
                                    .foregroundStyle(tokens.secondaryText)
                                settingsToggleRow("无刘海屏空闲时收起为 8pt 窄条", tokens: tokens, isOn: $preferences.dynamicIslandAutoHideOnNonNotch)

                                HStack(spacing: 8) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("顶部水平位置")
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(tokens.primaryText)
                                        Text(
                                            abs(preferences.dynamicIslandHorizontalOffset) < 1
                                                ? "当前已居中 · 可直接左右拖动顶部灵动岛避开遮挡"
                                                : "已偏移 \(Int(preferences.dynamicIslandHorizontalOffset.rounded())) pt · 双击顶部把手或点右侧一键居中"
                                        )
                                        .font(.system(size: 10))
                                        .foregroundStyle(tokens.secondaryText)
                                    }
                                    Spacer(minLength: 6)
                                    Button("居中重置") {
                                        preferences.dynamicIslandHorizontalOffset = 0
                                    }
                                    .buttonStyle(EdgeTextActionButtonStyle(prominent: false))
                                    .disabled(abs(preferences.dynamicIslandHorizontalOffset) < 1)
                                }
                            }

                            Divider().overlay(tokens.hairline)

                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("受管软链目录")
                                        .font(.system(size: 12))
                                        .foregroundStyle(tokens.primaryText)
                                    Text("取消固定仅移除软链，绝不触碰原始文件")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(tokens.secondaryText)
                                }
                                Spacer()
                                Button("在 Finder 打开") {
                                    try? FileManager.default.createDirectory(
                                        at: pinnedStore.linksDirectoryURL,
                                        withIntermediateDirectories: true
                                    )
                                    NSWorkspace.shared.open(pinnedStore.linksDirectoryURL)
                                }
                                .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                            }
                        }
                    }
                }
            }
            .padding(12)
        }
        .scrollIndicators(.hidden)
    }

    private func settingsToggleRow(_ title: String, tokens: EdgeSkinTokens, isOn: Binding<Bool>) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(tokens.primaryText)
                .fixedSize(horizontal: true, vertical: false)
            Spacer()
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .accessibilityLabel(title)
        }
    }
}
