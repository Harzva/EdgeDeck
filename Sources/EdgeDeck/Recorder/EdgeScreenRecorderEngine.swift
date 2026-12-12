import AppKit
import Accelerate
import AVFoundation
import Combine
import CoreGraphics
import CoreMedia
import CoreVideo
import EdgeDeckCore
import Foundation
@preconcurrency import ScreenCaptureKit

// MARK: - Recordable Window & Target Models

public struct EdgeRecordableWindow: Identifiable, Equatable, Sendable {
    public var id: CGWindowID { windowID }
    public let windowID: CGWindowID
    public let pid: pid_t
    public let appName: String
    public let bundleIdentifier: String?
    public let windowTitle: String
    public let frame: CGRect
    public let appPath: String?
    public let isOnScreen: Bool
    /// Front-to-back macOS window Z-order rank (0 = frontmost, `Int.max` = unknown/off-screen).
    public let zIndex: Int

    public init(
        windowID: CGWindowID,
        pid: pid_t,
        appName: String,
        bundleIdentifier: String? = nil,
        windowTitle: String,
        frame: CGRect,
        appPath: String? = nil,
        isOnScreen: Bool = true,
        zIndex: Int = Int.max
    ) {
        self.windowID = windowID
        self.pid = pid
        self.appName = appName
        self.bundleIdentifier = bundleIdentifier
        self.windowTitle = windowTitle
        self.frame = frame
        self.appPath = appPath
        self.isOnScreen = isOnScreen
        self.zIndex = zIndex
    }

    public var displayTitle: String {
        let trimmed = windowTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? appName : trimmed
    }

    public var formattedDimensions: String {
        "\(Int(frame.width.rounded()))×\(Int(frame.height.rounded()))"
    }
}

public enum EdgeRecordingTarget: Equatable, Sendable {
    case window(EdgeRecordableWindow)
    case application(pid: pid_t, appName: String, appPath: String?)
    case display(displayID: CGDirectDisplayID, name: String, cropRect: CGRect?)

    public var displayName: String {
        switch self {
        case let .window(win):
            let title = win.windowTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            return title.isEmpty ? win.appName : "\(win.appName) · \(title)"
        case let .application(_, appName, _):
            return "\(appName)（全应用）"
        case let .display(_, name, _):
            return name
        }
    }

    public var appName: String? {
        switch self {
        case let .window(win): return win.appName
        case let .application(_, appName, _): return appName
        case .display: return "Screen"
        }
    }

    public var windowTitle: String? {
        switch self {
        case let .window(win): return win.windowTitle
        case .application: return nil
        case let .display(_, name, _): return name
        }
    }
}

public enum EdgeRecordingState: Equatable, Sendable {
    case idle
    case picking
    case arming(targetName: String, notice: String)
    case recording(targetName: String, startedAt: Date, maxDurationSeconds: Int)
    case finishing
    case exportingGIF

    public var isActiveSession: Bool {
        switch self {
        case .arming, .recording:
            return true
        case .idle, .picking, .finishing, .exportingGIF:
            return false
        }
    }
}

public enum EdgeAgentRecordingCompletion: Equatable, Sendable {
    case saved(EdgeRecordingItem)
    case failed(String)
    case cancelled
}

public struct EdgeAgentRecordingOptions: Sendable {
    public static let durationRange = 1...3600

    public let recordingId: UUID
    public let durationSeconds: Int
    public let cropRect: CGRect?
    public let capturesSystemAudio: Bool
    public let onFinish: @MainActor @Sendable (EdgeAgentRecordingCompletion) -> Void

    public init(
        recordingId: UUID,
        durationSeconds: Int,
        cropRect: CGRect? = nil,
        capturesSystemAudio: Bool = false,
        onFinish: @escaping @MainActor @Sendable (EdgeAgentRecordingCompletion) -> Void
    ) {
        self.recordingId = recordingId
        self.durationSeconds = durationSeconds
        self.cropRect = cropRect
        self.capturesSystemAudio = capturesSystemAudio
        self.onFinish = onFinish
    }
}

/// ScreenCaptureKit's single-window stream stays isolated to the selected window.
/// The frame's content rectangle locates the window in the captured pixel buffer.
struct EdgeAgentWindowCrop: Sendable {
    let rect: CGRect
    let windowSize: CGSize

    init?(rect: CGRect, windowSize: CGSize) {
        guard rect.origin.x.isFinite, rect.origin.y.isFinite,
              rect.size.width.isFinite, rect.size.height.isFinite,
              windowSize.width.isFinite, windowSize.height.isFinite,
              rect.origin.x >= 0, rect.origin.y >= 0,
              rect.size.width >= 16, rect.size.height >= 16,
              rect.maxX <= windowSize.width, rect.maxY <= windowSize.height else { return nil }
        self.rect = rect
        self.windowSize = windowSize
    }

    func pixelRect(contentRect: CGRect, contentScale: CGFloat, displayScale: CGFloat, bufferSize: CGSize) -> CGRect? {
        guard contentScale.isFinite, contentScale > 0, (1...4).contains(displayScale),
              contentRect.origin.x.isFinite, contentRect.origin.y.isFinite,
              contentRect.width.isFinite, contentRect.height.isFinite,
              abs(contentRect.width - windowSize.width * contentScale) * displayScale <= 2,
              abs(contentRect.height - windowSize.height * contentScale) * displayScale <= 2 else {
            return nil
        }

        let pointToPixel = contentScale * displayScale
        let contentMinX = contentRect.minX * displayScale
        let contentMinY = contentRect.minY * displayScale
        // Inward rounding keeps every copied pixel inside the requested region.
        let minX = ceil(contentMinX + rect.minX * pointToPixel)
        let minY = ceil(contentMinY + rect.minY * pointToPixel)
        let maxX = floor(min(contentRect.maxX * displayScale, contentMinX + rect.maxX * pointToPixel))
        let maxY = floor(min(contentRect.maxY * displayScale, contentMinY + rect.maxY * pointToPixel))
        guard minX >= 0, minY >= 0, maxX <= bufferSize.width, maxY <= bufferSize.height,
              maxX - minX >= 2, maxY - minY >= 2 else { return nil }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}

// MARK: - Dedicated Serial AssetWriter Pipeline

private struct EdgeSendableBox<Value>: @unchecked Sendable {
    let value: Value
}

/// Resolve a finite session length once at startup. A manual cap can shorten
/// the video, never extend beyond a positively identified source duration.
/// With ordinary capture, zero remains unlimited; with autoplay, it means use
/// the detected source duration and must not silently become an infinite run.
struct EdgeRecordingDurationPlan: Sendable {
    static func resolve(configured: Int, source: Int?, automaticPlayback: Bool) -> Int? {
        let cap = min(3600, max(0, configured))
        guard automaticPlayback else { return cap }
        let sourceLength = source.flatMap { $0 > 0 ? $0 : nil }
        if cap > 0 { return min(cap, sourceLength ?? cap) }
        guard let sourceLength, (1...3600).contains(sourceLength) else { return nil }
        return sourceLength
    }
}

/// A session uses the duration selected at start and one monotonic time base.
struct EdgeRecordingDeadline: Equatable, Sendable {
    let startUptime: TimeInterval
    let seconds: Int
    var endUptime: TimeInterval? { seconds > 0 ? startUptime + Double(seconds) : nil }
    func elapsed(at now: TimeInterval) -> Int { min(seconds > 0 ? seconds : Int.max, Int(max(0, now - startUptime))) }
    func shouldStop(at now: TimeInterval) -> Bool { endUptime.map { now >= $0 } ?? false }
    func nextWake(at now: TimeInterval) -> TimeInterval { min(0.25, max(0, (endUptime ?? now + 0.25) - now)) }
}

final class EdgeSCAssetWriterPipeline: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private enum WriteGateState {
        case open
        case armed
    }

    private let queue = DispatchQueue(label: "io.edgedeck.recorder.assetwriter")
    private let stateLock = NSLock()
    private let destination: EdgeRecordingDestination
    private let capturesAudio: Bool
    private let videoWidth: Int
    private let videoHeight: Int
    private let windowCrop: EdgeAgentWindowCrop?
    private var manualDurationLimit: Int

    private var assetWriter: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var cropOutput: AVAssetWriterInputPixelBufferAdaptor?
    private var audioInput: AVAssetWriterInput?
    private var sessionStarted = false
    private var _hasStartedSession = false
    private var firstPTS: CMTime?
    private var lastPTS: CMTime?
    private var finishedWriting = false
    private var writeError: Error?
    private var droppedFrameCount = 0
    private var writeGate: WriteGateState = .open
    private var latestGatedSample: CMSampleBuffer?
    private var preRollObserver: (@Sendable (CVPixelBuffer, CMTime) -> Void)?
    private var _startedAtUptime: TimeInterval?

    var onUnexpectedStop: (@Sendable (Error?) -> Void)?

    var hasStartedSession: Bool {
        stateLock.withLock { _hasStartedSession }
    }

    var startedAtUptime: TimeInterval? { stateLock.withLock { _startedAtUptime } }

    init(outputURL: URL, width: Int, height: Int, capturesAudio: Bool, windowCrop: EdgeAgentWindowCrop?, manualDurationLimit: Int = 0, paths: EdgeAppPaths = .shared) throws {
        let bitsPerSecond = max(4_000_000, width * height * 4)
        let estimatedSeconds = Int64(manualDurationLimit > 0 ? manualDurationLimit : 10)
        let estimatedBytes = (Int64(bitsPerSecond) + (capturesAudio ? 128_000 : 0)) / 8 * estimatedSeconds
        destination = try EdgeRecordingDestination(output: outputURL, paths: paths, requiredBytes: estimatedBytes)
        self.videoWidth = width
        self.videoHeight = height
        self.capturesAudio = capturesAudio
        self.windowCrop = windowCrop
        self.manualDurationLimit = max(0, manualDurationLimit)

        let writer = try AVAssetWriter(outputURL: destination.temporary, fileType: .mp4)
        writer.directoryForTemporaryFiles = destination.temporary.deletingLastPathComponent()
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitsPerSecond,
                AVVideoExpectedSourceFrameRateKey: 30,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            ],
        ]
        let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        vInput.expectsMediaDataInRealTime = true
        guard writer.canAdd(vInput) else {
            throw NSError(
                domain: "EdgeDeckRecorder",
                code: 101,
                userInfo: [NSLocalizedDescriptionKey: "无法初始化 H.264 视频编码器"]
            )
        }
        self.videoInput = vInput
        if windowCrop != nil {
            cropOutput = AVAssetWriterInputPixelBufferAdaptor(
                assetWriterInput: vInput,
                sourcePixelBufferAttributes: [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                    kCVPixelBufferWidthKey as String: width,
                    kCVPixelBufferHeightKey as String: height,
                ]
            )
        }
        writer.add(vInput)

        if capturesAudio {
            let audioSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: 128_000,
            ]
            let aInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            aInput.expectsMediaDataInRealTime = true
            guard writer.canAdd(aInput) else {
                throw NSError(domain: "EdgeDeckRecorder", code: 106, userInfo: [NSLocalizedDescriptionKey: "无法初始化音频编码器"])
            }
            writer.add(aInput)
            self.audioInput = aInput
        }

        self.assetWriter = writer
        super.init()
    }

    func stream(
        _ stream: SCStream,
        didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
        of outputType: SCStreamOutputType
    ) {
        guard CMSampleBufferIsValid(sampleBuffer),
              CMSampleBufferDataIsReady(sampleBuffer) else {
            return
        }

        switch outputType {
        case .screen:
            guard let attachments = CMSampleBufferGetSampleAttachmentsArray(
                sampleBuffer,
                createIfNecessary: false
            ) as? [[SCStreamFrameInfo: Any]],
                  let statusRaw = attachments.first?[.status] as? Int,
                  statusRaw == SCFrameStatus.complete.rawValue,
                  CMSampleBufferGetImageBuffer(sampleBuffer) != nil else {
                return
            }

            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            guard pts.isValid, pts.seconds.isFinite else { return }

            let boxedSample = EdgeSendableBox(value: sampleBuffer)
            queue.async { [weak self] in
                self?.appendVideoSample(boxedSample.value, pts: pts)
            }

        case .audio:
            guard capturesAudio,
                  CMSampleBufferGetNumSamples(sampleBuffer) > 0,
                  CMSampleBufferGetDataBuffer(sampleBuffer) != nil else {
                return
            }
            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            guard pts.isValid, pts.seconds.isFinite else { return }

            let boxedSample = EdgeSendableBox(value: sampleBuffer)
            queue.async { [weak self] in
                self?.appendAudioSample(boxedSample.value, pts: pts)
            }

        default:
            break
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        onUnexpectedStop?(error)
    }

    func armGate(onFrame: @escaping @Sendable (CVPixelBuffer, CMTime) -> Void) {
        queue.sync {
            guard !finishedWriting, !sessionStarted else { return }
            writeGate = .armed
            preRollObserver = onFrame
            latestGatedSample = nil
        }
    }

    /// Commit one valid frame before issuing Play. Bound retained pre-roll to one frame.
    @discardableResult
    func openGate() -> Bool {
        queue.sync {
            guard !finishedWriting, writeError == nil else { return false }
            if sessionStarted { return lastPTS != nil }
            guard let cached = latestGatedSample else { return false }
            writeGate = .open
            latestGatedSample = nil
            let originalPTS = CMSampleBufferGetPresentationTimeStamp(cached)
            let nowPTS = CMClockGetTime(CMClockGetHostTimeClock())
            let age = CMTimeGetSeconds(CMTimeSubtract(nowPTS, originalPTS))
            if age.isFinite, age > 0.08, let retimed = Self.retimeSampleBuffer(cached, to: nowPTS) {
                appendVideoSample(retimed, pts: nowPTS)
            } else {
                appendVideoSample(cached, pts: originalPTS)
            }
            return lastPTS != nil && writeError == nil
        }
    }

    /// All duration reads/writes are serialized with sample append and finish.
    /// A positively resolved length may shorten, but never increase, an existing cap.
    func setDurationLimit(_ seconds: Int) -> Bool {
        queue.sync {
            guard !finishedWriting, (1...3600).contains(seconds) else { return false }
            manualDurationLimit = manualDurationLimit > 0 ? min(manualDurationLimit, seconds) : seconds
            return true
        }
    }

    func stopObservingPreRoll() { queue.sync { preRollObserver = nil } }

    private static func retimeSampleBuffer(_ sampleBuffer: CMSampleBuffer, to newPTS: CMTime) -> CMSampleBuffer? {
        var timing = CMSampleTimingInfo(
            duration: CMSampleBufferGetDuration(sampleBuffer),
            presentationTimeStamp: newPTS,
            decodeTimeStamp: .invalid
        )
        var copy: CMSampleBuffer?
        let status = CMSampleBufferCreateCopyWithNewTiming(
            allocator: kCFAllocatorDefault,
            sampleBuffer: sampleBuffer,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleBufferOut: &copy
        )
        guard status == noErr else { return nil }
        return copy
    }

    private func appendVideoSample(_ sampleBuffer: CMSampleBuffer, pts: CMTime) {
        guard !finishedWriting, writeError == nil,
              let writer = assetWriter,
              let videoInput else {
            return
        }

        if let observer = preRollObserver, let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) { observer(pixelBuffer, pts) }
        if case .armed = writeGate {
            latestGatedSample = sampleBuffer
            return
        }
        if let firstPTS, manualDurationLimit > 0,
           CMTimeCompare(pts, CMTimeAdd(firstPTS, CMTime(value: Int64(manualDurationLimit), timescale: 1))) >= 0 { return }

        if !sessionStarted {
            do {
                try destination.validate()
            } catch {
                writeError = error
                onUnexpectedStop?(error)
                return
            }
            guard writer.startWriting() else {
                writeError = writer.error ?? NSError(
                    domain: "EdgeDeckRecorder",
                    code: 102,
                    userInfo: [NSLocalizedDescriptionKey: "无法启动 MP4 写入器"]
                )
                onUnexpectedStop?(writeError)
                return
            }
            writer.startSession(atSourceTime: pts)
            sessionStarted = true
            latestGatedSample = nil
            firstPTS = pts
        }

        if let lastPTS, CMTimeCompare(pts, lastPTS) <= 0 {
            return
        }

        if videoInput.isReadyForMoreMediaData {
            let didAppend: Bool
            if let windowCrop, let cropOutput {
                guard let cropped = makeCroppedBuffer(sampleBuffer, crop: windowCrop, output: cropOutput) else {
                    let error = NSError(
                        domain: "EdgeDeckRecorder", code: 105,
                        userInfo: [NSLocalizedDescriptionKey: "无法校验当前窗口的录制区域，录制已停止"]
                    )
                    writeError = error
                    onUnexpectedStop?(error)
                    return
                }
                didAppend = cropOutput.append(cropped, withPresentationTime: pts)
            } else {
                didAppend = videoInput.append(sampleBuffer)
            }
            if didAppend {
                lastPTS = pts
                stateLock.withLock {
                    if !_hasStartedSession {
                        _hasStartedSession = true
                        let age = CMTimeGetSeconds(CMTimeSubtract(CMClockGetTime(CMClockGetHostTimeClock()), pts))
                        _startedAtUptime = ProcessInfo.processInfo.systemUptime - (age.isFinite ? max(0, age) : 0)
                    }
                }
            } else if let err = writer.error {
                writeError = err
                onUnexpectedStop?(err)
            }
        } else if let err = writer.error {
            writeError = err
            onUnexpectedStop?(err)
        } else {
            droppedFrameCount += 1
        }
    }

    private func makeCroppedBuffer(
        _ sampleBuffer: CMSampleBuffer,
        crop: EdgeAgentWindowCrop,
        output: AVAssetWriterInputPixelBufferAdaptor
    ) -> CVPixelBuffer? {
        guard let source = CMSampleBufferGetImageBuffer(sampleBuffer),
              CVPixelBufferGetPixelFormatType(source) == kCVPixelFormatType_32BGRA,
              let attachments = (CMSampleBufferGetSampleAttachmentsArray(
                sampleBuffer, createIfNecessary: false
              ) as? [[SCStreamFrameInfo: Any]])?.first,
              let rectDictionary = attachments[.contentRect] as? [String: Any],
              let contentRect = CGRect(dictionaryRepresentation: rectDictionary as CFDictionary),
              let contentScale = attachments[.contentScale] as? CGFloat,
              let displayScale = attachments[.scaleFactor] as? CGFloat,
              let pixelRect = crop.pixelRect(
                contentRect: contentRect, contentScale: contentScale, displayScale: displayScale,
                bufferSize: CGSize(width: CVPixelBufferGetWidth(source), height: CVPixelBufferGetHeight(source))
              ),
              let pool = output.pixelBufferPool else { return nil }

        var pixelBuffer: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pixelBuffer) == kCVReturnSuccess,
              let destination = pixelBuffer,
              CVPixelBufferLockBaseAddress(source, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(source, .readOnly) }
        guard CVPixelBufferLockBaseAddress(destination, []) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(destination, []) }
        guard let sourceBase = CVPixelBufferGetBaseAddress(source),
              let destinationBase = CVPixelBufferGetBaseAddress(destination) else { return nil }

        let sourceRowBytes = CVPixelBufferGetBytesPerRow(source)
        var sourceImage = vImage_Buffer(
            data: sourceBase.advanced(by: Int(pixelRect.minY) * sourceRowBytes + Int(pixelRect.minX) * 4),
            height: vImagePixelCount(pixelRect.height),
            width: vImagePixelCount(pixelRect.width),
            rowBytes: sourceRowBytes
        )
        var destinationImage = vImage_Buffer(
            data: destinationBase,
            height: vImagePixelCount(CVPixelBufferGetHeight(destination)),
            width: vImagePixelCount(CVPixelBufferGetWidth(destination)),
            rowBytes: CVPixelBufferGetBytesPerRow(destination)
        )
        let scaled = vImageScale_ARGB8888(&sourceImage, &destinationImage, nil, vImage_Flags(kvImageNoFlags))
        return scaled == kvImageNoError ? destination : nil
    }

    private func appendAudioSample(_ sampleBuffer: CMSampleBuffer, pts: CMTime) {
        guard !finishedWriting,
              writeError == nil,
              sessionStarted,
              let firstPTS,
              CMTimeCompare(pts, firstPTS) >= 0,
              let audioInput,
              audioInput.isReadyForMoreMediaData else {
            return
        }
        if manualDurationLimit > 0,
           CMTimeCompare(pts, CMTimeAdd(firstPTS, CMTime(value: Int64(manualDurationLimit), timescale: 1))) >= 0 { return }
        if !audioInput.append(sampleBuffer) {
            let error = assetWriter?.error ?? NSError(domain: "EdgeDeckRecorder", code: 107, userInfo: [NSLocalizedDescriptionKey: "音频写入失败"])
            writeError = error
            onUnexpectedStop?(error)
        }
    }

    func validateStorage() throws {
        try destination.validate()
    }

    func finish() async throws -> (durationSeconds: Double, width: Int, height: Int) {
        do {
            let result = try await finishWriting()
            try destination.publish()
            return result
        } catch {
            destination.discard()
            try destination.validate()
            throw error
        }
    }

    private func finishWriting() async throws -> (durationSeconds: Double, width: Int, height: Int) {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                finishedWriting = true
                writeGate = .open
                latestGatedSample = nil
                preRollObserver = nil
                if let err = writeError {
                    if assetWriter?.status == .writing {
                        assetWriter?.cancelWriting()
                    }
                    assetWriter = nil
                    continuation.resume(throwing: err)
                    return
                }
                guard sessionStarted, let writer = assetWriter else {
                    if assetWriter?.status == .writing {
                        assetWriter?.cancelWriting()
                    }
                    assetWriter = nil
                    continuation.resume(
                        throwing: NSError(
                            domain: "EdgeDeckRecorder",
                            code: 103,
                            userInfo: [NSLocalizedDescriptionKey: "未捕获到有效画面，请确认目标窗口可见后重试"]
                        )
                    )
                    return
                }
                if let firstPTS, manualDurationLimit > 0 {
                    let limit = CMTimeAdd(firstPTS, CMTime(value: Int64(manualDurationLimit), timescale: 1))
                    let end = CMTimeMinimum(limit, CMClockGetTime(CMClockGetHostTimeClock()))
                    if CMTimeCompare(end, firstPTS) > 0 { writer.endSession(atSourceTime: end) }
                }
                videoInput?.markAsFinished()
                audioInput?.markAsFinished()

                let computedDuration: Double
                if let firstPTS, let lastPTS {
                    computedDuration = max(0.2, CMTimeGetSeconds(CMTimeSubtract(lastPTS, firstPTS)))
                } else {
                    computedDuration = 0.2
                }
                let w = videoWidth
                let h = videoHeight

                writer.finishWriting { [weak self] in
                    guard let currentWriter = self?.assetWriter else {
                        continuation.resume(
                            throwing: NSError(
                                domain: "EdgeDeckRecorder",
                                code: 104,
                                userInfo: [NSLocalizedDescriptionKey: "MP4 封装未完成"]
                            )
                        )
                        return
                    }
                    if currentWriter.status == .completed {
                        continuation.resume(returning: (computedDuration, w, h))
                    } else {
                        continuation.resume(
                            throwing: currentWriter.error ?? NSError(
                                domain: "EdgeDeckRecorder",
                                code: 104,
                                userInfo: [NSLocalizedDescriptionKey: "MP4 封装未完成"]
                            )
                        )
                    }
                }
            }
        }
    }

    func cancel() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async { [self] in
                finishedWriting = true
                writeGate = .open
                latestGatedSample = nil
                preRollObserver = nil
                if assetWriter?.status == .writing {
                    assetWriter?.cancelWriting()
                }
                assetWriter = nil
                destination.discard()
                continuation.resume()
            }
        }
    }
}

/// One failed *interactive* start. Never retry a stale screen region: the
/// contents under a crop may have changed while the user read the notice.
@MainActor
struct EdgeRecordingStartFailure {
    struct DirectWindow {
        let window: EdgeRecordableWindow
        let duration: Int
        let preferences: EdgeDeckPreferences
        let store: EdgeScreenRecordingStore
    }

    let id = UUID()
    let message: String
    let retry: DirectWindow?

    init(_ reason: String, retry: DirectWindow? = nil) {
        self.retry = retry
        guard let retry else {
            message = reason
            return
        }
        let stop = retry.duration > 0
            ? "最多录制 \(EdgePlayerTime.format(retry.duration))"
            : "需手动停止"
        message = reason + "。直接录制将从当前画面开始，" + stop + "。"
    }

    static func playbackReason(_ outcome: EdgePlaybackAutoStartOutcome) -> String {
        if outcome.isConfirmedRestart { return "播放器已启动，但未收到可写入的首帧" }
        guard let notice = outcome.notice, !notice.isEmpty,
              notice != EdgePlaybackAutoStarter.passiveWaitNotice,
              outcome.tier != .genericSemanticAX else { return "未能确认视频从头播放" }
        return notice
    }
}

// MARK: - Main Screen Recorder Engine

@MainActor
public final class EdgeScreenRecorderEngine: ObservableObject {
    public static let shared = EdgeScreenRecorderEngine()
    public static let didFinishRecordingRevealNotification = Notification.Name("EdgeDeck.didFinishRecordingReveal")
    static let didRequestRecorderRevealNotification = Notification.Name("EdgeDeck.didRequestRecorderReveal")

    @Published public private(set) var state: EdgeRecordingState = .idle
    @Published public private(set) var elapsedSeconds: Int = 0
    @Published public private(set) var availableWindows: [EdgeRecordableWindow] = []
    private(set) var windowPreviews = EdgeWindowPreviewSource(windows: [:])
    /// Front-to-back Z-ordered window list for interactive hover hit-testing (index 0 = frontmost).
    @Published public private(set) var pickerWindows: [EdgeRecordableWindow] = []
    @Published public private(set) var isRefreshingWindows: Bool = false
    @Published public var lastError: String?
    @Published public var lastNotice: String?
    @Published public private(set) var playbackSyncNotice: String?

    var revealRecorderOnShelfAppearance = false
    var revealVideosOnShelfAppearance = false
    public var onRecordingFinished: (@MainActor (EdgeRecordingItem) -> Void)?

    private var activeStream: SCStream?
    private var activePipeline: EdgeSCAssetWriterPipeline?
    private var activeOutputURL: URL?
    private var activeTarget: EdgeRecordingTarget?
    private var activePreferences: EdgeDeckPreferences?
    private var activeStore: EdgeScreenRecordingStore?
    private var activeAgentOptions: EdgeAgentRecordingOptions?
    private var activeStartTime: Date?
    private var timerTask: Task<Void, Never>?
    private var activePrepareTask: Task<Void, Never>?
    private var activeStopTask: Task<Void, Never>?
    private var isStartingRecording = false
    private var startupCaptureError: Error?
    private(set) var startFailure: EdgeRecordingStartFailure?

    public init() {}

    /// Silent permission check — zero cold-start TCC dialogs.
    public nonisolated static func hasScreenRecordingPermission() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    /// Presents the same repeatable authorization guide used in the permission center.
    public static func requestPermissionAndOpenSettings() {
        EdgePermissionManager.shared.authorizeScreenRecording()
    }

    public func clearError() {
        lastError = nil
        if startFailure != nil {
            startFailure = nil
            // The HUD observes the recorder state, including dismissal of an idle notice.
            if state == .idle { state = .idle }
        }
    }

    func dismissStartFailure(_ id: UUID) {
        guard startFailure?.id == id else { return }
        clearError()
    }

    @discardableResult
    func recordDirectly(after id: UUID) async -> Bool {
        if let activeStopTask { await activeStopTask.value }
        guard state == .idle, !isStartingRecording, startFailure?.id == id,
              let retry = startFailure?.retry else { return false }
        return await startRecording(
            target: .window(retry.window), preferences: retry.preferences, store: retry.store,
            agentOptions: nil, directWindowDuration: retry.duration
        )
    }

    public func setPicking(_ picking: Bool) {
        if picking {
            if case .idle = state, !isStartingRecording {
                startFailure = nil
                state = .picking
            }
        } else {
            if case .picking = state {
                state = .idle
            }
        }
    }

    /// Unified quick-picker toggle shared across Hotkey, MenuBar, Left Dock Pill menu, and Shelf header.
    public func toggleInteractiveWindowRecording(
        preferences: EdgeDeckPreferences = .shared,
        store: EdgeScreenRecordingStore = .shared,
        onPermissionMissing: (@MainActor () -> Void)? = nil,
        onStatusNotice: (@MainActor (String) -> Void)? = nil
    ) {
        guard !isStartingRecording, activeStopTask == nil else { return }
        if state.isActiveSession {
            let cancelOnly: Bool
            if case .arming = state { cancelOnly = true } else { cancelOnly = false }
            Task { @MainActor in
                await stopRecording(cancelled: cancelOnly)
            }
            return
        }
        if EdgeWindowPickerOverlayController.shared.isPresenting {
            EdgeWindowPickerOverlayController.shared.dismiss(notifyCancel: true)
            return
        }
        guard Self.hasScreenRecordingPermission() else {
            onPermissionMissing?()
            Self.requestPermissionAndOpenSettings()
            onStatusNotice?("请在「系统设置 → 录屏与系统录音」允许 EdgeDeck 后重试")
            return
        }

        setPicking(true)
        Task { @MainActor in
            _ = await refreshRecordableWindows()
            guard !NSScreen.screens.isEmpty else {
                setPicking(false)
                onStatusNotice?("未检测到可用显示器")
                return
            }
            EdgeWindowPickerOverlayController.shared.present(
                windows: self.pickerWindows,
                offersDirectRecording: preferences.defaults.bool(forKey: EdgePlaybackAutoStarter.userDefaultsKey),
                onPick: { target, direct in
                    self.startPickedTarget(target, direct: direct, preferences: preferences, store: store)
                },
                onCancel: {
                    self.setPicking(false)
                }
            )
        }
    }

    /// Finds the frontmost WeChat / 微信 / WeChat Channels window (if visible) and opens the
    /// unified picker overlay pre-focused on it so the user can click to record the window or
    /// drag a custom box around the Channels video player.
    public func startWeChatWindowOrRegionRecording(
        preferences: EdgeDeckPreferences = .shared,
        store: EdgeScreenRecordingStore = .shared,
        onStatusNotice: (@MainActor (String) -> Void)? = nil
    ) {
        guard !isStartingRecording, activeStopTask == nil else { return }
        if state.isActiveSession {
            let cancelOnly: Bool
            if case .arming = state { cancelOnly = true } else { cancelOnly = false }
            Task { @MainActor in
                await stopRecording(cancelled: cancelOnly)
            }
            return
        }
        if EdgeWindowPickerOverlayController.shared.isPresenting {
            EdgeWindowPickerOverlayController.shared.dismiss(notifyCancel: false)
        }
        guard Self.hasScreenRecordingPermission() else {
            Self.requestPermissionAndOpenSettings()
            onStatusNotice?("请在「系统设置 → 录屏与系统录音」允许 EdgeDeck 后重试")
            return
        }

        setPicking(true)
        Task { @MainActor in
            _ = await refreshRecordableWindows()
            guard !NSScreen.screens.isEmpty else {
                setPicking(false)
                onStatusNotice?("未检测到可用显示器")
                return
            }
            let weChatWindow = self.pickerWindows.first(where: Self.isWeChatWindow)
            if let weChatWindow {
                onStatusNotice?("已定位微信窗口「\(weChatWindow.displayTitle)」，单击录制或拖拽框选视频号区域")
            } else {
                onStatusNotice?("未检测到可见微信窗口，可直接点选窗口或拖拽框选录屏区域")
            }
            EdgeWindowPickerOverlayController.shared.present(
                windows: self.pickerWindows,
                initialHighlightedWindow: weChatWindow,
                offersDirectRecording: preferences.defaults.bool(forKey: EdgePlaybackAutoStarter.userDefaultsKey),
                onPick: { target, direct in
                    self.startPickedTarget(target, direct: direct, preferences: preferences, store: store)
                },
                onCancel: {
                    self.setPicking(false)
                }
            )
        }
    }

    /// Queries recordable macOS windows ONLY when explicitly invoked by user/hotkey.
    public func refreshRecordableWindows() async -> [EdgeRecordableWindow] {
        guard !isRefreshingWindows else { return availableWindows }
        guard Self.hasScreenRecordingPermission() else {
            windowPreviews = EdgeWindowPreviewSource(windows: [:])
            availableWindows = []
            pickerWindows = []
            return []
        }
        isRefreshingWindows = true
        defer { isRefreshingWindows = false }

        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            let zOrderMap = Self.currentWindowZOrderMap()
            let displayFrames: [CGRect] = {
                let scFrames = content.displays.map(\.frame).filter { $0.width > 0 && $0.height > 0 }
                if !scFrames.isEmpty { return scFrames }
                return NSScreen.screens.map { CGDisplayBounds(EdgeWindowPickerOverlayController.displayID(for: $0)) }
            }()

            let ownPID = ProcessInfo.processInfo.processIdentifier
            let ignoredNames: Set<String> = [
                "Dock", "Window Server", "WindowManager", "Control Center", "ControlCenter",
                "Notification Center", "NotificationCenter", "SystemUIServer", "Spotlight",
            ]
            let runningAppsByPID: [pid_t: NSRunningApplication] = Dictionary(
                uniqueKeysWithValues: NSWorkspace.shared.runningApplications.map { ($0.processIdentifier, $0) }
            )

            var results: [EdgeRecordableWindow] = []
            var previewWindows: [CGWindowID: SCWindow] = [:]
            for scWindow in content.windows {
                guard let app = scWindow.owningApplication else { continue }
                let pid = app.processID
                guard pid != ownPID else { continue }
                let appName = app.applicationName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !appName.isEmpty, !ignoredNames.contains(appName) else { continue }
                let frame = scWindow.frame
                guard frame.width >= 120, frame.height >= 80 else { continue }
                guard scWindow.windowLayer == 0, scWindow.isOnScreen,
                      Self.isOnCurrentDesktop(frame: frame, displayFrames: displayFrames),
                      zOrderMap == nil || zOrderMap?[scWindow.windowID] != nil else { continue }

                let title = (scWindow.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if Self.isFinderDesktopBackgroundWindow(
                    appName: appName,
                    bundleIdentifier: app.bundleIdentifier,
                    windowTitle: title,
                    frame: frame,
                    screenFrames: displayFrames
                ) {
                    continue
                }

                let running = runningAppsByPID[pid]
                let appPath = running?.bundleURL?.path
                let zIndex = zOrderMap?[scWindow.windowID] ?? Int.max
                previewWindows[scWindow.windowID] = scWindow

                results.append(
                    EdgeRecordableWindow(
                        windowID: scWindow.windowID,
                        pid: pid,
                        appName: appName,
                        bundleIdentifier: app.bundleIdentifier,
                        windowTitle: title,
                        frame: frame,
                        appPath: appPath,
                        isOnScreen: scWindow.isOnScreen,
                        zIndex: zIndex
                    )
                )
            }

            let zOrdered = results.sorted { lhs, rhs in
                if lhs.isOnScreen != rhs.isOnScreen {
                    return lhs.isOnScreen && !rhs.isOnScreen
                }
                if lhs.zIndex != rhs.zIndex {
                    return lhs.zIndex < rhs.zIndex
                }
                return lhs.windowID < rhs.windowID
            }
            pickerWindows = zOrdered

            let panelSorted = results.sorted { lhs, rhs in
                if lhs.isOnScreen != rhs.isOnScreen {
                    return lhs.isOnScreen && !rhs.isOnScreen
                }
                let lhsTerminal = Self.isDeveloperOrTerminalApp(lhs.appName)
                let rhsTerminal = Self.isDeveloperOrTerminalApp(rhs.appName)
                if lhsTerminal != rhsTerminal {
                    return lhsTerminal && !rhsTerminal
                }
                if lhs.zIndex != rhs.zIndex {
                    return lhs.zIndex < rhs.zIndex
                }
                if lhs.appName != rhs.appName {
                    return lhs.appName.localizedStandardCompare(rhs.appName) == .orderedAscending
                }
                return lhs.displayTitle.localizedStandardCompare(rhs.displayTitle) == .orderedAscending
            }

            windowPreviews = EdgeWindowPreviewSource(windows: previewWindows)
            availableWindows = panelSorted
            return panelSorted
        } catch {
            if !Self.hasScreenRecordingPermission() {
                windowPreviews = EdgeWindowPreviewSource(windows: [:])
                availableWindows = []
                pickerWindows = []
            } else {
                lastError = "获取可录制窗口失败：\(error.localizedDescription)"
            }
            return availableWindows
        }
    }

    private func startPickedTarget(
        _ target: EdgeRecordingTarget, direct: Bool, preferences: EdgeDeckPreferences, store: EdgeScreenRecordingStore
    ) {
        Task { @MainActor in
            guard state == .picking else { return }
            await startRecording(
                target: target, preferences: preferences, store: store, agentOptions: nil,
                directWindowDuration: direct ? preferences.recordingMaxDurationSeconds : nil
            )
        }
    }

    @discardableResult
    public func startRecording(
        target: EdgeRecordingTarget,
        preferences: EdgeDeckPreferences = .shared,
        store: EdgeScreenRecordingStore = .shared,
        agentOptions: EdgeAgentRecordingOptions? = nil
    ) async -> Bool {
        await startRecording(
            target: target, preferences: preferences, store: store, agentOptions: agentOptions, directWindowDuration: nil
        )
    }

    // A direct start is local to one particular click. It must not rewrite
    // autoplay preferences, opt into agent permissions, or retarget a display.
    @discardableResult
    private func startRecording(
        target: EdgeRecordingTarget, preferences: EdgeDeckPreferences, store: EdgeScreenRecordingStore,
        agentOptions: EdgeAgentRecordingOptions?, directWindowDuration: Int?
    ) async -> Bool {
        guard !isStartingRecording, activeStopTask == nil,
              (agentOptions == nil ? stateOrPickingIdle : state) == .idle else {
            return reportStartFailure("当前正在准备或录制，请先完成本次录制", agentOptions: agentOptions)
        }
        if let agentOptions {
            guard case let .window(window) = target, window.bundleIdentifier?.isEmpty == false,
                  window.pid > 0, window.isOnScreen else {
                return reportStartFailure("请选择当前可见且具有应用标识的窗口", agentOptions: agentOptions)
            }
            guard EdgeAgentRecordingOptions.durationRange.contains(agentOptions.durationSeconds) else {
                return reportStartFailure("录制时长须为 1 至 3600 秒", agentOptions: agentOptions)
            }
            if let cropRect = agentOptions.cropRect, EdgeAgentWindowCrop(rect: cropRect, windowSize: window.frame.size) == nil {
                return reportStartFailure("录制区域须位于窗口内，宽高至少为 16 点", agentOptions: agentOptions)
            }
        }
        startFailure = nil
        guard Self.hasScreenRecordingPermission() else {
            if agentOptions == nil {
                EdgePermissionManager.shared.authorizeScreenRecording(preferences: preferences)
            }
            return failStartup("尚未开启「录屏与系统录音」权限，请授权后重试", agentOptions: agentOptions)
        }

        isStartingRecording = true
        if state == .idle, agentOptions == nil { state = .picking }
        defer {
            isStartingRecording = false
            startupCaptureError = nil
        }
        lastError = nil
        lastNotice = nil
        playbackSyncNotice = nil

        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
            let filter: SCContentFilter
            let targetSize: CGSize
            var sourceCropRect: CGRect?
            var windowCrop: EdgeAgentWindowCrop?
            var targetDisplayID: CGDirectDisplayID?
            var resolvedDisplayOrigin: CGPoint = .zero

            switch target {
            case let .window(win):
                guard let scWindow = content.windows.first(where: { $0.windowID == win.windowID }),
                      scWindow.owningApplication?.processID == win.pid,
                      (win.bundleIdentifier == nil || scWindow.owningApplication?.bundleIdentifier == win.bundleIdentifier),
                      (agentOptions == nil && directWindowDuration == nil)
                        || (scWindow.isOnScreen && scWindow.windowLayer == 0 && win.pid != ProcessInfo.processInfo.processIdentifier) else {
                    throw NSError(
                        domain: "EdgeDeckRecorder",
                        code: 201,
                        userInfo: [NSLocalizedDescriptionKey: "所选窗口已关闭或不可见，请重新选择窗口"]
                    )
                }
                filter = SCContentFilter(desktopIndependentWindow: scWindow)
                targetSize = scWindow.frame.size
                if let rect = agentOptions?.cropRect {
                    guard let crop = EdgeAgentWindowCrop(rect: rect, windowSize: targetSize) else {
                        throw NSError(
                            domain: "EdgeDeckRecorder", code: 204,
                            userInfo: [NSLocalizedDescriptionKey: "所选录制区域超过当前窗口范围"]
                        )
                    }
                    windowCrop = crop
                }
                let winCenter = CGPoint(x: scWindow.frame.midX, y: scWindow.frame.midY)
                targetDisplayID = content.displays.first(where: { $0.frame.contains(winCenter) })?.displayID

            case let .application(pid, _, _):
                guard let scApp = content.applications.first(where: { $0.processID == pid }),
                      let primaryDisplay = content.displays.first else {
                    throw NSError(
                        domain: "EdgeDeckRecorder",
                        code: 202,
                        userInfo: [NSLocalizedDescriptionKey: "找不到对应运行中应用或主显示器"]
                    )
                }
                filter = SCContentFilter(display: primaryDisplay, including: [scApp], exceptingWindows: [])
                targetSize = CGSize(width: primaryDisplay.width, height: primaryDisplay.height)
                targetDisplayID = primaryDisplay.displayID

            case let .display(displayID, _, cropRect):
                guard let scDisplay = content.displays.first(where: { $0.displayID == displayID }) else {
                    throw NSError(
                        domain: "EdgeDeckRecorder",
                        code: 203,
                        userInfo: [NSLocalizedDescriptionKey: "未找到可用的显示器"]
                    )
                }
                filter = SCContentFilter(display: scDisplay, excludingWindows: [])
                targetDisplayID = scDisplay.displayID
                resolvedDisplayOrigin = scDisplay.frame.origin
                let displayWidth = scDisplay.frame.width > 0 ? scDisplay.frame.width : CGFloat(scDisplay.width)
                let displayHeight = scDisplay.frame.height > 0 ? scDisplay.frame.height : CGFloat(scDisplay.height)
                let displayLocalBounds = CGRect(x: 0, y: 0, width: displayWidth, height: displayHeight)
                if let cropRect {
                    let clamped = cropRect.standardized.intersection(displayLocalBounds)
                    if !clamped.isNull, clamped == cropRect.standardized, clamped.width >= 16, clamped.height >= 16 {
                        sourceCropRect = clamped
                        targetSize = clamped.size
                    } else {
                        throw NSError(domain: "EdgeDeckRecorder", code: 208, userInfo: [NSLocalizedDescriptionKey: "选区无效，未扩大为全屏录制"])
                    }
                } else {
                    targetSize = displayLocalBounds.size
                }
            }

            let pixelScale = Self.backingScaleFactor(for: targetDisplayID)
            let dims = Self.outputPixelDimensions(
                forPointSize: targetSize,
                backingScaleFactor: pixelScale,
                maxDimension: 2560.0
            )
            let outputDims = windowCrop.map {
                Self.outputPixelDimensions(forPointSize: $0.rect.size, backingScaleFactor: pixelScale, maxDimension: 2560)
            } ?? dims

            let config = SCStreamConfiguration()
            config.width = dims.width
            config.height = dims.height
            config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
            config.pixelFormat = kCVPixelFormatType_32BGRA
            config.queueDepth = 6
            config.showsCursor = true
            if let sourceCropRect {
                config.sourceRect = sourceCropRect
            }
            if #available(macOS 14.0, *), windowCrop != nil {
                config.ignoreShadowsSingleWindow = true
            }
            if #available(macOS 14.2, *), agentOptions != nil {
                config.includeChildWindows = false
            }

            let maxDuration = agentOptions?.durationSeconds ?? max(0, directWindowDuration ?? preferences.recordingMaxDurationSeconds)
            let autoPlayEnabled = agentOptions == nil && directWindowDuration == nil
                && preferences.defaults.bool(forKey: EdgePlaybackAutoStarter.userDefaultsKey)
            if autoPlayEnabled { config.showsCursor = false }
            let captureAudio = agentOptions?.capturesSystemAudio ?? preferences.recordingCaptureSystemAudio
            config.capturesAudio = captureAudio
            config.excludesCurrentProcessAudio = true
            if captureAudio {
                config.sampleRate = 48_000
                config.channelCount = 2
            }

            _ = try store.ensureOutputDirectory()
            let outputURL = store.generateOutputURL(
                appName: target.appName,
                windowTitle: target.windowTitle
            )
            let pipeline = try EdgeSCAssetWriterPipeline(
                outputURL: outputURL,
                width: outputDims.width,
                height: outputDims.height,
                capturesAudio: captureAudio,
                windowCrop: windowCrop,
                manualDurationLimit: maxDuration,
                paths: store.paths
            )
            let stream = SCStream(filter: filter, configuration: config, delegate: pipeline)
            self.activeStream = stream
            self.activePipeline = pipeline
            self.activeOutputURL = outputURL
            self.activeTarget = target
            self.activePreferences = preferences
            self.activeStore = store
            self.activeAgentOptions = agentOptions

            let syncWindow: EdgeRecordableWindow?
            if autoPlayEnabled {
                switch target {
                case let .window(win):
                    syncWindow = win
                case let .display(_, _, .some(cropRect)):
                    let effectiveCrop = sourceCropRect ?? cropRect
                    let globalCrop = effectiveCrop.offsetBy(dx: resolvedDisplayOrigin.x, dy: resolvedDisplayOrigin.y)
                    let candidates = !self.pickerWindows.isEmpty ? self.pickerWindows : self.availableWindows
                    syncWindow = EdgePlaybackAutoStarter.resolveWindowForCropRect(globalCrop, windows: candidates)
                case .application, .display(_, _, .none):
                    syncWindow = nil
                }
            } else {
                syncWindow = nil
            }
            let armingWindow: EdgeRecordableWindow? = {
                guard let syncWindow, EdgePlaybackAutoStarter.shouldArmPreRoll(for: syncWindow) else {
                    return nil
                }
                return syncWindow
            }()

            pipeline.onUnexpectedStop = { [weak self, weak pipeline] error in
                Task { @MainActor [weak self, weak pipeline] in
                    guard let self, let pipeline, self.activePipeline === pipeline else { return }
                    if self.isStartingRecording {
                        self.startupCaptureError = error
                        return
                    }
                    if case .arming = self.state {
                        self.setStartFailure(.init(error.map { "准备录屏时采集中断：\($0.localizedDescription)" } ?? "准备录屏时采集中断"))
                    } else if let error {
                        self.lastError = "录屏意外中断：\(error.localizedDescription)"
                    }
                    await self.stopRecording(cancelled: false)
                }
            }
            let sampleQueue = DispatchQueue(label: "io.edgedeck.recorder.samples")
            try stream.addStreamOutput(pipeline, type: .screen, sampleHandlerQueue: sampleQueue)
            if captureAudio {
                try stream.addStreamOutput(pipeline, type: .audio, sampleHandlerQueue: sampleQueue)
            }

            var frameProbe: EdgePreRollFrameProbe?
            if let armingWindow {
                await EdgePlaybackAutoStarter.preflightAutomationIfNeeded(for: armingWindow)
                try Task.checkCancellation()
                let probe = EdgePreRollFrameProbe()
                frameProbe = probe
                pipeline.armGate { pixelBuffer, pts in
                    _ = probe.ingest(pixelBuffer: pixelBuffer, at: CMTimeGetSeconds(pts))
                }
            }

            try await stream.startCapture()
            try Task.checkCancellation()
            if let startupCaptureError { throw startupCaptureError }

            if let armingWindow, let probe = frameProbe {
                isStartingRecording = false
                let initialNotice = "正在重置播放进度至 00:00…"
                self.elapsedSeconds = 0
                self.playbackSyncNotice = initialNotice
                self.state = .arming(targetName: target.displayName, notice: initialNotice)

                activePrepareTask?.cancel()
                activePrepareTask = Task { @MainActor [weak self, weak pipeline] in
                    guard let self, let pipeline else { return }
                    let readyDeadline = ProcessInfo.processInfo.systemUptime + 3
                    while probe.receivedFrameCount == 0 && !Task.isCancelled && ProcessInfo.processInfo.systemUptime < readyDeadline {
                        try? await Task.sleep(for: .milliseconds(25))
                    }
                    guard !Task.isCancelled, self.activePipeline === pipeline, case .arming = self.state else { return }
                    guard probe.receivedFrameCount > 0 else {
                        self.setStartFailure(.init("未捕获到有效首帧，请确认所选窗口可见后重试"))
                        await self.stopRecording(cancelled: true)
                        return
                    }
                    let budget = EdgePlaybackAutoStarter.classify(armingWindow) == .wechatVisual
                        ? EdgePlaybackAutoStarter.visualArmBudgetSeconds : EdgePlaybackAutoStarter.defaultArmBudgetSeconds
                    let outcome = await EdgePlaybackAutoStarter.prepareAndStartPlayback(
                        for: armingWindow, frameProbe: probe, budgetSeconds: budget,
                        beforePlayback: { [weak pipeline] sourceSeconds in
                            guard let pipeline else { return false }
                            if let seconds = EdgeRecordingDurationPlan.resolve(configured: maxDuration, source: sourceSeconds, automaticPlayback: true) {
                                guard pipeline.setDurationLimit(seconds) else { return false }
                            } else if sourceSeconds != nil {
                                // A source duration outside the supported range needs an explicit cap.
                                return false
                            }
                            probe.reset()
                            return pipeline.openGate()
                        }
                    ) { [weak self, weak pipeline] notice in
                        Task { @MainActor [weak self, weak pipeline] in
                            guard let self, let pipeline else { return }
                            self.updateArmingNotice(notice, for: pipeline)
                        }
                    }
                    guard !Task.isCancelled,
                          self.activePipeline === pipeline,
                          case .arming = self.state else {
                        return
                    }
                    self.activePrepareTask = nil
                    pipeline.stopObservingPreRoll()
                    guard outcome.isConfirmedRestart, pipeline.hasStartedSession, let writerStart = pipeline.startedAtUptime else {
                        self.failPlayback(EdgeRecordingStartFailure.playbackReason(outcome), duration: maxDuration)
                        await self.stopRecording(cancelled: true)
                        return
                    }
                    guard let effectiveDuration = EdgeRecordingDurationPlan.resolve(configured: maxDuration, source: outcome.knownDurationSeconds, automaticPlayback: true),
                          pipeline.setDurationLimit(effectiveDuration) else {
                        self.failPlayback("无法确定视频时长，可设置录制秒数后重试", duration: maxDuration)
                        await self.stopRecording(cancelled: true)
                        return
                    }
                    self.playbackSyncNotice = "已确认从头播放 · \(EdgePlayerTime.format(effectiveDuration)) 后自动保存"
                    self.beginRecordingPhase(target: target, maxDuration: effectiveDuration, writerStartUptime: writerStart)
                }
                return true
            }

            if autoPlayEnabled, armingWindow == nil { playbackSyncNotice = "当前目标不支持安全自动播放，正在普通录制" }
            let readyDeadline = ProcessInfo.processInfo.systemUptime + 3
            while pipeline.startedAtUptime == nil && !Task.isCancelled && ProcessInfo.processInfo.systemUptime < readyDeadline {
                if let startupCaptureError { throw startupCaptureError }
                try await Task.sleep(for: .milliseconds(20))
            }
            guard let writerStart = pipeline.startedAtUptime else {
                throw NSError(domain: "EdgeDeckRecorder", code: 209, userInfo: [NSLocalizedDescriptionKey: "未捕获到有效首帧"])
            }
            beginRecordingPhase(target: target, maxDuration: maxDuration, writerStartUptime: writerStart)
            return true
        } catch {
            await cleanupActiveSession()
            return failStartup("无法启动录屏：\(error.localizedDescription)", agentOptions: agentOptions)
        }
    }

    private func updateArmingNotice(_ notice: String, for pipeline: EdgeSCAssetWriterPipeline) {
        guard activePipeline === pipeline, case let .arming(targetName, _) = state else { return }
        state = .arming(targetName: targetName, notice: notice)
        playbackSyncNotice = notice
    }

    private func beginRecordingPhase(target: EdgeRecordingTarget, maxDuration: Int, writerStartUptime: TimeInterval) {
        let deadline = EdgeRecordingDeadline(startUptime: writerStartUptime, seconds: max(0, maxDuration))
        let now = ProcessInfo.processInfo.systemUptime
        let startTime = Date().addingTimeInterval(-max(0, now - writerStartUptime))
        self.activeStartTime = startTime
        self.elapsedSeconds = deadline.elapsed(at: now)
        self.state = .recording(targetName: target.displayName, startedAt: startTime, maxDurationSeconds: deadline.seconds)

        timerTask?.cancel()
        timerTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, case .recording = self.state else { break }
                let now = ProcessInfo.processInfo.systemUptime
                let seconds = deadline.elapsed(at: now)
                if self.elapsedSeconds != seconds {
                    self.elapsedSeconds = seconds
                    if let pipeline = self.activePipeline {
                        do {
                            try await Task.detached(priority: .utility) { try pipeline.validateStorage() }.value
                        } catch {
                            guard self.activePipeline === pipeline else { break }
                            self.lastError = "录屏已停止：\(error.localizedDescription)"
                            await self.stopRecording(cancelled: false)
                            break
                        }
                    }
                }
                if deadline.shouldStop(at: now) {
                    await self.stopRecording(cancelled: false)
                    break
                }
                try? await Task.sleep(for: .seconds(deadline.nextWake(at: now)))
            }
        }
    }

    public func stopAgentRecording(recordingId: UUID) async {
        guard activeAgentOptions?.recordingId == recordingId else { return }
        await stopRecording()
    }

    public func stopRecording(cancelled: Bool = false) async {
        if let activeStopTask {
            await activeStopTask.value
            return
        }
        let wasArming: Bool
        switch state {
        case .arming:
            wasArming = true
        case .recording:
            wasArming = false
        case .idle, .picking, .finishing, .exportingGIF:
            return
        }

        let stopJob = Task { @MainActor [weak self] in
            guard let self else { return }
            self.activePrepareTask?.cancel()
            self.activePrepareTask = nil
            self.timerTask?.cancel()
            self.timerTask = nil
            self.state = .finishing
            self.playbackSyncNotice = nil

            let stream = self.activeStream
            let pipeline = self.activePipeline
            let outputURL = self.activeOutputURL
            let target = self.activeTarget
            let prefs = self.activePreferences ?? .shared
            let store = self.activeStore ?? .shared
            let agentOptions = self.activeAgentOptions

            self.activeStream = nil
            self.activePipeline = nil
            self.activeOutputURL = nil
            self.activeTarget = nil
            self.activePreferences = nil
            self.activeStore = nil
            self.activeStartTime = nil
            defer { self.activeAgentOptions = nil }

            if let stream {
                try? await stream.stopCapture()
            }

            if cancelled || wasArming {
                await pipeline?.cancel()
                self.elapsedSeconds = 0
                self.state = .idle
                if self.lastError == nil {
                    self.lastNotice = "已取消本次录屏"
                }
                agentOptions?.onFinish(.cancelled)
                return
            }

            guard let pipeline, let outputURL else {
                self.elapsedSeconds = 0
                self.state = .idle
                agentOptions?.onFinish(.failed("录屏缺少输出文件"))
                return
            }

            do {
                let result = try await pipeline.finish()
                let fileSize = ((try? FileManager.default.attributesOfItem(atPath: outputURL.path)[.size] as? NSNumber)?.int64Value) ?? 0
                var gifURL: URL?

                if agentOptions == nil, prefs.recordingAutoExportGIF {
                    self.state = .exportingGIF
                    do {
                        gifURL = try await EdgeGIFExporter.exportGIF(from: outputURL, paths: store.paths)
                    } catch {
                        self.lastError = "MP4 已保存，GIF 导出失败：\(error.localizedDescription)"
                    }
                }

                let item = EdgeRecordingItem(
                    videoPath: outputURL.path,
                    gifPath: gifURL?.path,
                    title: target?.displayName ?? outputURL.deletingPathExtension().lastPathComponent,
                    appName: target?.appName,
                    windowTitle: target?.windowTitle,
                    durationSeconds: result.durationSeconds,
                    fileSizeBytes: fileSize,
                    width: result.width,
                    height: result.height
                )
                store.addRecording(item)
                let shouldAutoClean = agentOptions == nil && prefs.defaults.bool(forKey: "EdgeDeck.autoCleanRecordings")
                let selectedPostAction = agentOptions == nil ? EdgePostCaptureActionStore.shared.selectedAction(for: .recording) : nil
                if shouldAutoClean {
                    if selectedPostAction != nil {
                        EdgePostCaptureActionCoordinator.shared.handleRecordingFinished(item: item, autoCleanEnabled: true)
                    }
                    EdgeRecordingCleanupCenter.shared.clean(outputURL)
                } else if selectedPostAction != nil {
                    EdgePostCaptureActionCoordinator.shared.handleRecordingFinished(item: item, autoCleanEnabled: false)
                }

                if agentOptions == nil, prefs.recordingAutoCopyPath {
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setString(outputURL.path, forType: .string)
                    self.lastNotice = gifURL != nil
                        ? "已保存 MP4 + GIF，并复制视频路径"
                        : "已保存 MP4（\(item.formattedDuration)），并复制路径"
                } else {
                    self.lastNotice = gifURL != nil
                        ? "已保存 MP4 + GIF"
                        : "已保存 MP4（\(item.formattedDuration)）"
                }

                self.elapsedSeconds = 0
                self.state = .idle
                _ = NSSound(named: "Glass")?.play()
                self.onRecordingFinished?(item)
                agentOptions?.onFinish(.saved(item))
            } catch {
                self.elapsedSeconds = 0
                self.state = .idle
                let message = "保存录屏失败：\(error.localizedDescription)"
                self.lastError = message
                agentOptions?.onFinish(.failed(message))
            }
        }

        activeStopTask = stopJob
        await stopJob.value
        activeStopTask = nil
    }

    public func exportGIF(
        for item: EdgeRecordingItem,
        store: EdgeScreenRecordingStore = .shared
    ) async -> URL? {
        do {
            let gifURL = try await EdgeGIFExporter.exportGIF(from: item.videoURL, paths: store.paths)
            store.attachGIF(id: item.id, gifURL: gifURL)
            lastNotice = "已导出 GIF：\(gifURL.lastPathComponent)"
            return gifURL
        } catch {
            lastError = "导出 GIF 失败：\(error.localizedDescription)"
            return nil
        }
    }

    private var stateOrPickingIdle: EdgeRecordingState {
        switch state {
        case .idle, .picking:
            return .idle
        case .arming, .recording, .finishing, .exportingGIF:
            return state
        }
    }

    private func failPlayback(_ reason: String, duration: Int) {
        guard case let .window(window) = activeTarget, let activePreferences, let activeStore else {
            setStartFailure(.init(reason + "。请重新框选录制区域。"))
            return
        }
        let retry = EdgeRecordingStartFailure.DirectWindow(
            window: window, duration: duration, preferences: activePreferences, store: activeStore
        )
        setStartFailure(.init(reason, retry: retry))
    }

    private func setStartFailure(_ failure: EdgeRecordingStartFailure) {
        startFailure = failure
        lastError = failure.message
    }

    private func failStartup(_ message: String, agentOptions: EdgeAgentRecordingOptions?) -> Bool {
        if agentOptions == nil { setStartFailure(.init(message)) }
        state = .idle
        agentOptions?.onFinish(.failed(message))
        return false
    }

    private func reportStartFailure(_ message: String, agentOptions: EdgeAgentRecordingOptions?) -> Bool {
        if let agentOptions {
            agentOptions.onFinish(.failed(message))
        } else {
            lastError = message
        }
        return false
    }

    private func cleanupActiveSession() async {
        activePrepareTask?.cancel()
        activePrepareTask = nil
        playbackSyncNotice = nil
        timerTask?.cancel()
        timerTask = nil
        if let stream = activeStream {
            try? await stream.stopCapture()
        }
        await activePipeline?.cancel()
        activeStream = nil
        activePipeline = nil
        activeOutputURL = nil
        activeTarget = nil
        activePreferences = nil
        activeStore = nil
        activeAgentOptions = nil
        activeStartTime = nil
        elapsedSeconds = 0
    }

    nonisolated static func isOnCurrentDesktop(frame: CGRect, displayFrames: [CGRect]) -> Bool {
        displayFrames.contains { !frame.intersection($0).isEmpty }
    }

    private static func currentWindowZOrderMap() -> [CGWindowID: Int]? {
        guard let infoList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return nil
        }
        var rankMap: [CGWindowID: Int] = [:]
        rankMap.reserveCapacity(infoList.count)
        for (idx, info) in infoList.enumerated() {
            guard (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue != 0 else { continue }
            if let num = info[kCGWindowNumber as String] as? NSNumber {
                let wid = CGWindowID(num.uint32Value)
                if rankMap[wid] == nil {
                    rankMap[wid] = idx
                }
            }
        }
        return rankMap
    }

    public nonisolated static func isFinderDesktopBackgroundWindow(
        appName: String,
        bundleIdentifier: String?,
        windowTitle: String,
        frame: CGRect,
        screenFrames: [CGRect]
    ) -> Bool {
        let isFinder = appName == "Finder"
            || appName == "访达"
            || bundleIdentifier?.caseInsensitiveCompare("com.apple.finder") == .orderedSame
        guard isFinder else { return false }
        guard windowTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        guard frame.width > 0, frame.height > 0 else { return false }
        for screenRect in screenFrames where screenRect.width > 0 && screenRect.height > 0 {
            let intersection = frame.intersection(screenRect)
            guard !intersection.isNull else { continue }
            let coverage = (intersection.width * intersection.height) / (screenRect.width * screenRect.height)
            if coverage >= 0.95 {
                return true
            }
        }
        return false
    }

    public nonisolated static func isWeChatWindow(_ window: EdgeRecordableWindow) -> Bool {
        if let bid = window.bundleIdentifier {
            let lowerBid = bid.lowercased()
            if lowerBid == "com.tencent.xinwechat"
                || lowerBid.contains("xinwechat")
                || lowerBid.contains("wechatappex") {
                return true
            }
        }
        let lower = window.appName.lowercased()
        return lower.contains("wechat") || window.appName.contains("微信")
    }

    public nonisolated static func outputPixelDimensions(
        forPointSize targetSize: CGSize,
        backingScaleFactor: CGFloat,
        maxDimension: CGFloat = 2560.0
    ) -> (width: Int, height: Int) {
        let scale = max(1.0, backingScaleFactor)
        let rawW = max(16.0, targetSize.width * scale)
        let rawH = max(16.0, targetSize.height * scale)
        let scaleDown = min(1.0, maxDimension / max(rawW, rawH))
        let evenWidth = max(16, (Int((rawW * scaleDown).rounded()) / 2) * 2)
        let evenHeight = max(16, (Int((rawH * scaleDown).rounded()) / 2) * 2)
        return (evenWidth, evenHeight)
    }

    private static func backingScaleFactor(for displayID: CGDirectDisplayID?) -> CGFloat {
        if let displayID,
           let matched = NSScreen.screens.first(where: {
               EdgeWindowPickerOverlayController.displayID(for: $0) == displayID
           }) {
            return matched.backingScaleFactor
        }
        return NSScreen.main?.backingScaleFactor ?? 2.0
    }

    private static func isDeveloperOrTerminalApp(_ name: String) -> Bool {
        let lower = name.lowercased()
        return lower.contains("terminal")
            || lower.contains("iterm")
            || lower.contains("warp")
            || lower.contains("ghostty")
            || lower.contains("kitty")
            || lower.contains("alacritty")
            || lower.contains("code")
            || lower.contains("cursor")
            || lower.contains("antigravity")
            || lower.contains("xcode")
    }
}
