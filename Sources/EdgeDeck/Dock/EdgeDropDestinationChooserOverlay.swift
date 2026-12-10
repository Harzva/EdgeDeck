import AppKit
import EdgeDeckCore
import SwiftUI

// MARK: - Destination Chip Frame Preference Key

internal struct EdgeDropDestinationFramesPreferenceKey: PreferenceKey {
    static let defaultValue: [EdgeDropDestination: CGRect] = [:]

    static func reduce(
        value: inout [EdgeDropDestination: CGRect],
        nextValue: () -> [EdgeDropDestination: CGRect]
    ) {
        for (destination, frame) in nextValue() {
            value[destination] = frame
        }
    }
}

// MARK: - 0ms Instant Drop Overlay: Compact Top 3-Slot Override Strip

/// Compact frosted top override strip shown at 0ms on `draggingEntered`.
/// Exposes the 3 explicit override slots (`固定工作台`, `存入文件`, `直传 AI`) while leaving 80%+ of
/// the main canvas below as the safe default 「中转架（随手暂存）」 drop target.
/// Incompatible slots automatically dim and reject hover selection.
internal struct EdgeDropDestinationChooserOverlay: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    @ObservedObject var coordinator: EdgeDropDestinationCoordinator

    var body: some View {
        let tokens = EdgeChromePalette.tokens(
            for: appearanceMode,
            activeSkin: activeSkin,
            colorScheme: colorScheme
        )
        let isDark = tokens.isDark
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: "tray.and.arrow.down.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(tokens.accent)

                Text("直达槽位（默认放中转架）")
                    .font(.system(size: 10.5, weight: .semibold))
                    .tracking(-0.1)
                    .foregroundStyle(tokens.primaryText)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)

                Spacer(minLength: 4)

                if let dragLabel = coordinator.activeDragLabel, !dragLabel.isEmpty {
                    Text(dragLabel)
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(tokens.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .background(
                            Capsule(style: .continuous)
                                .fill(tokens.subtleSurface.opacity(isDark ? 0.92 : 0.96))
                        )
                        .accessibilityIdentifier("edgedeck.dropChooser.dragLabel")
                }
            }

            HStack(spacing: 6) {
                ForEach(EdgeDropDestination.explicitOverrideSlots) { destination in
                    overrideSlotChip(
                        destination,
                        tokens: tokens,
                        reduceMotion: reduceMotion
                    )
                }
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 8)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(.ultraThinMaterial)
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: isDark
                                ? [
                                    tokens.cardTop.opacity(0.92),
                                    tokens.cardBottom.opacity(0.95),
                                ]
                                : [
                                    Color.white.opacity(0.92),
                                    tokens.cardBottom.opacity(0.95),
                                ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
            }
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            tokens.accent.opacity(isDark ? 0.50 : 0.36),
                            isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.08),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1.0
                )
                .allowsHitTesting(false)
        )
        .shadow(
            color: Color.black.opacity(isDark ? 0.34 : 0.12),
            radius: isDark ? 12 : 9,
            y: isDark ? 5 : 3
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("edgedeck.dropChooser.bar")
    }

    private func overrideSlotChip(
        _ destination: EdgeDropDestination,
        tokens: EdgeSkinTokens,
        reduceMotion: Bool
    ) -> some View {
        let isDark = tokens.isDark
        let isCompatible = coordinator.isCompatible(destination)
        let incompatibilityReason = coordinator.incompatibilityReason(for: destination)
        let isSelected = isCompatible && coordinator.selectedDestination == destination
        let isRecommended = isCompatible && coordinator.recommendedOverrideDestination == destination

        let chipTint: Color = {
            switch destination {
            case .workbench:
                return tokens.accent
            case .files:
                return isDark
                    ? Color(red: 0.32, green: 0.72, blue: 0.98)
                    : Color(red: 0.11, green: 0.50, blue: 0.86)
            case .aiApp:
                return isDark
                    ? Color(red: 0.68, green: 0.50, blue: 0.98)
                    : Color(red: 0.45, green: 0.28, blue: 0.86)
            case .staging:
                return tokens.accent
            }
        }()

        return Button {
            guard isCompatible else { return }
            coordinator.selectDestination(destination)
        } label: {
            VStack(spacing: 3.5) {
                ZStack {
                    Circle()
                        .fill(
                            isSelected
                                ? chipTint.opacity(isDark ? 0.28 : 0.18)
                                : tokens.subtleSurface.opacity(isDark ? 0.88 : 0.96)
                        )
                        .frame(width: 24, height: 24)

                    Image(systemName: destination.symbolName)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(
                            isCompatible
                                ? (isSelected ? chipTint : tokens.primaryText.opacity(0.86))
                                : tokens.tertiaryText
                        )
                }

                Text(destination.displayName)
                    .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(
                        isCompatible
                            ? (isSelected ? tokens.primaryText : tokens.secondaryText)
                            : tokens.tertiaryText
                    )
                    .lineLimit(1)
                    .minimumScaleFactor(0.86)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 52)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(
                        isSelected
                            ? chipTint.opacity(isDark ? 0.22 : 0.14)
                            : tokens.subtleSurface.opacity(isDark ? 0.60 : 0.78)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(
                        isSelected
                            ? chipTint.opacity(0.95)
                            : (isRecommended && isCompatible
                                ? chipTint.opacity(isDark ? 0.44 : 0.34)
                                : tokens.hairline),
                        lineWidth: isSelected ? 1.7 : (isRecommended ? 1.0 : 0.75)
                    )
                    .allowsHitTesting(false)
            )
            .opacity(isCompatible ? 1.0 : 0.36)
            .saturation(isCompatible ? 1.0 : 0.2)
            .shadow(
                color: isSelected
                    ? chipTint.opacity(isDark ? 0.34 : 0.20)
                    : .clear,
                radius: isSelected ? 7 : 0,
                y: 1
            )
            .scaleEffect(isSelected && !reduceMotion ? 1.03 : 1.0)
            .animation(
                reduceMotion
                    ? .easeOut(duration: 0.10)
                    : .spring(response: 0.20, dampingFraction: 0.80),
                value: coordinator.selectedDestination
            )
            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!isCompatible)
        .help(incompatibilityReason ?? destination.subtitle)
        .background(
            GeometryReader { proxy in
                Color.clear.preference(
                    key: EdgeDropDestinationFramesPreferenceKey.self,
                    value: [
                        destination: proxy.frame(
                            in: .named(EdgeAppDropTargetCoordinator.coordinateSpaceName)
                        ),
                    ]
                )
            }
        )
        .accessibilityLabel(
            isCompatible
                ? "拖入到\(destination.displayName)"
                : "\(destination.displayName)（不可用：\(incompatibilityReason ?? "不支持此类型")）"
        )
        .accessibilityValue(isCompatible ? (isSelected ? "已选中" : "可用") : "不可用")
        .accessibilityIdentifier("edgedeck.dropChooser.chip.\(destination.rawValue)")
    }
}

// MARK: - 0ms Instant Drop Overlay: 80%+ Main Canvas Safe Drop Surface

/// Full-canvas 0ms instant drop overlay highlighting 80%+ of the dock as the safe default
/// 「中转架（随手暂存）」 drop zone, with the compact 3-slot override strip pinned at the top.
/// All non-slot chrome uses `allowsHitTesting(false)` so drag updates stream smoothly through AppKit.
internal struct EdgeDropMainCanvasOverlay: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    @ObservedObject var coordinator: EdgeDropDestinationCoordinator

    var body: some View {
        let tokens = EdgeChromePalette.tokens(
            for: appearanceMode,
            activeSkin: activeSkin,
            colorScheme: colorScheme
        )
        let isDark = tokens.isDark
        let effective = coordinator.effectiveDestination
        let isDefaultStaging = (effective == .staging)

        VStack(spacing: 8) {
            EdgeDropDestinationChooserOverlay(coordinator: coordinator)

            // 80%+ Main Canvas: Safe Default 「中转架（随手暂存）」
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .opacity(isDefaultStaging ? 0.86 : 0.56)

                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(
                        isDefaultStaging
                            ? tokens.accent.opacity(isDark ? 0.16 : 0.10)
                            : (isDark ? Color.black.opacity(0.28) : Color.white.opacity(0.45))
                    )

                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(
                        isDefaultStaging
                            ? tokens.accent.opacity(isDark ? 0.88 : 0.78)
                            : tokens.hairline.opacity(0.75),
                        style: StrokeStyle(
                            lineWidth: isDefaultStaging ? 1.8 : 1.0,
                            dash: isDefaultStaging ? [7, 4.5] : [4, 4]
                        )
                    )

                VStack(spacing: 10) {
                    ZStack {
                        Circle()
                            .fill(
                                isDefaultStaging
                                    ? tokens.accent.opacity(isDark ? 0.24 : 0.16)
                                    : tokens.subtleSurface.opacity(0.92)
                            )
                            .frame(width: 46, height: 46)

                        Image(systemName: effective.symbolName)
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(isDefaultStaging ? tokens.accent : tokens.primaryText)
                    }

                    VStack(spacing: 4) {
                        Text(isDefaultStaging ? "中转架（随手暂存）" : "松手「\(effective.displayName)」")
                            .font(.system(size: 14, weight: .semibold))
                            .tracking(-0.2)
                            .foregroundStyle(tokens.primaryText)
                            .multilineTextAlignment(.center)

                        Text(isDefaultStaging ? "松手立即暂存，随时拖出 · 不污染工作台" : effective.subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(tokens.secondaryText)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 14)
                    }

                    if let label = coordinator.activeDragLabel, !label.isEmpty {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.down.circle.fill")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(tokens.accent)
                            Text(label)
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(tokens.primaryText)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(
                            Capsule(style: .continuous)
                                .fill(isDark ? tokens.cardTop.opacity(0.88) : Color.white.opacity(0.92))
                        )
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(tokens.hairline, lineWidth: 0.75)
                        )
                    }
                }
                .padding(.horizontal, 16)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .allowsHitTesting(false)
            .background(
                GeometryReader { proxy in
                    Color.clear.preference(
                        key: EdgeDropDestinationFramesPreferenceKey.self,
                        value: [
                            .staging: proxy.frame(
                                in: .named(EdgeAppDropTargetCoordinator.coordinateSpaceName)
                            ),
                        ]
                    )
                }
            )
            .accessibilityElement(children: .combine)
            .accessibilityLabel("中转架（随手暂存），默认安全落点")
            .accessibilityIdentifier("edgedeck.dropChooser.mainCanvas")
        }
        .padding(.horizontal, 10)
        .padding(.top, 4)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("edgedeck.dropChooser.overlay")
    }
}

// MARK: - Target Tab Dashed Insertion Preview Banner

/// Compact dashed insertion banner retained for expanded workbench mode and tests.
internal struct EdgeDropDestinationInsertionBanner: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    @ObservedObject var coordinator: EdgeDropDestinationCoordinator

    var body: some View {
        let tokens = EdgeChromePalette.tokens(
            for: appearanceMode,
            activeSkin: activeSkin,
            colorScheme: colorScheme
        )
        let isDark = tokens.isDark
        let destination = coordinator.effectiveDestination

        HStack(spacing: 8) {
            ZStack {
                Circle()
                    .fill(tokens.accent.opacity(isDark ? 0.24 : 0.14))
                    .frame(width: 24, height: 24)
                Image(systemName: destination.symbolName)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(tokens.accent)
            }

            VStack(alignment: .leading, spacing: 1.5) {
                Text(
                    destination == .staging
                        ? "松手放入「中转架（随手暂存）」"
                        : "松手「\(destination.displayName)」"
                )
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(tokens.primaryText)
                .lineLimit(1)

                if let label = coordinator.activeDragLabel, !label.isEmpty {
                    Text(label)
                        .font(.system(size: 10))
                        .foregroundStyle(tokens.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            Spacer(minLength: 4)

            Image(systemName: "plus.circle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(tokens.accent)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8.5)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(.ultraThinMaterial)
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(
                        isDark
                            ? tokens.cardTop.opacity(0.84)
                            : Color.white.opacity(0.88)
                    )
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(tokens.accent.opacity(isDark ? 0.16 : 0.10))
            }
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    tokens.accent.opacity(isDark ? 0.88 : 0.76),
                    style: StrokeStyle(lineWidth: 1.5, dash: [5, 3.5])
                )
        )
        .shadow(
            color: Color.black.opacity(isDark ? 0.34 : 0.12),
            radius: 10,
            y: 3
        )
        .shadow(
            color: tokens.accent.opacity(isDark ? 0.24 : 0.14),
            radius: 6,
            y: 0
        )
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("edgedeck.dropChooser.insertionBanner")
    }
}
