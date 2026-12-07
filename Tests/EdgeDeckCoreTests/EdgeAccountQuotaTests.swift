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
