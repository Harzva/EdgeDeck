import AppKit
import ApplicationServices
import CoreGraphics
import CoreImage
import Foundation
import Darwin
@preconcurrency import ScreenCaptureKit

/// A conservative, window-local adapter for self-drawn WeChat Channels controls.
/// A valid elapsed/total clock, a horizontal scrub track, and a play/pause glyph
/// must all agree geometrically. A title or a guessed fixed coordinate is never sufficient.
struct EdgeVisualPlayerControls: Equatable, Sendable {
    enum Playback: Equatable, Sendable { case paused, playing }
    let time: EdgePlayerTime
    let playback: Playback
    let button: CGPoint // normalized, top-left origin
    let seekStart: CGPoint

    func isVerifiedPausedStart(expectedTotal: Int) -> Bool {
        expectedTotal > 0 && time.total == expectedTotal && time.elapsed == 0 && playback == .paused
    }

    static func detect(in image: CGImage) -> Self? {
        guard let clock = EdgePlayerClockSampler.locate(CIImage(cgImage: image), context: CIContext(options: [.cacheIntermediates: false])) else { return nil }
        let scale = min(1.0, 1000 / Double(image.width))
        let w = Int((Double(image.width) * scale).rounded()), h = Int((Double(image.height) * scale).rounded())
        guard w >= 260, h >= 240 else { return nil }
        var gray = [UInt8](repeating: 0, count: w * h)
        let rendered = gray.withUnsafeMutableBytes { bytes -> Bool in
            guard let ctx = CGContext(data: bytes.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard rendered else { return nil }
        return detect(time: clock.time, clock: clock.normalizedRect, width: w, height: h, gray: gray)
    }

    /// Pure pixel geometry, used both for real frames and deterministic test fixtures.
    static func detect(time: EdgePlayerTime, clock: CGRect, width w: Int, height h: Int, gray: [UInt8]) -> Self? {
        guard w > 0, h > 0, gray.count == w * h, !clock.isEmpty,
              clock.minX >= 0.015, clock.maxX <= 0.45, clock.midY >= 0.62, clock.midY <= 0.96 else { return nil }
        let r = CGRect(x: clock.minX * CGFloat(w), y: clock.minY * CGFloat(h), width: clock.width * CGFloat(w), height: clock.height * CGFloat(h))
        let unit = r.height
        guard unit >= 6, unit <= CGFloat(h) * 0.08, r.width / unit >= 2.4 else { return nil }
        func pixel(_ x: Int, _ y: Int) -> UInt8 { gray[y * w + x] }
        let y0 = max(0, Int(floor(r.midY - unit * 0.85))), y1 = min(h - 1, Int(ceil(r.midY + unit * 0.85)))
        let x0 = max(0, Int(floor(r.minX - unit * 2.5))), x1 = min(w - 1, Int(floor(r.minX - unit * 0.12)))
        guard x0 < x1, y0 < y1 else { return nil }
        struct Component { let x0: Int; let x1: Int; let y0: Int; let y1: Int; let pixels: [Int]
            var width: Int { x1 - x0 + 1 }; var height: Int { y1 - y0 + 1 }
            var center: CGPoint { CGPoint(x: Double(x0 + x1) / 2, y: Double(y0 + y1) / 2) }
        }
        var seen = Set<Int>(), components: [Component] = []
        for y in y0...y1 { for x in x0...x1 {
            let index = y * w + x
            guard pixel(x,y) >= 145, seen.insert(index).inserted else { continue }
            var q = [index], cursor = 0, minX = x, maxX = x, minY = y, maxY = y
            while cursor < q.count {
                let k = q[cursor]; cursor += 1; let px = k % w, py = k / w
                minX = min(minX,px); maxX = max(maxX,px); minY = min(minY,py); maxY = max(maxY,py)
                for (nx,ny) in [(px-1,py),(px+1,py),(px,py-1),(px,py+1)] where nx >= x0 && nx <= x1 && ny >= y0 && ny <= y1 {
                    let n = ny*w+nx
                    if pixel(nx,ny) >= 145, seen.insert(n).inserted { q.append(n) }
                }
            }
            if q.count >= 4 { components.append(Component(x0:minX,x1:maxX,y0:minY,y1:maxY,pixels:q)) }
        }}
        let glyphs = components.filter { c in
            CGFloat(c.height) >= unit*0.43 && CGFloat(c.height) <= unit*1.4 && abs(c.center.y-r.midY) <= unit*0.38
        }
        let triangles = glyphs.filter { c in
            let aspect = Double(c.width)/Double(c.height), fill = Double(c.pixels.count)/Double(c.width*c.height)
            guard (0.50...1.20).contains(aspect), (0.37...0.84).contains(fill) else { return false }
            // A right-facing triangle has its tip at the vertical center, not the top/bottom.
            let quarter = Swift.max(1, c.height / 4)
            let top: Int = c.pixels.filter { $0 / w <= c.y0 + quarter }
                .reduce(c.x0) { Swift.max($0, $1 % w) }
            let bottom: Int = c.pixels.filter { $0 / w >= c.y1 - quarter }
                .reduce(c.x0) { Swift.max($0, $1 % w) }
            let middle: Int = c.pixels.filter { abs(Double($0 / w) - c.center.y) <= Double(c.height) * 0.20 }
                .reduce(c.x0) { Swift.max($0, $1 % w) }
            return middle - max(top,bottom) >= max(1,c.width/6)
        }
        let bars = glyphs.filter { c in
            (0.12...0.48).contains(Double(c.width)/Double(c.height)) && Double(c.pixels.count)/Double(c.width*c.height) >= 0.70
        }.sorted { $0.x0 < $1.x0 }
        let playback: Playback, center: CGPoint
        if triangles.count == 1, bars.count < 2 {
            playback = .paused; center = triangles[0].center
        } else if triangles.isEmpty, bars.count == 2,
                  abs(bars[0].height-bars[1].height) <= 2,
                  abs(bars[0].center.y-bars[1].center.y) <= 2,
                  bars[1].x0-bars[0].x1 <= max(5,Int(unit*0.5)) {
            playback = .playing; center = CGPoint(x:(bars[0].center.x+bars[1].center.x)/2,y:(bars[0].center.y+bars[1].center.y)/2)
        } else { return nil }
        // A long, thin horizontal track immediately following the time label.
        let trackX0 = max(0,Int(ceil(r.maxX+unit*0.15))), trackX1 = min(w-1,Int(Double(w)*0.91))
        guard trackX0 < trackX1 else { return nil }
        let row0 = max(1,Int(floor(r.midY-unit*0.48))), row1 = min(h-2,Int(ceil(r.midY+unit*0.48)))
        guard row0 <= row1 else { return nil }
        var best: (start:Int,end:Int,y:Int)?
        for y in row0...row1 {
            var start: Int?, last = -10
            for x in trackX0...trackX1 {
                guard pixel(x,y) >= 48 else { continue }
                if x-last > 4 { start=x }; last=x
                guard let start, Double(start)-r.maxX <= unit*3.0 else { continue }
                if Double(x-start) >= max(Double(w)*0.22,Double(r.width)*3.0), x-start > (best.map{$0.end-$0.start} ?? 0) { best=(start,x,y) }
            }
        }
        guard let track = best else { return nil }
        let mid = (track.start+track.end)/2, offset = max(3,Int(unit*0.48))
        guard track.y-offset >= 0, track.y+offset < h,
              Int(pixel(mid,track.y))-max(Int(pixel(mid,track.y-offset)),Int(pixel(mid,track.y+offset))) >= 18 else { return nil }
        return Self(time:time,playback:playback,button:CGPoint(x:center.x/CGFloat(w),y:center.y/CGFloat(h)),
                    seekStart:CGPoint(x:Double(track.start+1)/Double(w),y:Double(track.y)/Double(h)))
    }
}

/// Only evaluated after a verified, paused 00:00 and a successful Play click.
/// When the time label fades during the first seconds, require two consistent
/// late readings. A single seek, unrelated motion or a stale frame cannot pass.
struct EdgePlaybackProgressCheck {
    let total: Int
    private var previous: EdgePlayerTime?
    private var previousAt: TimeInterval = 0

    init(total: Int) { self.total = total }

    mutating func confirms(_ sample: EdgePlayerTime, after seconds: TimeInterval) -> Bool {
        guard sample.total == total, sample.elapsed > 0, sample.elapsed <= total,
              seconds.isFinite, seconds >= 0 else { return false }
        if sample.elapsed <= 5 { return true }
        guard Double(sample.elapsed) <= seconds + 1 else { return false }
        guard let previous else {
            self.previous = sample
            previousAt = seconds
            return false
        }
        guard seconds > previousAt, sample.elapsed > previous.elapsed else { return false }
        let gap = seconds - previousAt
        self.previous = sample
        previousAt = seconds
        return gap <= 3 && abs(Double(sample.elapsed - previous.elapsed) - gap) <= 1
    }

    var timeoutDescription: String {
        previous == nil ? "未能读到播放时间推进" : "未能连续确认播放进度"
    }
}

/// Only used for a user-selected window with autoplay enabled. No global polling,
/// no permission prompt, no action on chat windows or unverified hit targets.
@MainActor
final class EdgeWeChatVisualPlayback {
    private let window: EdgeRecordableWindow
    private init(window: EdgeRecordableWindow) { self.window = window }

    private var originalPointer: CGPoint?
    private var movedPointer: CGPoint?
    private var hitFailure = ""

    static func prepare(window: EdgeRecordableWindow, deadline: TimeInterval,
                        beforePlay: @Sendable (Int?) -> Bool) async -> EdgePlaybackAutoStartOutcome? {
        guard #available(macOS 14.0, *), AXIsProcessTrusted(), !Task.isCancelled else { return nil }
        return await EdgeWeChatVisualPlayback(window:window).run(deadline:deadline,beforePlay:beforePlay)
    }

    private func failure(_ reason: String) -> EdgePlaybackAutoStartOutcome {
        EdgePlaybackAutoStartOutcome(tier:.visualWindowControl,didRestartFromBeginning:false,didConfirmPlayback:false,
            notice:"自动播放未确认：\(reason)，本次录屏未保存")
    }

    @available(macOS 14.0, *)
    private func run(deadline: TimeInterval, beforePlay: @Sendable (Int?) -> Bool) async -> EdgePlaybackAutoStartOutcome? {
        defer { restorePointerIfUnchanged() }
        guard let content = try? await SCShareableContent.excludingDesktopWindows(true,onScreenWindowsOnly:true),
              let target = content.windows.first(where: { $0.windowID == window.windowID && $0.owningApplication?.processID == window.pid && $0.owningApplication?.bundleIdentifier == window.bundleIdentifier && $0.isOnScreen && $0.windowLayer == 0 }),
              target.frame == window.frame else { return failure("目标窗口已变化") }
        let filter = SCContentFilter(desktopIndependentWindow:target)
        let config = SCStreamConfiguration(); config.width = Int(target.frame.width.rounded()); config.height = Int(target.frame.height.rounded()); config.showsCursor=false; config.ignoreShadowsSingleWindow=true
        func capture() async -> CGImage? {
            guard !Task.isCancelled, ProcessInfo.processInfo.systemUptime < deadline else { return nil }
            return try? await SCScreenshotManager.captureImage(contentFilter:filter,configuration:config)
        }
        func read() async -> EdgeVisualPlayerControls? {
            guard let image = await capture() else { return nil }
            return await Task.detached(priority:.userInitiated) { EdgeVisualPlayerControls.detect(in:image) }.value
        }
        func clock() async -> EdgePlayerTime? {
            guard let image = await capture() else { return nil }
            return await Task.detached(priority:.userInitiated) {
                EdgePlayerClockSampler.read(CIImage(cgImage:image),context:CIContext(options:[.cacheIntermediates:false]))
            }.value
        }
        // Raising the explicitly selected window is safe; never click an unrecognized control.
        guard raiseExactWindow() else { return failure("无法聚焦指定窗口") }
        let focusDeadline = min(deadline, ProcessInfo.processInfo.systemUptime + 1.2)
        while !Task.isCancelled && ProcessInfo.processInfo.systemUptime < focusDeadline && verifiedPoint(CGPoint(x:0.5,y:0.72)) == nil {
            try? await Task.sleep(for:.milliseconds(80))
        }
        // Hover alone reveals the self-drawn control strip (not a click or a guessed seek).
        guard hover(CGPoint(x:0.50,y:0.72)) else { return failure("窗口被遮挡或焦点已变化") }
        try? await Task.sleep(for:.milliseconds(200))
        guard var controls = await read() else { return failure("未识别到时间、播放图标及进度条") }
        // Preparing the video is not recording. Require a fresh paused 00:00
        // observation before opening the writer, so old-position frames never
        // become the first committed frame. Some web players resume on seek;
        // pause/recheck and retry a bounded number of times, never claim zero
        // from a 00:01 clock or from motion alone.
        let total = controls.time.total
        for _ in 0..<3 {
            if controls.playback == .playing {
                guard click(controls.button) else { return failure("暂停控件失去有效命中：\(hitFailure)") }
                let pauseDeadline = min(deadline, ProcessInfo.processInfo.systemUptime + 2)
                var paused: EdgeVisualPlayerControls?
                while !Task.isCancelled && ProcessInfo.processInfo.systemUptime < pauseDeadline {
                    try? await Task.sleep(for: .milliseconds(80))
                    if let next = await read(), next.time.total == total, next.playback == .paused { paused = next; break }
                }
                guard let paused else { return failure("无法确认暂停") }
                controls = paused
            }
            if controls.time.elapsed == 0 { break }
            guard !Task.isCancelled, ProcessInfo.processInfo.systemUptime < deadline,
                  click(controls.seekStart) else { return failure("进度条失去有效命中：\(hitFailure)") }
            let rewindDeadline = min(deadline, ProcessInfo.processInfo.systemUptime + 2.5)
            var rewound: EdgeVisualPlayerControls?
            while !Task.isCancelled && ProcessInfo.processInfo.systemUptime < rewindDeadline {
                try? await Task.sleep(for: .milliseconds(80))
                if let next = await read(), next.time.total == total, next.time.elapsed == 0 { rewound = next; break }
            }
            guard let rewound else { return failure("未确认进度回到 00:00") }
            controls = rewound
        }
        guard !Task.isCancelled, ProcessInfo.processInfo.systemUptime < deadline,
              controls.isVerifiedPausedStart(expectedTotal: total) else {
            return failure("未能确认播放器停在 00:00，请重试或关闭自动从头播放")
        }
        // Source duration is read once, before issuing Play. No end-of-video OCR.
        guard beforePlay(total) else { return failure("录制流或定时时长未准备好") }
        guard click(controls.button) else { return failure("播放控件失去有效命中：\(hitFailure)") }
        let playStarted = ProcessInfo.processInfo.systemUptime
        var progress = EdgePlaybackProgressCheck(total: total)
        // A click may hide the controls immediately. Re-expose the strip with
        // verified hover, without toggling playback again.
        var hoverRetries = 0
        while !Task.isCancelled && ProcessInfo.processInfo.systemUptime < deadline {
            try? await Task.sleep(for:.milliseconds(220))
            if let next = await clock() {
                guard next.total == total else { return failure("视频内容已切换") }
                if progress.confirms(next, after: ProcessInfo.processInfo.systemUptime - playStarted) {
                    return EdgePlaybackAutoStartOutcome(tier:.visualWindowControl,didRestartFromBeginning:true,didConfirmPlayback:true,knownDurationSeconds:total,notice:"已确认从头播放 · 视频时长 \(EdgePlayerTime.format(total))")
                }
            } else if hoverRetries < 3 {
                hoverRetries += 1
                guard hover(CGPoint(x:0.50,y:0.72)) else { return failure("播放验证期间窗口或指针已变化") }
            }
        }
        return failure(progress.timeoutDescription)
    }

    private func raiseExactWindow() -> Bool {
        let app=AXUIElementCreateApplication(window.pid)
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app,kAXWindowsAttribute as CFString,&raw) == .success, let windows=raw as? [AXUIElement] else { return false }
        let matches=windows.filter { item in
            var p:CFTypeRef?, s:CFTypeRef?
            guard AXUIElementCopyAttributeValue(item,kAXPositionAttribute as CFString,&p) == .success,
                  AXUIElementCopyAttributeValue(item,kAXSizeAttribute as CFString,&s) == .success,
                  let p,let s,CFGetTypeID(p)==AXValueGetTypeID(),CFGetTypeID(s)==AXValueGetTypeID() else { return false }
            var point=CGPoint.zero,size=CGSize.zero
            return AXValueGetValue(p as! AXValue,.cgPoint,&point) && AXValueGetValue(s as! AXValue,.cgSize,&size) && CGRect(origin:point,size:size)==window.frame
        }
        guard matches.count == 1, !Task.isCancelled else { return false }
        NSRunningApplication(processIdentifier:window.pid)?.activate(options:[])
        _ = AXUIElementSetAttributeValue(app,kAXFrontmostAttribute as CFString,kCFBooleanTrue)
        _ = AXUIElementSetAttributeValue(matches[0],kAXMainAttribute as CFString,kCFBooleanTrue)
        return AXUIElementPerformAction(matches[0],kAXRaiseAction as CFString) == .success
    }

    /// WindowServer reports full-screen transparent Dock/NotificationCenter surfaces.
    /// Use normal-window Z-order plus AX hit-testing to validate the actual recipient.
    private func verifiedPoint(_ normalized: CGPoint) -> CGPoint? {
        guard !Task.isCancelled, AXIsProcessTrusted(), (0...1).contains(normalized.x), (0...1).contains(normalized.y) else { return nil }
        let point=CGPoint(x:window.frame.minX+normalized.x*window.frame.width,y:window.frame.minY+normalized.y*window.frame.height)
        guard let info=CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]] else { return nil }
        let top=info.first { row in
            guard (row[kCGWindowLayer as String] as? Int ?? -1) == 0,
                  (row[kCGWindowAlpha as String] as? Double ?? 1) > 0.02,
                  let raw=row[kCGWindowBounds as String] as? [String:Any], let rect=CGRect(dictionaryRepresentation:raw as CFDictionary) else { return false }
            return rect.contains(point)
        }
        guard let top, top[kCGWindowNumber as String] as? UInt32 == window.windowID,
              top[kCGWindowOwnerPID as String] as? Int32 == window.pid,
              let raw=top[kCGWindowBounds as String] as? [String:Any], CGRect(dictionaryRepresentation:raw as CFDictionary)==window.frame else { hitFailure = "窗口层级或尺寸变化"; return nil }
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(),Float(point.x),Float(point.y),&hit) == .success, let hit else { hitFailure = "无法验证辅助功能命中"; return nil }
        var pid: pid_t=0
        guard AXUIElementGetPid(hit,&pid) == .success, isOwnedHitProcess(pid) else { hitFailure = "命中其他进程"; return nil }
        return point
    }

    private func isOwnedHitProcess(_ pid: pid_t) -> Bool {
        if pid == window.pid { return true }
        // WeChat embeds the Channels WebView in WeChatAppEx. Accept only a
        // direct child whose executable is inside the selected app's bundle.
        guard pid > 0, let parentBundle = NSRunningApplication(processIdentifier:window.pid)?.bundleURL?.resolvingSymlinksInPath().path else { return false }
        var info = proc_bsdinfo()
        let bytes = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid,PROC_PIDTBSDINFO,0,&info,bytes) == bytes, info.pbi_ppid == UInt32(window.pid) else { return false }
        var path = [CChar](repeating:0,count:4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid,&path,UInt32(path.count)) > 0 else { return false }
        let rawPath = String(decoding: path.prefix(while: { $0 != 0 }).map { UInt8(bitPattern:$0) }, as: UTF8.self)
        let executable = URL(fileURLWithPath:rawPath).resolvingSymlinksInPath().path
        return executable.hasPrefix(parentBundle + "/Contents/") && URL(fileURLWithPath:executable).lastPathComponent == "WeChatAppEx"
    }

    private func movePointer(to point: CGPoint) -> Bool {
        if let movedPointer, let current=CGEvent(source:nil)?.location,
           hypot(current.x-movedPointer.x,current.y-movedPointer.y)>12 {
            hitFailure = "鼠标已被用户移动"; return false
        }
        if originalPointer == nil { originalPointer=CGEvent(source:nil)?.location }
        guard CGWarpMouseCursorPosition(point) == .success,
              let event=CGEvent(mouseEventSource:nil,mouseType:.mouseMoved,mouseCursorPosition:point,mouseButton:.left) else {
            hitFailure = "无法定位指针"; return false
        }
        event.post(tap:.cghidEventTap)
        movedPointer=point
        return true
    }

    private func hover(_ normalized: CGPoint) -> Bool {
        guard let point=verifiedPoint(normalized) else { return false }
        return movePointer(to:point)
    }

    private func click(_ normalized: CGPoint) -> Bool {
        guard let point=verifiedPoint(normalized), movePointer(to:point), verifiedPoint(normalized) == point,
              let down=CGEvent(mouseEventSource:nil,mouseType:.leftMouseDown,mouseCursorPosition:point,mouseButton:.left),
              let up=CGEvent(mouseEventSource:nil,mouseType:.leftMouseUp,mouseCursorPosition:point,mouseButton:.left) else { return false }
        down.setIntegerValueField(.mouseEventClickState,value:1); up.setIntegerValueField(.mouseEventClickState,value:1)
        down.post(tap:.cghidEventTap); up.post(tap:.cghidEventTap)
        return true
    }

    private func restorePointerIfUnchanged() {
        guard let originalPointer, let movedPointer, let current=CGEvent(source:nil)?.location,
              hypot(current.x-movedPointer.x,current.y-movedPointer.y)<=12,
              let event=CGEvent(mouseEventSource:nil,mouseType:.mouseMoved,mouseCursorPosition:originalPointer,mouseButton:.left) else { return }
        _ = CGWarpMouseCursorPosition(originalPointer)
        event.post(tap:.cghidEventTap)
    }
}
