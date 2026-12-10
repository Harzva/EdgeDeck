import AppKit
import Combine
import CoreGraphics
import Foundation
import UniformTypeIdentifiers

/// Cheap, non-blocking descriptor of an active drag payload computed on `draggingEntered`
/// without triggering delayed file-promise delivery.
public struct EdgeDropPayloadDescriptor: Equatable, Sendable {
    public let urls: [URL]
    public let strings: [String]
    public let hasRawImageData: Bool
    public let hasFilePromises: Bool
    public let promisedFileTypes: [String]
    public let hasHTMLData: Bool
    public let hasAIAgentTargets: Bool

    public init(
        urls: [URL] = [],
        strings: [String] = [],
        hasRawImageData: Bool = false,
        hasFilePromises: Bool = false,
        promisedFileTypes: [String] = [],
        hasHTMLData: Bool = false,
        hasAIAgentTargets: Bool = true
    ) {
        self.urls = urls
        self.strings = strings
        self.hasRawImageData = hasRawImageData
        self.hasFilePromises = hasFilePromises
        self.promisedFileTypes = promisedFileTypes
        self.hasHTMLData = hasHTMLData
        self.hasAIAgentTargets = hasAIAgentTargets
    }

    public var fileURLs: [URL] {
        urls.filter(\.isFileURL)
    }

    public var webURLs: [URL] {
        urls.filter { EdgeDropDestination.isWebURL($0) }
    }

    public var trimmedStrings: [String] {
        strings
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    public var hasAnyContent: Bool {
        !urls.isEmpty
            || !trimmedStrings.isEmpty
            || hasRawImageData
            || hasFilePromises
            || hasHTMLData
    }

    public var hasLocalFileOrPromise: Bool {
        if !fileURLs.isEmpty || hasFilePromises || hasRawImageData {
            return true
        }
        let nonWebStrings = trimmedStrings.filter { !EdgeDropDestination.isWebString($0) }
        if !nonWebStrings.isEmpty {
            if !EdgeLocalPathExtractor.extractExistingPaths(from: nonWebStrings).isEmpty {
                return true
            }
            if nonWebStrings.contains(where: { EdgeDropDestination.parseFileURL(from: $0) != nil }) {
                return true
            }
        }
        return false
    }

    public var hasOnlyImagePayloads: Bool {
        if !urls.isEmpty {
            return urls.allSatisfy { EdgeDropDestination.isImageFileURL($0) }
        }
        if hasFilePromises && !promisedFileTypes.isEmpty {
            return promisedFileTypes.allSatisfy { Self.isImageUTIOrExtension($0) }
        }
        if hasRawImageData && trimmedStrings.isEmpty && !hasHTMLData {
            return true
        }
        return false
    }

    /// Performs a fast, non-blocking pasteboard type sniff suitable for `draggingEntered(_:)`.
    @MainActor
    public static func fromPasteboard(
        _ pasteboard: NSPasteboard,
        hasAIAgentTargets: Bool = true
    ) -> EdgeDropPayloadDescriptor {
        let extracted = EdgePasteboardDropExtractor.extract(from: pasteboard)
        var urls = extracted.urls
        var seenFilePaths = Set(urls.filter(\.isFileURL).map(\.path))

        if let legacyPaths = pasteboard.propertyList(forType: EdgePasteboardDropExtractor.legacyFilenamesType) as? [String] {
            for path in legacyPaths where !path.isEmpty {
                let url = URL(fileURLWithPath: path).standardizedFileURL
                if seenFilePaths.insert(url.path).inserted {
                    urls.append(url)
                }
            }
        }

        let promisedTypes = NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }
        let hasPromiseMarker = pasteboard.availableType(from: promisedTypes) != nil
        var discoveredPromiseTypes: [String] = []
        if hasPromiseMarker,
           let receivers = pasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self], options: nil) as? [NSFilePromiseReceiver] {
            for receiver in receivers {
                discoveredPromiseTypes.append(contentsOf: receiver.fileTypes)
            }
        }

        let imageTypes: [NSPasteboard.PasteboardType] = [
            .png,
            .tiff,
            EdgePasteboardDropExtractor.publicJPEGType,
            EdgePasteboardDropExtractor.publicHEICType,
            EdgePasteboardDropExtractor.webpType,
            EdgePasteboardDropExtractor.gifType,
            EdgePasteboardDropExtractor.publicImageType,
        ]
        let hasRawImage = pasteboard.availableType(from: imageTypes) != nil
        let hasHTML = pasteboard.availableType(from: [.html]) != nil

        return EdgeDropPayloadDescriptor(
            urls: urls,
            strings: extracted.strings,
            hasRawImageData: hasRawImage,
            hasFilePromises: hasPromiseMarker,
            promisedFileTypes: discoveredPromiseTypes,
            hasHTMLData: hasHTML,
            hasAIAgentTargets: hasAIAgentTargets
        )
    }

    internal static func isImageUTIOrExtension(_ raw: String) -> Bool {
        let lowered = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if EdgeAppDropStaging.isImageExtension(lowered) {
            return true
        }
        if let utType = UTType(lowered) {
            return utType.conforms(to: .image)
        }
        if let utType = UTType(filenameExtension: lowered) {
            return utType.conforms(to: .image)
        }
        return lowered.contains("image") || lowered.hasPrefix("public.png") || lowered.hasPrefix("public.jpeg")
    }

    internal static func isWorkbenchPromisedType(_ raw: String) -> Bool {
        let lowered = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lowered == "html" || lowered == "htm" || lowered == "webloc" || lowered == "public.html" {
            return true
        }
        if let utType = UTType(lowered) {
            if utType.conforms(to: .html) || utType.conforms(to: .url) {
                return true
            }
            if utType.conforms(to: .image) || utType.conforms(to: .movie) || utType.conforms(to: .audio) {
                return false
            }
            // Generic data/content promises (e.g. WeChat opaque promise before filename is resolved) remain compatible.
            return utType == .data || utType == .item || utType == .content
        }
        return !isImageUTIOrExtension(lowered)
    }
}

/// User-selectable drop destinations surfaced by the Left Dock 0ms drop overlay.
///
/// Lifecycle separation:
/// - Default safe drop on the 80%+ main canvas is `.staging`（「中转架」）.
/// - The 3 compact explicit override slots are `.workbench`（「固定工作台」）, `.files`（「存入文件」）, `.aiApp`（「直传 AI」）.
public enum EdgeDropDestination: String, CaseIterable, Identifiable, Codable, Sendable {
    case staging
    case workbench
    case files
    case aiApp

    /// Backward-compatibility alias for the former `.screenshots` destination (now unified into `.staging` / 「中转架」).
    public static let screenshots: EdgeDropDestination = .staging

    /// Safe default drop zone used whenever the user releases over the main canvas without selecting an explicit override slot.
    public static let defaultDestination: EdgeDropDestination = .staging

    /// The 3 explicit override slots surfaced in the top/edge chooser strip.
    public static let explicitOverrideSlots: [EdgeDropDestination] = [.workbench, .files, .aiApp]

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .staging: return "中转架"
        case .workbench: return "固定工作台"
        case .files: return "存入文件"
        case .aiApp: return "直传 AI"
        }
    }

    public var shortDisplayName: String {
        switch self {
        case .staging: return "中转架"
        case .workbench: return "工作台"
        case .files: return "文件"
        case .aiApp: return "直传 AI"
        }
    }

    public var subtitle: String {
        switch self {
        case .staging: return "随手暂存 · 随时拖出"
        case .workbench: return "永久固定到工作台"
        case .files: return "存入文件快捷区"
        case .aiApp: return "直传到已固定 AI 应用"
        }
    }

    public var symbolName: String {
        switch self {
        case .staging: return "tray.and.arrow.down"
        case .workbench: return "pin"
        case .files: return "folder"
        case .aiApp: return "sparkles"
        }
    }

    /// Corresponding `EdgeDeckPreferences.lastSelectedDockTabRaw` value for this destination.
    public var dockTabRawValue: String {
        switch self {
        case .staging: return "screenshots"
        case .workbench: return "web"
        case .files: return "files"
        case .aiApp: return "apps"
        }
    }

    /// Returns `true` when this destination accepts `payload`. Incompatible explicit slots gray out cleanly in the UI.
    public func isCompatible(with payload: EdgeDropPayloadDescriptor) -> Bool {
        incompatibilityReason(for: payload) == nil
    }

    /// Returns a concise localized explanation when `payload` cannot be routed to this destination, or `nil` when compatible.
    public func incompatibilityReason(for payload: EdgeDropPayloadDescriptor) -> String? {
        switch self {
        case .staging:
            // Universal safe catch-all for images, HTML, files, promises, web URLs, and text snippets.
            return nil

        case .workbench:
            if !payload.urls.isEmpty {
                let hasWorkbenchTarget = payload.urls.contains { Self.isWebURL($0) || Self.isWorkbenchFileURL($0) }
                return hasWorkbenchTarget ? nil : "仅支持网页或 HTML 工作台"
            }
            if payload.hasFilePromises {
                if payload.promisedFileTypes.isEmpty {
                    return nil
                }
                let ok = payload.promisedFileTypes.contains { EdgeDropPayloadDescriptor.isWorkbenchPromisedType($0) }
                return ok ? nil : "图片请放入中转架或文件"
            }
            let trimmed = payload.trimmedStrings
            if !trimmed.isEmpty {
                if trimmed.contains(where: { Self.isWebString($0) }) {
                    return nil
                }
                let localPaths = EdgeLocalPathExtractor.extractExistingPaths(from: trimmed)
                if localPaths.contains(where: { Self.isWorkbenchFileURL($0.url) }) {
                    return nil
                }
                if trimmed.compactMap({ Self.parseFileURL(from: $0) }).contains(where: { Self.isWorkbenchFileURL($0) }) {
                    return nil
                }
                return "仅支持网页链接或 HTML 文件"
            }
            return "仅支持网页或 HTML 工作台"

        case .files:
            return payload.hasLocalFileOrPromise ? nil : "仅支持本地文件、文件夹或图片"

        case .aiApp:
            if !payload.hasAIAgentTargets {
                return "需先固定至少一个 AI 应用"
            }
            return payload.hasAnyContent ? nil : "无可直传的内容"
        }
    }

    /// Returns `true` when `url` is a regular local image file supported by the staging/screenshot shelf.
    public static func isImageFileURL(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        let standardized = url.standardizedFileURL
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: standardized.path, isDirectory: &isDir) {
            if isDir.boolValue { return false }
        } else if standardized.hasDirectoryPath {
            return false
        }
        let ext = standardized.pathExtension.lowercased()
        return EdgeScreenshotShelfStore.supportedExtensions.contains(ext)
            || EdgeAppDropStaging.isImageExtension(ext)
    }

    /// Returns `true` when `url` is a local `.html`/`.htm`/`.webloc` file or a folder containing `index.html`/`index.htm`.
    public static func isWorkbenchFileURL(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        let standardized = url.standardizedFileURL
        let fm = FileManager.default
        var isDir: ObjCBool = false
        let exists = fm.fileExists(atPath: standardized.path, isDirectory: &isDir)

        if exists && isDir.boolValue {
            let canonical = standardized.resolvingSymlinksInPath()
            if canonical.pathExtension.lowercased() == "app" {
                return false
            }
            for entryName in ["index.html", "index.htm"] {
                let candidate = canonical.appendingPathComponent(entryName, isDirectory: false)
                var entryIsDir: ObjCBool = false
                if fm.fileExists(atPath: candidate.path, isDirectory: &entryIsDir),
                   !entryIsDir.boolValue {
                    let resolvedEntry = candidate.resolvingSymlinksInPath()
                    if resolvedEntry.path.hasPrefix(canonical.path + "/") {
                        return true
                    }
                }
            }
            return false
        }

        if !exists && standardized.hasDirectoryPath {
            return false
        }

        let ext = standardized.pathExtension.lowercased()
        return ext == "html" || ext == "htm" || ext == "webloc"
    }

    /// Returns `true` when `url` is an `http` or `https` web URL.
    public static func isWebURL(_ url: URL) -> Bool {
        guard !url.isFileURL, let scheme = url.scheme?.lowercased() else {
            return false
        }
        return (scheme == "http" || scheme == "https") && !(url.host?.isEmpty ?? true)
    }

    /// Semantic classifier suggesting which explicit category best matches a dragged payload
    /// (used for subtle slot hints and path-extraction classification).
    ///
    /// Note: The coordinator's *default safe landing* when dropping on the main canvas is ALWAYS `.staging`.
    ///
    /// Rules:
    /// - Images only -> `.staging` (also equal to `.screenshots`)
    /// - `.html`/`.htm`/`.webloc` or `http(s)` web URLs -> `.workbench`
    /// - Folders containing `index.html` -> `.workbench`
    /// - Other local files/folders -> `.files`
    /// - Plain text / unknown snippets -> `.staging`
    public static func suggest(
        urls: [URL],
        strings: [String] = [],
        hasRawImageData: Bool = false
    ) -> EdgeDropDestination {
        if !urls.isEmpty {
            if urls.allSatisfy({ isImageFileURL($0) }) {
                return .staging
            }
            if urls.contains(where: { isWebURL($0) || isWorkbenchFileURL($0) }) {
                return .workbench
            }
            return .files
        }

        let trimmedStrings = strings
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        if !trimmedStrings.isEmpty {
            let hasAnyWebString = trimmedStrings.contains(where: { isWebString($0) })
            let extractedLocalPaths = EdgeLocalPathExtractor.extractExistingPaths(from: trimmedStrings)
            if !extractedLocalPaths.isEmpty && !hasAnyWebString {
                let localURLs = extractedLocalPaths.map(\.url)
                if localURLs.allSatisfy({ isImageFileURL($0) }) {
                    return .staging
                }
                if localURLs.contains(where: { isWorkbenchFileURL($0) }) {
                    return .workbench
                }
                return .files
            }

            var fileURLsFromStrings: [URL] = []
            var hasWebLink = false

            for raw in trimmedStrings {
                if let fileURL = parseFileURL(from: raw) {
                    fileURLsFromStrings.append(fileURL)
                } else if isWebString(raw) {
                    hasWebLink = true
                }
            }

            if !fileURLsFromStrings.isEmpty && fileURLsFromStrings.count == trimmedStrings.count {
                if fileURLsFromStrings.allSatisfy({ isImageFileURL($0) }) {
                    return .staging
                }
                if fileURLsFromStrings.contains(where: { isWorkbenchFileURL($0) }) {
                    return .workbench
                }
                return .files
            }

            if hasWebLink || fileURLsFromStrings.contains(where: { isWorkbenchFileURL($0) }) {
                return .workbench
            }

            if !fileURLsFromStrings.isEmpty {
                return .files
            }

            return .staging
        }

        return .staging
    }

    /// Builds a compact filename or item-count summary shown in the floating drop overlay.
    public static func dragSummaryLabel(
        urls: [URL],
        strings: [String] = [],
        hasRawImageData: Bool = false,
        hasFilePromises: Bool = false,
        hasHTMLData: Bool = false
    ) -> String? {
        if urls.count == 1, let first = urls.first {
            if first.isFileURL {
                return truncateLabel(first.standardizedFileURL.lastPathComponent)
            }
            let host = first.host ?? first.absoluteString
            return truncateLabel(host)
        }
        if urls.count > 1 {
            if urls.allSatisfy({ isImageFileURL($0) }) {
                return "\(urls.count) 张图片"
            }
            return "\(urls.count) 个项目"
        }

        let trimmedStrings = strings
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        let extractedLocalPaths = EdgeLocalPathExtractor.extractExistingPaths(from: trimmedStrings)
        if !extractedLocalPaths.isEmpty && !trimmedStrings.contains(where: { isWebString($0) }) {
            if extractedLocalPaths.count == 1, let only = extractedLocalPaths.first {
                return truncateLabel(only.displayName)
            }
            if extractedLocalPaths.allSatisfy({ isImageFileURL($0.url) }) {
                return "\(extractedLocalPaths.count) 张图片"
            }
            return "\(extractedLocalPaths.count) 个项目"
        }

        if trimmedStrings.count > 1 {
            return "\(trimmedStrings.count) 项内容"
        }
        if let first = trimmedStrings.first {
            if let fileURL = parseFileURL(from: first) {
                return truncateLabel(fileURL.standardizedFileURL.lastPathComponent)
            }
            if let extracted = EdgeWeChatLinkExtractor.extract(from: first) {
                if let title = extracted.title, !title.isEmpty {
                    return truncateLabel(title)
                }
                if let host = URL(string: extracted.urlString)?.host {
                    return truncateLabel(host)
                }
            }
            let firstLine = first.split(whereSeparator: \.isNewline).first.map(String.init) ?? first
            return truncateLabel(firstLine)
        }

        if hasFilePromises {
            return "拖入文件"
        }
        if hasHTMLData {
            return "HTML 片段"
        }
        if hasRawImageData {
            return "图片"
        }
        return nil
    }

    internal static func parseFileURL(from raw: String) -> URL? {
        if raw.lowercased().hasPrefix("file://"),
           let url = URL(string: raw),
           url.isFileURL {
            return url.standardizedFileURL
        }
        if raw.hasPrefix("/") || raw.hasPrefix("~/") {
            let expanded = (raw as NSString).expandingTildeInPath
            return URL(fileURLWithPath: expanded).standardizedFileURL
        }
        return nil
    }

    internal static func isWebString(_ raw: String) -> Bool {
        if let url = URL(string: raw), isWebURL(url) {
            return true
        }
        return EdgeWeChatLinkExtractor.extract(from: raw) != nil
    }

    private static func truncateLabel(_ raw: String, limit: Int = 32) -> String {
        let collapsed = raw
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard collapsed.count > limit else { return collapsed }
        return String(collapsed.prefix(max(1, limit - 1))) + "…"
    }
}

/// Real-time hit-testing and destination selection coordinator for the Left Dock's 0ms drop overlay.
///
/// Design invariants:
/// - Default safe drop is ALWAYS `.staging`（「中转架」）, preventing temporary files from polluting permanent 工作台.
/// - Explicit override slots (`.workbench`, `.files`, `.aiApp`) are gated by `isCompatible(with:)`.
/// - Moving the drag cursor off the override strip back onto the main canvas cleanly reverts selection to `.staging`.
@MainActor
public final class EdgeDropDestinationCoordinator: ObservableObject {
    @Published public var isDraggingOverDock: Bool = false
    @Published public var activePayload: EdgeDropPayloadDescriptor = .init()
    /// Always `.staging` as the safe default drop zone on the main canvas.
    @Published public var suggestedDestination: EdgeDropDestination = .staging
    /// Optional semantic hint indicating which explicit override slot matches the payload (if compatible).
    @Published public var recommendedOverrideDestination: EdgeDropDestination? = nil
    @Published public var selectedDestination: EdgeDropDestination? = nil
    @Published public var hoveredSlot: EdgeDropDestination? = nil
    @Published public var activeDragLabel: String? = nil
    @Published public var isHoveringChooserStrip: Bool = false
    @Published public private(set) var lastCompletedDropDestination: EdgeDropDestination? = nil
    @Published public private(set) var lastCompletedDropNonce: Int = 0

    /// When `true` (default), leaving the override slot strip back onto the main canvas reverts `selectedDestination` to `nil` (`.staging`).
    public var clearSelectionWhenLeavingSlots: Bool = true

    /// Invoked immediately when hovering a compatible destination slot changes the active destination.
    public var onDestinationSelected: (@MainActor (EdgeDropDestination) -> Void)?

    /// Effective destination combining explicit compatible user choice (if any) with the safe `.staging` default.
    public var effectiveDestination: EdgeDropDestination {
        if let selected = selectedDestination, selected.isCompatible(with: activePayload) {
            return selected
        }
        return .staging
    }

    private var destinationFrames: [EdgeDropDestination: CGRect] = [:]

    public init(onDestinationSelected: (@MainActor (EdgeDropDestination) -> Void)? = nil) {
        self.onDestinationSelected = onDestinationSelected
    }

    /// Returns whether `destination` is compatible with the current drag payload.
    public func isCompatible(_ destination: EdgeDropDestination) -> Bool {
        destination.isCompatible(with: activePayload)
    }

    /// Returns an incompatibility hint if `destination` should be dimmed/disabled for the current drag payload.
    public func incompatibilityReason(for destination: EdgeDropDestination) -> String? {
        destination.incompatibilityReason(for: activePayload)
    }

    /// Synchronizes destination chip/canvas frames measured in dock top-left coordinate space.
    public func syncDestinationFrames(_ frames: [EdgeDropDestination: CGRect]) {
        destinationFrames = frames.filter { $0.value.width > 4 && $0.value.height > 4 }
    }

    /// Starts (or refreshes metadata for) an active drag session over the dock using a full payload descriptor.
    public func beginDrag(payload: EdgeDropPayloadDescriptor) {
        activePayload = payload

        let semantic = EdgeDropDestination.suggest(
            urls: payload.urls,
            strings: payload.strings,
            hasRawImageData: payload.hasRawImageData
        )
        let recommended: EdgeDropDestination? = (semantic != .staging && semantic.isCompatible(with: payload))
            ? semantic
            : nil

        let label = EdgeDropDestination.dragSummaryLabel(
            urls: payload.urls,
            strings: payload.strings,
            hasRawImageData: payload.hasRawImageData,
            hasFilePromises: payload.hasFilePromises,
            hasHTMLData: payload.hasHTMLData
        )

        if suggestedDestination != .staging {
            suggestedDestination = .staging
        }
        if recommendedOverrideDestination != recommended {
            recommendedOverrideDestination = recommended
        }
        if activeDragLabel != label {
            activeDragLabel = label
        }
        if let selected = selectedDestination, !selected.isCompatible(with: payload) {
            selectedDestination = nil
        }
        if !isDraggingOverDock {
            selectedDestination = nil
            hoveredSlot = nil
            isHoveringChooserStrip = false
            isDraggingOverDock = true
        }
    }

    /// Convenience overload for starting/refreshing a drag session from raw URLs/strings/flags.
    public func beginDrag(
        urls: [URL],
        strings: [String] = [],
        hasRawImageData: Bool = false,
        hasFilePromises: Bool = false,
        promisedFileTypes: [String] = [],
        hasHTMLData: Bool = false,
        hasAIAgentTargets: Bool = true
    ) {
        beginDrag(
            payload: EdgeDropPayloadDescriptor(
                urls: urls,
                strings: strings,
                hasRawImageData: hasRawImageData,
                hasFilePromises: hasFilePromises,
                promisedFileTypes: promisedFileTypes,
                hasHTMLData: hasHTMLData,
                hasAIAgentTargets: hasAIAgentTargets
            )
        )
    }

    /// Hit-tests `point` (dock top-left coordinate space) against registered explicit override slot frames.
    /// - Hovering a compatible override slot selects it immediately.
    /// - Hovering an incompatible override slot leaves selection on safe default `.staging`.
    /// - Moving back onto the main canvas (outside explicit slots) reverts to `.staging` when `clearSelectionWhenLeavingSlots == true`.
    @discardableResult
    public func updateDragLocation(_ point: CGPoint?) -> EdgeDropDestination? {
        guard let point else {
            if isHoveringChooserStrip { isHoveringChooserStrip = false }
            if hoveredSlot != nil { hoveredSlot = nil }
            return nil
        }

        // 1. Check the 3 explicit override slots first.
        for slot in EdgeDropDestination.explicitOverrideSlots {
            if let frame = destinationFrames[slot], frame.contains(point) {
                if !isHoveringChooserStrip {
                    isHoveringChooserStrip = true
                }
                guard slot.isCompatible(with: activePayload) else {
                    if hoveredSlot != nil { hoveredSlot = nil }
                    if selectedDestination != nil { selectedDestination = nil }
                    return nil
                }
                if hoveredSlot != slot {
                    hoveredSlot = slot
                }
                if selectedDestination != slot {
                    selectedDestination = slot
                    onDestinationSelected?(slot)
                }
                return slot
            }
        }

        // 2. Check explicit `.staging` canvas frame if registered.
        if let stagingFrame = destinationFrames[.staging], stagingFrame.contains(point) {
            if isHoveringChooserStrip { isHoveringChooserStrip = false }
            if hoveredSlot != .staging { hoveredSlot = .staging }
            if selectedDestination != nil {
                selectedDestination = nil
                onDestinationSelected?(.staging)
            }
            return .staging
        }

        // 3. Outside explicit override slots -> safely revert to main canvas default `.staging`.
        if isHoveringChooserStrip {
            isHoveringChooserStrip = false
        }
        if hoveredSlot != nil {
            hoveredSlot = nil
        }
        if clearSelectionWhenLeavingSlots && selectedDestination != nil {
            selectedDestination = nil
            onDestinationSelected?(.staging)
        }
        return nil
    }

    /// Programmatically selects a compatible destination during a drag session and notifies listeners.
    public func selectDestination(_ destination: EdgeDropDestination) {
        guard destination.isCompatible(with: activePayload) else { return }
        let normalized: EdgeDropDestination? = (destination == .staging) ? nil : destination
        if selectedDestination != normalized {
            selectedDestination = normalized
            onDestinationSelected?(destination)
        }
    }

    /// Records the final destination used when a drop completes so UI views can sync to the landing tab.
    public func recordCompletedDrop(destination: EdgeDropDestination) {
        lastCompletedDropDestination = destination
        lastCompletedDropNonce &+= 1
    }

    /// Resets transient drag state when a drag session exits, cancels, or finishes.
    public func endDragSession() {
        if isDraggingOverDock { isDraggingOverDock = false }
        if selectedDestination != nil { selectedDestination = nil }
        if hoveredSlot != nil { hoveredSlot = nil }
        if isHoveringChooserStrip { isHoveringChooserStrip = false }
        if activeDragLabel != nil { activeDragLabel = nil }
        if recommendedOverrideDestination != nil { recommendedOverrideDestination = nil }
        activePayload = .init()
    }
}
