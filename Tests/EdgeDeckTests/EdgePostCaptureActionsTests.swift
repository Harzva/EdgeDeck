import EdgeDeckCore
import Foundation
import XCTest
@testable import EdgeDeck

final class EdgePostCaptureActionsTests: XCTestCase {
    @MainActor
    private func waitUntil(
        timeoutIterations: Int = 200,
        condition: @escaping @MainActor () -> Bool
    ) async throws {
        for _ in 0..<timeoutIterations {
            if condition() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("Condition did not complete within timeout")
    }

    @MainActor
    func testDefaultsLegacyMigrationAndSelectionPersistence() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let freshStore = EdgePostCaptureActionStore(defaults: defaults)
        XCTAssertNil(freshStore.selectedAction(for: .recording))
        XCTAssertNil(freshStore.selectedAction(for: .screenshot))
        XCTAssertFalse(freshStore.actions(for: .recording).contains { $0.promptTemplate.contains("10,050") || $0.promptTemplate.contains("flow-video-remake") })

        XCTAssertTrue(freshStore.actions(for: .recording).contains(where: { $0.id == EdgePostCaptureAction.builtInRecordingAntigravityFlowID }))
        XCTAssertTrue(freshStore.actions(for: .recording).contains(where: { $0.id == EdgePostCaptureAction.builtInRecordingCodexID }))
        XCTAssertTrue(freshStore.actions(for: .screenshot).contains(where: { $0.id == EdgePostCaptureAction.builtInScreenshotAntigravityID }))
        XCTAssertTrue(freshStore.actions(for: .screenshot).contains(where: { $0.id == EdgePostCaptureAction.builtInScreenshotCodexID }))

        let legacySuite = UUID().uuidString
        let legacyDefaults = try XCTUnwrap(UserDefaults(suiteName: legacySuite))
        defer { legacyDefaults.removePersistentDomain(forName: legacySuite) }
        legacyDefaults.set(true, forKey: EdgeAntigravityFlowHandoff.autoHandoffUserDefaultsKey)

        let migratedStore = EdgePostCaptureActionStore(defaults: legacyDefaults)
        XCTAssertEqual(
            migratedStore.selectedAction(for: .recording)?.id,
            EdgePostCaptureAction.builtInRecordingAntigravityFlowID
        )

        migratedStore.selectAction(id: nil, for: .recording)
        let reloadedStore = EdgePostCaptureActionStore(defaults: legacyDefaults)
        XCTAssertNil(reloadedStore.selectedAction(for: .recording))
    }

    @MainActor
    func testAddPersistAndDeleteCustomAction() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = EdgePostCaptureActionStore(defaults: defaults)
        let custom = EdgePostCaptureAction(
            id: "custom.recording.codex-audit",
            title: "交给 Codex 审计 UI",
            symbolName: "chevron.left.forwardslash.chevron.right",
            trigger: .recording,
            targetPreset: .codex,
            promptTemplate: "请审计这段录屏：{{path}}",
            preferCleanedVideo: true
        )
        store.addCustomAction(custom, selectImmediately: true)
        XCTAssertEqual(store.selectedAction(for: .recording)?.id, custom.id)

        let reloaded = EdgePostCaptureActionStore(defaults: defaults)
        XCTAssertEqual(reloaded.selectedAction(for: .recording)?.title, "交给 Codex 审计 UI")

        reloaded.deleteCustomAction(id: custom.id)
        XCTAssertNil(reloaded.selectedAction(for: .recording))
        XCTAssertFalse(reloaded.actions(for: .recording).contains(where: { $0.id == custom.id }))
    }

    @MainActor
    func testRecordingConfirmationPromptRespectsCancelAndConfirm() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = EdgePostCaptureActionStore(defaults: defaults)
        store.selectAction(id: EdgePostCaptureAction.builtInRecordingAntigravityFlowID, for: .recording)

        let center = EdgeRecordingCleanupCenter(defaults: defaults) { _, _, _ in nil }

        var presentedCount = 0
        var lastOnConfirm: (@MainActor (EdgePostCaptureAction) -> Void)?
        var lastOnCancel: (@MainActor () -> Void)?
        var deliveredPayloads: [EdgeAppDropPayload] = []
        var deliveredTargets: [EdgeAppDropTargetDescriptor] = []

        let coordinator = EdgePostCaptureActionCoordinator(
            store: store,
            cleanupCenter: center,
            confirmPresenter: { _, _, _, onConfirm, onCancel in
                presentedCount += 1
                lastOnConfirm = onConfirm
                lastOnCancel = onCancel
            },
            targetResolver: { action in
                EdgeAppDropTargetDescriptor(
                    id: action.targetPreset.rawValue,
                    appName: action.targetLabel,
                    appPath: "/Applications/\(action.targetLabel).app"
                )
            },
            deliverer: { payload, target in
                deliveredPayloads.append(payload)
                deliveredTargets.append(target)
                return .delivered(strategy: .activateAndPaste, message: "ok")
            }
        )

        let item = EdgeRecordingItem(
            videoPath: "/tmp/test_clip.mp4",
            title: "微信 · 萌宠",
            durationSeconds: 16,
            fileSizeBytes: 2048,
            width: 920,
            height: 890
        )

        coordinator.handleRecordingFinished(item: item, autoCleanEnabled: false)
        XCTAssertEqual(presentedCount, 1)
        XCTAssertTrue(deliveredPayloads.isEmpty)

        lastOnCancel?()
        try await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertTrue(deliveredPayloads.isEmpty)
        XCTAssertEqual(coordinator.lastFeedback?.tone, "info")

        coordinator.handleRecordingFinished(item: item, autoCleanEnabled: false)
        XCTAssertEqual(presentedCount, 2)

        let codexAction = try XCTUnwrap(
            store.actions(for: .recording).first(where: { $0.id == EdgePostCaptureAction.builtInRecordingCodexID })
        )
        lastOnConfirm?(codexAction)
        try await waitUntil { !deliveredPayloads.isEmpty }

        XCTAssertEqual(deliveredTargets.first?.appName, "Codex")
        let deliveredText = deliveredPayloads.first?.strings.joined(separator: "\n") ?? ""
        XCTAssertTrue(deliveredText.contains("参考视频（原录屏）：/tmp/test_clip.mp4"))
        XCTAssertEqual(coordinator.lastFeedback?.tone, "ok")
    }

    @MainActor
    func testRecordingWithAutoCleanWaitsForCleanedVideoBeforePrompting() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let source = folder.appendingPathComponent("raw.mp4")
        try Data("raw".utf8).write(to: source)

        let store = EdgePostCaptureActionStore(defaults: defaults)
        store.selectAction(id: EdgePostCaptureAction.builtInRecordingAntigravityFlowID, for: .recording)

        let center = EdgeRecordingCleanupCenter(defaults: defaults, paths: EdgeAppPaths(baseURL: folder)) { _, output, _ in
            try Data("cleaned".utf8).write(to: output)
            return "outer_frame"
        }

        var presentedRequest: EdgePostCaptureRequest?
        var presentedOnConfirm: (@MainActor (EdgePostCaptureAction) -> Void)?
        var deliveredPayloads: [EdgeAppDropPayload] = []

        let coordinator = EdgePostCaptureActionCoordinator(
            store: store,
            cleanupCenter: center,
            confirmPresenter: { request, _, _, onConfirm, _ in
                presentedRequest = request
                presentedOnConfirm = onConfirm
            },
            targetResolver: { _ in
                EdgeAppDropTargetDescriptor(id: "antigravity", appName: "Antigravity", appPath: "/Applications/Antigravity.app")
            },
            deliverer: { payload, _ in
                deliveredPayloads.append(payload)
                return .delivered(strategy: .activateAndPaste, message: "ok")
            }
        )

        let item = EdgeRecordingItem(
            videoPath: source.path,
            title: "微信 · 视频",
            durationSeconds: 16,
            fileSizeBytes: 1024,
            width: 920,
            height: 890
        )

        coordinator.handleRecordingFinished(item: item, autoCleanEnabled: true)
        XCTAssertTrue(coordinator.isArmedForCleanup(source))
        XCTAssertNil(presentedRequest)

        center.clean(source)
        try await waitUntil { presentedRequest != nil }

        XCTAssertFalse(coordinator.isArmedForCleanup(source))
        XCTAssertEqual(presentedRequest?.isCleanedVersion, true)
        let expectedCleaned = try XCTUnwrap(center.output(for: source))
        XCTAssertEqual(presentedRequest?.mediaURL.standardizedFileURL, expectedCleaned.standardizedFileURL)
        XCTAssertTrue(deliveredPayloads.isEmpty)

        let action = try XCTUnwrap(store.selectedAction(for: .recording))
        presentedOnConfirm?(action)
        try await waitUntil { !deliveredPayloads.isEmpty }

        let deliveredText = deliveredPayloads.first?.strings.joined(separator: "\n") ?? ""
        XCTAssertTrue(deliveredText.contains("参考视频（净版）：\(expectedCleaned.standardizedFileURL.path)"))
    }

    @MainActor
    func testScreenshotDetectionPromptsAndSupportsEmptyTemplateRawFileDelivery() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = EdgePostCaptureActionStore(defaults: defaults)
        let rawDropAction = EdgePostCaptureAction(
            id: "custom.screenshot.raw-codex",
            title: "直传截图给 Codex",
            symbolName: "chevron.left.forwardslash.chevron.right",
            trigger: .screenshot,
            targetPreset: .codex,
            promptTemplate: "",
            preferCleanedVideo: false
        )
        store.addCustomAction(rawDropAction, selectImmediately: true)

        let center = EdgeRecordingCleanupCenter(defaults: defaults) { _, _, _ in nil }
        var presentedRequest: EdgePostCaptureRequest?
        var presentedOnConfirm: (@MainActor (EdgePostCaptureAction) -> Void)?
        var deliveredPayloads: [EdgeAppDropPayload] = []

        let coordinator = EdgePostCaptureActionCoordinator(
            store: store,
            cleanupCenter: center,
            confirmPresenter: { request, _, _, onConfirm, _ in
                presentedRequest = request
                presentedOnConfirm = onConfirm
            },
            targetResolver: { _ in
                EdgeAppDropTargetDescriptor(id: "codex", appName: "Codex", appPath: "/Applications/ChatGPT.app")
            },
            deliverer: { payload, _ in
                deliveredPayloads.append(payload)
                return .delivered(strategy: .activateAndPaste, message: "ok")
            }
        )

        let shotURL = URL(fileURLWithPath: "/tmp/screenshot_test.png")
        let shotItem = EdgeScreenshotItem(
            url: shotURL,
            source: .systemNonTCC,
            fileSizeBytes: 120_000,
            modifiedAt: Date(),
            pixelWidth: 1440,
            pixelHeight: 900
        )

        coordinator.handleNewScreenshotsDetected([shotItem])
        XCTAssertEqual(presentedRequest?.trigger, .screenshot)
        XCTAssertEqual(presentedRequest?.mediaURL, shotURL.standardizedFileURL)
        XCTAssertTrue(deliveredPayloads.isEmpty)

        presentedOnConfirm?(rawDropAction)
        try await waitUntil { !deliveredPayloads.isEmpty }

        XCTAssertEqual(deliveredPayloads.first?.fileURLs, [shotURL.standardizedFileURL])
        XCTAssertEqual(deliveredPayloads.first?.strings, [])
    }
}
