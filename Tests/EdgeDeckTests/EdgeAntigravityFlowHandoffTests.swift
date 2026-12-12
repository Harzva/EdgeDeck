import EdgeDeckCore
import Foundation
import XCTest
@testable import EdgeDeck

final class EdgeAntigravityFlowHandoffTests: XCTestCase {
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

    func testBuildPromptIncludesCleanedPathWithoutPersonalWorkflow() {
        let cleanedURL = URL(fileURLWithPath: "/tmp/edgedeck-test/sample_净版.mp4")
        let prompt = EdgeAntigravityFlowHandoff.buildPrompt(
            videoURL: cleanedURL,
            isCleanedVersion: true,
            sourceTitle: "微信 · 微信 (窗口)",
            durationText: "00:16",
            dimensionsText: "920×890"
        )

        XCTAssertFalse(prompt.contains("flow-video-remake"))
        XCTAssertFalse(prompt.contains("flow.google.com"))
        XCTAssertFalse(prompt.contains("10,050"))
        XCTAssertTrue(prompt.contains("请查看这段录屏并协助处理"))
        XCTAssertTrue(prompt.contains("参考视频（净版）：\(cleanedURL.standardizedFileURL.path)"))
        XCTAssertTrue(prompt.contains("视频信息：微信 · 微信 (窗口) · 00:16 · 920×890"))
        XCTAssertTrue(prompt.contains("补充要求"))
    }

    @MainActor
    func testArmedHandoffWaitsForCleanupAndDeliversCleanedVideo() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let source = folder.appendingPathComponent("clip.mp4")
        try Data("source-mp4".utf8).write(to: source)

        let center = EdgeRecordingCleanupCenter(defaults: defaults, paths: EdgeAppPaths(baseURL: folder)) { _, output, _ in
            try Data("cleaned-mp4".utf8).write(to: output)
            return "outer_frame"
        }

        let target = EdgeAppDropTargetDescriptor(
            id: "antigravity",
            appName: "Antigravity",
            appPath: "/Applications/Antigravity.app",
            bundleIdentifier: EdgeAntigravityFlowHandoff.antigravityBundleIdentifier
        )

        var deliveredPayloads: [EdgeAppDropPayload] = []
        var deliveredTargets: [EdgeAppDropTargetDescriptor] = []

        let handoff = EdgeAntigravityFlowHandoff(
            cleanupCenter: center,
            targetResolver: { target },
            deliverer: { payload, descriptor in
                deliveredPayloads.append(payload)
                deliveredTargets.append(descriptor)
                return .delivered(strategy: .activateAndPaste, message: "ok")
            }
        )

        let item = EdgeRecordingItem(
            videoPath: source.path,
            title: "微信 · 萌宠",
            appName: "微信",
            windowTitle: "微信 (窗口)",
            durationSeconds: 16,
            fileSizeBytes: 1024,
            width: 920,
            height: 890
        )

        handoff.armAfterCleanup(for: item)
        XCTAssertTrue(handoff.isArmedForCleanup(source))

        center.clean(source)
        try await waitUntil { !deliveredPayloads.isEmpty }

        XCTAssertFalse(handoff.isArmedForCleanup(source))
        XCTAssertEqual(deliveredTargets.count, 1)
        XCTAssertEqual(deliveredTargets.first?.bundleIdentifier, EdgeAntigravityFlowHandoff.antigravityBundleIdentifier)

        let expectedCleaned = try XCTUnwrap(center.output(for: source))
        let deliveredText = deliveredPayloads.first?.strings.joined(separator: "\n") ?? ""
        XCTAssertTrue(deliveredText.contains("参考视频（净版）：\(expectedCleaned.standardizedFileURL.path)"))
        XCTAssertEqual(handoff.lastFeedback?.tone, "ok")
    }

    @MainActor
    func testArmedHandoffFallsBackToOriginalVideoWhenCleanupFails() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let source = folder.appendingPathComponent("clip_fail.mp4")
        try Data("source-mp4".utf8).write(to: source)

        let center = EdgeRecordingCleanupCenter(defaults: defaults, paths: EdgeAppPaths(baseURL: folder)) { _, _, _ in
            throw NSError(
                domain: "fixture",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "请手选裁框"]
            )
        }

        let target = EdgeAppDropTargetDescriptor(
            id: "antigravity",
            appName: "Antigravity",
            appPath: "/Applications/Antigravity.app",
            bundleIdentifier: EdgeAntigravityFlowHandoff.antigravityBundleIdentifier
        )

        var deliveredPayloads: [EdgeAppDropPayload] = []
        let handoff = EdgeAntigravityFlowHandoff(
            cleanupCenter: center,
            targetResolver: { target },
            deliverer: { payload, _ in
                deliveredPayloads.append(payload)
                return .delivered(strategy: .activateAndPaste, message: "ok")
            }
        )

        let item = EdgeRecordingItem(
            videoPath: source.path,
            title: "微信 · 测试失败回退",
            appName: "微信",
            windowTitle: "微信 (窗口)",
            durationSeconds: 12,
            fileSizeBytes: 512,
            width: 920,
            height: 890
        )

        handoff.armAfterCleanup(for: item)
        center.clean(source)
        try await waitUntil { !deliveredPayloads.isEmpty }

        XCTAssertFalse(handoff.isArmedForCleanup(source))
        let deliveredText = deliveredPayloads.first?.strings.joined(separator: "\n") ?? ""
        XCTAssertTrue(deliveredText.contains("参考视频（原录屏）：\(source.standardizedFileURL.path)"))
        XCTAssertTrue(deliveredText.contains("净屏备注：自动净屏未能直接裁切（请手选裁框）"))
    }
}
