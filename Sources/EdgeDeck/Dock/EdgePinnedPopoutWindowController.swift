import AppKit
import EdgeDeckCore
import SwiftUI

/// Manages standalone resizable pop-out windows for pinned Web URL and Local HTML workbenches.
/// Reuses `EdgePinnedWebWorkbenchView` directly to preserve strict zero-script security isolation.
@MainActor
public final class EdgePinnedPopoutWindowController: NSObject, NSWindowDelegate {
    public static let shared = EdgePinnedPopoutWindowController()

    private var windows: [UUID: NSWindow] = [:]
    private var states: [UUID: EdgePinnedWebWorkbenchState] = [:]
    private var windowIDs: [ObjectIdentifier: UUID] = [:]

    public override init() {
        super.init()
    }

    public var openWindowCount: Int {
        windows.count
    }

    public func isPoppedOut(_ itemID: UUID) -> Bool {
        windows[itemID] != nil
    }

    public func open(
        item: EdgePinnedItem,
        pinnedStore: EdgePinnedDockStore = .shared,
        onDockBack: (@MainActor (EdgePinnedItem) -> Void)? = nil
    ) {
        guard item.kind.isEmbeddedWorkbench else { return }

        if let existing = windows[item.id] {
            existing.title = item.title
            existing.makeKeyAndOrderFront(nil)
            NSApplication.shared.activate(ignoringOtherApps: true)
            return
        }

        let state = EdgePinnedWebWorkbenchState()
        states[item.id] = state
        pinnedStore.markOpened(id: item.id)

        let dockBackAction: (@MainActor () -> Void)?
        if let onDockBack {
            dockBackAction = { [weak self] in
                onDockBack(item)
                self?.close(itemID: item.id)
            }
        } else {
            dockBackAction = nil
        }

        let activeSkin = EdgeSkinStore.shared.activeSkin
        let rootView = EdgePinnedPopoutContentView(
            item: item,
            state: state,
            onDockBack: dockBackAction
        )
        .environment(\.edgeAppearanceMode, EdgeDeckPreferences.shared.appearanceMode)
        .environment(\.edgeActiveSkin, activeSkin)

        let hosting = NSHostingController(rootView: rootView)
        let initialWidth = min(max(item.preferredWidth, 720), 1240)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: initialWidth, height: 740),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.appearance = NSAppearance(named: activeSkin.isDark ? .darkAqua : .aqua)
        window.title = item.title
        window.contentMinSize = NSSize(width: 480, height: 380)
        window.isReleasedWhenClosed = false
        window.contentViewController = hosting
        window.delegate = self
        window.center()

        windows[item.id] = window
        windowIDs[ObjectIdentifier(window)] = item.id

        window.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    public func close(itemID: UUID) {
        guard let window = windows[itemID] else { return }
        window.close()
    }

    public func closeAll() {
        let allWindows = Array(windows.values)
        for window in allWindows {
            window.close()
        }
    }

    public func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        let key = ObjectIdentifier(window)
        guard let itemID = windowIDs.removeValue(forKey: key) else { return }
        windows.removeValue(forKey: itemID)
        if let state = states.removeValue(forKey: itemID) {
            state.teardownForHibernation()
        }
        window.contentViewController = nil
        _ = EdgeMemoryRegistry.shared.refreshSnapshot()
    }
}

private struct EdgePinnedPopoutContentView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin
    let item: EdgePinnedItem
    @ObservedObject var state: EdgePinnedWebWorkbenchState
    let onDockBack: (@MainActor () -> Void)?

    @State private var reloadNonce: Int = 0
    @State private var copiedAddress = false

    private var tokens: EdgeSkinTokens {
        EdgeChromePalette.tokens(for: appearanceMode, activeSkin: activeSkin, colorScheme: colorScheme)
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            ZStack(alignment: .top) {
                EdgePinnedWebWorkbenchView(
                    item: item,
                    state: state,
                    reloadNonce: reloadNonce
                )

                if state.isLoading && state.estimatedProgress > 0 && state.estimatedProgress < 1 {
                    GeometryReader { proxy in
                        Rectangle()
                            .fill(tokens.accent)
                            .frame(width: max(18, proxy.size.width * state.estimatedProgress), height: 2)
                            .animation(.easeOut(duration: 0.18), value: state.estimatedProgress)
                    }
                    .frame(height: 2)
                }

                if let errorText = state.loadError {
                    errorOverlay(message: errorText)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 480, minHeight: 380)
        .background(tokens.isDark ? tokens.shellBottom : Color(nsColor: .windowBackgroundColor))
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 2) {
                Button {
                    state.goBack()
                } label: {
                    Image(systemName: "chevron.left")
                }
                .buttonStyle(EdgeIconButtonStyle(size: 26))
                .disabled(!state.canGoBack)
                .opacity(state.canGoBack ? 1 : 0.35)
                .help("后退")

                Button {
                    state.goForward()
                } label: {
                    Image(systemName: "chevron.right")
                }
                .buttonStyle(EdgeIconButtonStyle(size: 26))
                .disabled(!state.canGoForward)
                .opacity(state.canGoForward ? 1 : 0.35)
                .help("前进")

                Button {
                    if state.isLoading {
                        state.stopLoading()
                    } else {
                        state.reload()
                    }
                } label: {
                    Image(systemName: state.isLoading ? "xmark" : "arrow.clockwise")
                }
                .buttonStyle(EdgeIconButtonStyle(size: 26))
                .help(state.isLoading ? "停止加载" : "刷新")
            }

            Button {
                let text = state.effectiveDisplayURLString
                guard !text.isEmpty else { return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                copiedAddress = true
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(1.4))
                    copiedAddress = false
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: item.kind == .localHTML ? "doc.richtext" : "globe")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(EdgeChromePalette.secondaryText(for: colorScheme))
                    Text(copiedAddress ? "已复制地址" : state.effectiveTitle)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(EdgeChromePalette.primaryText(for: colorScheme))
                        .lineLimit(1)
                    if !copiedAddress {
                        Text(item.subtitleText)
                            .font(.system(size: 11))
                            .foregroundStyle(EdgeChromePalette.tertiaryText(for: colorScheme))
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    Capsule(style: .continuous)
                        .fill(EdgeChromePalette.subtleSurface(for: colorScheme))
                )
            }
            .buttonStyle(.plain)
            .help("点击复制当前地址")

            if let onDockBack {
                Button("回到侧栏") {
                    onDockBack()
                }
                .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                .help("将此工作台收回侧边甲板")
            }

            Button {
                if item.kind == .localHTML {
                    state.revealLocalFileInFinder()
                } else {
                    state.openCurrentInExternalBrowser()
                }
            } label: {
                Image(systemName: item.kind == .localHTML ? "folder" : "safari")
            }
            .buttonStyle(EdgeIconButtonStyle(size: 26))
            .help(item.kind == .localHTML ? "在 Finder 中显示原文件" : "在外部浏览器打开")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(tokens.isDark ? tokens.shellTop : Color(nsColor: .controlBackgroundColor))
        .overlay(alignment: .bottom) {
            Divider().overlay(tokens.hairline)
        }
    }

    private func errorOverlay(message: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(EdgeChromePalette.toneColor("warn", for: colorScheme))
            Text("工作台暂时无法加载")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(EdgeChromePalette.primaryText(for: colorScheme))
            Text(message)
                .font(.system(size: 12))
                .foregroundStyle(EdgeChromePalette.secondaryText(for: colorScheme))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
            HStack(spacing: 10) {
                Button("重新加载") {
                    reloadNonce &+= 1
                }
                .buttonStyle(EdgeTextActionButtonStyle(prominent: true))

                Button(item.kind == .localHTML ? "在 Finder 中显示" : "外部浏览器打开") {
                    if item.kind == .localHTML {
                        state.revealLocalFileInFinder()
                    } else {
                        state.openCurrentInExternalBrowser()
                    }
                }
                .buttonStyle(EdgeTextActionButtonStyle())
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            (colorScheme == .dark ? Color(red: 0.043, green: 0.043, blue: 0.063) : Color.white)
                .opacity(0.96)
        )
    }
}
