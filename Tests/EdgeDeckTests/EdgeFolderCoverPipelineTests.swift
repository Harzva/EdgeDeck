import AppKit
import CoreGraphics
import EdgeDeckCore
import XCTest
@testable import EdgeDeck

@MainActor
final class EdgeFolderCoverPipelineTests: XCTestCase {
    private var tempRoot: URL!
    private var memoryRegistry: EdgeMemoryRegistry!
    private var store: EdgeFolderCoverStore!

    override func setUp() async throws {
        // XCTestCase has no custom asynchronous setup; keep fixture creation on the main actor.
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("edgedeck-folder-cover-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        memoryRegistry = EdgeMemoryRegistry()
        store = EdgeFolderCoverStore(memoryRegistry: memoryRegistry)
    }

    override func tearDown() async throws {
        store?.cancelAllInFlight()
        store?.purgeBitmaps()
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
        store = nil
        memoryRegistry = nil
    }

    // MARK: - Helpers

    private func makeDirectory(_ name: String) throws -> URL {
        let dir = tempRoot.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writeTextFile(_ content: String = "sample", to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data(content.utf8).write(to: url, options: .atomic)
    }

    private func makePNGData(width: Int, height: Int, color: NSColor) throws -> Data {
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .calibratedRGB,
            bytesPerRow: width * 4,
            bitsPerPixel: 32
        ) else {
            throw NSError(domain: "EdgeFolderCoverPipelineTests", code: 1)
        }
        NSGraphicsContext.saveGraphicsState()
        if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = ctx
            color.setFill()
            NSRect(x: 0, y: 0, width: width, height: height).fill()
            ctx.flushGraphics()
        }
        NSGraphicsContext.restoreGraphicsState()
        guard let data = rep.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "EdgeFolderCoverPipelineTests", code: 2)
        }
        return data
    }

    private func writePNG(
        to url: URL,
        width: Int,
        height: Int,
        color: NSColor,
        modificationDate: Date? = nil
    ) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let data = try makePNGData(width: width, height: height, color: color)
        try data.write(to: url, options: .atomic)
        if let modificationDate {
            try FileManager.default.setAttributes([.modificationDate: modificationDate], ofItemAtPath: url.path)
        }
    }

    private func extractCGImage(from image: NSImage) -> CGImage? {
        var rect = NSRect(origin: .zero, size: image.size)
        return image.cgImage(forProposedRect: &rect, context: nil, hints: nil)
    }

    private func sampleCenterRGB(of image: NSImage) -> (r: UInt8, g: UInt8, b: UInt8)? {
        guard let cg = extractCGImage(from: image) else { return nil }
        let rep = NSBitmapImageRep(cgImage: cg)
        guard let color = rep.colorAt(x: cg.width / 2, y: cg.height / 2)?.usingColorSpace(.sRGB) else {
            return nil
        }
        return (
            UInt8((color.redComponent * 255).rounded()),
            UInt8((color.greenComponent * 255).rounded()),
            UInt8((color.blueComponent * 255).rounded())
        )
    }

    // MARK: - Semantic Modes

    func testEmptyFolderReturnsEmptySemanticDigestAndZeroThumbnails() async throws {
        let dir = try makeDirectory("empty-dir")

        let snapshot = await store.loadCover(for: dir.path)

        XCTAssertEqual(snapshot.digest.itemCount, 0)
        XCTAssertFalse(snapshot.digest.isCountCapped)
        XCTAssertEqual(snapshot.digest.subfolderCount, 0)
        XCTAssertEqual(snapshot.digest.semanticKind, .empty)
        XCTAssertEqual(snapshot.digest.summaryLabel, "空目录")
        XCTAssertEqual(snapshot.digest.badgeCountText, "0")
        XCTAssertTrue(snapshot.thumbnails.isEmpty)
        XCTAssertFalse(snapshot.isVisualMediaMode)
    }

    func testSubfoldersOnlyFolderReturnsCountAndZeroThumbnails() async throws {
        let dir = try makeDirectory("subfolders-only")
        for idx in 1...4 {
            try FileManager.default.createDirectory(
                at: dir.appendingPathComponent("Sub\(idx)", isDirectory: true),
                withIntermediateDirectories: true
            )
        }
        // Hidden dotfiles must be skipped.
        try writeTextFile("hidden", to: dir.appendingPathComponent(".DS_Store"))

        let snapshot = await store.loadCover(for: dir.path)

        XCTAssertEqual(snapshot.digest.itemCount, 4)
        XCTAssertFalse(snapshot.digest.isCountCapped)
        XCTAssertEqual(snapshot.digest.subfolderCount, 4)
        XCTAssertEqual(snapshot.digest.semanticKind, .subfoldersOnly(count: 4))
        XCTAssertEqual(snapshot.digest.summaryLabel, "4 个子目录")
        XCTAssertEqual(snapshot.digest.badgeCountText, "4")
        XCTAssertTrue(snapshot.thumbnails.isEmpty)
        XCTAssertFalse(snapshot.isVisualMediaMode)
    }

    func testPureDocsAndCodeFolderReturnsTopTwoExtensionsAndZeroThumbnails() async throws {
        let dir = try makeDirectory("docs-code")
        for idx in 1...5 {
            try writeTextFile("doc \(idx)", to: dir.appendingPathComponent("report-\(idx).docx"))
        }
        for idx in 1...3 {
            try writeTextFile("struct S\(idx) {}", to: dir.appendingPathComponent("file-\(idx).swift"))
        }
        try writeTextFile("# Notes", to: dir.appendingPathComponent("notes.md"))

        let snapshot = await store.loadCover(for: dir.path)

        XCTAssertEqual(snapshot.digest.itemCount, 9)
        XCTAssertFalse(snapshot.digest.isCountCapped)
        XCTAssertEqual(snapshot.digest.subfolderCount, 0)
        XCTAssertEqual(snapshot.digest.semanticKind, .documents(extensions: [".docx", ".swift"]))
        XCTAssertEqual(snapshot.digest.summaryLabel, "9 项 · .docx / .swift")
        XCTAssertEqual(snapshot.digest.badgeCountText, "9")
        XCTAssertTrue(snapshot.digest.previewPaths.isEmpty)
        XCTAssertTrue(snapshot.thumbnails.isEmpty)
        XCTAssertFalse(snapshot.isVisualMediaMode)
    }

    func testCloudPlaceholderFolderSkipsDecodingAndReturnsCloudSemanticKind() async throws {
        let dir = try makeDirectory("icloud-placeholders")
        try writeTextFile("placeholder-1", to: dir.appendingPathComponent("poster.png.icloud"))
        try writeTextFile("placeholder-2", to: dir.appendingPathComponent("clip.mov.icloud"))

        let snapshot = await store.loadCover(for: dir.path)

        XCTAssertEqual(snapshot.digest.itemCount, 2)
        XCTAssertEqual(snapshot.digest.semanticKind, .cloudPlaceholder)
        XCTAssertEqual(snapshot.digest.summaryLabel, "iCloud 云端")
        XCTAssertTrue(snapshot.digest.previewPaths.isEmpty)
        XCTAssertTrue(snapshot.thumbnails.isEmpty)
        XCTAssertFalse(snapshot.isVisualMediaMode)
    }

    // MARK: - Visual Media Mode (1 / 2 / 3 Thumbnails, <= 96px CPU sRGB)

    func testOneTwoAndThreeImageFoldersProduceDownsampledCPUsRGBThumbnails() async throws {
        let cases: [(name: String, imageCount: Int, expectedThumbs: Int)] = [
            ("one-image", 1, 1),
            ("two-images", 2, 2),
            ("three-images", 3, 3),
            ("five-images", 5, 3),
        ]

        let colors: [NSColor] = [.systemRed, .systemGreen, .systemBlue, .systemOrange, .systemPurple]

        for testCase in cases {
            let dir = try makeDirectory(testCase.name)
            for idx in 0..<testCase.imageCount {
                let imageURL = dir.appendingPathComponent("img-\(idx).png")
                try writePNG(
                    to: imageURL,
                    width: 640,
                    height: 360,
                    color: colors[idx % colors.count],
                    modificationDate: Date(timeIntervalSince1970: 1_700_000_000 + Double(idx * 10))
                )
            }

            let snapshot = await store.loadCover(for: dir.path)

            XCTAssertEqual(snapshot.digest.itemCount, testCase.imageCount, "Folder \(testCase.name)")
            XCTAssertEqual(snapshot.digest.previewPaths.count, testCase.expectedThumbs, "Folder \(testCase.name)")
            XCTAssertEqual(snapshot.digest.previewMtimes.count, testCase.expectedThumbs, "Folder \(testCase.name)")
            XCTAssertEqual(snapshot.thumbnails.count, testCase.expectedThumbs, "Folder \(testCase.name)")
            XCTAssertTrue(snapshot.isVisualMediaMode, "Folder \(testCase.name)")

            for thumb in snapshot.thumbnails {
                let cg = try XCTUnwrap(extractCGImage(from: thumb))
                XCTAssertLessThanOrEqual(cg.width, EdgeFolderCoverStore.maxThumbnailPixelSize)
                XCTAssertLessThanOrEqual(cg.height, EdgeFolderCoverStore.maxThumbnailPixelSize)
                XCTAssertEqual(cg.colorSpace?.name, CGColorSpace.sRGB)
                XCTAssertGreaterThan(cg.width, 0)
                XCTAssertGreaterThan(cg.height, 0)
            }
        }
    }

    func testLocalImagesTakePriorityOverSecondaryMedia() async throws {
        let dir = try makeDirectory("image-priority")
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)

        // Older images
        for idx in 1...3 {
            try writePNG(
                to: dir.appendingPathComponent("photo-\(idx).png"),
                width: 200,
                height: 200,
                color: .systemTeal,
                modificationDate: baseDate.addingTimeInterval(Double(idx))
            )
        }
        // Newer PDF file (must NOT displace the 3 local images)
        let pdfURL = dir.appendingPathComponent("newer.pdf")
        try writeTextFile("%PDF-1.4\n%%EOF\n", to: pdfURL)
        try FileManager.default.setAttributes(
            [.modificationDate: baseDate.addingTimeInterval(500)],
            ofItemAtPath: pdfURL.path
        )

        let snapshot = await store.loadCover(for: dir.path)

        XCTAssertEqual(snapshot.thumbnails.count, 3)
        XCTAssertEqual(snapshot.digest.previewPaths.count, 3)
        for path in snapshot.digest.previewPaths {
            XCTAssertTrue(path.hasSuffix(".png"), "Expected image priority over PDF, got \(path)")
        }
    }

    // MARK: - Bounded Enumeration & Stress Test

    func testOverOneHundredFilesFolderSetsCountCappedAnd99PlusBadge() async throws {
        let dir = try makeDirectory("over-100")
        for idx in 1...125 {
            let fileURL = dir.appendingPathComponent(String(format: "doc-%03d.txt", idx))
            FileManager.default.createFile(atPath: fileURL.path, contents: Data("x".utf8))
        }

        let snapshot = await store.loadCover(for: dir.path)

        XCTAssertEqual(snapshot.digest.itemCount, 100)
        XCTAssertTrue(snapshot.digest.isCountCapped)
        XCTAssertEqual(snapshot.digest.badgeCountText, "99+")
        XCTAssertTrue(snapshot.thumbnails.isEmpty)
    }

    func testTwoThousandFileStressTestCompletesUnder50ms() async throws {
        let dir = try makeDirectory("stress-2100")
        let fm = FileManager.default
        let payload = Data("a".utf8)
        for idx in 0..<2100 {
            let path = dir.appendingPathComponent(String(format: "f-%04d.txt", idx)).path
            fm.createFile(atPath: path, contents: payload)
        }

        let start = CFAbsoluteTimeGetCurrent()
        let snapshot = await store.loadCover(for: dir.path)
        let elapsedSeconds = CFAbsoluteTimeGetCurrent() - start

        XCTAssertEqual(snapshot.digest.itemCount, 100)
        XCTAssertTrue(snapshot.digest.isCountCapped)
        XCTAssertEqual(snapshot.digest.badgeCountText, "99+")
        XCTAssertTrue(snapshot.thumbnails.isEmpty)
        XCTAssertLessThan(
            elapsedSeconds,
            0.05,
            "Bounded 100-item enumerator on 2,100 files took \(String(format: "%.2f", elapsedSeconds * 1000))ms (limit: 50ms)"
        )
    }

    // MARK: - Symlinks & Broken Links

    func testBrokenSymlinkAndMissingPathDegradeGracefully() async throws {
        let missingTarget = tempRoot.appendingPathComponent("deleted-target", isDirectory: true)
        let brokenSymlink = tempRoot.appendingPathComponent("broken-link")
        try FileManager.default.createSymbolicLink(at: brokenSymlink, withDestinationURL: missingTarget)

        let brokenSnapshot = await store.loadCover(for: brokenSymlink.path)
        XCTAssertEqual(brokenSnapshot.digest.semanticKind, .brokenLink)
        XCTAssertEqual(brokenSnapshot.digest.summaryLabel, "目录已失效")
        XCTAssertEqual(brokenSnapshot.digest.itemCount, 0)
        XCTAssertTrue(brokenSnapshot.thumbnails.isEmpty)
        XCTAssertFalse(brokenSnapshot.isVisualMediaMode)

        // Regular file passed as folderPath must also degrade cleanly to .brokenLink.
        let regularFile = tempRoot.appendingPathComponent("plain.txt")
        try writeTextFile("not a folder", to: regularFile)
        let fileSnapshot = await store.loadCover(for: regularFile.path)
        XCTAssertEqual(fileSnapshot.digest.semanticKind, .brokenLink)
        XCTAssertEqual(fileSnapshot.digest.summaryLabel, "目录已失效")
    }

    func testValidSymlinkResolvesTargetFolderAndDecodesThumbnails() async throws {
        let realDir = try makeDirectory("real-target-dir")
        try writePNG(
            to: realDir.appendingPathComponent("hero.png"),
            width: 240,
            height: 240,
            color: .systemIndigo
        )
        let symlink = tempRoot.appendingPathComponent("linked-folder")
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: realDir)

        let snapshot = await store.loadCover(for: symlink.path)

        XCTAssertEqual(
            snapshot.digest.resolvedPath,
            realDir.standardizedFileURL.resolvingSymlinksInPath().path
        )
        XCTAssertEqual(snapshot.digest.itemCount, 1)
        XCTAssertEqual(snapshot.thumbnails.count, 1)
        XCTAssertTrue(snapshot.isVisualMediaMode)
    }

    // MARK: - In-Place Overwrite mtime Invalidation & Cache Hit

    func testInPlaceImageOverwriteInvalidatesCachedThumbnailViaFileMtime() async throws {
        let dir = try makeDirectory("inplace-mtime")
        let imageURL = dir.appendingPathComponent("cover.png")
        let initialTime = Date(timeIntervalSince1970: 1_700_000_000)

        try writePNG(
            to: imageURL,
            width: 160,
            height: 160,
            color: NSColor(calibratedRed: 0.95, green: 0.05, blue: 0.05, alpha: 1.0),
            modificationDate: initialTime
        )
        let dirAttrs = try FileManager.default.attributesOfItem(atPath: dir.path)
        let originalDirMtime = try XCTUnwrap(dirAttrs[.modificationDate] as? Date)

        let snap1 = await store.loadCover(for: dir.path)
        XCTAssertEqual(snap1.thumbnails.count, 1)
        let rgb1 = try XCTUnwrap(sampleCenterRGB(of: snap1.thumbnails[0]))
        XCTAssertGreaterThan(rgb1.r, 200)
        XCTAssertLessThan(rgb1.b, 60)

        // Unchanged load should hit cache without re-decoding.
        let snapCached = await store.loadCover(for: dir.path)
        XCTAssertEqual(snapCached.thumbnails.count, 1)
        XCTAssertTrue(snapCached.thumbnails[0] === snap1.thumbnails[0])

        // Overwrite image bytes in-place (non-atomic) so directory mtime stays unchanged,
        // while file mtime advances by +5s.
        let blueData = try makePNGData(
            width: 160,
            height: 160,
            color: NSColor(calibratedRed: 0.05, green: 0.15, blue: 0.95, alpha: 1.0)
        )
        let handle = try FileHandle(forWritingTo: imageURL)
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: blueData)
        try handle.close()

        let updatedFileTime = initialTime.addingTimeInterval(5)
        try FileManager.default.setAttributes([.modificationDate: updatedFileTime], ofItemAtPath: imageURL.path)
        try FileManager.default.setAttributes([.modificationDate: originalDirMtime], ofItemAtPath: dir.path)

        let snap2 = await store.loadCover(for: dir.path)
        XCTAssertEqual(snap2.thumbnails.count, 1)
        XCTAssertEqual(snap2.digest.directoryMtime, snap1.digest.directoryMtime, accuracy: 0.001)
        XCTAssertNotEqual(snap2.digest.previewMtimes, snap1.digest.previewMtimes)

        let rgb2 = try XCTUnwrap(sampleCenterRGB(of: snap2.thumbnails[0]))
        XCTAssertGreaterThan(rgb2.b, 200)
        XCTAssertLessThan(rgb2.r, 60)
    }

    // MARK: - Memory Budget & Reclaim

    func testPurgeBitmapsAndMemoryRegistryReclaimFreesBitmapsWhileRetainingDigest() async throws {
        let dir = try makeDirectory("reclaim-check")
        try writePNG(to: dir.appendingPathComponent("a.png"), width: 320, height: 320, color: .systemPink)
        try writePNG(to: dir.appendingPathComponent("b.png"), width: 320, height: 320, color: .systemYellow)

        XCTAssertEqual(store.bitmapCacheTotalCostLimit, 3 * 1024 * 1024)

        let loaded = await store.loadCover(for: dir.path)
        XCTAssertEqual(loaded.thumbnails.count, 2)
        XCTAssertEqual(store.cachedSnapshot(for: dir.path)?.thumbnails.count, 2)

        // Direct purgeBitmaps() frees bitmaps while preserving lightweight digest metadata.
        store.purgeBitmaps()
        let afterDirectPurge = try XCTUnwrap(store.cachedSnapshot(for: dir.path))
        XCTAssertEqual(afterDirectPurge.digest, loaded.digest)
        XCTAssertTrue(afterDirectPurge.thumbnails.isEmpty)
        XCTAssertFalse(afterDirectPurge.isVisualMediaMode)

        // Reloading re-decodes bitmaps cleanly.
        let reloaded = await store.loadCover(for: dir.path)
        XCTAssertEqual(reloaded.thumbnails.count, 2)
        XCTAssertEqual(store.cachedSnapshot(for: dir.path)?.thumbnails.count, 2)

        // Triggering EdgeMemoryRegistry.reclaimIdleMemory() must also purge bitmaps automatically.
        _ = memoryRegistry.reclaimIdleMemory()
        let afterRegistryReclaim = try XCTUnwrap(store.cachedSnapshot(for: dir.path))
        XCTAssertEqual(afterRegistryReclaim.digest, loaded.digest)
        XCTAssertTrue(afterRegistryReclaim.thumbnails.isEmpty)
    }
}
