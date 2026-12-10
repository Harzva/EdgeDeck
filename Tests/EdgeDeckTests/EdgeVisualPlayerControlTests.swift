import AppKit
import AVFoundation
import CoreGraphics
import CoreImage
import EdgeDeckCore
import Foundation
import XCTest
@testable import EdgeDeck

final class EdgeVisualPlayerControlTests: XCTestCase {
    // Keep AVFoundation's non-Sendable tracks off the main actor. Only scalar
    // metadata crosses the isolation boundary (including on older SDKs).
    nonisolated private static func mediaMetadata(at url: URL) async throws -> (duration: Double, videos: Int, audios: Int) {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        let videos = try await asset.loadTracks(withMediaType: .video).count
        let audios = try await asset.loadTracks(withMediaType: .audio).count
        return (duration, videos, audios)
    }

    func testVisualControlNeedsClockGlyphAndScrubTrack() throws {
        let w=820,h=793
        let clock=CGRect(x:52.0/820,y:664.0/793,width:67.0/820,height:17.0/793)
        var gray=[UInt8](repeating:0,count:w*h)
        for y in 666...677 {
            let width=max(2,12-2*abs(y-672))
            for x in 30..<(30+width) { gray[y*w+x]=230 }
        }
        for y in 670...672 { for x in 137...630 { gray[y*w+x]=110 } }
        let time=EdgePlayerTime(elapsed:0,total:19)
        let detected=try XCTUnwrap(EdgeVisualPlayerControls.detect(time:time,clock:clock,width:w,height:h,gray:gray))
        XCTAssertEqual(detected.playback,.paused)
        XCTAssertEqual(detected.button.x*820,35,accuracy:4)
        XCTAssertEqual(detected.seekStart.x*820,138,accuracy:4)
        var noTrack=gray
        for y in 670...672 { for x in 137...630 { noTrack[y*w+x]=0 } }
        XCTAssertNil(EdgeVisualPlayerControls.detect(time:time,clock:clock,width:w,height:h,gray:noTrack))
        var noGlyph=gray
        for y in 660...682 { for x in 20...49 { noGlyph[y*w+x]=0 } }
        XCTAssertNil(EdgeVisualPlayerControls.detect(time:time,clock:clock,width:w,height:h,gray:noGlyph))
        XCTAssertNil(EdgeVisualPlayerControls.detect(time:time,clock:CGRect(x:0.55,y:0.3,width:0.1,height:0.03),width:w,height:h,gray:gray))
        for y in 666...677 { for x in [30,31,32,37,38,39] { noGlyph[y*w+x]=230 } }
        let playing=try XCTUnwrap(EdgeVisualPlayerControls.detect(time:EdgePlayerTime(elapsed:8,total:19),clock:clock,width:w,height:h,gray:noGlyph))
        XCTAssertEqual(playing.playback,.playing)
    }

    func testVerifiedStartRejectsOldPositionPlayingAtZeroAndDifferentVideo() {
        func controls(_ elapsed: Int, _ total: Int, _ playback: EdgeVisualPlayerControls.Playback) -> EdgeVisualPlayerControls {
            EdgeVisualPlayerControls(time: EdgePlayerTime(elapsed: elapsed, total: total), playback: playback, button: .zero, seekStart: .zero)
        }
        XCTAssertTrue(controls(0, 16, .paused).isVerifiedPausedStart(expectedTotal: 16))
        XCTAssertFalse(controls(1, 16, .paused).isVerifiedPausedStart(expectedTotal: 16))
        XCTAssertFalse(controls(8, 16, .paused).isVerifiedPausedStart(expectedTotal: 16))
        XCTAssertFalse(controls(0, 16, .playing).isVerifiedPausedStart(expectedTotal: 16))
        XCTAssertFalse(controls(0, 18, .paused).isVerifiedPausedStart(expectedTotal: 16))
    }

    func testOptInRealWindowScreenshotRecognition() throws {
        guard let path=ProcessInfo.processInfo.environment["EDGEDECK_VISUAL_QA_IMAGE"] else { throw XCTSkip("Opt-in real-window screenshot") }
        let ci=try XCTUnwrap(CIImage(contentsOf:URL(fileURLWithPath:path)))
        let cg=try XCTUnwrap(CIContext().createCGImage(ci,from:ci.extent))
        let c=try XCTUnwrap(EdgeVisualPlayerControls.detect(in:cg))
        print("EDGE_VISUAL_QA time=\(c.time.elapsed)/\(c.time.total) state=\(c.playback) button=\(c.button) seek=\(c.seekStart)")
        XCTAssertEqual(c.time.total,19)
    }

    @MainActor
    func testOptInLiveWeChatOneClickRecording() async throws {
        guard let raw=ProcessInfo.processInfo.environment["EDGEDECK_LIVE_WECHAT_QA"],let windowID=UInt32(raw) else { throw XCTSkip("Opt-in exact live WeChat window ID") }
        guard EdgeScreenRecorderEngine.hasScreenRecordingPermission() else { throw XCTSkip("Test host lacks Screen Recording grant") }
        let root=URL(fileURLWithPath:try XCTUnwrap(ProcessInfo.processInfo.environment["EDGEDECK_RECORDER_QA_DIR"]),isDirectory:true)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        let suite="EdgeDeck.LiveRecorderQA.\(UUID().uuidString)"
        let defaults=try XCTUnwrap(UserDefaults(suiteName:suite)); defer { defaults.removePersistentDomain(forName:suite) }
        let prefs=EdgeDeckPreferences(defaults:defaults)
        prefs.recordingAutoCopyPath=false; prefs.recordingAutoExportGIF=false; prefs.recordingCaptureSystemAudio=true
        let cap=Int(ProcessInfo.processInfo.environment["EDGEDECK_RECORDER_QA_CAP"] ?? "8") ?? 8
        prefs.recordingMaxDurationSeconds=cap
        defaults.set(true,forKey:EdgePlaybackAutoStarter.userDefaultsKey)
        defaults.set(true,forKey:"EdgeDeck.followPlayerDuration")
        defaults.set(false,forKey:"EdgeDeck.autoCleanRecordings")
        let store=EdgeScreenRecordingStore(paths:EdgeAppPaths(baseURL:root,homeDirectoryURL:root),preferences:prefs)
        let engine=EdgeScreenRecorderEngine()
        let windows=await engine.refreshRecordableWindows()
        let window=try XCTUnwrap(windows.first(where:{$0.windowID==windowID && $0.bundleIdentifier=="com.tencent.xinWeChat" && $0.windowTitle=="微信 (窗口)"}))
        XCTAssertEqual(EdgePlaybackAutoStarter.classify(window),.wechatVisual)
        let start=ProcessInfo.processInfo.systemUptime
        let didStart=await engine.startRecording(target:.window(window),preferences:prefs,store:store)
        XCTAssertTrue(didStart,engine.lastError ?? "")
        var confirmed=false
        while ProcessInfo.processInfo.systemUptime-start < 40 {
            if case let .arming(_,notice) = engine.state { print("EDGE_LIVE_QA arming \(notice)") }
            if case .recording = engine.state { confirmed=true; print("EDGE_LIVE_QA recording \(engine.playbackSyncNotice ?? "") elapsed=\(engine.elapsedSeconds)") }
            if engine.state == .idle { break }
            try await Task.sleep(for:.milliseconds(500))
        }
        if engine.state != .idle { await engine.stopRecording(cancelled:true); XCTFail("Recording did not auto-stop"); return }
        XCTAssertTrue(confirmed,engine.lastError ?? "Playback not confirmed")
        XCTAssertNil(engine.lastError)
        let item=try XCTUnwrap(store.items.first,engine.lastError ?? "No MP4")
        let (duration, videos, audios) = try await Self.mediaMetadata(at: item.videoURL)
        print("EDGE_LIVE_QA saved=\(item.videoURL.path) assetDuration=\(duration) metadataDuration=\(item.durationSeconds) dimensions=\(item.width)x\(item.height) videoTracks=\(videos) audioTracks=\(audios) bytes=\(item.fileSizeBytes)")
        XCTAssertEqual(videos,1); XCTAssertEqual(audios,1); XCTAssertGreaterThan(item.fileSizeBytes,10000)
        if cap > 0 { XCTAssertGreaterThanOrEqual(duration,Double(cap)-1.0); XCTAssertLessThanOrEqual(duration,Double(cap)+0.5) } else { XCTAssertGreaterThan(duration,1) }
    }

    @MainActor
    func testOptInNativeFixtureCaptureAndHardDuration() async throws {
        guard let path=ProcessInfo.processInfo.environment["EDGEDECK_NATIVE_RECORDER_QA_DIR"] else { throw XCTSkip("Opt-in synthetic native fixture") }
        guard EdgeScreenRecorderEngine.hasScreenRecordingPermission() else { throw XCTSkip("Test host lacks Screen Recording grant") }
        let root=URL(fileURLWithPath:path,isDirectory:true)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        let suite="EdgeDeck.NativeRecorderQA.\(UUID().uuidString)"
        let defaults=try XCTUnwrap(UserDefaults(suiteName:suite)); defer { defaults.removePersistentDomain(forName:suite) }
        let prefs=EdgeDeckPreferences(defaults:defaults)
        prefs.recordingAutoCopyPath=false; prefs.recordingAutoExportGIF=false; prefs.recordingCaptureSystemAudio=true; prefs.recordingMaxDurationSeconds=3
        defaults.set(false,forKey:EdgePlaybackAutoStarter.userDefaultsKey); defaults.set(false,forKey:"EdgeDeck.followPlayerDuration"); defaults.set(false,forKey:"EdgeDeck.autoCleanRecordings")
        let store=EdgeScreenRecordingStore(paths:EdgeAppPaths(baseURL:root,homeDirectoryURL:root),preferences:prefs)
        let engine=EdgeScreenRecorderEngine()
        let windows=await engine.refreshRecordableWindows()
        let window=try XCTUnwrap(windows.first(where:{$0.bundleIdentifier=="org.edgedeck.qa.recorderfixture" && $0.windowTitle=="EdgeDeck Recorder QA Fixture"}))
        let started=await engine.startRecording(target:.window(window),preferences:prefs,store:store)
        XCTAssertTrue(started,engine.lastError ?? "")
        let deadline=ProcessInfo.processInfo.systemUptime+12
        while engine.state != .idle && ProcessInfo.processInfo.systemUptime < deadline { try await Task.sleep(for:.milliseconds(150)) }
        if engine.state != .idle { await engine.stopRecording(cancelled:true); XCTFail("Fixture recording failed to stop"); return }
        XCTAssertNil(engine.lastError)
        let item=try XCTUnwrap(store.items.first,engine.lastError ?? "No MP4")
        let (duration, videos, audios) = try await Self.mediaMetadata(at: item.videoURL)
        print("EDGE_NATIVE_QA saved=\(item.videoURL.path) assetDuration=\(duration) videoTracks=\(videos) audioTracks=\(audios) dimensions=\(item.width)x\(item.height) bytes=\(item.fileSizeBytes)")
        XCTAssertEqual(videos,1); XCTAssertEqual(audios,1); XCTAssertGreaterThan(item.fileSizeBytes,10000)
        XCTAssertGreaterThan(duration,2.5); XCTAssertLessThanOrEqual(duration,3.1)
    }

}
