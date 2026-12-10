import AppKit
import SwiftUI

// MARK: - Scroll Offset Math Helper

internal enum EdgeScrollMemoryMath {
    /// Clamps a saved vertical scroll offset into the currently laid-out scrollable range.
    static func clampedOffset(
        targetY: Double,
        documentHeight: CGFloat,
        viewportHeight: CGFloat
    ) -> CGFloat {
        guard targetY.isFinite, targetY > 0 else { return 0 }
        let maxY = max(0, documentHeight - viewportHeight)
        return min(CGFloat(targetY), maxY)
    }

    /// Returns true when the scroll view has enough measured content to meaningfully satisfy `targetY`.
    static func hasSufficientContentHeight(
        targetY: Double,
        documentHeight: CGFloat,
        viewportHeight: CGFloat
    ) -> Bool {
        guard targetY > 1 else { return true }
        let maxY = max(0, documentHeight - viewportHeight)
        return maxY >= CGFloat(targetY) - 1
    }
}

// MARK: - Enclosing NSScrollView Memory Bridge

/// Lightweight zero-size `NSViewRepresentable` placed inside a SwiftUI `ScrollView`
/// to persist and restore exact vertical scroll offsets per dock tab without fighting
/// user scrolling or `ScrollViewReader.scrollTo(...)` highlight jumps.
internal struct EdgeScrollMemoryAccessor: NSViewRepresentable {
    let tabKey: String
    let savedOffset: Double
    let restoreNonce: Int
    let suppressRestore: Bool
    let onSaveOffset: @MainActor (String, Double) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            tabKey: tabKey,
            savedOffset: savedOffset,
            restoreNonce: restoreNonce,
            suppressRestore: suppressRestore,
            onSaveOffset: onSaveOffset
        )
    }

    func makeNSView(context: Context) -> EdgeScrollMemoryProbeNSView {
        let view = EdgeScrollMemoryProbeNSView()
        view.coordinator = context.coordinator
        context.coordinator.attach(to: view)
        return view
    }

    func updateNSView(_ nsView: EdgeScrollMemoryProbeNSView, context: Context) {
        nsView.coordinator = context.coordinator
        context.coordinator.update(
            probeView: nsView,
            tabKey: tabKey,
            savedOffset: savedOffset,
            restoreNonce: restoreNonce,
            suppressRestore: suppressRestore,
            onSaveOffset: onSaveOffset
        )
    }

    static func dismantleNSView(_ nsView: EdgeScrollMemoryProbeNSView, coordinator: Coordinator) {
        coordinator.flushCurrentOffsetIfReady()
        coordinator.detach()
        nsView.coordinator = nil
    }

    // MARK: - Coordinator

    @MainActor
    final class Coordinator: NSObject {
        private weak var probeView: NSView?
        private weak var scrollView: NSScrollView?
        private var boundsObserver: NSObjectProtocol?
        private var willStartLiveScrollObserver: NSObjectProtocol?
        private var didEndLiveScrollObserver: NSObjectProtocol?

        private var activeTabKey: String
        private var targetRestoreOffset: Double
        private var lastRestoreNonce: Int
        private var suppressRestore: Bool
        private var onSaveOffset: @MainActor (String, Double) -> Void

        private var restoreGeneration: Int = 0
        private var isRestoring: Bool = false
        private var hasCompletedRestoreForCurrentTab: Bool = false
        private var userDidInteractSinceRestore: Bool = false
        private var pendingSaveWorkItem: DispatchWorkItem?
        private var lastSavedValuesByTab: [String: Double] = [:]

        init(
            tabKey: String,
            savedOffset: Double,
            restoreNonce: Int,
            suppressRestore: Bool,
            onSaveOffset: @MainActor @escaping (String, Double) -> Void
        ) {
            self.activeTabKey = tabKey
            self.targetRestoreOffset = max(0, savedOffset)
            self.lastRestoreNonce = restoreNonce
            self.suppressRestore = suppressRestore
            self.onSaveOffset = onSaveOffset
            super.init()
        }

        func attach(to view: NSView) {
            probeView = view
            resolveEnclosingScrollViewIfNeeded(from: view)
            scheduleRestoreIfPermitted()
        }

        func handleMovedToWindow(_ view: NSView, window: NSWindow?) {
            if window == nil {
                flushCurrentOffsetIfReady()
                cancelPendingRestore()
                return
            }
            probeView = view
            resolveEnclosingScrollViewIfNeeded(from: view)
            scheduleRestoreIfPermitted()
        }

        func update(
            probeView: NSView,
            tabKey: String,
            savedOffset: Double,
            restoreNonce: Int,
            suppressRestore: Bool,
            onSaveOffset: @MainActor @escaping (String, Double) -> Void
        ) {
            self.probeView = probeView
            self.onSaveOffset = onSaveOffset
            resolveEnclosingScrollViewIfNeeded(from: probeView)

            let tabChanged = (tabKey != activeTabKey)
            let nonceChanged = (restoreNonce != lastRestoreNonce)
            let normalizedTarget = max(0, savedOffset)

            if tabChanged {
                flushCurrentOffsetIfReady()
                activeTabKey = tabKey
                targetRestoreOffset = normalizedTarget
                lastSavedValuesByTab[tabKey] = normalizedTarget
                lastRestoreNonce = restoreNonce
                self.suppressRestore = suppressRestore
                hasCompletedRestoreForCurrentTab = false
                userDidInteractSinceRestore = false
                scheduleRestoreIfPermitted()
                return
            }

            self.suppressRestore = suppressRestore
            if suppressRestore {
                cancelPendingRestore()
                hasCompletedRestoreForCurrentTab = true
            }

            if nonceChanged {
                lastRestoreNonce = restoreNonce
                targetRestoreOffset = normalizedTarget
                lastSavedValuesByTab[tabKey] = normalizedTarget
                hasCompletedRestoreForCurrentTab = false
                userDidInteractSinceRestore = false
                scheduleRestoreIfPermitted()
            } else if !hasCompletedRestoreForCurrentTab && !userDidInteractSinceRestore {
                targetRestoreOffset = normalizedTarget
            }
        }

        func detach() {
            cancelPendingRestore()
            pendingSaveWorkItem?.cancel()
            pendingSaveWorkItem = nil
            removeObservers()
            scrollView = nil
            probeView = nil
        }

        func flushCurrentOffsetIfReady() {
            pendingSaveWorkItem?.cancel()
            pendingSaveWorkItem = nil
            guard !isRestoring, hasCompletedRestoreForCurrentTab, let currentY = currentScrollY() else {
                return
            }
            commitOffset(currentY, for: activeTabKey)
        }

        // MARK: - ScrollView Discovery & Observation

        private func resolveEnclosingScrollViewIfNeeded(from view: NSView) {
            if let existing = scrollView, view.isDescendant(of: existing) {
                return
            }
            let found = view.enclosingScrollView ?? findEnclosingVerticalScrollView(from: view)
            guard found !== scrollView else { return }
            removeObservers()
            scrollView = found
            guard let sv = found else { return }
            sv.contentView.postsBoundsChangedNotifications = true

            boundsObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: sv.contentView,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleBoundsDidChange()
                }
            }

            willStartLiveScrollObserver = NotificationCenter.default.addObserver(
                forName: NSScrollView.willStartLiveScrollNotification,
                object: sv,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleUserStartedScrolling()
                }
            }

            didEndLiveScrollObserver = NotificationCenter.default.addObserver(
                forName: NSScrollView.didEndLiveScrollNotification,
                object: sv,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.flushCurrentOffsetIfReady()
                }
            }
        }

        private func findEnclosingVerticalScrollView(from view: NSView) -> NSScrollView? {
            var cursor = view.superview
            while let current = cursor {
                if let sv = current as? NSScrollView {
                    return sv
                }
                cursor = current.superview
            }
            return nil
        }

        private func removeObservers() {
            if let boundsObserver {
                NotificationCenter.default.removeObserver(boundsObserver)
                self.boundsObserver = nil
            }
            if let willStartLiveScrollObserver {
                NotificationCenter.default.removeObserver(willStartLiveScrollObserver)
                self.willStartLiveScrollObserver = nil
            }
            if let didEndLiveScrollObserver {
                NotificationCenter.default.removeObserver(didEndLiveScrollObserver)
                self.didEndLiveScrollObserver = nil
            }
        }

        // MARK: - Restore Scheduling

        private func cancelPendingRestore() {
            restoreGeneration &+= 1
            isRestoring = false
        }

        private func scheduleRestoreIfPermitted() {
            restoreGeneration &+= 1
            let expectedGeneration = restoreGeneration
            let expectedTab = activeTabKey
            let targetY = targetRestoreOffset

            if suppressRestore {
                isRestoring = false
                hasCompletedRestoreForCurrentTab = true
                return
            }

            isRestoring = true
            userDidInteractSinceRestore = false

            // Pass 1: immediate next runloop tick once SwiftUI attaches the view hierarchy.
            DispatchQueue.main.async { [weak self] in
                guard let self,
                      self.restoreGeneration == expectedGeneration,
                      self.activeTabKey == expectedTab,
                      !self.suppressRestore,
                      !self.userDidInteractSinceRestore else {
                    return
                }
                if let probeView = self.probeView {
                    self.resolveEnclosingScrollViewIfNeeded(from: probeView)
                }
                let settled = self.applyScrollOffset(targetY)
                if targetY <= 0.5 && settled {
                    self.isRestoring = false
                    self.hasCompletedRestoreForCurrentTab = true
                    return
                }

                // Pass 2: 0.06s safety pass after SwiftUI LazyVStack/LazyVGrid measures height.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
                    guard let self,
                          self.restoreGeneration == expectedGeneration,
                          self.activeTabKey == expectedTab,
                          !self.suppressRestore,
                          !self.userDidInteractSinceRestore else {
                        return
                    }
                    if let probeView = self.probeView {
                        self.resolveEnclosingScrollViewIfNeeded(from: probeView)
                    }
                    let pass2Settled = self.applyScrollOffset(targetY)
                    if pass2Settled {
                        self.isRestoring = false
                        self.hasCompletedRestoreForCurrentTab = true
                        return
                    }

                    // Pass 3: final fallback for tall lazy lists that expand slightly after 60ms.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
                        guard let self,
                              self.restoreGeneration == expectedGeneration,
                              self.activeTabKey == expectedTab,
                              !self.suppressRestore,
                              !self.userDidInteractSinceRestore else {
                            return
                        }
                        _ = self.applyScrollOffset(targetY)
                        self.isRestoring = false
                        self.hasCompletedRestoreForCurrentTab = true
                    }
                }
            }
        }

        /// Returns `true` if the document height was tall enough to satisfy `targetY`.
        @discardableResult
        private func applyScrollOffset(_ targetY: Double) -> Bool {
            guard let sv = scrollView,
                  let docView = sv.documentView else {
                return false
            }
            let docHeight = docView.bounds.height
            let clipHeight = sv.contentView.bounds.height
            guard clipHeight > 1 else { return false }

            let clampedY = EdgeScrollMemoryMath.clampedOffset(
                targetY: targetY,
                documentHeight: docHeight,
                viewportHeight: clipHeight
            )
            let currentY = sv.contentView.bounds.origin.y
            if abs(currentY - clampedY) > 0.5 {
                sv.contentView.scroll(to: NSPoint(x: sv.contentView.bounds.origin.x, y: clampedY))
                sv.reflectScrolledClipView(sv.contentView)
            }
            return EdgeScrollMemoryMath.hasSufficientContentHeight(
                targetY: targetY,
                documentHeight: docHeight,
                viewportHeight: clipHeight
            )
        }

        // MARK: - Live Scroll Tracking & Debounced Save

        private func handleUserStartedScrolling() {
            userDidInteractSinceRestore = true
            if isRestoring {
                restoreGeneration &+= 1
                isRestoring = false
                hasCompletedRestoreForCurrentTab = true
            }
        }

        private func handleBoundsDidChange() {
            guard !isRestoring, hasCompletedRestoreForCurrentTab, let currentY = currentScrollY() else {
                return
            }
            let tab = activeTabKey
            pendingSaveWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self] in
                Task { @MainActor [weak self] in
                    self?.commitOffset(currentY, for: tab)
                }
            }
            pendingSaveWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.10, execute: work)
        }

        private func currentScrollY() -> Double? {
            guard let sv = scrollView else { return nil }
            let y = Double(sv.contentView.bounds.origin.y)
            guard y.isFinite else { return nil }
            return max(0, y)
        }

        private func commitOffset(_ rawY: Double, for tab: String) {
            let rounded = (max(0, rawY) * 2).rounded() / 2
            if let previous = lastSavedValuesByTab[tab], abs(previous - rounded) < 0.5 {
                return
            }
            lastSavedValuesByTab[tab] = rounded
            onSaveOffset(tab, rounded)
        }
    }
}

// MARK: - Zero-Size Probe NSView

internal final class EdgeScrollMemoryProbeNSView: NSView {
    weak var coordinator: EdgeScrollMemoryAccessor.Coordinator?

    override var isOpaque: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let currentWindow = window
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.coordinator?.handleMovedToWindow(self, window: currentWindow)
        }
    }
}
