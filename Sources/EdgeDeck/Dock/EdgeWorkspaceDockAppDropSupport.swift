import AppKit
import EdgeDeckCore
import SwiftUI

// MARK: - Dock App Drop Target Frame & Scroll Viewport Preference Keys

internal struct EdgeAppDropFramesPreferenceKey: PreferenceKey {
    static let defaultValue: [EdgeAppDropRegisteredFrame] = []

    static func reduce(value: inout [EdgeAppDropRegisteredFrame], nextValue: () -> [EdgeAppDropRegisteredFrame]) {
        value.append(contentsOf: nextValue())
    }
}

internal struct EdgeAppDropViewportPreferenceKey: PreferenceKey {
    static let defaultValue: CGRect? = nil

    static func reduce(value: inout CGRect?, nextValue: () -> CGRect?) {
        if let next = nextValue() {
            value = next
        }
    }
}

// MARK: - Row / Grid / Compact Rail Visual Highlight & Spring-Load Pill

internal enum EdgeAppDropVisualStyle: Sendable {
    case listRow
    case gridTile
    case compactRailIcon
}

private struct EdgeAppDropTargetModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    let descriptor: EdgeAppDropTargetDescriptor?
    @ObservedObject var coordinator: EdgeAppDropTargetCoordinator
    let style: EdgeAppDropVisualStyle
    let cornerRadius: CGFloat
    let clipsToScrollViewport: Bool

    func body(content: Content) -> some View {
        if let descriptor {
            let tokens = EdgeChromePalette.tokens(
                for: appearanceMode,
                activeSkin: activeSkin,
                colorScheme: colorScheme
            )
            let emerald = EdgeLiveRunningDot.emeraldColor(isDark: tokens.isDark)
            let isDropHovered = (coordinator.hoveredTarget?.id == descriptor.id)
            let isSpringLoaded = isDropHovered && (coordinator.springLoadedTargetID == descriptor.id)
            let highlightTint = isSpringLoaded ? emerald : tokens.accent

            content
                .background(
                    GeometryReader { proxy in
                        Color.clear.preference(
                            key: EdgeAppDropFramesPreferenceKey.self,
                            value: [
                                EdgeAppDropRegisteredFrame(
                                    descriptor: descriptor,
                                    frame: proxy.frame(in: .named(EdgeAppDropTargetCoordinator.coordinateSpaceName)),
                                    clipsToScrollViewport: clipsToScrollViewport
                                ),
                            ]
                        )
                    }
                )
                .overlay {
                    if isDropHovered {
                        ZStack(alignment: pillAlignment) {
                            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                .fill(highlightTint.opacity(tokens.isDark ? 0.17 : 0.11))
                                .overlay(
                                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                        .strokeBorder(highlightTint.opacity(0.94), lineWidth: 1.5)
                                )
                                .shadow(
                                    color: highlightTint.opacity(tokens.isDark ? 0.30 : 0.18),
                                    radius: 7,
                                    y: 1
                                )

                            dropStatusPill(
                                appName: descriptor.appName,
                                isSpringLoaded: isSpringLoaded,
                                tint: highlightTint
                            )
                        }
                        .allowsHitTesting(false)
                        .animation(.easeOut(duration: 0.15), value: isSpringLoaded)
                    }
                }
        } else {
            content
        }
    }

    private var pillAlignment: Alignment {
        switch style {
        case .listRow:
            return .trailing
        case .gridTile, .compactRailIcon:
            return .bottom
        }
    }

    @ViewBuilder
    private func dropStatusPill(appName: String, isSpringLoaded: Bool, tint: Color) -> some View {
        switch style {
        case .listRow:
            HStack(spacing: 4) {
                Image(systemName: isSpringLoaded ? "macwindow" : "arrow.turn.down.right")
                    .font(.system(size: 9.5, weight: .bold))
                Text(isSpringLoaded ? "已切出窗口" : "松手传给 \(appName)")
                    .font(.system(size: 10, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(Color.white)
            .padding(.horizontal, 8.5)
            .frame(height: 22)
            .background(
                Capsule(style: .continuous)
                    .fill(tint)
            )
            .shadow(color: Color.black.opacity(0.24), radius: 4, y: 1)
            .padding(.trailing, 8)

        case .gridTile:
            HStack(spacing: 3) {
                Image(systemName: isSpringLoaded ? "macwindow" : "arrow.turn.down.right")
                    .font(.system(size: 8.5, weight: .bold))
                Text(isSpringLoaded ? "已切出窗口" : "松手直传")
                    .font(.system(size: 9.5, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(Color.white)
            .padding(.horizontal, 7)
            .frame(height: 19)
            .background(
                Capsule(style: .continuous)
                    .fill(tint)
            )
            .shadow(color: Color.black.opacity(0.24), radius: 3, y: 1)
            .padding(.bottom, 5)

        case .compactRailIcon:
            Text(isSpringLoaded ? "已切出" : "直传")
                .font(.system(size: 8.5, weight: .bold))
                .foregroundStyle(Color.white)
                .padding(.horizontal, 5)
                .frame(height: 15)
                .background(
                    Capsule(style: .continuous)
                        .fill(tint)
                )
                .shadow(color: Color.black.opacity(0.24), radius: 2, y: 1)
                .padding(.bottom, 1)
        }
    }
}

extension View {
    internal func edgeAppDropTarget(
        _ descriptor: EdgeAppDropTargetDescriptor?,
        coordinator: EdgeAppDropTargetCoordinator,
        style: EdgeAppDropVisualStyle = .listRow,
        cornerRadius: CGFloat = 13,
        clipsToScrollViewport: Bool = true
    ) -> some View {
        modifier(
            EdgeAppDropTargetModifier(
                descriptor: descriptor,
                coordinator: coordinator,
                style: style,
                cornerRadius: cornerRadius,
                clipsToScrollViewport: clipsToScrollViewport
            )
        )
    }
}
