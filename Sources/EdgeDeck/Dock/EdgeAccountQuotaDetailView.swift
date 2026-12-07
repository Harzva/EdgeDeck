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
        if index == 0, let hue = accountHue, isNonGreenHue(hue) {
            return Color(
                hue: hue,
                saturation: isDark ? 0.62 : 0.78,
                brightness: isDark ? 0.98 : 0.64
            )
        }

        switch index {
        case 0:
            // Cobalt Blue
            return isDark
                ? Color(red: 0.36, green: 0.61, blue: 1.00)
                : Color(red: 0.15, green: 0.39, blue: 0.92)
        case 1:
            // Violet
            return isDark
                ? Color(red: 0.66, green: 0.55, blue: 0.98)
                : Color(red: 0.49, green: 0.23, blue: 0.93)
        case 2:
            // Warm Tangerine
            return isDark
                ? Color(red: 0.98, green: 0.60, blue: 0.25)
                : Color(red: 0.85, green: 0.43, blue: 0.04)
        default:
            // Indigo-Orchid
            return isDark
                ? Color(red: 0.79, green: 0.52, blue: 0.99)
                : Color(red: 0.60, green: 0.20, blue: 0.85)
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
        if rem <= 0 {
            // Coral-Red for real exhaustion (0%)
            return tokens.isDark
                ? Color(red: 0.96, green: 0.36, blue: 0.31)
                : Color(red: 0.84, green: 0.18, blue: 0.16)
        }
        if rem <= 25 {
            // Amber-Orange for low remaining quota
            return tokens.isDark
                ? Color(red: 0.97, green: 0.64, blue: 0.14)
                : Color(red: 0.82, green: 0.45, blue: 0.02)
        }
        return healthyColor(index: index, accountHue: accountHue, isDark: tokens.isDark)
    }

    public static func trackColor(isDark: Bool) -> Color {
        isDark ? Color.white.opacity(0.11) : Color.black.opacity(0.09)
    }

    public static func amberWarningColor(isDark: Bool) -> Color {
        isDark
            ? Color(red: 0.97, green: 0.64, blue: 0.14)
            : Color(red: 0.82, green: 0.45, blue: 0.02)
    }

    public static func isSafeHealthyHue(_ hue: Double) -> Bool {
        (hue >= 0.08 && hue <= 0.14) || (hue >= 0.55 && hue <= 0.84)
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
        onRefresh: @escaping @MainActor () -> Void
    ) {
        self.accountName = accountName
        self.snapshot = snapshot
        self.isLoading = isLoading
        self.accountHue = accountHue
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

    public var body: some View {
        let currentFocusID = focusedWindowID
        VStack(alignment: .leading, spacing: 6) {
            headerRow

            switch resolvedState {
            case .loading:
                loadingRow
            case .loaded:
                loadedRingsSection(focusedID: currentFocusID)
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
        let amber = EdgeAccountQuotaRingPalette.amberWarningColor(isDark: tokens.isDark)

        return HStack(spacing: 5) {
            Text("剩余额度")
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(tokens.secondaryText)

            if let plan = snapshot?.planLabel, !plan.isEmpty {
                Text(plan)
                    .font(.system(size: 8, weight: .bold, design: .rounded))
                    .foregroundStyle(cobalt)
                    .padding(.horizontal, 4.5)
                    .padding(.vertical, 1)
                    .background(
                        Capsule(style: .continuous)
                            .fill(cobalt.opacity(tokens.isDark ? 0.16 : 0.11))
                    )
            }

            if snapshot?.isCached == true {
                Text("缓存")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(amber)
                    .padding(.horizontal, 4.5)
                    .padding(.vertical, 1)
                    .background(
                        Capsule(style: .continuous)
                            .fill(amber.opacity(tokens.isDark ? 0.16 : 0.11))
                    )
            }

            Spacer(minLength: 4)

            if let updated = snapshot?.updatedAtText, !updated.isEmpty {
                Text(updated)
                    .font(.system(size: 9, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(tokens.tertiaryText)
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
    private func loadedRingsSection(focusedID: String?) -> some View {
        let windows = snapshot?.windows ?? []
        LazyVGrid(columns: Self.ringColumns, alignment: .leading, spacing: 8) {
            ForEach(Array(windows.enumerated()), id: \.element.id) { index, window in
                ringCell(window: window, index: index, focusedID: focusedID)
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

    private func ringCell(window: EdgeAccountQuotaWindow, index: Int, focusedID: String?) -> some View {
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
            VStack(spacing: 3.5) {
                ZStack {
                    Circle()
                        .stroke(trackColor, lineWidth: 2.8)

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
                        .font(.system(size: 8.5, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .minimumScaleFactor(0.72)
                        .lineLimit(1)
                        .foregroundStyle(
                            (window.isDisabled || window.remainingPercent == nil)
                                ? tokens.tertiaryText
                                : (isExhausted ? ringColor : tokens.primaryText)
                        )
                        .padding(.horizontal, 3)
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
        .focused($focusedWindowID, equals: window.id)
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
        return HStack(spacing: 6) {
            Text("剩余余额")
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(tokens.secondaryText)

            Text(snapshot?.balanceText ?? "—")
                .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(cobalt)
                .lineLimit(1)

            Spacer(minLength: 4)
        }
        .padding(.vertical, 2)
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
