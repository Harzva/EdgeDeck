import AppKit
import EdgeDeckCore
import SwiftUI
import UniformTypeIdentifiers

extension EdgePluginMarketplaceView {
    // MARK: - Tab 3: Official Feed & Remote HTTPS Feeds

    var remoteFeedsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            EdgeGlassCard(cornerRadius: 14, padding: 13) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .center, spacing: 8) {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(tokens.accent)

                        VStack(alignment: .leading, spacing: 2) {
                            Text("EdgeDeck 官方插件索引源")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(tokens.primaryText)
                            Text(EdgeMarketplaceCatalog.officialFeedURLString)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(tokens.tertiaryText)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }

                        Spacer(minLength: 6)

                        Toggle("", isOn: Binding(
                            get: { updateCoordinator.isOfficialFeedEnabled(preferences: preferences) },
                            set: { next in
                                updateCoordinator.setOfficialFeedEnabled(next, preferences: preferences)
                                updateCoordinator.recomputeAvailableUpdates(extensionManager: extensionManager)
                            }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .accessibilityIdentifier("edgedeck.marketplace.officialFeedToggle")
                    }

                    HStack(spacing: 8) {
                        Text(officialFeedStatusSummary)
                            .font(.system(size: 10.5))
                            .foregroundStyle(tokens.secondaryText)
                            .lineLimit(1)

                        Spacer(minLength: 4)

                        Button {
                            Task { @MainActor in
                                await refreshAllRemoteFeeds()
                            }
                        } label: {
                            Label("立即检查更新", systemImage: "arrow.triangle.2.circlepath")
                        }
                        .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                        .disabled(isRefreshingFeeds || updateCoordinator.isChecking || updateCoordinator.isUpdating)
                        .accessibilityIdentifier("edgedeck.marketplace.checkUpdatesNow")
                    }
                }
            }

            EdgeGlassCard(cornerRadius: 14, padding: 13) {
                VStack(alignment: .leading, spacing: 9) {
                    VStack(alignment: .leading, spacing: 2.5) {
                        Text("自定义远程 JSON 插件订阅源")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(tokens.primaryText)
                        Text("仅允许 https:// 索引（≤ 512 KB，10 秒超时，支持 ETag 304）。第三方源扩展需手动核验 SHA-256 指纹后启用。")
                            .font(.system(size: 10.5))
                            .foregroundStyle(tokens.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    HStack(spacing: 8) {
                        TextField("https://example.com/edgedeck-market.json", text: $newFeedURLText)
                            .textFieldStyle(.plain)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(tokens.primaryText)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6.5)
                            .background(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(tokens.pillFill)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .strokeBorder(tokens.pillBorder, lineWidth: 0.75)
                                    .allowsHitTesting(false)
                            )
                            .onSubmit {
                                addRemoteFeed()
                            }
                            .accessibilityIdentifier("edgedeck.marketplace.feedInput")

                        Button {
                            addRemoteFeed()
                        } label: {
                            Label("添加", systemImage: "plus")
                        }
                        .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                        .accessibilityIdentifier("edgedeck.marketplace.addFeed")
                    }
                }
            }

            if preferences.marketplaceFeedURLs.isEmpty {
                EdgeGlassCard(cornerRadius: 14, padding: 14) {
                    HStack(spacing: 9) {
                        Image(systemName: "globe")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(tokens.tertiaryText)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("暂未配置远程订阅源")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(tokens.primaryText)
                            Text("离线内置「精选市场」已随时可用；如需接入团队或社区插件索引，可在上方添加 https:// JSON 地址。")
                                .font(.system(size: 10.5))
                                .foregroundStyle(tokens.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            } else {
                EdgeGlassCard(cornerRadius: 14, padding: 12) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("已配置订阅源（\(preferences.marketplaceFeedURLs.count)）")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(tokens.primaryText)
                            Spacer()
                            Button {
                                Task { @MainActor in
                                    await refreshAllRemoteFeeds()
                                }
                            } label: {
                                Label("立即手动刷新全部", systemImage: "arrow.clockwise")
                            }
                            .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                            .disabled(isRefreshingFeeds || updateCoordinator.isChecking)
                        }

                        ForEach(preferences.marketplaceFeedURLs, id: \.self) { urlString in
                            Divider()
                                .overlay(tokens.hairline)

                            HStack(spacing: 8) {
                                Image(systemName: "lock.fill")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(EdgeChromePalette.toneColor("ok", for: effectiveColorScheme))

                                Text(urlString)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(tokens.primaryText)
                                    .lineLimit(1)
                                    .truncationMode(.middle)

                                Spacer(minLength: 4)

                                Button {
                                    Task { @MainActor in
                                        await refreshSingleFeed(urlString)
                                    }
                                } label: {
                                    Text("拉取")
                                }
                                .buttonStyle(EdgeTextActionButtonStyle())
                                .disabled(isRefreshingFeeds || updateCoordinator.isChecking)

                                Button {
                                    removeRemoteFeed(urlString)
                                } label: {
                                    Text("移除")
                                }
                                .buttonStyle(EdgeTextActionButtonStyle(destructive: true))
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Trust Status & Helpers

    var resolvedSelectedInstalledItem: EdgeExtensionItem? {
        let pool = filteredInstalledItems.isEmpty ? extensionManager.items : filteredInstalledItems
        if let selectedInstalledID,
           let match = pool.first(where: { $0.id == selectedInstalledID }) {
            return match
        }
        return pool.first(where: { !$0.descriptor.manifest.configSchema.isEmpty })
            ?? pool.first
    }

    func ensureSelectedInstalledID() {
        if let selectedInstalledID,
           extensionManager.items.contains(where: { $0.id == selectedInstalledID }) {
            return
        }
        selectedInstalledID = extensionManager.items.first(where: { !$0.descriptor.manifest.configSchema.isEmpty })?.id
            ?? extensionManager.items.first?.id
    }

    func resolvedTrustStatus(for item: EdgeExtensionItem) -> EdgeExtensionTrustStatus {
        if let status = try? extensionManager.trustStore.trustStatus(for: item.descriptor) {
            return status
        }
        return item.isTrusted ? .trusted : .untrusted
    }

    func trustDotColor(for status: EdgeExtensionTrustStatus) -> Color {
        switch status {
        case .trusted:
            return EdgeChromePalette.toneColor("ok", for: effectiveColorScheme)
        case .untrusted:
            return EdgeChromePalette.toneColor("warn", for: effectiveColorScheme)
        case .pendingReTrust:
            return EdgeChromePalette.toneColor("error", for: effectiveColorScheme)
        }
    }

    func trustStatusPill(_ status: EdgeExtensionTrustStatus) -> some View {
        switch status {
        case .trusted:
            return pillBadge(text: "已信任", color: EdgeChromePalette.toneColor("ok", for: effectiveColorScheme))
        case .untrusted:
            return pillBadge(text: "未信任", color: EdgeChromePalette.toneColor("warn", for: effectiveColorScheme))
        case .pendingReTrust:
            return pillBadge(text: "代码已变更·待重审", color: EdgeChromePalette.toneColor("error", for: effectiveColorScheme))
        }
    }

    func catalogStatusBadge(installed: Bool, trust: EdgeExtensionTrustStatus?) -> (label: String, color: Color) {
        guard installed, let trust else {
            return ("可安装", tokens.secondaryText)
        }
        switch trust {
        case .trusted:
            return ("已启用", EdgeChromePalette.toneColor("ok", for: effectiveColorScheme))
        case .untrusted:
            return ("待信任", EdgeChromePalette.toneColor("warn", for: effectiveColorScheme))
        case .pendingReTrust:
            return ("需重审", EdgeChromePalette.toneColor("error", for: effectiveColorScheme))
        }
    }

    func categoryLabel(for category: EdgeMarketplaceCategory) -> String {
        switch category {
        case .all: return "全部"
        case .ai: return "AI 与智能体"
        case .workspace: return "工作台"
        case .system: return "系统与监控"
        case .connector: return "效率连接器"
        }
    }

    func resolvedCategory(for item: EdgeMarketplaceItem) -> EdgeMarketplaceCategory {
        for category in EdgeMarketplaceCategory.allCases where category != .all {
            if category.matches(item.category) {
                return category
            }
        }
        return .workspace
    }

    func categoryAccentColor(for category: EdgeMarketplaceCategory) -> Color {
        switch category {
        case .all:
            return tokens.accent
        case .ai:
            return EdgeChromePalette.toneColor("violet", for: effectiveColorScheme)
        case .workspace:
            return tokens.accent
        case .system:
            return EdgeChromePalette.toneColor("ok", for: effectiveColorScheme)
        case .connector:
            return EdgeChromePalette.toneColor("warn", for: effectiveColorScheme)
        }
    }

    func statusPillBadge(text: String, color: Color, showDot: Bool) -> some View {
        HStack(spacing: 4) {
            if showDot {
                Circle()
                    .fill(color)
                    .frame(width: 5, height: 5)
            }
            Text(text)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(color)
                .lineLimit(1)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2.5)
        .background(
            Capsule(style: .continuous)
                .fill(color.opacity(tokens.isDark ? 0.16 : 0.11))
        )
    }

    func performUninstall(extensionID: String, displayName: String) {
        let shouldRemoveConfig = pendingUninstallRemoveConfig
        lastExportedArchiveURL = nil
        do {
            try extensionManager.uninstallExtension(id: extensionID, removeConfig: shouldRemoveConfig)
            pendingUninstallID = nil
            pendingUninstallRemoveConfig = false
            if pendingTrustPrompt?.extensionID == extensionID {
                pendingTrustPrompt = nil
            }
            ensureSelectedInstalledID()
            updateCoordinator.recomputeAvailableUpdates(extensionManager: extensionManager)
            showStatus(
                shouldRemoveConfig
                    ? "已卸载「\(displayName)」并删除参数配置"
                    : "已卸载「\(displayName)」（已保留参数配置，可随时重新安装）",
                tone: "info"
            )
        } catch {
            showStatus("卸载「\(displayName)」失败：\(localizedMarketplaceError(error))", tone: "error")
        }
    }

    func pillBadge(text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(
                Capsule(style: .continuous)
                    .fill(color.opacity(tokens.isDark ? 0.16 : 0.11))
            )
            .lineLimit(1)
    }

    var uninstalledRecommendedStarterItems: [EdgeMarketplaceItem] {
        EdgeMarketplaceCatalog.recommendedStarterItems.filter {
            extensionManager.item(for: $0.id) == nil
        }
    }

    // MARK: - Actions: Install / Starter Bundle / Import / Export / Manual Feed Refresh

    func installAndEnableStarterBundle(_ items: [EdgeMarketplaceItem]) {
        lastExportedArchiveURL = nil
        pendingTrustPrompt = nil
        do {
            let installedDescriptors = try EdgeMarketplaceCatalog.installAndTrustOfficialStarterItems(
                items,
                fromSearchRoots: bundledTemplateSearchRoots,
                into: extensionManager.catalog.directoryURL,
                trustStore: extensionManager.trustStore
            )
            preferences.hasDismissedStarterBundlePrompt = true
            isShowingStarterSheet = false
            EdgeExtensionLogoCache.shared.invalidate()
            extensionManager.reload()
            updateCoordinator.recomputeAvailableUpdates(extensionManager: extensionManager)
            if let last = installedDescriptors.last {
                selectedInstalledID = last.id
            }
            Task { @MainActor in
                await extensionManager.refreshAllCards()
            }
            if !installedDescriptors.isEmpty {
                let names = installedDescriptors.map { $0.manifest.name }.joined(separator: "、")
                showStatus("已安装并记录 SHA-256 信任启用 \(installedDescriptors.count) 款推荐组件：\(names)", tone: "ok")
            }
        } catch {
            showStatus("推荐套装安装失败：\(localizedMarketplaceError(error))", tone: "error")
        }
    }

    func installBundledItem(_ item: EdgeMarketplaceItem, templateName: String) {
        lastExportedArchiveURL = nil
        do {
            let descriptor = try EdgeMarketplaceCatalog.installBundledTemplate(
                named: templateName,
                fromSearchRoots: bundledTemplateSearchRoots,
                into: extensionManager.catalog.directoryURL,
                overwriteExisting: false
            )
            EdgeExtensionLogoCache.shared.invalidate()
            extensionManager.reload()
            updateCoordinator.recomputeAvailableUpdates(extensionManager: extensionManager)
            selectedInstalledID = descriptor.id
            let fingerprint = (try? extensionManager.trustStore.fingerprint(for: descriptor).shortSummary) ?? "sha256"
            pendingTrustPrompt = PendingTrustPrompt(
                extensionID: descriptor.id,
                displayName: descriptor.manifest.name,
                fingerprintSummary: fingerprint,
                originLabel: "内置官方精选"
            )
            showStatus("已安装「\(descriptor.manifest.name)」，请核验 SHA-256 指纹后启用", tone: "warn")
        } catch {
            showStatus("安装「\(item.name)」失败：\(localizedMarketplaceError(error))", tone: "error")
        }
    }

    func installAllBundledItems(_ items: [EdgeMarketplaceItem]) {
        lastExportedArchiveURL = nil
        var installedNames: [String] = []
        var firstError: Error?
        var lastDescriptor: EdgeExtensionDescriptor?
        for item in items where EdgeMarketplaceCatalog.isRecommendedBundledStarter(item) {
            guard let templateName = item.bundledTemplateName else { continue }
            do {
                let descriptor = try EdgeMarketplaceCatalog.installBundledTemplate(
                    named: templateName,
                    fromSearchRoots: bundledTemplateSearchRoots,
                    into: extensionManager.catalog.directoryURL,
                    overwriteExisting: false
                )
                installedNames.append(descriptor.manifest.name)
                lastDescriptor = descriptor
            } catch {
                if firstError == nil { firstError = error }
            }
        }
        EdgeExtensionLogoCache.shared.invalidate()
        extensionManager.reload()
        updateCoordinator.recomputeAvailableUpdates(extensionManager: extensionManager)
        if let lastDescriptor {
            selectedInstalledID = lastDescriptor.id
        }
        if !installedNames.isEmpty {
            showStatus("已下载安装 \(installedNames.count) 项官方插件，请在右侧或「已安装微调」中核验启用", tone: "warn")
        } else if let firstError {
            showStatus("批量安装失败：\(localizedMarketplaceError(firstError))", tone: "error")
        }
    }

    func installRemoteArchiveItem(_ item: EdgeMarketplaceItem) async {
        lastExportedArchiveURL = nil
        do {
            let result = try await updateCoordinator.installOrUpgradeRemoteItem(
                item,
                extensionManager: extensionManager,
                extensionConfigsDirectory: paths.extensionConfigsDirectory,
                allowAutoTrustOfficial: false
            )
            selectedInstalledID = result.descriptor.id
            let originLabel = Self.formattedOriginLabel(for: result, isOfficial: item.isOfficial)
            pendingTrustPrompt = PendingTrustPrompt(
                extensionID: result.descriptor.id,
                displayName: result.descriptor.manifest.name,
                fingerprintSummary: result.treeFingerprint.shortSummary,
                originLabel: originLabel
            )
            let configNote = result.preservedConfig ? "，用户配置已保留" : ""
            if result.signatureVerified {
                let sigTag = item.isOfficial ? "官方已验签" : "第三方已验签"
                showStatus(
                    "已安全导入「\(result.descriptor.manifest.name)」（\(sigTag)\(configNote)，请核验 SHA-256 后启用）",
                    tone: "warn"
                )
            } else {
                showStatus(
                    "已安全导入「\(result.descriptor.manifest.name)」（默认未信任\(configNote)，请核验 SHA-256）",
                    tone: "warn"
                )
            }
        } catch {
            showStatus("下载或导入失败：\(localizedMarketplaceError(error))", tone: "error")
        }
    }

    func promptImportArchive() {
        lastExportedArchiveURL = nil
        let panel = NSOpenPanel()
        panel.title = "导入 .edgedeckext 扩展包"
        panel.message = "导入前将自动执行 ZIP 目录预检（拦截路径穿越 ../、符号链接、超 10 MB 或超 128 文件），导入后默认为未信任状态。"
        panel.prompt = "安全导入"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        var allowed: [UTType] = [.zip]
        if let customType = UTType(filenameExtension: "edgedeckext") {
            allowed.insert(customType, at: 0)
        }
        panel.allowedContentTypes = allowed

        guard panel.runModal() == .OK, let archiveURL = panel.url else { return }

        do {
            let descriptor = try EdgeMarketplaceCatalog.importExtensionArchive(
                from: archiveURL,
                into: extensionManager.catalog.directoryURL,
                overwriteExisting: false
            )
            try? extensionManager.trustStore.revoke(id: descriptor.id)
            EdgeExtensionLogoCache.shared.invalidate()
            extensionManager.reload()
            updateCoordinator.recomputeAvailableUpdates(extensionManager: extensionManager)
            selectedInstalledID = descriptor.id
            let fingerprint = (try? extensionManager.trustStore.fingerprint(for: descriptor).shortSummary) ?? "sha256"
            pendingTrustPrompt = PendingTrustPrompt(
                extensionID: descriptor.id,
                displayName: descriptor.manifest.name,
                fingerprintSummary: fingerprint,
                originLabel: archiveURL.lastPathComponent
            )
            showStatus("已导入「\(descriptor.manifest.name)」（默认未信任，请审核 SHA-256）", tone: "warn")
        } catch {
            showStatus(localizedMarketplaceError(error), tone: "error")
        }
    }

    func promptExportArchive(for item: EdgeExtensionItem) {
        let panel = NSSavePanel()
        panel.title = "导出扩展包（不含个人配置）"
        panel.message = "将仅打包洁净的 Extensions/\(item.id)/ 目录，绝不包含 ExtensionConfigs/\(item.id).json。"
        panel.prompt = "导出"
        panel.nameFieldStringValue = "\(item.id).edgedeckext"
        if let customType = UTType(filenameExtension: "edgedeckext") {
            panel.allowedContentTypes = [customType, .zip]
        }

        guard panel.runModal() == .OK, let targetURL = panel.url else { return }

        do {
            let exported = try EdgeMarketplaceCatalog.exportExtensionArchive(
                extensionDirectory: item.descriptor.rootURL,
                to: targetURL
            )
            lastExportedArchiveURL = exported
            showStatus("已导出洁净扩展包：\(exported.lastPathComponent)（未包含个人配置）", tone: "ok")
        } catch {
            lastExportedArchiveURL = nil
            showStatus("导出失败：\(localizedMarketplaceError(error))", tone: "error")
        }
    }

    func addRemoteFeed() {
        lastExportedArchiveURL = nil
        let trimmed = newFeedURLText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard let url = URL(string: trimmed),
              url.scheme?.lowercased() == "https",
              let host = url.host,
              !host.isEmpty else {
            showStatus("订阅源必须使用有效的 https:// 地址（已拒绝非 HTTPS 链接）", tone: "error")
            return
        }
        var updated = preferences.marketplaceFeedURLs
        if !updated.contains(trimmed) {
            updated.append(trimmed)
            preferences.marketplaceFeedURLs = updated
        }
        newFeedURLText = ""
        showStatus("已添加订阅源：\(host)，点击刷新即可手动拉取", tone: "ok")
    }

    func removeRemoteFeed(_ urlString: String) {
        lastExportedArchiveURL = nil
        preferences.marketplaceFeedURLs = preferences.marketplaceFeedURLs.filter { $0 != urlString }
        showStatus("已移除订阅源", tone: "info")
    }

    var officialFeedStatusSummary: String {
        if updateCoordinator.isChecking {
            return "正在检查官方与订阅源更新…"
        }
        var parts: [String] = []
        if let lastChecked = updateCoordinator.lastCheckedAt {
            let formatter = RelativeDateTimeFormatter()
            formatter.unitsStyle = .short
            parts.append("上次检查：\(formatter.localizedString(for: lastChecked, relativeTo: Date()))")
        } else {
            parts.append("零后台轮询 · 启动及打开市场按 6 小时冷却检查")
        }
        if updateCoordinator.updateCount > 0 {
            parts.append("可更新 \(updateCoordinator.updateCount) 项")
        }
        if let etag = updateCoordinator.lastETag, !etag.isEmpty {
            parts.append("ETag 已缓存")
        }
        if updateCoordinator.officialRegistryPublicKey != nil {
            parts.append("官方公钥已就绪")
        }
        return parts.joined(separator: " · ")
    }

    func performSingleUpdate(_ update: EdgeMarketplaceAvailableUpdate) async {
        lastExportedArchiveURL = nil
        let result = await updateCoordinator.updateSingle(
            update,
            extensionManager: extensionManager,
            bundledTemplateSearchRoots: bundledTemplateSearchRoots,
            autoTrustOfficialVerified: true
        )
        switch result {
        case let .success(descriptor):
            selectedInstalledID = descriptor.id
            let upgradeResult = updateCoordinator.lastUpgradeResultsByID[descriptor.id]
            let isSigVerified = upgradeResult?.signatureVerified == true
            let isOfficialItem = update.catalogItem.isOfficial
            if update.isOfficialVerified {
                let verifyTag = (isSigVerified && isOfficialItem) ? "官方已验签 · 配置已保留" : "官方 SHA-256 已校验，配置已保留"
                showStatus(
                    "已更新「\(update.name)」至 v\(descriptor.manifest.version)（\(verifyTag)）",
                    tone: "ok"
                )
            } else {
                let fingerprint = upgradeResult?.treeFingerprint.shortSummary
                    ?? (try? extensionManager.trustStore.fingerprint(for: descriptor).shortSummary)
                    ?? "sha256"
                let originLabel: String = {
                    if let upgradeResult {
                        return Self.formattedOriginLabel(for: upgradeResult, isOfficial: isOfficialItem)
                    }
                    return "第三方更新包 v\(descriptor.manifest.version)"
                }()
                pendingTrustPrompt = PendingTrustPrompt(
                    extensionID: descriptor.id,
                    displayName: descriptor.manifest.name,
                    fingerprintSummary: fingerprint,
                    originLabel: originLabel
                )
                let sigNote = isSigVerified ? (isOfficialItem ? "官方已验签，" : "第三方已验签，") : ""
                let configNote = upgradeResult?.preservedConfig == true ? "用户配置已保留，" : ""
                showStatus(
                    "已更新「\(update.name)」至 v\(descriptor.manifest.version)（\(sigNote)\(configNote)请核验 SHA-256 后启用）",
                    tone: "warn"
                )
            }
        case let .failure(error):
            showStatus("更新「\(update.name)」失败（原版本完好保留）：\(localizedMarketplaceError(error))", tone: "error")
        }
    }

    func performBatchUpdate(_ updates: [EdgeMarketplaceAvailableUpdate]) async {
        lastExportedArchiveURL = nil
        let report = await updateCoordinator.updateAll(
            updates,
            extensionManager: extensionManager,
            bundledTemplateSearchRoots: bundledTemplateSearchRoots,
            autoTrustOfficialVerified: true
        )
        let officialSigCount = report.signatureVerifiedIDs.filter {
            updateCoordinator.isOfficialSignatureVerified(for: $0)
        }.count
        let sigSummary = officialSigCount == 0
            ? ""
            : "（其中 \(officialSigCount) 项官方已验签）"
        if report.failed.isEmpty && report.needsManualTrustIDs.isEmpty {
            showStatus("已全部更新 \(report.succeededIDs.count) 项插件\(sigSummary)并保留个人配置", tone: "ok")
        } else if report.failed.isEmpty {
            showStatus(
                "已更新 \(report.succeededIDs.count) 项插件\(sigSummary)，其中 \(report.needsManualTrustIDs.count) 项第三方插件待手动核验信任",
                tone: "warn"
            )
        } else {
            let failedNames = report.failed.map(\.name).joined(separator: "、")
            showStatus(
                "完成更新 \(report.succeededIDs.count)/\(report.totalAttempted) 项\(sigSummary)；失败（已保留旧版）：\(failedNames)",
                tone: report.succeededIDs.isEmpty ? "error" : "warn"
            )
        }
    }

    func refreshAllRemoteFeeds() async {
        lastExportedArchiveURL = nil
        let officialEnabled = updateCoordinator.isOfficialFeedEnabled(preferences: preferences)
        if !officialEnabled && preferences.marketplaceFeedURLs.isEmpty {
            showStatus("官方源已关闭且未配置远程订阅源；当前展示离线内置精选市场", tone: "info")
            return
        }
        isRefreshingFeeds = true
        defer { isRefreshingFeeds = false }

        await updateCoordinator.checkForUpdates(
            extensionManager: extensionManager,
            preferences: preferences,
            force: true
        )

        if let err = updateCoordinator.lastError, !err.isEmpty {
            if updateCoordinator.updateCount > 0 {
                showStatus("发现 \(updateCoordinator.updateCount) 项可更新插件（部分源提示：\(err)）", tone: "warn")
            } else {
                showStatus("检查更新存在异常：\(err)", tone: "warn")
            }
        } else if updateCoordinator.updateCount > 0 {
            showStatus("发现 \(updateCoordinator.updateCount) 项插件可更新，点击「全部更新」或卡片「更新」即可升级", tone: "ok")
        } else {
            showStatus("已检查更新（共 \(updateCoordinator.remoteItems.count) 条远程索引），已安装插件均为最新版本", tone: "ok")
        }
    }

    func refreshSingleFeed(_ raw: String) async {
        lastExportedArchiveURL = nil
        guard let url = URL(string: raw) else { return }
        isRefreshingFeeds = true
        defer { isRefreshingFeeds = false }

        do {
            let count = try await updateCoordinator.checkSingleCustomFeed(raw, extensionManager: extensionManager)
            showStatus("已拉取 \(url.host ?? raw)：获取 \(count) 个扩展", tone: "ok")
        } catch {
            showStatus("拉取失败：\(localizedMarketplaceError(error))", tone: "error")
        }
    }

    func localizedMarketplaceError(_ error: Error) -> String {
        Self.localizedErrorMessage(error)
    }

    public static func compatibilityWarningBadgeText(
        for status: EdgeRegistryCompatibilityStatus
    ) -> String? {
        switch status {
        case .compatible:
            return nil
        case let .incompatibleHost(required, _):
            return "需 EdgeDeck v\(required)+"
        case .unsupportedPlatform:
            return "不支持当前平台"
        }
    }

    public static func compatibilityDetailMessage(
        for status: EdgeRegistryCompatibilityStatus,
        availableVersion: String? = nil
    ) -> String? {
        switch status {
        case .compatible:
            return nil
        case let .incompatibleHost(required, current):
            if let availableVersion, !availableVersion.isEmpty {
                return "v\(availableVersion) 需要 EdgeDeck v\(required)+（当前主机 v\(current)），请先升级 EdgeDeck。"
            }
            return "该插件需要 EdgeDeck v\(required)+（当前主机 v\(current)）。"
        case let .unsupportedPlatform(current, available):
            let availableText = available.isEmpty ? "其他架构" : available.joined(separator: " / ")
            if let availableVersion, !availableVersion.isEmpty {
                return "v\(availableVersion) 暂不支持当前架构（\(current)），可用平台：\(availableText)。"
            }
            return "该插件暂不支持当前架构（\(current)），可用平台：\(availableText)。"
        }
    }

    public static func formattedOriginLabel(
        for result: EdgeRegistryUpgradeResult,
        isOfficial: Bool = true
    ) -> String {
        if result.wasUpgrade {
            let previous = result.previousVersion ?? "?"
            let transition = "v\(previous) → v\(result.newVersion)"
            if result.signatureVerified {
                return isOfficial
                    ? "官方已验签 · 原子升级 (\(transition))"
                    : "第三方已验签 · 原子升级 (\(transition))"
            }
            return "SHA-256 已校验 · 原子升级 (\(transition))"
        }
        if result.signatureVerified {
            return isOfficial ? "官方已验签 · 远程安装" : "第三方已验签 · 远程安装"
        }
        return "SHA-256 已校验 · 远程安装"
    }

    public static func localizedErrorMessage(_ error: Error) -> String {
        guard let marketError = error as? EdgeMarketplaceError else {
            return error.localizedDescription
        }
        switch marketError {
        case let .insecureFeedURL(url):
            return "安全拦截：订阅源与下载地址仅支持 https://（已拒绝 \(url)）"
        case let .feedResponseTooLarge(size):
            return "安全拦截：插件索引响应超过 512 KB 上限（\(size) 字节）"
        case let .feedFetchFailed(message):
            return "拉取插件索引失败：\(message)"
        case let .invalidFeedFormat(message):
            return "插件索引 JSON 格式无效：\(message)"
        case let .invalidArchive(message):
            return "扩展包格式无效：\(message)"
        case let .archivePathTraversal(entry):
            return "安全拦截（Zip-Slip 路径穿越）：压缩包包含非法路径「\(entry)」，已拒绝导入"
        case let .archiveSymlinkRejected(entry):
            return "安全拦截（符号链接拒绝）：压缩包包含符号链接「\(entry)」，已拒绝导入"
        case let .archiveTooLarge(bytes):
            let mb = String(format: "%.1f", Double(bytes) / 1_048_576.0)
            return "安全拦截（体积超限）：解压体积 \(mb) MB 超过 10 MB 上限"
        case let .archiveTooManyFiles(count):
            return "安全拦截（文件数超限）：压缩包包含 \(count) 个文件，超过 128 上限"
        case let .manifestMissingOrInvalid(message):
            return "扩展 manifest.json 校验失败：\(message)"
        case let .checksumMismatch(expected, actual):
            return "安全拦截（SHA-256 校验不匹配）：期望 \(expected.prefix(12))…，实际 \(actual.prefix(12))…，已拒绝替换"
        case let .templateNotFound(name):
            return "未在本地模板目录找到内置模板「\(name)」"
        case let .io(message):
            return message
        case let .unsupportedProtocolVersion(version):
            return "不支持的插件源协议版本（v\(version)），当前 EdgeDeck 仅支持 Registry v1"
        case let .treeChecksumMismatch(expected, actual):
            return "安全拦截（目录树 SHA-256 不匹配）：期望 \(expected.prefix(12))…，实际 \(actual.prefix(12))…，已拒绝替换"
        case let .signatureVerificationFailed(message):
            return "安全拦截（Ed25519 签名验证失败）：\(message)"
        case let .incompatibleHostVersion(required, current):
            return "宿主版本不兼容：该插件需要 EdgeDeck v\(required)+（当前为 v\(current)）"
        case let .unsupportedPlatform(platform):
            return "当前架构不受支持：该插件暂无适用于 \(platform) 的安装包"
        case let .atomicSwapFailed(message):
            return "原子更新失败（已自动回滚至旧版本，个人配置完好）：\(message)"
        case let .downloadFailed(message):
            return "下载扩展包失败（主源与镜像均不可用）：\(message)"
        }
    }

    func showStatus(_ text: String, tone: String) {
        statusBannerText = text
        statusBannerTone = tone
    }
}
