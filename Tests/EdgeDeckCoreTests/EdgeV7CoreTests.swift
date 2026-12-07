import Foundation
import XCTest
@testable import EdgeDeckCore

final class EdgeV7CoreTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("edgedeck-v7-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
    }

    // MARK: - 1. WeChat Link Extractor

    func testWeChatArticleTrackingStripPreservesCanonicalParameters() throws {
        let raw = "https://mp.weixin.qq.com/s?__biz=MzA3&mid=2650&idx=1&sn=abc123&chksm=deadbeef&scene=21&mpshare=1&srcid=1207&sharer_shareinfo=x&sharer_shareinfo_first=y&from=timeline&isappinstalled=0#rd"
        let cleaned = try XCTUnwrap(EdgeWeChatLinkExtractor.cleanURLString(raw))
        let components = try XCTUnwrap(URLComponents(string: cleaned))
        let names = Set((components.queryItems ?? []).map(\.name))
        XCTAssertEqual(names, ["__biz", "mid", "idx", "sn"])
        XCTAssertNil(components.fragment)
        XCTAssertEqual(components.queryItems?.first { $0.name == "sn" }?.value, "abc123")
        XCTAssertEqual(components.host, "mp.weixin.qq.com")
    }

    func testWeChatChannelsAndHostClassification() throws {
        XCTAssertTrue(EdgeWeChatLinkExtractor.isWeChatArticleHost("mp.weixin.qq.com"))
        XCTAssertTrue(EdgeWeChatLinkExtractor.isWeChatChannelHost("channels.weixin.qq.com"))
        XCTAssertFalse(EdgeWeChatLinkExtractor.isWeChatHost("example.com"))

        let channel = try XCTUnwrap(EdgeWeChatLinkExtractor.extract(from: "https://channels.weixin.qq.com/web/pages/feed?eid=export123"))
        XCTAssertTrue(channel.isWeChatChannel)
        XCTAssertFalse(channel.isWeChatArticle)
        XCTAssertEqual(channel.title, "微信视频号")
        XCTAssertTrue(channel.urlString.contains("eid=export123"))
    }

    func testTitleThenURLAndURLThenTitle() throws {
        let titleFirst = try XCTUnwrap(EdgeWeChatLinkExtractor.extract(
            from: "深度解析 Swift 6 并发\nhttps://mp.weixin.qq.com/s?__biz=AA&mid=1&idx=1&sn=zz&scene=21#rd"
        ))
        XCTAssertEqual(titleFirst.title, "深度解析 Swift 6 并发")
        XCTAssertTrue(titleFirst.isWeChatArticle)
        XCTAssertFalse(titleFirst.urlString.contains("scene="))
        XCTAssertFalse(titleFirst.urlString.contains("#rd"))

        let urlFirst = try XCTUnwrap(EdgeWeChatLinkExtractor.extract(
            from: "https://example.com/post/42\n一篇很棒的文章"
        ))
        XCTAssertEqual(urlFirst.urlString, "https://example.com/post/42")
        XCTAssertEqual(urlFirst.title, "一篇很棒的文章")
        XCTAssertFalse(urlFirst.isWeChatArticle)
    }

    func testTrailingCJKPunctuationIsStripped() throws {
        let extracted = try XCTUnwrap(EdgeWeChatLinkExtractor.extract(
            from: "快来看看 https://example.com/a/b。"
        ))
        XCTAssertEqual(extracted.urlString, "https://example.com/a/b")
        XCTAssertEqual(EdgeWeChatLinkExtractor.cleanURLString("https://example.com/x，"), "https://example.com/x")
        XCTAssertNil(EdgeWeChatLinkExtractor.extract(from: "没有任何链接的纯文本"))
    }

    @MainActor
    func testPinAutoClassifiedStringUsesWeChatExtraction() throws {
        let store = EdgePinnedDockStore(
            fileURL: tempRoot.appendingPathComponent("pinned.json"),
            linksDirectoryURL: tempRoot.appendingPathComponent("PinnedLinks", isDirectory: true)
        )
        let pinned = store.pinAutoClassified(
            strings: ["Swift 并发最佳实践\nhttps://mp.weixin.qq.com/s?__biz=QQ&mid=9&idx=2&sn=ff&chksm=11&scene=7#rd"],
            side: .left
        )
        XCTAssertEqual(pinned.count, 1)
        let item = try XCTUnwrap(pinned.first)
        XCTAssertEqual(item.kind, .webURL)
        XCTAssertEqual(item.title, "Swift 并发最佳实践")
        XCTAssertTrue(item.target.contains("__biz=QQ"))
        XCTAssertTrue(item.target.contains("sn=ff"))
        XCTAssertFalse(item.target.contains("chksm"))
        XCTAssertFalse(item.target.contains("scene"))

        let snippet = store.pinAutoClassified(strings: ["只是一段普通文字"], side: .left)
        XCTAssertEqual(snippet.first?.kind, .textSnippet)
    }

    // MARK: - 2. Clipboard History Store

    func testClipboardClassifyAndConcealedTypes() {
        XCTAssertEqual(EdgeClipboardHistoryStore.classify(text: "https://example.com/page"), .url)
        XCTAssertEqual(EdgeClipboardHistoryStore.classify(text: "~/Documents/report.pdf"), .path)
        XCTAssertEqual(EdgeClipboardHistoryStore.classify(text: "/usr/local/bin"), .path)
        XCTAssertEqual(EdgeClipboardHistoryStore.classify(text: "let x = foo()"), .code)
        XCTAssertEqual(EdgeClipboardHistoryStore.classify(text: "line one\nline two"), .code)
        XCTAssertEqual(EdgeClipboardHistoryStore.classify(text: "明天下午三点开会"), .text)

        XCTAssertTrue(EdgeClipboardHistoryStore.concealedTypes.contains("org.nspasteboard.ConcealedType"))
        XCTAssertTrue(EdgeClipboardHistoryStore.containsConcealedType(["public.utf8-plain-text", "org.nspasteboard.ConcealedType"]))
        XCTAssertTrue(EdgeClipboardHistoryStore.containsConcealedType(["org.nspasteboard.TransientType"]))
        XCTAssertFalse(EdgeClipboardHistoryStore.containsConcealedType(["public.utf8-plain-text"]))
    }

    func testClipboardRingBufferKeepsPinnedItems() throws {
        let fileURL = tempRoot.appendingPathComponent("clipboard/history.json")
        let store = EdgeClipboardHistoryStore(fileURL: fileURL, maxItems: 100)
        let base = Date(timeIntervalSince1970: 1_800_000_000)

        let first = try XCTUnwrap(store.recordText("pinned-keeper", sourceApp: "Notes", now: base))
        XCTAssertTrue(store.togglePin(id: first.id))

        for index in 0..<150 {
            store.recordText("entry-\(index)", now: base.addingTimeInterval(Double(index + 1)))
        }

        let items = store.currentItems()
        XCTAssertEqual(items.count, 100)
        XCTAssertTrue(items.contains { $0.id == first.id && $0.isPinned })
        XCTAssertEqual(items.first?.content, "entry-149")
        XCTAssertFalse(items.contains { $0.content == "entry-0" })

        // Re-recording an existing entry moves it to the top without duplicating.
        store.recordText("entry-120", now: base.addingTimeInterval(500))
        XCTAssertEqual(store.currentItems().first?.content, "entry-120")
        XCTAssertEqual(store.currentItems().filter { $0.content == "entry-120" }.count, 1)

        try store.save()
        let reloaded = EdgeClipboardHistoryStore(fileURL: fileURL, maxItems: 100)
        XCTAssertEqual(reloaded.currentItems().count, 100)
        let attrs = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    }

    func testClipboardTogglePinClearUnpinnedAndDelete() throws {
        let store = EdgeClipboardHistoryStore(
            fileURL: tempRoot.appendingPathComponent("history.json"),
            maxItems: 10
        )
        let a = try XCTUnwrap(store.recordText("alpha"))
        let b = try XCTUnwrap(store.recordText("https://example.com"))
        let c = try XCTUnwrap(store.recordText("~/Desktop"))
        XCTAssertEqual(b.kind, .url)
        XCTAssertEqual(c.kind, .path)

        XCTAssertTrue(store.togglePin(id: a.id))
        XCTAssertEqual(store.item(id: a.id)?.isPinned, true)
        XCTAssertFalse(store.togglePin(id: "missing"))

        XCTAssertEqual(store.clearUnpinned(), 2)
        XCTAssertEqual(store.currentItems().map(\.id), [a.id])

        XCTAssertTrue(store.togglePin(id: a.id))
        XCTAssertEqual(store.item(id: a.id)?.isPinned, false)

        XCTAssertTrue(store.delete(id: a.id))
        XCTAssertFalse(store.delete(id: a.id))
        XCTAssertTrue(store.currentItems().isEmpty)
    }

    // MARK: - 3. Self Footprint Reclaim Recommendations

    func testReclaimRecommendationsEmptyWhenOptimal() {
        let optimal = EdgeSelfFootprintSnapshot(physicalFootprintBytes: 40 * 1_048_576, activeWebViewCount: 1)
        XCTAssertEqual(optimal.health, .optimal)
        XCTAssertTrue(optimal.reclaimRecommendations.isEmpty)
    }

    func testReclaimRecommendationsConcreteWhenElevatedOrWebViewsActive() {
        let elevated = EdgeSelfFootprintSnapshot(physicalFootprintBytes: 110 * 1_048_576, activeWebViewCount: 2)
        XCTAssertEqual(elevated.health, .elevated)
        XCTAssertFalse(elevated.reclaimRecommendations.isEmpty)
        XCTAssertTrue(elevated.reclaimRecommendations.contains { $0.contains("2") && $0.contains("网页工作台") })
        XCTAssertTrue(elevated.reclaimRecommendations.contains { $0.contains("URLCache") })

        let busyButOptimal = EdgeSelfFootprintSnapshot(
            physicalFootprintBytes: 60 * 1_048_576,
            activeWebViewCount: 4,
            hibernatedWebViewCount: 1
        )
        XCTAssertEqual(busyButOptimal.health, .optimal)
        XCTAssertEqual(busyButOptimal.reclaimRecommendations.count, 1)
        XCTAssertTrue(busyButOptimal.reclaimRecommendations[0].contains("4"))

        let anomaly = EdgeSelfFootprintSnapshot(physicalFootprintBytes: 200 * 1_048_576, activeWebViewCount: 0)
        XCTAssertEqual(anomaly.health, .anomaly)
        XCTAssertGreaterThanOrEqual(anomaly.reclaimRecommendations.count, 2)
    }

    // MARK: - 4. Extension Card Row (kind / indented / buttons)

    func testExtensionCardRowDecodesStructuredFields() throws {
        let json = """
        {
          "id": "acct-claude-work",
          "label": "work",
          "detail": "~/.claude-work",
          "tone": "ok",
          "kind": "account",
          "indented": true,
          "action": "open_home",
          "params": {"home": "~/.claude-work"},
          "buttons": [
            {"label": "CLI", "kind": "cli", "action": "launch_cli", "params": {"provider": "claude"}, "enabled": true},
            {"label": "APP", "kind": "app", "action": "launch_app", "enabled": false},
            {"label": "Web", "action": "open_web"}
          ]
        }
        """
        let row = try JSONDecoder().decode(EdgeExtensionCardRow.self, from: Data(json.utf8))
        XCTAssertEqual(row.kind, "account")
        XCTAssertEqual(row.indented, true)
        XCTAssertEqual(row.action, "open_home")
        let buttons = try XCTUnwrap(row.buttons)
        XCTAssertEqual(buttons.count, 3)
        XCTAssertEqual(buttons[0].label, "CLI")
        XCTAssertEqual(buttons[0].params?["provider"], "claude")
        XCTAssertTrue(buttons[0].enabled)
        XCTAssertFalse(buttons[1].enabled)
        XCTAssertTrue(buttons[2].enabled, "enabled defaults to true when missing")
        XCTAssertNil(buttons[2].kind)
        XCTAssertEqual(Set(buttons.map(\.id)).count, 3)

        let header = try JSONDecoder().decode(
            EdgeExtensionCardRow.self,
            from: Data(#"{"id":"hdr","label":"Claude","detail":"2 个账号","kind":"header","indented":false}"#.utf8)
        )
        XCTAssertEqual(header.kind, "header")
        XCTAssertEqual(header.indented, false)
        XCTAssertNil(header.buttons)

        let roundTrip = try JSONDecoder().decode(EdgeExtensionCardRow.self, from: JSONEncoder().encode(row))
        XCTAssertEqual(roundTrip, row)
    }

    func testExtensionCardRowBackwardCompatibleWithoutStructuredFields() throws {
        let legacy = try JSONDecoder().decode(
            EdgeExtensionCardRow.self,
            from: Data(#"{"label":"CPU","detail":"12%","tone":"ok"}"#.utf8)
        )
        XCTAssertEqual(legacy.id, "CPU|12%")
        XCTAssertNil(legacy.kind)
        XCTAssertNil(legacy.indented)
        XCTAssertNil(legacy.buttons)

        let constructed = EdgeExtensionCardRow(label: "Memory", detail: "4 GB")
        XCTAssertNil(constructed.kind)
        XCTAssertNil(constructed.buttons)
    }

    // MARK: - 5. Pin Behavior Mode Persistence

    @MainActor
    func testPinBehaviorModePersistenceRoundTrip() throws {
        let suiteName = "EdgeV7CoreTests.pinBehavior.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let prefs = EdgeDeckPreferences(defaults: defaults)
        XCTAssertEqual(prefs.pinBehaviorMode, .floatingOverlay)

        prefs.pinBehaviorMode = .pushAside
        XCTAssertEqual(EdgeDeckPreferences(defaults: defaults).pinBehaviorMode, .pushAside)

        prefs.pinBehaviorMode = .floatingOverlay
        XCTAssertEqual(EdgeDeckPreferences(defaults: defaults).pinBehaviorMode, .floatingOverlay)

        defaults.set("bogus-mode", forKey: "EdgeDeck.pinBehaviorMode")
        XCTAssertEqual(EdgeDeckPreferences(defaults: defaults).pinBehaviorMode, .floatingOverlay)

        XCTAssertEqual(EdgePinBehaviorMode.pushAside.displayName, "固定并排推开（共用一屏）")
        XCTAssertEqual(EdgePinBehaviorMode.allCases.count, 2)
    }

    // MARK: - 6. Manifest Optional Logo Path

    func testManifestDecodesOptionalLogoAndRejectsTraversal() throws {
        let withLogo = try JSONDecoder().decode(
            EdgeExtensionManifest.self,
            from: Data(#"{"id":"demo","name":"Demo","entry":"index.html","logo":"logo.png"}"#.utf8)
        )
        XCTAssertEqual(withLogo.logo, "logo.png")

        let omittedLogo = try JSONDecoder().decode(
            EdgeExtensionManifest.self,
            from: Data(#"{"id":"demo-plain","name":"Plain","entry":"index.html"}"#.utf8)
        )
        XCTAssertNil(omittedLogo.logo)

        let unsafeLogo = try JSONDecoder().decode(
            EdgeExtensionManifest.self,
            from: Data(#"{"id":"demo-unsafe","name":"Unsafe","entry":"index.html","logo":"../../etc/passwd"}"#.utf8)
        )
        XCTAssertNil(unsafeLogo.logo)
        XCTAssertNil(EdgeExtensionManifest.sanitizedRelativeLogoPath("/abs/logo.png"))
    }
}
