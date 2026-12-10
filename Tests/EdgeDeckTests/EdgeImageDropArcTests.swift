import AppKit
import EdgeDeckCore
import UniformTypeIdentifiers
import XCTest
@testable import EdgeDeck

final class EdgeImageDropArcTests: XCTestCase {
    @MainActor
    func testImageMenuUsesAdvertisedTypesWithoutReadingPixels() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        pasteboard.declareTypes([.png], owner: nil)
        XCTAssertTrue(EdgeImageDropArcController.offersImageActions(for: pasteboard))

        pasteboard.declareTypes([.string], owner: nil)
        pasteboard.setString("A text drag", forType: .string)
        XCTAssertFalse(EdgeImageDropArcController.offersImageActions(for: pasteboard))
    }

    @MainActor
    func testImageMenuPreservesOrdinaryFileAndMixedDrags() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let image = NSURL(fileURLWithPath: "/example/image.jpeg")
        let document = NSURL(fileURLWithPath: "/example/document.pdf")

        XCTAssertTrue(pasteboard.writeObjects([image]))
        XCTAssertTrue(EdgeImageDropArcController.offersImageActions(for: pasteboard))

        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.writeObjects([image, document]))
        XCTAssertFalse(EdgeImageDropArcController.offersImageActions(for: pasteboard))
    }

    @MainActor
    func testOfferedActionsDistinguishImageAndDocumentPromises() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let delegate = TestPromiseDelegate()
        let image = NSFilePromiseProvider(fileType: UTType.jpeg.identifier, delegate: delegate)
        let document = NSFilePromiseProvider(fileType: UTType.pdf.identifier, delegate: delegate)

        XCTAssertTrue(pasteboard.writeObjects([image]))
        XCTAssertTrue(EdgeImageDropArcController.offersImageActions(for: pasteboard))

        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.writeObjects([document]))
        XCTAssertFalse(EdgeImageDropArcController.offersImageActions(for: pasteboard))
    }

    @MainActor
    func testDropUsesTheReleasePositionAndOnlyOffersAvailableActions() {
        let size = EdgeImageDropArcView.panelSize
        let savePoint = center(of: .saveImage, in: size)
        let claudePoint = center(of: .attachToClaude, in: size)
        let neutral = CGPoint(x: 0, y: size.height / 2)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        var drops: [EdgeImageDropAction] = []
        let arc = EdgeImageDropArcSurface(actions: [.saveImage, .attachToClaude]) { action, _, _ in
            drops.append(action)
            return true
        }

        XCTAssertLessThan(savePoint.y, claudePoint.y)
        XCTAssertFalse(arc.updateDrag(at: CGPoint(x: 12, y: neutral.y - 3)))
        XCTAssertFalse(arc.updateDrag(at: CGPoint(x: 12, y: neutral.y + 3)))
        XCTAssertFalse(arc.updateDrag(at: CGPoint(x: size.width * 0.70, y: neutral.y)))
        XCTAssertTrue(arc.updateDrag(at: claudePoint))
        XCTAssertTrue(drops.isEmpty)
        XCTAssertFalse(arc.performDrop(pasteboard, at: neutral))
        XCTAssertTrue(arc.performDrop(pasteboard, at: savePoint))
        XCTAssertEqual(drops, [.saveImage])

        let saveOnly = EdgeImageDropArcSurface(actions: [.saveImage]) { _, _, _ in true }
        XCTAssertFalse(saveOnly.updateDrag(at: claudePoint))
        XCTAssertFalse(saveOnly.performDrop(pasteboard, at: claudePoint))
        XCTAssertTrue(saveOnly.performDrop(pasteboard, at: savePoint))
    }

    @MainActor
    func testRawImageDroppedOnSaveReachesTheImageShelf() async throws {
        _ = NSApplication.shared
        let name = "io.edgedeck.tests.image-arc.\(UUID().uuidString)"
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        let paths = EdgeAppPaths(baseURL: root, homeDirectoryURL: root)
        let prefs = EdgeDeckPreferences(defaults: defaults)
        let store = EdgeScreenshotShelfStore(paths: paths, preferences: prefs)
        let controller = EdgeImageDropArcController(screenshotStore: store, paths: paths)
        let pasteboard = NSPasteboard.withUniqueName()
        defer {
            controller.resetFeedback()
            pasteboard.releaseGlobally()
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: root)
        }

        let base64 = "iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAYAAABytg0kAAAAFElEQVR4nGOQifj/3yXv+38GGAMAVQQKNT9DjCAAAAAASUVORK5CYII="
        let image = try XCTUnwrap(Data(base64Encoded: base64))
        pasteboard.declareTypes([.png], owner: nil)
        XCTAssertTrue(pasteboard.setData(image, forType: .png))

        let arc = try XCTUnwrap(controller.surface(for: pasteboard))
        let savePoint = center(of: .saveImage, in: arc.size)
        XCTAssertTrue(arc.performDrop(pasteboard, at: savePoint))

        for _ in 0..<30 where store.importedItems.isEmpty {
            try await Task.sleep(for: .milliseconds(20))
        }
        let saved = try XCTUnwrap(store.importedItems.first)
        XCTAssertEqual(store.importedItems.count, 1)
        XCTAssertTrue(saved.url.path.hasPrefix(store.effectiveImportedDirectory.path + "/"))
        XCTAssertEqual(saved.url.pathExtension, "png")
    }

    @MainActor
    func testQuickTagSurfaceGeometryAndHitTesting() {
        let emptySurface = EdgeImageDropArcSurface(actions: [.saveImage, .attachToClaude], quickTags: []) { _, _, _ in
            true
        }
        XCTAssertEqual(emptySurface.size, EdgeImageDropArcView.panelSize)

        let tags = [
            EdgeImageDropQuickTag(id: "t1", name: "设计灵感", colorHex: "#5B7CFA"),
            EdgeImageDropQuickTag(id: "t2", name: "产品截图", colorHex: "#34C759"),
            EdgeImageDropQuickTag(id: "t3", name: "发票凭证", colorHex: "#FF9F0A"),
            EdgeImageDropQuickTag(id: "t4", name: "待整理", colorHex: "#BF5AF2"),
            EdgeImageDropQuickTag(id: "t5", name: "不应超过四个", colorHex: "#FF375F"),
        ]
        var drops: [EdgeImageDropAction] = []
        let surface = EdgeImageDropArcSurface(
            actions: [.saveImage, .attachToClaude],
            quickTags: tags
        ) { action, _, _ in
            drops.append(action)
            return true
        }

        let visibleTags = Array(tags.prefix(4))
        XCTAssertEqual(surface.size, EdgeImageDropArcView.panelSize(for: visibleTags))
        XCTAssertEqual(surface.size.width, EdgeImageDropArcView.panelSize.width)
        XCTAssertGreaterThan(surface.size.height, EdgeImageDropArcView.panelSize.height)

        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        // Left neutral entrance strip and inter-pill gaps must not trigger any drop target.
        let trayRect = EdgeImageDropArcView.tagTrayRect(tagCount: visibleTags.count)
        let firstPill = EdgeImageDropArcView.tagPillRect(at: 0, totalCount: visibleTags.count)
        let thirdPill = EdgeImageDropArcView.tagPillRect(at: 2, totalCount: visibleTags.count)
        let leftEntrancePoint = CGPoint(x: 8, y: trayRect.midY)
        let columnGapPoint = CGPoint(x: trayRect.midX, y: firstPill.midY)
        let rowGapPoint = CGPoint(x: firstPill.midX, y: (firstPill.maxY + thirdPill.minY) / 2)
        XCTAssertFalse(surface.updateDrag(at: leftEntrancePoint))
        XCTAssertFalse(surface.performDrop(pasteboard, at: leftEntrancePoint))
        XCTAssertFalse(surface.updateDrag(at: columnGapPoint))
        XCTAssertFalse(surface.performDrop(pasteboard, at: columnGapPoint))
        XCTAssertFalse(surface.updateDrag(at: rowGapPoint))
        XCTAssertFalse(surface.performDrop(pasteboard, at: rowGapPoint))

        // Existing arc wedges remain accurate when the quick-tag tray is docked beneath them.
        let savePoint = center(of: .saveImage, in: surface.size)
        let claudePoint = center(of: .attachToClaude, in: surface.size)
        XCTAssertTrue(surface.updateDrag(at: savePoint))
        XCTAssertTrue(surface.performDrop(pasteboard, at: savePoint))
        XCTAssertTrue(surface.updateDrag(at: claudePoint))
        XCTAssertTrue(surface.performDrop(pasteboard, at: claudePoint))

        // Each visible quick-tag pill hit-tests to its exact `.saveAndTag` action.
        for (index, tag) in visibleTags.enumerated() {
            let pillRect = EdgeImageDropArcView.tagPillRect(at: index, totalCount: visibleTags.count)
            let pillCenter = CGPoint(x: pillRect.midX, y: pillRect.midY)
            XCTAssertTrue(surface.updateDrag(at: pillCenter))
            XCTAssertTrue(surface.performDrop(pasteboard, at: pillCenter))
            XCTAssertEqual(drops.last, .saveAndTag(tagID: tag.id, tagName: tag.name))
        }

        // 5th tag is capped out of the quick-tag tray.
        XCTAssertNil(EdgeImageDropArcView.tagPillRect(for: "t5", in: tags))
        XCTAssertEqual(
            drops,
            [
                .saveImage,
                .attachToClaude,
                .saveAndTag(tagID: "t1", tagName: "设计灵感"),
                .saveAndTag(tagID: "t2", tagName: "产品截图"),
                .saveAndTag(tagID: "t3", tagName: "发票凭证"),
                .saveAndTag(tagID: "t4", tagName: "待整理"),
            ]
        )
    }

    @MainActor
    func testControllerSurfacesUpToFourQuickTagsOnDemand() throws {
        _ = NSApplication.shared
        let name = "io.edgedeck.tests.image-arc.quicktags.\(UUID().uuidString)"
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        let paths = EdgeAppPaths(baseURL: root, homeDirectoryURL: root)
        let prefs = EdgeDeckPreferences(defaults: defaults)
        let store = EdgeScreenshotShelfStore(paths: paths, preferences: prefs)
        let tagStore = EdgeScreenshotTagStore(
            storageURL: root.appendingPathComponent("tags.json", isDirectory: false),
            paths: paths
        )
        let controller = EdgeImageDropArcController(screenshotStore: store, paths: paths, tagStore: tagStore)
        let pasteboard = NSPasteboard.withUniqueName()
        defer {
            controller.resetFeedback()
            pasteboard.releaseGlobally()
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: root)
        }

        pasteboard.declareTypes([.png], owner: nil)

        // With zero tags, the surface preserves exact default `panelSize`.
        let emptySurface = try XCTUnwrap(controller.surface(for: pasteboard))
        XCTAssertEqual(emptySurface.size, EdgeImageDropArcView.panelSize)

        // Adding 5 tags dynamically surfaces only the top 4 most-recently-used tags on next drag.
        for index in 1...5 {
            XCTAssertNotNil(tagStore.createTag(name: "标签\(index)"))
        }
        let taggedSurface = try XCTUnwrap(controller.surface(for: pasteboard))
        let expectedQuickTags = tagStore.tags.prefix(4).map(EdgeImageDropQuickTag.init(tag:))
        XCTAssertEqual(taggedSurface.size, EdgeImageDropArcView.panelSize(for: expectedQuickTags))
        XCTAssertGreaterThan(taggedSurface.size.height, EdgeImageDropArcView.panelSize.height)
    }

    @MainActor
    func testRawImageDroppedOnTagPillSavesAndTagsInStore() async throws {
        _ = NSApplication.shared
        let name = "io.edgedeck.tests.image-arc.save-and-tag.\(UUID().uuidString)"
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        let paths = EdgeAppPaths(baseURL: root, homeDirectoryURL: root)
        let prefs = EdgeDeckPreferences(defaults: defaults)
        let store = EdgeScreenshotShelfStore(paths: paths, preferences: prefs)
        let tagStore = EdgeScreenshotTagStore(
            storageURL: root.appendingPathComponent("tags.json", isDirectory: false),
            paths: paths
        )
        let tag = try XCTUnwrap(tagStore.createTag(name: "设计灵感", colorHex: "#5B7CFA"))
        let controller = EdgeImageDropArcController(screenshotStore: store, paths: paths, tagStore: tagStore)
        let pasteboard = NSPasteboard.withUniqueName()
        defer {
            controller.resetFeedback()
            pasteboard.releaseGlobally()
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: root)
        }

        let image = try makeSamplePNGData()
        pasteboard.declareTypes([.png], owner: nil)
        XCTAssertTrue(pasteboard.setData(image, forType: .png))

        let surface = try XCTUnwrap(controller.surface(for: pasteboard))
        let pillRect = EdgeImageDropArcView.tagPillRect(at: 0, totalCount: 1)
        let pillCenter = CGPoint(x: pillRect.midX, y: pillRect.midY)
        XCTAssertTrue(surface.updateDrag(at: pillCenter))
        XCTAssertTrue(surface.performDrop(pasteboard, at: pillCenter))

        for _ in 0..<40 where store.importedItems.isEmpty || tagStore.count(for: tag.id) == 0 {
            try await Task.sleep(for: .milliseconds(20))
        }

        let saved = try XCTUnwrap(store.importedItems.first)
        XCTAssertEqual(store.importedItems.count, 1)
        XCTAssertTrue(saved.url.path.hasPrefix(store.effectiveImportedDirectory.path + "/"))
        XCTAssertEqual(tagStore.tagIDs(for: saved.url.path), [tag.id])
    }

    @MainActor
    func testAlreadyStagedShelfImagesDroppedOnTagPillReusePathsWithoutDuplicating() async throws {
        _ = NSApplication.shared
        let name = "io.edgedeck.tests.image-arc.reuse-tag.\(UUID().uuidString)"
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
        let externalDir = root.appendingPathComponent("external", isDirectory: true)
        try FileManager.default.createDirectory(at: externalDir, withIntermediateDirectories: true)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        let paths = EdgeAppPaths(baseURL: root, homeDirectoryURL: root)
        let prefs = EdgeDeckPreferences(defaults: defaults)
        let store = EdgeScreenshotShelfStore(paths: paths, preferences: prefs)
        let tagStore = EdgeScreenshotTagStore(
            storageURL: root.appendingPathComponent("tags.json", isDirectory: false),
            paths: paths
        )
        let focusTag = try XCTUnwrap(tagStore.createTag(name: "重点收藏", colorHex: "#34C759"))
        let projectTag = try XCTUnwrap(tagStore.createTag(name: "项目资料", colorHex: "#FF9F0A"))
        let controller = EdgeImageDropArcController(screenshotStore: store, paths: paths, tagStore: tagStore)
        let pasteboard = NSPasteboard.withUniqueName()
        defer {
            controller.resetFeedback()
            pasteboard.releaseGlobally()
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: root)
        }

        let pngData = try makeSamplePNGData()
        let src1 = externalDir.appendingPathComponent("shelf-a.png")
        let src2 = externalDir.appendingPathComponent("shelf-b.png")
        let src3 = externalDir.appendingPathComponent("fresh-c.png")
        try pngData.write(to: src1)
        try pngData.write(to: src2)
        try pngData.write(to: src3)

        let preStaged = try store.stageDroppedImageURLs([src1, src2], applyAutoCopy: false)
        XCTAssertEqual(preStaged.count, 2)
        XCTAssertEqual(store.importedItems.count, 2)
        let existingURLs = preStaged.map(\.url)

        // 1) Drop two already-staged shelf images onto `focusTag`: must reuse paths without creating duplicates.
        XCTAssertTrue(pasteboard.writeObjects(existingURLs.map { $0 as NSURL }))
        let surface1 = try XCTUnwrap(controller.surface(for: pasteboard))
        let orderedQuickTags1 = tagStore.tags.prefix(4).map(EdgeImageDropQuickTag.init(tag:))
        let focusRect = try XCTUnwrap(EdgeImageDropArcView.tagPillRect(for: focusTag.id, in: orderedQuickTags1))
        XCTAssertTrue(surface1.performDrop(pasteboard, at: CGPoint(x: focusRect.midX, y: focusRect.midY)))

        for _ in 0..<40 where tagStore.count(for: focusTag.id) < 2 {
            try await Task.sleep(for: .milliseconds(20))
        }

        XCTAssertEqual(store.importedItems.count, 2, "Already-staged shelf images must not be duplicated")
        for item in preStaged {
            XCTAssertTrue(tagStore.tagIDs(for: item.url.path).contains(focusTag.id))
        }

        // 2) Mixed drop (1 already-staged shelf image + 1 external image) onto `projectTag`:
        //    stages only the new external image and tags both paths.
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.writeObjects([existingURLs[0] as NSURL, src3 as NSURL]))
        let surface2 = try XCTUnwrap(controller.surface(for: pasteboard))
        let orderedQuickTags2 = tagStore.tags.prefix(4).map(EdgeImageDropQuickTag.init(tag:))
        let projectRect = try XCTUnwrap(EdgeImageDropArcView.tagPillRect(for: projectTag.id, in: orderedQuickTags2))
        XCTAssertTrue(surface2.performDrop(pasteboard, at: CGPoint(x: projectRect.midX, y: projectRect.midY)))

        for _ in 0..<40 where tagStore.count(for: projectTag.id) < 2 {
            try await Task.sleep(for: .milliseconds(20))
        }

        XCTAssertEqual(store.importedItems.count, 3, "Only the single new external image should be staged")
        XCTAssertTrue(tagStore.tagIDs(for: existingURLs[0].path).contains(projectTag.id))
        let newlyStaged = try XCTUnwrap(store.importedItems.first(where: { !Set(existingURLs.map(\.path)).contains($0.url.path) }))
        XCTAssertTrue(tagStore.tagIDs(for: newlyStaged.url.path).contains(projectTag.id))
    }

    @MainActor
    func testSurfaceSuppressedDuringInternalScreenshotDrag() throws {
        _ = NSApplication.shared
        let name = "io.edgedeck.tests.image-arc.suppress-internal.\(UUID().uuidString)"
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        let paths = EdgeAppPaths(baseURL: root, homeDirectoryURL: root)
        let prefs = EdgeDeckPreferences(defaults: defaults)
        let store = EdgeScreenshotShelfStore(paths: paths, preferences: prefs)
        let tagStore = EdgeScreenshotTagStore(
            storageURL: root.appendingPathComponent("tags.json", isDirectory: false),
            paths: paths
        )
        let controller = EdgeImageDropArcController(screenshotStore: store, paths: paths, tagStore: tagStore)
        let pasteboard = NSPasteboard.withUniqueName()
        let dragState = EdgeScreenshotInternalDragState.shared
        dragState.endDrag()
        defer {
            dragState.endDrag()
            controller.resetFeedback()
            pasteboard.releaseGlobally()
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: root)
        }

        pasteboard.declareTypes([.png], owner: nil)
        XCTAssertNotNil(controller.surface(for: pasteboard))

        let dummyItem = EdgeScreenshotItem(
            url: root.appendingPathComponent("sample.png"),
            source: .imported,
            fileSizeBytes: 64,
            modifiedAt: Date(),
            pixelWidth: 2,
            pixelHeight: 2
        )
        let token = dragState.beginDrag(items: [dummyItem])
        XCTAssertTrue(dragState.isDragging)
        XCTAssertNil(controller.surface(for: pasteboard), "Screen-edge drop arc must not pop up during internal shelf drag")

        dragState.endDrag(sessionID: token)
        XCTAssertFalse(dragState.isDragging)
        XCTAssertNotNil(controller.surface(for: pasteboard), "Screen-edge drop arc should resume after internal drag ends")
    }

    @MainActor
    func testSurfaceSuppressedWhenLeftDrawerIsVisibleAndRestoredWhenClosed() throws {
        _ = NSApplication.shared
        let name = "io.edgedeck.tests.image-arc.suppress-drawer.\(UUID().uuidString)"
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        let paths = EdgeAppPaths(baseURL: root, homeDirectoryURL: root)
        let prefs = EdgeDeckPreferences(defaults: defaults)
        let store = EdgeScreenshotShelfStore(paths: paths, preferences: prefs)
        let tagStore = EdgeScreenshotTagStore(
            storageURL: root.appendingPathComponent("tags.json", isDirectory: false),
            paths: paths
        )
        let leftDrawer = EdgeDrawerController(side: .left, screenshotStore: store)
        let rightDrawer = EdgeDrawerController(side: .right, screenshotStore: store)
        let controller = EdgeImageDropArcController(screenshotStore: store, paths: paths, tagStore: tagStore)
        let pasteboard = NSPasteboard.withUniqueName()
        EdgeScreenshotInternalDragState.shared.endDrag()
        defer {
            leftDrawer.isVisible = false
            rightDrawer.isVisible = false
            controller.resetFeedback()
            pasteboard.releaseGlobally()
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: root)
        }

        pasteboard.declareTypes([.png], owner: nil)
        XCTAssertFalse(EdgeDrawerController.hasVisibleDrawer(on: .left))
        XCTAssertNotNil(controller.surface(for: pasteboard))

        // Opening the right drawer must NOT suppress the left screen-edge drop arc.
        rightDrawer.isVisible = true
        XCTAssertFalse(EdgeDrawerController.hasVisibleDrawer(on: .left))
        XCTAssertNotNil(controller.surface(for: pasteboard))

        // Opening the left drawer MUST suppress the left screen-edge drop arc.
        leftDrawer.isVisible = true
        XCTAssertTrue(EdgeDrawerController.hasVisibleDrawer(on: .left))
        XCTAssertNil(controller.surface(for: pasteboard), "Screen-edge drop arc must never overlap an open left drawer")

        // Closing the left drawer restores external left-edge drop arc immediately.
        leftDrawer.isVisible = false
        XCTAssertFalse(EdgeDrawerController.hasVisibleDrawer(on: .left))
        XCTAssertNotNil(controller.surface(for: pasteboard))

        // Custom injected suppression predicate is respected too.
        let suppressedController = EdgeImageDropArcController(
            screenshotStore: store,
            paths: paths,
            tagStore: tagStore,
            isSuppressed: { true }
        )
        XCTAssertNil(suppressedController.surface(for: pasteboard))
    }

    private func makeSamplePNGData() throws -> Data {
        let base64 = "iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAYAAABytg0kAAAAFElEQVR4nGOQifj/3yXv+38GGAMAVQQKNT9DjCAAAAAASUVORK5CYII="
        return try XCTUnwrap(Data(base64Encoded: base64))
    }

    @MainActor
    private func center(of action: EdgeImageDropAction, in size: CGSize) -> CGPoint {
        let bounds = EdgeImageDropArcView.path(for: action, in: size).boundingRect
        return CGPoint(x: bounds.midX, y: bounds.midY)
    }
}

private final class TestPromiseDelegate: NSObject, NSFilePromiseProviderDelegate {
    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        "fixture.\(UTType(fileType)?.preferredFilenameExtension ?? "dat")"
    }

    nonisolated func filePromiseProvider(
        _ filePromiseProvider: NSFilePromiseProvider,
        writePromiseTo url: URL,
        completionHandler: @escaping (Error?) -> Void
    ) {
        XCTFail("Hover must not request the promised file")
        completionHandler(CocoaError(.userCancelled))
    }
}
