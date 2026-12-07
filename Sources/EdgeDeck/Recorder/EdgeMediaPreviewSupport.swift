import AppKit
import AVFoundation
import AVKit
import ImageIO
import SwiftUI

// MARK: - Thumbnail Cache

@MainActor
public final class EdgeMediaThumbnailCache {
    public static let shared = EdgeMediaThumbnailCache()

    private let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 64
        return c
    }()

    private init() {}

    public func thumbnail(for url: URL, maxPixelSize: CGFloat = 240) async -> NSImage? {
        let key = "\(url.path)#\(Int(maxPixelSize))" as NSString
        if let hit = cache.object(forKey: key) { return hit }

        let ext = url.pathExtension.lowercased()
        let cg: CGImage?
        if ext == "gif" {
            cg = await Task.detached(priority: .utility) {
                Self.gifFirstFrame(url: url, maxPixelSize: maxPixelSize)
            }.value
        } else if ["mp4", "mov", "m4v"].contains(ext) {
            cg = await Self.videoFrame(url: url, maxPixelSize: maxPixelSize)
        } else {
            cg = await Task.detached(priority: .utility) {
                Self.gifFirstFrame(url: url, maxPixelSize: maxPixelSize)
            }.value
        }
        guard let cg else { return nil }
        let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        cache.setObject(image, forKey: key)
        return image
    }

    nonisolated private static func gifFirstFrame(url: URL, maxPixelSize: CGFloat) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }

    nonisolated private static func videoFrame(url: URL, maxPixelSize: CGFloat) async -> CGImage? {
        let asset = AVURLAsset(url: url)
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: maxPixelSize, height: maxPixelSize)
        let times = [CMTime(seconds: 0.25, preferredTimescale: 600), CMTime.zero]
        for t in times {
            if let result = try? await gen.image(at: t) {
                return result.image
            }
        }
        return nil
    }
}

// MARK: - Thumbnail View

public struct EdgeMediaThumbnailView: View {
    private let url: URL
    private let cornerRadius: CGFloat
    private let showPlayBadge: Bool
    private let badgeLabel: String?
    @State private var image: NSImage?

    public init(url: URL, cornerRadius: CGFloat = 6, showPlayBadge: Bool = true, badgeLabel: String? = nil) {
        self.url = url
        self.cornerRadius = cornerRadius
        self.showPlayBadge = showPlayBadge
        self.badgeLabel = badgeLabel
    }

    public var body: some View {
        ZStack {
            if let image {
                GeometryReader { geo in
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                }
            } else {
                LinearGradient(
                    colors: [Color(red: 0.14, green: 0.16, blue: 0.20), Color(red: 0.08, green: 0.09, blue: 0.12)],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                )
                Image(systemName: "film")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.35))
            }
            if showPlayBadge {
                Circle()
                    .fill(Color.black.opacity(0.38))
                    .frame(width: 20, height: 20)
                    .overlay(
                        Image(systemName: "play.fill")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(Color.white.opacity(0.92))
                            .offset(x: 0.5)
                    )
            }
            if let badgeLabel {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        Text(badgeLabel)
                            .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Capsule(style: .continuous).fill(Color.black.opacity(0.55)))
                            .padding(3)
                    }
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5)
        )
        .task(id: url) {
            image = await EdgeMediaThumbnailCache.shared.thumbnail(for: url, maxPixelSize: 240)
        }
    }
}

// MARK: - Preview Window

@MainActor
public final class EdgeMediaPreviewWindowController: NSObject, NSWindowDelegate {
    public static let shared = EdgeMediaPreviewWindowController()

    private var window: NSWindow?
    private var player: AVPlayer?
    private var currentURL: URL?

    private override init() { super.init() }

    public func preview(url: URL, title: String? = nil) {
        closeWindow()
        currentURL = url

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 480),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        win.title = title ?? url.lastPathComponent
        win.isReleasedWhenClosed = false
        win.appearance = NSAppearance(named: .darkAqua)
        win.backgroundColor = NSColor(calibratedWhite: 0.07, alpha: 1)
        win.level = .floating
        win.minSize = NSSize(width: 360, height: 260)
        win.delegate = self

        let content = NSView(frame: NSRect(x: 0, y: 0, width: 720, height: 480))
        content.autoresizingMask = [.width, .height]

        let bar = NSStackView()
        bar.orientation = .horizontal
        bar.spacing = 8
        bar.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
        bar.translatesAutoresizingMaskIntoConstraints = false
        for (label, action) in [
            ("复制路径", #selector(copyPath)),
            ("在访达显示", #selector(revealInFinder)),
            ("关闭 (Esc)", #selector(closeAction))
        ] {
            let b = NSButton(title: label, target: self, action: action)
            b.bezelStyle = .rounded
            b.controlSize = .small
            if label.hasPrefix("关闭") { b.keyEquivalent = "\u{1b}" }
            bar.addArrangedSubview(b)
        }

        let media: NSView
        let ext = url.pathExtension.lowercased()
        if ext == "gif" {
            let iv = NSImageView()
            iv.animates = true
            iv.imageScaling = .scaleProportionallyUpOrDown
            iv.image = NSImage(contentsOf: url)
            media = iv
        } else {
            let pv = AVPlayerView()
            pv.controlsStyle = .inline
            pv.showsFullScreenToggleButton = true
            let p = AVPlayer(url: url)
            pv.player = p
            player = p
            media = pv
            p.play()
        }
        media.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(media)
        content.addSubview(bar)
        NSLayoutConstraint.activate([
            bar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            bar.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            media.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            media.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            media.topAnchor.constraint(equalTo: content.topAnchor),
            media.bottomAnchor.constraint(equalTo: bar.topAnchor)
        ])
        win.contentView = content
        win.center()
        window = win
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }

    @objc private func copyPath() {
        guard let url = currentURL else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.path, forType: .string)
    }

    @objc private func revealInFinder() {
        guard let url = currentURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    @objc private func closeAction() { closeWindow() }

    private func closeWindow() {
        guard let w = window else { return }
        window = nil
        w.delegate = nil
        teardown()
        w.orderOut(nil)
        w.contentView = nil
    }

    private func teardown() {
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        currentURL = nil
    }

    public func windowWillClose(_ notification: Notification) {
        window?.contentView = nil
        window = nil
        teardown()
    }
}
