import AppKit
import EdgeDeckCore
import SwiftUI

/// Read the Apple screenshot binding and edit EdgeDeck's separate recording
/// binding in one compact, narrow-sidebar-friendly block.
struct EdgeCaptureShortcutRows: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin
    @ObservedObject var preferences: EdgeDeckPreferences
    var recordingActive = false
    @State private var native = EdgeNativeScreenshotShortcut.currentArea()
    @State private var showEditor = false

    private var tokens: EdgeSkinTokens {
        EdgeChromePalette.tokens(for: appearanceMode, activeSkin: activeSkin, colorScheme: colorScheme)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("快捷键")
                .font(.system(size: 11, weight: .semibold))

            HStack(alignment: .top, spacing: 8) {
                shortcutGroup(
                    icon: "camera.viewfinder",
                    name: "区域截图",
                    detail: "macOS 原生",
                    keys: native.displayName
                ) {
                    Button("修改") {
                        // The system is the authority for native screenshot shortcuts.
                        if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension?Shortcuts") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .buttonStyle(EdgeTextActionButtonStyle())
                    .help("系统设置 → 键盘 → 键盘快捷键 → 截屏。修改后返回 EdgeDeck 即刷新。")
                    .accessibilityIdentifier("edgedeck.capture.nativeShortcut.edit")
                }

                shortcutGroup(
                    icon: "record.circle",
                    name: "窗口录屏",
                    detail: "开始 / 停止",
                    keys: preferences.recordShortcutDisplayName
                ) {
                    Button("修改") { showEditor = true }
                        .buttonStyle(EdgeTextActionButtonStyle())
                        .disabled(recordingActive)
                        .accessibilityIdentifier("edgedeck.capture.recordShortcut.edit")
                        .popover(isPresented: $showEditor, arrowEdge: .trailing) {
                            EdgeRecordingShortcutEditor(preferences: preferences, onClose: { showEditor = false })
                                .environment(\.edgeAppearanceMode, appearanceMode)
                                .environment(\.edgeActiveSkin, activeSkin)
                        }
                }
            }
        }
        .foregroundStyle(tokens.primaryText)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(tokens.subtleSurface.opacity(0.65)))
        .onAppear { native = .currentArea() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in native = .currentArea() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("edgedeck.capture.shortcuts")
    }

    private func shortcutGroup<Edit: View>(
        icon: String,
        name: String,
        detail: String,
        keys: String,
        @ViewBuilder edit: () -> Edit
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) {
                    Image(systemName: icon)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(tokens.secondaryText)
                        .frame(width: 16)
                    Text(name)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                    Spacer(minLength: 1)
                    EdgeShortcutKeycap(text: keys, tokens: tokens)
                }

                HStack(spacing: 4) {
                    Text(name)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                    Spacer(minLength: 1)
                    EdgeShortcutKeycap(text: keys, tokens: tokens)
                }

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Image(systemName: icon)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(tokens.secondaryText)
                        Text(name)
                            .font(.system(size: 12, weight: .medium))
                            .lineLimit(1)
                    }
                    EdgeShortcutKeycap(text: keys, tokens: tokens)
                }
            }

            HStack(spacing: 3) {
                Text(detail)
                    .font(.system(size: 10))
                    .foregroundStyle(tokens.tertiaryText)
                    .lineLimit(1)
                Spacer(minLength: 1)
                edit().fixedSize(horizontal: true, vertical: false)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }

}

private struct EdgeShortcutKeycap: View {
    let text: String
    let tokens: EdgeSkinTokens

    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: .semibold, design: .monospaced))
            .foregroundStyle(tokens.primaryText)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 5)
            .padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 5).fill(tokens.subtleSurface))
            .accessibilityLabel(text)
    }
}

private struct EdgeRecordingShortcutEditor: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin
    @ObservedObject var preferences: EdgeDeckPreferences
    let onClose: @MainActor () -> Void
    @State private var draft: EdgeCaptureShortcut?
    @State private var error: String?

    private var tokens: EdgeSkinTokens {
        EdgeChromePalette.tokens(for: appearanceMode, activeSkin: activeSkin, colorScheme: colorScheme)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text("录屏快捷键").font(.system(size: 15, weight: .semibold))
            Text("按下两个修饰键与一个按键，再保存。编辑期间暂停 EdgeDeck 快捷键。")
                .font(.system(size: 11)).foregroundStyle(tokens.secondaryText).fixedSize(horizontal: false, vertical: true)
            ZStack {
                RoundedRectangle(cornerRadius: 8).fill(tokens.subtleSurface)
                Text(draft?.displayName ?? "按下组合键…")
                    .font(.system(size: 17, weight: .semibold, design: .monospaced))
                    .foregroundStyle(tokens.primaryText)
                EdgeShortcutKeyReceiver(onKey: receive)
            }
            .frame(height: 52)
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(tokens.accent.opacity(0.6), lineWidth: 1))
            .accessibilityIdentifier("edgedeck.capture.shortcutReceiver")
            if let error {
                Text(error).font(.system(size: 11)).foregroundStyle(tokens.secondaryText).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 6) {
                Button("恢复默认") { draft = EdgeCaptureShortcut(preset: .controlOptionR); error = nil }
                    .buttonStyle(EdgeTextActionButtonStyle())
                Button("停用") { save(nil) }.buttonStyle(EdgeTextActionButtonStyle())
                Spacer(minLength: 2)
                Button("取消", action: onClose).buttonStyle(EdgeTextActionButtonStyle())
                Button("保存") { if let draft { save(draft) } }
                    .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                    .disabled(draft == nil)
                    .accessibilityIdentifier("edgedeck.capture.shortcut.save")
            }
        }
        .padding(16)
        .frame(width: 306)
        .onAppear { EdgeDeckCoordinator.shared.beginRecordingShortcutEdit() }
        .onDisappear { EdgeDeckCoordinator.shared.endRecordingShortcutEdit() }
    }

    private func receive(_ event: NSEvent) {
        if event.keyCode == 53 { onClose(); return }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var modifiers: UInt32 = 0
        if flags.contains(.command) { modifiers |= EdgeCaptureShortcut.command }
        if flags.contains(.shift) { modifiers |= EdgeCaptureShortcut.shift }
        if flags.contains(.option) { modifiers |= EdgeCaptureShortcut.option }
        if flags.contains(.control) { modifiers |= EdgeCaptureShortcut.control }
        let chord = EdgeCaptureShortcut(keyCode: UInt32(event.keyCode), modifiers: modifiers)
        guard chord.isValidRecordingShortcut else {
            error = "请选择可用的修饰键组合；系统截图快捷键不能被替换。"
            return
        }
        draft = chord
        error = nil
    }

    private func save(_ chord: EdgeCaptureShortcut?) {
        if let failure = EdgeDeckCoordinator.shared.updateRecordingShortcut(chord) { error = failure }
        else { onClose() }
    }
}

/// Local first responder only while the editor is open. No global input monitor.
private struct EdgeShortcutKeyReceiver: NSViewRepresentable {
    let onKey: @MainActor (NSEvent) -> Void

    final class Receiver: NSView {
        var onKey: (@MainActor (NSEvent) -> Void)?
        override var acceptsFirstResponder: Bool { true }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.window?.makeFirstResponder(self)
            }
        }
        override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(self) }
        override func keyDown(with event: NSEvent) { if !event.isARepeat { onKey?(event) } }
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard window?.firstResponder === self else { return super.performKeyEquivalent(with: event) }
            if !event.isARepeat { onKey?(event) }
            return true
        }
    }

    func makeNSView(context: Context) -> Receiver { let view = Receiver(); view.onKey = onKey; return view }
    func updateNSView(_ nsView: Receiver, context: Context) { nsView.onKey = onKey }
}
