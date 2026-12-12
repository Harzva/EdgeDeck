import AppKit
import AVFoundation
import EdgeDeckCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Left Dock Embedded Window / App Recorder Panel

enum EdgeRecorderPanelMode: Equatable, Sendable {
    case capture, library
    var showsCaptureControls: Bool { self == .capture }
    var showsSavedVideos: Bool { self == .library }
}

internal struct EdgeScreenRecorderPanelView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    let mode: EdgeRecorderPanelMode
    @ObservedObject var preferences: EdgeDeckPreferences
    @ObservedObject var recordingStore: EdgeScreenRecordingStore
    @ObservedObject var recorder: EdgeScreenRecorderEngine
    @ObservedObject private var cleanupCenter = EdgeRecordingCleanupCenter.shared
    @ObservedObject private var postActionStore = EdgePostCaptureActionStore.shared
    @ObservedObject private var postActionCoordinator = EdgePostCaptureActionCoordinator.shared
    @AppStorage("EdgeDeck.autoCleanRecordings") private var autoCleanRecordings = false
    @AppStorage(EdgePlaybackAutoStarter.userDefaultsKey) private var autoPlayFromStart = false
    @ObservedObject private var permissionManager = EdgePermissionManager.shared
    let onLaunchWindowPicker: @MainActor () -> Void
    let onStatusFeedback: @MainActor (String, String) -> Void

    @State private var customSecondsDraft: String = ""
    @State private var exportingItemIDs: Set<UUID> = []
    @State private var manualCleanupSource: URL?
    @State private var isPresentingRecordingActionEditor = false

    private var tokens: EdgeSkinTokens {
        EdgeChromePalette.tokens(for: appearanceMode, activeSkin: activeSkin, colorScheme: colorScheme)
    }

    private var hasPermission: Bool {
        permissionManager.isScreenRecordingGranted
    }

    private var isRecordingActive: Bool {
        recorder.state.isActiveSession
    }

    private var isArmingPlayback: Bool {
        if case .arming = recorder.state { return true }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if mode.showsCaptureControls {
                if !hasPermission {
                    permissionBanner
                        .background(EdgeScreenPermissionWatcher {
                            permissionManager.refreshStatuses(preferences: preferences)
                        })
                }
                if let err = recorder.lastError, !err.isEmpty {
                    inlineNoticeStrip(text: err, tone: "error") { recorder.clearError() }
                }
                topRecorderControls
                EdgeCaptureShortcutRows(preferences: preferences, recordingActive: isRecordingActive)
                durationAndOptionsCard
                runningWindowsSection
            }
            if mode.showsSavedVideos { recordedClipsSection }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(mode.showsCaptureControls ? "edgedeck.recorder.capturePanel" : "edgedeck.media.videoLibrary")
        .onAppear {
            if mode.showsSavedVideos { recordingStore.refresh() }
            if mode.showsCaptureControls {
                syncCustomDraftFromPreferences()
                permissionManager.refreshStatuses(preferences: preferences)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if mode.showsCaptureControls { permissionManager.refreshStatuses(preferences: preferences) }
        }
        .task(id: mode.showsCaptureControls && hasPermission) {
            guard mode.showsCaptureControls && hasPermission else { return }
            _ = await recorder.refreshRecordableWindows()
        }
        .onChange(of: preferences.recordingMaxDurationSeconds) { _ in
            if mode.showsCaptureControls { syncCustomDraftFromPreferences() }
        }
        .onChange(of: postActionCoordinator.lastFeedback) { feedback in
            if let feedback {
                onStatusFeedback(feedback.message, feedback.tone)
            }
        }
        .sheet(isPresented: $isPresentingRecordingActionEditor) {
            EdgePostCaptureActionEditorSheet(
                trigger: .recording,
                store: postActionStore
            ) { action in
                onStatusFeedback("已添加并设为录后动作：\(action.title)", "ok")
            }
            .environment(\.edgeAppearanceMode, appearanceMode)
            .environment(\.edgeActiveSkin, activeSkin)
        }
        .sheet(
            isPresented: Binding(
                get: { manualCleanupSource != nil },
                set: { if !$0 { manualCleanupSource = nil } }
            )
        ) {
            if let manualCleanupSource {
                EdgeRecordingManualCleanupView(source: manualCleanupSource)
            }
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
                        await recorder.stopRecording(cancelled: isArmingPlayback)
                    }
                } else {
                    applyCustomSecondsDraft()
                    onLaunchWindowPicker()
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: isArmingPlayback ? "xmark.circle.fill" : (isRecordingActive ? "stop.circle.fill" : "record.circle.fill"))
                        .font(.system(size: 11.5, weight: .semibold))
                    Text(
                        isArmingPlayback
                            ? "取消准备…"
                            : (isRecordingActive ? "停止录制 (\(formatTime(recorder.elapsedSeconds)))" : "选择窗口录屏")
                    )
                        .font(.system(size: 11.5, weight: .semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 9)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background(
                    Capsule(style: .continuous)
                        .fill(
                            isArmingPlayback
                                ? Color(red: 0.90, green: 0.58, blue: 0.16)
                                : (isRecordingActive ? Color(red: 0.90, green: 0.24, blue: 0.24) : tokens.accent)
                        )
                )
            }
            .buttonStyle(.plain)
            .help("暗化屏幕并用鼠标点击任意窗口/终端开始录制（快捷键 \(preferences.recordShortcutDisplayName)）")
            .accessibilityIdentifier("edgedeck.recorder.pickWindow")

            if hasPermission && !isRecordingActive {
                Button {
                    permissionManager.authorizeScreenRecording(preferences: preferences)
                } label: {
                    Image(systemName: "lock.shield")
                }
                .buttonStyle(EdgeIconButtonStyle(size: 26))
                .help("录屏权限设置")
                .accessibilityLabel("录屏权限设置")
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
                if recordingStore.paths.hasMediaLocation {
                    openRecordingDirectory()
                } else {
                    chooseCustomOutputFolder()
                }
            } label: {
                Image(systemName: "folder.badge.gearshape")
                    .font(.system(size: 10.5, weight: .semibold))
            }
            .buttonStyle(EdgeIconButtonStyle(size: 24))
            .help(recordingStore.paths.hasMediaLocation
                ? "打开录屏保存目录\n当前：\(recordingStore.effectiveOutputDirectory.path)"
                : "点击自定义录屏保存目录，右键打开当前目录\n当前：\(recordingStore.effectiveOutputDirectory.path)")
            .contextMenu {
                if !recordingStore.paths.hasMediaLocation {
                    Button("自定义保存目录…") { chooseCustomOutputFolder() }
                }
                Button("在访达打开录屏目录") { openRecordingDirectory() }
                if !recordingStore.paths.hasMediaLocation, recordingStore.customOutputFolderURL != nil {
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
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("录制时长")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(tokens.primaryText)
                    Spacer(minLength: 4)
                    Text(preferences.recordingMaxDurationSeconds > 0 ? "到时自动保存" : (autoPlayFromStart ? "按视频时长保存" : "手动停止"))
                        .font(.system(size: 10))
                        .foregroundStyle(tokens.tertiaryText)
                        .lineLimit(1)
                }

                HStack(spacing: 5) {
                    ForEach(EdgeRecordingDurationPreset.allCases) { preset in
                        let active = preferences.recordingMaxDurationSeconds == preset.rawValue
                        Button {
                            preferences.recordingMaxDurationSeconds = preset.rawValue
                            syncCustomDraftFromPreferences()
                        } label: {
                            Text(preset.rawValue == 0 && autoPlayFromStart ? "自动" : preset.displayName)
                                .font(.system(size: 11, weight: active ? .semibold : .medium))
                                .foregroundStyle(active ? tokens.activePillText : tokens.secondaryText)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                                .frame(maxWidth: .infinity)
                                .frame(height: 27)
                                .background(RoundedRectangle(cornerRadius: 6).fill(active ? tokens.activePillFill : tokens.subtleSurface))
                        }
                        .buttonStyle(.plain)
                        .disabled(isRecordingActive)
                        .accessibilityIdentifier("edgedeck.recorder.duration.\(preset.rawValue)")
                    }
                }
                HStack(spacing: 6) {
                    Text("自定义")
                        .font(.system(size: 11))
                        .foregroundStyle(tokens.secondaryText)
                        .lineLimit(1)
                    TextField("秒", text: $customSecondsDraft)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12, design: .monospaced))
                        .multilineTextAlignment(.center)
                        .frame(width: 48, height: 26)
                        .background(RoundedRectangle(cornerRadius: 5).fill(tokens.subtleSurface))
                        .disabled(isRecordingActive)
                        .onChange(of: customSecondsDraft) { value in
                            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !isRecordingActive else { return }
                            if trimmed.isEmpty {
                                preferences.recordingMaxDurationSeconds = 0
                            } else if let seconds = Int(trimmed), (0...3600).contains(seconds) {
                                preferences.recordingMaxDurationSeconds = seconds
                            }
                        }
                        .onSubmit { applyCustomSecondsDraft() }
                        .accessibilityIdentifier("edgedeck.recorder.customDuration")
                    Text("秒").font(.system(size: 10)).foregroundStyle(tokens.tertiaryText)
                    Spacer(minLength: 3)
                    Button("读取视频") { readDurationFromVideo() }
                        .buttonStyle(EdgeTextActionButtonStyle())
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .disabled(isRecordingActive)
                        .help("选择本地视频，以实际时长设置上限")
                        .accessibilityIdentifier("edgedeck.recorder.readVideoDuration")
                }
            }

            Divider().overlay(tokens.hairline)

            VStack(alignment: .leading, spacing: 6) {
                Text("录制与导出")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(tokens.primaryText)
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 9, alignment: .leading), GridItem(.flexible(), alignment: .leading)], alignment: .leading, spacing: 9) {
                    Toggle("系统声音", isOn: $preferences.recordingCaptureSystemAudio)
                    Toggle("复制路径", isOn: $preferences.recordingAutoCopyPath)
                    Toggle("自动净屏", isOn: $autoCleanRecordings)
                        .help("保留原录屏，另存净版")
                        .accessibilityIdentifier("edgedeck.recorder.autoClean")
                    Toggle("转为 GIF", isOn: $preferences.recordingAutoExportGIF)
                }
                .toggleStyle(.checkbox)
                .font(.system(size: 11))
                .foregroundStyle(tokens.secondaryText)
                .disabled(isRecordingActive)
            }

            Divider().overlay(tokens.hairline)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text("录后动作")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(tokens.secondaryText)

                    let selectedAction = postActionStore.selectedAction(for: .recording)
                    Menu {
                        Button {
                            postActionStore.selectAction(id: nil, for: .recording)
                        } label: {
                            if selectedAction == nil {
                                Label("无", systemImage: "checkmark")
                            } else {
                                Text("无")
                            }
                        }

                        Divider()

                        ForEach(postActionStore.actions(for: .recording)) { action in
                            Button {
                                postActionStore.selectAction(id: action.id, for: .recording)
                            } label: {
                                if selectedAction?.id == action.id {
                                    Label(action.title, systemImage: "checkmark")
                                } else {
                                    Label(action.title, systemImage: action.symbolName)
                                }
                            }
                        }

                        Divider()

                        Button {
                            isPresentingRecordingActionEditor = true
                        } label: {
                            Label("添加或管理动作…", systemImage: "plus.circle")
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: selectedAction?.symbolName ?? "nosign")
                                .font(.system(size: 9.5, weight: .semibold))
                            Text(selectedAction?.title ?? "无")
                                .font(.system(size: 10, weight: .semibold))
                                .lineLimit(1)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 8, weight: .semibold))
                                .opacity(0.75)
                        }
                        .foregroundStyle(selectedAction == nil ? tokens.secondaryText : tokens.accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            Capsule(style: .continuous)
                                .fill(
                                    selectedAction == nil
                                        ? tokens.subtleSurface
                                        : tokens.accent.opacity(tokens.isDark ? 0.16 : 0.10)
                                )
                        )
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .layoutPriority(1)
                    .accessibilityIdentifier("edgedeck.recorder.postActionPicker")

                    Button {
                        isPresentingRecordingActionEditor = true
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(tokens.secondaryText)
                            .frame(width: 20, height: 20)
                            .background(Circle().fill(tokens.subtleSurface))
                    }
                    .buttonStyle(.plain)
                    .help("快速添加新录屏后续动作（如交给 Codex / Claude / 其他应用）")
                    .accessibilityIdentifier("edgedeck.recorder.addPostAction")

                    Spacer(minLength: 2)
                }

                if let selectedAction = postActionStore.selectedAction(for: .recording) {
                    Text(
                        autoCleanRecordings && selectedAction.preferCleanedVideo
                            ? "录屏并净屏后弹出快捷提示，确认后交给「\(selectedAction.title)」"
                            : "录屏完成后弹出快捷提示，确认后交给「\(selectedAction.title)」"
                    )
                    .font(.system(size: 9.5))
                    .foregroundStyle(tokens.tertiaryText)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }



            Divider().overlay(tokens.hairline)

            VStack(alignment: .leading, spacing: 5) {
                Toggle("开录自动从头播放", isOn: $autoPlayFromStart)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 10.5))
                    .foregroundStyle(tokens.secondaryText)
                    .disabled(isRecordingActive)
                    .help("选中窗口点录制时，自动归零 00:00 并启动播放（浏览器/播放器/视频号）")
                    .accessibilityIdentifier("edgedeck.recorder.autoPlayFromStart")

                Text("确认 00:00 后开播，按时长停止。")
                    .font(.system(size: 10))
                    .foregroundStyle(tokens.tertiaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 18)

                if autoPlayFromStart {
                    let activeSyncNotice = recorder.playbackSyncNotice
                    if let syncNotice = activeSyncNotice, !syncNotice.isEmpty {
                        Label(syncNotice, systemImage: "play.circle")
                            .font(.system(size: 9.5))
                            .foregroundStyle(tokens.accent)
                            .lineLimit(2)
                            .padding(.leading, 18)
                            .accessibilityIdentifier("edgedeck.recorder.playbackSyncNotice")
                    }

                    if !permissionManager.isAccessibilityGranted {
                        HStack(spacing: 4) {
                            Image(systemName: "info.circle")
                                .font(.system(size: 9))
                                .foregroundStyle(tokens.tertiaryText)
                            Text("开启辅助功能可提高播放器与视频号识别控制成功率")
                                .font(.system(size: 9))
                                .foregroundStyle(tokens.tertiaryText)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Button("去授权") {
                                permissionManager.authorizeAccessibility(preferences: preferences)
                            }
                            .buttonStyle(.link)
                            .font(.system(size: 9, weight: .medium))
                            .accessibilityIdentifier("edgedeck.recorder.authorizeAccessibilityForPlayback")
                        }
                        .padding(.leading, 18)
                    }
                }
            }
        }
        .padding(11)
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
                EdgeRecordableWindowAppIcon(window: first, size: 22)
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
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
                Text("已保存录屏")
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
                Text("暂无录屏视频。可从独立的「录屏」入口创建新视频。")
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

            recordingCleanupControls(for: item)
        }
        .contextMenu {
            if let cleanedURL = cleanupCenter.output(for: item.videoURL) {
                Button("预览净版") {
                    EdgeMediaPreviewWindowController.shared.preview(
                        url: cleanedURL,
                        title: "\(item.title)（净版）"
                    )
                }
                Button("重新生成净版") {
                    cleanupCenter.clean(item.videoURL, regenerate: true)
                }
                .disabled(cleanupCenter.isWorking(item.videoURL))
            } else {
                Button(cleanupCenter.isWorking(item.videoURL) ? "正在生成…" : "生成净版") {
                    cleanupCenter.clean(item.videoURL)
                }
                .disabled(cleanupCenter.isWorking(item.videoURL))
            }

            Button("手动裁切…") {
                manualCleanupSource = item.videoURL
            }

            Divider()

            Menu("后续动作") {
                ForEach(postActionStore.actions(for: .recording)) { action in
                    Button {
                        triggerRecordingPostAction(action, for: item)
                    } label: {
                        Label(
                            cleanupCenter.output(for: item.videoURL) != nil ? "净版 · \(action.title)" : action.title,
                            systemImage: action.symbolName
                        )
                    }
                }
                Divider()
                Button {
                    isPresentingRecordingActionEditor = true
                } label: {
                    Label("添加或管理动作…", systemImage: "plus.circle")
                }
            }
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(tokens.subtleSurface.opacity(0.65))
        )
    }

    private func recordingCleanupControls(for item: EdgeRecordingItem) -> some View {
        let isWorking = cleanupCenter.isWorking(item.videoURL)
        let cleanedURL = cleanupCenter.output(for: item.videoURL)
        let cleanupError = cleanupCenter.error(for: item.videoURL)
        let cleanupSummary = cleanupCenter.summary(for: item.videoURL)

        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if isWorking {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.72)
                    Text("正在生成净版…")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(tokens.secondaryText)
                        .accessibilityIdentifier("edgedeck.recorder.cleanupProgress")
                } else if let cleanedURL {
                    Button {
                        EdgeMediaPreviewWindowController.shared.preview(
                            url: cleanedURL,
                            title: "\(item.title)（净版）"
                        )
                    } label: {
                        Label("预览净版", systemImage: "play.rectangle.fill")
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
                    .help("播放已生成的净版视频")
                    .accessibilityIdentifier("edgedeck.recorder.previewCleanedVideo")

                    Spacer(minLength: 2)

                    Button {
                        cleanupCenter.clean(item.videoURL, regenerate: true)
                    } label: {
                        Text("重新生成")
                            .font(.system(size: 9.5, weight: .medium))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(tokens.secondaryText)
                    .help("按当前清理规则重新生成净版")
                    .accessibilityIdentifier("edgedeck.recorder.regenerateCleanedVideo")

                    Button("手动裁切…") {
                        manualCleanupSource = item.videoURL
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(tokens.secondaryText)
                    .accessibilityIdentifier("edgedeck.recorder.manualCleanCrop")
                } else {
                    Button {
                        cleanupCenter.clean(item.videoURL)
                    } label: {
                        Label(cleanupError == nil ? "生成净版" : "重试净屏", systemImage: "sparkles.rectangle.stack")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(tokens.accent)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(tokens.accent.opacity(tokens.isDark ? 0.16 : 0.10))
                            )
                    }
                    .buttonStyle(.plain)
                    .help("保留原录屏，在原视频旁生成净版")
                    .accessibilityIdentifier("edgedeck.recorder.generateCleanedVideo")
                }

                if cleanupError != nil && cleanedURL == nil && !isWorking {
                    Button("手动裁切…") {
                        manualCleanupSource = item.videoURL
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(tokens.secondaryText)
                    .accessibilityIdentifier("edgedeck.recorder.manualCleanCrop")
                }
            }

            if let cleanupError, !isWorking {
                Label(cleanupError, systemImage: "exclamationmark.circle.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(EdgeChromePalette.toneColor("warn", for: tokens))
                    .lineLimit(2)
                    .accessibilityIdentifier("edgedeck.recorder.cleanupError")
            } else if let cleanupSummary, cleanedURL != nil, !isWorking {
                Label(cleanupSummary, systemImage: "checkmark.seal.fill")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(EdgeChromePalette.toneColor("ok", for: tokens))
                    .lineLimit(1)
                    .help(cleanupSummary)
                    .accessibilityIdentifier("edgedeck.recorder.cleanupSummary")
            }

            HStack(spacing: 5) {
                let recordingActions = postActionStore.actions(for: .recording)
                if let primaryAction = postActionStore.selectedAction(for: .recording) ?? recordingActions.first {
                    let isDelivering = postActionCoordinator.deliveringSourcePath == item.videoURL.standardizedFileURL.path
                    let isArmed = postActionCoordinator.isArmedForCleanup(item.videoURL)
                    Button {
                        triggerRecordingPostAction(primaryAction, for: item)
                    } label: {
                        HStack(spacing: 4) {
                            if isDelivering {
                                ProgressView().controlSize(.mini).scaleEffect(0.65)
                            } else {
                                Image(systemName: isArmed ? "clock.arrow.circlepath" : primaryAction.symbolName)
                                    .font(.system(size: 9.5, weight: .semibold))
                            }
                            Text(
                                isDelivering
                                    ? "正在交接 \(primaryAction.targetLabel)…"
                                    : (isArmed
                                        ? "等待净版完成后执行…"
                                        : (cleanedURL != nil ? "净版 · \(primaryAction.title)" : primaryAction.title))
                            )
                            .font(.system(size: 9.5, weight: .semibold))
                            .lineLimit(1)
                        }
                        .foregroundStyle(tokens.accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            Capsule(style: .continuous)
                                .fill(tokens.accent.opacity(tokens.isDark ? 0.16 : 0.10))
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(isDelivering)
                    .help(
                        cleanedURL != nil
                            ? "唤醒 \(primaryAction.targetLabel) 并填入净版视频与提示词"
                            : "唤醒 \(primaryAction.targetLabel) 并填入当前录屏与提示词"
                    )
                    .accessibilityIdentifier("edgedeck.recorder.sendToAntigravityFlow")
                }

                Menu {
                    ForEach(recordingActions) { action in
                        Button {
                            triggerRecordingPostAction(action, for: item)
                        } label: {
                            Label(
                                cleanedURL != nil ? "净版 · \(action.title)" : action.title,
                                systemImage: action.symbolName
                            )
                        }
                    }
                    Divider()
                    Button {
                        isPresentingRecordingActionEditor = true
                    } label: {
                        Label("添加或管理动作…", systemImage: "plus.circle")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(tokens.secondaryText)
                        .frame(width: 20, height: 20)
                        .background(Circle().fill(tokens.subtleSurface))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("选择其他后续动作或添加新动作")
                .accessibilityIdentifier("edgedeck.recorder.clipPostActionMenu")

                Spacer(minLength: 2)
            }
        }
        .padding(.top, 2)
    }

    // MARK: - Helpers

    private func triggerRecordingPostAction(_ action: EdgePostCaptureAction, for item: EdgeRecordingItem) {
        if cleanupCenter.isWorking(item.videoURL) && action.preferCleanedVideo {
            postActionCoordinator.armManualAfterCleanup(item: item, action: action)
            onStatusFeedback("正在净屏，净版生成后将自动执行「\(action.title)」", "info")
            return
        }
        let cleanedURL = action.preferCleanedVideo ? cleanupCenter.output(for: item.videoURL) : nil
        let request = EdgePostCaptureRequest.recording(
            item: item,
            videoURL: cleanedURL ?? item.videoURL,
            isCleanedVersion: cleanedURL != nil
        )
        Task { @MainActor in
            _ = await postActionCoordinator.execute(action: action, request: request)
        }
    }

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
        guard !recordingStore.paths.hasMediaLocation else { return }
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

    private func openRecordingDirectory() {
        if recordingStore.paths.hasMediaLocation {
            let status = recordingStore.paths.mediaStatus()
            guard status.available else {
                onStatusFeedback(status.message, "warn")
                return
            }
        }
        do {
            let directory = try recordingStore.ensureOutputDirectory()
            NSWorkspace.shared.open(directory)
        } catch {
            onStatusFeedback(error.localizedDescription, "warn")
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

    private nonisolated static func loadVideoDurationSeconds(at url: URL) async throws -> Double? {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        guard !tracks.isEmpty else { return nil }
        return CMTimeGetSeconds(try await asset.load(.duration))
    }

    private func readDurationFromVideo() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.movie]
        panel.prompt = "读取视频时长"
        guard panel.runModal() == .OK, let url = panel.url else { return }

        Task { @MainActor in
            do {
                guard let rawDuration = try await Self.loadVideoDurationSeconds(at: url) else {
                    onStatusFeedback("选中的文件没有视频画面", "error")
                    return
                }
                guard rawDuration.isFinite, rawDuration > 0 else {
                    onStatusFeedback("无法读取视频时长", "error")
                    return
                }
                guard rawDuration <= 3600 else {
                    onStatusFeedback("视频超过 60 分钟，请使用时长上限或手动录制", "error")
                    return
                }

                let seconds = min(max(Int(ceil(rawDuration)), 1), 3600)
                preferences.recordingMaxDurationSeconds = seconds
                customSecondsDraft = "\(seconds)"
                onStatusFeedback("录制时长上限已设为 \(formatTime(seconds))", "ok")
            } catch {
                onStatusFeedback("读取视频时长失败：\(error.localizedDescription)", "error")
            }
        }
    }

    private func formatTime(_ seconds: Int) -> String {
        let clamped = max(0, seconds)
        return String(format: "%02d:%02d", clamped / 60, clamped % 60)
    }
}
