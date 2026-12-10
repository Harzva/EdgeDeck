import AppKit
import EdgeDeckCore
import SwiftUI
import WebKit

public enum EdgeDrawerSnapshotError: Error, LocalizedError, Sendable {
    case panelNotPresented
    case bitmapCreationFailed
    case pngEncodingFailed

    public var errorDescription: String? {
        switch self {
        case .panelNotPresented:
            return "Drawer is not currently presented for visual check."
        case .bitmapCreationFailed:
            return "Unable to allocate Retina bitmap representation for drawer snapshot."
        case .pngEncodingFailed:
            return "Unable to encode drawer snapshot bitmap as PNG."
        }
    }
}

struct EdgeDrawerCachedWebViewSnapshot {
    let rectInContentView: NSRect
    let image: NSImage
}

/// Dedicated Retina snapshot renderer & visual-check backdrop helper extracted from `EdgeDrawerController`.
@MainActor
enum EdgeDrawerSnapshotRenderer {
    static func visualCheckCanvasSize(side: EdgeDockSide, bodyWidth: CGFloat) -> CGSize {
        switch side {
        case .left, .right:
            let drawerHeight: CGFloat = 804
            return CGSize(width: bodyWidth + 48, height: drawerHeight + 64)
        case .top:
            let drawerWidth = bodyWidth + EdgeArchitecturalMetrics.flareHeight * 2
            let drawerHeight = EdgePanelGeometry.defaultTopSize.height
            return CGSize(width: drawerWidth + 96, height: drawerHeight + 48)
        }
    }

    static func wrapWithVisualCheckBackdrop<Content: View>(
        _ themedInner: Content,
        side: EdgeDockSide,
        forcedColorScheme: ColorScheme?,
        activeMode: EdgeAppearanceMode,
        activeSkin: EdgeSkinDefinition?,
        surfaceStyle: EdgeSurfaceStyle = .cards
    ) -> AnyView {
        let isDark = forcedColorScheme == .dark || (activeSkin?.isDark ?? activeMode.isDarkSkin)
        let snapshotInsets: EdgeInsets = {
            switch side {
            case .right:
                return EdgeInsets(top: 32, leading: 48, bottom: 32, trailing: 0)
            case .left:
                return EdgeInsets(top: 32, leading: 0, bottom: 32, trailing: 48)
            case .top:
                return EdgeInsets(top: 0, leading: 48, bottom: 48, trailing: 48)
            }
        }()

        let framed = ZStack {
            EdgeDrawerVisualCheckBackdrop(isDark: isDark, side: side)
            themedInner
                .padding(snapshotInsets)
        }

        if let forcedColorScheme {
            return AnyView(
                framed
                    .environment(\.colorScheme, forcedColorScheme)
                    .environment(\.edgeAppearanceMode, activeMode)
                    .environment(\.edgeActiveSkin, activeSkin)
                    .environment(\.edgeSurfaceStyle, surfaceStyle)
            )
        }
        return AnyView(
            framed
                .environment(\.edgeAppearanceMode, activeMode)
                .environment(\.edgeActiveSkin, activeSkin)
                .environment(\.edgeSurfaceStyle, surfaceStyle)
        )
    }

    static func captureVisibleWebViewSnapshots(
        in contentView: NSView?
    ) async -> [EdgeDrawerCachedWebViewSnapshot] {
        guard let contentView else { return [] }
        let webViews = findWebViews(in: contentView)
        var captured: [EdgeDrawerCachedWebViewSnapshot] = []
        for webView in webViews {
            guard !webView.isHidden, webView.bounds.width > 1, webView.bounds.height > 1 else {
                continue
            }
            let rect = webView.convert(webView.bounds, to: contentView)
            let config = WKSnapshotConfiguration()
            config.rect = webView.bounds
            config.snapshotWidth = NSNumber(value: Double(webView.bounds.width * 2.0))
            config.afterScreenUpdates = true
            if let image = try? await webView.takeSnapshot(configuration: config) {
                captured.append(EdgeDrawerCachedWebViewSnapshot(rectInContentView: rect, image: image))
            }
        }
        return captured
    }

    static func writeSnapshotPNG(
        panel: NSPanel?,
        appearance: NSAppearance?,
        webViewSnapshots: [EdgeDrawerCachedWebViewSnapshot],
        hasWebLoadError: Bool,
        to url: URL
    ) throws {
        guard let panel, let contentView = panel.contentView else {
            throw EdgeDrawerSnapshotError.panelNotPresented
        }

        if let appearance {
            panel.appearance = appearance
            contentView.appearance = appearance
        }
        contentView.layoutSubtreeIfNeeded()
        hideLegacyScrollbars(in: contentView)
        panel.displayIfNeeded()

        let bounds = contentView.bounds
        let scale: CGFloat = 2.0
        let pixelWidth = max(1, Int((bounds.width * scale).rounded()))
        let pixelHeight = max(1, Int((bounds.height * scale).rounded()))

        guard let rep = NSBitmapImageRep(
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
            throw EdgeDrawerSnapshotError.bitmapCreationFailed
        }
        rep.size = bounds.size

        if let appearance {
            appearance.performAsCurrentDrawingAppearance {
                contentView.cacheDisplay(in: bounds, to: rep)
            }
        } else {
            contentView.cacheDisplay(in: bounds, to: rep)
        }

        // Composite GPU-rendered WKWebView snapshots cleanly inside their rounded viewport frame
        // so live dashboards render razor-sharp without TCC permissions.
        if !hasWebLoadError,
           !webViewSnapshots.isEmpty,
           let ctx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = ctx
            ctx.imageInterpolation = .high
            for entry in webViewSnapshots {
                ctx.saveGraphicsState()
                NSBezierPath(roundedRect: entry.rectInContentView, xRadius: 12, yRadius: 12).addClip()
                entry.image.draw(
                    in: entry.rectInContentView,
                    from: NSRect(origin: .zero, size: entry.image.size),
                    operation: .sourceOver,
                    fraction: 1.0
                )
                ctx.restoreGraphicsState()
            }
            NSGraphicsContext.restoreGraphicsState()
        }

        guard let pngData = rep.representation(using: .png, properties: [:]) else {
            throw EdgeDrawerSnapshotError.pngEncodingFailed
        }

        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try pngData.write(to: url, options: .atomic)
    }

    static func hideLegacyScrollbars(in view: NSView) {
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

    static func findWebViews(in view: NSView) -> [WKWebView] {
        var result: [WKWebView] = []
        if let webView = view as? WKWebView {
            result.append(webView)
            return result
        }
        for subview in view.subviews {
            result.append(contentsOf: findWebViews(in: subview))
        }
        return result
    }
}

// MARK: - EdgeDrawerController Visual Check & Snapshot Capture

public extension EdgeDrawerController {
    func presentForVisualCheck(
        side: EdgeDockSide,
        appearance: NSAppearance?,
        appearanceMode: EdgeAppearanceMode? = nil,
        skin: EdgeSkinDefinition? = nil,
        surfaceStyleOverride: EdgeSurfaceStyle? = nil,
        focusHoverID: String? = nil,
        widgetLayoutOverride: EdgeWidgetLayoutMode? = nil,
        widgetTabOverride: EdgeWidgetDeckTab? = nil,
        widgetDetailFocusID: String? = nil,
        bodyWidthOverride: CGFloat? = nil,
        preferences: EdgeDeckPreferences,
        extensionManager: EdgeExtensionManager,
        skinStore: EdgeSkinStore? = nil,
        onOpenSearch: @escaping @MainActor () -> Void,
        onOpenWorkbench: @escaping @MainActor (String?) -> Void
    ) {
        if let skinStore {
            self.skinStore = skinStore
        }
        let resolvedMode = appearanceMode ?? preferences.appearanceMode
        preferences.appearanceMode = resolvedMode
        if let skin {
            preferences.activeSkinID = skin.id
        }
        let effectiveAppearance = appearance
            ?? skin.flatMap { NSAppearance(named: $0.isDark ? .darkAqua : .aqua) }
            ?? resolvedMode.nsAppearanceName.flatMap { NSAppearance(named: $0) }
        isVisualCheckMode = true
        visualCheckAppearance = effectiveAppearance
        visualCheckAppearanceMode = resolvedMode
        visualCheckSkin = skin
        visualCheckSurfaceStyleOverride = surfaceStyleOverride
        visualCheckWidgetLayoutOverride = widgetLayoutOverride
        visualCheckWidgetTabOverride = widgetTabOverride
        visualCheckForcedRole = .widgetDeck
        visualCheckInitialRailMode = .list
        cachedWebViewSnapshots.removeAll()
        idleHibernationTask?.cancel()
        idleHibernationTask = nil
        activeWorkbenchItemID = nil

        preferences.dockSide = side
        preferences.setSideRole(side, role: .widgetDeck)
        preferences.setSidePinned(side, pinned: true)
        preferences.pinned = true
        currentDockSide = side
        if let bodyWidthOverride, !side.isHorizontal {
            currentBodyWidth = EdgeSideConfig.clampRailWidth(bodyWidthOverride, for: side)
        } else {
            currentBodyWidth = side.isHorizontal ? EdgePanelGeometry.defaultTopSize.width : EdgePanelGeometry.defaultVerticalWidth
        }

        let allSnapshotIDs: [String] = preferences.visibleWidgetOrder.flatMap { widgetID -> [String] in
            if widgetID == .extensions && !extensionManager.items.isEmpty {
                return extensionManager.items.map { "ext:\($0.id)" }
            }
            return [widgetID.rawValue]
        }
        let orderedSnapshotIDs = preferences.orderedWidgetIDs(from: allSnapshotIDs, defaultOrder: allSnapshotIDs)

        func resolveSnapshotWidgetID(_ raw: String) -> String {
            if orderedSnapshotIDs.contains(raw) { return raw }
            let extPrefixed = "ext:\(raw)"
            if orderedSnapshotIDs.contains(extPrefixed) { return extPrefixed }
            return raw
        }

        if let rawHoverID = focusHoverID?.trimmingCharacters(in: .whitespacesAndNewlines), !rawHoverID.isEmpty {
            let resolvedHoverID = resolveSnapshotWidgetID(rawHoverID)
            // Backward compatibility: --focus-hover-id without explicit --widget-layout forces .list + .all.
            if visualCheckWidgetLayoutOverride == nil {
                visualCheckWidgetLayoutOverride = .list
            }
            if visualCheckWidgetTabOverride == nil {
                visualCheckWidgetTabOverride = .all
            }
            focusCoordinator.applySnapshotFocusHover(
                id: resolvedHoverID,
                orderedIDs: orderedSnapshotIDs,
                preferences: preferences.widgetFocusPreferences
            )
        } else if let rawDetailID = widgetDetailFocusID?.trimmingCharacters(in: .whitespacesAndNewlines), !rawDetailID.isEmpty {
            focusCoordinator.resetImmediately()
            let resolvedDetailID = resolveSnapshotWidgetID(rawDetailID)
            let isUntrustedExt: Bool = {
                guard resolvedDetailID.hasPrefix("ext:") else { return false }
                let bareID = String(resolvedDetailID.dropFirst(4))
                if let ext = extensionManager.item(for: bareID) {
                    return !ext.isTrusted
                }
                return false
            }()
            if !isUntrustedExt {
                focusCoordinator.openDetailFocus(id: resolvedDetailID)
            }
        } else {
            focusCoordinator.resetImmediately()
        }

        bindDependencies(
            preferences: preferences,
            extensionManager: extensionManager,
            onOpenSearch: onOpenSearch,
            onOpenWorkbench: onOpenWorkbench
        )
        systemPulseModel.refresh()

        let canvasSize = EdgeDrawerSnapshotRenderer.visualCheckCanvasSize(side: side, bodyWidth: currentBodyWidth)
        let frame = CGRect(x: 120, y: 120, width: canvasSize.width, height: canvasSize.height)

        let panel = ensurePanel(initialFrame: frame)
        panel.appearance = effectiveAppearance
        trackingContainer?.appearance = effectiveAppearance
        panel.hasShadow = false
        panel.setFrame(frame, display: true)

        let forcedScheme = Self.colorScheme(for: effectiveAppearance)
        updateRootView(forcedColorScheme: forcedScheme, paddedSnapshotBackdrop: true)

        panel.alphaValue = 1
        panel.orderFrontRegardless()
        isVisible = true
        panel.contentView?.layoutSubtreeIfNeeded()
        if let contentView = panel.contentView {
            EdgeDrawerSnapshotRenderer.hideLegacyScrollbars(in: contentView)
        }
        panel.displayIfNeeded()
    }

    func presentWorkspaceForVisualCheck(
        side: EdgeDockSide = .left,
        appearance: NSAppearance?,
        appearanceMode: EdgeAppearanceMode? = nil,
        skin: EdgeSkinDefinition? = nil,
        preferences: EdgeDeckPreferences,
        pinnedStore: EdgePinnedDockStore,
        extensionManager: EdgeExtensionManager = .shared,
        skinStore: EdgeSkinStore? = nil,
        screenshotStore: EdgeScreenshotShelfStore? = nil,
        activeItemID: UUID? = nil,
        expandedWidth: CGFloat? = nil,
        waitMilliseconds: Int = 2000,
        initialRailMode: EdgeWorkspaceRailInitialMode = .list,
        publicAIOnly: Bool = false,
        onOpenHub: (@MainActor (EdgeHubSection) -> Void)? = nil
    ) async {
        if let skinStore {
            self.skinStore = skinStore
        }
        if let screenshotStore {
            self.screenshotStore = screenshotStore
        }
        let resolvedMode = appearanceMode ?? preferences.appearanceMode
        preferences.appearanceMode = resolvedMode
        if let skin {
            preferences.activeSkinID = skin.id
        }
        let effectiveAppearance = appearance
            ?? skin.flatMap { NSAppearance(named: $0.isDark ? .darkAqua : .aqua) }
            ?? resolvedMode.nsAppearanceName.flatMap { NSAppearance(named: $0) }
        isVisualCheckMode = true
        visualCheckAppearance = effectiveAppearance
        visualCheckAppearanceMode = resolvedMode
        visualCheckSkin = skin
        visualCheckForcedRole = .workspaceDock
        visualCheckInitialRailMode = initialRailMode
        visualCheckPublicAIOnly = publicAIOnly
        if initialRailMode == .screenshots {
            self.screenshotStore.refreshNow()
        }
        cachedWebViewSnapshots.removeAll()
        idleHibernationTask?.cancel()
        idleHibernationTask = nil
        self.pinnedStore = pinnedStore
        currentDockSide = side

        preferences.setSideEnabled(side, enabled: true)
        preferences.setSideRole(side, role: .workspaceDock)
        preferences.setSidePinned(side, pinned: true)

        let resolvedActiveItem: EdgePinnedItem? = {
            guard initialRailMode == .list,
                  let activeItemID,
                  let found = pinnedStore.item(for: activeItemID),
                  found.kind.isEmbeddedWorkbench else {
                return nil
            }
            return found
        }()

        activeWorkbenchItemID = resolvedActiveItem?.id
        let bodyWidth: CGFloat
        if let resolvedActiveItem {
            bodyWidth = EdgePinnedItem.clampPreferredWidth(expandedWidth ?? resolvedActiveItem.preferredWidth)
        } else {
            bodyWidth = preferences.config(for: side).railWidth
        }
        currentBodyWidth = bodyWidth

        bindDependencies(
            preferences: preferences,
            extensionManager: extensionManager,
            onOpenSearch: {},
            onOpenWorkbench: { _ in },
            onOpenHub: onOpenHub
        )

        let canvasSize = EdgeDrawerSnapshotRenderer.visualCheckCanvasSize(side: side, bodyWidth: bodyWidth)
        let frame = CGRect(x: 80, y: 80, width: canvasSize.width, height: canvasSize.height)

        let panel = ensurePanel(initialFrame: frame)
        panel.appearance = effectiveAppearance
        trackingContainer?.appearance = effectiveAppearance
        panel.hasShadow = false
        panel.setFrame(frame, display: true)

        let forcedScheme = Self.colorScheme(for: effectiveAppearance)
        updateRootView(forcedColorScheme: forcedScheme, paddedSnapshotBackdrop: true)

        panel.alphaValue = 1
        panel.orderFrontRegardless()
        isVisible = true
        panel.contentView?.layoutSubtreeIfNeeded()
        if let contentView = panel.contentView {
            EdgeDrawerSnapshotRenderer.hideLegacyScrollbars(in: contentView)
        }
        panel.displayIfNeeded()

        if resolvedActiveItem != nil {
            let minWaitNs = UInt64(max(waitMilliseconds, 300)) * 1_000_000
            let hardCapNs = UInt64(max(waitMilliseconds, 500) + 8500) * 1_000_000
            let startNs = DispatchTime.now().uptimeNanoseconds

            while true {
                let elapsed = DispatchTime.now().uptimeNanoseconds - startNs
                if elapsed >= hardCapNs { break }
                if activeWebState.hasCompletedInitialLoad && elapsed >= minWaitNs { break }
                try? await Task.sleep(for: .milliseconds(60))
            }

            if activeWebState.hasCompletedInitialLoad {
                try? await Task.sleep(for: .milliseconds(350))
            }

            panel.contentView?.layoutSubtreeIfNeeded()
            panel.displayIfNeeded()
            cachedWebViewSnapshots = await EdgeDrawerSnapshotRenderer.captureVisibleWebViewSnapshots(
                in: panel.contentView
            )
        } else if waitMilliseconds > 0 {
            let maxRailSettle = (initialRailMode == .add || initialRailMode == .aiCollector) ? 3500 : 1200
            let railSettle = min(waitMilliseconds, maxRailSettle)
            try? await Task.sleep(for: .milliseconds(railSettle))
            panel.contentView?.layoutSubtreeIfNeeded()
            panel.displayIfNeeded()
        }
    }

    func writeVisualCheckSnapshotPNGAsync(to url: URL) async throws {
        if activeWorkbenchItemID != nil {
            cachedWebViewSnapshots = await EdgeDrawerSnapshotRenderer.captureVisibleWebViewSnapshots(
                in: panel?.contentView
            )
        }
        try writeVisualCheckSnapshotPNG(to: url)
    }

    func writeVisualCheckSnapshotPNG(to url: URL) throws {
        try EdgeDrawerSnapshotRenderer.writeSnapshotPNG(
            panel: panel,
            appearance: visualCheckAppearance,
            webViewSnapshots: cachedWebViewSnapshots,
            hasWebLoadError: activeWebState.loadError != nil,
            to: url
        )
    }
}

struct EdgeDrawerVisualCheckBackdrop: View {
    let isDark: Bool
    let side: EdgeDockSide

    var body: some View {
        ZStack {
            // Vivid Cobalt-to-Violet Aurora stage echoing Swivora's bezel adhesion contrast.
            LinearGradient(
                colors: isDark
                    ? [
                        Color(red: 0.145, green: 0.278, blue: 0.788), // #2547C9 Luminous Cobalt
                        Color(red: 0.365, green: 0.239, blue: 0.804), // #5D3DCD Vivid Indigo Violet
                        Color(red: 0.678, green: 0.275, blue: 0.561), // #AD468F Aurora Orchid
                    ]
                    : [
                        Color(red: 0.855, green: 0.898, blue: 0.996), // #DAE5FE Airy Periwinkle
                        Color(red: 0.925, green: 0.894, blue: 0.984), // #ECE4FB Soft Iris
                        Color(red: 0.988, green: 0.906, blue: 0.882), // #FCE7E1 Warm Porcelain Peach
                    ],
                startPoint: side == .left ? .topLeading : .topTrailing,
                endPoint: side == .left ? .bottomTrailing : .bottomLeading
            )

            RadialGradient(
                colors: isDark
                    ? [Color(red: 0.42, green: 0.54, blue: 1.0).opacity(0.42), .clear]
                    : [Color.white.opacity(0.68), .clear],
                center: side == .right ? .topLeading : .topTrailing,
                startRadius: 16,
                endRadius: 420
            )

            RadialGradient(
                colors: isDark
                    ? [Color(red: 0.92, green: 0.44, blue: 0.56).opacity(0.30), .clear]
                    : [Color(red: 0.76, green: 0.68, blue: 1.0).opacity(0.28), .clear],
                center: side == .top ? .bottom : .bottomLeading,
                startRadius: 12,
                endRadius: 380
            )
        }
    }
}
