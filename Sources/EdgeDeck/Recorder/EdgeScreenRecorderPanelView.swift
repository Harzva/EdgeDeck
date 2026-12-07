import AppKit
import EdgeDeckCore
import SwiftUI

// MARK: - Left Dock Embedded Window / App Recorder Panel

internal struct EdgeScreenRecorderPanelView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    @ObservedObject var preferences: EdgeDeckPreferences
    @ObservedObject var recordingStore: EdgeScreenRecordingStore
    @ObservedObject var recorder: EdgeScreenRecorderEngine
    @ObservedObject private var permissionManager = EdgePermissionManager.shared
    let onLaunchWindowPicker: @MainActor () -> Void
    let onStatusFeedback: @MainActor (String, String) -> Void

    @State private var customSecondsDraft: String = ""
    @State private var exportingItemIDs: Set<UUID> = []

    private var tokens: EdgeSkinTokens {
        EdgeChromePalette.tokens(for: appearanceMode, activeSkin: activeSkin, colorScheme: colorScheme)
    }

    private var hasPermission: Bool {
        permissionManager.isScreenRecordingGranted
    }

    private var isRecordingActive: Bool {
        if case .recording = recorder.state { return true }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !hasPermission {
                permissionBanner
                    .background(EdgeScreenPermissionWatcher {
                        permissionManager.refreshStatuses(preferences: preferences)
                    })
            }

            if let err = recorder.lastError, !err.isEmpty {
                inlineNoticeStrip(text: err, tone: "error") {
                    recorder.clearError()
                }
            }

            topRecorderControls
            durationAndOptionsCard
            runningWindowsSection
            recordedClipsSection
        }
        .onAppear {
            recordingStore.refresh()
            syncCustomDraftFromPreferences()
            permissionManager.refreshStatuses(preferences: preferences)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            permissionManager.refreshStatuses(preferences: preferences)
        }
        .task(id: hasPermission) {
            _ = await recorder.refreshRecordableWindows()
        }
        .onChange(of: preferences.recordingMaxDurationSeconds) { _ in
            syncCustomDraftFromPreferences()
        }
    }

    // MARK: - Permission Banner

    private var permissionBanner: some View {
        let warn = EdgeChromePalette.toneColor("warn", for: tokens)
        return HStack(spacing: 8) {
            Image(systemName: "video.slash.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(warn)

            VStack(alignment: .leading, spacing: 2) {
                Text("需要「录屏与系统录音」权限")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(tokens.primaryText)
                Text("开启 EdgeDeck 后会自动检测；系统提示时请重新打开。")
                    .font(.system(size: 10))
                    .foregroundStyle(tokens.secondaryText)
                Button("已开启仍无效？修复旧授权…") {
                    Task { await EdgeScreenRecordingGrantRepair.confirmAndRepair(preferences: preferences) }
                }
                .buttonStyle(.link)
                .font(.system(size: 10))
                .accessibilityIdentifier("edgedeck.recorder.repairGrant")
            }

            Spacer(minLength: 4)

            Button("一键授权") {
                permissionManager.authorizeScreenRecording(preferences: preferences)
            }
            .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
            .accessibilityIdentifier("edgedeck.recorder.authorize")
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(warn.opacity(tokens.isDark ? 0.14 : 0.09))
        )
    }

    private func inlineNoticeStrip(text: String, tone: String, onDismiss: @escaping @MainActor () -> Void) -> some View {
        let color = EdgeChromePalette.toneColor(tone, for: tokens)
        return HStack(spacing: 7) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(text)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(tokens.primaryText)
                .lineLimit(2)
            Spacer(minLength: 4)
            Button {
                onDismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(tokens.secondaryText)
                    .frame(width: 18, height: 18)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(color.opacity(tokens.isDark ? 0.14 : 0.10))
        )
    }

    // MARK: - Top Controls

    private var topRecorderControls: some View {
        HStack(spacing: 6) {
            Button {
                if isRecordingActive {
                    Task { @MainActor in
                        await recorder.stopRecording(cancelled: false)
                    }
                } else {
                    onLaunchWindowPicker()
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: isRecordingActive ? "stop.circle.fill" : "record.circle.fill")
                        .font(.system(size: 11.5, weight: .semibold))
                    Text(isRecordingActive ? "停止录制 (\(formatTime(recorder.elapsedSeconds)))" : "点选窗口录屏")
                        .font(.system(size: 11.5, weight: .semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(
                    Capsule(style: .continuous)
                        .fill(isRecordingActive ? Color(red: 0.90, green: 0.24, blue: 0.24) : tokens.accent)
                )
            }
            .buttonStyle(.plain)
            .help("暗化屏幕并用鼠标点击任意窗口/终端开始录制（快捷键 \(preferences.recordShortcut.displayName)）")
            .accessibilityIdentifier("edgedeck.recorder.pickWindow")

            Spacer(minLength: 4)

            if hasPermission && !isRecordingActive {
                Button("权限设置") {
                    permissionManager.authorizeScreenRecording(preferences: preferences)
                }
                .buttonStyle(EdgeTextActionButtonStyle())
                .help("打开录屏设置并显示可拖入的 EdgeDeck.app")
            }

            Button {
                Task { @MainActor in
                    permissionManager.refreshStatuses(preferences: preferences)
                    guard hasPermission else {
                        onStatusFeedback("当前 EdgeDeck 尚无录屏权限。系统开关已开启时可选择「修复旧授权」。", "warn")
                        return
                    }
                    let wins = await recorder.refreshRecordableWindows()
                    onStatusFeedback("已刷新可录窗口（\(wins.count) 个）", "info")
                }
            } label: {
                Group {
                    if recorder.isRefreshingWindows {
                        ProgressView().controlSize(.mini).scaleEffect(0.75)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                }
                .foregroundStyle(tokens.secondaryText)
                .frame(width: 24, height: 24)
            }
            .buttonStyle(EdgeIconButtonStyle(size: 24))
            .help("刷新录屏权限和当前桌面的窗口")
            .accessibilityIdentifier("edgedeck.recorder.refresh")

            Button {
                chooseCustomOutputFolder()
            } label: {
                Image(systemName: "folder.badge.gearshape")
                    .font(.system(size: 10.5, weight: .semibold))
            }
            .buttonStyle(EdgeIconButtonStyle(size: 24))
            .help("点击自定义录屏保存目录，右键打开当前目录\n当前：\(recordingStore.effectiveOutputDirectory.path)")
            .contextMenu {
                Button("自定义保存目录…") { chooseCustomOutputFolder() }
                Button("在访达打开录屏目录") {
                    _ = try? recordingStore.ensureOutputDirectory()
                    NSWorkspace.shared.open(recordingStore.effectiveOutputDirectory)
                }
                if recordingStore.customOutputFolderURL != nil {
                    Button("恢复默认录屏目录") {
                        recordingStore.clearCustomOutputFolder()
                        onStatusFeedback("已恢复默认录屏目录", "info")
                    }
                }
            }
        }
    }

    // MARK: - Duration & Export Options Card

    private var durationAndOptionsCard: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 4) {
                Text("时长上限")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(tokens.secondaryText)

                ForEach(EdgeRecordingDurationPreset.allCases) { preset in
                    let active = preferences.recordingMaxDurationSeconds == preset.rawValue
                    Button {
                        preferences.recordingMaxDurationSeconds = preset.rawValue
                    } label: {
                        Text(preset.displayName)
                            .font(.system(size: 10, weight: active ? .semibold : .medium))
                            .foregroundStyle(active ? tokens.activePillText : tokens.secondaryText)
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 2.5)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(active ? tokens.activePillFill : tokens.subtleSurface)
                            )
                    }
                    .buttonStyle(.plain)
                }

                Spacer(minLength: 2)

                TextField("秒", text: $customSecondsDraft)
                    .textFieldStyle(.plain)
                    .font(.system(size: 10, design: .monospaced))
                    .multilineTextAlignment(.center)
                    .frame(width: 36, height: 20)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(tokens.subtleSurface)
                    )
                    .onSubmit {
                        applyCustomSecondsDraft()
                    }
            }

            HStack(spacing: 10) {
                Toggle("系统声音", isOn: $preferences.recordingCaptureSystemAudio)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 10.5))

                Toggle("自动转 GIF", isOn: $preferences.recordingAutoExportGIF)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 10.5))

                Toggle("复制路径", isOn: $preferences.recordingAutoCopyPath)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 10.5))

                Spacer(minLength: 2)

                Text(preferences.recordShortcut.displayName)
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(tokens.tertiaryText)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(tokens.subtleSurface))
            }
            .foregroundStyle(tokens.secondaryText)
        }
        .padding(9)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(tokens.subtleSurface.opacity(0.65))
        )
    }

    // MARK: - Running Windows List

    private var runningWindowsSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Image(systemName: "macwindow.on.rectangle")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(tokens.accent)
                Text("当前桌面的可录窗口")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(tokens.secondaryText)
                Text("\(recorder.availableWindows.count)")
                    .font(.system(size: 9.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(tokens.tertiaryText)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Capsule(style: .continuous).fill(tokens.subtleSurface))
                Spacer()
            }

            if recorder.availableWindows.isEmpty {
                Text("未检测到可录窗口，点击上方刷新按钮扫描，或直接使用「点选窗口录屏」。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(tokens.tertiaryText)
                    .padding(.vertical, 4)
            } else {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(groupedWindows, id: \.key) { group in
                        if group.windows.count > 1 {
                            multiWindowGroup(group.windows)
                        } else if let win = group.windows.first {
                            windowRow(win)
                        }
                    }
                }
            }
        }
    }

    private var groupedWindows: [(key: String, windows: [EdgeRecordableWindow])] {
        var order: [String] = []
        var map: [String: [EdgeRecordableWindow]] = [:]
        for w in recorder.availableWindows {
            let k = "\(w.pid)|\(w.appName)"
            if map[k] == nil { order.append(k) }
            map[k, default: []].append(w)
        }
        func isWeChat(_ k: String) -> Bool {
            let n = map[k]?.first?.appName.lowercased() ?? ""
            return n.contains("微信") || n.contains("wechat")
        }
        let weChatMulti = order.filter { isWeChat($0) && (map[$0]?.count ?? 0) > 1 }
        let rest = order.filter { !weChatMulti.contains($0) }
        return (weChatMulti + rest).map { (key: $0, windows: map[$0] ?? []) }
    }

    private func multiWindowGroup(_ wins: [EdgeRecordableWindow]) -> some View {
        let first = wins[0]
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 7) {
                if let appPath = first.appPath {
                    Image(nsImage: EdgePinnedIconCache.shared.fileIcon(forPath: appPath))
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 22, height: 22)
                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                } else {
                    Image(systemName: "macwindow")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(tokens.accent)
                        .frame(width: 22, height: 22)
                }
                Text("\(first.appName) · \(wins.count) 个独立窗口")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(tokens.primaryText)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button {
                    Task { @MainActor in
                        await recorder.startRecording(
                            target: .application(pid: first.pid, appName: first.appName, appPath: first.appPath),
                            preferences: preferences,
                            store: recordingStore
                        )
                    }
                } label: {
                    Text("整个应用")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(tokens.secondaryText)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(Capsule(style: .continuous).fill(tokens.subtleSurface))
                }
                .buttonStyle(.plain)
                .disabled(isRecordingActive)
            }
            ForEach(wins) { win in
                HStack(spacing: 6) {
                    EdgeRecordableWindowPreview(window: win, source: recorder.windowPreviews)
                        .id(win.windowID)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(win.displayTitle)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(tokens.primaryText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(win.formattedDimensions)
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundStyle(tokens.secondaryText)
                    }
                    Spacer(minLength: 4)
                    Button {
                        Task { @MainActor in
                            await recorder.startRecording(target: .window(win), preferences: preferences, store: recordingStore)
                        }
                    } label: {
                        Text("录制")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(tokens.accent)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule(style: .continuous).fill(tokens.accent.opacity(tokens.isDark ? 0.16 : 0.10)))
                    }
                    .buttonStyle(.plain)
                    .disabled(isRecordingActive)
                    .help("仅录制此独立窗口")
                    .accessibilityIdentifier("edgedeck.recorder.record.\(win.pid).\(win.windowID)")
                }
                .padding(.leading, 8)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(tokens.subtleSurface.opacity(0.55))
        )
    }

    private func windowRow(_ win: EdgeRecordableWindow) -> some View {
        HStack(spacing: 7) {
            EdgeRecordableWindowPreview(window: win, source: recorder.windowPreviews)
                .id(win.windowID)

            VStack(alignment: .leading, spacing: 1) {
                Text(win.appName)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(tokens.primaryText)
                    .lineLimit(1)
                Text("\(win.displayTitle) · \(win.formattedDimensions)")
                    .font(.system(size: 9.5))
                    .foregroundStyle(tokens.tertiaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 4)

            Button {
                Task { @MainActor in
                    await recorder.startRecording(
                        target: .window(win),
                        preferences: preferences,
                        store: recordingStore
                    )
                }
            } label: {
                Text("录制")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(tokens.accent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(
                        Capsule(style: .continuous)
                            .fill(tokens.accent.opacity(tokens.isDark ? 0.16 : 0.10))
                    )
            }
            .buttonStyle(.plain)
            .disabled(isRecordingActive)
            .help("仅录制此窗口（拖移或被遮挡也不影响）")
            .accessibilityIdentifier("edgedeck.recorder.record.\(win.pid).\(win.windowID)")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(tokens.subtleSurface.opacity(0.55))
        )
        .contextMenu {
            Button("仅录制此窗口") {
                Task { @MainActor in
                    await recorder.startRecording(target: .window(win), preferences: preferences, store: recordingStore)
                }
            }
            Button("录制整个「\(win.appName)」应用") {
                Task { @MainActor in
                    await recorder.startRecording(
                        target: .application(pid: win.pid, appName: win.appName, appPath: win.appPath),
                        preferences: preferences,
                        store: recordingStore
                    )
                }
            }
        }
    }

    // MARK: - Recorded Clips List

    private var recordedClipsSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Image(systemName: "film.stack")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(tokens.accent)
                Text("已录制视频与 GIF")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(tokens.secondaryText)
                Text("\(recordingStore.items.count)")
                    .font(.system(size: 9.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(tokens.tertiaryText)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Capsule(style: .continuous).fill(tokens.subtleSurface))
                Spacer()
            }

            if recordingStore.items.isEmpty {
                Text("点击上方「点选窗口录屏」或按 \(preferences.recordShortcut.displayName) 开始录制你的第一段视频。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(tokens.tertiaryText)
                    .padding(.vertical, 4)
            } else {
                LazyVStack(alignment: .leading, spacing: 5) {
                    ForEach(recordingStore.items) { item in
                        recordedClipRow(item)
                    }
                }
            }
        }
    }

    private func recordedClipRow(_ item: EdgeRecordingItem) -> some View {
        let isExporting = exportingItemIDs.contains(item.id)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 7) {
                Button {
                    EdgeMediaPreviewWindowController.shared.preview(url: item.videoURL, title: item.title)
                } label: {
                    EdgeMediaThumbnailView(url: item.videoURL, cornerRadius: 7, showPlayBadge: true, badgeLabel: item.formattedDuration)
                        .frame(width: 80, height: 50)
                }
                .buttonStyle(.plain)
                .help("点击播放预览")

                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(tokens.primaryText)
                        .lineLimit(1)
                    Text("\(item.formattedDuration) · \(item.formattedDimensions) · \(item.formattedSize)")
                        .font(.system(size: 9.5))
                        .foregroundStyle(tokens.tertiaryText)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                Button {
                    EdgeMediaPreviewWindowController.shared.preview(url: item.videoURL, title: item.title)
                } label: {
                    Image(systemName: "play.circle")
                        .font(.system(size: 12))
                }
                .buttonStyle(EdgeIconButtonStyle(size: 22))
                .help("QuickLook 预览 MP4")

                Button {
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setString(item.videoPath, forType: .string)
                    onStatusFeedback("已复制视频路径", "ok")
                } label: {
                    Image(systemName: "link")
                        .font(.system(size: 10.5))
                }
                .buttonStyle(EdgeIconButtonStyle(size: 22))
                .help("复制 MP4 路径")
            }

            HStack(spacing: 5) {
                if let gifURL = item.gifURL {
                    Button {
                        EdgeMediaPreviewWindowController.shared.preview(url: gifURL, title: "\(item.title) (GIF)")
                    } label: {
                        Text("预览 GIF")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(EdgeChromePalette.toneColor("ok", for: tokens))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(EdgeChromePalette.toneColor("ok", for: tokens).opacity(tokens.isDark ? 0.16 : 0.10))
                            )
                    }
                    .buttonStyle(.plain)

                    Button {
                        let pb = NSPasteboard.general
                        pb.clearContents()
                        pb.setString(gifURL.path, forType: .string)
                        onStatusFeedback("已复制 GIF 路径", "ok")
                    } label: {
                        Text("复制 GIF 路径")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(tokens.secondaryText)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2.5)
                            .background(Capsule(style: .continuous).fill(tokens.subtleSurface))
                    }
                    .buttonStyle(.plain)
                } else {
                    Button {
                        exportGIF(for: item)
                    } label: {
                        HStack(spacing: 4) {
                            if isExporting {
                                ProgressView().controlSize(.mini).scaleEffect(0.65)
                            }
                            Text(isExporting ? "生成中…" : "一键转 GIF")
                                .font(.system(size: 9.5, weight: .semibold))
                        }
                        .foregroundStyle(tokens.accent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(tokens.accent.opacity(tokens.isDark ? 0.16 : 0.10))
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(isExporting)
                }

                Spacer()

                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([item.videoURL])
                } label: {
                    Image(systemName: "folder")
                        .font(.system(size: 9.5))
                        .foregroundStyle(tokens.secondaryText)
                }
                .buttonStyle(.plain)
                .help("在访达中定位")

                Button {
                    recordingStore.deleteRecording(id: item.id, removeFiles: true)
                    onStatusFeedback("已删除录制文件", "info")
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 9.5))
                        .foregroundStyle(EdgeChromePalette.toneColor("error", for: tokens))
                }
                .buttonStyle(.plain)
                .help("删除该录屏（含关联 GIF）")
            }
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(tokens.subtleSurface.opacity(0.65))
        )
    }

    // MARK: - Helpers

    private func exportGIF(for item: EdgeRecordingItem) {
        exportingItemIDs.insert(item.id)
        Task { @MainActor in
            let url = await recorder.exportGIF(for: item, store: recordingStore)
            exportingItemIDs.remove(item.id)
            if url != nil {
                onStatusFeedback("GIF 已生成，可直接预览或复制路径", "ok")
            }
        }
    }

    private func chooseCustomOutputFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "设为录屏保存目录"
        panel.directoryURL = recordingStore.effectiveOutputDirectory
        if panel.runModal() == .OK, let url = panel.url {
            recordingStore.setCustomOutputFolder(url)
            onStatusFeedback("已设置录屏目录：\(url.lastPathComponent)", "ok")
        }
    }

    private func syncCustomDraftFromPreferences() {
        let val = preferences.recordingMaxDurationSeconds
        customSecondsDraft = val > 0 ? "\(val)" : ""
    }

    private func applyCustomSecondsDraft() {
        let trimmed = customSecondsDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            preferences.recordingMaxDurationSeconds = 0
            return
        }
        if let parsed = Int(trimmed) {
            preferences.recordingMaxDurationSeconds = min(max(parsed, 0), 3600)
        } else {
            syncCustomDraftFromPreferences()
        }
    }

    private func formatTime(_ seconds: Int) -> String {
        let clamped = max(0, seconds)
        return String(format: "%02d:%02d", clamped / 60, clamped % 60)
    }
}
