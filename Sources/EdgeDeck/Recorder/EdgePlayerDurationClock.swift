import CoreImage
import CoreVideo
import Foundation
import Vision

/// A single elapsed / total label in the player's control strip.
struct EdgePlayerTime: Equatable, Sendable {
    let elapsed: Int
    let total: Int

    init(elapsed: Int, total: Int) {
        self.elapsed = elapsed
        self.total = total
    }

    init?(_ text: String) {
        let parts = text.replacingOccurrences(of: "：", with: ":")
            .replacingOccurrences(of: "／", with: "/")
            .components(separatedBy: "/")
        guard parts.count == 2, let e = Self.seconds(parts[0]), let t = Self.seconds(parts[1]),
              t > 0, e <= t else { return nil }
        elapsed = e
        total = t
    }

    private static func seconds(_ value: String) -> Int? {
        let fields = value.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: ":", omittingEmptySubsequences: false)
        guard (2...3).contains(fields.count), (1...3).contains(fields[0].count) else { return nil }
        var result = 0
        for (index, field) in fields.enumerated() {
            guard field.utf8.allSatisfy({ (48...57).contains($0) }), let n = Int(field),
                  index == 0 || (field.count == 2 && n < 60) else { return nil }
            result = result * 60 + n
        }
        return result
    }

    static func format(_ seconds: Int) -> String {
        seconds >= 3600
            ? String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
            : String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

public struct EdgePlayerClockTracker: Sendable {
    private var last: EdgePlayerTime?
    private var lastAt = 0.0
    private var changedAt = 0.0
    private var visible = false
    private var reachedEnd = false
    private var armOnFirstReading = false
    public private(set) var deadline: TimeInterval?
    public private(set) var notice = "等待读取播放器进度，暂用原时长上限"

    public init() {}

    public mutating func seedFromSync(
        totalSeconds: Int?,
        at now: TimeInterval,
        armOnFirstReading: Bool = false
    ) {
        reachedEnd = false
        visible = false
        last = nil
        lastAt = now
        changedAt = now
        deadline = nil
        if let total = totalSeconds, total > 0 {
            self.armOnFirstReading = false
            last = EdgePlayerTime(elapsed: 0, total: total)
            deadline = now + Double(total) + 0.75
            notice = "已归零开播 · 将在 " + EdgePlayerTime.format(total) + "（\(total)s）播完后自动保存"
        } else {
            self.armOnFirstReading = armOnFirstReading
            notice = "等待读取播放器进度，暂用原时长上限"
        }
    }

    mutating func observe(_ time: EdgePlayerTime?, at now: TimeInterval) {
        guard !reachedEnd else { return } // A replay must not erase a confirmed ending.
        let wasVisible = visible
        visible = time != nil
        guard let time else { return } // Controls often fade while playback continues.
        defer { last = time; lastAt = now }
        let totalText = EdgePlayerTime.format(time.total)
        // Some players skip the terminal label. Accept a wrap only from the
        // final displayed second to exactly zero, at normal playback cadence.
        if let last, deadline != nil, wasVisible, last.total == time.total,
           last.elapsed == time.total - 1, time.elapsed == 0, time.total >= 2,
           now - lastAt <= 1.25, (0.65...1.7).contains(now - changedAt) {
            finish(at: now)
            return
        }
        guard let last, last.total == time.total, now - lastAt < 3,
              time.elapsed >= last.elapsed else {
            changedAt = now
            if armOnFirstReading, time.elapsed < time.total {
                armOnFirstReading = false
                deadline = now + Double(time.total - time.elapsed) + 0.75
                notice = "视频时长 " + totalText + "，预计按播放剩余时间停录"
            } else {
                armOnFirstReading = false
                deadline = nil
                notice = "视频时长 " + totalText + "，等待播放进度"
            }
            return
        }
        if time.elapsed == last.elapsed {
            if now - changedAt >= 1.8, time.elapsed < time.total {
                deadline = nil
                notice = "播放进度未变化，暂用原时长上限"
            }
            return
        }
        let delta = Double(time.elapsed - last.elapsed)
        changedAt = now
        guard delta <= now - lastAt + 1.1 else { // A seek or an unrelated timestamp.
            deadline = nil
            notice = "播放位置已变化，正在重新读取进度"
            return
        }
        if time.elapsed == time.total {
            finish(at: now)
            return
        }
        // The display rounds to whole seconds. Leave a fraction for the final frame.
        deadline = now + Double(time.total - time.elapsed) + 0.75
        notice = "视频时长 " + totalText + "，预计按播放剩余时间停录"
    }

    private mutating func finish(at now: TimeInterval) {
        reachedEnd = true
        deadline = now
        notice = "播放器已到片尾，正在停止录制"
    }

    mutating func shouldStop(at now: TimeInterval) -> Bool {
        if reachedEnd { return true }
        // ScreenCaptureKit can stop delivering new frames on a paused window.
        if visible, let last, last.elapsed < last.total {
            if now - lastAt >= 2.0 {
                deadline = nil
                notice = "播放器进度未更新，暂用原时长上限"
            }
            // A visible timer can confirm the ending itself, including a pause
            // within the last second of playback.
            return false
        }
        return deadline.map { now >= $0 } ?? false
    }
}

/// Samples at most one retained video buffer. All OCR work is off the writer queue.
final class EdgePlayerClockSampler: @unchecked Sendable {
    // CIImage is immutable and retains the captured pixel buffer. Some macOS
    // SDKs predate its Sendable annotation.
    private struct CapturedFrame: @unchecked Sendable {
        let image: CIImage
    }

    private let lock = NSLock()
    private var nextSample = 0.0
    private var missedReads = 0
    private var busy = false
    private var cancelled = false
    private let worker = DispatchQueue(label: "io.edgedeck.player-clock", qos: .utility)
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let report: @Sendable (EdgePlayerTime?, TimeInterval) -> Void

    init(report: @escaping @Sendable (EdgePlayerTime?, TimeInterval) -> Void) {
        self.report = report
    }

    func cancel() {
        lock.withLock { cancelled = true }
    }

    func sample(_ buffer: CVPixelBuffer) {
        let now = ProcessInfo.processInfo.systemUptime
        let accepted = lock.withLock {
            guard !cancelled, !busy, now >= nextSample else { return false }
            busy = true
            nextSample = now + (missedReads >= 3 ? 1.5 : 0.48)
            return true
        }
        guard accepted else { return }
        let frame = CapturedFrame(image: CIImage(cvPixelBuffer: buffer))
        worker.async { [weak self] in
            guard let self else { return }
            autoreleasepool {
                let reading = Self.read(frame.image, context: self.context)
                let active = self.lock.withLock {
                    self.busy = false
                    self.missedReads = reading == nil ? min(3, self.missedReads + 1) : 0
                    return !self.cancelled
                }
                if active { self.report(reading, now) }
            }
        }
    }

    struct LocatedClock: Sendable { let time: EdgePlayerTime; let normalizedRect: CGRect }

    static func read(_ image: CIImage, context: CIContext) -> EdgePlayerTime? {
        locate(image, context: context)?.time
    }

    static func locate(_ image: CIImage, context: CIContext) -> LocatedClock? {
        let bounds = image.extent
        guard bounds.width > 0, bounds.height > 0 else { return nil }
        let controls = image.cropped(to: CGRect(x: bounds.minX, y: bounds.minY,
                                                width: bounds.width, height: bounds.height * 0.38))
        let scale = min(2.5, 1840 / bounds.width)
        let enlarged = controls.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let pixels = context.createCGImage(enlarged, from: enlarged.extent) else { return nil }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["en-US"]
        request.usesLanguageCorrection = false
        do { try VNImageRequestHandler(cgImage: pixels).perform([request]) }
        catch { return nil }
        let readings = (request.results ?? []).compactMap { result -> LocatedClock? in
            guard let text = result.topCandidates(1).first, text.confidence >= 0.7 else { return nil }
            guard let time = EdgePlayerTime(text.string) else { return nil }
            let r = result.boundingBox
            return LocatedClock(time: time, normalizedRect: CGRect(x: r.minX, y: 1-r.maxY*0.38, width: r.width, height: r.height*0.38))
        }
        // Multiple clocks in the selected window are ambiguous.
        return readings.count == 1 ? readings[0] : nil
    }
}
