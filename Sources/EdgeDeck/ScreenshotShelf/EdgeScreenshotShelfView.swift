import AppKit
import EdgeDeckCore
import ImageIO
import QuickLookUI
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Screenshot Shelf Filter & Layout Modes

public enum EdgeScreenshotFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case screenshots
    case imported
    case pinned
    case recordings

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .all: return "全部"
        case .screenshots: return "截图"
        case .imported: return "导入"
        case .pinned: return "收藏"
        case .recordings: return "录屏"
        }
    }

    public var symbolName: String {
        switch self {
        case .all: return "square.grid.2x2"
        case .screenshots: return "camera.viewfinder"
        case .imported: return "photo.stack"
        case .pinned: return "pin.fill"
        case .recordings: return "record.circle"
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

// MARK: - Left-Edge Screenshot Clothesline / Shelf View

public struct EdgeScreenshotShelfView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    @ObservedObject public var store: EdgeScreenshotShelfStore
    @ObservedObject public var preferences: EdgeDeckPreferences
    @ObservedObject private var recorder = EdgeScreenRecorderEngine.shared
    @ObservedObject private var recordingStore = EdgeScreenRecordingStore.shared
    public let onAuthorizedFolderChanged: (@MainActor () -> Void)?
    public let onDropCompleted: (@MainActor () -> Void)?
    public let onRouteNonImageDrop: (@MainActor ([URL]) -> Void)?
    public let onRouteDroppedPayload: (@MainActor ([URL], [String]) -> Bool)?

    @State private var selectedFilter: EdgeScreenshotFilter
    @State private var layout: EdgeScreenshotLayout
    @State private var isDropTargeted: Bool = false
    @State private var feedbackText: String?
    @State private var feedbackTone: String = "info"
    @State private var expandedBatchID: String?
    @State private var isSelecting: Bool = false
    @State private var selectedIDs: Set<String> = []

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
        onRouteNonImageDrop: (@MainActor ([URL]) -> Void)? = nil,
        onRouteDroppedPayload: (@MainActor ([URL], [String]) -> Bool)? = nil
    ) {
        self.store = store
        self.preferences = preferences
        self.onAuthorizedFolderChanged = onAuthorizedFolderChanged
        self.onDropCompleted = onDropCompleted
        self.onRouteNonImageDrop = onRouteNonImageDrop
        self.onRouteDroppedPayload = onRouteDroppedPayload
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
        case .screenshots:
            return store.screenshotCategoryItems
        case .imported:
            return store.importedItems
        case .pinned:
            return store.pinnedItems
        case .recordings:
            return []
        }
    }

    private var displayedEntries: [EdgeScreenshotShelfEntry] {
        EdgeScreenshotShelfStore.groupIntoShelfEntries(displayedItems)
    }

    private var expandedStackInfo: (id: String, title: String, items: [EdgeScreenshotItem])? {
        guard let expandedBatchID else { return nil }
        for entry in displayedEntries {
            if case let .stack(id, title, stackItems) = entry, id == expandedBatchID {
                return (id, title, stackItems)
            }
        }
        return nil
    }

    private var activeSelectedItems: [EdgeScreenshotItem] {
        displayedItems.filter { selectedIDs.contains($0.id) }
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

            if let expanded = expandedStackInfo {
                expandedStackHeader(stackID: expanded.id, title: expanded.title, items: expanded.items)
            } else {
                filterBar
            }

            ZStack(alignment: .bottom) {
                contentBody
                if isSelecting && !selectedIDs.isEmpty {
                    multiSelectActionBar
                        .padding(.horizontal, 6)
                        .padding(.bottom, 6)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                if isDropTargeted {
                    dropTargetOverlay
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onDrop(of: [.fileURL, .url, .utf8PlainText, .plainText, .html], isTargeted: $isDropTargeted) { providers in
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
            if recorder.revealRecorderOnShelfAppearance {
                recorder.revealRecorderOnShelfAppearance = false
                selectedFilter = .recordings
            }
            store.cancelScheduledPurge()
            store.refreshNow()
            recordingStore.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: EdgeScreenRecorderEngine.didFinishRecordingRevealNotification)) { _ in
            withAnimation(.spring(response: 0.24, dampingFraction: 0.92)) {
                selectedFilter = .recordings
                expandedBatchID = nil
                isSelecting = false
                selectedIDs.removeAll()
            }
            recordingStore.refresh()
        }
    }

    // MARK: - Header Action Strip (Zero Nested Bordered Banners)

    private var headerActionStrip: some View {
        let isRecording: Bool = {
            if case .recording = recorder.state { return true }
            return false
        }()
        return HStack(spacing: 5) {
            Button {
                captureClipboard()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "doc.on.clipboard.fill")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text("抓剪贴板")
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .foregroundStyle(tokens.activePillText)
                .padding(.horizontal, 9.5)
                .padding(.vertical, 5.5)
                .background(
                    Capsule(style: .continuous)
                        .fill(tokens.activePillFill)
                )
            }
            .buttonStyle(.plain)
            .help("手动抓取剪贴板图片（自动跳过密码管理器隐私内容）")
            .accessibilityIdentifier("edgedeck.screenshots.captureClipboard")

            Button {
                if isRecording {
                    Task { @MainActor in
                        await recorder.stopRecording(cancelled: false)
                    }
                } else {
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.92)) {
                        selectedFilter = .recordings
                        expandedBatchID = nil
                        isSelecting = false
                        selectedIDs.removeAll()
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: isRecording ? "stop.circle.fill" : "record.circle")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text(isRecording ? "停止" : "录屏")
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .foregroundStyle(isRecording ? .white : (selectedFilter == .recordings ? tokens.activePillText : tokens.primaryText))
                .padding(.horizontal, 9)
                .padding(.vertical, 5.5)
                .background(
                    Capsule(style: .continuous)
                        .fill(
                            isRecording
                                ? Color(red: 0.90, green: 0.24, blue: 0.24)
                                : (selectedFilter == .recordings ? tokens.accent : tokens.subtleSurface)
                        )
                )
            }
            .buttonStyle(.plain)
            .help("打开窗口/终端录屏面板（或按 \(preferences.recordShortcut.displayName) 直接点选窗口开录）")
            .accessibilityIdentifier("edgedeck.screenshots.recordToggle")

            Spacer(minLength: 2)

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
            Section("截图后自动动作") {
                ForEach(EdgeMediaAutoCopyMode.allCases) { mode in
                    Button {
                        preferences.screenshotAutoCopyMode = mode
                    } label: {
                        if preferences.screenshotAutoCopyMode == mode {
                            Label(mode == .filePath ? "复制路径到剪贴板" : mode.displayName, systemImage: "checkmark")
                        } else {
                            Text(mode == .filePath ? "复制路径到剪贴板" : mode.displayName)
                        }
                    }
                }
                Toggle(
                    "截图后自动弹出左侧栏并高亮预览",
                    isOn: $preferences.autoRevealDrawerOnNewScreenshot
                )
            }

            Section("拖入图片后自动动作") {
                ForEach(EdgeMediaAutoCopyMode.allCases) { mode in
                    Button {
                        preferences.importedImageAutoCopyMode = mode
                    } label: {
                        if preferences.importedImageAutoCopyMode == mode {
                            Label(mode.displayName, systemImage: "checkmark")
                        } else {
                            Text(mode.displayName)
                        }
                    }
                }
            }

            Section("录屏与 GIF") {
                let isRecNow: Bool = {
                    if case .recording = recorder.state { return true }
                    return false
                }()
                Button(isRecNow ? "停止窗口录屏" : "点选窗口录屏 (\(preferences.recordShortcut.displayName))") {
                    launchInteractiveWindowPicker()
                }
                Menu("录屏时长上限") {
                    ForEach(EdgeRecordingDurationPreset.allCases) { preset in
                        Button {
                            preferences.recordingMaxDurationSeconds = preset.rawValue
                        } label: {
                            if preferences.recordingMaxDurationSeconds == preset.rawValue {
                                Label(preset.displayName, systemImage: "checkmark")
                            } else {
                                Text(preset.displayName)
                            }
                        }
                    }
                }
                Toggle("录制系统声音", isOn: $preferences.recordingCaptureSystemAudio)
                Toggle("录完自动导出 GIF", isOn: $preferences.recordingAutoExportGIF)
                Toggle("录完自动复制视频路径", isOn: $preferences.recordingAutoCopyPath)
            }

            Section("路径设置") {
                Button("自定义截图目录…") {
                    promptSystemFolderAuthorization()
                }
                Button("自定义图片导入目录…") {
                    promptCustomImportedFolderAuthorization()
                }
                Button("自定义录屏保存目录…") {
                    promptCustomRecordingFolderAuthorization()
                }
                Button("在访达打开导入目录") {
                    openImportedDirectory()
                }
                Button("在访达打开录屏目录") {
                    _ = try? recordingStore.ensureOutputDirectory()
                    NSWorkspace.shared.open(recordingStore.effectiveOutputDirectory)
                }
                if store.customImportedFolderURL != nil {
                    Button("恢复默认导入目录") {
                        resetCustomImportedFolder()
                    }
                }
                if recordingStore.customOutputFolderURL != nil {
                    Button("恢复默认录屏目录") {
                        recordingStore.clearCustomOutputFolder()
                        showFeedback("已恢复默认录屏保存目录", tone: "info")
                    }
                }
                if store.authorizedFolderURL != nil {
                    Button("取消关联外部截图目录", role: .destructive) {
                        unlinkAuthorizedFolder()
                    }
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
        .help("截图 / 图片导入自动动作与路径设置")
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
                store.clearErrorMessage()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(tokens.tertiaryText)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("关闭提示")
            .accessibilityIdentifier("edgedeck.screenshots.feedback.dismiss")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6.5)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(color.opacity(tokens.isDark ? 0.14 : 0.09))
        )
    }

    private var filterBar: some View {
        HStack(spacing: 4) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(EdgeScreenshotFilter.allCases) { filter in
                        let isSelected = selectedFilter == filter
                        let count = countForFilter(filter)
                        Button {
                            withAnimation(.spring(response: 0.24, dampingFraction: 0.92)) {
                                selectedFilter = filter
                                expandedBatchID = nil
                                if filter == .recordings {
                                    isSelecting = false
                                    selectedIDs.removeAll()
                                }
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Text(filter.displayName)
                                    .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
                                    .fixedSize(horizontal: true, vertical: false)
                                if count > 0 {
                                    Text("\(count)")
                                        .font(.system(size: 9, weight: .semibold))
                                        .monospacedDigit()
                                        .opacity(isSelected ? 0.78 : 0.65)
                                }
                            }
                            .foregroundStyle(isSelected ? tokens.activePillText : tokens.secondaryText)
                            .padding(.horizontal, 7.5)
                            .padding(.vertical, 4.5)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(isSelected ? tokens.activePillFill : tokens.inactivePillFill)
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("edgedeck.screenshots.filter.\(filter.rawValue)")
                    }
                }
            }

            if selectedFilter != .recordings {
                Button {
                    withAnimation(.easeOut(duration: 0.16)) {
                        isSelecting.toggle()
                        if !isSelecting {
                            selectedIDs.removeAll()
                        }
                    }
                } label: {
                    Text(isSelecting ? "完成" : "多选")
                        .font(.system(size: 10, weight: .semibold))
                        .fixedSize(horizontal: true, vertical: false)
                        .foregroundStyle(isSelecting ? tokens.activePillText : tokens.secondaryText)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4.5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(isSelecting ? tokens.accent : tokens.subtleSurface)
                        )
                }
                .buttonStyle(.plain)
                .help(isSelecting ? "退出多选模式" : "多选批量复制图片或路径")
                .accessibilityIdentifier("edgedeck.screenshots.multiselect")
            }
        }
    }

    private func expandedStackHeader(stackID: String, title: String, items: [EdgeScreenshotItem]) -> some View {
        HStack(spacing: 6) {
            Button {
                withAnimation(.easeOut(duration: 0.18)) {
                    expandedBatchID = nil
                }
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 9.5, weight: .bold))
                    Text("返回")
                        .font(.system(size: 10.5, weight: .semibold))
                }
                .foregroundStyle(tokens.primaryText)
                .padding(.horizontal, 8)
                .padding(.vertical, 4.5)
                .background(
                    Capsule(style: .continuous)
                        .fill(tokens.subtleSurface)
                )
            }
            .buttonStyle(.plain)

            Text("\(title)（\(items.count) 张）")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(tokens.primaryText)
                .lineLimit(1)

            Spacer(minLength: 4)

            Button {
                copyMultipleImages(items, label: title)
            } label: {
                Label("复制图片", systemImage: "photo.on.rectangle")
                    .font(.system(size: 10, weight: .semibold))
            }
            .buttonStyle(EdgeTextActionButtonStyle())
            .help("复制本图集全部图片到剪贴板")

            Button {
                copyMultiplePaths(items, label: title)
            } label: {
                Label("复制路径", systemImage: "link")
                    .font(.system(size: 10, weight: .semibold))
            }
            .buttonStyle(EdgeTextActionButtonStyle())
            .help("复制本图集全部路径到剪贴板（分号隔开）")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("edgedeck.screenshots.stackHeader.\(stackID)")
    }

    private var multiSelectActionBar: some View {
        let items = activeSelectedItems
        return HStack(spacing: 6) {
            Text("已选 \(items.count) 张")
                .font(.system(size: 10.5, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(tokens.primaryText)
                .lineLimit(1)

            Spacer(minLength: 4)

            Button {
                copyMultipleImages(items, label: "已选 \(items.count) 张")
            } label: {
                HStack(spacing: 3.5) {
                    Image(systemName: "photo.on.rectangle")
                        .font(.system(size: 10, weight: .semibold))
                    Text("复制图片")
                        .font(.system(size: 10, weight: .semibold))
                }
                .foregroundStyle(tokens.activePillText)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Capsule(style: .continuous).fill(tokens.accent))
            }
            .buttonStyle(.plain)

            Button {
                copyMultiplePaths(items, label: "已选 \(items.count) 张")
            } label: {
                HStack(spacing: 3.5) {
                    Image(systemName: "link")
                        .font(.system(size: 10, weight: .semibold))
                    Text("复制路径 (;)")
                        .font(.system(size: 10, weight: .semibold))
                }
                .foregroundStyle(tokens.primaryText)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Capsule(style: .continuous).fill(tokens.subtleSurface))
            }
            .buttonStyle(.plain)

            Button {
                withAnimation(.easeOut(duration: 0.16)) {
                    selectedIDs.removeAll()
                    isSelecting = false
                }
            } label: {
                Text("取消")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(tokens.secondaryText)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            Capsule(style: .continuous)
                .fill(tokens.isDark ? Color(red: 0.13, green: 0.15, blue: 0.20).opacity(0.96) : Color.white.opacity(0.96))
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(tokens.cardStrokeTop, lineWidth: 0.85)
                .allowsHitTesting(false)
        )
        .shadow(color: Color.black.opacity(tokens.isDark ? 0.35 : 0.14), radius: 10, y: 4)
    }

    private func countForFilter(_ filter: EdgeScreenshotFilter) -> Int {
        switch filter {
        case .all: return store.items.count + recordingStore.items.count
        case .screenshots: return store.screenshotCategoryItems.count
        case .imported: return store.importedItems.count
        case .pinned: return store.pinnedItems.count
        case .recordings: return recordingStore.items.count
        }
    }

    // MARK: - Content Grid / Filmstrip / Empty State

    @ViewBuilder
    private var contentBody: some View {
        if selectedFilter == .recordings {
            ScrollView(.vertical, showsIndicators: false) {
                EdgeScreenRecorderPanelView(
                    preferences: preferences,
                    recordingStore: recordingStore,
                    recorder: recorder,
                    onLaunchWindowPicker: {
                        launchInteractiveWindowPicker()
                    },
                    onStatusFeedback: { message, tone in
                        showFeedback(message, tone: tone)
                    }
                )
                .padding(.bottom, 16)
            }
            .edgeScrollBottomFade(height: 14)
        } else if let expanded = expandedStackInfo {
            let stackItems = expanded.items
            ScrollView(.vertical, showsIndicators: false) {
                itemsCollectionView(stackItems)
                    .padding(.bottom, isSelecting && !selectedIDs.isEmpty ? 54 : 16)
            }
            .edgeScrollBottomFade(height: 14)
        } else {
            let entries = displayedEntries
            let showRecentRecordingsStrip = (selectedFilter == .all && !recordingStore.items.isEmpty)
            if entries.isEmpty && !showRecentRecordingsStrip {
                emptyStateView
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 8) {
                        if showRecentRecordingsStrip {
                            recentRecordingsAllShelfStrip
                        }
                        if !entries.isEmpty {
                            entriesCollectionView(entries, flatItems: displayedItems)
                        }
                    }
                    .padding(.bottom, isSelecting && !selectedIDs.isEmpty ? 54 : 16)
                }
                .edgeScrollBottomFade(height: 14)
            }
        }
    }

    private var recentRecordingsAllShelfStrip: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Image(systemName: "record.circle.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color(red: 0.94, green: 0.30, blue: 0.30))
                Text("最近录屏与 GIF")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(tokens.secondaryText)
                Text("\(recordingStore.items.count)")
                    .font(.system(size: 9.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(tokens.tertiaryText)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Capsule(style: .continuous).fill(tokens.subtleSurface))
                Spacer()
                Button("管理录屏 →") {
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.92)) {
                        selectedFilter = .recordings
                        expandedBatchID = nil
                        isSelecting = false
                        selectedIDs.removeAll()
                    }
                }
                .buttonStyle(.plain)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(tokens.accent)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(recordingStore.items.prefix(4)) { clip in
                        HStack(spacing: 6) {
                            Button {
                                EdgeMediaPreviewWindowController.shared.preview(
                                    url: clip.gifURL ?? clip.videoURL,
                                    title: clip.title
                                )
                            } label: {
                                HStack(spacing: 5) {
                                    EdgeMediaThumbnailView(
                                        url: clip.gifURL ?? clip.videoURL,
                                        cornerRadius: 6,
                                        showPlayBadge: true,
                                        badgeLabel: clip.gifURL != nil ? "GIF" : clip.formattedDuration
                                    )
                                    .frame(width: 88, height: 52)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(clip.title)
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundStyle(tokens.primaryText)
                                            .lineLimit(1)
                                            .frame(maxWidth: 96, alignment: .leading)
                                        Text("\(clip.formattedDuration) · \(clip.gifURL != nil ? "MP4+GIF" : "MP4")")
                                            .font(.system(size: 8.5, design: .monospaced))
                                            .foregroundStyle(tokens.tertiaryText)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                            .help("点击预览：\(clip.title)")

                            Button {
                                let pb = NSPasteboard.general
                                pb.clearContents()
                                pb.setString(clip.videoPath, forType: .string)
                                showFeedback("已复制录屏路径", tone: "ok")
                            } label: {
                                Image(systemName: "link")
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(tokens.secondaryText)
                            }
                            .buttonStyle(.plain)
                            .help("复制 MP4 路径")
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(tokens.subtleSurface.opacity(0.75))
                        )
                    }
                }
            }
        }
        .padding(.bottom, 2)
    }

    @ViewBuilder
    private func entriesCollectionView(
        _ entries: [EdgeScreenshotShelfEntry],
        flatItems: [EdgeScreenshotItem]
    ) -> some View {
        switch layout {
        case .grid:
            LazyVGrid(columns: Self.gridColumns, spacing: 8) {
                ForEach(entries) { entry in
                    switch entry {
                    case let .single(item):
                        gridTile(for: item, previewCollection: flatItems)
                    case let .stack(id, title, stackItems):
                        let stackSelected = !stackItems.isEmpty && stackItems.allSatisfy { selectedIDs.contains($0.id) }
                        EdgeScreenshotStackCard(
                            batchID: id,
                            title: title,
                            items: stackItems,
                            store: store,
                            tokens: tokens,
                            isSelecting: isSelecting,
                            isSelected: stackSelected,
                            onTap: {
                                if isSelecting {
                                    toggleStackSelection(stackItems)
                                } else {
                                    withAnimation(.easeOut(duration: 0.18)) {
                                        expandedBatchID = id
                                    }
                                }
                            },
                            onCopyImages: { copyMultipleImages(stackItems, label: title) },
                            onCopyPaths: { copyMultiplePaths(stackItems, label: title) },
                            onUngroup: { ungroupStack(id) },
                            onDeleteStack: { deleteStack(id) }
                        )
                    }
                }
            }

        case .filmstrip:
            LazyVStack(spacing: 8) {
                ForEach(entries) { entry in
                    switch entry {
                    case let .single(item):
                        filmstripCard(for: item, previewCollection: flatItems)
                    case let .stack(id, title, stackItems):
                        let stackSelected = !stackItems.isEmpty && stackItems.allSatisfy { selectedIDs.contains($0.id) }
                        EdgeScreenshotStackFilmstripCard(
                            batchID: id,
                            title: title,
                            items: stackItems,
                            store: store,
                            tokens: tokens,
                            isSelecting: isSelecting,
                            isSelected: stackSelected,
                            onTap: {
                                if isSelecting {
                                    toggleStackSelection(stackItems)
                                } else {
                                    withAnimation(.easeOut(duration: 0.18)) {
                                        expandedBatchID = id
                                    }
                                }
                            },
                            onCopyImages: { copyMultipleImages(stackItems, label: title) },
                            onCopyPaths: { copyMultiplePaths(stackItems, label: title) },
                            onUngroup: { ungroupStack(id) },
                            onDeleteStack: { deleteStack(id) }
                        )
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func itemsCollectionView(_ items: [EdgeScreenshotItem]) -> some View {
        switch layout {
        case .grid:
            LazyVGrid(columns: Self.gridColumns, spacing: 8) {
                ForEach(items) { item in
                    gridTile(for: item, previewCollection: items)
                }
            }
        case .filmstrip:
            LazyVStack(spacing: 8) {
                ForEach(items) { item in
                    filmstripCard(for: item, previewCollection: items)
                }
            }
        }
    }

    private func gridTile(
        for item: EdgeScreenshotItem,
        previewCollection: [EdgeScreenshotItem]
    ) -> some View {
        EdgeScreenshotGridTile(
            item: item,
            store: store,
            tokens: tokens,
            isSelecting: isSelecting,
            isSelected: selectedIDs.contains(item.id),
            onTapPrimary: {
                if isSelecting {
                    toggleItemSelection(item)
                } else {
                    EdgeQuickLookController.shared.preview(item: item, in: previewCollection)
                }
            },
            onQuickLook: {
                EdgeQuickLookController.shared.preview(item: item, in: previewCollection)
            },
            onCopyImage: { copyScreenshotToPasteboard(item) },
            onCopyPath: { copyPathToPasteboard(item) },
            onPin: { pinItem(item) },
            onReveal: { revealInFinder(item) },
            onDelete: { deleteItem(item) }
        )
    }

    private func filmstripCard(
        for item: EdgeScreenshotItem,
        previewCollection: [EdgeScreenshotItem]
    ) -> some View {
        EdgeScreenshotFilmstripCard(
            item: item,
            store: store,
            tokens: tokens,
            isSelecting: isSelecting,
            isSelected: selectedIDs.contains(item.id),
            onTapPrimary: {
                if isSelecting {
                    toggleItemSelection(item)
                } else {
                    EdgeQuickLookController.shared.preview(item: item, in: previewCollection)
                }
            },
            onQuickLook: {
                EdgeQuickLookController.shared.preview(item: item, in: previewCollection)
            },
            onCopyImage: { copyScreenshotToPasteboard(item) },
            onCopyPath: { copyPathToPasteboard(item) },
            onPin: { pinItem(item) },
            onReveal: { revealInFinder(item) },
            onDelete: { deleteItem(item) }
        )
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
                Text("松手暂存截图，或自动收藏链接与文件")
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

    private func promptCustomImportedFolderAuthorization() {
        let panel = NSOpenPanel()
        panel.title = "选择图片导入保存目录"
        panel.message = "拖入或导入的单个图片和分层图集将保存至此目录。"
        panel.prompt = "选择目录"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.directoryURL = store.effectiveImportedDirectory

        if panel.runModal() == .OK, let selectedURL = panel.url {
            store.authorizeCustomImportedFolder(selectedURL, storeBookmark: true)
            onAuthorizedFolderChanged?()
            showFeedback("已设置图片导入目录：\(selectedURL.lastPathComponent)", tone: "ok")
        }
    }

    private func resetCustomImportedFolder() {
        store.clearCustomImportedFolder()
        onAuthorizedFolderChanged?()
        showFeedback("已恢复默认图片导入目录", tone: "info")
    }

    private func openImportedDirectory() {
        try? store.paths.ensureCoreDirectories()
        NSWorkspace.shared.open(store.effectiveImportedDirectory)
    }

    private func openStagingDirectory() {
        try? store.paths.ensureCoreDirectories()
        NSWorkspace.shared.open(store.paths.screenshotsStagingDirectory)
    }

    private func launchInteractiveWindowPicker() {
        recorder.toggleInteractiveWindowRecording(
            preferences: preferences,
            store: recordingStore,
            onPermissionMissing: {
                withAnimation(.spring(response: 0.24, dampingFraction: 0.92)) {
                    selectedFilter = .recordings
                }
            },
            onStatusNotice: { notice in
                showFeedback(notice, tone: "warn")
            }
        )
    }

    private func promptCustomRecordingFolderAuthorization() {
        let panel = NSOpenPanel()
        panel.title = "选择录屏 / GIF 保存目录"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.directoryURL = recordingStore.effectiveOutputDirectory
        if panel.runModal() == .OK, let url = panel.url {
            recordingStore.setCustomOutputFolder(url)
            showFeedback("已设置录屏目录：\(url.lastPathComponent)", tone: "ok")
        }
    }

    private func copyScreenshotToPasteboard(_ item: EdgeScreenshotItem) {
        _ = EdgeScreenshotShelfStore.copyScreenshotToPasteboard(item)
        showFeedback("已复制图片到剪贴板：\(item.filename)", tone: "ok")
    }

    private func copyPathToPasteboard(_ item: EdgeScreenshotItem) {
        _ = EdgeScreenshotShelfStore.copyPathsToPasteboard([item])
        showFeedback("已复制文件路径：\(item.filename)", tone: "ok")
    }

    private func copyMultipleImages(_ items: [EdgeScreenshotItem], label: String) {
        guard !items.isEmpty else { return }
        _ = EdgeScreenshotShelfStore.copyImagesToPasteboard(items)
        showFeedback("已复制「\(label)」\(items.count) 张图片到剪贴板", tone: "ok")
    }

    private func copyMultiplePaths(_ items: [EdgeScreenshotItem], label: String) {
        guard !items.isEmpty else { return }
        _ = EdgeScreenshotShelfStore.copyPathsToPasteboard(items)
        showFeedback("已复制 \(items.count) 条文件路径（分号隔开）", tone: "ok")
    }

    private func toggleItemSelection(_ item: EdgeScreenshotItem) {
        if selectedIDs.contains(item.id) {
            selectedIDs.remove(item.id)
        } else {
            selectedIDs.insert(item.id)
        }
    }

    private func toggleStackSelection(_ stackItems: [EdgeScreenshotItem]) {
        let ids = Set(stackItems.map(\.id))
        if !ids.isEmpty && ids.isSubset(of: selectedIDs) {
            selectedIDs.subtract(ids)
        } else {
            selectedIDs.formUnion(ids)
        }
    }

    private func ungroupStack(_ batchID: String) {
        do {
            try store.ungroupStack(batchID: batchID)
            if expandedBatchID == batchID {
                expandedBatchID = nil
            }
            showFeedback("已解散图集为独立图片", tone: "info")
        } catch {
            showFeedback(error.localizedDescription, tone: "error")
        }
    }

    private func deleteStack(_ batchID: String) {
        do {
            try store.deleteStack(batchID: batchID)
            if expandedBatchID == batchID {
                expandedBatchID = nil
            }
            showFeedback("已移除分层图集", tone: "info")
        } catch {
            showFeedback(error.localizedDescription, tone: "error")
        }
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
        let accepted = EdgePinnedDropHelper.extractPayload(providers: providers) { urls, strings in
            var imageURLs: [URL] = []
            var otherURLs: [URL] = []
            for url in urls {
                if url.isFileURL {
                    let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                    if !isDir && EdgeScreenshotShelfStore.supportedExtensions.contains(url.pathExtension.lowercased()) {
                        imageURLs.append(url)
                    } else {
                        otherURLs.append(url)
                    }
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

            if !otherURLs.isEmpty || !strings.isEmpty {
                if let onRouteDroppedPayload {
                    let routed = onRouteDroppedPayload(otherURLs, strings)
                    if stagedCount > 0 && routed {
                        showFeedback("已暂存 \(stagedCount) 张截图，其余内容已自动归类", tone: "ok")
                    } else if stagedCount > 0 {
                        showFeedback("已暂存 \(stagedCount) 张截图", tone: "ok")
                    } else if !routed {
                        showFeedback("未识别到可暂存图片或可收藏链接", tone: "warn")
                    }
                } else if !otherURLs.isEmpty, let onRouteNonImageDrop {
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

        if accepted {
            isDropTargeted = false
            onDropCompleted?()
        }
        return accepted
    }

    private func showFeedback(_ text: String, tone: String) {
        feedbackText = text
        feedbackTone = tone
    }
}

// MARK: - Layered Stack Card (Grid & Filmstrip)

private struct EdgeScreenshotStackCard: View {
    let batchID: String
    let title: String
    let items: [EdgeScreenshotItem]
    @ObservedObject var store: EdgeScreenshotShelfStore
    let tokens: EdgeSkinTokens
    let isSelecting: Bool
    let isSelected: Bool
    let onTap: @MainActor () -> Void
    let onCopyImages: @MainActor () -> Void
    let onCopyPaths: @MainActor () -> Void
    let onUngroup: @MainActor () -> Void
    let onDeleteStack: @MainActor () -> Void

    @State private var frontThumb: NSImage?
    @State private var secondThumb: NSImage?
    @State private var thirdThumb: NSImage?
    @State private var isHovered: Bool = false

    var body: some View {
        let backBorder = tokens.isDark ? Color.white.opacity(0.18) : Color.white.opacity(0.92)
        let frontBorder = tokens.isDark ? Color.white.opacity(0.32) : Color.white

        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topTrailing) {
                GeometryReader { geo in
                    let cardW = min(max(geo.size.width * 0.50, 52), 72)
                    let cardH: CGFloat = 66

                    ZStack {
                        if items.count >= 3 {
                            fanCard(
                                image: thirdThumb,
                                width: cardW,
                                height: cardH,
                                borderColor: backBorder,
                                shadowRadius: 2.5
                            )
                            .rotationEffect(.degrees(-12), anchor: .bottom)
                            .offset(x: -cardW * 0.34, y: 3)

                            fanCard(
                                image: secondThumb,
                                width: cardW,
                                height: cardH,
                                borderColor: backBorder,
                                shadowRadius: 2.5
                            )
                            .rotationEffect(.degrees(12), anchor: .bottom)
                            .offset(x: cardW * 0.34, y: 3)

                            fanCard(
                                image: frontThumb,
                                width: cardW,
                                height: cardH,
                                borderColor: frontBorder,
                                shadowRadius: 4
                            )
                            .rotationEffect(.degrees(0))
                            .offset(x: 0, y: 1)
                        } else {
                            fanCard(
                                image: secondThumb,
                                width: cardW,
                                height: cardH,
                                borderColor: backBorder,
                                shadowRadius: 2.5
                            )
                            .rotationEffect(.degrees(10), anchor: .bottom)
                            .offset(x: cardW * 0.22, y: 3)

                            fanCard(
                                image: frontThumb,
                                width: cardW,
                                height: cardH,
                                borderColor: frontBorder,
                                shadowRadius: 4
                            )
                            .rotationEffect(.degrees(-6), anchor: .bottom)
                            .offset(x: -cardW * 0.16, y: 1)
                        }
                    }
                    .frame(width: geo.size.width, height: geo.size.height)
                }
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: 86, maxHeight: 86)
                .background(tokens.subtleSurface.opacity(0.65))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .clipped()
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .onTapGesture(perform: onTap)

                HStack(spacing: 3) {
                    if isSelecting {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(isSelected ? tokens.accent : .white.opacity(0.9))
                            .padding(2)
                            .background(Circle().fill(Color.black.opacity(0.55)))
                    }
                    Spacer(minLength: 0)
                    HStack(spacing: 3) {
                        Image(systemName: "square.stack.3d.up.fill")
                            .font(.system(size: 8.5, weight: .semibold))
                        Text("\(items.count) 张")
                            .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2.5)
                    .background(Capsule(style: .continuous).fill(Color.black.opacity(0.68)))
                }
                .padding(5)
                .allowsHitTesting(false)
            }
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 86, maxHeight: 86)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .clipped()

            VStack(alignment: .leading, spacing: 2) {
                Text("图集 · \(items.count) 张")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(tokens.primaryText)
                    .lineLimit(1)

                HStack(spacing: 4) {
                    Text(title)
                        .font(.system(size: 9))
                        .foregroundStyle(tokens.tertiaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Spacer(minLength: 2)

                    stackMiniAction(symbol: "photo.on.rectangle", help: "复制全部图片", action: onCopyImages)
                    stackMiniAction(symbol: "link", help: "复制全部路径 (;)", action: onCopyPaths)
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
                    isSelected
                        ? tokens.accent
                        : (isHovered ? tokens.accent.opacity(0.38) : tokens.cardStrokeTop),
                    lineWidth: isSelected ? 1.8 : 0.75
                )
                .allowsHitTesting(false)
        )
        .onHover { isHovered = $0 }
        .onDrag {
            guard let first = items.first else { return NSItemProvider() }
            return NSItemProvider(contentsOf: first.url) ?? NSItemProvider()
        }
        .contextMenu {
            Button(action: onTap) { Label("展开查看全部（\(items.count) 张）", systemImage: "square.grid.2x2") }
            Button(action: onCopyImages) { Label("复制全部图片到剪贴板", systemImage: "photo.on.rectangle") }
            Button(action: onCopyPaths) { Label("复制全部路径（分号隔开）", systemImage: "link") }
            Button(action: onUngroup) { Label("解散图集为独立图片", systemImage: "rectangle.expand.vertical") }
            Divider()
            Button(role: .destructive, action: onDeleteStack) {
                Label("删除整个图集", systemImage: "trash")
            }
        }
        .task(id: "\(batchID)|\(items.count)|\(items.prefix(3).map(\.id).joined(separator: ","))") {
            if let first = items.first {
                frontThumb = await store.thumbnail(for: first, maxPixelSize: EdgeScreenshotShelfStore.defaultThumbnailMaxPixelSize)
            } else {
                frontThumb = nil
            }
            if items.count >= 2 {
                secondThumb = await store.thumbnail(for: items[1], maxPixelSize: EdgeScreenshotShelfStore.defaultThumbnailMaxPixelSize)
            } else {
                secondThumb = nil
            }
            if items.count >= 3 {
                thirdThumb = await store.thumbnail(for: items[2], maxPixelSize: EdgeScreenshotShelfStore.defaultThumbnailMaxPixelSize)
            } else {
                thirdThumb = nil
            }
        }
        .accessibilityIdentifier("edgedeck.screenshots.stack.\(batchID)")
    }

    private func fanCard(
        image: NSImage?,
        width: CGFloat,
        height: CGFloat,
        borderColor: Color,
        shadowRadius: CGFloat
    ) -> some View {
        Color.clear
            .frame(width: width, height: height)
            .overlay {
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fill)
                } else {
                    tokens.subtleSurface
                }
            }
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: 1.0)
            )
            .shadow(color: Color.black.opacity(tokens.isDark ? 0.42 : 0.16), radius: shadowRadius, y: 2)
    }

    private func stackMiniAction(
        symbol: String,
        help: String,
        action: @escaping @MainActor () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(tokens.secondaryText)
                .frame(width: 20, height: 20)
                .background(Circle().fill(tokens.subtleSurface))
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

private struct EdgeScreenshotStackFilmstripCard: View {
    let batchID: String
    let title: String
    let items: [EdgeScreenshotItem]
    @ObservedObject var store: EdgeScreenshotShelfStore
    let tokens: EdgeSkinTokens
    let isSelecting: Bool
    let isSelected: Bool
    let onTap: @MainActor () -> Void
    let onCopyImages: @MainActor () -> Void
    let onCopyPaths: @MainActor () -> Void
    let onUngroup: @MainActor () -> Void
    let onDeleteStack: @MainActor () -> Void

    @State private var frontThumb: NSImage?
    @State private var secondThumb: NSImage?
    @State private var isHovered: Bool = false

    var body: some View {
        let backBorder = tokens.isDark ? Color.white.opacity(0.18) : Color.white.opacity(0.92)
        let frontBorder = tokens.isDark ? Color.white.opacity(0.32) : Color.white

        HStack(spacing: 10) {
            ZStack(alignment: .topTrailing) {
                ZStack {
                    if items.count >= 2 {
                        miniFanCard(
                            image: secondThumb,
                            width: 42,
                            height: 42,
                            borderColor: backBorder,
                            shadowRadius: 2
                        )
                        .rotationEffect(.degrees(10), anchor: .bottom)
                        .offset(x: 9, y: 2)
                    }

                    miniFanCard(
                        image: frontThumb,
                        width: 42,
                        height: 42,
                        borderColor: frontBorder,
                        shadowRadius: 3
                    )
                    .rotationEffect(.degrees(items.count >= 2 ? -6 : 0), anchor: .bottom)
                    .offset(x: items.count >= 2 ? -7 : 0, y: 1)
                }
                .frame(width: 82, height: 56)
                .background(tokens.subtleSurface.opacity(0.65))
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .clipped()

                HStack(spacing: 2) {
                    Image(systemName: "square.stack.3d.up.fill")
                        .font(.system(size: 8, weight: .bold))
                    Text("\(items.count)")
                        .font(.system(size: 8.5, weight: .bold, design: .rounded))
                        .monospacedDigit()
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(Capsule(style: .continuous).fill(Color.black.opacity(0.68)))
                .padding(4)
                .allowsHitTesting(false)
            }
            .frame(width: 82, height: 56)
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .clipped()
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .onTapGesture(perform: onTap)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    if isSelecting {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(isSelected ? tokens.accent : tokens.tertiaryText)
                    }
                    Text(title)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(tokens.primaryText)
                        .lineLimit(1)
                }

                Text("点击展开全部 \(items.count) 张图片")
                    .font(.system(size: 10))
                    .foregroundStyle(tokens.secondaryText)
                    .lineLimit(1)

                HStack(spacing: 5) {
                    Text("分层图集")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(tokens.accent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule(style: .continuous).fill(tokens.accent.opacity(tokens.isDark ? 0.18 : 0.12)))

                    Spacer(minLength: 2)

                    Button(action: onTap) {
                        Image(systemName: "rectangle.grid.2x2")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(tokens.secondaryText)
                            .frame(width: 21, height: 21)
                            .background(Circle().fill(tokens.subtleSurface))
                    }
                    .buttonStyle(.plain)
                    .help("展开图集")

                    Button(action: onCopyImages) {
                        Image(systemName: "photo.on.rectangle")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(tokens.secondaryText)
                            .frame(width: 21, height: 21)
                            .background(Circle().fill(tokens.subtleSurface))
                    }
                    .buttonStyle(.plain)
                    .help("复制全部图片")

                    Button(action: onCopyPaths) {
                        Image(systemName: "link")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(tokens.secondaryText)
                            .frame(width: 21, height: 21)
                            .background(Circle().fill(tokens.subtleSurface))
                    }
                    .buttonStyle(.plain)
                    .help("复制全部路径 (;)")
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
                .strokeBorder(isSelected ? tokens.accent : tokens.cardStrokeTop, lineWidth: isSelected ? 1.8 : 0.75)
                .allowsHitTesting(false)
        )
        .onHover { isHovered = $0 }
        .contextMenu {
            Button(action: onTap) { Label("展开查看全部（\(items.count) 张）", systemImage: "square.grid.2x2") }
            Button(action: onCopyImages) { Label("复制全部图片到剪贴板", systemImage: "photo.on.rectangle") }
            Button(action: onCopyPaths) { Label("复制全部路径（分号隔开）", systemImage: "link") }
            Button(action: onUngroup) { Label("解散图集为独立图片", systemImage: "rectangle.expand.vertical") }
            Divider()
            Button(role: .destructive, action: onDeleteStack) { Label("删除整个图集", systemImage: "trash") }
        }
        .task(id: "\(batchID)|\(items.count)|\(items.prefix(2).map(\.id).joined(separator: ","))") {
            if let first = items.first {
                frontThumb = await store.thumbnail(for: first, maxPixelSize: EdgeScreenshotShelfStore.defaultThumbnailMaxPixelSize)
            } else {
                frontThumb = nil
            }
            if items.count >= 2 {
                secondThumb = await store.thumbnail(for: items[1], maxPixelSize: EdgeScreenshotShelfStore.defaultThumbnailMaxPixelSize)
            } else {
                secondThumb = nil
            }
        }
    }

    private func miniFanCard(
        image: NSImage?,
        width: CGFloat,
        height: CGFloat,
        borderColor: Color,
        shadowRadius: CGFloat
    ) -> some View {
        Color.clear
            .frame(width: width, height: height)
            .overlay {
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fill)
                } else {
                    tokens.subtleSurface
                }
            }
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: 0.9)
            )
            .shadow(color: Color.black.opacity(tokens.isDark ? 0.42 : 0.16), radius: shadowRadius, y: 1.5)
    }
}

// MARK: - Grid Thumbnail Tile (Zero-Copy Drag Out + 3MB NSCache Async Downsample)

private struct EdgeScreenshotGridTile: View {
    let item: EdgeScreenshotItem
    @ObservedObject var store: EdgeScreenshotShelfStore
    let tokens: EdgeSkinTokens
    let isSelecting: Bool
    let isSelected: Bool
    let onTapPrimary: @MainActor () -> Void
    let onQuickLook: @MainActor () -> Void
    let onCopyImage: @MainActor () -> Void
    let onCopyPath: @MainActor () -> Void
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
                        onTapPrimary()
                    }

                HStack(spacing: 4) {
                    if isSelecting {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(isSelected ? tokens.accent : .white.opacity(0.9))
                            .padding(2)
                            .background(Circle().fill(Color.black.opacity(0.55)))
                    } else if item.isPinned {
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
                    Text(item.isImported ? "新导入" : "新截图")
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

                HStack(spacing: 3) {
                    Text(EdgeScreenshotFormatters.fileSize(item.fileSizeBytes))
                        .font(.system(size: 9))
                        .monospacedDigit()
                        .foregroundStyle(tokens.tertiaryText)
                        .lineLimit(1)

                    Spacer(minLength: 2)

                    tileMiniAction(symbol: "eye", help: "QuickLook 预览", action: onQuickLook)
                    tileMiniAction(symbol: "photo.on.rectangle", help: "复制图片", action: onCopyImage)
                    tileMiniAction(symbol: "link", help: "复制文件路径", action: onCopyPath)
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
                    isSelected
                        ? tokens.accent
                        : (isHighlighted
                            ? highlightColor
                            : (isHovered ? tokens.accent.opacity(0.38) : tokens.cardStrokeTop)),
                    lineWidth: (isHighlighted || isSelected) ? 2.0 : 0.75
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
            Button(action: onCopyImage) { Label("复制图片到剪贴板", systemImage: "photo.on.rectangle") }
            Button(action: onCopyPath) { Label("复制文件路径", systemImage: "link") }
            Button(action: onQuickLook) { Label("快速预览", systemImage: "eye") }
            if !item.isPinned {
                Button(action: onPin) { Label("收藏固定", systemImage: "pin") }
            }
            Button(action: onReveal) { Label("在访达中显示", systemImage: "folder") }
            Divider()
            Button(role: .destructive, action: onDelete) {
                Label(item.source == .staging || item.source == .pinned || item.source == .imported ? "删除" : "移至废纸篓", systemImage: "trash")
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
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(active ? tokens.accent : tokens.secondaryText)
                .frame(width: 19, height: 19)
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
    let isSelecting: Bool
    let isSelected: Bool
    let onTapPrimary: @MainActor () -> Void
    let onQuickLook: @MainActor () -> Void
    let onCopyImage: @MainActor () -> Void
    let onCopyPath: @MainActor () -> Void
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
                        onTapPrimary()
                    }

                if isSelecting {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(isSelected ? tokens.accent : .white.opacity(0.9))
                        .padding(2)
                        .background(Circle().fill(Color.black.opacity(0.55)))
                        .padding(3)
                        .allowsHitTesting(false)
                } else if item.isPinned {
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
                    Text(item.isImported ? "新导入" : "新截图")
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

                HStack(spacing: 4) {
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
                    filmstripAction(symbol: "photo.on.rectangle", help: "复制图片", action: onCopyImage)
                    filmstripAction(symbol: "link", help: "复制文件路径", action: onCopyPath)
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
                    isSelected
                        ? tokens.accent
                        : (isHighlighted
                            ? highlightColor
                            : (isHovered ? tokens.accent.opacity(0.38) : tokens.cardStrokeTop)),
                    lineWidth: (isHighlighted || isSelected) ? 2.0 : 0.75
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
            Button(action: onCopyImage) { Label("复制图片到剪贴板", systemImage: "photo.on.rectangle") }
            Button(action: onCopyPath) { Label("复制文件路径", systemImage: "link") }
            Button(action: onQuickLook) { Label("快速预览", systemImage: "eye") }
            if !item.isPinned {
                Button(action: onPin) { Label("收藏固定", systemImage: "pin") }
            }
            Button(action: onReveal) { Label("在访达中显示", systemImage: "folder") }
            Divider()
            Button(role: .destructive, action: onDelete) {
                Label(item.source == .staging || item.source == .pinned || item.source == .imported ? "删除" : "移至废纸篓", systemImage: "trash")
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
