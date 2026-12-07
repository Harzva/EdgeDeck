import AppKit
import EdgeDeckCore
import Foundation
import XCTest
@testable import EdgeDeck

final class EdgeInteractiveClosedLoopTests: XCTestCase {
    private var tempRoot: URL!
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("edgedeck-closed-loop-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        suiteName = "io.edgedeck.tests.closedloop.\(UUID().uuidString)"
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
    func testScreenshotShelfErrorBannerDismissesCompletelyOnCloseClick() throws {
        let paths = EdgeAppPaths(baseURL: tempRoot, homeDirectoryURL: tempRoot)
        try paths.ensureCoreDirectories()
        let prefs = EdgeDeckPreferences(defaults: defaults)
        let store = EdgeScreenshotShelfStore(paths: paths, preferences: prefs, systemScreencaptureDefaults: defaults)

        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        pb.clearContents()

        XCTAssertThrowsError(try store.captureFromPasteboard(pb)) { error in
            XCTAssertEqual(error as? EdgeScreenshotError, .clipboardNoImage)
        }
        XCTAssertEqual(store.lastErrorMessage, "剪贴板当前没有图片")

        // Simulate clicking the banner dismiss `✕` button
        store.clearErrorMessage()
        XCTAssertNil(store.lastErrorMessage)

        // Repeat capture-then-dismiss cycle cleanly
        XCTAssertThrowsError(try store.captureFromPasteboard(pb))
        XCTAssertEqual(store.lastErrorMessage, "剪贴板当前没有图片")
        store.clearErrorMessage()
        XCTAssertNil(store.lastErrorMessage)
    }

    func testMultiHomeLeftDockParserDistinguishesMultiAccountIndentFromFlatSingleAccount() throws {
        let snapshotJSON = """
        {
          "badge": "5 账号",
          "tone": "ok",
          "items": [
            {
              "id": "hdr-google",
              "label": "Google",
              "detail": "2 个账号",
              "kind": "header",
              "indented": false
            },
            {
              "id": "acct-google-default",
              "label": "默认",
              "detail": "~",
              "kind": "account",
              "indented": true,
              "action": "open_home",
              "params": {"home": "~"},
              "buttons": [
                {"label": "AGY CLI", "kind": "cli", "action": "launch_cli", "params": {"provider": "google", "home": "~"}, "enabled": true},
                {"label": "Antigravity", "kind": "app", "action": "launch_app", "params": {"provider": "google", "app": "antigravity", "home": "~"}, "enabled": true},
                {"label": "Gemini", "kind": "app", "action": "launch_app", "params": {"provider": "google", "app": "gemini", "home": "~"}, "enabled": true}
              ]
            },
            {
              "id": "acct-google-work",
              "label": "work",
              "detail": "~/.gemini-accounts/work",
              "kind": "account",
              "indented": true,
              "action": "open_home",
              "params": {"home": "~/.gemini-accounts/work"},
              "buttons": [
                {"label": "AGY CLI", "kind": "cli", "action": "launch_cli", "params": {"provider": "google", "home": "~/.gemini-accounts/work"}, "enabled": true},
                {"label": "Antigravity", "kind": "app", "action": "launch_app", "params": {"provider": "google", "app": "antigravity", "home": "~/.gemini-accounts/work"}, "enabled": true},
                {"label": "Gemini", "kind": "app", "action": "launch_app", "params": {"provider": "google", "app": "gemini", "home": "~/.gemini-accounts/work"}, "enabled": false}
              ]
            },
            {
              "id": "hdr-claude",
              "label": "Claude",
              "detail": "2 个账号",
              "kind": "header",
              "indented": false
            },
            {
              "id": "acct-claude-default",
              "label": "默认",
              "detail": "~",
              "kind": "account",
              "indented": true,
              "buttons": [
                {"label": "CLI", "kind": "cli", "action": "launch_cli", "enabled": true},
                {"label": "APP", "kind": "app", "action": "launch_app", "enabled": true}
              ]
            },
            {
              "id": "acct-claude-lab",
              "label": "lab",
              "detail": "~/.claude-accounts/lab",
              "kind": "account",
              "indented": true,
              "buttons": [
                {"label": "CLI", "kind": "cli", "action": "launch_cli", "enabled": true},
                {"label": "APP", "kind": "app", "action": "launch_app", "enabled": false}
              ]
            },
            {
              "id": "acct-kimi-default",
              "label": "Kimi",
              "detail": "~",
              "kind": "account",
              "indented": false,
              "buttons": [
                {"label": "CLI", "kind": "cli", "action": "launch_cli", "enabled": true},
                {"label": "APP", "kind": "app", "action": "launch_app", "enabled": true}
              ]
            }
          ]
        }
        """

        let snapshot = try JSONDecoder().decode(EdgeExtensionCardSnapshot.self, from: Data(snapshotJSON.utf8))
        let providers = EdgeLeftDockMultiHomeParser.parse(snapshot: snapshot)

        XCTAssertEqual(providers.count, 3)

        let google = providers[0]
        XCTAssertTrue(google.isMultiAccount)
        XCTAssertEqual(google.providerKey, "google")
        XCTAssertEqual(google.accounts.count, 2)
        XCTAssertEqual(google.accounts[0].buttons.map(\.label), ["AGY CLI", "Antigravity", "Gemini"])
        XCTAssertEqual(google.accounts[1].buttons.map(\.enabled), [true, true, false])

        let claude = providers[1]
        XCTAssertTrue(claude.isMultiAccount)
        XCTAssertEqual(claude.providerKey, "claude")
        XCTAssertEqual(claude.accounts.count, 2)
        XCTAssertEqual(claude.accounts[0].buttons.map(\.label), ["CLI", "APP"])

        let kimi = providers[2]
        XCTAssertFalse(kimi.isMultiAccount)
        XCTAssertEqual(kimi.providerKey, "kimi")
        XCTAssertEqual(kimi.accounts.count, 1)
        XCTAssertEqual(kimi.accounts[0].buttons.map(\.label), ["CLI", "APP"])
    }

    @MainActor
    func testExtensionManifestAndLogoCacheFallbackResolution() throws {
        let rootDir = tempRoot.appendingPathComponent("demo-ext", isDirectory: true)
        try FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)

        let pngRep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 16,
            pixelsHigh: 16,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        let pngData = try XCTUnwrap(pngRep.representation(using: .png, properties: [:]))
        let logoURL = rootDir.appendingPathComponent("custom-logo.png")
        try pngData.write(to: logoURL)

        let cache = EdgeExtensionLogoCache()
        let loaded = cache.image(
            extensionID: "demo-ext",
            rootURL: rootDir,
            logoFileName: "custom-logo.png"
        )
        XCTAssertNotNil(loaded)

        let traversalBlocked = cache.image(
            extensionID: "demo-ext",
            rootURL: rootDir,
            logoFileName: "../../etc/passwd"
        )
        XCTAssertNil(traversalBlocked)
    }

    func testProjectDiscoveryLeftDockParserExtractsPathsAndAgentBadges() throws {
        let json = """
        {
          "badge": "2 工程",
          "tone": "accent",
          "items": [
            {
              "id": "/tmp/demo/EdgeDeck",
              "label": "EdgeDeck",
              "detail": "~/Projects/EdgeDeck · 5m 前",
              "tone": "accent",
              "action": "open_finder",
              "params": {"path": "/tmp/demo/EdgeDeck"},
              "badges": [
                {"label": "Codex · 12", "tone": "ok"},
                {"label": "Claude · 4", "tone": "warn"},
                {"label": "Antigravity · 2", "tone": "accent"}
              ],
              "buttons": [
                {"label": "打开", "kind": "app", "action": "open_finder", "params": {"path": "/tmp/demo/EdgeDeck"}, "enabled": true},
                {"label": "终端", "kind": "cli", "action": "open_terminal", "params": {"path": "/tmp/demo/EdgeDeck"}, "enabled": true}
              ]
            }
          ]
        }
        """

        let snapshot = try JSONDecoder().decode(EdgeExtensionCardSnapshot.self, from: Data(json.utf8))
        let parsed = EdgeLeftDockProjectsParser.parse(snapshot: snapshot)

        XCTAssertEqual(parsed.count, 1)
        XCTAssertEqual(parsed[0].name, "EdgeDeck")
        XCTAssertEqual(parsed[0].path, "/tmp/demo/EdgeDeck")
        XCTAssertEqual(parsed[0].agentBadges.map(\.label), ["Codex · 12", "Claude · 4", "Antigravity · 2"])
        XCTAssertEqual(parsed[0].openFinderParams["path"], "/tmp/demo/EdgeDeck")
        XCTAssertEqual(parsed[0].openTerminalParams["path"], "/tmp/demo/EdgeDeck")
    }
}
