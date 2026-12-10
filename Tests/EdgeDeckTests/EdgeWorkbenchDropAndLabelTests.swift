import AppKit
import Foundation
import XCTest
@testable import EdgeDeck
@testable import EdgeDeckCore

@MainActor
final class EdgeWorkbenchDropAndLabelTests: XCTestCase {
    func testWebFilterAndGroupRenamedToWorkbench() {
        XCTAssertEqual(EdgePinnedFilter.web.displayName, "工作台")
        XCTAssertEqual(EdgePinnedGroup.webWorkbenches.displayName, "工作台")
    }

    func testTargetedAppDropSkipsHTMLWorkbenchesAndAllowsNormalAttachments() {
        let htmlURL = URL(fileURLWithPath: "/tmp/音色试听台.html")
        let htmURL = URL(fileURLWithPath: "/tmp/index.htm")
        let weblocURL = URL(fileURLWithPath: "/tmp/link.webloc")
        let appURL = URL(fileURLWithPath: "/Applications/Safari.app")
        let pngURL = URL(fileURLWithPath: "/tmp/preview.png")
        let pdfURL = URL(fileURLWithPath: "/tmp/report.pdf")

        XCTAssertFalse(EdgeDrawerController.shouldAllowTargetedAppDrop(urls: [htmlURL]))
        XCTAssertFalse(EdgeDrawerController.shouldAllowTargetedAppDrop(urls: [htmURL]))
        XCTAssertFalse(EdgeDrawerController.shouldAllowTargetedAppDrop(urls: [weblocURL]))
        XCTAssertFalse(EdgeDrawerController.shouldAllowTargetedAppDrop(urls: [appURL]))
        XCTAssertTrue(EdgeDrawerController.shouldAllowTargetedAppDrop(urls: [pngURL]))
        XCTAssertTrue(EdgeDrawerController.shouldAllowTargetedAppDrop(urls: [pdfURL]))
    }

    func testPasteboardExtractorHandlesLegacyFilenamesForChineseHTML() {
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        let samplePath = "/tmp/音色试听台.html"
        pb.declareTypes([EdgePasteboardDropExtractor.legacyFilenamesType], owner: nil)
        pb.setPropertyList([samplePath], forType: EdgePasteboardDropExtractor.legacyFilenamesType)

        let extracted = EdgePasteboardDropExtractor.extract(from: pb)
        XCTAssertTrue(extracted.urls.contains(where: { $0.isFileURL && $0.path == samplePath }))
    }

    func testFinderServiceInstallerCreatesValidWorkflowBundle() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("edgedeck-service-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let installedFirst = EdgeFinderServiceInstaller.installIfNeeded(
            in: tempDir,
            refreshPasteboardServer: false
        )
        XCTAssertTrue(installedFirst)

        let installedSecond = EdgeFinderServiceInstaller.installIfNeeded(
            in: tempDir,
            refreshPasteboardServer: false
        )
        XCTAssertFalse(installedSecond)

        XCTAssertFalse(EdgeFinderServiceInstaller.shellCommandString.contains("side=left"))
        XCTAssertTrue(EdgeFinderServiceInstaller.shellCommandString.contains("edgedeck-finder-service-v2"))
        let bundleURL = EdgeFinderServiceInstaller.workflowURL(in: tempDir)
        let infoData = try Data(contentsOf: bundleURL.appendingPathComponent("Contents/Info.plist"))
        let wflowData = try Data(contentsOf: bundleURL.appendingPathComponent("Contents/document.wflow"))

        let infoPlist = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: infoData, format: nil) as? [String: Any]
        )
        let services = try XCTUnwrap(infoPlist["NSServices"] as? [[String: Any]])
        let firstService = try XCTUnwrap(services.first)
        let menuItem = try XCTUnwrap(firstService["NSMenuItem"] as? [String: String])
        XCTAssertEqual(menuItem["default"], "发送到 EdgeDeck 工作台")

        let wflowPlist = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: wflowData, format: nil) as? [String: Any]
        )
        let meta = try XCTUnwrap(wflowPlist["workflowMetaData"] as? [String: Any])
        XCTAssertEqual(meta["serviceApplicationBundleID"] as? String, "com.apple.finder")
        XCTAssertEqual(meta["workflowTypeIdentifier"] as? String, "com.apple.Automator.servicesMenu")
    }
}
