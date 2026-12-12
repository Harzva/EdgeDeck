import AppKit
import ApplicationServices
import CoreGraphics
import CoreVideo
import Foundation

// MARK: - Control Tier & Outcome

public enum EdgePlaybackControlTier: String, Equatable, Sendable {
    case bypass
    case browserAppleScriptJS
    case nativePlayerAppleScript
    case nativePlayerAX
    case genericSemanticAX
    case passiveMotionWait
    case visualWindowControl
}

public struct EdgePlaybackAutoStartOutcome: Equatable, Sendable {
    public let tier: EdgePlaybackControlTier
    public let didRestartFromBeginning: Bool
    public let didConfirmPlayback: Bool
    public let knownDurationSeconds: Int?
    public let notice: String?

    /// A moving frame alone cannot prove a restart at the beginning.
    var isConfirmedRestart: Bool { didRestartFromBeginning && didConfirmPlayback }

    public init(
        tier: EdgePlaybackControlTier,
        didRestartFromBeginning: Bool,
        didConfirmPlayback: Bool,
        knownDurationSeconds: Int? = nil,
        notice: String? = nil
    ) {
        self.tier = tier
        self.didRestartFromBeginning = didRestartFromBeginning
        self.didConfirmPlayback = didConfirmPlayback
        self.knownDurationSeconds = knownDurationSeconds
        self.notice = notice
    }
}

// MARK: - Pre-Roll Visual Motion Probe

/// Thread-safe visual motion probe used during pre-roll arming to detect genuine
/// playback start while rejecting static frames, FairPlay/DRM black frames,
/// single-quadrant spinners, and top-bar danmaku.
public final class EdgePreRollFrameProbe: @unchecked Sendable {
    static let targetGridSize = 64
    static let minSampleInterval: TimeInterval = 0.08
    static let drmBlackMeanThreshold: Double = 2.0
    static let drmBlackVarianceThreshold: Double = 0.5
    static let quadrantMotionMADThreshold: Double = 4.0
    static let requiredMovingQuadrants = 3
    static let requiredConsecutiveDeltas = 2

    private let lock = NSLock()
    private var frameCount: Int = 0
    private var confirmedMotion: Bool = false
    private var previousGrid: [UInt8]?
    private var previousWidth: Int = 0
    private var previousHeight: Int = 0
    private var lastEvaluatedTimestamp: TimeInterval?
    private var consecutiveMovingDeltas: Int = 0

    public init() {}

    public var hasConfirmedMotion: Bool {
        lock.lock()
        defer { lock.unlock() }
        return confirmedMotion
    }

    public var receivedFrameCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return frameCount
    }

    public func reset() {
        lock.lock()
        defer { lock.unlock() }
        frameCount = 0
        confirmedMotion = false
        previousGrid = nil
        previousWidth = 0
        previousHeight = 0
        lastEvaluatedTimestamp = nil
        consecutiveMovingDeltas = 0
    }

    /// Extracts a 64x64 center-cropped luma grid from `pixelBuffer` and evaluates
    /// multi-quadrant playback motion.
    @discardableResult
    public func ingest(pixelBuffer: CVPixelBuffer, at timestamp: TimeInterval) -> Bool {
        guard let grid = Self.extractCenterCropLumaGrid(
            from: pixelBuffer,
            targetSize: Self.targetGridSize
        ) else {
            lock.lock()
            frameCount += 1
            let confirmed = confirmedMotion
            lock.unlock()
            return confirmed
        }
        return evaluateLumaGrid(
            grid,
            width: Self.targetGridSize,
            height: Self.targetGridSize,
            at: timestamp
        )
    }

    /// Pure deterministic luma-grid evaluator suitable for both live capture ingestion
    /// and zero-Metal unit tests.
    ///
    /// - Rejects FairPlay/DRM black frames (`meanLuma < 2.0 && lumaVariance < 0.5`).
    /// - Throttles inter-frame comparisons to ~80ms (`minSampleInterval`).
    /// - Excludes the dead-center spinner hub when `width >= 16 && height >= 16`.
    /// - Confirms playback motion only when `>= 3` of 4 quadrants exceed the MAD threshold
    ///   across `2` consecutive sampled deltas.
    @discardableResult
    public func evaluateLumaGrid(
        _ grid: [UInt8],
        width: Int,
        height: Int,
        at timestamp: TimeInterval
    ) -> Bool {
        lock.lock()
        defer { lock.unlock() }

        frameCount += 1
        if confirmedMotion {
            return true
        }

        let pixelCount = width * height
        guard width >= 2, height >= 2, grid.count >= pixelCount else {
            return false
        }

        // 1. Compute global luma mean & variance for FairPlay/DRM black-frame guard.
        var sum: Double = 0
        var sumSq: Double = 0
        for i in 0..<pixelCount {
            let v = Double(grid[i])
            sum += v
            sumSq += v * v
        }
        let n = Double(pixelCount)
        let meanLuma = sum / n
        let variance = max(0.0, (sumSq / n) - (meanLuma * meanLuma))

        if meanLuma < Self.drmBlackMeanThreshold && variance < Self.drmBlackVarianceThreshold {
            previousGrid = nil
            previousWidth = 0
            previousHeight = 0
            lastEvaluatedTimestamp = nil
            consecutiveMovingDeltas = 0
            return false
        }

        // 2. Establish baseline frame if none exists or dimensions changed.
        guard let prev = previousGrid, previousWidth == width, previousHeight == height else {
            previousGrid = Array(grid.prefix(pixelCount))
            previousWidth = width
            previousHeight = height
            lastEvaluatedTimestamp = timestamp
            consecutiveMovingDeltas = 0
            return false
        }

        // 3. Throttle comparison cadence to ~80ms (tiny epsilon avoids IEEE-754 drift).
        if let lastTs = lastEvaluatedTimestamp,
           timestamp >= lastTs,
           (timestamp - lastTs) < (Self.minSampleInterval - 1e-4) {
            return false
        }

        // 4. Compute 4-quadrant MAD against previous sampled grid.
        // For grids >= 16x16, exclude the central 25%x25% spinner hub so a dead-center
        // loading spinner overlapping all 4 inner corners cannot spoof full-frame motion.
        let midX = width / 2
        let midY = height / 2
        let useCenterMask = (width >= 16 && height >= 16)
        let cxMin = (width * 3) / 8
        let cxMax = (width * 5) / 8
        let cyMin = (height * 3) / 8
        let cyMax = (height * 5) / 8

        var quadDiffSum: (Int, Int, Int, Int) = (0, 0, 0, 0)
        var quadCount: (Int, Int, Int, Int) = (0, 0, 0, 0)

        for y in 0..<height {
            let rowOffset = y * width
            let yHalf = y < midY ? 0 : 2
            let inCenterY = useCenterMask && (y >= cyMin && y < cyMax)
            for x in 0..<width {
                if inCenterY && (x >= cxMin && x < cxMax) {
                    continue
                }
                let idx = rowOffset + x
                let diff = abs(Int(grid[idx]) - Int(prev[idx]))
                let quad = yHalf + (x < midX ? 0 : 1)
                switch quad {
                case 0:
                    quadDiffSum.0 += diff
                    quadCount.0 += 1
                case 1:
                    quadDiffSum.1 += diff
                    quadCount.1 += 1
                case 2:
                    quadDiffSum.2 += diff
                    quadCount.2 += 1
                default:
                    quadDiffSum.3 += diff
                    quadCount.3 += 1
                }
            }
        }

        let mads: [Double] = [
            quadCount.0 > 0 ? Double(quadDiffSum.0) / Double(quadCount.0) : 0,
            quadCount.1 > 0 ? Double(quadDiffSum.1) / Double(quadCount.1) : 0,
            quadCount.2 > 0 ? Double(quadDiffSum.2) / Double(quadCount.2) : 0,
            quadCount.3 > 0 ? Double(quadDiffSum.3) / Double(quadCount.3) : 0,
        ]
        let movingQuadrants = mads.reduce(0) { partial, mad in
            partial + (mad >= Self.quadrantMotionMADThreshold ? 1 : 0)
        }

        previousGrid = Array(grid.prefix(pixelCount))
        lastEvaluatedTimestamp = timestamp

        if movingQuadrants >= Self.requiredMovingQuadrants {
            consecutiveMovingDeltas += 1
            if consecutiveMovingDeltas >= Self.requiredConsecutiveDeltas {
                confirmedMotion = true
                return true
            }
        } else {
            consecutiveMovingDeltas = 0
        }

        return false
    }

    private static func extractCenterCropLumaGrid(
        from pixelBuffer: CVPixelBuffer,
        targetSize: Int
    ) -> [UInt8]? {
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        guard width >= 2, height >= 2, targetSize >= 2 else { return nil }

        guard CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess else {
            return nil
        }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        let pixelFormat = CVPixelBufferGetPixelFormatType(pixelBuffer)

        // Crop inner 70% when large enough to avoid titlebars, bottom HUDs, and top danmaku.
        let insetX = width >= 32 ? Int(Double(width) * 0.15) : 0
        let insetY = height >= 32 ? Int(Double(height) * 0.15) : 0
        let cropW = max(1, width - insetX * 2)
        let cropH = max(1, height - insetY * 2)

        var grid = [UInt8](repeating: 0, count: targetSize * targetSize)

        switch pixelFormat {
        case kCVPixelFormatType_32BGRA, kCVPixelFormatType_32ARGB:
            guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
            let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
            let ptr = baseAddress.assumingMemoryBound(to: UInt8.self)
            let isBGRA = (pixelFormat == kCVPixelFormatType_32BGRA)

            for ty in 0..<targetSize {
                let sy = min(height - 1, insetY + (ty * cropH) / targetSize)
                let rowBase = sy * bytesPerRow
                let dstRow = ty * targetSize
                for tx in 0..<targetSize {
                    let sx = min(width - 1, insetX + (tx * cropW) / targetSize)
                    let px = rowBase + sx * 4
                    let r: Int
                    let g: Int
                    let b: Int
                    if isBGRA {
                        b = Int(ptr[px])
                        g = Int(ptr[px + 1])
                        r = Int(ptr[px + 2])
                    } else {
                        r = Int(ptr[px + 1])
                        g = Int(ptr[px + 2])
                        b = Int(ptr[px + 3])
                    }
                    // Rec.601 integer luma approximation: (77*R + 150*G + 29*B) >> 8
                    grid[dstRow + tx] = UInt8((77 * r + 150 * g + 29 * b) >> 8)
                }
            }
            return grid

        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
             kCVPixelFormatType_420YpCbCr8BiPlanarFullRange:
            guard CVPixelBufferGetPlaneCount(pixelBuffer) > 0,
                  let yBase = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0) else {
                return nil
            }
            let yWidth = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
            let yHeight = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
            let bytesPerRow = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
            let ptr = yBase.assumingMemoryBound(to: UInt8.self)

            let yInsetX = yWidth >= 32 ? Int(Double(yWidth) * 0.15) : 0
            let yInsetY = yHeight >= 32 ? Int(Double(yHeight) * 0.15) : 0
            let yCropW = max(1, yWidth - yInsetX * 2)
            let yCropH = max(1, yHeight - yInsetY * 2)

            for ty in 0..<targetSize {
                let sy = min(yHeight - 1, yInsetY + (ty * yCropH) / targetSize)
                let rowBase = sy * bytesPerRow
                let dstRow = ty * targetSize
                for tx in 0..<targetSize {
                    let sx = min(yWidth - 1, yInsetX + (tx * yCropW) / targetSize)
                    grid[dstRow + tx] = ptr[rowBase + sx]
                }
            }
            return grid

        default:
            return nil
        }
    }
}

// MARK: - Playback Auto-Starter

public enum EdgePlaybackAutoStarter {
    public static let defaultArmBudgetSeconds: TimeInterval = 2.2
    static let visualArmBudgetSeconds: TimeInterval = 12.0
    public static let userDefaultsKey = "EdgeDeck.autoPlayFromStart"

    static let passiveWaitNotice = "等待播放确认（画面变化不能证明归零）…"

    // MARK: Target Classification

    enum BrowserKind: String, CaseIterable, Equatable, Sendable {
        case safari = "com.apple.Safari"
        case chrome = "com.google.Chrome"
        case arc = "company.thebrowser.Browser"
        case edge = "com.microsoft.edgemac"
        case brave = "com.brave.Browser"
        case ego = "com.citrolabs.ego.lite"

        var bundleIdentifier: String { rawValue }
    }

    enum TargetStrategy: Equatable, Sendable {
        case bypass
        case browser(BrowserKind)
        case quickTime
        case vlc
        case iina
        case genericAXOrPassive
        case wechatVisual

        var isAppleScriptCapable: Bool {
            switch self {
            case .browser, .quickTime, .vlc:
                return true
            case .bypass, .iina, .genericAXOrPassive, .wechatVisual:
                return false
            }
        }
    }

    private static let denylistedBundleIDs: Set<String> = [
        // Terminals
        "com.apple.terminal",
        "com.googlecode.iterm2",
        "dev.warp.warp-stable",
        "com.mitchellh.ghostty",
        "net.kovidgoyal.kitty",
        "org.alacritty",
        "io.alacritty",
        "co.zeit.hyper",
        "com.github.wez.wezterm",
        // IDEs & Code Editors
        "com.apple.dt.xcode",
        "com.microsoft.vscode",
        "com.microsoft.vscodeinsiders",
        "com.todesktop.230313mzl4w4u92", // Cursor
        "com.exafunction.windsurf",
        "com.google.antigravity",
        "dev.zed.zed",
        "com.panic.nova",
        // System / Finder / Mail / Notes / Messaging
        "com.apple.finder",
        "com.apple.mail",
        "com.apple.notes",
        "com.apple.mobilesms",
        "com.apple.systempreferences",
        "com.apple.systemsettings",
        "com.apple.activitymonitor",
        "com.apple.console",
        "com.apple.textedit",
        "com.apple.preview",
        "com.apple.ical",
        "com.apple.addressbook",
        "com.apple.reminders",
        "com.tinyspeck.slackmacgap",
        // EdgeDeck itself
        "com.edgedeck.app",
    ]

    private static let denylistedBundlePrefixes: [String] = [
        "com.jetbrains.",
        "com.sublimetext.",
    ]

    private static let denylistedAppNameSubstrings: [String] = [
        "terminal",
        "终端",
        "iterm",
        "warp",
        "ghostty",
        "kitty",
        "alacritty",
        "wezterm",
        "xcode",
        "visual studio code",
        "vscode",
        "cursor",
        "windsurf",
        "antigravity",
        "finder",
        "访达",
        "slack",
        "system settings",
        "系统设置",
        "activity monitor",
        "活动监视器",
        "textedit",
        "文本编辑",
        "edgedeck",
    ]

    private static let denylistedExactAppNames: Set<String> = [
        "code",
        "mail",
        "邮件",
        "notes",
        "备忘录",
        "messages",
        "信息",
        "preview",
        "预览",
        "console",
        "控制台",
    ]

    private static let weChatPlayerTitleKeywords: [String] = [
        "视频号",
        "channels",
        "视频",
        "video",
        "直播",
        "live",
        "播放",
        "player",
        "看一看",
        ".mp4",
        ".mov",
        ".mkv",
        ".webm",
    ]

    private static let weChatPlainIMTitles: Set<String> = [
        "微信",
        "wechat",
        "微信 (聊天)",
        "wechat (chats)",
        "文件传输助手",
        "file transfer",
    ]

    static func classify(_ window: EdgeRecordableWindow) -> TargetStrategy {
        let lowerBundle = window.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let trimmedAppName = window.appName.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowerAppName = trimmedAppName.lowercased()

        // Tier 1: Known Browsers
        if let browser = BrowserKind.allCases.first(where: { $0.bundleIdentifier.lowercased() == lowerBundle }) {
            return .browser(browser)
        }

        // Tier 2: Known Native Players
        if lowerBundle == "com.apple.quicktimeplayerx" {
            return .quickTime
        }
        if lowerBundle == "org.videolan.vlc" {
            return .vlc
        }
        if lowerBundle == "com.colliderli.iina" {
            return .iina
        }

        // Tier 0: Hard Bypass Denylist
        if !lowerBundle.isEmpty {
            if denylistedBundleIDs.contains(lowerBundle)
                || denylistedBundlePrefixes.contains(where: { lowerBundle.hasPrefix($0) }) {
                return .bypass
            }
        }
        if denylistedExactAppNames.contains(lowerAppName)
            || denylistedAppNameSubstrings.contains(where: { lowerAppName.contains($0) }) {
            return .bypass
        }

        // WeChatAppEx (Channels / Mini Program / Standalone Media Player process)
        if lowerBundle == "com.tencent.flue.wechatappex"
            || lowerBundle.contains("wechatappex")
            || lowerAppName.contains("wechatappex")
            || lowerAppName.contains("小程序")
            || lowerAppName.contains("视频号") {
            return .wechatVisual
        }

        // Main WeChat process (`com.tencent.xinWeChat`): require positive player/Channels
        // evidence and never arm plain IM chat windows.
        let isMainWeChat = lowerBundle == "com.tencent.xinwechat"
            || lowerBundle.contains("xinwechat")
            || lowerAppName == "wechat"
            || trimmedAppName == "微信"
        if isMainWeChat {
            let title = window.windowTitle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                .replacingOccurrences(of: "（", with: "(").replacingOccurrences(of: "）", with: ")")
                .replacingOccurrences(of: " ", with: "")
            // The current desktop Channels player uses this generic window title.
            // Only the visual adapter may authorize input for such a window.
            if ["微信(窗口)", "wechat(window)"].contains(title) { return .wechatVisual }
            return hasPositiveWeChatPlayerEvidence(window) ? .wechatVisual : .bypass
        }

        // Other non-denylisted apps fall into Tier 3 (Semantic AX -> Passive Wait).
        return .genericAXOrPassive
    }

    private static func hasPositiveWeChatPlayerEvidence(_ window: EdgeRecordableWindow) -> Bool {
        let trimmedTitle = window.windowTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowerTitle = trimmedTitle.lowercased()

        if !lowerTitle.isEmpty {
            if weChatPlayerTitleKeywords.contains(where: { lowerTitle.contains($0) }) {
                return true
            }
            if weChatPlainIMTitles.contains(lowerTitle) {
                return false
            }
            // Non-empty non-video title on main WeChat (e.g. contact/group chat name) -> IM chat.
            return false
        }

        // Empty title on WeChat: allow only clear portrait standalone player geometry
        // (e.g., Channels / vertical video viewer) rather than landscape IM chat windows.
        let width = window.frame.width
        let height = window.frame.height
        guard width >= 240, height >= 400 else { return false }
        return (height / width) >= 1.25
    }

    public static func shouldArmPreRoll(for window: EdgeRecordableWindow) -> Bool {
        classify(window) != .bypass
    }

    // MARK: Region Crop -> Topmost Window Resolution

    /// Resolves a region drag `cropRect` to the frontmost on-screen window intersecting it,
    /// accepting that topmost window ONLY when its intersection covers at least 85% of
    /// `cropRect`'s area.
    public static func resolveWindowForCropRect(
        _ cropRect: CGRect,
        windows: [EdgeRecordableWindow]
    ) -> EdgeRecordableWindow? {
        guard !cropRect.isNull, !cropRect.isInfinite, cropRect.width > 0, cropRect.height > 0 else {
            return nil
        }
        let cropArea = cropRect.width * cropRect.height
        guard cropArea > 0 else { return nil }

        let sorted = windows
            .filter { $0.isOnScreen && $0.frame.width > 0 && $0.frame.height > 0 }
            .sorted { lhs, rhs in
                if lhs.zIndex != rhs.zIndex {
                    return lhs.zIndex < rhs.zIndex
                }
                return lhs.windowID < rhs.windowID
            }

        for candidate in sorted {
            let intersection = cropRect.intersection(candidate.frame)
            guard !intersection.isNull, intersection.width > 0, intersection.height > 0 else {
                continue
            }
            // Topmost intersecting window found: require >= 85% coverage, otherwise reject
            // (prevents controlling an occluded background window or multi-window selection).
            let intersectionArea = intersection.width * intersection.height
            return (intersectionArea + 1e-9 >= cropArea * 0.85) ? candidate : nil
        }
        return nil
    }

    // MARK: Automation TCC Preflight (Non-Blocking, Off-MainActor)

    /// Silently checks macOS Automation permission for AppleScript-capable targets.
    /// If consent has never been requested (`-1744` / `errAEEventWouldRequireUserConsent`),
    /// prompts once on a detached utility task BEFORE the recording arming deadline starts.
    /// Never re-prompts on `-1743` (explicitly denied) and never touches non-AppleScript apps.
    public static func preflightAutomationIfNeeded(for window: EdgeRecordableWindow) async {
        let strategy = classify(window)
        guard strategy.isAppleScriptCapable,
              let bundleID = automationBundleIdentifier(for: strategy) else {
            return
        }

        await Task.detached(priority: .utility) {
            let silentStatus = automationPermissionStatus(
                for: bundleID,
                askUserIfNeeded: false
            )
            // errAEEventWouldRequireUserConsent == -1744
            if silentStatus == OSStatus(-1744) {
                _ = automationPermissionStatus(
                    for: bundleID,
                    askUserIfNeeded: true
                )
            }
        }.value
    }

    private static func automationBundleIdentifier(for strategy: TargetStrategy) -> String? {
        switch strategy {
        case let .browser(kind):
            return kind.bundleIdentifier
        case .quickTime:
            return "com.apple.QuickTimePlayerX"
        case .vlc:
            return "org.videolan.vlc"
        case .bypass, .iina, .genericAXOrPassive, .wechatVisual:
            return nil
        }
    }

    private static func automationPermissionStatus(
        for bundleID: String,
        askUserIfNeeded: Bool
    ) -> OSStatus {
        let targetDescriptor = NSAppleEventDescriptor(bundleIdentifier: bundleID)
        guard let aeDescPtr = targetDescriptor.aeDesc else {
            return OSStatus(paramErr)
        }
        var descCopy = AEDesc()
        let dupStatus = AEDuplicateDesc(aeDescPtr, &descCopy)
        guard dupStatus == noErr else {
            return OSStatus(dupStatus)
        }
        defer { AEDisposeDesc(&descCopy) }
        // typeWildCard ('****') = 0x2A2A2A2A
        return AEDeterminePermissionToAutomateTarget(
            &descCopy,
            AEEventClass(0x2A2A_2A2A),
            AEEventID(0x2A2A_2A2A),
            askUserIfNeeded
        )
    }

    // MARK: Main Entrypoint

    public static func prepareAndStartPlayback(
        for window: EdgeRecordableWindow,
        frameProbe: EdgePreRollFrameProbe,
        budgetSeconds: TimeInterval = defaultArmBudgetSeconds,
        beforePlayback: @escaping @Sendable (Int?) -> Bool = { _ in true },
        onNotice: @escaping @Sendable (String) -> Void
    ) async -> EdgePlaybackAutoStartOutcome {
        let strategy = classify(window)
        guard strategy != .bypass else {
            return EdgePlaybackAutoStartOutcome(
                tier: .bypass,
                didRestartFromBeginning: false,
                didConfirmPlayback: false,
                knownDurationSeconds: nil,
                notice: nil
            )
        }

        let deadline = ProcessInfo.processInfo.systemUptime + max(0.05, budgetSeconds)
        var fallbackHintNotice: String?
        if strategy == .wechatVisual {
            onNotice("正在识别微信视频号播放控件…")
            if let outcome = await EdgeWeChatVisualPlayback.prepare(window: window, deadline: deadline, beforePlay: beforePlayback) {
                if let notice = outcome.notice { onNotice(notice) }
                return outcome
            }
            return EdgePlaybackAutoStartOutcome(tier: .visualWindowControl, didRestartFromBeginning: false,
                didConfirmPlayback: false, notice: "未确认微信播放器自动开播；没有保存未经验证的录屏")
        }
        // For semantic/scripted players, start writing before issuing any playback command.
        // A short lead-in is preferable to losing the opening audio/video frames.
        guard beforePlayback(nil) else {
            return EdgePlaybackAutoStartOutcome(tier: .bypass, didRestartFromBeginning: false,
                didConfirmPlayback: false, notice: "录制流未准备好，未控制播放器")
        }

        // Tier 1: Browsers (AppleScript + synchronous multi-frame/shadow-DOM JS)
        if case let .browser(browser) = strategy {
            if !Task.isCancelled && ProcessInfo.processInfo.systemUptime < deadline {
                let browserResult = await attemptBrowserAppleScriptJS(
                    for: window,
                    browser: browser
                )
                switch browserResult {
                case let .started(durationSeconds):
                    let notice = "已从头开始播放"
                    onNotice(notice)
                    return EdgePlaybackAutoStartOutcome(
                        tier: .browserAppleScriptJS,
                        didRestartFromBeginning: true,
                        didConfirmPlayback: true,
                        knownDurationSeconds: durationSeconds,
                        notice: notice
                    )
                case .jsDisabledInBrowser:
                    fallbackHintNotice = "浏览器未开启「允许来自 Apple 事件的 JavaScript」，无法自动确认归零"
                    onNotice(fallbackHintNotice!)
                case .automationNotGranted:
                    fallbackHintNotice = "无法自动控制浏览器播放，请检查「自动化」权限"
                case .noVideoFound:
                    fallbackHintNotice = "没有找到可从头播放的网页视频"
                case .failed:
                    break
                }
            }
        }

        // Tier 2: Native Players (QuickTime / VLC AppleScript, IINA AX)
        if !Task.isCancelled && ProcessInfo.processInfo.systemUptime < deadline {
            switch strategy {
            case .quickTime:
                if let outcome = await attemptQuickTimeAppleScript(for: window) {
                    if let notice = outcome.notice { onNotice(notice) }
                    return outcome
                }
            case .vlc:
                if let outcome = await attemptVLCAppleScript() {
                    if let notice = outcome.notice { onNotice(notice) }
                    return outcome
                }
            case .iina:
                let axGranted = await MainActor.run {
                    EdgePermissionManager.shared.isAccessibilityGranted
                }
                if axGranted, let outcome = await attemptIINAAX(for: window) {
                    if let notice = outcome.notice { onNotice(notice) }
                    return outcome
                }
            case .browser, .genericAXOrPassive, .wechatVisual, .bypass:
                break
            }
        }

        // Tier 3A: Semantic AX (strictly gated on Accessibility + non-text focus guard)
        if !Task.isCancelled && ProcessInfo.processInfo.systemUptime < deadline {
            let axGranted = await MainActor.run {
                EdgePermissionManager.shared.isAccessibilityGranted
            }
            if axGranted,
               let outcome = await attemptGenericSemanticAX(
                   for: window,
                   frameProbe: frameProbe
               ) {
                if outcome.didConfirmPlayback {
                    if let notice = outcome.notice { onNotice(notice) }
                    return outcome
                }
                fallbackHintNotice = outcome.notice
            }
        }

        // Tier 3C: Passive-Armed Motion Wait (Phase 1 default — zero rogue clicks/cursor warps)
        return await runPassiveMotionWait(
            frameProbe: frameProbe,
            deadline: deadline,
            initialNotice: fallbackHintNotice ?? passiveWaitNotice,
            onNotice: onNotice
        )
    }

    // MARK: Tier 1 — Safe Static Browser AppleScript & Synchronous JS

    /// Synchronous JS injected via browser AppleScript: traverses `document`,
    /// same-origin `iframe`s, and open `shadowRoot`s, scores visible non-ad `<video>`
    /// elements by `visibleArea * (muted ? 1 : 2)`, rewinds to `0`, and calls `play()`.
    static let browserRestartVideoJS: String = """
    (function(){
      var videos = [];
      var visited = new Set();
      var adPattern = /\\b(ad|ads|advert|preroll|sponsor)\\b/i;
      function collect(root, win, depth) {
        if (!root || depth > 8 || visited.has(root)) return;
        visited.add(root);
        var list = [];
        try { list = root.querySelectorAll('video'); } catch (e) {}
        for (var i = 0; i < list.length; i++) {
          videos.push({ el: list[i], win: win });
        }
        var all = [];
        try { all = root.querySelectorAll('*'); } catch (e) {}
        for (var j = 0; j < all.length && j < 2500; j++) {
          var node = all[j];
          if (node.shadowRoot) {
            collect(node.shadowRoot, win, depth + 1);
          }
          if (node.tagName === 'IFRAME') {
            try {
              if (node.contentDocument && node.contentWindow) {
                collect(node.contentDocument, node.contentWindow, depth + 1);
              }
            } catch (e) {}
          }
        }
      }
      collect(document, window, 0);
      var best = null;
      var bestScore = -1;
      for (var k = 0; k < videos.length; k++) {
        var v = videos[k].el;
        var w = videos[k].win || window;
        if (!v || v.readyState < 1) continue;
        if (!Number.isFinite(v.duration) || v.duration <= 0.5) continue;
        var style = null;
        try { style = w.getComputedStyle(v); } catch (e) {}
        if (style && (style.display === 'none' || style.visibility === 'hidden' || parseFloat(style.opacity || '1') <= 0.05)) continue;
        var rect = v.getBoundingClientRect();
        if (!rect || rect.width < 40 || rect.height < 40) continue;
        var vw = w.innerWidth || document.documentElement.clientWidth || 1920;
        var vh = w.innerHeight || document.documentElement.clientHeight || 1080;
        var visW = Math.max(0, Math.min(rect.right, vw) - Math.max(rect.left, 0));
        var visH = Math.max(0, Math.min(rect.bottom, vh) - Math.max(rect.top, 0));
        var visibleArea = visW * visH;
        if (visibleArea <= 0) continue;
        var meta = (v.id || '') + ' ' + (v.className || '') + ' ' + (v.currentSrc || '');
        if (adPattern.test(meta)) continue;
        var score = visibleArea * (v.muted ? 1 : 2);
        if (score > bestScore) {
          bestScore = score;
          best = v;
        }
      }
      if (!best) return JSON.stringify({ ok: false, reason: 'no_video' });
      try {
        best.currentTime = 0;
        var p = best.play();
        if (p && typeof p.catch === 'function') { p.catch(function(){}); }
        return JSON.stringify({ ok: true, duration: Math.round(best.duration) });
      } catch (e) {
        return JSON.stringify({ ok: false, reason: 'play_error' });
      }
    })();
    """

    private enum BrowserJSAttemptResult: Sendable {
        case started(durationSeconds: Int?)
        case jsDisabledInBrowser
        case automationNotGranted
        case noVideoFound
        case failed
    }

    private struct BrowserJSResponse: Decodable {
        let ok: Bool
        let duration: Int?
        let reason: String?
    }

    static func appleScriptSource(for browser: BrowserKind) -> String {
        switch browser {
        case .safari:
            return """
            on control_safari(targetWinID, targetTitle, targetLeft, targetTop, targetRight, targetBottom, jsCode)
                with timeout of 1 second
                    tell application id "com.apple.Safari"
                        if not running then return "__ERR_NOT_RUNNING__"
                        set matchedWin to missing value
                        repeat with w in windows
                            try
                                if (id of w) is targetWinID then
                                    set matchedWin to w
                                    exit repeat
                                end if
                            end try
                        end repeat
                        if matchedWin is missing value then
                            repeat with w in windows
                                try
                                    set b to bounds of w
                                    set dx1 to (item 1 of b) - targetLeft
                                    if dx1 < 0 then set dx1 to -dx1
                                    set dy1 to (item 2 of b) - targetTop
                                    if dy1 < 0 then set dy1 to -dy1
                                    set dx2 to (item 3 of b) - targetRight
                                    if dx2 < 0 then set dx2 to -dx2
                                    set dy2 to (item 4 of b) - targetBottom
                                    if dy2 < 0 then set dy2 to -dy2
                                    if dx1 ≤ 6 and dy1 ≤ 6 and dx2 ≤ 6 and dy2 ≤ 6 then
                                        set matchedWin to w
                                        exit repeat
                                    end if
                                end try
                            end repeat
                        end if
                        if matchedWin is missing value and targetTitle is not "" then
                            repeat with w in windows
                                try
                                    if (name of w) is targetTitle then
                                        set matchedWin to w
                                        exit repeat
                                    end if
                                end try
                            end repeat
                        end if
                        if matchedWin is missing value then
                            if (count of windows) is 1 then
                                set matchedWin to window 1
                            else
                                return "__ERR_NO_WINDOW__"
                            end if
                        end if
                        return (do JavaScript jsCode in current tab of matchedWin) as text
                    end tell
                end timeout
            end control_safari
            """
        case .chrome:
            return chromiumAppleScriptSource(literalBundleID: "com.google.Chrome")
        case .arc:
            return chromiumAppleScriptSource(literalBundleID: "company.thebrowser.Browser")
        case .edge:
            return chromiumAppleScriptSource(literalBundleID: "com.microsoft.edgemac")
        case .brave:
            return chromiumAppleScriptSource(literalBundleID: "com.brave.Browser")
        case .ego:
            return chromiumAppleScriptSource(literalBundleID: "com.citrolabs.ego.lite")
        }
    }

    private static func chromiumAppleScriptSource(literalBundleID: String) -> String {
        """
        on control_chromium(targetTitle, targetLeft, targetTop, targetRight, targetBottom, jsCode)
            with timeout of 1 second
                tell application id "\(literalBundleID)"
                    if not running then return "__ERR_NOT_RUNNING__"
                    set matchedWin to missing value
                    repeat with w in windows
                        try
                            set b to bounds of w
                            set dx1 to (item 1 of b) - targetLeft
                            if dx1 < 0 then set dx1 to -dx1
                            set dy1 to (item 2 of b) - targetTop
                            if dy1 < 0 then set dy1 to -dy1
                            set dx2 to (item 3 of b) - targetRight
                            if dx2 < 0 then set dx2 to -dx2
                            set dy2 to (item 4 of b) - targetBottom
                            if dy2 < 0 then set dy2 to -dy2
                            if dx1 ≤ 6 and dy1 ≤ 6 and dx2 ≤ 6 and dy2 ≤ 6 then
                                if targetTitle is "" or (title of active tab of w) is targetTitle or (name of w) is targetTitle then
                                    set matchedWin to w
                                    exit repeat
                                else if matchedWin is missing value then
                                    set matchedWin to w
                                end if
                            end if
                        end try
                    end repeat
                    if matchedWin is missing value and targetTitle is not "" then
                        repeat with w in windows
                            try
                                if (title of active tab of w) is targetTitle or (name of w) is targetTitle then
                                    set matchedWin to w
                                    exit repeat
                                end if
                            end try
                        end repeat
                    end if
                    if matchedWin is missing value then
                        if (count of windows) is 1 then
                            set matchedWin to window 1
                        else
                            return "__ERR_NO_WINDOW__"
                        end if
                    end if
                    return (execute active tab of matchedWin javascript jsCode) as text
                end tell
            end timeout
        end control_chromium
        """
    }

    static let quickTimeAppleScriptSource: String = """
    on control_quicktime(targetTitle, targetLeft, targetTop, targetRight, targetBottom)
        with timeout of 1 second
            tell application id "com.apple.QuickTimePlayerX"
                if not running then return "__ERR_NOT_RUNNING__"
                if (count of documents) is 0 then return "__ERR_NO_DOC__"
                set targetDoc to missing value
                repeat with w in windows
                    try
                        set b to bounds of w
                        set dx1 to (item 1 of b) - targetLeft
                        if dx1 < 0 then set dx1 to -dx1
                        set dy1 to (item 2 of b) - targetTop
                        if dy1 < 0 then set dy1 to -dy1
                        set dx2 to (item 3 of b) - targetRight
                        if dx2 < 0 then set dx2 to -dx2
                        set dy2 to (item 4 of b) - targetBottom
                        if dy2 < 0 then set dy2 to -dy2
                        if dx1 ≤ 8 and dy1 ≤ 8 and dx2 ≤ 8 and dy2 ≤ 8 then
                            set targetDoc to document of w
                            exit repeat
                        end if
                    end try
                end repeat
                if targetDoc is missing value and targetTitle is not "" then
                    repeat with w in windows
                        try
                            if (name of w) is targetTitle then
                                set targetDoc to document of w
                                exit repeat
                            end if
                        end try
                    end repeat
                end if
                if targetDoc is missing value then
                    set targetDoc to document 1
                end if
                set current time of targetDoc to 0
                play targetDoc
                try
                    set dur to duration of targetDoc
                    return "OK:" & ((round dur) as text)
                on error
                    return "OK:"
                end try
            end tell
        end timeout
    end control_quicktime
    """

    static let vlcAppleScriptSource: String = """
    on control_vlc()
        with timeout of 1 second
            tell application id "org.videolan.vlc"
                if not running then return "__ERR_NOT_RUNNING__"
                set current time to 0
                if not playing then
                    play
                end if
                try
                    set dur to duration of current item
                    return "OK:" & ((round dur) as text)
                on error
                    return "OK:"
                end try
            end tell
        end timeout
    end control_vlc
    """

    /// Builds a parameterized AppleEvent subroutine call (`'ascr'` / `'psbr'`) carrying
    /// dynamic arguments as typed `NSAppleEventDescriptor`s with zero source interpolation.
    static func makeSubroutineAppleEvent(
        handlerName: String,
        arguments: [NSAppleEventDescriptor]
    ) -> NSAppleEventDescriptor {
        let event = NSAppleEventDescriptor(
            eventClass: AEEventClass(0x6173_6372), // kASAppleScriptSuite ('ascr')
            eventID: AEEventID(0x7073_6272),       // kASSubroutineEvent ('psbr')
            targetDescriptor: NSAppleEventDescriptor.currentProcess(),
            returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID)
        )
        event.setParam(
            NSAppleEventDescriptor(string: handlerName.lowercased()),
            forKeyword: AEKeyword(0x736E_616D)     // keyASSubroutineName ('snam')
        )
        let argsList = NSAppleEventDescriptor.list()
        for (index, arg) in arguments.enumerated() {
            argsList.insert(arg, at: index + 1)
        }
        event.setParam(argsList, forKeyword: AEKeyword(0x2D2D_2D2D)) // keyDirectObject ('----')
        return event
    }

    static func makeBrowserAppleEvent(
        for window: EdgeRecordableWindow,
        browser: BrowserKind
    ) -> (source: String, event: NSAppleEventDescriptor) {
        let source = appleScriptSource(for: browser)
        let left = Int32(window.frame.minX.rounded())
        let top = Int32(window.frame.minY.rounded())
        let right = Int32(window.frame.maxX.rounded())
        let bottom = Int32(window.frame.maxY.rounded())

        switch browser {
        case .safari:
            let event = makeSubroutineAppleEvent(
                handlerName: "control_safari",
                arguments: [
                    NSAppleEventDescriptor(int32: Int32(bitPattern: window.windowID)),
                    NSAppleEventDescriptor(string: window.windowTitle),
                    NSAppleEventDescriptor(int32: left),
                    NSAppleEventDescriptor(int32: top),
                    NSAppleEventDescriptor(int32: right),
                    NSAppleEventDescriptor(int32: bottom),
                    NSAppleEventDescriptor(string: browserRestartVideoJS),
                ]
            )
            return (source, event)
        case .chrome, .arc, .edge, .brave, .ego:
            let event = makeSubroutineAppleEvent(
                handlerName: "control_chromium",
                arguments: [
                    NSAppleEventDescriptor(string: window.windowTitle),
                    NSAppleEventDescriptor(int32: left),
                    NSAppleEventDescriptor(int32: top),
                    NSAppleEventDescriptor(int32: right),
                    NSAppleEventDescriptor(int32: bottom),
                    NSAppleEventDescriptor(string: browserRestartVideoJS),
                ]
            )
            return (source, event)
        }
    }

    static func makeQuickTimeAppleEvent(
        for window: EdgeRecordableWindow
    ) -> (source: String, event: NSAppleEventDescriptor) {
        let left = Int32(window.frame.minX.rounded())
        let top = Int32(window.frame.minY.rounded())
        let right = Int32(window.frame.maxX.rounded())
        let bottom = Int32(window.frame.maxY.rounded())
        let event = makeSubroutineAppleEvent(
            handlerName: "control_quicktime",
            arguments: [
                NSAppleEventDescriptor(string: window.windowTitle),
                NSAppleEventDescriptor(int32: left),
                NSAppleEventDescriptor(int32: top),
                NSAppleEventDescriptor(int32: right),
                NSAppleEventDescriptor(int32: bottom),
            ]
        )
        return (quickTimeAppleScriptSource, event)
    }

    static func makeVLCAppleEvent() -> (source: String, event: NSAppleEventDescriptor) {
        let event = makeSubroutineAppleEvent(handlerName: "control_vlc", arguments: [])
        return (vlcAppleScriptSource, event)
    }

    private static func attemptBrowserAppleScriptJS(
        for window: EdgeRecordableWindow,
        browser: BrowserKind
    ) async -> BrowserJSAttemptResult {
        await Task.detached(priority: .userInitiated) {
            guard automationPermissionStatus(
                for: browser.bundleIdentifier,
                askUserIfNeeded: false
            ) == noErr else {
                return .automationNotGranted
            }

            let payload = makeBrowserAppleEvent(for: window, browser: browser)
            guard let script = NSAppleScript(source: payload.source) else {
                return .failed
            }

            var errorInfo: NSDictionary?
            let resultDescriptor = script.executeAppleEvent(payload.event, error: &errorInfo)

            if let errorInfo {
                let message = (errorInfo[NSAppleScript.errorMessage] as? String ?? "").lowercased()
                let errorNumber = (errorInfo[NSAppleScript.errorNumber] as? NSNumber)?.intValue ?? 0
                if message.contains("javascript")
                    || message.contains("apple events")
                    || message.contains("allow javascript")
                    || message.contains("允许来自")
                    || errorNumber == 12 {
                    return .jsDisabledInBrowser
                }
                return .failed
            }

            guard let rawText = resultDescriptor.stringValue,
                  !rawText.isEmpty,
                  !rawText.hasPrefix("__ERR_") else {
                return .failed
            }

            guard let data = rawText.data(using: .utf8),
                  let parsed = try? JSONDecoder().decode(BrowserJSResponse.self, from: data) else {
                return .failed
            }

            if parsed.ok {
                let duration = parsed.duration.flatMap { $0 > 0 ? $0 : nil }
                return .started(durationSeconds: duration)
            }
            return parsed.reason == "no_video" ? .noVideoFound : .failed
        }.value
    }

    // MARK: Tier 2 — Native Players (QuickTime, VLC, IINA)

    private static func attemptQuickTimeAppleScript(
        for window: EdgeRecordableWindow
    ) async -> EdgePlaybackAutoStartOutcome? {
        await Task.detached(priority: .userInitiated) {
            guard automationPermissionStatus(
                for: "com.apple.QuickTimePlayerX",
                askUserIfNeeded: false
            ) == noErr else {
                return nil
            }
            let payload = makeQuickTimeAppleEvent(for: window)
            guard let script = NSAppleScript(source: payload.source) else { return nil }
            var errorInfo: NSDictionary?
            let descriptor = script.executeAppleEvent(payload.event, error: &errorInfo)
            guard errorInfo == nil,
                  let text = descriptor.stringValue,
                  text.hasPrefix("OK:") else {
                return nil
            }
            let rawDuration = String(text.dropFirst(3)).trimmingCharacters(in: .whitespacesAndNewlines)
            let duration = Int(rawDuration).flatMap { $0 > 0 ? $0 : nil }
            return EdgePlaybackAutoStartOutcome(
                tier: .nativePlayerAppleScript,
                didRestartFromBeginning: true,
                didConfirmPlayback: true,
                knownDurationSeconds: duration,
                notice: "QuickTime 已从头开始播放"
            )
        }.value
    }

    private static func attemptVLCAppleScript() async -> EdgePlaybackAutoStartOutcome? {
        await Task.detached(priority: .userInitiated) {
            guard automationPermissionStatus(
                for: "org.videolan.vlc",
                askUserIfNeeded: false
            ) == noErr else {
                return nil
            }
            let payload = makeVLCAppleEvent()
            guard let script = NSAppleScript(source: payload.source) else { return nil }
            var errorInfo: NSDictionary?
            let descriptor = script.executeAppleEvent(payload.event, error: &errorInfo)
            guard errorInfo == nil,
                  let text = descriptor.stringValue,
                  text.hasPrefix("OK:") else {
                return nil
            }
            let rawDuration = String(text.dropFirst(3)).trimmingCharacters(in: .whitespacesAndNewlines)
            let duration = Int(rawDuration).flatMap { $0 > 0 ? $0 : nil }
            return EdgePlaybackAutoStartOutcome(
                tier: .nativePlayerAppleScript,
                didRestartFromBeginning: true,
                didConfirmPlayback: true,
                knownDurationSeconds: duration,
                notice: "VLC 已从头开始播放"
            )
        }.value
    }

    private static func attemptIINAAX(
        for window: EdgeRecordableWindow
    ) async -> EdgePlaybackAutoStartOutcome? {
        await Task.detached(priority: .userInitiated) {
            let appElement = AXUIElementCreateApplication(window.pid)

            // 1. Rewind media scrub slider in target window if present.
            var didRewind = false
            if let windowElement = findTargetAXWindow(in: appElement, matching: window) {
                let search = findSemanticMediaControls(in: windowElement, maxDepth: 8, maxNodes: 160)
                if let slider = search.slider {
                    didRewind = rewindSliderToMinimum(slider)
                }
            }

            // 2. Inspect Playback/播放 menu item in AXMenuBar to avoid toggle-trap pauses.
            var didConfirmPlayback = false
            if let menuBar = axElementAttribute(kAXMenuBarAttribute, of: appElement) {
                let topMenus = axChildrenAttribute(kAXChildrenAttribute, of: menuBar)
                for menuBarItem in topMenus {
                    let title = (axStringAttribute(kAXTitleAttribute, of: menuBarItem) ?? "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .lowercased()
                    guard title == "playback" || title == "播放" else { continue }
                    let submenus = axChildrenAttribute(kAXChildrenAttribute, of: menuBarItem)
                    for submenu in submenus {
                        let items = axChildrenAttribute(kAXChildrenAttribute, of: submenu)
                        for item in items {
                            let itemTitle = (axStringAttribute(kAXTitleAttribute, of: item) ?? "")
                                .trimmingCharacters(in: .whitespacesAndNewlines)
                                .lowercased()
                            if itemTitle == "pause" || itemTitle == "暂停" {
                                // Already playing — do NOT press!
                                didConfirmPlayback = true
                                break
                            }
                            if itemTitle == "play" || itemTitle == "播放" {
                                if AXUIElementPerformAction(item, kAXPressAction as CFString) == .success {
                                    didConfirmPlayback = true
                                }
                                break
                            }
                        }
                        if didConfirmPlayback { break }
                    }
                    if didConfirmPlayback { break }
                }
            }

            guard didRewind || didConfirmPlayback else { return nil }
            return EdgePlaybackAutoStartOutcome(
                tier: .nativePlayerAX,
                didRestartFromBeginning: didRewind,
                didConfirmPlayback: didConfirmPlayback,
                knownDurationSeconds: nil,
                notice: didRewind ? "IINA 已从头开始播放" : "IINA 已触发播放"
            )
        }.value
    }

    // MARK: Tier 3A — Semantic Accessibility Control

    static func isEditableTextRole(_ role: String?, isEditableWebArea: Bool) -> Bool {
        guard let role else { return false }
        switch role {
        case kAXTextFieldRole,
             kAXTextAreaRole,
             kAXComboBoxRole,
             "AXSearchField":
            return true
        case "AXWebArea":
            return isEditableWebArea
        default:
            return false
        }
    }

    static func isExcludedMediaSlider(
        title: String?,
        description: String?,
        help: String?,
        identifier: String?
    ) -> Bool {
        let combined = [title, description, help, identifier]
            .compactMap { $0?.lowercased() }
            .joined(separator: " ")
        let excludedKeywords = [
            "volume", "音量", "audio", "sound", "mute", "静音",
            "brightness", "亮度", "speed", "倍速", "rate", "zoom", "缩放",
        ]
        return excludedKeywords.contains { combined.contains($0) }
    }

    static func isUnambiguousPlayLabel(title: String?, description: String?) -> Bool {
        let candidates = [title, description]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        guard !candidates.isEmpty else { return false }

        // Never match pause or unrelated playback-adjacent controls.
        let forbidden = [
            "pause", "暂停", "stop", "停止", "mute", "静音",
            "fullscreen", "全屏", "next", "下一", "prev", "上一",
            "playlist", "播放列表", "speed", "倍速", "autoplay", "自动播放",
            "pip", "画中画", "airplay", "投屏",
        ]
        for text in candidates {
            if forbidden.contains(where: { text.contains($0) }) {
                return false
            }
        }

        let exactAllowed: Set<String> = [
            "play", "replay", "play video", "play/replay",
            "播放", "继续播放", "开始播放", "重播", "重新播放",
        ]
        return candidates.contains { exactAllowed.contains($0) }
    }

    private static func attemptGenericSemanticAX(
        for window: EdgeRecordableWindow,
        frameProbe: EdgePreRollFrameProbe
    ) async -> EdgePlaybackAutoStartOutcome? {
        await Task.detached(priority: .userInitiated) {
            let appElement = AXUIElementCreateApplication(window.pid)

            // Guard 1: Abort immediately if focused element is editable text.
            if let focusedElement = axElementAttribute(kAXFocusedUIElementAttribute, of: appElement) {
                let role = axStringAttribute(kAXRoleAttribute, of: focusedElement)
                let editableWebArea = (role == "AXWebArea")
                    && (axBoolAttribute("AXEditable", of: focusedElement) == true
                        || axIsAttributeSettable(kAXValueAttribute, of: focusedElement))
                if isEditableTextRole(role, isEditableWebArea: editableWebArea) {
                    return nil
                }
            }

            // Guard 2: Locate matching window element.
            guard let windowElement = findTargetAXWindow(in: appElement, matching: window) else {
                return nil
            }

            // Bounded BFS (depth <= 8, nodes <= 160) for scrub slider & unambiguous Play button.
            let found = findSemanticMediaControls(in: windowElement, maxDepth: 8, maxNodes: 160)
            var didRewind = false
            var didPressPlay = false

            if let slider = found.slider {
                didRewind = rewindSliderToMinimum(slider)
            }
            if let playButton = found.playButton {
                if AXUIElementPerformAction(playButton, kAXPressAction as CFString) == .success {
                    didPressPlay = true
                }
            }

            guard didRewind || didPressPlay else { return nil }
            return EdgePlaybackAutoStartOutcome(
                tier: .genericSemanticAX,
                didRestartFromBeginning: didRewind,
                didConfirmPlayback: frameProbe.hasConfirmedMotion,
                knownDurationSeconds: nil,
                notice: "已发送辅助功能播放命令，正在验证画面变化"
            )
        }.value
    }

    // MARK: Tier 3C — Passive-Armed Motion Wait

    private static func runPassiveMotionWait(
        frameProbe: EdgePreRollFrameProbe,
        deadline: TimeInterval,
        initialNotice: String,
        onNotice: @escaping @Sendable (String) -> Void
    ) async -> EdgePlaybackAutoStartOutcome {
        if frameProbe.hasConfirmedMotion {
            let notice = "检测到画面变化，但尚未确认从头播放"
            onNotice(notice)
            return EdgePlaybackAutoStartOutcome(
                tier: .passiveMotionWait,
                didRestartFromBeginning: false,
                didConfirmPlayback: true,
                knownDurationSeconds: nil,
                notice: notice
            )
        }

        onNotice(initialNotice)

        while !Task.isCancelled {
            if frameProbe.hasConfirmedMotion {
                let notice = "检测到画面变化，但尚未确认从头播放"
                onNotice(notice)
                return EdgePlaybackAutoStartOutcome(
                    tier: .passiveMotionWait,
                    didRestartFromBeginning: false,
                    didConfirmPlayback: true,
                    knownDurationSeconds: nil,
                    notice: notice
                )
            }

            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            if remaining <= 0 {
                break
            }

            let sleepSeconds = min(0.05, remaining)
            let sleepNs = UInt64(max(0.001, sleepSeconds) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: sleepNs)
        }

        let confirmed = frameProbe.hasConfirmedMotion
        return EdgePlaybackAutoStartOutcome(
            tier: .passiveMotionWait,
            didRestartFromBeginning: false,
            didConfirmPlayback: confirmed,
            knownDurationSeconds: nil,
            notice: confirmed ? "检测到画面变化，但尚未确认从头播放" : initialNotice
        )
    }

    // MARK: AX Inspection Helpers (Off-MainActor Safe)

    private struct SemanticMediaControls {
        var slider: AXUIElement?
        var playButton: AXUIElement?
    }

    private static func findTargetAXWindow(
        in appElement: AXUIElement,
        matching window: EdgeRecordableWindow
    ) -> AXUIElement? {
        let windows = axChildrenAttribute(kAXWindowsAttribute, of: appElement)
        var bestByBounds: (element: AXUIElement, delta: CGFloat)?

        for candidate in windows {
            if let rect = axWindowFrame(of: candidate) {
                let delta = abs(rect.minX - window.frame.minX)
                    + abs(rect.minY - window.frame.minY)
                    + abs(rect.width - window.frame.width)
                    + abs(rect.height - window.frame.height)
                if delta <= 24 {
                    if bestByBounds == nil || delta < bestByBounds!.delta {
                        bestByBounds = (candidate, delta)
                    }
                }
            }
        }
        if let matched = bestByBounds?.element {
            return matched
        }

        let trimmedTitle = window.windowTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedTitle.isEmpty {
            for candidate in windows {
                let candidateTitle = (axStringAttribute(kAXTitleAttribute, of: candidate) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if candidateTitle == trimmedTitle {
                    return candidate
                }
            }
        }

        if windows.count == 1 {
            return windows[0]
        }
        return nil
    }

    private static func findSemanticMediaControls(
        in root: AXUIElement,
        maxDepth: Int,
        maxNodes: Int
    ) -> SemanticMediaControls {
        var queue: [(element: AXUIElement, depth: Int)] = [(root, 0)]
        var head = 0
        var visitedCount = 0

        var bestSlider: (element: AXUIElement, width: CGFloat)?
        var foundPlayButton: AXUIElement?

        while head < queue.count && visitedCount < maxNodes {
            let current = queue[head]
            head += 1
            visitedCount += 1

            let role = axStringAttribute(kAXRoleAttribute, of: current.element)

            if role == kAXSliderRole {
                let title = axStringAttribute(kAXTitleAttribute, of: current.element)
                let desc = axStringAttribute(kAXDescriptionAttribute, of: current.element)
                let help = axStringAttribute(kAXHelpAttribute, of: current.element)
                let ident = axStringAttribute(kAXIdentifierAttribute, of: current.element)
                if !isExcludedMediaSlider(
                    title: title,
                    description: desc,
                    help: help,
                    identifier: ident
                ),
                   axIsAttributeSettable(kAXValueAttribute, of: current.element),
                   let minVal = axDoubleAttribute(kAXMinValueAttribute, of: current.element),
                   let maxVal = axDoubleAttribute(kAXMaxValueAttribute, of: current.element),
                   maxVal > minVal {
                    let frame = axWindowFrame(of: current.element) ?? .zero
                    let width = frame.width
                    if frame.height <= 0 || frame.width >= frame.height {
                        if bestSlider == nil || width > bestSlider!.width {
                            bestSlider = (current.element, width)
                        }
                    }
                }
            } else if role == kAXButtonRole, foundPlayButton == nil {
                let enabled = axBoolAttribute(kAXEnabledAttribute, of: current.element) ?? true
                if enabled {
                    let title = axStringAttribute(kAXTitleAttribute, of: current.element)
                    let desc = axStringAttribute(kAXDescriptionAttribute, of: current.element)
                    if isUnambiguousPlayLabel(title: title, description: desc) {
                        foundPlayButton = current.element
                    }
                }
            }

            if current.depth < maxDepth {
                let children = axChildrenAttribute(kAXChildrenAttribute, of: current.element)
                for child in children {
                    if queue.count >= maxNodes * 2 { break }
                    queue.append((child, current.depth + 1))
                }
            }
        }

        return SemanticMediaControls(
            slider: bestSlider?.element,
            playButton: foundPlayButton
        )
    }

    private static func rewindSliderToMinimum(_ slider: AXUIElement) -> Bool {
        var minValueRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            slider,
            kAXMinValueAttribute as CFString,
            &minValueRef
        ) == .success, let minValueRef else {
            return false
        }
        return AXUIElementSetAttributeValue(
            slider,
            kAXValueAttribute as CFString,
            minValueRef
        ) == .success
    }

    private static func axElementAttribute(
        _ attribute: String,
        of element: AXUIElement
    ) -> AXUIElement? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard status == .success, let cfValue = value, CFGetTypeID(cfValue) == AXUIElementGetTypeID() else {
            return nil
        }
        return (cfValue as! AXUIElement)
    }

    private static func axChildrenAttribute(
        _ attribute: String,
        of element: AXUIElement
    ) -> [AXUIElement] {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard status == .success, let array = value as? [AnyObject] else { return [] }
        return array.compactMap { item in
            CFGetTypeID(item) == AXUIElementGetTypeID() ? (item as! AXUIElement) : nil
        }
    }

    private static func axStringAttribute(
        _ attribute: String,
        of element: AXUIElement
    ) -> String? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard status == .success else { return nil }
        return value as? String
    }

    private static func axBoolAttribute(
        _ attribute: String,
        of element: AXUIElement
    ) -> Bool? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard status == .success else { return nil }
        if let boolVal = value as? Bool { return boolVal }
        if let numVal = value as? NSNumber { return numVal.boolValue }
        return nil
    }

    private static func axDoubleAttribute(
        _ attribute: String,
        of element: AXUIElement
    ) -> Double? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard status == .success else { return nil }
        if let doubleVal = value as? Double { return doubleVal }
        if let numVal = value as? NSNumber { return numVal.doubleValue }
        return nil
    }

    private static func axIsAttributeSettable(
        _ attribute: String,
        of element: AXUIElement
    ) -> Bool {
        var settable = DarwinBoolean(false)
        let status = AXUIElementIsAttributeSettable(element, attribute as CFString, &settable)
        return status == .success && settable.boolValue
    }

    private static func axWindowFrame(of element: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posValue = posRef, CFGetTypeID(posValue) == AXValueGetTypeID(),
              let sizeValue = sizeRef, CFGetTypeID(sizeValue) == AXValueGetTypeID() else {
            return nil
        }
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(posValue as! AXValue, .cgPoint, &origin),
              AXValueGetValue(sizeValue as! AXValue, .cgSize, &size) else {
            return nil
        }
        return CGRect(origin: origin, size: size)
    }
}
