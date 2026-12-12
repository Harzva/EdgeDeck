import AVFoundation
import CoreGraphics
import CoreVideo
import EdgeDeckCore
import Foundation
import AppKit
import ImageIO
import XCTest
@testable import EdgeDeck

final class EdgeScreenRecorderTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("edgedeck-rec-ui-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
        tempRoot = nil
    }

    func testNativeGIFExporterConvertsSyntheticMP4ToAnimatedGIF() async throws {
        let mp4URL = tempRoot.appendingPathComponent("sample.mp4", isDirectory: false)
        try makeSyntheticMP4(at: mp4URL, width: 160, height: 120, frameCount: 6, fps: 6)

        let gifURL = try await EdgeGIFExporter.exportGIF(from: mp4URL, fps: 8, maxWidth: 160, paths: EdgeAppPaths(baseURL: tempRoot, homeDirectoryURL: tempRoot))
        XCTAssertTrue(FileManager.default.fileExists(atPath: gifURL.path))

        let data = try Data(contentsOf: gifURL)
        let header = String(decoding: data.prefix(6), as: UTF8.self)
        XCTAssertTrue(header == "GIF89a" || header == "GIF87a", "Unexpected GIF header: \(header)")

        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        XCTAssertGreaterThanOrEqual(CGImageSourceGetCount(source), 2)
    }

    @MainActor
    func testMediaThumbnailCacheExtractsImageFromMP4AndGIF() async throws {
        let mp4URL = tempRoot.appendingPathComponent("thumb.mp4", isDirectory: false)
        try makeSyntheticMP4(at: mp4URL, width: 160, height: 120, frameCount: 6, fps: 6)
        let gifURL = try await EdgeGIFExporter.exportGIF(from: mp4URL, fps: 8, maxWidth: 160, paths: EdgeAppPaths(baseURL: tempRoot, homeDirectoryURL: tempRoot))

        let mp4Thumb = await EdgeMediaThumbnailCache.shared.thumbnail(for: mp4URL, maxPixelSize: 120)
        XCTAssertNotNil(mp4Thumb)
        XCTAssertGreaterThan(mp4Thumb?.size.width ?? 0, 0)
        let gifThumb = await EdgeMediaThumbnailCache.shared.thumbnail(for: gifURL, maxPixelSize: 120)
        XCTAssertNotNil(gifThumb)
        XCTAssertGreaterThan(gifThumb?.size.width ?? 0, 0)
    }

    @MainActor
    func testWeChatIndependentWindowFilterPreservesZOrder() {
        func win(_ id: CGWindowID, _ app: String, _ bundle: String?, z: Int) -> EdgeRecordableWindow {
            EdgeRecordableWindow(
                windowID: id, pid: 1, appName: app, bundleIdentifier: bundle,
                windowTitle: "w\(id)", frame: CGRect(x: 0, y: 0, width: 400, height: 300), zIndex: z
            )
        }
        let input = [
            win(1, "Safari", "com.apple.Safari", z: 0),
            win(2, "WeChat", "com.tencent.xinWeChat", z: 5),
            win(3, "微信", nil, z: 1),
            win(4, "wechat helper", nil, z: 3),
            win(5, "Finder", "com.apple.finder", z: 2)
        ]
        let result = EdgeWorkspaceDockView.filterWeChatWindows(input)
        XCTAssertEqual(result.map(\.windowID), [3, 4, 2])
    }

    @MainActor
    func testFrontmostZOrderWindowWinsHitTest() {
        let back = EdgeRecordableWindow(windowID: 1, pid: 1, appName: "A", windowTitle: "back", frame: CGRect(x: 0, y: 0, width: 800, height: 600), zIndex: 5)
        let front = EdgeRecordableWindow(windowID: 2, pid: 2, appName: "B", windowTitle: "front", frame: CGRect(x: 100, y: 100, width: 300, height: 300), zIndex: 1)
        // Array order deliberately puts the back window first.
        let hit = EdgeWindowPickerOverlayController.frontmostWindow(at: CGPoint(x: 150, y: 150), in: [back, front])
        XCTAssertEqual(hit?.windowID, 2)
        let outside = EdgeWindowPickerOverlayController.frontmostWindow(at: CGPoint(x: 700, y: 500), in: [back, front])
        XCTAssertEqual(outside?.windowID, 1)
        XCTAssertNil(EdgeWindowPickerOverlayController.frontmostWindow(at: CGPoint(x: 900, y: 900), in: [back, front]))
    }

    @MainActor
    func testDisplayLocalRectFlipsYToTopLeftOrigin() {
        // View rect (bottom-left origin) 100,50 200x100 on a 1000pt-tall display -> top-left y = 1000-150 = 850.
        let r = EdgeWindowPickerOverlayController.displayLocalRect(fromViewRect: CGRect(x: 100, y: 50, width: 200, height: 100), viewHeight: 1000)
        XCTAssertEqual(r, CGRect(x: 100, y: 850, width: 200, height: 100))
    }

    func testFinderDesktopBackgroundFilter() {
        let screen = [CGRect(x: 0, y: 0, width: 1440, height: 900)]
        XCTAssertTrue(EdgeScreenRecorderEngine.isFinderDesktopBackgroundWindow(appName: "访达", bundleIdentifier: nil, windowTitle: "", frame: screen[0], screenFrames: screen))
        XCTAssertFalse(EdgeScreenRecorderEngine.isFinderDesktopBackgroundWindow(appName: "Finder", bundleIdentifier: nil, windowTitle: "Docs", frame: screen[0], screenFrames: screen))
    }

    func testPlayerClockTrackerSeedFromSyncResetsEndArmsDeadlineAndAvoidsFalseWrapStop() throws {
        var tracker = EdgePlayerClockTracker()
        tracker.observe(EdgePlayerTime("0:28 / 0:30"), at: 48)
        tracker.observe(EdgePlayerTime("0:29 / 0:30"), at: 49)
        tracker.observe(EdgePlayerTime("0:30 / 0:30"), at: 50)
        XCTAssertTrue(tracker.shouldStop(at: 50.1))

        tracker.seedFromSync(totalSeconds: 30, at: 100)
        XCTAssertFalse(tracker.shouldStop(at: 100.5))
        let deadline = try XCTUnwrap(tracker.deadline)
        XCTAssertEqual(deadline, 130.75, accuracy: 0.001)

        // Even if player HUD fades immediately, seeded deadline stops cleanly at video end.
        tracker.observe(nil, at: 101.0)
        XCTAssertFalse(tracker.shouldStop(at: 130.0))
        XCTAssertTrue(tracker.shouldStop(at: 130.8))

        // Near-end reading before sync must NOT trigger a false total-1 -> 0 wrap stop after sync.
        var wrapTracker = EdgePlayerClockTracker()
        wrapTracker.observe(EdgePlayerTime("0:28 / 0:30"), at: 98)
        wrapTracker.observe(EdgePlayerTime("0:29 / 0:30"), at: 99)
        wrapTracker.seedFromSync(totalSeconds: 30, at: 100)
        wrapTracker.observe(EdgePlayerTime("0:00 / 0:30"), at: 100.8)
        XCTAssertFalse(wrapTracker.shouldStop(at: 100.9))

        // Unknown duration sync clears prior near-end state cleanly too.
        var unknownTracker = EdgePlayerClockTracker()
        unknownTracker.observe(EdgePlayerTime("0:28 / 0:30"), at: 98)
        unknownTracker.observe(EdgePlayerTime("0:29 / 0:30"), at: 99)
        unknownTracker.seedFromSync(totalSeconds: nil, at: 100)
        XCTAssertNil(unknownTracker.deadline)
        unknownTracker.observe(EdgePlayerTime("0:00 / 0:30"), at: 100.8)
        XCTAssertFalse(unknownTracker.shouldStop(at: 100.9))

        // Confirmed playback with unknown duration (e.g. WeChat Channels) arms immediately on first OCR reading.
        var firstReadingTracker = EdgePlayerClockTracker()
        firstReadingTracker.observe(EdgePlayerTime("0:28 / 0:30"), at: 98)
        firstReadingTracker.observe(EdgePlayerTime("0:29 / 0:30"), at: 99)
        firstReadingTracker.seedFromSync(totalSeconds: nil, at: 100, armOnFirstReading: true)
        XCTAssertNil(firstReadingTracker.deadline)
        firstReadingTracker.observe(EdgePlayerTime("0:01 / 0:25"), at: 101.0)
        let firstDeadline = try XCTUnwrap(firstReadingTracker.deadline)
        XCTAssertEqual(firstDeadline, 125.75, accuracy: 0.001)
        firstReadingTracker.observe(nil, at: 101.5)
        XCTAssertFalse(firstReadingTracker.shouldStop(at: 125.0))
        XCTAssertTrue(firstReadingTracker.shouldStop(at: 125.8))
    }

    func testAutomaticDurationUsesDetectedLengthAndNeverRecordsNextClip() {
        XCTAssertEqual(EdgeRecordingDurationPlan.resolve(configured: 0, source: 16, automaticPlayback: true), 16)
        XCTAssertEqual(EdgeRecordingDurationPlan.resolve(configured: 8, source: 16, automaticPlayback: true), 8)
        XCTAssertEqual(EdgeRecordingDurationPlan.resolve(configured: 30, source: 16, automaticPlayback: true), 16)
        XCTAssertEqual(EdgeRecordingDurationPlan.resolve(configured: 19, source: nil, automaticPlayback: true), 19)
        XCTAssertNil(EdgeRecordingDurationPlan.resolve(configured: 0, source: nil, automaticPlayback: true))
        XCTAssertNil(EdgeRecordingDurationPlan.resolve(configured: 0, source: 7200, automaticPlayback: true))
        XCTAssertEqual(EdgeRecordingDurationPlan.resolve(configured: 0, source: 16, automaticPlayback: false), 0)
        let deadline = EdgeRecordingDeadline(startUptime: 100, seconds: 16)
        XCTAssertFalse(deadline.shouldStop(at: 115.999))
        XCTAssertTrue(deadline.shouldStop(at: 116))
    }

    func testPlaybackOnlyCannotSatisfyAutomaticRestartContract() {
        for (rewound, playing) in [(false, false), (false, true), (true, false), (true, true)] {
            let outcome = EdgePlaybackAutoStartOutcome(tier: .passiveMotionWait, didRestartFromBeginning: rewound, didConfirmPlayback: playing)
            XCTAssertEqual(outcome.isConfirmedRestart, rewound && playing)
        }
    }

    func testFixedRecordingDeadlineUsesOnlyConfiguredDuration() {
        let deadline = EdgeRecordingDeadline(startUptime: 100, seconds: 19)
        XCTAssertEqual(deadline.endUptime, 119)
        XCTAssertFalse(deadline.shouldStop(at: 118.999))
        XCTAssertTrue(deadline.shouldStop(at: 119))
        XCTAssertEqual(deadline.elapsed(at: 120), 19)
        XCTAssertEqual(deadline.nextWake(at: 118.95), 0.05, accuracy: 0.0001)
        let unlimited = EdgeRecordingDeadline(startUptime: 100, seconds: 0)
        XCTAssertNil(unlimited.endUptime)
        XCTAssertFalse(unlimited.shouldStop(at: 10_000))
        XCTAssertEqual(unlimited.elapsed(at: 103), 3)
    }

    func testRecordingStateIsActiveSessionCoversArmingAndRecording() {
        XCTAssertTrue(
            EdgeRecordingState.arming(targetName: "Safari", notice: "正在重置播放进度至 00:00…").isActiveSession
        )
        XCTAssertTrue(
            EdgeRecordingState.recording(targetName: "Safari", startedAt: Date(), maxDurationSeconds: 30).isActiveSession
        )
        XCTAssertFalse(EdgeRecordingState.idle.isActiveSession)
        XCTAssertFalse(EdgeRecordingState.picking.isActiveSession)
        XCTAssertFalse(EdgeRecordingState.finishing.isActiveSession)
        XCTAssertFalse(EdgeRecordingState.exportingGIF.isActiveSession)
    }

    func testIsWeChatWindowRecognizesWeChatAppExBundleIdentifier() {
        let channelsWindow = EdgeRecordableWindow(
            windowID: 42,
            pid: 500,
            appName: "Channels",
            bundleIdentifier: "com.tencent.flue.WeChatAppEx",
            windowTitle: "视频号",
            frame: CGRect(x: 0, y: 0, width: 420, height: 760)
        )
        let safariWindow = EdgeRecordableWindow(
            windowID: 43,
            pid: 501,
            appName: "Safari",
            bundleIdentifier: "com.apple.Safari",
            windowTitle: "Example",
            frame: CGRect(x: 0, y: 0, width: 1200, height: 800)
        )
        XCTAssertTrue(EdgeScreenRecorderEngine.isWeChatWindow(channelsWindow))
        XCTAssertFalse(EdgeScreenRecorderEngine.isWeChatWindow(safariWindow))
    }

    func testAssetWriterPipelineCancelAndFinishBeforeSessionStartLeaveZeroTempFiles() async throws {
        let cancelURL = tempRoot.appendingPathComponent("armed-cancel.mp4", isDirectory: false)
        let cancelPipeline = try EdgeSCAssetWriterPipeline(
            outputURL: cancelURL,
            width: 160,
            height: 120,
            capturesAudio: false,
            windowCrop: nil,
            paths: EdgeAppPaths(baseURL: tempRoot, homeDirectoryURL: tempRoot)
        )
        cancelPipeline.armGate { _, _ in }
        XCTAssertFalse(cancelPipeline.hasStartedSession)
        await cancelPipeline.cancel()
        XCTAssertFalse(cancelPipeline.hasStartedSession)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cancelURL.path))

        let finishURL = tempRoot.appendingPathComponent("armed-finish.mp4", isDirectory: false)
        let finishPipeline = try EdgeSCAssetWriterPipeline(
            outputURL: finishURL,
            width: 160,
            height: 120,
            capturesAudio: false,
            windowCrop: nil,
            paths: EdgeAppPaths(baseURL: tempRoot, homeDirectoryURL: tempRoot)
        )
        finishPipeline.armGate { _, _ in }
        XCTAssertFalse(finishPipeline.hasStartedSession)
        do {
            _ = try await finishPipeline.finish()
            XCTFail("Expected finish() to throw when session never started")
        } catch {
            // Expected error code 103 without crashing AVAssetWriter in .unknown state.
        }
        XCTAssertFalse(finishPipeline.hasStartedSession)
        XCTAssertFalse(FileManager.default.fileExists(atPath: finishURL.path))
    }

    private func makeSyntheticMP4(
        at url: URL,
        width: Int,
        height: Int,
        frameCount: Int,
        fps: Int32
    ) throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
            ]
        )
        XCTAssertTrue(writer.canAdd(input))
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)

        for idx in 0..<frameCount {
            while !input.isReadyForMoreMediaData {
                Thread.sleep(forTimeInterval: 0.005)
            }
            var buffer: CVPixelBuffer?
            let attrs: CFDictionary = [
                kCVPixelBufferCGImageCompatibilityKey: true,
                kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            ] as CFDictionary
            let status = CVPixelBufferCreate(
                kCFAllocatorDefault,
                width,
                height,
                kCVPixelFormatType_32BGRA,
                attrs,
                &buffer
            )
            XCTAssertEqual(status, kCVReturnSuccess)
            let pb = try XCTUnwrap(buffer)
            CVPixelBufferLockBaseAddress(pb, [])
            if let base = CVPixelBufferGetBaseAddress(pb) {
                let bytesPerRow = CVPixelBufferGetBytesPerRow(pb)
                memset(base, Int32((idx * 40) % 255), bytesPerRow * height)
            }
            CVPixelBufferUnlockBaseAddress(pb, [])
            let pts = CMTime(value: Int64(idx), timescale: fps)
            XCTAssertTrue(adaptor.append(pb, withPresentationTime: pts))
        }

        input.markAsFinished()
        let sem = DispatchSemaphore(value: 0)
        writer.finishWriting {
            sem.signal()
        }
        sem.wait()
        XCTAssertEqual(writer.status, .completed)
    }
}
