import AppKit
import Combine
import EdgeDeckCore
import Foundation

/// Coordinates foreground handoff of finished recordings (or cleaned *_净版.mp4)
/// into Antigravity.app using an editable, application-neutral review prompt.
@MainActor
final class EdgeAntigravityFlowHandoff: ObservableObject {
    static let shared = EdgeAntigravityFlowHandoff()

    nonisolated static let autoHandoffUserDefaultsKey = "EdgeDeck.autoSendRecordingToAntigravityFlow"
    nonisolated static let antigravityBundleIdentifier = "com.google.antigravity"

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

    typealias TargetResolver = @MainActor () -> EdgeAppDropTargetDescriptor?
    typealias Deliverer = @MainActor (EdgeAppDropPayload, EdgeAppDropTargetDescriptor) async -> EdgeAppDropDeliveryOutcome

    @Published private(set) var armedSourcePaths: Set<String> = []
    @Published private(set) var deliveringSourcePath: String?
    @Published private(set) var lastFeedback: Feedback?

    private var pendingItemsBySourcePath: [String: EdgeRecordingItem] = [:]
    private let cleanupCenter: EdgeRecordingCleanupCenter
    private let targetResolver: TargetResolver
    private let deliverer: Deliverer
    private var cleanupObserverID: UUID?

    init(
        cleanupCenter: EdgeRecordingCleanupCenter = .shared,
        targetResolver: @escaping TargetResolver = EdgeAntigravityFlowHandoff.defaultResolveAntigravityTarget,
        deliverer: @escaping Deliverer = { payload, target in
            await EdgeAppDropRelay.deliver(payload: payload, to: target)
        }
    ) {
        self.cleanupCenter = cleanupCenter
        self.targetResolver = targetResolver
        self.deliverer = deliverer
        self.cleanupObserverID = cleanupCenter.addCompletionObserver { [weak self] source, result in
            self?.handleCleanupCompleted(source: source, result: result)
        }
    }

    static func defaultResolveAntigravityTarget() -> EdgeAppDropTargetDescriptor? {
        let fm = FileManager.default
        var candidates: [String] = [
            "/Applications/Antigravity.app",
            fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications/Antigravity.app").path,
        ]
        if let workspaceURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: antigravityBundleIdentifier) {
            candidates.append(workspaceURL.path)
        }
        for rawPath in candidates {
            let stdPath = URL(fileURLWithPath: rawPath).standardizedFileURL.path
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: stdPath, isDirectory: &isDir), isDir.boolValue {
                return EdgeAppDropTargetDescriptor(
                    id: "antigravity",
                    appName: "Antigravity",
                    appPath: stdPath,
                    bundleIdentifier: antigravityBundleIdentifier
                )
            }
        }
        return nil
    }

    nonisolated static func buildPrompt(
        videoURL: URL,
        isCleanedVersion: Bool,
        sourceTitle: String?,
        durationText: String?,
        dimensionsText: String?,
        cleanupFallbackNote: String? = nil
    ) -> String {
        let versionLabel = isCleanedVersion ? "净版" : "原录屏"
        var metaParts: [String] = []
        if let sourceTitle, !sourceTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            metaParts.append(sourceTitle.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if let durationText, !durationText.isEmpty {
            metaParts.append(durationText)
        }
        if let dimensionsText, !dimensionsText.isEmpty {
            metaParts.append(dimensionsText)
        }

        var lines: [String] = [
            "请查看这段录屏并协助处理：",
            "",
            "参考视频（\(versionLabel)）：\(videoURL.standardizedFileURL.path)",
        ]
        if !metaParts.isEmpty {
            lines.append("视频信息：\(metaParts.joined(separator: " · "))")
        }
        if let cleanupFallbackNote, !cleanupFallbackNote.isEmpty {
            lines.append("净屏备注：\(cleanupFallbackNote)")
        }
        lines.append(contentsOf: [
            "",
            "补充要求（如分析镜头、复盘操作步骤、提取界面问题或拟定创作方案）：",
        ])
        return lines.joined(separator: "\n")
    }

    func isArmedForCleanup(_ sourceURL: URL) -> Bool {
        armedSourcePaths.contains(sourceURL.standardizedFileURL.path)
    }

    func armAfterCleanup(for item: EdgeRecordingItem) {
        let key = item.videoURL.standardizedFileURL.path
        pendingItemsBySourcePath[key] = item
        armedSourcePaths.insert(key)
    }

    private func handleCleanupCompleted(source: URL, result: Result<URL, Error>) {
        let key = source.standardizedFileURL.path
        guard armedSourcePaths.remove(key) != nil,
              let item = pendingItemsBySourcePath.removeValue(forKey: key) else {
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            switch result {
            case let .success(cleanedURL):
                _ = await self.deliver(item: item, videoURL: cleanedURL, isCleanedVersion: true)
            case let .failure(error):
                _ = await self.deliver(
                    item: item,
                    videoURL: item.videoURL,
                    isCleanedVersion: false,
                    cleanupFallbackNote: "自动净屏未能直接裁切（\(error.localizedDescription)），已先交付原录屏，请检查是否需要裁切"
                )
            }
        }
    }

    @discardableResult
    func deliver(
        item: EdgeRecordingItem,
        videoURL: URL,
        isCleanedVersion: Bool,
        cleanupFallbackNote: String? = nil
    ) async -> EdgeAppDropDeliveryOutcome {
        let sourceKey = item.videoURL.standardizedFileURL.path
        deliveringSourcePath = sourceKey
        defer {
            if deliveringSourcePath == sourceKey {
                deliveringSourcePath = nil
            }
        }

        guard let target = targetResolver() else {
            let outcome: EdgeAppDropDeliveryOutcome = .failed(
                message: "未找到 Antigravity.app，请确认已安装到 /Applications/Antigravity.app"
            )
            lastFeedback = Feedback(message: outcome.statusMessage, tone: "error")
            return outcome
        }

        let prompt = Self.buildPrompt(
            videoURL: videoURL,
            isCleanedVersion: isCleanedVersion,
            sourceTitle: item.title,
            durationText: item.formattedDuration,
            dimensionsText: item.formattedDimensions,
            cleanupFallbackNote: cleanupFallbackNote
        )
        let payload = EdgeAppDropPayload(strings: [prompt])
        let outcome = await deliverer(payload, target)

        let versionWord = isCleanedVersion ? "净版" : "录屏"
        switch outcome {
        case .delivered:
            lastFeedback = Feedback(
                message: "已唤醒 Antigravity 并填入\(versionWord) Flow 复刻指令（可直接回车或补充修改要求）",
                tone: "ok"
            )
        case .copiedNeedsManualPaste:
            lastFeedback = Feedback(
                message: "已唤醒 Antigravity 并复制 Flow 复刻指令，请按 ⌘V 粘贴（开启辅助功能可自动粘贴）",
                tone: "warn"
            )
        case let .failed(msg):
            lastFeedback = Feedback(message: msg, tone: "error")
        }
        return outcome
    }
}
