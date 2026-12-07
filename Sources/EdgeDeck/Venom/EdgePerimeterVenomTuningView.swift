import AppKit
import EdgeDeckCore
import SwiftUI

/// Live vector contour + Venom meniscus preview shape driven directly by `EdgePerimeterVenomTuning`.
private struct EdgePerimeterTuningPreviewMeniscusShape: Shape, Sendable {
    let tuning: EdgePerimeterVenomTuning

    func path(in rect: CGRect) -> Path {
        let baselineY = rect.minY + 12
        let maxVisualBulge = min(rect.height - 18, CGFloat(tuning.maxProtrusionPt) * 0.78)
        let cfg = tuning.resolvedPhysicsConfig()
        var state = EdgeVenomSpringState()
        state.amplitude = Double(maxVisualBulge)
        state.targetAmplitude = Double(maxVisualBulge)
        // Lower damping / snappier feel shows slightly livelier viscous asymmetry in preview
        state.stretchVelocity = max(80.0, (1.45 - tuning.dampingRatio) * 420.0)

        let halfW = min(Double(rect.width) * 0.36, max(28.0, cfg.baseHalfWidth * 0.72))
        let steps = 56
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: baselineY))

        for i in 0...steps {
            let t = CGFloat(i) / CGFloat(steps)
            let x = rect.minX + t * rect.width
            let offset = Double(x - rect.midX)
            let taper: Double = {
                let edgeDist = Double(min(x - rect.minX, rect.maxX - x))
                if edgeDist >= 22 { return 1.0 }
                if edgeDist <= 0 { return 0.0 }
                let s = sin(0.5 * Double.pi * (edgeDist / 22.0))
                return s * s
            }()
            let h = CGFloat(
                EdgeVenomKernel.evaluateAsymmetric(
                    offset: offset,
                    halfWidth: halfW,
                    amplitude: Double(maxVisualBulge),
                    stretchVelocity: state.stretchVelocity,
                    referenceSpeed: cfg.referenceStretchSpeed,
                    maxHalfWidth: Double(rect.width) * 0.46
                ) * taper
            )
            path.addLine(to: CGPoint(x: x, y: baselineY + h))
        }

        path.addLine(to: CGPoint(x: rect.maxX, y: baselineY))
        path.closeSubpath()
        return path
    }
}

/// Reusable 3-side outer-perimeter Venom tuning controls providing:
/// 1. Four 1-click tactile & visual presets (`克制微澜` / `丝滑均衡` / `粘稠拉丝` / `狂暴共生`)
/// 2. Three precision continuous sliders (`最大外凸幅度 pt`, `弹簧阻尼手感 ζ`, `主题色高光强度 %`)
/// 3. Live vector meniscus & rim glow preview bar
@MainActor
public struct EdgePerimeterVenomTuningControlsView: View {
    @ObservedObject public var preferences: EdgeDeckPreferences
    public let compact: Bool

    @State private var isExpandedSliders: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    public init(
        preferences: EdgeDeckPreferences,
        compact: Bool = false,
        initiallyExpandedSliders: Bool? = nil
    ) {
        self.preferences = preferences
        self.compact = compact
        self._isExpandedSliders = State(initialValue: initiallyExpandedSliders ?? !compact)
    }

    private var tokens: EdgeSkinTokens {
        EdgeChromePalette.tokens(for: appearanceMode, activeSkin: activeSkin, colorScheme: colorScheme)
    }

    private var currentTuning: EdgePerimeterVenomTuning {
        preferences.perimeterVenomTuning
    }

    public var body: some View {
        let activePreset = preferences.perimeterVenomPreset

        VStack(alignment: .leading, spacing: compact ? 8 : 10) {
            headerRow(activePreset: activePreset)

            presetSegmentedBar(activePreset: activePreset)

            if !compact || isExpandedSliders {
                liveMeniscusPreviewStrip
                slidersStack
            }
        }
    }

    private func headerRow(activePreset: EdgePerimeterVenomPreset) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "waveform.path.ecg")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(tokens.accent)

            Text("三边外沿毒液手感与高光档位")
                .font(.system(size: compact ? 11 : 11.5, weight: .semibold))
                .foregroundStyle(tokens.primaryText)
                .lineLimit(1)

            if activePreset == .custom {
                Text("自定义")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(tokens.accent)
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 1.5)
                    .background(
                        Capsule(style: .continuous)
                            .fill(tokens.accent.opacity(tokens.isDark ? 0.20 : 0.12))
                    )
            }

            Spacer(minLength: 4)

            if compact {
                Button {
                    withAnimation(.easeOut(duration: 0.16)) {
                        isExpandedSliders.toggle()
                    }
                } label: {
                    HStack(spacing: 3) {
                        Text(isExpandedSliders ? "收起滑杆" : "精细滑杆")
                            .font(.system(size: 10.5, weight: .medium))
                        Image(systemName: isExpandedSliders ? "chevron.up" : "slider.horizontal.3")
                            .font(.system(size: 9.5, weight: .semibold))
                    }
                    .foregroundStyle(tokens.accent)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("edgedeck.venomTuning.toggleSliders")
            } else if activePreset != .balanced {
                Button("恢复均衡") {
                    preferences.applyPerimeterVenomPreset(.balanced)
                }
                .buttonStyle(EdgeTextActionButtonStyle())
                .accessibilityIdentifier("edgedeck.venomTuning.resetBalanced")
            }
        }
    }

    private func presetSegmentedBar(activePreset: EdgePerimeterVenomPreset) -> some View {
        HStack(spacing: 4) {
            ForEach(EdgePerimeterVenomPreset.selectablePresets) { preset in
                let isSelected = activePreset == preset
                Button {
                    preferences.applyPerimeterVenomPreset(preset)
                } label: {
                    Text(preset.displayName)
                        .font(.system(size: compact ? 10.5 : 11, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? tokens.activePillText : tokens.secondaryText)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, compact ? 5 : 5.5)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(isSelected ? tokens.activePillFill : Color.clear)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(preset.subtitle)
                .accessibilityIdentifier("edgedeck.venomTuning.preset.\(preset.rawValue)")
            }
        }
        .padding(2.5)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(tokens.subtleSurface)
        )
    }

    private var liveMeniscusPreviewStrip: some View {
        let tuning = currentTuning
        let glowGain = tuning.glowIntensity
        let rimAlpha = min(1.0, max(0.24, 0.22 + glowGain * 0.52))
        let shadowBlur = CGFloat(min(11.0, max(1.8, 1.6 + glowGain * 4.4)))
        let strokeWidth = CGFloat(min(2.15, max(1.0, 0.95 + glowGain * 0.42)))
        let meniscusShape = EdgePerimeterTuningPreviewMeniscusShape(tuning: tuning)

        return ZStack(alignment: .topTrailing) {
            LinearGradient(
                colors: tokens.isDark
                    ? [
                        Color(red: 0.08, green: 0.13, blue: 0.36),
                        Color(red: 0.18, green: 0.11, blue: 0.40),
                        Color(red: 0.07, green: 0.24, blue: 0.30),
                    ]
                    : [
                        Color(red: 0.80, green: 0.88, blue: 0.98),
                        Color(red: 0.90, green: 0.87, blue: 0.98),
                        Color(red: 0.86, green: 0.94, blue: 0.92),
                    ],
                startPoint: .leading,
                endPoint: .trailing
            )

            // Simulated panel outer edge strip at bottom + protruding Venom meniscus
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                Rectangle()
                    .fill(tokens.baseTint.opacity(0.92))
                    .frame(height: 12)
            }

            meniscusShape
                .fill(tokens.baseTint.opacity(0.92))
                .overlay(
                    meniscusShape
                        .stroke(tokens.accent.opacity(rimAlpha), lineWidth: strokeWidth)
                        .shadow(
                            color: tokens.accent.opacity(min(0.96, glowGain * 0.62)),
                            radius: shadowBlur
                        )
                )

            Text(
                "\(Int(tuning.maxProtrusionPt.rounded()))pt · \(tuning.dampingFeelLabel) · \(Int((tuning.glowIntensity * 100).rounded()))%"
            )
            .font(.system(size: 9.5, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(Color.white.opacity(0.90))
            .padding(.horizontal, 6.5)
            .padding(.vertical, 2)
            .background(
                Capsule(style: .continuous)
                    .fill(Color.black.opacity(0.36))
            )
            .padding(6)
        }
        .frame(height: compact ? 44 : 50)
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(tokens.hairline, lineWidth: 0.7)
                .allowsHitTesting(false)
        )
    }

    private var slidersStack: some View {
        let tuning = currentTuning

        return VStack(alignment: .leading, spacing: compact ? 7 : 8.5) {
            tuningSliderRow(
                title: "最大外凸幅度",
                readout: "\(Int(tuning.maxProtrusionPt.rounded())) pt",
                minCaption: "8pt 内敛",
                maxCaption: "34pt 深探",
                value: $preferences.perimeterVenomMaxProtrusion,
                range: EdgePerimeterVenomTuning.protrusionRange,
                step: 1.0
            )
            .accessibilityIdentifier("edgedeck.venomTuning.slider.protrusion")

            tuningSliderRow(
                title: "弹簧阻尼手感",
                readout: String(format: "ζ %.2f · %@", tuning.dampingRatio, tuning.dampingFeelLabel),
                minCaption: "0.55 Q弹回弹",
                maxCaption: "1.35 浓稠重胶",
                value: $preferences.perimeterVenomDampingRatio,
                range: EdgePerimeterVenomTuning.dampingRange,
                step: 0.02
            )
            .accessibilityIdentifier("edgedeck.venomTuning.slider.damping")

            tuningSliderRow(
                title: "主题色高光强度",
                readout: "\(Int((tuning.glowIntensity * 100).rounded()))%",
                minCaption: "30% 幽微",
                maxCaption: "200% 霓虹",
                value: $preferences.perimeterVenomGlowIntensity,
                range: EdgePerimeterVenomTuning.glowRange,
                step: 0.05
            )
            .accessibilityIdentifier("edgedeck.venomTuning.slider.glow")
        }
    }

    private func tuningSliderRow(
        title: String,
        readout: String,
        minCaption: String,
        maxCaption: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double
    ) -> some View {
        VStack(alignment: .leading, spacing: 2.5) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(tokens.secondaryText)
                Spacer(minLength: 4)
                Text(readout)
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(tokens.primaryText)
            }

            Slider(value: value, in: range, step: step)
                .controlSize(.small)
                .tint(tokens.accent)

            if !compact {
                HStack {
                    Text(minCaption)
                    Spacer()
                    Text(maxCaption)
                }
                .font(.system(size: 9.5))
                .foregroundStyle(tokens.tertiaryText)
            }
        }
    }
}
