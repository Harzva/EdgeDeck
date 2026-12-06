import AppKit
import Combine
import EdgeDeckCore
import SwiftUI

public enum EdgeQuickSearchGeometry: Sendable {
    public static let defaultSize = NSSize(width: 580, height: 440)
    private static let horizontalMargin: CGFloat = 16
    private static let verticalMargin: CGFloat = 16
    private static let upperThirdTopOffsetRatio: CGFloat = 0.18
    private static let minimumTopOffset: CGFloat = 48

    public static func panelFrame(
        for visibleFrame: NSRect,
        size: NSSize = defaultSize
    ) -> NSRect {
        let clampedWidth = min(
            size.width,
            max(320, visibleFrame.width - horizontalMargin * 2)
        )
        let clampedHeight = min(
            size.height,
            max(280, visibleFrame.height - verticalMargin * 2)
        )

        let rawX = round(visibleFrame.midX - clampedWidth / 2)
        let minX = visibleFrame.minX + horizontalMargin
        let maxX = max(minX, visibleFrame.maxX - clampedWidth - horizontalMargin)
        let x = min(max(rawX, minX), maxX)

        let topOffset = max(
            minimumTopOffset,
            round(visibleFrame.height * upperThirdTopOffsetRatio)
        )
        let rawY = visibleFrame.maxY - topOffset - clampedHeight
        let minY = visibleFrame.minY + verticalMargin
        let maxY = max(minY, visibleFrame.maxY - clampedHeight - verticalMargin)
        let y = min(max(rawY, minY), maxY)

        return NSRect(x: x, y: y, width: clampedWidth, height: clampedHeight)
    }
}

@MainActor
final class EdgeQuickSearchPanel: NSPanel {
    var onEscape: (@MainActor () -> Void)?
    var onQuickSelectIndex: (@MainActor (Int) -> Void)?

    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovableByWindowBackground = false
        animationBehavior = .utilityWindow
        setAccessibilityIdentifier("edgedeck-quick-search-panel")
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command,
           let chars = event.charactersIgnoringModifiers,
           chars.count == 1,
           let digit = Int(chars),
           (1...9).contains(digit) {
            onQuickSelectIndex?(digit - 1)
            return true
        }
        if event.keyCode == 53, flags.isEmpty {
            onEscape?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

private struct EdgeQuickSearchRootView: View {
    @ObservedObject var viewModel: EdgeQuickSearchViewModel
    let forcedColorScheme: ColorScheme?
    let appearanceMode: EdgeAppearanceMode
    let activeSkin: EdgeSkinDefinition?

    var body: some View {
        if let forcedColorScheme {
            EdgeQuickSearchView(viewModel: viewModel)
                .preferredColorScheme(forcedColorScheme)
                .environment(\.edgeAppearanceMode, appearanceMode)
                .environment(\.edgeActiveSkin, activeSkin)
        } else {
            EdgeQuickSearchView(viewModel: viewModel)
                .environment(\.edgeAppearanceMode, appearanceMode)
                .environment(\.edgeActiveSkin, activeSkin)
        }
    }
}

@MainActor
public final class EdgeQuickSearchController: NSObject, NSWindowDelegate {
    public static let shared = EdgeQuickSearchController()

    public let viewModel = EdgeQuickSearchViewModel()
    private var panel: EdgeQuickSearchPanel?
    private var hostingController: NSHostingController<EdgeQuickSearchRootView>?
    private var activeHandlers = EdgeQuickSearchActionHandlers()
    private var activeAppearance: NSAppearance?
    private var observedPreferences: EdgeDeckPreferences?
    private var appearanceCancellable: AnyCancellable?
    private var skinCancellable: AnyCancellable?
    private var skinStore: EdgeSkinStore = .shared
    private var suppressAutoDismiss = false

    public var isVisible: Bool {
        panel?.isVisible == true
    }

    public var panelWindow: NSWindow? {
        panel
    }

    public func show(
        preferences: EdgeDeckPreferences = .shared,
        extensionManager: EdgeExtensionManager = .shared,
        pinnedStore: EdgePinnedDockStore = .shared,
        skinStore: EdgeSkinStore = .shared,
        isDrawerVisible: Bool = false,
        handlers: EdgeQuickSearchActionHandlers
    ) {
        suppressAutoDismiss = false
        self.skinStore = skinStore
        observeAppearance(on: preferences, skinStore: skinStore)
        let activeSkin = Self.resolveActiveSkin(preferences: preferences, skinStore: skinStore)
        let resolvedAppearance = Self.resolveAppearance(explicit: nil, preferences: preferences, activeSkin: activeSkin)
        present(
            initialQuery: "",
            appearance: resolvedAppearance,
            activeSkin: activeSkin,
            activateApp: true,
            preferences: preferences,
            extensionManager: extensionManager,
            pinnedStore: pinnedStore,
            skinStore: skinStore,
            isDrawerVisible: isDrawerVisible,
            handlers: handlers
        )
    }

    public func hide() {
        suppressAutoDismiss = false
        panel?.orderOut(nil)
    }

    public func toggle(
        preferences: EdgeDeckPreferences = .shared,
        extensionManager: EdgeExtensionManager = .shared,
        pinnedStore: EdgePinnedDockStore = .shared,
        skinStore: EdgeSkinStore = .shared,
        isDrawerVisible: Bool = false,
        handlers: EdgeQuickSearchActionHandlers
    ) {
        if isVisible {
            hide()
        } else {
            show(
                preferences: preferences,
                extensionManager: extensionManager,
                pinnedStore: pinnedStore,
                skinStore: skinStore,
                isDrawerVisible: isDrawerVisible,
                handlers: handlers
            )
        }
    }

    public func presentForVisualCheck(
        initialQuery: String = "",
        appearance: NSAppearance? = nil,
        activeSkin: EdgeSkinDefinition? = nil,
        preferences: EdgeDeckPreferences = .shared,
        extensionManager: EdgeExtensionManager = .shared,
        pinnedStore: EdgePinnedDockStore = .shared,
        skinStore: EdgeSkinStore = .shared,
        isDrawerVisible: Bool = false,
        handlers: EdgeQuickSearchActionHandlers = EdgeQuickSearchActionHandlers()
    ) {
        suppressAutoDismiss = true
        self.skinStore = skinStore
        let resolvedSkin = activeSkin ?? Self.resolveActiveSkin(preferences: preferences, skinStore: skinStore)
        let resolvedAppearance = Self.resolveAppearance(explicit: appearance, preferences: preferences, activeSkin: resolvedSkin)
        present(
            initialQuery: initialQuery,
            appearance: resolvedAppearance,
            activeSkin: resolvedSkin,
            activateApp: false,
            preferences: preferences,
            extensionManager: extensionManager,
            pinnedStore: pinnedStore,
            skinStore: skinStore,
            isDrawerVisible: isDrawerVisible,
            handlers: handlers
        )
    }

    public static func resolveActiveSkin(
        preferences: EdgeDeckPreferences,
        skinStore: EdgeSkinStore = .shared
    ) -> EdgeSkinDefinition? {
        if preferences.appearanceMode == .system {
            return nil
        }
        return skinStore.skin(for: preferences.activeSkinID)
            ?? EdgeSkinPresets.preset(id: preferences.activeSkinID)
            ?? EdgeSkinPresets.preset(forLegacyAppearance: preferences.appearanceMode)
    }

    public static func resolveAppearance(
        explicit: NSAppearance?,
        preferences: EdgeDeckPreferences,
        activeSkin: EdgeSkinDefinition? = nil
    ) -> NSAppearance? {
        if let explicit {
            return explicit
        }
        if preferences.appearanceMode == .system {
            return nil
        }
        if let activeSkin {
            return NSAppearance(named: activeSkin.isDark ? .darkAqua : .aqua)
        }
        return preferences.appearanceMode.nsAppearanceName.flatMap { NSAppearance(named: $0) }
    }

    private func observeAppearance(on preferences: EdgeDeckPreferences, skinStore: EdgeSkinStore) {
        if observedPreferences === preferences, appearanceCancellable != nil {
            return
        }
        observedPreferences = preferences
        appearanceCancellable?.cancel()
        skinCancellable?.cancel()

        let refreshTheme: @MainActor () -> Void = { [weak self] in
            guard let self, !self.suppressAutoDismiss else { return }
            let resolvedSkin = Self.resolveActiveSkin(preferences: preferences, skinStore: skinStore)
            let resolved = Self.resolveAppearance(explicit: nil, preferences: preferences, activeSkin: resolvedSkin)
            self.activeAppearance = resolved
            self.panel?.appearance = resolved
            let forcedScheme: ColorScheme?
            if let resolved {
                let match = resolved.bestMatch(from: [.darkAqua, .aqua])
                forcedScheme = (match == .darkAqua) ? .dark : .light
            } else {
                forcedScheme = nil
            }
            self.hostingController?.rootView = EdgeQuickSearchRootView(
                viewModel: self.viewModel,
                forcedColorScheme: forcedScheme,
                appearanceMode: preferences.appearanceMode,
                activeSkin: resolvedSkin
            )
        }

        appearanceCancellable = preferences.$appearanceMode
            .dropFirst()
            .removeDuplicates()
            .sink { _ in
                Task { @MainActor in refreshTheme() }
            }

        skinCancellable = preferences.$activeSkinID
            .dropFirst()
            .removeDuplicates()
            .sink { _ in
                Task { @MainActor in refreshTheme() }
            }
    }

    public func writeVisualCheckSnapshotPNG(to url: URL) throws {
        guard let panel else {
            throw NSError(
                domain: "EdgeQuickSearchController",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Quick Search panel is not visible."]
            )
        }
        try Self.captureWindowPNG(panel, appearance: activeAppearance, to: url)
    }

    public static func captureWindowPNG(
        _ window: NSWindow,
        appearance: NSAppearance?,
        to url: URL
    ) throws {
        guard let contentView = window.contentView else {
            throw NSError(
                domain: "EdgeQuickSearchController",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Target window has no contentView."]
            )
        }
        contentView.layoutSubtreeIfNeeded()
        hideLegacyScrollbars(in: contentView)
        window.displayIfNeeded()
        let bounds = contentView.bounds
        guard bounds.width > 0, bounds.height > 0,
              let viewBitmap = contentView.bitmapImageRepForCachingDisplay(in: bounds) else {
            throw NSError(
                domain: "EdgeQuickSearchController",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "Unable to create snapshot bitmap."]
            )
        }
        contentView.cacheDisplay(in: bounds, to: viewBitmap)

        let scale = max(2.0, window.backingScaleFactor)
        let padding: CGFloat = 24
        let canvasSize = NSSize(
            width: bounds.width + padding * 2,
            height: bounds.height + padding * 2
        )
        let pixelWidth = Int(ceil(canvasSize.width * scale))
        let pixelHeight = Int(ceil(canvasSize.height * scale))
        guard let outputRep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelWidth,
            pixelsHigh: pixelHeight,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            throw NSError(
                domain: "EdgeQuickSearchController",
                code: 3,
                userInfo: [NSLocalizedDescriptionKey: "Unable to allocate composited bitmap."]
            )
        }
        outputRep.size = canvasSize

        let isDark = (appearance ?? window.effectiveAppearance).bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let topColor = isDark
            ? NSColor(calibratedRed: 0.08, green: 0.11, blue: 0.18, alpha: 1.0)
            : NSColor(calibratedRed: 0.87, green: 0.91, blue: 0.96, alpha: 1.0)
        let bottomColor = isDark
            ? NSColor(calibratedRed: 0.04, green: 0.05, blue: 0.09, alpha: 1.0)
            : NSColor(calibratedRed: 0.78, green: 0.84, blue: 0.92, alpha: 1.0)

        NSGraphicsContext.saveGraphicsState()
        if let context = NSGraphicsContext(bitmapImageRep: outputRep) {
            NSGraphicsContext.current = context
            if let gradient = NSGradient(starting: topColor, ending: bottomColor) {
                gradient.draw(in: NSRect(origin: .zero, size: canvasSize), angle: -90)
            } else {
                topColor.setFill()
                NSRect(origin: .zero, size: canvasSize).fill()
            }
            let drawRect = NSRect(origin: NSPoint(x: padding, y: padding), size: bounds.size)
            viewBitmap.draw(
                in: drawRect,
                from: .zero,
                operation: .sourceOver,
                fraction: 1.0,
                respectFlipped: true,
                hints: [.interpolation: NSImageInterpolation.high]
            )
            context.flushGraphics()
        }
        NSGraphicsContext.restoreGraphicsState()

        guard let pngData = outputRep.representation(using: .png, properties: [:]) else {
            throw NSError(
                domain: "EdgeQuickSearchController",
                code: 4,
                userInfo: [NSLocalizedDescriptionKey: "Unable to encode PNG snapshot."]
            )
        }
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try pngData.write(to: url, options: .atomic)
    }

    private func present(
        initialQuery: String,
        appearance: NSAppearance?,
        activeSkin: EdgeSkinDefinition?,
        activateApp: Bool,
        preferences: EdgeDeckPreferences,
        extensionManager: EdgeExtensionManager,
        pinnedStore: EdgePinnedDockStore,
        skinStore: EdgeSkinStore,
        isDrawerVisible: Bool,
        handlers: EdgeQuickSearchActionHandlers
    ) {
        activeHandlers = handlers
        activeAppearance = appearance

        let preset = preferences.searchShortcut
        viewModel.shortcutHint = preset == .disabled ? "快速搜索" : preset.displayName

        let items = EdgeQuickSearchEngine.buildItems(
            preferences: preferences,
            extensionManager: extensionManager,
            pinnedStore: pinnedStore,
            skinStore: skinStore,
            isDrawerVisible: isDrawerVisible
        )
        viewModel.onExecuteItem = { [weak self] item in
            self?.handleExecution(of: item)
        }
        viewModel.onDismiss = { [weak self] in
            self?.hide()
        }
        viewModel.load(
            items: items,
            initialQuery: initialQuery,
            category: .all,
            requestFocus: true
        )

        let forcedColorScheme: ColorScheme?
        if let appearance {
            let match = appearance.bestMatch(from: [.darkAqua, .aqua])
            forcedColorScheme = (match == .darkAqua) ? .dark : .light
        } else {
            forcedColorScheme = nil
        }

        let rootView = EdgeQuickSearchRootView(
            viewModel: viewModel,
            forcedColorScheme: forcedColorScheme,
            appearanceMode: preferences.appearanceMode,
            activeSkin: activeSkin
        )
        let targetPanel = ensurePanel(rootView: rootView)
        targetPanel.appearance = appearance
        hostingController?.rootView = rootView

        let screen = activeScreen()
        let visibleFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let frame = EdgeQuickSearchGeometry.panelFrame(for: visibleFrame)
        targetPanel.setFrame(frame, display: true)

        if activateApp {
            NSApplication.shared.activate(ignoringOtherApps: true)
            targetPanel.makeKeyAndOrderFront(nil)
        } else {
            targetPanel.orderFrontRegardless()
        }

        DispatchQueue.main.async { [weak self] in
            if let contentView = self?.panel?.contentView {
                Self.hideLegacyScrollbars(in: contentView)
            }
            self?.viewModel.focusToken &+= 1
        }
    }

    private func ensurePanel(rootView: EdgeQuickSearchRootView) -> EdgeQuickSearchPanel {
        if let existing = panel {
            return existing
        }
        let hosting = NSHostingController(rootView: rootView)
        let created = EdgeQuickSearchPanel(
            contentRect: NSRect(origin: .zero, size: EdgeQuickSearchGeometry.defaultSize)
        )
        created.contentViewController = hosting
        created.delegate = self
        created.onEscape = { [weak self] in
            self?.hide()
        }
        created.onQuickSelectIndex = { [weak self] index in
            self?.viewModel.execute(at: index)
        }
        hostingController = hosting
        panel = created
        return created
    }

    private func handleExecution(of item: EdgeSearchItem) {
        let handlers = activeHandlers
        hide()
        EdgeQuickSearchEngine.execute(item.action, handlers: handlers)
    }

    private func activeScreen() -> NSScreen? {
        let pointer = NSEvent.mouseLocation
        if let hovered = NSScreen.screens.first(where: { NSMouseInRect(pointer, $0.frame, false) }) {
            return hovered
        }
        return NSScreen.main ?? NSScreen.screens.first
    }

    private static func hideLegacyScrollbars(in view: NSView) {
        if let scrollView = view as? NSScrollView {
            scrollView.scrollerStyle = .overlay
            scrollView.hasVerticalScroller = false
            scrollView.hasHorizontalScroller = false
            scrollView.autohidesScrollers = true
        }
        for subview in view.subviews {
            hideLegacyScrollbars(in: subview)
        }
    }

    public func windowDidResignKey(_ notification: Notification) {
        guard !suppressAutoDismiss else { return }
        hide()
    }

    public func windowWillClose(_ notification: Notification) {
        suppressAutoDismiss = false
    }
}
