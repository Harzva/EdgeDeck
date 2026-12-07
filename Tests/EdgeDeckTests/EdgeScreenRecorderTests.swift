import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation
import AppKit
import ImageIO
import XCTest
@testable import EdgeDeck

final class EdgeScreenRecorderTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("edgedeck-rec-ui-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
        tempRoot = nil
    }

    func testNativeGIFExporterConvertsSyntheticMP4ToAnimatedGIF() async throws {
        let mp4URL = tempRoot.appendingPathComponent("sample.mp4", isDirectory: false)
        try makeSyntheticMP4(at: mp4URL, width: 160, height: 120, frameCount: 6, fps: 6)

        let gifURL = try await EdgeGIFExporter.exportGIF(from: mp4URL, fps: 8, maxWidth: 160)
        XCTAssertTrue(FileManager.default.fileExists(atPath: gifURL.path))

        let data = try Data(contentsOf: gifURL)
        let header = String(decoding: data.prefix(6), as: UTF8.self)
        XCTAssertTrue(header == "GIF89a" || header == "GIF87a", "Unexpected GIF header: \(header)")

        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        XCTAssertGreaterThanOrEqual(CGImageSourceGetCount(source), 2)
    }

    @MainActor
    func testMediaThumbnailCacheExtractsImageFromMP4AndGIF() async throws {
        let mp4URL = tempRoot.appendingPathComponent("thumb.mp4", isDirectory: false)
        try makeSyntheticMP4(at: mp4URL, width: 160, height: 120, frameCount: 6, fps: 6)
        let gifURL = try await EdgeGIFExporter.exportGIF(from: mp4URL, fps: 8, maxWidth: 160)

        let mp4Thumb = await EdgeMediaThumbnailCache.shared.thumbnail(for: mp4URL, maxPixelSize: 120)
        XCTAssertNotNil(mp4Thumb)
        XCTAssertGreaterThan(mp4Thumb?.size.width ?? 0, 0)
        let gifThumb = await EdgeMediaThumbnailCache.shared.thumbnail(for: gifURL, maxPixelSize: 120)
        XCTAssertNotNil(gifThumb)
        XCTAssertGreaterThan(gifThumb?.size.width ?? 0, 0)
    }

    @MainActor
    func testWeChatIndependentWindowFilterPreservesZOrder() {
        func win(_ id: CGWindowID, _ app: String, _ bundle: String?, z: Int) -> EdgeRecordableWindow {
            EdgeRecordableWindow(
                windowID: id, pid: 1, appName: app, bundleIdentifier: bundle,
                windowTitle: "w\(id)", frame: CGRect(x: 0, y: 0, width: 400, height: 300), zIndex: z
            )
        }
        let input = [
            win(1, "Safari", "com.apple.Safari", z: 0),
            win(2, "WeChat", "com.tencent.xinWeChat", z: 5),
            win(3, "微信", nil, z: 1),
            win(4, "wechat helper", nil, z: 3),
            win(5, "Finder", "com.apple.finder", z: 2)
        ]
        let result = EdgeWorkspaceDockView.filterWeChatWindows(input)
        XCTAssertEqual(result.map(\.windowID), [3, 4, 2])
    }

    @MainActor
    func testFrontmostZOrderWindowWinsHitTest() {
        let back = EdgeRecordableWindow(windowID: 1, pid: 1, appName: "A", windowTitle: "back", frame: CGRect(x: 0, y: 0, width: 800, height: 600), zIndex: 5)
        let front = EdgeRecordableWindow(windowID: 2, pid: 2, appName: "B", windowTitle: "front", frame: CGRect(x: 100, y: 100, width: 300, height: 300), zIndex: 1)
        // Array order deliberately puts the back window first.
        let hit = EdgeWindowPickerOverlayController.frontmostWindow(at: CGPoint(x: 150, y: 150), in: [back, front])
        XCTAssertEqual(hit?.windowID, 2)
        let outside = EdgeWindowPickerOverlayController.frontmostWindow(at: CGPoint(x: 700, y: 500), in: [back, front])
        XCTAssertEqual(outside?.windowID, 1)
        XCTAssertNil(EdgeWindowPickerOverlayController.frontmostWindow(at: CGPoint(x: 900, y: 900), in: [back, front]))
    }

    @MainActor
    func testDisplayLocalRectFlipsYToTopLeftOrigin() {
        // View rect (bottom-left origin) 100,50 200x100 on a 1000pt-tall display -> top-left y = 1000-150 = 850.
        let r = EdgeWindowPickerOverlayController.displayLocalRect(fromViewRect: CGRect(x: 100, y: 50, width: 200, height: 100), viewHeight: 1000)
        XCTAssertEqual(r, CGRect(x: 100, y: 850, width: 200, height: 100))
    }

    func testFinderDesktopBackgroundFilter() {
        let screen = [CGRect(x: 0, y: 0, width: 1440, height: 900)]
        XCTAssertTrue(EdgeScreenRecorderEngine.isFinderDesktopBackgroundWindow(appName: "访达", bundleIdentifier: nil, windowTitle: "", frame: screen[0], screenFrames: screen))
        XCTAssertFalse(EdgeScreenRecorderEngine.isFinderDesktopBackgroundWindow(appName: "Finder", bundleIdentifier: nil, windowTitle: "Docs", frame: screen[0], screenFrames: screen))
    }

    private func makeSyntheticMP4(
        at url: URL,
        width: Int,
        height: Int,
        frameCount: Int,
        fps: Int32
    ) throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
            ]
        )
        XCTAssertTrue(writer.canAdd(input))
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)

        for idx in 0..<frameCount {
            while !input.isReadyForMoreMediaData {
                Thread.sleep(forTimeInterval: 0.005)
            }
            var buffer: CVPixelBuffer?
            let attrs: CFDictionary = [
                kCVPixelBufferCGImageCompatibilityKey: true,
                kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            ] as CFDictionary
            let status = CVPixelBufferCreate(
                kCFAllocatorDefault,
                width,
                height,
                kCVPixelFormatType_32BGRA,
                attrs,
                &buffer
            )
            XCTAssertEqual(status, kCVReturnSuccess)
            let pb = try XCTUnwrap(buffer)
            CVPixelBufferLockBaseAddress(pb, [])
            if let base = CVPixelBufferGetBaseAddress(pb) {
                let bytesPerRow = CVPixelBufferGetBytesPerRow(pb)
                memset(base, Int32((idx * 40) % 255), bytesPerRow * height)
            }
            CVPixelBufferUnlockBaseAddress(pb, [])
            let pts = CMTime(value: Int64(idx), timescale: fps)
            XCTAssertTrue(adaptor.append(pb, withPresentationTime: pts))
        }

        input.markAsFinished()
        let sem = DispatchSemaphore(value: 0)
        writer.finishWriting {
            sem.signal()
        }
        sem.wait()
        XCTAssertEqual(writer.status, .completed)
    }
}
