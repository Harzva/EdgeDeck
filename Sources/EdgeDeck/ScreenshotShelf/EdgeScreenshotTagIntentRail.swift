import AppKit
import EdgeDeckCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Left-Edge Drag-to-Tag Intent Rail (Apple / Raycast Obsidian Liquid-Glass Overlay)

/// Frosted floating rail overlaid along the leading edge of the Screenshot Shelf during internal drags.
/// Supports dropping 1 or N dragged screenshots onto:
/// - any existing tag (idempotent batch tag with Undo feedback);
/// - `+ 新建标签` (two-step: completes drop and immediately opens an inline tag-name editor);
/// - footer quick intents (`收藏固定`, `复制图片`, and optional `发给 Claude`).
struct EdgeScreenshotTagIntentRail: View {
    private static let claudeTerracottaTint = Color(red: 0.87, green: 0.48, blue: 0.35) // #DE7A59

    @ObservedObject var tagStore: EdgeScreenshotTagStore
    @ObservedObject var dragState: EdgeScreenshotInternalDragState
    let validPaths: Set<String>
    let tokens: EdgeSkinTokens
    let onTargetingChanged: @MainActor (Bool) -> Void
    let onDropTag: @MainActor (EdgeScreenshotTag, [URL]) -> Void
    let onDropCreateNewTag: @MainActor ([URL]) -> Void
    let onDropPin: @MainActor ([URL]) -> Void
    let onDropCopyImages: @MainActor ([URL]) -> Void
    let onDropSendToClaude: (@MainActor ([URL]) -> Void)?

    @State private var activeDropTargetIDs: Set<String> = []

    private var draggedCount: Int {
        max(1, dragState.draggedItems.count)
    }

    private var headerBadgeText: String {
        if !dragState.draggedItems.isEmpty {
            return "\(dragState.draggedItems.count) 张"
        }
        return "松手生效"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            headerView

            VStack(alignment: .leading, spacing: 4) {
                sectionMicroHeader("标签")

                VStack(alignment: .leading, spacing: 2) {
                    if tagStore.tags.isEmpty {
                        Text("拖至下方新建标签")
                            .font(.system(size: 10.5, weight: .regular))
                            .foregroundStyle(tokens.tertiaryText.opacity(0.85))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 6)
                    } else if tagStore.tags.count <= 6 {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(tagStore.tags) { tag in
                                tagDropRow(tag)
                            }
                        }
                    } else {
                        ScrollView(.vertical, showsIndicators: false) {
                            VStack(alignment: .leading, spacing: 2) {
                                ForEach(tagStore.tags) { tag in
                                    tagDropRow(tag)
                                }
                            }
                            .padding(.vertical, 1)
                        }
                        .frame(height: 174)
                    }

                    createNewTagDropRow
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                sectionMicroHeader("快捷动作")

                VStack(alignment: .leading, spacing: 2) {
                    quickIntentDropRow(
                        targetID: "intent:pin",
                        title: "收藏固定",
                        symbolName: "pin.fill",
                        tint: tokens.accent
                    ) { urls in
                        onDropPin(urls)
                    }

                    quickIntentDropRow(
                        targetID: "intent:copy",
                        title: "复制图片",
                        symbolName: "photo.on.rectangle",
                        tint: tokens.accent
                    ) { urls in
                        onDropCopyImages(urls)
                    }

                    if let onDropSendToClaude {
                        quickIntentDropRow(
                            targetID: "intent:claude",
                            title: "发给 Claude",
                            symbolName: "sparkles",
                            tint: Self.claudeTerracottaTint
                        ) { urls in
                            onDropSendToClaude(urls)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 11)
        .frame(width: 152)
        .background(railSurfaceBackground)
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(tokens.isDark ? 0.22 : 0.55),
                            Color.white.opacity(tokens.isDark ? 0.05 : 0.12),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.75
                )
                .allowsHitTesting(false)
        )
        .shadow(
            color: Color.black.opacity(tokens.isDark ? 0.46 : 0.16),
            radius: 20,
            x: 4,
            y: 8
        )
        .onDisappear {
            if !activeDropTargetIDs.isEmpty {
                activeDropTargetIDs.removeAll()
                onTargetingChanged(false)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("edgedeck.screenshots.tagIntentRail")
    }

    // MARK: - Subviews

    private var headerView: some View {
        HStack(spacing: 5) {
            Text("拖入打标")
                .font(.system(size: 11.5, weight: .semibold))
                .tracking(-0.15)
                .foregroundStyle(tokens.primaryText)
                .lineLimit(1)

            Spacer(minLength: 2)

            Text(headerBadgeText)
                .font(.system(size: 9.5, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(tokens.accent)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                    Capsule(style: .continuous)
                        .fill(tokens.accent.opacity(tokens.isDark ? 0.18 : 0.12))
                )
        }
        .padding(.horizontal, 5)
    }

    private func sectionMicroHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(tokens.tertiaryText.opacity(0.78))
            .padding(.horizontal, 7)
    }

    private var railSurfaceBackground: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .fill(.ultraThinMaterial)

            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .fill(
                    tokens.isDark
                        ? Color(red: 0.085, green: 0.095, blue: 0.125).opacity(0.76)
                        : Color.white.opacity(0.74)
                )

            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(tokens.isDark ? 0.07 : 0.24),
                            Color.clear,
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
        }
    }

    private func tagDropRow(_ tag: EdgeScreenshotTag) -> some View {
        let targetID = "tag:\(tag.id)"
        let isTargeted = activeDropTargetIDs.contains(targetID)
        let dotColor = EdgeChromePalette.color(hexString: tag.colorHex, fallback: 0x5B7CFA)
        let itemCount = tagStore.count(for: tag.id, in: validPaths)

        return HStack(spacing: 7) {
            Circle()
                .fill(dotColor)
                .frame(width: 6.5, height: 6.5)
                .shadow(
                    color: isTargeted ? dotColor.opacity(0.55) : .clear,
                    radius: isTargeted ? 3.5 : 0
                )
                .frame(width: 16, height: 16)

            Text(tag.name)
                .font(.system(size: 11, weight: isTargeted ? .semibold : .medium))
                .foregroundStyle(tokens.primaryText)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 2)

            if isTargeted {
                targetedCountPill(tint: dotColor)
            } else if itemCount > 0 {
                Text("\(itemCount)")
                    .font(.system(size: 9.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(tokens.tertiaryText.opacity(0.82))
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 5.5)
        .background(hoverHighlightSurface(isTargeted: isTargeted, tint: dotColor))
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .animation(.easeOut(duration: 0.12), value: isTargeted)
        .onDrop(of: [.fileURL], isTargeted: targetedBinding(for: targetID)) { providers in
            handleRailDrop(providers: providers, targetID: targetID) { urls in
                onDropTag(tag, urls)
            }
        }
        .accessibilityIdentifier("edgedeck.screenshots.rail.tag.\(tag.id)")
    }

    private var createNewTagDropRow: some View {
        let targetID = "intent:newTag"
        let isTargeted = activeDropTargetIDs.contains(targetID)

        return HStack(spacing: 7) {
            ZStack {
                Circle()
                    .fill(tokens.accent.opacity(tokens.isDark ? 0.22 : 0.14))
                    .frame(width: 16, height: 16)
                Image(systemName: "plus")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(tokens.accent)
            }

            Text("新建标签")
                .font(.system(size: 11, weight: isTargeted ? .semibold : .medium))
                .foregroundStyle(isTargeted ? tokens.primaryText : tokens.secondaryText)
                .lineLimit(1)

            Spacer(minLength: 2)

            if isTargeted {
                targetedCountPill(tint: tokens.accent)
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 5.5)
        .background(hoverHighlightSurface(isTargeted: isTargeted, tint: tokens.accent))
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .animation(.easeOut(duration: 0.12), value: isTargeted)
        .onDrop(of: [.fileURL], isTargeted: targetedBinding(for: targetID)) { providers in
            handleRailDrop(providers: providers, targetID: targetID) { urls in
                onDropCreateNewTag(urls)
            }
        }
        .accessibilityIdentifier("edgedeck.screenshots.rail.newTag")
    }

    private func quickIntentDropRow(
        targetID: String,
        title: String,
        symbolName: String,
        tint: Color,
        action: @escaping @MainActor ([URL]) -> Void
    ) -> some View {
        let isTargeted = activeDropTargetIDs.contains(targetID)

        return HStack(spacing: 7) {
            Image(systemName: symbolName)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(isTargeted ? tint : tokens.secondaryText.opacity(0.90))
                .frame(width: 16, height: 16)

            Text(title)
                .font(.system(size: 11, weight: isTargeted ? .semibold : .medium))
                .foregroundStyle(tokens.primaryText)
                .lineLimit(1)

            Spacer(minLength: 2)

            if isTargeted {
                targetedCountPill(tint: tint)
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 5.5)
        .background(hoverHighlightSurface(isTargeted: isTargeted, tint: tint))
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .animation(.easeOut(duration: 0.12), value: isTargeted)
        .onDrop(of: [.fileURL], isTargeted: targetedBinding(for: targetID)) { providers in
            handleRailDrop(providers: providers, targetID: targetID, action: action)
        }
        .accessibilityIdentifier("edgedeck.screenshots.rail.\(targetID)")
    }

    @ViewBuilder
    private func hoverHighlightSurface(isTargeted: Bool, tint: Color) -> some View {
        if isTargeted {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(tint.opacity(tokens.isDark ? 0.24 : 0.14))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(
                            tint.opacity(tokens.isDark ? 0.82 : 0.68),
                            lineWidth: 1.0
                        )
                        .allowsHitTesting(false)
                )
        } else {
            Color.clear
        }
    }

    private func targetedCountPill(tint: Color) -> some View {
        Text("+\(draggedCount)")
            .font(.system(size: 9, weight: .bold))
            .monospacedDigit()
            .foregroundStyle(.white)
            .padding(.horizontal, 5.5)
            .padding(.vertical, 1.5)
            .background(Capsule(style: .continuous).fill(tint))
            .shadow(color: tint.opacity(0.42), radius: 4, y: 1)
    }

    // MARK: - Drop Targeting & Payload Extraction

    private func targetedBinding(for targetID: String) -> Binding<Bool> {
        Binding(
            get: { activeDropTargetIDs.contains(targetID) },
            set: { isNowTargeted in
                if isNowTargeted {
                    activeDropTargetIDs.insert(targetID)
                } else {
                    activeDropTargetIDs.remove(targetID)
                }
                onTargetingChanged(!activeDropTargetIDs.isEmpty)
            }
        )
    }

    private func handleRailDrop(
        providers: [NSItemProvider],
        targetID: String,
        action: @escaping @MainActor ([URL]) -> Void
    ) -> Bool {
        activeDropTargetIDs.remove(targetID)
        onTargetingChanged(!activeDropTargetIDs.isEmpty)

        // Fast synchronous path for internal multi-image shelf drags
        let internalURLs = dragState.draggedItems.map(\.url)
        if !internalURLs.isEmpty {
            Task { @MainActor in
                action(internalURLs)
            }
            return true
        }

        // External file drop path
        return EdgePinnedDropHelper.extractPayload(providers: providers) { urls, _ in
            let imageURLs = urls.filter { url in
                guard url.isFileURL else { return false }
                let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                return !isDir && EdgeScreenshotShelfStore.supportedExtensions.contains(url.pathExtension.lowercased())
            }
            guard !imageURLs.isEmpty else { return }
            action(imageURLs)
        }
    }
}
