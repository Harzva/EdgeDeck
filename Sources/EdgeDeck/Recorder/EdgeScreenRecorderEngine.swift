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

private final class EdgePreRollDurationBox: @unchecked Sendable {
    private let lock = NSLock()
    private var latest: EdgePlayerTime?

    func record(_ reading: EdgePlayerTime?) {
        guard let reading, reading.total > 0 else { return }
        lock.withLock { latest = reading }
    }

    var restartedTotalSeconds: Int? {
        lock.withLock {
            guard let latest, latest.total > 0, latest.elapsed <= 1 else { return nil }
            return latest.total
        }
    }
}

final class EdgeSCAssetWriterPipeline: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private enum WriteGateState {
        case open
        case armed(deadlineUptime: TimeInterval, onFrame: @Sendable (CVPixelBuffer, CMTime) -> Void)
    }

    private let queue = DispatchQueue(label: "io.edgedeck.recorder.assetwriter")
    private let stateLock = NSLock()
    private let outputURL: URL
    private let capturesAudio: Bool
    private let videoWidth: Int
    private let videoHeight: Int
    private let windowCrop: EdgeAgentWindowCrop?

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

    var onUnexpectedStop: (@Sendable (Error?) -> Void)?
    var playerClockSampler: EdgePlayerClockSampler?

    var hasStartedSession: Bool {
        stateLock.withLock { _hasStartedSession }
    }

    init(outputURL: URL, width: Int, height: Int, capturesAudio: Bool, windowCrop: EdgeAgentWindowCrop?) throws {
        self.outputURL = outputURL
        self.videoWidth = width
        self.videoHeight = height
        self.capturesAudio = capturesAudio
        self.windowCrop = windowCrop

        try FileManager.default.createDirectory(
            at: outputURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        if FileManager.default.fileExists(atPath: outputURL.path) {
            try FileManager.default.removeItem(at: outputURL)
        }

        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: max(4_000_000, width * height * 4),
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
            if writer.canAdd(aInput) {
                writer.add(aInput)
                self.audioInput = aInput
            }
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

    func armGate(
        deadlineUptime: TimeInterval,
        onFrame: @escaping @Sendable (CVPixelBuffer, CMTime) -> Void
    ) {
        queue.sync {
            guard !finishedWriting, !sessionStarted else { return }
            writeGate = .armed(deadlineUptime: deadlineUptime, onFrame: onFrame)
            latestGatedSample = nil
        }
    }

    func openGate() {
        queue.async { [weak self] in
            guard let self, !self.finishedWriting else { return }
            if case .armed = self.writeGate {
                self.writeGate = .open
            }
            guard !self.sessionStarted, self.latestGatedSample != nil else { return }
            self.queue.asyncAfter(deadline: .now() + .milliseconds(100)) { [weak self] in
                guard let self,
                      !self.finishedWriting,
                      self.writeError == nil,
                      !self.sessionStarted,
                      let cached = self.latestGatedSample else {
                    return
                }
                self.latestGatedSample = nil
                let nowPTS = CMClockGetTime(CMClockGetHostTimeClock())
                if let retimed = Self.retimeSampleBuffer(cached, to: nowPTS) {
                    self.appendVideoSample(retimed, pts: nowPTS)
                } else {
                    let fallbackPTS = CMSampleBufferGetPresentationTimeStamp(cached)
                    self.appendVideoSample(cached, pts: fallbackPTS)
                }
            }
        }
    }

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

        if case let .armed(deadlineUptime, onFrame) = writeGate {
            latestGatedSample = sampleBuffer
            if let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) {
                onFrame(pixelBuffer, pts)
            }
            if ProcessInfo.processInfo.systemUptime >= deadlineUptime {
                writeGate = .open
                latestGatedSample = nil
            } else {
                return
            }
        }

        if !sessionStarted {
            guard writer.startWriting() else {
                writeError = writer.error ?? NSError(
                    domain: "EdgeDeckRecorder",
                    code: 102,
                    userInfo: [NSLocalizedDescriptionKey: "无法启动 MP4 写入器"]
                )
                return
            }
            writer.startSession(atSourceTime: pts)
            sessionStarted = true
            stateLock.withLock { _hasStartedSession = true }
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
                if let playerClockSampler, let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) {
                    playerClockSampler.sample(buffer)
                }
            } else if let err = writer.error {
                writeError = err
            }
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
        _ = audioInput.append(sampleBuffer)
    }

    func finish() async throws -> (durationSeconds: Double, width: Int, height: Int) {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                finishedWriting = true
                writeGate = .open
                latestGatedSample = nil
                if let err = writeError {
                    if assetWriter?.status == .writing {
                        assetWriter?.cancelWriting()
                    }
                    assetWriter = nil
                    try? FileManager.default.removeItem(at: outputURL)
                    continuation.resume(throwing: err)
                    return
                }
                guard sessionStarted, let writer = assetWriter else {
                    if assetWriter?.status == .writing {
                        assetWriter?.cancelWriting()
                    }
                    assetWriter = nil
                    try? FileManager.default.removeItem(at: outputURL)
                    continuation.resume(
                        throwing: NSError(
                            domain: "EdgeDeckRecorder",
                            code: 103,
                            userInfo: [NSLocalizedDescriptionKey: "未捕获到有效画面，请确认目标窗口可见后重试"]
                        )
                    )
                    return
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
                if assetWriter?.status == .writing {
                    assetWriter?.cancelWriting()
                }
                assetWriter = nil
                try? FileManager.default.removeItem(at: outputURL)
                continuation.resume()
            }
        }
    }
}

// MARK: - Main Screen Recorder Engine

@MainActor
public final class EdgeScreenRecorderEngine: ObservableObject {
    public static let shared = EdgeScreenRecorderEngine()
    public static let didFinishRecordingRevealNotification = Notification.Name("EdgeDeck.didFinishRecordingReveal")

    @Published public private(set) var state: EdgeRecordingState = .idle
    @Published public private(set) var elapsedSeconds: Int = 0
    @Published public private(set) var availableWindows: [EdgeRecordableWindow] = []
    private(set) var windowPreviews = EdgeWindowPreviewSource(windows: [:])
    /// Front-to-back Z-ordered window list for interactive hover hit-testing (index 0 = frontmost).
    @Published public private(set) var pickerWindows: [EdgeRecordableWindow] = []
    @Published public private(set) var isRefreshingWindows: Bool = false
    @Published public var lastError: String?
    @Published public var lastNotice: String?
    @Published public private(set) var playerDurationNotice: String?
    @Published public private(set) var playbackSyncNotice: String?

    var revealRecorderOnShelfAppearance = false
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
    private var activePreRollClockSampler: EdgePlayerClockSampler?
    private var playerClock = EdgePlayerClockTracker()
    private var activeStopTask: Task<Void, Never>?
    private var isStartingRecording = false
    private var startupCaptureError: Error?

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
    }

    public func setPicking(_ picking: Bool) {
        if picking {
            if case .idle = state, !isStartingRecording {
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
                onSelectTarget: { target in
                    Task { @MainActor in
                        await self.startRecording(
                            target: target,
                            preferences: preferences,
                            store: store
                        )
                    }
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
                onSelectTarget: { target in
                    Task { @MainActor in
                        await self.startRecording(
                            target: target,
                            preferences: preferences,
                            store: store
                        )
                    }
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

    @discardableResult
    public func startRecording(
        target: EdgeRecordingTarget,
        preferences: EdgeDeckPreferences = .shared,
        store: EdgeScreenRecordingStore = .shared,
        agentOptions: EdgeAgentRecordingOptions? = nil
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
        guard Self.hasScreenRecordingPermission() else {
            state = .idle
            if let agentOptions {
                return reportStartFailure("尚未开启「录屏与系统录音」权限，请授权后重试", agentOptions: agentOptions)
            }
            EdgePermissionManager.shared.authorizeScreenRecording(preferences: preferences)
            return false
        }

        isStartingRecording = true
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
                      (agentOptions == nil || (scWindow.isOnScreen && scWindow.windowLayer == 0 && win.pid != ProcessInfo.processInfo.processIdentifier)) else {
                    throw NSError(
                        domain: "EdgeDeckRecorder",
                        code: 201,
                        userInfo: [NSLocalizedDescriptionKey: "所选窗口已关闭，请刷新窗口列表"]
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
                guard let scDisplay = content.displays.first(where: { $0.displayID == displayID }) ?? content.displays.first else {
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
                    if !clamped.isNull, clamped.width >= 16, clamped.height >= 16 {
                        sourceCropRect = clamped
                        targetSize = clamped.size
                    } else {
                        targetSize = displayLocalBounds.size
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

            let captureAudio = agentOptions?.capturesSystemAudio ?? preferences.recordingCaptureSystemAudio
            config.capturesAudio = captureAudio
            config.excludesCurrentProcessAudio = true
            if captureAudio {
                config.sampleRate = 48_000
                config.channelCount = 2
            }

            let outputURL = store.generateOutputURL(
                appName: target.appName,
                windowTitle: target.windowTitle
            )
            let pipeline = try EdgeSCAssetWriterPipeline(
                outputURL: outputURL,
                width: outputDims.width,
                height: outputDims.height,
                capturesAudio: captureAudio,
                windowCrop: windowCrop
            )
            let stream = SCStream(filter: filter, configuration: config, delegate: pipeline)
            self.activeStream = stream
            self.activePipeline = pipeline
            self.activeOutputURL = outputURL
            self.activeTarget = target
            self.activePreferences = preferences
            self.activeStore = store
            self.activeAgentOptions = agentOptions
            playerClock = EdgePlayerClockTracker()
            playerDurationNotice = nil

            let autoPlayEnabled = agentOptions == nil
                && UserDefaults.standard.bool(forKey: EdgePlaybackAutoStarter.userDefaultsKey)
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

            let followDurationToggle = agentOptions == nil
                && UserDefaults.standard.bool(forKey: "EdgeDeck.followPlayerDuration")
            let shouldTrackPlayerDuration: Bool
            if followDurationToggle {
                if case .window = target {
                    shouldTrackPlayerDuration = true
                } else if armingWindow != nil {
                    shouldTrackPlayerDuration = true
                } else {
                    shouldTrackPlayerDuration = false
                    playerDurationNotice = "按播放器时长停录适用于单个窗口，当前使用原时长上限"
                }
            } else {
                shouldTrackPlayerDuration = armingWindow != nil
            }

            if shouldTrackPlayerDuration {
                playerDurationNotice = playerClock.notice
                pipeline.playerClockSampler = EdgePlayerClockSampler { [weak self, weak pipeline] time, timestamp in
                    Task { @MainActor [weak self, weak pipeline] in
                        guard let self, let pipeline, self.activePipeline === pipeline,
                              case .recording = self.state else { return }
                        self.playerClock.observe(time, at: timestamp)
                        if self.playerDurationNotice != self.playerClock.notice {
                            self.playerDurationNotice = self.playerClock.notice
                        }
                    }
                }
            }

            pipeline.onUnexpectedStop = { [weak self, weak pipeline] error in
                Task { @MainActor [weak self, weak pipeline] in
                    guard let self, let pipeline, self.activePipeline === pipeline else { return }
                    if self.isStartingRecording {
                        self.startupCaptureError = error
                        return
                    }
                    if let error {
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
            var preRollDurationBox: EdgePreRollDurationBox?
            var preRollClockSampler: EdgePlayerClockSampler?
            if let armingWindow {
                await EdgePlaybackAutoStarter.preflightAutomationIfNeeded(for: armingWindow)
                try Task.checkCancellation()
                let probe = EdgePreRollFrameProbe()
                let durationBox = EdgePreRollDurationBox()
                let preRollSampler = EdgePlayerClockSampler { reading, _ in
                    durationBox.record(reading)
                }
                frameProbe = probe
                preRollDurationBox = durationBox
                preRollClockSampler = preRollSampler
                self.activePreRollClockSampler = preRollSampler
                let deadlineUptime = ProcessInfo.processInfo.systemUptime + EdgePlaybackAutoStarter.defaultArmBudgetSeconds
                pipeline.armGate(deadlineUptime: deadlineUptime) { pixelBuffer, pts in
                    _ = probe.ingest(pixelBuffer: pixelBuffer, at: CMTimeGetSeconds(pts))
                    preRollSampler.sample(pixelBuffer)
                }
            }

            try await stream.startCapture()
            try Task.checkCancellation()
            if let startupCaptureError { throw startupCaptureError }

            let maxDuration = agentOptions?.durationSeconds ?? max(0, preferences.recordingMaxDurationSeconds)
            if let armingWindow, let probe = frameProbe {
                isStartingRecording = false
                let initialNotice = "正在重置播放进度至 00:00…"
                self.elapsedSeconds = 0
                self.playbackSyncNotice = initialNotice
                self.state = .arming(targetName: target.displayName, notice: initialNotice)

                let followDurationActive = pipeline.playerClockSampler != nil
                let capturedDurationBox = preRollDurationBox
                let capturedPreRollSampler = preRollClockSampler
                activePrepareTask?.cancel()
                activePrepareTask = Task { @MainActor [weak self, weak pipeline] in
                    guard let self, let pipeline else { return }
                    let outcome = await EdgePlaybackAutoStarter.prepareAndStartPlayback(
                        for: armingWindow,
                        frameProbe: probe,
                        budgetSeconds: EdgePlaybackAutoStarter.defaultArmBudgetSeconds
                    ) { [weak self, weak pipeline] notice in
                        Task { @MainActor [weak self, weak pipeline] in
                            guard let self, let pipeline else { return }
                            self.updateArmingNotice(notice, for: pipeline)
                        }
                    }
                    capturedPreRollSampler?.cancel()
                    guard !Task.isCancelled,
                          self.activePipeline === pipeline,
                          case .arming = self.state else {
                        return
                    }
                    self.activePreRollClockSampler = nil
                    self.activePrepareTask = nil
                    pipeline.openGate()

                    let resolvedKnownDuration: Int? = {
                        if let known = outcome.knownDurationSeconds, known > 0 {
                            return known
                        }
                        if outcome.didRestartFromBeginning || outcome.didConfirmPlayback {
                            return capturedDurationBox?.restartedTotalSeconds
                        }
                        return nil
                    }()

                    if followDurationActive {
                        let armFirst = resolvedKnownDuration == nil
                            && (outcome.didRestartFromBeginning || outcome.didConfirmPlayback)
                        self.playerClock.seedFromSync(
                            totalSeconds: resolvedKnownDuration,
                            at: ProcessInfo.processInfo.systemUptime,
                            armOnFirstReading: armFirst
                        )
                        self.playerDurationNotice = self.playerClock.notice
                        if let total = resolvedKnownDuration, total > 0 {
                            self.playbackSyncNotice = self.playerClock.notice
                        } else {
                            self.playbackSyncNotice = outcome.notice ?? "已开始录制 · 自动识别播放器进度并在播完后保存"
                        }
                    } else {
                        self.playbackSyncNotice = outcome.notice
                    }

                    let effectiveMaxDuration = Self.resolvedRecordingMaxDuration(
                        fallbackMaxDuration: maxDuration,
                        knownVideoDurationSeconds: resolvedKnownDuration
                    )
                    self.beginRecordingPhase(target: target, maxDuration: effectiveMaxDuration)
                }
                return true
            }

            beginRecordingPhase(target: target, maxDuration: maxDuration)
            return true
        } catch {
            await cleanupActiveSession(deleteOutput: true)
            state = .idle
            return reportStartFailure("无法启动录屏：\(error.localizedDescription)", agentOptions: agentOptions)
        }
    }

    private func updateArmingNotice(_ notice: String, for pipeline: EdgeSCAssetWriterPipeline) {
        guard activePipeline === pipeline, case let .arming(targetName, _) = state else { return }
        state = .arming(targetName: targetName, notice: notice)
        playbackSyncNotice = notice
    }

    private func beginRecordingPhase(target: EdgeRecordingTarget, maxDuration: Int) {
        let startTime = Date()
        let startTick = ContinuousClock.now
        self.activeStartTime = startTime
        self.elapsedSeconds = 0
        self.state = .recording(
            targetName: target.displayName,
            startedAt: startTime,
            maxDurationSeconds: maxDuration
        )

        timerTask?.cancel()
        timerTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard let self, !Task.isCancelled else { break }
                guard case let .recording(_, _, maxLimit) = self.state else { break }
                let secs = Int(startTick.duration(to: .now).components.seconds)
                self.elapsedSeconds = secs
                let reachedPlayerEnd = self.playerClock.shouldStop(at: ProcessInfo.processInfo.systemUptime)
                if self.activePipeline?.playerClockSampler != nil, self.playerDurationNotice != self.playerClock.notice {
                    self.playerDurationNotice = self.playerClock.notice
                }
                if (maxLimit > 0 && secs >= maxLimit) || reachedPlayerEnd {
                    await self.stopRecording(cancelled: false)
                    break
                }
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
            self.activePreRollClockSampler?.cancel()
            self.activePreRollClockSampler = nil
            self.timerTask?.cancel()
            self.timerTask = nil
            self.state = .finishing
            self.activePipeline?.playerClockSampler?.cancel()
            self.playerDurationNotice = nil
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
                if let outputURL {
                    try? FileManager.default.removeItem(at: outputURL)
                }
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
                    gifURL = try? await EdgeGIFExporter.exportGIF(from: outputURL)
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
                if agentOptions == nil, UserDefaults.standard.bool(forKey: "EdgeDeck.autoCleanRecordings") {
                    EdgeRecordingCleanupCenter.shared.clean(outputURL)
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
                try? FileManager.default.removeItem(at: outputURL)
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
            let gifURL = try await EdgeGIFExporter.exportGIF(from: item.videoURL)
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

    private func reportStartFailure(_ message: String, agentOptions: EdgeAgentRecordingOptions?) -> Bool {
        if let agentOptions {
            agentOptions.onFinish(.failed(message))
        } else {
            lastError = message
        }
        return false
    }

    private func cleanupActiveSession(deleteOutput: Bool) async {
        activePrepareTask?.cancel()
        activePrepareTask = nil
        activePreRollClockSampler?.cancel()
        activePreRollClockSampler = nil
        activePipeline?.playerClockSampler?.cancel()
        playerDurationNotice = nil
        playbackSyncNotice = nil
        timerTask?.cancel()
        timerTask = nil
        if let stream = activeStream {
            try? await stream.stopCapture()
        }
        await activePipeline?.cancel()
        if deleteOutput, let outputURL = activeOutputURL {
            try? FileManager.default.removeItem(at: outputURL)
        }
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

    public nonisolated static func resolvedRecordingMaxDuration(
        fallbackMaxDuration: Int,
        knownVideoDurationSeconds: Int?
    ) -> Int {
        guard let total = knownVideoDurationSeconds, (1...3600).contains(total) else {
            return fallbackMaxDuration
        }
        return min(total + 1, 3600)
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
