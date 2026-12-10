import AppKit
import CryptoKit
import Foundation
import ImageIO

public struct EdgeDesktopWallpaper: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

public enum EdgeDesktopWallpaperFiles {
    public static let maxBytes = 8 * 1024 * 1024

    public static func resolve(_ wallpaper: EdgeDesktopWallpaper, in root: URL) -> URL? {
        guard !wallpaper.name.isEmpty, wallpaper.name.count <= 90,
              !wallpaper.id.isEmpty, wallpaper.id.utf8.count <= 80,
              wallpaper.id.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }) else { return nil }
        let folder = root.appendingPathComponent("wallpapers", isDirectory: true)
        let file = folder.appendingPathComponent("\(wallpaper.id).jpg", isDirectory: false)
        let folderKeys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        guard let folderProperties = try? folder.resourceValues(forKeys: folderKeys),
              folderProperties.isDirectory == true,
              folderProperties.isSymbolicLink == false else { return nil }
        let fileKeys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        guard let properties = try? file.resourceValues(forKeys: fileKeys),
              properties.isRegularFile == true, properties.isSymbolicLink == false,
              let size = properties.fileSize, (1...maxBytes).contains(size) else { return nil }
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { return nil }
        let imageType = CGImageSourceGetType(source) as String?
        guard imageType == "public.jpeg", CGImageSourceGetCount(source) == 1 else { return nil }
        guard let metadata = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = metadata[kCGImagePropertyPixelWidth] as? Int,
              let height = metadata[kCGImagePropertyPixelHeight] as? Int else { return nil }
        guard (32...8192).contains(width), (32...4320).contains(height),
              width > height, width * height <= 24_000_000 else { return nil }
        return file
    }

    /// Retain an app-owned, content-addressed copy independently of updates.
    public static func prepare(_ source: URL, in appRoot: URL) throws -> URL {
        let data = try Data(contentsOf: source)
        guard data.count <= maxBytes, !data.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let folder = appRoot.appendingPathComponent("DesktopWallpapers", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let values = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink == false else { throw CocoaError(.fileWriteInvalidFileName) }
        let target = folder.appendingPathComponent("\(digest).jpg")
        try data.write(to: target, options: .atomic)
        return target
    }

    @MainActor
    public static func thumbnail(for url: URL) -> NSImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 640,
                kCGImageSourceShouldCacheImmediately: true,
              ] as CFDictionary) else { return nil }
        return NSImage(cgImage: cgImage, size: .zero)
    }
}
