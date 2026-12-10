import AppKit
import EdgeDeckCore
import SwiftUI

// MARK: - macOS Dock Deduplication & Backup Restore Strip

internal struct EdgeDockDeduplicateActionStrip: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    let pinnedLeftApps: [EdgePinnedItem]
    let dockApps: [EdgeDiscoveredDockApp]
    let onRefreshDockApps: () -> Void
    let onStatusNotice: ((String) -> Void)?

    @State private var showConfirmation: Bool = false
    @State private var isWorking: Bool = false
    @State private var latestBackupURL: URL? = nil
    @State private var localNotice: String? = nil
    @State private var localNoticeIsError: Bool = false

    private var backupDirectory: URL {
        EdgeAppPaths.shared.baseURL.appendingPathComponent("Backups", isDirectory: true)
    }

    private var duplicateDockApps: [EdgeDiscoveredDockApp] {
        EdgeDockDeduplicator.duplicateDockApps(
            pinnedLeftApps: pinnedLeftApps,
            dockApps: dockApps
        )
    }

    var body: some View {
        let tokens = EdgeChromePalette.tokens(for: appearanceMode, activeSkin: activeSkin, colorScheme: colorScheme)
        let warningColor = EdgeChromePalette.toneColor("warning", for: tokens)
        let errorColor = EdgeChromePalette.toneColor("error", for: tokens)
        let okColor = EdgeChromePalette.toneColor("ok", for: tokens)
        let duplicates = duplicateDockApps

        VStack(alignment: .leading, spacing: 6) {
            if !duplicates.isEmpty || latestBackupURL != nil {
                Divider()
                    .overlay(tokens.hairline)
                    .padding(.vertical, 2)
            }

            if !duplicates.isEmpty && !showConfirmation {
                Button {
                    localNotice = nil
                    withAnimation(.easeOut(duration: 0.16)) {
                        showConfirmation = true
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "dock.arrow.down.rectangle")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text("一键精简底部 Dock（\(duplicates.count) 款重复）")
                            .lineLimit(1)
                    }
                }
                .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                .disabled(isWorking)
                .help("将已收纳至工作台甲板的应用从 macOS 底部 Dock 安全移出（自动保留恢复备份）")
                .accessibilityIdentifier("edgedeck.dock.deduplicate.trigger")
            }

            if showConfirmation && !duplicates.isEmpty {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(alignment: .top, spacing: 5) {
                        Image(systemName: "exclamationmark.shield.fill")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(warningColor)
                            .padding(.top, 1)
                        VStack(alignment: .leading, spacing: 2.5) {
                            Text("确认从 macOS 底部 Dock 移出以下 \(duplicates.count) 款已收纳应用？")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(tokens.primaryText)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(duplicates.map(\.name).joined(separator: "、"))
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(tokens.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                            Text("操作前会自动备份当前 Dock 配置，仅移除底部图标，绝不删除任何 App。")
                                .font(.system(size: 10))
                                .foregroundStyle(tokens.tertiaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    HStack(spacing: 8) {
                        Button(isWorking ? "正在精简..." : "确认移出底部 Dock") {
                            performDeduplicate(duplicates)
                        }
                        .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                        .disabled(isWorking)
                        .accessibilityIdentifier("edgedeck.dock.deduplicate.confirm")

                        Button("取消") {
                            withAnimation(.easeOut(duration: 0.14)) {
                                showConfirmation = false
                            }
                        }
                        .buttonStyle(EdgeTextActionButtonStyle())
                        .disabled(isWorking)
                        .accessibilityIdentifier("edgedeck.dock.deduplicate.cancel")

                        Spacer(minLength: 0)
                    }
                }
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(warningColor.opacity(tokens.isDark ? 0.14 : 0.09))
                )
            }

            if let backupURL = latestBackupURL {
                HStack(spacing: 6) {
                    Button {
                        performRestore(from: backupURL)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.uturn.backward.circle")
                                .font(.system(size: 10.5, weight: .medium))
                            Text("恢复上次 Dock 备份")
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(EdgeTextActionButtonStyle())
                    .disabled(isWorking)
                    .help("从最近一次备份恢复 macOS 底部程序坞：\(backupURL.lastPathComponent)")
                    .accessibilityIdentifier("edgedeck.dock.deduplicate.restore")

                    Spacer(minLength: 0)
                }
            }

            if let localNotice, !localNotice.isEmpty {
                Text(localNotice)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(localNoticeIsError ? errorColor : okColor)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear {
            refreshBackupAvailability()
        }
        .onChange(of: dockApps) { _ in
            refreshBackupAvailability()
            if duplicateDockApps.isEmpty {
                showConfirmation = false
            }
        }
    }

    private func refreshBackupAvailability() {
        latestBackupURL = EdgeDockDeduplicator.latestBackupURL(in: backupDirectory)
    }

    private func performDeduplicate(_ targets: [EdgeDiscoveredDockApp]) {
        guard !isWorking else { return }
        let pathsToRemove = Set(targets.map(\.appPath))
        let backupDir = backupDirectory
        isWorking = true
        localNotice = nil

        Task { @MainActor in
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try EdgeDockDeduplicator.deduplicateDockApps(
                        removingPaths: pathsToRemove,
                        backupDirectory: backupDir,
                        restartDock: true
                    )
                }.value
                isWorking = false
                showConfirmation = false
                refreshBackupAvailability()
                onRefreshDockApps()
                let message = result.removedCount > 0
                    ? "已从底部 Dock 移出 \(result.removedCount) 款重复应用（已自动备份）"
                    : "底部 Dock 无需移出重复应用"
                localNoticeIsError = false
                localNotice = message
                onStatusNotice?(message)
            } catch {
                isWorking = false
                refreshBackupAvailability()
                let message = "精简底部 Dock 失败：\(error.localizedDescription)"
                localNoticeIsError = true
                localNotice = message
                onStatusNotice?(message)
            }
        }
    }

    private func performRestore(from backupURL: URL) {
        guard !isWorking else { return }
        isWorking = true
        localNotice = nil

        Task { @MainActor in
            do {
                try await Task.detached(priority: .userInitiated) {
                    try EdgeDockDeduplicator.restoreBackup(from: backupURL, restartDock: true)
                }.value
                isWorking = false
                refreshBackupAvailability()
                onRefreshDockApps()
                let message = "已恢复上次 macOS 底部 Dock 备份"
                localNoticeIsError = false
                localNotice = message
                onStatusNotice?(message)
            } catch {
                isWorking = false
                refreshBackupAvailability()
                let message = "恢复 Dock 备份失败：\(error.localizedDescription)"
                localNoticeIsError = true
                localNotice = message
                onStatusNotice?(message)
            }
        }
    }
}

// MARK: - macOS Dock 1-Click Import Discovery Card

internal struct EdgeDockAppsDiscoveryCard: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    @ObservedObject var pinnedStore: EdgePinnedDockStore
    var side: EdgeDockSide = .left
    let dockApps: [EdgeDiscoveredDockApp]
    @ObservedObject var runningAppsMonitor: EdgeRunningAppsMonitor
    let isPinned: (EdgeDiscoveredDockApp) -> Bool
    let onRefresh: () -> Void
    let onPinApp: (EdgeDiscoveredDockApp) -> Void
    var onStatusNotice: ((String) -> Void)? = nil

    var body: some View {
        let tokens = EdgeChromePalette.tokens(for: appearanceMode, activeSkin: activeSkin, colorScheme: colorScheme)
        let accent = tokens.accent
        let okColor = EdgeChromePalette.toneColor("ok", for: tokens)

        EdgeGlassCard(cornerRadius: EdgeArchitecturalMetrics.innerCardCornerRadius, padding: 12) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text("从底部程序坞 (Dock) 一键固定")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(tokens.primaryText)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button("刷新", action: onRefresh)
                        .buttonStyle(EdgeTextActionButtonStyle())
                }

                HStack(alignment: .top, spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(EdgeChromePalette.toneColor("warning", for: tokens))
                        .padding(.top, 1.5)
                    Text("防误删提示：请勿直接从 macOS 底部程序坞往外拖（系统会直接移除底部图标）；请点下方图标一键固定，或从访达「应用程序」拖入。")
                        .font(.system(size: 10.5))
                        .foregroundStyle(tokens.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if dockApps.isEmpty {
                    Text("未读取到底部程序坞应用，可点击下方「选择 macOS 应用」添加。")
                        .font(.system(size: 11))
                        .foregroundStyle(tokens.tertiaryText)
                        .padding(.vertical, 2)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 8) {
                            ForEach(dockApps) { app in
                                let pinned = isPinned(app)
                                let running = !app.isFolder && runningAppsMonitor.isRunning(path: app.appPath)
                                Button {
                                    onPinApp(app)
                                } label: {
                                    VStack(spacing: 4) {
                                        ZStack {
                                            Image(nsImage: EdgePinnedIconCache.shared.fileIcon(forPath: app.appPath))
                                                .resizable()
                                                .interpolation(.high)
                                                .aspectRatio(contentMode: .fit)
                                                .frame(width: 34, height: 34)
                                                .overlay(alignment: .topTrailing) {
                                                    ZStack {
                                                        Circle()
                                                            .fill(tokens.isDark ? tokens.cardTop : Color.white)
                                                        Image(systemName: pinned ? "checkmark.circle.fill" : "plus.circle.fill")
                                                            .font(.system(size: 12, weight: .semibold))
                                                            .foregroundStyle(pinned ? okColor : accent)
                                                    }
                                                    .frame(width: 14, height: 14)
                                                    .offset(x: 3, y: -2)
                                                }
                                                .overlay(alignment: .bottomTrailing) {
                                                    if running {
                                                        EdgeLiveRunningDot(
                                                            size: 8,
                                                            ringWidth: 1.6,
                                                            ringColor: tokens.isDark ? tokens.shellBottom : Color.white
                                                        )
                                                        .offset(x: 2, y: 2)
                                                    }
                                                }
                                        }

                                        Text(app.name)
                                            .font(.system(size: 10, weight: .medium))
                                            .foregroundStyle(pinned ? tokens.secondaryText : tokens.primaryText)
                                            .lineLimit(1)
                                            .truncationMode(.tail)
                                    }
                                    .frame(width: 56)
                                    .padding(.vertical, 5)
                                    .padding(.horizontal, 2)
                                    .background(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .fill(
                                                pinned
                                                    ? okColor.opacity(tokens.isDark ? 0.12 : 0.08)
                                                    : tokens.subtleSurface
                                            )
                                    )
                                    .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .help(pinned ? "已固定：\(app.name)" : "点击一键固定 \(app.name)")
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .scrollIndicators(.hidden)
                }

                EdgeDockDeduplicateActionStrip(
                    pinnedLeftApps: pinnedStore.items(for: side),
                    dockApps: dockApps,
                    onRefreshDockApps: onRefresh,
                    onStatusNotice: onStatusNotice
                )
            }
        }
    }
}

// MARK: - Local Running Web Services Discovery Card

internal struct EdgeRunningWebServicesDiscoveryCard: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    let discoveredServices: [EdgeDiscoveredWebService]
    let isScanningServices: Bool
    let isPinned: (EdgeDiscoveredWebService) -> Bool
    let onScan: () -> Void
    let onPinAll: () -> Void
    let onPinService: (EdgeDiscoveredWebService) -> Void

    var body: some View {
        let tokens = EdgeChromePalette.tokens(for: appearanceMode, activeSkin: activeSkin, colorScheme: colorScheme)
        let accent = tokens.accent
        let okColor = EdgeChromePalette.toneColor("ok", for: tokens)
        let unpinnedServices = discoveredServices.filter { !isPinned($0) }

        EdgeGlassCard(cornerRadius: EdgeArchitecturalMetrics.innerCardCornerRadius, padding: 12) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text("本机运行中的网页工作台")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(tokens.primaryText)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button(isScanningServices ? "扫描中..." : "扫描本机服务", action: onScan)
                        .buttonStyle(EdgeTextActionButtonStyle())
                        .disabled(isScanningServices)
                }

                if !unpinnedServices.isEmpty {
                    HStack(spacing: 6) {
                        Text(verbatim: "已发现 \(discoveredServices.count) 个运行中的本地服务")
                            .font(.system(size: 10.5))
                            .foregroundStyle(tokens.tertiaryText)
                        Spacer(minLength: 4)
                        Button("全部固定", action: onPinAll)
                            .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                    }
                }

                if isScanningServices && discoveredServices.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text("正在扫描本机监听的 HTTP 工作台...")
                            .font(.system(size: 11))
                            .foregroundStyle(tokens.secondaryText)
                    }
                    .padding(.vertical, 4)
                } else if discoveredServices.isEmpty {
                    Text("暂未发现本机运行中的网页工作台，可点击「扫描本机服务」刷新或下方手动输入网址。")
                        .font(.system(size: 11))
                        .foregroundStyle(tokens.tertiaryText)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(discoveredServices.enumerated()), id: \.element.id) { index, service in
                            let pinned = isPinned(service)
                            if index > 0 {
                                Divider()
                                    .overlay(tokens.hairline)
                                    .padding(.vertical, 5)
                            }
                            HStack(spacing: 8) {
                                Image(systemName: "globe")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(pinned ? okColor : accent)
                                    .frame(width: 18)

                                VStack(alignment: .leading, spacing: 1.5) {
                                    Text(service.title)
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(tokens.primaryText)
                                        .lineLimit(1)
                                    Text(verbatim: ":\(service.port) · \(service.processName)")
                                        .font(.system(size: 10.5).monospacedDigit())
                                        .foregroundStyle(tokens.secondaryText)
                                        .lineLimit(1)
                                }

                                Spacer(minLength: 4)

                                if pinned {
                                    HStack(spacing: 3) {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 9.5, weight: .bold))
                                        Text("已固定")
                                            .font(.system(size: 10.5, weight: .medium))
                                    }
                                    .foregroundStyle(okColor)
                                } else {
                                    Button("固定") {
                                        onPinService(service)
                                    }
                                    .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
