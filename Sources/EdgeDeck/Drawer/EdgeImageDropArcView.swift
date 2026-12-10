import EdgeDeckCore
import SwiftUI

enum EdgeImageDropAction: CaseIterable, Hashable, Sendable {
    case saveImage
    case attachToClaude
    case saveAndTag(tagID: String, tagName: String)

    static var allCases: [EdgeImageDropAction] {
        [.saveImage, .attachToClaude]
    }

    var title: String {
        switch self {
        case .saveImage: return "保存图片"
        case .attachToClaude: return "附加到 Claude"
        case let .saveAndTag(_, tagName): return tagName
        }
    }

    var subtitle: String {
        switch self {
        case .saveImage: return "存入截图架"
        case .attachToClaude: return "直接粘贴附件"
        case .saveAndTag: return ""
        }
    }

    var symbolName: String {
        switch self {
        case .saveImage: return "tray.and.arrow.down.fill"
        case .attachToClaude: return "sparkles"
        case .saveAndTag: return "tag.fill"
        }
    }

    var signatureTint: Color {
        switch self {
        case .saveImage: return Color(red: 0.29, green: 0.54, blue: 1.0)
        case .attachToClaude: return Color(red: 0.87, green: 0.48, blue: 0.35)
        case .saveAndTag: return Color(red: 0.29, green: 0.54, blue: 1.0)
        }
    }
}

struct EdgeImageDropQuickTag: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let colorHex: String

    init(id: String, name: String, colorHex: String) {
        self.id = id
        self.name = name
        self.colorHex = colorHex
    }

    init(tag: EdgeScreenshotTag) {
        self.id = tag.id
        self.name = tag.name
        self.colorHex = tag.colorHex
    }

    var action: EdgeImageDropAction {
        .saveAndTag(tagID: id, tagName: name)
    }
}

struct EdgeImageDropArcView: View {
    static let panelSize = CGSize(width: 246, height: 252)
    static let maxQuickTagCount = 4

    private static let cardLeftInset: CGFloat = 20
    private static let cardRightInset: CGFloat = 12
    private static let cardTopMargin: CGFloat = 16
    private static let cardMiddleGap: CGFloat = 12
    private static let cardBottomMargin: CGFloat = 16
    private static let cardCornerRadius: CGFloat = 20

    private static let trayTopGap: CGFloat = -6
    private static let trayLeftInset: CGFloat = 20
    private static let trayRightInset: CGFloat = 12
    private static let trayBottomMargin: CGFloat = 12
    private static let pillHeight: CGFloat = 26
    private static let pillRowSpacing: CGFloat = 6
    private static let pillColumnSpacing: CGFloat = 6

    private static let defaultAccent = Color(red: 0.29, green: 0.54, blue: 1.0)

    private let actions: [EdgeImageDropAction]
    private let quickTags: [EdgeImageDropQuickTag]
    private let hoveredAction: EdgeImageDropAction?

    @Environment(\.colorScheme) private var colorScheme

    init(
        actions: [EdgeImageDropAction],
        quickTags: [EdgeImageDropQuickTag] = [],
        hoveredAction: EdgeImageDropAction?
    ) {
        self.actions = actions
        self.quickTags = Array(quickTags.prefix(Self.maxQuickTagCount))
        self.hoveredAction = hoveredAction
    }

    var body: some View {
        let surfaceSize = Self.panelSize(for: quickTags)
        let arcSize = Self.panelSize

        GeometryReader { _ in
            let isDark = colorScheme == .dark

            ZStack(alignment: .topLeading) {
                ForEach(EdgeImageDropAction.allCases.filter { actions.contains($0) }, id: \.self) { action in
                    let rect = Self.actionRect(for: action, in: arcSize)
                    let tint = action.signatureTint
                    let isHovered = hoveredAction == action

                    actionCard(action: action, tint: tint, isHovered: isHovered, isDark: isDark)
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                }

                if !quickTags.isEmpty {
                    floatingQuickTagCapsules(isDark: isDark)
                }
            }
            .frame(width: surfaceSize.width, height: surfaceSize.height, alignment: .topLeading)
        }
        .frame(width: surfaceSize.width, height: surfaceSize.height)
        .transaction { $0.animation = nil }
        .accessibilityElement(children: .contain)
    }

    static func panelSize(for quickTags: [EdgeImageDropQuickTag]) -> CGSize {
        let visibleCount = min(quickTags.count, maxQuickTagCount)
        guard visibleCount > 0 else { return panelSize }
        let trayRect = tagTrayRect(tagCount: visibleCount)
        return CGSize(width: panelSize.width, height: trayRect.maxY + trayBottomMargin)
    }

    static func actionRect(for action: EdgeImageDropAction, in size: CGSize) -> CGRect {
        let width = max(0, min(size.width, panelSize.width))
        let height = max(0, min(size.height, panelSize.height))
        let cardWidth = width - cardLeftInset - cardRightInset
        let cardHeight = (height - cardTopMargin - cardMiddleGap - cardBottomMargin) / 2
        guard cardWidth > 0, cardHeight > 0 else { return .zero }

        switch action {
        case .saveImage:
            return CGRect(
                x: cardLeftInset,
                y: cardTopMargin,
                width: cardWidth,
                height: cardHeight
            )
        case .attachToClaude:
            return CGRect(
                x: cardLeftInset,
                y: cardTopMargin + cardHeight + cardMiddleGap,
                width: cardWidth,
                height: cardHeight
            )
        case .saveAndTag:
            return .zero
        }
    }

    static func tagTrayRect(tagCount: Int) -> CGRect {
        let clamped = min(max(0, tagCount), maxQuickTagCount)
        guard clamped > 0 else { return .zero }
        let rows = (clamped + 1) / 2
        let clusterHeight = CGFloat(rows) * pillHeight + CGFloat(max(0, rows - 1)) * pillRowSpacing
        return CGRect(
            x: trayLeftInset,
            y: panelSize.height + trayTopGap,
            width: panelSize.width - trayLeftInset - trayRightInset,
            height: clusterHeight
        )
    }

    static func tagPillRect(at index: Int, totalCount: Int) -> CGRect {
        let clamped = min(max(0, totalCount), maxQuickTagCount)
        guard index >= 0, index < clamped else { return .zero }
        let tray = tagTrayRect(tagCount: clamped)
        let row = index / 2
        let y = tray.minY + CGFloat(row) * (pillHeight + pillRowSpacing)
        let isFullWidthRow = (clamped == 1) || (clamped == 3 && index == 2)
        if isFullWidthRow {
            return CGRect(
                x: tray.minX,
                y: y,
                width: tray.width,
                height: pillHeight
            )
        }
        let col = index % 2
        let pillWidth = (tray.width - pillColumnSpacing) / 2
        let x = tray.minX + CGFloat(col) * (pillWidth + pillColumnSpacing)
        return CGRect(x: x, y: y, width: pillWidth, height: pillHeight)
    }

    static func tagPillRect(for tagID: String, in quickTags: [EdgeImageDropQuickTag]) -> CGRect? {
        let visible = Array(quickTags.prefix(maxQuickTagCount))
        guard let index = visible.firstIndex(where: { $0.id == tagID }) else { return nil }
        return tagPillRect(at: index, totalCount: visible.count)
    }

    static func path(for action: EdgeImageDropAction, in size: CGSize) -> Path {
        let rect = actionRect(for: action, in: size)
        guard !rect.isEmpty else { return Path() }
        return Path(roundedRect: rect, cornerRadius: cardCornerRadius, style: .continuous)
    }

    private func actionCard(
        action: EdgeImageDropAction,
        tint: Color,
        isHovered: Bool,
        isDark: Bool
    ) -> some View {
        let cardShape = RoundedRectangle(cornerRadius: Self.cardCornerRadius, style: .continuous)

        return ZStack {
            cardShape
                .fill(isDark ? AnyShapeStyle(.ultraThinMaterial) : AnyShapeStyle(.regularMaterial))
                .shadow(
                    color: Color.black.opacity(isDark ? 0.42 : 0.11),
                    radius: isDark ? 14 : 10,
                    x: 0,
                    y: isDark ? 6 : 4
                )
                .shadow(
                    color: isHovered ? tint.opacity(isDark ? 0.28 : 0.18) : .clear,
                    radius: isDark ? 10 : 8,
                    x: 0,
                    y: 2
                )

            if isDark {
                cardShape.fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.115, green: 0.128, blue: 0.168).opacity(0.84),
                            Color(red: 0.068, green: 0.075, blue: 0.102).opacity(0.90),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )

                cardShape.fill(
                    LinearGradient(
                        colors: [Color.white.opacity(0.11), Color.clear],
                        startPoint: .top,
                        endPoint: .center
                    )
                )
            } else {
                cardShape.fill(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.84),
                            Color(red: 0.955, green: 0.962, blue: 0.985).opacity(0.76),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            }

            if isHovered {
                cardShape.fill(
                    RadialGradient(
                        colors: [
                            tint.opacity(isDark ? 0.30 : 0.20),
                            tint.opacity(isDark ? 0.09 : 0.06),
                            Color.clear,
                        ],
                        center: UnitPoint(x: 0.5, y: 0.35),
                        startRadius: 6,
                        endRadius: 120
                    )
                )
            }

            actionContent(action, tint: tint, isHovered: isHovered, isDark: isDark)
        }
        .overlay {
            if isHovered {
                cardShape.stroke(
                    LinearGradient(
                        colors: [
                            tint.opacity(isDark ? 0.95 : 0.85),
                            tint.opacity(0.45),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 1.5
                )
            } else if isDark {
                cardShape.stroke(
                    LinearGradient(
                        colors: [Color.white.opacity(0.24), Color.white.opacity(0.06)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.75
                )
            } else {
                cardShape.stroke(Color.black.opacity(0.09), lineWidth: 0.75)
            }
        }
    }

    @ViewBuilder
    private func floatingQuickTagCapsules(isDark: Bool) -> some View {
        ForEach(Array(quickTags.enumerated()), id: \.element.id) { index, tag in
            let pillRect = Self.tagPillRect(at: index, totalCount: quickTags.count)
            let tagColor = Self.color(fromHex: tag.colorHex, fallback: Self.defaultAccent)
            let isHovered = hoveredAction == tag.action

            quickTagPill(tag: tag, tagColor: tagColor, isHovered: isHovered, isDark: isDark)
                .frame(width: pillRect.width, height: pillRect.height)
                .position(x: pillRect.midX, y: pillRect.midY)
        }
    }

    private func quickTagPill(
        tag: EdgeImageDropQuickTag,
        tagColor: Color,
        isHovered: Bool,
        isDark: Bool
    ) -> some View {
        let shape = Capsule(style: .continuous)
        return HStack(spacing: 5.5) {
            ZStack {
                if isHovered {
                    Circle()
                        .fill(tagColor.opacity(0.35))
                        .frame(width: 10, height: 10)
                }
                Circle()
                    .fill(tagColor)
                    .frame(width: 6, height: 6)
            }
            .frame(width: 8, height: 8)

            Text(tag.name)
                .font(.system(size: 11, weight: isHovered ? .semibold : .medium))
                .foregroundStyle(isDark ? Color.white.opacity(0.94) : Color.black.opacity(0.86))
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 0)

            if isHovered {
                Image(systemName: "plus")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(tagColor)
            }
        }
        .padding(.horizontal, 9.5)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background {
            ZStack {
                shape
                    .fill(isDark ? AnyShapeStyle(.ultraThinMaterial) : AnyShapeStyle(.regularMaterial))
                    .shadow(
                        color: Color.black.opacity(isDark ? 0.36 : 0.10),
                        radius: 7,
                        x: 0,
                        y: 3
                    )
                    .shadow(
                        color: isHovered ? tagColor.opacity(isDark ? 0.24 : 0.14) : .clear,
                        radius: 7,
                        x: 0,
                        y: 2
                    )

                if isDark {
                    shape.fill(
                        LinearGradient(
                            colors: [
                                Color(red: 0.11, green: 0.122, blue: 0.16).opacity(0.86),
                                Color(red: 0.07, green: 0.078, blue: 0.105).opacity(0.90),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )

                    shape.fill(
                        LinearGradient(
                            colors: [Color.white.opacity(0.08), Color.clear],
                            startPoint: .top,
                            endPoint: .center
                        )
                    )
                } else {
                    shape.fill(Color.white.opacity(0.80))
                }

                if isHovered {
                    shape.fill(tagColor.opacity(isDark ? 0.22 : 0.14))
                }
            }
        }
        .overlay {
            if isHovered {
                shape.stroke(
                    LinearGradient(
                        colors: [
                            tagColor.opacity(isDark ? 0.95 : 0.85),
                            tagColor.opacity(isDark ? 0.50 : 0.55),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 1.35
                )
            } else if isDark {
                shape.stroke(
                    LinearGradient(
                        colors: [Color.white.opacity(0.24), Color.white.opacity(0.07)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.75
                )
            } else {
                shape.stroke(Color.black.opacity(0.09), lineWidth: 0.75)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("保存并打标 \(tag.name)")
    }

    static func color(fromHex hex: String, fallback: Color) -> Color {
        var cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("#") {
            cleaned.removeFirst()
        }
        guard cleaned.count == 6, let value = UInt32(cleaned, radix: 16) else {
            return fallback
        }
        let red = Double((value >> 16) & 0xFF) / 255.0
        let green = Double((value >> 8) & 0xFF) / 255.0
        let blue = Double(value & 0xFF) / 255.0
        return Color(red: red, green: green, blue: blue)
    }

    private func actionContent(
        _ action: EdgeImageDropAction,
        tint: Color,
        isHovered: Bool,
        isDark: Bool
    ) -> some View {
        let badgeShape = RoundedRectangle(cornerRadius: 9.5, style: .continuous)
        return VStack(spacing: 6) {
            Image(systemName: action.symbolName)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 32, height: 32)
                .background {
                    ZStack {
                        badgeShape.fill(tint.opacity(isDark ? (isHovered ? 0.28 : 0.20) : (isHovered ? 0.18 : 0.12)))
                        badgeShape.fill(
                            LinearGradient(
                                colors: [Color.white.opacity(isDark ? 0.22 : 0.45), Color.clear],
                                startPoint: .top,
                                endPoint: .center
                            )
                        )
                    }
                }
                .overlay {
                    badgeShape.stroke(
                        tint.opacity(isDark ? (isHovered ? 0.55 : 0.36) : (isHovered ? 0.38 : 0.22)),
                        lineWidth: 0.6
                    )
                }

            VStack(spacing: 2) {
                Text(action.title)
                    .font(.system(size: 13, weight: .semibold))
                    .tracking(-0.2)
                    .foregroundStyle(isDark ? Color.white.opacity(0.96) : Color.black.opacity(0.88))
                    .lineLimit(1)
                    .fixedSize()

                if !action.subtitle.isEmpty {
                    Text(action.subtitle)
                        .font(.system(size: 10, weight: .regular))
                        .foregroundStyle(isDark ? Color.white.opacity(0.52) : Color.black.opacity(0.48))
                        .lineLimit(1)
                        .fixedSize()
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(action.title)
    }
}

struct EdgeImageDropNoticeView: View {
    private static let obsidianSmoke = Color(red: 0.085, green: 0.095, blue: 0.125)
    private let message: String

    @Environment(\.colorScheme) private var colorScheme

    init(message: String) {
        self.message = message
    }

    var body: some View {
        let isDark = colorScheme == .dark
        let accent = Color(red: 0.29, green: 0.54, blue: 1.0)
        let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)

        HStack(alignment: .center, spacing: 9) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(accent)
                .frame(width: 20)

            Text(message)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(isDark ? Color.white.opacity(0.94) : Color.primary)
                .multilineTextAlignment(.leading)
                .lineSpacing(1)
                .lineLimit(2)
                .minimumScaleFactor(0.88)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 8)
        .frame(width: 320, height: 50, alignment: .leading)
        .background {
            ZStack {
                shape
                    .fill(isDark ? AnyShapeStyle(.ultraThinMaterial) : AnyShapeStyle(.regularMaterial))
                    .shadow(
                        color: Color.black.opacity(isDark ? 0.34 : 0.11),
                        radius: isDark ? 12 : 10,
                        x: 0,
                        y: isDark ? 5 : 4
                    )

                shape.fill(
                    isDark
                        ? Self.obsidianSmoke.opacity(0.78)
                        : Color.white.opacity(0.74)
                )
            }
        }
        .overlay {
            if isDark {
                shape.stroke(
                    LinearGradient(
                        colors: [Color.white.opacity(0.24), Color.white.opacity(0.07)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.75
                )
            } else {
                shape.stroke(Color.black.opacity(0.10), lineWidth: 0.75)
            }
        }
    }
}
