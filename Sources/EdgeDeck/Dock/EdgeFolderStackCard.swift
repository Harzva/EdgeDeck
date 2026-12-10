import AppKit
import EdgeDeckCore
import SwiftUI

// MARK: - Folder Silhouette Shapes (Pure Vector, Zero Bitmaps)

/// Classic macOS Finder folder backplate with a rounded top-left tab and continuous curves.
private struct EdgeFolderBackplateShape: InsettableShape {
    var insetAmount: CGFloat = 0

    func inset(by amount: CGFloat) -> Self {
        var copy = self
        copy.insetAmount += amount
        return copy
    }

    func path(in rawRect: CGRect) -> Path {
        let rect = rawRect.insetBy(dx: insetAmount, dy: insetAmount)
        guard rect.width > 0, rect.height > 0 else { return Path() }
        let w = rect.width
        let h = rect.height
        let r = min(w, h) * 0.14
        let tabR = min(w, h) * 0.08
        let tabW = w * 0.39
        let tabH = h * 0.165
        let shoulderW = w * 0.09

        var path = Path()
        // Start at top-left after corner radius
        path.move(to: CGPoint(x: rect.minX + tabR, y: rect.minY))
        // Top of tab
        path.addLine(to: CGPoint(x: rect.minX + tabW - tabR, y: rect.minY))
        // Smooth shoulder curve down to main body top
        path.addCurve(
            to: CGPoint(x: rect.minX + tabW + shoulderW, y: rect.minY + tabH),
            control1: CGPoint(x: rect.minX + tabW + shoulderW * 0.28, y: rect.minY),
            control2: CGPoint(x: rect.minX + tabW + shoulderW * 0.42, y: rect.minY + tabH)
        )
        // Main top edge to top-right corner
        path.addLine(to: CGPoint(x: rect.maxX - r, y: rect.minY + tabH))
        path.addQuadCurve(
            to: CGPoint(x: rect.maxX, y: rect.minY + tabH + r),
            control: CGPoint(x: rect.maxX, y: rect.minY + tabH)
        )
        // Right edge to bottom-right corner
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - r))
        path.addQuadCurve(
            to: CGPoint(x: rect.maxX - r, y: rect.maxY),
            control: CGPoint(x: rect.maxX, y: rect.maxY)
        )
        // Bottom edge to bottom-left corner
        path.addLine(to: CGPoint(x: rect.minX + r, y: rect.maxY))
        path.addQuadCurve(
            to: CGPoint(x: rect.minX, y: rect.maxY - r),
            control: CGPoint(x: rect.minX, y: rect.maxY)
        )
        // Left edge back to top-left tab corner
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + tabR))
        path.addQuadCurve(
            to: CGPoint(x: rect.minX + tabR, y: rect.minY),
            control: CGPoint(x: rect.minX, y: rect.minY)
        )
        path.closeSubpath()
        return path
    }
}

/// Rounded front pocket lip / flap aligned with the bottom of the folder backplate.
private struct EdgeFolderFrontLipShape: InsettableShape {
    let topRadius: CGFloat
    let bottomRadius: CGFloat
    var insetAmount: CGFloat = 0

    func inset(by amount: CGFloat) -> Self {
        var copy = self
        copy.insetAmount += amount
        return copy
    }

    func path(in rawRect: CGRect) -> Path {
        let rect = rawRect.insetBy(dx: insetAmount, dy: insetAmount)
        guard rect.width > 0, rect.height > 0 else { return Path() }
        let tr = min(topRadius, rect.height * 0.45, rect.width * 0.25)
        let br = min(bottomRadius, rect.height * 0.55, rect.width * 0.25)

        var path = Path()
        path.move(to: CGPoint(x: rect.minX + tr, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - tr, y: rect.minY))
        path.addQuadCurve(
            to: CGPoint(x: rect.maxX, y: rect.minY + tr),
            control: CGPoint(x: rect.maxX, y: rect.minY)
        )
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - br))
        path.addQuadCurve(
            to: CGPoint(x: rect.maxX - br, y: rect.maxY),
            control: CGPoint(x: rect.maxX, y: rect.maxY)
        )
        path.addLine(to: CGPoint(x: rect.minX + br, y: rect.maxY))
        path.addQuadCurve(
            to: CGPoint(x: rect.minX, y: rect.maxY - br),
            control: CGPoint(x: rect.minX, y: rect.maxY)
        )
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + tr))
        path.addQuadCurve(
            to: CGPoint(x: rect.minX + tr, y: rect.minY),
            control: CGPoint(x: rect.minX, y: rect.minY)
        )
        path.closeSubpath()
        return path
    }
}

// MARK: - Folder Semantic Presentation Helper

private enum EdgeFolderSemanticPresentation {
    private static let codeExtensions: Set<String> = [
        "swift", "ts", "tsx", "js", "jsx", "py", "rs", "go", "c", "cc", "cpp", "h", "hpp",
        "m", "mm", "java", "kt", "rb", "sh", "zsh", "bash", "json", "yaml", "yml", "toml",
        "html", "css", "scss", "sql", "vue", "svelte",
    ]

    static func isCodeExtension(_ raw: String) -> Bool {
        let cleaned = raw.trimmingCharacters(in: CharacterSet(charactersIn: ". ")).lowercased()
        return codeExtensions.contains(cleaned)
    }

    static func badgeExtensionText(from extensions: [String]) -> String? {
        guard let first = extensions.first else { return nil }
        let cleaned = first.trimmingCharacters(in: CharacterSet(charactersIn: ". ")).uppercased()
        guard !cleaned.isEmpty else { return nil }
        return String(cleaned.prefix(5))
    }

    static func symbolName(for kind: EdgeFolderSemanticKind?, isBroken: Bool) -> String {
        if isBroken {
            return "exclamationmark.triangle.fill"
        }
        guard let kind else {
            return "folder.fill"
        }
        switch kind {
        case .empty:
            return "folder"
        case .subfoldersOnly:
            return "folder.badge.gearshape"
        case let .documents(extensions):
            if let first = extensions.first, isCodeExtension(first) {
                return "chevron.left.forwardslash.chevron.right"
            }
            return "doc.text.fill"
        case .cloudPlaceholder:
            return "icloud.fill"
        case .remoteVolume:
            return "externaldrive.fill"
        case .brokenLink:
            return "exclamationmark.triangle.fill"
        case .mixed:
            return "doc.on.doc.fill"
        }
    }

    static func pocketTint(
        for kind: EdgeFolderSemanticKind?,
        isBroken: Bool,
        tokens: EdgeSkinTokens
    ) -> Color {
        if isBroken {
            return EdgeChromePalette.toneColor("error", for: tokens)
        }
        switch kind {
        case .cloudPlaceholder:
            return tokens.isDark
                ? Color(red: 0.35, green: 0.72, blue: 0.98)
                : Color(red: 0.14, green: 0.52, blue: 0.88)
        case .remoteVolume:
            return tokens.accentSecondary
        case .brokenLink:
            return EdgeChromePalette.toneColor("error", for: tokens)
        case .empty:
            return tokens.secondaryText
        default:
            return tokens.accent
        }
    }
}

// MARK: - Grid Tile Folder Pocket Stack Cover Card

/// Tactile macOS Folder Pocket cover used inside `EdgePinnedGridTile` for `.folderLink` items.
/// Supports Visual Media Mode (1–3 fanned thumbnails emerging from a translucent pocket lip)
/// and zero-bitmap Semantic Summary Mode (docs/code/subfolders/empty/cloud/remote/broken).
internal struct EdgeFolderCoverView: View {
    let snapshot: EdgeFolderCoverSnapshot?
    let isAvailable: Bool
    let isHovered: Bool
    let tokens: EdgeSkinTokens
    var usesManagedSymlink: Bool = true
    var suppressesTopRightBadge: Bool = false

    private var isBroken: Bool {
        if !isAvailable { return true }
        if snapshot?.digest.semanticKind == .brokenLink { return true }
        return false
    }

    private var isVisualMedia: Bool {
        !isBroken && (snapshot?.isVisualMediaMode == true)
    }

    var body: some View {
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let hoverActive = isHovered && !reduceMotion
        let semanticKind = snapshot?.digest.semanticKind
        let tint = EdgeFolderSemanticPresentation.pocketTint(
            for: semanticKind,
            isBroken: isBroken,
            tokens: tokens
        )
        let errorColor = EdgeChromePalette.toneColor("error", for: tokens)

        ZStack {
            if isVisualMedia, let thumbs = snapshot?.thumbnails, !thumbs.isEmpty {
                visualPocketStage(
                    thumbnails: thumbs,
                    tint: tint,
                    hoverActive: hoverActive,
                    reduceMotion: reduceMotion
                )
            } else {
                semanticPocketStage(
                    semanticKind: semanticKind,
                    tint: tint,
                    errorColor: errorColor
                )
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 60)
        .overlay(alignment: .topTrailing) {
            if !suppressesTopRightBadge,
               !isBroken,
               let digest = snapshot?.digest,
               digest.itemCount > 0 {
                countCapsule(text: digest.badgeCountText)
                    .padding(.top, 1)
                    .padding(.trailing, 1)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if usesManagedSymlink {
                symlinkMicroBadge(errorColor: errorColor)
                    .padding(.trailing, 3)
                    .padding(.bottom, 1)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityDescription)
    }

    // MARK: Visual Media Pocket Stage (1 / 2 / 3 Fanned Cards)

    private func visualPocketStage(
        thumbnails: [NSImage],
        tint: Color,
        hoverActive: Bool,
        reduceMotion: Bool
    ) -> some View {
        let backBorder = tokens.isDark ? Color.white.opacity(0.22) : Color.white.opacity(0.92)
        let frontBorder = tokens.isDark ? Color.white.opacity(0.38) : Color.white
        let pocketW: CGFloat = 68
        let pocketH: CGFloat = 46

        return ZStack(alignment: .bottom) {
            // 1. Recessed folder silhouette backplate
            folderBackplate(tint: tint, width: pocketW, height: pocketH)
                .offset(y: -1)

            // 2. Fanned thumbnail cards emerging from inside the pocket
            ZStack {
                if thumbnails.count >= 3 {
                    let cardW: CGFloat = 33
                    let cardH: CGFloat = 41

                    fanThumbnailCard(
                        image: thumbnails[2],
                        width: cardW,
                        height: cardH,
                        borderColor: backBorder,
                        shadowRadius: 2.2
                    )
                    .rotationEffect(.degrees(hoverActive ? -14 : -12), anchor: .bottom)
                    .offset(x: hoverActive ? -14.5 : -13, y: 2)

                    fanThumbnailCard(
                        image: thumbnails[1],
                        width: cardW,
                        height: cardH,
                        borderColor: backBorder,
                        shadowRadius: 2.2
                    )
                    .rotationEffect(.degrees(hoverActive ? 14 : 12), anchor: .bottom)
                    .offset(x: hoverActive ? 14.5 : 13, y: 2)

                    fanThumbnailCard(
                        image: thumbnails[0],
                        width: cardW,
                        height: cardH,
                        borderColor: frontBorder,
                        shadowRadius: 3.8
                    )
                    .rotationEffect(.degrees(0), anchor: .bottom)
                    .offset(x: 0, y: hoverActive ? -1.5 : 0)
                } else if thumbnails.count == 2 {
                    let cardW: CGFloat = 35
                    let cardH: CGFloat = 42

                    fanThumbnailCard(
                        image: thumbnails[1],
                        width: cardW,
                        height: cardH,
                        borderColor: backBorder,
                        shadowRadius: 2.4
                    )
                    .rotationEffect(.degrees(hoverActive ? 12 : 10), anchor: .bottom)
                    .offset(x: hoverActive ? 9.5 : 8, y: 2)

                    fanThumbnailCard(
                        image: thumbnails[0],
                        width: cardW,
                        height: cardH,
                        borderColor: frontBorder,
                        shadowRadius: 3.8
                    )
                    .rotationEffect(.degrees(hoverActive ? -7.5 : -6), anchor: .bottom)
                    .offset(x: hoverActive ? -6.5 : -6, y: hoverActive ? -1.5 : 0)
                } else {
                    let cardW: CGFloat = 40
                    let cardH: CGFloat = 43

                    fanThumbnailCard(
                        image: thumbnails[0],
                        width: cardW,
                        height: cardH,
                        borderColor: frontBorder,
                        shadowRadius: 3.8
                    )
                    .rotationEffect(.degrees(hoverActive ? -1.5 : -3), anchor: .bottom)
                    .offset(x: 0, y: hoverActive ? -1.5 : 0)
                }
            }
            .offset(y: -5)
            .animation(
                reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.82),
                value: hoverActive
            )

            // 3. Translucent front pocket lip overlapping bottom ~26% of the cards
            translucentFrontLip(tint: tint, width: pocketW, height: 15.5)
                .offset(y: -1)
        }
        .frame(width: pocketW + 14, height: 58, alignment: .bottom)
    }

    // MARK: Semantic Summary Pocket Stage (Zero Bitmaps)

    private func semanticPocketStage(
        semanticKind: EdgeFolderSemanticKind?,
        tint: Color,
        errorColor: Color
    ) -> some View {
        let pocketW: CGFloat = 64
        let pocketH: CGFloat = 48
        let frontFlapH: CGFloat = 37
        let symbol = EdgeFolderSemanticPresentation.symbolName(for: semanticKind, isBroken: isBroken)
        let glyphColor: Color = {
            if isBroken { return errorColor }
            if semanticKind == .empty {
                return tokens.tertiaryText.opacity(tokens.isDark ? 0.90 : 0.85)
            }
            return tokens.isDark ? Color.white.opacity(0.90) : tint
        }()
        let extPill: String? = {
            if case let .documents(extensions) = semanticKind {
                return EdgeFolderSemanticPresentation.badgeExtensionText(from: extensions)
            }
            return nil
        }()

        return ZStack(alignment: .bottom) {
            folderBackplate(tint: tint, width: pocketW, height: pocketH)

            ZStack {
                EdgeFolderFrontLipShape(topRadius: 5, bottomRadius: 7.5)
                    .fill(
                        tokens.isDark
                            ? tokens.cardTop.opacity(0.76)
                            : Color.white.opacity(0.78)
                    )
                EdgeFolderFrontLipShape(topRadius: 5, bottomRadius: 7.5)
                    .fill(
                        LinearGradient(
                            colors: [
                                tint.opacity(tokens.isDark ? 0.24 : 0.16),
                                tint.opacity(tokens.isDark ? 0.34 : 0.25),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                // Specular top bevel hairline
                VStack(spacing: 0) {
                    LinearGradient(
                        colors: [
                            Color.white.opacity(tokens.isDark ? 0.10 : 0.45),
                            Color.white.opacity(tokens.isDark ? 0.34 : 0.92),
                            Color.white.opacity(tokens.isDark ? 0.10 : 0.45),
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(height: 0.75)
                    .padding(.horizontal, 5)
                    Spacer(minLength: 0)
                }
                EdgeFolderFrontLipShape(topRadius: 5, bottomRadius: 7.5)
                    .strokeBorder(
                        tint.opacity(tokens.isDark ? 0.40 : 0.32),
                        lineWidth: 0.75
                    )

                if let extPill {
                    VStack(spacing: 2.5) {
                        Image(systemName: symbol)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(glyphColor)
                        Text(extPill)
                            .font(.system(size: 7.5, weight: .bold, design: .rounded))
                            .tracking(0.3)
                            .foregroundStyle(tokens.isDark ? Color.white.opacity(0.92) : tint)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(
                                        tokens.isDark
                                            ? Color.white.opacity(0.14)
                                            : tint.opacity(0.14)
                                    )
                            )
                    }
                } else {
                    Image(systemName: symbol)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(glyphColor)
                }
            }
            .frame(width: pocketW, height: frontFlapH)
            .shadow(
                color: Color.black.opacity(tokens.isDark ? 0.24 : 0.08),
                radius: 2,
                y: 1
            )
        }
        .frame(width: pocketW, height: pocketH, alignment: .bottom)
        .offset(y: 2)
    }

    // MARK: Shared Folder Pocket Primitives

    private func folderBackplate(tint: Color, width: CGFloat, height: CGFloat) -> some View {
        ZStack {
            EdgeFolderBackplateShape()
                .fill(
                    tokens.isDark
                        ? tokens.subtleSurface.opacity(0.92)
                        : Color.white.opacity(0.84)
                )
            EdgeFolderBackplateShape()
                .fill(
                    LinearGradient(
                        colors: [
                            tint.opacity(tokens.isDark ? 0.34 : 0.28),
                            tint.opacity(tokens.isDark ? 0.16 : 0.14),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            EdgeFolderBackplateShape()
                .strokeBorder(
                    tint.opacity(tokens.isDark ? 0.36 : 0.30),
                    lineWidth: 0.75
                )
        }
        .frame(width: width, height: height)
    }

    private func translucentFrontLip(tint: Color, width: CGFloat, height: CGFloat) -> some View {
        ZStack {
            EdgeFolderFrontLipShape(topRadius: 3.5, bottomRadius: 7.5)
                .fill(
                    tokens.isDark
                        ? tokens.cardTop.opacity(0.76)
                        : Color.white.opacity(0.76)
                )
            EdgeFolderFrontLipShape(topRadius: 3.5, bottomRadius: 7.5)
                .fill(
                    LinearGradient(
                        colors: [
                            tint.opacity(tokens.isDark ? 0.28 : 0.20),
                            tint.opacity(tokens.isDark ? 0.42 : 0.30),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            VStack(spacing: 0) {
                LinearGradient(
                    colors: [
                        Color.white.opacity(tokens.isDark ? 0.14 : 0.55),
                        Color.white.opacity(tokens.isDark ? 0.44 : 0.95),
                        Color.white.opacity(tokens.isDark ? 0.14 : 0.55),
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(height: 0.75)
                .padding(.horizontal, 4)
                Spacer(minLength: 0)
            }
            EdgeFolderFrontLipShape(topRadius: 3.5, bottomRadius: 7.5)
                .strokeBorder(
                    tint.opacity(tokens.isDark ? 0.44 : 0.36),
                    lineWidth: 0.75
                )
        }
        .frame(width: width, height: height)
        .shadow(
            color: Color.black.opacity(tokens.isDark ? 0.32 : 0.12),
            radius: 2.2,
            y: -1
        )
    }

    private func fanThumbnailCard(
        image: NSImage,
        width: CGFloat,
        height: CGFloat,
        borderColor: Color,
        shadowRadius: CGFloat
    ) -> some View {
        Color.clear
            .frame(width: width, height: height)
            .overlay {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
            }
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: 1.0)
            )
            .shadow(
                color: Color.black.opacity(tokens.isDark ? 0.44 : 0.18),
                radius: shadowRadius,
                y: 1.5
            )
    }

    private func countCapsule(text: String) -> some View {
        Text(verbatim: text)
            .font(.system(size: 8.5, weight: .bold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(.white)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(
                Capsule(style: .continuous)
                    .fill(Color.black.opacity(tokens.isDark ? 0.74 : 0.66))
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(
                        Color.white.opacity(tokens.isDark ? 0.22 : 0.16),
                        lineWidth: 0.5
                    )
            )
            .allowsHitTesting(false)
    }

    private func symlinkMicroBadge(errorColor: Color) -> some View {
        ZStack {
            Circle()
                .fill(tokens.isDark ? tokens.cardTop : Color.white)
            Image(systemName: isBroken ? "exclamationmark" : "link")
                .font(.system(size: 7.5, weight: .bold))
                .foregroundStyle(isBroken ? errorColor : tokens.accent)
        }
        .frame(width: 14, height: 14)
        .overlay(
            Circle()
                .strokeBorder(tokens.hairline, lineWidth: 0.5)
        )
        .shadow(color: Color.black.opacity(tokens.isDark ? 0.28 : 0.10), radius: 1.5, y: 0.5)
        .allowsHitTesting(false)
    }

    private var accessibilityDescription: String {
        if isBroken {
            return "目录已失效"
        }
        if let summary = snapshot?.digest.summaryLabel, !summary.isEmpty {
            return summary
        }
        return "文件夹"
    }
}

// MARK: - List Row Compact Folder Cover Mini-Badge (32x32)

/// Compact 32x32 folder pocket icon for `EdgePinnedItemRow` list mode.
internal struct EdgeFolderRowMiniCoverView: View {
    let snapshot: EdgeFolderCoverSnapshot?
    let isAvailable: Bool
    let tokens: EdgeSkinTokens
    var size: CGFloat = 32
    var usesManagedSymlink: Bool = true

    private var isBroken: Bool {
        if !isAvailable { return true }
        if snapshot?.digest.semanticKind == .brokenLink { return true }
        return false
    }

    private var isVisualMedia: Bool {
        !isBroken && (snapshot?.isVisualMediaMode == true)
    }

    var body: some View {
        let semanticKind = snapshot?.digest.semanticKind
        let tint = EdgeFolderSemanticPresentation.pocketTint(
            for: semanticKind,
            isBroken: isBroken,
            tokens: tokens
        )
        let errorColor = EdgeChromePalette.toneColor("error", for: tokens)
        let pocketW = size * 0.94
        let pocketH = size * 0.78

        ZStack(alignment: .bottomTrailing) {
            ZStack(alignment: .bottom) {
                EdgeFolderBackplateShape()
                    .fill(
                        tokens.isDark
                            ? tokens.subtleSurface.opacity(0.92)
                            : Color.white.opacity(0.86)
                    )
                    .overlay(
                        EdgeFolderBackplateShape()
                            .fill(
                                LinearGradient(
                                    colors: [
                                        tint.opacity(tokens.isDark ? 0.34 : 0.28),
                                        tint.opacity(tokens.isDark ? 0.16 : 0.14),
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                    )
                    .overlay(
                        EdgeFolderBackplateShape()
                            .strokeBorder(tint.opacity(tokens.isDark ? 0.38 : 0.30), lineWidth: 0.65)
                    )
                    .frame(width: pocketW, height: pocketH)

                if isVisualMedia, let thumbs = snapshot?.thumbnails, !thumbs.isEmpty {
                    ZStack {
                        if thumbs.count >= 2 {
                            miniThumbCard(image: thumbs[1], width: 13.5, height: 16.5)
                                .rotationEffect(.degrees(10), anchor: .bottom)
                                .offset(x: 4.5, y: 0)
                            miniThumbCard(image: thumbs[0], width: 14, height: 17)
                                .rotationEffect(.degrees(-7), anchor: .bottom)
                                .offset(x: -3.5, y: -0.5)
                        } else {
                            miniThumbCard(image: thumbs[0], width: 16.5, height: 18)
                                .rotationEffect(.degrees(-3), anchor: .bottom)
                                .offset(y: -0.5)
                        }
                    }
                    .offset(y: -3.5)

                    EdgeFolderFrontLipShape(topRadius: 2.2, bottomRadius: 4.2)
                        .fill(tokens.isDark ? tokens.cardTop.opacity(0.78) : Color.white.opacity(0.78))
                        .overlay(
                            EdgeFolderFrontLipShape(topRadius: 2.2, bottomRadius: 4.2)
                                .fill(tint.opacity(tokens.isDark ? 0.34 : 0.24))
                        )
                        .overlay(
                            EdgeFolderFrontLipShape(topRadius: 2.2, bottomRadius: 4.2)
                                .strokeBorder(tint.opacity(tokens.isDark ? 0.44 : 0.34), lineWidth: 0.6)
                        )
                        .frame(width: pocketW, height: 8.5)
                } else {
                    let symbol = EdgeFolderSemanticPresentation.symbolName(
                        for: semanticKind,
                        isBroken: isBroken
                    )
                    let glyphColor: Color = {
                        if isBroken { return errorColor }
                        if semanticKind == .empty { return tokens.tertiaryText }
                        return tokens.isDark ? Color.white.opacity(0.88) : tint
                    }()

                    EdgeFolderFrontLipShape(topRadius: 2.8, bottomRadius: 4.2)
                        .fill(tokens.isDark ? tokens.cardTop.opacity(0.78) : Color.white.opacity(0.80))
                        .overlay(
                            EdgeFolderFrontLipShape(topRadius: 2.8, bottomRadius: 4.2)
                                .fill(tint.opacity(tokens.isDark ? 0.28 : 0.20))
                        )
                        .overlay(
                            EdgeFolderFrontLipShape(topRadius: 2.8, bottomRadius: 4.2)
                                .strokeBorder(tint.opacity(tokens.isDark ? 0.40 : 0.32), lineWidth: 0.6)
                        )
                        .overlay {
                            Image(systemName: symbol)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(glyphColor)
                        }
                        .frame(width: pocketW, height: pocketH * 0.76)
                }
            }
            .frame(width: size, height: size, alignment: .bottom)

            if usesManagedSymlink {
                ZStack {
                    Circle()
                        .fill(tokens.isDark ? tokens.cardTop : Color.white)
                    Image(systemName: isBroken ? "exclamationmark" : "link")
                        .font(.system(size: max(7, size * 0.22), weight: .bold))
                        .foregroundStyle(isBroken ? errorColor : tokens.accent)
                }
                .frame(width: max(12.5, size * 0.38), height: max(12.5, size * 0.38))
                .offset(x: 2, y: 2)
            }
        }
        .frame(width: size, height: size)
    }

    private func miniThumbCard(image: NSImage, width: CGFloat, height: CGFloat) -> some View {
        Color.clear
            .frame(width: width, height: height)
            .overlay {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
            }
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: 3.2, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 3.2, style: .continuous)
                    .strokeBorder(
                        tokens.isDark ? Color.white.opacity(0.35) : Color.white,
                        lineWidth: 0.75
                    )
            )
            .shadow(color: Color.black.opacity(tokens.isDark ? 0.38 : 0.16), radius: 1.2, y: 0.5)
    }
}
