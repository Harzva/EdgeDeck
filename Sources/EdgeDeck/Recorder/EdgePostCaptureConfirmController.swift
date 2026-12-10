import AppKit
import EdgeDeckCore
import SwiftUI

// MARK: - Non-Activating Floating Post-Capture Quick-Confirmation Panel

@MainActor
public final class EdgePostCaptureConfirmController {
    public static let shared = EdgePostCaptureConfirmController()

    private var panel: NSPanel?
    private var dismissTask: Task<Void, Never>?
    private var isHovered = false
    private var activeOnCancel: (@MainActor () -> Void)?

    public init() {}

    public func present(
        request: EdgePostCaptureRequest,
        initialAction: EdgePostCaptureAction,
        availableActions: [EdgePostCaptureAction],
        onConfirm: @escaping @MainActor (EdgePostCaptureAction) -> Void,
        onCancel: @escaping @MainActor () -> Void
    ) {
        dismissTask?.cancel()
        dismissTask = nil
        isHovered = false
        activeOnCancel = onCancel

        let width: CGFloat = 372
        let height: CGFloat = 168

        if panel == nil {
            let hudPanel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: width, height: height),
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
            self.panel = hudPanel
        }

        if let screen = NSScreen.main ?? NSScreen.screens.first, let panel {
            let visible = screen.visibleFrame
            let x = visible.maxX - width - 18
            let y = visible.maxY - height - 18
            panel.setFrame(NSRect(x: x, y: y, width: width, height: height), display: false)
        }

        let prefs = EdgeDeckPreferences.shared
        let activeSkin = EdgeSkinStore.shared.activeSkin

        let rootView = EdgePostCaptureConfirmView(
            request: request,
            initialAction: initialAction,
            availableActions: availableActions,
            onHoverChanged: { [weak self] hovering in
                self?.handleHoverChanged(hovering)
            },
            onConfirm: { [weak self] chosen in
                self?.activeOnCancel = nil
                self?.dismiss()
                onConfirm(chosen)
            },
            onCancel: { [weak self] in
                self?.activeOnCancel = nil
                self?.dismiss()
                onCancel()
            }
        )
        .environment(\.edgeAppearanceMode, prefs.appearanceMode)
        .environment(\.edgeActiveSkin, activeSkin)

        panel?.contentView = NSHostingView(rootView: rootView)
        panel?.orderFrontRegardless()
        scheduleAutoDismiss()
    }

    public func dismiss() {
        dismissTask?.cancel()
        dismissTask = nil
        isHovered = false
        activeOnCancel = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
    }

    private func handleHoverChanged(_ hovering: Bool) {
        isHovered = hovering
        if hovering {
            dismissTask?.cancel()
            dismissTask = nil
        } else {
            scheduleAutoDismiss()
        }
    }

    private func scheduleAutoDismiss() {
        dismissTask?.cancel()
        dismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 25_000_000_000)
            guard !Task.isCancelled, let self, !self.isHovered else { return }
            let cancelHandler = self.activeOnCancel
            self.dismiss()
            cancelHandler?()
        }
    }
}

private struct EdgePostCaptureConfirmView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    let request: EdgePostCaptureRequest
    let availableActions: [EdgePostCaptureAction]
    let onHoverChanged: @MainActor (Bool) -> Void
    let onConfirm: @MainActor (EdgePostCaptureAction) -> Void
    let onCancel: @MainActor () -> Void

    @State private var selectedAction: EdgePostCaptureAction
    @State private var screenshotThumbnail: NSImage?

    init(
        request: EdgePostCaptureRequest,
        initialAction: EdgePostCaptureAction,
        availableActions: [EdgePostCaptureAction],
        onHoverChanged: @escaping @MainActor (Bool) -> Void,
        onConfirm: @escaping @MainActor (EdgePostCaptureAction) -> Void,
        onCancel: @escaping @MainActor () -> Void
    ) {
        self.request = request
        self.availableActions = availableActions
        self.onHoverChanged = onHoverChanged
        self.onConfirm = onConfirm
        self.onCancel = onCancel
        self._selectedAction = State(initialValue: initialAction)
    }

    private var tokens: EdgeSkinTokens {
        EdgeChromePalette.tokens(for: appearanceMode, activeSkin: activeSkin, colorScheme: colorScheme)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                ZStack {
                    Circle()
                        .fill(tokens.accent.opacity(tokens.isDark ? 0.22 : 0.14))
                        .frame(width: 22, height: 22)
                    Image(systemName: selectedAction.symbolName)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(tokens.accent)
                }

                Text(request.trigger == .recording ? "录屏已完成 · 是否执行后续动作？" : "已捕获新截图 · 是否执行后续动作？")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(tokens.primaryText)
                    .lineLimit(1)

                Spacer(minLength: 4)

                Button {
                    onCancel()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(tokens.secondaryText)
                        .frame(width: 20, height: 20)
                        .background(Circle().fill(tokens.subtleSurface))
                }
                .buttonStyle(.plain)
                .help("忽略本次提示")
                .accessibilityIdentifier("edgedeck.postCaptureConfirm.close")
            }

            HStack(spacing: 10) {
                thumbnailPreview
                    .frame(width: 68, height: 44)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                VStack(alignment: .leading, spacing: 3) {
                    Text(request.displayTitle)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(tokens.primaryText)
                        .lineLimit(1)

                    if !request.metaSummary.isEmpty {
                        Text(request.metaSummary)
                            .font(.system(size: 10))
                            .foregroundStyle(tokens.secondaryText)
                            .lineLimit(1)
                    }

                    HStack(spacing: 4) {
                        Image(systemName: "arrow.turn.down.right")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text("交给：\(selectedAction.title)（\(selectedAction.targetLabel)）")
                            .font(.system(size: 10, weight: .medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(tokens.accent)
                }

                Spacer(minLength: 0)
            }

            HStack(spacing: 7) {
                if availableActions.count > 1 {
                    Menu {
                        ForEach(availableActions) { action in
                            Button {
                                selectedAction = action
                            } label: {
                                if action.id == selectedAction.id {
                                    Label(action.title, systemImage: "checkmark")
                                } else {
                                    Label(action.title, systemImage: action.symbolName)
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text("切换动作")
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 8.5, weight: .semibold))
                        }
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(tokens.secondaryText)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Capsule(style: .continuous).fill(tokens.subtleSurface))
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .accessibilityIdentifier("edgedeck.postCaptureConfirm.switchAction")
                }

                Spacer(minLength: 4)

                Button {
                    onCancel()
                } label: {
                    Text("不用了")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(tokens.secondaryText)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 5.5)
                        .background(Capsule(style: .continuous).fill(tokens.subtleSurface))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("edgedeck.postCaptureConfirm.cancel")

                Button {
                    onConfirm(selectedAction)
                } label: {
                    Text("确认交给")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 5.5)
                        .background(Capsule(style: .continuous).fill(tokens.accent))
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("edgedeck.postCaptureConfirm.confirm")
            }
        }
        .padding(13)
        .frame(width: 372)
        .background(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [tokens.shellTop, tokens.shellBottom],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .opacity(0.97)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .stroke(tokens.effectiveHairline.opacity(0.85), lineWidth: 1)
                .allowsHitTesting(false)
        )
        .onHover { hovering in
            onHoverChanged(hovering)
        }
        .task(id: request.mediaURL) {
            guard request.trigger == .screenshot else {
                screenshotThumbnail = nil
                return
            }
            let url = request.mediaURL
            let decoded = await Task.detached(priority: .utility) {
                EdgeScreenshotShelfStore.decodeDownsampledCGImage(from: url, maxPixelSize: 200)
            }.value
            if let decoded {
                screenshotThumbnail = NSImage(
                    cgImage: decoded.cgImage,
                    size: NSSize(width: decoded.cgImage.width, height: decoded.cgImage.height)
                )
            }
        }
    }

    @ViewBuilder
    private var thumbnailPreview: some View {
        if request.trigger == .recording {
            EdgeMediaThumbnailView(url: request.mediaURL, cornerRadius: 8, showPlayBadge: false)
        } else if let screenshotThumbnail {
            Image(nsImage: screenshotThumbnail)
                .resizable()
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
}
