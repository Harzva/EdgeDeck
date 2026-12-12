import EdgeDeckCore
import Foundation
import XCTest
@testable import EdgeDeck

final class EdgeRecordingCleanupCenterTests: XCTestCase {
    @MainActor
    private func waitForFinish(_ center: EdgeRecordingCleanupCenter, _ source: URL) async throws {
        for _ in 0..<200 {
            if !center.isWorking(source) { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("Cleanup did not finish")
    }

    @MainActor
    func testRepeatedClicksReuseOutputAndManualEditsSurviveRelaunch() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let source = folder.appendingPathComponent("样片.mp4")
        let original = Data("source".utf8)
        try original.write(to: source)
        let center = EdgeRecordingCleanupCenter(defaults: defaults, paths: EdgeAppPaths(baseURL: folder)) { _, output, args in
            try Data((args.isEmpty ? "auto" : args.joined(separator: " ")).utf8).write(to: output)
            return args.isEmpty ? "outer_frame" : "manual"
        }
        center.clean(source)
        center.clean(source)
        try await waitForFinish(center, source)
        let first = try XCTUnwrap(center.output(for: source))
        center.clean(source)
        XCTAssertFalse(center.isWorking(source))
        center.clean(source, crop: CGRect(x: 5, y: 3, width: 201, height: 101), keep: 0.25...1.75)
        try await waitForFinish(center, source)
        let revised = try XCTUnwrap(center.output(for: source))
        XCTAssertNotEqual(first, revised)
        XCTAssertEqual(center.summary(for: source), "已按选区导出")
        XCTAssertEqual(try String(contentsOf: revised, encoding: .utf8), "--crop 5,3,200,100 --keep 0.25,1.75")
        XCTAssertEqual(try String(contentsOf: first, encoding: .utf8), "auto")
        XCTAssertEqual(EdgeRecordingCleanupCenter(defaults: defaults, paths: EdgeAppPaths(baseURL: folder)).output(for: source), revised)
        center.clean(source, regenerate: true)
        try await waitForFinish(center, source)
        let third = try XCTUnwrap(center.output(for: source))
        XCTAssertNotEqual(third, revised)
        XCTAssertEqual(try Data(contentsOf: source), original)
    }

    @MainActor
    func testReviewCanBeRecoveredByManualCrop() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("review.mp4")
        try Data([1]).write(to: source)
        let suite = "io.edgedeck.test.manual-cleanup.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let center = EdgeRecordingCleanupCenter(defaults: defaults, paths: EdgeAppPaths(baseURL: folder)) { _, output, args in
            guard !args.isEmpty else { throw NSError(domain: "fixture", code: 1, userInfo: [NSLocalizedDescriptionKey: "请手选裁框"]) }
            try Data([2]).write(to: output)
            return nil
        }
        center.clean(source)
        try await waitForFinish(center, source)
        XCTAssertEqual(center.error(for: source), "请手选裁框")
        XCTAssertNil(center.output(for: source))
        center.clean(source, crop: CGRect(x: 0, y: 0, width: 200, height: 100), keep: 0...1)
        try await waitForFinish(center, source)
        XCTAssertNil(center.error(for: source))
        XCTAssertNotNil(center.output(for: source))
    }
}
