import AVFoundation
import AppKit
import SwiftUI

@MainActor
internal struct EdgeRecordingManualCleanupView: View {
    let source: URL

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var duration: Double = 0
    @State private var playhead: Double = 0
    @State private var keepStart: Double = 0
    @State private var keepEnd: Double = 0
    @State private var frameImage: NSImage?
    @State private var previewSize = CGSize.zero
    @State private var frameSize = CGSize.zero
    @State private var selectedRect = CGRect(x: 0, y: 0, width: 1, height: 1)
    @State private var dragOrigin: CGPoint?
    @State private var loading = true
    @State private var loadingError: String?
    @State private var previewError: String?
    @State private var isLoadingFrame = false
    @State private var isExporting = false
    @State private var frameTask: Task<Void, Never>?

    private let cleanupCenter = EdgeRecordingCleanupCenter.shared

    private var crop: CGRect {
        guard frameSize.width > 1, frameSize.height > 1 else { return .zero }
        let x = min(max(Int(floor(selectedRect.minX * frameSize.width)), 0), Int(frameSize.width) - 2)
        let y = min(max(Int(floor(selectedRect.minY * frameSize.height)), 0), Int(frameSize.height) - 2)
        let rawWidth = max(2, Int(floor(selectedRect.width * frameSize.width)))
        let rawHeight = max(2, Int(floor(selectedRect.height * frameSize.height)))
        let width = min(rawWidth - rawWidth % 2, Int(frameSize.width) - x)
        let height = min(rawHeight - rawHeight % 2, Int(frameSize.height) - y)
        return CGRect(x: x, y: y, width: width - width % 2, height: height - height % 2)
    }

    private var canExport: Bool {
        !loading && loadingError == nil && frameImage != nil && crop.width >= 2 && crop.height >= 2
            && keepStart >= 0 && keepStart < keepEnd && keepEnd <= duration
            && !isExporting && !isLoadingFrame
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            previewCanvas
            timelineControls
            footer
        }
        .padding(20)
        .frame(minWidth: 520, minHeight: 700)
        .background(Color(nsColor: .windowBackgroundColor))
        .task {
            await loadSource()
        }
        .onChange(of: playhead) { newValue in
            scheduleFrame(at: newValue)
        }
        .onDisappear {
            frameTask?.cancel()
        }
    }

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 12) {
                headerCopy
                Spacer(minLength: 12)
                resetCropButton
            }

            VStack(alignment: .leading, spacing: 8) {
                headerCopy
                HStack {
                    Spacer()
                    resetCropButton
                }
            }
        }
    }

    private var headerCopy: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("手动净屏")
                .font(.system(size: 19, weight: .semibold))
            Text(source.lastPathComponent)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Text("拖动画框保留正文，再设定片段起止。原录屏会保留。")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
    }

    private var resetCropButton: some View {
        Button("重置画框") {
            selectedRect = CGRect(x: 0, y: 0, width: 1, height: 1)
        }
        .help("恢复为完整画面")
    }

    private var previewCanvas: some View {
        GeometryReader { proxy in
            let imageRect = fittedImageRect(in: proxy.size)
            ZStack {
                Color.black.opacity(colorScheme == .dark ? 0.72 : 0.12)

                if let frameImage, !imageRect.isEmpty {
                    Image(nsImage: frameImage)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: imageRect.width, height: imageRect.height)
                        .position(x: imageRect.midX, y: imageRect.midY)

                    selectionShade(imageRect: imageRect)
                    selectionBorder(imageRect: imageRect)
                } else {
                    if let loadingError {
                        VStack(spacing: 8) {
                            Label(loadingError, systemImage: "exclamationmark.triangle")
                                .font(.system(size: 12))
                                .multilineTextAlignment(.center)
                            Button("重新读取视频") { Task { await loadSource() } }
                                .disabled(loading)
                        }
                        .foregroundStyle(.secondary)
                        .padding(24)
                    } else if let previewError {
                        VStack(spacing: 8) {
                            Label("预览帧读取失败", systemImage: "exclamationmark.triangle")
                                .font(.system(size: 12, weight: .medium))
                            Text(previewError)
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .lineLimit(3)
                            Button("重试预览") { retryPreview() }
                                .disabled(isLoadingFrame)
                        }
                        .padding(24)
                    } else {
                        ProgressView("正在读取视频画面…")
                            .controlSize(.small)
                            .foregroundStyle(.secondary)
                    }
                }

                if frameImage != nil, previewError != nil {
                    Button("重试预览") { retryPreview() }
                        .font(.system(size: 10, weight: .medium))
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .padding(8)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .allowsHitTesting(!isLoadingFrame)
                        .accessibilityIdentifier("edgedeck.recorder.retryManualPreview")
                }

                if isLoadingFrame, frameImage != nil {
                    ProgressView()
                        .controlSize(.small)
                        .padding(8)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .allowsHitTesting(false)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(Rectangle())
            .gesture(selectionGesture(imageRect: imageRect))
            .onTapGesture(count: 2) {
                selectedRect = CGRect(x: 0, y: 0, width: 1, height: 1)
            }
            .overlay(alignment: .bottomLeading) {
                if frameImage != nil {
                    Text("拖动选择画面区域 · 双击重置")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(.black.opacity(0.58), in: Capsule())
                        .padding(10)
                        .allowsHitTesting(false)
                }
            }
        }
        .frame(height: 360)
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        }
        .accessibilityIdentifier("edgedeck.recorder.manualCropPreview")
    }

    private var timelineControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Label("预览位置", systemImage: "play.fill")
                    .font(.system(size: 11, weight: .medium))
                    .frame(width: 84, alignment: .leading)
                Slider(value: $playhead, in: 0...max(duration, 0.01))
                    .disabled(loading || loadingError != nil)
                    .accessibilityIdentifier("edgedeck.recorder.manualPlayhead")
                Text(formatTime(playhead))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 64, alignment: .trailing)
            }

            HStack(spacing: 8) {
                Button {
                    keepStart = min(playhead, max(0, keepEnd - 1.0 / 30.0))
                } label: {
                    Label("设为起点", systemImage: "arrowtriangle.backward.to.line")
                }
                .disabled(loading || playhead >= keepEnd)
                .accessibilityIdentifier("edgedeck.recorder.manualSetIn")

                Button {
                    keepEnd = max(playhead, min(duration, keepStart + 1.0 / 30.0))
                } label: {
                    Label("设为终点", systemImage: "arrowtriangle.forward.to.line")
                }
                .disabled(loading || playhead <= keepStart)
                .accessibilityIdentifier("edgedeck.recorder.manualSetOut")

                Spacer(minLength: 8)

                Text("保留 \(formatTime(keepStart)) – \(formatTime(keepEnd))")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("edgedeck.recorder.manualKeepRange")
            }
        }
    }

    private var footer: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                footerStatus
                Spacer(minLength: 8)
                footerActions
            }

            VStack(alignment: .leading, spacing: 8) {
                footerStatus
                HStack {
                    Spacer(minLength: 8)
                    footerActions
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var footerStatus: some View {
        if let loadingError {
            Label(loadingError, systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 11))
                .foregroundStyle(.red)
                .lineLimit(2)
        } else if let previewError {
            Label("预览错误，可重试", systemImage: "exclamationmark.circle.fill")
                .font(.system(size: 10.5))
                .foregroundStyle(.orange)
                .help(previewError)
                .accessibilityIdentifier("edgedeck.recorder.manualPreviewError")
        } else {
            Text("裁切尺寸  \(Int(crop.width)) × \(Int(crop.height)) px")
                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary)
        }
    }

    private var footerActions: some View {
        HStack(spacing: 10) {
            if previewError != nil {
                Button("重试预览") { retryPreview() }
                    .disabled(isLoadingFrame)
                    .accessibilityIdentifier("edgedeck.recorder.retryManualPreviewFooter")
            }

            Button("取消") {
                dismiss()
            }
            .keyboardShortcut(.cancelAction)

            Button {
                guard canExport else { return }
                isExporting = true
                cleanupCenter.clean(source, crop: crop, keep: keepStart...keepEnd)
                isExporting = false
                dismiss()
            } label: {
                Label(isExporting ? "正在生成…" : "生成净版", systemImage: "sparkles.rectangle.stack")
            }
            .buttonStyle(.borderedProminent)
            .disabled(!canExport)
            .keyboardShortcut(.defaultAction)
            .accessibilityIdentifier("edgedeck.recorder.manualExportCleanedVideo")
        }
    }

    private func fittedImageRect(in size: CGSize) -> CGRect {
        guard previewSize.width > 0, previewSize.height > 0 else { return .zero }
        let scale = min(size.width / previewSize.width, size.height / previewSize.height)
        let width = previewSize.width * scale
        let height = previewSize.height * scale
        return CGRect(
            x: (size.width - width) / 2,
            y: (size.height - height) / 2,
            width: width,
            height: height
        )
    }

    private func selectionShade(imageRect: CGRect) -> some View {
        let selected = viewRect(from: selectedRect, in: imageRect)
        return Path { path in
            path.addRect(imageRect)
            path.addRect(selected)
        }
        .fill(Color.black.opacity(0.55), style: FillStyle(eoFill: true))
        .allowsHitTesting(false)
    }

    private func selectionBorder(imageRect: CGRect) -> some View {
        let selected = viewRect(from: selectedRect, in: imageRect)
        return Rectangle()
            .stroke(Color.white, style: StrokeStyle(lineWidth: 2, dash: [7, 4]))
            .frame(width: selected.width, height: selected.height)
            .position(x: selected.midX, y: selected.midY)
            .shadow(color: .black.opacity(0.65), radius: 2, y: 1)
            .allowsHitTesting(false)
    }

    private func viewRect(from normalized: CGRect, in imageRect: CGRect) -> CGRect {
        CGRect(
            x: imageRect.minX + normalized.minX * imageRect.width,
            y: imageRect.minY + normalized.minY * imageRect.height,
            width: normalized.width * imageRect.width,
            height: normalized.height * imageRect.height
        )
    }

    private func selectionGesture(imageRect: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { value in
                guard !imageRect.isEmpty else { return }
                let current = normalizedPoint(value.location, in: imageRect)
                if dragOrigin == nil {
                    dragOrigin = normalizedPoint(value.startLocation, in: imageRect)
                }
                guard let origin = dragOrigin else { return }
                let rect = CGRect(
                    x: min(origin.x, current.x),
                    y: min(origin.y, current.y),
                    width: abs(current.x - origin.x),
                    height: abs(current.y - origin.y)
                )
                if rect.width > 0.015, rect.height > 0.015 {
                    selectedRect = rect
                }
            }
            .onEnded { _ in
                dragOrigin = nil
            }
    }

    private func normalizedPoint(_ point: CGPoint, in imageRect: CGRect) -> CGPoint {
        CGPoint(
            x: min(max((point.x - imageRect.minX) / imageRect.width, 0), 1),
            y: min(max((point.y - imageRect.minY) / imageRect.height, 0), 1)
        )
    }

    private func loadSource() async {
        loading = true
        loadingError = nil
        previewError = nil
        do {
            let meta = try await Self.loadVideoMetadata(at: source)
            duration = meta.seconds
            // Crop coordinates are in the full preferred-transform display space. The preview image
            // below is intentionally downsampled, so its CGImage dimensions must never drive crop.
            frameSize = meta.size
            keepStart = 0
            keepEnd = meta.seconds
            await updateFrame(at: 0, asset: AVURLAsset(url: source))
            guard !Task.isCancelled else { return }
        } catch {
            if !Task.isCancelled {
                loadingError = "无法读取视频：\(error.localizedDescription)"
            }
        }
        loading = false
    }

    private nonisolated static func loadVideoMetadata(at url: URL) async throws -> (seconds: Double, size: CGSize) {
        let asset = AVURLAsset(url: url)
        let time = try await asset.load(.duration)
        let seconds = CMTimeGetSeconds(time)
        guard seconds.isFinite, seconds > 0 else {
            throw ManualCleanupPreviewError.duration
        }
        let tracks = try await asset.loadTracks(withMediaType: .video)
        guard let track = tracks.first else { throw ManualCleanupPreviewError.videoTrack }
        let naturalSize = try await track.load(.naturalSize)
        let transform = try await track.load(.preferredTransform)
        let displayBounds = CGRect(origin: .zero, size: naturalSize).applying(transform).standardized
        let displayWidth = Int(ceil(displayBounds.width))
        let displayHeight = Int(ceil(displayBounds.height))
        guard displayWidth > 1, displayHeight > 1 else {
            throw ManualCleanupPreviewError.videoDimensions
        }
        return (seconds, CGSize(width: displayWidth, height: displayHeight))
    }

    private func scheduleFrame(at seconds: Double) {
        guard seconds.isFinite, duration > 0 else { return }
        frameTask?.cancel()
        frameTask = Task {
            try? await Task.sleep(nanoseconds: 130_000_000)
            guard !Task.isCancelled else { return }
            await updateFrame(at: seconds, asset: AVURLAsset(url: source))
        }
    }

    private func retryPreview() {
        guard duration > 0 else {
            Task { await loadSource() }
            return
        }
        frameTask?.cancel()
        frameTask = Task {
            await updateFrame(at: playhead, asset: AVURLAsset(url: source))
        }
    }

    private func updateFrame(at seconds: Double, asset: AVURLAsset) async {
        guard !Task.isCancelled else { return }
        isLoadingFrame = true
        previewError = nil
        defer {
            if !Task.isCancelled { isLoadingFrame = false }
        }

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1280, height: 1280)
        let requested = min(max(seconds, 0), max(duration, 0))
        let isAtEnd = duration > 0 && requested >= duration - 1.0 / 30.0
        generator.requestedTimeToleranceBefore = .positiveInfinity
        generator.requestedTimeToleranceAfter = isAtEnd ? .zero : .positiveInfinity

        let candidates: [Double] = isAtEnd
            ? [duration, duration - 1.0 / 30.0, duration - 0.1, duration - 0.3, duration - 1.0]
            : [requested]
        var lastError: Error?

        for candidate in candidates {
            guard !Task.isCancelled else { return }
            let time = CMTime(seconds: max(0, candidate), preferredTimescale: 600)
            do {
                let result = try await generator.image(at: time)
                guard !Task.isCancelled else { return }
                frameImage = NSImage(
                    cgImage: result.image,
                    size: NSSize(width: result.image.width, height: result.image.height)
                )
                previewSize = CGSize(width: result.image.width, height: result.image.height)
                previewError = nil
                return
            } catch {
                lastError = error
            }
        }

        if !Task.isCancelled {
            previewError = "无法预览此位置：\(lastError?.localizedDescription ?? "视频帧不可用")"
        }
    }

    private func formatTime(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}

private enum ManualCleanupPreviewError: Error {
    case duration
    case videoTrack
    case videoDimensions

    var localizedDescription: String {
        switch self {
        case .duration: return "视频时长无效。"
        case .videoTrack: return "视频没有可读取的画面轨道。"
        case .videoDimensions: return "无法读取视频画面尺寸。"
        }
    }
}
