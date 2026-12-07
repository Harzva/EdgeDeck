import AppKit
import EdgeDeckCore
import SwiftUI

/// Main-actor in-memory cache of plugin `logo.png` images with fast miss tracking
/// so scroll passes never re-probe missing files on disk.
@MainActor
public final class EdgeExtensionLogoCache {
    public static let shared = EdgeExtensionLogoCache()

    private let cache = NSCache<NSString, NSImage>()
    private var missingKeys: Set<String> = []

    public init() {
        cache.countLimit = 64
    }

    public func invalidate() {
        cache.removeAllObjects()
        missingKeys.removeAll()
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
           let loaded = loadImage(at: directURL) {
            cache.setObject(loaded, forKey: nsKey)
            return loaded
        }

        let candidateFolder = bundledTemplateName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let folderName = (candidateFolder?.isEmpty == false ? candidateFolder! : extensionID)
        if EdgeExtensionManifest.isSafeIdentifier(folderName) {
            for searchRoot in EdgePluginMarketplaceView.defaultBundledTemplateSearchRoots() {
                let candidateDir = searchRoot.appendingPathComponent(folderName, isDirectory: true)
                if let bundledURL = safeChildURL(relativePath: safeLogoName, inside: candidateDir),
                   let loaded = loadImage(at: bundledURL) {
                    cache.setObject(loaded, forKey: nsKey)
                    return loaded
                }
            }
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

    private func loadImage(at url: URL) -> NSImage? {
        guard FileManager.default.isReadableFile(atPath: url.path),
              let data = try? Data(contentsOf: url),
              let image = NSImage(data: data),
              image.size.width > 0,
              image.size.height > 0 else {
            return nil
        }
        return image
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
