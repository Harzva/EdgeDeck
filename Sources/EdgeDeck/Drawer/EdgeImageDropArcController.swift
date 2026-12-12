import AppKit
import EdgeDeckCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class EdgeImageDropArcController {
    private static let claudeBundleIdentifier = "com.anthropic.claudefordesktop"
    private let screenshotStore: EdgeScreenshotShelfStore
    private let paths: EdgeAppPaths
    private let tagStore: EdgeScreenshotTagStore
    private let isSuppressed: @MainActor () -> Bool
    private var noticePanel: NSPanel?
    private var noticeTask: Task<Void, Never>?
    private var latestDropID: UUID?

    init(
        screenshotStore: EdgeScreenshotShelfStore,
        paths: EdgeAppPaths,
        tagStore: EdgeScreenshotTagStore = .shared,
        isSuppressed: (@MainActor () -> Bool)? = nil
    ) {
        self.screenshotStore = screenshotStore
        self.paths = paths
        self.tagStore = tagStore
        self.isSuppressed = isSuppressed ?? {
            Self.defaultIsSuppressed()
        }
    }

    static func defaultIsSuppressed() -> Bool {
        EdgeScreenshotInternalDragState.shared.isDragging
            || EdgeDrawerController.hasVisibleDrawer(on: .left)
    }

    func surface(for pasteboard: NSPasteboard) -> (any EdgeHoverDropSurface)? {
        guard !isSuppressed() else { return nil }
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
        let quickTags = tagStore.tags
            .prefix(EdgeImageDropArcView.maxQuickTagCount)
            .map(EdgeImageDropQuickTag.init(tag:))
        resetFeedback()
        return EdgeImageDropArcSurface(actions: actions, quickTags: quickTags) { [weak self] action, pasteboard, frame in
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
        // Use the same injected path policy for both promised files and raw PNGs.
        do {
            try paths.ensureMediaDirectory(paths.dropRelayDirectory)
        } catch {
            showNotice(error.localizedDescription, near: frame)
            return false
        }
        let id = UUID()
        latestDropID = id
        let sourceFileURLs = Self.immediateFileURLs(from: pasteboard)
        let accepted = EdgeAppDropPayloadExtractor.extractFromDraggingPasteboard(
            pasteboard,
            relayDirectory: paths.dropRelayDirectory
        ) { [weak self] payload in
            // Start the action after AppKit has finished this drag. File promises were registered above.
            Task { @MainActor [weak self] in
                guard let self else { return }
                let message = await self.execute(
                    action,
                    payload: payload,
                    sourceFileURLs: sourceFileURLs,
                    claude: claude
                )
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

    private static func immediateFileURLs(from pasteboard: NSPasteboard) -> [URL] {
        var result: [URL] = []
        var seen: Set<String> = []

        func append(_ url: URL) {
            let resolved = ((url as NSURL).filePathURL ?? url).standardizedFileURL
            guard resolved.isFileURL,
                  !resolved.hasDirectoryPath,
                  FileManager.default.fileExists(atPath: resolved.path),
                  seen.insert(resolved.path).inserted else { return }
            result.append(resolved)
        }

        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] {
            urls.forEach(append)
        }
        if let legacyPaths = pasteboard.propertyList(forType: EdgePasteboardDropExtractor.legacyFilenamesType) as? [String] {
            for path in legacyPaths where !path.isEmpty {
                append(URL(fileURLWithPath: path))
            }
        }
        return result
    }

    private func execute(
        _ action: EdgeImageDropAction,
        payload: EdgeAppDropPayload,
        sourceFileURLs: [URL],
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

        case let .saveAndTag(tagID, tagName):
            return saveAndTag(
                payload: payload,
                sourceFileURLs: sourceFileURLs,
                tagID: tagID,
                tagName: tagName
            )
        }
    }

    private func saveAndTag(
        payload: EdgeAppDropPayload,
        sourceFileURLs: [URL],
        tagID: String,
        tagName: String
    ) -> String {
        var existingPathsByKey: [String: String] = [:]
        existingPathsByKey.reserveCapacity(screenshotStore.items.count * 2)
        for item in screenshotStore.items {
            let canonical = EdgeScreenshotTagStore.normalizePath(item.url.path)
            existingPathsByKey[canonical] = canonical
            let resolved = EdgeScreenshotTagStore.normalizePath(item.url.resolvingSymlinksInPath().path)
            existingPathsByKey[resolved] = canonical
        }

        var seenKeys: Set<String> = []
        var reusedPaths: [String] = []
        var filesToStage: [URL] = []

        if !sourceFileURLs.isEmpty {
            for (index, sourceURL) in sourceFileURLs.enumerated() {
                let canonical = EdgeScreenshotTagStore.normalizePath(sourceURL.path)
                let resolved = EdgeScreenshotTagStore.normalizePath(sourceURL.resolvingSymlinksInPath().path)
                if let existing = existingPathsByKey[canonical] ?? existingPathsByKey[resolved] {
                    if seenKeys.insert(existing).inserted {
                        reusedPaths.append(existing)
                    }
                } else if seenKeys.insert(canonical).inserted {
                    let stageCandidate = payload.fileURLs.indices.contains(index) ? payload.fileURLs[index] : sourceURL
                    filesToStage.append(stageCandidate)
                }
            }
        } else {
            var files = payload.fileURLs
            if files.isEmpty, let png = payload.normalizedPNGData,
               let staged = EdgeAppDropStaging.stageNormalizedPNG(png, relayDirectory: paths.dropRelayDirectory) {
                files.append(staged)
            }
            for file in files {
                let canonical = EdgeScreenshotTagStore.normalizePath(file.path)
                let resolved = EdgeScreenshotTagStore.normalizePath(file.resolvingSymlinksInPath().path)
                if let existing = existingPathsByKey[canonical] ?? existingPathsByKey[resolved] {
                    if seenKeys.insert(existing).inserted {
                        reusedPaths.append(existing)
                    }
                } else if seenKeys.insert(canonical).inserted {
                    filesToStage.append(file)
                }
            }
        }

        guard !reusedPaths.isEmpty || !filesToStage.isEmpty else {
            return "未能保存拖入的图片"
        }

        var stagedPaths: [String] = []
        if !filesToStage.isEmpty {
            do {
                let saved = try screenshotStore.stageDroppedImageURLs(filesToStage, applyAutoCopy: false)
                stagedPaths = saved.map { EdgeScreenshotTagStore.normalizePath($0.url.path) }
            } catch {
                return "图片保存失败 · \(error.localizedDescription)"
            }
        }

        var targetPaths: [String] = []
        var dedupTargets: Set<String> = []
        for path in reusedPaths + stagedPaths where !path.isEmpty {
            if dedupTargets.insert(path).inserted {
                targetPaths.append(path)
            }
        }
        guard !targetPaths.isEmpty else {
            return "未能保存拖入的图片"
        }

        let tagOutcome = tagStore.addTag(id: tagID, to: targetPaths)
        guard tagOutcome.added > 0 || tagOutcome.existing > 0 else {
            if stagedPaths.isEmpty {
                return "标签「\(tagName)」已不存在"
            }
            return "已保存 \(stagedPaths.count) 张图片，但标签「\(tagName)」已不存在"
        }

        if stagedPaths.isEmpty {
            return "已打标「\(tagName)」· \(targetPaths.count) 张"
        }
        return "已保存并打标「\(tagName)」· \(targetPaths.count) 张"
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
    private let quickTags: [EdgeImageDropQuickTag]
    private let onDrop: DropHandler
    private let hostingView: NSHostingView<EdgeImageDropArcView>
    private var hoveredAction: EdgeImageDropAction?

    var view: NSView { hostingView }
    var size: CGSize { EdgeImageDropArcView.panelSize(for: quickTags) }

    init(
        actions: [EdgeImageDropAction],
        quickTags: [EdgeImageDropQuickTag] = [],
        onDrop: @escaping DropHandler
    ) {
        self.actions = actions
        self.quickTags = Array(quickTags.prefix(EdgeImageDropArcView.maxQuickTagCount))
        self.onDrop = onDrop
        hostingView = NSHostingView(
            rootView: EdgeImageDropArcView(
                actions: actions,
                quickTags: self.quickTags,
                hoveredAction: nil
            )
        )
    }

    func updateDrag(at point: CGPoint) -> Bool {
        let action = action(at: point)
        if hoveredAction != action {
            hoveredAction = action
            hostingView.rootView = EdgeImageDropArcView(
                actions: actions,
                quickTags: quickTags,
                hoveredAction: action
            )
        }
        return action != nil
    }

    func performDrop(_ pasteboard: NSPasteboard, at point: CGPoint) -> Bool {
        guard let action = action(at: point) else { return false }
        return onDrop(action, pasteboard, hostingView.window?.frame ?? .zero)
    }

    private func action(at point: CGPoint) -> EdgeImageDropAction? {
        if let wedgeAction = actions.first(where: { EdgeImageDropArcView.path(for: $0, in: size).contains(point) }) {
            return wedgeAction
        }
        for (index, tag) in quickTags.enumerated() {
            if EdgeImageDropArcView.tagPillRect(at: index, totalCount: quickTags.count).contains(point) {
                return tag.action
            }
        }
        return nil
    }
}
