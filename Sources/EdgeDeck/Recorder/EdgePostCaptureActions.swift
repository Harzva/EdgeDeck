import AppKit
import Combine
import EdgeDeckCore
import Foundation

// MARK: - Trigger & Target Presets

public enum EdgePostCaptureTrigger: String, Codable, CaseIterable, Identifiable, Sendable {
    case recording
    case screenshot

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .recording: return "录屏"
        case .screenshot: return "截图"
        }
    }

    public var shortLabel: String {
        switch self {
        case .recording: return "录后动作"
        case .screenshot: return "截图后动作"
        }
    }
}

public enum EdgePostCaptureTargetPreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case antigravity
    case codex
    case claude
    case cursor
    case gemini
    case botStudio
    case customApp

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .antigravity: return "Antigravity（反重力）"
        case .codex: return "Codex"
        case .claude: return "Claude"
        case .cursor: return "Cursor"
        case .gemini: return "Gemini"
        case .botStudio: return "Bot Studio"
        case .customApp: return "自定义应用"
        }
    }

    public var shortName: String {
        switch self {
        case .antigravity: return "Antigravity"
        case .codex: return "Codex"
        case .claude: return "Claude"
        case .cursor: return "Cursor"
        case .gemini: return "Gemini"
        case .botStudio: return "Bot Studio"
        case .customApp: return "自定义应用"
        }
    }

    public var defaultSymbolName: String {
        switch self {
        case .antigravity: return "wand.and.stars"
        case .codex: return "chevron.left.forwardslash.chevron.right"
        case .claude: return "sparkles"
        case .cursor: return "cursorarrow.rays"
        case .gemini: return "sparkle"
        case .botStudio: return "cpu"
        case .customApp: return "app.badge"
        }
    }

    @MainActor
    public func resolveDescriptor(
        customAppPath: String? = nil,
        customAppName: String? = nil
    ) -> EdgeAppDropTargetDescriptor? {
        let fm = FileManager.default
        let homeApps = fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
        let appDirs = [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            homeApps,
        ]

        func existingApp(
            paths: [String],
            bundleID: String?,
            fallbackName: String,
            id: String
        ) -> EdgeAppDropTargetDescriptor? {
            for rawPath in paths {
                let stdPath = URL(fileURLWithPath: rawPath).standardizedFileURL.path
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: stdPath, isDirectory: &isDir), isDir.boolValue {
                    let resolvedBundleID = Bundle(url: URL(fileURLWithPath: stdPath))?.bundleIdentifier ?? bundleID
                    return EdgeAppDropTargetDescriptor(
                        id: id,
                        appName: fallbackName,
                        appPath: stdPath,
                        bundleIdentifier: resolvedBundleID
                    )
                }
            }
            if let bundleID,
               let wsURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                return EdgeAppDropTargetDescriptor(
                    id: id,
                    appName: fallbackName,
                    appPath: wsURL.standardizedFileURL.path,
                    bundleIdentifier: bundleID
                )
            }
            return nil
        }

        switch self {
        case .antigravity:
            return existingApp(
                paths: [
                    "/Applications/Antigravity.app",
                    homeApps.appendingPathComponent("Antigravity.app").path,
                ],
                bundleID: EdgeAntigravityFlowHandoff.antigravityBundleIdentifier,
                fallbackName: "Antigravity",
                id: "antigravity"
            )

        case .codex:
            if let resolved = EdgeMultiHomeAgentService.resolveCodexDesktopBundle(
                appDirs: appDirs,
                useWorkspaceFallback: true
            ) {
                return EdgeAppDropTargetDescriptor(
                    id: "codex",
                    appName: "Codex",
                    appPath: resolved.path,
                    bundleIdentifier: resolved.bundleID ?? "com.openai.codex"
                )
            }
            return nil

        case .claude:
            return existingApp(
                paths: [
                    "/Applications/Claude.app",
                    homeApps.appendingPathComponent("Claude.app").path,
                ],
                bundleID: "com.anthropic.claudefordesktop",
                fallbackName: "Claude",
                id: "claude"
            )

        case .cursor:
            return existingApp(
                paths: [
                    "/Applications/Cursor.app",
                    homeApps.appendingPathComponent("Cursor.app").path,
                ],
                bundleID: "com.todesktop.230313mzl4w4u92",
                fallbackName: "Cursor",
                id: "cursor"
            )

        case .gemini:
            return existingApp(
                paths: [
                    "/Applications/Gemini.app",
                    homeApps.appendingPathComponent("Gemini.app").path,
                ],
                bundleID: "com.google.GeminiMacOS",
                fallbackName: "Gemini",
                id: "gemini"
            )

        case .botStudio:
            return existingApp(
                paths: [
                    homeApps.appendingPathComponent("Bot Studio.app").path,
                    "/Applications/Bot Studio.app",
                ],
                bundleID: "app.openbot.desktop",
                fallbackName: "Bot Studio",
                id: "bot-studio"
            )

        case .customApp:
            guard let raw = customAppPath?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty else {
                return nil
            }
            let url = URL(fileURLWithPath: raw).standardizedFileURL
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
                return nil
            }
            let stem = url.deletingPathExtension().lastPathComponent
            let trimmedName = customAppName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let resolvedName = trimmedName.isEmpty ? (stem.isEmpty ? "自定义应用" : stem) : trimmedName
            let bid = Bundle(url: url)?.bundleIdentifier
            return EdgeAppDropTargetDescriptor(
                id: "custom-\(stem.lowercased())",
                appName: resolvedName,
                appPath: url.path,
                bundleIdentifier: bid
            )
        }
    }
}

// MARK: - Action & Request Models

public struct EdgePostCaptureAction: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public var title: String
    public var subtitle: String
    public var symbolName: String
    public var trigger: EdgePostCaptureTrigger
    public var targetPreset: EdgePostCaptureTargetPreset
    public var customAppPath: String?
    public var customAppName: String?
    public var promptTemplate: String
    public var preferCleanedVideo: Bool
    public var isBuiltIn: Bool

    public init(
        id: String,
        title: String,
        subtitle: String = "",
        symbolName: String,
        trigger: EdgePostCaptureTrigger,
        targetPreset: EdgePostCaptureTargetPreset,
        customAppPath: String? = nil,
        customAppName: String? = nil,
        promptTemplate: String,
        preferCleanedVideo: Bool = true,
        isBuiltIn: Bool = false
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.symbolName = symbolName
        self.trigger = trigger
        self.targetPreset = targetPreset
        self.customAppPath = customAppPath
        self.customAppName = customAppName
        self.promptTemplate = promptTemplate
        self.preferCleanedVideo = preferCleanedVideo
        self.isBuiltIn = isBuiltIn
    }

    public var targetLabel: String {
        guard targetPreset == .customApp else {
            return targetPreset.shortName
        }
        let trimmed = customAppName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty { return trimmed }
        if let customAppPath, !customAppPath.isEmpty {
            let stem = URL(fileURLWithPath: customAppPath).deletingPathExtension().lastPathComponent
            if !stem.isEmpty { return stem }
        }
        return "自定义应用"
    }

    nonisolated public static let builtInRecordingAntigravityFlowID = "builtin.recording.antigravity-flow"
    nonisolated public static let builtInRecordingCodexID = "builtin.recording.codex"
    nonisolated public static let builtInScreenshotAntigravityID = "builtin.screenshot.antigravity"
    nonisolated public static let builtInScreenshotCodexID = "builtin.screenshot.codex"

    nonisolated public static func builtInDefaults() -> [EdgePostCaptureAction] {
        [
            EdgePostCaptureAction(
                id: builtInRecordingAntigravityFlowID,
                title: "交给反重力",
                subtitle: "将录屏和可编辑的分析提示交给 Antigravity",
                symbolName: "wand.and.stars",
                trigger: .recording,
                targetPreset: .antigravity,
                promptTemplate: """
                请查看这段录屏并协助处理：

                参考视频（{{version_label}}）：{{path}}
                {{meta_line}}
                {{fallback_line}}

                补充要求（如分析镜头、复盘操作步骤、提取界面问题或拟定创作方案）：
                """,
                preferCleanedVideo: true,
                isBuiltIn: true
            ),
            EdgePostCaptureAction(
                id: builtInRecordingCodexID,
                title: "交给 Codex",
                subtitle: "将录屏与描述填入 Codex 输入框",
                symbolName: "chevron.left.forwardslash.chevron.right",
                trigger: .recording,
                targetPreset: .codex,
                promptTemplate: """
                请查看这段录屏并协助处理：

                参考视频（{{version_label}}）：{{path}}
                {{meta_line}}
                {{fallback_line}}

                补充要求（如复盘操作步骤/提取内容/排查界面问题可直接写在这里）：
                """,
                preferCleanedVideo: true,
                isBuiltIn: true
            ),
            EdgePostCaptureAction(
                id: builtInScreenshotAntigravityID,
                title: "交给反重力",
                subtitle: "将截图路径与提示词填入 Antigravity",
                symbolName: "sparkles",
                trigger: .screenshot,
                targetPreset: .antigravity,
                promptTemplate: """
                请查看这张截图并协助处理：

                截图路径：{{path}}
                {{meta_line}}

                补充要求（如视觉复刻/分析页面/提取内容可直接写在这里）：
                """,
                preferCleanedVideo: false,
                isBuiltIn: true
            ),
            EdgePostCaptureAction(
                id: builtInScreenshotCodexID,
                title: "交给 Codex",
                subtitle: "将截图路径与提示词填入 Codex",
                symbolName: "chevron.left.forwardslash.chevron.right",
                trigger: .screenshot,
                targetPreset: .codex,
                promptTemplate: """
                请查看这张截图并协助处理：

                截图路径：{{path}}
                {{meta_line}}

                补充要求（如排查报错/按图修改代码/实现界面可直接写在这里）：
                """,
                preferCleanedVideo: false,
                isBuiltIn: true
            ),
        ]
    }
}

public struct EdgePostCaptureRequest: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let trigger: EdgePostCaptureTrigger
    public let mediaURL: URL
    public let sourceURL: URL
    public let isCleanedVersion: Bool
    public let displayTitle: String
    public let metaSummary: String
    public let cleanupFallbackNote: String?

    public init(
        id: UUID = UUID(),
        trigger: EdgePostCaptureTrigger,
        mediaURL: URL,
        sourceURL: URL,
        isCleanedVersion: Bool,
        displayTitle: String,
        metaSummary: String,
        cleanupFallbackNote: String? = nil
    ) {
        self.id = id
        self.trigger = trigger
        self.mediaURL = mediaURL.standardizedFileURL
        self.sourceURL = sourceURL.standardizedFileURL
        self.isCleanedVersion = isCleanedVersion
        self.displayTitle = displayTitle
        self.metaSummary = metaSummary
        self.cleanupFallbackNote = cleanupFallbackNote
    }

    public static func recording(
        item: EdgeRecordingItem,
        videoURL: URL,
        isCleanedVersion: Bool,
        cleanupFallbackNote: String? = nil
    ) -> EdgePostCaptureRequest {
        var metaParts: [String] = []
        let trimmedTitle = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedTitle.isEmpty {
            metaParts.append(trimmedTitle)
        }
        if !item.formattedDuration.isEmpty {
            metaParts.append(item.formattedDuration)
        }
        if !item.formattedDimensions.isEmpty {
            metaParts.append(item.formattedDimensions)
        }
        return EdgePostCaptureRequest(
            trigger: .recording,
            mediaURL: videoURL,
            sourceURL: item.videoURL,
            isCleanedVersion: isCleanedVersion,
            displayTitle: trimmedTitle.isEmpty ? videoURL.lastPathComponent : trimmedTitle,
            metaSummary: metaParts.joined(separator: " · "),
            cleanupFallbackNote: cleanupFallbackNote
        )
    }

    public static func screenshot(item: EdgeScreenshotItem) -> EdgePostCaptureRequest {
        var metaParts: [String] = []
        if item.pixelWidth > 0, item.pixelHeight > 0 {
            metaParts.append("\(item.pixelWidth)×\(item.pixelHeight)")
        }
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB]
        formatter.countStyle = .file
        metaParts.append(formatter.string(fromByteCount: max(0, item.fileSizeBytes)))
        return EdgePostCaptureRequest(
            trigger: .screenshot,
            mediaURL: item.url,
            sourceURL: item.url,
            isCleanedVersion: false,
            displayTitle: item.filename,
            metaSummary: metaParts.joined(separator: " · "),
            cleanupFallbackNote: nil
        )
    }

    nonisolated public func renderPrompt(template: String) -> String {
        let trimmedTemplate = template.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTemplate.isEmpty else { return "" }

        let versionLabel: String = switch trigger {
        case .recording: isCleanedVersion ? "净版" : "原录屏"
        case .screenshot: "截图"
        }
        let trimmedMeta = metaSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        let metaLine: String = if trimmedMeta.isEmpty {
            ""
        } else {
            trigger == .recording ? "视频信息：\(trimmedMeta)" : "截图信息：\(trimmedMeta)"
        }
        let trimmedFallback = cleanupFallbackNote?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let fallbackLine = trimmedFallback.isEmpty ? "" : "净屏备注：\(trimmedFallback)"

        var rendered = trimmedTemplate
            .replacingOccurrences(of: "{{path}}", with: mediaURL.standardizedFileURL.path)
            .replacingOccurrences(of: "{{version_label}}", with: versionLabel)
            .replacingOccurrences(of: "{{title}}", with: displayTitle)
            .replacingOccurrences(of: "{{meta}}", with: trimmedMeta)
            .replacingOccurrences(of: "{{meta_line}}", with: metaLine)
            .replacingOccurrences(of: "{{fallback_note}}", with: trimmedFallback)
            .replacingOccurrences(of: "{{fallback_line}}", with: fallbackLine)

        let rawLines = rendered.components(separatedBy: .newlines)
        var cleanedLines: [String] = []
        var blankRun = 0
        for line in rawLines {
            let trimmedLine = line.trimmingCharacters(in: .whitespaces)
            if trimmedLine.isEmpty {
                blankRun += 1
                if blankRun <= 1 && !cleanedLines.isEmpty {
                    cleanedLines.append("")
                }
            } else {
                blankRun = 0
                cleanedLines.append(line)
            }
        }
        while cleanedLines.last?.isEmpty == true {
            cleanedLines.removeLast()
        }
        rendered = cleanedLines.joined(separator: "\n")
        return rendered
    }
}

// MARK: - Persistent Store

@MainActor
public final class EdgePostCaptureActionStore: ObservableObject {
    public static let shared = EdgePostCaptureActionStore()

    nonisolated public static let customActionsKey = "EdgeDeck.postCaptureCustomActions.v1"
    nonisolated public static let selectedRecordingKey = "EdgeDeck.selectedRecordingPostActionID.v1"
    nonisolated public static let selectedScreenshotKey = "EdgeDeck.selectedScreenshotPostActionID.v1"

    @Published public private(set) var customActions: [EdgePostCaptureAction] = []
    @Published public private(set) var selectedRecordingActionID: String?
    @Published public private(set) var selectedScreenshotActionID: String?

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.customActionsKey),
           let decoded = try? JSONDecoder().decode([EdgePostCaptureAction].self, from: data) {
            self.customActions = decoded.map { item in
                var copy = item
                copy.isBuiltIn = false
                return copy
            }
        } else {
            self.customActions = []
        }

        if defaults.object(forKey: Self.selectedRecordingKey) != nil {
            let raw = defaults.string(forKey: Self.selectedRecordingKey) ?? ""
            self.selectedRecordingActionID = raw.isEmpty ? nil : raw
        } else if defaults.bool(forKey: EdgeAntigravityFlowHandoff.autoHandoffUserDefaultsKey) {
            self.selectedRecordingActionID = EdgePostCaptureAction.builtInRecordingAntigravityFlowID
        } else {
            self.selectedRecordingActionID = nil
        }

        if defaults.object(forKey: Self.selectedScreenshotKey) != nil {
            let raw = defaults.string(forKey: Self.selectedScreenshotKey) ?? ""
            self.selectedScreenshotActionID = raw.isEmpty ? nil : raw
        } else {
            self.selectedScreenshotActionID = nil
        }

        sanitizeSelections()
    }

    public func actions(for trigger: EdgePostCaptureTrigger) -> [EdgePostCaptureAction] {
        let builtIns = EdgePostCaptureAction.builtInDefaults().filter { $0.trigger == trigger }
        let customs = customActions.filter { $0.trigger == trigger }
        return builtIns + customs
    }

    public func selectedActionID(for trigger: EdgePostCaptureTrigger) -> String? {
        switch trigger {
        case .recording: return selectedRecordingActionID
        case .screenshot: return selectedScreenshotActionID
        }
    }

    public func selectedAction(for trigger: EdgePostCaptureTrigger) -> EdgePostCaptureAction? {
        guard let id = selectedActionID(for: trigger) else { return nil }
        return actions(for: trigger).first(where: { $0.id == id })
    }

    public func selectAction(id: String?, for trigger: EdgePostCaptureTrigger) {
        let validated: String?
        if let id, !id.isEmpty, actions(for: trigger).contains(where: { $0.id == id }) {
            validated = id
        } else {
            validated = nil
        }
        switch trigger {
        case .recording:
            selectedRecordingActionID = validated
            defaults.set(validated ?? "", forKey: Self.selectedRecordingKey)
        case .screenshot:
            selectedScreenshotActionID = validated
            defaults.set(validated ?? "", forKey: Self.selectedScreenshotKey)
        }
    }

    @discardableResult
    public func addCustomAction(
        _ action: EdgePostCaptureAction,
        selectImmediately: Bool = true
    ) -> EdgePostCaptureAction {
        var sanitized = action
        sanitized.isBuiltIn = false
        customActions.removeAll { $0.id == sanitized.id }
        customActions.append(sanitized)
        persistCustomActions()
        if selectImmediately {
            selectAction(id: sanitized.id, for: sanitized.trigger)
        }
        return sanitized
    }

    public func deleteCustomAction(id: String) {
        let hadItem = customActions.contains { $0.id == id }
        guard hadItem else { return }
        customActions.removeAll { $0.id == id }
        persistCustomActions()
        if selectedRecordingActionID == id {
            selectAction(id: nil, for: .recording)
        }
        if selectedScreenshotActionID == id {
            selectAction(id: nil, for: .screenshot)
        }
    }

    private func sanitizeSelections() {
        if let recID = selectedRecordingActionID,
           !actions(for: .recording).contains(where: { $0.id == recID }) {
            selectedRecordingActionID = nil
        }
        if let shotID = selectedScreenshotActionID,
           !actions(for: .screenshot).contains(where: { $0.id == shotID }) {
            selectedScreenshotActionID = nil
        }
    }

    private func persistCustomActions() {
        if let data = try? JSONEncoder().encode(customActions) {
            defaults.set(data, forKey: Self.customActionsKey)
        }
    }
}

// MARK: - Coordinator (Always Confirms Before Delivering Auto Actions)

@MainActor
final class EdgePostCaptureActionCoordinator: ObservableObject {
    static let shared = EdgePostCaptureActionCoordinator()

    struct Feedback: Equatable {
        let id: UUID
        let message: String
        let tone: String

        init(id: UUID = UUID(), message: String, tone: String) {
            self.id = id
            self.message = message
            self.tone = tone
        }
    }

    typealias ConfirmPresenter = @MainActor (
        EdgePostCaptureRequest,
        EdgePostCaptureAction,
        [EdgePostCaptureAction],
        @escaping @MainActor (EdgePostCaptureAction) -> Void,
        @escaping @MainActor () -> Void
    ) -> Void
    typealias TargetResolver = @MainActor (EdgePostCaptureAction) -> EdgeAppDropTargetDescriptor?
    typealias Deliverer = @MainActor (EdgeAppDropPayload, EdgeAppDropTargetDescriptor) async -> EdgeAppDropDeliveryOutcome

    private struct PendingRecording {
        let item: EdgeRecordingItem
        let action: EdgePostCaptureAction
        let skipConfirmation: Bool
    }

    @Published private(set) var armedSourcePaths: Set<String> = []
    @Published private(set) var deliveringSourcePath: String?
    @Published private(set) var lastFeedback: Feedback?

    private let store: EdgePostCaptureActionStore
    private let cleanupCenter: EdgeRecordingCleanupCenter
    private let confirmPresenter: ConfirmPresenter
    private let targetResolver: TargetResolver
    private let deliverer: Deliverer
    private var pendingRecordings: [String: PendingRecording] = [:]
    private var cleanupObserverID: UUID?

    init(
        store: EdgePostCaptureActionStore = .shared,
        cleanupCenter: EdgeRecordingCleanupCenter = .shared,
        confirmPresenter: @escaping ConfirmPresenter = { request, initialAction, availableActions, onConfirm, onCancel in
            EdgePostCaptureConfirmController.shared.present(
                request: request,
                initialAction: initialAction,
                availableActions: availableActions,
                onConfirm: onConfirm,
                onCancel: onCancel
            )
        },
        targetResolver: @escaping TargetResolver = { action in
            action.targetPreset.resolveDescriptor(
                customAppPath: action.customAppPath,
                customAppName: action.customAppName
            )
        },
        deliverer: @escaping Deliverer = { payload, target in
            await EdgeAppDropRelay.deliver(payload: payload, to: target)
        }
    ) {
        self.store = store
        self.cleanupCenter = cleanupCenter
        self.confirmPresenter = confirmPresenter
        self.targetResolver = targetResolver
        self.deliverer = deliverer
        self.cleanupObserverID = cleanupCenter.addCompletionObserver { [weak self] source, result in
            self?.handleCleanupCompleted(source: source, result: result)
        }
    }

    func isArmedForCleanup(_ sourceURL: URL) -> Bool {
        armedSourcePaths.contains(sourceURL.standardizedFileURL.path)
    }

    func handleRecordingFinished(item: EdgeRecordingItem, autoCleanEnabled: Bool) {
        guard let action = store.selectedAction(for: .recording) else { return }
        if autoCleanEnabled && action.preferCleanedVideo {
            let key = item.videoURL.standardizedFileURL.path
            pendingRecordings[key] = PendingRecording(item: item, action: action, skipConfirmation: false)
            armedSourcePaths.insert(key)
            return
        }
        let request = EdgePostCaptureRequest.recording(
            item: item,
            videoURL: item.videoURL,
            isCleanedVersion: false
        )
        presentConfirmation(request: request, action: action)
    }

    func armManualAfterCleanup(item: EdgeRecordingItem, action: EdgePostCaptureAction) {
        let key = item.videoURL.standardizedFileURL.path
        pendingRecordings[key] = PendingRecording(item: item, action: action, skipConfirmation: true)
        armedSourcePaths.insert(key)
    }

    func handleNewScreenshotsDetected(_ newItems: [EdgeScreenshotItem]) {
        guard let latest = newItems.first,
              let action = store.selectedAction(for: .screenshot) else {
            return
        }
        let request = EdgePostCaptureRequest.screenshot(item: latest)
        presentConfirmation(request: request, action: action)
    }

    private func handleCleanupCompleted(source: URL, result: Result<URL, Error>) {
        let key = source.standardizedFileURL.path
        guard armedSourcePaths.remove(key) != nil,
              let pending = pendingRecordings.removeValue(forKey: key) else {
            return
        }

        let request: EdgePostCaptureRequest
        switch result {
        case let .success(cleanedURL):
            request = EdgePostCaptureRequest.recording(
                item: pending.item,
                videoURL: cleanedURL,
                isCleanedVersion: true
            )
        case let .failure(error):
            request = EdgePostCaptureRequest.recording(
                item: pending.item,
                videoURL: pending.item.videoURL,
                isCleanedVersion: false,
                cleanupFallbackNote: "自动净屏未能直接裁切（\(error.localizedDescription)），已先交付原录屏，请先裁切或直接抽帧处理"
            )
        }

        if pending.skipConfirmation {
            Task { @MainActor [weak self] in
                guard let self else { return }
                _ = await self.execute(action: pending.action, request: request)
            }
        } else {
            presentConfirmation(request: request, action: pending.action)
        }
    }

    private func presentConfirmation(request: EdgePostCaptureRequest, action: EdgePostCaptureAction) {
        let allActions = store.actions(for: request.trigger)
        let available = allActions.isEmpty ? [action] : allActions
        confirmPresenter(
            request,
            action,
            available,
            { [weak self] chosenAction in
                Task { @MainActor [weak self] in
                    _ = await self?.execute(action: chosenAction, request: request)
                }
            },
            { [weak self] in
                self?.lastFeedback = Feedback(message: "已跳过本次「\(action.title)」", tone: "info")
            }
        )
    }

    @discardableResult
    func execute(
        action: EdgePostCaptureAction,
        request: EdgePostCaptureRequest
    ) async -> EdgeAppDropDeliveryOutcome {
        let sourceKey = request.sourceURL.standardizedFileURL.path
        deliveringSourcePath = sourceKey
        defer {
            if deliveringSourcePath == sourceKey {
                deliveringSourcePath = nil
            }
        }

        guard let target = targetResolver(action) else {
            let outcome: EdgeAppDropDeliveryOutcome = .failed(
                message: "未找到 \(action.targetLabel)，请确认应用已安装或在动作设置中重新指定"
            )
            lastFeedback = Feedback(message: outcome.statusMessage, tone: "error")
            return outcome
        }

        let renderedPrompt = request.renderPrompt(template: action.promptTemplate)
        let payload: EdgeAppDropPayload = renderedPrompt.isEmpty
            ? EdgeAppDropPayload(fileURLs: [request.mediaURL])
            : EdgeAppDropPayload(strings: [renderedPrompt])

        let outcome = await deliverer(payload, target)
        switch outcome {
        case .delivered:
            let suffix = renderedPrompt.isEmpty ? "（已直传文件）" : "（可直接回车或补充要求）"
            lastFeedback = Feedback(
                message: "已唤醒 \(target.appName) 并执行「\(action.title)」\(suffix)",
                tone: "ok"
            )
        case .copiedNeedsManualPaste:
            lastFeedback = Feedback(
                message: "已唤醒 \(target.appName) 并复制内容，请按 ⌘V 粘贴（开启辅助功能可自动粘贴）",
                tone: "warn"
            )
        case let .failed(msg):
            lastFeedback = Feedback(message: msg, tone: "error")
        }
        return outcome
    }
}
