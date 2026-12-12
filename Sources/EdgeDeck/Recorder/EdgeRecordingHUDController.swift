import AppKit
import SwiftUI

// MARK: - Compact Floating Recording Control Pill

@MainActor
public final class EdgeRecordingHUDController {
    public static let shared = EdgeRecordingHUDController()

    private var panel: NSPanel?
    private var recoveryPanel: NSPanel?

    private final class RecoveryPanel: NSPanel {
        override var canBecomeKey: Bool { true }
    }

    public init() {}

    public func sync(
        engine: EdgeScreenRecorderEngine,
        onStop: @escaping @MainActor () -> Void,
        onCancel: @escaping @MainActor () -> Void
    ) {
        switch engine.state {
        case .arming, .recording, .finishing, .exportingGIF:
            show(engine: engine, onStop: onStop, onCancel: onCancel)
        case .idle:
            hide()
            if let failure = engine.startFailure {
                showFailure(failure, engine: engine)
            }
        case .picking:
            hide()
        }
    }

    public func show(
        engine: EdgeScreenRecorderEngine,
        onStop: @escaping @MainActor () -> Void,
        onCancel: @escaping @MainActor () -> Void
    ) {
        hideFailure()
        if panel == nil {
            let hudPanel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 296, height: 40),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            hudPanel.level = .floating
            hudPanel.isOpaque = false
            hudPanel.backgroundColor = .clear
            hudPanel.hasShadow = true
            hudPanel.isMovableByWindowBackground = true
            hudPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            hudPanel.hidesOnDeactivate = false

            if let screen = NSScreen.main ?? NSScreen.screens.first {
                let x = screen.visibleFrame.midX - 148
                let y = screen.visibleFrame.maxY - 54
                hudPanel.setFrameOrigin(NSPoint(x: x, y: y))
            }
            self.panel = hudPanel
        }

        let rootView = EdgeRecordingHUDView(engine: engine, onStop: onStop, onCancel: onCancel)
        panel?.contentView = NSHostingView(rootView: rootView)
        panel?.orderFrontRegardless()
    }

    private func showFailure(_ failure: EdgeRecordingStartFailure, engine: EdgeScreenRecorderEngine) {
        guard let screen = panel?.screen ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let id = failure.id
        var retry: (@MainActor () -> Void)?
        if failure.retry != nil {
            retry = { [weak engine] in
                Task { @MainActor in await engine?.recordDirectly(after: id) }
            }
        }
        let view = EdgeRecordingRecoveryView(
            message: failure.message, onRecordNow: retry,
            onDismiss: { [weak engine] in engine?.dismissStartFailure(id) }
        )
        .frame(width: min(368, screen.visibleFrame.width - 24))
        .fixedSize(horizontal: false, vertical: true)
        let host = NSHostingView(rootView: view)
        let size = host.fittingSize
        let frame = NSRect(
            x: screen.visibleFrame.midX - size.width / 2, y: screen.visibleFrame.maxY - size.height - 14,
            width: size.width, height: size.height
        )
        let notice = RecoveryPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                   backing: .buffered, defer: false)
        notice.level = .floating
        notice.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        notice.hidesOnDeactivate = false
        notice.isOpaque = false
        notice.backgroundColor = .clear
        notice.contentView = host
        recoveryPanel = notice
        notice.orderFrontRegardless()
    }

    private func hideFailure() {
        recoveryPanel?.orderOut(nil)
        recoveryPanel = nil
    }

    public func hide() {
        hideFailure()
        panel?.orderOut(nil)
        panel?.contentView = nil
    }
}

private struct EdgeRecordingHUDView: View {
    @ObservedObject var engine: EdgeScreenRecorderEngine
    let onStop: @MainActor () -> Void
    let onCancel: @MainActor () -> Void

    @State private var dotPulse = false

    private var titleText: String {
        switch engine.state {
        case let .arming(targetName, notice):
            let trimmed = notice.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "准备从头播放… \(targetName)" : trimmed
        case let .recording(targetName, _, _):
            return targetName
        case .finishing:
            return "正在封装 MP4…"
        case .exportingGIF:
            return "正在导出 GIF…"
        case .idle, .picking:
            return "准备就绪"
        }
    }

    private var timerText: String {
        if case .arming = engine.state {
            return "准备中"
        }
        let current = formatTime(engine.elapsedSeconds)
        if case let .recording(_, _, maxLimit) = engine.state, maxLimit > 0 {
            return "\(current)/\(formatTime(maxLimit))"
        }
        return current
    }

    private var isArming: Bool {
        if case .arming = engine.state { return true }
        return false
    }

    private var isRecording: Bool {
        if case .recording = engine.state { return true }
        return false
    }

    private var dotColor: Color {
        isArming
            ? Color(red: 0.96, green: 0.68, blue: 0.22)
            : Color(red: 0.94, green: 0.27, blue: 0.27)
    }

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(dotColor)
                .frame(width: 8, height: 8)
                .opacity((isRecording || isArming) ? (dotPulse ? 1.0 : 0.35) : 0.9)
                .onAppear {
                    withAnimation(.easeInOut(duration: 0.75).repeatForever(autoreverses: true)) {
                        dotPulse = true
                    }
                }

            Text(timerText)
                .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                .foregroundStyle(.white)
                .fixedSize(horizontal: true, vertical: false)

            Text(titleText)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.82))
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 4)

            if isRecording {
                Button {
                    onStop()
                } label: {
                    Text("停止")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3.5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(Color(red: 0.92, green: 0.24, blue: 0.24))
                        )
                }
                .buttonStyle(.plain)
                .help("结束录屏并保存 MP4")

                Button {
                    onCancel()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(.white.opacity(0.75))
                        .frame(width: 20, height: 20)
                        .background(Circle().fill(Color.white.opacity(0.12)))
                }
                .buttonStyle(.plain)
                .help("取消并丢弃当前录制")
            } else if isArming {
                ProgressView()
                    .controlSize(.mini)
                    .tint(.white)

                Button {
                    onCancel()
                } label: {
                    Text("取消")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(Color.white.opacity(0.16))
                        )
                }
                .buttonStyle(.plain)
                .help("取消准备并停止本次录制")
            } else {
                ProgressView()
                    .controlSize(.mini)
                    .tint(.white)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .frame(width: 296, height: 40)
        .background(
            Capsule(style: .continuous)
                .fill(Color(red: 0.06, green: 0.06, blue: 0.09).opacity(0.94))
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.9)
        )
    }

    private func formatTime(_ seconds: Int) -> String {
        let clamped = max(0, seconds)
        return String(format: "%02d:%02d", clamped / 60, clamped % 60)
    }
}
