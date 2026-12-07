import AppKit
import EdgeDeckCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Marketplace Tabs & Adaptive Wrap Layout

public enum EdgeMarketplaceTab: String, CaseIterable, Identifiable, Sendable {
    case curated
    case installed
    case feeds

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .curated: return "精选市场"
        case .installed: return "已安装微调"
        case .feeds: return "订阅源"
        }
    }

    public var symbolName: String {
        switch self {
        case .curated: return "square.grid.2x2"
        case .installed: return "slider.horizontal.3"
        case .feeds: return "dot.radiowaves.left.and.right"
        }
    }
}

/// Pure SwiftUI wrapping horizontal flow layout for multi-select chips and tags (macOS 13+).
private struct EdgeFlowWrapLayout: Layout {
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

// MARK: - Plugin Marketplace & Parameter Tweaker Studio

public struct EdgePluginMarketplaceView: View {
    private struct PendingTrustPrompt: Equatable {
        let extensionID: String
        let displayName: String
        let fingerprintSummary: String
        let originLabel: String
    }

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    @ObservedObject public var extensionManager: EdgeExtensionManager
    @ObservedObject public var preferences: EdgeDeckPreferences
    public let configStore: EdgeExtensionConfigStore
    public let paths: EdgeAppPaths
    public let bundledTemplateSearchRoots: [URL]
    public let onConfigSaved: (@MainActor (String) -> Void)?
    public let onAskAgentToTweak: (@MainActor (String) -> Void)?
    public let onAskAgentToCreate: (@MainActor () -> Void)?
    public let onOpenWorkbench: (@MainActor (String) -> Void)?

    @State private var selectedTab: EdgeMarketplaceTab
    @State private var selectedCategory: EdgeMarketplaceCategory
    @State private var searchQuery: String = ""
    @State private var selectedInstalledID: String?
    @State private var remoteItems: [EdgeMarketplaceItem] = []
    @State private var isRefreshingFeeds: Bool = false
    @State private var newFeedURLText: String = ""
    @State private var statusBannerText: String?
    @State private var statusBannerTone: String = "info"
    @State private var lastExportedArchiveURL: URL?
    @State private var pendingTrustPrompt: PendingTrustPrompt?
    @State private var pendingUninstallID: String?
    @State private var pendingUninstallRemoveConfig: Bool = false

    public init(
        extensionManager: EdgeExtensionManager = .shared,
        preferences: EdgeDeckPreferences = .shared,
        configStore: EdgeExtensionConfigStore = .shared,
        paths: EdgeAppPaths = .shared,
        initialTab: EdgeMarketplaceTab = .curated,
        initialCategory: EdgeMarketplaceCategory = .all,
        initialSelectedExtensionID: String? = nil,
        bundledTemplateSearchRoots: [URL]? = nil,
        onConfigSaved: (@MainActor (String) -> Void)? = nil,
        onAskAgentToTweak: (@MainActor (String) -> Void)? = nil,
        onAskAgentToCreate: (@MainActor () -> Void)? = nil,
        onOpenWorkbench: (@MainActor (String) -> Void)? = nil
    ) {
        self.extensionManager = extensionManager
        self.preferences = preferences
        self.configStore = configStore
        self.paths = paths
        self.bundledTemplateSearchRoots = bundledTemplateSearchRoots ?? Self.defaultBundledTemplateSearchRoots()
        self.onConfigSaved = onConfigSaved
        self.onAskAgentToTweak = onAskAgentToTweak
        self.onAskAgentToCreate = onAskAgentToCreate
        self.onOpenWorkbench = onOpenWorkbench
        self._selectedTab = State(initialValue: initialTab)
        self._selectedCategory = State(initialValue: initialCategory)
        self._selectedInstalledID = State(initialValue: initialSelectedExtensionID)
    }

    public static func defaultBundledTemplateSearchRoots() -> [URL] {
        var candidates: [URL] = []
        if let resURL = Bundle.main.resourceURL {
            candidates.append(resURL.appendingPathComponent("extensions-examples", isDirectory: true))
        }
        let bundleParent = Bundle.main.bundleURL.deletingLastPathComponent()
        candidates.append(bundleParent.appendingPathComponent("extensions-examples", isDirectory: true))
        candidates.append(
            bundleParent.deletingLastPathComponent().appendingPathComponent("extensions-examples", isDirectory: true)
        )
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        candidates.append(cwd.appendingPathComponent("extensions-examples", isDirectory: true))
        if var probe = Bundle.main.executableURL?.deletingLastPathComponent() {
            for _ in 0..<6 {
                candidates.append(probe.appendingPathComponent("extensions-examples", isDirectory: true))
                let parent = probe.deletingLastPathComponent()
                if parent.path == probe.path { break }
                probe = parent
            }
        }
        var seen: Set<String> = []
        return candidates.compactMap { raw in
            let std = raw.standardizedFileURL
            return seen.insert(std.path).inserted ? std : nil
        }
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

    private var combinedCatalogItems: [EdgeMarketplaceItem] {
        var merged: [EdgeMarketplaceItem] = EdgeMarketplaceCatalog.curatedItems
        var seen = Set(merged.map(\.id))
        for remote in remoteItems where seen.insert(remote.id).inserted {
            merged.append(remote)
        }
        return merged
    }

    private var filteredCatalogItems: [EdgeMarketplaceItem] {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return combinedCatalogItems.filter { item in
            guard selectedCategory.matches(item.category) else { return false }
            guard !query.isEmpty else { return true }
            if item.name.lowercased().contains(query)
                || item.subtitle.lowercased().contains(query)
                || item.id.lowercased().contains(query)
                || item.author.lowercased().contains(query)
                || categoryLabel(for: resolvedCategory(for: item)).lowercased().contains(query) {
                return true
            }
            return item.tags.contains { $0.lowercased().contains(query) }
        }
    }

    private var filteredInstalledItems: [EdgeExtensionItem] {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return extensionManager.items }
        return extensionManager.items.filter { item in
            let manifest = item.descriptor.manifest
            return manifest.name.lowercased().contains(query)
                || (manifest.subtitle?.lowercased().contains(query) ?? false)
                || item.id.lowercased().contains(query)
        }
    }

    private var marketCardColumns: [GridItem] {
        [
            GridItem(.flexible(), spacing: 11, alignment: .top),
            GridItem(.flexible(), spacing: 11, alignment: .top),
        ]
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            marketplaceTopCommandBar

            if let prompt = pendingTrustPrompt {
                pendingTrustConfirmationBanner(prompt)
            }

            if let banner = statusBannerText, !banner.isEmpty {
                statusBanner(text: banner, tone: statusBannerTone)
            }

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 10) {
                    switch selectedTab {
                    case .curated:
                        curatedCatalogSection
                    case .installed:
                        installedTweakerSection
                    case .feeds:
                        remoteFeedsSection
                    }
                }
                .padding(.bottom, 18)
            }
            .edgeScrollBottomFade(height: 14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            if extensionManager.items.isEmpty {
                extensionManager.reload()
            }
            ensureSelectedInstalledID()
        }
        .onChange(of: extensionManager.revision) { _ in
            ensureSelectedInstalledID()
        }
        .onChange(of: searchQuery) { nextQuery in
            if !nextQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               selectedTab == .feeds {
                selectedTab = .curated
            }
        }
    }

    // MARK: - Top Search & Download Command Bar (Zero Accordions, Zero Nested Bordered Banners)

    private var marketplaceTopCommandBar: some View {
        HStack(alignment: .center, spacing: 8) {
            HStack(spacing: 4) {
                ForEach(EdgeMarketplaceTab.allCases) { tab in
                    let isSelected = selectedTab == tab
                    let badgeCount: Int? = {
                        switch tab {
                        case .curated: return combinedCatalogItems.count
                        case .installed: return extensionManager.items.count
                        case .feeds: return preferences.marketplaceFeedURLs.isEmpty ? nil : preferences.marketplaceFeedURLs.count
                        }
                    }()

                    Button {
                        withAnimation(.spring(response: 0.24, dampingFraction: 0.92)) {
                            selectedTab = tab
                            pendingUninstallID = nil
                            pendingUninstallRemoveConfig = false
                        }
                    } label: {
                        HStack(spacing: 4.5) {
                            Image(systemName: tab.symbolName)
                                .font(.system(size: 10, weight: .semibold))
                            Text(tab.displayName)
                                .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                                .lineLimit(1)
                            if let badgeCount {
                                Text("\(badgeCount)")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .monospacedDigit()
                                    .opacity(isSelected ? 0.78 : 0.65)
                            }
                        }
                        .foregroundStyle(isSelected ? tokens.activePillText : tokens.secondaryText)
                        .padding(.horizontal, 9.5)
                        .padding(.vertical, 5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(isSelected ? tokens.activePillFill : tokens.inactivePillFill)
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("edgedeck.marketplace.tab.\(tab.rawValue)")
                }
            }
            .fixedSize(horizontal: true, vertical: false)

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(tokens.tertiaryText)

                TextField("搜索插件、功能或标签…", text: $searchQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundStyle(tokens.primaryText)
                    .accessibilityIdentifier("edgedeck.marketplace.search")

                if !searchQuery.isEmpty {
                    Button {
                        searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 10.5))
                            .foregroundStyle(tokens.tertiaryText)
                    }
                    .buttonStyle(.plain)
                    .help("清空搜索")
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5.5)
            .frame(minWidth: 160, maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(tokens.pillFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(tokens.pillBorder, lineWidth: 0.75)
                    .allowsHitTesting(false)
            )

            Button {
                promptImportArchive()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text("导入安装")
                        .lineLimit(1)
                }
            }
            .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
            .fixedSize(horizontal: true, vertical: false)
            .help("从本地 .edgedeckext 导入安装（预检 Zip-Slip / 符号链接 / 体积上限）")
            .accessibilityIdentifier("edgedeck.marketplace.import")

            Button {
                Task { @MainActor in
                    await refreshAllRemoteFeeds()
                }
            } label: {
                Group {
                    if isRefreshingFeeds {
                        ProgressView()
                            .controlSize(.mini)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                }
                .frame(width: 16, height: 14)
            }
            .buttonStyle(EdgeTextActionButtonStyle())
            .disabled(isRefreshingFeeds)
            .help("刷新远程订阅源（仅手动点击时拉取 https:// JSON）")
            .accessibilityIdentifier("edgedeck.marketplace.refreshFeeds")
        }
    }

    // MARK: - Inline SHA-256 Trust Prompt & Status Banner

    private func pendingTrustConfirmationBanner(_ prompt: PendingTrustPrompt) -> some View {
        let warn = EdgeChromePalette.toneColor("warn", for: effectiveColorScheme)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "checkmark.shield")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(warn)
                    .padding(.top, 1)

                VStack(alignment: .leading, spacing: 2.5) {
                    Text("请核验 SHA-256 指纹后再启用「\(prompt.displayName)」")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(tokens.primaryText)

                    Text("来源：\(prompt.originLabel) · ID：`\(prompt.extensionID)` · 目录树指纹：`\(prompt.fingerprintSummary)`")
                        .font(.system(size: 10.5))
                        .foregroundStyle(tokens.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            HStack(spacing: 8) {
                Button {
                    extensionManager.trust(prompt.extensionID)
                    pendingTrustPrompt = nil
                    showStatus("已信任并启用「\(prompt.displayName)」", tone: "ok")
                } label: {
                    Label("信任并启用", systemImage: "checkmark.seal.fill")
                }
                .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                .accessibilityIdentifier("edgedeck.marketplace.confirmTrust.\(prompt.extensionID)")

                Button {
                    pendingTrustPrompt = nil
                    showStatus("已暂留「\(prompt.displayName)」为未信任态，可随时在「已安装微调」中审核", tone: "info")
                } label: {
                    Text("稍后审核")
                }
                .buttonStyle(EdgeTextActionButtonStyle())

                Spacer(minLength: 0)
            }
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(warn.opacity(tokens.isDark ? 0.14 : 0.09))
        )
    }

    private func statusBanner(text: String, tone: String) -> some View {
        let color = EdgeChromePalette.toneColor(tone, for: effectiveColorScheme)
        return HStack(spacing: 7) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)

            Text(text)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(tokens.primaryText)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 4)

            if let exported = lastExportedArchiveURL {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([exported])
                } label: {
                    Text("显示文件")
                }
                .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
            }

            Button {
                statusBannerText = nil
                lastExportedArchiveURL = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(tokens.tertiaryText)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("关闭提示")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(color.opacity(tokens.isDark ? 0.14 : 0.09))
        )
    }

    // MARK: - Tab 1: Categorized Visual Widget Market (2-Column Card Grid)

    private var curatedCatalogSection: some View {
        VStack(alignment: .leading, spacing: 11) {
            categoryFilterStrip

            if filteredCatalogItems.isEmpty {
                EdgeGlassCard(cornerRadius: 14, padding: 18) {
                    HStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(tokens.subtleSurface)
                                .frame(width: 36, height: 36)
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(tokens.tertiaryText)
                        }

                        VStack(alignment: .leading, spacing: 2.5) {
                            Text("当前筛选条件下暂无匹配小组件")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(tokens.primaryText)
                            Text("可切换分类标签、清空关键词，或让本机 Agent 免编译生成专属小组件。")
                                .font(.system(size: 10.5))
                                .foregroundStyle(tokens.secondaryText)
                        }

                        Spacer(minLength: 8)

                        Button {
                            withAnimation(.spring(response: 0.22, dampingFraction: 0.92)) {
                                selectedCategory = .all
                                searchQuery = ""
                            }
                        } label: {
                            Text("重置筛选")
                        }
                        .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                    }
                }
            } else {
                LazyVGrid(columns: marketCardColumns, spacing: 11) {
                    ForEach(filteredCatalogItems) { item in
                        catalogItemCard(item)
                    }
                }
            }

            if let onAskAgentToCreate {
                EdgeGlassCard(cornerRadius: 14, padding: 12) {
                    HStack(spacing: 10) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(tokens.accent.opacity(tokens.isDark ? 0.18 : 0.12))
                                .frame(width: 34, height: 34)
                            Image(systemName: "sparkles")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(tokens.accent)
                        }

                        VStack(alignment: .leading, spacing: 2) {
                            Text("没有找到需要的小组件？")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(tokens.primaryText)
                            Text("用自然语言生成 < 800 tokens 极简任务包，让本机 Agent 免编译写出带 configSchema 的扩展。")
                                .font(.system(size: 10.5))
                                .foregroundStyle(tokens.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Spacer(minLength: 6)

                        Button {
                            onAskAgentToCreate()
                        } label: {
                            Text("让 Agent 创造")
                        }
                        .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                    }
                }
            }
        }
    }

    private var categoryFilterStrip: some View {
        let uninstalledBundledItems = filteredCatalogItems.filter {
            extensionManager.item(for: $0.id) == nil && $0.bundledTemplateName != nil
        }
        return HStack(alignment: .center, spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(EdgeMarketplaceCategory.allCases) { category in
                        let isSelected = selectedCategory == category
                        let count = combinedCatalogItems.filter { category.matches($0.category) }.count
                        Button {
                            withAnimation(.spring(response: 0.22, dampingFraction: 0.92)) {
                                selectedCategory = category
                                pendingUninstallID = nil
                                pendingUninstallRemoveConfig = false
                            }
                        } label: {
                            HStack(spacing: 4.5) {
                                Image(systemName: category.symbolName)
                                    .font(.system(size: 10, weight: .semibold))
                                Text(categoryLabel(for: category))
                                    .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                                    .lineLimit(1)
                                Text("\(count)")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .monospacedDigit()
                                    .opacity(isSelected ? 0.80 : 0.62)
                            }
                            .foregroundStyle(isSelected ? tokens.activePillText : tokens.secondaryText)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(isSelected ? tokens.activePillFill : tokens.inactivePillFill)
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("edgedeck.marketplace.category.\(category.rawValue)")
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if !uninstalledBundledItems.isEmpty {
                Button {
                    installAllBundledItems(uninstalledBundledItems)
                } label: {
                    Label("下载全部 (\(uninstalledBundledItems.count))", systemImage: "arrow.down.circle.fill")
                }
                .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                .fixedSize(horizontal: true, vertical: false)
                .help("一键下载并安装当前列表内尚未安装的官方小组件")
                .accessibilityIdentifier("edgedeck.marketplace.installAll")
            }
        }
    }

    private func catalogItemCard(_ item: EdgeMarketplaceItem) -> some View {
        let installed = extensionManager.item(for: item.id)
        let trust = installed.map(resolvedTrustStatus(for:))
        let badge = catalogStatusBadge(installed: installed != nil, trust: trust)
        let category = resolvedCategory(for: item)
        let catColor = categoryAccentColor(for: category)
        let isConfirmingUninstall = pendingUninstallID == item.id

        return EdgeGlassCard(cornerRadius: 14, padding: 13, fillHeight: true) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .top, spacing: 10) {
                    EdgeExtensionLogoView(
                        extensionID: item.id,
                        bundledTemplateName: item.bundledTemplateName,
                        rootURL: installed?.descriptor.rootURL,
                        logoFileName: installed?.descriptor.manifest.logo,
                        fallbackSymbol: item.icon,
                        accentColor: catColor,
                        size: 42,
                        framed: true
                    )

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .center, spacing: 5) {
                            Text(item.name)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(tokens.primaryText)
                                .lineLimit(1)

                            Text("v\(item.version)")
                                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                                .foregroundStyle(tokens.tertiaryText)
                                .padding(.horizontal, 5.5)
                                .padding(.vertical, 1.5)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(tokens.subtleSurface)
                                )
                                .lineLimit(1)

                            Spacer(minLength: 4)

                            statusPillBadge(
                                text: badge.label,
                                color: badge.color,
                                showDot: installed != nil
                            )
                        }

                        HStack(spacing: 5) {
                            pillBadge(text: categoryLabel(for: category), color: catColor)

                            if !item.isOfficial {
                                pillBadge(
                                    text: "远程源",
                                    color: EdgeChromePalette.toneColor("violet", for: effectiveColorScheme)
                                )
                            }

                            Spacer(minLength: 0)
                        }
                    }
                }

                Text(item.subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(tokens.secondaryText)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, minHeight: 30, alignment: .topLeading)

                if !item.tags.isEmpty {
                    EdgeFlowWrapLayout(spacing: 5, rowSpacing: 4) {
                        ForEach(item.tags.prefix(5), id: \.self) { tag in
                            Text("#\(tag)")
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(tokens.tertiaryText)
                                .padding(.horizontal, 6.5)
                                .padding(.vertical, 2)
                                .background(Capsule(style: .continuous).fill(tokens.subtleSurface))
                        }
                    }
                }

                Spacer(minLength: 2)

                Divider()
                    .overlay(tokens.hairline.opacity(0.75))

                if isConfirmingUninstall, let installed {
                    inlineUninstallConfirmation(
                        extensionID: installed.id,
                        displayName: item.name,
                        compact: true
                    )
                } else {
                    HStack(spacing: 6) {
                        if let installed {
                            if let trust, !trust.isTrusted {
                                Button {
                                    extensionManager.trust(installed.id)
                                    showStatus("已确认 SHA-256 并启用「\(item.name)」", tone: "ok")
                                } label: {
                                    Label(
                                        trust == .untrusted ? "信任" : "重审",
                                        systemImage: "checkmark.shield"
                                    )
                                }
                                .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                            }

                            Button {
                                selectedInstalledID = installed.id
                                pendingUninstallID = nil
                                pendingUninstallRemoveConfig = false
                                withAnimation(.spring(response: 0.24, dampingFraction: 0.92)) {
                                    selectedTab = .installed
                                }
                            } label: {
                                Label("微调", systemImage: "slider.horizontal.3")
                            }
                            .buttonStyle(EdgeTextActionButtonStyle(prominent: trust?.isTrusted == true))
                            .accessibilityIdentifier("edgedeck.marketplace.tweak.\(item.id)")

                            if let onOpenWorkbench, installed.descriptor.manifest.hasWorkbench, trust?.isTrusted == true {
                                Button {
                                    onOpenWorkbench(installed.id)
                                } label: {
                                    Label("工作台", systemImage: "macwindow")
                                }
                                .buttonStyle(EdgeTextActionButtonStyle())
                            }

                            Spacer(minLength: 4)

                            Button {
                                withAnimation(.spring(response: 0.22, dampingFraction: 0.92)) {
                                    pendingUninstallID = installed.id
                                    pendingUninstallRemoveConfig = false
                                }
                            } label: {
                                Label("一键卸载", systemImage: "trash")
                            }
                            .buttonStyle(EdgeTextActionButtonStyle(destructive: true))
                            .accessibilityIdentifier("edgedeck.marketplace.cardUninstall.\(item.id)")
                        } else if let templateName = item.bundledTemplateName {
                            Button {
                                installBundledItem(item, templateName: templateName)
                            } label: {
                                Label("下载安装", systemImage: "arrow.down.circle.fill")
                            }
                            .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                            .accessibilityIdentifier("edgedeck.marketplace.install.\(item.id)")

                            Spacer(minLength: 4)

                            Text(item.author)
                                .font(.system(size: 10))
                                .foregroundStyle(tokens.tertiaryText)
                                .lineLimit(1)
                        } else if let rawDownload = item.downloadURL, let downloadURL = URL(string: rawDownload) {
                            Button {
                                Task { @MainActor in
                                    await installRemoteArchiveItem(item, downloadURL: downloadURL)
                                }
                            } label: {
                                Label("下载安装", systemImage: "arrow.down.circle.fill")
                            }
                            .buttonStyle(EdgeTextActionButtonStyle(prominent: true))

                            Spacer(minLength: 4)

                            Text(item.author)
                                .font(.system(size: 10))
                                .foregroundStyle(tokens.tertiaryText)
                                .lineLimit(1)
                        }
                    }
                }
            }
        }
    }

    private func inlineUninstallConfirmation(
        extensionID: String,
        displayName: String,
        compact: Bool
    ) -> some View {
        let danger = EdgeChromePalette.toneColor("error", for: effectiveColorScheme)
        return VStack(alignment: .leading, spacing: compact ? 7 : 8) {
            HStack(spacing: 6) {
                Image(systemName: "trash")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(danger)
                Text("确认卸载「\(displayName)」？")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(tokens.primaryText)
                    .lineLimit(1)
                if !compact {
                    Text("将移除目录并撤销 SHA-256 信任")
                        .font(.system(size: 10.5))
                        .foregroundStyle(tokens.secondaryText)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }

            HStack(alignment: .center, spacing: 8) {
                Toggle(isOn: $pendingUninstallRemoveConfig) {
                    Text(compact ? "同时删除参数配置" : "同时删除参数配置（ExtensionConfigs/\(extensionID).json）")
                        .font(.system(size: 10.5))
                        .foregroundStyle(tokens.secondaryText)
                        .lineLimit(1)
                }
                .toggleStyle(.checkbox)
                .controlSize(.small)
                .accessibilityIdentifier("edgedeck.marketplace.uninstallRemoveConfig.\(extensionID)")

                Spacer(minLength: 4)

                Button {
                    withAnimation(.spring(response: 0.20, dampingFraction: 0.94)) {
                        pendingUninstallID = nil
                        pendingUninstallRemoveConfig = false
                    }
                } label: {
                    Text("取消")
                }
                .buttonStyle(EdgeTextActionButtonStyle())
                .accessibilityIdentifier("edgedeck.marketplace.cancelUninstall.\(extensionID)")

                Button {
                    performUninstall(extensionID: extensionID, displayName: displayName)
                } label: {
                    Text("确认卸载")
                }
                .buttonStyle(EdgeTextActionButtonStyle(destructive: true))
                .accessibilityIdentifier("edgedeck.marketplace.confirmUninstall.\(extensionID)")
            }
        }
        .padding(.top, 2)
    }

    // MARK: - Tab 2: Installed Extensions & Live Parameter Tweaker

    @ViewBuilder
    private var installedTweakerSection: some View {
        if extensionManager.items.isEmpty {
            EdgeGlassCard(cornerRadius: 14, padding: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("尚未安装任何扩展")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(tokens.primaryText)
                    Text("可前往「精选市场」一键安装官方零权限插件（如系统快捷控制），或点击右上角「导入 .edgedeckext」。")
                        .font(.system(size: 11))
                        .foregroundStyle(tokens.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    Button {
                        selectedTab = .curated
                    } label: {
                        Label("浏览精选市场", systemImage: "square.grid.2x2")
                    }
                    .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                }
            }
        } else if filteredInstalledItems.isEmpty {
            EdgeGlassCard(cornerRadius: 14, padding: 16) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(tokens.tertiaryText)
                    Text("没有匹配“\(searchQuery)”的已安装扩展")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(tokens.secondaryText)
                    Spacer(minLength: 4)
                    Button("清空搜索") {
                        searchQuery = ""
                    }
                    .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                }
            }
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(filteredInstalledItems) { item in
                        let isSelected = resolvedSelectedInstalledItem?.id == item.id
                        let status = resolvedTrustStatus(for: item)
                        Button {
                            selectedInstalledID = item.id
                            pendingUninstallID = nil
                            pendingUninstallRemoveConfig = false
                        } label: {
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(trustDotColor(for: status))
                                    .frame(width: 6, height: 6)
                                EdgeExtensionLogoView(
                                    extensionID: item.id,
                                    rootURL: item.descriptor.rootURL,
                                    logoFileName: item.descriptor.manifest.logo,
                                    fallbackSymbol: item.descriptor.manifest.icon,
                                    accentColor: isSelected ? tokens.activePillText : tokens.secondaryText,
                                    size: 15,
                                    framed: false
                                )
                                Text(item.descriptor.manifest.name)
                                    .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                                    .lineLimit(1)
                                if !item.descriptor.manifest.configSchema.isEmpty {
                                    Image(systemName: "slider.horizontal.3")
                                        .font(.system(size: 9, weight: .semibold))
                                        .opacity(0.75)
                                }
                            }
                            .foregroundStyle(isSelected ? tokens.activePillText : tokens.secondaryText)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5.5)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(isSelected ? tokens.activePillFill : tokens.inactivePillFill)
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("edgedeck.marketplace.installed.\(item.id)")
                    }
                }
            }

            if let active = resolvedSelectedInstalledItem {
                installedExtensionDetailCard(active)
            }
        }
    }

    private func installedExtensionDetailCard(_ item: EdgeExtensionItem) -> some View {
        let trustStatus = resolvedTrustStatus(for: item)
        let manifest = item.descriptor.manifest

        return EdgeGlassCard(cornerRadius: 14, padding: 14) {
            VStack(alignment: .leading, spacing: 11) {
                HStack(alignment: .top, spacing: 10) {
                    EdgeExtensionLogoView(
                        extensionID: item.id,
                        rootURL: item.descriptor.rootURL,
                        logoFileName: manifest.logo,
                        fallbackSymbol: manifest.icon,
                        accentColor: tokens.accent,
                        size: 42,
                        framed: true
                    )

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(manifest.name)
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(tokens.primaryText)

                            Text("v\(manifest.version)")
                                .font(.system(size: 10))
                                .monospacedDigit()
                                .foregroundStyle(tokens.tertiaryText)

                            Spacer(minLength: 4)

                            trustStatusPill(trustStatus)
                        }

                        if let subtitle = manifest.subtitle, !subtitle.isEmpty {
                            Text(subtitle)
                                .font(.system(size: 11))
                                .foregroundStyle(tokens.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Text("ID：\(item.id) · SHA-256：\(item.fingerprintSummary)")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(tokens.tertiaryText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }

                if case let .pendingReTrust(previousHash, currentHash) = trustStatus {
                    let danger = EdgeChromePalette.toneColor("error", for: effectiveColorScheme)
                    VStack(alignment: .leading, spacing: 7) {
                        HStack(alignment: .top, spacing: 7) {
                            Image(systemName: "exclamationmark.shield.fill")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(danger)
                                .padding(.top, 1)

                            VStack(alignment: .leading, spacing: 2) {
                                Text("代码已变更·待重审（PendingReTrust）")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(tokens.primaryText)
                                Text("检测到 Extensions/\(item.id)/ 内容发生变动，已自动熔断执行。原指纹 \(previousHash.prefix(8)) → 当前 \(currentHash.prefix(8))。")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(tokens.secondaryText)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }

                        HStack(spacing: 8) {
                            Button {
                                extensionManager.trust(item.id)
                                showStatus("已重新核验 SHA-256 并信任「\(manifest.name)」", tone: "ok")
                            } label: {
                                Label("重新核验并信任", systemImage: "checkmark.shield.fill")
                            }
                            .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                            .accessibilityIdentifier("edgedeck.marketplace.retrust.\(item.id)")

                            Button {
                                NSWorkspace.shared.open(item.descriptor.rootURL)
                            } label: {
                                Label("检查代码目录", systemImage: "folder")
                            }
                            .buttonStyle(EdgeTextActionButtonStyle())
                        }
                    }
                    .padding(10)
                    .background(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(danger.opacity(tokens.isDark ? 0.14 : 0.09))
                    )
                } else if trustStatus == .untrusted {
                    let warn = EdgeChromePalette.toneColor("warn", for: effectiveColorScheme)
                    HStack(spacing: 8) {
                        Image(systemName: "shield.lefthalf.filled")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(warn)
                        Text("此扩展尚未获得信任，脚本与动作当前处于拦截状态。")
                            .font(.system(size: 10.5))
                            .foregroundStyle(tokens.secondaryText)
                        Spacer(minLength: 4)
                        Button {
                            extensionManager.trust(item.id)
                            showStatus("已信任并启用「\(manifest.name)」", tone: "ok")
                        } label: {
                            Text("确认信任")
                        }
                        .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                    }
                    .padding(9)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(warn.opacity(tokens.isDark ? 0.13 : 0.09))
                    )
                }

                EdgeFlowWrapLayout(spacing: 6, rowSpacing: 6) {
                    Button {
                        promptExportArchive(for: item)
                    } label: {
                        Label("导出 .edgedeckext", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(EdgeTextActionButtonStyle())
                    .help("仅打包洁净的 Extensions/\(item.id)/，绝不包含个人配置")
                    .accessibilityIdentifier("edgedeck.marketplace.export.\(item.id)")

                    if let onAskAgentToTweak {
                        Button {
                            onAskAgentToTweak(item.id)
                        } label: {
                            Label("让 Agent 微调", systemImage: "sparkles")
                        }
                        .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                        .accessibilityIdentifier("edgedeck.marketplace.askAgent.\(item.id)")
                    }

                    if let onOpenWorkbench, manifest.hasWorkbench, trustStatus.isTrusted {
                        Button {
                            onOpenWorkbench(item.id)
                        } label: {
                            Label("打开工作台", systemImage: "macwindow")
                        }
                        .buttonStyle(EdgeTextActionButtonStyle())
                    }

                    Button {
                        NSWorkspace.shared.open(item.descriptor.rootURL)
                    } label: {
                        Label("打开目录", systemImage: "folder")
                    }
                    .buttonStyle(EdgeTextActionButtonStyle())

                    if trustStatus.isTrusted {
                        Button {
                            extensionManager.revoke(item.id)
                            showStatus("已撤销「\(manifest.name)」的信任授权", tone: "info")
                        } label: {
                            Label("撤销信任", systemImage: "hand.raised")
                        }
                        .buttonStyle(EdgeTextActionButtonStyle(destructive: true))
                    }

                    Button {
                        withAnimation(.spring(response: 0.22, dampingFraction: 0.92)) {
                            pendingUninstallID = item.id
                            pendingUninstallRemoveConfig = false
                        }
                    } label: {
                        Label("卸载", systemImage: "trash")
                    }
                    .buttonStyle(EdgeTextActionButtonStyle(destructive: true))
                    .accessibilityIdentifier("edgedeck.marketplace.uninstall.\(item.id)")
                }

                if pendingUninstallID == item.id {
                    Divider()
                        .overlay(tokens.hairline)

                    inlineUninstallConfirmation(
                        extensionID: item.id,
                        displayName: manifest.name,
                        compact: false
                    )
                }

                Divider()
                    .overlay(tokens.hairline)

                if !manifest.configSchema.isEmpty {
                    EdgeConfigSchemaFormView(
                        extensionID: item.id,
                        schema: manifest.configSchema,
                        configStore: configStore,
                        onConfigSaved: { savedID in
                            onConfigSaved?(savedID)
                            Task { @MainActor in
                                await extensionManager.refreshCard(extensionID: savedID)
                            }
                        }
                    )
                } else {
                    HStack(spacing: 8) {
                        Image(systemName: "info.circle")
                            .font(.system(size: 12))
                            .foregroundStyle(tokens.tertiaryText)
                        Text("该扩展当前未声明 configSchema（v1 兼容模式）。点击「让 Agent 微调」即可为其添加可视化参数。")
                            .font(.system(size: 10.5))
                            .foregroundStyle(tokens.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    // MARK: - Tab 3: Remote HTTPS Feeds (Manual Refresh Only)

    private var remoteFeedsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            EdgeGlassCard(cornerRadius: 14, padding: 13) {
                VStack(alignment: .leading, spacing: 9) {
                    VStack(alignment: .leading, spacing: 2.5) {
                        Text("远程 JSON 插件订阅源")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(tokens.primaryText)
                        Text("仅允许 https:// 索引（≤ 512 KB，10 秒超时）。零后台静默轮询，仅在手动点击刷新时拉取。")
                            .font(.system(size: 10.5))
                            .foregroundStyle(tokens.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    HStack(spacing: 8) {
                        TextField("https://example.com/edgedeck-market.json", text: $newFeedURLText)
                            .textFieldStyle(.plain)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(tokens.primaryText)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6.5)
                            .background(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(tokens.pillFill)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .strokeBorder(tokens.pillBorder, lineWidth: 0.75)
                                    .allowsHitTesting(false)
                            )
                            .onSubmit {
                                addRemoteFeed()
                            }
                            .accessibilityIdentifier("edgedeck.marketplace.feedInput")

                        Button {
                            addRemoteFeed()
                        } label: {
                            Label("添加", systemImage: "plus")
                        }
                        .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                        .accessibilityIdentifier("edgedeck.marketplace.addFeed")
                    }
                }
            }

            if preferences.marketplaceFeedURLs.isEmpty {
                EdgeGlassCard(cornerRadius: 14, padding: 14) {
                    HStack(spacing: 9) {
                        Image(systemName: "globe")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(tokens.tertiaryText)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("暂未配置远程订阅源")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(tokens.primaryText)
                            Text("离线内置「精选市场」已随时可用；如需接入团队或社区插件索引，可在上方添加 https:// JSON 地址。")
                                .font(.system(size: 10.5))
                                .foregroundStyle(tokens.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            } else {
                EdgeGlassCard(cornerRadius: 14, padding: 12) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("已配置订阅源（\(preferences.marketplaceFeedURLs.count)）")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(tokens.primaryText)
                            Spacer()
                            Button {
                                Task { @MainActor in
                                    await refreshAllRemoteFeeds()
                                }
                            } label: {
                                Label("立即手动刷新全部", systemImage: "arrow.clockwise")
                            }
                            .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                            .disabled(isRefreshingFeeds)
                        }

                        ForEach(preferences.marketplaceFeedURLs, id: \.self) { urlString in
                            Divider()
                                .overlay(tokens.hairline)

                            HStack(spacing: 8) {
                                Image(systemName: "lock.fill")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(EdgeChromePalette.toneColor("ok", for: effectiveColorScheme))

                                Text(urlString)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(tokens.primaryText)
                                    .lineLimit(1)
                                    .truncationMode(.middle)

                                Spacer(minLength: 4)

                                Button {
                                    Task { @MainActor in
                                        await refreshSingleFeed(urlString)
                                    }
                                } label: {
                                    Text("拉取")
                                }
                                .buttonStyle(EdgeTextActionButtonStyle())
                                .disabled(isRefreshingFeeds)

                                Button {
                                    removeRemoteFeed(urlString)
                                } label: {
                                    Text("移除")
                                }
                                .buttonStyle(EdgeTextActionButtonStyle(destructive: true))
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Trust Status & Helpers

    private var resolvedSelectedInstalledItem: EdgeExtensionItem? {
        let pool = filteredInstalledItems.isEmpty ? extensionManager.items : filteredInstalledItems
        if let selectedInstalledID,
           let match = pool.first(where: { $0.id == selectedInstalledID }) {
            return match
        }
        return pool.first(where: { !$0.descriptor.manifest.configSchema.isEmpty })
            ?? pool.first
    }

    private func ensureSelectedInstalledID() {
        if let selectedInstalledID,
           extensionManager.items.contains(where: { $0.id == selectedInstalledID }) {
            return
        }
        selectedInstalledID = extensionManager.items.first(where: { !$0.descriptor.manifest.configSchema.isEmpty })?.id
            ?? extensionManager.items.first?.id
    }

    private func resolvedTrustStatus(for item: EdgeExtensionItem) -> EdgeExtensionTrustStatus {
        if let status = try? extensionManager.trustStore.trustStatus(for: item.descriptor) {
            return status
        }
        return item.isTrusted ? .trusted : .untrusted
    }

    private func trustDotColor(for status: EdgeExtensionTrustStatus) -> Color {
        switch status {
        case .trusted:
            return EdgeChromePalette.toneColor("ok", for: effectiveColorScheme)
        case .untrusted:
            return EdgeChromePalette.toneColor("warn", for: effectiveColorScheme)
        case .pendingReTrust:
            return EdgeChromePalette.toneColor("error", for: effectiveColorScheme)
        }
    }

    private func trustStatusPill(_ status: EdgeExtensionTrustStatus) -> some View {
        switch status {
        case .trusted:
            return pillBadge(text: "已信任", color: EdgeChromePalette.toneColor("ok", for: effectiveColorScheme))
        case .untrusted:
            return pillBadge(text: "未信任", color: EdgeChromePalette.toneColor("warn", for: effectiveColorScheme))
        case .pendingReTrust:
            return pillBadge(text: "代码已变更·待重审", color: EdgeChromePalette.toneColor("error", for: effectiveColorScheme))
        }
    }

    private func catalogStatusBadge(installed: Bool, trust: EdgeExtensionTrustStatus?) -> (label: String, color: Color) {
        guard installed, let trust else {
            return ("可安装", tokens.secondaryText)
        }
        switch trust {
        case .trusted:
            return ("已启用", EdgeChromePalette.toneColor("ok", for: effectiveColorScheme))
        case .untrusted:
            return ("待信任", EdgeChromePalette.toneColor("warn", for: effectiveColorScheme))
        case .pendingReTrust:
            return ("需重审", EdgeChromePalette.toneColor("error", for: effectiveColorScheme))
        }
    }

    private func categoryLabel(for category: EdgeMarketplaceCategory) -> String {
        switch category {
        case .all: return "全部"
        case .ai: return "AI 与智能体"
        case .workspace: return "工作台"
        case .system: return "系统与监控"
        case .connector: return "效率连接器"
        }
    }

    private func resolvedCategory(for item: EdgeMarketplaceItem) -> EdgeMarketplaceCategory {
        for category in EdgeMarketplaceCategory.allCases where category != .all {
            if category.matches(item.category) {
                return category
            }
        }
        return .workspace
    }

    private func categoryAccentColor(for category: EdgeMarketplaceCategory) -> Color {
        switch category {
        case .all:
            return tokens.accent
        case .ai:
            return EdgeChromePalette.toneColor("violet", for: effectiveColorScheme)
        case .workspace:
            return tokens.accent
        case .system:
            return EdgeChromePalette.toneColor("ok", for: effectiveColorScheme)
        case .connector:
            return EdgeChromePalette.toneColor("warn", for: effectiveColorScheme)
        }
    }

    private func statusPillBadge(text: String, color: Color, showDot: Bool) -> some View {
        HStack(spacing: 4) {
            if showDot {
                Circle()
                    .fill(color)
                    .frame(width: 5, height: 5)
            }
            Text(text)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(color)
                .lineLimit(1)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2.5)
        .background(
            Capsule(style: .continuous)
                .fill(color.opacity(tokens.isDark ? 0.16 : 0.11))
        )
    }

    private func performUninstall(extensionID: String, displayName: String) {
        let shouldRemoveConfig = pendingUninstallRemoveConfig
        lastExportedArchiveURL = nil
        do {
            try extensionManager.uninstallExtension(id: extensionID, removeConfig: shouldRemoveConfig)
            pendingUninstallID = nil
            pendingUninstallRemoveConfig = false
            if pendingTrustPrompt?.extensionID == extensionID {
                pendingTrustPrompt = nil
            }
            ensureSelectedInstalledID()
            showStatus(
                shouldRemoveConfig
                    ? "已卸载「\(displayName)」并删除参数配置"
                    : "已卸载「\(displayName)」（已保留参数配置，可随时重新安装）",
                tone: "info"
            )
        } catch {
            showStatus("卸载「\(displayName)」失败：\(localizedMarketplaceError(error))", tone: "error")
        }
    }

    private func pillBadge(text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(
                Capsule(style: .continuous)
                    .fill(color.opacity(tokens.isDark ? 0.16 : 0.11))
            )
            .lineLimit(1)
    }

    // MARK: - Actions: Install / Import / Export / Manual Feed Refresh

    private func installBundledItem(_ item: EdgeMarketplaceItem, templateName: String) {
        lastExportedArchiveURL = nil
        do {
            let descriptor = try EdgeMarketplaceCatalog.installBundledTemplate(
                named: templateName,
                fromSearchRoots: bundledTemplateSearchRoots,
                into: extensionManager.catalog.directoryURL,
                overwriteExisting: false
            )
            EdgeExtensionLogoCache.shared.invalidate()
            extensionManager.reload()
            selectedInstalledID = descriptor.id
            let fingerprint = (try? extensionManager.trustStore.fingerprint(for: descriptor).shortSummary) ?? "sha256"
            pendingTrustPrompt = PendingTrustPrompt(
                extensionID: descriptor.id,
                displayName: descriptor.manifest.name,
                fingerprintSummary: fingerprint,
                originLabel: "内置官方精选"
            )
            showStatus("已安装「\(descriptor.manifest.name)」，请核验 SHA-256 指纹后启用", tone: "warn")
        } catch {
            showStatus("安装「\(item.name)」失败：\(localizedMarketplaceError(error))", tone: "error")
        }
    }

    private func installAllBundledItems(_ items: [EdgeMarketplaceItem]) {
        lastExportedArchiveURL = nil
        var installedNames: [String] = []
        var firstError: Error?
        var lastDescriptor: EdgeExtensionDescriptor?
        for item in items {
            guard let templateName = item.bundledTemplateName else { continue }
            do {
                let descriptor = try EdgeMarketplaceCatalog.installBundledTemplate(
                    named: templateName,
                    fromSearchRoots: bundledTemplateSearchRoots,
                    into: extensionManager.catalog.directoryURL,
                    overwriteExisting: false
                )
                installedNames.append(descriptor.manifest.name)
                lastDescriptor = descriptor
            } catch {
                if firstError == nil { firstError = error }
            }
        }
        EdgeExtensionLogoCache.shared.invalidate()
        extensionManager.reload()
        if let lastDescriptor {
            selectedInstalledID = lastDescriptor.id
        }
        if !installedNames.isEmpty {
            showStatus("已下载安装 \(installedNames.count) 项官方插件，请在右侧或「已安装微调」中核验启用", tone: "warn")
        } else if let firstError {
            showStatus("批量安装失败：\(localizedMarketplaceError(firstError))", tone: "error")
        }
    }

    private func installRemoteArchiveItem(_ item: EdgeMarketplaceItem, downloadURL: URL) async {
        lastExportedArchiveURL = nil
        guard downloadURL.scheme?.lowercased() == "https" else {
            showStatus("仅允许从 https:// 地址下载扩展包", tone: "error")
            return
        }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 20
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        do {
            let (data, response) = try await session.data(from: downloadURL)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                showStatus("下载失败：HTTP \(http.statusCode)", tone: "error")
                return
            }
            guard UInt64(data.count) <= EdgeMarketplaceCatalog.maxArchiveBytes else {
                showStatus("下载的扩展包超过 10 MB 安全上限，已拒绝", tone: "error")
                return
            }
            let tempArchive = FileManager.default.temporaryDirectory
                .appendingPathComponent("edgedeck-download-\(UUID().uuidString).edgedeckext")
            try data.write(to: tempArchive, options: .atomic)
            defer { try? FileManager.default.removeItem(at: tempArchive) }

            let descriptor = try EdgeMarketplaceCatalog.importExtensionArchive(
                from: tempArchive,
                into: extensionManager.catalog.directoryURL,
                overwriteExisting: false
            )
            extensionManager.reload()
            selectedInstalledID = descriptor.id
            let fingerprint = (try? extensionManager.trustStore.fingerprint(for: descriptor).shortSummary) ?? "sha256"
            pendingTrustPrompt = PendingTrustPrompt(
                extensionID: descriptor.id,
                displayName: descriptor.manifest.name,
                fingerprintSummary: fingerprint,
                originLabel: "远程扩展包"
            )
            showStatus("已安全导入「\(descriptor.manifest.name)」（默认未信任）", tone: "warn")
        } catch {
            showStatus("下载或导入失败：\(localizedMarketplaceError(error))", tone: "error")
        }
    }

    private func promptImportArchive() {
        lastExportedArchiveURL = nil
        let panel = NSOpenPanel()
        panel.title = "导入 .edgedeckext 扩展包"
        panel.message = "导入前将自动执行 ZIP 目录预检（拦截路径穿越 ../、符号链接、超 10 MB 或超 128 文件），导入后默认为未信任状态。"
        panel.prompt = "安全导入"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        var allowed: [UTType] = [.zip]
        if let customType = UTType(filenameExtension: "edgedeckext") {
            allowed.insert(customType, at: 0)
        }
        panel.allowedContentTypes = allowed

        guard panel.runModal() == .OK, let archiveURL = panel.url else { return }

        do {
            let descriptor = try EdgeMarketplaceCatalog.importExtensionArchive(
                from: archiveURL,
                into: extensionManager.catalog.directoryURL,
                overwriteExisting: false
            )
            try? extensionManager.trustStore.revoke(id: descriptor.id)
            extensionManager.reload()
            selectedInstalledID = descriptor.id
            let fingerprint = (try? extensionManager.trustStore.fingerprint(for: descriptor).shortSummary) ?? "sha256"
            pendingTrustPrompt = PendingTrustPrompt(
                extensionID: descriptor.id,
                displayName: descriptor.manifest.name,
                fingerprintSummary: fingerprint,
                originLabel: archiveURL.lastPathComponent
            )
            showStatus("已导入「\(descriptor.manifest.name)」（默认未信任，请审核 SHA-256）", tone: "warn")
        } catch {
            showStatus(localizedMarketplaceError(error), tone: "error")
        }
    }

    private func promptExportArchive(for item: EdgeExtensionItem) {
        let panel = NSSavePanel()
        panel.title = "导出扩展包（不含个人配置）"
        panel.message = "将仅打包洁净的 Extensions/\(item.id)/ 目录，绝不包含 ExtensionConfigs/\(item.id).json。"
        panel.prompt = "导出"
        panel.nameFieldStringValue = "\(item.id).edgedeckext"
        if let customType = UTType(filenameExtension: "edgedeckext") {
            panel.allowedContentTypes = [customType, .zip]
        }

        guard panel.runModal() == .OK, let targetURL = panel.url else { return }

        do {
            let exported = try EdgeMarketplaceCatalog.exportExtensionArchive(
                extensionDirectory: item.descriptor.rootURL,
                to: targetURL
            )
            lastExportedArchiveURL = exported
            showStatus("已导出洁净扩展包：\(exported.lastPathComponent)（未包含个人配置）", tone: "ok")
        } catch {
            lastExportedArchiveURL = nil
            showStatus("导出失败：\(localizedMarketplaceError(error))", tone: "error")
        }
    }

    private func addRemoteFeed() {
        lastExportedArchiveURL = nil
        let trimmed = newFeedURLText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard let url = URL(string: trimmed),
              url.scheme?.lowercased() == "https",
              let host = url.host,
              !host.isEmpty else {
            showStatus("订阅源必须使用有效的 https:// 地址（已拒绝非 HTTPS 链接）", tone: "error")
            return
        }
        var updated = preferences.marketplaceFeedURLs
        if !updated.contains(trimmed) {
            updated.append(trimmed)
            preferences.marketplaceFeedURLs = updated
        }
        newFeedURLText = ""
        showStatus("已添加订阅源：\(host)，点击刷新即可手动拉取", tone: "ok")
    }

    private func removeRemoteFeed(_ urlString: String) {
        lastExportedArchiveURL = nil
        preferences.marketplaceFeedURLs = preferences.marketplaceFeedURLs.filter { $0 != urlString }
        showStatus("已移除订阅源", tone: "info")
    }

    private func refreshAllRemoteFeeds() async {
        lastExportedArchiveURL = nil
        let feedURLs = preferences.marketplaceFeedURLs
        guard !feedURLs.isEmpty else {
            showStatus("未配置远程订阅源；当前展示离线内置精选市场", tone: "info")
            return
        }
        isRefreshingFeeds = true
        defer { isRefreshingFeeds = false }

        var fetched: [EdgeMarketplaceItem] = []
        var errors: [String] = []
        for raw in feedURLs {
            guard let url = URL(string: raw) else { continue }
            do {
                let items = try await EdgeMarketplaceCatalog.fetchRemoteIndex(from: url)
                fetched.append(contentsOf: items)
            } catch {
                errors.append("\(url.host ?? raw): \(localizedMarketplaceError(error))")
            }
        }
        remoteItems = fetched
        if errors.isEmpty {
            showStatus("已手动刷新 \(feedURLs.count) 个远程源，共发现 \(fetched.count) 个扩展条目", tone: "ok")
        } else {
            showStatus("部分订阅源刷新失败：\(errors.joined(separator: "；"))", tone: "warn")
        }
    }

    private func refreshSingleFeed(_ raw: String) async {
        lastExportedArchiveURL = nil
        guard let url = URL(string: raw) else { return }
        isRefreshingFeeds = true
        defer { isRefreshingFeeds = false }

        do {
            let items = try await EdgeMarketplaceCatalog.fetchRemoteIndex(from: url)
            var merged = remoteItems
            var existing = Set(merged.map(\.id))
            for item in items where existing.insert(item.id).inserted {
                merged.append(item)
            }
            remoteItems = merged
            showStatus("已拉取 \(url.host ?? raw)：获取 \(items.count) 个扩展", tone: "ok")
        } catch {
            showStatus("拉取失败：\(localizedMarketplaceError(error))", tone: "error")
        }
    }

    private func localizedMarketplaceError(_ error: Error) -> String {
        guard let marketError = error as? EdgeMarketplaceError else {
            return error.localizedDescription
        }
        switch marketError {
        case let .archivePathTraversal(entry):
            return "安全拦截（Zip-Slip 路径穿越）：压缩包包含非法路径「\(entry)」，已拒绝导入"
        case let .archiveSymlinkRejected(entry):
            return "安全拦截（符号链接拒绝）：压缩包包含符号链接「\(entry)」，已拒绝导入"
        case let .archiveTooLarge(bytes):
            let mb = String(format: "%.1f", Double(bytes) / 1_048_576.0)
            return "安全拦截（体积超限）：解压体积 \(mb) MB 超过 10 MB 上限"
        case let .archiveTooManyFiles(count):
            return "安全拦截（文件数超限）：压缩包包含 \(count) 个文件，超过 128 上限"
        case let .insecureFeedURL(url):
            return "安全拦截：订阅源仅支持 https://（已拒绝 \(url)）"
        case let .templateNotFound(name):
            return "未在本地模板目录找到内置模板「\(name)」"
        default:
            return marketError.localizedDescription
        }
    }

    private func showStatus(_ text: String, tone: String) {
        statusBannerText = text
        statusBannerTone = tone
    }
}
