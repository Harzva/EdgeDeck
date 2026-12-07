import AppKit
import CoreGraphics
import EdgeDeckCore
import Foundation

// MARK: - First-Mouse Interactive Subviews (Non-Activating Panel Safe)

private final class EdgePermissionFirstMouseButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }
}

/// Draggable `EdgeDeck.app` file chip conforming to `NSDraggingSource`.
/// Provides `Bundle.main.bundleURL` (resolved `.app` bundle) as `.fileURL` so the user can drag it
/// directly into macOS System Settings privacy lists without requiring Accessibility permission.
private final class EdgePermissionDragChipView: NSView, NSDraggingSource {
    var appURL: URL?
    var onDragEnded: (@MainActor (NSDragOperation) -> Void)?
    var onHoverChanged: (@MainActor (Bool) -> Void)?

    private var trackingArea: NSTrackingArea?
    private var mouseDownPoint: NSPoint?
    private var didStartDrag = false

    override var mouseDownCanMoveWindow: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        return bounds.contains(local) ? self : nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: didStartDrag ? .closedHand : .openHand)
    }

    override func mouseEntered(with event: NSEvent) {
        onHoverChanged?(true)
        NSCursor.openHand.set()
    }

    override func mouseExited(with event: NSEvent) {
        if !didStartDrag {
            onHoverChanged?(false)
            NSCursor.arrow.set()
        }
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownPoint = convert(event.locationInWindow, from: nil)
        didStartDrag = false
        NSCursor.closedHand.set()
    }

    override func mouseUp(with event: NSEvent) {
        mouseDownPoint = nil
        didStartDrag = false
        NSCursor.openHand.set()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let appURL, window != nil else { return }
        let local = convert(event.locationInWindow, from: nil)
        if let start = mouseDownPoint, hypot(local.x - start.x, local.y - start.y) < 2.0 {
            return
        }
        guard !didStartDrag else { return }
        didStartDrag = true

        let draggingItem = NSDraggingItem(pasteboardWriter: appURL as NSURL)
        let icon = NSWorkspace.shared.icon(forFile: appURL.path)
        icon.size = NSSize(width: 44, height: 44)
        draggingItem.setDraggingFrame(
            NSRect(x: local.x - 22, y: local.y - 22, width: 44, height: 44),
            contents: icon
        )
        beginDraggingSession(with: [draggingItem], event: event, source: self)
    }

    func draggingSession(
        _ session: NSDraggingSession,
        sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        [.copy]
    }

    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool {
        true
    }

    func draggingSession(
        _ session: NSDraggingSession,
        endedAt screenPoint: NSPoint,
        operation: NSDragOperation
    ) {
        didStartDrag = false
        mouseDownPoint = nil
        onHoverChanged?(false)
        NSCursor.arrow.set()
        onDragEnded?(operation)
    }
}

// MARK: - Floating Frosted Drag-to-Authorize Panel Controller

/// Non-activating floating frosted panel shown beside System Settings while the user grants
/// Accessibility or Screen Recording permission.
///
/// Architectural guarantees:
/// - Zero cold-start TCC: never shown automatically on launch; only created on explicit user click.
/// - 0.0% idle CPU: the 1.0s status-check `Task` runs ONLY while the panel is visible, and is
///   cancelled & nilled immediately on close or auto-dismiss.
@MainActor
public final class EdgePermissionDragGuideController: NSObject, NSWindowDelegate {
    public static let shared = EdgePermissionDragGuideController()

    private let cardWidth: CGFloat = 396
    private let cardHeight: CGFloat = 244

    private var panel: NSPanel?
    private var activeKind: EdgePermissionKind = .accessibility
    private var activeAppURL: URL = Bundle.main.bundleURL
    private var onGranted: (@MainActor () -> Void)?
    private var onOpenSettingsFallback: (@MainActor () -> Void)?

    private var pollTask: Task<Void, Never>?
    private var autoDismissTask: Task<Void, Never>?
    private var userMovedManually = false
    private var isProgrammaticMove = false
    private var isChipHovered = false
    private var hasShownGrantedToast = false
    // During repair the existing grant can stay visible to this process until a relaunch.
    private var waitingForRevocation = false
    private let permissionCheck: @MainActor (EdgePermissionKind) -> Bool

    private var headerIconView: NSImageView?
    private var titleLabel: NSTextField?
    private var instructionLabel: NSTextField?
    private var chipView: EdgePermissionDragChipView?
    private var chipIconView: NSImageView?
    private var chipTitleLabel: NSTextField?
    private var chipPathLabel: NSTextField?
    private var statusIconView: NSImageView?
    private var statusLabel: NSTextField?
    private var toastBanner: NSView?
    private var toastLabel: NSTextField?

    public var isVisible: Bool {
        panel?.isVisible == true
    }

    public override convenience init() {
        self.init(permissionCheck: Self.checkCurrentPermissionSilently)
    }

    init(permissionCheck: @escaping @MainActor (EdgePermissionKind) -> Bool) {
        self.permissionCheck = permissionCheck
        super.init()
    }

    /// Presents the floating frosted drag-to-authorize guide beside macOS System Settings.
    /// Only valid for permissions with `requiresDragFallback == true` (`.accessibility` / `.screenRecording`).
    public func show(
        for kind: EdgePermissionKind,
        appURL: URL? = nil,
        isReauthorizing: Bool = false,
        onGranted: (@MainActor () -> Void)? = nil,
        onOpenSettingsFallback: (@MainActor () -> Void)? = nil
    ) {
        guard kind.requiresDragFallback else { return }

        stopAllTimers()
        activeKind = kind
        activeAppURL = appURL ?? EdgePermissionManager.resolvedAppBundleURL()
        self.onGranted = onGranted
        self.onOpenSettingsFallback = onOpenSettingsFallback
        userMovedManually = false
        hasShownGrantedToast = false
        waitingForRevocation = isReauthorizing

        let guidePanel = ensurePanel()
        configureContent(for: kind, appURL: activeAppURL)
        hideGrantedToast()
        anchorNearSystemSettings(panel: guidePanel)
        guidePanel.orderFrontRegardless()

        if !didDetectGrant() {
            startScopedPollingLoop(for: kind)
        }
    }

    /// Immediately closes the floating card and destroys all active polling/dismiss tasks (0.0% idle CPU).
    public func dismiss() {
        stopAllTimers()
        onGranted = nil
        onOpenSettingsFallback = nil
        panel?.orderOut(nil)
    }

    // MARK: - NSWindowDelegate

    public func windowDidMove(_ notification: Notification) {
        if !isProgrammaticMove {
            userMovedManually = true
        }
    }

    public func windowWillClose(_ notification: Notification) {
        stopAllTimers()
        onGranted = nil
        onOpenSettingsFallback = nil
    }

    // MARK: - Scoped Polling (Active ONLY While Visible)

    private func startScopedPollingLoop(for kind: EdgePermissionKind) {
        pollTask?.cancel()
        pollTask = Task { @MainActor [weak self] in
            var ticksWithoutSettings = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self, self.isVisible, self.activeKind == kind else {
                    break
                }

                if self.didDetectGrant() { break }

                if !self.userMovedManually, ticksWithoutSettings < 6, let panel = self.panel {
                    if Self.systemSettingsWindowRect() != nil {
                        self.anchorNearSystemSettings(panel: panel)
                        ticksWithoutSettings = 6
                    } else {
                        ticksWithoutSettings += 1
                    }
                }
            }
        }
    }

    private func stopAllTimers() {
        pollTask?.cancel()
        pollTask = nil
        autoDismissTask?.cancel()
        autoDismissTask = nil
    }

    /// Strictly silent TCC check — NEVER prompts.
    private static func checkCurrentPermissionSilently(for kind: EdgePermissionKind) -> Bool {
        switch kind {
        case .accessibility:
            return EdgePushAsideManager.isAccessibilityTrusted()
        case .screenRecording:
            return EdgeScreenRecorderEngine.hasScreenRecordingPermission()
        case .screenshotFolder, .zeroTCCCore:
            return true
        }
    }

    private func didDetectGrant() -> Bool {
        guard permissionCheck(activeKind) else {
            waitingForRevocation = false
            return false
        }
        guard !waitingForRevocation else { return false }
        handlePermissionGranted()
        return true
    }

    private func handlePermissionGranted() {
        guard !hasShownGrantedToast else { return }
        hasShownGrantedToast = true

        // Stop polling immediately once permission flips to granted.
        pollTask?.cancel()
        pollTask = nil

        showGrantedToast(for: activeKind)
        let callback = onGranted
        callback?()

        autoDismissTask?.cancel()
        autoDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1350))
            guard !Task.isCancelled, let self else { return }
            self.dismiss()
        }
    }

    // MARK: - Panel Construction

    private func ensurePanel() -> NSPanel {
        if let panel {
            applyThemeColors(to: panel)
            return panel
        }

        let created = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: cardWidth, height: cardHeight),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        created.isFloatingPanel = true
        created.level = .floating
        created.hidesOnDeactivate = false
        created.becomesKeyOnlyIfNeeded = true
        created.isMovableByWindowBackground = true
        created.isOpaque = false
        created.backgroundColor = .clear
        created.hasShadow = true
        created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        created.isReleasedWhenClosed = false
        created.animationBehavior = .utilityWindow
        created.delegate = self

        let card = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: cardWidth, height: cardHeight))
        card.material = .hudWindow
        card.state = .active
        card.blendingMode = .behindWindow
        card.wantsLayer = true
        card.layer?.cornerRadius = 18
        card.layer?.masksToBounds = true
        card.layer?.borderWidth = 0.9
        card.maskImage = Self.roundedMask(size: card.frame.size, radius: 18)
        created.contentView = card

        func place(_ view: NSView, top: CGFloat, height: CGFloat, left: CGFloat, right: CGFloat) {
            view.frame = NSRect(
                x: left,
                y: cardHeight - top - height,
                width: cardWidth - left - right,
                height: height
            )
            card.addSubview(view)
        }

        let headerIcon = NSImageView()
        headerIcon.imageScaling = .scaleProportionallyUpOrDown
        place(headerIcon, top: 15, height: 22, left: 16, right: cardWidth - 38)
        headerIconView = headerIcon

        let title = NSTextField(labelWithString: "")
        title.font = NSFont.systemFont(ofSize: 13.5, weight: .semibold)
        title.lineBreakMode = .byTruncatingTail
        place(title, top: 15, height: 22, left: 45, right: 48)
        titleLabel = title

        let closeBtn = EdgePermissionFirstMouseButton(
            image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "关闭") ?? NSImage(),
            target: self,
            action: #selector(handleCloseClicked)
        )
        closeBtn.isBordered = false
        closeBtn.toolTip = "关闭悬浮授权卡"
        closeBtn.contentTintColor = .secondaryLabelColor
        place(closeBtn, top: 13, height: 24, left: cardWidth - 40, right: 16)

        let instruction = NSTextField(wrappingLabelWithString: "")
        instruction.font = NSFont.systemFont(ofSize: 11.5)
        instruction.textColor = .secondaryLabelColor
        instruction.maximumNumberOfLines = 2
        place(instruction, top: 44, height: 34, left: 16, right: 16)
        instructionLabel = instruction

        let chip = EdgePermissionDragChipView()
        chip.wantsLayer = true
        chip.layer?.cornerRadius = 11
        chip.layer?.borderWidth = 1.0
        chip.onDragEnded = { [weak self] operation in
            guard let self else { return }
            guard !self.didDetectGrant() else { return }
            self.setStatus(
                operation.isEmpty ? "可以再次按住 EdgeDeck.app 拖入权限列表" : "请打开 EdgeDeck 开关。若系统提示，请退出并重新打开应用。",
                color: .secondaryLabelColor,
                symbolName: "arrow.triangle.2.circlepath"
            )
        }
        chip.onHoverChanged = { [weak self] hovered in
            guard let self, let panel = self.panel else { return }
            self.isChipHovered = hovered
            self.applyThemeColors(to: panel)
        }
        place(chip, top: 86, height: 50, left: 16, right: 16)
        chipView = chip

        let chipIcon = NSImageView(frame: NSRect(x: 12, y: 11, width: 28, height: 28))
        chipIcon.imageScaling = .scaleProportionallyUpOrDown
        chip.addSubview(chipIcon)
        chipIconView = chipIcon

        let chipTitle = NSTextField(labelWithString: "EdgeDeck.app")
        chipTitle.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        chipTitle.frame = NSRect(x: 48, y: 24, width: 204, height: 18)
        chipTitle.lineBreakMode = .byTruncatingTail
        chip.addSubview(chipTitle)
        chipTitleLabel = chipTitle

        let chipPath = NSTextField(labelWithString: "")
        chipPath.font = NSFont.systemFont(ofSize: 10)
        chipPath.textColor = .tertiaryLabelColor
        chipPath.lineBreakMode = .byTruncatingMiddle
        chipPath.frame = NSRect(x: 48, y: 8, width: 214, height: 14)
        chip.addSubview(chipPath)
        chipPathLabel = chipPath

        let gripIcon = NSImageView(frame: NSRect(x: chip.bounds.width - 86, y: 18, width: 13, height: 13))
        gripIcon.image = NSImage(systemSymbolName: "line.3.horizontal", accessibilityDescription: nil)
        gripIcon.contentTintColor = .secondaryLabelColor
        chip.addSubview(gripIcon)

        let gripText = NSTextField(labelWithString: "按住拖入")
        gripText.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        gripText.textColor = .secondaryLabelColor
        gripText.alignment = .right
        gripText.frame = NSRect(x: chip.bounds.width - 70, y: 16, width: 58, height: 16)
        chip.addSubview(gripText)

        let statusIcon = NSImageView()
        statusIcon.imageScaling = .scaleProportionallyUpOrDown
        place(statusIcon, top: 146, height: 15, left: 16, right: cardWidth - 31)
        statusIconView = statusIcon

        let statusField = NSTextField(wrappingLabelWithString: "")
        statusField.font = NSFont.systemFont(ofSize: 11)
        statusField.textColor = .secondaryLabelColor
        statusField.maximumNumberOfLines = 2
        place(statusField, top: 145, height: 30, left: 36, right: 16)
        statusLabel = statusField

        let halfGap: CGFloat = 8
        let btnWidth = (cardWidth - 32 - halfGap) / 2

        let revealBtn = EdgePermissionFirstMouseButton(
            title: "在访达显示 App",
            target: self,
            action: #selector(handleRevealInFinderClicked)
        )
        revealBtn.bezelStyle = .rounded
        revealBtn.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        revealBtn.frame = NSRect(x: 16, y: 16, width: btnWidth, height: 32)
        card.addSubview(revealBtn)

        let openSettingsBtn = EdgePermissionFirstMouseButton(
            title: "打开系统设置",
            target: self,
            action: #selector(handleOpenSettingsClicked)
        )
        openSettingsBtn.bezelStyle = .rounded
        openSettingsBtn.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        openSettingsBtn.frame = NSRect(x: 16 + btnWidth + halfGap, y: 16, width: btnWidth, height: 32)
        card.addSubview(openSettingsBtn)

        // Green checkmark completion toast overlay (hidden until permission flips to granted)
        let banner = NSView(frame: NSRect(x: 14, y: 14, width: cardWidth - 28, height: cardHeight - 28))
        banner.wantsLayer = true
        banner.layer?.cornerRadius = 14
        banner.layer?.borderWidth = 1.0
        banner.isHidden = true
        card.addSubview(banner)
        toastBanner = banner

        let checkIcon = NSImageView(frame: NSRect(x: (banner.bounds.width - 42) / 2, y: 112, width: 42, height: 42))
        checkIcon.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: "已授权")
        checkIcon.imageScaling = .scaleProportionallyUpOrDown
        checkIcon.contentTintColor = NSColor(srgbRed: 0.204, green: 0.827, blue: 0.600, alpha: 1.0)
        banner.addSubview(checkIcon)

        let toastField = NSTextField(wrappingLabelWithString: "")
        toastField.font = NSFont.systemFont(ofSize: 13.5, weight: .semibold)
        toastField.alignment = .center
        toastField.textColor = .labelColor
        toastField.frame = NSRect(x: 16, y: 66, width: banner.bounds.width - 32, height: 36)
        banner.addSubview(toastField)
        toastLabel = toastField

        let subToast = NSTextField(labelWithString: "已自动停止检测并即将收起")
        subToast.font = NSFont.systemFont(ofSize: 11)
        subToast.alignment = .center
        subToast.textColor = .secondaryLabelColor
        subToast.frame = NSRect(x: 16, y: 42, width: banner.bounds.width - 32, height: 18)
        banner.addSubview(subToast)

        self.panel = created
        applyThemeColors(to: created)
        return created
    }

    private func configureContent(for kind: EdgePermissionKind, appURL: URL) {
        let appIcon = NSWorkspace.shared.icon(forFile: appURL.path)
        headerIconView?.image = appIcon
        chipIconView?.image = appIcon
        chipView?.appURL = appURL

        let displayAppName = appURL.lastPathComponent.isEmpty ? "EdgeDeck.app" : appURL.lastPathComponent
        chipTitleLabel?.stringValue = displayAppName
        chipPathLabel?.stringValue = appURL.path

        titleLabel?.stringValue = "拖拽授权 · \(kind.defaultTitle)"
        instructionLabel?.stringValue = kind.dragGuideInstruction
            ?? "打开系统设置中的 EdgeDeck 开关，或将下方芯片直接拖入列表。"

        setStatus(
            kind == .screenRecording ? "开启后如系统提示，请退出并重新打开 EdgeDeck。" : "正在检测授权状态…",
            color: .secondaryLabelColor,
            symbolName: "clock.badge.checkmark"
        )
    }

    private func setStatus(_ text: String, color: NSColor, symbolName: String?) {
        statusLabel?.stringValue = text
        statusLabel?.textColor = color
        if let symbolName,
           let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil) {
            statusIconView?.image = image
            statusIconView?.contentTintColor = color
            statusIconView?.isHidden = false
        } else {
            statusIconView?.isHidden = true
        }
    }

    private func showGrantedToast(for kind: EdgePermissionKind) {
        toastLabel?.stringValue = "「\(kind.defaultTitle)」已授权成功"
        toastBanner?.isHidden = false
    }

    private func hideGrantedToast() {
        toastBanner?.isHidden = true
    }

    private func applyThemeColors(to panel: NSPanel) {
        guard let card = panel.contentView else { return }
        let isDark = card.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua

        card.layer?.borderColor = (
            isDark
                ? NSColor.white.withAlphaComponent(0.14)
                : NSColor.black.withAlphaComponent(0.12)
        ).cgColor

        let chipBg: NSColor
        if isChipHovered {
            chipBg = isDark
                ? NSColor(srgbRed: 0.431, green: 0.608, blue: 1.0, alpha: 0.18)
                : NSColor(srgbRed: 0.231, green: 0.357, blue: 1.0, alpha: 0.11)
        } else {
            chipBg = isDark
                ? NSColor.white.withAlphaComponent(0.08)
                : NSColor.black.withAlphaComponent(0.045)
        }

        let chipBorder: NSColor = isChipHovered
            ? NSColor(srgbRed: 0.431, green: 0.608, blue: 1.0, alpha: 0.55)
            : (isDark ? NSColor.white.withAlphaComponent(0.16) : NSColor.black.withAlphaComponent(0.12))

        chipView?.layer?.backgroundColor = chipBg.cgColor
        chipView?.layer?.borderColor = chipBorder.cgColor

        toastBanner?.layer?.backgroundColor = (
            isDark
                ? NSColor(srgbRed: 0.05, green: 0.09, blue: 0.08, alpha: 0.96)
                : NSColor(srgbRed: 0.95, green: 0.99, blue: 0.97, alpha: 0.96)
        ).cgColor
        toastBanner?.layer?.borderColor = NSColor(
            srgbRed: 0.204,
            green: 0.827,
            blue: 0.600,
            alpha: isDark ? 0.55 : 0.42
        ).cgColor
    }

    private static func roundedMask(size: NSSize, radius: CGFloat) -> NSImage {
        NSImage(size: size, flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
    }

    // MARK: - Actions

    @objc private func handleCloseClicked() {
        dismiss()
    }

    @objc private func handleRevealInFinderClicked() {
        NSWorkspace.shared.activateFileViewerSelecting([activeAppURL])
    }

    @objc private func handleOpenSettingsClicked() {
        if let onOpenSettingsFallback {
            onOpenSettingsFallback()
        } else {
            _ = EdgePermissionManager.shared.openSystemSettingsPane(for: activeKind)
        }
    }

    // MARK: - Positioning Beside System Settings

    private func anchorNearSystemSettings(panel: NSPanel) {
        let cardSize = NSSize(width: cardWidth, height: cardHeight)
        var candidates: [NSPoint] = []

        if let settingsRect = Self.systemSettingsWindowRect() {
            candidates.append(NSPoint(x: settingsRect.maxX + 14, y: settingsRect.maxY - cardSize.height))
            candidates.append(NSPoint(x: settingsRect.minX - cardSize.width - 14, y: settingsRect.maxY - cardSize.height))
            candidates.append(NSPoint(x: settingsRect.maxX - cardSize.width, y: settingsRect.minY - cardSize.height - 14))
        }

        let mouse = NSEvent.mouseLocation
        let fallbackScreen = NSScreen.screens.first(where: { $0.frame.contains(mouse) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let fallbackVisible = fallbackScreen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        candidates.append(NSPoint(x: fallbackVisible.maxX - cardSize.width - 24, y: fallbackVisible.minY + 28))

        let targetScreen = NSScreen.screens.first(where: { screen in
            guard let first = candidates.first else { return false }
            return screen.frame.contains(NSPoint(x: first.x + 12, y: first.y + 12))
        }) ?? fallbackScreen
        let visible = targetScreen?.visibleFrame ?? fallbackVisible

        let fits: (NSPoint) -> Bool = { origin in
            origin.x >= visible.minX + 8
                && origin.x + cardSize.width <= visible.maxX - 8
                && origin.y >= visible.minY + 8
                && origin.y + cardSize.height <= visible.maxY - 8
        }

        var origin = candidates.first(where: fits) ?? candidates[0]
        origin.x = min(max(origin.x, visible.minX + 8), max(visible.minX + 8, visible.maxX - cardSize.width - 8))
        origin.y = min(max(origin.y, visible.minY + 8), max(visible.minY + 8, visible.maxY - cardSize.height - 8))

        isProgrammaticMove = true
        panel.setFrame(NSRect(origin: origin, size: cardSize), display: false)
        isProgrammaticMove = false
    }

    /// Locates the frontmost System Settings window bounds without reading window names (zero TCC prompt).
    private static func systemSettingsWindowRect() -> NSRect? {
        guard let list = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return nil
        }

        var best: (area: Double, rect: NSRect)?
        for entry in list {
            guard let ownerPID = entry[kCGWindowOwnerPID as String] as? pid_t,
                  NSRunningApplication(processIdentifier: ownerPID)?.bundleIdentifier == "com.apple.systempreferences",
                  (entry[kCGWindowLayer as String] as? Int) == 0,
                  let bounds = entry[kCGWindowBounds as String] as? [String: Any],
                  let x = (bounds["X"] as? NSNumber)?.doubleValue,
                  let y = (bounds["Y"] as? NSNumber)?.doubleValue,
                  let w = (bounds["Width"] as? NSNumber)?.doubleValue,
                  let h = (bounds["Height"] as? NSNumber)?.doubleValue,
                  w >= 400, h >= 300 else {
                continue
            }
            let area = w * h
            if best == nil || area > best!.area {
                best = (area, NSRect(x: x, y: y, width: w, height: h))
            }
        }

        guard let (_, cgRect) = best,
              let primaryScreen = NSScreen.screens.first(where: { $0.frame.origin == .zero }) ?? NSScreen.screens.first else {
            return nil
        }
        return NSRect(
            x: cgRect.minX,
            y: primaryScreen.frame.height - cgRect.maxY,
            width: cgRect.width,
            height: cgRect.height
        )
    }
}
