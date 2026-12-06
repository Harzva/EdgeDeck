import AppKit
import EdgeDeckCore
import SwiftUI

@MainActor
public final class EdgeSnapPreviewOverlay {
    private var panel: NSPanel?
    private var hostingView: NSHostingView<AnyView>?
    private var currentSide: EdgeDockSide?
    private var isShown = false
    private var hideGeneration: Int = 0

    public init() {}

    public func update(
        targetSide: EdgeDockSide,
        triggeredByFling: Bool = false,
        visibleFrame: CGRect,
        appearanceMode: EdgeAppearanceMode = .obsidian,
        activeSkin: EdgeSkinDefinition? = nil
    ) {
        let targetFrame = EdgePanelGeometry.snapPreviewFrame(
            for: targetSide,
            visibleFrame: visibleFrame
        )
        let panel = ensurePanel(initialFrame: targetFrame)
        if let activeSkin {
            panel.appearance = NSAppearance(named: activeSkin.isDark ? .darkAqua : .aqua)
        } else {
            panel.appearance = appearanceMode.nsAppearanceName.flatMap { NSAppearance(named: $0) }
        }
        hideGeneration += 1

        let content = AnyView(
            EdgeSnapPreviewContentView(
                side: targetSide,
                triggeredByFling: triggeredByFling
            )
            .environment(\.edgeAppearanceMode, appearanceMode)
            .environment(\.edgeActiveSkin, activeSkin)
        )
        if let hostingView {
            hostingView.rootView = content
        } else {
            let host = NSHostingView(rootView: content)
            host.frame = NSRect(origin: .zero, size: targetFrame.size)
            host.autoresizingMask = [.width, .height]
            panel.contentView = host
            self.hostingView = host
        }

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if !isShown {
            panel.setFrame(targetFrame, display: true)
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            isShown = true
            currentSide = targetSide

            NSAnimationContext.runAnimationGroup { context in
                context.duration = reduceMotion ? 0.08 : 0.14
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
            }
            return
        }

        if currentSide != targetSide || panel.frame != targetFrame {
            currentSide = targetSide
            if reduceMotion {
                panel.setFrame(targetFrame, display: true)
                panel.alphaValue = 1
            } else {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.17
                    context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    panel.animator().setFrame(targetFrame, display: true)
                    panel.animator().alphaValue = 1
                }
            }
        }
    }

    public func hide() {
        guard isShown, let panel else { return }
        isShown = false
        currentSide = nil
        hideGeneration += 1
        let expectedGen = hideGeneration
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        NSAnimationContext.runAnimationGroup { context in
            context.duration = reduceMotion ? 0.06 : 0.12
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, self.hideGeneration == expectedGen else { return }
                self.panel?.orderOut(nil)
            }
        }
    }

    private func ensurePanel(initialFrame: CGRect) -> NSPanel {
        if let panel {
            return panel
        }
        let created = NSPanel(
            contentRect: initialFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        created.isOpaque = false
        created.backgroundColor = .clear
        created.hasShadow = false
        created.ignoresMouseEvents = true
        created.level = .floating
        created.hidesOnDeactivate = false
        created.isReleasedWhenClosed = false
        created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        self.panel = created
        return created
    }
}

private struct EdgeSnapPreviewContentView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin
    let side: EdgeDockSide
    let triggeredByFling: Bool

    var body: some View {
        let tokens = EdgeChromePalette.tokens(for: appearanceMode, activeSkin: activeSkin, colorScheme: colorScheme)
        let accent = tokens.accent
        let isDark = tokens.isDark
        let flareHeight = EdgeArchitecturalMetrics.flareHeight
        let flareReach = EdgeArchitecturalMetrics.flareReach
        let cornerRadius = EdgeArchitecturalMetrics.outerCornerRadius
        let curveShape = EdgeArchitecturalCurveShape(
            side: side,
            flareHeight: flareHeight,
            flareReach: flareReach,
            outerCornerRadius: cornerRadius
        )
        let rimPath = EdgeArchitecturalRimPath(
            side: side,
            flareHeight: flareHeight,
            flareReach: flareReach,
            outerCornerRadius: cornerRadius,
            insetAmount: 1.0
        )
        let spectrum = LinearGradient(
            colors: EdgeChromePalette.brandSpectrumColors,
            startPoint: side == .top ? .leading : .topLeading,
            endPoint: side == .top ? .trailing : .bottomTrailing
        )

        ZStack {
            curveShape
                .fill(
                    LinearGradient(
                        colors: isDark
                            ? [
                                Color(red: 0.310, green: 0.420, blue: 1.0).opacity(0.18),
                                Color(red: 0.608, green: 0.361, blue: 1.0).opacity(0.12),
                            ]
                            : [
                                Color(red: 0.231, green: 0.357, blue: 1.0).opacity(0.12),
                                Color(red: 0.608, green: 0.361, blue: 1.0).opacity(0.08),
                            ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .background {
                    EdgeVisualEffectBacking(
                        material: .hudWindow,
                        blendingMode: .behindWindow,
                        state: .active
                    )
                    .opacity(0.72)
                    .clipShape(curveShape)
                }

            rimPath
                .stroke(
                    spectrum.opacity(isDark ? 0.92 : 0.82),
                    style: StrokeStyle(lineWidth: 2.0, lineCap: .butt, lineJoin: .round)
                )
                .mask {
                    EdgeBezelRimFeatherMask(
                        side: side,
                        flareHeight: flareHeight,
                        flareReach: flareReach
                    )
                }
                .shadow(color: accent.opacity(isDark ? 0.45 : 0.24), radius: 6, x: 0, y: 0)

            HStack(spacing: 8) {
                Text(Image(systemName: side.symbolName))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(accent)

                VStack(alignment: .leading, spacing: 1.5) {
                    Text(side.snapPromptTitle)
                        .font(.system(size: 13, weight: .semibold))
                        .tracking(-0.2)
                        .foregroundStyle(tokens.primaryText)
                    if triggeredByFling {
                        Text("松手即甩入停靠")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(tokens.secondaryText)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background {
                Capsule(style: .continuous)
                    .fill(
                        isDark
                            ? tokens.shellBottom.opacity(0.94)
                            : Color.white.opacity(0.94)
                    )
                    .overlay {
                        Capsule(style: .continuous)
                            .strokeBorder(accent.opacity(isDark ? 0.45 : 0.30), lineWidth: 0.75)
                    }
                    .shadow(color: Color.black.opacity(isDark ? 0.44 : 0.14), radius: 14, y: 5)
            }
            .padding(.vertical, side.isVertical ? flareHeight : 0)
            .padding(.horizontal, side.isHorizontal ? flareHeight : 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
