import AppKit
import Combine
import Foundation

/// Pure state machine managing hover-dwell timing without any polling timers.
public struct EdgeDwellStateMachine: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        case none
        case scheduleDwell(generation: UInt64, delayMs: Int)
        case cancelDwell
        case fire
    }

    public private(set) var isPointerInside: Bool = false
    public private(set) var isPaused: Bool
    public private(set) var generation: UInt64 = 0

    public init(isPaused: Bool = false) {
        self.isPaused = isPaused
    }

    public mutating func pointerEntered(delayMs: Int) -> Action {
        isPointerInside = true
        guard !isPaused else { return .none }
        generation &+= 1
        let clampedDelay = min(max(delayMs, EdgeDeckPreferences.dwellRange.lowerBound), EdgeDeckPreferences.dwellRange.upperBound)
        return .scheduleDwell(generation: generation, delayMs: clampedDelay)
    }

    public mutating func pointerExited() -> Action {
        isPointerInside = false
        generation &+= 1
        return .cancelDwell
    }

    public mutating func setPaused(_ paused: Bool) -> Action {
        guard isPaused != paused else { return .none }
        isPaused = paused
        if paused {
            generation &+= 1
            return .cancelDwell
        }
        return .none
    }

    public mutating func dwellCompleted(generation completedGeneration: UInt64) -> Action {
        guard !isPaused, isPointerInside, completedGeneration == generation else {
            return .none
        }
        generation &+= 1
        return .fire
    }
}

/// Deterministic extractor for URLs, file URLs, and text strings dragged onto EdgeDeck screen edges.
public enum EdgePasteboardDropExtractor {
    public static let publicURLType = NSPasteboard.PasteboardType("public.url")
    public static let publicUTF8PlainTextType = NSPasteboard.PasteboardType("public.utf8-plain-text")
    public static let webURLsWithTitlesType = NSPasteboard.PasteboardType("WebURLsWithTitlesPboardType")

    private static let disallowedSchemes: Set<String> = ["javascript", "data", "vbscript"]
    private static let trailingCJKPunctuation: Set<Character> = Set("。，、；：！？）】》」』")
    private static let trailingStripCharacters: Set<Character> = Set("。，、；：！？）】》」』”’")

    private static let htmlAnchorRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"<a\b[^>]*\bhref\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+))[^>]*>(?:([\s\S]*?)</a>)?"#,
        options: [.caseInsensitive]
    )

    private static let htmlTagStripRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"<[^>]+>"#,
        options: []
    )

    private static let embeddedURLRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"https?://[^\s"'<>]+"#,
        options: [.caseInsensitive]
    )

    public static let legacyFilenamesType = NSPasteboard.PasteboardType("NSFilenamesPboardType")
    public static let publicJPEGType = NSPasteboard.PasteboardType("public.jpeg")
    public static let publicImageType = NSPasteboard.PasteboardType("public.image")
    public static let publicHEICType = NSPasteboard.PasteboardType("public.heic")
    public static let webpType = NSPasteboard.PasteboardType("org.webmproject.webp")
    public static let gifType = NSPasteboard.PasteboardType("com.compuserve.gif")

    public static var supportedTypes: [NSPasteboard.PasteboardType] {
        var ordered: [NSPasteboard.PasteboardType] = [
            .URL,
            .fileURL,
            .string,
            .html,
            .png,
            .tiff,
            publicJPEGType,
            publicImageType,
            publicHEICType,
            webpType,
            gifType,
            legacyFilenamesType,
            publicURLType,
            publicUTF8PlainTextType,
            webURLsWithTitlesType,
        ]
        for promisedRaw in NSFilePromiseReceiver.readableDraggedTypes {
            ordered.append(NSPasteboard.PasteboardType(promisedRaw))
        }
        var unique: [NSPasteboard.PasteboardType] = []
        for type in ordered where !unique.contains(type) {
            unique.append(type)
        }
        return unique
    }

    @MainActor
    public static func canAccept(_ pasteboard: NSPasteboard) -> Bool {
        pasteboard.availableType(from: supportedTypes) != nil
    }

    /// Parses macOS `WebURLsWithTitlesPboardType` property lists (`[[urls], [titles]]`).
    public static func extractFromWebURLsWithTitlesPropertyList(_ plist: Any) -> (urls: [URL], titledStrings: [String]) {
        guard let outer = plist as? [Any],
              let rawURLs = outer.first as? [String] else {
            return ([], [])
        }
        let rawTitles = (outer.count > 1 ? outer[1] as? [String] : nil) ?? []

        var urls: [URL] = []
        var titledStrings: [String] = []

        for (index, rawURL) in rawURLs.enumerated() {
            let trimmedURL = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedURL.isEmpty,
                  let parsed = URL(string: trimmedURL),
                  isAcceptedURL(parsed) else {
                continue
            }
            urls.append(parsed)

            if index < rawTitles.count {
                let cleanedTitle = rawTitles[index]
                    .components(separatedBy: .whitespacesAndNewlines)
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleanedTitle.isEmpty && cleanedTitle != parsed.absoluteString {
                    titledStrings.append("\(cleanedTitle)\n\(parsed.absoluteString)")
                }
            }
        }

        return (urls, titledStrings)
    }

    /// Parses HTML snippets to extract `<a ... href="http(s)://...">` URLs and optional link titles,
    /// ignoring unsafe schemes such as `javascript:` and `data:`.
    public static func extractFromHTML(_ html: String) -> (urls: [URL], titledStrings: [String]) {
        guard !html.isEmpty, let regex = htmlAnchorRegex else {
            return ([], [])
        }
        let nsHTML = html as NSString
        let fullRange = NSRange(location: 0, length: nsHTML.length)
        let matches = regex.matches(in: html, options: [], range: fullRange)

        var urls: [URL] = []
        var titledStrings: [String] = []

        for match in matches {
            let hrefRange: NSRange
            if match.range(at: 1).location != NSNotFound {
                hrefRange = match.range(at: 1)
            } else if match.range(at: 2).location != NSNotFound {
                hrefRange = match.range(at: 2)
            } else if match.range(at: 3).location != NSNotFound {
                hrefRange = match.range(at: 3)
            } else {
                continue
            }

            let rawHref = decodeHTMLEntities(nsHTML.substring(with: hrefRange))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawHref.isEmpty,
                  let parsed = URL(string: rawHref),
                  isSafeWebURL(parsed) else {
                continue
            }
            urls.append(parsed)

            let innerRange = match.range(at: 4)
            if innerRange.location != NSNotFound {
                let rawInner = nsHTML.substring(with: innerRange)
                let stripped = stripHTMLTags(from: rawInner)
                let cleanedTitle = decodeHTMLEntities(stripped)
                    .components(separatedBy: .whitespacesAndNewlines)
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleanedTitle.isEmpty
                    && cleanedTitle != parsed.absoluteString
                    && !cleanedTitle.lowercased().hasPrefix("http://")
                    && !cleanedTitle.lowercased().hasPrefix("https://") {
                    titledStrings.append("\(cleanedTitle)\n\(parsed.absoluteString)")
                }
            }
        }

        return (urls, titledStrings)
    }

    /// Extracts embedded `http(s)://` URLs from free-form share text (e.g. WeChat `「标题」https://...` or Bilibili `【标题】https://b23.tv/...`).
    public static func extractEmbeddedWebURLs(from text: String) -> [URL] {
        guard !text.isEmpty, let regex = embeddedURLRegex else { return [] }
        let nsText = text as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)
        let matches = regex.matches(in: text, options: [], range: fullRange)

        var result: [URL] = []
        var seen: Set<String> = []
        for match in matches {
            guard let range = Range(match.range, in: text) else { continue }
            let slice = String(text[range])
            let boundary = slice.firstIndex(where: { trailingCJKPunctuation.contains($0) }) ?? slice.endIndex
            let candidate = stripTrailingURLNoise(from: String(slice[..<boundary]))
            guard !candidate.isEmpty,
                  let url = URL(string: candidate),
                  isSafeWebURL(url) else {
                continue
            }
            if seen.insert(url.absoluteString).inserted {
                result.append(url)
            }
        }
        return result
    }

    @MainActor
    public static func extract(from pasteboard: NSPasteboard) -> (urls: [URL], strings: [String]) {
        var urls: [URL] = []
        var seenURLs: Set<String> = []
        var strings: [String] = []
        var seenStrings: Set<String> = []

        func appendURL(_ url: URL) {
            guard isAcceptedURL(url) else { return }
            let normalized: URL
            if url.isFileURL {
                normalized = ((url as NSURL).filePathURL ?? url).standardizedFileURL
            } else {
                normalized = url
            }
            let key = normalized.isFileURL ? normalized.path : normalized.absoluteString
            if seenURLs.insert(key).inserted {
                urls.append(normalized)
            }
        }

        func appendString(_ raw: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            if seenStrings.insert(trimmed).inserted {
                strings.append(trimmed)
            }
        }

        func appendPlainText(_ rawText: String) {
            appendString(rawText)
            for embedded in extractEmbeddedWebURLs(from: rawText) {
                appendURL(embedded)
            }
        }

        func appendHTML(_ html: String) {
            let extracted = extractFromHTML(html)
            for url in extracted.urls {
                appendURL(url)
            }
            for titled in extracted.titledStrings {
                appendString(titled)
            }
        }

        func appendWebURLsWithTitles(_ plist: Any) {
            let extracted = extractFromWebURLsWithTitlesPropertyList(plist)
            for url in extracted.urls {
                appendURL(url)
            }
            for titled in extracted.titledStrings {
                appendString(titled)
            }
        }

        func appendRawURLString(_ raw: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            if let parsed = URL(string: trimmed), isAcceptedURL(parsed) {
                appendURL(parsed)
                return
            }
            for embedded in extractEmbeddedWebURLs(from: trimmed) {
                appendURL(embedded)
            }
        }

        // 1. Browser drag payload: WebURLsWithTitlesPboardType (Chrome / Arc / Safari)
        if pasteboard.types?.contains(webURLsWithTitlesType) == true,
           let plist = pasteboard.propertyList(forType: webURLsWithTitlesType) {
            appendWebURLsWithTitles(plist)
        }

        // 2. Native NSURL objects + legacy NSFilenamesPboardType fallback
        if let readURLs = pasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL] {
            for url in readURLs {
                appendURL(url)
            }
        }
        if let legacyPaths = pasteboard.propertyList(forType: legacyFilenamesType) as? [String] {
            for path in legacyPaths where !path.isEmpty {
                appendURL(URL(fileURLWithPath: path))
            }
        }

        // 3. Per-item pasteboard representations
        let publicURLNameType = NSPasteboard.PasteboardType("public.url-name")
        for item in pasteboard.pasteboardItems ?? [] {
            if let rawFile = item.string(forType: .fileURL),
               let fileURL = URL(string: rawFile)?.standardizedFileURL,
               fileURL.isFileURL {
                appendURL(fileURL)
            }
            var itemWebURL: URL?
            if let rawURL = item.string(forType: .URL) {
                appendRawURLString(rawURL)
                if let parsed = URL(string: rawURL.trimmingCharacters(in: .whitespacesAndNewlines)),
                   isSafeWebURL(parsed) {
                    itemWebURL = parsed
                }
            }
            if let rawPublicURL = item.string(forType: publicURLType) {
                appendRawURLString(rawPublicURL)
                if itemWebURL == nil,
                   let parsed = URL(string: rawPublicURL.trimmingCharacters(in: .whitespacesAndNewlines)),
                   isSafeWebURL(parsed) {
                    itemWebURL = parsed
                }
            }
            if let url = itemWebURL,
               let urlName = item.string(forType: publicURLNameType)?
                .components(separatedBy: .whitespacesAndNewlines)
                .filter({ !$0.isEmpty })
                .joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines),
               !urlName.isEmpty,
               urlName != url.absoluteString {
                appendString("\(urlName)\n\(url.absoluteString)")
            }
            if let rawHTML = item.string(forType: .html) {
                appendHTML(rawHTML)
            } else if let htmlData = item.data(forType: .html),
                      let decodedHTML = String(data: htmlData, encoding: .utf8) {
                appendHTML(decodedHTML)
            }
            if let rawText = item.string(forType: .string) {
                appendPlainText(rawText)
            }
            if let rawUTF8 = item.string(forType: publicUTF8PlainTextType) {
                appendPlainText(rawUTF8)
            }
        }

        // 4. Pasteboard-level fallbacks (HTML, public.url, plain text strings)
        if let rawPublicURL = pasteboard.string(forType: publicURLType) {
            appendRawURLString(rawPublicURL)
        }
        if let rawHTML = pasteboard.string(forType: .html) {
            appendHTML(rawHTML)
        } else if let htmlData = pasteboard.data(forType: .html),
                  let decodedHTML = String(data: htmlData, encoding: .utf8) {
            appendHTML(decodedHTML)
        }
        if let rawUTF8 = pasteboard.string(forType: publicUTF8PlainTextType) {
            appendPlainText(rawUTF8)
        }
        if let readStrings = pasteboard.readObjects(forClasses: [NSString.self], options: nil) as? [String] {
            for text in readStrings {
                appendPlainText(text)
            }
        }

        return (urls, strings)
    }

    private static func isSafeWebURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host,
              !host.isEmpty else {
            return false
        }
        return true
    }

    private static func isAcceptedURL(_ url: URL) -> Bool {
        if url.isFileURL {
            return true
        }
        guard let scheme = url.scheme?.lowercased(),
              !disallowedSchemes.contains(scheme) else {
            return false
        }
        if scheme == "http" || scheme == "https" {
            return url.host?.isEmpty == false
        }
        return !scheme.isEmpty
    }

    private static func stripHTMLTags(from raw: String) -> String {
        guard let regex = htmlTagStripRegex else { return raw }
        let range = NSRange(location: 0, length: (raw as NSString).length)
        return regex.stringByReplacingMatches(in: raw, options: [], range: range, withTemplate: " ")
    }

    private static func decodeHTMLEntities(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&nbsp;", with: " ")
    }

    private static func stripTrailingURLNoise(from raw: String) -> String {
        var result = raw
        while let last = result.last {
            if trailingStripCharacters.contains(last) {
                result.removeLast()
                continue
            }
            if last == ")" {
                let opens = result.filter { $0 == "(" }.count
                let closes = result.filter { $0 == ")" }.count
                if closes > opens {
                    result.removeLast()
                    continue
                }
            }
            if last == "]" {
                let opens = result.filter { $0 == "[" }.count
                let closes = result.filter { $0 == "]" }.count
                if closes > opens {
                    result.removeLast()
                    continue
                }
            }
            if last == "," || last == ";" {
                result.removeLast()
                continue
            }
            break
        }
        return result
    }
}

/// Content that temporarily expands an edge sensor while the same AppKit drag stays active.
@MainActor
public protocol EdgeHoverDropSurface: AnyObject {
    var view: NSView { get }
    var size: CGSize { get }
    /// Points are in the surface's top-left coordinate space.
    func updateDrag(at point: CGPoint) -> Bool
    func performDrop(_ pasteboard: NSPasteboard, at point: CGPoint) -> Bool
}

/// Adaptive per-side or legacy 3-edge (`left`, `right`, `top`) transparent hover & drag-to-pin sensor
/// with zero polling timers.
@MainActor
public final class EdgeHoverSensor {
    public let fixedSide: EdgeDockSide?

    public var onDragHoverEdge: (@MainActor (EdgeDockSide) -> Void)? {
        didSet { updateVisibility() }
    }

    public var onDragExitEdge: (@MainActor (EdgeDockSide) -> Void)?

    public var onPresentDragSurface: (@MainActor (NSPasteboard) -> (any EdgeHoverDropSurface)?)? {
        didSet { updateGeometry() }
    }

    public var onDropURLsOrStrings: (@MainActor (EdgeDockSide, [URL], [String]) -> Bool)? {
        didSet { updateVisibility() }
    }

    public var onHoverPointerMoved: (@MainActor (EdgeDockSide, CGPoint, Bool) -> Void)?

    public var activeSide: EdgeDockSide {
        fixedSide ?? preferences?.dockSide ?? .right
    }

    private var panel: NSPanel?
    private var trackingView: EdgeSensorTrackingView?
    private var stateMachine = EdgeDwellStateMachine()
    private var dwellTask: Task<Void, Never>?
    private var preferences: EdgeDeckPreferences?
    private var onTrigger: (@MainActor () -> Void)?
    private var cancellables: Set<AnyCancellable> = []
    private var screenObserver: NSObjectProtocol?
    private var routedSensorFrame: CGRect?
    private var routedDisplayID: String?

    public init(side: EdgeDockSide? = nil) {
        self.fixedSide = side
    }

    public func start(
        preferences: EdgeDeckPreferences,
        onTrigger: @escaping @MainActor () -> Void,
        onDragHoverEdge: (@MainActor (EdgeDockSide) -> Void)? = nil,
        onDropURLsOrStrings: (@MainActor (EdgeDockSide, [URL], [String]) -> Bool)? = nil,
        onHoverPointerMoved: (@MainActor (EdgeDockSide, CGPoint, Bool) -> Void)? = nil
    ) {
        let resolvedDragHover = onDragHoverEdge ?? self.onDragHoverEdge
        let resolvedDragExit = self.onDragExitEdge
        let resolvedDrop = onDropURLsOrStrings ?? self.onDropURLsOrStrings
        let resolvedHoverPointerMoved = onHoverPointerMoved ?? self.onHoverPointerMoved

        stop()

        self.preferences = preferences
        self.onTrigger = onTrigger
        self.onDragHoverEdge = resolvedDragHover
        self.onDragExitEdge = resolvedDragExit
        self.onDropURLsOrStrings = resolvedDrop
        self.onHoverPointerMoved = resolvedHoverPointerMoved
        self.stateMachine = EdgeDwellStateMachine(isPaused: false)

        EdgeDisplayTopologyManager.shared.refresh()
        updateGeometry()

        preferences.$dockSide
            .combineLatest(preferences.$sideConfigs, preferences.$displayBindings)
            .dropFirst()
            .sink { [weak self] _, _, _ in
                Task { @MainActor [weak self] in self?.updateGeometry() }
            }
            .store(in: &cancellables)
        preferences.$ambientEdgeIndicator
            .combineLatest(preferences.$venomEdgeEnabled)
            .dropFirst()
            .sink { [weak self] _, _ in
                Task { @MainActor [weak self] in self?.updateGeometry() }
            }
            .store(in: &cancellables)

        screenObserver = NotificationCenter.default.addObserver(
            forName: EdgeDisplayTopologyManager.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.updateGeometry()
            }
        }
    }

    public func stop() {
        cancelDwellTask()
        cancellables.removeAll()
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }
        panel?.orderOut(nil)
        panel = nil
        trackingView = nil
        routedSensorFrame = nil
        routedDisplayID = nil
        preferences = nil
        onTrigger = nil
        stateMachine = EdgeDwellStateMachine()
    }

    public func setPaused(_ paused: Bool) {
        let action = stateMachine.setPaused(paused)
        if action == .cancelDwell {
            cancelDwellTask()
        }
        if canPresentDragSurface {
            updateGeometry()
        } else {
            updateVisibility()
        }
    }

    public func updateGeometry() {
        guard let preferences else { return }
        let side = activeSide
        let showAmbient = preferences.ambientEdgeIndicator && isHoverTriggerEnabled && !stateMachine.isPaused
        let thickness: CGFloat = (preferences.venomEdgeEnabled && isHoverTriggerEnabled)
            ? 5 : ((showAmbient || acceptsEdgeDrag) ? 4 : 3)
        let placement = EdgeDisplayTopologyManager.shared.placement(for: side, preferences: preferences)
        let newFrame = isSideEnabled ? placement?.sensorFrame(thickness: thickness) : nil
        if newFrame != routedSensorFrame || placement?.display.id != routedDisplayID || newFrame == nil {
            cancelDwellTask()
            if stateMachine.isPointerInside {
                _ = stateMachine.pointerExited()
                onHoverPointerMoved?(side, NSEvent.mouseLocation, false)
            }
            trackingView?.removeDragSurface()
            routedSensorFrame = newFrame
            routedDisplayID = placement?.display.id
        }
        guard let frame = newFrame else {
            panel?.orderOut(nil)
            return
        }
        if !canPresentDragSurface { trackingView?.removeDragSurface() }
        guard trackingView?.dragSurface == nil else { return }
        ensurePanel()
        if panel?.frame != frame { panel?.setFrame(frame, display: true) }
        trackingView?.configure(side: side, showAmbientIndicator: showAmbient)
        updateVisibility()
    }

    /// Registered drag types on the sensor strip (for testing and diagnostics).
    public var registeredDraggedTypes: [NSPasteboard.PasteboardType] {
        trackingView?.registeredDraggedTypes ?? EdgePasteboardDropExtractor.supportedTypes
    }

    private var isSideEnabled: Bool {
        guard let preferences else { return false }
        if let fixedSide {
            return preferences.config(for: fixedSide).enabled
        }
        return true
    }

    private var isHoverTriggerEnabled: Bool {
        guard let preferences else { return false }
        if let fixedSide {
            let cfg = preferences.config(for: fixedSide)
            return cfg.enabled && cfg.edgeTriggerEnabled
        }
        return preferences.edgeTriggerEnabled
    }

    private var acceptsEdgeDrag: Bool {
        onDragHoverEdge != nil || onDropURLsOrStrings != nil
    }

    private var canPresentDragSurface: Bool {
        isSideEnabled && activeSide == .left && preferences?.config(for: .left).role == .workspaceDock
            && onPresentDragSurface != nil
    }

    private func updateVisibility() {
        guard let panel else { return }
        if routedSensorFrame != nil && (canPresentDragSurface || (isSideEnabled && !stateMachine.isPaused && (isHoverTriggerEnabled || acceptsEdgeDrag))) {
            panel.orderFrontRegardless()
        } else {
            cancelDwellTask()
            if stateMachine.isPointerInside {
                _ = stateMachine.pointerExited()
                onHoverPointerMoved?(activeSide, NSEvent.mouseLocation, false)
            }
            panel.orderOut(nil)
        }
    }

    private func ensurePanel() {
        guard panel == nil else { return }
        let sensorPanel = NSPanel(
            contentRect: CGRect(x: 0, y: 0, width: 4, height: 120),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        sensorPanel.level = .statusBar
        sensorPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        sensorPanel.isOpaque = false
        sensorPanel.backgroundColor = .clear
        sensorPanel.hasShadow = false
        sensorPanel.hidesOnDeactivate = false
        sensorPanel.ignoresMouseEvents = false

        let view = EdgeSensorTrackingView(
            onEnter: { [weak self] point in self?.handlePointerEntered(at: point) },
            onMoved: { [weak self] point in self?.handlePointerMoved(at: point) },
            onExit: { [weak self] point in self?.handlePointerExited(at: point) },
            onDragHover: { [weak self] info in self?.handleDragHoverEntered(info) ?? false },
            onDragExit: { [weak self] in self?.handleDragHoverExited() },
            onDropPayload: { [weak self] urls, strings in
                self?.handleDropPayload(urls: urls, strings: strings) ?? false
            }
        )
        sensorPanel.contentView = view
        self.panel = sensorPanel
        self.trackingView = view
    }

    private func handlePointerEntered(at screenPoint: CGPoint) {
        guard let preferences, routedSensorFrame?.contains(screenPoint) == true, isHoverTriggerEnabled, !stateMachine.isPaused,
              trackingView?.dragSurface == nil else { return }
        onHoverPointerMoved?(activeSide, screenPoint, true)
        switch stateMachine.pointerEntered(delayMs: preferences.edgeTriggerDwellMs) {
        case let .scheduleDwell(generation, delayMs):
            cancelDwellTask()
            dwellTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(delayMs))
                guard !Task.isCancelled, let self else { return }
                guard self.isHoverTriggerEnabled, self.routedSensorFrame?.contains(NSEvent.mouseLocation) == true else { return }
                if self.stateMachine.dwellCompleted(generation: generation) == .fire {
                    self.onTrigger?()
                }
            }
        case .cancelDwell:
            cancelDwellTask()
        case .none, .fire:
            break
        }
    }

    private func handlePointerMoved(at screenPoint: CGPoint) {
        guard routedSensorFrame?.contains(screenPoint) == true, isHoverTriggerEnabled, !stateMachine.isPaused, trackingView?.dragSurface == nil else { return }
        onHoverPointerMoved?(activeSide, screenPoint, true)
    }

    private func handlePointerExited(at screenPoint: CGPoint) {
        onHoverPointerMoved?(activeSide, screenPoint, false)
        if stateMachine.pointerExited() == .cancelDwell {
            cancelDwellTask()
        }
    }

    private func handleDragHoverEntered(_ info: any NSDraggingInfo) -> Bool {
        guard isSideEnabled, routedSensorFrame != nil else { return false }
        cancelDwellTask()
        if canPresentDragSurface, info.draggingSourceOperationMask.contains(.copy),
           let panel, let trackingView, let screen = targetScreen(),
           let surface = onPresentDragSurface?(info.draggingPasteboard) {
            let origin = panel.convertPoint(toScreen: info.draggingLocation)
            let available = screen.visibleFrame
            let size = surface.size
            let bottom = max(available.minY, min(origin.y - size.height / 2, available.maxY - size.height))
            trackingView.installDragSurface(surface)
            panel.setFrame(CGRect(x: available.minX, y: bottom, width: size.width, height: size.height), display: true)
            return true
        }

        guard !stateMachine.isPaused else { return false }
        onDragHoverEdge?(activeSide)
        return true
    }

    private func handleDragHoverExited() {
        if trackingView?.dragSurface != nil {
            trackingView?.removeDragSurface()
            updateGeometry()
            return
        }
        onDragExitEdge?(activeSide)
    }

    private func handleDropPayload(urls: [URL], strings: [String]) -> Bool {
        guard isSideEnabled, routedSensorFrame != nil else { return false }
        return onDropURLsOrStrings?(activeSide, urls, strings) ?? false
    }

    private func cancelDwellTask() {
        dwellTask?.cancel()
        dwellTask = nil
    }

    private func targetScreen() -> NSScreen? {
        EdgeDisplayTopologyManager.shared.screen(for: activeSide, preferences: preferences)
    }
}

/// Transparent view tracking edge hover entry/exit via `NSTrackingArea`, accepting edge drag-to-pin drops
/// via `NSDraggingDestination`, and drawing an optional subtle edge pill.
@MainActor
private final class EdgeSensorTrackingView: NSView {
    private let onEnter: @MainActor (CGPoint) -> Void
    private let onMoved: @MainActor (CGPoint) -> Void
    private let onExit: @MainActor (CGPoint) -> Void
    private let onDragHover: @MainActor (any NSDraggingInfo) -> Bool
    private let onDragExit: @MainActor () -> Void
    private let onDropPayload: @MainActor ([URL], [String]) -> Bool

    private var trackingAreaRef: NSTrackingArea?
    private var side: EdgeDockSide = .right
    private var showAmbientIndicator: Bool = true
    private var isHovered: Bool = false
    private var isDragHovered: Bool = false
    private(set) var dragSurface: (any EdgeHoverDropSurface)?

    init(
        onEnter: @escaping @MainActor (CGPoint) -> Void,
        onMoved: @escaping @MainActor (CGPoint) -> Void,
        onExit: @escaping @MainActor (CGPoint) -> Void,
        onDragHover: @escaping @MainActor (any NSDraggingInfo) -> Bool,
        onDragExit: @escaping @MainActor () -> Void,
        onDropPayload: @escaping @MainActor ([URL], [String]) -> Bool
    ) {
        self.onEnter = onEnter
        self.onMoved = onMoved
        self.onExit = onExit
        self.onDragHover = onDragHover
        self.onDragExit = onDragExit
        self.onDropPayload = onDropPayload
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        registerForDraggedTypes(EdgePasteboardDropExtractor.supportedTypes)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(side: EdgeDockSide, showAmbientIndicator: Bool) {
        self.side = side
        self.showAmbientIndicator = showAmbientIndicator
        needsDisplay = true
    }

    func installDragSurface(_ surface: any EdgeHoverDropSurface) {
        removeDragSurface()
        dragSurface = surface
        surface.view.frame = bounds
        surface.view.autoresizingMask = [.width, .height]
        addSubview(surface.view)
        needsDisplay = true
    }

    func removeDragSurface() {
        guard let dragSurface else { return }
        dragSurface.view.removeFromSuperview()
        isDragHovered = false
        self.dragSurface = nil
        needsDisplay = true
    }

    private func dragPoint(_ info: any NSDraggingInfo) -> CGPoint {
        let point = convert(info.draggingLocation, from: nil)
        return isFlipped ? point : CGPoint(x: point.x, y: bounds.height - point.y)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
        onEnter(NSEvent.mouseLocation)
    }

    override func mouseMoved(with event: NSEvent) {
        guard isHovered else { return }
        onMoved(NSEvent.mouseLocation)
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
        onExit(NSEvent.mouseLocation)
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard EdgePasteboardDropExtractor.canAccept(sender.draggingPasteboard) else {
            return []
        }
        if dragSurface != nil { return draggingUpdated(sender) }
        isDragHovered = onDragHover(sender)
        needsDisplay = true
        // The initial pointer is on the thin entrance, before it has reached an action.
        return isDragHovered && dragSurface == nil ? .copy : []
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if let dragSurface {
            let hitsAction = dragSurface.updateDrag(at: dragPoint(sender))
            return hitsAction && sender.draggingSourceOperationMask.contains(.copy) ? .copy : []
        }
        return isDragHovered && EdgePasteboardDropExtractor.canAccept(sender.draggingPasteboard) ? .copy : []
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        isDragHovered = false
        needsDisplay = true
        onDragExit()
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        if let dragSurface {
            let acceptsDrop = sender.draggingSourceOperationMask.contains(.copy) && dragSurface.updateDrag(at: dragPoint(sender))
            if !acceptsDrop { draggingExited(sender) }
            return acceptsDrop
        }
        return isDragHovered && EdgePasteboardDropExtractor.canAccept(sender.draggingPasteboard)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        isDragHovered = false
        needsDisplay = true
        if let dragSurface {
            let accepted = dragSurface.performDrop(sender.draggingPasteboard, at: dragPoint(sender))
            onDragExit()
            return accepted
        }
        let payload = EdgePasteboardDropExtractor.extract(from: sender.draggingPasteboard)
        guard !payload.urls.isEmpty || !payload.strings.isEmpty else {
            return false
        }
        return onDropPayload(payload.urls, payload.strings)
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        if dragSurface != nil { draggingExited(sender) }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.clear.setFill()
        dirtyRect.fill()

        guard dragSurface == nil, showAmbientIndicator || isDragHovered else { return }

        let active = isHovered || isDragHovered
        let thickness: CGFloat = isDragHovered ? 3 : 2
        let pillRect: NSRect
        switch side {
        case .left:
            let pillHeight = min(isDragHovered ? 96 : 68, max(28, bounds.height * 0.12))
            pillRect = NSRect(x: 1, y: bounds.midY - pillHeight / 2, width: thickness, height: pillHeight)
        case .right:
            let pillHeight = min(isDragHovered ? 96 : 68, max(28, bounds.height * 0.12))
            pillRect = NSRect(x: max(0, bounds.maxX - thickness - 1), y: bounds.midY - pillHeight / 2, width: thickness, height: pillHeight)
        case .top:
            let pillWidth = min(isDragHovered ? 104 : 76, max(32, bounds.width * 0.10))
            pillRect = NSRect(x: bounds.midX - pillWidth / 2, y: max(0, bounds.maxY - thickness - 1), width: pillWidth, height: thickness)
        }

        let alpha: CGFloat = isDragHovered ? 0.92 : (isHovered ? 0.75 : 0.32)
        let color = active ? NSColor.controlAccentColor.withAlphaComponent(alpha) : NSColor.labelColor.withAlphaComponent(alpha)
        color.setFill()
        NSBezierPath(roundedRect: pillRect, xRadius: thickness / 2, yRadius: thickness / 2).fill()
    }
}
