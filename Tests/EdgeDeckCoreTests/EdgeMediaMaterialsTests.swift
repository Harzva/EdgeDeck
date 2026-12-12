import AppKit
import AVFoundation
import Foundation
import XCTest
@testable import EdgeDeckCore

final class EdgeMediaMaterialsTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("edgedeck-media-materials-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
    }

    // MARK: - 1. Browser & WeChat Pasteboard Drop Extraction

    @MainActor
    func testPasteboardExtractorSupportsAllBrowserAndWeChatTypes() {
        let supported = Set(EdgePasteboardDropExtractor.supportedTypes)
        XCTAssertTrue(supported.contains(.URL))
        XCTAssertTrue(supported.contains(.fileURL))
        XCTAssertTrue(supported.contains(.string))
        XCTAssertTrue(supported.contains(.html))
        XCTAssertTrue(supported.contains(NSPasteboard.PasteboardType("public.url")))
        XCTAssertTrue(supported.contains(NSPasteboard.PasteboardType("public.utf8-plain-text")))
        XCTAssertTrue(supported.contains(NSPasteboard.PasteboardType("WebURLsWithTitlesPboardType")))
    }

    @MainActor
    func testPasteboardExtractorParsesWebURLsWithTitlesPboardType() throws {
        let pb = NSPasteboard(name: .init("io.edgedeck.test.weburls.\(UUID().uuidString)"))
        defer { pb.releaseGlobally() }
        pb.clearContents()

        let webURLsType = NSPasteboard.PasteboardType("WebURLsWithTitlesPboardType")
        let payload: [[String]] = [
            ["https://www.bilibili.com/video/BV1xx411c7mD?spm_id_from=333.1007&p=2"],
            ["Swift 6 并发实战指南"],
        ]
        XCTAssertTrue(pb.setPropertyList(payload, forType: webURLsType))
        XCTAssertTrue(EdgePasteboardDropExtractor.canAccept(pb))

        let extracted = EdgePasteboardDropExtractor.extract(from: pb)
        XCTAssertEqual(
            extracted.urls.map(\.absoluteString),
            ["https://www.bilibili.com/video/BV1xx411c7mD?spm_id_from=333.1007&p=2"]
        )
        XCTAssertTrue(
            extracted.strings.contains("Swift 6 并发实战指南\nhttps://www.bilibili.com/video/BV1xx411c7mD?spm_id_from=333.1007&p=2")
        )

        // End-to-end drop into store preserves title, strips tracking params, and classifies as .mediaMaterials.
        let store = EdgePinnedDockStore(
            fileURL: tempRoot.appendingPathComponent("pinned-weburls.json"),
            linksDirectoryURL: tempRoot.appendingPathComponent("PinnedLinks-weburls", isDirectory: true)
        )
        let pinned = store.pin(droppedURLs: extracted.urls, droppedStrings: extracted.strings, side: .left)
        XCTAssertEqual(pinned.count, 1)
        let item = try XCTUnwrap(pinned.first)
        XCTAssertEqual(item.title, "Swift 6 并发实战指南")
        XCTAssertEqual(item.target, "https://www.bilibili.com/video/BV1xx411c7mD?p=2")
        XCTAssertEqual(item.resolvedGroup, .mediaMaterials)
        XCTAssertEqual(item.mediaPlatform, .bilibili)
    }

    @MainActor
    func testPasteboardExtractorParsesHTMLAnchorsAndIgnoresUnsafeSchemes() {
        let pb = NSPasteboard(name: .init("io.edgedeck.test.html.\(UUID().uuidString)"))
        defer { pb.releaseGlobally() }
        pb.clearContents()

        let html = """
        <div>
          <a href="javascript:alert(1)">Bad JS</a>
          <a href="data:text/html,<h1>Hi</h1>">Bad Data</a>
          <a class="link" href="https://www.bilibili.com/video/BV1xx411c7mD?p=1&amp;t=12"><span>B 站</span> 精选视频</a>
        </div>
        """
        XCTAssertTrue(pb.setString(html, forType: .html))
        XCTAssertTrue(EdgePasteboardDropExtractor.canAccept(pb))

        let extracted = EdgePasteboardDropExtractor.extract(from: pb)
        XCTAssertEqual(
            extracted.urls.map(\.absoluteString),
            ["https://www.bilibili.com/video/BV1xx411c7mD?p=1&t=12"]
        )
        XCTAssertTrue(
            extracted.strings.contains("B 站 精选视频\nhttps://www.bilibili.com/video/BV1xx411c7mD?p=1&t=12")
        )
    }

    @MainActor
    func testPasteboardExtractorExtractsEmbeddedURLsFromWeChatAndBilibiliShareText() {
        let pb = NSPasteboard(name: .init("io.edgedeck.test.share.\(UUID().uuidString)"))
        defer { pb.releaseGlobally() }
        pb.clearContents()

        let shareText = "【超实用教程】https://b23.tv/abc123?share_source=copy_web&bbid=999。"
        XCTAssertTrue(pb.setString(shareText, forType: NSPasteboard.PasteboardType("public.utf8-plain-text")))
        XCTAssertTrue(EdgePasteboardDropExtractor.canAccept(pb))

        let extracted = EdgePasteboardDropExtractor.extract(from: pb)
        XCTAssertEqual(extracted.urls.map(\.absoluteString), ["https://b23.tv/abc123?share_source=copy_web&bbid=999"])
        XCTAssertTrue(extracted.strings.contains(shareText))
    }

    // MARK: - 2. Media Material Platform Detection

    func testMediaMaterialPlatformDetectionAndCapabilities() {
        XCTAssertEqual(EdgeMediaMaterialPlatform.detect(urlString: "https://www.bilibili.com/video/BV1xx411c7mD"), .bilibili)
        XCTAssertEqual(EdgeMediaMaterialPlatform.detect(urlString: "https://b23.tv/xyz123"), .bilibili)
        XCTAssertEqual(EdgeMediaMaterialPlatform.detect(urlString: "https://m.bilibili.com/video/BV1xx411c7mD"), .bilibili)

        XCTAssertEqual(EdgeMediaMaterialPlatform.detect(urlString: "https://channels.weixin.qq.com/web/pages/feed?eid=1"), .wechatChannels)
        XCTAssertEqual(EdgeMediaMaterialPlatform.detect(urlString: "https://finder.video.qq.com/251/video"), .wechatChannels)
        XCTAssertEqual(EdgeMediaMaterialPlatform.detect(urlString: "https://mp.weixin.qq.com/s?__biz=MzA3&mid=1"), .wechatArticle)

        XCTAssertEqual(EdgeMediaMaterialPlatform.detect(urlString: "https://www.youtube.com/watch?v=dQw4w9WgXcQ"), .youtube)
        XCTAssertEqual(EdgeMediaMaterialPlatform.detect(urlString: "https://youtu.be/dQw4w9WgXcQ"), .youtube)

        XCTAssertEqual(EdgeMediaMaterialPlatform.detect(urlString: "https://www.xiaohongshu.com/explore/65abc"), .xiaohongshu)
        XCTAssertEqual(EdgeMediaMaterialPlatform.detect(urlString: "https://xhslink.com/a/12345"), .xiaohongshu)

        XCTAssertEqual(EdgeMediaMaterialPlatform.detect(urlString: "https://www.douyin.com/video/7123456"), .douyin)
        XCTAssertEqual(EdgeMediaMaterialPlatform.detect(urlString: "https://v.douyin.com/iABCDEF/"), .douyin)

        XCTAssertNil(EdgeMediaMaterialPlatform.detect(urlString: "https://docs.example.org/guide"))
        XCTAssertNil(EdgeMediaMaterialPlatform.detect(urlString: "javascript:alert(1)"))

        XCTAssertEqual(EdgeMediaMaterialPlatform.bilibili.displayName, "B 站")
        XCTAssertEqual(EdgeMediaMaterialPlatform.wechatChannels.displayName, "微信视频号")
        XCTAssertEqual(EdgeMediaMaterialPlatform.wechatArticle.displayName, "微信公众号")
        XCTAssertEqual(EdgeMediaMaterialPlatform.youtube.displayName, "YouTube")
        XCTAssertEqual(EdgeMediaMaterialPlatform.xiaohongshu.displayName, "小红书")
        XCTAssertEqual(EdgeMediaMaterialPlatform.douyin.displayName, "抖音")

        XCTAssertTrue(EdgeMediaMaterialPlatform.bilibili.supportsDirectDownload)
        XCTAssertTrue(EdgeMediaMaterialPlatform.youtube.supportsDirectDownload)
        XCTAssertFalse(EdgeMediaMaterialPlatform.wechatChannels.supportsDirectDownload)
        XCTAssertFalse(EdgeMediaMaterialPlatform.wechatArticle.supportsDirectDownload)

        XCTAssertTrue(EdgeMediaMaterialPlatform.wechatChannels.prefersWindowRecording)
        XCTAssertTrue(EdgeMediaMaterialPlatform.wechatArticle.prefersWindowRecording)
        XCTAssertFalse(EdgeMediaMaterialPlatform.bilibili.prefersWindowRecording)
        XCTAssertFalse(EdgeMediaMaterialPlatform.youtube.prefersWindowRecording)
    }

    // MARK: - 3. 「自媒体素材」Group Classification & Tracking Param Stripping

    @MainActor
    func testPinAutoClassifiedStringClassifiesBilibiliAndWeChatChannelsIntoMediaMaterials() throws {
        XCTAssertEqual(EdgePinnedGroup.mediaMaterials.displayName, "自媒体素材")
        XCTAssertEqual(EdgePinnedGroup.mediaMaterials.symbolName, "play.rectangle.on.rectangle")

        let store = EdgePinnedDockStore(
            fileURL: tempRoot.appendingPathComponent("pinned.json"),
            linksDirectoryURL: tempRoot.appendingPathComponent("PinnedLinks", isDirectory: true)
        )

        let biliShare = "【从零构建 macOS 悬浮面板】https://www.bilibili.com/video/BV1xx411c7mD?spm_id_from=333.1007&vd_source=deadbeef&share_source=copy_web&share_medium=iphone&bbid=XY123&ts=1700000000&p=2&t=45"
        let biliItem = try XCTUnwrap(store.pinAutoClassifiedString(biliShare, side: .left))
        XCTAssertEqual(biliItem.kind, .webURL)
        XCTAssertEqual(biliItem.title, "从零构建 macOS 悬浮面板")
        XCTAssertEqual(biliItem.resolvedGroup, .mediaMaterials)
        XCTAssertEqual(biliItem.mediaPlatform, .bilibili)

        let biliComponents = try XCTUnwrap(URLComponents(string: biliItem.target))
        let biliQueryNames = Set((biliComponents.queryItems ?? []).map(\.name))
        XCTAssertEqual(biliQueryNames, ["p", "t"])
        XCTAssertEqual(biliComponents.queryItems?.first { $0.name == "p" }?.value, "2")
        XCTAssertEqual(biliComponents.queryItems?.first { $0.name == "t" }?.value, "45")

        let b23Share = "【精选短链】https://b23.tv/short99?share_source=copy_web&share_medium=iphone&bbid=AA&ts=12345"
        let b23Item = try XCTUnwrap(store.pinAutoClassifiedString(b23Share, side: .left))
        XCTAssertEqual(b23Item.title, "精选短链")
        XCTAssertEqual(b23Item.target, "https://b23.tv/short99")
        XCTAssertEqual(b23Item.resolvedGroup, .mediaMaterials)
        XCTAssertEqual(b23Item.mediaPlatform, .bilibili)

        let channelURL = "https://channels.weixin.qq.com/web/pages/feed?eid=export987&scene=21&chksm=abc#rd"
        let channelItem = try XCTUnwrap(store.pinAutoClassifiedString(channelURL, side: .left))
        XCTAssertEqual(channelItem.kind, .webURL)
        XCTAssertEqual(channelItem.title, "微信视频号")
        XCTAssertEqual(channelItem.resolvedGroup, .mediaMaterials)
        XCTAssertEqual(channelItem.mediaPlatform, .wechatChannels)
        XCTAssertTrue(channelItem.target.contains("eid=export987"))
        XCTAssertFalse(channelItem.target.contains("scene="))
        XCTAssertFalse(channelItem.target.contains("chksm="))

        // EdgePinnedFilter.web must include .mediaMaterials items.
        let webFiltered = store.groupedItems(for: .left, sortMode: .manual, filter: .web, query: "")
        XCTAssertEqual(webFiltered.map(\.group), [.mediaMaterials])
        XCTAssertEqual(webFiltered.first?.items.count, 3)

        // Query by platform displayName ("B 站") matches Bilibili items.
        let biliFiltered = store.groupedItems(for: .left, sortMode: .manual, filter: .all, query: "B 站")
        XCTAssertEqual(biliFiltered.first?.items.count, 2)
    }

    // MARK: - 4. Media Downloads Directory & yt-dlp Argument Builder / Execution

    func testEnsureCoreDirectoriesCreatesMediaDownloadsDirectory() throws {
        let paths = EdgeAppPaths(baseURL: tempRoot.appendingPathComponent("EdgeDeckData", isDirectory: true), homeDirectoryURL: tempRoot)
        try paths.ensureCoreDirectories()

        var isDir: ObjCBool = false
        XCTAssertEqual(paths.mediaDownloadsDirectory.lastPathComponent, "MediaDownloads")
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.mediaDownloadsDirectory.path, isDirectory: &isDir))
        XCTAssertTrue(isDir.boolValue)
    }

    func testBuildYTDLPArgumentsIncludesDoubleDashSeparatorAndExpectedTemplate() throws {
        let outDir = tempRoot.appendingPathComponent("MediaDownloads", isDirectory: true)
        let targetURL = "https://www.bilibili.com/video/BV1xx411c7mD?p=2"
        let args = EdgeMediaDownloader.buildYTDLPArguments(
            urlString: targetURL,
            outputDirectory: outDir,
            ffmpegPath: "/opt/homebrew/bin/ffmpeg"
        )

        let expectedTemplate = outDir.standardizedFileURL
            .appendingPathComponent("%(title).60s [%(id)s].%(ext)s", isDirectory: false)
            .path

        XCTAssertTrue(args.contains("--no-playlist"))
        XCTAssertTrue(args.contains("--no-simulate"))
        XCTAssertEqual(args.firstIndex(of: "--merge-output-format").map { args[$0 + 1] }, "mp4")
        XCTAssertEqual(
            args.firstIndex(of: "-f").map { args[$0 + 1] },
            "bv[ext=mp4][vcodec^=avc]+ba[ext=m4a]/b[ext=mp4][vcodec^=avc]/bv*+ba/b"
        )
        XCTAssertEqual(args.firstIndex(of: "-o").map { args[$0 + 1] }, expectedTemplate)
        XCTAssertEqual(args.firstIndex(of: "--ffmpeg-location").map { args[$0 + 1] }, "/opt/homebrew/bin")
        XCTAssertEqual(args.firstIndex(of: "--print").map { args[$0 + 1] }, "after_move:filepath")
        XCTAssertTrue(args.contains("--newline"))

        let separatorIndex = try XCTUnwrap(args.firstIndex(of: "--"))
        XCTAssertEqual(separatorIndex, args.count - 2)
        XCTAssertEqual(args.last, targetURL)

        let argsWithoutFFmpeg = EdgeMediaDownloader.buildYTDLPArguments(
            urlString: targetURL,
            outputDirectory: outDir,
            ffmpegPath: nil
        )
        XCTAssertFalse(argsWithoutFFmpeg.contains("--ffmpeg-location"))
        XCTAssertEqual(
            argsWithoutFFmpeg.firstIndex(of: "-f").map { argsWithoutFFmpeg[$0 + 1] },
            "b[ext=mp4][vcodec^=avc]/b[ext=mp4]"
        )
        XCTAssertEqual(argsWithoutFFmpeg.suffix(2), ["--", targetURL])
    }

    func testProgressLineParsing() {
        XCTAssertEqual(
            EdgeMediaDownloader.parseProgressText(from: "[download]  42.3% of   18.42MiB at    3.21MiB/s ETA 00:03"),
            "下载中 42.3%"
        )
        XCTAssertEqual(
            EdgeMediaDownloader.parseProgressText(from: "[Merger] Merging formats into \"video.mp4\""),
            "正在合并音视频…"
        )
        XCTAssertNil(EdgeMediaDownloader.parseProgressText(from: "[bilibili] Extracting URL"))
    }

    @MainActor
    func testDownloaderReportsMissingYTDLPClearly() {
        let downloader = EdgeMediaDownloader(ytdlpLocator: { nil }, ffmpegLocator: { nil })
        let id = UUID()
        downloader.download(
            itemID: id,
            urlString: "https://www.bilibili.com/video/BV1xx411c7mD",
            outputDirectory: tempRoot
        )
        XCTAssertEqual(
            downloader.statesByItemID[id],
            .failed(message: "未检测到 yt-dlp，可执行 brew install yt-dlp 后重试")
        )
    }

    @MainActor
    func testDownloaderSavesVerifiedVideoWithoutReplacingOlderFile() async throws {
        let fixture = tempRoot.appendingPathComponent("video-fixture.mp4")
        try await writeVideoFixture(to: fixture)
        let outDir = tempRoot.appendingPathComponent("Out", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let legacyFile = outDir.appendingPathComponent("Demo [BV1xx411c7mD].mp4")
        let legacyData = Data("older file".utf8)
        try legacyData.write(to: legacyFile)

        let state = try await runFixtureDownload(fixture: fixture, outputDirectory: outDir)
        let newVideo = outDir.appendingPathComponent("Demo [BV1xx411c7mD] (2).mp4")
        XCTAssertEqual(state, .completed(filePath: newVideo.path))
        XCTAssertEqual(try Data(contentsOf: newVideo), try Data(contentsOf: fixture))
        XCTAssertEqual(try Data(contentsOf: legacyFile), legacyData)
    }

    @MainActor
    func testDownloaderRejectsAudioOnlyMP4EvenWhenProcessSucceeds() async throws {
        let fixture = tempRoot.appendingPathComponent("audio-fixture.m4a")
        try writeAudioFixture(to: fixture)
        let outDir = tempRoot.appendingPathComponent("Out", isDirectory: true)

        let state = try await runFixtureDownload(fixture: fixture, outputDirectory: outDir)
        XCTAssertEqual(state, .failed(message: "下载结果缺少视频轨道，请重试"))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: outDir.path), [])
    }

    private func writeAudioFixture(to fixture: URL) throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
        let audio = try AVAudioFile(forWriting: fixture, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: format.channelCount,
        ])
        let silence = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_410))
        silence.frameLength = silence.frameCapacity
        silence.floatChannelData?[0].initialize(repeating: 0, count: Int(silence.frameLength))
        try audio.write(from: silence)
    }

    @MainActor
    private func runFixtureDownload(
        fixture: URL,
        outputDirectory: URL
    ) async throws -> EdgeMediaDownloader.DownloadState {
        let fakeScript = tempRoot.appendingPathComponent("fake-yt-dlp.sh")
        let scriptBody = """
        #!/bin/sh
        set -eu
        while [ "$1" != "-o" ]; do shift; done
        output_dir=$(dirname "$2")
        output="$output_dir/Demo [BV1xx411c7mD].mp4"
        echo "[download]  50.0% of 10.00MiB"
        cp "\(fixture.path)" "$output"
        echo "$output"
        """
        try Data(scriptBody.utf8).write(to: fakeScript)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeScript.path)

        let downloader = EdgeMediaDownloader(
            paths: EdgeAppPaths(baseURL: tempRoot, homeDirectoryURL: tempRoot),
            ytdlpLocator: { fakeScript.path },
            ffmpegLocator: { nil }
        )
        let itemID = UUID()
        downloader.download(
            itemID: itemID,
            urlString: "https://www.bilibili.com/video/BV1xx411c7mD",
            outputDirectory: outputDirectory
        )

        let deadline = Date().addingTimeInterval(5.0)
        while Date() < deadline {
            if case .downloading = downloader.state(for: itemID) {
                try await Task.sleep(for: .milliseconds(30))
            } else {
                break
            }
        }

        return downloader.state(for: itemID)
    }

    @MainActor
    private func writeVideoFixture(to url: URL) async throws {
        let side = 32
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: side,
            AVVideoHeightKey: side,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: side,
            kCVPixelBufferHeightKey as String: side,
        ])
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        let pool = try XCTUnwrap(adaptor.pixelBufferPool)
        var pixelBuffer: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixelBuffer), kCVReturnSuccess)
        let frame = try XCTUnwrap(pixelBuffer)
        CVPixelBufferLockBaseAddress(frame, [])
        if let base = CVPixelBufferGetBaseAddress(frame) {
            memset(base, 0x80, CVPixelBufferGetDataSize(frame))
        }
        CVPixelBufferUnlockBaseAddress(frame, [])
        XCTAssertTrue(adaptor.append(frame, withPresentationTime: .zero))
        XCTAssertTrue(adaptor.append(frame, withPresentationTime: CMTime(value: 1, timescale: 30)))
        input.markAsFinished()
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed)
    }
}
