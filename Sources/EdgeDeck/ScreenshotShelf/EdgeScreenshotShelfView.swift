import AppKit
import EdgeDeckCore
import ImageIO
import QuickLookUI
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Screenshot Shelf Filter & Layout Modes

public enum EdgeScreenshotFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case recent
    case pinned

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .all: return "全部"
        case .recent: return "最近"
        case .pinned: return "已收藏"
        }
    }

    public var symbolName: String {
        switch self {
        case .all: return "square.grid.2x2"
        case .recent: return "clock"
        case .pinned: return "pin.fill"
        }
    }
}

public enum EdgeScreenshotLayout: String, CaseIterable, Identifiable, Sendable {
    case grid
    case filmstrip

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .grid: return "网格"
        case .filmstrip: return "列表"
        }
    }

    public var symbolName: String {
        switch self {
        case .grid: return "square.grid.2x2"
        case .filmstrip: return "list.bullet"
        }
    }
}

// MARK: - Native QuickLook Preview Controller

public final class EdgeQuickLookPreviewItem: NSObject, QLPreviewItem, @unchecked Sendable {
    public let previewItemURL: URL!
    public let previewItemTitle: String!

    public init(url: URL, title: String? = nil) {
        self.previewItemURL = url.standardizedFileURL
        self.previewItemTitle = title ?? url.lastPathComponent
        super.init()
    }
}

private final class EdgeQuickLookItemBox: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [EdgeQuickLookPreviewItem] = []

    func replace(with newItems: [EdgeQuickLookPreviewItem]) {
        lock.lock()
        items = newItems
        lock.unlock()
    }

    func count() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return items.count
    }

    func item(at index: Int) -> EdgeQuickLookPreviewItem? {
        lock.lock()
        defer { lock.unlock() }
        guard items.indices.contains(index) else { return nil }
        return items[index]
    }
}

/// Zero-copy native macOS `QLPreviewPanel` coordinator for screenshot inspection.
@MainActor
public final class EdgeQuickLookController: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    public static let shared = EdgeQuickLookController()

    private let itemBox = EdgeQuickLookItemBox()

    public override init() {
        super.init()
    }

    public func preview(item: EdgeScreenshotItem, in collection: [EdgeScreenshotItem]) {
        let ordered = collection.isEmpty ? [item] : collection
        let previewItems = ordered.map {
            EdgeQuickLookPreviewItem(url: $0.url, title: $0.filename)
        }
        let targetIndex = ordered.firstIndex(where: { $0.id == item.id }) ?? 0
        present(previewItems: previewItems, selectedIndex: targetIndex)
    }

    public func preview(url: URL, title: String? = nil) {
        present(previewItems: [EdgeQuickLookPreviewItem(url: url, title: title)], selectedIndex: 0)
    }

    public func closePreviewIfVisible() {
        guard QLPreviewPanel.sharedPreviewPanelExists(),
              let panel = QLPreviewPanel.shared(),
              panel.isVisible else {
            return
        }
        panel.orderOut(nil)
    }

    private func present(previewItems: [EdgeQuickLookPreviewItem], selectedIndex: Int) {
        guard !previewItems.isEmpty, let panel = QLPreviewPanel.shared() else { return }
        itemBox.replace(with: previewItems)
        let clamped = min(max(selectedIndex, 0), previewItems.count - 1)
        panel.dataSource = self
        panel.delegate = self
        panel.reloadData()
        panel.currentPreviewItemIndex = clamped
        NSApplication.shared.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    nonisolated public func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        itemBox.count()
    }

    nonisolated public func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        itemBox.item(at: index)
    }
}

// MARK: - Thread-Safe Multi-File Drop Collector

private final class EdgeDroppedURLCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var remaining: Int
    private var collected: [URL] = []
    private let completion: @Sendable ([URL]) -> Void

    init(expectedCount: Int, completion: @escaping @Sendable ([URL]) -> Void) {
        self.remaining = expectedCount
        self.completion = completion
    }

    func record(_ url: URL?) {
        lock.lock()
        if let url, url.isFileURL {
            collected.append(url.standardizedFileURL)
        }
        remaining -= 1
        let finished = remaining <= 0
        let snapshot = finished ? collected : []
        lock.unlock()

        if finished {
            completion(snapshot)
        }
    }
}

// MARK: - Left-Edge Screenshot Clothesline / Shelf View

public struct EdgeScreenshotShelfView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    @ObservedObject public var store: EdgeScreenshotShelfStore
    @ObservedObject public var preferences: EdgeDeckPreferences
    public let onAuthorizedFolderChanged: (@MainActor () -> Void)?
    public let onDropCompleted: (@MainActor () -> Void)?
    public let onRouteNonImageDrop: (@MainActor ([URL]) -> Void)?

    @State private var selectedFilter: EdgeScreenshotFilter
    @State private var layout: EdgeScreenshotLayout
    @State private var isDropTargeted: Bool = false
    @State private var feedbackText: String?
    @State private var feedbackTone: String = "info"

    private static let gridColumns: [GridItem] = [
        GridItem(.flexible(minimum: 0), spacing: 8),
        GridItem(.flexible(minimum: 0), spacing: 8),
    ]

    public init(
        store: EdgeScreenshotShelfStore = .shared,
        preferences: EdgeDeckPreferences = .shared,
        initialFilter: EdgeScreenshotFilter = .all,
        initialLayout: EdgeScreenshotLayout = .grid,
        onAuthorizedFolderChanged: (@MainActor () -> Void)? = nil,
        onDropCompleted: (@MainActor () -> Void)? = nil,
        onRouteNonImageDrop: (@MainActor ([URL]) -> Void)? = nil
    ) {
        self.store = store
        self.preferences = preferences
        self.onAuthorizedFolderChanged = onAuthorizedFolderChanged
        self.onDropCompleted = onDropCompleted
        self.onRouteNonImageDrop = onRouteNonImageDrop
        self._selectedFilter = State(initialValue: initialFilter)
        self._layout = State(initialValue: initialLayout)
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

    private var displayedItems: [EdgeScreenshotItem] {
        switch selectedFilter {
        case .all:
            return store.items
        case .recent:
            return store.recentItems
        case .pinned:
            return store.pinnedItems
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            headerActionStrip

            if store.requiresSystemFolderAuthorization {
                systemFolderAuthorizationCallout
            }

            if let activeNotice = resolvedNotice {
                feedbackStrip(text: activeNotice.text, tone: activeNotice.tone)
            }

            filterBar

            ZStack {
                contentBody
                if isDropTargeted {
                    dropTargetOverlay
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                handleFileDrop(providers)
            }
            .onChange(of: isDropTargeted) { targeted in
                if !targeted {
                    onDropCompleted?()
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            store.cancelScheduledPurge()
            store.refreshNow()
        }
    }

    // MARK: - Header Action Strip (Zero Nested Bordered Banners)

    private var headerActionStrip: some View {
        HStack(spacing: 6) {
            Button {
                captureClipboard()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "doc.on.clipboard.fill")
                        .font(.system(size: 11, weight: .semibold))
                    Text("抓剪贴板")
                        .font(.system(size: 11.5, weight: .semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(tokens.activePillText)
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(
                    Capsule(style: .continuous)
                        .fill(tokens.activePillFill)
                )
            }
            .buttonStyle(.plain)
            .help("手动抓取剪贴板图片（自动跳过密码管理器隐私内容）")
            .accessibilityIdentifier("edgedeck.screenshots.captureClipboard")

            Spacer(minLength: 4)

            layoutToggleButton

            Button {
                store.refreshNow()
                showFeedback("已刷新截图架（共 \(store.items.count) 张）", tone: "info")
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(EdgeIconButtonStyle(size: 26))
            .help("刷新截图列表")
            .accessibilityIdentifier("edgedeck.screenshots.refresh")

            Button {
                openStagingDirectory()
            } label: {
                Image(systemName: "folder")
            }
            .buttonStyle(EdgeIconButtonStyle(size: 26))
            .help("在访达中打开截图暂存目录")
            .accessibilityIdentifier("edgedeck.screenshots.openStaging")

            autoActionsMenuButton
        }
    }

    private var layoutToggleButton: some View {
        Button {
            withAnimation(.spring(response: 0.24, dampingFraction: 0.92)) {
                layout = (layout == .grid) ? .filmstrip : .grid
            }
        } label: {
            HStack(spacing: 3.5) {
                Image(systemName: layout.symbolName)
                    .font(.system(size: 10, weight: .semibold))
                Text(layout.displayName)
                    .font(.system(size: 10.5, weight: .semibold))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .foregroundStyle(tokens.primaryText)
            .padding(.horizontal, 8.5)
            .padding(.vertical, 5)
            .background(
                Capsule(style: .continuous)
                    .fill(tokens.subtleSurface)
            )
        }
        .buttonStyle(.plain)
        .help(layout == .grid ? "当前网格视图，点击切换列表视图" : "当前列表视图，点击切换网格视图")
        .accessibilityIdentifier("edgedeck.screenshots.layout.toggle")
    }

    private var autoActionsMenuButton: some View {
        Menu {
            Toggle(
                "截图后自动复制到剪贴板",
                isOn: $preferences.autoCopyNewScreenshotToClipboard
            )
            Toggle(
                "截图后自动弹出左侧栏并高亮预览",
                isOn: $preferences.autoRevealDrawerOnNewScreenshot
            )
            if store.authorizedFolderURL != nil {
                Divider()
                Button("取消关联外部截图目录", role: .destructive) {
                    unlinkAuthorizedFolder()
                }
            }
        } label: {
            Image(systemName: "gearshape")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(tokens.secondaryText)
                .frame(width: 26, height: 26)
                .background(
                    Circle()
                        .fill(tokens.subtleSurface)
                )
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("新截图自动动作设置")
        .accessibilityIdentifier("edgedeck.screenshots.autoActions")
    }

    // MARK: - Zero-TCC System Folder Authorization Callout

    private var systemFolderAuthorizationCallout: some View {
        let folderName = store.systemScreencaptureDirectory.lastPathComponent
        return VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .top, spacing: 7) {
                Image(systemName: "hand.raised.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(tokens.accent)
                    .padding(.top, 1)

                VStack(alignment: .leading, spacing: 2) {
                    Text("系统截图目录尚未关联")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(tokens.primaryText)

                    Text("macOS 当前保存截图至「\(folderName)」。为守住首启零隐私弹窗，EdgeDeck 不会静默读取桌面，按需授权即可自动同步。")
                        .font(.system(size: 10.5))
                        .foregroundStyle(tokens.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            HStack(spacing: 6) {
                Button {
                    promptSystemFolderAuthorization()
                } label: {
                    HStack(spacing: 4.5) {
                        Image(systemName: "folder.badge.plus")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text("关联系统截图目录")
                    }
                }
                .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                .accessibilityIdentifier("edgedeck.screenshots.authorizeFolder")

                Spacer(minLength: 0)
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(tokens.accent.opacity(tokens.isDark ? 0.11 : 0.075))
        )
    }

    // MARK: - Feedback & Filter Bar

    private var resolvedNotice: (text: String, tone: String)? {
        if let feedbackText, !feedbackText.isEmpty {
            return (feedbackText, feedbackTone)
        }
        if let err = store.lastErrorMessage, !err.isEmpty {
            return (err, "error")
        }
        return nil
    }

    private func feedbackStrip(text: String, tone: String) -> some View {
        let color = EdgeChromePalette.toneColor(tone, for: effectiveColorScheme)
        return HStack(spacing: 6) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)

            Text(text)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(tokens.primaryText)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 4)

            Button {
                feedbackText = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(tokens.tertiaryText)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6.5)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(color.opacity(tokens.isDark ? 0.14 : 0.09))
        )
    }

    private var filterBar: some View {
        HStack(spacing: 5) {
            ForEach(EdgeScreenshotFilter.allCases) { filter in
                let isSelected = selectedFilter == filter
                let count = countForFilter(filter)
                Button {
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.92)) {
                        selectedFilter = filter
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(filter.displayName)
                            .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                        if count > 0 {
                            Text("\(count)")
                                .font(.system(size: 9.5, weight: .semibold))
                                .monospacedDigit()
                                .opacity(isSelected ? 0.78 : 0.65)
                        }
                    }
                    .foregroundStyle(isSelected ? tokens.activePillText : tokens.secondaryText)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        Capsule(style: .continuous)
                            .fill(isSelected ? tokens.activePillFill : tokens.inactivePillFill)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("edgedeck.screenshots.filter.\(filter.rawValue)")
            }

            Spacer(minLength: 0)
        }
    }

    private func countForFilter(_ filter: EdgeScreenshotFilter) -> Int {
        switch filter {
        case .all: return store.items.count
        case .recent: return store.recentItems.count
        case .pinned: return store.pinnedItems.count
        }
    }

    // MARK: - Content Grid / Filmstrip / Empty State

    @ViewBuilder
    private var contentBody: some View {
        let items = displayedItems
        if items.isEmpty {
            emptyStateView
        } else {
            ScrollView(.vertical, showsIndicators: false) {
                switch layout {
                case .grid:
                    LazyVGrid(columns: Self.gridColumns, spacing: 8) {
                        ForEach(items) { item in
                            EdgeScreenshotGridTile(
                                item: item,
                                store: store,
                                tokens: tokens,
                                onQuickLook: {
                                    EdgeQuickLookController.shared.preview(item: item, in: items)
                                },
                                onCopy: { copyScreenshotToPasteboard(item) },
                                onPin: { pinItem(item) },
                                onReveal: { revealInFinder(item) },
                                onDelete: { deleteItem(item) }
                            )
                        }
                    }
                    .padding(.bottom, 16)

                case .filmstrip:
                    LazyVStack(spacing: 8) {
                        ForEach(items) { item in
                            EdgeScreenshotFilmstripCard(
                                item: item,
                                store: store,
                                tokens: tokens,
                                onQuickLook: {
                                    EdgeQuickLookController.shared.preview(item: item, in: items)
                                },
                                onCopy: { copyScreenshotToPasteboard(item) },
                                onPin: { pinItem(item) },
                                onReveal: { revealInFinder(item) },
                                onDelete: { deleteItem(item) }
                            )
                        }
                    }
                    .padding(.bottom, 16)
                }
            }
            .edgeScrollBottomFade(height: 14)
        }
    }

    private var emptyStateView: some View {
        VStack(spacing: 10) {
            Spacer(minLength: 14)

            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(tokens.subtleSurface)
                    .frame(width: 46, height: 46)
                Image(systemName: selectedFilter == .pinned ? "pin.slash" : "photo.on.rectangle.angled")
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(tokens.accent)
            }

            VStack(spacing: 4) {
                Text(selectedFilter == .pinned ? "还没有收藏的截图" : "截图晾衣绳空空如也")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(tokens.primaryText)

                Text(
                    selectedFilter == .pinned
                        ? "点击任意截图上的图钉图标，即可跨卷安全复制到收藏区长期保留。"
                        : "拖入图片文件、点击上方「抓剪贴板」，或关联系统截图目录后即可随时拖出至任意对话与文档。"
                )
                .font(.system(size: 11))
                .foregroundStyle(tokens.secondaryText)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12)
            }

            HStack(spacing: 8) {
                Button {
                    captureClipboard()
                } label: {
                    Label("抓剪贴板", systemImage: "doc.on.clipboard")
                }
                .buttonStyle(EdgeTextActionButtonStyle(prominent: true))

                if store.requiresSystemFolderAuthorization {
                    Button {
                        promptSystemFolderAuthorization()
                    } label: {
                        Label("关联目录", systemImage: "folder.badge.plus")
                    }
                    .buttonStyle(EdgeTextActionButtonStyle())
                }
            }

            Spacer(minLength: 14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var dropTargetOverlay: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(tokens.accent.opacity(tokens.isDark ? 0.16 : 0.10))
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(
                    tokens.accent.opacity(0.75),
                    style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])
                )

            VStack(spacing: 6) {
                Image(systemName: "arrow.down.doc.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(tokens.accent)
                Text("松手暂存截图到左侧架")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(tokens.primaryText)
            }
        }
        .allowsHitTesting(false)
    }

    // MARK: - Actions

    private func captureClipboard() {
        do {
            let item = try store.captureFromPasteboard()
            showFeedback("已暂存剪贴板截图：\(item.filename)", tone: "ok")
        } catch let error as EdgeScreenshotError {
            switch error {
            case .clipboardConcealed:
                showFeedback("已按隐私守卫跳过密码管理器或临时剪贴板内容", tone: "warn")
            case .clipboardNoImage:
                showFeedback("剪贴板中当前没有图片或图片文件", tone: "info")
            default:
                showFeedback(error.localizedDescription, tone: "error")
            }
        } catch {
            showFeedback(error.localizedDescription, tone: "error")
        }
    }

    private func promptSystemFolderAuthorization() {
        let panel = NSOpenPanel()
        panel.title = "关联系统截图目录"
        panel.message = "选择 macOS 截图保存目录（如桌面或自定义文件夹），EdgeDeck 仅在你明确授权后读取其中的图片。"
        panel.prompt = "授权关联"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.directoryURL = store.systemScreencaptureDirectory

        if panel.runModal() == .OK, let selectedURL = panel.url {
            store.authorizeFolder(selectedURL, storeBookmark: true)
            onAuthorizedFolderChanged?()
            showFeedback("已关联截图目录：\(selectedURL.lastPathComponent)", tone: "ok")
        }
    }

    private func unlinkAuthorizedFolder() {
        store.clearAuthorizedFolder()
        onAuthorizedFolderChanged?()
        showFeedback("已取消关联外部截图目录", tone: "info")
    }

    private func openStagingDirectory() {
        try? store.paths.ensureCoreDirectories()
        NSWorkspace.shared.open(store.paths.screenshotsStagingDirectory)
    }

    private func copyScreenshotToPasteboard(_ item: EdgeScreenshotItem) {
        _ = EdgeScreenshotShelfStore.copyScreenshotToPasteboard(item)
        showFeedback("已复制图片到剪贴板：\(item.filename)", tone: "ok")
    }

    private func pinItem(_ item: EdgeScreenshotItem) {
        do {
            let pinned = try store.pinScreenshot(item)
            showFeedback("已收藏固定：\(pinned.filename)", tone: "ok")
        } catch {
            showFeedback(error.localizedDescription, tone: "error")
        }
    }

    private func revealInFinder(_ item: EdgeScreenshotItem) {
        NSWorkspace.shared.activateFileViewerSelecting([item.url])
    }

    private func deleteItem(_ item: EdgeScreenshotItem) {
        do {
            try store.deleteScreenshot(item)
            showFeedback("已移除截图：\(item.filename)", tone: "info")
        } catch {
            showFeedback(error.localizedDescription, tone: "error")
        }
    }

    private func handleFileDrop(_ providers: [NSItemProvider]) -> Bool {
        let typeID = UTType.fileURL.identifier
        let matching = providers.filter { $0.hasItemConformingToTypeIdentifier(typeID) }
        guard !matching.isEmpty else { return false }

        isDropTargeted = false
        onDropCompleted?()

        let collector = EdgeDroppedURLCollector(expectedCount: matching.count) { urls in
            Task { @MainActor in
                guard !urls.isEmpty else { return }
                var imageURLs: [URL] = []
                var otherURLs: [URL] = []
                for url in urls {
                    let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                    if !isDir && EdgeScreenshotShelfStore.supportedExtensions.contains(url.pathExtension.lowercased()) {
                        imageURLs.append(url)
                    } else {
                        otherURLs.append(url)
                    }
                }

                var stagedCount = 0
                if !imageURLs.isEmpty {
                    do {
                        let staged = try store.stageDroppedImageURLs(imageURLs)
                        stagedCount = staged.count
                    } catch {
                        showFeedback(error.localizedDescription, tone: "error")
                    }
                }

                if !otherURLs.isEmpty {
                    if let onRouteNonImageDrop {
                        onRouteNonImageDrop(otherURLs)
                        if stagedCount > 0 {
                            showFeedback("已暂存 \(stagedCount) 张截图，其余文件已自动归类", tone: "ok")
                        }
                    } else if stagedCount == 0 {
                        showFeedback("未识别到完整图片文件（支持 PNG / JPG / HEIC / WebP）", tone: "warn")
                    } else {
                        showFeedback("已暂存 \(stagedCount) 张截图", tone: "ok")
                    }
                } else if stagedCount > 0 {
                    showFeedback("已暂存 \(stagedCount) 张截图", tone: "ok")
                } else {
                    showFeedback("未识别到完整图片文件（支持 PNG / JPG / HEIC / WebP）", tone: "warn")
                }
            }
        }

        for provider in matching {
            provider.loadItem(forTypeIdentifier: typeID, options: nil) { rawItem, _ in
                let resolvedURL: URL?
                if let data = rawItem as? Data {
                    resolvedURL = URL(dataRepresentation: data, relativeTo: nil)
                } else if let url = rawItem as? URL {
                    resolvedURL = url
                } else if let nsURL = rawItem as? NSURL {
                    resolvedURL = nsURL as URL
                } else if let pathString = rawItem as? String {
                    resolvedURL = URL(string: pathString) ?? URL(fileURLWithPath: pathString)
                } else {
                    resolvedURL = nil
                }
                collector.record(resolvedURL)
            }
        }
        return true
    }

    private func showFeedback(_ text: String, tone: String) {
        feedbackText = text
        feedbackTone = tone
    }
}

// MARK: - Grid Thumbnail Tile (Zero-Copy Drag Out + 3MB NSCache Async Downsample)

private struct EdgeScreenshotGridTile: View {
    let item: EdgeScreenshotItem
    @ObservedObject var store: EdgeScreenshotShelfStore
    let tokens: EdgeSkinTokens
    let onQuickLook: @MainActor () -> Void
    let onCopy: @MainActor () -> Void
    let onPin: @MainActor () -> Void
    let onReveal: @MainActor () -> Void
    let onDelete: @MainActor () -> Void

    @State private var thumbnail: NSImage?
    @State private var isHovered: Bool = false

    private var isHighlighted: Bool {
        store.highlightedScreenshotID == item.id
    }

    var body: some View {
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let highlightColor = EdgeLiveRunningDot.emeraldColor(isDark: tokens.isDark)

        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topLeading) {
                Color.clear
                    .frame(minWidth: 0, maxWidth: .infinity, minHeight: 86, maxHeight: 86)
                    .overlay {
                        thumbnailSurface
                    }
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .onTapGesture {
                        onQuickLook()
                    }

                HStack(spacing: 4) {
                    if item.isPinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 3)
                            .background(Capsule(style: .continuous).fill(tokens.accent))
                    }

                    Spacer(minLength: 0)

                    Text("\(item.pixelWidth)×\(item.pixelHeight)")
                        .font(.system(size: 8.5, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.92))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Capsule(style: .continuous).fill(Color.black.opacity(0.56)))
                }
                .padding(5)
                .allowsHitTesting(false)
            }
            .overlay(alignment: .bottomLeading) {
                if isHighlighted {
                    Text("新截图")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2.5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(highlightColor)
                        )
                        .padding(5)
                        .transition(
                            reduceMotion
                                ? .opacity
                                : .scale(scale: 0.85).combined(with: .opacity)
                        )
                        .allowsHitTesting(false)
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(item.filename)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(tokens.primaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)

                HStack(spacing: 4) {
                    Text(EdgeScreenshotFormatters.fileSize(item.fileSizeBytes))
                        .font(.system(size: 9.5))
                        .monospacedDigit()
                        .foregroundStyle(tokens.tertiaryText)
                        .lineLimit(1)

                    Spacer(minLength: 2)

                    tileMiniAction(symbol: "eye", help: "QuickLook 预览", action: onQuickLook)
                    tileMiniAction(symbol: "doc.on.doc", help: "复制图片", action: onCopy)
                    tileMiniAction(
                        symbol: item.isPinned ? "pin.fill" : "pin",
                        help: item.isPinned ? "已收藏固定" : "收藏固定",
                        active: item.isPinned,
                        action: onPin
                    )
                }
            }
            .padding(.horizontal, 2)
        }
        .frame(minWidth: 0, maxWidth: .infinity)
        .padding(7)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            isHovered ? tokens.hoverSurface : tokens.cardTop,
                            isHovered ? tokens.hoverSurface : tokens.cardBottom,
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(
                    isHighlighted
                        ? highlightColor
                        : (isHovered ? tokens.accent.opacity(0.38) : tokens.cardStrokeTop),
                    lineWidth: isHighlighted ? 2.0 : 0.75
                )
                .allowsHitTesting(false)
        )
        .shadow(
            color: isHighlighted ? highlightColor.opacity(tokens.isDark ? 0.42 : 0.28) : .clear,
            radius: isHighlighted ? 8 : 0,
            y: 0
        )
        .scaleEffect(isHighlighted && !reduceMotion ? 1.03 : 1.0)
        .animation(
            reduceMotion
                ? .easeOut(duration: 0.14)
                : .spring(response: 0.32, dampingFraction: 0.72),
            value: isHighlighted
        )
        .onHover { isHovered = $0 }
        .onDrag {
            NSItemProvider(contentsOf: item.url) ?? NSItemProvider()
        }
        .contextMenu {
            Button {
                onQuickLook()
            } label: {
                Label("QuickLook 预览", systemImage: "eye")
            }
            Button {
                onCopy()
            } label: {
                Label("复制图片到剪贴板", systemImage: "doc.on.doc")
            }
            if !item.isPinned {
                Button {
                    onPin()
                } label: {
                    Label("收藏固定（跨卷安全复制）", systemImage: "pin")
                }
            }
            Button {
                onReveal()
            } label: {
                Label("在访达中显示", systemImage: "folder")
            }
            Divider()
            Button(role: .destructive) {
                onDelete()
            } label: {
                Label(item.source == .staging || item.source == .pinned ? "删除" : "移至废纸篓", systemImage: "trash")
            }
        }
        .task(id: item.id) {
            thumbnail = await store.thumbnail(
                for: item,
                maxPixelSize: EdgeScreenshotShelfStore.defaultThumbnailMaxPixelSize
            )
        }
        .accessibilityIdentifier("edgedeck.screenshots.tile.\(item.filename)")
    }

    @ViewBuilder
    private var thumbnailSurface: some View {
        if let thumbnail {
            Image(nsImage: thumbnail)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fill)
        } else {
            ZStack {
                tokens.subtleSurface
                Image(systemName: "photo")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(tokens.tertiaryText)
            }
        }
    }

    private func tileMiniAction(
        symbol: String,
        help: String,
        active: Bool = false,
        action: @escaping @MainActor () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(active ? tokens.accent : tokens.secondaryText)
                .frame(width: 20, height: 20)
                .background(
                    Circle()
                        .fill(active ? tokens.accent.opacity(tokens.isDark ? 0.22 : 0.14) : tokens.subtleSurface)
                )
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

// MARK: - Filmstrip Compact Horizontal Card

private struct EdgeScreenshotFilmstripCard: View {
    let item: EdgeScreenshotItem
    @ObservedObject var store: EdgeScreenshotShelfStore
    let tokens: EdgeSkinTokens
    let onQuickLook: @MainActor () -> Void
    let onCopy: @MainActor () -> Void
    let onPin: @MainActor () -> Void
    let onReveal: @MainActor () -> Void
    let onDelete: @MainActor () -> Void

    @State private var thumbnail: NSImage?
    @State private var isHovered: Bool = false

    private var isHighlighted: Bool {
        store.highlightedScreenshotID == item.id
    }

    var body: some View {
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let highlightColor = EdgeLiveRunningDot.emeraldColor(isDark: tokens.isDark)

        HStack(spacing: 10) {
            ZStack(alignment: .topLeading) {
                Color.clear
                    .frame(width: 82, height: 56)
                    .overlay {
                        if let thumbnail {
                            Image(nsImage: thumbnail)
                                .resizable()
                                .interpolation(.high)
                                .aspectRatio(contentMode: .fill)
                        } else {
                            ZStack {
                                tokens.subtleSurface
                                Image(systemName: "photo")
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundStyle(tokens.tertiaryText)
                            }
                        }
                    }
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .onTapGesture {
                        onQuickLook()
                    }

                if item.isPinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(3.5)
                        .background(Circle().fill(tokens.accent))
                        .padding(4)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if isHighlighted {
                    Text("新截图")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(
                            Capsule(style: .continuous)
                                .fill(highlightColor)
                        )
                        .padding(4)
                        .transition(
                            reduceMotion
                                ? .opacity
                                : .scale(scale: 0.85).combined(with: .opacity)
                        )
                        .allowsHitTesting(false)
                }
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(item.filename)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(tokens.primaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)

                HStack(spacing: 5) {
                    Text("\(item.pixelWidth)×\(item.pixelHeight)")
                        .font(.system(size: 10))
                        .monospacedDigit()
                        .foregroundStyle(tokens.secondaryText)

                    Text("·")
                        .foregroundStyle(tokens.tertiaryText)

                    Text(EdgeScreenshotFormatters.fileSize(item.fileSizeBytes))
                        .font(.system(size: 10))
                        .monospacedDigit()
                        .foregroundStyle(tokens.secondaryText)
                }
                .lineLimit(1)

                HStack(spacing: 5) {
                    Text(item.source.displayName)
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(item.isPinned ? tokens.accent : tokens.tertiaryText)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            Capsule(style: .continuous)
                                .fill(
                                    item.isPinned
                                        ? tokens.accent.opacity(tokens.isDark ? 0.18 : 0.12)
                                        : tokens.subtleSurface
                                )
                        )

                    Spacer(minLength: 2)

                    filmstripAction(symbol: "eye", help: "QuickLook 预览", action: onQuickLook)
                    filmstripAction(symbol: "doc.on.doc", help: "复制图片", action: onCopy)
                    filmstripAction(
                        symbol: item.isPinned ? "pin.fill" : "pin",
                        help: item.isPinned ? "已收藏固定" : "收藏固定",
                        active: item.isPinned,
                        action: onPin
                    )
                    filmstripAction(symbol: "trash", help: "删除", destructive: true, action: onDelete)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            isHovered ? tokens.hoverSurface : tokens.cardTop,
                            isHovered ? tokens.hoverSurface : tokens.cardBottom,
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(
                    isHighlighted
                        ? highlightColor
                        : (isHovered ? tokens.accent.opacity(0.38) : tokens.cardStrokeTop),
                    lineWidth: isHighlighted ? 2.0 : 0.75
                )
                .allowsHitTesting(false)
        )
        .shadow(
            color: isHighlighted ? highlightColor.opacity(tokens.isDark ? 0.42 : 0.28) : .clear,
            radius: isHighlighted ? 8 : 0,
            y: 0
        )
        .scaleEffect(isHighlighted && !reduceMotion ? 1.03 : 1.0)
        .animation(
            reduceMotion
                ? .easeOut(duration: 0.14)
                : .spring(response: 0.32, dampingFraction: 0.72),
            value: isHighlighted
        )
        .onHover { isHovered = $0 }
        .onDrag {
            NSItemProvider(contentsOf: item.url) ?? NSItemProvider()
        }
        .contextMenu {
            Button { onQuickLook() } label: { Label("QuickLook 预览", systemImage: "eye") }
            Button { onCopy() } label: { Label("复制图片到剪贴板", systemImage: "doc.on.doc") }
            if !item.isPinned {
                Button { onPin() } label: { Label("收藏固定（跨卷安全复制）", systemImage: "pin") }
            }
            Button { onReveal() } label: { Label("在访达中显示", systemImage: "folder") }
            Divider()
            Button(role: .destructive) { onDelete() } label: {
                Label(item.source == .staging || item.source == .pinned ? "删除" : "移至废纸篓", systemImage: "trash")
            }
        }
        .task(id: item.id) {
            thumbnail = await store.thumbnail(
                for: item,
                maxPixelSize: EdgeScreenshotShelfStore.defaultThumbnailMaxPixelSize
            )
        }
    }

    private func filmstripAction(
        symbol: String,
        help: String,
        active: Bool = false,
        destructive: Bool = false,
        action: @escaping @MainActor () -> Void
    ) -> some View {
        let tint: Color = {
            if destructive {
                return EdgeChromePalette.toneColor("error", for: tokens.isDark ? .dark : .light)
            }
            return active ? tokens.accent : tokens.secondaryText
        }()
        return Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 21, height: 21)
                .background(
                    Circle()
                        .fill(active ? tokens.accent.opacity(tokens.isDark ? 0.20 : 0.12) : tokens.subtleSurface)
                )
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

private enum EdgeScreenshotFormatters {
    static func fileSize(_ bytes: Int64) -> String {
        guard bytes > 0 else { return "0 KB" }
        let kb = Double(bytes) / 1024.0
        if kb < 1024.0 {
            return String(format: "%.0f KB", max(1, kb))
        }
        return String(format: "%.1f MB", kb / 1024.0)
    }
}
