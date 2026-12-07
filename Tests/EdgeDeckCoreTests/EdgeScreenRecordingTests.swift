import Foundation
import XCTest
@testable import EdgeDeckCore

final class EdgeScreenRecordingTests: XCTestCase {
    private var tempRoot: URL!
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("edgedeck-rec-core-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        suiteName = "io.edgedeck.tests.rec.core.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDownWithError() throws {
        if let suiteName {
            defaults?.removePersistentDomain(forName: suiteName)
        }
        defaults = nil
        suiteName = nil
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
        tempRoot = nil
    }

    @MainActor
    func testRecordingPreferencesDefaultsClampingAndPersistence() throws {
        let prefs = EdgeDeckPreferences(defaults: defaults)
        XCTAssertEqual(prefs.recordShortcut, .controlOptionR)
        XCTAssertEqual(prefs.recordingMaxDurationSeconds, 0)
        XCTAssertTrue(prefs.recordingCaptureSystemAudio)
        XCTAssertFalse(prefs.recordingCaptureMicrophone)
        XCTAssertFalse(prefs.recordingAutoExportGIF)
        XCTAssertTrue(prefs.recordingAutoCopyPath)
        XCTAssertNil(prefs.recordingOutputFolderPath)

        prefs.recordShortcut = .optionShiftR
        prefs.recordingMaxDurationSeconds = 9999
        XCTAssertEqual(prefs.recordingMaxDurationSeconds, 3600)
        prefs.recordingMaxDurationSeconds = -10
        XCTAssertEqual(prefs.recordingMaxDurationSeconds, 0)
        prefs.recordingMaxDurationSeconds = 45
        prefs.recordingAutoExportGIF = true
        prefs.recordingCaptureSystemAudio = false
        prefs.recordingAutoCopyPath = false

        let reloaded = EdgeDeckPreferences(defaults: defaults)
        XCTAssertEqual(reloaded.recordShortcut, .optionShiftR)
        XCTAssertEqual(reloaded.recordingMaxDurationSeconds, 45)
        XCTAssertTrue(reloaded.recordingAutoExportGIF)
        XCTAssertFalse(reloaded.recordingCaptureSystemAudio)
        XCTAssertFalse(reloaded.recordingAutoCopyPath)
    }

    @MainActor
    func testHotkeyManagerSupportsRecordShortcutAndAvoidsCollisions() throws {
        let manager = EdgeGlobalHotkeyManager()
        defer { manager.stop() }

        XCTAssertEqual(EdgeHotkeyPreset.controlOptionR.carbonKeyCode, 15)
        XCTAssertEqual(EdgeHotkeyPreset.optionShiftR.carbonKeyCode, 15)

        manager.reregister(drawer: .controlOptionE, search: .controlOptionSpace, record: .controlOptionR)
        XCTAssertTrue(manager.status.drawerRegistered)
        XCTAssertTrue(manager.status.searchRegistered)
        XCTAssertTrue(manager.status.recordRegistered)

        // Same key combo as drawer should safely decline duplicate registration.
        manager.reregister(drawer: .controlOptionE, search: .controlOptionSpace, record: .controlOptionE)
        XCTAssertFalse(manager.status.recordRegistered)
    }

    @MainActor
    func testScreenRecordingStoreLifecycleCustomDirectoryAndAttachGIF() throws {
        let paths = EdgeAppPaths(baseURL: tempRoot, homeDirectoryURL: tempRoot)
        try paths.ensureCoreDirectories()
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.recordingsDirectory.path))

        let prefs = EdgeDeckPreferences(defaults: defaults)
        let store = EdgeScreenRecordingStore(paths: paths, preferences: prefs)
        XCTAssertEqual(store.effectiveOutputDirectory, paths.recordingsDirectory)

        let customDir = tempRoot.appendingPathComponent("CustomVideos", isDirectory: true)
        try FileManager.default.createDirectory(at: customDir, withIntermediateDirectories: true)
        store.setCustomOutputFolder(customDir)
        XCTAssertEqual(store.effectiveOutputDirectory, customDir.standardizedFileURL)

        let outURL = store.generateOutputURL(appName: "Terminal / zsh", windowTitle: "build")
        XCTAssertEqual(outURL.deletingLastPathComponent(), customDir.standardizedFileURL)
        XCTAssertTrue(outURL.lastPathComponent.hasPrefix("EdgeDeck_Terminal_zsh_"))
        XCTAssertEqual(outURL.pathExtension, "mp4")

        FileManager.default.createFile(atPath: outURL.path, contents: Data([0x00, 0x01, 0x02]))
        let item = EdgeRecordingItem(
            videoPath: outURL.path,
            title: "Terminal · build",
            appName: "Terminal",
            windowTitle: "build",
            durationSeconds: 12.4,
            fileSizeBytes: 3,
            width: 1280,
            height: 720
        )
        store.addRecording(item)
        XCTAssertEqual(store.items.count, 1)
        XCTAssertEqual(store.items.first?.formattedDuration, "00:12")

        let gifURL = outURL.deletingPathExtension().appendingPathExtension("gif")
        FileManager.default.createFile(atPath: gifURL.path, contents: Data("GIF89a".utf8))
        store.attachGIF(id: item.id, gifURL: gifURL)
        XCTAssertEqual(store.items.first?.gifURL, gifURL.standardizedFileURL)

        // Reload from disk index
        let reloaded = EdgeScreenRecordingStore(paths: paths, preferences: prefs)
        XCTAssertEqual(reloaded.items.count, 1)
        XCTAssertEqual(reloaded.items.first?.gifURL, gifURL.standardizedFileURL)

        reloaded.deleteRecording(id: item.id, removeFiles: true)
        XCTAssertTrue(reloaded.items.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: outURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: gifURL.path))

        store.clearCustomOutputFolder()
        XCTAssertEqual(store.effectiveOutputDirectory, paths.recordingsDirectory)
    }
}
