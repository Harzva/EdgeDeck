import AppKit
import EdgeDeckCore
import ImageIO
import SwiftUI

/// Main-actor in-memory cache of plugin `logo.png` images downsampled to Retina 2x (`96×96` px)
/// with bounded `NSCache` cost limits and fast miss tracking.
@MainActor
public final class EdgeExtensionLogoCache {
    public static let shared = EdgeExtensionLogoCache()

    nonisolated public static let maxThumbnailPixelSize: Int = 96
    nonisolated public static let totalCostLimitBytes: Int = 2 * 1024 * 1024

    private let cache = NSCache<NSString, NSImage>()
    private var missingKeys: Set<String> = []
    private let reclaimID = UUID()

    public init() {
        cache.name = "io.edgedeck.extensions.logos"
        cache.countLimit = 48
        cache.totalCostLimit = Self.totalCostLimitBytes
        EdgeMemoryRegistry.shared.registerReclaimHandler(id: reclaimID) { [weak self] in
            self?.invalidate()
        }
    }

    public func invalidate() {
        cache.removeAllObjects()
        missingKeys.removeAll(keepingCapacity: false)
    }

    public func image(
        extensionID: String,
        bundledTemplateName: String? = nil,
        rootURL: URL? = nil,
        logoFileName: String? = nil
    ) -> NSImage? {
        let safeLogoName = EdgeExtensionManifest.sanitizedRelativeLogoPath(logoFileName) ?? "logo.png"
        let rootPath = rootURL?.standardizedFileURL.path ?? ""
        let cacheKey = "\(extensionID)|\(bundledTemplateName ?? "")|\(rootPath)|\(safeLogoName)"
        let nsKey = cacheKey as NSString

        if let cached = cache.object(forKey: nsKey) {
            return cached
        }
        if missingKeys.contains(cacheKey) {
            return nil
        }

        if let rootURL,
           let directURL = safeChildURL(relativePath: safeLogoName, inside: rootURL),
           let loaded = loadDownsampledImage(at: directURL) {
            cache.setObject(loaded.image, forKey: nsKey, cost: loaded.cost)
            return loaded.image
        }

        let candidateFolder = bundledTemplateName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let folderName = (candidateFolder?.isEmpty == false ? candidateFolder! : extensionID)
        if EdgeExtensionManifest.isSafeIdentifier(folderName) {
            for searchRoot in EdgePluginMarketplaceView.defaultBundledTemplateSearchRoots() {
                let candidateDir = searchRoot.appendingPathComponent(folderName, isDirectory: true)
                if let bundledURL = safeChildURL(relativePath: safeLogoName, inside: candidateDir),
                   let loaded = loadDownsampledImage(at: bundledURL) {
                    cache.setObject(loaded.image, forKey: nsKey, cost: loaded.cost)
                    return loaded.image
                }
            }
        }

        if missingKeys.count > 256 {
            missingKeys.removeAll(keepingCapacity: false)
        }
        missingKeys.insert(cacheKey)
        return nil
    }

    private func safeChildURL(relativePath: String, inside baseDir: URL) -> URL? {
        let resolvedBase = baseDir.standardizedFileURL.resolvingSymlinksInPath()
        let candidate = resolvedBase.appendingPathComponent(relativePath).standardizedFileURL.resolvingSymlinksInPath()
        let basePrefix = resolvedBase.path.hasSuffix("/") ? resolvedBase.path : resolvedBase.path + "/"
        guard candidate.path.hasPrefix(basePrefix) || candidate.path == resolvedBase.path else {
            return nil
        }
        return candidate
    }

    private func loadDownsampledImage(at url: URL) -> (image: NSImage, cost: Int)? {
        guard FileManager.default.isReadableFile(atPath: url.path) else { return nil }
        let srcOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, srcOpts as CFDictionary),
              CGImageSourceGetCount(source) > 0 else {
            return nil
        }
        let thumbOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceShouldCache: false,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Self.maxThumbnailPixelSize,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOpts as CFDictionary),
              cgImage.width > 0,
              cgImage.height > 0 else {
            return nil
        }
        let cost = max(1, cgImage.bytesPerRow * cgImage.height)
        let image = NSImage(
            cgImage: cgImage,
            size: NSSize(width: CGFloat(cgImage.width) / 2.0, height: CGFloat(cgImage.height) / 2.0)
        )
        return (image, cost)
    }
}

/// Renders a plugin's custom transparent logo PNG when available, falling back cleanly
/// to the manifest's SF Symbol if missing.
public struct EdgeExtensionLogoView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    public let extensionID: String
    public let bundledTemplateName: String?
    public let rootURL: URL?
    public let logoFileName: String?
    public let fallbackSymbol: String
    public let accentColor: Color
    public let size: CGFloat
    public let framed: Bool

    public init(
        extensionID: String,
        bundledTemplateName: String? = nil,
        rootURL: URL? = nil,
        logoFileName: String? = nil,
        fallbackSymbol: String,
        accentColor: Color,
        size: CGFloat = 40,
        framed: Bool = true
    ) {
        self.extensionID = extensionID
        self.bundledTemplateName = bundledTemplateName
        self.rootURL = rootURL
        self.logoFileName = logoFileName
        self.fallbackSymbol = fallbackSymbol
        self.accentColor = accentColor
        self.size = size
        self.framed = framed
    }

    private var tokens: EdgeSkinTokens {
        if let activeSkin {
            return EdgeChromePalette.tokens(for: activeSkin)
        }
        return EdgeChromePalette.tokens(for: appearanceMode, colorScheme: colorScheme)
    }

    public var body: some View {
        let resolvedImage = EdgeExtensionLogoCache.shared.image(
            extensionID: extensionID,
            bundledTemplateName: bundledTemplateName,
            rootURL: rootURL,
            logoFileName: logoFileName
        )

        if let image = resolvedImage {
            if framed {
                ZStack {
                    RoundedRectangle(cornerRadius: size * 0.25, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [
                                    tokens.subtleSurface.opacity(tokens.isDark ? 0.86 : 0.96),
                                    tokens.subtleSurface.opacity(tokens.isDark ? 0.56 : 0.78),
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                    Image(nsImage: image)
                        .interpolation(.high)
                        .resizable()
                        .scaledToFit()
                        .padding(size * 0.10)
                }
                .frame(width: size, height: size)
                .overlay(
                    RoundedRectangle(cornerRadius: size * 0.25, style: .continuous)
                        .strokeBorder(tokens.hairline.opacity(tokens.isDark ? 0.85 : 0.65), lineWidth: 0.6)
                        .allowsHitTesting(false)
                )
            } else {
                Image(nsImage: image)
                    .interpolation(.high)
                    .resizable()
                    .scaledToFit()
                    .frame(width: size, height: size)
            }
        } else {
            if framed {
                ZStack {
                    RoundedRectangle(cornerRadius: size * 0.25, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [
                                    accentColor.opacity(tokens.isDark ? 0.25 : 0.15),
                                    accentColor.opacity(tokens.isDark ? 0.10 : 0.06),
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: size, height: size)
                    Image(systemName: fallbackSymbol)
                        .font(.system(size: size * 0.40, weight: .semibold))
                        .foregroundStyle(accentColor)
                }
            } else {
                Image(systemName: fallbackSymbol)
                    .font(.system(size: size * 0.72, weight: .semibold))
                    .foregroundStyle(accentColor)
                    .frame(width: size, height: size)
            }
        }
    }
}
