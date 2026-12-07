import CFNetwork
import Darwin
import Foundation

// MARK: - Per-Account Quota Models

public struct EdgeAccountQuotaWindow: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let shortLabel: String
    public let fullTitle: String
    public let remainingPercent: Double?
    public let usedPercent: Double?
    public let resetsAt: Date?
    public let resetSummaryText: String?
    public let amountText: String?
    public let isDisabled: Bool

    public init(
        id: String,
        shortLabel: String,
        fullTitle: String,
        remainingPercent: Double? = nil,
        usedPercent: Double? = nil,
        resetsAt: Date? = nil,
        resetSummaryText: String? = nil,
        amountText: String? = nil,
        isDisabled: Bool = false
    ) {
        self.id = id
        self.shortLabel = shortLabel
        self.fullTitle = fullTitle

        let clampedRem = remainingPercent.flatMap { $0.isFinite ? min(max($0, 0), 100) : nil }
        let clampedUsed = usedPercent.flatMap { $0.isFinite ? min(max($0, 0), 100) : nil }
        if let rem = clampedRem {
            self.remainingPercent = rem
            self.usedPercent = clampedUsed ?? max(0, 100 - rem)
        } else if let used = clampedUsed {
            self.usedPercent = used
            self.remainingPercent = max(0, 100 - used)
        } else {
            self.remainingPercent = nil
            self.usedPercent = nil
        }

        self.resetsAt = resetsAt
        self.resetSummaryText = resetSummaryText
        self.amountText = amountText
        self.isDisabled = isDisabled
    }
}

public enum EdgeAccountQuotaState: String, Codable, Equatable, Sendable {
    case idle
    case loading
    case loaded
    case balanceOnly
    case needsLogin
    case unlinked
    case unavailable
    case failed
}

public struct EdgeAccountQuotaSnapshot: Equatable, Sendable {
    public let accountID: String
    public let providerKey: String
    public let state: EdgeAccountQuotaState
    public let windows: [EdgeAccountQuotaWindow]
    public let balanceText: String?
    public let planLabel: String?
    public let statusMessage: String?
    public let updatedAt: Date?
    public let updatedAtText: String?
    public let isCached: Bool
    public let sourceLabel: String?
    public let footnoteText: String?

    public init(
        accountID: String,
        providerKey: String,
        state: EdgeAccountQuotaState,
        windows: [EdgeAccountQuotaWindow] = [],
        balanceText: String? = nil,
        planLabel: String? = nil,
        statusMessage: String? = nil,
        updatedAt: Date? = nil,
        updatedAtText: String? = nil,
        isCached: Bool = false,
        sourceLabel: String? = nil,
        footnoteText: String? = nil
    ) {
        self.accountID = accountID
        self.providerKey = providerKey
        self.state = state
        self.windows = windows
        self.balanceText = balanceText
        self.planLabel = planLabel
        self.statusMessage = statusMessage
        self.updatedAt = updatedAt
        self.updatedAtText = updatedAtText ?? EdgeAccountQuotaParser.formatUpdatedAt(updatedAt)
        self.isCached = isCached
        self.sourceLabel = sourceLabel
        self.footnoteText = footnoteText
    }

    public func markedAsCached() -> EdgeAccountQuotaSnapshot {
        EdgeAccountQuotaSnapshot(
            accountID: accountID,
            providerKey: providerKey,
            state: state,
            windows: windows,
            balanceText: balanceText,
            planLabel: planLabel,
            statusMessage: statusMessage,
            updatedAt: updatedAt,
            updatedAtText: updatedAtText,
            isCached: true,
            sourceLabel: sourceLabel,
            footnoteText: footnoteText
        )
    }

    public var hasDisplayableData: Bool {
        state == .loaded || state == .balanceOnly
    }
}

// MARK: - Normalization & Parsers

public enum EdgeAccountQuotaParser {
    public static func formatRemainingPercent(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "—" }
        let clamped = min(max(value, 0.0), 100.0)
        if clamped <= 0.0 { return "0%" }
        if clamped >= 100.0 { return "100%" }
        if clamped < 1.0 { return "<1%" }
        if clamped > 99.0 { return "99%" }
        return "\(Int(clamped.rounded()))%"
    }

    public static func formatResetSummary(resetsAt: Date?, now: Date = Date()) -> String? {
        guard let resetsAt else { return nil }
        let localStr = formatLocalMonthDayTime(resetsAt)
        let diff = Int(resetsAt.timeIntervalSince(now))
        let relative: String
        if diff <= 0 {
            relative = "即将重置"
        } else {
            let mins = diff / 60
            let hours = mins / 60
            let days = hours / 24
            if days >= 1 {
                let remHours = hours % 24
                relative = remHours > 0 ? "\(days)天 \(remHours)小时后重置" : "\(days)天后重置"
            } else if hours >= 1 {
                let remMins = mins % 60
                relative = remMins > 0 ? "\(hours)小时 \(remMins)分钟后重置" : "\(hours)小时后重置"
            } else if mins >= 1 {
                relative = "\(mins)分钟后重置"
            } else {
                relative = "1分钟内重置"
            }
        }
        return "\(relative) · \(localStr)"
    }

    public static func formatUpdatedAt(_ date: Date?) -> String? {
        guard let date else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }

    private static func formatLocalMonthDayTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter.string(from: date)
    }

    public static func parseISODate(_ raw: String?) -> Date? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = fractional.date(from: trimmed) {
            return d
        }
        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        return standard.date(from: trimmed)
    }

    // MARK: Codex (`harvis codex quota --home`)

    public static func parseCodexQuota(
        data: Data,
        account: EdgeMultiHomeAccountEntry,
        now: Date = Date()
    ) -> EdgeAccountQuotaSnapshot {
        struct Credits: Decodable {
            let hasCredits: Bool?
            let unlimited: Bool?
            let balance: String?
        }
        struct Window: Decodable {
            let usedPercent: Double
            let windowDurationMins: Int64?
            let resetsAt: Double?
        }
        struct Bucket: Decodable {
            let limitId: String?
            let limitName: String?
            let planType: String?
            let primary: Window?
            let secondary: Window?
            let credits: Credits?
        }
        struct Envelope: Decodable {
            let ok: Bool?
            let available: Bool?
            let planType: String?
            let buckets: [Bucket]?
            let error: String?
        }

        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: data) else {
            return EdgeAccountQuotaSnapshot(
                accountID: account.id,
                providerKey: account.providerKey,
                state: .failed,
                statusMessage: "Codex 额度返回格式不可识别",
                updatedAt: now,
                sourceLabel: "Harvis Codex"
            )
        }

        let planLabel = normalizedPlanLabel(
            envelope.planType ?? envelope.buckets?.first?.planType
        )

        guard envelope.ok == true, envelope.available == true else {
            let errText = (envelope.error ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if isAuthLikeMessage(errText) {
                return EdgeAccountQuotaSnapshot(
                    accountID: account.id,
                    providerKey: account.providerKey,
                    state: .needsLogin,
                    planLabel: planLabel,
                    statusMessage: "请先登录此 Codex 账号",
                    updatedAt: now,
                    sourceLabel: "Harvis Codex"
                )
            }
            return EdgeAccountQuotaSnapshot(
                accountID: account.id,
                providerKey: account.providerKey,
                state: .unavailable,
                planLabel: planLabel,
                statusMessage: errText.isEmpty ? "暂缺 Codex 额度数据" : errText,
                updatedAt: now,
                sourceLabel: "Harvis Codex"
            )
        }

        let buckets = envelope.buckets ?? []
        var windows: [EdgeAccountQuotaWindow] = []
        var fallbackBalance: String?

        for (bIdx, bucket) in buckets.enumerated() {
            let limitID = bucket.limitId ?? "bucket-\(bIdx)"
            let bucketTitle: String? = {
                if let explicit = bucket.limitName?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !explicit.isEmpty {
                    return explicit
                }
                if buckets.count > 1 {
                    return limitID == "codex" ? "Codex" : limitID
                }
                return nil
            }()

            for (slot, win) in [("primary", bucket.primary), ("secondary", bucket.secondary)] {
                guard let win else { continue }
                let durationLabel = codexDurationLabel(minutes: win.windowDurationMins)
                let shortLabel = bucketTitle.map { "\($0) · \(durationLabel)" } ?? durationLabel
                let fullTitle = bucketTitle.map { "\($0) · \(durationLabel)" } ?? "Codex \(durationLabel)"
                let used = min(max(win.usedPercent, 0.0), 100.0)
                let rem = max(0.0, min(100.0, 100.0 - used))
                let resetsAt: Date? = {
                    guard let ts = win.resetsAt, ts > 0 else { return nil }
                    return Date(timeIntervalSince1970: ts)
                }()
                windows.append(
                    EdgeAccountQuotaWindow(
                        id: "\(limitID):\(slot)",
                        shortLabel: shortLabel,
                        fullTitle: fullTitle,
                        remainingPercent: rem,
                        usedPercent: used,
                        resetsAt: resetsAt,
                        resetSummaryText: formatResetSummary(resetsAt: resetsAt, now: now)
                    )
                )
            }

            if fallbackBalance == nil,
               bucket.credits?.hasCredits == true,
               let formatted = formatNumericBalance(bucket.credits?.balance) {
                fallbackBalance = formatted
            }
        }

        if windows.isEmpty, let fallbackBalance {
            return makeBalanceOnlySnapshot(
                account: account,
                balanceText: fallbackBalance,
                planLabel: planLabel,
                updatedAt: now,
                isCached: false,
                sourceLabel: "Harvis Codex"
            )
        }

        if windows.isEmpty {
            return EdgeAccountQuotaSnapshot(
                accountID: account.id,
                providerKey: account.providerKey,
                state: .unavailable,
                planLabel: planLabel,
                statusMessage: "暂缺 Codex 周期额度数据",
                updatedAt: now,
                sourceLabel: "Harvis Codex"
            )
        }

        let footnote = fallbackBalance.map { "附加积分余额：\($0)" }
        return EdgeAccountQuotaSnapshot(
            accountID: account.id,
            providerKey: account.providerKey,
            state: .loaded,
            windows: windows,
            balanceText: fallbackBalance,
            planLabel: planLabel,
            updatedAt: now,
            isCached: false,
            sourceLabel: "Harvis Codex",
            footnoteText: footnote
        )
    }

    public static func classifyCodexCLIError(
        stderr: String,
        stdout: String,
        account: EdgeMultiHomeAccountEntry,
        now: Date = Date()
    ) -> EdgeAccountQuotaSnapshot {
        let combined = "\(stderr)\n\(stdout)"
        if isAuthLikeMessage(combined) {
            return EdgeAccountQuotaSnapshot(
                accountID: account.id,
                providerKey: account.providerKey,
                state: .needsLogin,
                statusMessage: "登录已失效，需重新登录",
                updatedAt: now,
                sourceLabel: "Harvis Codex"
            )
        }
        let concise = conciseErrorLine(from: combined) ?? "读取 Codex 额度失败"
        return EdgeAccountQuotaSnapshot(
            accountID: account.id,
            providerKey: account.providerKey,
            state: .failed,
            statusMessage: concise,
            updatedAt: now,
            sourceLabel: "Harvis Codex"
        )
    }

    private static func codexDurationLabel(minutes: Int64?) -> String {
        guard let minutes, minutes > 0 else { return "额度周期" }
        switch minutes {
        case 300: return "5 小时"
        case 1440: return "每日"
        case 10080: return "周额度"
        case 43200: return "30 天"
        default:
            if minutes % (24 * 60) == 0 {
                return "\(minutes / (24 * 60)) 天"
            }
            if minutes % 60 == 0 {
                return "\(minutes / 60) 小时"
            }
            return "\(minutes) 分钟"
        }
    }

    // MARK: Google / Antigravity (`agy -p /usage --output-format json`)

    public static func parseGoogleAGYUsage(
        data: Data,
        account: EdgeMultiHomeAccountEntry,
        now: Date = Date()
    ) -> EdgeAccountQuotaSnapshot {
        struct Bucket: Decodable {
            let id: String?
            let name: String?
            let window: String?
            let remaining_fraction: Double?
            let remaining_amount: String?
            let reset_time: String?
            let disabled: Bool?
        }
        struct Group: Decodable {
            let name: String?
            let description: String?
            let buckets: [Bucket]?
        }
        struct CommandData: Decodable {
            let groups: [Group]?
        }
        struct Command: Decodable {
            let name: String?
            let data: CommandData?
        }
        struct Envelope: Decodable {
            let status: String?
            let num_turns: Int?
            let command: Command?
        }

        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: data),
              envelope.status == "SUCCESS",
              (envelope.num_turns ?? 0) == 0,
              envelope.command?.name == "usage",
              let rawGroups = envelope.command?.data?.groups else {
            return EdgeAccountQuotaSnapshot(
                accountID: account.id,
                providerKey: account.providerKey,
                state: .failed,
                statusMessage: "当前 AGY CLI 未返回可识别的额度数据",
                updatedAt: now,
                sourceLabel: "AGY CLI"
            )
        }

        var windows: [EdgeAccountQuotaWindow] = []
        var amountOnlyTexts: [String] = []
        let multiGroup = rawGroups.count > 1

        for (gIdx, group) in rawGroups.enumerated() {
            let groupRawName = (group.name ?? "模型额度").trimmingCharacters(in: .whitespacesAndNewlines)
            let groupFullTitle = googleFriendlyGroupTitle(groupRawName)
            let groupShortPrefix = googleShortGroupPrefix(groupRawName)

            let sortedBuckets = (group.buckets ?? []).enumerated().sorted { lhs, rhs in
                let rankL = googleWindowSortRank(lhs.element.window)
                let rankR = googleWindowSortRank(rhs.element.window)
                if rankL != rankR { return rankL < rankR }
                return lhs.offset < rhs.offset
            }

            for (bOffset, item) in sortedBuckets.enumerated() {
                let bucket = item.element
                let isDisabled = bucket.disabled ?? false
                let windowDisplay = googleWindowLabel(
                    window: bucket.window,
                    fallbackName: bucket.name,
                    compact: multiGroup
                )
                let fullWindowDisplay = googleWindowLabel(
                    window: bucket.window,
                    fallbackName: bucket.name,
                    compact: false
                )

                let shortLabel = multiGroup
                    ? "\(groupShortPrefix) \(windowDisplay)"
                    : fullWindowDisplay
                let fullTitle = "\(groupFullTitle) · \(fullWindowDisplay)"
                let bucketID = bucket.id ?? "google-\(gIdx)-\(bOffset)"
                let resetsAt = parseISODate(bucket.reset_time)
                let resetSummary = formatResetSummary(resetsAt: resetsAt, now: now)
                let amountClean = bucket.remaining_amount?.trimmingCharacters(in: .whitespacesAndNewlines)

                if !isDisabled, let frac = bucket.remaining_fraction, frac.isFinite {
                    let clampedFrac = min(max(frac, 0.0), 1.0)
                    let remPct = clampedFrac * 100.0
                    let usedPct = max(0.0, 100.0 - remPct)
                    windows.append(
                        EdgeAccountQuotaWindow(
                            id: bucketID,
                            shortLabel: shortLabel,
                            fullTitle: fullTitle,
                            remainingPercent: remPct,
                            usedPercent: usedPct,
                            resetsAt: resetsAt,
                            resetSummaryText: resetSummary,
                            amountText: amountClean,
                            isDisabled: false
                        )
                    )
                } else if isDisabled {
                    windows.append(
                        EdgeAccountQuotaWindow(
                            id: bucketID,
                            shortLabel: shortLabel,
                            fullTitle: fullTitle,
                            remainingPercent: nil,
                            usedPercent: nil,
                            resetsAt: resetsAt,
                            resetSummaryText: resetSummary ?? "当前不可用",
                            amountText: amountClean,
                            isDisabled: true
                        )
                    )
                } else if let amountClean, !amountClean.isEmpty {
                    amountOnlyTexts.append("\(fullTitle)：\(amountClean)")
                }
            }
        }

        if windows.isEmpty, let firstAmount = amountOnlyTexts.first {
            return makeBalanceOnlySnapshot(
                account: account,
                balanceText: firstAmount,
                updatedAt: now,
                isCached: false,
                sourceLabel: "AGY CLI"
            )
        }

        if windows.isEmpty {
            return EdgeAccountQuotaSnapshot(
                accountID: account.id,
                providerKey: account.providerKey,
                state: .unavailable,
                statusMessage: "暂缺 Google 额度分组数据",
                updatedAt: now,
                sourceLabel: "AGY CLI"
            )
        }

        return EdgeAccountQuotaSnapshot(
            accountID: account.id,
            providerKey: account.providerKey,
            state: .loaded,
            windows: windows,
            updatedAt: now,
            isCached: false,
            sourceLabel: "AGY CLI"
        )
    }

    private static func googleWindowSortRank(_ window: String?) -> Int {
        switch window?.lowercased() {
        case "5h": return 0
        case "daily": return 1
        case "weekly": return 2
        default: return 3
        }
    }

    private static func googleWindowLabel(window: String?, fallbackName: String?, compact: Bool) -> String {
        switch window?.lowercased() {
        case "5h":
            return compact ? "5h" : "5 小时"
        case "weekly":
            return compact ? "周" : "周额度"
        case "daily":
            return compact ? "日" : "每日"
        default:
            let cleaned = (fallbackName ?? window ?? "额度").trimmingCharacters(in: .whitespacesAndNewlines)
            return cleaned.isEmpty ? "额度" : cleaned
        }
    }

    private static func googleFriendlyGroupTitle(_ raw: String) -> String {
        let lower = raw.lowercased()
        if lower == "gemini models" || (lower.contains("gemini") && !lower.contains("claude")) {
            return "Gemini 模型"
        }
        if lower.contains("claude") && lower.contains("gpt") {
            return "Claude / GPT 模型"
        }
        return raw.isEmpty ? "模型额度" : raw
    }

    private static func googleShortGroupPrefix(_ raw: String) -> String {
        let lower = raw.lowercased()
        if lower.contains("gemini") && !lower.contains("claude") {
            return "Gemini"
        }
        if lower.contains("claude") {
            return "Claude"
        }
        if lower.contains("gpt") {
            return "GPT"
        }
        return String(raw.prefix(6))
    }

    // MARK: `agent-quotas` Snapshot (Kimi / OpenCode / Unknown)

    public static func parseAgentQuotasSnapshot(
        data: Data,
        account: EdgeMultiHomeAccountEntry,
        isCached: Bool,
        now: Date = Date()
    ) -> EdgeAccountQuotaSnapshot {
        struct RawWindow: Decodable {
            let id: String?
            let name: String?
            let remainingPercent: Double?
            let usedPercent: Double?
            let resetsAt: String?
            let resetInText: String?
            let resetAtLocal: String?
            let amountText: String?
        }
        struct RawKimi: Decodable {
            let status: String?
            let statusLabel: String?
            let plan: String?
            let windows: [RawWindow]?
            let readAt: String?
            let error: String?
        }
        struct RawNative: Decodable {
            let kimi: RawKimi?
        }
        struct Envelope: Decodable {
            let ok: Bool?
            let fetchedAt: String?
            let updatedAtDisplay: String?
            let fromCache: Bool?
            let native: RawNative?
        }

        // Strict account attribution check BEFORE reading snapshot content for unverified homes.
        guard account.providerKey == "kimi" else {
            return EdgeAccountQuotaSnapshot(
                accountID: account.id,
                providerKey: account.providerKey,
                state: .unlinked,
                statusMessage: unlinkedExplanation(for: account.providerKey),
                updatedAt: now
            )
        }

        guard account.isDefault else {
            return EdgeAccountQuotaSnapshot(
                accountID: account.id,
                providerKey: account.providerKey,
                state: .unlinked,
                statusMessage: "隔离目录暂缺对应外部额度身份映射",
                updatedAt: now
            )
        }

        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: data),
              let kimi = envelope.native?.kimi else {
            return EdgeAccountQuotaSnapshot(
                accountID: account.id,
                providerKey: account.providerKey,
                state: .failed,
                statusMessage: "智能体额度快照读取失败",
                updatedAt: now,
                isCached: isCached,
                sourceLabel: "agent-quotas"
            )
        }

        let resolvedDate = parseISODate(kimi.readAt) ?? parseISODate(envelope.fetchedAt) ?? now
        let updatedText = formatUpdatedAt(resolvedDate) ?? envelope.updatedAtDisplay
        let resolvedCached = isCached || (envelope.fromCache == true)
        let statusLower = (kimi.status ?? "").lowercased()

        let rawWindows = kimi.windows ?? []
        if !rawWindows.isEmpty {
            let mapped: [EdgeAccountQuotaWindow] = rawWindows.enumerated().map { idx, w in
                let rawName = (w.name ?? "周期 \(idx + 1)").trimmingCharacters(in: .whitespacesAndNewlines)
                let shortLabel = normalizedAgentQuotaShortLabel(rawName)
                let resetDate = parseISODate(w.resetsAt)
                let resetSummary: String? = {
                    if let rIn = w.resetInText?.trimmingCharacters(in: .whitespacesAndNewlines), !rIn.isEmpty,
                       let rLocal = w.resetAtLocal?.trimmingCharacters(in: .whitespacesAndNewlines), !rLocal.isEmpty {
                        return "\(rIn) · \(rLocal)"
                    }
                    return formatResetSummary(resetsAt: resetDate, now: now) ?? w.resetInText ?? w.resetAtLocal
                }()
                return EdgeAccountQuotaWindow(
                    id: w.id ?? "kimi-\(idx)",
                    shortLabel: shortLabel,
                    fullTitle: "Kimi Code · \(rawName)",
                    remainingPercent: w.remainingPercent,
                    usedPercent: w.usedPercent,
                    resetsAt: resetDate,
                    resetSummaryText: resetSummary,
                    amountText: w.amountText
                )
            }
            return EdgeAccountQuotaSnapshot(
                accountID: account.id,
                providerKey: account.providerKey,
                state: .loaded,
                windows: mapped,
                planLabel: kimi.plan,
                updatedAt: resolvedDate,
                updatedAtText: updatedText,
                isCached: resolvedCached,
                sourceLabel: "agent-quotas"
            )
        }

        if statusLower == "unauthenticated" || statusLower == "expired" {
            return EdgeAccountQuotaSnapshot(
                accountID: account.id,
                providerKey: account.providerKey,
                state: .needsLogin,
                planLabel: kimi.plan,
                statusMessage: kimi.error ?? "请先登录 Kimi Code",
                updatedAt: resolvedDate,
                updatedAtText: updatedText,
                isCached: resolvedCached,
                sourceLabel: "agent-quotas"
            )
        }

        if statusLower == "error" {
            return EdgeAccountQuotaSnapshot(
                accountID: account.id,
                providerKey: account.providerKey,
                state: .failed,
                planLabel: kimi.plan,
                statusMessage: kimi.error ?? "读取 Kimi 额度失败",
                updatedAt: resolvedDate,
                updatedAtText: updatedText,
                isCached: resolvedCached,
                sourceLabel: "agent-quotas"
            )
        }

        return EdgeAccountQuotaSnapshot(
            accountID: account.id,
            providerKey: account.providerKey,
            state: .unavailable,
            planLabel: kimi.plan,
            statusMessage: kimi.statusLabel ?? "暂缺 Kimi 额度数据",
            updatedAt: resolvedDate,
            updatedAtText: updatedText,
            isCached: resolvedCached,
            sourceLabel: "agent-quotas"
        )
    }

    public static func makeBalanceOnlySnapshot(
        account: EdgeMultiHomeAccountEntry,
        balanceText: String,
        planLabel: String? = nil,
        updatedAt: Date? = Date(),
        isCached: Bool = false,
        sourceLabel: String? = nil
    ) -> EdgeAccountQuotaSnapshot {
        EdgeAccountQuotaSnapshot(
            accountID: account.id,
            providerKey: account.providerKey,
            state: .balanceOnly,
            windows: [],
            balanceText: balanceText,
            planLabel: planLabel,
            updatedAt: updatedAt,
            isCached: isCached,
            sourceLabel: sourceLabel
        )
    }

    private static func unlinkedExplanation(for providerKey: String) -> String {
        switch providerKey {
        case "opencode":
            return "未确认本地目录与上游渠道的账号归属"
        default:
            return "未确认该目录与上游额度的归属关系"
        }
    }

    private static func normalizedAgentQuotaShortLabel(_ raw: String) -> String {
        let lower = raw.lowercased()
        if lower == "7 天" || lower == "7d" || lower == "7 days" || lower == "weekly" {
            return "周额度"
        }
        if lower == "5h" || lower == "5 hours" || lower == "5 小时" {
            return "5 小时"
        }
        return raw
    }

    private static func normalizedPlanLabel(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, clean.lowercased() != "unknown" else { return nil }
        return clean.replacingOccurrences(of: "_", with: " ").uppercased()
    }

    private static func isAuthLikeMessage(_ text: String) -> Bool {
        let low = text.lowercased()
        let markers = [
            "401", "unauthorized", "sign in", "log in", "login",
            "authentication required", "missing auth", "token", "expired",
        ]
        return markers.contains { low.contains($0) }
    }

    private static func conciseErrorLine(from raw: String) -> String? {
        let lines = raw
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard let first = lines.first else { return nil }
        return String(first.prefix(96))
    }

    private static func formatNumericBalance(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        if clean.hasPrefix("$") || clean.hasPrefix("¥") || clean.hasPrefix("€") || clean.hasPrefix("£") {
            return clean
        }
        guard let value = Double(clean), value.isFinite else {
            return clean
        }
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = 2
        if let formatted = formatter.string(from: NSNumber(value: value)) {
            return "\(formatted) Credits"
        }
        return clean
    }
}

// MARK: - Live Process & Cache Fetchers

public enum EdgeAccountQuotaFetcher {
    public static let maxCachedSnapshotBytes = 2_097_152

    public static func resolveHarvisBinaryPath(
        homeURL: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> String? {
        let fm = FileManager.default
        let candidates = [
            homeURL.appendingPathComponent(".harvis/bin/harvis").path,
            homeURL.appendingPathComponent("Applications/HarvisBar.app/Contents/Resources/HarvisPlugin/scripts/harvis").path,
            "/Applications/HarvisBar.app/Contents/Resources/HarvisPlugin/scripts/harvis",
        ]
        return candidates.first { fm.isExecutableFile(atPath: $0) }
    }

    public static func resolveCodexHomePath(for account: EdgeMultiHomeAccountEntry) -> String {
        if account.usesCodexHomeEnv {
            return account.accountPath
        }
        return URL(fileURLWithPath: account.accountPath, isDirectory: true)
            .appendingPathComponent(".codex", isDirectory: true)
            .path
    }

    public static func resolveAgyBinaryPath(
        preferredPath: String? = nil,
        homeURL: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> String? {
        let fm = FileManager.default
        var candidates: [String] = []
        if let preferredPath, !preferredPath.isEmpty {
            candidates.append(preferredPath)
        }
        candidates.append(contentsOf: [
            homeURL.appendingPathComponent(".local/bin/agy").path,
            "/opt/homebrew/bin/agy",
            "/usr/local/bin/agy",
            "/Applications/Gemini.app/Contents/Helpers/agy",
            homeURL.appendingPathComponent("Applications/Gemini.app/Contents/Helpers/agy").path,
        ])
        return candidates.first { fm.isExecutableFile(atPath: $0) }
    }

    public static func fetchCodexQuota(
        account: EdgeMultiHomeAccountEntry,
        harvisPath: String? = nil,
        timeoutSeconds: TimeInterval = 12
    ) async -> EdgeAccountQuotaSnapshot {
        guard let bin = harvisPath ?? resolveHarvisBinaryPath() else {
            return EdgeAccountQuotaSnapshot(
                accountID: account.id,
                providerKey: account.providerKey,
                state: .unavailable,
                statusMessage: "未检测到 Harvis Codex 桥接入口",
                updatedAt: Date()
            )
        }

        let codexHome = resolveCodexHomePath(for: account)
        let result = await runBoundedProcess(
            executableURL: URL(fileURLWithPath: bin),
            arguments: ["codex", "quota", "--home", codexHome],
            environment: baseEnvironmentWithProxy(homePath: FileManager.default.homeDirectoryForCurrentUser.path),
            currentDirectoryURL: URL(fileURLWithPath: account.accountPath, isDirectory: true),
            timeoutSeconds: timeoutSeconds,
            abortMarkers: []
        )

        if result.timedOut {
            return EdgeAccountQuotaSnapshot(
                accountID: account.id,
                providerKey: account.providerKey,
                state: .failed,
                statusMessage: "读取 Codex 额度超时",
                updatedAt: Date(),
                sourceLabel: "Harvis Codex"
            )
        }

        if result.terminationStatus != 0 {
            let stdout = String(data: result.stdout, encoding: .utf8) ?? ""
            let stderr = String(data: result.stderr, encoding: .utf8) ?? ""
            return EdgeAccountQuotaParser.classifyCodexCLIError(
                stderr: stderr,
                stdout: stdout,
                account: account
            )
        }

        return EdgeAccountQuotaParser.parseCodexQuota(data: result.stdout, account: account)
    }

    public static func fetchGoogleQuota(
        account: EdgeMultiHomeAccountEntry,
        agyExecutablePath: String? = nil,
        timeoutSeconds: TimeInterval = 15
    ) async -> EdgeAccountQuotaSnapshot {
        let acctURL = URL(fileURLWithPath: account.accountPath, isDirectory: true)
        let hasValidTokenFile = hasValidConsumerOAuthToken(homeURL: acctURL)

        if !account.isDefault && !hasValidTokenFile && !hasInitializedGoogleCLIOrKeychain(homeURL: acctURL) {
            return EdgeAccountQuotaSnapshot(
                accountID: account.id,
                providerKey: account.providerKey,
                state: .needsLogin,
                statusMessage: "此 Google 隔离目录尚未登录",
                updatedAt: Date(),
                sourceLabel: "AGY CLI"
            )
        }

        guard let bin = resolveAgyBinaryPath(preferredPath: agyExecutablePath) else {
            return EdgeAccountQuotaSnapshot(
                accountID: account.id,
                providerKey: account.providerKey,
                state: .unavailable,
                statusMessage: "未检测到 agy 命令行工具",
                updatedAt: Date()
            )
        }

        var env = baseEnvironmentWithProxy(homePath: acctURL.path)
        env["CFFIXED_USER_HOME"] = acctURL.path
        env["AGY_CLI_DISABLE_AUTO_UPDATE"] = "true"
        env["BROWSER"] = "/usr/bin/false"
        if hasValidTokenFile {
            env["SSH_CONNECTION"] = "127.0.0.1 1234 127.0.0.1 22"
        } else {
            env.removeValue(forKey: "SSH_CONNECTION")
        }

        let workDir = acctURL.appendingPathComponent("Library/Caches/EdgeDeck/agy-quota", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: workDir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )

        let result = await runBoundedProcess(
            executableURL: URL(fileURLWithPath: bin),
            arguments: ["-p", "/usage", "--output-format", "json", "--print-timeout", "12s", "--log-file", "/dev/null"],
            environment: env,
            currentDirectoryURL: workDir,
            timeoutSeconds: timeoutSeconds,
            abortMarkers: ["Authentication required", "Please visit the URL to log in"]
        )

        if result.abortedOnAuthPrompt {
            return EdgeAccountQuotaSnapshot(
                accountID: account.id,
                providerKey: account.providerKey,
                state: .needsLogin,
                statusMessage: "需要重新登录此 Google 账号",
                updatedAt: Date(),
                sourceLabel: "AGY CLI"
            )
        }

        if result.timedOut {
            return EdgeAccountQuotaSnapshot(
                accountID: account.id,
                providerKey: account.providerKey,
                state: .failed,
                statusMessage: "读取 Google 额度超时",
                updatedAt: Date(),
                sourceLabel: "AGY CLI"
            )
        }

        guard result.terminationStatus == 0 else {
            return EdgeAccountQuotaSnapshot(
                accountID: account.id,
                providerKey: account.providerKey,
                state: .failed,
                statusMessage: "AGY CLI 额度读取失败（退出码 \(result.terminationStatus)）",
                updatedAt: Date(),
                sourceLabel: "AGY CLI"
            )
        }

        return EdgeAccountQuotaParser.parseGoogleAGYUsage(data: result.stdout, account: account)
    }

    public static func readCachedAgentQuotasData(
        homeURL: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> Data? {
        let candidates = [
            homeURL.appendingPathComponent("Library/Application Support/EdgeDeck/Extensions/agent-quotas/cache/last-snapshot.json"),
            homeURL.appendingPathComponent("Library/Application Support/HarvisBar/Extensions/agent-quotas/cache/last-snapshot.json"),
        ]

        var freshest: (date: Date, data: Data)?
        for url in candidates {
            guard let values = try? url.resourceValues(
                forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
            ) else {
                continue
            }
            guard values.isSymbolicLink != true,
                  values.isRegularFile == true,
                  let size = values.fileSize,
                  size > 0,
                  size <= maxCachedSnapshotBytes,
                  let data = try? Data(contentsOf: url) else {
                continue
            }
            let modDate = values.contentModificationDate ?? .distantPast
            if freshest == nil || modDate > freshest!.date {
                freshest = (modDate, data)
            }
        }
        return freshest?.data
    }

    private static func hasValidConsumerOAuthToken(homeURL: URL) -> Bool {
        let file = homeURL.appendingPathComponent(".gemini/antigravity-cli/antigravity-oauth-token")
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: file.path),
              attrs[.type] as? FileAttributeType == .typeRegular,
              (attrs[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
              let size = attrs[.size] as? NSNumber, size.intValue > 0, size.intValue <= 1_048_576,
              let perms = attrs[.posixPermissions] as? NSNumber, (perms.intValue & 0o077) == 0,
              var data = try? Data(contentsOf: file) else {
            return false
        }
        defer { data.resetBytes(in: data.startIndex..<data.endIndex) }
        struct Token: Decodable {
            let auth_method: String?
            let id_token_email: String?
        }
        guard let decoded = try? JSONDecoder().decode(Token.self, from: data),
              decoded.auth_method == "consumer",
              let email = decoded.id_token_email,
              email.contains("@"),
              email.count <= 320 else {
            return false
        }
        return true
    }

    private static func hasInitializedGoogleCLIOrKeychain(homeURL: URL) -> Bool {
        let fm = FileManager.default
        let cliRoot = homeURL.appendingPathComponent(".gemini/antigravity-cli", isDirectory: true)
        if fm.fileExists(atPath: cliRoot.path) {
            return true
        }
        if fm.fileExists(atPath: homeURL.appendingPathComponent("Library/Keychains/login.keychain-db").path) {
            return true
        }
        return false
    }

    private static func baseEnvironmentWithProxy(homePath: String) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["HOME"] = homePath
        for (prefix, key) in [("HTTP", "http_proxy"), ("HTTPS", "https_proxy")] {
            if let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any],
               (settings[prefix + "Enable"] as? NSNumber)?.boolValue == true,
               let host = settings[prefix + "Proxy"] as? String,
               let port = settings[prefix + "Port"] as? NSNumber,
               port.intValue > 0, port.intValue <= 65535 {
                var comp = URLComponents()
                comp.scheme = "http"
                comp.host = host
                comp.port = port.intValue
                if let urlStr = comp.url?.absoluteString {
                    env[key] = urlStr
                    env[key.uppercased()] = urlStr
                }
            }
        }
        return env
    }

    private struct BoundedProcessOutput: Sendable {
        let terminationStatus: Int32
        let stdout: Data
        let stderr: Data
        let timedOut: Bool
        let abortedOnAuthPrompt: Bool
    }

    private final class StreamBox: @unchecked Sendable {
        private let lock = NSLock()
        private let limit: Int
        private let abortMarkers: [String]
        private var stdoutData = Data()
        private var stderrData = Data()
        private var abortedAuth = false

        init(limit: Int, abortMarkers: [String]) {
            self.limit = limit
            self.abortMarkers = abortMarkers
        }

        func appendStdout(_ chunk: Data) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            append(chunk, to: &stdoutData)
            return checkAuthMarkers(in: stdoutData)
        }

        func appendStderr(_ chunk: Data) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            append(chunk, to: &stderrData)
            return checkAuthMarkers(in: stderrData)
        }

        func snapshot() -> (stdout: Data, stderr: Data, abortedAuth: Bool) {
            lock.lock()
            defer { lock.unlock() }
            return (stdoutData, stderrData, abortedAuth)
        }

        private func append(_ chunk: Data, to buffer: inout Data) {
            let remaining = limit - buffer.count
            guard remaining > 0 else { return }
            if chunk.count <= remaining {
                buffer.append(chunk)
            } else {
                buffer.append(chunk.prefix(remaining))
            }
        }

        private func checkAuthMarkers(in buffer: Data) -> Bool {
            guard !abortMarkers.isEmpty,
                  let text = String(data: buffer, encoding: .utf8) else {
                return false
            }
            for marker in abortMarkers where text.contains(marker) {
                abortedAuth = true
                return true
            }
            return false
        }
    }

    private final class CancelFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false

        func cancel() {
            lock.lock()
            cancelled = true
            lock.unlock()
        }

        var isCancelled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return cancelled
        }
    }

    private static func runBoundedProcess(
        executableURL: URL,
        arguments: [String],
        environment: [String: String],
        currentDirectoryURL: URL,
        timeoutSeconds: TimeInterval,
        abortMarkers: [String]
    ) async -> BoundedProcessOutput {
        let cancelFlag = CancelFlag()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    let output = runBoundedProcessSync(
                        executableURL: executableURL,
                        arguments: arguments,
                        environment: environment,
                        currentDirectoryURL: currentDirectoryURL,
                        timeoutSeconds: timeoutSeconds,
                        abortMarkers: abortMarkers,
                        cancelFlag: cancelFlag
                    )
                    continuation.resume(returning: output)
                }
            }
        } onCancel: {
            cancelFlag.cancel()
        }
    }

    private static func runBoundedProcessSync(
        executableURL: URL,
        arguments: [String],
        environment: [String: String],
        currentDirectoryURL: URL,
        timeoutSeconds: TimeInterval,
        abortMarkers: [String],
        cancelFlag: CancelFlag
    ) -> BoundedProcessOutput {
        let process = Process()
        process.executableURL = executableURL
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = currentDirectoryURL

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        do {
            try process.run()
        } catch {
            stdoutPipe.fileHandleForWriting.closeFile()
            stderrPipe.fileHandleForWriting.closeFile()
            return BoundedProcessOutput(
                terminationStatus: -1,
                stdout: Data(),
                stderr: Data(error.localizedDescription.utf8),
                timedOut: false,
                abortedOnAuthPrompt: false
            )
        }

        let box = StreamBox(limit: 1_048_576, abortMarkers: abortMarkers)
        let group = DispatchGroup()

        let stdoutHandle = stdoutPipe.fileHandleForReading
        let stderrHandle = stderrPipe.fileHandleForReading

        group.enter()
        DispatchQueue.global(qos: .utility).async {
            defer { group.leave() }
            while true {
                let chunk = stdoutHandle.availableData
                if chunk.isEmpty { break }
                if box.appendStdout(chunk), process.isRunning {
                    process.terminate()
                }
            }
            try? stdoutHandle.close()
        }

        group.enter()
        DispatchQueue.global(qos: .utility).async {
            defer { group.leave() }
            while true {
                let chunk = stderrHandle.availableData
                if chunk.isEmpty { break }
                if box.appendStderr(chunk), process.isRunning {
                    process.terminate()
                }
            }
            try? stderrHandle.close()
        }

        let deadline = Date().addingTimeInterval(timeoutSeconds)
        var timedOut = false
        while process.isRunning {
            if cancelFlag.isCancelled {
                process.terminate()
                break
            }
            if Date() >= deadline {
                timedOut = true
                process.terminate()
                break
            }
            Thread.sleep(forTimeInterval: 0.05)
        }

        if process.isRunning {
            Thread.sleep(forTimeInterval: 0.15)
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
            }
        }
        process.waitUntilExit()
        _ = group.wait(timeout: .now() + 1.5)

        let captured = box.snapshot()
        return BoundedProcessOutput(
            terminationStatus: process.terminationStatus,
            stdout: captured.stdout,
            stderr: captured.stderr,
            timedOut: timedOut,
            abortedOnAuthPrompt: captured.abortedAuth
        )
    }
}

// MARK: - Observable Store with Coalescing & TTL Cache

@MainActor
public final class EdgeAccountQuotaStore: ObservableObject {
    public typealias AccountFetcher = @Sendable (EdgeMultiHomeAccountEntry, String?) async -> EdgeAccountQuotaSnapshot
    public typealias CachedSnapshotReader = @Sendable () -> Data?
    public typealias AgentQuotasLiveFetcher = @MainActor (_ force: Bool) async -> Data?

    @Published public private(set) var snapshots: [String: EdgeAccountQuotaSnapshot]
    @Published public private(set) var loadingAccountIDs: Set<String> = []

    public let freshTTL: TimeInterval

    private let codexFetcher: AccountFetcher
    private let googleFetcher: AccountFetcher
    private let cachedAgentQuotasReader: CachedSnapshotReader
    private var inFlightTasks: [String: Task<EdgeAccountQuotaSnapshot, Never>] = [:]
    private var inFlightAgentQuotasTask: Task<Data?, Never>?
    private var lastFetchedDates: [String: Date] = [:]

    public init(
        freshTTL: TimeInterval = 60,
        codexFetcher: @escaping AccountFetcher = { account, _ in
            await EdgeAccountQuotaFetcher.fetchCodexQuota(account: account)
        },
        googleFetcher: @escaping AccountFetcher = { account, cliPath in
            await EdgeAccountQuotaFetcher.fetchGoogleQuota(account: account, agyExecutablePath: cliPath)
        },
        cachedAgentQuotasReader: @escaping CachedSnapshotReader = {
            EdgeAccountQuotaFetcher.readCachedAgentQuotasData()
        },
        initialSnapshots: [String: EdgeAccountQuotaSnapshot] = [:]
    ) {
        self.freshTTL = freshTTL
        self.codexFetcher = codexFetcher
        self.googleFetcher = googleFetcher
        self.cachedAgentQuotasReader = cachedAgentQuotasReader
        self.snapshots = initialSnapshots
        for (id, snap) in initialSnapshots {
            if let ts = snap.updatedAt {
                self.lastFetchedDates[id] = ts
            }
        }
    }

    public func snapshot(for accountID: String) -> EdgeAccountQuotaSnapshot? {
        snapshots[accountID]
    }

    public func isLoading(_ accountID: String) -> Bool {
        loadingAccountIDs.contains(accountID)
    }

    @discardableResult
    public func loadIfNeeded(
        for account: EdgeMultiHomeAccountEntry,
        provider: EdgeMultiHomeProviderGroup,
        force: Bool = false,
        agentQuotasFetcher: AgentQuotasLiveFetcher? = nil
    ) async -> EdgeAccountQuotaSnapshot {
        let accountID = account.id

        if !force,
           let existing = snapshots[accountID],
           existing.hasDisplayableData,
           let lastAt = lastFetchedDates[accountID],
           Date().timeIntervalSince(lastAt) < freshTTL {
            return existing
        }

        if let existingTask = inFlightTasks[accountID] {
            return await existingTask.value
        }

        let previousDisplayable = snapshots[accountID].flatMap { $0.hasDisplayableData ? $0 : nil }
        loadingAccountIDs.insert(accountID)

        let task = Task<EdgeAccountQuotaSnapshot, Never> { @MainActor [weak self] in
            guard let self else {
                return EdgeAccountQuotaSnapshot(
                    accountID: accountID,
                    providerKey: account.providerKey,
                    state: .unavailable,
                    statusMessage: "暂缺数据"
                )
            }

            let fetched = await self.performFetch(
                account: account,
                provider: provider,
                force: force,
                agentQuotasFetcher: agentQuotasFetcher
            )

            let finalSnapshot: EdgeAccountQuotaSnapshot
            if fetched.state == .failed, let cached = previousDisplayable {
                finalSnapshot = cached.markedAsCached()
            } else {
                finalSnapshot = fetched
                if fetched.hasDisplayableData || fetched.state == .needsLogin || fetched.state == .unlinked {
                    self.lastFetchedDates[accountID] = Date()
                }
            }

            self.snapshots[accountID] = finalSnapshot
            self.loadingAccountIDs.remove(accountID)
            self.inFlightTasks.removeValue(forKey: accountID)
            return finalSnapshot
        }

        inFlightTasks[accountID] = task
        return await task.value
    }

    private func performFetch(
        account: EdgeMultiHomeAccountEntry,
        provider: EdgeMultiHomeProviderGroup,
        force: Bool,
        agentQuotasFetcher: AgentQuotasLiveFetcher?
    ) async -> EdgeAccountQuotaSnapshot {
        switch account.providerKey {
        case "codex":
            return await codexFetcher(account, nil)
        case "google":
            return await googleFetcher(account, provider.cliExecutablePath)
        case "kimi":
            guard account.isDefault else {
                return EdgeAccountQuotaParser.parseAgentQuotasSnapshot(
                    data: Data(),
                    account: account,
                    isCached: false
                )
            }
            if let liveData = await fetchCoalescedAgentQuotas(force: force, fetcher: agentQuotasFetcher) {
                return EdgeAccountQuotaParser.parseAgentQuotasSnapshot(
                    data: liveData,
                    account: account,
                    isCached: false
                )
            }
            if let cachedData = cachedAgentQuotasReader() {
                return EdgeAccountQuotaParser.parseAgentQuotasSnapshot(
                    data: cachedData,
                    account: account,
                    isCached: true
                )
            }
            return EdgeAccountQuotaSnapshot(
                accountID: account.id,
                providerKey: account.providerKey,
                state: .unavailable,
                statusMessage: "尚未读取到 Kimi 额度快照（请确认已启用 agent-quotas 扩展）",
                updatedAt: Date()
            )
        case "claude":
            return EdgeAccountQuotaSnapshot(
                accountID: account.id,
                providerKey: account.providerKey,
                state: .unavailable,
                statusMessage: "暂缺 Claude 账号额度数据源",
                updatedAt: Date()
            )
        default:
            return EdgeAccountQuotaSnapshot(
                accountID: account.id,
                providerKey: account.providerKey,
                state: .unlinked,
                statusMessage: account.providerKey == "opencode"
                    ? "未确认本地目录与上游渠道的账号归属"
                    : "未确认该目录与上游额度的归属关系",
                updatedAt: Date()
            )
        }
    }

    private func fetchCoalescedAgentQuotas(
        force: Bool,
        fetcher: AgentQuotasLiveFetcher?
    ) async -> Data? {
        guard let fetcher else { return nil }
        if !force, let active = inFlightAgentQuotasTask {
            return await active.value
        }
        if force, let active = inFlightAgentQuotasTask {
            _ = await active.value
        }
        let task = Task<Data?, Never> { @MainActor in
            await fetcher(force)
        }
        inFlightAgentQuotasTask = task
        let result = await task.value
        inFlightAgentQuotasTask = nil
        return result
    }
}
