import SwiftUI

enum EdgeImageDropAction: CaseIterable, Hashable {
    case saveImage
    case attachToClaude

    var title: String {
        switch self {
        case .saveImage: return "保存图片"
        case .attachToClaude: return "附加到 Claude"
        }
    }

    var symbolName: String {
        switch self {
        case .saveImage: return "tray.and.arrow.down.fill"
        case .attachToClaude: return "paperclip"
        }
    }
}

struct EdgeImageDropArcView: View {
    static let panelSize = CGSize(width: 246, height: 252)

    private let actions: [EdgeImageDropAction]
    private let hoveredAction: EdgeImageDropAction?

    @Environment(\.colorScheme) private var colorScheme

    init(actions: [EdgeImageDropAction], hoveredAction: EdgeImageDropAction?) {
        self.actions = actions
        self.hoveredAction = hoveredAction
    }

    var body: some View {
        GeometryReader { geometry in
            let isDark = colorScheme == .dark
            let accent = Color(red: 0.31, green: 0.42, blue: 1.0)
            let violet = Color(red: 0.61, green: 0.36, blue: 1.0)

            ZStack(alignment: .topLeading) {
                ForEach(EdgeImageDropAction.allCases.filter { actions.contains($0) }, id: \.self) { action in
                    let wedge = Self.path(for: action, in: geometry.size)

                    ZStack {
                        wedge.fill(.ultraThinMaterial)
                        wedge.fill(
                            LinearGradient(
                                colors: [
                                    accent.opacity(isDark ? 0.20 : 0.09),
                                    violet.opacity(isDark ? 0.16 : 0.07),
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )

                        if hoveredAction == action {
                            wedge.fill(accent.opacity(isDark ? 0.22 : 0.15))
                        }

                        wedge.stroke(
                            Color.primary.opacity(isDark ? 0.19 : 0.12),
                            style: StrokeStyle(lineWidth: 1, lineJoin: .round)
                        )

                        if hoveredAction == action {
                            wedge.stroke(
                                accent.opacity(isDark ? 0.92 : 0.78),
                                style: StrokeStyle(lineWidth: 1.7, lineJoin: .round)
                            )
                        }

                        actionContent(action, accent: accent, isDark: isDark)
                            .position(
                                x: geometry.size.width * 0.61,
                                y: geometry.size.height * (action == .saveImage ? 0.31 : 0.69)
                            )
                    }
                    .frame(width: geometry.size.width, height: geometry.size.height)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
        }
        .frame(width: Self.panelSize.width, height: Self.panelSize.height)
        .transaction { $0.animation = nil }
        .accessibilityElement(children: .contain)
    }

    static func path(for action: EdgeImageDropAction, in size: CGSize) -> Path {
        let width = max(0, size.width)
        let height = max(0, size.height)
        guard width > 0, height > 0 else { return Path() }

        let centerY = height / 2
        let gapHalf = min(9, height * 0.04)
        let sideInset = min(20, height * 0.08)
        let entryInset = min(20, width * 0.1)
        var path = Path()

        switch action {
        case .saveImage:
            path.move(to: CGPoint(x: entryInset, y: centerY - gapHalf))
            path.addCurve(
                to: CGPoint(x: width, y: centerY - gapHalf),
                control1: CGPoint(x: width * 0.32, y: centerY - gapHalf - 11),
                control2: CGPoint(x: width * 0.74, y: centerY - gapHalf - 7)
            )
            path.addCurve(
                to: CGPoint(x: width * 0.65, y: sideInset),
                control1: CGPoint(x: width, y: centerY * 0.24),
                control2: CGPoint(x: width * 0.90, y: sideInset)
            )
            path.addCurve(
                to: CGPoint(x: entryInset, y: sideInset),
                control1: CGPoint(x: width * 0.32, y: 0),
                control2: CGPoint(x: entryInset, y: centerY * 0.16)
            )
            path.closeSubpath()

        case .attachToClaude:
            path.move(to: CGPoint(x: entryInset, y: centerY + gapHalf))
            path.addCurve(
                to: CGPoint(x: width, y: centerY + gapHalf),
                control1: CGPoint(x: width * 0.32, y: centerY + gapHalf + 11),
                control2: CGPoint(x: width * 0.74, y: centerY + gapHalf + 7)
            )
            path.addCurve(
                to: CGPoint(x: width * 0.65, y: height - sideInset),
                control1: CGPoint(x: width, y: centerY + centerY * 0.76),
                control2: CGPoint(x: width * 0.90, y: height - sideInset)
            )
            path.addCurve(
                to: CGPoint(x: entryInset, y: height - sideInset),
                control1: CGPoint(x: width * 0.32, y: height),
                control2: CGPoint(x: entryInset, y: centerY + centerY * 0.84)
            )
            path.closeSubpath()
        }

        return path
    }

    private func actionContent(_ action: EdgeImageDropAction, accent: Color, isDark: Bool) -> some View {
        VStack(spacing: 7) {
            Image(systemName: action.symbolName)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(accent)
                .frame(width: 34, height: 34)
                .background(accent.opacity(isDark ? 0.23 : 0.13), in: Circle())
                .overlay {
                    Circle().stroke(accent.opacity(isDark ? 0.40 : 0.26), lineWidth: 1)
                }

            Text(action.title)
                .font(.system(size: 14, weight: .semibold, design: .rounded))
                .tracking(-0.15)
                .foregroundStyle(Color.primary)
                .lineLimit(1)
                .fixedSize()
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(action.title)
    }
}

struct EdgeImageDropNoticeView: View {
    private let message: String

    @Environment(\.colorScheme) private var colorScheme

    init(message: String) {
        self.message = message
    }

    var body: some View {
        let isDark = colorScheme == .dark
        let accent = Color(red: 0.31, green: 0.42, blue: 1.0)

        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(accent)
                .frame(width: 20)

            Text(message)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Color.primary)
                .multilineTextAlignment(.leading)
                .lineSpacing(1)
                .lineLimit(2)
                .minimumScaleFactor(0.88)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 9)
        .frame(width: 320, height: 64, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.primary.opacity(isDark ? 0.16 : 0.10), lineWidth: 1)
        }
    }
}
