import AppKit
@testable import EdgeDeck
@testable import EdgeDeckCore
import Foundation
import SwiftUI
import XCTest

final class EdgeDockDragChooserAndMemoryTests: XCTestCase {
    private var suiteName: String!
    private var isolatedDefaults: UserDefaults!
    private var tempRoot: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        suiteName = "io.edgedeck.dock.chooser.memory.\(UUID().uuidString)"
        isolatedDefaults = UserDefaults(suiteName: suiteName)!
        isolatedDefaults.removePersistentDomain(forName: suiteName)
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("edgedeck-dock-ux-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let suiteName {
            isolatedDefaults?.removePersistentDomain(forName: suiteName)
        }
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
        isolatedDefaults = nil
        suiteName = nil
        tempRoot = nil
        try super.tearDownWithError()
    }

    // MARK: - 1. Tab Key Round-Tripping, Staging Shelf Rename & Initial Resolution

    @MainActor
    func testDockTabKeyRoundTrippingAndStagingTabTitle() {
        let allTabs: [EdgeWorkspaceDockTab] = [
            .pinned(.all),
            .pinned(.web),
            .pinned(.apps),
            .projects,
            .pinned(.files),
            .screenshots,
        ]
        let expectedKeys = ["all", "web", "apps", "projects", "files", "screenshots"]

        XCTAssertEqual(allTabs.map(\.rawKey), expectedKeys)
        XCTAssertEqual(EdgeWorkspaceDockTab.screenshots.title, "中转架")
        for tab in allTabs {
            XCTAssertEqual(EdgeWorkspaceDockTab(rawKey: tab.rawKey), tab)
        }
        XCTAssertEqual(EdgeWorkspaceDockTab(rawKey: "  FILES \n"), .pinned(.files))
        XCTAssertEqual(EdgeWorkspaceDockTab(rawKey: "unknown-tab"), .pinned(.all))
        XCTAssertEqual(EdgeWorkspaceDockTab(rawKey: ""), .pinned(.all))
    }

    @MainActor
    func testInitialTabResolutionHonorsExplicitRailModeAndPersistedTab() {
        XCTAssertEqual(
            EdgeWorkspaceDockTab.resolveInitialTab(initialRailMode: .list, savedTabRaw: "files"),
            .pinned(.files)
        )
        XCTAssertEqual(
            EdgeWorkspaceDockTab.resolveInitialTab(initialRailMode: .list, savedTabRaw: "screenshots"),
            .screenshots
        )
        XCTAssertEqual(
            EdgeWorkspaceDockTab.resolveInitialTab(initialRailMode: .screenshots, savedTabRaw: "files"),
            .screenshots
        )
        XCTAssertEqual(
            EdgeWorkspaceDockTab.resolveInitialTab(initialRailMode: .projects, savedTabRaw: "web"),
            .projects
        )
    }

    @MainActor
    func testDropDestinationMapsToLiveDockTabs() {
        XCTAssertEqual(EdgeWorkspaceDockTab(dropDestination: .staging), .screenshots)
        XCTAssertEqual(EdgeWorkspaceDockTab(dropDestination: .screenshots), .screenshots)
        XCTAssertEqual(EdgeWorkspaceDockTab(dropDestination: .workbench), .pinned(.web))
        XCTAssertEqual(EdgeWorkspaceDockTab(dropDestination: .files), .pinned(.files))
        XCTAssertEqual(EdgeWorkspaceDockTab(dropDestination: .aiApp), .pinned(.apps))
    }

    @MainActor
    func testPreferredTabAndDisplayHonorsDestinationGroupTagOverrides() throws {
        let store = EdgePinnedDockStore(
            fileURL: tempRoot.appendingPathComponent("pinned.json"),
            linksDirectoryURL: tempRoot.appendingPathComponent("links", isDirectory: true)
        )

        let htmlURL = tempRoot.appendingPathComponent("workbench.html")
        try "<html><body>Hello</body></html>".write(to: htmlURL, atomically: true, encoding: .utf8)

        let pdfURL = tempRoot.appendingPathComponent("spec.pdf")
        try Data("%PDF-1.4".utf8).write(to: pdfURL)

        let pinnedHTMLAsFile = store.pin(droppedURLs: [htmlURL], side: .left, destination: .files)
        let htmlItem = try XCTUnwrap(pinnedHTMLAsFile.first)
        XCTAssertEqual(htmlItem.kind, .fileLink)
        XCTAssertEqual(EdgeWorkspaceDockTab.preferredPinnedTab(for: htmlItem), .pinned(.files))
        XCTAssertTrue(EdgeWorkspaceDockTab.pinned(.files).displays(htmlItem))
        XCTAssertFalse(EdgeWorkspaceDockTab.pinned(.web).displays(htmlItem))
        XCTAssertEqual(store.highlightedItemID, htmlItem.id)

        let pinnedPDFAsWorkbench = store.pin(droppedURLs: [pdfURL], side: .left, destination: .workbench)
        let pdfItem = try XCTUnwrap(pinnedPDFAsWorkbench.first)
        XCTAssertEqual(EdgeWorkspaceDockTab.preferredPinnedTab(for: pdfItem), .pinned(.web))
        XCTAssertTrue(EdgeWorkspaceDockTab.pinned(.web).displays(pdfItem))
        XCTAssertEqual(store.highlightedItemID, pdfItem.id)
    }

    // MARK: - 2. 0ms Drop Overlay: Safe Staging Default, 3 Override Slots & Incompatibility Gating

    @MainActor
    func testDefaultDropIsSafeStagingAndOverrideSlotsRevertWhenLeavingStrip() throws {
        var switched: [EdgeDropDestination] = []
        let coordinator = EdgeDropDestinationCoordinator { dest in
            switched.append(dest)
        }

        let frames: [EdgeDropDestination: CGRect] = [
            .workbench: CGRect(x: 16, y: 40, width: 92, height: 52),
            .files: CGRect(x: 114, y: 40, width: 92, height: 52),
            .aiApp: CGRect(x: 212, y: 40, width: 92, height: 52),
            .staging: CGRect(x: 10, y: 108, width: 300, height: 480),
        ]
        coordinator.syncDestinationFrames(frames)

        let htmlURL = tempRoot.appendingPathComponent("preview.html")
        try "<html><body><h1>Demo</h1></body></html>".write(to: htmlURL, atomically: true, encoding: .utf8)

        coordinator.beginDrag(urls: [htmlURL])
        XCTAssertTrue(coordinator.isDraggingOverDock)
        // Main canvas default is ALWAYS safe `.staging` so temporary HTML never pollutes permanent 工作台.
        XCTAssertEqual(coordinator.suggestedDestination, .staging)
        XCTAssertEqual(coordinator.effectiveDestination, .staging)
        XCTAssertEqual(coordinator.recommendedOverrideDestination, .workbench)
        XCTAssertEqual(coordinator.activeDragLabel, "preview.html")

        // Hover over `[📁 存入文件]` override slot -> immediately selects `.files`.
        let hit = coordinator.updateDragLocation(CGPoint(x: 150, y: 60))
        XCTAssertEqual(hit, .files)
        XCTAssertTrue(coordinator.isHoveringChooserStrip)
        XCTAssertEqual(coordinator.selectedDestination, .files)
        XCTAssertEqual(coordinator.effectiveDestination, .files)
        XCTAssertEqual(switched, [.files])

        // Move cursor back onto 80%+ main canvas -> safely reverts to `.staging`.
        let canvasHit = coordinator.updateDragLocation(CGPoint(x: 150, y: 260))
        XCTAssertEqual(canvasHit, .staging)
        XCTAssertFalse(coordinator.isHoveringChooserStrip)
        XCTAssertNil(coordinator.selectedDestination)
        XCTAssertEqual(coordinator.effectiveDestination, .staging)

        // End drag session resets transient state cleanly.
        coordinator.endDragSession()
        XCTAssertFalse(coordinator.isDraggingOverDock)
        XCTAssertNil(coordinator.selectedDestination)
        XCTAssertFalse(coordinator.isHoveringChooserStrip)
        XCTAssertNil(coordinator.activeDragLabel)
    }

    @MainActor
    func testIncompatibleOverrideSlotsAreDimmedAndRejected() throws {
        let coordinator = EdgeDropDestinationCoordinator()
        coordinator.syncDestinationFrames([
            .workbench: CGRect(x: 16, y: 40, width: 92, height: 52),
            .files: CGRect(x: 114, y: 40, width: 92, height: 52),
            .aiApp: CGRect(x: 212, y: 40, width: 92, height: 52),
        ])

        // Plain text snippet: incompatible with `.workbench` and `.files`, compatible with `.staging` and `.aiApp`.
        coordinator.beginDrag(
            payload: EdgeDropPayloadDescriptor(
                urls: [],
                strings: ["这是一段临时文本"],
                hasAIAgentTargets: true
            )
        )
        XCTAssertTrue(coordinator.isCompatible(.staging))
        XCTAssertFalse(coordinator.isCompatible(.workbench))
        XCTAssertFalse(coordinator.isCompatible(.files))
        XCTAssertTrue(coordinator.isCompatible(.aiApp))

        // Hovering incompatible `.workbench` slot MUST NOT select it; stays safely on `.staging`.
        XCTAssertNil(coordinator.updateDragLocation(CGPoint(x: 40, y: 60)))
        XCTAssertEqual(coordinator.effectiveDestination, .staging)

        // Hovering compatible `.aiApp` slot selects `.aiApp`.
        XCTAssertEqual(coordinator.updateDragLocation(CGPoint(x: 240, y: 60)), .aiApp)
        XCTAssertEqual(coordinator.effectiveDestination, .aiApp)
    }

    @MainActor
    func testDestinationSuggestionsCoverImagesWebAndIndexFolder() throws {
        let pngURL = tempRoot.appendingPathComponent("shot.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: pngURL)
        XCTAssertEqual(EdgeDropDestination.suggest(urls: [pngURL]), .staging)

        let webDir = tempRoot.appendingPathComponent("demo-site", isDirectory: true)
        try FileManager.default.createDirectory(at: webDir, withIntermediateDirectories: true)
        try "<html></html>".write(
            to: webDir.appendingPathComponent("index.html"),
            atomically: true,
            encoding: .utf8
        )
        XCTAssertEqual(EdgeDropDestination.suggest(urls: [webDir]), .workbench)

        let pdfURL = tempRoot.appendingPathComponent("notes.pdf")
        try Data("%PDF".utf8).write(to: pdfURL)
        XCTAssertEqual(EdgeDropDestination.suggest(urls: [pdfURL]), .files)
    }

    // MARK: - 3. Window-Level DropCoordinatorView HitTest & Filter-Safe Inbound Drop

    @MainActor
    func testDropCoordinatorViewReturnsNilFromHitTestOutsideDragSessions() {
        let coordinatorView = DropCoordinatorView(frame: NSRect(x: 0, y: 0, width: 320, height: 640))
        XCTAssertFalse(coordinatorView.isActiveDragSession)
        // Must return nil outside drag sessions so clicks, scrolls, and SwiftUI controls pass through untouched.
        XCTAssertNil(coordinatorView.hitTest(NSPoint(x: 120, y: 200)))
        XCTAssertNil(coordinatorView.hitTest(NSPoint(x: 10, y: 10)))
    }

    @MainActor
    func testDroppingHTMLPDFAndRawTextWhileInImagesOnlyFilterLandsInStagingWithoutImageError() throws {
        let appPaths = EdgeAppPaths(baseURL: tempRoot.appendingPathComponent("app-support", isDirectory: true))
        let stagingStore = EdgeStagingShelfStore(paths: appPaths)
        let pinnedStore = EdgePinnedDockStore(
            fileURL: tempRoot.appendingPathComponent("pinned-staging.json"),
            linksDirectoryURL: tempRoot.appendingPathComponent("links-staging", isDirectory: true)
        )
        let screenshotStore = EdgeScreenshotShelfStore(
            paths: appPaths,
            preferences: EdgeDeckPreferences(defaults: isolatedDefaults),
            systemScreencaptureDefaults: isolatedDefaults
        )
        let controller = EdgeDrawerController(
            side: .left,
            pinnedStore: pinnedStore,
            screenshotStore: screenshotStore,
            stagingStore: stagingStore
        )

        // Start in "仅看图片" filter mode to verify the exact regression scenario!
        stagingStore.filterMode = .imagesOnly

        // 1. Drop an `.html` file onto the main canvas
        let htmlURL = tempRoot.appendingPathComponent("微信日报.html")
        try "<html><body><h1>今日简报</h1></body></html>".write(to: htmlURL, atomically: true, encoding: .utf8)
        let pbHTML = NSPasteboard.withUniqueName()
        defer { pbHTML.releaseGlobally() }
        pbHTML.writeObjects([htmlURL as NSURL])

        XCTAssertTrue(controller.handlePerformPasteboardDrop(at: CGPoint(x: 150, y: 300), pasteboard: pbHTML))
        XCTAssertEqual(controller.lastDropDestination, .staging)
        // Auto-switches from imagesOnly -> all so the user sees the dropped HTML card immediately!
        XCTAssertEqual(stagingStore.filterMode, .all)
        XCTAssertEqual(stagingStore.items.first?.kind, .html)
        XCTAssertEqual(stagingStore.items.first?.filename, "微信日报.html")
        // Permanent 工作台 MUST NOT be polluted by temporary main-canvas drops!
        XCTAssertTrue(pinnedStore.items(for: .left).isEmpty)
        XCTAssertNil(stagingStore.lastErrorMessage)
        XCTAssertNil(screenshotStore.lastErrorMessage)

        // 2. Switch back to `.imagesOnly`, drop a `.pdf` file
        stagingStore.filterMode = .imagesOnly
        let pdfURL = tempRoot.appendingPathComponent("报告.pdf")
        try Data("%PDF-1.4\nhello".utf8).write(to: pdfURL)
        let pbPDF = NSPasteboard.withUniqueName()
        defer { pbPDF.releaseGlobally() }
        pbPDF.writeObjects([pdfURL as NSURL])

        XCTAssertTrue(controller.handlePerformPasteboardDrop(at: CGPoint(x: 150, y: 300), pasteboard: pbPDF))
        XCTAssertEqual(stagingStore.filterMode, .all)
        XCTAssertEqual(stagingStore.items.first?.kind, .file)
        XCTAssertEqual(stagingStore.items.first?.filename, "报告.pdf")
        XCTAssertNil(stagingStore.lastErrorMessage)

        // 3. Switch back to `.imagesOnly`, drop raw HTML + plain text
        stagingStore.filterMode = .imagesOnly
        let pbRawHTML = NSPasteboard.withUniqueName()
        defer { pbRawHTML.releaseGlobally() }
        pbRawHTML.declareTypes([.html, .string], owner: nil)
        pbRawHTML.setString("<div><h2>剪藏卡片</h2></div>", forType: .html)
        pbRawHTML.setString("剪藏卡片", forType: .string)

        XCTAssertTrue(controller.handlePerformPasteboardDrop(at: CGPoint(x: 150, y: 300), pasteboard: pbRawHTML))
        XCTAssertEqual(stagingStore.filterMode, .all)
        XCTAssertEqual(stagingStore.items.first?.kind, .html)
        XCTAssertNil(stagingStore.lastErrorMessage)
    }

    // MARK: - 4. WKWebView Per-Item Sandbox Isolation for Staged HTML

    @MainActor
    func testStagedHTMLPreviewStrictlyLocksWKWebViewReadAccessToSingleItemUUIDDirectory() throws {
        let appPaths = EdgeAppPaths(baseURL: tempRoot.appendingPathComponent("sandbox-support", isDirectory: true))
        let stagingStore = EdgeStagingShelfStore(paths: appPaths)

        let htmlA = tempRoot.appendingPathComponent("cardA.html")
        let htmlB = tempRoot.appendingPathComponent("cardB.html")
        try "<html><body>Card A</body></html>".write(to: htmlA, atomically: true, encoding: .utf8)
        try "<html><body>Secret Card B</body></html>".write(to: htmlB, atomically: true, encoding: .utf8)

        let stagedA = try XCTUnwrap(try stagingStore.stageFileURLs([htmlA]).first)
        let stagedB = try XCTUnwrap(try stagingStore.stageFileURLs([htmlB]).first)

        let readAccessA = EdgePinnedWebWorkbenchView.readAccessDirectory(for: stagedA)
        XCTAssertEqual(readAccessA.lastPathComponent, stagedA.id.uuidString)

        // Allowed: file inside stagedA's own <uuid>/ folder and about:blank
        XCTAssertTrue(EdgePinnedWebWorkbenchView.shouldAllowNavigation(to: stagedA.fileURL, for: stagedA))
        XCTAssertTrue(EdgePinnedWebWorkbenchView.shouldAllowNavigation(to: URL(string: "about:blank")!, for: stagedA))

        // Blocked: cross-directory read into sibling stagedB's <uuid>/ folder!
        XCTAssertFalse(EdgePinnedWebWorkbenchView.shouldAllowNavigation(to: stagedB.fileURL, for: stagedA))
        let traversalURL = stagedA.sandboxDirectoryURL
            .appendingPathComponent("../\(stagedB.id.uuidString)/cardB.html")
        XCTAssertFalse(EdgePinnedWebWorkbenchView.shouldAllowNavigation(to: traversalURL, for: stagedA))
        XCTAssertFalse(EdgePinnedWebWorkbenchView.shouldAllowNavigation(to: URL(string: "javascript:alert(1)")!, for: stagedA))
        XCTAssertFalse(EdgePinnedWebWorkbenchView.shouldAllowNavigation(to: URL(string: "data:text/html,hi")!, for: stagedA))

        // Ephemeral EdgePinnedItem bridge also locks strictly to <item-uuid>/
        let previewPinnedItem = EdgePinnedWebWorkbenchView.makeStagedPreviewItem(for: stagedA)
        XCTAssertEqual(
            EdgePinnedWebWorkbenchView.readAccessDirectory(for: previewPinnedItem),
            readAccessA
        )
        XCTAssertTrue(EdgePinnedWebWorkbenchView.shouldAllowNavigation(to: stagedA.fileURL, for: previewPinnedItem))
        XCTAssertFalse(EdgePinnedWebWorkbenchView.shouldAllowNavigation(to: stagedB.fileURL, for: previewPinnedItem))
    }

    // MARK: - 5. Universal Outbound Drag (Pure [NSURL] Default + Option Rich Fallback + Drag Refcount Lock)

    @MainActor
    func testUniversalDragSourceWritesPureFileURLByDefaultAndLocksDragRefCount() throws {
        let appPaths = EdgeAppPaths(baseURL: tempRoot.appendingPathComponent("outbound-support", isDirectory: true))
        let stagingStore = EdgeStagingShelfStore(paths: appPaths, dragGracePeriodSeconds: 60)

        let htmlURL = tempRoot.appendingPathComponent("分享页.html")
        try "<!DOCTYPE html><html><head><meta charset=\"utf-8\"></head><body>你好世界</body></html>"
            .write(to: htmlURL, atomically: true, encoding: .utf8)
        let stagedHTML = try XCTUnwrap(try stagingStore.stageFileURLs([htmlURL]).first)

        // Default outbound drag (Option NOT pressed) -> PURE [NSURL] ONLY (zero public.html / NSStringPboardType)!
        let defaultPayload = try XCTUnwrap(
            EdgeUniversalDragPayload.forStagingItems(
                [stagedHTML],
                stagingStore: stagingStore,
                optionKeyPressed: false
            )
        )
        let defaultDraggingItems = DragSourceView.buildDraggingItems(payload: defaultPayload)
        XCTAssertEqual(defaultDraggingItems.count, 1)

        let defaultPB = NSPasteboard.withUniqueName()
        defer { defaultPB.releaseGlobally() }
        defaultPB.clearContents()
        defaultPB.writeObjects(defaultPayload.writers)
        let defaultItemTypes = Set((defaultPB.pasteboardItems?.first?.types ?? []).map(\.rawValue))
        XCTAssertTrue(defaultItemTypes.contains(NSPasteboard.PasteboardType.fileURL.rawValue))
        XCTAssertFalse(defaultItemTypes.contains(NSPasteboard.PasteboardType.html.rawValue))
        XCTAssertFalse(defaultItemTypes.contains(NSPasteboard.PasteboardType.string.rawValue))

        // Option key pressed -> attaches public.html + public.utf8-plain-text
        let optionPayload = try XCTUnwrap(
            EdgeUniversalDragPayload.forStagingItems(
                [stagedHTML],
                stagingStore: stagingStore,
                optionKeyPressed: true
            )
        )
        let optionPB = NSPasteboard.withUniqueName()
        defer { optionPB.releaseGlobally() }
        optionPB.clearContents()
        optionPB.writeObjects(optionPayload.writers)
        let optionItemTypes = Set((optionPB.pasteboardItems?.first?.types ?? []).map(\.rawValue))
        XCTAssertTrue(optionItemTypes.contains(NSPasteboard.PasteboardType.html.rawValue))
        XCTAssertTrue(optionItemTypes.contains(NSPasteboard.PasteboardType.string.rawValue))

        // Permanent 工作台 `.localHTML` card ALSO writes PURE [NSURL] by default!
        let pinnedStore = EdgePinnedDockStore(
            fileURL: tempRoot.appendingPathComponent("pinned-outbound.json"),
            linksDirectoryURL: tempRoot.appendingPathComponent("links-outbound", isDirectory: true)
        )
        let pinnedHTML = try XCTUnwrap(pinnedStore.pin(droppedURLs: [htmlURL], side: .left, destination: .workbench).first)
        let pinnedPayload = try XCTUnwrap(
            EdgeUniversalDragPayload.forPinnedItems([pinnedHTML], optionKeyPressed: false)
        )
        let pinnedPB = NSPasteboard.withUniqueName()
        defer { pinnedPB.releaseGlobally() }
        pinnedPB.clearContents()
        pinnedPB.writeObjects(pinnedPayload.writers)
        let pinnedItemTypes = Set((pinnedPB.pasteboardItems?.first?.types ?? []).map(\.rawValue))
        XCTAssertTrue(pinnedItemTypes.contains(NSPasteboard.PasteboardType.fileURL.rawValue))
        XCTAssertFalse(pinnedItemTypes.contains(NSPasteboard.PasteboardType.html.rawValue))
        XCTAssertFalse(pinnedItemTypes.contains(NSPasteboard.PasteboardType.string.rawValue))

        // Verify DragSourceView acquires & releases activeDragRefCount on stagingStore!
        let dragView = DragSourceView(frame: NSRect(x: 0, y: 0, width: 120, height: 60))
        XCTAssertEqual(stagingStore.activeDragRefCount(for: stagedHTML.id), 0)
        dragView.acquireDragLocks(for: defaultPayload)
        XCTAssertEqual(stagingStore.activeDragRefCount(for: stagedHTML.id), 1)
        XCTAssertTrue(EdgeOutboundDragState.shared.isDragging)
        XCTAssertTrue(stagingStore.isDragLocked(stagedHTML.id))

        let dragEndTime = Date()
        dragView.releaseDragLocks(now: dragEndTime)
        XCTAssertEqual(stagingStore.activeDragRefCount(for: stagedHTML.id), 0)
        XCTAssertFalse(EdgeOutboundDragState.shared.isDragging)
        // Still protected inside 60s post-drag grace window!
        XCTAssertTrue(stagingStore.isDragLocked(stagedHTML.id, now: dragEndTime.addingTimeInterval(30)))
        XCTAssertFalse(stagingStore.isDragLocked(stagedHTML.id, now: dragEndTime.addingTimeInterval(65)))
    }

    // MARK: - 6. Scroll-Offset & Tab/Layout Memory Persistence

    @MainActor
    func testScrollMemoryMathClampingAndSufficiencyChecks() {
        XCTAssertEqual(EdgeScrollMemoryMath.clampedOffset(targetY: -40, documentHeight: 900, viewportHeight: 400), 0)
        XCTAssertEqual(EdgeScrollMemoryMath.clampedOffset(targetY: .nan, documentHeight: 900, viewportHeight: 400), 0)
        XCTAssertEqual(EdgeScrollMemoryMath.clampedOffset(targetY: 220, documentHeight: 900, viewportHeight: 400), 220)
        XCTAssertEqual(EdgeScrollMemoryMath.clampedOffset(targetY: 750, documentHeight: 900, viewportHeight: 400), 500)
        XCTAssertEqual(EdgeScrollMemoryMath.clampedOffset(targetY: 120, documentHeight: 300, viewportHeight: 400), 0)

        XCTAssertFalse(
            EdgeScrollMemoryMath.hasSufficientContentHeight(targetY: 320, documentHeight: 420, viewportHeight: 400)
        )
        XCTAssertTrue(
            EdgeScrollMemoryMath.hasSufficientContentHeight(targetY: 320, documentHeight: 740, viewportHeight: 400)
        )
    }

    @MainActor
    func testPreferencesPersistsTabScrollOffsetsAndLayoutAcrossReload() {
        let prefs = EdgeDeckPreferences(defaults: isolatedDefaults)
        prefs.lastSelectedDockTabRaw = "files"
        prefs.pinnedLayoutMode = .grid
        prefs.pinnedSortMode = .frequency
        prefs.setDockScrollOffset(248.5, forTab: "all")
        prefs.setDockScrollOffset(112.0, forTab: "files")
        prefs.setDockScrollOffset(64.5, forTab: "screenshots")

        let reloaded = EdgeDeckPreferences(defaults: isolatedDefaults)
        XCTAssertEqual(reloaded.lastSelectedDockTabRaw, "files")
        XCTAssertEqual(reloaded.pinnedLayoutMode, .grid)
        XCTAssertEqual(reloaded.pinnedSortMode, .frequency)
        XCTAssertEqual(reloaded.dockScrollOffset(forTab: "all"), 248.5, accuracy: 0.01)
        XCTAssertEqual(reloaded.dockScrollOffset(forTab: "files"), 112.0, accuracy: 0.01)
        XCTAssertEqual(reloaded.dockScrollOffset(forTab: "screenshots"), 64.5, accuracy: 0.01)
        XCTAssertEqual(reloaded.dockScrollOffset(forTab: "web"), 0, accuracy: 0.01)
    }

    // MARK: - 7. SwiftUI Render Smoke Tests (Dark & Light)

    @MainActor
    func testDropChooserMainCanvasAndStagingShelfRenderCleanlyInDarkAndLight() throws {
        let store = EdgePinnedDockStore(
            fileURL: tempRoot.appendingPathComponent("pinned.json"),
            linksDirectoryURL: tempRoot.appendingPathComponent("links", isDirectory: true)
        )
        let appPaths = EdgeAppPaths(baseURL: tempRoot.appendingPathComponent("render-support", isDirectory: true))
        let stagingStore = EdgeStagingShelfStore(paths: appPaths)
        let prefs = EdgeDeckPreferences(defaults: isolatedDefaults)
        let screenshotStore = EdgeScreenshotShelfStore(
            paths: appPaths,
            preferences: prefs,
            systemScreencaptureDefaults: isolatedDefaults
        )

        let item = try store.pin(urlString: "https://example.com", title: "示例工作台", side: .left)
        store.highlightTemporarily(item.id, durationSeconds: 6.0)
        _ = try stagingStore.stageHTMLString("<h1>中转 HTML 卡片</h1>", suggestedTitle: "活动页")
        _ = try stagingStore.stagePlainText("一段随手暂存的文本片段")

        let coordinator = EdgeDropDestinationCoordinator()
        coordinator.beginDrag(urls: [URL(string: "https://example.com")!])

        for (scheme, appearance) in [(ColorScheme.dark, EdgeAppearanceMode.obsidian), (.light, .porcelain)] {
            let chooserHost = NSHostingView(
                rootView: VStack(spacing: 8) {
                    EdgeDropMainCanvasOverlay(coordinator: coordinator)
                        .frame(height: 220)
                    EdgeDropDestinationInsertionBanner(coordinator: coordinator)
                    EdgePinnedItemRow(
                        item: item,
                        isAvailable: true,
                        isActive: false,
                        isRunning: false,
                        isHighlighted: store.highlightedItemID == item.id,
                        isGroupedView: true,
                        openWebExternally: false,
                        onPrimaryAction: {},
                        onQuickCopy: {},
                        onInlinePreview: nil,
                        onPopout: nil
                    )
                    EdgePinnedGridTile(
                        item: item,
                        isAvailable: true,
                        isActive: false,
                        isRunning: false,
                        isHighlighted: store.highlightedItemID == item.id,
                        onPrimaryAction: {},
                        onQuickCopy: {}
                    )
                    EdgeScreenshotShelfView(
                        store: screenshotStore,
                        stagingStore: stagingStore,
                        preferences: prefs
                    )
                    .frame(height: 240)
                }
                .frame(width: 312)
                .environment(\.colorScheme, scheme)
                .environment(\.edgeAppearanceMode, appearance)
            )
            chooserHost.frame = NSRect(x: 0, y: 0, width: 312, height: 680)
            chooserHost.layoutSubtreeIfNeeded()
            XCTAssertGreaterThan(chooserHost.fittingSize.height, 200)
        }

        store.clearHighlight()
        XCTAssertNil(store.highlightedItemID)
    }

    @MainActor
    func testAppDropAfterFileDropResolvesToAppsTabWithoutStaleDestinationHijack() throws {
        let store = EdgePinnedDockStore(
            fileURL: tempRoot.appendingPathComponent("pinned-stale.json"),
            linksDirectoryURL: tempRoot.appendingPathComponent("links-stale", isDirectory: true)
        )
        let coordinator = EdgeDropDestinationCoordinator()

        let pdfURL = tempRoot.appendingPathComponent("brief.pdf")
        try Data("%PDF".utf8).write(to: pdfURL)
        _ = store.pin(droppedURLs: [pdfURL], side: .left, destination: .files)
        coordinator.recordCompletedDrop(destination: .files)
        let nonceAfterFileDrop = coordinator.lastCompletedDropNonce
        XCTAssertEqual(coordinator.lastCompletedDropDestination, .files)

        // Subsequent app pin does not record a chooser destination; highlighted item resolves to `.apps`.
        let fakeAppURL = tempRoot.appendingPathComponent("SampleTool.app", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeAppURL, withIntermediateDirectories: true)
        let pinnedApps = store.pin(droppedURLs: [fakeAppURL], side: .left, destination: nil)
        let appItem = try XCTUnwrap(pinnedApps.first)

        XCTAssertEqual(appItem.kind, .application)
        XCTAssertEqual(store.highlightedItemID, appItem.id)
        XCTAssertEqual(coordinator.lastCompletedDropNonce, nonceAfterFileDrop)
        XCTAssertEqual(EdgeWorkspaceDockTab.preferredPinnedTab(for: appItem), .pinned(.apps))
        XCTAssertTrue(EdgeWorkspaceDockTab.pinned(.apps).displays(appItem))
        XCTAssertFalse(EdgeWorkspaceDockTab.pinned(.files).displays(appItem))
    }

    @MainActor
    func testOutboundAndInternalDragStatesDoNotClearOnInitialMouseRelease() {
        let outbound = EdgeOutboundDragState.shared
        let internalDrag = EdgeScreenshotInternalDragState.shared
        outbound.reset()
        internalDrag.endDrag()
        defer {
            outbound.reset()
            internalDrag.endDrag()
        }

        let sampleItem = EdgeScreenshotItem(
            url: tempRoot.appendingPathComponent("sample.png"),
            source: .staging,
            fileSizeBytes: 128,
            modifiedAt: Date(),
            pixelWidth: 100,
            pixelHeight: 80
        )

        _ = outbound.beginDrag()
        _ = internalDrag.beginDrag(items: [sampleItem])
        let dragStart = max(outbound.dragStartedAt, internalDrag.dragStartedAt)

        // First check right on mouse release (even after a > 0.45s drag) must NOT clear drag state.
        outbound.clearIfStale(now: dragStart + 2.0, maxIdleAfterRelease: 0.45, pressedMouseButtons: 0)
        internalDrag.clearIfStale(now: dragStart + 2.0, maxIdleAfterRelease: 0.45, pressedMouseButtons: 0)
        XCTAssertTrue(outbound.isDragging)
        XCTAssertTrue(internalDrag.isDragging)

        // Still within 0.45s grace window after release -> must stay active.
        outbound.clearIfStale(now: dragStart + 2.2, maxIdleAfterRelease: 0.45, pressedMouseButtons: 0)
        internalDrag.clearIfStale(now: dragStart + 2.2, maxIdleAfterRelease: 0.45, pressedMouseButtons: 0)
        XCTAssertTrue(outbound.isDragging)
        XCTAssertTrue(internalDrag.isDragging)

        // Past 0.45s idle after release -> stale recovery cleans up.
        outbound.clearIfStale(now: dragStart + 2.5, maxIdleAfterRelease: 0.45, pressedMouseButtons: 0)
        internalDrag.clearIfStale(now: dragStart + 2.5, maxIdleAfterRelease: 0.45, pressedMouseButtons: 0)
        XCTAssertFalse(outbound.isDragging)
        XCTAssertFalse(internalDrag.isDragging)
    }

    @MainActor
    func testDropCoordinatorRejectsDropWhileScreenshotInternalDragIsActive() throws {
        let appPaths = EdgeAppPaths(baseURL: tempRoot.appendingPathComponent("internal-drag-guard", isDirectory: true))
        let stagingStore = EdgeStagingShelfStore(paths: appPaths)
        let pinnedStore = EdgePinnedDockStore(
            fileURL: tempRoot.appendingPathComponent("pinned-guard.json"),
            linksDirectoryURL: tempRoot.appendingPathComponent("links-guard", isDirectory: true)
        )
        let screenshotStore = EdgeScreenshotShelfStore(
            paths: appPaths,
            preferences: EdgeDeckPreferences(defaults: isolatedDefaults),
            systemScreencaptureDefaults: isolatedDefaults
        )
        let controller = EdgeDrawerController(
            side: .left,
            pinnedStore: pinnedStore,
            screenshotStore: screenshotStore,
            stagingStore: stagingStore
        )

        let pngURL = tempRoot.appendingPathComponent("dragged-out.png")
        try Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]).write(to: pngURL)
        let sampleItem = EdgeScreenshotItem(
            url: pngURL,
            source: .staging,
            fileSizeBytes: 8,
            modifiedAt: Date(),
            pixelWidth: 10,
            pixelHeight: 10
        )

        let sessionID = EdgeScreenshotInternalDragState.shared.beginDrag(items: [sampleItem])
        defer { EdgeScreenshotInternalDragState.shared.endDrag(sessionID: sessionID) }

        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        pb.writeObjects([pngURL as NSURL])

        XCTAssertFalse(controller.handlePerformPasteboardDrop(at: CGPoint(x: 150, y: 300), pasteboard: pb))
        XCTAssertTrue(stagingStore.items.isEmpty)
    }
}
