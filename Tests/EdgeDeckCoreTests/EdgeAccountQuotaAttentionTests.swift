import Foundation
import XCTest
@testable import EdgeDeckCore

final class EdgeAccountQuotaAttentionTests: XCTestCase {
    private let fixedNow = Date(timeIntervalSince1970: 1_796_700_000)

    func testEWMAHalfLifeDecayAndCap() {
        let initial = EdgeAccountQuotaUsageSignal().recordingInteraction(weight: 1.0, at: fixedNow)
        XCTAssertEqual(initial.ewmaScore, 1.0, accuracy: 1e-6)

        let sevenDaysLater = fixedNow.addingTimeInterval(7 * 24 * 3600)
        XCTAssertEqual(initial.decayedScore(at: sevenDaysLater), 0.5, accuracy: 1e-6)

        let fourteenDaysLater = fixedNow.addingTimeInterval(14 * 24 * 3600)
        XCTAssertEqual(initial.decayedScore(at: fourteenDaysLater), 0.25, accuracy: 1e-6)

        var saturated = initial
        for _ in 0..<100 {
            saturated = saturated.recordingInteraction(weight: 2.0, at: fixedNow)
        }
        XCTAssertEqual(saturated.ewmaScore, EdgeAccountQuotaUsageSignal.maxStoredScore, accuracy: 1e-6)
    }

    func testOrderedAccountsFloatsPinnedToTopInExactPinOrder() {
        let a0 = makeAccount(provider: "codex", name: "默认", path: "/tmp/h0", isDefault: true)
        let a1 = makeAccount(provider: "codex", name: "acct-1", path: "/tmp/h1")
        let a2 = makeAccount(provider: "codex", name: "acct-2", path: "/tmp/h2")
        let a3 = makeAccount(provider: "codex", name: "acct-3", path: "/tmp/h3")

        let ordered = EdgeAccountQuotaAttentionEngine.orderedAccounts(
            for: [a0, a1, a2, a3],
            pinnedOrder: [a3.id, a1.id]
        )
        XCTAssertEqual(ordered.map(\.id), [a3.id, a1.id, a0.id, a2.id])
    }

    func testViewportSlotBudgetRetreatsAsUserPinsAccountsAndIgnoresColdAccounts() {
        let ids = ["codex|/a", "codex|/b", "codex|/c", "codex|/cold"]
        let running: Set<String> = ["codex|/a", "codex|/b", "codex|/c"]

        // 0 pinned -> 2 adaptive slots filled by top 2 running accounts; cold account stays collapsed
        let plan0 = EdgeAccountQuotaAttentionEngine.computePlan(
            accountIDs: ids,
            pinnedAccountIDs: [],
            sessionExpandedIDs: [],
            sessionCollapsedIDs: [],
            runningAccountIDs: running,
            snapshots: [:],
            usageLedger: [:],
            adaptiveEnabled: true,
            previousAutoExpandedIDs: [],
            now: fixedNow
        )
        XCTAssertEqual(plan0.availableAutoSlots, 2)
        XCTAssertEqual(plan0.autoExpandedAccountIDs, ["codex|/a", "codex|/b"])
        XCTAssertEqual(plan0.effectiveExpandedAccountIDs, ["codex|/a", "codex|/b"])
        XCTAssertFalse(plan0.effectiveExpandedAccountIDs.contains("codex|/cold"))

        // 1 pinned -> 1 adaptive slot remaining
        let plan1 = EdgeAccountQuotaAttentionEngine.computePlan(
            accountIDs: ids,
            pinnedAccountIDs: ["codex|/c"],
            sessionExpandedIDs: [],
            sessionCollapsedIDs: [],
            runningAccountIDs: running,
            snapshots: [:],
            usageLedger: [:],
            adaptiveEnabled: true,
            previousAutoExpandedIDs: [],
            now: fixedNow
        )
        XCTAssertEqual(plan1.availableAutoSlots, 1)
        XCTAssertEqual(plan1.autoExpandedAccountIDs, ["codex|/a"])
        XCTAssertEqual(plan1.effectiveExpandedAccountIDs, ["codex|/c", "codex|/a"])

        // 2 pinned -> adaptive completely yields (0 auto slots)
        let plan2 = EdgeAccountQuotaAttentionEngine.computePlan(
            accountIDs: ids,
            pinnedAccountIDs: ["codex|/b", "codex|/c"],
            sessionExpandedIDs: [],
            sessionCollapsedIDs: [],
            runningAccountIDs: running,
            snapshots: [:],
            usageLedger: [:],
            adaptiveEnabled: true,
            previousAutoExpandedIDs: [],
            now: fixedNow
        )
        XCTAssertEqual(plan2.availableAutoSlots, 0)
        XCTAssertTrue(plan2.autoExpandedAccountIDs.isEmpty)
        XCTAssertEqual(plan2.effectiveExpandedAccountIDs, ["codex|/b", "codex|/c"])

        // Pure cold accounts (all stopped, no usage, no low quota) -> 0 auto expanded
        let coldPlan = EdgeAccountQuotaAttentionEngine.computePlan(
            accountIDs: ids,
            pinnedAccountIDs: [],
            sessionExpandedIDs: [],
            sessionCollapsedIDs: [],
            runningAccountIDs: [],
            snapshots: [:],
            usageLedger: [:],
            adaptiveEnabled: true,
            previousAutoExpandedIDs: [],
            now: fixedNow
        )
        XCTAssertTrue(coldPlan.autoExpandedAccountIDs.isEmpty)
        XCTAssertTrue(coldPlan.effectiveExpandedAccountIDs.isEmpty)
    }

    func testHysteresisPreventsThrashingBetweenCloseScores() {
        let config = EdgeAccountQuotaAttentionConfig(
            viewportSlotBudget: 1,
            runningWeight: 3.0,
            frequencyWeight: 2.0,
            pressureWeight: 1.5,
            hysteresisMargin: 0.35,
            minAutoExpandScore: 0.50
        )

        // Account A is running (score = 3.0). Account B is running + small frequency (~0.25 -> score ~3.16, diff 0.16 < 0.35).
        let closeLedger: [String: EdgeAccountQuotaUsageSignal] = [
            "codex|/b": EdgeAccountQuotaUsageSignal(ewmaScore: 0.25, lastInteractedAt: fixedNow.timeIntervalSince1970),
        ]
        let stickyPlan = EdgeAccountQuotaAttentionEngine.computePlan(
            accountIDs: ["codex|/a", "codex|/b"],
            pinnedAccountIDs: [],
            sessionExpandedIDs: [],
            sessionCollapsedIDs: [],
            runningAccountIDs: ["codex|/a", "codex|/b"],
            snapshots: [:],
            usageLedger: closeLedger,
            adaptiveEnabled: true,
            previousAutoExpandedIDs: ["codex|/a"],
            config: config,
            now: fixedNow
        )
        XCTAssertEqual(
            stickyPlan.autoExpandedAccountIDs,
            ["codex|/a"],
            "Incumbent A should stay auto-expanded when challenger B leads by less than hysteresis margin 0.35"
        )

        // Now B builds clear frequency lead (ewma = 2.0 -> 2.0 * (1 - exp(-2/3)) = ~0.97 > 0.35).
        let strongLedger: [String: EdgeAccountQuotaUsageSignal] = [
            "codex|/b": EdgeAccountQuotaUsageSignal(ewmaScore: 2.0, lastInteractedAt: fixedNow.timeIntervalSince1970),
        ]
        let switchPlan = EdgeAccountQuotaAttentionEngine.computePlan(
            accountIDs: ["codex|/a", "codex|/b"],
            pinnedAccountIDs: [],
            sessionExpandedIDs: [],
            sessionCollapsedIDs: [],
            runningAccountIDs: ["codex|/a", "codex|/b"],
            snapshots: [:],
            usageLedger: strongLedger,
            adaptiveEnabled: true,
            previousAutoExpandedIDs: ["codex|/a"],
            config: config,
            now: fixedNow
        )
        XCTAssertEqual(switchPlan.autoExpandedAccountIDs, ["codex|/b"])
    }

    func testFourLevelPriorityResolutionQuotaPressureAndPureManualMode() {
        let lowSnap = EdgeAccountQuotaSnapshot(
            accountID: "codex|/low",
            providerKey: "codex",
            state: .loaded,
            windows: [
                EdgeAccountQuotaWindow(id: "w1", shortLabel: "5h", fullTitle: "5h", remainingPercent: 12),
            ],
            updatedAt: fixedNow
        )
        let critSnap = EdgeAccountQuotaSnapshot(
            accountID: "codex|/crit",
            providerKey: "codex",
            state: .loaded,
            windows: [
                EdgeAccountQuotaWindow(id: "w2", shortLabel: "5h", fullTitle: "5h", remainingPercent: 3),
            ],
            updatedAt: fixedNow
        )
        XCTAssertEqual(EdgeAccountQuotaAttentionEngine.pressureSignal(for: lowSnap), 0.65, accuracy: 1e-6)
        XCTAssertEqual(EdgeAccountQuotaAttentionEngine.pressureSignal(for: critSnap), 1.0, accuracy: 1e-6)

        // Session collapse overrides pinned; session expand overrides everything; pressure lifts unpinned crit account
        let plan = EdgeAccountQuotaAttentionEngine.computePlan(
            accountIDs: ["codex|/pinned", "codex|/manual", "codex|/crit", "codex|/low"],
            pinnedAccountIDs: ["codex|/pinned"],
            sessionExpandedIDs: ["codex|/manual"],
            sessionCollapsedIDs: ["codex|/pinned"],
            runningAccountIDs: [],
            snapshots: ["codex|/low": lowSnap, "codex|/crit": critSnap],
            usageLedger: [:],
            adaptiveEnabled: true,
            previousAutoExpandedIDs: [],
            now: fixedNow
        )
        XCTAssertFalse(plan.effectiveExpandedAccountIDs.contains("codex|/pinned"))
        XCTAssertTrue(plan.effectiveExpandedAccountIDs.contains("codex|/manual"))
        XCTAssertEqual(plan.autoExpandedAccountIDs, ["codex|/crit"])
        XCTAssertTrue(plan.effectiveExpandedAccountIDs.contains("codex|/crit"))

        // Pure manual mode disables adaptive auto-expand while honoring pinned accounts
        let manualPlan = EdgeAccountQuotaAttentionEngine.computePlan(
            accountIDs: ["codex|/pinned", "codex|/crit"],
            pinnedAccountIDs: ["codex|/pinned"],
            sessionExpandedIDs: [],
            sessionCollapsedIDs: [],
            runningAccountIDs: ["codex|/crit"],
            snapshots: ["codex|/crit": critSnap],
            usageLedger: [:],
            adaptiveEnabled: false,
            previousAutoExpandedIDs: [],
            now: fixedNow
        )
        XCTAssertTrue(manualPlan.autoExpandedAccountIDs.isEmpty)
        XCTAssertEqual(manualPlan.effectiveExpandedAccountIDs, ["codex|/pinned"])
    }

    @MainActor
    func testPreferencesPersistsPinnedOrderAdaptiveToggleAndUsageLedgerAcrossRestart() {
        let suiteName = "EdgeAccountQuotaAttentionPrefsTest-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let prefs1 = EdgeDeckPreferences(defaults: defaults)
        XCTAssertTrue(prefs1.adaptiveQuotaAutoExpandEnabled)
        XCTAssertTrue(prefs1.pinnedQuotaAccountIDs.isEmpty)

        XCTAssertTrue(prefs1.togglePinnedQuotaAccount("codex|/b"))
        XCTAssertTrue(prefs1.togglePinnedQuotaAccount("google|/a"))
        prefs1.adaptiveQuotaAutoExpandEnabled = false
        prefs1.recordQuotaAccountInteraction("codex|/b", weight: 1.5, at: fixedNow)

        // Cold restart with same UserDefaults backing store
        let prefs2 = EdgeDeckPreferences(defaults: defaults)
        XCTAssertEqual(prefs2.pinnedQuotaAccountIDs, ["codex|/b", "google|/a"])
        XCTAssertFalse(prefs2.adaptiveQuotaAutoExpandEnabled)
        XCTAssertEqual(prefs2.quotaAccountUsageLedger["codex|/b"]?.ewmaScore ?? 0, 1.5, accuracy: 1e-6)

        XCTAssertFalse(prefs2.togglePinnedQuotaAccount("codex|/b"))
        XCTAssertEqual(prefs2.pinnedQuotaAccountIDs, ["google|/a"])
    }

    @MainActor
    func testStoreBulkCollapseProtectsPinnedAccountsAndBoundedRefreshCapsConcurrency() async {
        final class ConcurrencyTracker: @unchecked Sendable {
            private let lock = NSLock()
            private var active = 0
            private(set) var peak = 0
            private(set) var totalCalls = 0

            func enter() {
                lock.lock()
                active += 1
                totalCalls += 1
                if active > peak { peak = active }
                lock.unlock()
            }

            func leave() {
                lock.lock()
                active -= 1
                lock.unlock()
            }
        }

        let tracker = ConcurrencyTracker()
        let accounts = (0..<5).map { idx in
            makeAccount(provider: "codex", name: "acct-\(idx)", path: "/tmp/codex-\(idx)")
        }
        let provider = EdgeMultiHomeProviderGroup(
            providerKey: "codex",
            displayName: "Codex",
            cliBinaryName: "codex",
            cliLabel: "CLI",
            cliExecutablePath: "/usr/bin/codex",
            appTargets: [],
            accounts: accounts
        )
        let store = EdgeAccountQuotaStore(
            freshTTL: 60,
            codexFetcher: { account, _ in
                tracker.enter()
                try? await Task.sleep(for: .milliseconds(35))
                tracker.leave()
                return EdgeAccountQuotaSnapshot(
                    accountID: account.id,
                    providerKey: account.providerKey,
                    state: .loaded,
                    windows: [
                        EdgeAccountQuotaWindow(id: "5h", shortLabel: "5 小时", fullTitle: "5 小时", remainingPercent: 80),
                    ],
                    updatedAt: Date()
                )
            }
        )

        let pinned: Set<String> = [accounts[1].id]
        let allIDs = accounts.map(\.id)

        // First bulk toggle expands all 5 accounts
        let expandOutcome = store.toggleBulkAccounts(allIDs, pinnedAccountIDs: pinned)
        XCTAssertEqual(expandOutcome.expandedIDsToLoad.count, 5)
        XCTAssertEqual(store.expandedAccountIDs.count, 5)

        // Bounded refresh with maxConcurrency = 2 must never exceed 2 in flight
        let pairs = accounts.map { (provider: provider, account: $0) }
        await store.refreshExpandedAccountsBounded(pairs: pairs, force: false, maxConcurrency: 2)
        XCTAssertEqual(tracker.totalCalls, 5)
        XCTAssertLessThanOrEqual(tracker.peak, 2)

        // First collapse protects the pinned account while folding all 4 unpinned accounts
        let collapse1 = store.toggleBulkAccounts(allIDs, pinnedAccountIDs: pinned)
        XCTAssertEqual(collapse1.keptPinnedCount, 1)
        XCTAssertEqual(store.expandedAccountIDs, pinned)

        // Toggling bulk again when only 1 of 5 is expanded re-expands all cleanly
        let expandAgain = store.toggleBulkAccounts(allIDs, pinnedAccountIDs: pinned)
        XCTAssertEqual(expandAgain.expandedIDsToLoad.count, 5)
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
