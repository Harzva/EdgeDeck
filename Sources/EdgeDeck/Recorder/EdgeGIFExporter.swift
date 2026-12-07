import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum EdgeGIFExportError: LocalizedError, Sendable {
    case unreadableVideo
    case zeroDuration
    case noFramesExtracted
    case destinationCreationFailed
    case finalizeFailed

    public var errorDescription: String? {
        switch self {
        case .unreadableVideo:
            return "无法读取录屏视频文件"
        case .zeroDuration:
            return "视频时长为 0，无法导出 GIF"
        case .noFramesExtracted:
            return "未能从视频中提取到有效画面"
        case .destinationCreationFailed:
            return "无法创建 GIF 输出文件"
        case .finalizeFailed:
            return "写入 GIF 文件失败"
        }
    }
}

/// Pure native AVFoundation + ImageIO animated GIF exporter (zero external ffmpeg dependency).
public enum EdgeGIFExporter {
    public static func exportGIF(
        from videoURL: URL,
        to gifURL: URL? = nil,
        fps: Int = 12,
        maxWidth: Int = 960,
        maxDurationSeconds: Double = 30
    ) async throws -> URL {
        let clampedFPS = min(max(fps, 4), 24)
        let clampedMaxWidth = min(max(maxWidth, 240), 1920)
        let clampedMaxDuration = min(max(maxDurationSeconds, 1.0), 60.0)

        guard FileManager.default.fileExists(atPath: videoURL.path) else {
            throw EdgeGIFExportError.unreadableVideo
        }

        let targetURL = gifURL ?? videoURL.deletingPathExtension().appendingPathExtension("gif")
        let asset = AVURLAsset(url: videoURL)
        let loadedDuration = try await asset.load(.duration)
        let totalSeconds = loadedDuration.seconds
        guard totalSeconds.isFinite, totalSeconds > 0.02 else {
            throw EdgeGIFExportError.zeroDuration
        }

        let effectiveDuration = min(totalSeconds, clampedMaxDuration)
        let frameCount = max(2, min(360, Int((effectiveDuration * Double(clampedFPS)).rounded(.up))))
        let frameDelay = 1.0 / Double(clampedFPS)

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: clampedMaxWidth, height: clampedMaxWidth)
        let tolerance = CMTime(seconds: 0.04, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance

        var cgImages: [CGImage] = []
        cgImages.reserveCapacity(frameCount)

        for idx in 0..<frameCount {
            if Task.isCancelled {
                throw CancellationError()
            }
            let ratio = frameCount > 1 ? Double(idx) / Double(frameCount - 1) : 0
            let seconds = min(max(0, ratio * max(0, effectiveDuration - 0.02)), max(0, totalSeconds - 0.02))
            let cmTime = CMTime(seconds: seconds, preferredTimescale: 600)
            if let result = try? await generator.image(at: cmTime) {
                cgImages.append(result.image)
            }
        }

        guard !cgImages.isEmpty else {
            throw EdgeGIFExportError.noFramesExtracted
        }

        try writeAnimatedGIF(cgImages: cgImages, frameDelay: frameDelay, to: targetURL)
        return targetURL
    }

    private static func writeAnimatedGIF(
        cgImages: [CGImage],
        frameDelay: Double,
        to url: URL
    ) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let fileProperties: CFDictionary = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFLoopCount: 0,
            ],
        ] as CFDictionary

        let frameProperties: CFDictionary = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFUnclampedDelayTime: frameDelay,
                kCGImagePropertyGIFDelayTime: frameDelay,
            ],
        ] as CFDictionary

        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL,
            UTType.gif.identifier as CFString,
            cgImages.count,
            nil
        ) else {
            throw EdgeGIFExportError.destinationCreationFailed
        }

        CGImageDestinationSetProperties(destination, fileProperties)
        for image in cgImages {
            CGImageDestinationAddImage(destination, image, frameProperties)
        }

        guard CGImageDestinationFinalize(destination) else {
            throw EdgeGIFExportError.finalizeFailed
        }
    }
}
