import AppKit
import Combine
import EdgeDeckCore
import ImageIO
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
public final class EdgePinnedIconCache {
    public static let shared = EdgePinnedIconCache()

    /// 2x Retina target for 32–40pt icons (`80×80` RGBA = 25.6 KB instead of ~5.5 MB full `.icns` tree).
    nonisolated public static let targetPixelDimension: Int = 80
    nonisolated public static let fileIconCostLimitBytes: Int = 2 * 1024 * 1024
    nonisolated public static let faviconCostLimitBytes: Int = 768 * 1024
    nonisolated public static let logoPackIconCountLimit: Int = 96
    nonisolated public static let logoPackIconCostLimitBytes: Int = 2_500_000
    nonisolated public static let customIconCountLimit: Int = 48
    nonisolated public static let customIconCostLimitBytes: Int = 1_500_000
    nonisolated public static let maxCustomIconFileBytes: Int64 = 4_194_304

    private let fileIcons = NSCache<NSString, NSImage>()
    private let favicons = NSCache<NSString, NSImage>()
    private let logoPackIcons = NSCache<NSString, NSImage>()
    private let customIcons = NSCache<NSString, NSImage>()
    private var missingLogoKeys: Set<String> = []
    private var missingCustomKeys: Set<String> = []
    private let reclaimID = UUID()

    public init(memoryRegistry: EdgeMemoryRegistry = .shared) {
        fileIcons.name = "io.edgedeck.dock.fileicons"
        fileIcons.countLimit = 72
        fileIcons.totalCostLimit = Self.fileIconCostLimitBytes

        favicons.name = "io.edgedeck.dock.favicons"
        favicons.countLimit = 48
        favicons.totalCostLimit = Self.faviconCostLimitBytes

        logoPackIcons.name = "io.edgedeck.dock.logopacks"
        logoPackIcons.countLimit = Self.logoPackIconCountLimit
        logoPackIcons.totalCostLimit = Self.logoPackIconCostLimitBytes

        customIcons.name = "io.edgedeck.dock.customicons"
        customIcons.countLimit = Self.customIconCountLimit
        customIcons.totalCostLimit = Self.customIconCostLimitBytes

        memoryRegistry.registerReclaimHandler(id: reclaimID) { [weak self] in
            self?.purge()
        }
    }

    public func purge() {
        fileIcons.removeAllObjects()
        favicons.removeAllObjects()
        purgeLogoPackIcons()
        customIcons.removeAllObjects()
        missingCustomKeys.removeAll(keepingCapacity: false)
    }

    public func purgeLogoPackIcons() {
        logoPackIcons.removeAllObjects()
        missingLogoKeys.removeAll(keepingCapacity: false)
    }

    public func fileIcon(forPath path: String) -> NSImage {
        let key = path as NSString
        if let cached = fileIcons.object(forKey: key) {
            return cached
        }
        let rawIcon = NSWorkspace.shared.icon(forFile: path)
        let (downsampled, cost) = Self.downsampleToSingleBitmap(
            rawIcon,
            pixelDimension: Self.targetPixelDimension,
            pointSize: 40
        )
        fileIcons.setObject(downsampled, forKey: key, cost: cost)
        return downsampled
    }

    public func cachedFavicon(for urlString: String) -> NSImage? {
        favicons.object(forKey: urlString as NSString)
    }

    public func storeFavicon(_ image: NSImage, for urlString: String) {
        let (downsampled, cost) = Self.downsampleToSingleBitmap(
            image,
            pixelDimension: 64,
            pointSize: 32
        )
        favicons.setObject(downsampled, forKey: urlString as NSString, cost: cost)
    }

    public func logoPackIcon(at url: URL) -> NSImage? {
        let resolvedURL = url.standardizedFileURL
        let key = Self.fileVersionCacheKey(for: resolvedURL)
        let nsKey = key as NSString

        if let cached = logoPackIcons.object(forKey: nsKey) {
            return cached
        }
        if missingLogoKeys.contains(key) {
            return nil
        }

        guard let loaded = Self.loadDownsampledIcon(
            at: resolvedURL,
            pixelDimension: Self.targetPixelDimension,
            pointSize: 40
        ) else {
            if missingLogoKeys.count >= 256 {
                missingLogoKeys.removeAll(keepingCapacity: false)
            }
            missingLogoKeys.insert(key)
            return nil
        }

        logoPackIcons.setObject(loaded.image, forKey: nsKey, cost: loaded.cost)
        return loaded.image
    }

    public func customIcon(at path: String) -> NSImage? {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let resolvedURL = URL(fileURLWithPath: trimmed).standardizedFileURL
        let key = Self.fileVersionCacheKey(for: resolvedURL)
        let nsKey = key as NSString

        if let cached = customIcons.object(forKey: nsKey) {
            return cached
        }
        if missingCustomKeys.contains(key) {
            return nil
        }

        guard let loaded = Self.loadDownsampledIcon(
            at: resolvedURL,
            pixelDimension: Self.targetPixelDimension,
            pointSize: 40
        ) else {
            if missingCustomKeys.count >= 256 {
                missingCustomKeys.removeAll(keepingCapacity: false)
            }
            missingCustomKeys.insert(key)
            return nil
        }

        customIcons.setObject(loaded.image, forKey: nsKey, cost: loaded.cost)
        return loaded.image
    }

    internal static func fileVersionCacheKey(for url: URL) -> String {
        let stdPath = url.standardizedFileURL.path
        let attrs = try? FileManager.default.attributesOfItem(atPath: stdPath)
        let mtime = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        return "\(stdPath)|\(mtime)|\(size)"
    }

    private static func loadDownsampledIcon(
        at url: URL,
        pixelDimension: Int,
        pointSize: CGFloat
    ) -> (image: NSImage, cost: Int)? {
        let fm = FileManager.default
        guard fm.isReadableFile(atPath: url.path) else { return nil }
        if let attrs = try? fm.attributesOfItem(atPath: url.path) {
            if let type = attrs[.type] as? FileAttributeType, type == .typeDirectory {
                return nil
            }
            if let fileSize = (attrs[.size] as? NSNumber)?.int64Value,
               fileSize <= 0 || fileSize > Self.maxCustomIconFileBytes {
                return nil
            }
        }

        let ext = url.pathExtension.lowercased()
        let preferNSImageFallback = (ext == "svg" || ext == "icns")

        if !preferNSImageFallback {
            let srcOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
            if let source = CGImageSourceCreateWithURL(url as CFURL, srcOpts as CFDictionary),
               CGImageSourceGetCount(source) > 0 {
                let thumbOpts: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceShouldCacheImmediately: true,
                    kCGImageSourceShouldCache: false,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: max(32, pixelDimension),
                ]
                if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOpts as CFDictionary),
                   cgImage.width > 0,
                   cgImage.height > 0 {
                    let cost = max(1, cgImage.bytesPerRow * cgImage.height)
                    let scale = max(1.0, CGFloat(max(cgImage.width, cgImage.height)) / pointSize)
                    let image = NSImage(
                        cgImage: cgImage,
                        size: NSSize(
                            width: CGFloat(cgImage.width) / scale,
                            height: CGFloat(cgImage.height) / scale
                        )
                    )
                    return (image, cost)
                }
            }
        }

        guard let fallback = NSImage(contentsOf: url),
              fallback.size.width > 0,
              fallback.size.height > 0 else {
            return nil
        }
        let (downsampled, cost) = downsampleToSingleBitmap(
            fallback,
            pixelDimension: pixelDimension,
            pointSize: pointSize
        )
        return (downsampled, cost)
    }

    private static func downsampleToSingleBitmap(
        _ source: NSImage,
        pixelDimension: Int,
        pointSize: CGFloat
    ) -> (NSImage, Int) {
        let px = max(32, pixelDimension)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: px,
            pixelsHigh: px,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: px * 4,
            bitsPerPixel: 32
        ) else {
            source.size = NSSize(width: pointSize, height: pointSize)
            return (source, px * px * 4)
        }
        rep.size = NSSize(width: pointSize, height: pointSize)

        let drawRect: NSRect = {
            let srcW = source.size.width
            let srcH = source.size.height
            guard srcW > 0, srcH > 0, abs(srcW - srcH) > 0.5 else {
                return NSRect(x: 0, y: 0, width: pointSize, height: pointSize)
            }
            let scale = min(pointSize / srcW, pointSize / srcH)
            let w = srcW * scale
            let h = srcH * scale
            return NSRect(x: (pointSize - w) * 0.5, y: (pointSize - h) * 0.5, width: w, height: h)
        }()

        NSGraphicsContext.saveGraphicsState()
        if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = ctx
            ctx.imageInterpolation = .high
            source.draw(
                in: drawRect,
                from: .zero,
                operation: .copy,
                fraction: 1.0
            )
            ctx.flushGraphics()
        }
        NSGraphicsContext.restoreGraphicsState()

        let slim = NSImage(size: NSSize(width: pointSize, height: pointSize))
        slim.addRepresentation(rep)
        return (slim, px * px * 4)
    }
}

// MARK: - Deterministic Icon Resolution Cascade

public enum EdgePinnedIconResolution: Equatable {
    case customIcon(path: String)
    case logoPack(EdgeLogoMatchResult)
    case nativeFileOrApp
    case webFaviconOrMonogram
    case fallbackTile

    public static func supportsLogoPack(kind: EdgePinnedItemKind) -> Bool {
        switch kind {
        case .webURL, .localHTML, .cliAgent, .textSnippet:
            return true
        case .application, .fileLink, .folderLink:
            return false
        }
    }

    @MainActor
    public static func resolve(
        item: EdgePinnedItem,
        logoPackStore: EdgeLogoPackStore = .shared,
        iconCache: EdgePinnedIconCache = .shared
    ) -> (resolution: EdgePinnedIconResolution, image: NSImage?) {
        // 1. Explicit user custom icon wins across all item kinds (including .application / .fileLink).
        if let customPath = item.customIconPath,
           !customPath.isEmpty,
           let customImage = iconCache.customIcon(at: customPath) {
            return (.customIcon(path: customPath), customImage)
        }

        // 2. Enabled Logo Pack match (for webURL, localHTML, cliAgent, textSnippet).
        if supportsLogoPack(kind: item.kind),
           let match = logoPackStore.match(for: item),
           let packImage = iconCache.logoPackIcon(at: match.iconURL) {
            return (.logoPack(match), packImage)
        }

        // 3 & 4. Native file/app icon, web favicon/monogram, or styled fallback tile.
        switch item.kind {
        case .application, .fileLink, .folderLink:
            return (.nativeFileOrApp, nil)
        case .webURL:
            return (.webFaviconOrMonogram, nil)
        case .localHTML, .cliAgent, .textSnippet:
            return (.fallbackTile, nil)
        }
    }

    @MainActor
    public static func shouldFetchNetworkFavicon(
        for item: EdgePinnedItem,
        logoPackStore: EdgeLogoPackStore = .shared,
        iconCache: EdgePinnedIconCache = .shared
    ) -> Bool {
        guard item.kind == .webURL,
              let raw = item.faviconURLString,
              let url = URL(string: raw),
              EdgePinInputResolver.isAllowedWebURL(url) else {
            return false
        }
        let resolved = resolve(item: item, logoPackStore: logoPackStore, iconCache: iconCache).resolution
        switch resolved {
        case .customIcon, .logoPack:
            return false
        case .webFaviconOrMonogram, .nativeFileOrApp, .fallbackTile:
            return true
        }
    }
}

// MARK: - Pinned Item Badge Icon

internal struct EdgePinnedItemBadgeIcon: View {
    private struct FaviconTaskKey: Equatable {
        let urlString: String?
        let customIconPath: String?
        let logoRevision: Int
    }

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin
    @ObservedObject private var logoPackStore: EdgeLogoPackStore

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
        size: CGFloat,
        logoPackStore: EdgeLogoPackStore = .shared
    ) {
        self.item = item
        self.isAvailable = isAvailable
        self.isRunning = isRunning
        self.sessionBadge = sessionBadge
        self.serviceHealth = serviceHealth
        self.size = size
        self._logoPackStore = ObservedObject(wrappedValue: logoPackStore)
    }

    var body: some View {
        let _ = logoPackStore.revision
        let tokens = EdgeChromePalette.tokens(for: appearanceMode, activeSkin: activeSkin, colorScheme: colorScheme)
        let resolved = EdgePinnedIconResolution.resolve(
            item: item,
            logoPackStore: logoPackStore,
            iconCache: .shared
        )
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
            mainGlyph(tokens: tokens, resolved: resolved)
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
        .task(
            id: FaviconTaskKey(
                urlString: item.faviconURLString,
                customIconPath: item.customIconPath,
                logoRevision: logoPackStore.revision
            )
        ) {
            await fetchFaviconIfNeeded()
        }
    }

    @ViewBuilder
    private func mainGlyph(
        tokens: EdgeSkinTokens,
        resolved: (resolution: EdgePinnedIconResolution, image: NSImage?)
    ) -> some View {
        let isDark = tokens.isDark
        let errorColor = EdgeChromePalette.toneColor("error", for: tokens)

        switch resolved.resolution {
        case .customIcon:
            if let customImage = resolved.image {
                customBadgeTile(image: customImage, tokens: tokens)
            } else {
                defaultGlyphForItem(tokens: tokens, isDark: isDark, errorColor: errorColor)
            }

        case let .logoPack(match):
            if let packImage = resolved.image {
                logoPackBadgeTile(
                    image: packImage,
                    badgeStyle: match.entry.badgeStyle,
                    tokens: tokens
                )
            } else {
                defaultGlyphForItem(tokens: tokens, isDark: isDark, errorColor: errorColor)
            }

        case .nativeFileOrApp, .webFaviconOrMonogram, .fallbackTile:
            defaultGlyphForItem(tokens: tokens, isDark: isDark, errorColor: errorColor)
        }
    }

    @ViewBuilder
    private func customBadgeTile(image: NSImage, tokens: EdgeSkinTokens) -> some View {
        let radius = size * 0.25
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        ZStack {
            shape.fill(tokens.isDark ? Color.white.opacity(0.08) : Color.white.opacity(0.92))
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .padding(size * 0.06)
        }
        .clipShape(shape)
        .overlay {
            shape
                .strokeBorder(
                    tokens.isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.08),
                    lineWidth: 0.75
                )
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private func logoPackBadgeTile(
        image: NSImage,
        badgeStyle: EdgeLogoBadgeStyle?,
        tokens: EdgeSkinTokens
    ) -> some View {
        let isFullBleed = badgeStyle?.cornerStyle == "fullBleed"
        let radius = size * (isFullBleed ? 0.24 : 0.26)
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let paddingRatio: CGFloat = isFullBleed
            ? 0.0
            : CGFloat(badgeStyle?.paddingRatio ?? EdgeLogoBadgeStyle.defaultPaddingRatio)
        let explicitBackground: Color? = badgeStyle?.backgroundHex
            .flatMap { EdgeSkinSanitizer.parseHex($0) }
            .map { EdgeChromePalette.color(rgb: $0) }
        let borderColor = tokens.isDark
            ? Color.white.opacity(isFullBleed ? 0.12 : 0.15)
            : Color.black.opacity(isFullBleed ? 0.07 : 0.09)

        ZStack {
            if !isFullBleed {
                shape.fill(
                    explicitBackground
                        ?? (tokens.isDark ? Color.white.opacity(0.11) : Color.white.opacity(0.92))
                )
            }

            if isFullBleed {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
                    .frame(width: size, height: size)
            } else {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .padding(size * paddingRatio)
            }
        }
        .clipShape(shape)
        .overlay {
            shape
                .strokeBorder(borderColor, lineWidth: 0.75)
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private func defaultGlyphForItem(
        tokens: EdgeSkinTokens,
        isDark: Bool,
        errorColor: Color
    ) -> some View {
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
        guard EdgePinnedIconResolution.shouldFetchNetworkFavicon(
            for: item,
            logoPackStore: logoPackStore,
            iconCache: .shared
        ),
              let raw = item.faviconURLString,
              let url = URL(string: raw) else {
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

private final class EdgePinnedDropPayloadCollector: @unchecked Sendable {
    private struct ProviderSlot {
        var fileURL: URL?
        var webURL: URL?
        var urlName: String?
        var html: String?
        var plainText: String?
    }

    private let lock = NSLock()
    private var slots: [ProviderSlot]
    private var remaining: Int
    private let completion: @Sendable ([URL], [String]) -> Void

    init(
        providerCount: Int,
        expectedLoads: Int,
        completion: @escaping @Sendable ([URL], [String]) -> Void
    ) {
        self.slots = Array(repeating: ProviderSlot(), count: providerCount)
        self.remaining = expectedLoads
        self.completion = completion
    }

    func recordFileURL(_ url: URL?, at index: Int) {
        finishOne {
            if let url, slots.indices.contains(index) {
                slots[index].fileURL = url
            }
        }
    }

    func recordWebURL(_ url: URL?, at index: Int) {
        finishOne {
            if let url, slots.indices.contains(index) {
                slots[index].webURL = url
            }
        }
    }

    func recordURLName(_ text: String?, at index: Int) {
        finishOne {
            if let text, !text.isEmpty, slots.indices.contains(index) {
                slots[index].urlName = text
            }
        }
    }

    func recordHTML(_ html: String?, at index: Int) {
        finishOne {
            if let html, !html.isEmpty, slots.indices.contains(index) {
                slots[index].html = html
            }
        }
    }

    func recordPlainText(_ text: String?, at index: Int) {
        finishOne {
            if let text, !text.isEmpty, slots.indices.contains(index) {
                slots[index].plainText = text
            }
        }
    }

    private func finishOne(_ mutate: () -> Void) {
        lock.lock()
        mutate()
        remaining -= 1
        let isDone = remaining <= 0
        let snapshot = isDone ? slots : []
        lock.unlock()

        if isDone {
            let assembled = Self.assemble(from: snapshot)
            completion(assembled.urls, assembled.strings)
        }
    }

    private static func assemble(from slots: [ProviderSlot]) -> (urls: [URL], strings: [String]) {
        var urls: [URL] = []
        var seenURLKeys: Set<String> = []
        var strings: [String] = []
        var seenStrings: Set<String> = []

        func appendURL(_ url: URL) {
            let normalized = url.isFileURL
                ? ((url as NSURL).filePathURL ?? url).standardizedFileURL
                : url
            let key = normalized.isFileURL ? normalized.path : normalized.absoluteString
            if seenURLKeys.insert(key).inserted {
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

        func cleanedTitleCandidate(_ raw: String, excludingURLString urlString: String) -> String? {
            let collapsed = raw
                .components(separatedBy: .whitespacesAndNewlines)
                .filter { !$0.isEmpty }
                .joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !collapsed.isEmpty, collapsed != urlString else { return nil }
            let lower = collapsed.lowercased()
            if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("file://") {
                return nil
            }
            return collapsed
        }

        for slot in slots {
            if let fileURL = slot.fileURL {
                appendURL(fileURL)
            }

            if let html = slot.html {
                let extracted = EdgePasteboardDropExtractor.extractFromHTML(html)
                for url in extracted.urls {
                    appendURL(url)
                }
                for titled in extracted.titledStrings {
                    appendString(titled)
                }
            }

            if let webURL = slot.webURL {
                appendURL(webURL)
                let absolute = webURL.absoluteString
                if let rawName = slot.urlName,
                   let title = cleanedTitleCandidate(rawName, excludingURLString: absolute) {
                    appendString("\(title)\n\(absolute)")
                }
                if let plainText = slot.plainText {
                    let embedded = EdgePasteboardDropExtractor.extractEmbeddedWebURLs(from: plainText)
                    if !embedded.isEmpty {
                        appendString(plainText)
                        for url in embedded {
                            appendURL(url)
                        }
                    } else if let title = cleanedTitleCandidate(plainText, excludingURLString: absolute) {
                        appendString("\(title)\n\(absolute)")
                    }
                }
            } else if slot.fileURL == nil, let plainText = slot.plainText {
                appendString(plainText)
                for url in EdgePasteboardDropExtractor.extractEmbeddedWebURLs(from: plainText) {
                    appendURL(url)
                }
            }
        }

        return (urls, strings)
    }
}

internal enum EdgePinnedDropHelper {
    static let supportedDropTypes: [UTType] = [
        .fileURL,
        .url,
        .utf8PlainText,
        .plainText,
        .html,
    ]

    private static let publicURLNameTypeIdentifier = "public.url-name"

    static func handleDrop(
        providers: [NSItemProvider],
        onDropPayload: @escaping @MainActor @Sendable ([URL], [String]) -> Bool
    ) -> Bool {
        extractPayload(providers: providers) { urls, strings in
            guard !urls.isEmpty || !strings.isEmpty else { return }
            _ = onDropPayload(urls, strings)
        }
    }

    static func extractPayload(
        providers: [NSItemProvider],
        completion: @escaping @MainActor @Sendable ([URL], [String]) -> Void
    ) -> Bool {
        guard !providers.isEmpty else { return false }

        enum LoadKind {
            case fileURL
            case webURL
            case urlName
            case html
            case plainText(String)
        }

        var scheduledLoads: [(providerIndex: Int, provider: NSItemProvider, kind: LoadKind)] = []

        for (index, provider) in providers.enumerated() {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                scheduledLoads.append((index, provider, .fileURL))
                continue
            }

            let hasURL = provider.hasItemConformingToTypeIdentifier(UTType.url.identifier)
            let hasHTML = provider.hasItemConformingToTypeIdentifier(UTType.html.identifier)
            let hasUTF8Text = provider.hasItemConformingToTypeIdentifier(UTType.utf8PlainText.identifier)
            let hasPlainText = provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier)
            let hasURLName = provider.hasItemConformingToTypeIdentifier(publicURLNameTypeIdentifier)

            if hasURL {
                scheduledLoads.append((index, provider, .webURL))
            }
            if hasURLName && (hasURL || hasHTML) {
                scheduledLoads.append((index, provider, .urlName))
            }
            if hasHTML {
                scheduledLoads.append((index, provider, .html))
            }
            if hasUTF8Text {
                scheduledLoads.append((index, provider, .plainText(UTType.utf8PlainText.identifier)))
            } else if hasPlainText {
                scheduledLoads.append((index, provider, .plainText(UTType.plainText.identifier)))
            }
        }

        guard !scheduledLoads.isEmpty else { return false }

        let collector = EdgePinnedDropPayloadCollector(
            providerCount: providers.count,
            expectedLoads: scheduledLoads.count
        ) { urls, strings in
            Task { @MainActor in
                completion(urls, strings)
            }
        }

        for task in scheduledLoads {
            let idx = task.providerIndex
            switch task.kind {
            case .fileURL:
                task.provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    collector.recordFileURL(extractDroppedURL(from: item, preferFilePath: true), at: idx)
                }
            case .webURL:
                task.provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { item, _ in
                    collector.recordWebURL(extractDroppedURL(from: item, preferFilePath: false), at: idx)
                }
            case .urlName:
                task.provider.loadItem(forTypeIdentifier: publicURLNameTypeIdentifier, options: nil) { item, _ in
                    collector.recordURLName(extractDroppedString(from: item), at: idx)
                }
            case .html:
                task.provider.loadItem(forTypeIdentifier: UTType.html.identifier, options: nil) { item, _ in
                    collector.recordHTML(extractDroppedString(from: item), at: idx)
                }
            case let .plainText(typeID):
                task.provider.loadItem(forTypeIdentifier: typeID, options: nil) { item, _ in
                    collector.recordPlainText(extractDroppedString(from: item), at: idx)
                }
            }
        }

        return true
    }

    static func extractDroppedString(from item: NSSecureCoding?) -> String? {
        let raw: String? = {
            if let str = item as? String {
                return str
            }
            if let attributed = item as? NSAttributedString {
                return attributed.string
            }
            if let data = item as? Data {
                if let utf8 = String(data: data, encoding: .utf8) {
                    return utf8
                }
                if let utf16 = String(data: data, encoding: .utf16) {
                    return utf16
                }
            }
            if let url = item as? URL {
                return url.absoluteString
            }
            if let nsurl = item as? NSURL {
                return nsurl.absoluteString
            }
            return nil
        }()
        let cleaned = raw?
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\0")))
        return (cleaned?.isEmpty == false) ? cleaned : nil
    }

    static func extractDroppedURL(from item: NSSecureCoding?, preferFilePath: Bool) -> URL? {
        var resolved: URL?
        if let url = item as? URL {
            resolved = url
        } else if let nsurl = item as? NSURL {
            resolved = nsurl as URL
        } else if let data = item as? Data {
            if let direct = URL(dataRepresentation: data, relativeTo: nil),
               let scheme = direct.scheme, !scheme.isEmpty {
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
