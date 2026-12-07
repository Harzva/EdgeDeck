import AppKit
import Combine
import EdgeDeckCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Event-Driven Live Running macOS Applications Monitor

/// Zero-polling, event-driven live tracker of running macOS application bundle paths and bundle identifiers.
/// Subscribes exclusively to `NSWorkspace.didLaunchApplicationNotification` and
/// `NSWorkspace.didTerminateApplicationNotification` so idle CPU remains 0.0%.
@MainActor
public final class EdgeRunningAppsMonitor: ObservableObject {
    public static let shared = EdgeRunningAppsMonitor()

    @Published public private(set) var runningAppPaths: Set<String> = []
    @Published public private(set) var runningBundleIDs: Set<String> = []

    private let workspace: NSWorkspace
    private var lowercasedRunningPaths: Set<String> = []
    private var canonicalPathCache: [String: String] = [:]
    private var cancellables: Set<AnyCancellable> = []

    public init(workspace: NSWorkspace = .shared) {
        self.workspace = workspace
        refresh()

        let center = workspace.notificationCenter
        center.publisher(for: NSWorkspace.didLaunchApplicationNotification)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refresh()
                }
            }
            .store(in: &cancellables)

        center.publisher(for: NSWorkspace.didTerminateApplicationNotification)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refresh()
                }
            }
            .store(in: &cancellables)
    }

    /// Re-snapshots `workspace.runningApplications` immediately without timers.
    public func refresh() {
        var nextPaths: Set<String> = []
        var nextLowercasedPaths: Set<String> = []
        var nextBundleIDs: Set<String> = []

        for app in workspace.runningApplications where !app.isTerminated {
            if let bundleURL = app.bundleURL {
                let standardized = Self.normalizePath(bundleURL.standardizedFileURL.path)
                if !standardized.isEmpty {
                    nextPaths.insert(standardized)
                    nextLowercasedPaths.insert(standardized.lowercased())
                }
                let resolved = resolvedCanonicalPath(for: standardized)
                if !resolved.isEmpty {
                    nextPaths.insert(resolved)
                    nextLowercasedPaths.insert(resolved.lowercased())
                }
            }
            if let rawID = app.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               !rawID.isEmpty {
                nextBundleIDs.insert(rawID)
            }
        }

        lowercasedRunningPaths = nextLowercasedPaths
        if runningAppPaths != nextPaths {
            runningAppPaths = nextPaths
        }
        if runningBundleIDs != nextBundleIDs {
            runningBundleIDs = nextBundleIDs
        }
    }

    public func isRunning(path: String) -> Bool {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        let normalized = Self.normalizePath(trimmed)
        if runningAppPaths.contains(normalized) || lowercasedRunningPaths.contains(normalized.lowercased()) {
            return true
        }

        let canonical = resolvedCanonicalPath(for: normalized)
        return runningAppPaths.contains(canonical) || lowercasedRunningPaths.contains(canonical.lowercased())
    }

    public func isRunning(appPath: String, bundleIdentifier: String?) -> Bool {
        if let rawID = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !rawID.isEmpty,
           runningBundleIDs.contains(rawID) {
            return true
        }
        return isRunning(path: appPath)
    }

    private func resolvedCanonicalPath(for normalizedPath: String) -> String {
        if let cached = canonicalPathCache[normalizedPath] {
            return cached
        }
        let resolved = Self.normalizePath(
            URL(fileURLWithPath: normalizedPath)
                .standardizedFileURL
                .resolvingSymlinksInPath()
                .path
        )
        if canonicalPathCache.count > 256 {
            canonicalPathCache.removeAll(keepingCapacity: true)
        }
        canonicalPathCache[normalizedPath] = resolved
        return resolved
    }

    private static func normalizePath(_ raw: String) -> String {
        var path = URL(fileURLWithPath: raw).standardizedFileURL.path
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        return path
    }
}

// MARK: - Live Running Emerald Dot Indicator

internal struct EdgeLiveRunningDot: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    let size: CGFloat
    let ringWidth: CGFloat
    let ringColor: Color?
    let customColor: Color?

    init(size: CGFloat = 8, ringWidth: CGFloat = 1.75, ringColor: Color? = nil, color: Color? = nil) {
        self.size = size
        self.ringWidth = ringWidth
        self.ringColor = ringColor
        self.customColor = color
    }

    static func emeraldColor(isDark: Bool) -> Color {
        isDark
            ? Color(red: 0.204, green: 0.827, blue: 0.600) // #34D399
            : Color(red: 0.063, green: 0.725, blue: 0.506) // #10B981
    }

    static func offlineRedColor(isDark: Bool) -> Color {
        isDark
            ? Color(red: 0.973, green: 0.443, blue: 0.443) // #F87171
            : Color(red: 0.863, green: 0.149, blue: 0.149) // #DC2626
    }

    static func launchingAmberColor(isDark: Bool) -> Color {
        isDark
            ? Color(red: 0.984, green: 0.749, blue: 0.141) // #FBBF24
            : Color(red: 0.851, green: 0.467, blue: 0.024) // #D97706
    }

    var body: some View {
        let tokens = EdgeChromePalette.tokens(for: appearanceMode, activeSkin: activeSkin, colorScheme: colorScheme)
        let dotColor = customColor ?? Self.emeraldColor(isDark: tokens.isDark)
        let effectiveRing = ringColor ?? (tokens.isDark ? tokens.shellBottom : Color.white)

        Circle()
            .fill(dotColor)
            .frame(width: size, height: size)
            .overlay(
                Circle()
                    .stroke(effectiveRing, lineWidth: ringWidth)
            )
            .shadow(color: dotColor.opacity(tokens.isDark ? 0.55 : 0.25), radius: 2.5)
    }
}

// MARK: - Lightweight Icon & Favicon Cache

@MainActor
internal final class EdgePinnedIconCache {
    static let shared = EdgePinnedIconCache()
    private var fileIcons: [String: NSImage] = [:]
    private var favicons: [String: NSImage] = [:]

    func fileIcon(forPath path: String) -> NSImage {
        if let cached = fileIcons[path] {
            return cached
        }
        let icon = NSWorkspace.shared.icon(forFile: path)
        icon.size = NSSize(width: 64, height: 64)
        fileIcons[path] = icon
        return icon
    }

    func cachedFavicon(for urlString: String) -> NSImage? {
        favicons[urlString]
    }

    func storeFavicon(_ image: NSImage, for urlString: String) {
        favicons[urlString] = image
    }
}

// MARK: - Pinned Item Badge Icon

internal struct EdgePinnedItemBadgeIcon: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    let item: EdgePinnedItem
    let isAvailable: Bool
    let isRunning: Bool
    let sessionBadge: EdgeExtensionAppBadge?
    let serviceHealth: EdgeLocalServiceHealthStatus?
    let size: CGFloat

    @State private var loadedFavicon: NSImage?

    init(
        item: EdgePinnedItem,
        isAvailable: Bool,
        isRunning: Bool = false,
        sessionBadge: EdgeExtensionAppBadge? = nil,
        serviceHealth: EdgeLocalServiceHealthStatus? = nil,
        size: CGFloat
    ) {
        self.item = item
        self.isAvailable = isAvailable
        self.isRunning = isRunning
        self.sessionBadge = sessionBadge
        self.serviceHealth = serviceHealth
        self.size = size
    }

    var body: some View {
        let tokens = EdgeChromePalette.tokens(for: appearanceMode, activeSkin: activeSkin, colorScheme: colorScheme)
        let activeSessionsCount = sessionBadge?.activeSessions ?? 0
        let showsLiveDot = isAvailable && ((item.kind == .application && isRunning) || (item.kind == .cliAgent && activeSessionsCount > 0))
        let webHealthColor: Color? = {
            guard item.kind == .webURL, let serviceHealth else { return nil }
            switch serviceHealth {
            case .online:
                return EdgeLiveRunningDot.emeraldColor(isDark: tokens.isDark)
            case .offline:
                return EdgeLiveRunningDot.offlineRedColor(isDark: tokens.isDark)
            case .launching:
                return EdgeLiveRunningDot.launchingAmberColor(isDark: tokens.isDark)
            case .unknown, .checking:
                return nil
            }
        }()
        ZStack(alignment: .bottomTrailing) {
            mainGlyph(tokens: tokens)
                .frame(width: size, height: size)

            if item.kind.usesManagedSymlink {
                ZStack {
                    Circle()
                        .fill(tokens.isDark ? tokens.cardTop : Color.white)
                    Image(systemName: isAvailable ? "link" : "exclamationmark")
                        .font(.system(size: max(7, size * 0.23), weight: .bold))
                        .foregroundStyle(
                            isAvailable
                                ? tokens.accent
                                : EdgeChromePalette.toneColor("error", for: tokens)
                        )
                }
                .frame(width: max(13, size * 0.40), height: max(13, size * 0.40))
                .offset(x: 2, y: 2)
            } else if let webHealthColor {
                EdgeLiveRunningDot(
                    size: max(8, size * 0.27),
                    ringWidth: 1.8,
                    ringColor: tokens.isDark ? tokens.shellBottom : Color.white,
                    color: webHealthColor
                )
                .offset(x: 2, y: 2)
            } else if showsLiveDot {
                EdgeLiveRunningDot(
                    size: max(8, size * 0.27),
                    ringWidth: 1.8,
                    ringColor: tokens.isDark ? tokens.shellBottom : Color.white
                )
                .offset(x: 2, y: 2)
            }
        }
        .overlay(alignment: .topTrailing) {
            if size >= 28, activeSessionsCount > 0 {
                let badgeText = activeSessionsCount > 99 ? "99+" : "\(activeSessionsCount)"
                let shellStroke = tokens.isDark ? tokens.shellBottom : Color.white
                Text(badgeText)
                    .font(.system(size: size >= 38 ? 9.5 : 8.5, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .padding(.horizontal, size >= 38 ? 5 : 4)
                    .frame(minWidth: size >= 38 ? 17 : 14, minHeight: size >= 38 ? 16 : 13)
                    .background(
                        Capsule()
                            .fill(
                                tokens.isDark
                                    ? Color(red: 0.16, green: 0.78, blue: 0.56)
                                    : Color(red: 0.08, green: 0.62, blue: 0.42)
                            )
                    )
                    .overlay(
                        Capsule()
                            .stroke(shellStroke, lineWidth: 1.4)
                    )
                    .offset(x: size >= 38 ? 4 : 3, y: size >= 38 ? -4 : -3)
                    .accessibilityLabel("\(activeSessionsCount) 个活跃会话")
            }
        }
        .task(id: item.faviconURLString) {
            await fetchFaviconIfNeeded()
        }
    }

    @ViewBuilder
    private func mainGlyph(tokens: EdgeSkinTokens) -> some View {
        let isDark = tokens.isDark
        let errorColor = EdgeChromePalette.toneColor("error", for: tokens)

        switch item.kind {
        case .application, .fileLink, .folderLink:
            if isAvailable {
                Image(nsImage: EdgePinnedIconCache.shared.fileIcon(forPath: item.target))
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
            } else {
                fallbackTile(
                    symbol: item.kind.defaultSymbolName,
                    colors: [errorColor.opacity(0.26), errorColor.opacity(0.14)],
                    tint: errorColor
                )
            }

        case .webURL:
            if let favicon = loadedFavicon {
                ZStack {
                    RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                        .fill(isDark ? Color.white.opacity(0.08) : Color.white)
                    Image(nsImage: favicon)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .padding(size * 0.16)
                }
                .clipShape(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
            } else {
                let palette = Self.monogramPalette(for: item.title)
                ZStack {
                    RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: palette.map { $0.opacity(isDark ? 0.30 : 0.18) },
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                    RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                        .strokeBorder(palette[0].opacity(isDark ? 0.38 : 0.24), lineWidth: 0.75)

                    if let initial = Self.initialGlyph(from: item.title) {
                        Text(initial)
                            .font(.system(size: size * 0.44, weight: .bold, design: .rounded))
                            .foregroundStyle(isDark ? Color.white.opacity(0.95) : palette[0])
                    } else {
                        Image(systemName: item.iconSymbol ?? "globe")
                            .font(.system(size: size * 0.44, weight: .semibold))
                            .foregroundStyle(palette[0])
                    }
                }
            }

        case .localHTML:
            fallbackTile(
                symbol: item.iconSymbol ?? "doc.richtext",
                colors: [
                    Color(red: 0.22, green: 0.66, blue: 0.98).opacity(isDark ? 0.28 : 0.17),
                    Color(red: 0.35, green: 0.45, blue: 1.00).opacity(isDark ? 0.22 : 0.13),
                ],
                tint: isDark
                    ? Color(red: 0.50, green: 0.80, blue: 1.0)
                    : Color(red: 0.14, green: 0.46, blue: 0.88)
            )

        case .cliAgent:
            fallbackTile(
                symbol: item.iconSymbol ?? "terminal.fill",
                colors: [
                    Color(red: 0.14, green: 0.72, blue: 0.56).opacity(isDark ? 0.30 : 0.18),
                    Color(red: 0.24, green: 0.48, blue: 0.96).opacity(isDark ? 0.24 : 0.12),
                ],
                tint: isDark
                    ? Color(red: 0.46, green: 0.92, blue: 0.74)
                    : Color(red: 0.08, green: 0.52, blue: 0.38)
            )

        case .textSnippet:
            fallbackTile(
                symbol: item.iconSymbol ?? "doc.on.clipboard",
                colors: [
                    Color(red: 0.62, green: 0.44, blue: 0.98).opacity(isDark ? 0.28 : 0.16),
                    Color(red: 0.36, green: 0.56, blue: 1.00).opacity(isDark ? 0.22 : 0.12),
                ],
                tint: isDark
                    ? Color(red: 0.77, green: 0.66, blue: 1.00)
                    : Color(red: 0.42, green: 0.28, blue: 0.84)
            )
        }
    }

    private func fallbackTile(symbol: String, colors: [Color], tint: Color) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .strokeBorder(tint.opacity(0.28), lineWidth: 0.75)
            Image(systemName: symbol)
                .font(.system(size: size * 0.44, weight: .semibold))
                .foregroundStyle(tint)
        }
    }

    private func fetchFaviconIfNeeded() async {
        guard item.kind == .webURL,
              let raw = item.faviconURLString,
              let url = URL(string: raw),
              EdgePinInputResolver.isAllowedWebURL(url) else {
            return
        }
        if let cached = EdgePinnedIconCache.shared.cachedFavicon(for: raw) {
            loadedFavicon = cached
            return
        }
        var request = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 1.8)
        request.setValue("image/*", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              data.count > 16,
              data.count <= 262_144,
              let image = NSImage(data: data),
              image.size.width >= 12,
              image.size.height >= 12 else {
            return
        }
        EdgePinnedIconCache.shared.storeFavicon(image, for: raw)
        loadedFavicon = image
    }

    private static func initialGlyph(from title: String) -> String? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first, first.isLetter || first.isNumber else { return nil }
        return String(first).uppercased()
    }

    private static func monogramPalette(for title: String) -> [Color] {
        let palettes: [[Color]] = [
            [Color(red: 0.35, green: 0.52, blue: 1.00), Color(red: 0.58, green: 0.36, blue: 1.00)],
            [Color(red: 0.94, green: 0.42, blue: 0.49), Color(red: 0.97, green: 0.58, blue: 0.30)],
            [Color(red: 0.16, green: 0.76, blue: 0.58), Color(red: 0.22, green: 0.62, blue: 0.95)],
            [Color(red: 0.68, green: 0.44, blue: 0.98), Color(red: 0.92, green: 0.38, blue: 0.68)],
            [Color(red: 0.96, green: 0.68, blue: 0.22), Color(red: 0.94, green: 0.44, blue: 0.36)],
        ]
        let hash = title.unicodeScalars.reduce(0) { ($0 &* 31) &+ Int($1.value) }
        return palettes[abs(hash) % palettes.count]
    }
}

// MARK: - SwiftUI Drop Payload Extraction Helper

internal enum EdgePinnedDropHelper {
    static func handleDrop(
        providers: [NSItemProvider],
        onDropPayload: @escaping @MainActor @Sendable ([URL], [String]) -> Bool
    ) -> Bool {
        guard !providers.isEmpty else { return false }
        var matchedAny = false

        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                matchedAny = true
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    guard let extractedURL = extractDroppedURL(from: item, preferFilePath: true) else {
                        return
                    }
                    Task { @MainActor in
                        _ = onDropPayload([extractedURL], [])
                    }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                matchedAny = true
                provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { item, _ in
                    guard let extractedURL = extractDroppedURL(from: item, preferFilePath: false) else {
                        return
                    }
                    Task { @MainActor in
                        _ = onDropPayload([extractedURL], [])
                    }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.utf8PlainText.identifier)
                || provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                matchedAny = true
                let typeID = provider.hasItemConformingToTypeIdentifier(UTType.utf8PlainText.identifier)
                    ? UTType.utf8PlainText.identifier
                    : UTType.plainText.identifier
                provider.loadItem(forTypeIdentifier: typeID, options: nil) { item, _ in
                    let text: String? = {
                        if let str = item as? String { return str }
                        if let data = item as? Data { return String(data: data, encoding: .utf8) }
                        return nil
                    }()
                    guard let text else { return }
                    let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !cleaned.isEmpty else { return }
                    Task { @MainActor in
                        _ = onDropPayload([], [cleaned])
                    }
                }
            }
        }
        return matchedAny
    }

    static func extractDroppedURL(from item: NSSecureCoding?, preferFilePath: Bool) -> URL? {
        var resolved: URL?
        if let url = item as? URL {
            resolved = url
        } else if let nsurl = item as? NSURL {
            resolved = nsurl as URL
        } else if let data = item as? Data {
            if let direct = URL(dataRepresentation: data, relativeTo: nil) {
                resolved = direct
            } else if let utf8 = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\0"))),
                !utf8.isEmpty {
                resolved = URL(string: utf8) ?? (preferFilePath ? URL(fileURLWithPath: utf8) : nil)
            } else if let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String],
                let first = plist.first?.trimmingCharacters(in: .whitespacesAndNewlines),
                !first.isEmpty {
                resolved = URL(string: first) ?? (preferFilePath ? URL(fileURLWithPath: first) : nil)
            }
        } else if let text = item as? String {
            let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty {
                resolved = URL(string: cleaned) ?? (preferFilePath ? URL(fileURLWithPath: cleaned) : nil)
            }
        }

        guard let url = resolved else { return nil }
        if url.isFileURL, let pathURL = (url as NSURL).filePathURL {
            return pathURL.standardizedFileURL
        }
        return url
    }
}
