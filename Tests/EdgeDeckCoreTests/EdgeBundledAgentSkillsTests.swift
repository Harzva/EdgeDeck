import Foundation
import XCTest
@testable import EdgeDeckCore

final class EdgeBundledAgentSkillsTests: XCTestCase {
    func testPromotionRetainsPreviousVersionAndStableSkillPath() throws {
        let root = try fixture()
        let bundled = root.appendingPathComponent("bundle")
        let managed = root.appendingPathComponent("managed")
        let current = managed.appendingPathComponent("current")
        let previous = managed.appendingPathComponent("previous")
        try createSkill(at: bundled, version: "1.0.0")

        XCTAssertFalse(try EdgeBundledAgentSkills.sync(bundledSkill: bundled, managedRoot: managed))
        XCTAssertFalse(FileManager.default.fileExists(atPath: managed.path))
        try enable(at: managed)

        XCTAssertTrue(try EdgeBundledAgentSkills.sync(bundledSkill: bundled, managedRoot: managed))
        XCTAssertEqual(try contents(at: current), "initial")
        XCTAssertFalse(try EdgeBundledAgentSkills.sync(bundledSkill: bundled, managedRoot: managed))

        try createSkill(at: bundled, version: "1.1.0", script: "updated")
        XCTAssertTrue(try EdgeBundledAgentSkills.sync(bundledSkill: bundled, managedRoot: managed))
        XCTAssertEqual(try contents(at: current), "updated")
        XCTAssertEqual(try contents(at: previous), "initial")
        XCTAssertFalse(try EdgeBundledAgentSkills.sync(bundledSkill: bundled, managedRoot: managed))

        try createSkill(at: bundled, version: "1.1.0", script: "repackaged")
        XCTAssertTrue(try EdgeBundledAgentSkills.sync(bundledSkill: bundled, managedRoot: managed))
        XCTAssertEqual(try contents(at: current), "repackaged")
        XCTAssertEqual(try contents(at: previous), "updated")
    }

    func testInvalidBundlePreservesCurrentAndForeignLink() throws {
        let root = try fixture()
        let bundled = root.appendingPathComponent("bundle")
        let managed = root.appendingPathComponent("managed")
        let current = managed.appendingPathComponent("current")
        try enable(at: managed)
        try createSkill(at: bundled, version: "1.0.0")
        XCTAssertTrue(try EdgeBundledAgentSkills.sync(bundledSkill: bundled, managedRoot: managed))

        try createSkill(at: bundled, version: "invalid-version", script: "malformed")
        XCTAssertThrowsError(try EdgeBundledAgentSkills.sync(bundledSkill: bundled, managedRoot: managed))
        XCTAssertEqual(try contents(at: current), "initial")

        let foreign = root.appendingPathComponent("foreign")
        try createSkill(at: foreign, version: "2.0.0", script: "owner copy")
        try FileManager.default.removeItem(at: current)
        try FileManager.default.createSymbolicLink(at: current, withDestinationURL: foreign)
        try createSkill(at: bundled, version: "1.1.0", script: "updated")
        XCTAssertThrowsError(try EdgeBundledAgentSkills.sync(bundledSkill: bundled, managedRoot: managed))
        XCTAssertEqual(try contents(at: current), "owner copy")
        XCTAssertEqual(try contents(at: foreign), "owner copy")
    }

    func testCorruptedPackageCanBeRecoveredWithoutOverwritingHealthyPrevious() throws {
        let root = try fixture()
        let bundled = root.appendingPathComponent("bundle")
        let managed = root.appendingPathComponent("managed")
        let current = managed.appendingPathComponent("current")
        try enable(at: managed)
        try createSkill(at: bundled, version: "1.0.0")
        XCTAssertTrue(try EdgeBundledAgentSkills.sync(bundledSkill: bundled, managedRoot: managed))
        try createSkill(at: bundled, version: "1.1.0", script: "updated")
        XCTAssertTrue(try EdgeBundledAgentSkills.sync(bundledSkill: bundled, managedRoot: managed))

        let corrupt = current.appendingPathComponent("scripts/edgedeck-handoff.py")
        try FileManager.default.removeItem(at: corrupt)
        XCTAssertTrue(try EdgeBundledAgentSkills.sync(bundledSkill: bundled, managedRoot: managed))
        XCTAssertEqual(try contents(at: current), "updated")
        XCTAssertEqual(try contents(at: managed.appendingPathComponent("previous")), "initial")
        XCTAssertFalse(try EdgeBundledAgentSkills.sync(bundledSkill: bundled, managedRoot: managed))
    }

    private func fixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return root
    }

    private func enable(at root: URL) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data().write(to: root.appendingPathComponent("enabled"))
    }

    private func createSkill(at root: URL, version: String, script: String = "initial") throws {
        let scripts = root.appendingPathComponent("scripts")
        try FileManager.default.createDirectory(at: scripts, withIntermediateDirectories: true)
        let manifest = "---\nname: edgedeck\nmetadata:\n  version: \"\(version)\"\n---\n# Test skill\n"
        try Data(manifest.utf8).write(to: root.appendingPathComponent("SKILL.md"))
        try Data(script.utf8).write(to: scripts.appendingPathComponent("edgedeck-handoff.py"))
    }

    private func contents(at root: URL) throws -> String {
        try String(contentsOf: root.appendingPathComponent("scripts/edgedeck-handoff.py"), encoding: .utf8)
    }
}
