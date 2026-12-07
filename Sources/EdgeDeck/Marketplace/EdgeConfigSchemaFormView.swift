import EdgeDeckCore
import Foundation
import SwiftUI

/// Pure SwiftUI wrapping horizontal flow layout for multi-select chips and tags (macOS 13+).
internal struct EdgeFlowWrapLayout: Layout {
    var spacing: CGFloat = 6
    var rowSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var rowHeight: CGFloat = 0
        var widest: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > 0 && currentX + size.width > maxWidth {
                currentX = 0
                currentY += rowHeight + rowSpacing
                rowHeight = 0
            }
            currentX += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, min(maxWidth, currentX - spacing))
        }

        let totalHeight = subviews.isEmpty ? 0 : (currentY + rowHeight)
        return CGSize(width: proposal.width ?? widest, height: totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var currentX = bounds.minX
        var currentY = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > bounds.minX && currentX + size.width > bounds.maxX {
                currentX = bounds.minX
                currentY += rowHeight + rowSpacing
                rowHeight = 0
            }
            subview.place(
                at: CGPoint(x: currentX, y: currentY),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: min(size.width, bounds.width), height: size.height)
            )
            currentX += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

// MARK: - Live Declarative configSchema Parameter Tweaker (5 Closed Primitives)

public struct EdgeConfigSchemaFormView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    public let extensionID: String
    public let schema: [EdgeExtensionConfigField]
    public let configStore: EdgeExtensionConfigStore
    public let onConfigSaved: (@MainActor (String) -> Void)?

    @State private var values: [String: EdgeConfigValue] = [:]
    @State private var saveNotice: String?
    @State private var saveError: String?
    @State private var debounceSaveTask: Task<Void, Never>?

    public init(
        extensionID: String,
        schema: [EdgeExtensionConfigField],
        configStore: EdgeExtensionConfigStore = .shared,
        onConfigSaved: (@MainActor (String) -> Void)? = nil
    ) {
        self.extensionID = extensionID
        self.schema = schema
        self.configStore = configStore
        self.onConfigSaved = onConfigSaved
        self._values = State(initialValue: configStore.load(for: extensionID, schema: schema))
    }

    private var tokens: EdgeSkinTokens {
        if let activeSkin {
            return EdgeChromePalette.tokens(for: activeSkin)
        }
        return EdgeChromePalette.tokens(for: appearanceMode, colorScheme: colorScheme)
    }

    private var effectiveColorScheme: ColorScheme {
        tokens.isDark ? .dark : .light
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(tokens.accent)

                Text("实时参数微调")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(tokens.primaryText)

                Text("(\(schema.count) 项)")
                    .font(.system(size: 10.5))
                    .monospacedDigit()
                    .foregroundStyle(tokens.tertiaryText)

                Spacer(minLength: 4)

                Button {
                    resetToDefaults()
                } label: {
                    Text("恢复默认")
                }
                .buttonStyle(EdgeTextActionButtonStyle())
                .accessibilityIdentifier("edgedeck.config.\(extensionID).reset")
            }

            ForEach(schema) { field in
                fieldRow(field)

                if field.id != schema.last?.id {
                    Divider()
                        .overlay(tokens.hairline)
                }
            }

            HStack(spacing: 6) {
                Image(systemName: saveError == nil ? "checkmark.shield.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(
                        EdgeChromePalette.toneColor(
                            saveError == nil ? "ok" : "error",
                            for: effectiveColorScheme
                        )
                    )

                Text(saveError ?? saveNotice ?? "保存至 ExtensionConfigs/\(extensionID).json · 不破坏 SHA-256 信任")
                    .font(.system(size: 10))
                    .foregroundStyle(saveError == nil ? tokens.tertiaryText : EdgeChromePalette.toneColor("error", for: effectiveColorScheme))
                    .lineLimit(2)
            }
            .padding(.top, 2)
        }
        .onAppear {
            loadFromStore()
        }
        .onChange(of: extensionID) { _ in
            debounceSaveTask?.cancel()
            saveNotice = nil
            saveError = nil
            loadFromStore()
        }
        .onDisappear {
            debounceSaveTask?.cancel()
        }
    }

    @ViewBuilder
    private func fieldRow(_ field: EdgeExtensionConfigField) -> some View {
        switch field.type {
        case .boolean:
            booleanField(field)
        case .number:
            numberField(field)
        case .enumOption:
            enumField(field)
        case .multiSelect:
            multiSelectField(field)
        case .string:
            stringField(field)
        }
    }

    private func booleanField(_ field: EdgeExtensionConfigField) -> some View {
        let binding = Binding<Bool>(
            get: { values[field.key]?.boolValue ?? field.defaultValue.boolValue ?? false },
            set: { newValue in
                values[field.key] = .bool(newValue)
                persistImmediately()
            }
        )
        return HStack(alignment: .center, spacing: 10) {
            fieldHeader(field)
            Spacer(minLength: 8)
            Toggle("", isOn: binding)
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(tokens.accent)
                .controlSize(.small)
                .accessibilityIdentifier("edgedeck.config.\(extensionID).\(field.key)")
        }
    }

    private func numberField(_ field: EdgeExtensionConfigField) -> some View {
        let minVal = field.min ?? 0
        let maxVal = max(minVal + 1, field.max ?? max(minVal + 100, (field.defaultValue.numberValue ?? 10) * 2))
        let current = values[field.key]?.numberValue ?? field.defaultValue.numberValue ?? minVal
        let defaultNum = field.defaultValue.numberValue ?? minVal

        return EdgeConfigNumberFieldRow(
            extensionID: extensionID,
            field: field,
            current: current,
            minVal: minVal,
            maxVal: maxVal,
            defaultNum: defaultNum,
            tokens: tokens,
            formatNumber: { formatNumber($0, field: field) },
            formatBoundary: formatBoundary(_:),
            onCommit: { newValue in
                guard abs(newValue - current) >= 0.0001 else { return }
                values[field.key] = field.sanitizeValue(.number(newValue))
                persistImmediately()
            },
            onReset: {
                values[field.key] = field.defaultValue
                persistImmediately()
            }
        )
    }

    private func enumField(_ field: EdgeExtensionConfigField) -> some View {
        let fallback = field.defaultValue.stringValue ?? field.options.first?.value ?? ""
        let binding = Binding<String>(
            get: { values[field.key]?.stringValue ?? fallback },
            set: { newValue in
                values[field.key] = .string(newValue)
                persistImmediately()
            }
        )

        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                fieldHeader(field)
                if field.options.count > 3 {
                    Spacer(minLength: 6)
                    Picker("", selection: binding) {
                        ForEach(field.options) { option in
                            Text(option.label).tag(option.value)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .controlSize(.small)
                    .accessibilityIdentifier("edgedeck.config.\(extensionID).\(field.key)")
                }
            }

            if field.options.count <= 3 && !field.options.isEmpty {
                Picker("", selection: binding) {
                    ForEach(field.options) { option in
                        Text(option.label).tag(option.value)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(.small)
                .accessibilityIdentifier("edgedeck.config.\(extensionID).\(field.key)")
            }
        }
    }

    private func multiSelectField(_ field: EdgeExtensionConfigField) -> some View {
        let selected = Set(values[field.key]?.stringArrayValue ?? field.defaultValue.stringArrayValue ?? [])

        return VStack(alignment: .leading, spacing: 6) {
            fieldHeader(field)

            EdgeFlowWrapLayout(spacing: 6, rowSpacing: 6) {
                ForEach(field.options) { option in
                    let isSelected = selected.contains(option.value)
                    Button {
                        toggleMultiSelectOption(option.value, for: field)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(isSelected ? tokens.accent : tokens.tertiaryText)
                            Text(option.label)
                                .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
                                .foregroundStyle(isSelected ? tokens.primaryText : tokens.secondaryText)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4.5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(
                                    isSelected
                                        ? tokens.accent.opacity(tokens.isDark ? 0.20 : 0.13)
                                        : tokens.subtleSurface
                                )
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("edgedeck.config.\(extensionID).\(field.key).\(option.value)")
                }
            }
        }
    }

    private func stringField(_ field: EdgeExtensionConfigField) -> some View {
        let limit = max(1, min(field.maxLength ?? EdgeExtensionConfigField.defaultMaxStringLength, 4096))
        let current = values[field.key]?.stringValue ?? field.defaultValue.stringValue ?? ""
        let patternMismatch = !matchesOptionalPattern(current, pattern: field.pattern)
        let binding = Binding<String>(
            get: { values[field.key]?.stringValue ?? field.defaultValue.stringValue ?? "" },
            set: { newValue in
                let trimmed = newValue.count <= limit ? newValue : String(newValue.prefix(limit))
                values[field.key] = .string(trimmed)
                scheduleDebouncedPersist()
            }
        )

        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                fieldHeader(field)
                Spacer(minLength: 4)
                Text("\(current.count)/\(limit)")
                    .font(.system(size: 9.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(
                        current.count >= limit
                            ? EdgeChromePalette.toneColor("warn", for: effectiveColorScheme)
                            : tokens.tertiaryText
                    )
            }

            TextField(field.defaultValue.stringValue ?? "", text: binding)
                .textFieldStyle(.plain)
                .font(.system(size: 11.5))
                .foregroundStyle(tokens.primaryText)
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(tokens.pillFill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(
                            patternMismatch
                                ? EdgeChromePalette.toneColor("error", for: effectiveColorScheme).opacity(0.65)
                                : tokens.pillBorder,
                            lineWidth: 0.75
                        )
                        .allowsHitTesting(false)
                )
                .onSubmit {
                    persistImmediately()
                }
                .accessibilityIdentifier("edgedeck.config.\(extensionID).\(field.key)")

            if patternMismatch, let pattern = field.pattern {
                Text("需匹配格式：\(pattern)")
                    .font(.system(size: 9.5))
                    .foregroundStyle(EdgeChromePalette.toneColor("error", for: effectiveColorScheme))
            }
        }
    }

    private func fieldHeader(_ field: EdgeExtensionConfigField) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(field.title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(tokens.primaryText)
                .fixedSize(horizontal: false, vertical: true)

            if let desc = field.description, !desc.isEmpty {
                Text(desc)
                    .font(.system(size: 10))
                    .foregroundStyle(tokens.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func toggleMultiSelectOption(_ value: String, for field: EdgeExtensionConfigField) {
        var current = values[field.key]?.stringArrayValue ?? field.defaultValue.stringArrayValue ?? []
        if let idx = current.firstIndex(of: value) {
            current.remove(at: idx)
        } else {
            current.append(value)
        }
        values[field.key] = field.sanitizeValue(.stringArray(current))
        persistImmediately()
    }

    private func loadFromStore() {
        values = configStore.load(for: extensionID, schema: schema)
    }

    private func scheduleDebouncedPersist() {
        debounceSaveTask?.cancel()
        debounceSaveTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled else { return }
            persistImmediately()
        }
    }

    private func persistImmediately() {
        debounceSaveTask?.cancel()
        debounceSaveTask = nil
        do {
            let saved = try configStore.save(values, for: extensionID, schema: schema)
            values = saved
            saveError = nil
            saveNotice = "已原子保存至 ExtensionConfigs/\(extensionID).json 并刷新卡片"
            onConfigSaved?(extensionID)
        } catch {
            saveError = error.localizedDescription
        }
    }

    private func resetToDefaults() {
        debounceSaveTask?.cancel()
        debounceSaveTask = nil
        do {
            let resetValues = try configStore.reset(for: extensionID, schema: schema)
            values = resetValues
            saveError = nil
            saveNotice = "已恢复默认参数并触发刷新"
            onConfigSaved?(extensionID)
        } catch {
            saveError = error.localizedDescription
        }
    }

    private func formatNumber(_ value: Double, field: EdgeExtensionConfigField) -> String {
        if field.key == "caffeinateMinutes" && value == 0 {
            return "0 · 持续"
        }
        if let step = field.step, step >= 1, abs(value.rounded() - value) < 0.0001 {
            return "\(Int(value.rounded()))"
        }
        if abs(value.rounded() - value) < 0.0001 {
            return "\(Int(value.rounded()))"
        }
        return String(format: "%.2f", value)
    }

    private func formatBoundary(_ value: Double) -> String {
        abs(value.rounded() - value) < 0.0001 ? "\(Int(value.rounded()))" : String(format: "%.1f", value)
    }

    private func matchesOptionalPattern(_ text: String, pattern: String?) -> Bool {
        guard let pattern, !pattern.isEmpty,
              let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return true
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.firstMatch(in: text, options: [], range: range) != nil
    }
}

private struct EdgeConfigNumberFieldRow: View {
    let extensionID: String
    let field: EdgeExtensionConfigField
    let current: Double
    let minVal: Double
    let maxVal: Double
    let defaultNum: Double
    let tokens: EdgeSkinTokens
    let formatNumber: (Double) -> String
    let formatBoundary: (Double) -> String
    let onCommit: @MainActor (Double) -> Void
    let onReset: @MainActor () -> Void

    @State private var draftValue: Double
    @State private var isUserEditing: Bool = false
    @State private var hasUserChanged: Bool = false

    init(
        extensionID: String,
        field: EdgeExtensionConfigField,
        current: Double,
        minVal: Double,
        maxVal: Double,
        defaultNum: Double,
        tokens: EdgeSkinTokens,
        formatNumber: @escaping (Double) -> String,
        formatBoundary: @escaping (Double) -> String,
        onCommit: @escaping @MainActor (Double) -> Void,
        onReset: @escaping @MainActor () -> Void
    ) {
        self.extensionID = extensionID
        self.field = field
        self.current = current
        self.minVal = minVal
        self.maxVal = maxVal
        self.defaultNum = defaultNum
        self.tokens = tokens
        self.formatNumber = formatNumber
        self.formatBoundary = formatBoundary
        self.onCommit = onCommit
        self.onReset = onReset
        self._draftValue = State(initialValue: min(max(current, minVal), maxVal))
    }

    private var effectiveStep: Double {
        if let step = field.step, step.isFinite, step > 0 {
            return step
        }
        return (maxVal - minVal) >= 100 ? 10 : 1
    }

    private var useDiscreteStep: Bool {
        guard let step = field.step, step.isFinite, step > 0 else { return false }
        let defaultOffset = (defaultNum - minVal) / step
        let currentOffset = (current - minVal) / step
        return abs(defaultOffset.rounded() - defaultOffset) < 0.001
            && abs(currentOffset.rounded() - currentOffset) < 0.001
    }

    private func snapToStep(_ raw: Double) -> Double {
        let clamped = min(max(raw, minVal), maxVal)
        guard let step = field.step, step.isFinite, step > 0 else {
            return clamped
        }
        let stepsFromMin = ((clamped - minVal) / step).rounded()
        return min(max(minVal + stepsFromMin * step, minVal), maxVal)
    }

    var body: some View {
        let displayedValue = isUserEditing ? draftValue : current
        let sliderBinding = Binding<Double>(
            get: { min(max(draftValue, minVal), maxVal) },
            set: { newValue in
                // Guard against mount/layout no-op writes from AppKit NSSlider.
                guard isUserEditing else { return }
                if abs(newValue - current) < 0.0001 && !hasUserChanged {
                    return
                }
                let adjusted = useDiscreteStep ? min(max(newValue, minVal), maxVal) : snapToStep(newValue)
                if abs(adjusted - draftValue) < 0.0001 {
                    return
                }
                draftValue = adjusted
                hasUserChanged = true
            }
        )

        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(field.title)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(tokens.primaryText)
                        .fixedSize(horizontal: false, vertical: true)

                    if let desc = field.description, !desc.isEmpty {
                        Text(desc)
                            .font(.system(size: 10))
                            .foregroundStyle(tokens.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 6)

                HStack(spacing: 4) {
                    Button {
                        let next = snapToStep(current - effectiveStep)
                        guard abs(next - current) >= 0.0001 else { return }
                        draftValue = next
                        onCommit(next)
                    } label: {
                        Image(systemName: "minus")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(tokens.secondaryText)
                            .frame(width: 18, height: 18)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(current <= minVal + 0.0001)
                    .help("减少 \(formatBoundary(effectiveStep))")

                    Text(formatNumber(displayedValue))
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(tokens.accent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(tokens.accent.opacity(tokens.isDark ? 0.16 : 0.10))
                        )

                    Button {
                        let next = snapToStep(current + effectiveStep)
                        guard abs(next - current) >= 0.0001 else { return }
                        draftValue = next
                        onCommit(next)
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(tokens.secondaryText)
                            .frame(width: 18, height: 18)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(current >= maxVal - 0.0001)
                    .help("增加 \(formatBoundary(effectiveStep))")
                }

                if abs(displayedValue - defaultNum) > 0.0001 {
                    Button {
                        draftValue = defaultNum
                        hasUserChanged = false
                        onReset()
                    } label: {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(tokens.tertiaryText)
                    }
                    .buttonStyle(.plain)
                    .help("重置为默认值 \(formatNumber(defaultNum))")
                }
            }

            HStack(spacing: 8) {
                Text(formatBoundary(minVal))
                    .font(.system(size: 9.5))
                    .monospacedDigit()
                    .foregroundStyle(tokens.tertiaryText)

                if useDiscreteStep, let step = field.step, step.isFinite, step > 0 {
                    Slider(value: sliderBinding, in: minVal...maxVal, step: step) { editing in
                        handleEditingChanged(editing)
                    }
                    .tint(tokens.accent)
                    .controlSize(.small)
                } else {
                    Slider(value: sliderBinding, in: minVal...maxVal) { editing in
                        handleEditingChanged(editing)
                    }
                    .tint(tokens.accent)
                    .controlSize(.small)
                }

                Text(formatBoundary(maxVal))
                    .font(.system(size: 9.5))
                    .monospacedDigit()
                    .foregroundStyle(tokens.tertiaryText)
            }
            .accessibilityIdentifier("edgedeck.config.\(extensionID).\(field.key)")
        }
        .onChange(of: current) { updated in
            if !isUserEditing {
                draftValue = min(max(updated, minVal), maxVal)
                hasUserChanged = false
            }
        }
    }

    private func handleEditingChanged(_ editing: Bool) {
        if editing {
            isUserEditing = true
            hasUserChanged = false
        } else {
            isUserEditing = false
            if hasUserChanged {
                let committed = snapToStep(draftValue)
                draftValue = committed
                hasUserChanged = false
                if abs(committed - current) >= 0.0001 {
                    onCommit(committed)
                }
            } else {
                draftValue = min(max(current, minVal), maxVal)
            }
        }
    }
}
