import Foundation

// MARK: - Adaptive Quota Attention Signal & Engine

/// Decaying per-account interaction frequency signal (7-day half-life EWMA).
/// Persisted locally in `UserDefaults`; zero network calls and zero background polling.
public struct EdgeAccountQuotaUsageSignal: Codable, Equatable, Sendable {
    public static let halfLifeSeconds: TimeInterval = 7 * 24 * 3600
    public static let maxStoredScore: Double = 50.0

    public var ewmaScore: Double
    public var lastInteractedAt: TimeInterval

    public init(ewmaScore: Double = 0, lastInteractedAt: TimeInterval = 0) {
        self.ewmaScore = max(0, min(Self.maxStoredScore, ewmaScore.isFinite ? ewmaScore : 0))
        self.lastInteractedAt = lastInteractedAt.isFinite ? lastInteractedAt : 0
    }

    public func decayedScore(at now: Date = Date()) -> Double {
        guard ewmaScore > 0 else { return 0 }
        let dt = max(0, now.timeIntervalSince1970 - lastInteractedAt)
        return ewmaScore * pow(0.5, dt / Self.halfLifeSeconds)
    }

    public func recordingInteraction(weight: Double = 1.0, at now: Date = Date()) -> EdgeAccountQuotaUsageSignal {
        let safeWeight = weight.isFinite ? max(0, weight) : 0
        let next = min(Self.maxStoredScore, decayedScore(at: now) + safeWeight)
        return EdgeAccountQuotaUsageSignal(
            ewmaScore: next,
            lastInteractedAt: now.timeIntervalSince1970
        )
    }
}

public struct EdgeAccountQuotaAttentionConfig: Equatable, Sendable {
    public var viewportSlotBudget: Int
    public var runningWeight: Double
    public var frequencyWeight: Double
    public var pressureWeight: Double
    public var hysteresisMargin: Double
    public var minAutoExpandScore: Double

    public init(
        viewportSlotBudget: Int = 2,
        runningWeight: Double = 3.0,
        frequencyWeight: Double = 2.0,
        pressureWeight: Double = 1.5,
        hysteresisMargin: Double = 0.35,
        minAutoExpandScore: Double = 0.50
    ) {
        self.viewportSlotBudget = max(0, viewportSlotBudget)
        self.runningWeight = runningWeight
        self.frequencyWeight = frequencyWeight
        self.pressureWeight = pressureWeight
        self.hysteresisMargin = max(0, hysteresisMargin)
        self.minAutoExpandScore = max(0, minAutoExpandScore)
    }

    public static let `default` = EdgeAccountQuotaAttentionConfig()
}

public struct EdgeAccountQuotaAttentionScoreBreakdown: Equatable, Sendable {
    public let runningSignal: Double
    public let normalizedFrequency: Double
    public let pressureSignal: Double
    public let totalScore: Double

    public init(
        runningSignal: Double,
        normalizedFrequency: Double,
        pressureSignal: Double,
        totalScore: Double
    ) {
        self.runningSignal = runningSignal
        self.normalizedFrequency = normalizedFrequency
        self.pressureSignal = pressureSignal
        self.totalScore = totalScore
    }
}

public struct EdgeAccountQuotaAttentionPlan: Equatable, Sendable {
    public let scores: [String: EdgeAccountQuotaAttentionScoreBreakdown]
    public let autoExpandedAccountIDs: Set<String>
    public let effectiveExpandedAccountIDs: Set<String>
    public let availableAutoSlots: Int

    public init(
        scores: [String: EdgeAccountQuotaAttentionScoreBreakdown],
        autoExpandedAccountIDs: Set<String>,
        effectiveExpandedAccountIDs: Set<String>,
        availableAutoSlots: Int
    ) {
        self.scores = scores
        self.autoExpandedAccountIDs = autoExpandedAccountIDs
        self.effectiveExpandedAccountIDs = effectiveExpandedAccountIDs
        self.availableAutoSlots = availableAutoSlots
    }
}

/// Deterministic, zero-network adaptive visibility and ordering engine for per-account quotas.
///
/// Priority hierarchy for each account `a`:
/// 1. Explicit session expand (`sessionExpandedIDs`) -> expanded
/// 2. Explicit session collapse (`sessionCollapsedIDs`) -> collapsed
/// 3. User-pinned permanent set (`pinnedAccountIDs`) -> expanded
/// 4. Adaptive top-K recommendation (`autoExpandedAccountIDs`, subject to viewport budget
///    `max(0, B - |activePinned|)` and hysteresis `delta`) -> expanded
/// 5. Otherwise -> collapsed
public enum EdgeAccountQuotaAttentionEngine {
    /// Floats pinned accounts to the top of a provider's account list in their exact pinned order,
    /// while preserving the original relative order of all unpinned accounts.
    public static func orderedAccounts(
        for accounts: [EdgeMultiHomeAccountEntry],
        pinnedOrder: [String]
    ) -> [EdgeMultiHomeAccountEntry] {
        guard !pinnedOrder.isEmpty, accounts.count > 1 else { return accounts }
        var rankByID: [String: Int] = [:]
        for (idx, id) in pinnedOrder.enumerated() where rankByID[id] == nil {
            rankByID[id] = idx
        }
        var pinned: [(rank: Int, entry: EdgeMultiHomeAccountEntry)] = []
        var unpinned: [EdgeMultiHomeAccountEntry] = []
        pinned.reserveCapacity(accounts.count)
        unpinned.reserveCapacity(accounts.count)

        for entry in accounts {
            if let rank = rankByID[entry.id] {
                pinned.append((rank, entry))
            } else {
                unpinned.append(entry)
            }
        }
        guard !pinned.isEmpty else { return accounts }
        pinned.sort { $0.rank < $1.rank }
        return pinned.map(\.entry) + unpinned
    }

    /// Computes local cached quota pressure signal in `[0, 1]` without issuing any network calls.
    /// - `<= 5%` remaining -> `1.0` (coral critical)
    /// - `<= 20%` remaining -> `0.65` (amber warning)
    /// - otherwise -> `0.0`
    public static func pressureSignal(for snapshot: EdgeAccountQuotaSnapshot?) -> Double {
        guard let snapshot, snapshot.state == .loaded else { return 0 }
        let remainings = snapshot.windows.compactMap { window -> Double? in
            guard !window.isDisabled, let rem = window.remainingPercent, rem.isFinite else { return nil }
            return min(max(rem, 0), 100)
        }
        guard let minRemaining = remainings.min() else { return 0 }
        if minRemaining <= 5.0 { return 1.0 }
        if minRemaining <= 20.0 { return 0.65 }
        return 0.0
    }

    public static func score(
        accountID: String,
        runningAccountIDs: Set<String>,
        snapshots: [String: EdgeAccountQuotaSnapshot],
        usageLedger: [String: EdgeAccountQuotaUsageSignal],
        config: EdgeAccountQuotaAttentionConfig = .default,
        now: Date = Date()
    ) -> EdgeAccountQuotaAttentionScoreBreakdown {
        let running = runningAccountIDs.contains(accountID) ? 1.0 : 0.0
        let decayedFreq = usageLedger[accountID]?.decayedScore(at: now) ?? 0.0
        // Smooth concave saturation into [0, 1): 1 interaction -> ~0.28, 3 -> ~0.63, 7 -> ~0.90.
        let normalizedFreq = decayedFreq > 0 ? (1.0 - exp(-decayedFreq / 3.0)) : 0.0
        let pressure = pressureSignal(for: snapshots[accountID])
        let total = config.runningWeight * running
            + config.frequencyWeight * normalizedFreq
            + config.pressureWeight * pressure

        return EdgeAccountQuotaAttentionScoreBreakdown(
            runningSignal: running,
            normalizedFrequency: normalizedFreq,
            pressureSignal: pressure,
            totalScore: total
        )
    }

    public static func computePlan(
        accountIDs: [String],
        pinnedAccountIDs: Set<String>,
        sessionExpandedIDs: Set<String>,
        sessionCollapsedIDs: Set<String>,
        runningAccountIDs: Set<String>,
        snapshots: [String: EdgeAccountQuotaSnapshot],
        usageLedger: [String: EdgeAccountQuotaUsageSignal],
        adaptiveEnabled: Bool,
        previousAutoExpandedIDs: Set<String>,
        config: EdgeAccountQuotaAttentionConfig = .default,
        now: Date = Date()
    ) -> EdgeAccountQuotaAttentionPlan {
        var uniqueOrder: [String] = []
        var seen: Set<String> = []
        uniqueOrder.reserveCapacity(accountIDs.count)
        for id in accountIDs where seen.insert(id).inserted {
            uniqueOrder.append(id)
        }

        var scores: [String: EdgeAccountQuotaAttentionScoreBreakdown] = [:]
        scores.reserveCapacity(uniqueOrder.count)
        for id in uniqueOrder {
            scores[id] = score(
                accountID: id,
                runningAccountIDs: runningAccountIDs,
                snapshots: snapshots,
                usageLedger: usageLedger,
                config: config,
                now: now
            )
        }

        let activePinnedCount = uniqueOrder.reduce(into: 0) { count, id in
            if pinnedAccountIDs.contains(id) {
                count += 1
            }
        }
        let availableAutoSlots = adaptiveEnabled
            ? max(0, config.viewportSlotBudget - activePinnedCount)
            : 0

        var autoExpanded: Set<String> = []
        if availableAutoSlots > 0 {
            let candidates: [(id: String, order: Int, rankScore: Double)] = uniqueOrder
                .enumerated()
                .compactMap { idx, id in
                    guard !pinnedAccountIDs.contains(id),
                          !sessionCollapsedIDs.contains(id),
                          let breakdown = scores[id],
                          breakdown.totalScore >= config.minAutoExpandScore else {
                        return nil
                    }
                    let bonus = previousAutoExpandedIDs.contains(id) ? config.hysteresisMargin : 0.0
                    return (id, idx, breakdown.totalScore + bonus)
                }
                .sorted { lhs, rhs in
                    if abs(lhs.rankScore - rhs.rankScore) > 1e-9 {
                        return lhs.rankScore > rhs.rankScore
                    }
                    return lhs.order < rhs.order
                }

            for candidate in candidates.prefix(availableAutoSlots) {
                autoExpanded.insert(candidate.id)
            }
        }

        var effectiveExpanded: Set<String> = []
        for id in uniqueOrder {
            if sessionExpandedIDs.contains(id) {
                effectiveExpanded.insert(id)
            } else if sessionCollapsedIDs.contains(id) {
                continue
            } else if pinnedAccountIDs.contains(id) || autoExpanded.contains(id) {
                effectiveExpanded.insert(id)
            }
        }

        return EdgeAccountQuotaAttentionPlan(
            scores: scores,
            autoExpandedAccountIDs: autoExpanded,
            effectiveExpandedAccountIDs: effectiveExpanded,
            availableAutoSlots: availableAutoSlots
        )
    }
}
