import AppKit
import Foundation
import XCTest
@testable import EdgeDeckCore

@MainActor
final class EdgeStagingShelfTests: XCTestCase {
    private struct Workspace {
        let root: URL
        let paths: EdgeAppPaths

        func cleanup() {
            try? FileManager.default.removeItem(at: root)
        }
    }

    private func makeWorkspace() throws -> Workspace {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("edgedeck-staging-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let paths = EdgeAppPaths(
            baseURL: root.appendingPathComponent("AppSupport", isDirectory: true),
            homeDirectoryURL: root
        )
        return Workspace(root: root, paths: paths)
    }

    // MARK: - Helpers

    private func makeValidPNGData(width: Int = 16, height: Int = 16) throws -> Data {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.systemBlue.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        NSGraphicsContext.restoreGraphicsState()
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    // MARK: - 1. Paths & Directory Layout

    func testEdgeAppPathsStagingDirectory() throws {
        let ws = try makeWorkspace()
        defer { ws.cleanup() }
        let paths = ws.paths

        try paths.ensureCoreDirectories()
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.stagingDirectory.path))
        XCTAssertEqual(paths.stagingDirectory.lastPathComponent, "Staging")

        let itemID = UUID()
        let itemDir = paths.stagingItemDirectory(for: itemID)
        XCTAssertEqual(itemDir.lastPathComponent, itemID.uuidString)
        XCTAssertEqual(itemDir.deletingLastPathComponent().standardizedFileURL, paths.stagingDirectory.standardizedFileURL)
    }

    // MARK: - 2. Sync APFS Copy, Original Filename Preservation & Sibling _files

    func testSyncAPFSCopyPreservesUnicodeFilenameSiblingFilesAndIsolatesInode() throws {
        let ws = try makeWorkspace()
        defer { ws.cleanup() }
        let tempRoot = ws.root
        let paths = ws.paths

        let sourceDir = tempRoot.appendingPathComponent("wechat-temp", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)

        let htmlSource = sourceDir.appendingPathComponent("项目周报-demo.html")
        let htmlBody = "<!doctype html><html><head><meta charset=\"utf-8\"></head><body><h1>周报</h1><link rel=\"stylesheet\" href=\"项目周报-demo_files/style.css\"></body></html>"
        try htmlBody.write(to: htmlSource, atomically: true, encoding: .utf8)

        let siblingDir = sourceDir.appendingPathComponent("项目周报-demo_files", isDirectory: true)
        try FileManager.default.createDirectory(at: siblingDir, withIntermediateDirectories: true)
        let cssFile = siblingDir.appendingPathComponent("style.css")
        try "body { color: #111; }".write(to: cssFile, atomically: true, encoding: .utf8)

        let store = EdgeStagingShelfStore(paths: paths)
        let staged = try store.stageFileURLs([htmlSource])
        XCTAssertEqual(staged.count, 1)

        let item = try XCTUnwrap(staged.first)
        XCTAssertEqual(item.kind, .html)
        XCTAssertEqual(item.state, .ready)
        XCTAssertEqual(item.filename, "项目周报-demo.html")
        XCTAssertEqual(item.fileURL.lastPathComponent, "项目周报-demo.html")
        XCTAssertEqual(item.sandboxDirectoryURL, paths.stagingItemDirectory(for: item.id).standardizedFileURL)

        let copiedSibling = try XCTUnwrap(item.siblingAssetsDirectoryURL)
        XCTAssertEqual(copiedSibling.lastPathComponent, "项目周报-demo_files")
        let copiedCSS = copiedSibling.appendingPathComponent("style.css")
        XCTAssertTrue(FileManager.default.fileExists(atPath: copiedCSS.path))

        // Delete volatile source directory completely -> staged copy must remain 100% intact!
        try FileManager.default.removeItem(at: sourceDir)
        XCTAssertFalse(FileManager.default.fileExists(atPath: htmlSource.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: item.fileURL.path))
        XCTAssertEqual(try String(contentsOf: item.fileURL, encoding: .utf8), htmlBody)
        XCTAssertEqual(try String(contentsOf: copiedCSS, encoding: .utf8), "body { color: #111; }")
    }

    // MARK: - 3. Async Import Placeholder (>= syncCopyThresholdBytes)

    func testLargeFileUsesImportingPlaceholderAndSerialBackgroundQueue() async throws {
        let ws = try makeWorkspace()
        defer { ws.cleanup() }
        let tempRoot = ws.root
        let paths = ws.paths

        let largeFile = tempRoot.appendingPathComponent("big-archive.bin")
        let payload = Data(repeating: 0xAB, count: 16 * 1024)
        try payload.write(to: largeFile)

        // Set threshold to 4 KB so 16 KB triggers async background serial copy deterministically.
        let store = EdgeStagingShelfStore(
            paths: paths,
            syncCopyThresholdBytes: 4 * 1024,
            maxItemSizeBytes: 1024 * 1024
        )

        let staged = try store.stageFileURLs([largeFile])
        let placeholder = try XCTUnwrap(staged.first)
        XCTAssertEqual(placeholder.state, .importing)
        XCTAssertEqual(placeholder.kind, .file)
        XCTAssertEqual(placeholder.filename, "big-archive.bin")

        await store.waitForPendingImports()

        let finished = try XCTUnwrap(store.item(for: placeholder.id))
        XCTAssertEqual(finished.state, .ready)
        XCTAssertTrue(FileManager.default.fileExists(atPath: finished.fileURL.path))
        XCTAssertEqual(try Data(contentsOf: finished.fileURL), payload)
        XCTAssertEqual(finished.fileSizeBytes, Int64(payload.count))
    }

    // MARK: - 4. Per-Item Size Cap

    func testPerItemSizeCapRejectsOversizedFilesCleanly() throws {
        let ws = try makeWorkspace()
        defer { ws.cleanup() }
        let tempRoot = ws.root
        let paths = ws.paths

        let hugeFile = tempRoot.appendingPathComponent("oversized.dat")
        try Data(repeating: 0x42, count: 2048).write(to: hugeFile)

        let store = EdgeStagingShelfStore(
            paths: paths,
            maxItemSizeBytes: 1024
        )

        XCTAssertThrowsError(try store.stageFileURLs([hugeFile])) { error in
            guard case let EdgeStagingError.fileTooLarge(filename, size, limit) = error else {
                XCTFail("Expected .fileTooLarge, got \(error)")
                return
            }
            XCTAssertEqual(filename, "oversized.dat")
            XCTAssertEqual(size, 2048)
            XCTAssertEqual(limit, 1024)
        }
        XCTAssertTrue(store.items.isEmpty)
    }

    // MARK: - 5. Raw HTML Materialization (<meta charset="utf-8">)

    func testRawHTMLSnippetMaterializesUTF8Charset() throws {
        let ws = try makeWorkspace()
        defer { ws.cleanup() }
        let paths = ws.paths

        let store = EdgeStagingShelfStore(paths: paths)

        // 5a) Raw fragment without <html>
        let fragItem = try store.stageHTMLString("<div>你好 EdgeDeck 中转架</div>", suggestedTitle: "片段测试")
        XCTAssertEqual(fragItem.kind, .html)
        XCTAssertTrue(fragItem.isRawSnippetOrigin)
        XCTAssertEqual(fragItem.filename, "片段测试.html")
        let fragContent = try String(contentsOf: fragItem.fileURL, encoding: .utf8)
        XCTAssertTrue(fragContent.lowercased().contains("<meta charset=\"utf-8\">"))
        XCTAssertTrue(fragContent.contains("你好 EdgeDeck 中转架"))

        // 5b) Full HTML doc missing <meta charset>
        let docMissingCharset = "<html><head><title>季度汇报</title></head><body><p>正文</p></body></html>"
        let docItem = try store.stageHTMLString(docMissingCharset)
        XCTAssertEqual(docItem.title, "季度汇报")
        let docContent = try String(contentsOf: docItem.fileURL, encoding: .utf8)
        XCTAssertTrue(docContent.lowercased().contains("<meta charset=\"utf-8\">"))

        // 5c) HTML doc already containing charset meta should not duplicate
        let docWithCharset = "<!DOCTYPE html><html><head><meta charset=\"UTF-8\"><title>OK</title></head><body>Hi</body></html>"
        let untouched = EdgeStagingShelfStore.materializeUTF8HTMLDocument(docWithCharset, title: "OK")
        XCTAssertEqual(untouched, docWithCharset)
    }

    // MARK: - 6. 3-Tier Pasteboard Sniff & FilterMode ("仅看图片")

    func testPasteboardThreeTierSniffAndFilterMode() throws {
        let ws = try makeWorkspace()
        defer { ws.cleanup() }
        let tempRoot = ws.root
        let paths = ws.paths

        let store = EdgeStagingShelfStore(paths: paths)
        store.filterMode = .imagesOnly // Even when filtering images only, dropping .html/.pdf MUST succeed cleanly!

        // 6a) Tier 2: Pasteboard with file-url + mixed html + text must stage ONLY the file (no duplicate snippet)
        let htmlFile = tempRoot.appendingPathComponent("wechat-page.html")
        try "<html><body><h1>WeChat HTML</h1></body></html>".write(to: htmlFile, atomically: true, encoding: .utf8)

        let pbFile = NSPasteboard.withUniqueName()
        defer { pbFile.releaseGlobally() }
        pbFile.clearContents()
        let mixed = NSPasteboardItem()
        mixed.setString(htmlFile.absoluteString, forType: .fileURL)
        mixed.setString("<p>duplicate</p>", forType: .html)
        mixed.setString("wechat-page.html", forType: .string)
        pbFile.writeObjects([mixed])

        let stagedHTML = store.stagePasteboard(pbFile)
        XCTAssertEqual(stagedHTML.count, 1)
        XCTAssertEqual(stagedHTML.first?.kind, .html)
        XCTAssertNil(store.lastErrorMessage)
        XCTAssertEqual(store.filteredItems.count, 0) // hidden in .imagesOnly

        // 6b) Tier 3: Raw PNG pasteboard data
        let pngData = try makeValidPNGData(width: 24, height: 18)
        let pbImg = NSPasteboard.withUniqueName()
        defer { pbImg.releaseGlobally() }
        pbImg.clearContents()
        pbImg.setData(pngData, forType: .png)

        let stagedImg = store.stagePasteboard(pbImg)
        XCTAssertEqual(stagedImg.count, 1)
        XCTAssertEqual(stagedImg.first?.kind, .image)
        XCTAssertEqual(stagedImg.first?.pixelWidth, 24)
        XCTAssertEqual(stagedImg.first?.pixelHeight, 18)

        // In .imagesOnly mode, only the image appears; in .all mode, both appear.
        XCTAssertEqual(store.filteredItems.count, 1)
        XCTAssertEqual(store.filteredItems.first?.kind, .image)
        store.filterMode = .all
        XCTAssertEqual(store.filteredItems.count, 2)

        // 6c) Tier 3: Raw HTML snippet pasteboard
        let pbRawHTML = NSPasteboard.withUniqueName()
        defer { pbRawHTML.releaseGlobally() }
        pbRawHTML.clearContents()
        let htmlPBItem = NSPasteboardItem()
        htmlPBItem.setString("<section><h2>卡片</h2></section>", forType: .html)
        htmlPBItem.setString("卡片", forType: .string)
        pbRawHTML.writeObjects([htmlPBItem])

        let stagedSnippet = store.stagePasteboard(pbRawHTML)
        XCTAssertEqual(stagedSnippet.count, 1)
        XCTAssertEqual(stagedSnippet.first?.kind, .html)

        // 6d) Tier 3: Plain text snippet pasteboard
        let pbText = NSPasteboard.withUniqueName()
        defer { pbText.releaseGlobally() }
        pbText.clearContents()
        pbText.setString("明天下午三点评审 EdgeDeck 中转架", forType: .string)

        let stagedText = store.stagePasteboard(pbText)
        XCTAssertEqual(stagedText.count, 1)
        XCTAssertEqual(stagedText.first?.kind, .textSnippet)
        XCTAssertEqual(store.items.count, 4)
    }

    // MARK: - 7. Per-Item Sandbox Isolation (WKWebView allowingReadAccessTo Security)

    func testSandboxIsolationBlocksCrossDirectoryAndSymlinkReads() throws {
        let ws = try makeWorkspace()
        defer { ws.cleanup() }
        let paths = ws.paths

        let store = EdgeStagingShelfStore(paths: paths)
        let itemA = try store.stageHTMLString("<h1>Item A</h1>", suggestedTitle: "alpha")
        let itemB = try store.stageHTMLString("<h1>Secret B</h1>", suggestedTitle: "beta")

        XCTAssertEqual(itemA.webPreviewAccessDirectoryURL, itemA.sandboxDirectoryURL)
        XCTAssertNotEqual(itemA.webPreviewAccessDirectoryURL, paths.stagingDirectory.standardizedFileURL)
        XCTAssertNotEqual(itemA.webPreviewAccessDirectoryURL, itemB.webPreviewAccessDirectoryURL)

        // Own file is strictly inside sandbox
        XCTAssertTrue(EdgeStagingShelfStore.isURLWithinSandbox(itemA.fileURL, for: itemA))
        XCTAssertTrue(EdgeStagingShelfStore.isURLWithinSandbox(itemA.sandboxDirectoryURL, for: itemA))

        // Sibling itemB file is strictly blocked
        XCTAssertFalse(EdgeStagingShelfStore.isURLWithinSandbox(itemB.fileURL, for: itemA))

        // Parent Staging directory is strictly blocked
        XCTAssertFalse(EdgeStagingShelfStore.isURLWithinSandbox(paths.stagingDirectory, for: itemA))

        // Relative traversal (`../<uuid-B>/beta.html`) is strictly blocked
        let traversal = itemA.sandboxDirectoryURL
            .appendingPathComponent("..")
            .appendingPathComponent(itemB.id.uuidString)
            .appendingPathComponent(itemB.filename)
        XCTAssertFalse(EdgeStagingShelfStore.isURLWithinSandbox(traversal, for: itemA))

        // Symlink inside itemA sandbox pointing to itemB file is strictly blocked
        let evilLink = itemA.sandboxDirectoryURL.appendingPathComponent("escape.html")
        try FileManager.default.createSymbolicLink(at: evilLink, withDestinationURL: itemB.fileURL)
        XCTAssertFalse(EdgeStagingShelfStore.isURLWithinSandbox(evilLink, for: itemA))
    }

    // MARK: - 8. 24h TTL GC + activeDragRefCount Lock + 60s Post-Drag Grace Period

    func testActiveDragLockAnd60sGraceProtectItemFromGCAndDeferredDeletion() throws {
        let ws = try makeWorkspace()
        defer { ws.cleanup() }
        let paths = ws.paths

        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let store = EdgeStagingShelfStore(
            paths: paths,
            ttlSeconds: 24 * 60 * 60,
            dragGracePeriodSeconds: 60.0
        )

        let item = try store.stageHTMLString("<p>Drag me safely</p>", suggestedTitle: "drag-safe", now: t0)
        XCTAssertEqual(store.activeDragRefCount(for: item.id), 0)
        XCTAssertFalse(store.isDragLocked(item.id, now: t0))

        // Acquire active drag lock
        let token1 = store.acquireDragLock(for: [item.id])
        let token2 = store.acquireDragLock(for: [item.id])
        XCTAssertEqual(store.activeDragRefCount(for: item.id), 2)
        XCTAssertTrue(store.isDragLocked(item.id, now: t0))

        // Jump past 24h TTL while drag is still active -> GC MUST NOT delete!
        let tExpired = t0.addingTimeInterval(25 * 60 * 60)
        let prunedWhileDragging = store.clearExpiredItems(now: tExpired)
        XCTAssertEqual(prunedWhileDragging, 0)
        XCTAssertNotNil(store.item(for: item.id))
        XCTAssertTrue(FileManager.default.fileExists(atPath: item.fileURL.path))

        // Release first lock -> still held by second lock
        store.releaseDragLock(token: token1, now: tExpired)
        XCTAssertEqual(store.activeDragRefCount(for: item.id), 1)
        XCTAssertTrue(store.isDragLocked(item.id, now: tExpired))

        // Release second lock at tExpired -> refCount hits 0, 60s grace window begins
        store.releaseDragLock(token: token2, now: tExpired)
        XCTAssertEqual(store.activeDragRefCount(for: item.id), 0)
        XCTAssertTrue(store.isDragLocked(item.id, now: tExpired.addingTimeInterval(30)))

        // At +30s (within 60s grace), GC STILL protects the file!
        XCTAssertEqual(store.clearExpiredItems(now: tExpired.addingTimeInterval(30)), 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: item.fileURL.path))

        // User explicitly clicks Delete during grace window: removed from UI list, disk file deferred!
        store.deleteItem(id: item.id, now: tExpired.addingTimeInterval(40))
        XCTAssertNil(store.item(for: item.id))
        XCTAssertTrue(FileManager.default.fileExists(atPath: item.fileURL.path))

        // At +61s (grace expired), GC cleans up the deferred sandbox cleanly!
        XCTAssertFalse(store.isDragLocked(item.id, now: tExpired.addingTimeInterval(61)))
        let flushed = store.clearExpiredItems(now: tExpired.addingTimeInterval(61))
        XCTAssertGreaterThanOrEqual(flushed, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: item.sandboxDirectoryURL.path))
    }

    // MARK: - 9. Outbound Native Drag Pasteboard Writers (Pure NSURL vs Option Rich Content)

    func testOutboundDragPayloadBuilderPureNSURLVsOptionRichContent() throws {
        let ws = try makeWorkspace()
        defer { ws.cleanup() }
        let paths = ws.paths

        let store = EdgeStagingShelfStore(paths: paths)
        let htmlItem = try store.stageHTMLString("<h1>周报预览</h1>", suggestedTitle: "产品周报")
        let textItem = try store.stagePlainText("纯文本便签内容", suggestedTitle: "便签")

        // 9a) Default outbound drag for `.html` item -> PURE [NSURL] (`public.file-url` ONLY, zero `public.html`/`public.utf8-plain-text`)
        let defaultWriters = EdgeOutboundDragPayloadBuilder.pasteboardWriters(
            for: [htmlItem],
            optionKeyPressed: false
        )
        XCTAssertEqual(defaultWriters.count, 1)
        let pbDefault = NSPasteboard.withUniqueName()
        defer { pbDefault.releaseGlobally() }
        pbDefault.clearContents()
        XCTAssertTrue(pbDefault.writeObjects(defaultWriters))

        let pbItemTypes = pbDefault.pasteboardItems?.first?.types ?? []
        XCTAssertEqual(pbItemTypes, [.fileURL])
        XCTAssertFalse(pbDefault.types?.contains(.html) ?? false)
        XCTAssertFalse(pbDefault.types?.contains(.string) ?? false)
        let readURLs = pbDefault.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        XCTAssertEqual(readURLs.first?.standardizedFileURL, htmlItem.fileURL.standardizedFileURL)
        XCTAssertEqual(readURLs.first?.lastPathComponent, "产品周报.html")

        // 9b) Option-held outbound drag for `.html` item -> writes `public.html` + `public.utf8-plain-text`
        let optionWriters = EdgeOutboundDragPayloadBuilder.pasteboardWriters(
            for: [htmlItem],
            optionKeyPressed: true
        )
        let pbOption = NSPasteboard.withUniqueName()
        defer { pbOption.releaseGlobally() }
        pbOption.clearContents()
        XCTAssertTrue(pbOption.writeObjects(optionWriters))
        XCTAssertTrue(pbOption.types?.contains(.html) ?? false)
        XCTAssertTrue(pbOption.types?.contains(.string) ?? false)

        // 9c) Pure `.textSnippet` card -> writes `.string`
        let textWriters = EdgeOutboundDragPayloadBuilder.pasteboardWriters(for: [textItem], optionKeyPressed: false)
        let pbText = NSPasteboard.withUniqueName()
        defer { pbText.releaseGlobally() }
        pbText.clearContents()
        XCTAssertTrue(pbText.writeObjects(textWriters))
        XCTAssertEqual(pbText.string(forType: .string), "纯文本便签内容")

        // 9d) Permanent EdgePinnedItem (`.localHTML`) -> default pure [NSURL], Option rich HTML
        let pinnedHTML = EdgePinnedItem(
            kind: .localHTML,
            title: "工作台页面",
            target: htmlItem.fileURL.path
        )
        let pinnedDefaultWriters = EdgeOutboundDragPayloadBuilder.pasteboardWriters(
            for: [pinnedHTML],
            optionKeyPressed: false
        )
        let pbPinned = NSPasteboard.withUniqueName()
        defer { pbPinned.releaseGlobally() }
        pbPinned.clearContents()
        XCTAssertTrue(pbPinned.writeObjects(pinnedDefaultWriters))
        XCTAssertEqual(pbPinned.pasteboardItems?.first?.types, [.fileURL])
        XCTAssertFalse(pbPinned.types?.contains(.html) ?? false)
        XCTAssertFalse(pbPinned.types?.contains(.string) ?? false)
    }

    // MARK: - 10. Persistence Across Reload & Pinned Protection

    func testPersistenceAcrossReloadAndPinnedProtection() throws {
        let ws = try makeWorkspace()
        defer { ws.cleanup() }
        let paths = ws.paths

        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let store = EdgeStagingShelfStore(paths: paths, ttlSeconds: 24 * 60 * 60)
        let pinnedItem = try store.stagePlainText("保留这条重要记录", suggestedTitle: "重要", now: t0)
        let tempItem = try store.stagePlainText("临时记录", suggestedTitle: "临时", now: t0)
        store.setPinned(true, id: pinnedItem.id)

        // Expire after 48h -> tempItem pruned, pinnedItem survives
        let pruned = store.clearExpiredItems(now: t0.addingTimeInterval(48 * 60 * 60))
        XCTAssertEqual(pruned, 1)
        XCTAssertNotNil(store.item(for: pinnedItem.id))
        XCTAssertNil(store.item(for: tempItem.id))

        // Reload fresh store from same paths
        let reloaded = EdgeStagingShelfStore(paths: paths, ttlSeconds: 24 * 60 * 60)
        XCTAssertEqual(reloaded.items.count, 1)
        XCTAssertEqual(reloaded.items.first?.id, pinnedItem.id)
        XCTAssertTrue(reloaded.items.first?.isPinned ?? false)
    }
}
