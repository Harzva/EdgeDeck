import AppKit
import EdgeDeckCore
import Foundation
import WebKit
import XCTest
@testable import EdgeDeck

final class EdgePinnedWorkbenchSecurityTests: XCTestCase {
    private var suiteName: String!
    private var isolatedDefaults: UserDefaults!
    private var tempDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        suiteName = "io.edgedeck.tests.workbench.security.\(UUID().uuidString)"
        isolatedDefaults = UserDefaults(suiteName: suiteName)!
        isolatedDefaults.removePersistentDomain(forName: suiteName)
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("edgedeck-wb-sec-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let suiteName {
            isolatedDefaults?.removePersistentDomain(forName: suiteName)
        }
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        isolatedDefaults = nil
        suiteName = nil
        tempDir = nil
        try super.tearDownWithError()
    }

    // MARK: - Strict WebKit Configuration Isolation

    @MainActor
    func testPinnedWebViewConfigurationUsesPersistentStoreAndZeroUserScripts() {
        let config = EdgePinnedWebWorkbenchView.makeWebViewConfiguration()

        XCTAssertTrue(
            config.websiteDataStore === WKWebsiteDataStore.default(),
            "Pinned workbenches must use persistent WKWebsiteDataStore.default() so sessions survive reopen."
        )
        XCTAssertTrue(
            config.userContentController.userScripts.isEmpty,
            "Pinned workbenches must NEVER inject any WKUserScript (no window.edgedeck / window.harvis bridge)."
        )
        XCTAssertTrue(config.defaultWebpagePreferences.allowsContentJavaScript)
        XCTAssertFalse(config.preferences.javaScriptCanOpenWindowsAutomatically)
    }

    // MARK: - Web URL Navigation Policy

    func testWebURLNavigationPolicyAllowsLoopbackLANAndHTTPSAndRejectsUnsafeSchemes() {
        let item = EdgePinnedItem(
            kind: .webURL,
            title: "WeMediaBot",
            target: "http://127.0.0.1:3847/#overview",
            side: .left
        )

        let allowed = [
            "http://127.0.0.1:3847/#overview",
            "http://localhost:5678/workflow/1",
            "http://[::1]:3000/dashboard",
            "http://192.168.1.42:8080/status",
            "http://10.0.0.8:9000",
            "http://100.64.0.8:5000",
            "https://example.com/app",
            "about:blank",
        ]
        for raw in allowed {
            let url = URL(string: raw)!
            XCTAssertTrue(
                EdgePinnedWebWorkbenchView.shouldAllowNavigation(to: url, for: item),
                "Expected allowed URL: \(raw)"
            )
        }

        let rejected = [
            "file:///etc/passwd",
            "file:///tmp/edgedeck-test/index.html",
            "javascript:alert(1)",
            "data:text/html,<h1>injected</h1>",
            "http://example.com/plain",
            "http://10.evil.com/spoof",
            "ftp://127.0.0.1/file",
        ]
        for raw in rejected {
            let url = URL(string: raw)!
            XCTAssertFalse(
                EdgePinnedWebWorkbenchView.shouldAllowNavigation(to: url, for: item),
                "Expected rejected URL: \(raw)"
            )
        }
    }

    // MARK: - Local HTML Directory Scoping & Traversal Protection

    func testLocalHTMLNavigationPolicyStrictlyScopesToReadAccessDirectory() throws {
        let siteDir = tempDir.appendingPathComponent("site", isDirectory: true)
        let subDir = siteDir.appendingPathComponent("pages", isDirectory: true)
        let evilSiblingDir = tempDir.appendingPathComponent("site-evil", isDirectory: true)
        let secretDir = tempDir.appendingPathComponent("secret", isDirectory: true)

        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: evilSiblingDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: secretDir, withIntermediateDirectories: true)

        let indexURL = siteDir.appendingPathComponent("index.html")
        let subPageURL = subDir.appendingPathComponent("detail.html")
        let evilSiblingFile = evilSiblingDir.appendingPathComponent("index.html")
        let outsideSecretFile = secretDir.appendingPathComponent("token.txt")
        let symlinkEscape = siteDir.appendingPathComponent("escape")

        try "<h1>Home</h1>".write(to: indexURL, atomically: true, encoding: .utf8)
        try "<h1>Detail</h1>".write(to: subPageURL, atomically: true, encoding: .utf8)
        try "<h1>Evil</h1>".write(to: evilSiblingFile, atomically: true, encoding: .utf8)
        try "SECRET".write(to: outsideSecretFile, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: symlinkEscape, withDestinationURL: secretDir)

        let item = EdgePinnedItem(
            kind: .localHTML,
            title: "Local Site",
            target: indexURL.path,
            readAccessDirectory: siteDir.path,
            side: .left
        )

        XCTAssertTrue(EdgePinnedWebWorkbenchView.shouldAllowNavigation(to: indexURL, for: item))
        XCTAssertTrue(EdgePinnedWebWorkbenchView.shouldAllowNavigation(to: subPageURL, for: item))
        XCTAssertTrue(EdgePinnedWebWorkbenchView.shouldAllowNavigation(to: URL(string: "about:blank")!, for: item))

        // Block parent traversal ../
        let traversalURL = siteDir.appendingPathComponent("../secret/token.txt")
        XCTAssertFalse(EdgePinnedWebWorkbenchView.shouldAllowNavigation(to: traversalURL, for: item))

        // Block sibling directory sharing same string prefix (site vs site-evil)
        XCTAssertFalse(EdgePinnedWebWorkbenchView.shouldAllowNavigation(to: evilSiblingFile, for: item))

        // Block symlink pointing outside readAccessDirectory
        let escapedFileURL = symlinkEscape.appendingPathComponent("token.txt")
        XCTAssertFalse(EdgePinnedWebWorkbenchView.shouldAllowNavigation(to: escapedFileURL, for: item))

        // Block remote http/https/javascript/data inside local file context
        XCTAssertFalse(EdgePinnedWebWorkbenchView.shouldAllowNavigation(to: URL(string: "https://example.com")!, for: item))
        XCTAssertFalse(EdgePinnedWebWorkbenchView.shouldAllowNavigation(to: URL(string: "http://127.0.0.1:3847")!, for: item))
        XCTAssertFalse(EdgePinnedWebWorkbenchView.shouldAllowNavigation(to: URL(string: "javascript:void(0)")!, for: item))
        XCTAssertFalse(EdgePinnedWebWorkbenchView.shouldAllowNavigation(to: URL(string: "data:text/html,hi")!, for: item))
    }

    func testNonWorkbenchKindsRejectAllWebNavigation() {
        let appItem = EdgePinnedItem(kind: .application, title: "Safari", target: "/Applications/Safari.app")
        let fileItem = EdgePinnedItem(kind: .fileLink, title: "README.md", target: "/tmp/README.md")
        let folderItem = EdgePinnedItem(kind: .folderLink, title: "Docs", target: "/tmp/Docs")

        let probe = URL(string: "https://example.com")!
        XCTAssertFalse(EdgePinnedWebWorkbenchView.shouldAllowNavigation(to: probe, for: appItem))
        XCTAssertFalse(EdgePinnedWebWorkbenchView.shouldAllowNavigation(to: probe, for: fileItem))
        XCTAssertFalse(EdgePinnedWebWorkbenchView.shouldAllowNavigation(to: probe, for: folderItem))
    }

    // MARK: - Dual-Side Controller Independence & Live Resize Invariants

    @MainActor
    func testDualSideDrawerControllersMaintainIndependentSidesAndWidths() throws {
        let prefs = EdgeDeckPreferences(defaults: isolatedDefaults)
        let store = EdgePinnedDockStore(
            fileURL: tempDir.appendingPathComponent("pinned.json"),
            linksDirectoryURL: tempDir.appendingPathComponent("PinnedLinks", isDirectory: true)
        )
        let capture = QuickCaptureStore(defaults: isolatedDefaults, storageKey: "test.dual.capture")

        let leftController = EdgeDrawerController(
            side: .left,
            systemPulseModel: SystemPulseModel(),
            quickCaptureStore: capture,
            pinnedStore: store
        )
        let rightController = EdgeDrawerController(
            side: .right,
            systemPulseModel: SystemPulseModel(),
            quickCaptureStore: capture,
            pinnedStore: store
        )

        leftController.attachPreferences(prefs)
        rightController.attachPreferences(prefs)

        XCTAssertEqual(leftController.fixedSide, .left)
        XCTAssertEqual(rightController.fixedSide, .right)
        XCTAssertEqual(leftController.currentDockSide, .left)
        XCTAssertEqual(rightController.currentDockSide, .right)
        XCTAssertFalse(leftController.isVisible)
        XCTAssertFalse(rightController.isVisible)

        // Mutating legacy dockSide on preferences must NOT hijack fixed-side controllers.
        prefs.dockSide = .top
        XCTAssertEqual(leftController.currentDockSide, .left)
        XCTAssertEqual(rightController.currentDockSide, .right)

        // Live resizing the left controller clamps cleanly and never mutates the right controller.
        let initialRightWidth = rightController.currentBodyWidth
        leftController.resize(to: 880, animated: false)
        XCTAssertEqual(leftController.currentBodyWidth, 880)
        XCTAssertEqual(rightController.currentBodyWidth, initialRightWidth)

        leftController.resize(to: 2400, animated: false)
        XCTAssertLessThanOrEqual(leftController.currentBodyWidth, EdgeSideConfig.expandedWidthRange.upperBound)

        leftController.resize(to: 100, animated: false)
        XCTAssertGreaterThanOrEqual(leftController.currentBodyWidth, 260)

        // Pop-out controller ignores non-workbench items cleanly.
        let popout = EdgePinnedPopoutWindowController()
        let fileItem = EdgePinnedItem(kind: .fileLink, title: "README.md", target: "/tmp/README.md")
        popout.open(item: fileItem, pinnedStore: store)
        XCTAssertEqual(popout.openWindowCount, 0)
        XCTAssertFalse(popout.isPoppedOut(fileItem.id))
    }
}
