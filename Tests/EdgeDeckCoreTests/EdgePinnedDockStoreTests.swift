import Darwin
import Foundation
import XCTest
@testable import EdgeDeckCore

final class EdgePinnedDockStoreTests: XCTestCase {
    private struct TempWorkspace {
        let root: URL
        let storeFileURL: URL
        let linksDirURL: URL

        func cleanup() {
            try? FileManager.default.removeItem(at: root)
        }
    }

    private func makeWorkspace() throws -> TempWorkspace {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("edgedeck-pinned-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return TempWorkspace(
            root: root,
            storeFileURL: root.appendingPathComponent("pinned-workbenches.json"),
            linksDirURL: root.appendingPathComponent("PinnedLinks", isDirectory: true)
        )
    }

    // MARK: - URL Validation & Security Policy

    func testWebURLValidationAllowsLoopbackLANAndHTTPSAndRejectsUnsafeSchemes() throws {
        let allowed = [
            "https://example.com/dashboard",
            "http://127.0.0.1:3847/#overview",
            "http://localhost:5678",
            "http://[::1]:8080/ui",
            "http://192.168.1.25:3000",
            "http://10.0.0.12:8000",
            "http://100.64.0.8:9000",
            "http://172.16.4.2:8080",
        ]
        for raw in allowed {
            let resolved = try EdgePinInputResolver.resolve(urlString: raw)
            XCTAssertEqual(resolved.kind, .webURL, "Expected webURL for \(raw)")
            XCTAssertEqual(resolved.target, raw)
            XCTAssertNil(resolved.readAccessDirectory)
            XCTAssertNotNil(resolved.faviconURLString, "Expected favicon URL for \(raw)")
        }

        XCTAssertThrowsError(try EdgePinInputResolver.resolve(urlString: "javascript:alert(1)")) { error in
            XCTAssertEqual(error as? EdgePinError, .disallowedURLScheme("javascript"))
        }
        XCTAssertThrowsError(try EdgePinInputResolver.resolve(urlString: "data:text/html,<h1>x</h1>")) { error in
            XCTAssertEqual(error as? EdgePinError, .disallowedURLScheme("data"))
        }
        XCTAssertThrowsError(try EdgePinInputResolver.resolve(urlString: "file:///etc/passwd")) { error in
            XCTAssertEqual(error as? EdgePinError, .disallowedURLScheme("file"))
        }
        XCTAssertThrowsError(try EdgePinInputResolver.resolve(urlString: "http://example.com")) { error in
            XCTAssertEqual(error as? EdgePinError, .insecureRemoteHTTP("example.com"))
        }
        XCTAssertThrowsError(try EdgePinInputResolver.resolve(urlString: "http://10.evil.com")) { error in
            XCTAssertEqual(error as? EdgePinError, .insecureRemoteHTTP("10.evil.com"))
        }
        XCTAssertThrowsError(try EdgePinInputResolver.resolve(urlString: "   ")) { error in
            XCTAssertEqual(error as? EdgePinError, .invalidURL("   "))
        }
    }

    // MARK: - .webloc XML & Binary Plist Parsing

    func testWeblocXMLAndBinaryPlistParsing() throws {
        let ws = try makeWorkspace()
        defer { ws.cleanup() }
        let tempRoot = ws.root
        let xmlWebloc = tempRoot.appendingPathComponent("WorkflowHub.webloc")
        let xmlData = try PropertyListSerialization.data(
            fromPropertyList: ["URL": "http://127.0.0.1:5678/workflows"],
            format: .xml,
            options: 0
        )
        try xmlData.write(to: xmlWebloc)

        let binaryWebloc = tempRoot.appendingPathComponent("DocsPortal.webloc")
        let binaryData = try PropertyListSerialization.data(
            fromPropertyList: ["URL": "https://docs.example.org/guide"],
            format: .binary,
            options: 0
        )
        try binaryData.write(to: binaryWebloc)

        let maliciousWebloc = tempRoot.appendingPathComponent("Evil.webloc")
        let evilData = try PropertyListSerialization.data(
            fromPropertyList: ["URL": "javascript:alert(1)"],
            format: .xml,
            options: 0
        )
        try evilData.write(to: maliciousWebloc)

        let resolvedXML = try EdgePinInputResolver.resolve(fileURL: xmlWebloc)
        XCTAssertEqual(resolvedXML.kind, .webURL)
        XCTAssertEqual(resolvedXML.title, "WorkflowHub")
        XCTAssertEqual(resolvedXML.target, "http://127.0.0.1:5678/workflows")

        let resolvedBinary = try EdgePinInputResolver.resolve(fileURL: binaryWebloc)
        XCTAssertEqual(resolvedBinary.kind, .webURL)
        XCTAssertEqual(resolvedBinary.title, "DocsPortal")
        XCTAssertEqual(resolvedBinary.target, "https://docs.example.org/guide")

        XCTAssertThrowsError(try EdgePinInputResolver.resolve(fileURL: maliciousWebloc)) { error in
            XCTAssertEqual(error as? EdgePinError, .disallowedURLScheme("javascript"))
        }
    }

    // MARK: - Local HTML, Directory Index & Application Bundle Resolution

    @MainActor
    func testLocalHTMLFileDirectoryIndexAndAppBundleResolution() throws {
        let ws = try makeWorkspace()
        defer { ws.cleanup() }
        let tempRoot = ws.root
        let storeFileURL = ws.storeFileURL
        let linksDirURL = ws.linksDirURL
        let siteDir = tempRoot.appendingPathComponent("demo-site", isDirectory: true)
        try FileManager.default.createDirectory(at: siteDir, withIntermediateDirectories: true)
        let pageHTML = siteDir.appendingPathComponent("report.html")
        try "<html><body>Report</body></html>".write(to: pageHTML, atomically: true, encoding: .utf8)
        let indexHTML = siteDir.appendingPathComponent("index.html")
        try "<html><body>Index</body></html>".write(to: indexHTML, atomically: true, encoding: .utf8)

        let store = EdgePinnedDockStore(fileURL: storeFileURL, linksDirectoryURL: linksDirURL)

        let pinnedFileHTML = try store.pin(fileURL: pageHTML, title: "Report Page")
        XCTAssertEqual(pinnedFileHTML.kind, .localHTML)
        XCTAssertEqual(pinnedFileHTML.title, "Report Page")
        XCTAssertEqual(pinnedFileHTML.target, pageHTML.resolvingSymlinksInPath().path)
        XCTAssertEqual(pinnedFileHTML.readAccessDirectory, siteDir.resolvingSymlinksInPath().path)
        XCTAssertNil(pinnedFileHTML.managedSymlinkPath)
        XCTAssertTrue(store.isTargetAvailable(pinnedFileHTML))

        let pinnedDirIndex = try store.pin(fileURL: siteDir)
        XCTAssertEqual(pinnedDirIndex.kind, .localHTML)
        XCTAssertEqual(pinnedDirIndex.target, indexHTML.resolvingSymlinksInPath().path)
        XCTAssertEqual(pinnedDirIndex.readAccessDirectory, siteDir.resolvingSymlinksInPath().path)

        let pinnedAsFolder = try store.pin(fileURL: siteDir, preferFolderLink: true)
        XCTAssertEqual(pinnedAsFolder.kind, .folderLink)
        XCTAssertNil(pinnedAsFolder.readAccessDirectory)
        XCTAssertNotNil(pinnedAsFolder.managedSymlinkPath)

        // Escaping symlink index.html inside a directory must NOT resolve as localHTML.
        let outsideHTML = tempRoot.appendingPathComponent("outside.html")
        try "<html><body>Outside</body></html>".write(to: outsideHTML, atomically: true, encoding: .utf8)
        let trapDir = tempRoot.appendingPathComponent("trap-dir", isDirectory: true)
        try FileManager.default.createDirectory(at: trapDir, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: trapDir.appendingPathComponent("index.html"),
            withDestinationURL: outsideHTML
        )
        let resolvedTrap = try EdgePinInputResolver.resolve(fileURL: trapDir)
        XCTAssertEqual(resolvedTrap.kind, .folderLink)

        // Application bundle (.app)
        let mockApp = tempRoot.appendingPathComponent("SampleTool.app", isDirectory: true)
        try FileManager.default.createDirectory(at: mockApp, withIntermediateDirectories: true)
        let pinnedApp = try store.pin(fileURL: mockApp)
        XCTAssertEqual(pinnedApp.kind, .application)
        XCTAssertEqual(pinnedApp.title, "SampleTool")
        XCTAssertNil(pinnedApp.managedSymlinkPath)
        XCTAssertTrue(store.isTargetAvailable(pinnedApp))

        try FileManager.default.removeItem(at: mockApp)
        XCTAssertFalse(store.isTargetAvailable(pinnedApp))
    }

    // MARK: - Managed File/Folder Symlink Lifecycle & Broken Target Detection

    @MainActor
    func testManagedSymlinkLifecycleNeverCopiesAndNeverDeletesOriginals() throws {
        let ws = try makeWorkspace()
        defer { ws.cleanup() }
        let tempRoot = ws.root
        let storeFileURL = ws.storeFileURL
        let linksDirURL = ws.linksDirURL
        let originalFile = tempRoot.appendingPathComponent("notes.md")
        let filePayload = "EdgeDeck symlink integrity payload \(UUID().uuidString)"
        try filePayload.write(to: originalFile, atomically: true, encoding: .utf8)

        let originalFolder = tempRoot.appendingPathComponent("project-docs", isDirectory: true)
        try FileManager.default.createDirectory(at: originalFolder, withIntermediateDirectories: true)
        let nestedFile = originalFolder.appendingPathComponent("spec.txt")
        try "spec-content".write(to: nestedFile, atomically: true, encoding: .utf8)

        let store = EdgePinnedDockStore(fileURL: storeFileURL, linksDirectoryURL: linksDirURL)
        let pinnedFile = try store.pin(fileURL: originalFile)
        let pinnedFolder = try store.pin(fileURL: originalFolder)

        XCTAssertEqual(pinnedFile.kind, .fileLink)
        XCTAssertEqual(pinnedFolder.kind, .folderLink)

        let fileLinkPath = try XCTUnwrap(pinnedFile.managedSymlinkPath)
        let folderLinkPath = try XCTUnwrap(pinnedFolder.managedSymlinkPath)

        // Both managed links must reside inside linksDirURL and be true symlinks (never file copies).
        let canonicalLinksDir = linksDirURL.resolvingSymlinksInPath().path
        XCTAssertTrue(fileLinkPath.hasPrefix(canonicalLinksDir + "/"))
        XCTAssertTrue(folderLinkPath.hasPrefix(canonicalLinksDir + "/"))
        XCTAssertTrue(isSymlink(atPath: fileLinkPath))
        XCTAssertTrue(isSymlink(atPath: folderLinkPath))

        let fileDest = try FileManager.default.destinationOfSymbolicLink(atPath: fileLinkPath)
        let folderDest = try FileManager.default.destinationOfSymbolicLink(atPath: folderLinkPath)
        XCTAssertEqual(fileDest, originalFile.resolvingSymlinksInPath().path)
        XCTAssertEqual(folderDest, originalFolder.resolvingSymlinksInPath().path)

        XCTAssertTrue(store.isTargetAvailable(pinnedFile))
        XCTAssertTrue(store.isTargetAvailable(pinnedFolder))

        // Reload store from disk and verify persistence.
        let reloaded = EdgePinnedDockStore(fileURL: storeFileURL, linksDirectoryURL: linksDirURL)
        XCTAssertEqual(reloaded.items.count, 2)
        XCTAssertEqual(reloaded.item(for: pinnedFile.id)?.managedSymlinkPath, fileLinkPath)
        XCTAssertTrue(reloaded.isTargetAvailable(pinnedFile))

        // Unpin removes ONLY the managed symlinks — originals remain 100% intact.
        reloaded.unpin(id: pinnedFile.id)
        XCTAssertFalse(isSymlink(atPath: fileLinkPath))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileLinkPath))
        XCTAssertTrue(FileManager.default.fileExists(atPath: originalFile.path))
        XCTAssertEqual(try String(contentsOf: originalFile, encoding: .utf8), filePayload)

        reloaded.unpin(id: pinnedFolder.id)
        XCTAssertFalse(isSymlink(atPath: folderLinkPath))
        XCTAssertTrue(FileManager.default.fileExists(atPath: nestedFile.path))
    }

    @MainActor
    func testBrokenSymlinkDetectedHonestlyWhenOriginalMovedOrDeleted() throws {
        let ws = try makeWorkspace()
        defer { ws.cleanup() }
        let tempRoot = ws.root
        let storeFileURL = ws.storeFileURL
        let linksDirURL = ws.linksDirURL
        let ephemeralFile = tempRoot.appendingPathComponent("ephemeral.txt")
        try "temp".write(to: ephemeralFile, atomically: true, encoding: .utf8)

        let store = EdgePinnedDockStore(fileURL: storeFileURL, linksDirectoryURL: linksDirURL)
        let pinned = try store.pin(fileURL: ephemeralFile)
        let linkPath = try XCTUnwrap(pinned.managedSymlinkPath)

        XCTAssertTrue(store.isTargetAvailable(pinned))

        try FileManager.default.removeItem(at: ephemeralFile)
        XCTAssertTrue(isSymlink(atPath: linkPath))
        XCTAssertFalse(store.isTargetAvailable(pinned))

        store.unpin(id: pinned.id)
        XCTAssertFalse(isSymlink(atPath: linkPath))
    }

    // MARK: - Update, Move, Reorder, Filter & Deduplication

    @MainActor
    func testUpdateMoveReorderFilterAndDeduplication() throws {
        let ws = try makeWorkspace()
        defer { ws.cleanup() }
        let tempRoot = ws.root
        let store = EdgePinnedDockStore(fileURL: ws.storeFileURL, linksDirectoryURL: ws.linksDirURL)

        let web1 = try store.pin(urlString: "http://127.0.0.1:3847/#overview", title: "WebOne", side: .left)
        let dupWeb1 = try store.pin(urlString: "http://127.0.0.1:3847/#overview", title: "WebOne Updated", side: .left, preferredWidth: 920)
        XCTAssertEqual(web1.id, dupWeb1.id)
        XCTAssertEqual(store.items.count, 1)
        XCTAssertEqual(dupWeb1.title, "WebOne Updated")
        XCTAssertEqual(dupWeb1.preferredWidth, 920)

        let web2 = try store.pin(urlString: "http://127.0.0.1:5678", title: "Workflow", side: .left)
        let mockApp = tempRoot.appendingPathComponent("Editor.app", isDirectory: true)
        try FileManager.default.createDirectory(at: mockApp, withIntermediateDirectories: true)
        let appItem = try store.pin(fileURL: mockApp, side: .left)

        let doc = tempRoot.appendingPathComponent("readme.txt")
        try "hello".write(to: doc, atomically: true, encoding: .utf8)
        let fileItem = try store.pin(fileURL: doc, side: .left)

        XCTAssertEqual(store.items(for: .left, filter: .all).count, 4)
        XCTAssertEqual(store.items(for: .left, filter: .web).map(\.id), [web1.id, web2.id])
        XCTAssertEqual(store.items(for: .left, filter: .apps).map(\.id), [appItem.id])
        XCTAssertEqual(store.items(for: .left, filter: .files).map(\.id), [fileItem.id])

        store.update(id: web2.id, title: "Workflow Studio", iconSymbol: "bolt", preferredWidth: 2500)
        let updatedWeb2 = try XCTUnwrap(store.item(for: web2.id))
        XCTAssertEqual(updatedWeb2.title, "Workflow Studio")
        XCTAssertEqual(updatedWeb2.iconSymbol, "bolt")
        XCTAssertEqual(updatedWeb2.preferredWidth, 1200)

        store.move(id: fileItem.id, offset: -2)
        XCTAssertEqual(store.items(for: .left).map(\.id), [web1.id, fileItem.id, web2.id, appItem.id])

        store.reorder(fromOffsets: IndexSet(integer: 0), toOffset: 4)
        XCTAssertEqual(store.items(for: .left).map(\.id), [fileItem.id, web2.id, appItem.id, web1.id])
    }

    // MARK: - URL Scheme Router

    @MainActor
    func testDockURLRouterParsingAndApply() throws {
        let ws = try makeWorkspace()
        defer { ws.cleanup() }
        let tempRoot = ws.root
        let storeFileURL = ws.storeFileURL
        let linksDirURL = ws.linksDirURL
        let webRoute = try EdgeDockURLRouter.parse(
            try XCTUnwrap(URL(string: "edgedeck://workbench/pin?url=http%3A%2F%2F127.0.0.1%3A3847%2F%23overview&side=left&title=OpsHub&width=880"))
        )
        XCTAssertEqual(
            webRoute,
            .pinWebURL(
                urlString: "http://127.0.0.1:3847/#overview",
                side: .left,
                title: "OpsHub",
                preferredWidth: 880
            )
        )

        let sampleFile = tempRoot.appendingPathComponent("guide.md")
        try "guide".write(to: sampleFile, atomically: true, encoding: .utf8)
        let encodedPath = try XCTUnwrap(sampleFile.path.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed))
        let dockRoute = try EdgeDockURLRouter.parse(
            try XCTUnwrap(URL(string: "edgedeck://dock/pin?path=\(encodedPath)&side=left&title=Guide"))
        )
        XCTAssertEqual(
            dockRoute,
            .pinFilePath(
                path: sampleFile.path,
                side: .left,
                title: "Guide",
                preferFolderLink: false,
                preferredWidth: nil
            )
        )

        let store = EdgePinnedDockStore(fileURL: storeFileURL, linksDirectoryURL: linksDirURL)
        let appliedWeb = try store.apply(webRoute)
        let appliedFile = try store.apply(dockRoute)
        XCTAssertEqual(appliedWeb.kind, .webURL)
        XCTAssertEqual(appliedWeb.preferredWidth, 880)
        XCTAssertEqual(appliedFile.kind, .fileLink)
        XCTAssertTrue(store.isTargetAvailable(appliedFile))

        // Invalid / unsafe routes rejected.
        XCTAssertThrowsError(try EdgeDockURLRouter.parse(try XCTUnwrap(URL(string: "edgedeck://workbench/pin?url=javascript:alert(1)"))))
        XCTAssertThrowsError(try EdgeDockURLRouter.parse(try XCTUnwrap(URL(string: "edgedeck://workbench/pin?url=https://example.com&side=bottom"))))
        XCTAssertThrowsError(try EdgeDockURLRouter.parse(try XCTUnwrap(URL(string: "edgedeck://dock/pin?path=relative/file.txt"))))
        XCTAssertThrowsError(try EdgeDockURLRouter.parse(try XCTUnwrap(URL(string: "edgedeck://unknown/pin?url=https://example.com"))))
    }

    private func isSymlink(atPath path: String) -> Bool {
        var st = stat()
        guard Darwin.lstat(path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFLNK
    }
}
