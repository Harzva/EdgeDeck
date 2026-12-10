import AppKit
import Combine
import EdgeDeckCore
import SwiftUI

// MARK: - Key-Capable Borderless Glass Onboarding Window

private final class EdgeOnboardingWindow: NSWindow {
    var onEscapePressed: (@MainActor () -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func cancelOperation(_ sender: Any?) {
        onEscapePressed?()
    }
}

// MARK: - Centered First-Run Onboarding Window Controller

/// Centered Obsidian/Porcelain glass onboarding window presenting EdgeDeck's Permission Transparency
/// Center and Launch-at-Login control.
///
/// Architectural guarantees:
/// - Never presented in `--snapshot-*`, `--cli`, or unit-test environments.
/// - Zero cold-start TCC prompts (uses silent status refresh only).
/// - 0.0% idle CPU: zero polling timers; refreshes strictly on window open and app-activation events
///   while the window is visible, tearing down all observers immediately on close.
@MainActor
public final class EdgePermissionOnboardingWindowController: NSWindowController, NSWindowDelegate {
    public static let shared = EdgePermissionOnboardingWindowController()

    private let windowSize = NSSize(width: 564, height: 618)

    private var activePreferences: EdgeDeckPreferences = .shared
    private var activeSkinStore: EdgeSkinStore = .shared
    private var activeScreenshotStore: EdgeScreenshotShelfStore = .shared
    private var activePermissionManager: EdgePermissionManager = .shared
    private var onScreenshotFolderChanged: (@MainActor () -> Void)?
    private var onComplete: (@MainActor () -> Void)?
    private var firstRunStarter = EdgeFirstRunStarterModel(offer: false, installedIDs: [])
    private var didInvokeCompletion = false
    private var cancellables: Set<AnyCancellable> = []

    public var isVisible: Bool {
        window?.isVisible == true
    }

    public init() {
        super.init(window: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Presents the onboarding window ONLY when `EdgePermissionOnboardingPolicy.shouldPresentOnLaunch`
    /// allows it (never on repeat launches, `--snapshot-*`, `--cli`, or XCTest runs).
    @discardableResult
    public func showIfNeeded(
        hasCompletedOnboarding: Bool,
        preferences: EdgeDeckPreferences = .shared,
        skinStore: EdgeSkinStore = .shared,
        screenshotStore: EdgeScreenshotShelfStore = .shared,
        permissionManager: EdgePermissionManager = .shared,
        arguments: [String] = ProcessInfo.processInfo.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        onScreenshotFolderChanged: (@MainActor () -> Void)? = nil,
        onComplete: (@MainActor () -> Void)? = nil
    ) -> Bool {
        guard EdgePermissionOnboardingPolicy.shouldPresentOnLaunch(
            hasCompletedOnboarding: hasCompletedOnboarding,
            arguments: arguments,
            environment: environment
        ) else {
            return false
        }

        show(
            preferences: preferences,
            skinStore: skinStore,
            screenshotStore: screenshotStore,
            permissionManager: permissionManager,
            onScreenshotFolderChanged: onScreenshotFolderChanged,
            onComplete: onComplete,
            offerStarter: !preferences.hasDismissedStarterBundlePrompt && EdgeExtensionManager.shared.items.isEmpty
        )
        return true
    }

    /// Explicitly presents (or brings to front) the centered glass onboarding & permission center window.
    public func show(
        preferences: EdgeDeckPreferences = .shared,
        skinStore: EdgeSkinStore = .shared,
        screenshotStore: EdgeScreenshotShelfStore = .shared,
        permissionManager: EdgePermissionManager = .shared,
        onScreenshotFolderChanged: (@MainActor () -> Void)? = nil,
        onComplete: (@MainActor () -> Void)? = nil,
        offerStarter: Bool = false
    ) {
        if isVisible, firstRunStarter.isInstalling { return }
        firstRunStarter = EdgeFirstRunStarterModel(offer: offerStarter, installedIDs: Set(EdgeExtensionManager.shared.items.map(\.id)))
        activePreferences = preferences
        activeSkinStore = skinStore
        activeScreenshotStore = screenshotStore
        activePermissionManager = permissionManager
        self.onScreenshotFolderChanged = onScreenshotFolderChanged
        self.onComplete = onComplete
        didInvokeCompletion = false

        permissionManager.refreshStatuses(preferences: preferences)

        let rootView = makeRootView()
        let targetAppearance = resolvedAppearance(preferences: preferences, skinStore: skinStore)

        if let existing = window {
            existing.appearance = targetAppearance
            if let hosting = existing.contentViewController as? NSHostingController<AnyView> {
                hosting.rootView = rootView
            } else {
                existing.contentViewController = NSHostingController(rootView: rootView)
            }
            observeRuntimeWhileOpen(window: existing)
            existing.makeKeyAndOrderFront(nil)
            NSApplication.shared.activate(ignoringOtherApps: true)
            return
        }

        let created = EdgeOnboardingWindow(
            contentRect: NSRect(origin: .zero, size: windowSize),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        created.title = "EdgeDeck · 权限与启动引导"
        created.isOpaque = false
        created.backgroundColor = .clear
        created.hasShadow = true
        created.isMovableByWindowBackground = true
        created.isReleasedWhenClosed = false
        created.level = .floating
        created.collectionBehavior = [.moveToActiveSpace]
        created.appearance = targetAppearance
        created.contentViewController = NSHostingController(rootView: rootView)
        created.delegate = self
        created.onEscapePressed = { [weak self] in
            self?.dismiss(action: .deferForLater)
        }

        centerWindow(created)
        self.window = created
        observeRuntimeWhileOpen(window: created)

        created.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    /// Closes the onboarding window and invokes the persisted completion callback if appropriate.
    public func dismiss(action: EdgePermissionOnboardingDismissAction = .completeAndEnter) {
        guard !firstRunStarter.isInstalling else { return }
        if firstRunStarter.showsStarter { firstRunStarter.skip(preferences: activePreferences) }
        invokeCompletionOnceIfNeeded(action: action)
        tearDownWindow()
    }

    // MARK: - NSWindowDelegate

    public func windowWillClose(_ notification: Notification) {
        if firstRunStarter.showsStarter && !firstRunStarter.isInstalling {
            firstRunStarter.skip(preferences: activePreferences)
        }
        invokeCompletionOnceIfNeeded(action: .windowClosed)
        cancellables.removeAll()
        window?.contentViewController = nil
        window = nil
        onComplete = nil
        onScreenshotFolderChanged = nil
    }

    // MARK: - Private Helpers

    private func tearDownWindow() {
        cancellables.removeAll()
        if let existing = window {
            existing.delegate = nil
            existing.orderOut(nil)
            existing.contentViewController = nil
        }
        window = nil
        onComplete = nil
        onScreenshotFolderChanged = nil
    }

    private func invokeCompletionOnceIfNeeded(action: EdgePermissionOnboardingDismissAction) {
        guard !didInvokeCompletion else { return }
        didInvokeCompletion = true
        if EdgePermissionOnboardingPolicy.shouldPersistCompletion(for: action) {
            onComplete?()
        }
    }

    private func makeRootView() -> AnyView {
        let preferences = activePreferences
        let skinStore = activeSkinStore
        let screenshotStore = activeScreenshotStore
        let permissionManager = activePermissionManager
        let folderChanged = onScreenshotFolderChanged

        let permissionView = EdgePermissionOnboardingView(
            preferences: preferences,
            screenshotStore: screenshotStore,
            permissionManager: permissionManager,
            onScreenshotFolderChanged: folderChanged,
            onDefer: { [weak self] in
                self?.dismiss(action: .deferForLater)
            },
            onComplete: { [weak self] in
                self?.dismiss(action: .completeAndEnter)
            },
            onClose: { [weak self] in
                self?.dismiss(action: .windowClosed)
            }
        )
        let view = EdgeInitialOnboardingFlow(
            model: firstRunStarter, preferences: preferences,
            permissionView: permissionView,
            onClose: { [weak self] in self?.dismiss(action: .windowClosed) }
        )
        .frame(width: windowSize.width, height: windowSize.height)
        .environment(\.edgeAppearanceMode, preferences.appearanceMode)
        .environment(
            \.edgeActiveSkin,
            preferences.appearanceMode == .system ? nil : skinStore.activeSkin
        )
        .environment(
            \.edgeSurfaceStyle,
            EdgeChromePalette.resolvedSurfaceStyle(
                activeSkin: preferences.appearanceMode == .system ? nil : skinStore.activeSkin,
                override: preferences.surfaceStyleOverride
            )
        )

        return AnyView(view)
    }

    private func observeRuntimeWhileOpen(window targetWindow: NSWindow) {
        cancellables.removeAll()

        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.isVisible else { return }
                    self.activePermissionManager.refreshStatuses(preferences: self.activePreferences)
                }
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification, object: targetWindow)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.isVisible else { return }
                    self.activePermissionManager.refreshStatuses(preferences: self.activePreferences)
                }
            }
            .store(in: &cancellables)

        activePreferences.$appearanceMode
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in self?.refreshWindowAppearance() }
            }
            .store(in: &cancellables)

        activePreferences.$activeSkinID
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in self?.refreshWindowAppearance() }
            }
            .store(in: &cancellables)
    }

    private func refreshWindowAppearance() {
        guard let window else { return }
        window.appearance = resolvedAppearance(preferences: activePreferences, skinStore: activeSkinStore)
        if let hosting = window.contentViewController as? NSHostingController<AnyView> {
            hosting.rootView = makeRootView()
        }
    }

    private func resolvedAppearance(
        preferences: EdgeDeckPreferences,
        skinStore: EdgeSkinStore
    ) -> NSAppearance? {
        if preferences.appearanceMode == .system {
            return nil
        }
        let skin = skinStore.skin(for: preferences.activeSkinID)
            ?? EdgeSkinPresets.preset(id: preferences.activeSkinID)
            ?? EdgeSkinPresets.preset(forLegacyAppearance: preferences.appearanceMode)
        return NSAppearance(named: skin.isDark ? .darkAqua : .aqua)
    }

    private func centerWindow(_ window: NSWindow) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else {
            window.center()
            return
        }
        let x = visible.midX - (windowSize.width / 2)
        let y = visible.midY - (windowSize.height / 2)
        window.setFrame(NSRect(x: x.rounded(), y: y.rounded(), width: windowSize.width, height: windowSize.height), display: false)
    }
}

private struct EdgeInitialOnboardingFlow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var model: EdgeFirstRunStarterModel
    @ObservedObject var preferences: EdgeDeckPreferences
    let permissionView: EdgePermissionOnboardingView
    let onClose: @MainActor () -> Void

    var body: some View {
        ZStack {
            if model.showsStarter {
                EdgeFirstRunStarterView(model: model, preferences: preferences,
                    extensionManager: .shared, onClose: onClose)
                    .transition(.opacity)
            } else {
                permissionView.transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.20), value: model.showsStarter)
    }
}

// MARK: - SwiftUI Onboarding Content View

private struct EdgePermissionOnboardingView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    @ObservedObject var preferences: EdgeDeckPreferences
    @ObservedObject var screenshotStore: EdgeScreenshotShelfStore
    @ObservedObject var permissionManager: EdgePermissionManager

    let onScreenshotFolderChanged: (@MainActor () -> Void)?
    let onDefer: @MainActor () -> Void
    let onComplete: @MainActor () -> Void
    let onClose: @MainActor () -> Void

    private var tokens: EdgeSkinTokens {
        EdgeChromePalette.tokens(for: appearanceMode, activeSkin: activeSkin, colorScheme: colorScheme)
    }

    var body: some View {
        let tokens = self.tokens
        let summary = permissionManager.summary

        EdgeGlassShell(
            orientation: .floating,
            cornerRadius: 24,
            showsShadow: false
        ) {
            VStack(alignment: .leading, spacing: 0) {
                headerSection(tokens: tokens, summary: summary)

                EdgeDeckHairline(horizontalInset: 20)

                VStack(alignment: .leading, spacing: 11) {
                    sectionHeader(
                        title: "可选增强权限",
                        caption: "均由你主动触发，支持悬浮芯片一键拖拽进系统设置",
                        tokens: tokens
                    )

                    VStack(spacing: 8) {
                        ForEach(permissionManager.optionalItems) { item in
                            permissionRowCard(item: item, tokens: tokens)
                        }
                    }

                    loginItemCard(tokens: tokens)

                    zeroTCCCoreStrip(tokens: tokens)

                    if let notice = permissionManager.lastNoticeMessage, !notice.isEmpty {
                        noticeLine(notice, tokens: tokens)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 14)
                .padding(.bottom, 12)

                Spacer(minLength: 0)

                EdgeDeckHairline(horizontalInset: 20)

                footerSection(tokens: tokens, summary: summary)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("edgedeck.onboarding.window")
    }

    // MARK: - Header

    private func headerSection(tokens: EdgeSkinTokens, summary: EdgePermissionSummary) -> some View {
        let summaryColor = EdgeChromePalette.toneColor(summary.tone, for: tokens)
        let appIcon = NSWorkspace.shared.icon(forFile: EdgePermissionManager.resolvedAppBundleURL().path)

        return HStack(alignment: .top, spacing: 12) {
            Image(nsImage: appIcon)
                .resizable()
                .interpolation(.high)
                .frame(width: 40, height: 40)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(tokens.hairline, lineWidth: 0.75)
                )

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text("欢迎使用 \(preferences.assistantName)")
                        .font(.system(size: 16, weight: .semibold))
                        .tracking(-0.3)
                        .foregroundStyle(tokens.primaryText)
                        .lineLimit(1)

                    Text(summary.badgeText)
                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(summaryColor)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2.5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(summaryColor.opacity(tokens.isDark ? 0.16 : 0.11))
                        )
                        .fixedSize()
                }

                Text("按需设置权限与启动项。基础功能无需授权，随时可在设置中调整。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(tokens.secondaryText)
                    .lineLimit(2)
            }

            Spacer(minLength: 4)

            HStack(spacing: 4) {
                Button {
                    permissionManager.refreshStatuses(preferences: preferences)
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(EdgeIconButtonStyle(size: 26))
                .help("刷新全部权限状态")
                .accessibilityIdentifier("edgedeck.onboarding.refresh")

                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10.5, weight: .semibold))
                }
                .buttonStyle(EdgeIconButtonStyle(size: 26))
                .help("关闭引导 (Esc)")
                .accessibilityIdentifier("edgedeck.onboarding.close")
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 18)
        .padding(.bottom, 14)
    }

    private func sectionHeader(title: String, caption: String, tokens: EdgeSkinTokens) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(title)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(tokens.primaryText)
            Text("· \(caption)")
                .font(.system(size: 10.5))
                .foregroundStyle(tokens.tertiaryText)
                .lineLimit(1)
            Spacer()
        }
    }

    // MARK: - Optional Permission Row Card

    private func permissionRowCard(item: EdgePermissionItemInfo, tokens: EdgeSkinTokens) -> some View {
        let toneColor = EdgeChromePalette.toneColor(item.status.tone, for: tokens)

        return EdgeGlassCard(cornerRadius: 14, padding: 11) {
            HStack(spacing: 11) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(toneColor.opacity(tokens.isDark ? 0.16 : 0.11))
                    Image(systemName: item.symbolName)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(toneColor)
                }
                .frame(width: 32, height: 32)

                VStack(alignment: .leading, spacing: 2.5) {
                    HStack(spacing: 6) {
                        Text(item.title)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(tokens.primaryText)
                            .lineLimit(1)

                        statusPill(status: item.status, tokens: tokens)
                    }

                    Text(item.subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(tokens.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    if let detail = item.detailText, !detail.isEmpty {
                        Text(detail)
                            .font(.system(size: 10))
                            .foregroundStyle(tokens.tertiaryText)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }

                Spacer(minLength: 6)

                trailingAction(for: item, tokens: tokens)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("edgedeck.onboarding.permission.\(item.kind.rawValue)")
    }

    @ViewBuilder
    private func trailingAction(for item: EdgePermissionItemInfo, tokens: EdgeSkinTokens) -> some View {
        if let actionTitle = item.primaryActionTitle {
            Button(actionTitle) {
                triggerAuthorization(for: item.kind)
            }
            .buttonStyle(EdgeTextActionButtonStyle(prominent: item.status == .notGranted))
            .accessibilityIdentifier("edgedeck.onboarding.action.\(item.kind.rawValue)")
        } else {
            HStack(spacing: 4) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 13, weight: .semibold))
                Text("已就绪")
                    .font(.system(size: 11, weight: .medium))
            }
            .foregroundStyle(EdgeChromePalette.toneColor("ok", for: tokens))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
        }
    }

    private func statusPill(status: EdgePermissionStatus, tokens: EdgeSkinTokens) -> some View {
        let color = EdgeChromePalette.toneColor(status.tone, for: tokens)
        return HStack(spacing: 3.5) {
            Circle()
                .fill(color)
                .frame(width: 5.5, height: 5.5)
            Text(status.displayLabel)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(color)
        }
        .padding(.horizontal, 6.5)
        .padding(.vertical, 2)
        .background(
            Capsule(style: .continuous)
                .fill(color.opacity(tokens.isDark ? 0.16 : 0.11))
        )
        .fixedSize()
    }

    // MARK: - Launch at Login Card

    private func loginItemCard(tokens: EdgeSkinTokens) -> some View {
        let loginStatus = permissionManager.loginItemStatus
        let statusColor = EdgeChromePalette.toneColor(loginStatus.tone, for: tokens)
        let errorColor = EdgeChromePalette.toneColor("error", for: tokens)

        return EdgeGlassCard(cornerRadius: 14, padding: 11) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 11) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(tokens.accent.opacity(tokens.isDark ? 0.16 : 0.11))
                        Image(systemName: "power.circle.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(tokens.accent)
                    }
                    .frame(width: 32, height: 32)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text("开机自动启动")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(tokens.primaryText)

                            Text(loginStatus.displayLabel)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(statusColor)
                                .padding(.horizontal, 6.5)
                                .padding(.vertical, 2)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(statusColor.opacity(tokens.isDark ? 0.16 : 0.10))
                                )
                                .fixedSize()
                        }

                        Text(permissionManager.loginItemErrorMessage ?? loginStatus.hintText)
                            .font(.system(size: 10.5))
                            .foregroundStyle(
                                permissionManager.loginItemErrorMessage != nil ? errorColor : tokens.secondaryText
                            )
                            .lineLimit(2)
                    }

                    Spacer(minLength: 6)

                    if loginStatus == .requiresApproval {
                        Button("登录项设置") {
                            _ = permissionManager.openLoginItemsSettings()
                        }
                        .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                    }

                    Toggle(
                        "",
                        isOn: Binding(
                            get: { permissionManager.loginItemStatus.isEnabled },
                            set: { enabled in
                                _ = permissionManager.setLaunchAtLogin(enabled)
                            }
                        )
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .disabled(!loginStatus.canToggle)
                    .accessibilityIdentifier("edgedeck.onboarding.launchAtLogin")
                }
            }
        }
    }

    // MARK: - Zero-TCC Core Reassurance Strip

    private func zeroTCCCoreStrip(tokens: EdgeSkinTokens) -> some View {
        let okColor = EdgeChromePalette.toneColor("ok", for: tokens)
        let coreItem = permissionManager.coreCapabilityItem

        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: "checkmark.shield.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(okColor)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(coreItem?.title ?? EdgePermissionKind.zeroTCCCore.defaultTitle)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(tokens.primaryText)

                    statusPill(status: .notRequired, tokens: tokens)
                }

                Text(coreItem?.subtitle ?? EdgePermissionKind.zeroTCCCore.defaultSubtitle)
                    .font(.system(size: 10.5))
                    .foregroundStyle(tokens.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(okColor.opacity(tokens.isDark ? 0.11 : 0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(okColor.opacity(tokens.isDark ? 0.28 : 0.22), lineWidth: 0.75)
        )
        .accessibilityIdentifier("edgedeck.onboarding.zeroTCCStrip")
    }

    private func noticeLine(_ text: String, tokens: EdgeSkinTokens) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "info.circle.fill")
                .font(.system(size: 11))
                .foregroundStyle(tokens.accent)
            Text(text)
                .font(.system(size: 10.5))
                .foregroundStyle(tokens.secondaryText)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer()
        }
        .padding(.horizontal, 4)
    }

    // MARK: - Footer

    private func footerSection(tokens: EdgeSkinTokens, summary: EdgePermissionSummary) -> some View {
        HStack(spacing: 10) {
            Button("稍后设置", action: onDefer)
                .buttonStyle(EdgeTextActionButtonStyle())
                .accessibilityIdentifier("edgedeck.onboarding.defer")

            Text("随时可在左右甲板「设置」或菜单栏重新打开")
                .font(.system(size: 10.5))
                .foregroundStyle(tokens.tertiaryText)
                .lineLimit(1)

            Spacer(minLength: 8)

            Button(action: onComplete) {
                HStack(spacing: 5) {
                    Text(summary.allOptionalReady ? "全部就绪，立即进入" : "完成进入")
                        .font(.system(size: 12, weight: .semibold))
                    Image(systemName: "arrow.right")
                        .font(.system(size: 10.5, weight: .semibold))
                }
                .foregroundStyle(Color.white)
                .padding(.horizontal, 16)
                .padding(.vertical, 7.5)
                .background(
                    Capsule(style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [tokens.accent, tokens.accentSecondary],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("edgedeck.onboarding.complete")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private func triggerAuthorization(for kind: EdgePermissionKind) {
        switch kind {
        case .accessibility:
            permissionManager.authorizeAccessibility(preferences: preferences)
        case .screenRecording:
            permissionManager.authorizeScreenRecording(preferences: preferences)
        case .screenshotFolder:
            _ = permissionManager.authorizeScreenshotFolder(
                preferences: preferences,
                screenshotStore: screenshotStore,
                onChanged: onScreenshotFolderChanged
            )
        case .zeroTCCCore:
            break
        }
    }
}
