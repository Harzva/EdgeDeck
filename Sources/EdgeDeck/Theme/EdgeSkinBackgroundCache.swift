import AppKit
import EdgeDeckCore
import ImageIO

/// Hardware-downsampled, memory-bounded image cache for declarative skin sidebar backgrounds
/// and Marketplace preview thumbnails. Automatically purges on `EdgeMemoryRegistry` idle reclaim
/// so idle RSS stays below 19 MB with 0.0% idle CPU.
@MainActor
public final class EdgeSkinBackgroundCache {
    public static let shared = EdgeSkinBackgroundCache()

    nonisolated public static let backgroundMaxPixelSize: Int = 768
    nonisolated public static let thumbnailMaxPixelSize: Int = 480
    nonisolated public static let backgroundCountLimit: Int = 3
    nonisolated public static let backgroundCostLimitBytes: Int = 5 * 1024 * 1024
    nonisolated public static let thumbnailCountLimit: Int = 16
    nonisolated public static let thumbnailCostLimitBytes: Int = 6 * 1024 * 1024

    private let backgroundCache = NSCache<NSString, NSImage>()
    private let thumbnailCache = NSCache<NSString, NSImage>()
    private let islandAvatarCache = NSCache<NSString, NSImage>()
    private let islandBannerCache = NSCache<NSString, NSImage>()
    private var missingKeys: Set<String> = []
    private let reclaimID = UUID()

    public init(memoryRegistry: EdgeMemoryRegistry = .shared) {
        backgroundCache.name = "io.edgedeck.skins.backgrounds"
        backgroundCache.countLimit = Self.backgroundCountLimit
        backgroundCache.totalCostLimit = Self.backgroundCostLimitBytes

        thumbnailCache.name = "io.edgedeck.skins.thumbnails"
        thumbnailCache.countLimit = Self.thumbnailCountLimit
        thumbnailCache.totalCostLimit = Self.thumbnailCostLimitBytes

        islandAvatarCache.name = "io.edgedeck.skins.islandAvatars"
        islandAvatarCache.countLimit = 8
        islandAvatarCache.totalCostLimit = 2 * 1024 * 1024

        islandBannerCache.name = "io.edgedeck.skins.islandBanners"
        islandBannerCache.countLimit = 4
        islandBannerCache.totalCostLimit = 4 * 1024 * 1024

        memoryRegistry.registerReclaimHandler(id: reclaimID) { [weak self] in
            self?.purge()
        }
    }

    public func backgroundImage(
        for skin: EdgeSkinDefinition,
        skinStore: EdgeSkinStore = .shared
    ) -> NSImage? {
        loadImage(
            for: skin,
            skinStore: skinStore,
            cache: backgroundCache,
            maxPixelSize: Self.backgroundMaxPixelSize,
            bucketTag: "bg"
        )
    }

    public func thumbnailImage(
        for skin: EdgeSkinDefinition,
        skinStore: EdgeSkinStore = .shared
    ) -> NSImage? {
        loadImage(
            for: skin,
            skinStore: skinStore,
            cache: thumbnailCache,
            maxPixelSize: Self.thumbnailMaxPixelSize,
            bucketTag: "thumb"
        )
    }

    /// Crisp square focal portrait crop for the Dynamic Island's `.compact` circular avatar badge,
    /// anchored to `skin.background.alignment` so portrait character heads/faces stay centered and recognizable.
    public func islandAvatarImage(
        for skin: EdgeSkinDefinition,
        skinStore: EdgeSkinStore = .shared
    ) -> NSImage? {
        guard let spec = skin.background,
              let url = skinStore.backgroundImageURL(for: skin) else {
            return nil
        }
        let cacheKey = Self.cacheKey(bucketTag: "island-avatar-\(spec.alignment.rawValue)", skinID: skin.id, url: url)
        let nsKey = cacheKey as NSString
        if let cached = islandAvatarCache.object(forKey: nsKey) {
            return cached
        }
        guard let source = backgroundImage(for: skin, skinStore: skinStore),
              let cgImage = source.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return nil
        }
        let cropped = Self.cropFocalAvatar(from: cgImage, alignment: spec.alignment)
        let cost = max(1, cropped.bytesPerRow * cropped.height)
        let image = NSImage(
            cgImage: cropped,
            size: NSSize(width: CGFloat(cropped.width) / 2.0, height: CGFloat(cropped.height) / 2.0)
        )
        islandAvatarCache.setObject(image, forKey: nsKey, cost: cost)
        return image
    }

    /// Unclipped hero character banner crop for `.peek` / `.expanded` Dynamic Island backdrops,
    /// preserving the character's head, face, shoulders, and iconic aura using `skin.background.alignment`.
    public func islandBannerImage(
        for skin: EdgeSkinDefinition,
        skinStore: EdgeSkinStore = .shared
    ) -> NSImage? {
        guard let spec = skin.background,
              let url = skinStore.backgroundImageURL(for: skin) else {
            return nil
        }
        let cacheKey = Self.cacheKey(bucketTag: "island-banner-\(spec.alignment.rawValue)", skinID: skin.id, url: url)
        let nsKey = cacheKey as NSString
        if let cached = islandBannerCache.object(forKey: nsKey) {
            return cached
        }
        guard let source = backgroundImage(for: skin, skinStore: skinStore),
              let cgImage = source.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return nil
        }
        let cropped = Self.cropFocalBanner(from: cgImage, alignment: spec.alignment)
        let cost = max(1, cropped.bytesPerRow * cropped.height)
        let image = NSImage(
            cgImage: cropped,
            size: NSSize(width: CGFloat(cropped.width) / 2.0, height: CGFloat(cropped.height) / 2.0)
        )
        islandBannerCache.setObject(image, forKey: nsKey, cost: cost)
        return image
    }

    public func purge() {
        backgroundCache.removeAllObjects()
        thumbnailCache.removeAllObjects()
        islandAvatarCache.removeAllObjects()
        islandBannerCache.removeAllObjects()
        missingKeys.removeAll(keepingCapacity: false)
    }

    private func loadImage(
        for skin: EdgeSkinDefinition,
        skinStore: EdgeSkinStore,
        cache: NSCache<NSString, NSImage>,
        maxPixelSize: Int,
        bucketTag: String
    ) -> NSImage? {
        guard skin.background != nil,
              let url = skinStore.backgroundImageURL(for: skin) else {
            return nil
        }

        let cacheKey = Self.cacheKey(bucketTag: bucketTag, skinID: skin.id, url: url)
        let nsKey = cacheKey as NSString

        if let cached = cache.object(forKey: nsKey) {
            return cached
        }
        if missingKeys.contains(cacheKey) {
            return nil
        }

        guard let loaded = Self.downsampleImage(at: url, maxPixelSize: maxPixelSize) else {
            if missingKeys.count >= 128 {
                missingKeys.removeAll(keepingCapacity: false)
            }
            missingKeys.insert(cacheKey)
            return nil
        }

        cache.setObject(loaded.image, forKey: nsKey, cost: loaded.cost)
        return loaded.image
    }

    internal static func cacheKey(bucketTag: String, skinID: String, url: URL) -> String {
        let stdPath = url.standardizedFileURL.path
        let attrs = try? FileManager.default.attributesOfItem(atPath: stdPath)
        let mtime = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        return "\(bucketTag)|\(skinID)|\(stdPath)|\(mtime)|\(size)"
    }

    private static func downsampleImage(
        at url: URL,
        maxPixelSize: Int
    ) -> (image: NSImage, cost: Int)? {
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
            kCGImageSourceThumbnailMaxPixelSize: max(32, maxPixelSize),
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOpts as CFDictionary),
              cgImage.width > 0,
              cgImage.height > 0 else {
            return nil
        }

        let cost = max(1, cgImage.bytesPerRow * cgImage.height)
        let image = NSImage(
            cgImage: cgImage,
            size: NSSize(
                width: CGFloat(cgImage.width) / 2.0,
                height: CGFloat(cgImage.height) / 2.0
            )
        )
        return (image, cost)
    }

    /// Computes a tight square crop targeting the character's head/face focal zone in CGImage top-left coordinates.
    private static func cropFocalAvatar(
        from cgImage: CGImage,
        alignment: EdgeSkinBackgroundAlignment
    ) -> CGImage {
        let w = CGFloat(cgImage.width)
        let h = CGFloat(cgImage.height)
        guard w > 8, h > 8 else { return cgImage }

        let isPortrait = h > w * 1.15
        let side: CGFloat = isPortrait ? (w * 0.72) : (min(w, h) * 0.88)

        let cropX: CGFloat = {
            switch alignment {
            case .leading, .topLeading, .bottomLeading:
                return min(max(0, w * 0.04), w - side)
            case .trailing, .topTrailing, .bottomTrailing:
                return max(0, w - side - w * 0.04)
            case .center, .top, .bottom:
                return max(0, (w - side) * 0.5)
            }
        }()

        let cropY: CGFloat = {
            if isPortrait {
                switch alignment {
                case .bottom, .bottomLeading, .bottomTrailing:
                    // Portrait 9:16 character wallpapers reserve upper ~45% for sky negative space
                    // and place the character's head/face around 45%–78% from top.
                    return min(max(0, h * 0.44), h - side)
                case .top, .topLeading, .topTrailing:
                    return min(max(0, h * 0.06), h - side)
                case .center, .leading, .trailing:
                    return max(0, (h - side) * 0.5)
                }
            } else {
                switch alignment {
                case .top, .topLeading, .topTrailing:
                    return 0
                case .bottom, .bottomLeading, .bottomTrailing:
                    return max(0, h - side)
                case .center, .leading, .trailing:
                    return max(0, (h - side) * 0.5)
                }
            }
        }()

        let rect = CGRect(
            x: cropX.rounded(.down),
            y: cropY.rounded(.down),
            width: min(w, side.rounded()),
            height: min(h, side.rounded())
        ).intersection(CGRect(x: 0, y: 0, width: w, height: h))

        return cgImage.cropping(to: rect) ?? cgImage
    }

    /// Computes a wide hero crop preserving the full character upper body, face, and iconic energy/aura
    /// without clipping the subject in the horizontal `.peek`/`.expanded` Dynamic Island.
    private static func cropFocalBanner(
        from cgImage: CGImage,
        alignment: EdgeSkinBackgroundAlignment
    ) -> CGImage {
        let w = CGFloat(cgImage.width)
        let h = CGFloat(cgImage.height)
        guard w > 8, h > 8 else { return cgImage }

        // Landscape or square artwork already fits wide banners naturally.
        guard h > w * 1.15 else { return cgImage }

        let cropH = min(h, (h * 0.46).rounded())
        let cropY: CGFloat = {
            switch alignment {
            case .bottom, .bottomLeading, .bottomTrailing:
                // Captures 44%..90% of vertical height: full head/hair/ears, face, shoulders, weapons & aura.
                return min(max(0, (h * 0.44).rounded(.down)), h - cropH)
            case .top, .topLeading, .topTrailing:
                return 0
            case .center, .leading, .trailing:
                return max(0, ((h - cropH) * 0.5).rounded(.down))
            }
        }()

        let rect = CGRect(x: 0, y: cropY, width: w, height: cropH)
            .intersection(CGRect(x: 0, y: 0, width: w, height: h))
        return cgImage.cropping(to: rect) ?? cgImage
    }
}
