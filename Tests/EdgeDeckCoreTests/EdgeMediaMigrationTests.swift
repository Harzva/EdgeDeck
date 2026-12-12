import Foundation
import XCTest
@testable import EdgeDeckCore

final class EdgeMediaMigrationTests: XCTestCase {
    @MainActor
    func testMigrationKeepsBothFilesRewritesPathsAndIsRepeatable() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true).resolvingSymlinksInPath()
        defer { try? fm.removeItem(at: root) }
        let media = root.appendingPathComponent("Media", isDirectory: true)
        let local = root.appendingPathComponent("Local", isDirectory: true)
        let paths = EdgeAppPaths(baseURL: local, homeDirectoryURL: root)
        try paths.ensureCoreDirectories()
        try fm.createDirectory(at: media, withIntermediateDirectories: true)
        let oldFile = paths.recordingsDirectory.appendingPathComponent("clip.mp4")
        let tags = paths.screenshotsDirectory.appendingPathComponent("screenshot-tags.json")
        let index = local.appendingPathComponent("recordings-index.json")
        try Data("original".utf8).write(to: oldFile)
        try JSONSerialization.data(withJSONObject: [["videoPath": oldFile.path, "url": oldFile.absoluteString]]).write(to: index)
        try JSONSerialization.data(withJSONObject: ["notesByPath": [oldFile.path: "note"]]).write(to: tags)
        let suite = "EdgeDeck.test.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let migration = EdgeMediaMigration(paths: paths, preferences: EdgeDeckPreferences(defaults: defaults))
        try migration.select(media)
        let occupied = paths.recordingsDirectory.appendingPathComponent("clip.mp4")
        let moved = paths.recordingsDirectory.appendingPathComponent("clip-2.mp4")
        try Data("different".utf8).write(to: occupied)
        _ = try await migration.migrate()
        _ = try await migration.migrate()
        XCTAssertEqual(try Data(contentsOf: occupied), Data("different".utf8))
        XCTAssertEqual(try Data(contentsOf: oldFile), try Data(contentsOf: moved))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: paths.recordingsDirectory.path).count, 2)
        let saved = try JSONDecoder().decode([[String: String]].self, from: Data(contentsOf: index))
        XCTAssertEqual(saved.first?["videoPath"], moved.path)
        XCTAssertEqual(saved.first?["url"], moved.absoluteString)
        let notes = try JSONDecoder().decode([String: [String: String]].self, from: Data(contentsOf: tags))
        XCTAssertEqual(notes["notesByPath"]?[moved.path], "note")
        XCTAssertFalse(fm.fileExists(atPath: paths.screenshotsDirectory.appendingPathComponent("screenshot-tags.json").path))
    }

    func testConfiguredLocationFailsClosedForForeignVolumeLinksAndCorruptConfig() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        let media = root.appendingPathComponent("Media", isDirectory: true)
        let local = root.appendingPathComponent("Local", isDirectory: true)
        let paths = EdgeAppPaths(baseURL: local, homeDirectoryURL: root)
        try fm.createDirectory(at: media, withIntermediateDirectories: true)
        try paths.configureMediaLocation(at: media)
        XCTAssertTrue(paths.mediaStatus().available)
        XCTAssertThrowsError(try paths.validateMediaStorage(requiredBytes: Int64.max))
        XCTAssertThrowsError(try paths.ensureMediaDirectory(local))
        let link = paths.mediaRootURL.appendingPathComponent("redirect", isDirectory: true)
        try fm.createSymbolicLink(at: link, withDestinationURL: local)
        XCTAssertThrowsError(try paths.ensureMediaDirectory(link.appendingPathComponent("escape")))
        XCTAssertFalse(fm.fileExists(atPath: local.appendingPathComponent("escape").path))
        let file = paths.mediaConfigurationURL
        let json = try String(contentsOf: file, encoding: .utf8)
        let id = try XCTUnwrap(paths.mediaConfiguration()?.current.uuid)
        try Data(json.replacingOccurrences(of: id, with: UUID().uuidString).utf8).write(to: file)
        XCTAssertThrowsError(try paths.ensureMediaDirectory(paths.recordingsDirectory))
        try Data("broken".utf8).write(to: file)
        try paths.ensureCoreDirectories()
        XCTAssertTrue(paths.hasMediaLocation)
        XCTAssertFalse(paths.mediaStatus().available)
        XCTAssertThrowsError(try paths.ensureMediaDirectory(paths.screenshotsPinnedDirectory))
        XCTAssertFalse(fm.fileExists(atPath: local.appendingPathComponent("Recordings").path))
    }
}
