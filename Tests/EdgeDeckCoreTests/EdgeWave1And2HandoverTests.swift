import Foundation
import XCTest
@testable import EdgeDeckCore

final class EdgeWave1And2HandoverTests: XCTestCase {
    private func makeTempDir(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("edgedeck-handover-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeAppBundle(in parent: URL, name: String, bundleID: String) throws -> URL {
        let appURL = parent.appendingPathComponent(name, isDirectory: true)
        let contents = appURL.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let plist: [String: Any] = ["CFBundleIdentifier": bundleID, "CFBundleName": name]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: contents.appendingPathComponent("Info.plist"))
        return appURL
    }

    // MARK: - U1: Multi-Home In-Place Fusion Deduplication & Codex True Multi-Instance

    func testMultiHomeCodexHomeEnvAndToggleDeduplication() throws {
        let root = try makeTempDir("u1")
        defer { try? FileManager.default.removeItem(at: root) }

        let fakeHome = root.appendingPathComponent("home", isDirectory: true)
        let appsDir = root.appendingPathComponent("Applications", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeHome, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: appsDir, withIntermediateDirectories: true)

        let chatGPTCodex = try makeAppBundle(in: appsDir, name: "ChatGPT.app", bundleID: "com.openai.codex")
        let claudeApp = try makeAppBundle(in: appsDir, name: "Claude.app", bundleID: "com.anthropic.claudefordesktop")
        let agyApp = try makeAppBundle(in: appsDir, name: "Antigravity.app", bundleID: "com.google.antigravity")
        let cursorApp = try makeAppBundle(in: appsDir, name: "Cursor.app", bundleID: "com.cursor.ide")

        let codexManagedAcct = fakeHome
            .appendingPathComponent(".codex-managed-agent/accounts/work-pro", isDirectory: true)
        try FileManager.default.createDirectory(at: codexManagedAcct, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: codexManagedAcct.appendingPathComponent("auth.json"))

        let codexHomeAcct = fakeHome.appendingPathComponent(".codex-accounts/personal/.codex", isDirectory: true)
        try FileManager.default.createDirectory(at: codexHomeAcct, withIntermediateDirectories: true)

        let agyAcct = fakeHome.appendingPathComponent(".gemini-accounts/team", isDirectory: true)
        let desktopAcct = fakeHome.appendingPathComponent("Desktop/evil-acct/.codex", isDirectory: true)
        try FileManager.default.createDirectory(at: agyAcct, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: desktopAcct, withIntermediateDirectories: true)

        let providers = EdgeMultiHomeAgentService.discoverProviders(
            extraDirectoriesRaw: "~/Desktop/evil-acct",
            homeDirectoryURL: fakeHome,
            applicationDirectories: [appsDir]
        )

        let codexGroup = try XCTUnwrap(providers.first { $0.providerKey == "codex" })
        XCTAssertEqual(codexGroup.accounts.count, 3)
        XCTAssertEqual(codexGroup.primaryInstalledAppPath, chatGPTCodex.standardizedFileURL.path)
        XCTAssertFalse(codexGroup.accounts.contains { $0.accountPath.lowercased().contains("/desktop") })

        let workAcct = try XCTUnwrap(codexGroup.accounts.first { $0.name == "work-pro" })
        XCTAssertTrue(workAcct.usesCodexHomeEnv)
        let codexTarget = try XCTUnwrap(codexGroup.appTargets.first)
        let workArgs = try EdgeMultiHomeAgentService.buildAppLaunchArguments(
            account: workAcct,
            appTarget: codexTarget,
            realHomeURL: fakeHome
        )
        XCTAssertEqual(workArgs, [
            "/usr/bin/open", "-n",
            "--env", "CODEX_HOME=\(workAcct.accountPath)",
            "--env", "HOME=\(fakeHome.standardizedFileURL.resolvingSymlinksInPath().path)",
            "-a", chatGPTCodex.standardizedFileURL.path,
        ])

        let personalAcct = try XCTUnwrap(codexGroup.accounts.first { $0.name == "personal" })
        XCTAssertFalse(personalAcct.usesCodexHomeEnv)
        let personalArgs = try EdgeMultiHomeAgentService.buildAppLaunchArguments(
            account: personalAcct,
            appTarget: codexTarget,
            realHomeURL: fakeHome
        )
        XCTAssertEqual(personalArgs, [
            "/usr/bin/open", "-n",
            "--env", "HOME=\(personalAcct.accountPath)",
            "-a", chatGPTCodex.standardizedFileURL.path,
        ])

        let googleGroup = try XCTUnwrap(providers.first { $0.providerKey == "google" })
        let teamAcct = try XCTUnwrap(googleGroup.accounts.first { $0.name == "team" })
        let agyTarget = try XCTUnwrap(googleGroup.appTargets.first { $0.id == "antigravity" })
        let agyArgs = try EdgeMultiHomeAgentService.buildAppLaunchArguments(
            account: teamAcct,
            appTarget: agyTarget,
            realHomeURL: fakeHome
        )
        XCTAssertTrue(agyArgs.contains(where: { $0.hasPrefix("--user-data-dir=") }))

        let pinnedItems: [EdgePinnedItem] = [
            EdgePinnedItem(kind: .application, title: "ChatGPT", target: chatGPTCodex.path, groupTag: "ai-agent"),
            EdgePinnedItem(kind: .application, title: "Claude", target: claudeApp.path, groupTag: "ai-agent"),
            EdgePinnedItem(kind: .application, title: "Antigravity", target: agyApp.path, groupTag: "ai-agent"),
            EdgePinnedItem(kind: .application, title: "Cursor", target: cursorApp.path, groupTag: "ai-agent"),
        ]
        let whenOn = EdgeMultiHomeAgentService.filterDeduplicatedItems(pinnedItems, providers: providers, enabled: true)
        XCTAssertEqual(whenOn.map(\.title), ["Cursor"])

        let whenOff = EdgeMultiHomeAgentService.filterDeduplicatedItems(pinnedItems, providers: providers, enabled: false)
        XCTAssertEqual(whenOff.count, 4)
    }

    // MARK: - U2 & U3+U4 & U5: Preferences, Git/Workbench Inspector, SSH Pub-Only & Quota Rings

    @MainActor
    func testPreferencesAndQuotaRingsAndGitSSHZeroPrivateKey() throws {
        let suite = "io.edgedeck.handover.prefs.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let prefs = EdgeDeckPreferences(defaults: defaults)
        XCTAssertFalse(prefs.hasCompletedPermissionOnboarding)
        XCTAssertTrue(prefs.multiHomeAgentDiscoveryEnabled)
        XCTAssertEqual(prefs.projectsLayoutMode, .list)
        XCTAssertFalse(prefs.aiQuotaDisplayRemaining)

        prefs.hasCompletedPermissionOnboarding = true
        prefs.multiHomeAgentDiscoveryEnabled = false
        prefs.projectsLayoutMode = .grid
        prefs.aiQuotaDisplayRemaining = true

        let reloaded = EdgeDeckPreferences(defaults: defaults)
        XCTAssertTrue(reloaded.hasCompletedPermissionOnboarding)
        XCTAssertFalse(reloaded.multiHomeAgentDiscoveryEnabled)
        XCTAssertEqual(reloaded.projectsLayoutMode, .grid)
        XCTAssertTrue(reloaded.aiQuotaDisplayRemaining)

        let codexRing = EdgeExtensionQuotaRing(
            id: "codex",
            name: "Codex",
            usedPercent: 26.4,
            fiveHourLimit: "26% used",
            weeklyLimit: "14% used",
            resetsAt: "18:00"
        )
        XCTAssertEqual(codexRing.formattedPercentText(showRemaining: false), "26%")
        XCTAssertEqual(codexRing.formattedPercentText(showRemaining: true), "74%")

        let emptyRing = EdgeExtensionQuotaRing(id: "claude", name: "Claude", usedPercent: nil)
        XCTAssertEqual(emptyRing.formattedPercentText(showRemaining: false), "—")
        XCTAssertEqual(emptyRing.formattedPercentText(showRemaining: true), "—")

        let root = try makeTempDir("u3u4")
        defer { try? FileManager.default.removeItem(at: root) }

        let projDir = root.appendingPathComponent("DemoProj", isDirectory: true)
        let wbDir = projDir.appendingPathComponent("workbench", isDirectory: true)
        let nodeModules = projDir.appendingPathComponent("node_modules/pkg", isDirectory: true)
        try FileManager.default.createDirectory(at: wbDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: nodeModules, withIntermediateDirectories: true)
        try "<html><head><title>Ops Console</title></head></html>"
            .write(to: wbDir.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
        try "<html></html>"
            .write(to: nodeModules.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)

        let hit = try XCTUnwrap(EdgeGitWorkspaceInspector.detectProjectWorkbenchHTML(at: projDir))
        XCTAssertEqual(hit.relativeLabel, "workbench/index.html")

        let fakeHome = root.appendingPathComponent("ssh-home", isDirectory: true)
        let sshDir = fakeHome.appendingPathComponent(".ssh", isDirectory: true)
        try FileManager.default.createDirectory(at: sshDir, withIntermediateDirectories: true)
        try "NEVER_READ_THIS_CANARY_999\n"
            .write(to: sshDir.appendingPathComponent("id_ed25519"), atomically: true, encoding: .utf8)
        try "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl dev@edgedeck.local\n"
            .write(to: sshDir.appendingPathComponent("id_ed25519.pub"), atomically: true, encoding: .utf8)
        try "Host github-work\n  HostName github.com\n  IdentityFile ~/.ssh/id_ed25519\n"
            .write(to: sshDir.appendingPathComponent("config"), atomically: true, encoding: .utf8)

        let keys = EdgeGitWorkspaceInspector.scanSSHPublicKeysOnly(in: sshDir)
        XCTAssertEqual(keys.count, 1)
        XCTAssertEqual(keys[0].filename, "id_ed25519.pub")
        XCTAssertEqual(keys[0].algorithm, "ssh-ed25519")
        XCTAssertEqual(keys[0].comment, "dev@edgedeck.local")
        XCTAssertFalse(keys[0].fingerprintSHA256.contains("NEVER_READ_THIS_CANARY_999"))
        let aliases = EdgeGitWorkspaceInspector.parseSSHConfigHostAliases(at: sshDir.appendingPathComponent("config"))
        XCTAssertTrue(aliases.contains(where: { $0.hostAlias == "github-work" && $0.identityKeyName == "id_ed25519" }))
    }

    // MARK: - U6a: EdgeDockURLRouter Handoff Metadata & GroupTag Pinning

    @MainActor
    func testDockURLRouterHandoffAndBotStudioShortcutPinning() throws {
        let root = try makeTempDir("u6a")
        defer { try? FileManager.default.removeItem(at: root) }

        let botBundle = try makeAppBundle(
            in: root,
            name: "BotStudio-watchpaw.app",
            bundleID: "io.edgedeck.botstudio.shortcut.watchpaw"
        )
        let fixedNow = Date(timeIntervalSince1970: 1_765_000_000)
        let encodedPath = try XCTUnwrap(botBundle.path.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed))
        let rawURL = "edgedeck://dock/pin?path=\(encodedPath)&title=Bot%20%C2%B7%20WatchPaw&side=left&groupTag=ai-agent&sourceAgent=Bot%20Studio&sessionID=watchpaw-vet&summaryNote=gemini-3-pro"
        let route = try EdgeDockURLRouter.parse(try XCTUnwrap(URL(string: rawURL)), now: fixedNow)

        let store = EdgePinnedDockStore(
            fileURL: root.appendingPathComponent("pinned.json"),
            linksDirectoryURL: root.appendingPathComponent("Links", isDirectory: true)
        )
        let pinned = try store.apply(route)
        XCTAssertEqual(pinned.kind, .application)
        XCTAssertEqual(pinned.title, "Bot · WatchPaw")
        XCTAssertEqual(pinned.resolvedGroup, .aiAgents)
        XCTAssertEqual(pinned.handoff?.sourceAgent, "Bot Studio")
        XCTAssertEqual(pinned.handoff?.sessionID, "watchpaw-vet")
        XCTAssertEqual(pinned.handoff?.summaryNote, "gemini-3-pro")
        XCTAssertEqual(pinned.handoff?.handedOffAt, fixedNow)
    }

    // MARK: - U8: 17-Plugin Showcase Manual Metadata & 5-Starter Bundle Trust Flow

    @MainActor
    func testCuratedShowcasesAndStarterBundleInstallAndTamperProtection() throws {
        XCTAssertEqual(EdgeMarketplaceCatalog.curatedItems.count, 17)
        XCTAssertEqual(EdgeMarketplaceCatalog.recommendedStarterIDs, [
            "system-controls",
            "clipboard-history",
            "mac-task-manager",
            "mac-spaces-windows",
            "mac-activity-heatmap",
        ])
        XCTAssertEqual(
            EdgeMarketplaceCatalog.recommendedStarterItems.map(\.id),
            EdgeMarketplaceCatalog.recommendedStarterIDs
        )
        XCTAssertEqual(
            Set(EdgeMarketplaceCatalog.curatedItems.filter(\.isRecommendedDefault).map(\.id)),
            Set(EdgeMarketplaceCatalog.recommendedStarterIDs)
        )

        for item in EdgeMarketplaceCatalog.curatedItems {
            let showcase = try XCTUnwrap(item.showcase, "Missing showcase for \(item.id)")
            XCTAssertFalse(showcase.badge.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            XCTAssertFalse(showcase.headline.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            XCTAssertFalse(showcase.story.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            XCTAssertEqual(showcase.highlights.count, 3, "Expected 3 manual highlights for \(item.id)")
            for highlight in showcase.highlights {
                XCTAssertFalse(highlight.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                XCTAssertFalse(highlight.detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            XCTAssertGreaterThanOrEqual(showcase.gradientHexes.count, 2)
            XCTAssertTrue(["left", "right"].contains(showcase.previewSide))
        }

        let suite = "io.edgedeck.handover.u8.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let prefs = EdgeDeckPreferences(defaults: defaults)
        XCTAssertFalse(prefs.hasDismissedStarterBundlePrompt)
        prefs.hasDismissedStarterBundlePrompt = true
        XCTAssertTrue(EdgeDeckPreferences(defaults: defaults).hasDismissedStarterBundlePrompt)

        let root = try makeTempDir("u8-starter")
        defer { try? FileManager.default.removeItem(at: root) }

        let extDir = root.appendingPathComponent("Extensions", isDirectory: true)
        let trustFile = root.appendingPathComponent("extensions-trust.json", isDirectory: false)
        let trustStore = EdgeExtensionTrustStore(fileURL: trustFile)
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let repoExamples = repoRoot.appendingPathComponent("extensions-examples", isDirectory: true)

        var selectedItems = Array(EdgeMarketplaceCatalog.recommendedStarterItems.prefix(2))
        let fakeCommunity = EdgeMarketplaceItem(
            id: "community-demo",
            name: "Community Demo",
            subtitle: "Non-official item must never bypass manual trust",
            bundledTemplateName: "hello-widget",
            isOfficial: false
        )
        selectedItems.append(fakeCommunity)
        let botStudio = try XCTUnwrap(EdgeMarketplaceCatalog.curatedItems.first { $0.id == "botstudio-bridge" })
        XCTAssertNil(botStudio.bundledTemplateName)
        XCTAssertFalse(EdgeMarketplaceCatalog.isRecommendedBundledStarter(botStudio))
        // Even an outdated official index cannot turn an optional connector
        // into a recommended starter or install it through a bulk action.
        let staleConnector = EdgeMarketplaceItem(
            id: "botstudio-bridge", name: "Bot Studio", subtitle: "Optional connector",
            bundledTemplateName: "botstudio-bridge", isOfficial: true, isRecommendedDefault: true
        )
        XCTAssertFalse(EdgeMarketplaceCatalog.isRecommendedBundledStarter(staleConnector))
        selectedItems.append(staleConnector)

        let installed = try EdgeMarketplaceCatalog.installAndTrustOfficialStarterItems(
            selectedItems,
            fromSearchRoots: [repoExamples],
            into: extDir,
            trustStore: trustStore
        )
        XCTAssertEqual(installed.map(\.id), ["system-controls", "clipboard-history"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: extDir.appendingPathComponent("hello-widget").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: extDir.appendingPathComponent("botstudio-bridge").path))

        for descriptor in installed {
            XCTAssertEqual(try trustStore.trustStatus(for: descriptor), .trusted)
        }

        // Tamper with installed script -> must immediately flip to pendingReTrust
        let sysCtrlDir = extDir.appendingPathComponent("system-controls", isDirectory: true)
        let pyFiles = try FileManager.default.contentsOfDirectory(at: sysCtrlDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "py" }
        let scriptURL = try XCTUnwrap(pyFiles.first)
        let originalContent = try String(contentsOf: scriptURL, encoding: .utf8)
        try (originalContent + "\n# modified\n").write(to: scriptURL, atomically: true, encoding: .utf8)

        let sysDescriptor = try XCTUnwrap(installed.first { $0.id == "system-controls" })
        if case .pendingReTrust = try trustStore.trustStatus(for: sysDescriptor) {
            // Expected tamper circuit-breaker state
        } else {
            XCTFail("Expected .pendingReTrust after script modification")
        }
    }
}
