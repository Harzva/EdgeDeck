import EdgeDeckCore
import Foundation
import XCTest
@testable import EdgeDeck

final class EdgeRecordingStorageTests: XCTestCase {
    private let fm = FileManager.default
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private let suite = "io.edgedeck.tests.recording-storage.\(UUID().uuidString)"

    private var media: URL { folder.appendingPathComponent("Media", isDirectory: true) }
    private var paths: EdgeAppPaths { EdgeAppPaths(baseURL: folder.appendingPathComponent("Index"), homeDirectoryURL: folder) }

    override func setUpWithError() throws {
        try fm.createDirectory(at: media, withIntermediateDirectories: true)
        try fm.createDirectory(at: paths.baseURL, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        try fm.removeItem(at: folder)
    }

    @MainActor
    func testUnavailableFolderNeverFallsBackAndUnifiedLocationOverridesCustomFolder() throws {
        let prefs = EdgeDeckPreferences(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        let store = EdgeScreenRecordingStore(paths: paths, preferences: prefs)
        let missing = folder.appendingPathComponent("Disconnected", isDirectory: true)
        store.setCustomOutputFolder(missing)
        XCTAssertThrowsError(try store.ensureOutputDirectory())
        XCTAssertFalse(fm.fileExists(atPath: missing.path))
        XCTAssertFalse(fm.fileExists(atPath: paths.recordingsDirectory.path))

        try paths.configureMediaLocation(at: media)
        XCTAssertEqual(try store.ensureOutputDirectory().path, media.appendingPathComponent("Recordings").path)
        XCTAssertNil(store.customOutputFolderURL)
        XCTAssertFalse(fm.fileExists(atPath: paths.baseURL.appendingPathComponent("Recordings").path))
    }

    @MainActor
    func testOfflineRefreshAndRelaunchRetainVideoAndGIF() throws {
        let prefs = EdgeDeckPreferences(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        let store = EdgeScreenRecordingStore(paths: paths, preferences: prefs)
        let item = EdgeRecordingItem(
            videoPath: media.appendingPathComponent("offline.mp4").path,
            gifPath: media.appendingPathComponent("offline.gif").path, title: "Offline",
            appName: nil, windowTitle: nil, durationSeconds: 1, fileSizeBytes: 10, width: 8, height: 8
        )
        store.addRecording(item)
        let bytes = try Data(contentsOf: store.indexFileURL)
        store.refresh()
        let reloaded = EdgeScreenRecordingStore(paths: paths, preferences: prefs)
        XCTAssertEqual(reloaded.items.first?.id, item.id)
        XCTAssertEqual(reloaded.items.first?.gifPath, item.gifPath)
        XCTAssertEqual(reloaded.items.first?.videoPath, item.videoPath)
        XCTAssertEqual(try Data(contentsOf: store.indexFileURL), bytes)
    }

    func testStageOnSameVolumeAndPublishWithoutClobbering() throws {
        try paths.configureMediaLocation(at: media)
        let target = paths.recordingsDirectory.appendingPathComponent("sample.mp4")
        let file = try EdgeRecordingDestination(output: target, paths: paths)
        XCTAssertEqual(file.temporary.deletingLastPathComponent().path, paths.mediaTemporaryDirectory.path)
        try Data([1]).write(to: file.temporary)
        try Data([2]).write(to: target)
        XCTAssertThrowsError(try file.publish())
        XCTAssertEqual(try Data(contentsOf: target), Data([2]))
        file.discard()
        XCTAssertFalse(fm.fileExists(atPath: file.temporary.path))

        let newTarget = paths.recordingsDirectory.appendingPathComponent("new.gif")
        let ready = try EdgeRecordingDestination(output: newTarget, paths: paths)
        try Data([3]).write(to: ready.temporary)
        try ready.publish()
        XCTAssertEqual(try Data(contentsOf: newTarget), Data([3]))
        XCTAssertFalse(fm.fileExists(atPath: ready.temporary.path))
    }

    @MainActor
    func testCleanupOfLegacyClipIsExportedToSelectedLocationAndSurvivesRestart() async throws {
        try paths.configureMediaLocation(at: media)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let clip = folder.appendingPathComponent("legacy.mp4")
        try Data([1]).write(to: clip)
        let center = EdgeRecordingCleanupCenter(defaults: defaults, paths: paths) { _, output, _ in
            try Data([2]).write(to: output, options: .withoutOverwriting)
            return "manual"
        }
        center.clean(clip)
        for _ in 0..<200 {
            if !center.isWorking(clip) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let reloaded = EdgeRecordingCleanupCenter(defaults: defaults, paths: paths)
        let output = try XCTUnwrap(reloaded.output(for: clip))
        XCTAssertEqual(output.deletingLastPathComponent().path, paths.recordingCleanupDirectory.path)
        XCTAssertEqual(try Data(contentsOf: output), Data([2]))
        XCTAssertEqual(try Data(contentsOf: clip), Data([1]))
    }
}
