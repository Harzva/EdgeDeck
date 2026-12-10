import AppKit
import Foundation
import XCTest
@testable import EdgeDeckCore

final class EdgeLocalPathExtractorTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("edgedeck-path-extractor-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
        tempRoot = nil
        try super.tearDownWithError()
    }

    // MARK: - 1. Path Extraction Variants

    func testExtractsSingleQuotedEscapedAndUnescapedSpacePaths() throws {
        let spacedDir = tempRoot.appendingPathComponent("My Project Folder", isDirectory: true)
        try FileManager.default.createDirectory(at: spacedDir, withIntermediateDirectories: true)

        let plainFile = tempRoot.appendingPathComponent("notes.md")
        try "# Notes".write(to: plainFile, atomically: true, encoding: .utf8)

        // Trailing slash
        let slashInput = spacedDir.path + "/"
        let fromSlash = EdgeLocalPathExtractor.extractExistingPaths(from: slashInput)
        XCTAssertEqual(fromSlash.count, 1)
        XCTAssertEqual(fromSlash.first?.canonicalPath, spacedDir.resolvingSymlinksInPath().standardizedFileURL.path)
        XCTAssertTrue(fromSlash.first?.isDirectory == true)

        // Double quotes, single quotes, backticks
        for wrapped in ["\"\(spacedDir.path)\"", "'\(spacedDir.path)'", "`\(spacedDir.path)`"] {
            let extracted = EdgeLocalPathExtractor.extractExistingPaths(from: wrapped)
            XCTAssertEqual(extracted.count, 1, "Failed for \(wrapped)")
            XCTAssertEqual(extracted.first?.canonicalPath, spacedDir.resolvingSymlinksInPath().standardizedFileURL.path)
        }

        // Backslash-escaped spaces
        let escaped = spacedDir.path.replacingOccurrences(of: " ", with: "\\ ")
        let fromEscaped = EdgeLocalPathExtractor.extractExistingPaths(from: escaped)
        XCTAssertEqual(fromEscaped.count, 1)
        XCTAssertEqual(fromEscaped.first?.displayName, "My Project Folder")

        // file:// URL with percent encoding
        let fileURLString = spacedDir.absoluteString
        let fromFileURL = EdgeLocalPathExtractor.extractExistingPaths(from: fileURLString)
        XCTAssertEqual(fromFileURL.count, 1)
        XCTAssertEqual(fromFileURL.first?.displayName, "My Project Folder")

        // Labeled lines
        for labeled in ["路径：\(plainFile.path)", "目录: \(spacedDir.path)", "cd \(spacedDir.path)", "- \(plainFile.path)"] {
            let extracted = EdgeLocalPathExtractor.extractExistingPaths(from: labeled)
            XCTAssertEqual(extracted.count, 1, "Failed for \(labeled)")
        }
    }

    func testExtractsMultiLineSemicolonAndRepeatedSpaceSeparatedPaths() throws {
        let dirA = tempRoot.appendingPathComponent("edgedeck-widget-market-zh", isDirectory: true)
        let dirB = tempRoot.appendingPathComponent("assets-bundle", isDirectory: true)
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)

        // Exact user regression: repeated space-separated path with trailing slash
        let repeated = "\(dirA.path)/ \(dirA.path)/"
        let deduped = EdgeLocalPathExtractor.extractExistingPaths(from: repeated)
        XCTAssertEqual(deduped.count, 1)
        XCTAssertEqual(deduped.first?.canonicalPath, dirA.resolvingSymlinksInPath().standardizedFileURL.path)
        XCTAssertTrue(deduped.first?.isDirectory == true)

        // Multi-line mixed paths
        let multiLine = "\n\(dirA.path)/\n\(dirB.path)\n"
        let multiExtracted = EdgeLocalPathExtractor.extractExistingPaths(from: multiLine)
        XCTAssertEqual(multiExtracted.count, 2)
        XCTAssertEqual(multiExtracted.map(\.displayName), ["edgedeck-widget-market-zh", "assets-bundle"])

        // Semicolon-separated (`;` and `；`)
        for sep in [";", "；"] {
            let semi = "\(dirA.path)\(sep) \(dirB.path)"
            let extracted = EdgeLocalPathExtractor.extractExistingPaths(from: semi)
            XCTAssertEqual(extracted.count, 2, "Failed for separator \(sep)")
        }
    }

    // MARK: - 2. Security & False-Positive Rejections

    func testRejectsShellCommandsWebURLsBareRootMissingAndOversizedText() throws {
        let dirA = tempRoot.appendingPathComponent("safe-folder", isDirectory: true)
        let fileA = tempRoot.appendingPathComponent("log.txt")
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try "line".write(to: fileA, atomically: true, encoding: .utf8)

        let rejectedInputs: [String] = [
            "rm -rf \(dirA.path)",
            "cat \(fileA.path) | grep line",
            "open \(dirA.path) && echo done",
            "https://example.com\(dirA.path)",
            "/",
            tempRoot.appendingPathComponent("does-not-exist-xyz").path,
            String(repeating: "/tmp ", count: 2500),
            "hello\0\(dirA.path)",
        ]

        for input in rejectedInputs {
            XCTAssertTrue(
                EdgeLocalPathExtractor.extractExistingPaths(from: input).isEmpty,
                "Expected rejection for input prefix: \(input.prefix(64))"
            )
        }
    }

    // MARK: - 3. Pasteboard Scanning

    @MainActor
    func testScanPasteboardHandlesTextRepeatedPathsFileURLsLegacyAndConcealed() throws {
        let dirA = tempRoot.appendingPathComponent("pasteboard-folder", isDirectory: true)
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        let canonical = dirA.resolvingSymlinksInPath().standardizedFileURL.path

        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }

        // 1) Plain text repeated space-separated paths
        pb.clearContents()
        pb.setString("\(dirA.path)/ \(dirA.path)/", forType: .string)
        let textScan = EdgeLocalPathExtractor.scanPasteboard(pb)
        XCTAssertFalse(textScan.isConcealed)
        XCTAssertEqual(textScan.paths.count, 1)
        XCTAssertEqual(textScan.paths.first?.canonicalPath, canonical)

        // 2) Native NSURL file URL
        pb.clearContents()
        pb.writeObjects([dirA as NSURL])
        let urlScan = EdgeLocalPathExtractor.scanPasteboard(pb)
        XCTAssertEqual(urlScan.paths.count, 1)
        XCTAssertEqual(urlScan.paths.first?.canonicalPath, canonical)

        // 3) Legacy NSFilenamesPboardType
        pb.clearContents()
        pb.declareTypes([NSPasteboard.PasteboardType("NSFilenamesPboardType")], owner: nil)
        pb.setPropertyList([dirA.path], forType: NSPasteboard.PasteboardType("NSFilenamesPboardType"))
        let legacyScan = EdgeLocalPathExtractor.scanPasteboard(pb)
        XCTAssertEqual(legacyScan.paths.count, 1)
        XCTAssertEqual(legacyScan.paths.first?.canonicalPath, canonical)

        // 4) Concealed pasteboard type must return empty with isConcealed = true
        pb.clearContents()
        pb.declareTypes([.string, NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")], owner: nil)
        pb.setString(dirA.path, forType: .string)
        let concealedScan = EdgeLocalPathExtractor.scanPasteboard(pb)
        XCTAssertTrue(concealedScan.isConcealed)
        XCTAssertTrue(concealedScan.paths.isEmpty)
    }

    // MARK: - 4. Destination Suggestion, Pinning & Lookup Integration

    @MainActor
    func testDropDestinationPinnedStoreAndPreferencesIntegration() throws {
        let marketDir = tempRoot.appendingPathComponent("edgedeck-widget-market-zh", isDirectory: true)
        try FileManager.default.createDirectory(at: marketDir, withIntermediateDirectories: true)

        let htmlFolder = tempRoot.appendingPathComponent("html-site-folder", isDirectory: true)
        try FileManager.default.createDirectory(at: htmlFolder, withIntermediateDirectories: true)
        try "<html><body>hi</body></html>".write(
            to: htmlFolder.appendingPathComponent("index.html"),
            atomically: true,
            encoding: .utf8
        )

        let repeated = "\(marketDir.path)/ \(marketDir.path)/"
        let escaped = "\"\(marketDir.path)\""

        XCTAssertEqual(EdgeDropDestination.suggest(urls: [], strings: [repeated]), .files)
        XCTAssertEqual(EdgeDropDestination.suggest(urls: [], strings: [escaped]), .files)
        XCTAssertEqual(EdgeDropDestination.dragSummaryLabel(urls: [], strings: [repeated]), "edgedeck-widget-market-zh")

        let store = EdgePinnedDockStore(
            fileURL: tempRoot.appendingPathComponent("pinned.json"),
            linksDirectoryURL: tempRoot.appendingPathComponent("PinnedLinks", isDirectory: true)
        )

        // Dropping repeated space-separated string into `.files` pins 1 `.folderLink`
        let pinned = store.pin(droppedURLs: [], droppedStrings: [repeated], side: .left, destination: .files)
        XCTAssertEqual(pinned.count, 1)
        let folderItem = try XCTUnwrap(pinned.first)
        XCTAssertEqual(folderItem.kind, .folderLink)
        XCTAssertEqual(folderItem.groupTag, "files")
        XCTAssertNotNil(folderItem.managedSymlinkPath)

        // Lookup matches both original and canonical path
        XCTAssertEqual(store.existingPinnedFileOrFolder(matchingPath: marketDir.path, on: .left)?.id, folderItem.id)
        XCTAssertNil(store.existingPinnedFileOrFolder(matchingPath: marketDir.path, on: .right))

        // Folder containing index.html forced to `.folderLink` with `groupTag == "files"`
        let forced = store.pin(droppedURLs: [], droppedStrings: [htmlFolder.path], side: .left, destination: .files)
        XCTAssertEqual(forced.first?.kind, .folderLink)
        XCTAssertEqual(forced.first?.groupTag, "files")

        // Preference defaults to false and persists across reload
        let suiteName = "io.edgedeck.tests.autopin.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let prefs = EdgeDeckPreferences(defaults: defaults)
        XCTAssertFalse(prefs.autoPinClipboardPathsInFilesTab)
        prefs.autoPinClipboardPathsInFilesTab = true

        let reloaded = EdgeDeckPreferences(defaults: defaults)
        XCTAssertTrue(reloaded.autoPinClipboardPathsInFilesTab)
    }
}
