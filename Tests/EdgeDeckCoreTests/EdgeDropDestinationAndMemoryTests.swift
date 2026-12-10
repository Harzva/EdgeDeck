import CoreGraphics
import Foundation
import XCTest
@testable import EdgeDeckCore

@MainActor
final class EdgeDropDestinationAndMemoryTests: XCTestCase {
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
            .appendingPathComponent("edgedeck-drop-memory-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return TempWorkspace(
            root: root,
            storeFileURL: root.appendingPathComponent("pinned-workbenches.json"),
            linksDirURL: root.appendingPathComponent("PinnedLinks", isDirectory: true)
        )
    }

    // MARK: - 1. EdgeDropDestination Suggestion, Default Staging & Compatibility Rules

    func testDropDestinationSuggestionsAndCompatibility() throws {
        let ws = try makeWorkspace()
        defer { ws.cleanup() }

        let pngURL = ws.root.appendingPathComponent("shot.png")
        let jpgURL = ws.root.appendingPathComponent("photo.jpg")
        let htmlURL = ws.root.appendingPathComponent("board.html")
        let weblocURL = ws.root.appendingPathComponent("docs.webloc")
        let pdfURL = ws.root.appendingPathComponent("spec.pdf")

        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: pngURL)
        try Data([0xFF, 0xD8, 0xFF]).write(to: jpgURL)
        try "<html></html>".write(to: htmlURL, atomically: true, encoding: .utf8)
        try "webloc".write(to: weblocURL, atomically: true, encoding: .utf8)
        try "pdf".write(to: pdfURL, atomically: true, encoding: .utf8)

        let webFolder = ws.root.appendingPathComponent("site-folder", isDirectory: true)
        try FileManager.default.createDirectory(at: webFolder, withIntermediateDirectories: true)
        try "<html>index</html>".write(
            to: webFolder.appendingPathComponent("index.html"),
            atomically: true,
            encoding: .utf8
        )

        let plainFolder = ws.root.appendingPathComponent("notes-folder", isDirectory: true)
        try FileManager.default.createDirectory(at: plainFolder, withIntermediateDirectories: true)

        // Default safe drop is `.staging` and explicit override slots are `[.workbench, .files, .aiApp]`.
        XCTAssertEqual(EdgeDropDestination.defaultDestination, .staging)
        XCTAssertEqual(EdgeDropDestination.screenshots, .staging)
        XCTAssertEqual(EdgeDropDestination.explicitOverrideSlots, [.workbench, .files, .aiApp])

        // Images only -> staging (also equals .screenshots compat alias)
        XCTAssertEqual(EdgeDropDestination.suggest(urls: [pngURL], strings: []), .staging)
        XCTAssertEqual(EdgeDropDestination.suggest(urls: [pngURL, jpgURL], strings: []), .staging)
        XCTAssertEqual(EdgeDropDestination.suggest(urls: [], strings: [], hasRawImageData: true), .staging)

        // HTML / webloc / web URLs / folder with index.html -> workbench semantic hint
        XCTAssertEqual(EdgeDropDestination.suggest(urls: [htmlURL], strings: []), .workbench)
        XCTAssertEqual(EdgeDropDestination.suggest(urls: [weblocURL], strings: []), .workbench)
        XCTAssertEqual(EdgeDropDestination.suggest(urls: [webFolder], strings: []), .workbench)
        XCTAssertEqual(
            EdgeDropDestination.suggest(urls: [URL(string: "https://example.com/app")!], strings: []),
            .workbench
        )
        XCTAssertEqual(
            EdgeDropDestination.suggest(urls: [], strings: ["https://localhost:3182"]),
            .workbench
        )

        // Other files / folders / mixed non-workbench -> files
        XCTAssertEqual(EdgeDropDestination.suggest(urls: [pdfURL], strings: []), .files)
        XCTAssertEqual(EdgeDropDestination.suggest(urls: [plainFolder], strings: []), .files)
        XCTAssertEqual(EdgeDropDestination.suggest(urls: [pngURL, pdfURL], strings: []), .files)
        XCTAssertEqual(EdgeDropDestination.suggest(urls: [pngURL, htmlURL], strings: []), .workbench)

        // Compatibility checks (`isCompatible(with:)`):
        // 1) Pure PNG image: Staging OK, Files OK, AI App OK, Workbench INCOMPATIBLE (grays out)
        let imagePayload = EdgeDropPayloadDescriptor(urls: [pngURL], hasAIAgentTargets: true)
        XCTAssertTrue(EdgeDropDestination.staging.isCompatible(with: imagePayload))
        XCTAssertFalse(EdgeDropDestination.workbench.isCompatible(with: imagePayload))
        XCTAssertTrue(EdgeDropDestination.files.isCompatible(with: imagePayload))
        XCTAssertTrue(EdgeDropDestination.aiApp.isCompatible(with: imagePayload))

        // 2) HTML file: all 4 destinations compatible
        let htmlPayload = EdgeDropPayloadDescriptor(urls: [htmlURL], hasAIAgentTargets: true)
        XCTAssertTrue(EdgeDropDestination.staging.isCompatible(with: htmlPayload))
        XCTAssertTrue(EdgeDropDestination.workbench.isCompatible(with: htmlPayload))
        XCTAssertTrue(EdgeDropDestination.files.isCompatible(with: htmlPayload))
        XCTAssertTrue(EdgeDropDestination.aiApp.isCompatible(with: htmlPayload))

        // 3) Pure web URL: Staging & Workbench & AI OK, Files INCOMPATIBLE
        let webPayload = EdgeDropPayloadDescriptor(urls: [URL(string: "https://example.com")!], hasAIAgentTargets: true)
        XCTAssertTrue(EdgeDropDestination.staging.isCompatible(with: webPayload))
        XCTAssertTrue(EdgeDropDestination.workbench.isCompatible(with: webPayload))
        XCTAssertFalse(EdgeDropDestination.files.isCompatible(with: webPayload))
        XCTAssertTrue(EdgeDropDestination.aiApp.isCompatible(with: webPayload))

        // 4) No pinned AI apps: AI App slot grays out
        let noAIPayload = EdgeDropPayloadDescriptor(urls: [htmlURL], hasAIAgentTargets: false)
        XCTAssertFalse(EdgeDropDestination.aiApp.isCompatible(with: noAIPayload))
        XCTAssertNotNil(EdgeDropDestination.aiApp.incompatibilityReason(for: noAIPayload))
    }

    // MARK: - 2. EdgeDropDestinationCoordinator Safe Default Staging, Compatibility & Hover Revert

    func testDropDestinationCoordinatorSafeStagingDefaultAndCompatibilityGating() {
        var selectedCallbacks: [EdgeDropDestination] = []
        let coordinator = EdgeDropDestinationCoordinator { destination in
            selectedCallbacks.append(destination)
        }

        coordinator.syncDestinationFrames([
            .workbench: CGRect(x: 10, y: 10, width: 90, height: 34),
            .files: CGRect(x: 110, y: 10, width: 90, height: 34),
            .aiApp: CGRect(x: 210, y: 10, width: 90, height: 34),
        ])

        let htmlURL = URL(fileURLWithPath: "/tmp/demo-workbench.html")
        coordinator.beginDrag(urls: [htmlURL], strings: [])

        // Safe default on main canvas is ALWAYS `.staging` (never accidentally pollutes permanent workbench!)
        XCTAssertTrue(coordinator.isDraggingOverDock)
        XCTAssertEqual(coordinator.suggestedDestination, .staging)
        XCTAssertEqual(coordinator.recommendedOverrideDestination, .workbench)
        XCTAssertNil(coordinator.selectedDestination)
        XCTAssertEqual(coordinator.effectiveDestination, .staging)
        XCTAssertEqual(coordinator.activeDragLabel, "demo-workbench.html")

        // Hovering "存入文件" selects `.files` immediately and fires callback once.
        let hitFiles = coordinator.updateDragLocation(CGPoint(x: 140, y: 24))
        XCTAssertEqual(hitFiles, .files)
        XCTAssertTrue(coordinator.isHoveringChooserStrip)
        XCTAssertEqual(coordinator.selectedDestination, .files)
        XCTAssertEqual(coordinator.effectiveDestination, .files)
        XCTAssertEqual(selectedCallbacks, [.files])

        // Moving slightly within the same chip does not double-fire callback.
        _ = coordinator.updateDragLocation(CGPoint(x: 155, y: 26))
        XCTAssertEqual(selectedCallbacks, [.files])

        // Moving back down onto the 80%+ main canvas cleanly reverts selection to safe `.staging`.
        let missBody = coordinator.updateDragLocation(CGPoint(x: 150, y: 260))
        XCTAssertNil(missBody)
        XCTAssertFalse(coordinator.isHoveringChooserStrip)
        XCTAssertNil(coordinator.selectedDestination)
        XCTAssertEqual(coordinator.effectiveDestination, .staging)

        // Dragging an incompatible PNG over "固定工作台" ignores selection and stays `.staging`.
        coordinator.endDragSession()
        let pngURL = URL(fileURLWithPath: "/tmp/screenshot.png")
        coordinator.beginDrag(urls: [pngURL], strings: [], hasAIAgentTargets: false)
        XCTAssertFalse(coordinator.isCompatible(.workbench))
        XCTAssertFalse(coordinator.isCompatible(.aiApp))
        XCTAssertTrue(coordinator.isCompatible(.files))
        XCTAssertTrue(coordinator.isCompatible(.staging))

        let hitIncompatibleWorkbench = coordinator.updateDragLocation(CGPoint(x: 40, y: 24))
        XCTAssertNil(hitIncompatibleWorkbench)
        XCTAssertEqual(coordinator.effectiveDestination, .staging)

        // Ending the drag session resets all transient fields cleanly.
        coordinator.endDragSession()
        XCTAssertFalse(coordinator.isDraggingOverDock)
        XCTAssertNil(coordinator.selectedDestination)
        XCTAssertFalse(coordinator.isHoveringChooserStrip)
        XCTAssertNil(coordinator.activeDragLabel)
    }

    // MARK: - 3. Destination-Forced Pinning & Temporary Highlight

    func testPinnedStoreDestinationOverridesAndHighlight() throws {
        let ws = try makeWorkspace()
        defer { ws.cleanup() }

        let htmlFile = ws.root.appendingPathComponent("workbench.html")
        try "<html><body>WB</body></html>".write(to: htmlFile, atomically: true, encoding: .utf8)

        let pdfFile = ws.root.appendingPathComponent("report.pdf")
        try "pdf-content".write(to: pdfFile, atomically: true, encoding: .utf8)

        let siteDir = ws.root.appendingPathComponent("site-dir", isDirectory: true)
        try FileManager.default.createDirectory(at: siteDir, withIntermediateDirectories: true)
        try "<html>index</html>".write(
            to: siteDir.appendingPathComponent("index.html"),
            atomically: true,
            encoding: .utf8
        )

        let store = EdgePinnedDockStore(fileURL: ws.storeFileURL, linksDirectoryURL: ws.linksDirURL)

        // 1) Explicit .files destination on an .html file pins as .fileLink with groupTag == "files".
        let htmlAsFile = store.pin(droppedURLs: [htmlFile], side: .left, destination: .files)
        XCTAssertEqual(htmlAsFile.count, 1)
        let firstFile = try XCTUnwrap(htmlAsFile.first)
        XCTAssertEqual(firstFile.kind, .fileLink)
        XCTAssertEqual(firstFile.groupTag, "files")
        XCTAssertNotNil(firstFile.managedSymlinkPath)
        XCTAssertEqual(store.highlightedItemID, firstFile.id)
        XCTAssertTrue(EdgePinnedFilter.files.matches(firstFile))
        XCTAssertFalse(EdgePinnedFilter.web.matches(firstFile))

        // 2) Explicit .files destination on a folder containing index.html pins as .folderLink.
        let dirAsFile = store.pin(droppedURLs: [siteDir], side: .left, destination: .files)
        let firstDir = try XCTUnwrap(dirAsFile.first)
        XCTAssertEqual(firstDir.kind, .folderLink)
        XCTAssertEqual(firstDir.groupTag, "files")
        XCTAssertEqual(store.highlightedItemID, firstDir.id)

        // 3) Explicit .workbench destination on a regular PDF tags groupTag == "web" and shows under .web filter!
        let pdfInWorkbench = store.pin(droppedURLs: [pdfFile], side: .left, destination: .workbench)
        let firstPDF = try XCTUnwrap(pdfInWorkbench.first)
        XCTAssertEqual(firstPDF.kind, .fileLink)
        XCTAssertEqual(firstPDF.groupTag, "web")
        XCTAssertEqual(firstPDF.resolvedGroup, .webWorkbenches)
        XCTAssertTrue(EdgePinnedFilter.web.matches(firstPDF))
        XCTAssertFalse(EdgePinnedFilter.files.matches(firstPDF))
        XCTAssertEqual(store.highlightedItemID, firstPDF.id)

        let webGrouped = store.groupedItems(for: .left, sortMode: .manual, filter: .web)
        XCTAssertTrue(webGrouped.flatMap(\.items).contains(where: { $0.id == firstPDF.id }))

        // 4) apply(_ route:) (Finder right-click / URL scheme) highlights newly pinned item.
        let route = try EdgeDockURLRouter.parse(
            URL(string: "edgedeck://workbench/pin?path=\(htmlFile.path.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)!)")!
        )
        let routedItem = try store.apply(route)
        XCTAssertEqual(routedItem.kind, .localHTML)
        XCTAssertEqual(store.highlightedItemID, routedItem.id)
    }

    func testHighlightTemporarilyAutoClears() async throws {
        let ws = try makeWorkspace()
        defer { ws.cleanup() }
        let store = EdgePinnedDockStore(fileURL: ws.storeFileURL, linksDirectoryURL: ws.linksDirURL)
        let sampleID = UUID()

        store.highlightTemporarily(sampleID, durationSeconds: 0.12)
        XCTAssertEqual(store.highlightedItemID, sampleID)

        try await Task.sleep(for: .milliseconds(220))
        XCTAssertNil(store.highlightedItemID)
    }

    // MARK: - 4. EdgeDeckPreferences Position, Scroll Offset & Group Collapse Memory

    func testPreferencesPersistTabScrollOffsetsCollapsedGroupsAndLayout() {
        let suiteName = "io.edgedeck.tests.memory.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let prefs = EdgeDeckPreferences(defaults: defaults)
        XCTAssertEqual(prefs.lastSelectedDockTabRaw, "all")
        XCTAssertEqual(prefs.dockScrollOffset(forTab: "all"), 0)
        XCTAssertTrue(prefs.collapsedDockGroupIDs.isEmpty)

        prefs.lastSelectedDockTabRaw = "files"
        prefs.setDockScrollOffset(312.4, forTab: "files")
        prefs.setDockScrollOffset(88.0, forTab: "web")
        prefs.setDockScrollOffset(-25.0, forTab: "apps")
        prefs.setDockScrollOffset(.nan, forTab: "screenshots")
        prefs.setDockGroupCollapsed("webWorkbenches", collapsed: true)
        _ = prefs.toggleDockGroupCollapsed("files")
        prefs.pinnedLayoutMode = .grid
        prefs.pinnedSortMode = .manual

        // Reload fresh instance from same UserDefaults to verify real persistence.
        let reloaded = EdgeDeckPreferences(defaults: defaults)
        XCTAssertEqual(reloaded.lastSelectedDockTabRaw, "files")
        XCTAssertEqual(reloaded.dockScrollOffset(forTab: "files"), 312.5, accuracy: 0.5)
        XCTAssertEqual(reloaded.dockScrollOffset(forTab: "web"), 88.0, accuracy: 0.5)
        XCTAssertEqual(reloaded.dockScrollOffset(forTab: "apps"), 0.0)
        XCTAssertEqual(reloaded.dockScrollOffset(forTab: "screenshots"), 0.0)
        XCTAssertTrue(reloaded.isDockGroupCollapsed("webWorkbenches"))
        XCTAssertTrue(reloaded.isDockGroupCollapsed("files"))
        XCTAssertEqual(reloaded.pinnedLayoutMode, .grid)
        XCTAssertEqual(reloaded.pinnedSortMode, .manual)

        // Invalid tab raw values normalize back to "all".
        reloaded.lastSelectedDockTabRaw = "nonexistent-tab"
        XCTAssertEqual(reloaded.lastSelectedDockTabRaw, "all")

        // Setting scroll offset to 0 clears the stored offset cleanly.
        reloaded.setDockScrollOffset(0, forTab: "files")
        XCTAssertEqual(reloaded.dockScrollOffset(forTab: "files"), 0)
    }
}
