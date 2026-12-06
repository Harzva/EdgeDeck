import AppKit
import EdgeDeckCore
import SwiftUI

@MainActor
public final class EdgeQuickSearchViewModel: ObservableObject {
    @Published public private(set) var allItems: [EdgeSearchItem] = []
    @Published public private(set) var results: [EdgeSearchItem] = []
    @Published public var query: String = "" {
        didSet {
            if query != oldValue {
                recomputeResults(resetSelection: true)
            }
        }
    }
    @Published public var selectedCategory: EdgeSearchCategory = .all {
        didSet {
            if selectedCategory != oldValue {
                recomputeResults(resetSelection: true)
            }
        }
    }
    @Published public var selectedIndex: Int = 0
    @Published public var focusToken: UInt64 = 0
    @Published public var shortcutHint: String = "⌃⌥Space"

    public var onExecuteItem: (@MainActor (EdgeSearchItem) -> Void)?
    public var onDismiss: (@MainActor () -> Void)?

    public init() {}

    public func load(
        items: [EdgeSearchItem],
        initialQuery: String = "",
        category: EdgeSearchCategory = .all,
        requestFocus: Bool = true
    ) {
        allItems = items
        selectedCategory = category
        query = initialQuery
        recomputeResults(resetSelection: true)
        if requestFocus {
            focusToken &+= 1
        }
    }

    public func moveSelectionUp() {
        guard !results.isEmpty else { return }
        selectedIndex = max(0, selectedIndex - 1)
    }

    public func moveSelectionDown() {
        guard !results.isEmpty else { return }
        selectedIndex = min(results.count - 1, selectedIndex + 1)
    }

    public func cycleNextCategory() {
        selectedCategory = selectedCategory.next
    }

    public func cyclePreviousCategory() {
        selectedCategory = selectedCategory.previous
    }

    public func resetFilter() {
        selectedCategory = .all
        query = ""
        recomputeResults(resetSelection: true)
        focusToken &+= 1
    }

    public func executeSelected() {
        execute(at: selectedIndex)
    }

    public func execute(at index: Int) {
        guard results.indices.contains(index) else { return }
        onExecuteItem?(results[index])
    }

    public func dismiss() {
        onDismiss?()
    }

    private func recomputeResults(resetSelection: Bool) {
        results = EdgeQuickSearchEngine.filter(
            allItems,
            query: query,
            category: selectedCategory
        )
        if resetSelection || results.isEmpty {
            selectedIndex = 0
        } else {
            selectedIndex = min(selectedIndex, results.count - 1)
        }
    }
}

private struct EdgeQuickSearchInputField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let focusToken: UInt64
    let isDark: Bool
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void
    let onSubmit: () -> Void
    let onNextCategory: () -> Void
    let onPreviousCategory: () -> Void
    let onEscape: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(string: text)
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = NSFont.systemFont(ofSize: 16, weight: .regular)
        field.lineBreakMode = .byTruncatingTail
        field.usesSingleLineMode = true
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.delegate = context.coordinator
        field.setAccessibilityIdentifier("edgedeck-quick-search-input")
        applyAppearance(to: field)
        context.coordinator.lastFocusToken = focusToken
        requestFocusIfPossible(field)
        return field
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        context.coordinator.parent = self
        if nsView.stringValue != text {
            nsView.stringValue = text
        }
        applyAppearance(to: nsView)
        if context.coordinator.lastFocusToken != focusToken {
            context.coordinator.lastFocusToken = focusToken
            requestFocusIfPossible(nsView)
        }
    }

    private func applyAppearance(to field: NSTextField) {
        let textColor = isDark
            ? NSColor(srgbRed: 0.969, green: 0.969, blue: 0.980, alpha: 1.0)
            : NSColor(srgbRed: 0.067, green: 0.067, blue: 0.086, alpha: 1.0)
        let placeholderColor = isDark
            ? NSColor(srgbRed: 0.48, green: 0.48, blue: 0.54, alpha: 0.95)
            : NSColor(srgbRed: 0.478, green: 0.478, blue: 0.533, alpha: 0.92)
        field.textColor = textColor
        field.placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [
                .font: NSFont.systemFont(ofSize: 16, weight: .regular),
                .foregroundColor: placeholderColor,
            ]
        )
    }

    private func requestFocusIfPossible(_ field: NSTextField) {
        DispatchQueue.main.async {
            guard let window = field.window else { return }
            if window.firstResponder !== field.currentEditor() {
                window.makeFirstResponder(field)
            }
            if let editor = field.currentEditor() as? NSTextView {
                let length = (field.stringValue as NSString).length
                editor.selectedRange = NSRange(location: length, length: 0)
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: EdgeQuickSearchInputField
        var lastFocusToken: UInt64 = 0

        init(parent: EdgeQuickSearchInputField) {
            self.parent = parent
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            if parent.text != field.stringValue {
                parent.text = field.stringValue
            }
        }

        func control(
            _ control: NSControl,
            textView: NSTextView,
            doCommandBy commandSelector: Selector
        ) -> Bool {
            if textView.hasMarkedText() {
                return false
            }
            switch commandSelector {
            case #selector(NSResponder.moveUp(_:)):
                parent.onMoveUp()
                return true
            case #selector(NSResponder.moveDown(_:)):
                parent.onMoveDown()
                return true
            case #selector(NSResponder.insertNewline(_:)),
                 #selector(NSResponder.insertLineBreak(_:)):
                parent.onSubmit()
                return true
            case #selector(NSResponder.insertTab(_:)):
                parent.onNextCategory()
                return true
            case #selector(NSResponder.insertBacktab(_:)):
                parent.onPreviousCategory()
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                parent.onEscape()
                return true
            default:
                return false
            }
        }
    }
}

public struct EdgeQuickSearchView: View {
    @ObservedObject var viewModel: EdgeQuickSearchViewModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin
    @State private var hoveredItemID: String?

    public init(viewModel: EdgeQuickSearchViewModel) {
        self.viewModel = viewModel
    }

    private var tokens: EdgeSkinTokens {
        EdgeChromePalette.tokens(for: appearanceMode, activeSkin: activeSkin, colorScheme: colorScheme)
    }
    private var isDark: Bool { tokens.isDark }
    private var primaryText: Color { tokens.primaryText }
    private var secondaryText: Color { tokens.secondaryText }
    private var accentColor: Color { tokens.accent }

    public var body: some View {
        EdgeGlassShell(orientation: .floating, cornerRadius: 26, showsShadow: false) {
            VStack(spacing: 0) {
                VStack(spacing: 11) {
                    searchHeader
                    categoryTabBar
                }
                .padding(.horizontal, 16)
                .padding(.top, 16)
                .padding(.bottom, 12)

                hairlineDivider
                resultsSection
                hairlineDivider
                footerBar
            }
            .background(alignment: .top) {
                // Whisper-quiet matte-obsidian sheen matching Swivora's deep charcoal surface
                LinearGradient(
                    colors: isDark
                        ? [Color.white.opacity(0.028), .clear]
                        : [Color.white.opacity(0.65), .clear],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 68)
                .allowsHitTesting(false)
            }
        }
        .frame(width: 580, height: 440)
        .accessibilityIdentifier("edgedeck-quick-search-palette")
    }

    private var searchHeader: some View {
        HStack(spacing: 10) {
            Text(Image(systemName: "magnifyingglass"))
                .font(.system(size: 14.5, weight: .semibold))
                .foregroundStyle(isDark ? secondaryText : accentColor)
                .frame(width: 20)

            EdgeQuickSearchInputField(
                text: $viewModel.query,
                placeholder: "搜索工作台、固定项、应用、扩展或动作…",
                focusToken: viewModel.focusToken,
                isDark: isDark,
                onMoveUp: { viewModel.moveSelectionUp() },
                onMoveDown: { viewModel.moveSelectionDown() },
                onSubmit: { viewModel.executeSelected() },
                onNextCategory: { viewModel.cycleNextCategory() },
                onPreviousCategory: { viewModel.cyclePreviousCategory() },
                onEscape: { viewModel.dismiss() }
            )
            .frame(height: 24)

            if !viewModel.query.isEmpty {
                Button {
                    viewModel.query = ""
                    viewModel.focusToken &+= 1
                } label: {
                    Text(Image(systemName: "xmark.circle.fill"))
                        .font(.system(size: 14))
                        .foregroundStyle(secondaryText.opacity(0.85))
                }
                .buttonStyle(.plain)
                .help("清空搜索词")
                .accessibilityLabel("清空搜索词")
            }

            Text(viewModel.shortcutHint)
                .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                .foregroundStyle(secondaryText)
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(
                    Capsule(style: .continuous)
                        .fill(tokens.inactivePillFill)
                )
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background {
            Capsule(style: .continuous)
                .fill(tokens.pillFill)
        }
        .overlay {
            Capsule(style: .continuous)
                .strokeBorder(tokens.pillBorder, lineWidth: 1.0)
                .allowsHitTesting(false)
        }
    }

    private var categoryTabBar: some View {
        HStack(spacing: 6) {
            ForEach(EdgeSearchCategory.allCases) { category in
                let isSelected = viewModel.selectedCategory == category
                let selectedFg = tokens.activePillText
                let selectedBg = tokens.activePillFill
                let unselectedFg = isDark
                    ? tokens.primaryText.opacity(0.82)
                    : secondaryText
                Button {
                    viewModel.selectedCategory = category
                    viewModel.focusToken &+= 1
                } label: {
                    Text(category.title)
                        .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                        .tracking(-0.1)
                        .foregroundStyle(isSelected ? selectedFg : unselectedFg)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5.5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(isSelected ? selectedBg : tokens.inactivePillFill)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("edgedeck-quick-search-tab-\(category.rawValue)")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }

            Spacer(minLength: 4)

            if viewModel.selectedCategory != .all {
                Button("显示全部") {
                    viewModel.selectedCategory = .all
                    viewModel.focusToken &+= 1
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(accentColor)
            }
        }
    }

    private var resultsSection: some View {
        Group {
            if viewModel.results.isEmpty {
                emptyStateView
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(spacing: 3) {
                            ForEach(Array(viewModel.results.enumerated()), id: \.element.id) { index, item in
                                resultRow(item: item, index: index)
                                    .id(item.id)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.top, 8)
                        .padding(.bottom, 16)
                    }
                    .scrollIndicators(.hidden)
                    .edgeScrollBottomFade(height: 16)
                    .onChange(of: viewModel.selectedIndex) { newIndex in
                        guard viewModel.results.indices.contains(newIndex) else { return }
                        let targetID = viewModel.results[newIndex].id
                        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                        withAnimation(reduceMotion ? .easeOut(duration: 0.08) : .spring(response: 0.24, dampingFraction: 1.0)) {
                            proxy.scrollTo(targetID, anchor: .center)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func resultRow(item: EdgeSearchItem, index: Int) -> some View {
        let isSelected = index == viewModel.selectedIndex
        let isHovered = hoveredItemID == item.id && !isSelected
        let tint = categoryTint(item.category)

        return Button {
            viewModel.selectedIndex = index
            viewModel.execute(at: index)
        } label: {
            HStack(spacing: 11) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(tint.opacity(isSelected ? 0.24 : 0.14))
                        .frame(width: 30, height: 30)
                    Text(Image(systemName: item.symbolName))
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(tint)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .tracking(-0.2)
                        .foregroundStyle(primaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Text(item.subtitle)
                        .font(.system(size: 11.5, weight: .regular))
                        .foregroundStyle(secondaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                Spacer(minLength: 8)

                if let badge = item.badge, !badge.isEmpty {
                    Text(badge)
                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(isSelected ? primaryText : secondaryText)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2.5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(
                                    isSelected
                                        ? accentColor.opacity(isDark ? 0.24 : 0.16)
                                        : EdgeChromePalette.subtleSurface(for: colorScheme)
                                )
                        )
                        .lineLimit(1)
                }

                if index < 9 {
                    Text("⌘\(index + 1)")
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(isSelected ? accentColor : EdgeChromePalette.tertiaryText(for: colorScheme))
                        .frame(minWidth: 24, alignment: .trailing)
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(
                        isSelected
                            ? tokens.selectedRow
                            : (isHovered ? tokens.hoverSurface : Color.clear)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(
                        isSelected ? accentColor.opacity(isDark ? 0.45 : 0.28) : Color.clear,
                        lineWidth: 0.85
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            hoveredItemID = hovering ? item.id : (hoveredItemID == item.id ? nil : hoveredItemID)
        }
        .accessibilityIdentifier("edgedeck-quick-search-row-\(index)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var emptyStateView: some View {
        VStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(EdgeChromePalette.tertiaryText(for: colorScheme))

            Text("未找到匹配项")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(primaryText)

            Text("尝试更换关键词，或按 Tab 切换分类")
                .font(.system(size: 12))
                .foregroundStyle(secondaryText)

            Button("重置筛选") {
                viewModel.resetFilter()
            }
            .buttonStyle(.plain)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(accentColor)
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(
                Capsule(style: .continuous)
                    .fill(EdgeChromePalette.selectedRowBackground(for: colorScheme))
            )
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }

    private var footerBar: some View {
        HStack(spacing: 12) {
            Text("↑↓ 选择 · ↩ 执行 · Tab 切分类 · ⌘1-9 直达 · Esc 关闭")
                .font(.system(size: 11, weight: .regular))
                .foregroundStyle(secondaryText)
                .lineLimit(1)

            Spacer(minLength: 8)

            Text("\(viewModel.results.count) 项结果")
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(secondaryText)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
    }

    private var hairlineDivider: some View {
        Rectangle()
            .fill(tokens.hairline)
            .frame(height: 1)
    }

    private func categoryTint(_ category: EdgeSearchCategory) -> Color {
        switch category {
        case .all:
            return accentColor
        case .pinned:
            return isDark
                ? Color(red: 0.345, green: 0.784, blue: 1.000) // #58C8FF crisp sky-cyan
                : Color(red: 0.008, green: 0.518, blue: 0.780) // #0284C7
        case .layout:
            return accentColor
        case .extensions:
            return EdgeChromePalette.toneColor("violet", for: colorScheme)
        case .actions:
            return EdgeChromePalette.toneColor("ok", for: colorScheme)
        }
    }
}
