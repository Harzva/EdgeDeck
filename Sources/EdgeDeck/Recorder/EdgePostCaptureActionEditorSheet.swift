import AppKit
import EdgeDeckCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Custom Post-Capture Action Creator & Manager Sheet

struct EdgePostCaptureActionEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    let trigger: EdgePostCaptureTrigger
    @ObservedObject var store: EdgePostCaptureActionStore
    let onSaved: @MainActor (EdgePostCaptureAction) -> Void

    @State private var title: String = ""
    @State private var targetPreset: EdgePostCaptureTargetPreset = .codex
    @State private var customAppPath: String = ""
    @State private var customAppName: String = ""
    @State private var promptTemplate: String = ""
    @State private var preferCleanedVideo: Bool = true

    private var tokens: EdgeSkinTokens {
        EdgeChromePalette.tokens(for: appearanceMode, activeSkin: activeSkin, colorScheme: colorScheme)
    }

    private var customActionsForTrigger: [EdgePostCaptureAction] {
        store.customActions.filter { $0.trigger == trigger }
    }

    private var canSave: Bool {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { return false }
        if targetPreset == .customApp {
            return !customAppPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label(
                    trigger == .recording ? "添加或管理录屏后续动作" : "添加或管理截图后续动作",
                    systemImage: "bolt.badge.plus"
                )
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(tokens.primaryText)

                Spacer()

                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(tokens.secondaryText)
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(tokens.subtleSurface))
                }
                .buttonStyle(.plain)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("快速套用模板")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(tokens.secondaryText)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        quickTemplateButton("交给 Codex", preset: .codex)
                        quickTemplateButton("交给反重力", preset: .antigravity)
                        quickTemplateButton("交给 Claude", preset: .claude)
                        quickTemplateButton("交给 Cursor", preset: .cursor)
                        quickTemplateButton("交给 Bot Studio", preset: .botStudio)
                        Button {
                            chooseCustomApplication()
                        } label: {
                            Label("选择本地 App…", systemImage: "folder")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(tokens.accent)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4.5)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(tokens.accent.opacity(tokens.isDark ? 0.16 : 0.10))
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("动作名称")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(tokens.secondaryText)
                        TextField(
                            trigger == .recording ? "例如：交给 Codex 分析界面" : "例如：交给 Codex 修界面报错",
                            text: $title
                        )
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12))
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("目标应用")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(tokens.secondaryText)
                        Picker("", selection: $targetPreset) {
                            ForEach(EdgePostCaptureTargetPreset.allCases) { preset in
                                Text(preset.displayName).tag(preset)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 156)
                    }
                }

                if targetPreset == .customApp {
                    HStack(spacing: 8) {
                        Text(customAppPath.isEmpty ? "尚未选择 .app 应用" : customAppPath)
                            .font(.system(size: 11))
                            .foregroundStyle(customAppPath.isEmpty ? tokens.tertiaryText : tokens.primaryText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button("选择应用…") {
                            chooseCustomApplication()
                        }
                        .font(.system(size: 11, weight: .medium))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(tokens.subtleSurface)
                    )
                }

                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text("提示词模板")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(tokens.secondaryText)
                        Spacer()
                        placeholderChip("{{path}}")
                        placeholderChip("{{meta_line}}")
                        placeholderChip("{{title}}")
                    }

                    TextEditor(text: $promptTemplate)
                        .font(.system(size: 11, design: .monospaced))
                        .frame(height: 112)
                        .padding(4)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(tokens.subtleSurface.opacity(0.65))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(tokens.effectiveHairline.opacity(0.6), lineWidth: 0.75)
                        )

                    Text("留空时将直接向目标应用投递文件/截图本体；填写模板后将在确认弹窗点「确认交给」时自动填入提示词与路径。")
                        .font(.system(size: 10))
                        .foregroundStyle(tokens.tertiaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if trigger == .recording {
                    Toggle("录后自动净屏开启时，等待净版 (*_净版.mp4) 生成后再弹窗确认", isOn: $preferCleanedVideo)
                        .toggleStyle(.checkbox)
                        .font(.system(size: 11))
                        .foregroundStyle(tokens.secondaryText)
                }
            }

            if !customActionsForTrigger.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("已添加的自定义动作（\(customActionsForTrigger.count)）")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(tokens.secondaryText)

                    ScrollView(.vertical, showsIndicators: true) {
                        VStack(spacing: 4) {
                            ForEach(customActionsForTrigger) { item in
                                HStack(spacing: 8) {
                                    Image(systemName: item.symbolName)
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundStyle(tokens.accent)
                                    Text(item.title)
                                        .font(.system(size: 11.5, weight: .medium))
                                        .foregroundStyle(tokens.primaryText)
                                        .lineLimit(1)
                                    Text(item.targetLabel)
                                        .font(.system(size: 9.5, weight: .medium))
                                        .foregroundStyle(tokens.secondaryText)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Capsule(style: .continuous).fill(tokens.subtleSurface))
                                    Spacer()
                                    Button {
                                        store.deleteCustomAction(id: item.id)
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(EdgeChromePalette.toneColor("error", for: tokens))
                                    }
                                    .buttonStyle(.plain)
                                    .help("删除该自定义动作")
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(tokens.subtleSurface.opacity(0.55))
                                )
                            }
                        }
                    }
                    .frame(maxHeight: 96)
                }
            }

            HStack {
                Spacer()
                Button("取消") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button("添加并设为当前动作") {
                    saveCustomAction()
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canSave)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 448)
        .onAppear {
            if promptTemplate.isEmpty {
                applyQuickTemplate(title: "交给 Codex", preset: .codex)
            }
        }
    }

    private func quickTemplateButton(_ label: String, preset: EdgePostCaptureTargetPreset) -> some View {
        Button {
            applyQuickTemplate(title: label, preset: preset)
        } label: {
            Text(label)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(targetPreset == preset ? tokens.activePillText : tokens.primaryText)
                .padding(.horizontal, 9)
                .padding(.vertical, 4.5)
                .background(
                    Capsule(style: .continuous)
                        .fill(targetPreset == preset ? tokens.accent : tokens.subtleSurface)
                )
        }
        .buttonStyle(.plain)
    }

    private func placeholderChip(_ token: String) -> some View {
        Button {
            if !promptTemplate.isEmpty && !promptTemplate.hasSuffix("\n") && !promptTemplate.hasSuffix(" ") {
                promptTemplate += "\n"
            }
            promptTemplate += token
        } label: {
            Text("+ \(token)")
                .font(.system(size: 9.5, design: .monospaced))
                .foregroundStyle(tokens.accent)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule(style: .continuous).fill(tokens.subtleSurface))
        }
        .buttonStyle(.plain)
    }

    private func applyQuickTemplate(title newTitle: String, preset: EdgePostCaptureTargetPreset) {
        self.title = newTitle
        self.targetPreset = preset
        switch trigger {
        case .recording:
            self.promptTemplate = """
            请查看这段录屏并协助处理：

            参考视频（{{version_label}}）：{{path}}
            {{meta_line}}
            {{fallback_line}}

            补充要求：
            """
        case .screenshot:
            self.promptTemplate = """
            请查看这张截图并协助处理：

            截图路径：{{path}}
            {{meta_line}}

            补充要求：
            """
        }
    }

    private func chooseCustomApplication() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.prompt = "选择应用"
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let standardized = url.standardizedFileURL
        targetPreset = .customApp
        customAppPath = standardized.path
        let appStem = standardized.deletingPathExtension().lastPathComponent
        customAppName = appStem
        if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || title.hasPrefix("交给 ") {
            title = "交给 \(appStem)"
        }
    }

    private func saveCustomAction() {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { return }
        let newAction = EdgePostCaptureAction(
            id: "custom.\(trigger.rawValue).\(UUID().uuidString.lowercased())",
            title: trimmedTitle,
            subtitle: "自定义后续动作",
            symbolName: targetPreset.defaultSymbolName,
            trigger: trigger,
            targetPreset: targetPreset,
            customAppPath: targetPreset == .customApp ? customAppPath : nil,
            customAppName: targetPreset == .customApp ? customAppName : nil,
            promptTemplate: promptTemplate,
            preferCleanedVideo: trigger == .recording ? preferCleanedVideo : false,
            isBuiltIn: false
        )
        let saved = store.addCustomAction(newAction, selectImmediately: true)
        onSaved(saved)
        dismiss()
    }
}
