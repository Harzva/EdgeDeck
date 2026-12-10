import Foundation
import XCTest
@testable import EdgeDeckCore

final class EdgeAccountQuotaTests: XCTestCase {
    private let fixedNow = Date(timeIntervalSince1970: 1_796_630_000)

    func testCodexParsesFiveHourAndWeeklyWindows() throws {
        let json = """
        {
          "ok": true,
          "schemaVersion": "harvis.codex-home-quota.v1",
          "homeId": "42c83a7e37b0",
          "available": true,
          "planType": "plus",
          "buckets": [
            {
              "limitId": "codex",
              "limitName": null,
              "planType": "plus",
              "primary": {
                "usedPercent": 28,
                "windowDurationMins": 300,
                "resetsAt": 1796645000
              },
              "secondary": {
                "usedPercent": 59,
                "windowDurationMins": 10080,
                "resetsAt": 1797137914
              },
              "credits": {
                "hasCredits": false,
                "unlimited": false,
                "balance": "0"
              }
            }
          ],
          "error": null
        }
        """
        let acct = makeAccount(provider: "codex", name: "187-15373d0b", path: "/tmp/codex/187")
        let snap = EdgeAccountQuotaParser.parseCodexQuota(data: Data(json.utf8), account: acct, now: fixedNow)

        XCTAssertEqual(snap.state, .loaded)
        XCTAssertEqual(snap.planLabel, "PLUS")
        XCTAssertEqual(snap.windows.count, 2)
        XCTAssertEqual(snap.windows[0].shortLabel, "5 小时")
        XCTAssertEqual(snap.windows[0].remainingPercent, 72)
        XCTAssertEqual(snap.windows[0].usedPercent, 28)
        XCTAssertNotNil(snap.windows[0].resetSummaryText)
        XCTAssertEqual(snap.windows[1].shortLabel, "周额度")
        XCTAssertEqual(snap.windows[1].remainingPercent, 41)
    }

    func testCodexSingleWindowAndRealZeroExhaustion() throws {
        let singleJSON = """
        {
          "ok": true,
          "available": true,
          "planType": "pro",
          "buckets": [
            {
              "limitId": "codex",
              "primary": {
                "usedPercent": 84,
                "windowDurationMins": 10080,
                "resetsAt": 1797141452
              },
              "secondary": null
            }
          ]
        }
        """
        let defaultAcct = makeAccount(provider: "codex", name: "默认", path: "/tmp/codex-default", isDefault: true)
        let singleSnap = EdgeAccountQuotaParser.parseCodexQuota(data: Data(singleJSON.utf8), account: defaultAcct, now: fixedNow)
        XCTAssertEqual(singleSnap.state, .loaded)
        XCTAssertEqual(singleSnap.windows.count, 1)
        XCTAssertEqual(singleSnap.windows[0].shortLabel, "周额度")
        XCTAssertEqual(singleSnap.windows[0].remainingPercent, 16)

        let zeroJSON = """
        {
          "ok": true,
          "available": true,
          "planType": "pro",
          "buckets": [
            {
              "limitId": "codex",
              "primary": {
                "usedPercent": 100,
                "windowDurationMins": 10080,
                "resetsAt": 1796889812
              },
              "secondary": null
            }
          ]
        }
        """
        let zeroAcct = makeAccount(provider: "codex", name: "wenxuan-5a6187f1", path: "/tmp/codex/wenxuan")
        let zeroSnap = EdgeAccountQuotaParser.parseCodexQuota(data: Data(zeroJSON.utf8), account: zeroAcct, now: fixedNow)
        XCTAssertEqual(zeroSnap.state, .loaded)
        XCTAssertEqual(zeroSnap.windows[0].remainingPercent, 0)
        XCTAssertEqual(EdgeAccountQuotaParser.formatRemainingPercent(zeroSnap.windows[0].remainingPercent), "0%")
    }

    func testCodexBalanceOnlyAndCLIErrors() {
        let balanceOnlyJSON = """
        {
          "ok": true,
          "available": true,
          "planType": "free",
          "buckets": [
            {
              "limitId": "codex",
              "primary": null,
              "secondary": null,
              "credits": {
                "hasCredits": true,
                "unlimited": false,
                "balance": "7597.6423315000"
              }
            }
          ]
        }
        """
        let poom = makeAccount(provider: "codex", name: "poom", path: "/tmp/codex/poom")
        let balanceSnap = EdgeAccountQuotaParser.parseCodexQuota(data: Data(balanceOnlyJSON.utf8), account: poom, now: fixedNow)
        XCTAssertEqual(balanceSnap.state, .balanceOnly)
        XCTAssertTrue(balanceSnap.balanceText?.contains("7,597.64") == true || balanceSnap.balanceText?.contains("7597.64") == true)

        let yanbing = makeAccount(provider: "codex", name: "yanbing", path: "/tmp/codex/yanbing")
        let authFail = EdgeAccountQuotaParser.classifyCodexCLIError(
            stderr: "GET https://chatgpt.com/backend-api/wham/usage failed: 401 Unauthorized",
            stdout: "",
            account: yanbing,
            now: fixedNow
        )
        XCTAssertEqual(authFail.state, .needsLogin)

        let genericFail = EdgeAccountQuotaParser.classifyCodexCLIError(
            stderr: "connection refused",
            stdout: "",
            account: yanbing,
            now: fixedNow
        )
        XCTAssertEqual(genericFail.state, .failed)
    }

    func testGoogleAGYUsageMultiGroupOrderZeroAndDisabled() {
        let json = """
        {
          "status": "SUCCESS",
          "num_turns": 0,
          "command": {
            "name": "usage",
            "data": {
              "groups": [
                {
                  "name": "Gemini Models",
                  "buckets": [
                    {
                      "id": "gemini-weekly",
                      "name": "Weekly Limit Remaining",
                      "window": "weekly",
                      "remaining_fraction": 0.712087,
                      "reset_time": "2026-12-12T22:06:11Z"
                    },
                    {
                      "id": "gemini-5h",
                      "name": "Five Hour Limit Remaining",
                      "window": "5h",
                      "remaining_fraction": 0.924362,
                      "reset_time": "2026-12-07T14:06:11Z"
                    }
                  ]
                },
                {
                  "name": "Claude and GPT models",
                  "buckets": [
                    {
                      "id": "3p-weekly",
                      "name": "Weekly Limit Remaining",
                      "window": "weekly",
                      "remaining_fraction": 0.0,
                      "reset_time": "2026-12-13T21:03:22Z"
                    },
                    {
                      "id": "3p-5h",
                      "name": "Five Hour Limit Remaining",
                      "window": "5h",
                      "disabled": true,
                      "reset_time": "2026-12-07T15:02:08Z"
                    }
                  ]
                }
              ]
            }
          }
        }
        """
        let googleDefault = makeAccount(provider: "google", name: "默认", path: "/tmp/google-default", isDefault: true)
        let snap = EdgeAccountQuotaParser.parseGoogleAGYUsage(data: Data(json.utf8), account: googleDefault, now: fixedNow)

        XCTAssertEqual(snap.state, .loaded)
        XCTAssertEqual(snap.windows.count, 4)
        // Within each group, 5h sorts before weekly
        XCTAssertEqual(snap.windows[0].id, "gemini-5h")
        XCTAssertEqual(snap.windows[0].shortLabel, "Gemini 5h")
        XCTAssertEqual(snap.windows[0].fullTitle, "Gemini 模型 · 5 小时")
        XCTAssertEqual(EdgeAccountQuotaParser.formatRemainingPercent(snap.windows[0].remainingPercent), "92%")

        XCTAssertEqual(snap.windows[1].id, "gemini-weekly")
        XCTAssertEqual(snap.windows[1].shortLabel, "Gemini 周")
        XCTAssertEqual(EdgeAccountQuotaParser.formatRemainingPercent(snap.windows[1].remainingPercent), "71%")

        XCTAssertEqual(snap.windows[2].id, "3p-5h")
        XCTAssertTrue(snap.windows[2].isDisabled)
        XCTAssertNil(snap.windows[2].remainingPercent)
        XCTAssertEqual(EdgeAccountQuotaParser.formatRemainingPercent(snap.windows[2].remainingPercent), "—")

        XCTAssertEqual(snap.windows[3].id, "3p-weekly")
        XCTAssertEqual(snap.windows[3].remainingPercent, 0)
        XCTAssertEqual(EdgeAccountQuotaParser.formatRemainingPercent(snap.windows[3].remainingPercent), "0%")
    }

    func testAgentQuotasStrictAttributionAndDefaultNameIsolation() async {
        let snapshotJSON = """
        {
          "ok": true,
          "fetchedAt": "2026-12-07T13:23:27+08:00",
          "updatedAtDisplay": "13:23:27",
          "fromCache": false,
          "native": {
            "kimi": {
              "status": "ok",
              "plan": "Allegretto",
              "readAt": "2026-12-07T13:23:27+08:00",
              "windows": [
                {
                  "id": "kimi:5h",
                  "name": "5 小时",
                  "remainingPercent": 88.0,
                  "usedPercent": 12.0,
                  "resetInText": "4小时后重置",
                  "resetAtLocal": "12-07 17:27"
                },
                {
                  "id": "kimi:7d",
                  "name": "7 天",
                  "remainingPercent": 64.0,
                  "usedPercent": 36.0,
                  "resetInText": "4天后重置",
                  "resetAtLocal": "12-12 10:27"
                }
              ]
            }
          }
        }
        """

        let kimiDefault = makeAccount(provider: "kimi", name: "默认", path: "/tmp/shared-home", isDefault: true)
        let kimiIsolated = makeAccount(provider: "kimi", name: "alt", path: "/tmp/kimi-alt", isDefault: false)
        let opencodeDefault = makeAccount(provider: "opencode", name: "默认", path: "/tmp/shared-home", isDefault: true)
        let codexDefault = makeAccount(provider: "codex", name: "默认", path: "/tmp/shared-home", isDefault: true)

        XCTAssertNotEqual(kimiDefault.id, opencodeDefault.id)
        XCTAssertNotEqual(kimiDefault.id, codexDefault.id)

        let kimiSnap = EdgeAccountQuotaParser.parseAgentQuotasSnapshot(
            data: Data(snapshotJSON.utf8),
            account: kimiDefault,
            isCached: true,
            now: fixedNow
        )
        XCTAssertEqual(kimiSnap.state, .loaded)
        XCTAssertTrue(kimiSnap.isCached)
        XCTAssertEqual(kimiSnap.planLabel, "Allegretto")
        XCTAssertEqual(kimiSnap.windows.map(\.shortLabel), ["5 小时", "周额度"])

        let kimiAltSnap = EdgeAccountQuotaParser.parseAgentQuotasSnapshot(
            data: Data(snapshotJSON.utf8),
            account: kimiIsolated,
            isCached: false,
            now: fixedNow
        )
        XCTAssertEqual(kimiAltSnap.state, .unlinked)
        XCTAssertFalse((kimiAltSnap.statusMessage ?? "").isEmpty)

        let opencodeSnap = EdgeAccountQuotaParser.parseAgentQuotasSnapshot(
            data: Data(snapshotJSON.utf8),
            account: opencodeDefault,
            isCached: false,
            now: fixedNow
        )
        XCTAssertEqual(opencodeSnap.state, .unlinked)
        XCTAssertFalse((opencodeSnap.statusMessage ?? "").isEmpty)

        let claudeDefault = makeAccount(provider: "claude", name: "默认", path: "/tmp/shared-home", isDefault: true)
        let store = await MainActor.run { EdgeAccountQuotaStore() }
        let claudeProvider = EdgeMultiHomeProviderGroup(
            providerKey: "claude",
            displayName: "Claude",
            cliBinaryName: "claude",
            cliLabel: "CLI",
            cliExecutablePath: nil,
            appTargets: [],
            accounts: [claudeDefault]
        )
        let claudeSnap = await store.loadIfNeeded(for: claudeDefault, provider: claudeProvider)
        XCTAssertEqual(claudeSnap.state, .unavailable)
    }

    @MainActor
    func testStoreCoalescesConcurrentRequestsAndPreservesCachedFallbackOnFailure() async {
        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            var count = 0
            func next() -> Int {
                lock.lock()
                defer { lock.unlock() }
                count += 1
                return count
            }
        }

        let acct = makeAccount(provider: "codex", name: "默认", path: "/tmp/codex-default", isDefault: true)
        let provider = EdgeMultiHomeProviderGroup(
            providerKey: "codex",
            displayName: "Codex",
            cliBinaryName: "codex",
            cliLabel: "CLI",
            cliExecutablePath: "/usr/bin/codex",
            appTargets: [],
            accounts: [acct]
        )

        let counter = Counter()
        let store = EdgeAccountQuotaStore(
            freshTTL: 60,
            codexFetcher: { account, _ in
                let callNumber = counter.next()
                try? await Task.sleep(for: .milliseconds(40))
                if callNumber == 1 {
                    return EdgeAccountQuotaSnapshot(
                        accountID: account.id,
                        providerKey: account.providerKey,
                        state: .loaded,
                        windows: [
                            EdgeAccountQuotaWindow(
                                id: "codex:5h",
                                shortLabel: "5 小时",
                                fullTitle: "Codex 5 小时",
                                remainingPercent: 72,
                                usedPercent: 28
                            ),
                        ],
                        updatedAt: Date(timeIntervalSince1970: 1_796_630_000)
                    )
                }
                return EdgeAccountQuotaSnapshot(
                    accountID: account.id,
                    providerKey: account.providerKey,
                    state: .failed,
                    statusMessage: "network error",
                    updatedAt: Date()
                )
            }
        )

        // Launch two concurrent non-forced loads -> must coalesce into 1 fetch
        async let first = store.loadIfNeeded(for: acct, provider: provider)
        async let second = store.loadIfNeeded(for: acct, provider: provider)
        let (r1, r2) = await (first, second)
        XCTAssertEqual(counter.count, 1)
        XCTAssertEqual(r1.state, .loaded)
        XCTAssertEqual(r2.windows.first?.remainingPercent, 72)
        XCTAssertFalse(r1.isCached)

        // Within TTL, another non-forced load reuses cache without invoking fetcher
        let r3 = await store.loadIfNeeded(for: acct, provider: provider)
        XCTAssertEqual(counter.count, 1)
        XCTAssertEqual(r3.windows.first?.remainingPercent, 72)

        // Forced refresh fails -> preserves cached snapshot marked isCached = true
        let r4 = await store.loadIfNeeded(for: acct, provider: provider, force: true)
        XCTAssertEqual(counter.count, 2)
        XCTAssertEqual(r4.state, .loaded)
        XCTAssertTrue(r4.isCached)
        XCTAssertEqual(r4.windows.first?.remainingPercent, 72)
        XCTAssertEqual(r4.updatedAt, Date(timeIntervalSince1970: 1_796_630_000))
    }

    func testHarvisGoogleHomesBridgeLinksMatchingAccountAndRejectsSymlinks() throws {
        let fm = FileManager.default
        let rawTemp = fm.temporaryDirectory.appendingPathComponent("ed-harvis-bridge-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: rawTemp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: rawTemp) }
        let tempHome = rawTemp.standardizedFileURL.resolvingSymlinksInPath()

        let agyAlt = tempHome.appendingPathComponent(".agy-accounts/altuser", isDirectory: true)
        let harvisCLI = tempHome.appendingPathComponent("HarvisProfiles/alt-cli/home", isDirectory: true)
        let agGoogleHome = tempHome.appendingPathComponent("Library/Application Support/Antigravity Google/home", isDirectory: true)
        let agGoogleUserData = tempHome.appendingPathComponent("Library/Application Support/Antigravity Google/user-data", isDirectory: true)
        let geminiHomesDir = tempHome.appendingPathComponent("Library/Application Support/HarvisBar/GeminiHomes", isDirectory: true)
        let gcloudConfigDir = tempHome.appendingPathComponent(".config/gcloud/configurations", isDirectory: true)
        let fakeBinDir = tempHome.appendingPathComponent(".local/bin", isDirectory: true)
        for dir in [agyAlt, harvisCLI, agGoogleHome, agGoogleUserData, geminiHomesDir, gcloudConfigDir, fakeBinDir] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        let fakeAgy = fakeBinDir.appendingPathComponent("agy")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: fakeAgy)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeAgy.path)

        let gcloudConf = """
        [core]
        account = altuser@example.com
        """
        try Data(gcloudConf.utf8).write(to: gcloudConfigDir.appendingPathComponent("config_default"))

        let homesJSON = """
        [
          {
            "id": "id-alt",
            "name": "altuser · 第二账号",
            "cliHome": "\(harvisCLI.path)",
            "desktopHome": "\(harvisCLI.path)"
          },
          {
            "id": "id-other",
            "name": "3",
            "cliHome": "\(harvisCLI.path)",
            "desktopHome": "\(harvisCLI.path)"
          }
        ]
        """
        let homesFile = geminiHomesDir.appendingPathComponent("homes.json")
        try Data(homesJSON.utf8).write(to: homesFile)

        let providers = EdgeMultiHomeAgentService.discoverProviders(
            homeDirectoryURL: tempHome,
            applicationDirectories: []
        )
        let google = try XCTUnwrap(providers.first(where: { $0.providerKey == "google" }))
        let defaultEntry = try XCTUnwrap(google.accounts.first(where: { $0.isDefault }))
        let altEntry = try XCTUnwrap(google.accounts.first(where: { $0.name == "altuser" }))

        XCTAssertFalse(defaultEntry.isHarvisLinked)
        XCTAssertNil(defaultEntry.cliHomePath)
        XCTAssertTrue(altEntry.isHarvisLinked)
        XCTAssertEqual(altEntry.effectiveCLIHomePath, harvisCLI.path)
        XCTAssertEqual(altEntry.effectiveGeminiDesktopHomePath, harvisCLI.path)
        XCTAssertEqual(altEntry.effectiveAntigravityHomePath, agGoogleHome.path)
        XCTAssertEqual(altEntry.effectiveAntigravityUserDataPath, agGoogleUserData.path)
        XCTAssertFalse(google.accounts.contains(where: { $0.name == "3" }))

        let agTarget = EdgeMultiHomeAppTarget(id: "antigravity", label: "Antigravity", bundlePath: "/Applications/Safari.app")
        let agArgs = try EdgeMultiHomeAgentService.buildAppLaunchArguments(account: altEntry, appTarget: agTarget, realHomeURL: tempHome)
        XCTAssertTrue(agArgs.contains("HOME=\(agGoogleHome.path)"))
        XCTAssertTrue(agArgs.contains("--user-data-dir=\(agGoogleUserData.path)"))

        let gmTarget = EdgeMultiHomeAppTarget(id: "gemini", label: "Gemini", bundlePath: "/Applications/Safari.app")
        let gmArgs = try EdgeMultiHomeAgentService.buildAppLaunchArguments(account: altEntry, appTarget: gmTarget, realHomeURL: tempHome)
        XCTAssertTrue(gmArgs.contains("HOME=\(harvisCLI.path)"))
        XCTAssertTrue(gmArgs.contains("CFFIXED_USER_HOME=\(harvisCLI.path)"))

        let cliScriptURL = try EdgeMultiHomeAgentService.writeCLILauncherScript(
            account: altEntry,
            cliExecutablePath: fakeAgy.path,
            realHomeURL: tempHome,
            cacheDirectory: tempHome.appendingPathComponent(".cache/ed-launch", isDirectory: true)
        )
        let scriptBody = try String(contentsOf: cliScriptURL, encoding: .utf8)
        XCTAssertTrue(scriptBody.contains("export HOME='\(harvisCLI.path)'"))
        XCTAssertTrue(scriptBody.contains("export CFFIXED_USER_HOME='\(harvisCLI.path)'"))

        // Symlinked homes.json must be rejected safely
        try fm.removeItem(at: homesFile)
        let targetJSON = tempHome.appendingPathComponent("real-homes.json")
        try Data(homesJSON.utf8).write(to: targetJSON)
        try fm.createSymbolicLink(at: homesFile, withDestinationURL: targetJSON)
        let profilesWithSymlink = EdgeMultiHomeAgentService.discoverHarvisGoogleProfiles(homeURL: tempHome)
        // Bootstrap profile via gcloud + Antigravity Google can still synthesize, but harvisCLI from symlinked homes.json must NOT be loaded
        XCTAssertFalse(profilesWithSymlink.contains(where: { $0.cliHomePath == harvisCLI.path }))
    }

    func testHarvisGoogleAccountsRegistryDiscoversManagedAccountWithoutAgyAccountsDir() throws {
        let fm = FileManager.default
        let rawTemp = fm.temporaryDirectory.appendingPathComponent("ed-harvis-acct-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: rawTemp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: rawTemp) }
        let tempHome = rawTemp.standardizedFileURL.resolvingSymlinksInPath()

        let managedCLI = tempHome.appendingPathComponent("ManagedGoogle/cli", isDirectory: true)
        let managedAG = tempHome.appendingPathComponent("ManagedGoogle/ag-home", isDirectory: true)
        let managedUserData = tempHome.appendingPathComponent("ManagedGoogle/ag-userdata", isDirectory: true)
        let accountsDir = tempHome.appendingPathComponent("Library/Application Support/HarvisBar/GoogleAccounts", isDirectory: true)
        for dir in [managedCLI, managedAG, managedUserData, accountsDir] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        let accountsJSON = """
        [
          {
            "name": "studio-acct",
            "email": "studio@example.com",
            "antigravityHome": "\(managedAG.path)",
            "antigravityUserData": "\(managedUserData.path)",
            "geminiDesktopHome": "\(managedCLI.path)",
            "agyCLIHome": "\(managedCLI.path)"
          }
        ]
        """
        try Data(accountsJSON.utf8).write(to: accountsDir.appendingPathComponent("accounts.json"))

        let providers = EdgeMultiHomeAgentService.discoverProviders(
            homeDirectoryURL: tempHome,
            applicationDirectories: []
        )
        let google = try XCTUnwrap(providers.first(where: { $0.providerKey == "google" }))
        let studio = try XCTUnwrap(google.accounts.first(where: { $0.name == "studio-acct" }))
        XCTAssertTrue(studio.isHarvisLinked)
        XCTAssertEqual(studio.effectiveCLIHomePath, managedCLI.path)
        XCTAssertEqual(studio.effectiveAntigravityUserDataPath, managedUserData.path)
    }

    func testRelativeUpdatedAtFormatting() {
        let base = Date(timeIntervalSince1970: 1_796_630_000)
        XCTAssertEqual(
            EdgeAccountQuotaParser.formatRelativeUpdatedAt(base.addingTimeInterval(-12), now: base),
            "刚刚"
        )
        XCTAssertEqual(
            EdgeAccountQuotaParser.formatRelativeUpdatedAt(base.addingTimeInterval(-185), now: base),
            "3m 前"
        )
        XCTAssertEqual(
            EdgeAccountQuotaParser.formatRelativeUpdatedAt(base.addingTimeInterval(-7200), now: base),
            "2h 前"
        )
        let older = base.addingTimeInterval(-90_000)
        XCTAssertEqual(
            EdgeAccountQuotaParser.formatRelativeUpdatedAt(older, now: base),
            EdgeAccountQuotaParser.formatUpdatedAt(older)
        )
    }

    func testIsolatedGoogleHomeWithoutTokenOrKeychainNeverSpawnsAGY() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory
            .appendingPathComponent("ed-google-iso-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        // Create an empty .gemini/antigravity-cli directory WITHOUT antigravity-oauth-token or login.keychain-db
        let emptyCliDir = tempRoot.appendingPathComponent(".gemini/antigravity-cli", isDirectory: true)
        try fm.createDirectory(at: emptyCliDir, withIntermediateDirectories: true)

        let canaryFile = tempRoot.appendingPathComponent("agy-was-spawned.flag")
        let fakeAgy = tempRoot.appendingPathComponent("fake-agy")
        try Data("#!/bin/sh\ntouch '\(canaryFile.path)'\nexit 0\n".utf8).write(to: fakeAgy)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeAgy.path)

        let isolatedAccount = makeAccount(
            provider: "google",
            name: "uninit-alt",
            path: tempRoot.path,
            isDefault: false
        )

        let snap = await EdgeAccountQuotaFetcher.fetchGoogleQuota(
            account: isolatedAccount,
            agyExecutablePath: fakeAgy.path,
            timeoutSeconds: 3
        )
        XCTAssertEqual(snap.state, .needsLogin)
        XCTAssertFalse(
            fm.fileExists(atPath: canaryFile.path),
            "Isolated Google home without token or isolated keychain must never spawn agy"
        )
    }

    @MainActor
    func testStoreExpandedAccountIDsKeyedIndependentlyByAccountID() {
        let codexDefault = makeAccount(provider: "codex", name: "默认", path: "/tmp/shared-home", isDefault: true)
        let googleDefault = makeAccount(provider: "google", name: "默认", path: "/tmp/shared-home", isDefault: true)
        let store = EdgeAccountQuotaStore()
        XCTAssertTrue(store.expandedAccountIDs.isEmpty)

        store.expandedAccountIDs.insert(codexDefault.id)
        XCTAssertTrue(store.expandedAccountIDs.contains(codexDefault.id))
        XCTAssertFalse(store.expandedAccountIDs.contains(googleDefault.id))
    }

    func testCodexWhamUsageParsesPrimarySecondaryAdditionalAndCredits() throws {
        let json = """
        {
          "plan_type": "plus",
          "rate_limit": {
            "allowed": true,
            "limit_reached": false,
            "primary_window": {
              "used_percent": 25,
              "limit_window_seconds": 18000,
              "reset_after_seconds": 12000,
              "reset_at": 1796645000
            },
            "secondary_window": {
              "used_percent": 60,
              "limit_window_seconds": 604800,
              "reset_after_seconds": 400000,
              "reset_at": 1797137914
            }
          },
          "additional_rate_limits": [
            {
              "limit_name": "Codex Spark",
              "metered_feature": "codex_spark",
              "rate_limit": {
                "primary_window": {
                  "used_percent": 10,
                  "limit_window_seconds": 18000,
                  "reset_after_seconds": 9000
                }
              }
            }
          ],
          "credits": {
            "has_credits": true,
            "unlimited": false,
            "balance": 128.5
          }
        }
        """
        let acct = makeAccount(provider: "codex", name: "plus-user", path: "/tmp/codex-plus")
        let snap = try XCTUnwrap(
            EdgeAccountQuotaParser.parseCodexWhamUsage(data: Data(json.utf8), account: acct, now: fixedNow)
        )
        XCTAssertEqual(snap.state, .loaded)
        XCTAssertEqual(snap.planLabel, "PLUS")
        XCTAssertEqual(snap.sourceLabel, "Codex HTTP")
        XCTAssertEqual(snap.windows.count, 3)
        XCTAssertEqual(snap.windows[0].shortLabel, "Codex · 5 小时")
        XCTAssertEqual(snap.windows[0].remainingPercent, 75)
        XCTAssertEqual(snap.windows[1].shortLabel, "Codex · 周额度")
        XCTAssertEqual(snap.windows[1].remainingPercent, 40)
        XCTAssertEqual(snap.windows[2].shortLabel, "Codex Spark · 5 小时")
        XCTAssertEqual(snap.windows[2].remainingPercent, 90)
        XCTAssertEqual(snap.balanceText, "128.5 Credits")
        XCTAssertEqual(snap.footnoteText, "附加积分余额：128.5 Credits")

        XCTAssertNil(
            EdgeAccountQuotaParser.parseCodexWhamUsage(data: Data("{}".utf8), account: acct, now: fixedNow)
        )
        XCTAssertNil(
            EdgeAccountQuotaParser.parseCodexWhamUsage(data: Data("not-json".utf8), account: acct, now: fixedNow)
        )
    }

    func testCodexDirectHTTPFastPathAndAuthFallbackToHarvis() async throws {
        let fm = FileManager.default
        let rawTemp = fm.temporaryDirectory.appendingPathComponent("ed-codex-http-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: rawTemp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: rawTemp) }
        let tempRoot = rawTemp.standardizedFileURL.resolvingSymlinksInPath()

        let codexHome = tempRoot.appendingPathComponent("acct-1", isDirectory: true)
        try fm.createDirectory(at: codexHome, withIntermediateDirectories: true)
        let authJSON = """
        {
          "auth_mode": "chatgpt",
          "tokens": {
            "access_token": "tok-test-12345",
            "account_id": "acct-id-999"
          }
        }
        """
        let authURL = codexHome.appendingPathComponent("auth.json")
        try Data(authJSON.utf8).write(to: authURL)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: authURL.path)

        let canaryFile = tempRoot.appendingPathComponent("harvis-spawned.flag")
        let fakeHarvis = tempRoot.appendingPathComponent("fake-harvis")
        let harvisScript = """
        #!/bin/sh
        touch '\(canaryFile.path)'
        cat <<'EOF'
        {"ok":true,"available":true,"planType":"pro","buckets":[{"limitId":"codex","primary":{"usedPercent":40,"windowDurationMins":10080,"resetsAt":1797141452}}]}
        EOF
        """
        try Data(harvisScript.utf8).write(to: fakeHarvis)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeHarvis.path)

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockWhamURLProtocol.self]
        let mockSession = URLSession(configuration: config)
        let endpoint = URL(string: "https://mock.chatgpt.test/backend-api/wham/usage")!
        let account = makeAccount(provider: "codex", name: "acct-1", path: codexHome.path, isDefault: false)

        // Case A: HTTP 200 succeeds directly and never spawns harvis
        MockWhamURLProtocol.box.set { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer tok-test-12345")
            XCTAssertEqual(request.value(forHTTPHeaderField: "ChatGPT-Account-Id"), "acct-id-999")
            let resp = HTTPURLResponse(url: endpoint, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let body = Data("""
            {
              "plan_type": "pro",
              "rate_limit": {
                "primary_window": {
                  "used_percent": 15,
                  "limit_window_seconds": 604800,
                  "reset_at": 1797141452
                }
              }
            }
            """.utf8)
            return (resp, body)
        }
        defer { MockWhamURLProtocol.box.set(nil) }

        let directSnap = await EdgeAccountQuotaFetcher.fetchCodexQuota(
            account: account,
            harvisPath: fakeHarvis.path,
            timeoutSeconds: 5,
            useDirectHTTP: true,
            httpSession: mockSession,
            whamEndpointURL: endpoint
        )
        XCTAssertEqual(directSnap.state, .loaded)
        XCTAssertEqual(directSnap.sourceLabel, "Codex HTTP")
        XCTAssertEqual(directSnap.windows.first?.remainingPercent, 85)
        XCTAssertFalse(fm.fileExists(atPath: canaryFile.path))

        // Case B: HTTP 401 falls back to harvis
        MockWhamURLProtocol.box.set { _ in
            let resp = HTTPURLResponse(url: endpoint, statusCode: 401, httpVersion: nil, headerFields: nil)!
            return (resp, Data())
        }
        let fallbackSnap = await EdgeAccountQuotaFetcher.fetchCodexQuota(
            account: account,
            harvisPath: fakeHarvis.path,
            timeoutSeconds: 5,
            useDirectHTTP: true,
            httpSession: mockSession,
            whamEndpointURL: endpoint
        )
        XCTAssertTrue(fm.fileExists(atPath: canaryFile.path))
        XCTAssertEqual(fallbackSnap.state, .loaded)
        XCTAssertEqual(fallbackSnap.sourceLabel, "Harvis Codex")
        XCTAssertEqual(fallbackSnap.windows.first?.remainingPercent, 60)

        // Case C: HTTP 401 with no harvis binary returns .needsLogin
        let noHarvisSnap = await EdgeAccountQuotaFetcher.fetchCodexQuota(
            account: account,
            harvisPath: tempRoot.appendingPathComponent("missing-harvis").path,
            timeoutSeconds: 5,
            useDirectHTTP: true,
            httpSession: mockSession,
            whamEndpointURL: endpoint
        )
        XCTAssertEqual(noHarvisSnap.state, .needsLogin)
        XCTAssertEqual(noHarvisSnap.sourceLabel, "Codex HTTP")
    }

    func testGoogleFetchPrefersUsageSubcommandAndFallsBackToLegacyPrint() async throws {
        let fm = FileManager.default
        let rawTemp = fm.temporaryDirectory.appendingPathComponent("ed-google-usage-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: rawTemp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: rawTemp) }
        let tempRoot = rawTemp.standardizedFileURL.resolvingSymlinksInPath()

        let sampleUsageJSON = """
        {"status":"SUCCESS","num_turns":0,"command":{"name":"usage","data":{"groups":[{"name":"Gemini Models","buckets":[{"id":"gemini-5h","name":"Five Hour Limit Remaining","window":"5h","remaining_fraction":0.88,"reset_time":"2026-12-08T18:00:00Z"}]}]}}}
        """

        // Script 1: succeeds on `usage --json` and fails if `-p` is passed
        let fastAgy = tempRoot.appendingPathComponent("fast-agy")
        let fastScript = """
        #!/bin/sh
        if [ "$1" = "usage" ] && [ "$2" = "--json" ]; then
          printf '%s\n' '\(sampleUsageJSON)'
          exit 0
        fi
        exit 2
        """
        try Data(fastScript.utf8).write(to: fastAgy)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fastAgy.path)

        let googleDefault = makeAccount(provider: "google", name: "默认", path: tempRoot.path, isDefault: true)
        let fastSnap = await EdgeAccountQuotaFetcher.fetchGoogleQuota(
            account: googleDefault,
            agyExecutablePath: fastAgy.path,
            timeoutSeconds: 5
        )
        XCTAssertEqual(fastSnap.state, .loaded)
        XCTAssertEqual(fastSnap.windows.first?.remainingPercent, 88)

        // Script 2: rejects `usage --json` (legacy CLI) and succeeds on `-p /usage`
        let legacyAgy = tempRoot.appendingPathComponent("legacy-agy")
        let legacyScript = """
        #!/bin/sh
        if [ "$1" = "usage" ]; then
          echo "unknown command" >&2
          exit 1
        fi
        if [ "$1" = "-p" ] && [ "$2" = "/usage" ]; then
          printf '%s\n' '\(sampleUsageJSON)'
          exit 0
        fi
        exit 2
        """
        try Data(legacyScript.utf8).write(to: legacyAgy)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: legacyAgy.path)

        let legacySnap = await EdgeAccountQuotaFetcher.fetchGoogleQuota(
            account: googleDefault,
            agyExecutablePath: legacyAgy.path,
            timeoutSeconds: 5
        )
        XCTAssertEqual(legacySnap.state, .loaded)
        XCTAssertEqual(legacySnap.windows.first?.remainingPercent, 88)
    }

    @MainActor
    func testDiskCachePersistsHydratesAndRespectsGoogleTenMinuteTTL() async throws {
        let fm = FileManager.default
        let rawTemp = fm.temporaryDirectory.appendingPathComponent("ed-disk-cache-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: rawTemp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: rawTemp) }
        let cacheFile = rawTemp.standardizedFileURL.resolvingSymlinksInPath()
            .appendingPathComponent("account-quotas-v1.json")

        let googleAcct = makeAccount(provider: "google", name: "默认", path: "/tmp/dc-google", isDefault: true)
        let codexAcct = makeAccount(provider: "codex", name: "默认", path: "/tmp/dc-codex", isDefault: true)
        let failedAcct = makeAccount(provider: "codex", name: "bad", path: "/tmp/dc-bad", isDefault: false)

        let googleProvider = EdgeMultiHomeProviderGroup(
            providerKey: "google",
            displayName: "Google Antigravity",
            cliBinaryName: "agy",
            cliLabel: "AGY CLI",
            cliExecutablePath: "/usr/bin/agy",
            appTargets: [],
            accounts: [googleAcct]
        )
        let codexProvider = EdgeMultiHomeProviderGroup(
            providerKey: "codex",
            displayName: "Codex",
            cliBinaryName: "codex",
            cliLabel: "CLI",
            cliExecutablePath: "/usr/bin/codex",
            appTargets: [],
            accounts: [codexAcct]
        )

        let now = Date()
        let threeMinutesAgo = now.addingTimeInterval(-180)
        let twoMinutesAgo = now.addingTimeInterval(-120)

        let googleSnap = EdgeAccountQuotaSnapshot(
            accountID: googleAcct.id,
            providerKey: "google",
            state: .loaded,
            windows: [EdgeAccountQuotaWindow(id: "g-5h", shortLabel: "5 小时", fullTitle: "Gemini 5h", remainingPercent: 71)],
            updatedAt: threeMinutesAgo,
            isCached: true,
            sourceLabel: "AGY CLI"
        )
        let codexSnap = EdgeAccountQuotaSnapshot(
            accountID: codexAcct.id,
            providerKey: "codex",
            state: .loaded,
            windows: [EdgeAccountQuotaWindow(id: "c-5h", shortLabel: "5 小时", fullTitle: "Codex 5h", remainingPercent: 93)],
            updatedAt: twoMinutesAgo,
            sourceLabel: "Codex HTTP"
        )
        let failedSnap = EdgeAccountQuotaSnapshot(
            accountID: failedAcct.id,
            providerKey: "codex",
            state: .failed,
            statusMessage: "temporary failure",
            updatedAt: now
        )

        EdgeAccountQuotaDiskCache.save(
            [
                googleAcct.id: googleSnap,
                codexAcct.id: codexSnap,
                failedAcct.id: failedSnap,
            ],
            to: cacheFile,
            now: now
        )

        let loadedMap = EdgeAccountQuotaDiskCache.load(from: cacheFile, now: now)
        XCTAssertNotNil(loadedMap[googleAcct.id])
        XCTAssertNotNil(loadedMap[codexAcct.id])
        XCTAssertNil(loadedMap[failedAcct.id], "Transient .failed snapshots must not be persisted")
        XCTAssertEqual(loadedMap[googleAcct.id]?.isCached, false)

        final class FetchRecorder: @unchecked Sendable {
            private let lock = NSLock()
            var googleCalls = 0
            var codexCalls = 0
            func incGoogle() { lock.lock(); googleCalls += 1; lock.unlock() }
            func incCodex() { lock.lock(); codexCalls += 1; lock.unlock() }
        }

        let recorder = FetchRecorder()
        let store = EdgeAccountQuotaStore(
            freshTTL: 60,
            googleFreshTTL: 600,
            codexFetcher: { account, _ in
                recorder.incCodex()
                return EdgeAccountQuotaSnapshot(
                    accountID: account.id,
                    providerKey: "codex",
                    state: .loaded,
                    windows: [EdgeAccountQuotaWindow(id: "c-5h", shortLabel: "5 小时", fullTitle: "Codex 5h", remainingPercent: 90)],
                    updatedAt: Date()
                )
            },
            googleFetcher: { account, _ in
                recorder.incGoogle()
                return EdgeAccountQuotaSnapshot(
                    accountID: account.id,
                    providerKey: "google",
                    state: .loaded,
                    windows: [EdgeAccountQuotaWindow(id: "g-5h", shortLabel: "5 小时", fullTitle: "Gemini 5h", remainingPercent: 70)],
                    updatedAt: Date()
                )
            },
            cacheURL: cacheFile
        )

        // Hydrated synchronously on init
        XCTAssertEqual(store.snapshot(for: googleAcct.id)?.windows.first?.remainingPercent, 71)
        XCTAssertEqual(store.snapshot(for: googleAcct.id)?.isCached, false)
        XCTAssertEqual(store.snapshot(for: codexAcct.id)?.windows.first?.remainingPercent, 93)

        // Google is 3m old (< 10m TTL) -> no fetch; Codex is 2m old (> 60s TTL) -> fetches
        _ = await store.loadIfNeeded(for: googleAcct, provider: googleProvider)
        _ = await store.loadIfNeeded(for: codexAcct, provider: codexProvider)
        XCTAssertEqual(recorder.googleCalls, 0)
        XCTAssertEqual(recorder.codexCalls, 1)

        // Stale Google (> 10m) triggers refresh
        let elevenMinutesAgo = now.addingTimeInterval(-660)
        let staleGoogleSnap = EdgeAccountQuotaSnapshot(
            accountID: googleAcct.id,
            providerKey: "google",
            state: .loaded,
            windows: [EdgeAccountQuotaWindow(id: "g-5h", shortLabel: "5 小时", fullTitle: "Gemini 5h", remainingPercent: 55)],
            updatedAt: elevenMinutesAgo
        )
        EdgeAccountQuotaDiskCache.save([googleAcct.id: staleGoogleSnap], to: cacheFile, now: now)

        let staleStore = EdgeAccountQuotaStore(
            freshTTL: 60,
            googleFreshTTL: 600,
            googleFetcher: { account, _ in
                recorder.incGoogle()
                return EdgeAccountQuotaSnapshot(
                    accountID: account.id,
                    providerKey: "google",
                    state: .loaded,
                    windows: [EdgeAccountQuotaWindow(id: "g-5h", shortLabel: "5 小时", fullTitle: "Gemini 5h", remainingPercent: 52)],
                    updatedAt: Date()
                )
            },
            cacheURL: cacheFile
        )
        let refreshedGoogle = await staleStore.loadIfNeeded(for: googleAcct, provider: googleProvider)
        XCTAssertEqual(recorder.googleCalls, 1)
        XCTAssertEqual(refreshedGoogle.windows.first?.remainingPercent, 52)
    }

    @MainActor
    func testPerProviderBucketedConcurrencyDoesNotBlockCodexBehindGoogle() async {
        final class TimingLog: @unchecked Sendable {
            private let lock = NSLock()
            var codexFinishTimes: [Date] = []
            var googleFinishTimes: [Date] = []
            func recordCodex(_ date: Date) { lock.lock(); codexFinishTimes.append(date); lock.unlock() }
            func recordGoogle(_ date: Date) { lock.lock(); googleFinishTimes.append(date); lock.unlock() }
        }

        let log = TimingLog()
        let googleAccounts = (1...2).map { i in
            makeAccount(provider: "google", name: "g-\(i)", path: "/tmp/lane-g-\(i)")
        }
        let codexAccounts = (1...4).map { i in
            makeAccount(provider: "codex", name: "c-\(i)", path: "/tmp/lane-c-\(i)")
        }

        let googleProvider = EdgeMultiHomeProviderGroup(
            providerKey: "google",
            displayName: "Google Antigravity",
            cliBinaryName: "agy",
            cliLabel: "AGY CLI",
            cliExecutablePath: "/usr/bin/agy",
            appTargets: [],
            accounts: googleAccounts
        )
        let codexProvider = EdgeMultiHomeProviderGroup(
            providerKey: "codex",
            displayName: "Codex",
            cliBinaryName: "codex",
            cliLabel: "CLI",
            cliExecutablePath: "/usr/bin/codex",
            appTargets: [],
            accounts: codexAccounts
        )

        let store = EdgeAccountQuotaStore(
            codexFetcher: { account, _ in
                try? await Task.sleep(for: .milliseconds(25))
                log.recordCodex(Date())
                return EdgeAccountQuotaSnapshot(
                    accountID: account.id,
                    providerKey: "codex",
                    state: .loaded,
                    windows: [EdgeAccountQuotaWindow(id: "c", shortLabel: "5h", fullTitle: "5h", remainingPercent: 80)],
                    updatedAt: Date()
                )
            },
            googleFetcher: { account, _ in
                try? await Task.sleep(for: .milliseconds(250))
                log.recordGoogle(Date())
                return EdgeAccountQuotaSnapshot(
                    accountID: account.id,
                    providerKey: "google",
                    state: .loaded,
                    windows: [EdgeAccountQuotaWindow(id: "g", shortLabel: "5h", fullTitle: "5h", remainingPercent: 80)],
                    updatedAt: Date()
                )
            },
            initialExpandedAccountIDs: Set((googleAccounts + codexAccounts).map(\.id))
        )

        // Put Google first to verify Codex is NOT queued behind the 2 slow Google slots.
        let pairs = googleAccounts.map { (provider: googleProvider, account: $0) }
            + codexAccounts.map { (provider: codexProvider, account: $0) }
        await store.refreshExpandedAccountsBounded(pairs: pairs, force: true)

        XCTAssertEqual(log.codexFinishTimes.count, 4)
        XCTAssertEqual(log.googleFinishTimes.count, 2)
        if let maxCodex = log.codexFinishTimes.max(), let minGoogle = log.googleFinishTimes.min() {
            XCTAssertLessThan(maxCodex, minGoogle, "All fast Codex fetches should complete before slow Google fetches finish")
        }
    }

    private func makeAccount(
        provider: String,
        name: String,
        path: String,
        isDefault: Bool = false
    ) -> EdgeMultiHomeAccountEntry {
        EdgeMultiHomeAccountEntry(
            providerKey: provider,
            name: name,
            accountPath: path,
            displayPath: path,
            isDefault: isDefault,
            usesCodexHomeEnv: !isDefault && provider == "codex"
        )
    }
}

private final class MockWhamURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)

    final class HandlerBox: @unchecked Sendable {
        private let lock = NSLock()
        private var handler: Handler?

        func set(_ handler: Handler?) {
            lock.lock()
            self.handler = handler
            lock.unlock()
        }

        func get() -> Handler? {
            lock.lock()
            defer { lock.unlock() }
            return handler
        }
    }

    static let box = HandlerBox()

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let handler = Self.box.get() else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
