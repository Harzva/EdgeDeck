import AVFoundation
import CoreGraphics
import EdgeDeckCore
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
        maxDurationSeconds: Double = 30,
        paths: EdgeAppPaths = .shared
    ) async throws -> URL {
        let clampedFPS = min(max(fps, 4), 24)
        let clampedMaxWidth = min(max(maxWidth, 240), 1920)
        let clampedMaxDuration = min(max(maxDurationSeconds, 1.0), 60.0)

        try paths.validateMediaStorage()
        guard FileManager.default.fileExists(atPath: videoURL.path) else {
            throw EdgeGIFExportError.unreadableVideo
        }

        let folder = paths.hasMediaLocation ? paths.recordingsDirectory : videoURL.deletingLastPathComponent()
        let stem = videoURL.deletingPathExtension().lastPathComponent
        var targetURL = gifURL ?? folder.appendingPathComponent(stem + ".gif")
        if gifURL == nil {
            var suffix = 2
            while FileManager.default.fileExists(atPath: targetURL.path) {
                targetURL = folder.appendingPathComponent("\(stem)-\(suffix).gif")
                suffix += 1
            }
        }
        let asset = AVURLAsset(url: videoURL)
        let loadedDuration = try await asset.load(.duration)
        let totalSeconds = loadedDuration.seconds
        guard totalSeconds.isFinite, totalSeconds > 0.02 else {
            throw EdgeGIFExportError.zeroDuration
        }

        let effectiveDuration = min(totalSeconds, clampedMaxDuration)
        let frameCount = max(2, min(360, Int((effectiveDuration * Double(clampedFPS)).rounded(.up))))
        let frameDelay = 1.0 / Double(clampedFPS)
        let file = try EdgeRecordingDestination(
            output: targetURL, paths: paths, requiredBytes: Int64(frameCount * clampedMaxWidth * clampedMaxWidth)
        )
        defer { file.discard() }

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: clampedMaxWidth, height: clampedMaxWidth)
        let tolerance = CMTime(seconds: 0.04, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance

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
            file.temporary as CFURL,
            UTType.gif.identifier as CFString,
            frameCount,
            nil
        ) else {
            throw EdgeGIFExportError.destinationCreationFailed
        }

        CGImageDestinationSetProperties(destination, fileProperties)
        // Emit each frame immediately. Keeping all decoded frames can force
        // several gigabytes of swap while exporting a high-resolution clip.
        var lastFrame: CGImage?
        for index in 0..<frameCount {
            try Task.checkCancellation()
            if index % clampedFPS == 0 { try file.validate() }
            let ratio = Double(index) / Double(frameCount - 1)
            let seconds = ratio * max(0, effectiveDuration - 0.02)
            let time = CMTime(seconds: seconds, preferredTimescale: 600)
            do {
                lastFrame = try await generator.image(at: time).image
            } catch {
                try file.validate()
                guard lastFrame != nil else { throw EdgeGIFExportError.noFramesExtracted }
            }
            guard let image = lastFrame else { throw EdgeGIFExportError.noFramesExtracted }
            CGImageDestinationAddImage(destination, image, frameProperties)
        }
        try Task.checkCancellation()
        try file.validate()
        guard CGImageDestinationFinalize(destination) else {
            try file.validate()
            throw EdgeGIFExportError.finalizeFailed
        }
        try file.publish()
        return targetURL
    }
}
