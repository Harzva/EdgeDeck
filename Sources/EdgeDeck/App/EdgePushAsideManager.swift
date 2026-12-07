import AppKit
import ApplicationServices
import Combine
import CoreGraphics
import EdgeDeckCore
import Foundation

/// Event-driven push-aside window layout manager for side-docked EdgeDeck drawers.
///
/// Architectural guarantees:
/// - Zero cold-start TCC prompts: Accessibility trust is checked silently (`prompt: false`), and
///   the system prompt is triggered ONLY when the user explicitly clicks an authorization button.
/// - Zero background polling timers: listens exclusively to `NSWorkspace.didActivateApplicationNotification`.
/// - Re-entry guarded, skips EdgeDeck's own PID, skips fullscreen/minimized/non-standard windows,
///   and never disturbs windows on displays other than the docked panel's `NSScreen`.
@MainActor
public final class EdgePushAsideManager: ObservableObject {
    public static let shared = EdgePushAsideManager()

    /// Minimum horizontal width (in points) that must remain available for the pushed window.
    public nonisolated static let minimumRemainingWidth: CGFloat = 320

    @Published public private(set) var accessibilityTrusted: Bool = false

    private let workspace: NSWorkspace
    private var cancellables: Set<AnyCancellable> = []
    private var started = false
    private var isAdjusting = false

    private var sideProvider: (@MainActor () -> EdgeDockSide)?
    private var reservedWidthProvider: (@MainActor () -> CGFloat)?
    private var isEnabledProvider: (@MainActor () -> Bool)?
    private var screenProvider: (@MainActor () -> NSScreen?)?

    public init(workspace: NSWorkspace = .shared) {
        self.workspace = workspace
        self.accessibilityTrusted = Self.isAccessibilityTrusted()
    }

    // MARK: - Zero-Cold-Start TCC Checks

    /// Swift 6 concurrency-safe key equivalent to `kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String`.
    private nonisolated static let trustedCheckOptionPromptKey = "AXTrustedCheckOptionPrompt"

    /// Silently checks Accessibility trust without ever displaying a macOS TCC permission dialog.
    public nonisolated static func isAccessibilityTrusted() -> Bool {
        let options = [trustedCheckOptionPromptKey: false] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    /// Refreshes and returns the current Accessibility trust status silently (no TCC prompt).
    @discardableResult
    public func isAccessibilityTrusted() -> Bool {
        let trusted = Self.isAccessibilityTrusted()
        if accessibilityTrusted != trusted {
            accessibilityTrusted = trusted
        }
        return trusted
    }

    /// Triggers the macOS Accessibility permission prompt. Call ONLY in response to an explicit user click.
    @discardableResult
    public func requestAccessibilityPrompt() -> Bool {
        let options = [Self.trustedCheckOptionPromptKey: true] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(options)
        if accessibilityTrusted != trusted {
            accessibilityTrusted = trusted
        }
        return trusted
    }

    // MARK: - Pure Testable Geometry Helpers

    /// Converts a Cocoa screen rectangle (origin at bottom-left of primary screen, Y up)
    /// into Accessibility API (`AXUIElement`) coordinates (origin at top-left of primary screen, Y down).
    public nonisolated static func cocoaToAXRect(_ cocoaRect: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
        CGRect(
            x: cocoaRect.origin.x,
            y: primaryScreenHeight - cocoaRect.maxY,
            width: cocoaRect.size.width,
            height: cocoaRect.size.height
        )
    }

    /// Computes a non-overlapping target AX frame for a window on a screen with a left or right docked EdgeDeck panel.
    ///
    /// Returns `nil` when:
    /// - `dockSide` is not `.left` or `.right`
    /// - Geometry inputs are invalid or remaining screen width is `< 320pt`
    /// - The window does not overlap the docked edge region or is already clear
    public nonisolated static func computeTargetFrame(
        windowFrameAX: CGRect,
        visibleScreenAX: CGRect,
        dockSide: EdgeDockSide,
        reservedWidth: CGFloat
    ) -> CGRect? {
        guard dockSide == .left || dockSide == .right else { return nil }
        guard reservedWidth.isFinite, reservedWidth > 0,
              windowFrameAX.origin.x.isFinite, windowFrameAX.origin.y.isFinite,
              windowFrameAX.width.isFinite, windowFrameAX.height.isFinite,
              windowFrameAX.width > 0, windowFrameAX.height > 0,
              visibleScreenAX.origin.x.isFinite, visibleScreenAX.origin.y.isFinite,
              visibleScreenAX.width.isFinite, visibleScreenAX.height.isFinite,
              visibleScreenAX.width > 0, visibleScreenAX.height > 0 else {
            return nil
        }

        let remainingWidth = visibleScreenAX.width - reservedWidth
        guard remainingWidth >= minimumRemainingWidth else { return nil }

        // Ensure the window horizontally intersects this visible screen at all.
        guard windowFrameAX.maxX > visibleScreenAX.minX,
              windowFrameAX.minX < visibleScreenAX.maxX else {
            return nil
        }

        let tolerance: CGFloat = 0.5
        let targetWidth = min(windowFrameAX.width, remainingWidth)
        let targetX: CGFloat

        switch dockSide {
        case .left:
            let safeMinX = visibleScreenAX.minX + reservedWidth
            // Already outside overlap on the right of the dock.
            guard windowFrameAX.minX < safeMinX - tolerance else { return nil }
            targetX = safeMinX

        case .right:
            let safeMaxX = visibleScreenAX.maxX - reservedWidth
            // Already outside overlap on the left of the dock.
            guard windowFrameAX.maxX > safeMaxX + tolerance else { return nil }
            targetX = max(visibleScreenAX.minX, safeMaxX - targetWidth)

        case .top:
            return nil
        }

        let target = CGRect(
            x: targetX.rounded(),
            y: windowFrameAX.origin.y,
            width: targetWidth.rounded(),
            height: windowFrameAX.size.height
        )

        let dx = abs(target.origin.x - windowFrameAX.origin.x)
        let dw = abs(target.size.width - windowFrameAX.size.width)
        guard dx > tolerance || dw > tolerance else { return nil }
        return target
    }

    // MARK: - Event-Driven Lifecycle (Zero Timers)

    /// Starts observing `NSWorkspace.didActivateApplicationNotification` to push newly focused
    /// standard windows clear of a pinned left/right EdgeDeck drawer.
    public func start(
        sideProvider: @escaping @MainActor () -> EdgeDockSide,
        reservedWidthProvider: @escaping @MainActor () -> CGFloat,
        isEnabledProvider: @escaping @MainActor () -> Bool,
        screenProvider: (@MainActor () -> NSScreen?)? = nil
    ) {
        self.sideProvider = sideProvider
        self.reservedWidthProvider = reservedWidthProvider
        self.isEnabledProvider = isEnabledProvider
        self.screenProvider = screenProvider

        guard !started else { return }
        started = true

        workspace.notificationCenter
            .publisher(for: NSWorkspace.didActivateApplicationNotification)
            .sink { [weak self] notification in
                let activatedApp = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if let activatedApp {
                        self.adjustWindow(for: activatedApp)
                    } else {
                        self.adjustFrontmostWindowNow()
                    }
                }
            }
            .store(in: &cancellables)
    }

    public func stop() {
        cancellables.removeAll()
        started = false
    }

    /// Immediately adjusts the currently frontmost application's standard window when Push-Aside is enabled.
    public func adjustFrontmostWindowNow() {
        guard let frontmost = workspace.frontmostApplication else { return }
        adjustWindow(for: frontmost)
    }

    // MARK: - Private AX Window Adjustment

    private func adjustWindow(for app: NSRunningApplication) {
        guard !isAdjusting else { return }
        guard let isEnabledProvider, isEnabledProvider() else { return }
        guard let sideProvider, let reservedWidthProvider else { return }

        guard isAccessibilityTrusted() else { return }

        let targetPID = app.processIdentifier
        let ownPID = ProcessInfo.processInfo.processIdentifier
        guard targetPID > 0, targetPID != ownPID else { return }

        let dockSide = sideProvider()
        guard dockSide == .left || dockSide == .right else { return }

        let reservedWidth = reservedWidthProvider()
        guard reservedWidth.isFinite, reservedWidth > 0 else { return }

        let allScreens = NSScreen.screens
        guard let primaryScreen = allScreens.first(where: { $0.frame.origin == .zero }) ?? allScreens.first else {
            return
        }
        let dockedScreen = screenProvider?() ?? NSScreen.main ?? primaryScreen
        let primaryHeight = primaryScreen.frame.height
        let dockedScreenFrameAX = Self.cocoaToAXRect(dockedScreen.frame, primaryScreenHeight: primaryHeight)
        let visibleScreenAX = Self.cocoaToAXRect(dockedScreen.visibleFrame, primaryScreenHeight: primaryHeight)

        isAdjusting = true
        defer { isAdjusting = false }

        let appElement = AXUIElementCreateApplication(targetPID)
        guard let windowElement = Self.focusedStandardWindow(of: appElement) else { return }

        // Skip fullscreen or minimized windows.
        if Self.boolAttribute("AXFullScreen", of: windowElement) == true { return }
        if Self.boolAttribute(kAXMinimizedAttribute, of: windowElement) == true { return }

        // Require AXStandardWindow subrole.
        guard let subrole = Self.stringAttribute(kAXSubroleAttribute, of: windowElement),
              subrole == (kAXStandardWindowSubrole as String) else {
            return
        }

        guard let windowFrameAX = Self.windowFrameAX(of: windowElement) else { return }

        // Ensure the window actually resides on the docked panel's NSScreen.
        guard Self.isWindow(
            windowFrameAX,
            primaryOnScreen: dockedScreenFrameAX,
            allScreens: allScreens,
            primaryScreenHeight: primaryHeight
        ) else {
            return
        }

        guard let targetFrame = Self.computeTargetFrame(
            windowFrameAX: windowFrameAX,
            visibleScreenAX: visibleScreenAX,
            dockSide: dockSide,
            reservedWidth: reservedWidth
        ) else {
            return
        }

        Self.applyFrameAX(targetFrame, currentFrame: windowFrameAX, to: windowElement)
    }

    private nonisolated static func focusedStandardWindow(of appElement: AXUIElement) -> AXUIElement? {
        if let focused = elementAttribute(kAXFocusedWindowAttribute, of: appElement) {
            return focused
        }
        return elementAttribute(kAXMainWindowAttribute, of: appElement)
    }

    private nonisolated static func elementAttribute(_ attribute: String, of element: AXUIElement) -> AXUIElement? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard status == .success, let cfValue = value, CFGetTypeID(cfValue) == AXUIElementGetTypeID() else {
            return nil
        }
        return (cfValue as! AXUIElement)
    }

    private nonisolated static func stringAttribute(_ attribute: String, of element: AXUIElement) -> String? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard status == .success else { return nil }
        return value as? String
    }

    private nonisolated static func boolAttribute(_ attribute: String, of element: AXUIElement) -> Bool? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard status == .success else { return nil }
        if let boolVal = value as? Bool {
            return boolVal
        }
        if let numVal = value as? NSNumber {
            return numVal.boolValue
        }
        return nil
    }

    private nonisolated static func windowFrameAX(of windowElement: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(windowElement, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(windowElement, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posValue = posRef, CFGetTypeID(posValue) == AXValueGetTypeID(),
              let sizeValue = sizeRef, CFGetTypeID(sizeValue) == AXValueGetTypeID() else {
            return nil
        }

        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(posValue as! AXValue, .cgPoint, &origin),
              AXValueGetValue(sizeValue as! AXValue, .cgSize, &size) else {
            return nil
        }
        return CGRect(origin: origin, size: size)
    }

    private nonisolated static func isWindow(
        _ windowFrameAX: CGRect,
        primaryOnScreen dockedScreenFrameAX: CGRect,
        allScreens: [NSScreen],
        primaryScreenHeight: CGFloat
    ) -> Bool {
        let dockedIntersection = windowFrameAX.intersection(dockedScreenFrameAX)
        let dockedArea = dockedIntersection.isNull ? 0 : (dockedIntersection.width * dockedIntersection.height)
        guard dockedArea > 0 else { return false }

        for screen in allScreens {
            let candidateAX = cocoaToAXRect(screen.frame, primaryScreenHeight: primaryScreenHeight)
            if candidateAX == dockedScreenFrameAX { continue }
            let otherIntersection = windowFrameAX.intersection(candidateAX)
            let otherArea = otherIntersection.isNull ? 0 : (otherIntersection.width * otherIntersection.height)
            if otherArea > dockedArea {
                return false
            }
        }
        return true
    }

    private nonisolated static func applyFrameAX(
        _ targetFrame: CGRect,
        currentFrame: CGRect,
        to windowElement: AXUIElement
    ) {
        let sizeChanged = abs(targetFrame.size.width - currentFrame.size.width) > 0.5
            || abs(targetFrame.size.height - currentFrame.size.height) > 0.5
        let originChanged = abs(targetFrame.origin.x - currentFrame.origin.x) > 0.5
            || abs(targetFrame.origin.y - currentFrame.origin.y) > 0.5

        // Shrink size before shifting origin so macOS does not clamp the moved window against screen edges.
        if sizeChanged {
            var newSize = targetFrame.size
            if let sizeAX = AXValueCreate(.cgSize, &newSize) {
                _ = AXUIElementSetAttributeValue(windowElement, kAXSizeAttribute as CFString, sizeAX)
            }
        }

        if originChanged {
            var newOrigin = targetFrame.origin
            if let posAX = AXValueCreate(.cgPoint, &newOrigin) {
                _ = AXUIElementSetAttributeValue(windowElement, kAXPositionAttribute as CFString, posAX)
            }
        }
    }
}
