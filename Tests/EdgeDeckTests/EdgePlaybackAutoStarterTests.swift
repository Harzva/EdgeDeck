import ApplicationServices
import CoreGraphics
import CoreVideo
import Foundation
import XCTest
@testable import EdgeDeck

final class EdgePlaybackAutoStarterTests: XCTestCase {

    // MARK: - Helpers

    private func makeWindow(
        id: CGWindowID = 100,
        pid: pid_t = 42,
        appName: String,
        bundleID: String?,
        title: String = "Window",
        frame: CGRect = CGRect(x: 100, y: 100, width: 960, height: 640),
        isOnScreen: Bool = true,
        zIndex: Int = 0
    ) -> EdgeRecordableWindow {
        EdgeRecordableWindow(
            windowID: id,
            pid: pid,
            appName: appName,
            bundleIdentifier: bundleID,
            windowTitle: title,
            frame: frame,
            appPath: nil,
            isOnScreen: isOnScreen,
            zIndex: zIndex
        )
    }

    private func makeUniformGrid(width: Int = 64, height: Int = 64, luma: UInt8) -> [UInt8] {
        [UInt8](repeating: luma, count: width * height)
    }

    private func makeBGRA32PixelBuffer(width: Int, height: Int, luma: UInt8) throws -> CVPixelBuffer {
        var pixelBuffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            nil,
            &pixelBuffer
        )
        XCTAssertEqual(status, kCVReturnSuccess)
        let buffer = try XCTUnwrap(pixelBuffer)

        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer))
            .assumingMemoryBound(to: UInt8.self)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        for y in 0..<height {
            let row = y * bytesPerRow
            for x in 0..<width {
                let px = row + x * 4
                base[px] = luma     // B
                base[px + 1] = luma // G
                base[px + 2] = luma // R
                base[px + 3] = 255  // A
            }
        }
        return buffer
    }

    // MARK: - Tier 0 Denylist & Target Classification Tests

    func testTier0DenylistBypassesIDEsTerminalsAndProductivityApps() {
        let denylisted: [(String, String?)] = [
            ("Terminal", "com.apple.Terminal"),
            ("iTerm2", "com.googlecode.iterm2"),
            ("Ghostty", "com.mitchellh.ghostty"),
            ("Warp", "dev.warp.Warp-Stable"),
            ("Xcode", "com.apple.dt.Xcode"),
            ("Code", "com.microsoft.VSCode"),
            ("Cursor", "com.todesktop.230313mzl4w4u92"),
            ("Finder", "com.apple.finder"),
            ("访达", nil),
            ("Mail", "com.apple.mail"),
            ("Notes", "com.apple.Notes"),
            ("Slack", "com.tinyspeck.slackmacgap"),
            ("Messages", "com.apple.MobileSMS"),
            ("IntelliJ IDEA", "com.jetbrains.intellij"),
            ("Antigravity", "com.google.antigravity"),
            ("EdgeDeck", "com.edgedeck.app"),
        ]

        for (appName, bundleID) in denylisted {
            let win = makeWindow(appName: appName, bundleID: bundleID, title: "Demo")
            XCTAssertFalse(
                EdgePlaybackAutoStarter.shouldArmPreRoll(for: win),
                "Expected Tier 0 bypass for \(appName) (\(bundleID ?? "nil"))"
            )
            XCTAssertEqual(EdgePlaybackAutoStarter.classify(win), .bypass)
        }
    }

    func testWeChatClassificationDistinguishesChatFromChannelsAndWeChatAppEx() {
        // Plain WeChat IM chat windows MUST be bypassed.
        let imWindows = [
            makeWindow(
                appName: "WeChat",
                bundleID: "com.tencent.xinWeChat",
                title: "微信",
                frame: CGRect(x: 0, y: 0, width: 960, height: 680)
            ),
            makeWindow(
                appName: "WeChat",
                bundleID: "com.tencent.xinWeChat",
                title: "WeChat",
                frame: CGRect(x: 0, y: 0, width: 920, height: 640)
            ),
            makeWindow(
                appName: "微信",
                bundleID: "com.tencent.xinWeChat",
                title: "产品研发群",
                frame: CGRect(x: 0, y: 0, width: 900, height: 660)
            ),
            makeWindow(
                appName: "WeChat",
                bundleID: "com.tencent.xinWeChat",
                title: "",
                frame: CGRect(x: 0, y: 0, width: 900, height: 640)
            ),
        ]
        for win in imWindows {
            XCTAssertFalse(
                EdgePlaybackAutoStarter.shouldArmPreRoll(for: win),
                "WeChat IM chat window '\(win.windowTitle)' must be bypassed"
            )
        }

        // WeChatAppEx process & Channels/Video windows MUST arm.
        let playerWindows = [
            makeWindow(
                appName: "WeChatAppEx",
                bundleID: "com.tencent.flue.WeChatAppEx",
                title: "",
                frame: CGRect(x: 0, y: 0, width: 420, height: 740)
            ),
            makeWindow(
                appName: "WeChat",
                bundleID: "com.tencent.xinWeChat",
                title: "视频号",
                frame: CGRect(x: 0, y: 0, width: 460, height: 780)
            ),
            makeWindow(
                appName: "WeChat",
                bundleID: "com.tencent.xinWeChat",
                title: "Channels Video Player",
                frame: CGRect(x: 0, y: 0, width: 800, height: 500)
            ),
            makeWindow(
                appName: "WeChat",
                bundleID: "com.tencent.xinWeChat",
                title: "",
                frame: CGRect(x: 100, y: 100, width: 420, height: 760)
            ),
        ]
        for win in playerWindows {
            XCTAssertTrue(
                EdgePlaybackAutoStarter.shouldArmPreRoll(for: win),
                "WeChat player window '\(win.appName) / \(win.windowTitle)' should arm"
            )
            XCTAssertEqual(EdgePlaybackAutoStarter.classify(win), .wechatVisual)
        }
    }

    func testRealWeChatStandaloneTitleRequiresVisualAdapter() {
        let window = makeWindow(appName: "WeChat", bundleID: "com.tencent.xinWeChat", title: "微信 (窗口)", frame: CGRect(x: 1477, y: 302, width: 920, height: 890))
        XCTAssertEqual(EdgePlaybackAutoStarter.classify(window), .wechatVisual)
        XCTAssertTrue(EdgePlaybackAutoStarter.shouldArmPreRoll(for: window))
        let chat = makeWindow(appName: "WeChat", bundleID: "com.tencent.xinWeChat", title: "微信", frame: window.frame)
        XCTAssertEqual(EdgePlaybackAutoStarter.classify(chat), .bypass)
    }

    func testBrowsersAndNativePlayersClassifyToExpectedTiers() {
        let safari = makeWindow(appName: "Safari", bundleID: "com.apple.Safari", title: "YouTube")
        let chrome = makeWindow(appName: "Google Chrome", bundleID: "com.google.Chrome", title: "Bilibili")
        let arc = makeWindow(appName: "Arc", bundleID: "company.thebrowser.Browser", title: "Vimeo")
        let edge = makeWindow(appName: "Microsoft Edge", bundleID: "com.microsoft.edgemac", title: "Demo")
        let brave = makeWindow(appName: "Brave Browser", bundleID: "com.brave.Browser", title: "Demo")
        let ego = makeWindow(appName: "ego lite", bundleID: "com.citrolabs.ego.lite", title: "Demo")
        let qt = makeWindow(appName: "QuickTime Player", bundleID: "com.apple.QuickTimePlayerX", title: "clip.mp4")
        let vlc = makeWindow(appName: "VLC", bundleID: "org.videolan.vlc", title: "movie.mkv")
        let iina = makeWindow(appName: "IINA", bundleID: "com.colliderli.iina", title: "lecture.mp4")

        XCTAssertEqual(EdgePlaybackAutoStarter.classify(safari), .browser(.safari))
        XCTAssertEqual(EdgePlaybackAutoStarter.classify(chrome), .browser(.chrome))
        XCTAssertEqual(EdgePlaybackAutoStarter.classify(arc), .browser(.arc))
        XCTAssertEqual(EdgePlaybackAutoStarter.classify(edge), .browser(.edge))
        XCTAssertEqual(EdgePlaybackAutoStarter.classify(brave), .browser(.brave))
        XCTAssertEqual(EdgePlaybackAutoStarter.classify(ego), .browser(.ego))
        XCTAssertEqual(EdgePlaybackAutoStarter.classify(qt), .quickTime)
        XCTAssertEqual(EdgePlaybackAutoStarter.classify(vlc), .vlc)
        XCTAssertEqual(EdgePlaybackAutoStarter.classify(iina), .iina)

        for win in [safari, chrome, arc, edge, brave, ego, qt, vlc, iina] {
            XCTAssertTrue(EdgePlaybackAutoStarter.shouldArmPreRoll(for: win))
        }
    }

    // MARK: - Region Crop -> Window Resolution Tests

    func testResolveWindowForCropRectAccepts85PercentAndRejectsBelow85Percent() {
        let crop = CGRect(x: 100, y: 100, width: 100, height: 100) // area = 10,000

        // Exact 85% coverage (85 x 100 = 8,500) -> accepted
        let exact85 = makeWindow(
            id: 1,
            appName: "Safari",
            bundleID: "com.apple.Safari",
            frame: CGRect(x: 100, y: 100, width: 85, height: 100),
            zIndex: 0
        )
        XCTAssertEqual(
            EdgePlaybackAutoStarter.resolveWindowForCropRect(crop, windows: [exact85])?.windowID,
            1
        )

        // 84% coverage (84 x 100 = 8,400) -> rejected
        let below85 = makeWindow(
            id: 2,
            appName: "Safari",
            bundleID: "com.apple.Safari",
            frame: CGRect(x: 100, y: 100, width: 84, height: 100),
            zIndex: 0
        )
        XCTAssertNil(EdgePlaybackAutoStarter.resolveWindowForCropRect(crop, windows: [below85]))

        // Empty / null crop -> rejected
        XCTAssertNil(EdgePlaybackAutoStarter.resolveWindowForCropRect(.zero, windows: [exact85]))
        XCTAssertNil(EdgePlaybackAutoStarter.resolveWindowForCropRect(.null, windows: [exact85]))
    }

    func testResolveWindowForCropRectRespectsZOrderAndRejectsOccludedBackground() {
        let crop = CGRect(x: 200, y: 200, width: 200, height: 200)

        // Case 1: Frontmost window (zIndex = 1) covers 95%, background (zIndex = 5) covers 100%.
        // Deliberately pass background first in array to verify zIndex sorting.
        let background = makeWindow(
            id: 10,
            appName: "Chrome",
            bundleID: "com.google.Chrome",
            frame: CGRect(x: 0, y: 0, width: 1200, height: 900),
            zIndex: 5
        )
        let frontFull = makeWindow(
            id: 20,
            appName: "WeChatAppEx",
            bundleID: "com.tencent.flue.WeChatAppEx",
            frame: CGRect(x: 200, y: 200, width: 190, height: 200), // 95%
            zIndex: 1
        )
        let unrelatedFront = makeWindow(
            id: 30,
            appName: "Finder",
            bundleID: "com.apple.finder",
            frame: CGRect(x: 900, y: 0, width: 300, height: 300), // 0% intersection
            zIndex: 0
        )
        let resolved = EdgePlaybackAutoStarter.resolveWindowForCropRect(
            crop,
            windows: [background, frontFull, unrelatedFront]
        )
        XCTAssertEqual(resolved?.windowID, 20)

        // Case 2: Frontmost intersecting window covers only 30% (occludes background) -> must return nil.
        let occluder = makeWindow(
            id: 40,
            appName: "Notes",
            bundleID: "com.apple.Notes",
            frame: CGRect(x: 200, y: 200, width: 60, height: 200), // 30%
            zIndex: 0
        )
        XCTAssertNil(
            EdgePlaybackAutoStarter.resolveWindowForCropRect(crop, windows: [background, occluder])
        )

        // Case 3: Off-screen occluder is ignored.
        let offscreen = makeWindow(
            id: 41,
            appName: "Notes",
            bundleID: "com.apple.Notes",
            frame: CGRect(x: 200, y: 200, width: 60, height: 200),
            isOnScreen: false,
            zIndex: 0
        )
        XCTAssertEqual(
            EdgePlaybackAutoStarter.resolveWindowForCropRect(crop, windows: [offscreen, background])?.windowID,
            10
        )
    }

    // MARK: - AppleScript Injection Safety & Payload Verification

    func testAppleScriptNeverInterpolatesMaliciousWindowTitle() {
        let maliciousTitle = "\"; do shell script \"echo PWNED > /tmp/pwn\"; --\nend tell\nreturn \"hacked\""
        let benignTitle = "Normal Video Tab"

        let safariMalicious = makeWindow(
            id: 777,
            appName: "Safari",
            bundleID: "com.apple.Safari",
            title: maliciousTitle
        )
        let safariBenign = makeWindow(
            id: 777,
            appName: "Safari",
            bundleID: "com.apple.Safari",
            title: benignTitle
        )

        let safariPayloadMal = EdgePlaybackAutoStarter.makeBrowserAppleEvent(
            for: safariMalicious,
            browser: .safari
        )
        let safariPayloadBenign = EdgePlaybackAutoStarter.makeBrowserAppleEvent(
            for: safariBenign,
            browser: .safari
        )

        XCTAssertEqual(safariPayloadMal.source, safariPayloadBenign.source)
        XCTAssertFalse(safariPayloadMal.source.contains("PWNED"))
        XCTAssertFalse(safariPayloadMal.source.contains("do shell script"))
        XCTAssertTrue(safariPayloadMal.source.contains("with timeout of 1 second"))

        // Verify title is safely passed as a typed NSAppleEventDescriptor argument (index 2 for Safari).
        let safariArgs = safariPayloadMal.event.paramDescriptor(forKeyword: AEKeyword(0x2D2D_2D2D))
        XCTAssertEqual(safariArgs?.atIndex(1)?.int32Value, 777)
        XCTAssertEqual(safariArgs?.atIndex(2)?.stringValue, maliciousTitle)

        // Verify all Chromium browsers + QuickTime also keep static sources with zero interpolation.
        let chromiumKinds: [EdgePlaybackAutoStarter.BrowserKind] = [.chrome, .arc, .edge, .brave, .ego]
        for kind in chromiumKinds {
            let winMal = makeWindow(appName: kind.rawValue, bundleID: kind.bundleIdentifier, title: maliciousTitle)
            let winOk = makeWindow(appName: kind.rawValue, bundleID: kind.bundleIdentifier, title: benignTitle)
            let pMal = EdgePlaybackAutoStarter.makeBrowserAppleEvent(for: winMal, browser: kind)
            let pOk = EdgePlaybackAutoStarter.makeBrowserAppleEvent(for: winOk, browser: kind)
            XCTAssertEqual(pMal.source, pOk.source)
            XCTAssertFalse(pMal.source.contains("PWNED"))
            XCTAssertFalse(pMal.source.contains("do shell script"))
            let args = pMal.event.paramDescriptor(forKeyword: AEKeyword(0x2D2D_2D2D))
            XCTAssertEqual(args?.atIndex(1)?.stringValue, maliciousTitle)
        }

        let qtMal = makeWindow(appName: "QuickTime Player", bundleID: "com.apple.QuickTimePlayerX", title: maliciousTitle)
        let qtPayload = EdgePlaybackAutoStarter.makeQuickTimeAppleEvent(for: qtMal)
        XCTAssertFalse(qtPayload.source.contains("PWNED"))
        XCTAssertFalse(qtPayload.source.contains("do shell script"))
        let qtArgs = qtPayload.event.paramDescriptor(forKeyword: AEKeyword(0x2D2D_2D2D))
        XCTAssertEqual(qtArgs?.atIndex(1)?.stringValue, maliciousTitle)

        // Verify VLC script guards against toggle trap (`if not playing then`).
        let vlcPayload = EdgePlaybackAutoStarter.makeVLCAppleEvent()
        XCTAssertTrue(vlcPayload.source.contains("if not playing then"))

        // Verify Browser JS traverses shadowRoot & same-origin iframes and applies unmuted weighting.
        let js = EdgePlaybackAutoStarter.browserRestartVideoJS
        XCTAssertTrue(js.contains("shadowRoot"))
        XCTAssertTrue(js.contains("IFRAME"))
        XCTAssertTrue(js.contains("v.muted ? 1 : 2"))
        XCTAssertTrue(js.contains("best.currentTime = 0"))
    }

    // MARK: - Semantic AX Safety Guards

    func testAXEditableFocusAndPlayLabelGuards() {
        XCTAssertTrue(EdgePlaybackAutoStarter.isEditableTextRole("AXTextField", isEditableWebArea: false))
        XCTAssertTrue(EdgePlaybackAutoStarter.isEditableTextRole("AXTextArea", isEditableWebArea: false))
        XCTAssertTrue(EdgePlaybackAutoStarter.isEditableTextRole("AXComboBox", isEditableWebArea: false))
        XCTAssertTrue(EdgePlaybackAutoStarter.isEditableTextRole("AXSearchField", isEditableWebArea: false))
        XCTAssertTrue(EdgePlaybackAutoStarter.isEditableTextRole("AXWebArea", isEditableWebArea: true))
        XCTAssertFalse(EdgePlaybackAutoStarter.isEditableTextRole("AXWebArea", isEditableWebArea: false))
        XCTAssertFalse(EdgePlaybackAutoStarter.isEditableTextRole("AXButton", isEditableWebArea: false))

        XCTAssertTrue(EdgePlaybackAutoStarter.isUnambiguousPlayLabel(title: "Play", description: nil))
        XCTAssertTrue(EdgePlaybackAutoStarter.isUnambiguousPlayLabel(title: nil, description: "播放"))
        XCTAssertTrue(EdgePlaybackAutoStarter.isUnambiguousPlayLabel(title: "重播", description: nil))
        XCTAssertTrue(EdgePlaybackAutoStarter.isUnambiguousPlayLabel(title: "Replay", description: nil))

        XCTAssertFalse(EdgePlaybackAutoStarter.isUnambiguousPlayLabel(title: "Pause", description: nil))
        XCTAssertFalse(EdgePlaybackAutoStarter.isUnambiguousPlayLabel(title: "暂停", description: nil))
        XCTAssertFalse(EdgePlaybackAutoStarter.isUnambiguousPlayLabel(title: "Play", description: "Pause video"))
        XCTAssertFalse(EdgePlaybackAutoStarter.isUnambiguousPlayLabel(title: "播放列表", description: nil))
        XCTAssertFalse(EdgePlaybackAutoStarter.isUnambiguousPlayLabel(title: nil, description: nil))

        XCTAssertTrue(EdgePlaybackAutoStarter.isExcludedMediaSlider(title: "Volume", description: nil, help: nil, identifier: nil))
        XCTAssertTrue(EdgePlaybackAutoStarter.isExcludedMediaSlider(title: nil, description: "音量调节", help: nil, identifier: nil))
        XCTAssertFalse(EdgePlaybackAutoStarter.isExcludedMediaSlider(title: "Timeline", description: "播放进度", help: nil, identifier: nil))
    }

    // MARK: - EdgePreRollFrameProbe Deterministic Luma Grid Tests

    func testFrameProbeZeroFramesAndStaticFramesDoNotConfirmMotion() {
        let probe = EdgePreRollFrameProbe()
        XCTAssertFalse(probe.hasConfirmedMotion)
        XCTAssertEqual(probe.receivedFrameCount, 0)

        let staticFrame = makeUniformGrid(luma: 120)
        for i in 0..<6 {
            let confirmed = probe.evaluateLumaGrid(staticFrame, width: 64, height: 64, at: Double(i) * 0.1)
            XCTAssertFalse(confirmed)
        }
        XCTAssertFalse(probe.hasConfirmedMotion)
        XCTAssertEqual(probe.receivedFrameCount, 6)
    }

    func testFrameProbeRejectsDRMBlackFrames() {
        let probe = EdgePreRollFrameProbe()
        let black0 = makeUniformGrid(luma: 0)
        let black1 = makeUniformGrid(luma: 1)
        let bright = makeUniformGrid(luma: 140)

        XCTAssertFalse(probe.evaluateLumaGrid(black0, width: 64, height: 64, at: 0.00))
        XCTAssertFalse(probe.evaluateLumaGrid(black1, width: 64, height: 64, at: 0.10))
        XCTAssertFalse(probe.evaluateLumaGrid(black0, width: 64, height: 64, at: 0.20))
        XCTAssertFalse(probe.hasConfirmedMotion)

        // Transition bright -> DRM black -> bright must reset baseline and not spoof motion.
        XCTAssertFalse(probe.evaluateLumaGrid(bright, width: 64, height: 64, at: 0.30))
        XCTAssertFalse(probe.evaluateLumaGrid(black0, width: 64, height: 64, at: 0.40))
        XCTAssertFalse(probe.evaluateLumaGrid(bright, width: 64, height: 64, at: 0.50))
        XCTAssertFalse(probe.hasConfirmedMotion)
    }

    func testFrameProbeRejectsSingleQuadrantCenterSpinnerAndTopBarDanmaku() {
        // 1. Single-quadrant motion (top-left quadrant only) -> rejected
        let singleQuadProbe = EdgePreRollFrameProbe()
        for step in 0..<5 {
            var grid = makeUniformGrid(luma: 100)
            let val: UInt8 = (step % 2 == 0) ? 20 : 230
            for y in 0..<32 {
                for x in 0..<32 {
                    grid[y * 64 + x] = val
                }
            }
            XCTAssertFalse(
                singleQuadProbe.evaluateLumaGrid(grid, width: 64, height: 64, at: Double(step) * 0.1)
            )
        }
        XCTAssertFalse(singleQuadProbe.hasConfirmedMotion)

        // 2. Dead-center loading spinner (24..<40, 24..<40) overlapping all 4 inner corners -> rejected
        let centerSpinnerProbe = EdgePreRollFrameProbe()
        for step in 0..<5 {
            var grid = makeUniformGrid(luma: 80)
            let val: UInt8 = (step % 2 == 0) ? 15 : 245
            for y in 24..<40 {
                for x in 24..<40 {
                    grid[y * 64 + x] = val
                }
            }
            XCTAssertFalse(
                centerSpinnerProbe.evaluateLumaGrid(grid, width: 64, height: 64, at: Double(step) * 0.1)
            )
        }
        XCTAssertFalse(centerSpinnerProbe.hasConfirmedMotion)

        // 3. Top-bar danmaku (top 2 quadrants only, bottom 2 static) -> rejected
        let danmakuProbe = EdgePreRollFrameProbe()
        for step in 0..<5 {
            var grid = makeUniformGrid(luma: 90)
            let val: UInt8 = (step % 2 == 0) ? 30 : 220
            for y in 0..<14 {
                for x in 0..<64 {
                    grid[y * 64 + x] = val
                }
            }
            XCTAssertFalse(
                danmakuProbe.evaluateLumaGrid(grid, width: 64, height: 64, at: Double(step) * 0.1)
            )
        }
        XCTAssertFalse(danmakuProbe.hasConfirmedMotion)
    }

    func testFrameProbeConfirmsMultiQuadrantMotionAcrossTwoConsecutiveThrottledDeltas() {
        let probe = EdgePreRollFrameProbe()

        let frame0 = makeUniformGrid(luma: 60)
        let frame1 = makeUniformGrid(luma: 95)
        let frame2 = makeUniformGrid(luma: 130)

        // Baseline at t = 0.00
        XCTAssertFalse(probe.evaluateLumaGrid(frame0, width: 64, height: 64, at: 0.00))
        // Rapid burst within < 80ms must be throttled and NOT confirm motion
        XCTAssertFalse(probe.evaluateLumaGrid(frame1, width: 64, height: 64, at: 0.02))
        XCTAssertFalse(probe.evaluateLumaGrid(frame2, width: 64, height: 64, at: 0.05))
        XCTAssertFalse(probe.hasConfirmedMotion)

        // First valid moving delta at t = 0.08 -> 1/2 consecutive deltas (not yet confirmed)
        XCTAssertFalse(probe.evaluateLumaGrid(frame1, width: 64, height: 64, at: 0.08))
        XCTAssertFalse(probe.hasConfirmedMotion)

        // Second valid moving delta at t = 0.16 -> 2/2 consecutive deltas -> CONFIRMED!
        XCTAssertTrue(probe.evaluateLumaGrid(frame2, width: 64, height: 64, at: 0.16))
        XCTAssertTrue(probe.hasConfirmedMotion)
        XCTAssertEqual(probe.receivedFrameCount, 5)

        // Reset restores clean initial state
        probe.reset()
        XCTAssertFalse(probe.hasConfirmedMotion)
        XCTAssertEqual(probe.receivedFrameCount, 0)
    }

    func testFrameProbeThreeOfFourQuadrantsMotionConfirmsPlayback() {
        let probe = EdgePreRollFrameProbe()

        func makeThreeQuadGrid(delta: UInt8) -> [UInt8] {
            var grid = makeUniformGrid(luma: 50)
            // Move quadrants 0 (TL), 1 (TR), and 2 (BL), leave quadrant 3 (BR) static.
            for y in 0..<64 {
                for x in 0..<64 {
                    if !(x >= 32 && y >= 32) {
                        grid[y * 64 + x] = 50 &+ delta
                    }
                }
            }
            return grid
        }

        XCTAssertFalse(probe.evaluateLumaGrid(makeThreeQuadGrid(delta: 0), width: 64, height: 64, at: 0.00))
        XCTAssertFalse(probe.evaluateLumaGrid(makeThreeQuadGrid(delta: 25), width: 64, height: 64, at: 0.09))
        XCTAssertTrue(probe.evaluateLumaGrid(makeThreeQuadGrid(delta: 50), width: 64, height: 64, at: 0.18))
        XCTAssertTrue(probe.hasConfirmedMotion)
    }

    func testFrameProbeIngestPixelBufferDetectsRealMotion() throws {
        let probe = EdgePreRollFrameProbe()
        let b0 = try makeBGRA32PixelBuffer(width: 128, height: 128, luma: 40)
        let b1 = try makeBGRA32PixelBuffer(width: 128, height: 128, luma: 90)
        let b2 = try makeBGRA32PixelBuffer(width: 128, height: 128, luma: 140)

        XCTAssertFalse(probe.ingest(pixelBuffer: b0, at: 0.00))
        XCTAssertFalse(probe.ingest(pixelBuffer: b1, at: 0.10))
        XCTAssertTrue(probe.ingest(pixelBuffer: b2, at: 0.20))
        XCTAssertTrue(probe.hasConfirmedMotion)
        XCTAssertEqual(probe.receivedFrameCount, 3)
    }

    // MARK: - Zero-TCC Async Lifecycle Tests

    func testPrepareAndStartPlaybackBypassesDenylistedWindowImmediately() async {
        let terminal = makeWindow(appName: "Terminal", bundleID: "com.apple.Terminal", title: "zsh")
        let probe = EdgePreRollFrameProbe()

        let outcome = await EdgePlaybackAutoStarter.prepareAndStartPlayback(
            for: terminal,
            frameProbe: probe,
            budgetSeconds: 0.2,
            onNotice: { _ in }
        )
        XCTAssertEqual(outcome.tier, .bypass)
        XCTAssertFalse(outcome.didRestartFromBeginning)
        XCTAssertFalse(outcome.didConfirmPlayback)
        XCTAssertNil(outcome.knownDurationSeconds)
    }

    func testPrepareAndStartPlaybackPassiveWaitReturnsImmediatelyWhenMotionAlreadyConfirmed() async {
        let genericPlayer = makeWindow(
            pid: 999_999, // Non-existent PID: zero AX/AppleScript side effects
            appName: "Synthetic Player",
            bundleID: "org.edgedeck.qa.synthetic-player",
            title: "Synthetic Video",
            frame: CGRect(x: 0, y: 0, width: 420, height: 740)
        )
        let probe = EdgePreRollFrameProbe()
        probe.evaluateLumaGrid(makeUniformGrid(luma: 40), width: 64, height: 64, at: 0.00)
        probe.evaluateLumaGrid(makeUniformGrid(luma: 90), width: 64, height: 64, at: 0.10)
        probe.evaluateLumaGrid(makeUniformGrid(luma: 140), width: 64, height: 64, at: 0.20)
        XCTAssertTrue(probe.hasConfirmedMotion)

        let outcome = await EdgePlaybackAutoStarter.prepareAndStartPlayback(
            for: genericPlayer,
            frameProbe: probe,
            budgetSeconds: 0.3,
            onNotice: { _ in }
        )
        XCTAssertEqual(outcome.tier, .passiveMotionWait)
        XCTAssertTrue(outcome.didConfirmPlayback)
        XCTAssertFalse(outcome.isConfirmedRestart)
    }

    func testPrepareAndStartPlaybackPassiveWaitEmitsNoticeAndFailsOpenOnDeadline() async {
        let genericPlayer = makeWindow(
            pid: 999_999,
            appName: "Synthetic Player",
            bundleID: "org.edgedeck.qa.synthetic-player",
            title: "Synthetic Video",
            frame: CGRect(x: 0, y: 0, width: 420, height: 740)
        )
        let probe = EdgePreRollFrameProbe()

        final class NoticeBox: @unchecked Sendable {
            private let lock = NSLock()
            private var items: [String] = []
            func append(_ s: String) {
                lock.lock(); items.append(s); lock.unlock()
            }
            var snapshot: [String] {
                lock.lock(); defer { lock.unlock() }; return items
            }
        }
        let notices = NoticeBox()

        let outcome = await EdgePlaybackAutoStarter.prepareAndStartPlayback(
            for: genericPlayer,
            frameProbe: probe,
            budgetSeconds: 0.12,
            onNotice: { notices.append($0) }
        )
        XCTAssertEqual(outcome.tier, .passiveMotionWait)
        XCTAssertFalse(outcome.didConfirmPlayback)
        XCTAssertTrue(notices.snapshot.contains("等待播放确认（画面变化不能证明归零）…"))
    }
}
