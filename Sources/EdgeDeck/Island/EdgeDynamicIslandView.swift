import AppKit
import EdgeDeckCore
import SwiftUI

private struct EdgeIslandDropFramesPreferenceKey: PreferenceKey {
    static let defaultValue: [EdgeAppDropRegisteredFrame] = []

    static func reduce(value: inout [EdgeAppDropRegisteredFrame], nextValue: () -> [EdgeAppDropRegisteredFrame]) {
        value.append(contentsOf: nextValue())
    }
}

/// Observable runtime model backing the Pure Option A Flush Razor Dynamic Island
/// (28pt compact -> 36pt peek -> 40pt expanded, strictly single-row `<= 42pt`, dedicated to Drop & Quick Relay).
@MainActor
public final class EdgeDynamicIslandModel: ObservableObject {
    @Published public var state: EdgeDynamicIslandExpansionState = .compact
    @Published public var layout: EdgeDynamicIslandLayout
    @Published public var stashedDrops: [EdgeIslandDropItem] = []
    @Published public var relayTargets: [EdgeAppDropTargetDescriptor] = []
    @Published public var isDropTargeted: Bool = false
    @Published public var statusNotice: String?

    public let appDropCoordinator = EdgeAppDropTargetCoordinator()

    public init(layout: EdgeDynamicIslandLayout) {
        self.layout = layout
    }
}

/// Pure Option A Flush Top Razor Dynamic Island View.
///
/// Architectural guarantees:
/// - Flush `0pt` against the top screen bezel with G2 continuous concave flared shoulders (`EdgeArchitecturalCurveShape(side: .top)`).
/// - Strictly single-row horizontal layout across `.compact` (`28pt`), `.peek` (`36pt`), and `.expanded` (`40pt`, hard-capped `<= 42pt`).
/// - Hardware-Notch aware: on MacBook Notch displays (`layout.notchCutoutWidth > 0`), interactive controls split cleanly into
///   Left Wing and Right Wing around the central physical camera notch cutout so 0 pixels of text/buttons are ever occluded.
/// - Focused 100% on the user-selected core capability: **文件 / 图片空投直传槽 (Drop & 1-Click App Relay)**.
@MainActor
struct EdgeDynamicIslandView: View {
    @ObservedObject var model: EdgeDynamicIslandModel
    let onPrimaryTap: () -> Void
    let onPasteClipboardDrop: () -> Void
    let onActivateStashedItem: (EdgeIslandDropItem) -> Void
    let onRelayLatestToApp: (EdgeAppDropTargetDescriptor) -> Void
    let onClearStashedItems: () -> Void
    let onOpenFullShelf: () -> Void
    let onCollapse: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    private var tokens: EdgeSkinTokens {
        EdgeChromePalette.tokens(for: appearanceMode, activeSkin: activeSkin, colorScheme: colorScheme)
    }

    private var islandShape: EdgeArchitecturalCurveShape {
        EdgeArchitecturalCurveShape(
            side: .top,
            flareHeight: model.layout.flareHeight,
            flareReach: model.layout.flareReach,
            outerCornerRadius: model.layout.cornerRadius
        )
    }

    private var isNotchDisplay: Bool {
        model.layout.notchCutoutWidth > 0
    }

    private var baseFillColor: Color {
        if isNotchDisplay {
            // Pure obsidian matte black blend with MacBook hardware camera notch housing
            return Color(red: 0.024, green: 0.026, blue: 0.036).opacity(0.97)
        }
        if let skin = activeSkin {
            return Color(nsColor: EdgeChromePalette.nsColor(hexString: skin.palette.baseHex, alpha: 0.94))
        }
        return Color(red: 0.045, green: 0.050, blue: 0.068).opacity(0.94)
    }

    private var rimGlowOpacity: Double {
        if model.isDropTargeted {
            return 0.96
        }
        switch model.state {
        case .compact:
            return model.stashedDrops.isEmpty ? 0.58 : 0.78
        case .peek:
            return 0.82
        case .expanded:
            return 0.88
        }
    }

    var body: some View {
        ZStack {
            islandBackdrop
            if !model.layout.isMinimizedBreathingStrip {
                singleRowContent
                    .padding(.horizontal, max(12, model.layout.flareHeight + 6))
            }
        }
        .frame(width: model.layout.frame.width, height: model.layout.frame.height)
        .coordinateSpace(name: EdgeAppDropTargetCoordinator.coordinateSpaceName)
        .onPreferenceChange(EdgeIslandDropFramesPreferenceKey.self) { entries in
            model.appDropCoordinator.syncTargets(entries, scrollViewport: nil)
        }
        .contentShape(islandShape)
        .onTapGesture {
            onPrimaryTap()
        }
    }

    // MARK: - Flush Razor Backdrop + Venom Hairline Rim

    private var islandBackdrop: some View {
        islandShape
            .fill(baseFillColor)
            .overlay(
                islandShape
                    .stroke(
                        LinearGradient(
                            colors: [
                                tokens.accent.opacity(rimGlowOpacity * 0.45),
                                tokens.accent.opacity(rimGlowOpacity),
                                tokens.accentSecondary.opacity(rimGlowOpacity * 0.88),
                                tokens.accent.opacity(rimGlowOpacity * 0.45),
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        ),
                        lineWidth: model.isDropTargeted ? 1.65 : 1.15
                    )
            )
            .shadow(
                color: tokens.accent.opacity(model.isDropTargeted ? 0.42 : 0.22),
                radius: model.isDropTargeted ? 9 : 5,
                y: 1.5
            )
    }

    // MARK: - Strictly Single-Row Content Router

    @ViewBuilder
    private var singleRowContent: some View {
        switch model.state {
        case .compact:
            compactRow
        case .peek:
            peekRow
        case .expanded:
            expandedRow
        }
    }

    // MARK: - 1. Compact State (28pt Flush Razor Strip)

    @ViewBuilder
    private var compactRow: some View {
        if isNotchDisplay {
            HStack(spacing: 0) {
                compactLeftEar
                    .frame(maxWidth: .infinity, alignment: .leading)

                Spacer()
                    .frame(width: model.layout.notchCutoutWidth + 8)

                compactRightEar
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        } else {
            HStack(spacing: 8) {
                Circle()
                    .fill(model.isDropTargeted ? Color.green : tokens.accent)
                    .frame(width: 5.5, height: 5.5)
                    .shadow(color: tokens.accent.opacity(0.75), radius: 3)

                Image(systemName: "tray.and.arrow.down.fill")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(tokens.accent)

                Text(model.statusNotice ?? "Drop · 空投直传")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.92))
                    .lineLimit(1)

                if !model.stashedDrops.isEmpty {
                    stashedCountBadge
                }
            }
        }
    }

    private var compactLeftEar: some View {
        HStack(spacing: 4.5) {
            Circle()
                .fill(model.isDropTargeted ? Color.green : tokens.accent)
                .frame(width: 5.5, height: 5.5)
                .shadow(color: tokens.accent.opacity(0.8), radius: 3)

            Image(systemName: "tray.and.arrow.down.fill")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(tokens.accent)

            Text("空投")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.90))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
    }

    private var compactRightEar: some View {
        HStack(spacing: 5) {
            if let notice = model.statusNotice {
                Text(notice)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(tokens.accent)
                    .lineLimit(1)
            } else if !model.stashedDrops.isEmpty {
                stashedCountBadge
            } else {
                Text("拖入即传")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.58))
                    .lineLimit(1)
            }
        }
    }

    private var stashedCountBadge: some View {
        Text("\(model.stashedDrops.count)")
            .font(.system(size: 9.5, weight: .bold).monospacedDigit())
            .foregroundStyle(Color.black.opacity(0.92))
            .padding(.horizontal, 5.5)
            .padding(.vertical, 1)
            .background(Capsule(style: .continuous).fill(tokens.accent))
    }

    // MARK: - 2. Peek State (36pt Single-Row Horizontal Drop & Instant Relay Wing)

    @ViewBuilder
    private var peekRow: some View {
        if isNotchDisplay {
            HStack(spacing: 0) {
                dropSlotPill(compact: true)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Spacer()
                    .frame(width: model.layout.notchCutoutWidth + 10)

                relayTargetsStrip(maxCount: 2, allowClickRelay: !model.stashedDrops.isEmpty)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        } else {
            HStack(spacing: 8) {
                dropSlotPill(compact: false)

                if !model.relayTargets.isEmpty {
                    thinVerticalDivider
                    relayTargetsStrip(maxCount: 3, allowClickRelay: !model.stashedDrops.isEmpty)
                }

                Spacer(minLength: 2)

                if !model.stashedDrops.isEmpty {
                    Button {
                        onOpenFullShelf()
                    } label: {
                        HStack(spacing: 3.5) {
                            Image(systemName: "square.stack.3d.up")
                                .font(.system(size: 10, weight: .semibold))
                            Text("\(model.stashedDrops.count)")
                                .font(.system(size: 10.5, weight: .bold).monospacedDigit())
                        }
                        .foregroundStyle(tokens.accent)
                        .padding(.horizontal, 7)
                        .frame(height: 22)
                        .background(
                            Capsule(style: .continuous)
                                .fill(tokens.accent.opacity(0.16))
                        )
                    }
                    .buttonStyle(.plain)
                    .help("打开暂存架查看已收录空投项")
                }
            }
        }
    }

    // MARK: - 3. Expanded State (40pt Single-Row Wide Horizontal Drop Ribbon, Strictly <= 42pt)

    @ViewBuilder
    private var expandedRow: some View {
        if isNotchDisplay {
            HStack(spacing: 0) {
                HStack(spacing: 6) {
                    dropSlotPill(compact: true)
                    pasteDropButton
                    stashedChipsStrip(maxCount: 1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Spacer()
                    .frame(width: model.layout.notchCutoutWidth + 10)

                HStack(spacing: 6) {
                    relayTargetsStrip(maxCount: 2, allowClickRelay: true)
                    trailingShelfControls
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        } else {
            HStack(spacing: 7) {
                dropSlotPill(compact: true)

                pasteDropButton

                if !model.stashedDrops.isEmpty {
                    thinVerticalDivider
                    stashedChipsStrip(maxCount: 2)
                }

                if !model.relayTargets.isEmpty {
                    thinVerticalDivider
                    relayTargetsStrip(maxCount: 3, allowClickRelay: true)
                }

                Spacer(minLength: 2)

                trailingShelfControls
            }
        }
    }

    // MARK: - Shared Single-Row Flat Subcomponents

    private func dropSlotPill(compact: Bool) -> some View {
        let labelText: String = {
            if let notice = model.statusNotice {
                return notice
            }
            if model.isDropTargeted {
                return "松手暂存 · 或移至右侧应用直传"
            }
            return compact ? "Drop / 空投槽" : "拖入图片或文件暂存 · 移至应用直传"
        }()

        return HStack(spacing: 5.5) {
            Image(systemName: model.isDropTargeted ? "arrow.down.doc.fill" : "tray.and.arrow.down")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(tokens.accent)

            Text(labelText)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color.white.opacity(model.isDropTargeted ? 0.98 : 0.86))
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .frame(height: 23)
        .background(
            Capsule(style: .continuous)
                .fill(tokens.accent.opacity(model.isDropTargeted ? 0.22 : 0.10))
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(
                    tokens.accent.opacity(model.isDropTargeted ? 0.92 : 0.45),
                    style: StrokeStyle(lineWidth: 1.0, dash: model.isDropTargeted ? [] : [3.5, 2.5])
                )
        )
    }

    private var pasteDropButton: some View {
        Button {
            onPasteClipboardDrop()
        } label: {
            HStack(spacing: 3.5) {
                Image(systemName: "doc.on.clipboard")
                    .font(.system(size: 10, weight: .semibold))
                Text("粘贴投递")
                    .font(.system(size: 10.5, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(Color.white.opacity(0.84))
            .padding(.horizontal, 8)
            .frame(height: 23)
            .background(
                Capsule(style: .continuous)
                    .fill(Color.white.opacity(0.08))
            )
        }
        .buttonStyle(.plain)
        .help("将系统剪贴板中的截图、文件或文本直接收入空投槽")
    }

    private func stashedChipsStrip(maxCount: Int) -> some View {
        HStack(spacing: 5) {
            ForEach(Array(model.stashedDrops.prefix(maxCount))) { item in
                Button {
                    onActivateStashedItem(item)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: item.symbolName)
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(tokens.accent)
                        Text(item.title)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.90))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: 112)
                    }
                    .padding(.horizontal, 7.5)
                    .frame(height: 22)
                    .background(
                        Capsule(style: .continuous)
                            .fill(Color.white.opacity(0.09))
                    )
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75)
                    )
                }
                .buttonStyle(.plain)
                .help("点击复制「\(item.title)」以便立即粘贴")
            }
        }
    }

    private func relayTargetsStrip(maxCount: Int, allowClickRelay: Bool) -> some View {
        HStack(spacing: 5) {
            ForEach(Array(model.relayTargets.prefix(maxCount))) { target in
                let isHovered = model.appDropCoordinator.hoveredTarget?.id == target.id
                let isSpringLoaded = isHovered && model.appDropCoordinator.springLoadedTargetID == target.id

                Button {
                    if allowClickRelay {
                        onRelayLatestToApp(target)
                    }
                } label: {
                    HStack(spacing: 4) {
                        appIconView(for: target.appPath)
                            .frame(width: 14, height: 14)

                        Text(isSpringLoaded ? "已切出" : target.appName)
                            .font(.system(size: 10.5, weight: isHovered ? .semibold : .medium))
                            .foregroundStyle(Color.white.opacity(isHovered ? 1.0 : 0.86))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .padding(.horizontal, 7.5)
                    .frame(height: 23)
                    .background(
                        Capsule(style: .continuous)
                            .fill(
                                isHovered
                                    ? tokens.accent.opacity(0.36)
                                    : Color.white.opacity(0.08)
                            )
                    )
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(
                                isHovered ? tokens.accent : Color.white.opacity(0.14),
                                lineWidth: isHovered ? 1.25 : 0.75
                            )
                    )
                }
                .buttonStyle(.plain)
                .help(allowClickRelay && !model.stashedDrops.isEmpty
                    ? "将最近空投项一键直传至 \(target.appName)（亦可直接拖文件到此胶囊松手）"
                    : "将图片或文件直接拖到此胶囊即可直传 \(target.appName)")
                .background(
                    GeometryReader { proxy in
                        Color.clear.preference(
                            key: EdgeIslandDropFramesPreferenceKey.self,
                            value: [
                                EdgeAppDropRegisteredFrame(
                                    descriptor: target,
                                    frame: proxy.frame(in: .named(EdgeAppDropTargetCoordinator.coordinateSpaceName)),
                                    clipsToScrollViewport: false
                                ),
                            ]
                        )
                    }
                )
            }
        }
    }

    private var trailingShelfControls: some View {
        HStack(spacing: 4) {
            if !model.stashedDrops.isEmpty {
                Button {
                    onClearStashedItems()
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.62))
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(Color.white.opacity(0.07)))
                }
                .buttonStyle(.plain)
                .help("清空顶部空投暂存记录")
            }

            Button {
                onOpenFullShelf()
            } label: {
                Image(systemName: "sidebar.left")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(tokens.accent)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(tokens.accent.opacity(0.16)))
            }
            .buttonStyle(.plain)
            .help("打开左侧完整暂存架")

            Button {
                onCollapse()
            } label: {
                Image(systemName: "chevron.compact.up")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.70))
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(Color.white.opacity(0.08)))
            }
            .buttonStyle(.plain)
            .help("收起回 28pt 极薄刃条")
        }
    }

    private var thinVerticalDivider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.14))
            .frame(width: 1, height: 14)
    }

    @ViewBuilder
    private func appIconView(for path: String) -> some View {
        if FileManager.default.fileExists(atPath: path) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: path))
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 3.5, style: .continuous))
        } else {
            Image(systemName: "app.fill")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(tokens.accent)
        }
    }
}
