import AppKit
import EdgeDeckCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class EdgeImageDropArcController {
    private static let claudeBundleIdentifier = "com.anthropic.claudefordesktop"
    private let screenshotStore: EdgeScreenshotShelfStore
    private let paths: EdgeAppPaths
    private var noticePanel: NSPanel?
    private var noticeTask: Task<Void, Never>?
    private var latestDropID: UUID?

    init(screenshotStore: EdgeScreenshotShelfStore, paths: EdgeAppPaths) {
        self.screenshotStore = screenshotStore
        self.paths = paths
    }

    func surface(for pasteboard: NSPasteboard) -> (any EdgeHoverDropSurface)? {
        guard Self.offersImageActions(for: pasteboard) else { return nil }
        let target = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.claudeBundleIdentifier).map {
            EdgeAppDropTargetDescriptor(
                id: Self.claudeBundleIdentifier,
                appName: "Claude",
                appPath: $0.path,
                bundleIdentifier: Self.claudeBundleIdentifier
            )
        }
        let actions: [EdgeImageDropAction] = target == nil ? [.saveImage] : [.saveImage, .attachToClaude]
        resetFeedback()
        return EdgeImageDropArcSurface(actions: actions) { [weak self] action, pasteboard, frame in
            self?.receive(pasteboard, action: action, claude: target, near: frame) ?? false
        }
    }

    func resetFeedback() {
        latestDropID = nil
        hideNotice()
    }

    // Use type and filename metadata during hover. The drag source may defer the actual image until drop.
    static func offersImageActions(for pasteboard: NSPasteboard) -> Bool {
        if let promises = pasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self], options: nil)
            as? [NSFilePromiseReceiver], !promises.isEmpty {
            return promises.allSatisfy { receiver in
                receiver.fileTypes.allSatisfy { identifier in
                    guard let type = UTType(identifier) else { return EdgeAppDropStaging.isImageExtension(identifier) }
                    return type.conforms(to: .image) || type == .data || type == .item || type == .content
                }
            }
        }

        var files = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if let paths = pasteboard.propertyList(forType: EdgePasteboardDropExtractor.legacyFilenamesType) as? [String] {
            files.append(contentsOf: paths.filter { !$0.isEmpty }.map { URL(fileURLWithPath: $0) })
        }
        if !files.isEmpty {
            return files.allSatisfy { !$0.hasDirectoryPath && EdgeAppDropStaging.isImageExtension($0.pathExtension) }
        }
        return pasteboard.types?.contains { UTType($0.rawValue)?.conforms(to: .image) == true } == true
    }

    private func receive(
        _ pasteboard: NSPasteboard,
        action: EdgeImageDropAction,
        claude: EdgeAppDropTargetDescriptor?,
        near frame: CGRect
    ) -> Bool {
        let id = UUID()
        latestDropID = id
        let accepted = EdgeAppDropPayloadExtractor.extractFromDraggingPasteboard(
            pasteboard,
            relayDirectory: paths.dropRelayDirectory
        ) { [weak self] payload in
            // Start the action after AppKit has finished this drag. File promises were registered above.
            Task { @MainActor [weak self] in
                guard let self else { return }
                let message = await self.execute(action, payload: payload, claude: claude)
                if self.latestDropID == id {
                    self.showNotice(message, near: frame)
                }
            }
        }
        if !accepted {
            showNotice("未能读取拖入的图片", near: frame)
        }
        return accepted
    }

    private func execute(
        _ action: EdgeImageDropAction,
        payload: EdgeAppDropPayload,
        claude: EdgeAppDropTargetDescriptor?
    ) async -> String {
        guard payload.hasImages, !payload.hasNonImageFiles else {
            return "未收到可处理的图片"
        }

        switch action {
        case .saveImage:
            var files = payload.fileURLs
            if files.isEmpty, let png = payload.normalizedPNGData,
               let staged = EdgeAppDropStaging.stageNormalizedPNG(png, relayDirectory: paths.dropRelayDirectory) {
                files.append(staged)
            }
            do {
                let saved = try screenshotStore.stageDroppedImageURLs(files, applyAutoCopy: false)
                switch saved.count {
                case 0: return "未能保存拖入的图片"
                case 1: return "已保存到图片架 · \(saved[0].filename)"
                default: return "已保存 \(saved.count) 张图片到图片架"
                }
            } catch {
                return "图片保存失败 · \(error.localizedDescription)"
            }
        case .attachToClaude:
            guard let claude else { return "找不到 Claude" }
            let outcome = await EdgeAppDropRelay.deliver(payload: payload, to: claude)
            switch outcome {
            case .delivered:
                return "已向 Claude 发出粘贴操作，请在输入框确认附件"
            case .copiedNeedsManualPaste:
                return "图片已复制，请在 Claude 输入框按 ⌘V"
            case .failed(let message):
                return message
            }
        }
    }

    private func showNotice(_ message: String, near anchor: CGRect) {
        hideNotice()
        let size = CGSize(width: 320, height: 64)
        let screen = NSScreen.screens.first { $0.frame.contains(CGPoint(x: anchor.midX, y: anchor.midY)) }
        let available = screen?.visibleFrame ?? anchor.insetBy(dx: -size.width, dy: -size.height)
        let frame = CGRect(
            x: max(available.minX, min(anchor.minX + 12, available.maxX - size.width)),
            y: max(available.minY, min(anchor.midY - size.height / 2, available.maxY - size.height)),
            width: size.width,
            height: size.height
        )
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.contentView = NSHostingView(rootView: EdgeImageDropNoticeView(message: message))
        panel.orderFrontRegardless()
        noticePanel = panel
        noticeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            self?.hideNotice()
        }
    }

    private func hideNotice() {
        noticeTask?.cancel()
        noticeTask = nil
        noticePanel?.orderOut(nil)
        noticePanel = nil
    }
}

@MainActor
final class EdgeImageDropArcSurface: EdgeHoverDropSurface {
    typealias DropHandler = @MainActor (EdgeImageDropAction, NSPasteboard, CGRect) -> Bool

    private let actions: [EdgeImageDropAction]
    private let onDrop: DropHandler
    private let hostingView: NSHostingView<EdgeImageDropArcView>
    private var hoveredAction: EdgeImageDropAction?

    var view: NSView { hostingView }
    var size: CGSize { EdgeImageDropArcView.panelSize }

    init(actions: [EdgeImageDropAction], onDrop: @escaping DropHandler) {
        self.actions = actions
        self.onDrop = onDrop
        hostingView = NSHostingView(rootView: EdgeImageDropArcView(actions: actions, hoveredAction: nil))
    }

    func updateDrag(at point: CGPoint) -> Bool {
        let action = action(at: point)
        if hoveredAction != action {
            hoveredAction = action
            hostingView.rootView = EdgeImageDropArcView(actions: actions, hoveredAction: action)
        }
        return action != nil
    }

    func performDrop(_ pasteboard: NSPasteboard, at point: CGPoint) -> Bool {
        guard let action = action(at: point) else { return false }
        return onDrop(action, pasteboard, hostingView.window?.frame ?? .zero)
    }

    private func action(at point: CGPoint) -> EdgeImageDropAction? {
        actions.first { EdgeImageDropArcView.path(for: $0, in: size).contains(point) }
    }
}
