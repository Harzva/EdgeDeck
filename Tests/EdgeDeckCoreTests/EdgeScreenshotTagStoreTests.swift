import EdgeDeckCore
import Foundation
import XCTest

final class EdgeScreenshotTagStoreTests: XCTestCase {
    private func makeTempStorage() throws -> (directory: URL, storageURL: URL) {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("EdgeScreenshotTagStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let dir = base.standardizedFileURL
        let url = dir.appendingPathComponent("screenshot-tags.json", isDirectory: false)
        return (dir, url)
    }

    // MARK: - 1. Create, Dedup, Palette, Rename, Delete

    @MainActor
    func testCreateTagTrimsDedupesAndCyclesCuratedPalette() throws {
        let (tempDirectory, storageURL) = try makeTempStorage()
        defer { try? FileManager.default.removeItem(at: tempDirectory) }
        let store = EdgeScreenshotTagStore(storageURL: storageURL)

        XCTAssertNil(store.createTag(name: ""))
        XCTAssertNil(store.createTag(name: "   \n\t  "))
        XCTAssertTrue(store.tags.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: storageURL.path))

        let first = tryUnwrapTag(store.createTag(name: "  微信素材  "))
        XCTAssertEqual(first.name, "微信素材")
        XCTAssertEqual(first.colorHex, EdgeScreenshotTagStore.paletteHexes[0])

        let duplicate = tryUnwrapTag(store.createTag(name: "微信素材"))
        XCTAssertEqual(duplicate.id, first.id)
        XCTAssertEqual(store.tags.count, 1)

        let second = tryUnwrapTag(store.createTag(name: "BugReport"))
        XCTAssertEqual(second.colorHex, EdgeScreenshotTagStore.paletteHexes[1])

        // Case-insensitive dedup returns existing tag without duplicating
        let caseDuplicate = tryUnwrapTag(store.createTag(name: "  bugreport "))
        XCTAssertEqual(caseDuplicate.id, second.id)
        XCTAssertEqual(store.tags.count, 2)

        // Explicit colorHex is honored
        let custom = tryUnwrapTag(store.createTag(name: "Custom", colorHex: "#123456"))
        XCTAssertEqual(custom.colorHex, "#123456")

        // Curated palette wraps cleanly after exhausting unused palette entries
        for index in 2..<EdgeScreenshotTagStore.paletteHexes.count {
            let tag = tryUnwrapTag(store.createTag(name: "Palette-\(index)"))
            XCTAssertEqual(tag.colorHex, EdgeScreenshotTagStore.paletteHexes[index])
        }
        let wrapped = tryUnwrapTag(store.createTag(name: "Wrapped"))
        XCTAssertEqual(wrapped.colorHex, EdgeScreenshotTagStore.paletteHexes[0])
    }

    @MainActor
    func testRenameTagValidationAndCaseInsensitiveCollisionCheck() throws {
        let (tempDirectory, storageURL) = try makeTempStorage()
        defer { try? FileManager.default.removeItem(at: tempDirectory) }
        let store = EdgeScreenshotTagStore(storageURL: storageURL)
        let alpha = tryUnwrapTag(store.createTag(name: "Alpha"))
        let beta = tryUnwrapTag(store.createTag(name: "Beta"))

        // Rejects empty, whitespace, unknown ID, and duplicate of another tag
        XCTAssertFalse(store.renameTag(id: alpha.id, to: ""))
        XCTAssertFalse(store.renameTag(id: alpha.id, to: "   "))
        XCTAssertFalse(store.renameTag(id: "missing-id", to: "Gamma"))
        XCTAssertFalse(store.renameTag(id: alpha.id, to: "beta"))
        XCTAssertFalse(store.renameTag(id: alpha.id, to: "  BETA  "))

        // Allows case-only rename on self
        XCTAssertTrue(store.renameTag(id: alpha.id, to: "ALPHA"))
        XCTAssertEqual(store.tags.first(where: { $0.id == alpha.id })?.name, "ALPHA")

        // Allows renaming to unique name
        XCTAssertTrue(store.renameTag(id: beta.id, to: "  Design Specs  "))
        XCTAssertEqual(store.tags.first(where: { $0.id == beta.id })?.name, "Design Specs")
    }

    @MainActor
    func testDeleteTagStripsAssociationsNeverDeletesImageFilesAndSupportsUndo() throws {
        let (tempDirectory, storageURL) = try makeTempStorage()
        defer { try? FileManager.default.removeItem(at: tempDirectory) }
        let store = EdgeScreenshotTagStore(storageURL: storageURL)
        let imageURL = tempDirectory.appendingPathComponent("real-shot.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: imageURL)

        let keepTag = tryUnwrapTag(store.createTag(name: "Keep"))
        let dropTag = tryUnwrapTag(store.createTag(name: "DropMe"))

        store.addTag(id: keepTag.id, to: [imageURL.path])
        store.addTag(id: dropTag.id, to: [imageURL.path])
        XCTAssertEqual(store.tagIDs(for: imageURL.path), [keepTag.id, dropTag.id])

        store.deleteTag(id: dropTag.id)

        // Tag removed and stripped from associations, but actual image file untouched
        XCTAssertFalse(store.tags.contains(where: { $0.id == dropTag.id }))
        XCTAssertEqual(store.tagIDs(for: imageURL.path), [keepTag.id])
        XCTAssertTrue(FileManager.default.fileExists(atPath: imageURL.path))
        XCTAssertNotNil(store.lastUndoDescription)

        // Undo restores deleted tag and its item association
        let undone = store.undoLastTagAction()
        XCTAssertNotNil(undone)
        XCTAssertNil(store.lastUndoDescription)
        XCTAssertTrue(store.tags.contains(where: { $0.id == dropTag.id }))
        XCTAssertEqual(store.tagIDs(for: imageURL.path), [keepTag.id, dropTag.id])
    }

    // MARK: - 2. Idempotent Batch Add, Remove, Toggle & MRU Ordering

    @MainActor
    func testIdempotentBatchAddRemoveToggleAndPathNormalization() throws {
        let (tempDirectory, storageURL) = try makeTempStorage()
        defer { try? FileManager.default.removeItem(at: tempDirectory) }
        let store = EdgeScreenshotTagStore(storageURL: storageURL)
        let tagA = tryUnwrapTag(store.createTag(name: "TagA"))
        let tagB = tryUnwrapTag(store.createTag(name: "TagB"))

        let canonical1 = tempDirectory.appendingPathComponent("shot1.png").path
        let unnormalized1 = tempDirectory.appendingPathComponent("sub/../shot1.png").path
        let canonical2 = tempDirectory.appendingPathComponent("shot2.png").path
        let canonical3 = tempDirectory.appendingPathComponent("shot3.png").path

        // Batch add deduplicates unnormalized variants
        let firstAdd = store.addTag(id: tagA.id, to: [canonical1, unnormalized1, canonical2])
        XCTAssertEqual(firstAdd.added, 2)
        XCTAssertEqual(firstAdd.existing, 0)
        XCTAssertTrue(store.isTagged(canonical1))
        XCTAssertTrue(store.isTagged(unnormalized1))
        XCTAssertTrue(store.isTagged(canonical2))
        XCTAssertFalse(store.isTagged(canonical3))

        // Second add is idempotent and reports existing without clobbering prior undo
        let secondAdd = store.addTag(id: tagA.id, to: [canonical1, canonical2])
        XCTAssertEqual(secondAdd.added, 0)
        XCTAssertEqual(secondAdd.existing, 2)

        // Partial overlap reports exact added + existing counts
        let partialAdd = store.addTag(id: tagA.id, to: [canonical2, canonical3])
        XCTAssertEqual(partialAdd.added, 1)
        XCTAssertEqual(partialAdd.existing, 1)
        XCTAssertEqual(store.count(for: tagA.id), 3)

        // Tag B becomes most recently used when applied
        store.addTag(id: tagB.id, to: [canonical1])
        XCTAssertEqual(store.tags.first?.id, tagB.id)
        XCTAssertEqual(store.tags(for: canonical1).map(\.id), [tagB.id, tagA.id])

        // Re-using Tag A bubbles it back to the top
        store.addTag(id: tagA.id, to: [canonical1])
        XCTAssertEqual(store.tags.first?.id, tagA.id)

        // toggleTag when only subset has tagB -> adds to all and returns true
        let toggledOn = store.toggleTag(id: tagB.id, for: [canonical1, canonical2])
        XCTAssertTrue(toggledOn)
        XCTAssertTrue(store.tagIDs(for: canonical1).contains(tagB.id))
        XCTAssertTrue(store.tagIDs(for: canonical2).contains(tagB.id))

        // toggleTag when all normalized paths have tagB -> removes from all and returns false
        let toggledOff = store.toggleTag(id: tagB.id, for: [unnormalized1, canonical2])
        XCTAssertFalse(toggledOff)
        XCTAssertFalse(store.tagIDs(for: canonical1).contains(tagB.id))
        XCTAssertFalse(store.tagIDs(for: canonical2).contains(tagB.id))

        // removeTag returns exact count removed and cleans up empty dictionary entries
        let removed = store.removeTag(id: tagA.id, from: [canonical1, canonical2, canonical3, "/nonexistent/x.png"])
        XCTAssertEqual(removed, 3)
        XCTAssertTrue(store.itemTagIDsByPath.isEmpty)
        XCTAssertFalse(store.isTagged(canonical1))
    }

    // MARK: - 3. Single-Level Undo & Persistence

    @MainActor
    func testUndoLastTagActionRestoresSnapshotAndPersistsToDisk() throws {
        let (tempDirectory, storageURL) = try makeTempStorage()
        defer { try? FileManager.default.removeItem(at: tempDirectory) }
        let store = EdgeScreenshotTagStore(storageURL: storageURL)
        let tag = tryUnwrapTag(store.createTag(name: "Release"))
        let p1 = tempDirectory.appendingPathComponent("a.png").path
        let p2 = tempDirectory.appendingPathComponent("b.png").path

        XCTAssertNil(store.undoLastTagAction())

        // Undo addTag
        store.addTag(id: tag.id, to: [p1, p2])
        XCTAssertEqual(store.count(for: tag.id), 2)
        XCTAssertNotNil(store.lastUndoDescription)

        let undoneAdd = store.undoLastTagAction()
        XCTAssertNotNil(undoneAdd)
        XCTAssertNil(store.lastUndoDescription)
        XCTAssertEqual(store.count(for: tag.id), 0)
        XCTAssertNil(store.undoLastTagAction())

        // Re-add then undo removeTag
        store.addTag(id: tag.id, to: [p1, p2])
        _ = store.removeTag(id: tag.id, from: [p1])
        XCTAssertEqual(store.count(for: tag.id), 1)

        let undoneRemove = store.undoLastTagAction()
        XCTAssertNotNil(undoneRemove)
        XCTAssertEqual(store.count(for: tag.id), 2)

        // Reload from disk to verify atomic persistence of undone state
        let reloaded = EdgeScreenshotTagStore(storageURL: storageURL)
        XCTAssertEqual(reloaded.count(for: tag.id), 2)
        XCTAssertEqual(reloaded.tagIDs(for: p1), [tag.id])
        XCTAssertEqual(reloaded.tagIDs(for: p2), [tag.id])
    }

    @MainActor
    func testJSONRoundTripPersistenceAndCorruptFileResilience() throws {
        let (tempDirectory, storageURL) = try makeTempStorage()
        defer { try? FileManager.default.removeItem(at: tempDirectory) }
        let store = EdgeScreenshotTagStore(storageURL: storageURL)
        let design = tryUnwrapTag(store.createTag(name: "Design", colorHex: "#5B7CFA"))
        let launch = tryUnwrapTag(store.createTag(name: "Launch", colorHex: "#34C759"))

        let p1 = tempDirectory.appendingPathComponent("hero.png").path
        let p2 = tempDirectory.appendingPathComponent("banner.png").path

        store.addTag(id: design.id, to: [p1, p2])
        store.addTag(id: launch.id, to: [p1])
        store.setNote("首页主图候选", for: p1)

        // Fresh instance reads persisted JSON cleanly
        let reloaded = EdgeScreenshotTagStore(storageURL: storageURL)
        XCTAssertEqual(reloaded.tags.map(\.id), [launch.id, design.id])
        XCTAssertEqual(reloaded.tags.map(\.name), ["Launch", "Design"])
        XCTAssertEqual(reloaded.tagIDs(for: p1), [design.id, launch.id])
        XCTAssertEqual(reloaded.tagIDs(for: p2), [design.id])
        XCTAssertEqual(reloaded.note(for: p1), "首页主图候选")
        XCTAssertNil(reloaded.note(for: p2))

        // Corrupted JSON never throws or crashes; falls back to empty state
        let corruptURL = tempDirectory.appendingPathComponent("corrupt-tags.json")
        try Data("{not valid json".utf8).write(to: corruptURL)
        let resilient = EdgeScreenshotTagStore(storageURL: corruptURL)
        XCTAssertTrue(resilient.tags.isEmpty)
        XCTAssertTrue(resilient.itemTagIDsByPath.isEmpty)
        XCTAssertTrue(resilient.notesByPath.isEmpty)

        // Default storageURL derives from EdgeAppPaths.screenshotsDirectory
        let customPaths = EdgeAppPaths(baseURL: tempDirectory.appendingPathComponent("EdgeDeckRoot", isDirectory: true))
        let defaultStore = EdgeScreenshotTagStore(paths: customPaths)
        XCTAssertEqual(
            defaultStore.storageURL.deletingLastPathComponent().standardizedFileURL,
            customPaths.screenshotsDirectory.standardizedFileURL
        )
    }

    // MARK: - 4. Notes, Counts & Cleanup

    @MainActor
    func testNotesSetClearAndRemoveAssociations() throws {
        let (tempDirectory, storageURL) = try makeTempStorage()
        defer { try? FileManager.default.removeItem(at: tempDirectory) }
        let store = EdgeScreenshotTagStore(storageURL: storageURL)
        let tag = tryUnwrapTag(store.createTag(name: "Docs"))
        let p1 = tempDirectory.appendingPathComponent("doc1.png").path
        let p1Alias = tempDirectory.appendingPathComponent("nested/../doc1.png").path
        let p2 = tempDirectory.appendingPathComponent("doc2.png").path

        store.addTag(id: tag.id, to: [p1, p2])
        store.setNote("  需要裁切白边  ", for: p1Alias)
        XCTAssertEqual(store.note(for: p1), "需要裁切白边")
        XCTAssertEqual(store.notesByPath[p1], "需要裁切白边")

        // Whitespace-only or nil clears note
        store.setNote("   ", for: p1)
        XCTAssertNil(store.note(for: p1))
        XCTAssertTrue(store.notesByPath.isEmpty)

        store.setNote("保留备注", for: p1)
        store.setNote(nil, for: p1)
        XCTAssertNil(store.note(for: p1))

        // count(for:in:) filters accurately against validPaths
        XCTAssertEqual(store.count(for: tag.id), 2)
        XCTAssertEqual(store.count(for: tag.id, in: [p1Alias]), 1)
        XCTAssertEqual(store.count(for: tag.id, in: ["/other/unused.png"]), 0)

        // removeAssociations removes both tag and note entries for a deleted screenshot
        store.setNote("待删除截图备注", for: p1)
        store.removeAssociations(for: p1Alias)
        XCTAssertFalse(store.isTagged(p1))
        XCTAssertNil(store.note(for: p1))
        XCTAssertTrue(store.isTagged(p2))
        XCTAssertEqual(store.count(for: tag.id), 1)
    }

    // MARK: - 5. Selection & Importance Helpers

    func testSelectionHelperRangeSelectionAndImportance() {
        let ordered = ["a", "b", "c", "d", "e"]

        // Forward range
        XCTAssertEqual(
            EdgeScreenshotSelectionHelper.rangeSelection(orderedIDs: ordered, anchorID: "b", targetID: "d"),
            ["b", "c", "d"]
        )

        // Reverse range (shift-clicking upward)
        XCTAssertEqual(
            EdgeScreenshotSelectionHelper.rangeSelection(orderedIDs: ordered, anchorID: "e", targetID: "c"),
            ["c", "d", "e"]
        )

        // Same anchor and target
        XCTAssertEqual(
            EdgeScreenshotSelectionHelper.rangeSelection(orderedIDs: ordered, anchorID: "c", targetID: "c"),
            ["c"]
        )

        // Missing anchor (nil or absent from orderedIDs) falls back to [targetID]
        XCTAssertEqual(
            EdgeScreenshotSelectionHelper.rangeSelection(orderedIDs: ordered, anchorID: nil, targetID: "d"),
            ["d"]
        )
        XCTAssertEqual(
            EdgeScreenshotSelectionHelper.rangeSelection(orderedIDs: ordered, anchorID: "missing", targetID: "b"),
            ["b"]
        )
        XCTAssertEqual(
            EdgeScreenshotSelectionHelper.rangeSelection(orderedIDs: ordered, anchorID: "a", targetID: "outside"),
            ["outside"]
        )

        // Importance helper
        XCTAssertFalse(EdgeScreenshotSelectionHelper.isImportant(isPinned: false, tagIDs: []))
        XCTAssertTrue(EdgeScreenshotSelectionHelper.isImportant(isPinned: true, tagIDs: []))
        XCTAssertTrue(EdgeScreenshotSelectionHelper.isImportant(isPinned: false, tagIDs: ["tag-1"]))
        XCTAssertTrue(EdgeScreenshotSelectionHelper.isImportant(isPinned: true, tagIDs: ["tag-1"]))
    }

    // MARK: - Helpers

    private func tryUnwrapTag(_ tag: EdgeScreenshotTag?, file: StaticString = #filePath, line: UInt = #line) -> EdgeScreenshotTag {
        guard let tag else {
            XCTFail("Expected non-nil EdgeScreenshotTag", file: file, line: line)
            fatalError("Unreachable")
        }
        return tag
    }
}
