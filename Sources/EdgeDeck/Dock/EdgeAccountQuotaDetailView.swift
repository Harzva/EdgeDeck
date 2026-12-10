import EdgeDeckCore
import SwiftUI

public enum EdgeAccountQuotaRingPalette {
    public struct RGBAColor: Equatable, Sendable {
        public let r: Double
        public let g: Double
        public let b: Double

        public var swiftUIColor: Color {
            Color(red: r, green: g, blue: b)
        }
    }

    public static func healthyColor(
        index: Int,
        accountHue: Double?,
        isDark: Bool
    ) -> Color {
        if index == 0, let hue = accountHue, isSafeHealthyHue(hue) {
            return Color(
                hue: hue,
                saturation: isDark ? 0.64 : 0.78,
                brightness: isDark ? 0.96 : 0.64
            )
        }

        switch index % 3 {
        case 0:
            // Cobalt Blue (#3B82F6 dark / #2563EB light)
            return isDark
                ? Color(red: 0.231, green: 0.510, blue: 0.965)
                : Color(red: 0.145, green: 0.388, blue: 0.922)
        case 1:
            // Twilight Purple (#8B5CF6 dark / #7C3AED light)
            return isDark
                ? Color(red: 0.545, green: 0.361, blue: 0.965)
                : Color(red: 0.486, green: 0.227, blue: 0.929)
        default:
            // Indigo (#6366F1 dark / #4F46E5 light)
            return isDark
                ? Color(red: 0.388, green: 0.400, blue: 0.945)
                : Color(red: 0.310, green: 0.275, blue: 0.898)
        }
    }

    public static func color(
        for window: EdgeAccountQuotaWindow,
        index: Int,
        accountHue: Double?,
        tokens: EdgeSkinTokens
    ) -> Color {
        if window.isDisabled || window.remainingPercent == nil {
            return tokens.tertiaryText
        }
        guard let rem = window.remainingPercent else {
            return tokens.tertiaryText
        }
        if rem <= 5 {
            // Rose Coral (#EF4444 dark / #DC2626 light) for critical low <= 5% or 0%
            return tokens.isDark
                ? Color(red: 0.937, green: 0.267, blue: 0.267)
                : Color(red: 0.863, green: 0.149, blue: 0.149)
        }
        if rem <= 20 {
            // Amber Orange (#F59E0B dark / #D97706 light) for warning <= 20%
            return amberWarningColor(isDark: tokens.isDark)
        }
        return healthyColor(index: index, accountHue: accountHue, isDark: tokens.isDark)
    }

    public static func trackColor(isDark: Bool) -> Color {
        isDark ? Color.white.opacity(0.11) : Color.black.opacity(0.09)
    }

    public static func amberWarningColor(isDark: Bool) -> Color {
        isDark
            ? Color(red: 0.961, green: 0.620, blue: 0.043)
            : Color(red: 0.851, green: 0.467, blue: 0.024)
    }

    /// Safe cool non-green / non-amber / non-red band (cobalt → indigo → twilight purple).
    public static func isSafeHealthyHue(_ hue: Double) -> Bool {
        hue >= 0.56 && hue <= 0.78
    }

    public static func isNonGreenHue(_ hue: Double) -> Bool {
        isSafeHealthyHue(hue)
    }
}

@MainActor
public struct EdgeAccountQuotaDetailView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    public let accountName: String
    public let snapshot: EdgeAccountQuotaSnapshot?
    public let isLoading: Bool
    public let accountHue: Double?
    public let isPinned: Bool
    public let isAutoExpanded: Bool
    public let finderPathHint: String?
    public let onTogglePin: (@MainActor () -> Void)?
    public let onRevealInFinder: (@MainActor () -> Void)?
    public let onRefresh: @MainActor () -> Void

    @State private var hoveredWindowID: String?
    @State private var selectedWindowID: String?
    @FocusState private var focusedWindowID: String?

    private static let ringColumns = [
        GridItem(.adaptive(minimum: 68, maximum: 82), spacing: 6, alignment: .top),
    ]

    public init(
        accountName: String,
        snapshot: EdgeAccountQuotaSnapshot?,
        isLoading: Bool,
        accountHue: Double?,
        isPinned: Bool = false,
        isAutoExpanded: Bool = false,
        finderPathHint: String? = nil,
        onTogglePin: (@MainActor () -> Void)? = nil,
        onRevealInFinder: (@MainActor () -> Void)? = nil,
        onRefresh: @escaping @MainActor () -> Void
    ) {
        self.accountName = accountName
        self.snapshot = snapshot
        self.isLoading = isLoading
        self.accountHue = accountHue
        self.isPinned = isPinned
        self.isAutoExpanded = isAutoExpanded
        self.finderPathHint = finderPathHint
        self.onTogglePin = onTogglePin
        self.onRevealInFinder = onRevealInFinder
        self.onRefresh = onRefresh
    }

    private var tokens: EdgeSkinTokens {
        EdgeChromePalette.tokens(for: appearanceMode, activeSkin: activeSkin, colorScheme: colorScheme)
    }

    private var resolvedState: EdgeAccountQuotaState {
        if isLoading && (snapshot == nil || snapshot?.hasDisplayableData == false) {
            return .loading
        }
        return snapshot?.state ?? (isLoading ? .loading : .unavailable)
    }

    private func resolveActiveWindow(focusedID: String?) -> (window: EdgeAccountQuotaWindow, index: Int)? {
        guard let windows = snapshot?.windows, !windows.isEmpty else { return nil }
        let targetID = hoveredWindowID ?? focusedID ?? selectedWindowID
        guard let targetID,
              let idx = windows.firstIndex(where: { $0.id == targetID }) else {
            return nil
        }
        return (windows[idx], idx)
    }

    private var liveUpdatedDisplayText: String? {
        if let date = snapshot?.updatedAt {
            let diff = abs(Date().timeIntervalSince(date))
            if diff < 86_400, let rel = EdgeAccountQuotaParser.formatRelativeUpdatedAt(date) {
                return rel
            }
        }
        return snapshot?.updatedAtText
    }

    public var body: some View {
        let currentFocusID = focusedWindowID
        let focusBinding = $focusedWindowID
        VStack(alignment: .leading, spacing: 6) {
            headerRow

            switch resolvedState {
            case .loading:
                loadingRow
            case .loaded:
                loadedRingsSection(focusedID: currentFocusID, focusBinding: focusBinding)
            case .balanceOnly:
                balanceOnlyRow
            case .needsLogin:
                statusPlaceholderRow(
                    title: "需登录",
                    detail: snapshot?.statusMessage ?? "请先登录该账号后刷新",
                    showRetry: false
                )
            case .unlinked:
                statusPlaceholderRow(
                    title: "账号额度未关联",
                    detail: snapshot?.statusMessage ?? snapshot?.footnoteText ?? "暂无法将外部额度精确归属到此目录",
                    showRetry: false
                )
            case .failed:
                statusPlaceholderRow(
                    title: "读取失败",
                    detail: snapshot?.statusMessage ?? "无法读取该账号额度",
                    showRetry: true
                )
            case .idle, .unavailable:
                statusPlaceholderRow(
                    title: "暂缺数据",
                    detail: snapshot?.statusMessage ?? "暂无可用额度信息",
                    showRetry: false
                )
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("edgedeck.dock.accountquota.\(accountName)")
    }

    private var headerRow: some View {
        let cobalt = EdgeAccountQuotaRingPalette.healthyColor(index: 0, accountHue: accountHue, isDark: tokens.isDark)
        let indigo = EdgeAccountQuotaRingPalette.healthyColor(index: 2, accountHue: nil, isDark: tokens.isDark)
        let amber = EdgeAccountQuotaRingPalette.amberWarningColor(isDark: tokens.isDark)
        let cachedLabel: String? = {
            guard snapshot?.isCached == true else { return nil }
            if let hhmm = snapshot?.updatedAtText, !hhmm.isEmpty {
                return "缓存 · \(hhmm)"
            }
            return "缓存"
        }()

        return HStack(spacing: 4) {
            Text("剩余额度")
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(tokens.secondaryText)
                .lineLimit(1)

            if let plan = snapshot?.planLabel, !plan.isEmpty {
                Text(plan)
                    .font(.system(size: 8, weight: .bold, design: .rounded))
                    .foregroundStyle(cobalt)
                    .lineLimit(1)
                    .padding(.horizontal, 4.5)
                    .padding(.vertical, 1)
                    .background(
                        Capsule(style: .continuous)
                            .fill(cobalt.opacity(tokens.isDark ? 0.16 : 0.11))
                    )
            }

            if !isPinned && isAutoExpanded {
                Text("智能")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(indigo)
                    .lineLimit(1)
                    .padding(.horizontal, 4.5)
                    .padding(.vertical, 1)
                    .background(
                        Capsule(style: .continuous)
                            .fill(indigo.opacity(tokens.isDark ? 0.16 : 0.10))
                    )
                    .help("由自适应注意力引擎根据运行状态、近 7 天频次或低余量自动展开；点击右侧图钉可永久固定")
            }

            Spacer(minLength: 4)

            if let cachedLabel {
                Text(cachedLabel)
                    .font(.system(size: 8.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(amber)
                    .lineLimit(1)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(
                        Capsule(style: .continuous)
                            .fill(amber.opacity(tokens.isDark ? 0.16 : 0.11))
                    )
            } else if let updated = liveUpdatedDisplayText, !updated.isEmpty {
                Text(updated)
                    .font(.system(size: 9, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(tokens.tertiaryText)
                    .lineLimit(1)
            }

            if let onTogglePin {
                Button(action: onTogglePin) {
                    Image(systemName: isPinned ? "pin.fill" : "pin")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(isPinned ? cobalt : tokens.tertiaryText)
                        .frame(width: 18, height: 18)
                        .background(
                            RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                                .fill(isPinned ? cobalt.opacity(tokens.isDark ? 0.18 : 0.12) : .clear)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(isPinned
                    ? "已固定此账号额度（跨重启常驻并置顶），点击取消固定"
                    : "固定此账号额度：跨重启自动展开并在提供方内自动置顶")
                .accessibilityLabel(isPinned ? "取消固定 \(accountName) 额度" : "固定 \(accountName) 额度")
                .accessibilityIdentifier("edgedeck.dock.accountquota.pin.\(accountName)")
            }

            if let onRevealInFinder {
                Button(action: onRevealInFinder) {
                    Image(systemName: "folder")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(tokens.tertiaryText)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(finderPathHint.map { "在访达中打开账号目录：\($0)" } ?? "在访达中打开账号目录")
                .accessibilityLabel("在访达中打开 \(accountName) 目录")
                .accessibilityIdentifier("edgedeck.dock.accountquota.finder.\(accountName)")
            }

            Button(action: onRefresh) {
                Group {
                    if isLoading {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.72)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(tokens.tertiaryText)
                    }
                }
                .frame(width: 18, height: 18)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isLoading)
            .help("刷新此账号额度")
            .accessibilityLabel("刷新 \(accountName) 额度")
        }
    }

    @ViewBuilder
    private func loadedRingsSection(
        focusedID: String?,
        focusBinding: FocusState<String?>.Binding
    ) -> some View {
        let windows = snapshot?.windows ?? []
        LazyVGrid(columns: Self.ringColumns, alignment: .leading, spacing: 8) {
            ForEach(Array(windows.enumerated()), id: \.element.id) { index, window in
                ringCell(window: window, index: index, focusedID: focusedID, focusBinding: focusBinding)
            }
        }
        .frame(maxWidth: 258, alignment: .leading)

        if let active = resolveActiveWindow(focusedID: focusedID) {
            interactiveDetailStrip(window: active.window, index: active.index)
        } else if let footnote = snapshot?.footnoteText, !footnote.isEmpty {
            Text(footnote)
                .font(.system(size: 8.5, weight: .regular))
                .foregroundStyle(tokens.tertiaryText)
                .lineLimit(1)
        }
    }

    private func ringCell(
        window: EdgeAccountQuotaWindow,
        index: Int,
        focusedID: String?,
        focusBinding: FocusState<String?>.Binding
    ) -> some View {
        let ringColor = EdgeAccountQuotaRingPalette.color(
            for: window,
            index: index,
            accountHue: accountHue,
            tokens: tokens
        )
        let trackColor = EdgeAccountQuotaRingPalette.trackColor(isDark: tokens.isDark)
        let pctText = window.isDisabled ? "—" : EdgeAccountQuotaParser.formatRemainingPercent(window.remainingPercent)
        let progress: Double = {
            guard !window.isDisabled, let pct = window.remainingPercent, pct > 0 else { return 0.0 }
            return min(max(pct / 100.0, 0.03), 1.0)
        }()
        let isExhausted = !window.isDisabled && (window.remainingPercent ?? 1) <= 0
        let isFocusedOrSelected = hoveredWindowID == window.id
            || focusedID == window.id
            || selectedWindowID == window.id

        let tooltipParts: [String] = [
            window.fullTitle,
            "剩余 \(pctText)",
            window.resetSummaryText.map { "重置：\($0)" },
            snapshot?.updatedAtText.map { "更新 \($0)" },
        ].compactMap { $0 }

        return Button {
            if selectedWindowID == window.id {
                selectedWindowID = nil
            } else {
                selectedWindowID = window.id
            }
        } label: {
            VStack(spacing: 3) {
                ZStack {
                    Circle()
                        .stroke(
                            isExhausted ? ringColor.opacity(tokens.isDark ? 0.28 : 0.22) : trackColor,
                            lineWidth: 2.8
                        )

                    if progress > 0 {
                        Circle()
                            .trim(from: 0, to: progress)
                            .stroke(
                                ringColor,
                                style: StrokeStyle(lineWidth: 2.8, lineCap: .round)
                            )
                            .rotationEffect(.degrees(-90))
                    } else if isExhausted {
                        Circle()
                            .strokeBorder(ringColor.opacity(0.45), lineWidth: 0.75)
                    }

                    Text(pctText)
                        .font(.system(size: 9.5, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .minimumScaleFactor(0.75)
                        .lineLimit(1)
                        .foregroundStyle(
                            (window.isDisabled || window.remainingPercent == nil)
                                ? tokens.tertiaryText
                                : (isExhausted ? ringColor : tokens.primaryText)
                        )
                        .frame(width: 23.5)
                }
                .frame(width: 32, height: 32)

                Text(window.shortLabel)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(isFocusedOrSelected ? tokens.primaryText : tokens.secondaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 3)
            .padding(.vertical, 3.5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isFocusedOrSelected ? ringColor.opacity(tokens.isDark ? 0.12 : 0.08) : .clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(isFocusedOrSelected ? ringColor.opacity(0.45) : .clear, lineWidth: 0.75)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focused(focusBinding, equals: window.id)
        .onHover { hovering in
            if hovering {
                hoveredWindowID = window.id
            } else if hoveredWindowID == window.id {
                hoveredWindowID = nil
            }
        }
        .help(tooltipParts.joined(separator: " · "))
        .accessibilityLabel("\(accountName) \(window.fullTitle)")
        .accessibilityValue(Text("剩余 \(pctText)" + (window.resetSummaryText.map { "，\($0)" } ?? "")))
    }

    private func interactiveDetailStrip(window: EdgeAccountQuotaWindow, index: Int) -> some View {
        let dotColor = EdgeAccountQuotaRingPalette.color(
            for: window,
            index: index,
            accountHue: accountHue,
            tokens: tokens
        )
        let pctText = window.isDisabled ? "—" : EdgeAccountQuotaParser.formatRemainingPercent(window.remainingPercent)
        let resetText = window.resetSummaryText.map { "重置：\($0)" } ?? "重置时间暂缺"

        return VStack(alignment: .leading, spacing: 2.5) {
            HStack(spacing: 5) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 5, height: 5)
                    .accessibilityHidden(true)

                Text(window.fullTitle)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(tokens.primaryText)
                    .lineLimit(1)

                Spacer(minLength: 4)

                Text("剩余 \(pctText)")
                    .font(.system(size: 9.5, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(
                        (window.isDisabled || window.remainingPercent == nil) ? tokens.tertiaryText : dotColor
                    )
            }

            HStack(spacing: 6) {
                Text(resetText)
                    .font(.system(size: 8.5, weight: .regular))
                    .foregroundStyle(tokens.tertiaryText)
                    .lineLimit(1)

                if let amount = window.amountText, !amount.isEmpty {
                    Text(amount)
                        .font(.system(size: 8.5, weight: .medium, design: .rounded))
                        .foregroundStyle(tokens.secondaryText)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                if let updated = snapshot?.updatedAtText, !updated.isEmpty {
                    Text("更新 \(updated)")
                        .font(.system(size: 8.5, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(tokens.tertiaryText)
                        .lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(tokens.subtleSurface.opacity(tokens.isDark ? 0.78 : 0.92))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(tokens.effectiveHairline, lineWidth: 0.5)
        )
    }

    private var balanceOnlyRow: some View {
        let cobalt = EdgeAccountQuotaRingPalette.healthyColor(index: 0, accountHue: accountHue, isDark: tokens.isDark)
        let balanceValue = snapshot?.balanceText ?? "—"
        let updatedPart = liveUpdatedDisplayText

        return HStack(spacing: 5) {
            Text("可用余额")
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(tokens.secondaryText)

            Text(balanceValue)
                .font(.system(size: 10.5, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(cobalt)
                .lineLimit(1)

            if let updatedPart, !updatedPart.isEmpty {
                Text("· 更新于 \(updatedPart)")
                    .font(.system(size: 8.5, weight: .regular, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(tokens.tertiaryText)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4.5)
        .background(
            Capsule(style: .continuous)
                .fill(cobalt.opacity(tokens.isDark ? 0.14 : 0.09))
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(cobalt.opacity(tokens.isDark ? 0.30 : 0.22), lineWidth: 0.6)
        )
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 1)
    }

    private var loadingRow: some View {
        let trackColor = EdgeAccountQuotaRingPalette.trackColor(isDark: tokens.isDark)
        return HStack(spacing: 8) {
            ZStack {
                Circle()
                    .stroke(trackColor, lineWidth: 2.8)
                ProgressView()
                    .controlSize(.mini)
                    .scaleEffect(0.75)
            }
            .frame(width: 32, height: 32)

            VStack(alignment: .leading, spacing: 1.5) {
                Text("正在读取额度…")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(tokens.secondaryText)
                Text("正在连接本地数据源")
                    .font(.system(size: 9))
                    .foregroundStyle(tokens.tertiaryText)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
    }

    private func statusPlaceholderRow(
        title: String,
        detail: String,
        showRetry: Bool
    ) -> some View {
        let trackColor = EdgeAccountQuotaRingPalette.trackColor(isDark: tokens.isDark)
        let cleanedDetail = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedDetail = (cleanedDetail.isEmpty || cleanedDetail == title)
            ? "暂无法确认此目录与上游额度的归属关系"
            : cleanedDetail
        return HStack(spacing: 8) {
            ZStack {
                Circle()
                    .stroke(trackColor, style: StrokeStyle(lineWidth: 2.6, dash: [3, 2.5]))
                Text("—")
                    .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(tokens.tertiaryText)
            }
            .frame(width: 32, height: 32)

            VStack(alignment: .leading, spacing: 1.5) {
                Text(title)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(tokens.secondaryText)
                    .lineLimit(1)

                Text(resolvedDetail)
                    .font(.system(size: 9))
                    .foregroundStyle(tokens.tertiaryText)
                    .lineLimit(2)
            }

            Spacer(minLength: 4)

            if showRetry {
                Button(action: onRefresh) {
                    Text("重试")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(tokens.accent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            Capsule(style: .continuous)
                                .fill(tokens.accent.opacity(tokens.isDark ? 0.16 : 0.10))
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 2)
    }
}
