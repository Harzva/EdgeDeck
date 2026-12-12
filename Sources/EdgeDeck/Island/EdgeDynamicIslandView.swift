import AppKit
import EdgeDeckCore
import SwiftUI

private struct EdgeIslandDropFramesPreferenceKey: PreferenceKey {
    static let defaultValue: [EdgeAppDropRegisteredFrame] = []

    static func reduce(value: inout [EdgeAppDropRegisteredFrame], nextValue: () -> [EdgeAppDropRegisteredFrame]) {
        value.append(contentsOf: nextValue())
    }
}

/// A click opens the complete island from its menu-bar strip. The intermediate
/// banner layout remains available for explicit skin preview snapshots.
@MainActor
public final class EdgeDynamicIslandModel: ObservableObject {
    @Published public var state: EdgeDynamicIslandExpansionState = .compact
    @Published public var layout: EdgeDynamicIslandLayout
    @Published public var stashedDrops: [EdgeIslandDropItem] = []
    @Published public var relayTargets: [EdgeAppDropTargetDescriptor] = []
    @Published public var isDropTargeted: Bool = false
    @Published public var statusNotice: String?
    @Published public var statusNoticeIsSuccess: Bool = false
    @Published public var isRepositioning: Bool = false
    @Published public var horizontalOffset: CGFloat = 0
    @Published public var activeTopSkin: EdgeSkinDefinition?
    @Published public var activeTriEdgeSetName: String?

    public var skinStore: EdgeSkinStore = .shared
    public let appDropCoordinator = EdgeAppDropTargetCoordinator()

    public init(layout: EdgeDynamicIslandLayout, skinStore: EdgeSkinStore = .shared) {
        self.layout = layout
        self.skinStore = skinStore
    }
}

/// Three-State Tiered Top Dynamic Island View.
///
/// Architectural guarantees:
/// - Flush `0pt` against the top screen bezel with G2 continuous concave flared shoulders (`EdgeArchitecturalCurveShape(side: .top)`).
/// - Tiered heights: `.compact` (`menu-bar height`) < `.peek` (`88–100pt`) < `.expanded` (`128–144pt`).
/// - Hardware-Notch aware: on MacBook Notch displays (`layout.notchCutoutWidth > 0`), `.compact` and the upper header band
///   of `.peek`/`.expanded` split cleanly around the physical camera notch while lower bands sit below `notchCutoutHeight`.
/// - Live Tri-Edge Skin showcase: `.compact` renders a circular character avatar badge with neon ring; `.peek`/`.expanded`
///   reveal the top skin artwork at 0.74–0.80 opacity framed via `skin.background.alignment` without clipping the subject.
@MainActor
struct EdgeDynamicIslandView: View {
    @ObservedObject var model: EdgeDynamicIslandModel
    let onPrimaryTap: () -> Void
    let onPasteClipboardDrop: () -> Void
    let onActivateStashedItem: (EdgeIslandDropItem) -> Void
    let onRelayLatestToApp: (EdgeAppDropTargetDescriptor) -> Void
    let onClearStashedItems: () -> Void
    let onOpenFullShelf: () -> Void
    let onOpenTopShelf: () -> Void
    let onCollapse: () -> Void
    let onRepositionDragChanged: () -> Void
    let onRepositionDragEnded: () -> Void
    let onResetHorizontalPosition: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var envActiveSkin

    @State private var isHoveringGrip = false
    @State private var pushedOpenHand = false

    private var effectiveSkin: EdgeSkinDefinition? {
        model.activeTopSkin ?? envActiveSkin
    }

    private var tokens: EdgeSkinTokens {
        EdgeChromePalette.tokens(for: appearanceMode, activeSkin: effectiveSkin, colorScheme: colorScheme)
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
        if let skin = effectiveSkin {
            return Color(nsColor: EdgeChromePalette.nsColor(hexString: skin.palette.baseHex, alpha: isNotchDisplay ? 0.98 : 0.96))
        }
        if isNotchDisplay {
            return Color(red: 0.024, green: 0.026, blue: 0.036).opacity(0.98)
        }
        return Color(red: 0.045, green: 0.050, blue: 0.068).opacity(0.95)
    }

    private var rimGlowOpacity: Double {
        if model.isDropTargeted || model.isRepositioning {
            return 0.98
        }
        switch model.state {
        case .compact:
            return model.stashedDrops.isEmpty ? 0.68 : 0.84
        case .peek:
            return 0.88
        case .expanded:
            return 0.94
        }
    }

    /// Short character / skin title (e.g. "卡卡西" from "卡卡西 · 写轮雷切") for compact badges.
    private var shortSkinTitle: String? {
        guard let name = effectiveSkin?.name.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty else {
            return nil
        }
        let firstPart = name.components(separatedBy: " · ").first?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (firstPart?.isEmpty == false) ? firstPart : name
    }

    private var fullSkinDisplayName: String {
        guard let name = effectiveSkin?.name.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty else {
            return "EdgeDeck 灵动空投"
        }
        return name
    }

    private var compactTitleText: String {
        if let notice = model.statusNotice {
            return notice
        }
        if let skin = effectiveSkin, skin.hasBackgroundImage, let short = shortSkinTitle {
            return "\(short) · 空投"
        }
        return "Drop · 空投直传"
    }

    private var statusBadgeText: String {
        if let notice = model.statusNotice {
            return notice
        }
        if model.isDropTargeted {
            return "松手暂存或直传"
        }
        if !model.stashedDrops.isEmpty {
            return "已暂存 \(model.stashedDrops.count) 项"
        }
        return model.state == .expanded ? "空投工作带" : "就绪 · 拖入直传"
    }

    var body: some View {
        ZStack {
            islandBackdrop
            if !model.layout.isMinimizedBreathingStrip {
                stateContent
                    .padding(.horizontal, max(12, model.layout.flareHeight + 8))
            }
        }
        .frame(width: model.layout.frame.width, height: model.layout.frame.height)
        .animation(.spring(response: 0.30, dampingFraction: 0.84), value: model.state)
        .animation(.easeOut(duration: 0.20), value: effectiveSkin?.id)
        .coordinateSpace(name: EdgeAppDropTargetCoordinator.coordinateSpaceName)
        .onPreferenceChange(EdgeIslandDropFramesPreferenceKey.self) { entries in
            model.appDropCoordinator.syncTargets(entries, scrollViewport: nil)
        }
        .contentShape(islandShape)
        .onTapGesture {
            onPrimaryTap()
        }
        .gesture(
            DragGesture(minimumDistance: 6)
                .onChanged { _ in
                    onRepositionDragChanged()
                }
                .onEnded { _ in
                    onRepositionDragEnded()
                }
        )
        .contextMenu {
            Button("打开完整 Top Shelf") {
                onOpenTopShelf()
            }
            Divider()
            Button("居中重置顶部位置") {
                onResetHorizontalPosition()
            }
            .disabled(abs(model.horizontalOffset) < 1)
        }
    }

    // MARK: - Backdrop + Top Skin Character Artwork Showcase + Venom Neon Rim

    private var islandBackdrop: some View {
        let width = model.layout.frame.width
        let height = model.layout.frame.height

        return ZStack {
            islandShape.fill(baseFillColor)

            if let skin = effectiveSkin,
               let bgSpec = skin.background,
               let rawImage = EdgeSkinBackgroundCache.shared.backgroundImage(for: skin, skinStore: model.skinStore) {
                skinBackdropArtwork(
                    skin: skin,
                    spec: bgSpec,
                    rawImage: rawImage,
                    width: width,
                    height: height
                )
            } else {
                // Fallback theme gradient aura when skin has no background artwork
                LinearGradient(
                    colors: [
                        tokens.accent.opacity(model.state == .compact ? 0.14 : 0.22),
                        tokens.accentSecondary.opacity(model.state == .compact ? 0.08 : 0.16),
                        Color.clear,
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .clipShape(islandShape)
                .allowsHitTesting(false)
            }
        }
        .overlay(
            islandShape
                .stroke(
                    LinearGradient(
                        colors: [
                            tokens.accent.opacity(rimGlowOpacity * 0.50),
                            tokens.accent.opacity(rimGlowOpacity),
                            tokens.accentSecondary.opacity(rimGlowOpacity * 0.90),
                            tokens.accent.opacity(rimGlowOpacity * 0.50),
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    ),
                    lineWidth: model.isDropTargeted ? 1.75 : 1.25
                )
        )
        .shadow(
            color: tokens.accent.opacity(model.isDropTargeted ? 0.45 : (model.state == .compact ? 0.24 : 0.34)),
            radius: model.isDropTargeted ? 10 : (model.state == .compact ? 5 : 8),
            y: 2
        )
    }

    @ViewBuilder
    private func skinBackdropArtwork(
        skin: EdgeSkinDefinition,
        spec: EdgeSkinBackground,
        rawImage: NSImage,
        width: CGFloat,
        height: CGFloat
    ) -> some View {
        let isPortraitArt = rawImage.size.height > rawImage.size.width * 1.15
        let bannerImage = EdgeSkinBackgroundCache.shared.islandBannerImage(for: skin, skinStore: model.skinStore) ?? rawImage

        ZStack {
            if model.state == .compact {
                // Restrained ambient atmospheric tint in .compact (avatar carries the crisp portrait)
                Image(nsImage: bannerImage)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
                    .frame(width: width, height: height, alignment: .center)
                    .opacity(isNotchDisplay ? 0.20 : 0.28)
                    .overlay(
                        LinearGradient(
                            colors: [
                                baseFillColor.opacity(0.68),
                                baseFillColor.opacity(0.48),
                                baseFillColor.opacity(0.68),
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
            } else if isPortraitArt {
                // .peek / .expanded portrait character skin:
                // 1) Wide soft ambient aura wash bleeding the skin's signature colors across the island (no ghost doubling)
                Image(nsImage: bannerImage)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
                    .frame(width: width, height: height, alignment: .center)
                    .blur(radius: 28)
                    .opacity(model.state == .peek ? 0.30 : 0.34)

                // 2) Crisp, unclipped hero character portrait showcase anchored to the unobstructed trailing bay.
                //    Mask is applied directly on the fitted image so its leading edge feathers smoothly with zero hard seam.
                let heroOpacity: Double = model.state == .peek ? 0.78 : 0.80
                let heroScale: CGFloat = model.state == .peek ? 1.06 : 1.04

                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    Image(nsImage: bannerImage)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(height: height)
                        .scaleEffect(heroScale, anchor: .top)
                        .opacity(heroOpacity)
                        .mask(
                            LinearGradient(
                                stops: [
                                    .init(color: .clear, location: 0.00),
                                    .init(color: .black.opacity(0.55), location: 0.14),
                                    .init(color: .black, location: 0.32),
                                    .init(color: .black, location: 0.86),
                                    .init(color: .black.opacity(0.45), location: 1.00),
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .padding(.trailing, max(12, model.layout.flareHeight - 2))
                }
                .frame(width: width, height: height)

                // 3) Localized readability scrim ONLY behind the left interactive text/buttons,
                //    keeping the trailing character showcase crisp and bright.
                LinearGradient(
                    stops: [
                        .init(color: baseFillColor.opacity(0.56), location: 0.00),
                        .init(color: baseFillColor.opacity(0.36), location: 0.48),
                        .init(color: baseFillColor.opacity(0.10), location: 0.70),
                        .init(color: Color.clear, location: 0.84),
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )

                // Subtle bottom-edge contrast anchor for lower pills
                LinearGradient(
                    stops: [
                        .init(color: baseFillColor.opacity(0.16), location: 0.00),
                        .init(color: Color.clear, location: 0.34),
                        .init(color: baseFillColor.opacity(0.22), location: 1.00),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            } else {
                // Landscape / wide custom skin banner: full-bleed alignment framing at 0.74–0.78 opacity
                let swiftAlignment = EdgeChromePalette.swiftUIAlignment(for: spec.alignment)
                Image(nsImage: rawImage)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
                    .frame(width: width, height: height, alignment: swiftAlignment)
                    .opacity(model.state == .peek ? 0.74 : 0.78)
                    .overlay(
                        LinearGradient(
                            stops: [
                                .init(color: baseFillColor.opacity(0.52), location: 0.00),
                                .init(color: baseFillColor.opacity(0.24), location: 0.50),
                                .init(color: baseFillColor.opacity(0.16), location: 1.00),
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
            }
        }
        .frame(width: width, height: height)
        .clipShape(islandShape)
        .allowsHitTesting(false)
    }

    // MARK: - Circular Character Avatar Badge (Compact & Header Identity)

    private func characterAvatarBadge(size: CGFloat, showLiveDot: Bool = true) -> some View {
        let ringGradient = AngularGradient(
            colors: [
                tokens.accent,
                tokens.accentSecondary,
                Color.white.opacity(0.85),
                tokens.accent,
            ],
            center: .center
        )
        let avatarImage: NSImage? = {
            guard let skin = effectiveSkin, skin.hasBackgroundImage else { return nil }
            return EdgeSkinBackgroundCache.shared.islandAvatarImage(for: skin, skinStore: model.skinStore)
        }()

        return ZStack(alignment: .bottomTrailing) {
            Group {
                if let avatarImage {
                    Image(nsImage: avatarImage)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fill)
                        .frame(width: size, height: size)
                        .clipShape(Circle())
                } else {
                    // Graceful theme gradient emblem when the active skin has no background image
                    ZStack {
                        Circle()
                            .fill(
                                LinearGradient(
                                    colors: [
                                        tokens.accent.opacity(0.92),
                                        tokens.accentSecondary.opacity(0.86),
                                        baseFillColor,
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                        Image(systemName: "sparkles")
                            .font(.system(size: size * 0.44, weight: .bold))
                            .foregroundStyle(Color.white.opacity(0.96))
                            .shadow(color: Color.black.opacity(0.35), radius: 1.5, y: 0.5)
                    }
                    .frame(width: size, height: size)
                }
            }
            .overlay(
                Circle()
                    .strokeBorder(ringGradient, lineWidth: size >= 24 ? 1.65 : 1.35)
            )
            .shadow(color: tokens.accent.opacity(0.55), radius: 4, y: 0.5)

            if showLiveDot {
                let isGreen = model.isDropTargeted || model.statusNoticeIsSuccess
                let dotColor = isGreen ? EdgeLiveRunningDot.emeraldColor(isDark: true) : tokens.accent
                Circle()
                    .fill(dotColor)
                    .frame(width: 6.5, height: 6.5)
                    .overlay(
                        Circle()
                            .stroke(Color.black.opacity(0.85), lineWidth: 1.1)
                    )
                    .offset(x: 1, y: 1)
            }
        }
        .frame(width: size, height: size)
    }

    // MARK: - State Content Router

    @ViewBuilder
    private var stateContent: some View {
        switch model.state {
        case .compact:
            compactRow
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("展开顶部灵动岛")
                .accessibilityValue(compactTitleText)
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { onPrimaryTap() }
                .accessibilityIdentifier("edgedeck.island.expand")
        case .peek:
            peekContent
        case .expanded:
            expandedContent
        }
    }

    // MARK: - 1. Compact menu bar row

    @ViewBuilder
    private var compactRow: some View {
        if isNotchDisplay {
            HStack(spacing: 0) {
                compactLeftEar
                    .frame(maxWidth: .infinity, alignment: .leading)

                Spacer()
                    .frame(width: model.layout.notchCutoutWidth + 10)

                compactRightEar
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        } else {
            HStack(spacing: 8) {
                dragGripHandle

                characterAvatarBadge(size: min(25, model.layout.frame.height - 5), showLiveDot: true)

                Text(compactTitleText)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.94))
                    .shadow(color: Color.black.opacity(0.45), radius: 2, y: 1)
                    .lineLimit(1)

                Spacer(minLength: 4)

                if !model.stashedDrops.isEmpty {
                    stashedCountBadge
                } else {
                    Image(systemName: "tray.and.arrow.down.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(tokens.accent.opacity(0.92))
                }
            }
        }
    }

    private var compactLeftEar: some View {
        HStack(spacing: 6) {
            characterAvatarBadge(size: min(24, model.layout.frame.height - 5), showLiveDot: true)

            Text(shortSkinTitle ?? "空投")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.92))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
    }

    private var compactRightEar: some View {
        HStack(spacing: 5) {
            if let notice = model.statusNotice {
                Text(notice)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(
                        model.statusNoticeIsSuccess
                            ? EdgeLiveRunningDot.emeraldColor(isDark: true)
                            : tokens.accent
                    )
                    .lineLimit(1)
            } else if !model.stashedDrops.isEmpty {
                stashedCountBadge
            } else {
                Image(systemName: "tray.and.arrow.down.fill")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(tokens.accent.opacity(0.88))
                Text("拖入即传")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.68))
                    .lineLimit(1)
            }
        }
    }

    private var stashedCountBadge: some View {
        Text("\(model.stashedDrops.count)")
            .font(.system(size: 10.5, weight: .bold).monospacedDigit())
            .foregroundStyle(Color.black.opacity(0.92))
            .padding(.horizontal, 6.5)
            .padding(.vertical, 2)
            .background(Capsule(style: .continuous).fill(tokens.accent))
    }

    // MARK: - 2. Peek State (88–100pt Skin Banner Preview + Upper Identity Band + Lower Drop & Quick-Send Band)

    private var peekContent: some View {
        VStack(alignment: .leading, spacing: isNotchDisplay ? 8 : 7) {
            // Upper Band: Current Top Skin / Tri-Edge Set Name + Status Badge
            upperSkinHeaderBand(showCollapseButton: false)
                .frame(height: isNotchDisplay ? max(30, model.layout.notchCutoutHeight - 4) : 30)

            // Lower Band: Crisp File Staging Drop Slot + Antigravity / ChatGPT / Claude Quick-Send Pills
            HStack(spacing: 6.5) {
                dropSlotPill(compact: false)

                if !model.relayTargets.isEmpty {
                    relayTargetsStrip(maxCount: 3, allowClickRelay: !model.stashedDrops.isEmpty)
                }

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
                        .padding(.horizontal, 8)
                        .frame(height: 30)
                        .background(
                            Capsule(style: .continuous)
                                .fill(Color.black.opacity(0.54))
                        )
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(tokens.accent.opacity(0.55), lineWidth: 0.9)
                        )
                    }
                    .buttonStyle(.plain)
                    .help("打开暂存架查看已收录空投项")
                }

                Spacer(minLength: 2)
            }
            .frame(height: 34)
        }
        .padding(.top, isNotchDisplay ? 4 : 7)
        .padding(.bottom, isNotchDisplay ? 10 : 9)
    }

    // MARK: - 3. Expanded State (128–144pt Full Top Skin Banner + Staged Files Preview + More Quick-Send + Top Shelf)

    private var expandedContent: some View {
        VStack(alignment: .leading, spacing: 7) {
            // Band 1: Header (Skin / Tri-Edge Set Name + Status Badge + Collapse)
            upperSkinHeaderBand(showCollapseButton: true)
                .frame(height: isNotchDisplay ? max(30, model.layout.notchCutoutHeight - 4) : 30)

            // Band 2: File Staging Drop Slot + Paste + Staged Files Preview List
            HStack(spacing: 7) {
                dropSlotPill(compact: true)
                pasteDropButton

                thinVerticalDivider

                if model.stashedDrops.isEmpty {
                    HStack(spacing: 5) {
                        Image(systemName: "photo.on.rectangle.angled")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.58))
                        Text("暂存预览区 · 拖入文件/截图或点粘贴")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.68))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .background(
                        Capsule(style: .continuous)
                            .fill(Color.black.opacity(0.40))
                    )
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75)
                    )
                } else {
                    stashedChipsStrip(maxCount: 3)
                    Button {
                        onClearStashedItems()
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.76))
                            .frame(width: 28, height: 28)
                            .background(Circle().fill(Color.black.opacity(0.46)))
                            .overlay(Circle().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.75))
                    }
                    .buttonStyle(.plain)
                    .help("清空顶部空投暂存记录")
                }

                Spacer(minLength: 4)
            }
            .frame(height: 34)

            // Band 3: Expanded Quick-Send Targets + One-Click Top Shelf Button
            HStack(spacing: 7) {
                HStack(spacing: 4) {
                    Image(systemName: "paperplane.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(tokens.accent)
                    Text("直传")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.84))
                }
                .padding(.horizontal, 8)
                .frame(height: 30)
                .background(
                    Capsule(style: .continuous)
                        .fill(Color.black.opacity(0.46))
                )

                if !model.relayTargets.isEmpty {
                    relayTargetsStrip(maxCount: 5, allowClickRelay: true)
                }

                Spacer(minLength: 6)

                topShelfButton
            }
            .frame(height: 34)
        }
        .padding(.top, isNotchDisplay ? 4 : 8)
        .padding(.bottom, isNotchDisplay ? 12 : 10)
    }

    // MARK: - Shared Upper Band & Interactive Subcomponents

    @ViewBuilder
    private func upperSkinHeaderBand(showCollapseButton: Bool) -> some View {
        if isNotchDisplay {
            HStack(spacing: 0) {
                HStack(spacing: 5.5) {
                    characterAvatarBadge(size: 22, showLiveDot: false)
                    Text(fullSkinDisplayName)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.96))
                        .shadow(color: Color.black.opacity(0.55), radius: 2, y: 1)
                        .lineLimit(1)
                    if let setName = model.activeTriEdgeSetName {
                        triEdgeSetPill(setName, compact: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Spacer()
                    .frame(width: model.layout.notchCutoutWidth + 12)

                HStack(spacing: 6) {
                    statusPillBadge
                    if showCollapseButton {
                        collapseButton
                    }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        } else {
            // Keep identity, tri-edge set & status badge grouped cleanly on the left-center
            // so the trailing character portrait's face & eyes remain 100% unobstructed.
            HStack(spacing: 7.5) {
                dragGripHandle

                characterAvatarBadge(size: 23, showLiveDot: false)

                Text(fullSkinDisplayName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.98))
                    .shadow(color: Color.black.opacity(0.60), radius: 2.5, y: 1)
                    .lineLimit(1)

                if let setName = model.activeTriEdgeSetName {
                    triEdgeSetPill(setName, compact: false)
                }

                statusPillBadge

                Spacer(minLength: 6)

                if showCollapseButton {
                    collapseButton
                }
            }
        }
    }

    private func triEdgeSetPill(_ setName: String, compact: Bool = false) -> some View {
        HStack(spacing: 3.5) {
            Image(systemName: "rectangle.3.group.fill")
                .font(.system(size: 9, weight: .semibold))
            Text(compact ? setName : "\(setName) · 顶缘")
                .font(.system(size: 10.5, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(tokens.accent)
        .padding(.horizontal, 7.5)
        .padding(.vertical, 3)
        .background(
            Capsule(style: .continuous)
                .fill(Color.black.opacity(0.52))
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(tokens.accent.opacity(0.45), lineWidth: 0.8)
        )
    }

    private var statusPillBadge: some View {
        let isGreen = model.isDropTargeted || model.statusNoticeIsSuccess
        let dotColor = isGreen ? EdgeLiveRunningDot.emeraldColor(isDark: true) : tokens.accent
        return HStack(spacing: 5) {
            Circle()
                .fill(dotColor)
                .frame(width: 6, height: 6)
                .shadow(color: dotColor.opacity(0.85), radius: 2.5)
            Text(statusBadgeText)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.92))
                .lineLimit(1)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(
            Capsule(style: .continuous)
                .fill(Color.black.opacity(0.56))
                .overlay(
                    Capsule(style: .continuous)
                        .fill(model.statusNoticeIsSuccess ? dotColor.opacity(0.18) : Color.clear)
                )
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(
                    model.statusNoticeIsSuccess ? dotColor.opacity(0.65) : Color.white.opacity(0.18),
                    lineWidth: 0.8
                )
        )
    }

    private var topShelfButton: some View {
        Button {
            onOpenTopShelf()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "rectangle.topthird.inset.filled")
                    .font(.system(size: 11, weight: .semibold))
                Text("Top Shelf")
                    .font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(Color.white.opacity(0.98))
            .padding(.horizontal, 11)
            .frame(height: 30)
            .background(
                Capsule(style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                tokens.accent.opacity(0.75),
                                tokens.accentSecondary.opacity(0.58),
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .overlay(
                        Capsule(style: .continuous)
                            .fill(Color.black.opacity(0.24))
                    )
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(Color.white.opacity(0.32), lineWidth: 0.9)
            )
            .shadow(color: tokens.accent.opacity(0.35), radius: 4, y: 1)
        }
        .buttonStyle(.plain)
        .help("一键展开顶部完整 Top Shelf 工作台")
    }

    private var collapseButton: some View {
        Button {
            onCollapse()
        } label: {
            Image(systemName: "chevron.compact.up")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(Color.white.opacity(0.85))
                .frame(width: 26, height: 26)
                .background(Circle().fill(Color.black.opacity(0.50)))
                .overlay(Circle().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8))
        }
        .buttonStyle(.plain)
        .help("收起回顶部极简头像条")
        .accessibilityLabel("收起顶部灵动岛")
        .accessibilityIdentifier("edgedeck.island.collapse")
    }

    private var dragGripHandle: some View {
        VStack(spacing: 2) {
            ForEach(0..<3, id: \.self) { _ in
                HStack(spacing: 2) {
                    Circle().frame(width: 2, height: 2)
                    Circle().frame(width: 2, height: 2)
                }
            }
        }
        .foregroundStyle(
            model.isRepositioning
                ? tokens.accent
                : (isHoveringGrip ? tokens.accent.opacity(0.95) : Color.white.opacity(0.45))
        )
        .frame(width: 16, height: min(24, model.layout.frame.height - 2))
        .background(
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(
                    model.isRepositioning
                        ? tokens.accent.opacity(0.22)
                        : (isHoveringGrip ? Color.white.opacity(0.12) : Color.clear)
                )
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            isHoveringGrip = hovering
            if hovering {
                if !pushedOpenHand {
                    NSCursor.openHand.push()
                    pushedOpenHand = true
                }
            } else if pushedOpenHand {
                NSCursor.pop()
                pushedOpenHand = false
            }
        }
        .onDisappear {
            if pushedOpenHand {
                NSCursor.pop()
                pushedOpenHand = false
            }
        }
        .onTapGesture(count: 2) {
            onResetHorizontalPosition()
        }
        .help("左右拖动调整顶部位置 · 双击居中重置")
    }

    private func dropSlotPill(compact: Bool) -> some View {
        let labelText: String = {
            if model.isDropTargeted {
                return "松手暂存 · 移至应用直传"
            }
            return compact ? "拖入空投槽" : "拖入文件 / 图片暂存"
        }()

        return HStack(spacing: 6) {
            Image(systemName: model.isDropTargeted ? "arrow.down.doc.fill" : "tray.and.arrow.down.fill")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(tokens.accent)

            Text(labelText)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.96))
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .frame(height: 30)
        .background(
            Capsule(style: .continuous)
                .fill(Color.black.opacity(model.isDropTargeted ? 0.68 : 0.54))
                .overlay(
                    Capsule(style: .continuous)
                        .fill(tokens.accent.opacity(model.isDropTargeted ? 0.24 : 0.12))
                )
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(
                    tokens.accent.opacity(model.isDropTargeted ? 0.96 : 0.62),
                    style: StrokeStyle(lineWidth: 1.05, dash: model.isDropTargeted ? [] : [3.5, 2.5])
                )
        )
    }

    private var pasteDropButton: some View {
        Button {
            onPasteClipboardDrop()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "doc.on.clipboard")
                    .font(.system(size: 11, weight: .semibold))
                Text("粘贴")
                    .font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(Color.white.opacity(0.92))
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(
                Capsule(style: .continuous)
                    .fill(Color.black.opacity(0.52))
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8)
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
                    HStack(spacing: 5) {
                        stashedItemThumbnail(item)
                        Text(item.title)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.94))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: 112)
                    }
                    .padding(.horizontal, 8.5)
                    .frame(height: 30)
                    .background(
                        Capsule(style: .continuous)
                            .fill(Color.black.opacity(0.54))
                    )
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8)
                    )
                }
                .buttonStyle(.plain)
                .help("点击复制「\(item.title)」以便立即粘贴")
            }
        }
    }

    @ViewBuilder
    private func stashedItemThumbnail(_ item: EdgeIslandDropItem) -> some View {
        if item.kind == .image,
           FileManager.default.fileExists(atPath: item.target),
           let nsImg = NSImage(contentsOfFile: item.target) {
            Image(nsImage: nsImg)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: 16, height: 16)
                .clipShape(RoundedRectangle(cornerRadius: 3.5, style: .continuous))
        } else {
            Image(systemName: item.symbolName)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(tokens.accent)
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
                    HStack(spacing: 5) {
                        appIconView(for: target.appPath)
                            .frame(width: 16, height: 16)

                        Text(isSpringLoaded ? "已切出" : target.appName)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Color.white.opacity(isHovered ? 1.0 : 0.94))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .padding(.horizontal, 9.5)
                    .frame(height: 30)
                    .background(
                        Capsule(style: .continuous)
                            .fill(Color.black.opacity(isHovered ? 0.72 : 0.56))
                            .overlay(
                                Capsule(style: .continuous)
                                    .fill(isHovered ? tokens.accent.opacity(0.36) : Color.white.opacity(0.06))
                            )
                    )
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(
                                isHovered ? tokens.accent : Color.white.opacity(0.22),
                                lineWidth: isHovered ? 1.3 : 0.85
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

    private var thinVerticalDivider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.20))
            .frame(width: 1, height: 18)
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
