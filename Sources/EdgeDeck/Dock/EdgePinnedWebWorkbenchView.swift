import AppKit
import Combine
import EdgeDeckCore
import SwiftUI
import WebKit

/// Observable navigation and loading state for an isolated pinned Web / Local HTML workbench.
@MainActor
public final class EdgePinnedWebWorkbenchState: ObservableObject {
    @Published public private(set) var canGoBack: Bool = false
    @Published public private(set) var canGoForward: Bool = false
    @Published public private(set) var isLoading: Bool = false
    @Published public private(set) var estimatedProgress: Double = 0
    @Published public private(set) var pageTitle: String = ""
    @Published public private(set) var currentURLString: String = ""
    @Published public private(set) var loadError: String?
    @Published public private(set) var hasCompletedInitialLoad: Bool = false

    public private(set) weak var webView: WKWebView?
    public private(set) var currentItem: EdgePinnedItem?

    private var observations: [NSKeyValueObservation] = []

    public init() {}

    public var effectiveDisplayURLString: String {
        if !currentURLString.isEmpty {
            return currentURLString
        }
        return currentItem?.target ?? ""
    }

    public var effectiveTitle: String {
        let trimmed = pageTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return trimmed
        }
        return currentItem?.title ?? "工作台"
    }

    public func attach(webView: WKWebView) {
        if self.webView === webView { return }
        detachWebView()
        self.webView = webView

        observations = [
            webView.observe(\.canGoBack, options: [.initial, .new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    guard let self, let view = self.webView else { return }
                    self.canGoBack = view.canGoBack
                }
            },
            webView.observe(\.canGoForward, options: [.initial, .new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    guard let self, let view = self.webView else { return }
                    self.canGoForward = view.canGoForward
                }
            },
            webView.observe(\.isLoading, options: [.initial, .new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    guard let self, let view = self.webView else { return }
                    self.isLoading = view.isLoading
                }
            },
            webView.observe(\.estimatedProgress, options: [.initial, .new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    guard let self, let view = self.webView else { return }
                    self.estimatedProgress = view.estimatedProgress
                }
            },
            webView.observe(\.title, options: [.initial, .new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    guard let self, let view = self.webView else { return }
                    self.pageTitle = view.title ?? ""
                }
            },
            webView.observe(\.url, options: [.initial, .new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    guard let self, let view = self.webView else { return }
                    if let value = view.url?.absoluteString, !value.isEmpty {
                        self.currentURLString = value
                    }
                }
            },
        ]
    }

    public func detachWebView() {
        observations.forEach { $0.invalidate() }
        observations.removeAll()
        webView = nil
    }

    /// Actively halts and blanks the mounted `WKWebView` so its WebKit helper process can reclaim RAM
    /// while preserving `WKWebsiteDataStore.default()` login cookies intact.
    public func teardownForHibernation() {
        if let webView {
            webView.navigationDelegate = nil
            webView.uiDelegate = nil
            webView.stopLoading()
            webView.loadHTMLString("", baseURL: nil)
            EdgeMemoryRegistry.shared.unregisterWebView(webView)
        }
        detachWebView()
    }

    public func goBack() {
        guard let webView, webView.canGoBack else { return }
        webView.goBack()
    }

    public func goForward() {
        guard let webView, webView.canGoForward else { return }
        webView.goForward()
    }

    public func reload() {
        loadError = nil
        if let webView {
            if webView.url != nil {
                webView.reload()
            } else if let currentItem {
                loadDirect(item: currentItem, into: webView)
            }
        }
    }

    public func stopLoading() {
        webView?.stopLoading()
    }

    public func openCurrentInExternalBrowser() {
        if let liveURL = webView?.url,
           let scheme = liveURL.scheme?.lowercased(),
           scheme == "http" || scheme == "https" {
            NSWorkspace.shared.open(liveURL)
            return
        }
        if let targetURL = currentItem?.targetURL {
            NSWorkspace.shared.open(targetURL)
        }
    }

    public func revealLocalFileInFinder() {
        guard let item = currentItem, item.kind == .localHTML else { return }
        let fileURL = URL(fileURLWithPath: item.target)
        if FileManager.default.fileExists(atPath: fileURL.path) {
            NSWorkspace.shared.activateFileViewerSelecting([fileURL])
        } else if let dirURL = item.readAccessDirectoryURL,
                  FileManager.default.fileExists(atPath: dirURL.path) {
            NSWorkspace.shared.open(dirURL)
        }
    }

    internal func prepareForLoad(item: EdgePinnedItem) {
        currentItem = item
        loadError = nil
        hasCompletedInitialLoad = false
        pageTitle = item.title
        currentURLString = item.target
    }

    internal func markLoadFinished() {
        loadError = nil
        hasCompletedInitialLoad = true
    }

    internal func markLoadFailed(_ message: String) {
        loadError = message
        hasCompletedInitialLoad = true
    }

    internal func loadDirect(item: EdgePinnedItem, into webView: WKWebView) {
        prepareForLoad(item: item)
        switch item.kind {
        case .webURL:
            guard let url = URL(string: item.target),
                  EdgePinnedWebWorkbenchView.shouldAllowNavigation(to: url, for: item) else {
                markLoadFailed("地址不符合安全策略或格式无效：\(item.target)")
                return
            }
            webView.load(URLRequest(url: url))

        case .localHTML:
            let htmlURL = EdgePinnedWebWorkbenchView.canonicalFileURL(URL(fileURLWithPath: item.target))
            guard FileManager.default.fileExists(atPath: htmlURL.path) else {
                markLoadFailed("本地 HTML 文件不存在或已移动：\(item.target)")
                return
            }
            guard let readAccessDir = EdgePinnedWebWorkbenchView.readAccessDirectory(for: item),
                  EdgePinnedWebWorkbenchView.shouldAllowNavigation(to: htmlURL, for: item) else {
                markLoadFailed("本地 HTML 路径超出允许读取目录范围。")
                return
            }
            webView.loadFileURL(htmlURL, allowingReadAccessTo: readAccessDir)

        case .application, .cliAgent, .fileLink, .folderLink, .textSnippet:
            markLoadFailed("此固定项不是网页或本地 HTML 工作台。")
        }
    }
}

/// Strictly isolated WebKit host for pinned Web URLs and Local HTML pages.
/// Never injects host scripts or script message handlers, and uses persistent cookies/storage.
public struct EdgePinnedWebWorkbenchView: NSViewRepresentable {
    public let item: EdgePinnedItem
    @ObservedObject public var state: EdgePinnedWebWorkbenchState
    public let reloadNonce: Int

    public init(
        item: EdgePinnedItem,
        state: EdgePinnedWebWorkbenchState,
        reloadNonce: Int = 0
    ) {
        self.item = item
        self.state = state
        self.reloadNonce = reloadNonce
    }

    /// Creates a persistent, completely unbridged WebKit configuration:
    /// - Persistent `WKWebsiteDataStore.default()` so SaaS / local dashboard sessions survive reopen.
    /// - Zero user scripts and zero message handlers.
    @MainActor
    public static func makeWebViewConfiguration() -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.userContentController = WKUserContentController()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.preferences.isElementFullscreenEnabled = true
        return configuration
    }

    nonisolated public static func canonicalFileURL(_ url: URL) -> URL {
        url.standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL
    }

    /// Returns the strictly scoped `<Staging>/<item-uuid>/` read-access directory for a staged HTML item.
    nonisolated public static func readAccessDirectory(for stagedItem: EdgeStagingItem) -> URL {
        canonicalFileURL(stagedItem.webPreviewAccessDirectoryURL)
    }

    /// Creates an ephemeral local-HTML `EdgePinnedItem` strictly locked to `stagedItem.webPreviewAccessDirectoryURL`
    /// (`<Staging>/<item-uuid>/`) so `EdgePinnedWebWorkbenchView` / `EdgePinnedPopoutWindowController` can preview
    /// staged HTML items without ever exposing sibling staged folders.
    nonisolated public static func makeStagedPreviewItem(
        for stagedItem: EdgeStagingItem,
        side: EdgeDockSide = .left
    ) -> EdgePinnedItem {
        let lockedDir = readAccessDirectory(for: stagedItem)
        return EdgePinnedItem(
            id: stagedItem.id,
            kind: .localHTML,
            title: stagedItem.title,
            target: stagedItem.fileURL.standardizedFileURL.path,
            readAccessDirectory: lockedDir.path,
            side: side,
            preferredWidth: EdgePinnedItem.defaultPreferredWidth
        )
    }

    /// Strict sandbox navigation gate for a staged HTML item.
    /// Allows only `about:blank` and file URLs resolving strictly inside `<Staging>/<item-uuid>/`.
    nonisolated public static func shouldAllowNavigation(
        to url: URL,
        for stagedItem: EdgeStagingItem
    ) -> Bool {
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "about" {
            return url.absoluteString.lowercased() == "about:blank"
        }
        if scheme == "javascript" || scheme == "data" {
            return false
        }
        guard url.isFileURL else {
            return false
        }
        return EdgeStagingShelfStore.isURLWithinSandbox(url, for: stagedItem)
    }

    /// If `fileURL` lives inside `stagingDirectory` (`<Staging>/<item-uuid>/...`), returns strictly
    /// `<Staging>/<item-uuid>/` so a staged HTML page can never widen its read access to sibling UUID folders.
    nonisolated public static func stagedItemSandboxDirectory(
        for fileURL: URL,
        stagingDirectory: URL = EdgeAppPaths.shared.stagingDirectory
    ) -> URL? {
        let canonicalRoot = canonicalFileURL(stagingDirectory)
        let canonicalFile = canonicalFileURL(fileURL)
        let rootPath = canonicalRoot.path
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        guard canonicalFile.path.hasPrefix(prefix) else { return nil }
        let relative = String(canonicalFile.path.dropFirst(prefix.count))
        let components = relative.split(separator: "/").map(String.init)
        guard let firstComponent = components.first, UUID(uuidString: firstComponent) != nil else {
            return nil
        }
        return canonicalRoot.appendingPathComponent(firstComponent, isDirectory: true).standardizedFileURL
    }

    nonisolated public static func readAccessDirectory(for item: EdgePinnedItem) -> URL? {
        guard item.kind == .localHTML else { return nil }
        let targetURL = URL(fileURLWithPath: item.target)
        // Hard sandbox lock: if this local HTML resides under Staging/<item-uuid>/, NEVER allow
        // read access wider than that single <item-uuid>/ directory.
        if let stagedSandbox = stagedItemSandboxDirectory(for: targetURL) {
            return stagedSandbox
        }
        if let dir = item.readAccessDirectoryURL {
            return canonicalFileURL(dir)
        }
        return canonicalFileURL(targetURL.deletingLastPathComponent())
    }

    /// Strict navigation gate separating pinned remote/local HTTP workbenches from scoped local HTML files.
    nonisolated public static func shouldAllowNavigation(to url: URL, for item: EdgePinnedItem) -> Bool {
        let scheme = url.scheme?.lowercased() ?? ""

        if scheme == "about" {
            return url.absoluteString.lowercased() == "about:blank"
        }

        // Always reject active script / inline data URLs across all modes.
        if scheme == "javascript" || scheme == "data" {
            return false
        }

        switch item.kind {
        case .webURL:
            guard scheme == "http" || scheme == "https" else {
                return false
            }
            return EdgePinInputResolver.isAllowedWebURL(url)

        case .localHTML:
            guard url.isFileURL, let allowedRoot = readAccessDirectory(for: item) else {
                return false
            }
            let resolvedTarget = canonicalFileURL(url)
            let rootPath = allowedRoot.path
            let targetPath = resolvedTarget.path
            if targetPath == rootPath {
                return true
            }
            let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
            return targetPath.hasPrefix(prefix)

        case .application, .cliAgent, .fileLink, .folderLink, .textSnippet:
            return false
        }
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(item: item, state: state)
    }

    public func makeNSView(context: Context) -> WKWebView {
        let configuration = Self.makeWebViewConfiguration()
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        context.coordinator.webView = webView
        EdgeMemoryRegistry.shared.registerWebView(webView)
        state.attach(webView: webView)
        loadIfNeeded(webView: webView, coordinator: context.coordinator)
        return webView
    }

    public func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.item = item
        context.coordinator.state = state
        state.attach(webView: webView)
        loadIfNeeded(webView: webView, coordinator: context.coordinator)
    }

    public static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.stopLoading()
        webView.loadHTMLString("", baseURL: nil)
        EdgeMemoryRegistry.shared.unregisterWebView(webView)
        coordinator.state.detachWebView()
    }

    private func loadIfNeeded(webView: WKWebView, coordinator: Coordinator) {
        let key = "\(item.id.uuidString)#\(item.target)#\(reloadNonce)"
        guard coordinator.lastLoadKey != key else { return }
        coordinator.lastLoadKey = key
        state.loadDirect(item: item, into: webView)
    }

    @MainActor
    public final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        weak var webView: WKWebView?
        var item: EdgePinnedItem
        var state: EdgePinnedWebWorkbenchState
        var lastLoadKey: String?

        init(item: EdgePinnedItem, state: EdgePinnedWebWorkbenchState) {
            self.item = item
            self.state = state
        }

        public func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction
        ) async -> WKNavigationActionPolicy {
            guard let targetURL = navigationAction.request.url else {
                return .cancel
            }

            let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true
            let scheme = targetURL.scheme?.lowercased() ?? ""

            // For local HTML workbenches, open external http(s) links in the default browser
            // rather than navigating the local file WebView out of its scoped directory.
            if item.kind == .localHTML && (scheme == "http" || scheme == "https") {
                if isMainFrame {
                    NSWorkspace.shared.open(targetURL)
                }
                return .cancel
            }

            if !isMainFrame {
                if item.kind == .webURL {
                    if scheme == "blob" || targetURL.absoluteString.lowercased() == "about:srcdoc" {
                        return .allow
                    }
                    return EdgePinnedWebWorkbenchView.shouldAllowNavigation(to: targetURL, for: item)
                        ? .allow
                        : .cancel
                }
                return EdgePinnedWebWorkbenchView.shouldAllowNavigation(to: targetURL, for: item)
                    ? .allow
                    : .cancel
            }

            guard EdgePinnedWebWorkbenchView.shouldAllowNavigation(to: targetURL, for: item) else {
                return .cancel
            }

            // Links requesting a new window (target="_blank")
            if navigationAction.targetFrame == nil {
                if item.kind == .webURL,
                   let currentHost = webView.url?.host?.lowercased(),
                   let targetHost = targetURL.host?.lowercased(),
                   currentHost == targetHost {
                    webView.load(navigationAction.request)
                } else {
                    NSWorkspace.shared.open(targetURL)
                }
                return .cancel
            }

            return .allow
        }

        public func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            guard let targetURL = navigationAction.request.url else { return nil }
            let scheme = targetURL.scheme?.lowercased() ?? ""
            if item.kind == .localHTML && (scheme == "http" || scheme == "https") {
                NSWorkspace.shared.open(targetURL)
                return nil
            }
            if EdgePinnedWebWorkbenchView.shouldAllowNavigation(to: targetURL, for: item) {
                if item.kind == .webURL,
                   let currentHost = webView.url?.host?.lowercased(),
                   let targetHost = targetURL.host?.lowercased(),
                   currentHost == targetHost {
                    webView.load(navigationAction.request)
                } else {
                    NSWorkspace.shared.open(targetURL)
                }
            }
            return nil
        }

        public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            state.markLoadFinished()
        }

        public func webView(
            _ webView: WKWebView,
            didFail navigation: WKNavigation!,
            withError error: Error
        ) {
            handleLoadError(error)
        }

        public func webView(
            _ webView: WKWebView,
            didFailProvisionalNavigation navigation: WKNavigation!,
            withError error: Error
        ) {
            handleLoadError(error)
        }

        private func handleLoadError(_ error: Error) {
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
                return
            }
            state.markLoadFailed(error.localizedDescription)
        }
    }
}
