import AppKit
import EdgeDeckCore
import SwiftUI

// MARK: - One-Click Local Web Services & Project HTML Workbenches Collector

public struct EdgeWorkbenchCollectorView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    public let side: EdgeDockSide
    @ObservedObject public var preferences: EdgeDeckPreferences
    @ObservedObject public var pinnedStore: EdgePinnedDockStore
    public let discoveredServices: [EdgeDiscoveredWebService]
    public let isScanningServices: Bool
    public let onScanServices: @MainActor () -> Void
    public let onStatusNotice: @MainActor (String) -> Void
    public let onDone: @MainActor () -> Void

    @State private var keywordDraft: String = ""
    @State private var discoveredWorkbenches: [EdgeDiscoveredWorkbench] = []
    @State private var isScanningWorkbenches: Bool = false

    private static let presetKeywords = ["html", "idx", "index", "工作台", "dashboard", "素材"]

    public init(
        side: EdgeDockSide,
        preferences: EdgeDeckPreferences,
        pinnedStore: EdgePinnedDockStore,
        discoveredServices: [EdgeDiscoveredWebService],
        isScanningServices: Bool,
        onScanServices: @escaping @MainActor () -> Void,
        onStatusNotice: @escaping @MainActor (String) -> Void,
        onDone: @escaping @MainActor () -> Void
    ) {
        self.side = side
        self.preferences = preferences
        self.pinnedStore = pinnedStore
        self.discoveredServices = discoveredServices
        self.isScanningServices = isScanningServices
        self.onScanServices = onScanServices
        self.onStatusNotice = onStatusNotice
        self.onDone = onDone
    }

    private var tokens: EdgeSkinTokens {
        EdgeChromePalette.tokens(for: appearanceMode, activeSkin: activeSkin, colorScheme: colorScheme)
    }

    private var unpinnedServices: [EdgeDiscoveredWebService] {
        discoveredServices.filter { !isServicePinned($0) }
    }

    private var unpinnedWorkbenches: [EdgeDiscoveredWorkbench] {
        discoveredWorkbenches.filter { !isWorkbenchPinned($0) }
    }

    private var totalUnpinnedCount: Int {
        unpinnedServices.count + unpinnedWorkbenches.count
    }

    public var body: some View {
        let emerald = EdgeLiveRunningDot.emeraldColor(isDark: tokens.isDark)

        VStack(alignment: .leading, spacing: 10) {
            headerCard(emerald: emerald)
                .padding(.horizontal, 12)
                .padding(.top, 8)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 10) {
                    keywordsConfigCard
                    directoriesConfigCard
                    runningServicesSection(emerald: emerald)
                    projectWorkbenchesSection
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 18)
            }
            .scrollIndicators(.hidden)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            rescanAll()
        }
        .onChange(of: preferences.workbenchKeywords) { _ in
            rescanProjectWorkbenches()
        }
        .onChange(of: preferences.workbenchScanDirectories) { _ in
            rescanProjectWorkbenches()
        }
    }

    private func headerCard(emerald: Color) -> some View {
        EdgeGlassCard(cornerRadius: EdgeArchitecturalMetrics.innerCardCornerRadius, padding: 13) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "globe")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(tokens.accent)
                    Text("一键收拢工作台")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(tokens.primaryText)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button {
                        rescanAll()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    .buttonStyle(EdgeIconButtonStyle(size: 24))
                    .help("重新扫描本地服务与工程 HTML")
                }

                Text("自动发现本机运行中的 Web 服务，并按自定义关键字扫描自选工程目录中的 HTML / IDX 工作台。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(tokens.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 6) {
                    Button(totalUnpinnedCount > 0 ? "收拢全部 (\(totalUnpinnedCount))" : "已全部固定") {
                        collectAll()
                    }
                    .buttonStyle(EdgeTextActionButtonStyle(prominent: totalUnpinnedCount > 0))
                    .disabled(totalUnpinnedCount == 0)

                    Spacer(minLength: 4)

                    if !discoveredServices.isEmpty {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(emerald)
                                .frame(width: 5.5, height: 5.5)
                            Text(verbatim: "\(discoveredServices.count) 服务在线")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(emerald)
                        }
                    }
                }
            }
        }
    }

    private var keywordsConfigCard: some View {
        EdgeGlassCard(cornerRadius: EdgeArchitecturalMetrics.innerCardCornerRadius, padding: 12) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text("过滤关键字")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(tokens.primaryText)
                    Spacer(minLength: 4)
                    Text("匹配文件名、目录或 <title>")
                        .font(.system(size: 9.5))
                        .foregroundStyle(tokens.tertiaryText)
                }

                if !preferences.workbenchKeywords.isEmpty {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 66), spacing: 5)], alignment: .leading, spacing: 5) {
                        ForEach(preferences.workbenchKeywords, id: \.self) { kw in
                            HStack(spacing: 4) {
                                Text(kw)
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(tokens.primaryText)
                                    .lineLimit(1)
                                Spacer(minLength: 2)
                                Button {
                                    preferences.workbenchKeywords.removeAll { $0.caseInsensitiveCompare(kw) == .orderedSame }
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 8.5, weight: .bold))
                                        .foregroundStyle(tokens.tertiaryText)
                                }
                                .buttonStyle(.plain)
                                .help("移除关键字「\(kw)」")
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(tokens.subtleSurface)
                            )
                        }
                    }
                }

                HStack(spacing: 6) {
                    TextField("输入关键字回车添加（如 html / idx / 工作台）", text: $keywordDraft)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(EdgeChromePalette.inputBackground(for: colorScheme))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(EdgeChromePalette.inputBorder(for: colorScheme), lineWidth: 0.85)
                        )
                        .onSubmit {
                            addKeywordFromDraft()
                        }

                    Button("添加") {
                        addKeywordFromDraft()
                    }
                    .buttonStyle(EdgeTextActionButtonStyle())
                    .disabled(keywordDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        Text("预设：")
                            .font(.system(size: 9.5))
                            .foregroundStyle(tokens.tertiaryText)
                        ForEach(Self.presetKeywords, id: \.self) { preset in
                            let active = preferences.workbenchKeywords.contains {
                                $0.caseInsensitiveCompare(preset) == .orderedSame
                            }
                            Button {
                                if !active {
                                    preferences.workbenchKeywords.append(preset)
                                }
                            } label: {
                                Text(active ? "✓ \(preset)" : "+ \(preset)")
                                    .font(.system(size: 9.5, weight: .medium))
                                    .foregroundStyle(active ? tokens.accent : tokens.secondaryText)
                                    .padding(.horizontal, 6.5)
                                    .padding(.vertical, 3)
                                    .background(
                                        Capsule(style: .continuous)
                                            .fill(active ? tokens.accent.opacity(tokens.isDark ? 0.16 : 0.11) : tokens.subtleSurface)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private var directoriesConfigCard: some View {
        EdgeGlassCard(cornerRadius: EdgeArchitecturalMetrics.innerCardCornerRadius, padding: 12) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    Text("工程扫描目录")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(tokens.primaryText)
                    Spacer(minLength: 4)
                    Button("+ 添加工程目录") {
                        pickProjectDirectory()
                    }
                    .buttonStyle(EdgeTextActionButtonStyle(prominent: preferences.workbenchScanDirectories.isEmpty))
                }

                if preferences.workbenchScanDirectories.isEmpty {
                    Text("尚未选择工程目录。点击右上角「+ 添加工程目录」后，将按上方关键字发现所有匹配的 HTML 工作台（零冷启动权限弹窗）。")
                        .font(.system(size: 10.5))
                        .foregroundStyle(tokens.tertiaryText)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    VStack(spacing: 4) {
                        ForEach(preferences.workbenchScanDirectories, id: \.self) { dir in
                            HStack(spacing: 6) {
                                Image(systemName: "folder.fill")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(tokens.accent)
                                Text((dir as NSString).abbreviatingWithTildeInPath)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(tokens.primaryText)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer(minLength: 4)
                                Button {
                                    preferences.workbenchScanDirectories.removeAll { $0 == dir }
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 11))
                                        .foregroundStyle(tokens.tertiaryText)
                                }
                                .buttonStyle(.plain)
                                .help("移除目录")
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(tokens.subtleSurface)
                            )
                        }
                    }
                }
            }
        }
    }

    private func runningServicesSection(emerald: Color) -> some View {
        let okColor = EdgeChromePalette.toneColor("ok", for: tokens)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: "bolt.horizontal.circle.fill")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(emerald)
                Text("运行中的本地 Web 服务")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(tokens.primaryText)
                Text(verbatim: "(\(discoveredServices.count))")
                    .font(.system(size: 10.5).monospacedDigit())
                    .foregroundStyle(tokens.tertiaryText)
                Spacer(minLength: 4)
                if isScanningServices {
                    ProgressView().controlSize(.mini).scaleEffect(0.75)
                }
            }

            if discoveredServices.isEmpty {
                Text("当前未检测到本机监听端口上的 HTTP 工作台。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(tokens.tertiaryText)
                    .padding(.vertical, 4)
            } else {
                ForEach(discoveredServices) { service in
                    let pinned = isServicePinned(service)
                    EdgeGlassCard(cornerRadius: 11, padding: 10) {
                        HStack(spacing: 8) {
                            Circle()
                                .fill(emerald)
                                .frame(width: 7, height: 7)
                            VStack(alignment: .leading, spacing: 1.5) {
                                Text(service.title)
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(tokens.primaryText)
                                    .lineLimit(1)
                                Text(verbatim: "\(service.urlString) · \(service.processName)")
                                    .font(.system(size: 10))
                                    .foregroundStyle(tokens.secondaryText)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 4)
                            if pinned {
                                Text("已固定")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(okColor)
                            } else {
                                Button("固定") {
                                    pinService(service)
                                }
                                .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                            }
                        }
                    }
                }
            }
        }
    }

    private var projectWorkbenchesSection: some View {
        let okColor = EdgeChromePalette.toneColor("ok", for: tokens)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: "doc.richtext")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(tokens.accent)
                Text("命中的工程 HTML 工作台")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(tokens.primaryText)
                Text(verbatim: "(\(discoveredWorkbenches.count))")
                    .font(.system(size: 10.5).monospacedDigit())
                    .foregroundStyle(tokens.tertiaryText)
                Spacer(minLength: 4)
                if isScanningWorkbenches {
                    ProgressView().controlSize(.mini).scaleEffect(0.75)
                }
            }

            if discoveredWorkbenches.isEmpty {
                Text(preferences.workbenchScanDirectories.isEmpty ? "添加工程目录后将在此展示匹配结果。" : "所选目录中暂未命中当前关键字的 HTML 文件。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(tokens.tertiaryText)
                    .padding(.vertical, 4)
            } else {
                ForEach(discoveredWorkbenches) { wb in
                    let pinned = isWorkbenchPinned(wb)
                    EdgeGlassCard(cornerRadius: 11, padding: 10) {
                        HStack(spacing: 8) {
                            Image(systemName: "doc.text.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(pinned ? okColor : tokens.accent)
                                .frame(width: 18)

                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 5) {
                                    Text(wb.title)
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .foregroundStyle(tokens.primaryText)
                                        .lineLimit(1)
                                    Text("命中 \(wb.matchedKeyword)")
                                        .font(.system(size: 9, weight: .semibold))
                                        .foregroundStyle(tokens.accent)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1.5)
                                        .background(
                                            Capsule(style: .continuous)
                                                .fill(tokens.accent.opacity(tokens.isDark ? 0.16 : 0.11))
                                        )
                                }
                                Text((wb.filePath as NSString).abbreviatingWithTildeInPath)
                                    .font(.system(size: 10))
                                    .foregroundStyle(tokens.secondaryText)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }

                            Spacer(minLength: 4)

                            if pinned {
                                Text("已固定")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(okColor)
                            } else {
                                Button("固定") {
                                    pinWorkbench(wb)
                                }
                                .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                            }
                        }
                    }
                }
            }
        }
    }

    private func addKeywordFromDraft() {
        let trimmed = keywordDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if !preferences.workbenchKeywords.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            preferences.workbenchKeywords.append(trimmed)
        }
        keywordDraft = ""
    }

    private func pickProjectDirectory() {
        let panel = NSOpenPanel()
        panel.title = "选择工程目录"
        panel.message = "EdgeDeck 将按你的关键字发现目录中的 HTML / IDX 工作台文件。"
        panel.prompt = "选择目录"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK {
            for url in panel.urls {
                let path = url.standardizedFileURL.path
                if !preferences.workbenchScanDirectories.contains(path) {
                    preferences.workbenchScanDirectories.append(path)
                }
            }
        }
    }

    private func rescanAll() {
        onScanServices()
        rescanProjectWorkbenches()
    }

    private func rescanProjectWorkbenches() {
        let roots = preferences.workbenchScanDirectories.map { URL(fileURLWithPath: $0, isDirectory: true) }
        let keywords = preferences.workbenchKeywords
        guard !roots.isEmpty, !keywords.isEmpty else {
            discoveredWorkbenches = []
            return
        }
        isScanningWorkbenches = true
        Task.detached(priority: .userInitiated) {
            let found = EdgeLocalDiscovery.discoverLocalWorkbenches(roots: roots, keywords: keywords)
            await MainActor.run {
                self.discoveredWorkbenches = found
                self.isScanningWorkbenches = false
            }
        }
    }

    private func isServicePinned(_ service: EdgeDiscoveredWebService) -> Bool {
        pinnedStore.items(for: side).contains { item in
            guard item.kind == .webURL,
                  let ep = EdgeLocalServiceProbe.loopbackEndpoint(for: item.target) else {
                return false
            }
            return Int(ep.port) == service.port
        }
    }

    private func isWorkbenchPinned(_ wb: EdgeDiscoveredWorkbench) -> Bool {
        pinnedStore.items(for: side).contains { item in
            guard item.kind == .localHTML else { return false }
            let resolved = URL(fileURLWithPath: item.target).standardizedFileURL.resolvingSymlinksInPath().path
            return resolved == wb.filePath
        }
    }

    private func pinService(_ service: EdgeDiscoveredWebService) {
        if let created = try? pinnedStore.pin(urlString: service.urlString, title: service.title, side: side) {
            onStatusNotice("已固定工作台「\(created.title)」")
        }
    }

    private func pinWorkbench(_ wb: EdgeDiscoveredWorkbench) {
        if let created = try? pinnedStore.pin(fileURL: URL(fileURLWithPath: wb.filePath), title: wb.title, side: side) {
            onStatusNotice("已固定 HTML 工作台「\(created.title)」")
        }
    }

    private func collectAll() {
        var added = 0
        for service in unpinnedServices {
            if (try? pinnedStore.pin(urlString: service.urlString, title: service.title, side: side)) != nil {
                added += 1
            }
        }
        for wb in unpinnedWorkbenches {
            if (try? pinnedStore.pin(fileURL: URL(fileURLWithPath: wb.filePath), title: wb.title, side: side)) != nil {
                added += 1
            }
        }
        onStatusNotice(added > 0 ? "已一键收拢 \(added) 个工作台" : "工作台均已收拢")
        onDone()
    }
}
