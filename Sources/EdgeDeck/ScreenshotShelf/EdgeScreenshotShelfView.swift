import AppKit
import EdgeDeckCore
import ImageIO
import QuickLookUI
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Screenshot Shelf Filter & Layout Modes

public enum EdgeScreenshotFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case images
    // Preserve the identifier for the video library.
    case recordings

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .all: return "全部"
        case .images: return "图片"
        case .recordings: return "视频"
        }
    }

    var includesImages: Bool { self != .recordings }
    var includesRecordings: Bool { self != .images }

    func includes(_ item: EdgeStagingItem) -> Bool {
        switch self {
        case .all: return true
        case .images: return item.isImage
        case .recordings:
            // Staged videos are files in the existing persisted schema. Do not
            // migrate or reclassify HTML, audio, GIF images, or arbitrary files.
            guard item.kind == .file, let type = UTType(filenameExtension: item.fileURL.pathExtension) else { return false }
            return type.conforms(to: .movie)
        }
    }

    func count(images: Int, staged: [EdgeStagingItem], recordings: Int) -> Int {
        (includesImages ? images : 0) + staged.filter { includes($0) }.count + (includesRecordings ? recordings : 0)
    }
}

/// Capture navigation must not overwrite the selected media category.
struct EdgeScreenshotShelfNavigation: Equatable, Sendable {
    private(set) var filter: EdgeScreenshotFilter = .all
    private(set) var isRecorderPresented = false
    init(filter: EdgeScreenshotFilter = .all) { self.filter = filter }
    mutating func browse(_ filter: EdgeScreenshotFilter) {
        self.filter = filter
        isRecorderPresented = false
    }
    mutating func openRecorder() { isRecorderPresented = true }
    mutating func closeRecorder() { isRecorderPresented = false }
}

/// Built-in source/importance tags are computed from existing metadata. They do
/// not write thousands of synthetic tag associations or change user tag IDs.
enum EdgeScreenshotSmartTag: String, CaseIterable, Identifiable {
    case screenshots, imported, pinned
    var id: String { rawValue }
    var title: String {
        switch self {
        case .screenshots: return "截图"
        case .imported: return "导入"
        case .pinned: return "收藏"
        }
    }
    func includes(_ item: EdgeScreenshotItem, tagIDs: Set<String>) -> Bool {
        switch self {
        case .screenshots: return item.isScreenshotCategory
        case .imported: return item.isImported
        case .pinned: return EdgeScreenshotSelectionHelper.isImportant(isPinned: item.isPinned, tagIDs: tagIDs)
        }
    }
    func includes(_ item: EdgeStagingItem) -> Bool {
        switch self {
        case .screenshots: return false
        case .imported: return true
        case .pinned: return item.isPinned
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
    @ObservedObject public var stagingStore: EdgeStagingShelfStore
    @ObservedObject public var preferences: EdgeDeckPreferences
    @ObservedObject private var tagStore: EdgeScreenshotTagStore
    @ObservedObject private var recorder = EdgeScreenRecorderEngine.shared
    @ObservedObject private var recordingStore = EdgeScreenRecordingStore.shared
    @ObservedObject private var postActionStore = EdgePostCaptureActionStore.shared
    @ObservedObject private var postActionCoordinator = EdgePostCaptureActionCoordinator.shared
    public let onAuthorizedFolderChanged: (@MainActor () -> Void)?
    public let onDropCompleted: (@MainActor () -> Void)?
    public let onRouteNonImageDrop: (@MainActor ([URL]) -> Void)?
    public let onRouteDroppedPayload: (@MainActor ([URL], [String]) -> Bool)?
    public let onPinStagedToWorkbench: (@MainActor (EdgeStagingItem) -> Void)?
    public let onMoveStagedToFiles: (@MainActor (EdgeStagingItem) -> Void)?
    public let onPreviewStagedHTML: (@MainActor (EdgeStagingItem) -> Void)?

    @ObservedObject private var internalDragState = EdgeScreenshotInternalDragState.shared
    @StateObject private var keyboardMonitor = EdgeScreenshotKeyboardMonitor()

    @State private var navigation: EdgeScreenshotShelfNavigation
    private var selectedFilter: EdgeScreenshotFilter { navigation.filter }
    private var isShowingRecorder: Bool { navigation.isRecorderPresented }
    @State private var selectedTagID: String? = nil
    @State private var selectedSmartTag: EdgeScreenshotSmartTag? = nil
    @State private var layout: EdgeScreenshotLayout
    @State private var feedbackText: String?
    @State private var feedbackTone: String = "info"
    @State private var feedbackShowUndo: Bool = false
    @State private var expandedBatchID: String?
    @State private var isSelecting: Bool = false
    @State private var selectedIDs: Set<String> = []
    @State private var selectedStagedIDs: Set<UUID> = []
    @State private var selectionAnchorID: String? = nil
    @State private var activeEditor: EdgeScreenshotInlineEditor? = nil
    @State private var editorDraftText: String = ""
    @State private var editorSelectedColorHex: String? = nil
    @State private var isTagRailExpanded: Bool = false
    @State private var isPresentingScreenshotActionEditor: Bool = false
    @FocusState private var isEditorFieldFocused: Bool

    private static let gridColumns: [GridItem] = [
        GridItem(.flexible(minimum: 0), spacing: 8),
        GridItem(.flexible(minimum: 0), spacing: 8),
    ]

    public init(
        store: EdgeScreenshotShelfStore = .shared,
        stagingStore: EdgeStagingShelfStore = .shared,
        preferences: EdgeDeckPreferences = .shared,
        tagStore: EdgeScreenshotTagStore = .shared,
        initialFilter: EdgeScreenshotFilter = .all,
        initialLayout: EdgeScreenshotLayout = .grid,
        onAuthorizedFolderChanged: (@MainActor () -> Void)? = nil,
        onDropCompleted: (@MainActor () -> Void)? = nil,
        onRouteNonImageDrop: (@MainActor ([URL]) -> Void)? = nil,
        onRouteDroppedPayload: (@MainActor ([URL], [String]) -> Bool)? = nil,
        onPinStagedToWorkbench: (@MainActor (EdgeStagingItem) -> Void)? = nil,
        onMoveStagedToFiles: (@MainActor (EdgeStagingItem) -> Void)? = nil,
        onPreviewStagedHTML: (@MainActor (EdgeStagingItem) -> Void)? = nil
    ) {
        self.store = store
        self.stagingStore = stagingStore
        self.preferences = preferences
        self.tagStore = tagStore
        self.onAuthorizedFolderChanged = onAuthorizedFolderChanged
        self.onDropCompleted = onDropCompleted
        self.onRouteNonImageDrop = onRouteNonImageDrop
        self.onRouteDroppedPayload = onRouteDroppedPayload
        self.onPinStagedToWorkbench = onPinStagedToWorkbench
        self.onMoveStagedToFiles = onMoveStagedToFiles
        self.onPreviewStagedHTML = onPreviewStagedHTML
        self._navigation = State(initialValue: EdgeScreenshotShelfNavigation(filter: initialFilter))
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

    private var resolvedSelectedTagID: String? {
        guard let selectedTagID, tagStore.tags.contains(where: { $0.id == selectedTagID }) else {
            return nil
        }
        return selectedTagID
    }

    private var baseFilteredItems: [EdgeScreenshotItem] {
        selectedFilter.includesImages ? store.items : []
    }

    private var activeTagName: String? {
        selectedSmartTag?.title ?? resolvedSelectedTagID.flatMap { id in
            tagStore.tags.first(where: { $0.id == id })?.name
        }
    }

    private var displayedItems: [EdgeScreenshotItem] {
        if let smart = selectedSmartTag {
            return baseFilteredItems.filter { smart.includes($0, tagIDs: Set(tagStore.tagIDs(for: $0.id))) }
        }
        guard let activeTagID = resolvedSelectedTagID else { return baseFilteredItems }
        return baseFilteredItems.filter { tagStore.tagIDs(for: $0.id).contains(activeTagID) }
    }

    private var displayedStagedItems: [EdgeStagingItem] {
        guard resolvedSelectedTagID == nil else { return [] }
        return stagingStore.items.filter { item in
            selectedFilter.includes(item) && (selectedSmartTag?.includes(item) ?? true)
        }
    }

    private var activeSelectedStagedItems: [EdgeStagingItem] {
        displayedStagedItems.filter { selectedStagedIDs.contains($0.id) }
    }

    private var displayedEntries: [EdgeScreenshotShelfEntry] {
        EdgeScreenshotShelfStore.groupIntoShelfEntries(displayedItems, customOrderIDs: store.customOrderIDs)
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

    private var selectableDisplayedItems: [EdgeScreenshotItem] {
        expandedStackInfo?.items ?? displayedItems
    }

    private var activeSelectedItems: [EdgeScreenshotItem] {
        selectableDisplayedItems.filter { selectedIDs.contains($0.id) }
    }

    private var shouldShowTagIntentRail: Bool {
        !isShowingRecorder && selectedFilter != .recordings
            && activeEditor == nil
            && internalDragState.isDragging
    }

    private var dragAccentNSColor: NSColor {
        NSColor(tokens.accent)
    }

    public var body: some View {
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        VStack(alignment: .leading, spacing: 10) {
            if isShowingRecorder {
                recorderNavigationBar
            } else {
                headerActionStrip
                EdgeCaptureShortcutRows(preferences: preferences, recordingActive: recorder.state.isActiveSession)
            }

            if !isShowingRecorder && selectedFilter != .recordings && store.requiresSystemFolderAuthorization {
                systemFolderAuthorizationCallout
            }

            if let activeNotice = resolvedNotice {
                feedbackStrip(text: activeNotice.text, tone: activeNotice.tone)
            }

            if !isShowingRecorder {
                if let expanded = expandedStackInfo {
                    expandedStackHeader(stackID: expanded.id, title: expanded.title, items: expanded.items)
                } else {
                    filterBar
                    if let activeTagName, selectedFilter != .recordings {
                        activeTagSummary(activeTagName)
                    }
                }
            }

            ZStack(alignment: .bottom) {
                contentBody
                if !isShowingRecorder && isSelecting && !activeSelectedItems.isEmpty {
                    multiSelectActionBar
                        .padding(.horizontal, 6)
                        .padding(.bottom, 6)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .overlay(alignment: .leading) {
                if shouldShowTagIntentRail {
                    Group {
                        if isTagRailExpanded {
                            EdgeScreenshotTagIntentRail(
                                tagStore: tagStore,
                                dragState: internalDragState,
                                validPaths: Set(store.items.map(\.id)),
                                tokens: tokens,
                                onTargetingChanged: { targeted in
                                    if !targeted && !internalDragState.isDragging {
                                        isTagRailExpanded = false
                                    }
                                },
                                onDropTag: { tag, urls in
                                    isTagRailExpanded = false
                                    handleRailDropTag(tag, urls: urls)
                                },
                                onDropCreateNewTag: { urls in
                                    isTagRailExpanded = false
                                    handleRailDropCreateNewTag(urls: urls)
                                },
                                onDropPin: { urls in
                                    isTagRailExpanded = false
                                    handleRailDropPin(urls: urls)
                                },
                                onDropCopyImages: { urls in
                                    isTagRailExpanded = false
                                    handleRailDropCopyImages(urls: urls)
                                },
                                onDropSendToClaude: claudeDropTarget == nil ? nil : { @MainActor urls in
                                    isTagRailExpanded = false
                                    handleRailDropSendToClaude(urls: urls)
                                }
                            )
                            .transition(
                                reduceMotion
                                    ? .opacity
                                    : .move(edge: .leading).combined(with: .opacity)
                            )
                        } else {
                            tagRailEdgeTriggerPill
                                .transition(.opacity)
                        }
                    }
                    .padding(.leading, 4)
                    .padding(.vertical, 6)
                }
            }
            .onChange(of: shouldShowTagIntentRail) { active in
                if !active {
                    isTagRailExpanded = false
                }
            }
            .overlay {
                if let editor = activeEditor {
                    inlineEditorOverlay(editor)
                        .transition(.opacity)
                }
            }
            .animation(
                reduceMotion
                    ? .easeOut(duration: 0.14)
                    : .spring(response: 0.24, dampingFraction: 0.88),
                value: shouldShowTagIntentRail
            )
            .animation(.easeOut(duration: 0.15), value: activeEditor != nil)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(
            EdgeScreenshotWindowAccessor { window in
                keyboardMonitor.attachWindow(window)
            }
            .allowsHitTesting(false)
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            if recorder.revealRecorderOnShelfAppearance {
                recorder.revealRecorderOnShelfAppearance = false
                presentRecorder()
            } else if recorder.revealVideosOnShelfAppearance {
                recorder.revealVideosOnShelfAppearance = false
                browseMedia(.recordings)
            }
            store.cancelScheduledPurge()
            store.refreshNow()
            recordingStore.refresh()
            refreshKeyboardMonitor()
        }
        .onDisappear {
            keyboardMonitor.stop()
            internalDragState.endDrag()
        }
        .onChange(of: navigation) { _ in refreshKeyboardMonitor() }
        .onChange(of: expandedBatchID) { _ in
            refreshKeyboardMonitor()
        }
        .onChange(of: selectedTagID) { _ in refreshKeyboardMonitor() }
        .onChange(of: selectedSmartTag) { _ in refreshKeyboardMonitor() }
        .onChange(of: postActionCoordinator.lastFeedback) { feedback in
            if !isShowingRecorder, let feedback {
                showFeedback(feedback.message, tone: feedback.tone)
            }
        }
        .sheet(isPresented: $isPresentingScreenshotActionEditor) {
            EdgePostCaptureActionEditorSheet(
                trigger: .screenshot,
                store: postActionStore
            ) { action in
                showFeedback("已添加并设为截图后动作：\(action.title)", tone: "ok")
            }
            .environment(\.edgeAppearanceMode, appearanceMode)
            .environment(\.edgeActiveSkin, activeSkin)
        }
        .onReceive(NotificationCenter.default.publisher(for: EdgeScreenRecorderEngine.didFinishRecordingRevealNotification)) { _ in
            recorder.revealVideosOnShelfAppearance = false
            withAnimation(.spring(response: 0.24, dampingFraction: 0.92)) {
                browseMedia(.recordings)
            }
            recordingStore.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: EdgeScreenRecorderEngine.didRequestRecorderRevealNotification)) { _ in
            recorder.revealVideosOnShelfAppearance = false
            recorder.revealRecorderOnShelfAppearance = false
            withAnimation(.easeOut(duration: 0.16)) { presentRecorder() }
        }
    }

    private func browseMedia(_ filter: EdgeScreenshotFilter) {
        navigation.browse(filter)
        selectTag()
    }

    private func presentRecorder() {
        expandedBatchID = nil
        clearSelectionState()
        navigation.openRecorder()
    }

    private var recorderNavigationBar: some View {
        HStack(spacing: 8) {
            Button {
                withAnimation(.easeOut(duration: 0.16)) { navigation.closeRecorder() }
            } label: {
                Label("素材", systemImage: "chevron.left")
                    .font(.system(size: 11, weight: .medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(tokens.accent)
            .accessibilityIdentifier("edgedeck.recorder.backToMedia")
            Spacer(minLength: 4)
            Text("录屏")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tokens.primaryText)
            Spacer(minLength: 4)
        }
        .padding(.vertical, 4)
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
                    withAnimation(.easeOut(duration: 0.16)) { presentRecorder() }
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
                .foregroundStyle(isRecording ? .white : tokens.primaryText)
                .padding(.horizontal, 9)
                .padding(.vertical, 5.5)
                .background(
                    Capsule(style: .continuous)
                        .fill(
                            isRecording
                                ? Color(red: 0.90, green: 0.24, blue: 0.24)
                                : tokens.subtleSurface
                        )
                )
            }
            .buttonStyle(.plain)
            .help("打开窗口/终端录屏面板（或按 \(preferences.recordShortcutDisplayName) 直接点选窗口开录）")
            .accessibilityIdentifier("edgedeck.screenshots.recordToggle")

            Spacer(minLength: 2)

            layoutToggleButton

            Button {
                store.refreshNow()
                _ = stagingStore.clearExpiredItems()
                let totalCount = stagingStore.items.count + store.items.count
                showFeedback("已刷新中转架（共 \(totalCount) 项）", tone: "info")
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(EdgeIconButtonStyle(size: 26))
            .help("刷新中转架列表")
            .accessibilityIdentifier("edgedeck.screenshots.refresh")

            Button {
                openStagingDirectory()
            } label: {
                Image(systemName: "folder")
            }
            .buttonStyle(EdgeIconButtonStyle(size: 26))
            .help("在访达中打开中转架暂存目录")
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
                Menu("截图后后续动作") {
                    let selectedShotAction = postActionStore.selectedAction(for: .screenshot)
                    Button {
                        postActionStore.selectAction(id: nil, for: .screenshot)
                    } label: {
                        if selectedShotAction == nil {
                            Label("无", systemImage: "checkmark")
                        } else {
                            Text("无")
                        }
                    }
                    Divider()
                    ForEach(postActionStore.actions(for: .screenshot)) { action in
                        Button {
                            postActionStore.selectAction(id: action.id, for: .screenshot)
                        } label: {
                            if selectedShotAction?.id == action.id {
                                Label(action.title, systemImage: "checkmark")
                            } else {
                                Label(action.title, systemImage: action.symbolName)
                            }
                        }
                    }
                    Divider()
                    Button {
                        isPresentingScreenshotActionEditor = true
                    } label: {
                        Label("添加或管理动作…", systemImage: "plus.circle")
                    }
                }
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
                Button(isRecNow ? "停止窗口录屏" : "点选窗口录屏 (\(preferences.recordShortcutDisplayName))") {
                    launchInteractiveWindowPicker()
                }
                Menu("录屏时长上限") {
                    ForEach(EdgeRecordingDurationPreset.allCases) { preset in
                        let title = preset.rawValue == 0 && preferences.defaults.bool(forKey: EdgePlaybackAutoStarter.userDefaultsKey) ? "自动（按视频时长）" : preset.displayName
                        Button {
                            preferences.recordingMaxDurationSeconds = preset.rawValue
                        } label: {
                            if preferences.recordingMaxDurationSeconds == preset.rawValue {
                                Label(title, systemImage: "checkmark")
                            } else {
                                Text(title)
                            }
                        }
                    }
                }
                Toggle("录制系统声音", isOn: $preferences.recordingCaptureSystemAudio)
                Toggle("录完自动导出 GIF", isOn: $preferences.recordingAutoExportGIF)
                Toggle("录完自动复制视频路径", isOn: $preferences.recordingAutoCopyPath)
            }

            Section("路径设置") {
                Button("授权读取系统截图目录…") {
                    promptSystemFolderAuthorization()
                }
                if !store.paths.hasMediaLocation {
                    Button("自定义图片导入目录…") {
                        promptCustomImportedFolderAuthorization()
                    }
                    Button("自定义录屏保存目录…") {
                        promptCustomRecordingFolderAuthorization()
                    }
                }
                Button("在访达打开导入目录") {
                    openImportedDirectory()
                }
                Button("在访达打开录屏目录") {
                    _ = try? recordingStore.ensureOutputDirectory()
                    NSWorkspace.shared.open(recordingStore.effectiveOutputDirectory)
                }
                if !store.paths.hasMediaLocation, store.customImportedFolderURL != nil {
                    Button("恢复默认导入目录") {
                        resetCustomImportedFolder()
                    }
                }
                if !store.paths.hasMediaLocation, recordingStore.customOutputFolderURL != nil {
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
        guard !isShowingRecorder && selectedFilter != .recordings else { return nil }
        if let highlightedID = store.highlightedScreenshotID,
           let item = store.items.first(where: { $0.id == highlightedID }) {
            let label = item.isImported ? "已导入新图片" : "已捕获新截图"
            return ("\(label) · \(item.filename)（可直接拖出）", "ok")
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

            if feedbackShowUndo && tagStore.lastUndoDescription != nil {
                Button {
                    performUndoLastTagAction()
                } label: {
                    Text("撤销")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(tokens.accent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            Capsule(style: .continuous)
                                .fill(tokens.accent.opacity(tokens.isDark ? 0.20 : 0.13))
                        )
                }
                .buttonStyle(.plain)
                .help("撤销上一次标签操作")
                .accessibilityIdentifier("edgedeck.screenshots.feedback.undo")
            }

            Button {
                feedbackText = nil
                feedbackShowUndo = false
                store.highlightedScreenshotID = nil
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

    private func selectTag(smart: EdgeScreenshotSmartTag? = nil, custom: String? = nil) {
        selectedSmartTag = smart
        selectedTagID = custom
        expandedBatchID = nil
        clearSelectionState()
    }

    private func activeTagSummary(_ name: String) -> some View {
        Button { selectTag() } label: {
            HStack(spacing: 4) {
                Image(systemName: "tag.fill")
                Text(name).lineLimit(1)
                Image(systemName: "xmark.circle.fill")
            }
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(tokens.accent)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Capsule().fill(tokens.subtleSurface))
        }
        .buttonStyle(.plain)
        .help("清除标签筛选")
        .accessibilityIdentifier("edgedeck.screenshots.clearTagFilter")
    }

    private var tagFilterMenu: some View {
        Menu {
            Button { selectTag() } label: {
                Label("全部标签", systemImage: activeTagName == nil ? "checkmark" : "tag")
            }
            Section("来源与收藏") {
                ForEach(EdgeScreenshotSmartTag.allCases) { tag in
                    Button { selectTag(smart: tag) } label: {
                        Label(tag.title, systemImage: selectedSmartTag == tag ? "checkmark" : "tag")
                    }
                }
            }
            if !tagStore.tags.isEmpty {
                Section("我的标签") {
                    ForEach(tagStore.tags) { tag in
                        Button { selectTag(custom: tag.id) } label: {
                            Label(tag.name, systemImage: resolvedSelectedTagID == tag.id ? "checkmark" : "tag")
                        }
                    }
                }
                Menu("管理标签") {
                    ForEach(tagStore.tags) { tag in
                        Menu(tag.name) {
                            Button("重命名…") { presentRenameTagEditor(tag) }
                            Button("删除标签（不删图片）", role: .destructive) { deleteTag(tag) }
                        }
                    }
                }
            }
        } label: {
            Image(systemName: activeTagName == nil ? "tag" : "tag.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(activeTagName == nil ? tokens.secondaryText : tokens.accent)
                .frame(width: 25, height: 25)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("标签筛选：截图、导入、收藏和自定义标签")
        .accessibilityLabel("标签筛选")
        .accessibilityIdentifier("edgedeck.screenshots.tagFilter.menu")
    }

    private var filterBar: some View {
        HStack(spacing: 5) {
            HStack(spacing: 2) {
                ForEach(EdgeScreenshotFilter.allCases) { filter in
                    let isSelected = selectedFilter == filter
                    let count = countForFilter(filter)
                    Button {
                        withAnimation(.easeOut(duration: 0.16)) {
                            browseMedia(filter)
                        }
                    } label: {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 3) {
                                Text(filter.displayName)
                                Text("\(count)").font(.system(size: 9, weight: .medium)).monospacedDigit().opacity(0.72)
                            }
                            .fixedSize(horizontal: true, vertical: false)
                            Text(filter.displayName).fixedSize(horizontal: true, vertical: false)
                        }
                        .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? tokens.activePillText : tokens.secondaryText)
                        .frame(maxWidth: .infinity, minHeight: 25)
                        .background(RoundedRectangle(cornerRadius: 6).fill(isSelected ? tokens.activePillFill : Color.clear))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(filter.displayName)
                    .accessibilityValue("\(count) 项")
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .accessibilityIdentifier("edgedeck.screenshots.filter.\(filter.rawValue)")
                }
            }
            .padding(2)
            .background(RoundedRectangle(cornerRadius: 8).fill(tokens.subtleSurface))

            if selectedFilter != .recordings {
                tagFilterMenu
                Button {
                    withAnimation(.easeOut(duration: 0.16)) {
                        if isSelecting { clearSelectionState() } else { isSelecting = true }
                    }
                } label: {
                    Image(systemName: isSelecting ? "checkmark.circle.fill" : "checkmark.circle")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(isSelecting ? tokens.accent : tokens.secondaryText)
                        .frame(width: 25, height: 25)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(isSelecting ? "退出多选模式 (Esc)" : "多选批量操作")
                .accessibilityLabel(isSelecting ? "完成多选" : "多选")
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
        let itemPaths = items.map(\.id)
        return HStack(spacing: 5) {
            Text("已选 \(items.count) 张")
                .font(.system(size: 10.5, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(tokens.primaryText)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)

            Spacer(minLength: 2)

            Button {
                copyMultipleImages(items, label: "已选 \(items.count) 张")
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "photo.on.rectangle")
                        .font(.system(size: 9.5, weight: .semibold))
                    Text("复制图片")
                        .font(.system(size: 10, weight: .semibold))
                        .fixedSize(horizontal: true, vertical: false)
                }
                .foregroundStyle(tokens.activePillText)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Capsule(style: .continuous).fill(tokens.accent))
            }
            .buttonStyle(.plain)
            .help("复制已选图片到剪贴板")

            Button {
                copyMultiplePaths(items, label: "已选 \(items.count) 张")
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "link")
                        .font(.system(size: 9.5, weight: .semibold))
                    Text("复制路径")
                        .font(.system(size: 10, weight: .semibold))
                        .fixedSize(horizontal: true, vertical: false)
                }
                .foregroundStyle(tokens.primaryText)
                .padding(.horizontal, 7.5)
                .padding(.vertical, 5)
                .background(Capsule(style: .continuous).fill(tokens.subtleSurface))
            }
            .buttonStyle(.plain)
            .help("复制已选文件路径（分号隔开）")

            Menu {
                ForEach(tagStore.tags) { tag in
                    let allTagged = !itemPaths.isEmpty && itemPaths.allSatisfy { tagStore.tagIDs(for: $0).contains(tag.id) }
                    Button {
                        toggleTagForItems(tag, paths: itemPaths)
                    } label: {
                        if allTagged {
                            Label(tag.name, systemImage: "checkmark")
                        } else {
                            Label(tag.name, systemImage: "tag")
                        }
                    }
                }
                if !tagStore.tags.isEmpty {
                    Divider()
                }
                Button {
                    presentCreateTagEditor(
                        targetPaths: itemPaths,
                        sourceDescription: "将应用于已选 \(items.count) 张图片"
                    )
                } label: {
                    Label("新建标签…", systemImage: "plus.circle")
                }
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "tag")
                        .font(.system(size: 9.5, weight: .semibold))
                    Text("打标签")
                        .font(.system(size: 10, weight: .semibold))
                        .fixedSize(horizontal: true, vertical: false)
                }
                .foregroundStyle(tokens.primaryText)
                .padding(.horizontal, 7.5)
                .padding(.vertical, 5)
                .background(Capsule(style: .continuous).fill(tokens.subtleSurface))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("为已选图片批量打标签")
            .accessibilityIdentifier("edgedeck.screenshots.multiselect.tagMenu")

            Button {
                withAnimation(.easeOut(duration: 0.16)) {
                    clearSelectionState()
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(tokens.secondaryText)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(tokens.subtleSurface))
            }
            .buttonStyle(.plain)
            .help("清空选择 (Esc)")
            .accessibilityIdentifier("edgedeck.screenshots.multiselect.clear")
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6.5)
        .background(
            ZStack {
                Capsule(style: .continuous)
                    .fill(.ultraThinMaterial)
                Capsule(style: .continuous)
                    .fill(
                        tokens.isDark
                            ? Color(red: 0.13, green: 0.15, blue: 0.20).opacity(0.84)
                            : Color.white.opacity(0.86)
                    )
            }
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(tokens.cardStrokeTop, lineWidth: 0.85)
                .allowsHitTesting(false)
        )
        .shadow(color: Color.black.opacity(tokens.isDark ? 0.36 : 0.14), radius: 10, y: 4)
        .accessibilityIdentifier("edgedeck.screenshots.multiselect.bar")
    }

    private func countForFilter(_ filter: EdgeScreenshotFilter) -> Int {
        filter.count(images: store.items.count, staged: stagingStore.items, recordings: recordingStore.items.count)
    }

    // MARK: - Content Grid / Filmstrip / Empty State

    @ViewBuilder
    private var contentBody: some View {
        if isShowingRecorder {
            ScrollView(.vertical, showsIndicators: false) {
                EdgeScreenRecorderPanelView(
                    mode: .capture,
                    preferences: preferences,
                    recordingStore: recordingStore,
                    recorder: recorder,
                    onLaunchWindowPicker: { launchInteractiveWindowPicker() },
                    onStatusFeedback: { message, tone in showFeedback(message, tone: tone) }
                )
                .padding(.bottom, 16)
            }
            .edgeScrollBottomFade(height: 14)
        } else if selectedFilter == .recordings {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 10) {
                    if !displayedStagedItems.isEmpty {
                        stagedItemsSection(displayedStagedItems)
                    }
                    EdgeScreenRecorderPanelView(
                        mode: .library,
                        preferences: preferences,
                        recordingStore: recordingStore,
                        recorder: recorder,
                        onLaunchWindowPicker: {},
                        onStatusFeedback: { message, tone in showFeedback(message, tone: tone) }
                    )
                }
                .padding(.bottom, 16)
            }
            .edgeScrollBottomFade(height: 14)
        } else if let expanded = expandedStackInfo {
            let stackItems = expanded.items
            ScrollView(.vertical, showsIndicators: false) {
                itemsCollectionView(stackItems)
                    .padding(.bottom, isSelecting && !activeSelectedItems.isEmpty ? 54 : 16)
            }
            .edgeScrollBottomFade(height: 14)
        } else {
            let stagedItems = displayedStagedItems
            let entries = displayedEntries
            let showRecentRecordingsStrip = (
                selectedFilter == .all
                    && activeTagName == nil
                    && !recordingStore.items.isEmpty
            )
            if stagedItems.isEmpty && entries.isEmpty && !showRecentRecordingsStrip {
                emptyStateView
            } else {
                ScrollViewReader { scrollProxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 10) {
                            if !stagedItems.isEmpty {
                                stagedItemsSection(stagedItems)
                            }
                            if showRecentRecordingsStrip {
                                recentRecordingsAllShelfStrip
                            }
                            if !entries.isEmpty {
                                entriesCollectionView(entries, flatItems: displayedItems)
                            }
                        }
                        .padding(.bottom, isSelecting && (!activeSelectedItems.isEmpty || !activeSelectedStagedItems.isEmpty) ? 54 : 16)
                    }
                    .edgeScrollBottomFade(height: 14)
                    .onAppear {
                        scrollToHighlightedScreenshotIfNeeded(
                            proxy: scrollProxy,
                            targetID: store.highlightedScreenshotID
                        )
                    }
                    .onChange(of: store.highlightedScreenshotID) { newID in
                        scrollToHighlightedScreenshotIfNeeded(proxy: scrollProxy, targetID: newID)
                    }
                    .onReceive(NotificationCenter.default.publisher(for: EdgeDrawerController.didRevealScreenshotsNotification)) { note in
                        let targetID = (note.userInfo?["highlightedID"] as? String) ?? store.highlightedScreenshotID
                        scrollToHighlightedScreenshotIfNeeded(proxy: scrollProxy, targetID: targetID)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func stagedItemsSection(_ items: [EdgeStagingItem]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: "tray.and.arrow.down.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(tokens.accent)
                Text(selectedFilter == .images ? "暂存图片" : (selectedFilter == .recordings ? "导入视频" : "随手暂存"))
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(tokens.secondaryText)
                Text("\(items.count)")
                    .font(.system(size: 9.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(tokens.tertiaryText)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Capsule(style: .continuous).fill(tokens.subtleSurface))
                Spacer(minLength: 4)
                Text("拖拽直出 · 24h 清理")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(tokens.tertiaryText)
            }

            if layout == .grid {
                LazyVGrid(columns: Self.gridColumns, spacing: 8) {
                    ForEach(items) { item in
                        stagedItemCard(item, compact: true)
                    }
                }
            } else {
                LazyVStack(spacing: 7) {
                    ForEach(items) { item in
                        stagedItemCard(item, compact: false)
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("edgedeck.staging.section")
    }

    private func stagedItemCard(_ item: EdgeStagingItem, compact: Bool) -> some View {
        let isSelected = selectedStagedIDs.contains(item.id)
        return EdgeStagingItemCardView(
            item: item,
            stagingStore: stagingStore,
            tokens: tokens,
            dragAccentColor: dragAccentNSColor,
            compact: compact,
            isSelecting: isSelecting,
            isSelected: isSelected,
            resolveDragItems: {
                if selectedStagedIDs.contains(item.id) {
                    let batch = activeSelectedStagedItems
                    if !batch.isEmpty {
                        return batch
                    }
                }
                return [item]
            },
            onTapPrimary: { modifiers in
                handleStagedItemTap(item, modifiers: modifiers)
            },
            onToggleCheckbox: {
                withAnimation(.easeOut(duration: 0.14)) {
                    if selectedStagedIDs.contains(item.id) {
                        selectedStagedIDs.remove(item.id)
                    } else {
                        selectedStagedIDs.insert(item.id)
                    }
                    isSelecting = !selectedIDs.isEmpty || !selectedStagedIDs.isEmpty
                }
            },
            onPreview: {
                previewStagedItem(item)
            },
            onPinToWorkbench: {
                if let onPinStagedToWorkbench {
                    onPinStagedToWorkbench(item)
                } else {
                    stagingStore.setPinned(true, id: item.id)
                    showFeedback("已标记固定：\(item.filename)", tone: "ok")
                }
            },
            onMoveToFiles: {
                if let onMoveStagedToFiles {
                    onMoveStagedToFiles(item)
                } else {
                    NSWorkspace.shared.activateFileViewerSelecting([item.fileURL])
                }
            },
            onCopy: {
                copyStagedItem(item)
            },
            onReveal: {
                NSWorkspace.shared.activateFileViewerSelecting([item.fileURL])
            },
            onDelete: {
                stagingStore.deleteItem(id: item.id)
                selectedStagedIDs.remove(item.id)
                showFeedback("已从中转架删除：\(item.filename)", tone: "info")
            }
        )
    }

    private func handleStagedItemTap(_ item: EdgeStagingItem, modifiers: NSEvent.ModifierFlags) {
        let flags = modifiers.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.command) || isSelecting {
            withAnimation(.easeOut(duration: 0.14)) {
                if selectedStagedIDs.contains(item.id) {
                    selectedStagedIDs.remove(item.id)
                } else {
                    selectedStagedIDs.insert(item.id)
                }
                isSelecting = !selectedIDs.isEmpty || !selectedStagedIDs.isEmpty
            }
            return
        }
        previewStagedItem(item)
    }

    private func previewStagedItem(_ item: EdgeStagingItem) {
        guard item.isReady else { return }
        switch item.kind {
        case .html:
            if let onPreviewStagedHTML {
                onPreviewStagedHTML(item)
            } else {
                let previewItem = EdgePinnedWebWorkbenchView.makeStagedPreviewItem(for: item)
                EdgePinnedPopoutWindowController.shared.open(item: previewItem)
            }
        case .image, .file, .textSnippet:
            EdgeQuickLookController.shared.preview(url: item.fileURL, title: item.filename)
        }
    }

    private func copyStagedItem(_ item: EdgeStagingItem) {
        guard item.isReady else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        switch item.kind {
        case .textSnippet:
            let text = (try? String(contentsOf: item.fileURL, encoding: .utf8)) ?? item.textPreview ?? item.title
            pb.setString(text, forType: .string)
            showFeedback("已复制文本：\(item.title)", tone: "ok")
        case .image, .html, .file:
            pb.writeObjects([item.fileURL as NSURL])
            showFeedback("已复制文件：\(item.filename)", tone: "ok")
        }
    }

    private var recentRecordingsAllShelfStrip: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Image(systemName: "film.stack")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(tokens.secondaryText)
                Text("视频")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(tokens.secondaryText)
                Text("\(recordingStore.items.count)")
                    .font(.system(size: 9.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(tokens.tertiaryText)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Capsule(style: .continuous).fill(tokens.subtleSurface))
                Spacer()
                Button("查看视频 →") {
                    withAnimation(.easeOut(duration: 0.16)) { browseMedia(.recordings) }
                }
                .buttonStyle(.plain)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(tokens.accent)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 6) {
                    ForEach(recordingStore.items) { clip in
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
                            .id(entry.id)
                    case let .stack(id, title, stackItems):
                        let stackSelected = !stackItems.isEmpty && stackItems.allSatisfy { selectedIDs.contains($0.id) }
                        let batchItems = stackSelected && activeSelectedItems.count > stackItems.count ? activeSelectedItems : stackItems
                        EdgeScreenshotStackCard(
                            batchID: id,
                            title: title,
                            items: stackItems,
                            store: store,
                            tagStore: tagStore,
                            dragState: internalDragState,
                            tokens: tokens,
                            dragAccentColor: dragAccentNSColor,
                            isSelecting: isSelecting,
                            isSelected: stackSelected,
                            batchTagTargetItems: batchItems,
                            onTap: { modifiers in
                                handleStackPrimaryTap(batchID: id, stackItems: stackItems, modifiers: modifiers)
                            },
                            onToggleCheckbox: {
                                toggleStackCheckbox(stackItems)
                            },
                            resolveDragItems: {
                                resolveDragItems(forStack: stackItems, isStackSelected: stackSelected)
                            },
                            onToggleTag: { tag, paths in
                                toggleTagForItems(tag, paths: paths)
                            },
                            onCreateNewTag: { paths, desc in
                                presentCreateTagEditor(targetPaths: paths, sourceDescription: desc)
                            },
                            onCopyImages: { copyMultipleImages(stackItems, label: title) },
                            onCopyPaths: { copyMultiplePaths(stackItems, label: title) },
                            onUngroup: { ungroupStack(id) },
                            onDeleteStack: { deleteStack(id) }
                        )
                        .id(entry.id)
                    }
                }
            }

        case .filmstrip:
            LazyVStack(spacing: 8) {
                ForEach(entries) { entry in
                    switch entry {
                    case let .single(item):
                        filmstripCard(for: item, previewCollection: flatItems)
                            .id(entry.id)
                    case let .stack(id, title, stackItems):
                        let stackSelected = !stackItems.isEmpty && stackItems.allSatisfy { selectedIDs.contains($0.id) }
                        let batchItems = stackSelected && activeSelectedItems.count > stackItems.count ? activeSelectedItems : stackItems
                        EdgeScreenshotStackFilmstripCard(
                            batchID: id,
                            title: title,
                            items: stackItems,
                            store: store,
                            tagStore: tagStore,
                            dragState: internalDragState,
                            tokens: tokens,
                            dragAccentColor: dragAccentNSColor,
                            isSelecting: isSelecting,
                            isSelected: stackSelected,
                            batchTagTargetItems: batchItems,
                            onTap: { modifiers in
                                handleStackPrimaryTap(batchID: id, stackItems: stackItems, modifiers: modifiers)
                            },
                            onToggleCheckbox: {
                                toggleStackCheckbox(stackItems)
                            },
                            resolveDragItems: {
                                resolveDragItems(forStack: stackItems, isStackSelected: stackSelected)
                            },
                            onToggleTag: { tag, paths in
                                toggleTagForItems(tag, paths: paths)
                            },
                            onCreateNewTag: { paths, desc in
                                presentCreateTagEditor(targetPaths: paths, sourceDescription: desc)
                            },
                            onCopyImages: { copyMultipleImages(stackItems, label: title) },
                            onCopyPaths: { copyMultiplePaths(stackItems, label: title) },
                            onUngroup: { ungroupStack(id) },
                            onDeleteStack: { deleteStack(id) }
                        )
                        .id(entry.id)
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
        let itemSelected = selectedIDs.contains(item.id)
        let batchItems = itemSelected && activeSelectedItems.count > 1 ? activeSelectedItems : []
        return EdgeScreenshotGridTile(
            item: item,
            store: store,
            tagStore: tagStore,
            dragState: internalDragState,
            tokens: tokens,
            dragAccentColor: dragAccentNSColor,
            isSelecting: isSelecting,
            isSelected: itemSelected,
            batchSelectedItems: batchItems,
            onTapPrimary: { modifiers in
                handleItemPrimaryTap(item, modifiers: modifiers, previewCollection: previewCollection)
            },
            onToggleCheckbox: {
                toggleItemCheckbox(item)
            },
            resolveDragItems: {
                resolveDragItems(for: item)
            },
            onQuickLook: {
                EdgeQuickLookController.shared.preview(item: item, in: previewCollection)
            },
            onCopyImage: { copyScreenshotToPasteboard(item) },
            onCopyPath: { copyPathToPasteboard(item) },
            onPin: { togglePinItem(item) },
            onMoveUp: { moveItemByOffset(item, delta: -1) },
            onMoveDown: { moveItemByOffset(item, delta: 1) },
            onReorder: { source, target in
                reorderItem(source: source, target: target)
            },
            onReveal: { revealInFinder(item) },
            onDelete: { deleteItem(item) },
            onEditNote: { presentEditNoteEditor(for: item) },
            onToggleTag: { tag, paths in
                toggleTagForItems(tag, paths: paths)
            },
            onCreateNewTag: { paths, desc in
                presentCreateTagEditor(targetPaths: paths, sourceDescription: desc)
            },
            onBatchCopyImages: { copyMultipleImages(batchItems, label: "已选 \(batchItems.count) 张") },
            onBatchCopyPaths: { copyMultiplePaths(batchItems, label: "已选 \(batchItems.count) 张") },
            onBatchPin: { pinMultipleItems(batchItems) },
            onClearSelection: {
                withAnimation(.easeOut(duration: 0.16)) {
                    clearSelectionState()
                }
            }
        )
    }

    private func filmstripCard(
        for item: EdgeScreenshotItem,
        previewCollection: [EdgeScreenshotItem]
    ) -> some View {
        let itemSelected = selectedIDs.contains(item.id)
        let batchItems = itemSelected && activeSelectedItems.count > 1 ? activeSelectedItems : []
        return EdgeScreenshotFilmstripCard(
            item: item,
            store: store,
            tagStore: tagStore,
            dragState: internalDragState,
            tokens: tokens,
            dragAccentColor: dragAccentNSColor,
            isSelecting: isSelecting,
            isSelected: itemSelected,
            batchSelectedItems: batchItems,
            onTapPrimary: { modifiers in
                handleItemPrimaryTap(item, modifiers: modifiers, previewCollection: previewCollection)
            },
            onToggleCheckbox: {
                toggleItemCheckbox(item)
            },
            resolveDragItems: {
                resolveDragItems(for: item)
            },
            onQuickLook: {
                EdgeQuickLookController.shared.preview(item: item, in: previewCollection)
            },
            onCopyImage: { copyScreenshotToPasteboard(item) },
            onCopyPath: { copyPathToPasteboard(item) },
            onPin: { togglePinItem(item) },
            onMoveUp: { moveItemByOffset(item, delta: -1) },
            onMoveDown: { moveItemByOffset(item, delta: 1) },
            onReorder: { source, target in
                reorderItem(source: source, target: target)
            },
            onReveal: { revealInFinder(item) },
            onDelete: { deleteItem(item) },
            onEditNote: { presentEditNoteEditor(for: item) },
            onToggleTag: { tag, paths in
                toggleTagForItems(tag, paths: paths)
            },
            onCreateNewTag: { paths, desc in
                presentCreateTagEditor(targetPaths: paths, sourceDescription: desc)
            },
            onBatchCopyImages: { copyMultipleImages(batchItems, label: "已选 \(batchItems.count) 张") },
            onBatchCopyPaths: { copyMultiplePaths(batchItems, label: "已选 \(batchItems.count) 张") },
            onBatchPin: { pinMultipleItems(batchItems) },
            onClearSelection: {
                withAnimation(.easeOut(duration: 0.16)) {
                    clearSelectionState()
                }
            }
        )
    }

    private var emptyStateView: some View {
        let activeTagName = self.activeTagName
        return VStack(spacing: 10) {
            Spacer(minLength: 14)

            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(tokens.subtleSurface)
                    .frame(width: 46, height: 46)
                Image(
                    systemName: activeTagName != nil
                        ? "tag.slash"
                        : (selectedSmartTag == .pinned ? "pin.slash" : "photo.on.rectangle.angled")
                )
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(tokens.accent)
            }

            VStack(spacing: 4) {
                Text(
                    activeTagName != nil
                        ? "标签「\(activeTagName ?? "")」下暂无素材"
                        : (selectedSmartTag == .pinned
                            ? "还没有收藏的项目"
                            : (selectedFilter == .images ? "暂无图片或截图" : "中转架空空如也"))
                )
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(tokens.primaryText)

                Text(
                    activeTagName != nil
                        ? "拖拽截图到左侧打标轨，或右键卡片即可快速归入该标签。"
                        : (selectedSmartTag == .pinned
                            ? "点击卡片上的图钉图标，或为重要素材打上标签，即可自动汇集到收藏区。"
                            : (selectedFilter == .images
                                ? "拖入图片文件、点击上方「抓剪贴板」，或关联系统截图目录后即可随时拖出至任意对话与文档。"
                                : "拖入图片、HTML 网页、文件或文本片段，随手暂存、随时原样拖出，不污染永久工作台。"))
                )
                .font(.system(size: 11))
                .foregroundStyle(tokens.secondaryText)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12)
            }

            HStack(spacing: 8) {
                if activeTagName != nil {
                    Button {
                        withAnimation(.spring(response: 0.24, dampingFraction: 0.92)) {
                            selectTag()
                        }
                    } label: {
                        Label("清除标签筛选", systemImage: "xmark.circle")
                    }
                    .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                } else {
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
            }

            Spacer(minLength: 14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
        panel.title = "授权读取系统截图目录"
        panel.message = "选择 macOS 当前截图保存目录。EdgeDeck 只会在你授权后读取其中的图片，不会修改 macOS 的截图保存位置。"
        panel.prompt = "授权读取"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.directoryURL = store.systemScreencaptureDirectory

        if panel.runModal() == .OK, let selectedURL = panel.url {
            store.authorizeFolder(selectedURL, storeBookmark: true)
            onAuthorizedFolderChanged?()
            showFeedback("已授权 EdgeDeck 读取截图目录：\(selectedURL.lastPathComponent)", tone: "ok")
        }
    }

    private func unlinkAuthorizedFolder() {
        store.clearAuthorizedFolder()
        onAuthorizedFolderChanged?()
        showFeedback("已取消 EdgeDeck 读取外部截图目录的授权", tone: "info")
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
        try? stagingStore.paths.ensureCoreDirectories()
        NSWorkspace.shared.open(stagingStore.paths.stagingDirectory)
    }

    private func launchInteractiveWindowPicker() {
        recorder.toggleInteractiveWindowRecording(
            preferences: preferences,
            store: recordingStore,
            onPermissionMissing: {
                withAnimation(.easeOut(duration: 0.16)) { presentRecorder() }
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

    private func clearSelectionState() {
        selectedIDs.removeAll()
        selectedStagedIDs.removeAll()
        isSelecting = false
        selectionAnchorID = nil
    }

    private func refreshKeyboardMonitor() {
        keyboardMonitor.update(
            shouldHandle: {
                !isShowingRecorder && selectedFilter != .recordings
            },
            onEscape: { isTextInputActive in
                if activeEditor != nil {
                    withAnimation(.easeOut(duration: 0.14)) {
                        activeEditor = nil
                    }
                    return true
                }
                guard !isTextInputActive else { return false }
                guard isSelecting || !selectedIDs.isEmpty else { return false }
                withAnimation(.easeOut(duration: 0.16)) {
                    clearSelectionState()
                }
                return true
            },
            onSelectAll: {
                guard activeEditor == nil else { return false }
                let targets = selectableDisplayedItems
                guard !targets.isEmpty else { return false }
                withAnimation(.easeOut(duration: 0.14)) {
                    selectedIDs = Set(targets.map(\.id))
                    selectionAnchorID = targets.first?.id
                    isSelecting = true
                }
                return true
            }
        )
    }

    private func handleItemPrimaryTap(
        _ item: EdgeScreenshotItem,
        modifiers: NSEvent.ModifierFlags,
        previewCollection: [EdgeScreenshotItem]
    ) {
        let flags = modifiers.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.shift) {
            let orderedIDs = selectableDisplayedItems.map(\.id)
            let rangeIDs = EdgeScreenshotSelectionHelper.rangeSelection(
                orderedIDs: orderedIDs,
                anchorID: selectionAnchorID,
                targetID: item.id
            )
            withAnimation(.easeOut(duration: 0.14)) {
                selectedIDs.formUnion(rangeIDs)
                if selectionAnchorID == nil {
                    selectionAnchorID = item.id
                }
                isSelecting = !selectedIDs.isEmpty
            }
            return
        }

        if flags.contains(.command) {
            withAnimation(.easeOut(duration: 0.14)) {
                toggleItemSelection(item)
                selectionAnchorID = item.id
                isSelecting = !selectedIDs.isEmpty
            }
            return
        }

        if isSelecting {
            withAnimation(.easeOut(duration: 0.14)) {
                toggleItemSelection(item)
                selectionAnchorID = item.id
                isSelecting = !selectedIDs.isEmpty
            }
        } else {
            EdgeQuickLookController.shared.preview(item: item, in: previewCollection)
        }
    }

    private func handleStackPrimaryTap(
        batchID: String,
        stackItems: [EdgeScreenshotItem],
        modifiers: NSEvent.ModifierFlags
    ) {
        let flags = modifiers.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.shift), let targetID = stackItems.first?.id {
            let orderedIDs = selectableDisplayedItems.map(\.id)
            let rangeIDs = EdgeScreenshotSelectionHelper.rangeSelection(
                orderedIDs: orderedIDs,
                anchorID: selectionAnchorID,
                targetID: targetID
            )
            withAnimation(.easeOut(duration: 0.14)) {
                selectedIDs.formUnion(rangeIDs)
                selectedIDs.formUnion(stackItems.map(\.id))
                if selectionAnchorID == nil {
                    selectionAnchorID = targetID
                }
                isSelecting = !selectedIDs.isEmpty
            }
            return
        }

        if flags.contains(.command) {
            withAnimation(.easeOut(duration: 0.14)) {
                toggleStackSelection(stackItems)
                selectionAnchorID = stackItems.first?.id
                isSelecting = !selectedIDs.isEmpty
            }
            return
        }

        if isSelecting {
            withAnimation(.easeOut(duration: 0.14)) {
                toggleStackSelection(stackItems)
                selectionAnchorID = stackItems.first?.id
                isSelecting = !selectedIDs.isEmpty
            }
        } else {
            withAnimation(.easeOut(duration: 0.18)) {
                expandedBatchID = batchID
            }
        }
    }

    private func toggleItemCheckbox(_ item: EdgeScreenshotItem) {
        withAnimation(.easeOut(duration: 0.14)) {
            toggleItemSelection(item)
            selectionAnchorID = item.id
            isSelecting = !selectedIDs.isEmpty
        }
    }

    private func toggleStackCheckbox(_ stackItems: [EdgeScreenshotItem]) {
        withAnimation(.easeOut(duration: 0.14)) {
            toggleStackSelection(stackItems)
            selectionAnchorID = stackItems.first?.id
            isSelecting = !selectedIDs.isEmpty
        }
    }

    private func resolveDragItems(for item: EdgeScreenshotItem) -> [EdgeScreenshotItem] {
        if selectedIDs.contains(item.id) {
            let selected = activeSelectedItems
            if !selected.isEmpty {
                return selected
            }
        }
        return [item]
    }

    private func resolveDragItems(
        forStack stackItems: [EdgeScreenshotItem],
        isStackSelected: Bool
    ) -> [EdgeScreenshotItem] {
        if isStackSelected {
            let selected = activeSelectedItems
            if selected.count >= stackItems.count {
                return selected
            }
        }
        return stackItems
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
        let stackItemIDs = store.items.filter { $0.batchID == batchID }.map(\.id)
        do {
            try store.deleteStack(batchID: batchID)
            for itemID in stackItemIDs {
                tagStore.removeAssociations(for: itemID)
                selectedIDs.remove(itemID)
            }
            if selectedIDs.isEmpty {
                isSelecting = false
                selectionAnchorID = nil
            }
            if expandedBatchID == batchID {
                expandedBatchID = nil
            }
            showFeedback("已移除分层图集", tone: "info")
        } catch {
            showFeedback(error.localizedDescription, tone: "error")
        }
    }

    private var tagRailEdgeTriggerPill: some View {
        VStack(spacing: 4) {
            Image(systemName: "tag.fill")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(tokens.accent)
            Text("标\n签")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(tokens.primaryText)
                .multilineTextAlignment(.center)
                .lineSpacing(1)
        }
        .frame(width: 22)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(
                            tokens.isDark
                                ? Color(red: 0.085, green: 0.095, blue: 0.125).opacity(0.76)
                                : Color.white.opacity(0.78)
                        )
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(tokens.accent.opacity(0.32), lineWidth: 0.85)
        )
        .shadow(color: Color.black.opacity(tokens.isDark ? 0.36 : 0.14), radius: 8, x: 2, y: 4)
        .onDrop(of: [.fileURL], isTargeted: $isTagRailExpanded) { _ in
            false
        }
        .help("拖到此处展开标签栏")
        .accessibilityIdentifier("edgedeck.screenshots.tagRailTrigger")
    }

    private func togglePinItem(_ item: EdgeScreenshotItem) {
        if item.isPinned {
            unpinItem(item)
        } else {
            pinItem(item)
        }
    }

    private func pinItem(_ item: EdgeScreenshotItem) {
        do {
            let existingTagIDs = tagStore.tagIDs(for: item.id)
            let existingNote = tagStore.note(for: item.id)
            let pinned = try store.pinScreenshot(item)
            migrateMetadataIfNeeded(from: item.id, to: pinned.id, tagIDs: existingTagIDs, note: existingNote)
            showFeedback("已收藏置顶：\(pinned.filename)", tone: "ok")
        } catch {
            showFeedback(error.localizedDescription, tone: "error")
        }
    }

    private func unpinItem(_ item: EdgeScreenshotItem) {
        do {
            let existingTagIDs = tagStore.tagIDs(for: item.id)
            let existingNote = tagStore.note(for: item.id)
            let restored = try store.unpinScreenshot(item)
            if let restored {
                migrateMetadataIfNeeded(from: item.id, to: restored.id, tagIDs: existingTagIDs, note: existingNote)
            } else {
                selectedIDs.remove(item.id)
            }
            showFeedback("已取消置顶：\(item.filename)", tone: "info")
        } catch {
            showFeedback(error.localizedDescription, tone: "error")
        }
    }

    private func reorderItem(source: EdgeScreenshotItem, target: EdgeScreenshotItem) {
        do {
            let existingTagIDs = tagStore.tagIDs(for: source.id)
            let existingNote = tagStore.note(for: source.id)
            let outcome = try withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                try store.moveItem(sourceID: source.id, toTargetID: target.id)
            }
            if let outcome {
                migrateMetadataIfNeeded(
                    from: source.id,
                    to: outcome.movedItem.id,
                    tagIDs: existingTagIDs,
                    note: existingNote
                )
                if outcome.pinStateChanged {
                    showFeedback(
                        outcome.movedItem.isPinned ? "已置顶并调整顺序" : "已取消置顶并调整顺序",
                        tone: outcome.movedItem.isPinned ? "ok" : "info"
                    )
                }
            }
        } catch {
            showFeedback(error.localizedDescription, tone: "error")
        }
    }

    private func moveItemByOffset(_ item: EdgeScreenshotItem, delta: Int) {
        let moved = withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
            store.moveItemByOffset(id: item.id, delta: delta)
        }
        if !moved {
            showFeedback(delta < 0 ? "已在当前分组最前" : "已在当前分组末尾", tone: "info")
        }
    }

    private func migrateMetadataIfNeeded(
        from oldID: String,
        to newID: String,
        tagIDs: Set<String>,
        note: String?
    ) {
        guard oldID != newID else { return }
        for tagID in tagIDs {
            tagStore.addTag(id: tagID, to: [newID])
        }
        if let note, !note.isEmpty {
            let existingTargetNote = tagStore.note(for: newID)
            if existingTargetNote == nil || existingTargetNote?.isEmpty == true {
                tagStore.setNote(note, for: newID)
            }
        }
        tagStore.removeAssociations(for: oldID)
        if selectedIDs.remove(oldID) != nil {
            selectedIDs.insert(newID)
        }
        if selectionAnchorID == oldID {
            selectionAnchorID = newID
        }
    }

    private func pinMultipleItems(_ items: [EdgeScreenshotItem]) {
        guard !items.isEmpty else { return }
        var pinnedCount = 0
        var alreadyPinnedCount = 0
        for item in items {
            if item.isPinned {
                alreadyPinnedCount += 1
                continue
            }
            do {
                let existingTagIDs = tagStore.tagIDs(for: item.id)
                let existingNote = tagStore.note(for: item.id)
                let pinned = try store.pinScreenshot(item)
                if pinned.id != item.id {
                    for tagID in existingTagIDs {
                        tagStore.addTag(id: tagID, to: [pinned.id])
                    }
                    if let existingNote {
                        tagStore.setNote(existingNote, for: pinned.id)
                    }
                }
                pinnedCount += 1
            } catch {
                showFeedback(error.localizedDescription, tone: "error")
                return
            }
        }
        if pinnedCount > 0 {
            showFeedback("已收藏固定 \(pinnedCount) 张图片", tone: "ok")
        } else if alreadyPinnedCount > 0 {
            showFeedback("这 \(alreadyPinnedCount) 张图片均已在收藏区", tone: "info")
        }
    }

    private func scrollToHighlightedScreenshotIfNeeded(
        proxy: ScrollViewProxy,
        targetID: String?
    ) {
        guard let targetID, !targetID.isEmpty else { return }
        expandedBatchID = nil
        selectTag()
        if selectedFilter == .recordings { browseMedia(.all) }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(60))
            withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                proxy.scrollTo(targetID, anchor: .top)
            }
        }
    }

    private func revealInFinder(_ item: EdgeScreenshotItem) {
        NSWorkspace.shared.activateFileViewerSelecting([item.url])
    }

    private func deleteItem(_ item: EdgeScreenshotItem) {
        do {
            try store.deleteScreenshot(item)
            tagStore.removeAssociations(for: item.id)
            selectedIDs.remove(item.id)
            if selectedIDs.isEmpty {
                isSelecting = false
                selectionAnchorID = nil
            }
            showFeedback("已移除截图：\(item.filename)", tone: "info")
        } catch {
            showFeedback(error.localizedDescription, tone: "error")
        }
    }

    // MARK: - Tagging, Manual Notes & Intent Rail Handlers

    private func toggleTagForItems(_ tag: EdgeScreenshotTag, paths: [String]) {
        guard !paths.isEmpty else { return }
        let added = tagStore.toggleTag(id: tag.id, for: paths)
        if added {
            showFeedback("已打标「\(tag.name)」· \(paths.count) 张", tone: "ok", showUndo: true)
        } else {
            showFeedback("已从 \(paths.count) 张移除标签「\(tag.name)」", tone: "info", showUndo: true)
        }
    }

    private func deleteTag(_ tag: EdgeScreenshotTag) {
        tagStore.deleteTag(id: tag.id)
        if selectedTagID == tag.id {
            selectedTagID = nil
        }
        showFeedback("已删除标签「\(tag.name)」（原图片已保留）", tone: "info", showUndo: true)
    }

    private func performUndoLastTagAction() {
        if let undone = tagStore.undoLastTagAction() {
            showFeedback("已撤销：\(undone)", tone: "info", showUndo: false)
        } else {
            feedbackShowUndo = false
        }
    }

    private func presentCreateTagEditor(targetPaths: [String], sourceDescription: String) {
        let usedHexes = Set(tagStore.tags.map { $0.colorHex.uppercased() })
        let nextColor = EdgeScreenshotTagStore.paletteHexes.first { !usedHexes.contains($0.uppercased()) }
            ?? EdgeScreenshotTagStore.paletteHexes[tagStore.tags.count % EdgeScreenshotTagStore.paletteHexes.count]
        editorDraftText = ""
        editorSelectedColorHex = nextColor
        activeEditor = .createTag(targetPaths: targetPaths, sourceDescription: sourceDescription)
        NSApplication.shared.activate(ignoringOtherApps: true)
        Task { @MainActor in
            isEditorFieldFocused = true
        }
    }

    private func presentRenameTagEditor(_ tag: EdgeScreenshotTag) {
        editorDraftText = tag.name
        editorSelectedColorHex = tag.colorHex
        activeEditor = .renameTag(tagID: tag.id, currentName: tag.name)
        NSApplication.shared.activate(ignoringOtherApps: true)
        Task { @MainActor in
            isEditorFieldFocused = true
        }
    }

    private func presentEditNoteEditor(for item: EdgeScreenshotItem) {
        let current = tagStore.note(for: item.id) ?? ""
        editorDraftText = current
        editorSelectedColorHex = nil
        activeEditor = .editNote(itemID: item.id, filename: item.filename, currentNote: current)
        NSApplication.shared.activate(ignoringOtherApps: true)
        Task { @MainActor in
            isEditorFieldFocused = true
        }
    }

    private func commitActiveEditor() {
        guard let editor = activeEditor else { return }
        switch editor {
        case let .createTag(targetPaths, _):
            let trimmed = editorDraftText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                showFeedback("请输入标签名称", tone: "warn")
                return
            }
            guard let tag = tagStore.createTag(name: trimmed, colorHex: editorSelectedColorHex) else {
                showFeedback("无法创建标签", tone: "error")
                return
            }
            if !targetPaths.isEmpty {
                let result = tagStore.addTag(id: tag.id, to: targetPaths)
                let total = result.added + result.existing
                showFeedback("已创建并打标「\(tag.name)」· \(total) 张", tone: "ok", showUndo: true)
            } else {
                showFeedback("已创建标签「\(tag.name)」", tone: "ok")
            }
            activeEditor = nil

        case let .renameTag(tagID, _):
            let trimmed = editorDraftText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                showFeedback("标签名称不能为空", tone: "warn")
                return
            }
            if tagStore.renameTag(id: tagID, to: trimmed) {
                showFeedback("已重命名标签为「\(trimmed)」", tone: "ok")
                activeEditor = nil
            } else {
                showFeedback("已存在同名标签「\(trimmed)」", tone: "warn")
            }

        case let .editNote(itemID, _, _):
            let trimmed = editorDraftText.trimmingCharacters(in: .whitespacesAndNewlines)
            tagStore.setNote(trimmed.isEmpty ? nil : trimmed, for: itemID)
            showFeedback(trimmed.isEmpty ? "已清除备注" : "已保存备注", tone: "ok")
            activeEditor = nil
        }
    }

    private func resolveOrStageItems(for urls: [URL]) -> [EdgeScreenshotItem] {
        let itemsByPath = Dictionary(uniqueKeysWithValues: store.items.map { ($0.id, $0) })
        var resolved: [EdgeScreenshotItem] = []
        var externalURLs: [URL] = []
        var seenPaths: Set<String> = []

        for url in urls {
            let normalized = url.standardizedFileURL.path
            guard seenPaths.insert(normalized).inserted else { continue }
            if let existing = itemsByPath[normalized] {
                resolved.append(existing)
            } else {
                externalURLs.append(url)
            }
        }

        if !externalURLs.isEmpty {
            do {
                let staged = try store.stageDroppedImageURLs(externalURLs, applyAutoCopy: false)
                resolved.append(contentsOf: staged)
            } catch {
                showFeedback(error.localizedDescription, tone: "error")
            }
        }
        return resolved
    }

    private func handleRailDropTag(_ tag: EdgeScreenshotTag, urls: [URL]) {
        let items = resolveOrStageItems(for: urls)
        guard !items.isEmpty else { return }
        let paths = items.map(\.id)
        let result = tagStore.addTag(id: tag.id, to: paths)
        if result.added > 0 {
            showFeedback("已打标「\(tag.name)」· \(paths.count) 张", tone: "ok", showUndo: true)
        } else {
            showFeedback("这 \(result.existing) 张图片已有标签「\(tag.name)」", tone: "info")
        }
        onDropCompleted?()
    }

    private func handleRailDropCreateNewTag(urls: [URL]) {
        let items = resolveOrStageItems(for: urls)
        guard !items.isEmpty else { return }
        let paths = items.map(\.id)
        presentCreateTagEditor(
            targetPaths: paths,
            sourceDescription: "将应用于已拖入的 \(paths.count) 张图片"
        )
        onDropCompleted?()
    }

    private func handleRailDropPin(urls: [URL]) {
        let items = resolveOrStageItems(for: urls)
        guard !items.isEmpty else { return }
        pinMultipleItems(items)
        onDropCompleted?()
    }

    private static let claudeBundleIdentifier = "com.anthropic.claudefordesktop"

    private var claudeDropTarget: EdgeAppDropTargetDescriptor? {
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.claudeBundleIdentifier) else {
            return nil
        }
        return EdgeAppDropTargetDescriptor(
            id: Self.claudeBundleIdentifier,
            appName: "Claude",
            appPath: appURL.path,
            bundleIdentifier: Self.claudeBundleIdentifier
        )
    }

    private func handleRailDropCopyImages(urls: [URL]) {
        let items = resolveOrStageItems(for: urls)
        guard !items.isEmpty else { return }
        copyMultipleImages(items, label: "已拖入 \(items.count) 张")
        onDropCompleted?()
    }

    private func handleRailDropSendToClaude(urls: [URL]) {
        guard let claude = claudeDropTarget else {
            showFeedback("找不到 Claude", tone: "warn")
            onDropCompleted?()
            return
        }
        let items = resolveOrStageItems(for: urls)
        let targetURLs = items.isEmpty ? urls : items.map(\.url)
        guard !targetURLs.isEmpty else {
            onDropCompleted?()
            return
        }
        let payload = EdgeAppDropPayload(fileURLs: targetURLs)
        Task { @MainActor in
            let outcome = await EdgeAppDropRelay.deliver(payload: payload, to: claude)
            switch outcome {
            case .delivered:
                showFeedback("已向 Claude 发出粘贴操作（\(targetURLs.count) 张），请在输入框确认附件", tone: "ok")
            case .copiedNeedsManualPaste:
                showFeedback("已复制 \(targetURLs.count) 张图片，请在 Claude 输入框按 ⌘V", tone: "info")
            case let .failed(message):
                showFeedback(message, tone: "warn")
            }
        }
        onDropCompleted?()
    }

    @ViewBuilder
    private func inlineEditorOverlay(_ editor: EdgeScreenshotInlineEditor) -> some View {
        ZStack {
            Color.black.opacity(tokens.isDark ? 0.36 : 0.18)
                .contentShape(Rectangle())
                .onTapGesture {
                    activeEditor = nil
                }

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: editor.symbolName)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(tokens.accent)
                    Text(editor.title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(tokens.primaryText)
                    Spacer()
                    Button {
                        activeEditor = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(tokens.tertiaryText)
                            .frame(width: 20, height: 20)
                    }
                    .buttonStyle(.plain)
                }

                if let subtitle = editor.subtitle {
                    Text(subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(tokens.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                TextField(editor.placeholder, text: $editorDraftText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11.5))
                    .foregroundStyle(tokens.primaryText)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6.5)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(tokens.subtleSurface)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(tokens.accent.opacity(0.55), lineWidth: 1.0)
                    )
                    .focused($isEditorFieldFocused)
                    .onSubmit {
                        commitActiveEditor()
                    }
                    .onExitCommand {
                        withAnimation(.easeOut(duration: 0.14)) {
                            activeEditor = nil
                        }
                    }
                    .accessibilityIdentifier("edgedeck.screenshots.inlineEditor.input")

                if case .createTag = editor {
                    HStack(spacing: 7) {
                        Text("色标")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(tokens.secondaryText)
                        ForEach(EdgeScreenshotTagStore.paletteHexes, id: \.self) { hex in
                            let swatchColor = EdgeChromePalette.color(hexString: hex, fallback: 0x5B7CFA)
                            let isChosen = editorSelectedColorHex?.caseInsensitiveCompare(hex) == .orderedSame
                            Button {
                                editorSelectedColorHex = hex
                            } label: {
                                Circle()
                                    .fill(swatchColor)
                                    .frame(width: 14, height: 14)
                                    .overlay(
                                        Circle()
                                            .strokeBorder(.white, lineWidth: isChosen ? 2 : 0)
                                    )
                                    .overlay(
                                        Circle()
                                            .strokeBorder(swatchColor.opacity(0.9), lineWidth: isChosen ? 1 : 0)
                                            .padding(-2)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                        Spacer(minLength: 0)
                    }
                }

                HStack(spacing: 6) {
                    if case let .editNote(itemID, _, currentNote) = editor, !currentNote.isEmpty {
                        Button("清除备注") {
                            tagStore.setNote(nil, for: itemID)
                            showFeedback("已清除备注", tone: "info")
                            activeEditor = nil
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(EdgeChromePalette.toneColor("error", for: effectiveColorScheme))
                    }

                    Spacer(minLength: 4)

                    Button("取消") {
                        activeEditor = nil
                    }
                    .buttonStyle(EdgeTextActionButtonStyle())

                    Button(editor.confirmLabel) {
                        commitActiveEditor()
                    }
                    .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                    .accessibilityIdentifier("edgedeck.screenshots.inlineEditor.confirm")
                }
            }
            .padding(12)
            .frame(maxWidth: 268)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(.ultraThinMaterial)
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [
                                    tokens.cardTop.opacity(tokens.isDark ? 0.90 : 0.94),
                                    tokens.cardBottom.opacity(tokens.isDark ? 0.94 : 0.96),
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                }
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(tokens.cardStrokeTop, lineWidth: 0.9)
                    .allowsHitTesting(false)
            )
            .shadow(color: Color.black.opacity(tokens.isDark ? 0.48 : 0.18), radius: 18, y: 6)
            .padding(.horizontal, 12)
        }
    }

    private func showFeedback(_ text: String, tone: String, showUndo: Bool = false) {
        feedbackText = text
        feedbackTone = tone
        feedbackShowUndo = showUndo
    }
}

// MARK: - Universal Staging Shelf Item Card (HTML / File / Image / Text Snippet + Native Outbound Drag)

private struct EdgeStagingItemCardView: View {
    let item: EdgeStagingItem
    @ObservedObject var stagingStore: EdgeStagingShelfStore
    let tokens: EdgeSkinTokens
    let dragAccentColor: NSColor
    let compact: Bool
    let isSelecting: Bool
    let isSelected: Bool
    let resolveDragItems: @MainActor () -> [EdgeStagingItem]
    let onTapPrimary: @MainActor (NSEvent.ModifierFlags) -> Void
    let onToggleCheckbox: @MainActor () -> Void
    let onPreview: @MainActor () -> Void
    let onPinToWorkbench: @MainActor () -> Void
    let onMoveToFiles: @MainActor () -> Void
    let onCopy: @MainActor () -> Void
    let onReveal: @MainActor () -> Void
    let onDelete: @MainActor () -> Void

    @State private var thumbnail: NSImage?
    @State private var isHovered: Bool = false

    private var isHighlighted: Bool {
        stagingStore.highlightedItemID == item.id
    }

    private var kindTint: Color {
        switch item.kind {
        case .html:
            return tokens.isDark
                ? Color(red: 0.44, green: 0.78, blue: 1.0)
                : Color(red: 0.12, green: 0.46, blue: 0.88)
        case .image:
            return tokens.accent
        case .file:
            return tokens.isDark
                ? Color(red: 0.38, green: 0.80, blue: 0.62)
                : Color(red: 0.10, green: 0.58, blue: 0.42)
        case .textSnippet:
            return tokens.isDark
                ? Color(red: 0.76, green: 0.62, blue: 1.0)
                : Color(red: 0.44, green: 0.28, blue: 0.86)
        }
    }

    var body: some View {
        let highlightColor = EdgeLiveRunningDot.emeraldColor(isDark: tokens.isDark)
        let showCheckbox = isHovered || isSelecting || isSelected

        Group {
            if compact {
                compactGridCard(showCheckbox: showCheckbox, highlightColor: highlightColor)
            } else {
                filmstripRowCard(showCheckbox: showCheckbox, highlightColor: highlightColor)
            }
        }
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
                            : (isHovered ? tokens.accent.opacity(0.40) : tokens.cardStrokeTop)),
                    lineWidth: (isSelected || isHighlighted) ? 1.8 : 0.75
                )
                .allowsHitTesting(false)
        )
        .onHover { isHovered = $0 }
        .contextMenu {
            Button(action: onPreview) {
                Label(item.kind == .html ? "安全预览 HTML" : "快速预览", systemImage: "eye")
            }
            .disabled(!item.isReady)

            Button(action: onPinToWorkbench) {
                Label("固定到工作台", systemImage: "pin")
            }
            .disabled(!item.isReady)

            Button(action: onMoveToFiles) {
                Label("移入文件", systemImage: "folder.badge.plus")
            }
            .disabled(!item.isReady)

            Divider()

            Button(action: onCopy) {
                Label(item.kind == .textSnippet ? "复制文本" : "复制文件", systemImage: "doc.on.doc")
            }
            .disabled(!item.isReady)

            Button(action: onReveal) {
                Label("在访达中显示", systemImage: "folder")
            }
            .disabled(!item.isReady)

            Divider()

            Button(role: .destructive, action: onDelete) {
                Label("删除", systemImage: "trash")
            }
        }
        .task(id: "\(item.id.uuidString)#\(item.isReady)") {
            guard item.isImage && item.isReady else {
                thumbnail = nil
                return
            }
            thumbnail = await stagingStore.thumbnail(for: item)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("edgedeck.staging.card.\(item.filename)")
    }

    private func compactGridCard(showCheckbox: Bool, highlightColor: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topLeading) {
                previewSurface
                    .frame(minWidth: 0, maxWidth: .infinity, minHeight: 74, maxHeight: 74)
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))

                if item.isReady {
                    EdgeUniversalDragSurface(
                        accentColor: dragAccentColor,
                        excludedTopLeftSize: showCheckbox ? CGSize(width: 28, height: 28) : .zero,
                        tooltipText: "拖拽直出「\(item.filename)」（按住 ⌥ 拖出富文本）· 点击预览",
                        resolvePayload: { optionPressed in
                            EdgeUniversalDragPayload.forStagingItems(
                                resolveDragItems(),
                                stagingStore: stagingStore,
                                previewThumbnail: thumbnail,
                                optionKeyPressed: optionPressed
                            )
                        },
                        onTap: onTapPrimary
                    )
                    .frame(minWidth: 0, maxWidth: .infinity, minHeight: 74, maxHeight: 74)
                }

                HStack(spacing: 4) {
                    if showCheckbox {
                        EdgeScreenshotHoverCheckbox(
                            isSelected: isSelected,
                            tokens: tokens,
                            action: onToggleCheckbox
                        )
                    }
                    Spacer(minLength: 0)
                    Text(item.kind.displayName)
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 2)
                        .background(Capsule(style: .continuous).fill(kindTint.opacity(0.88)))
                        .allowsHitTesting(false)
                }
                .padding(5)
            }

            VStack(alignment: .leading, spacing: 2.5) {
                Text(item.filename)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(tokens.primaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)

                if case let .failed(message) = item.state {
                    Text(message)
                        .font(.system(size: 9))
                        .foregroundStyle(EdgeChromePalette.toneColor("error", for: tokens))
                        .lineLimit(1)
                } else if item.isImporting {
                    Text("导入中…")
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(tokens.accent)
                } else {
                    HStack(spacing: 3) {
                        Text(EdgeScreenshotFormatters.fileSize(item.fileSizeBytes))
                            .font(.system(size: 9))
                            .monospacedDigit()
                            .foregroundStyle(tokens.tertiaryText)
                            .lineLimit(1)

                        Spacer(minLength: 2)

                        miniAction(symbol: "pin", help: "固定到工作台", active: item.isPinned, action: onPinToWorkbench)
                        miniAction(symbol: "folder.badge.plus", help: "移入文件", action: onMoveToFiles)
                        miniAction(symbol: "trash", help: "删除", destructive: true, action: onDelete)
                    }
                }
            }
            .padding(.horizontal, 2)
        }
        .frame(minWidth: 0, maxWidth: .infinity)
        .padding(7)
    }

    private func filmstripRowCard(showCheckbox: Bool, highlightColor: Color) -> some View {
        HStack(spacing: 9) {
            ZStack(alignment: .topLeading) {
                previewSurface
                    .frame(width: 58, height: 48)
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                if item.isReady {
                    EdgeUniversalDragSurface(
                        accentColor: dragAccentColor,
                        excludedTopLeftSize: showCheckbox ? CGSize(width: 24, height: 24) : .zero,
                        tooltipText: "拖拽直出「\(item.filename)」（按住 ⌥ 拖出富文本）· 点击预览",
                        resolvePayload: { optionPressed in
                            EdgeUniversalDragPayload.forStagingItems(
                                resolveDragItems(),
                                stagingStore: stagingStore,
                                previewThumbnail: thumbnail,
                                optionKeyPressed: optionPressed
                            )
                        },
                        onTap: onTapPrimary
                    )
                    .frame(width: 58, height: 48)
                }

                if showCheckbox {
                    EdgeScreenshotHoverCheckbox(
                        isSelected: isSelected,
                        tokens: tokens,
                        action: onToggleCheckbox
                    )
                    .padding(3)
                }
            }

            VStack(alignment: .leading, spacing: 2.5) {
                HStack(spacing: 4) {
                    Text(item.filename)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(tokens.primaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(item.kind.displayName)
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(kindTint)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule(style: .continuous).fill(kindTint.opacity(tokens.isDark ? 0.20 : 0.12)))
                }

                if let preview = item.textPreview, !preview.isEmpty, item.kind == .textSnippet {
                    Text(preview)
                        .font(.system(size: 9.5))
                        .foregroundStyle(tokens.secondaryText)
                        .lineLimit(1)
                } else {
                    Text(item.isImporting ? "导入中…" : EdgeScreenshotFormatters.fileSize(item.fileSizeBytes))
                        .font(.system(size: 9.5))
                        .monospacedDigit()
                        .foregroundStyle(tokens.tertiaryText)
                        .lineLimit(1)
                }

                HStack(spacing: 4) {
                    Spacer(minLength: 0)
                    miniAction(symbol: "eye", help: "快速预览", action: onPreview)
                    miniAction(symbol: "pin", help: "固定到工作台", active: item.isPinned, action: onPinToWorkbench)
                    miniAction(symbol: "folder.badge.plus", help: "移入文件", action: onMoveToFiles)
                    miniAction(symbol: "trash", help: "删除", destructive: true, action: onDelete)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(7.5)
    }

    @ViewBuilder
    private var previewSurface: some View {
        if item.isImporting {
            ZStack {
                tokens.subtleSurface
                ProgressView()
                    .controlSize(.small)
            }
        } else if item.isImage, let thumbnail {
            Image(nsImage: thumbnail)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fill)
        } else {
            ZStack {
                LinearGradient(
                    colors: [
                        kindTint.opacity(tokens.isDark ? 0.24 : 0.14),
                        kindTint.opacity(tokens.isDark ? 0.10 : 0.06),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                if item.kind == .textSnippet, let snippet = item.textPreview, !snippet.isEmpty {
                    Text(snippet)
                        .font(.system(size: 9))
                        .foregroundStyle(tokens.primaryText.opacity(0.85))
                        .lineLimit(3)
                        .padding(7)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                } else {
                    VStack(spacing: 3) {
                        Image(systemName: item.kind.symbolName)
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(kindTint)
                        if item.kind == .html {
                            Text("HTML")
                                .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(kindTint)
                        }
                    }
                }
            }
        }
    }

    private func miniAction(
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
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(tint)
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

private enum EdgeScreenshotInlineEditor: Equatable {
    case createTag(targetPaths: [String], sourceDescription: String)
    case renameTag(tagID: String, currentName: String)
    case editNote(itemID: String, filename: String, currentNote: String)

    var title: String {
        switch self {
        case .createTag: return "新建标签"
        case .renameTag: return "重命名标签"
        case .editNote: return "编辑备注"
        }
    }

    var symbolName: String {
        switch self {
        case .createTag: return "tag.fill"
        case .renameTag: return "pencil"
        case .editNote: return "note.text"
        }
    }

    var subtitle: String? {
        switch self {
        case let .createTag(_, sourceDescription): return sourceDescription
        case let .renameTag(_, currentName): return "原名称：\(currentName)"
        case let .editNote(_, filename, _): return filename
        }
    }

    var placeholder: String {
        switch self {
        case .createTag: return "输入标签名（如：微信素材）"
        case .renameTag: return "输入新标签名"
        case .editNote: return "输入备注（留空保存即清除）"
        }
    }

    var confirmLabel: String {
        switch self {
        case .createTag: return "创建并打标"
        case .renameTag: return "保存"
        case .editNote: return "保存"
        }
    }
}

// MARK: - Layered Stack Card (Grid & Filmstrip)

private struct EdgeScreenshotStackCard: View {
    let batchID: String
    let title: String
    let items: [EdgeScreenshotItem]
    @ObservedObject var store: EdgeScreenshotShelfStore
    @ObservedObject var tagStore: EdgeScreenshotTagStore
    let dragState: EdgeScreenshotInternalDragState
    let tokens: EdgeSkinTokens
    let dragAccentColor: NSColor
    let isSelecting: Bool
    let isSelected: Bool
    let batchTagTargetItems: [EdgeScreenshotItem]
    let onTap: @MainActor (NSEvent.ModifierFlags) -> Void
    let onToggleCheckbox: @MainActor () -> Void
    let resolveDragItems: @MainActor () -> [EdgeScreenshotItem]
    let onToggleTag: @MainActor (EdgeScreenshotTag, [String]) -> Void
    let onCreateNewTag: @MainActor ([String], String) -> Void
    let onCopyImages: @MainActor () -> Void
    let onCopyPaths: @MainActor () -> Void
    let onUngroup: @MainActor () -> Void
    let onDeleteStack: @MainActor () -> Void

    @State private var frontThumb: NSImage?
    @State private var secondThumb: NSImage?
    @State private var thirdThumb: NSImage?
    @State private var isHovered: Bool = false

    private var stackTags: [EdgeScreenshotTag] {
        var seen: Set<String> = []
        var result: [EdgeScreenshotTag] = []
        for item in items {
            for tag in tagStore.tags(for: item.id) where seen.insert(tag.id).inserted {
                result.append(tag)
            }
        }
        return result
    }

    var body: some View {
        let backBorder = tokens.isDark ? Color.white.opacity(0.18) : Color.white.opacity(0.92)
        let frontBorder = tokens.isDark ? Color.white.opacity(0.32) : Color.white
        let showCheckbox = isHovered || isSelecting || isSelected

        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topLeading) {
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

                EdgeScreenshotMultiDragSurface(
                    dragState: dragState,
                    thumbnail: frontThumb,
                    accentColor: dragAccentColor,
                    excludedTopLeftSize: showCheckbox ? CGSize(width: 28, height: 28) : .zero,
                    resolveDragItems: resolveDragItems,
                    onTap: onTap
                )
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: 86, maxHeight: 86)

                HStack(spacing: 3) {
                    if showCheckbox {
                        EdgeScreenshotHoverCheckbox(
                            isSelected: isSelected,
                            tokens: tokens,
                            action: onToggleCheckbox
                        )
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
                    .allowsHitTesting(false)
                }
                .padding(5)
            }
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 86, maxHeight: 86)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .clipped()

            VStack(alignment: .leading, spacing: 2.5) {
                Text("图集 · \(items.count) 张")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(tokens.primaryText)
                    .lineLimit(1)

                if !stackTags.isEmpty {
                    EdgeScreenshotCardTagPills(tags: stackTags, note: nil, tokens: tokens)
                }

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
        .contextMenu {
            let tagPaths = batchTagTargetItems.map(\.id)
            let tagMenuLabel = batchTagTargetItems.count > items.count
                ? "为已选 \(batchTagTargetItems.count) 张打标签"
                : "为本图集 \(items.count) 张打标签"
            Menu {
                ForEach(tagStore.tags) { tag in
                    let allTagged = !tagPaths.isEmpty && tagPaths.allSatisfy { tagStore.tagIDs(for: $0).contains(tag.id) }
                    Button {
                        onToggleTag(tag, tagPaths)
                    } label: {
                        if allTagged {
                            Label(tag.name, systemImage: "checkmark")
                        } else {
                            Label(tag.name, systemImage: "tag")
                        }
                    }
                }
                if !tagStore.tags.isEmpty {
                    Divider()
                }
                Button {
                    onCreateNewTag(tagPaths, "将应用于 \(tagPaths.count) 张图片")
                } label: {
                    Label("新建标签…", systemImage: "plus.circle")
                }
            } label: {
                Label(tagMenuLabel, systemImage: "tag")
            }

            Divider()

            Button { onTap([]) } label: { Label("展开查看全部（\(items.count) 张）", systemImage: "square.grid.2x2") }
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
    @ObservedObject var tagStore: EdgeScreenshotTagStore
    let dragState: EdgeScreenshotInternalDragState
    let tokens: EdgeSkinTokens
    let dragAccentColor: NSColor
    let isSelecting: Bool
    let isSelected: Bool
    let batchTagTargetItems: [EdgeScreenshotItem]
    let onTap: @MainActor (NSEvent.ModifierFlags) -> Void
    let onToggleCheckbox: @MainActor () -> Void
    let resolveDragItems: @MainActor () -> [EdgeScreenshotItem]
    let onToggleTag: @MainActor (EdgeScreenshotTag, [String]) -> Void
    let onCreateNewTag: @MainActor ([String], String) -> Void
    let onCopyImages: @MainActor () -> Void
    let onCopyPaths: @MainActor () -> Void
    let onUngroup: @MainActor () -> Void
    let onDeleteStack: @MainActor () -> Void

    @State private var frontThumb: NSImage?
    @State private var secondThumb: NSImage?
    @State private var isHovered: Bool = false

    private var stackTags: [EdgeScreenshotTag] {
        var seen: Set<String> = []
        var result: [EdgeScreenshotTag] = []
        for item in items {
            for tag in tagStore.tags(for: item.id) where seen.insert(tag.id).inserted {
                result.append(tag)
            }
        }
        return result
    }

    var body: some View {
        let backBorder = tokens.isDark ? Color.white.opacity(0.18) : Color.white.opacity(0.92)
        let frontBorder = tokens.isDark ? Color.white.opacity(0.32) : Color.white
        let showCheckbox = isHovered || isSelecting || isSelected

        HStack(spacing: 10) {
            ZStack(alignment: .topLeading) {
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

                EdgeScreenshotMultiDragSurface(
                    dragState: dragState,
                    thumbnail: frontThumb,
                    accentColor: dragAccentColor,
                    excludedTopLeftSize: showCheckbox ? CGSize(width: 26, height: 26) : .zero,
                    resolveDragItems: resolveDragItems,
                    onTap: onTap
                )
                .frame(width: 82, height: 56)

                HStack(spacing: 2) {
                    if showCheckbox {
                        EdgeScreenshotHoverCheckbox(
                            isSelected: isSelected,
                            tokens: tokens,
                            action: onToggleCheckbox
                        )
                    }
                    Spacer(minLength: 0)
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
                    .allowsHitTesting(false)
                }
                .padding(4)
            }
            .frame(width: 82, height: 56)
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .clipped()

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(tokens.primaryText)
                    .lineLimit(1)

                if !stackTags.isEmpty {
                    EdgeScreenshotCardTagPills(tags: stackTags, note: nil, tokens: tokens)
                } else {
                    Text("点击展开全部 \(items.count) 张图片")
                        .font(.system(size: 10))
                        .foregroundStyle(tokens.secondaryText)
                        .lineLimit(1)
                }

                HStack(spacing: 5) {
                    Text("分层图集")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(tokens.accent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule(style: .continuous).fill(tokens.accent.opacity(tokens.isDark ? 0.18 : 0.12)))

                    Spacer(minLength: 2)

                    Button { onTap([]) } label: {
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
            let tagPaths = batchTagTargetItems.map(\.id)
            let tagMenuLabel = batchTagTargetItems.count > items.count
                ? "为已选 \(batchTagTargetItems.count) 张打标签"
                : "为本图集 \(items.count) 张打标签"
            Menu {
                ForEach(tagStore.tags) { tag in
                    let allTagged = !tagPaths.isEmpty && tagPaths.allSatisfy { tagStore.tagIDs(for: $0).contains(tag.id) }
                    Button {
                        onToggleTag(tag, tagPaths)
                    } label: {
                        if allTagged {
                            Label(tag.name, systemImage: "checkmark")
                        } else {
                            Label(tag.name, systemImage: "tag")
                        }
                    }
                }
                if !tagStore.tags.isEmpty {
                    Divider()
                }
                Button {
                    onCreateNewTag(tagPaths, "将应用于 \(tagPaths.count) 张图片")
                } label: {
                    Label("新建标签…", systemImage: "plus.circle")
                }
            } label: {
                Label(tagMenuLabel, systemImage: "tag")
            }

            Divider()

            Button { onTap([]) } label: { Label("展开查看全部（\(items.count) 张）", systemImage: "square.grid.2x2") }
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

// MARK: - Grid Thumbnail Tile (Native Multi-Drag + Hover Checkbox + Tag Pills)

private struct EdgeScreenshotGridTile: View {
    let item: EdgeScreenshotItem
    @ObservedObject var store: EdgeScreenshotShelfStore
    @ObservedObject var tagStore: EdgeScreenshotTagStore
    @ObservedObject var dragState: EdgeScreenshotInternalDragState
    let tokens: EdgeSkinTokens
    let dragAccentColor: NSColor
    let isSelecting: Bool
    let isSelected: Bool
    let batchSelectedItems: [EdgeScreenshotItem]
    let onTapPrimary: @MainActor (NSEvent.ModifierFlags) -> Void
    let onToggleCheckbox: @MainActor () -> Void
    let resolveDragItems: @MainActor () -> [EdgeScreenshotItem]
    let onQuickLook: @MainActor () -> Void
    let onCopyImage: @MainActor () -> Void
    let onCopyPath: @MainActor () -> Void
    let onPin: @MainActor () -> Void
    let onMoveUp: @MainActor () -> Void
    let onMoveDown: @MainActor () -> Void
    let onReorder: @MainActor (EdgeScreenshotItem, EdgeScreenshotItem) -> Void
    let onReveal: @MainActor () -> Void
    let onDelete: @MainActor () -> Void
    let onEditNote: @MainActor () -> Void
    let onToggleTag: @MainActor (EdgeScreenshotTag, [String]) -> Void
    let onCreateNewTag: @MainActor ([String], String) -> Void
    let onBatchCopyImages: @MainActor () -> Void
    let onBatchCopyPaths: @MainActor () -> Void
    let onBatchPin: @MainActor () -> Void
    let onClearSelection: @MainActor () -> Void

    @State private var thumbnail: NSImage?
    @State private var isHovered: Bool = false

    private var isHighlighted: Bool {
        store.highlightedScreenshotID == item.id
    }

    private var isBeingDragged: Bool {
        dragState.isDraggingItem(id: item.id)
    }

    private var isDropReorderTarget: Bool {
        dragState.isDragging
            && dragState.hoveredReorderTargetID == item.id
            && !isBeingDragged
    }

    var body: some View {
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let highlightColor = EdgeLiveRunningDot.emeraldColor(isDark: tokens.isDark)
        let showCheckbox = isHovered || isSelecting || isSelected
        let itemTags = tagStore.tags(for: item.id)
        let itemNote = tagStore.note(for: item.id)

        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topLeading) {
                Color.clear
                    .frame(minWidth: 0, maxWidth: .infinity, minHeight: 86, maxHeight: 86)
                    .overlay {
                        thumbnailSurface
                    }
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                HStack(spacing: 4) {
                    if showCheckbox {
                        EdgeScreenshotHoverCheckbox(
                            isSelected: isSelected,
                            tokens: tokens,
                            action: onToggleCheckbox
                        )
                    } else if item.isPinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 3)
                            .background(Capsule(style: .continuous).fill(tokens.accent))
                            .allowsHitTesting(false)
                    }

                    Spacer(minLength: 0)

                    Text("\(item.pixelWidth)×\(item.pixelHeight)")
                        .font(.system(size: 8.5, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.92))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Capsule(style: .continuous).fill(Color.black.opacity(0.56)))
                        .allowsHitTesting(false)
                }
                .padding(5)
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

            VStack(alignment: .leading, spacing: 2.5) {
                Text(item.filename)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(tokens.primaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)

                if !itemTags.isEmpty || (itemNote?.isEmpty == false) {
                    EdgeScreenshotCardTagPills(tags: itemTags, note: itemNote, tokens: tokens)
                }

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
                        help: item.isPinned ? "取消置顶收藏" : "置顶收藏",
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
                .overlay(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(tokens.accent.opacity(isDropReorderTarget ? (tokens.isDark ? 0.16 : 0.10) : 0))
                )
        )
        .overlay {
            EdgeScreenshotMultiDragSurface(
                dragState: dragState,
                thumbnail: thumbnail,
                accentColor: dragAccentColor,
                excludedTopLeftSize: showCheckbox ? CGSize(width: 34, height: 34) : .zero,
                excludedBottomHeight: 28,
                fallbackThumbnailProvider: { store.loadThumbnail(for: item) },
                resolveDragItems: resolveDragItems,
                onTap: onTapPrimary
            )
        }
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(
                    isDropReorderTarget
                        ? tokens.accent
                        : (isSelected
                            ? tokens.accent
                            : (isHighlighted
                                ? highlightColor
                                : (isHovered ? tokens.accent.opacity(0.38) : tokens.cardStrokeTop))),
                    lineWidth: (isDropReorderTarget || isHighlighted || isSelected) ? 2.0 : 0.75
                )
                .allowsHitTesting(false)
        )
        .overlay(alignment: .top) {
            if isDropReorderTarget {
                let draggedIsPinned = dragState.draggedItems.first?.isPinned == true
                let labelText: String = {
                    if draggedIsPinned != item.isPinned {
                        return item.isPinned ? "置顶并交换" : "移出置顶并交换"
                    }
                    return "松手交换"
                }()
                Text(labelText)
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(Capsule(style: .continuous).fill(tokens.accent))
                    .padding(.top, 5)
                    .allowsHitTesting(false)
            }
        }
        .shadow(
            color: isDropReorderTarget
                ? tokens.accent.opacity(0.36)
                : (isHighlighted ? highlightColor.opacity(tokens.isDark ? 0.42 : 0.28) : .clear),
            radius: (isDropReorderTarget || isHighlighted) ? 8 : 0,
            y: 0
        )
        .opacity(isBeingDragged ? 0.42 : 1.0)
        .scaleEffect(isBeingDragged && !reduceMotion ? 0.96 : (isHighlighted && !reduceMotion ? 1.03 : 1.0))
        .animation(
            reduceMotion
                ? .easeOut(duration: 0.14)
                : .spring(response: 0.26, dampingFraction: 0.80),
            value: isDropReorderTarget
        )
        .animation(
            reduceMotion
                ? .easeOut(duration: 0.14)
                : .spring(response: 0.26, dampingFraction: 0.80),
            value: isBeingDragged
        )
        .animation(
            reduceMotion
                ? .easeOut(duration: 0.14)
                : .spring(response: 0.32, dampingFraction: 0.72),
            value: isHighlighted
        )
        .onHover { isHovered = $0 }
        .onDrop(
            of: [.fileURL],
            delegate: EdgeScreenshotReorderDropDelegate(
                targetItem: item,
                dragState: dragState,
                onReorder: onReorder
            )
        )
        .contextMenu {
            itemContextMenuContent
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
    private var itemContextMenuContent: some View {
        if isSelected && batchSelectedItems.count > 1 {
            let batchCount = batchSelectedItems.count
            let batchPaths = batchSelectedItems.map(\.id)
            Menu {
                ForEach(tagStore.tags) { tag in
                    let allTagged = batchPaths.allSatisfy { tagStore.tagIDs(for: $0).contains(tag.id) }
                    Button {
                        onToggleTag(tag, batchPaths)
                    } label: {
                        if allTagged {
                            Label(tag.name, systemImage: "checkmark")
                        } else {
                            Label(tag.name, systemImage: "tag")
                        }
                    }
                }
                if !tagStore.tags.isEmpty {
                    Divider()
                }
                Button {
                    onCreateNewTag(batchPaths, "将应用于已选 \(batchCount) 张图片")
                } label: {
                    Label("新建标签…", systemImage: "plus.circle")
                }
            } label: {
                Label("为已选 \(batchCount) 张打标签", systemImage: "tag")
            }

            Button(action: onBatchCopyImages) {
                Label("复制已选 \(batchCount) 张图片", systemImage: "photo.on.rectangle")
            }
            Button(action: onBatchCopyPaths) {
                Label("复制已选 \(batchCount) 条路径", systemImage: "link")
            }
            Button(action: onBatchPin) {
                Label("收藏固定已选 \(batchCount) 张", systemImage: "pin")
            }
            Divider()
            Button(action: onClearSelection) {
                Label("取消选择", systemImage: "xmark.circle")
            }
        } else {
            let itemTagIDs = tagStore.tagIDs(for: item.id)
            Menu {
                ForEach(tagStore.tags) { tag in
                    Button {
                        onToggleTag(tag, [item.id])
                    } label: {
                        if itemTagIDs.contains(tag.id) {
                            Label(tag.name, systemImage: "checkmark")
                        } else {
                            Label(tag.name, systemImage: "tag")
                        }
                    }
                }
                if !tagStore.tags.isEmpty {
                    Divider()
                }
                Button {
                    onCreateNewTag([item.id], "将应用于「\(item.filename)」")
                } label: {
                    Label("新建标签…", systemImage: "plus.circle")
                }
            } label: {
                Label("打标签", systemImage: "tag")
            }

            Button(action: onEditNote) {
                Label("编辑备注…", systemImage: "note.text")
            }

            EdgeScreenshotPostActionMenu(item: item)

            Divider()

            Button(action: onCopyImage) { Label("复制图片到剪贴板", systemImage: "photo.on.rectangle") }
            Button(action: onCopyPath) { Label("复制文件路径", systemImage: "link") }
            Button(action: onQuickLook) { Label("快速预览", systemImage: "eye") }
            Button(action: onPin) {
                Label(item.isPinned ? "取消置顶收藏" : "置顶收藏", systemImage: item.isPinned ? "pin.slash" : "pin")
            }
            Divider()
            Button(action: onMoveUp) { Label("上移一位", systemImage: "arrow.up") }
            Button(action: onMoveDown) { Label("下移一位", systemImage: "arrow.down") }
            Divider()
            Button(action: onReveal) { Label("在访达中显示", systemImage: "folder") }
            Divider()
            Button(role: .destructive, action: onDelete) {
                Label(item.source == .staging || item.source == .pinned || item.source == .imported ? "删除" : "移至废纸篓", systemImage: "trash")
            }
        }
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
    @ObservedObject var tagStore: EdgeScreenshotTagStore
    @ObservedObject var dragState: EdgeScreenshotInternalDragState
    let tokens: EdgeSkinTokens
    let dragAccentColor: NSColor
    let isSelecting: Bool
    let isSelected: Bool
    let batchSelectedItems: [EdgeScreenshotItem]
    let onTapPrimary: @MainActor (NSEvent.ModifierFlags) -> Void
    let onToggleCheckbox: @MainActor () -> Void
    let resolveDragItems: @MainActor () -> [EdgeScreenshotItem]
    let onQuickLook: @MainActor () -> Void
    let onCopyImage: @MainActor () -> Void
    let onCopyPath: @MainActor () -> Void
    let onPin: @MainActor () -> Void
    let onMoveUp: @MainActor () -> Void
    let onMoveDown: @MainActor () -> Void
    let onReorder: @MainActor (EdgeScreenshotItem, EdgeScreenshotItem) -> Void
    let onReveal: @MainActor () -> Void
    let onDelete: @MainActor () -> Void
    let onEditNote: @MainActor () -> Void
    let onToggleTag: @MainActor (EdgeScreenshotTag, [String]) -> Void
    let onCreateNewTag: @MainActor ([String], String) -> Void
    let onBatchCopyImages: @MainActor () -> Void
    let onBatchCopyPaths: @MainActor () -> Void
    let onBatchPin: @MainActor () -> Void
    let onClearSelection: @MainActor () -> Void

    @State private var thumbnail: NSImage?
    @State private var isHovered: Bool = false

    private var isHighlighted: Bool {
        store.highlightedScreenshotID == item.id
    }

    private var isBeingDragged: Bool {
        dragState.isDraggingItem(id: item.id)
    }

    private var isDropReorderTarget: Bool {
        dragState.isDragging
            && dragState.hoveredReorderTargetID == item.id
            && !isBeingDragged
    }

    var body: some View {
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let highlightColor = EdgeLiveRunningDot.emeraldColor(isDark: tokens.isDark)
        let showCheckbox = isHovered || isSelecting || isSelected
        let itemTags = tagStore.tags(for: item.id)
        let itemNote = tagStore.note(for: item.id)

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

                if showCheckbox {
                    EdgeScreenshotHoverCheckbox(
                        isSelected: isSelected,
                        tokens: tokens,
                        action: onToggleCheckbox
                    )
                    .padding(4)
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

                if !itemTags.isEmpty || (itemNote?.isEmpty == false) {
                    EdgeScreenshotCardTagPills(tags: itemTags, note: itemNote, tokens: tokens)
                }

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
                        help: item.isPinned ? "取消置顶收藏" : "置顶收藏",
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
                .overlay(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(tokens.accent.opacity(isDropReorderTarget ? (tokens.isDark ? 0.16 : 0.10) : 0))
                )
        )
        .overlay {
            EdgeScreenshotMultiDragSurface(
                dragState: dragState,
                thumbnail: thumbnail,
                accentColor: dragAccentColor,
                excludedTopLeftSize: showCheckbox ? CGSize(width: 34, height: 34) : .zero,
                excludedBottomHeight: 28,
                fallbackThumbnailProvider: { store.loadThumbnail(for: item) },
                resolveDragItems: resolveDragItems,
                onTap: onTapPrimary
            )
        }
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(
                    isDropReorderTarget
                        ? tokens.accent
                        : (isSelected
                            ? tokens.accent
                            : (isHighlighted
                                ? highlightColor
                                : (isHovered ? tokens.accent.opacity(0.38) : tokens.cardStrokeTop))),
                    lineWidth: (isDropReorderTarget || isHighlighted || isSelected) ? 2.0 : 0.75
                )
                .allowsHitTesting(false)
        )
        .overlay(alignment: .topTrailing) {
            if isDropReorderTarget {
                let draggedIsPinned = dragState.draggedItems.first?.isPinned == true
                let labelText: String = {
                    if draggedIsPinned != item.isPinned {
                        return item.isPinned ? "置顶并交换" : "移出置顶并交换"
                    }
                    return "松手交换"
                }()
                Text(labelText)
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(Capsule(style: .continuous).fill(tokens.accent))
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
        .shadow(
            color: isDropReorderTarget
                ? tokens.accent.opacity(0.36)
                : (isHighlighted ? highlightColor.opacity(tokens.isDark ? 0.42 : 0.28) : .clear),
            radius: (isDropReorderTarget || isHighlighted) ? 8 : 0,
            y: 0
        )
        .opacity(isBeingDragged ? 0.42 : 1.0)
        .scaleEffect(isBeingDragged && !reduceMotion ? 0.96 : (isHighlighted && !reduceMotion ? 1.03 : 1.0))
        .animation(
            reduceMotion
                ? .easeOut(duration: 0.14)
                : .spring(response: 0.26, dampingFraction: 0.80),
            value: isDropReorderTarget
        )
        .animation(
            reduceMotion
                ? .easeOut(duration: 0.14)
                : .spring(response: 0.26, dampingFraction: 0.80),
            value: isBeingDragged
        )
        .animation(
            reduceMotion
                ? .easeOut(duration: 0.14)
                : .spring(response: 0.32, dampingFraction: 0.72),
            value: isHighlighted
        )
        .onHover { isHovered = $0 }
        .onDrop(
            of: [.fileURL],
            delegate: EdgeScreenshotReorderDropDelegate(
                targetItem: item,
                dragState: dragState,
                onReorder: onReorder
            )
        )
        .contextMenu {
            itemContextMenuContent
        }
        .task(id: item.id) {
            thumbnail = await store.thumbnail(
                for: item,
                maxPixelSize: EdgeScreenshotShelfStore.defaultThumbnailMaxPixelSize
            )
        }
    }

    @ViewBuilder
    private var itemContextMenuContent: some View {
        if isSelected && batchSelectedItems.count > 1 {
            let batchCount = batchSelectedItems.count
            let batchPaths = batchSelectedItems.map(\.id)
            Menu {
                ForEach(tagStore.tags) { tag in
                    let allTagged = batchPaths.allSatisfy { tagStore.tagIDs(for: $0).contains(tag.id) }
                    Button {
                        onToggleTag(tag, batchPaths)
                    } label: {
                        if allTagged {
                            Label(tag.name, systemImage: "checkmark")
                        } else {
                            Label(tag.name, systemImage: "tag")
                        }
                    }
                }
                if !tagStore.tags.isEmpty {
                    Divider()
                }
                Button {
                    onCreateNewTag(batchPaths, "将应用于已选 \(batchCount) 张图片")
                } label: {
                    Label("新建标签…", systemImage: "plus.circle")
                }
            } label: {
                Label("为已选 \(batchCount) 张打标签", systemImage: "tag")
            }

            Button(action: onBatchCopyImages) {
                Label("复制已选 \(batchCount) 张图片", systemImage: "photo.on.rectangle")
            }
            Button(action: onBatchCopyPaths) {
                Label("复制已选 \(batchCount) 条路径", systemImage: "link")
            }
            Button(action: onBatchPin) {
                Label("收藏固定已选 \(batchCount) 张", systemImage: "pin")
            }
            Divider()
            Button(action: onClearSelection) {
                Label("取消选择", systemImage: "xmark.circle")
            }
        } else {
            let itemTagIDs = tagStore.tagIDs(for: item.id)
            Menu {
                ForEach(tagStore.tags) { tag in
                    Button {
                        onToggleTag(tag, [item.id])
                    } label: {
                        if itemTagIDs.contains(tag.id) {
                            Label(tag.name, systemImage: "checkmark")
                        } else {
                            Label(tag.name, systemImage: "tag")
                        }
                    }
                }
                if !tagStore.tags.isEmpty {
                    Divider()
                }
                Button {
                    onCreateNewTag([item.id], "将应用于「\(item.filename)」")
                } label: {
                    Label("新建标签…", systemImage: "plus.circle")
                }
            } label: {
                Label("打标签", systemImage: "tag")
            }

            Button(action: onEditNote) {
                Label("编辑备注…", systemImage: "note.text")
            }

            EdgeScreenshotPostActionMenu(item: item)

            Divider()

            Button(action: onCopyImage) { Label("复制图片到剪贴板", systemImage: "photo.on.rectangle") }
            Button(action: onCopyPath) { Label("复制文件路径", systemImage: "link") }
            Button(action: onQuickLook) { Label("快速预览", systemImage: "eye") }
            Button(action: onPin) {
                Label(item.isPinned ? "取消置顶收藏" : "置顶收藏", systemImage: item.isPinned ? "pin.slash" : "pin")
            }
            Divider()
            Button(action: onMoveUp) { Label("上移一位", systemImage: "arrow.up") }
            Button(action: onMoveDown) { Label("下移一位", systemImage: "arrow.down") }
            Divider()
            Button(action: onReveal) { Label("在访达中显示", systemImage: "folder") }
            Divider()
            Button(role: .destructive, action: onDelete) {
                Label(item.source == .staging || item.source == .pinned || item.source == .imported ? "删除" : "移至废纸篓", systemImage: "trash")
            }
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

// MARK: - Shared Card Selection Checkbox & Tag Pills

private struct EdgeScreenshotHoverCheckbox: View {
    let isSelected: Bool
    let tokens: EdgeSkinTokens
    let action: @MainActor () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(Color.black.opacity(isSelected ? 0.62 : 0.48))
                    .frame(width: 18, height: 18)

                if isSelected {
                    Circle()
                        .fill(.white)
                        .frame(width: 11, height: 11)
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(tokens.accent)
                } else {
                    Image(systemName: "circle")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.92))
                }
            }
            .frame(width: 18, height: 18)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(isSelected ? "取消选中" : "勾选加入多选")
        .accessibilityIdentifier("edgedeck.screenshots.card.checkbox")
    }
}

private struct EdgeScreenshotCardTagPills: View {
    let tags: [EdgeScreenshotTag]
    let note: String?
    let tokens: EdgeSkinTokens

    var body: some View {
        let visibleTags = Array(tags.prefix(2))
        let overflowCount = max(0, tags.count - visibleTags.count)

        HStack(spacing: 3.5) {
            ForEach(visibleTags) { tag in
                let dotColor = EdgeChromePalette.color(hexString: tag.colorHex, fallback: 0x5B7CFA)
                HStack(spacing: 3) {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 5, height: 5)
                    Text(tag.name)
                        .font(.system(size: 8.5, weight: .medium))
                        .foregroundStyle(tokens.primaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .padding(.horizontal, 5)
                .padding(.vertical, 1.5)
                .background(
                    Capsule(style: .continuous)
                        .fill(dotColor.opacity(tokens.isDark ? 0.20 : 0.13))
                )
            }

            if overflowCount > 0 {
                Text("+\(overflowCount)")
                    .font(.system(size: 8.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(tokens.secondaryText)
                    .padding(.horizontal, 4.5)
                    .padding(.vertical, 1.5)
                    .background(
                        Capsule(style: .continuous)
                            .fill(tokens.subtleSurface)
                    )
            }

            if let note, !note.isEmpty {
                Image(systemName: "note.text")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(tokens.secondaryText)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1.5)
                    .background(
                        Capsule(style: .continuous)
                            .fill(tokens.subtleSurface)
                    )
                    .help("备注：\(note)")
            }

            Spacer(minLength: 0)
        }
    }
}

private struct EdgeScreenshotPostActionMenu: View {
    let item: EdgeScreenshotItem
    @ObservedObject private var actionStore = EdgePostCaptureActionStore.shared

    var body: some View {
        Menu {
            ForEach(actionStore.actions(for: .screenshot)) { action in
                Button {
                    let request = EdgePostCaptureRequest.screenshot(item: item)
                    Task { @MainActor in
                        _ = await EdgePostCaptureActionCoordinator.shared.execute(
                            action: action,
                            request: request
                        )
                    }
                } label: {
                    Label(action.title, systemImage: action.symbolName)
                }
            }
        } label: {
            Label("交给 AI / 后续动作", systemImage: "bolt.circle")
        }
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
