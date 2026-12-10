import AppKit
import EdgeDeckCore
import SwiftUI

/// An intentionally local draft. Mutating it never writes preferences or sets a wallpaper.
struct EdgeThemePreviewDraft: Equatable {
    var wallpaperID: String?
    var left: String
    var right: String
    var top: String
}

@MainActor
struct EdgeDesktopSetPreview: View {
    @ObservedObject var store: EdgeSkinStore
    let draft: EdgeThemePreviewDraft
    let detailed: Bool
    @State private var desktop: LoadedDesktop?

    private struct LoadedDesktop {
        let url: URL
        let image: NSImage
    }

    private var wallpaperURL: URL? {
        guard let wallpaper = store.desktopWallpapers.first(where: { $0.id == draft.wallpaperID }) else { return nil }
        return store.desktopWallpaperURL(for: wallpaper)
    }

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let height = geo.size.height
            let rim: CGFloat = detailed ? 6 : 3
            let workWidth = max(1, width - rim * 2)
            let workHeight = max(1, height - rim * 2)
            scene(width: workWidth, height: workHeight)
                .clipShape(RoundedRectangle(cornerRadius: detailed ? 12 : 6))
                .position(x: width / 2, y: height / 2)
        }
        .aspectRatio(16 / 10, contentMode: .fit)
        .background(Color(red: 0.13, green: 0.15, blue: 0.19))
        .clipShape(RoundedRectangle(cornerRadius: detailed ? 16 : 9))
        .overlay {
            RoundedRectangle(cornerRadius: detailed ? 16 : 9)
                .strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
        }
        .task(id: wallpaperURL) {
            guard let url = wallpaperURL, let image = EdgeDesktopWallpaperFiles.thumbnail(for: url) else {
                desktop = nil
                return
            }
            desktop = LoadedDesktop(url: url, image: image)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("组合预览：桌面壁纸、左栏、右栏和顶栏")
        .accessibilityIdentifier("edgedeck.skins.desktopComposition")
    }

    private func scene(width w: CGFloat, height h: CGFloat) -> some View {
        let menu = max(9, h * 0.038)
        let panelWidth = w * 0.228
        let panelHeight = h * 0.74
        let panelY = h * 0.51
        let trayWidth = w * 0.43
        let trayHeight = h * 0.16
        let wallpaperURL = wallpaperURL
        return ZStack {
            LinearGradient(colors: [Color(red: 0.20, green: 0.26, blue: 0.38), Color(red: 0.08, green: 0.11, blue: 0.16)],
                           startPoint: .topTrailing, endPoint: .bottomLeading)
            if let desktop, desktop.url == wallpaperURL {
                Image(nsImage: desktop.image)
                    .resizable().scaledToFill()
                    .frame(width: w, height: h)
                    .clipped()
            }
            menuBar(width: w, height: menu)
                .position(x: w / 2, y: menu / 2)
            if let left = store.skin(for: draft.left) {
                MiniDeck(store: store, skin: left, side: .left, detailed: detailed)
                    .frame(width: panelWidth, height: panelHeight)
                    .position(x: panelWidth / 2, y: panelY)
            }
            if let right = store.skin(for: draft.right) {
                MiniDeck(store: store, skin: right, side: .right, detailed: detailed)
                    .frame(width: panelWidth, height: panelHeight)
                    .position(x: w - panelWidth / 2, y: panelY)
            }
            if let top = store.skin(for: draft.top) {
                MiniDeck(store: store, skin: top, side: .top, detailed: detailed)
                    .frame(width: trayWidth, height: trayHeight)
                    .position(x: w / 2, y: menu + trayHeight / 2)
            }
            dock(height: h)
                .position(x: w / 2, y: h * 0.949)
        }
        .frame(width: w, height: h)
        .clipped()
    }

    private func menuBar(width w: CGFloat, height h: CGFloat) -> some View {
        HStack(spacing: h * 0.42) {
            Image(systemName: "apple.logo")
            Text("Finder").fontWeight(.semibold)
            if detailed { Text("文件   编辑   显示") }
            Spacer(minLength: 0)
            Image(systemName: "wifi")
            Text("10:18").monospacedDigit()
        }
        .font(.system(size: h * 0.63))
        .foregroundStyle(.white.opacity(0.88))
        .padding(.horizontal, h * 0.48)
        .frame(width: w, height: h)
        .background(Color.black.opacity(0.55))
    }

    private func dock(height: CGFloat) -> some View {
        let icons = ["face.smiling", "safari", "calendar", "note.text", "photo.on.rectangle"]
        let size = max(5, height * 0.037)
        let colors: [Color] = [.blue, .cyan, .red, .orange, .purple]
        return HStack(spacing: size * 0.22) {
            ForEach(icons.indices, id: \.self) { i in
                Image(systemName: icons[i])
                    .font(.system(size: size * 0.63, weight: .medium))
                    .foregroundStyle(.white.opacity(0.93))
                    .frame(width: size, height: size)
                    .background(colors[i].opacity(0.77), in: RoundedRectangle(cornerRadius: size * 0.22))
            }
        }
        .padding(size * 0.22)
        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: size * 0.37))
        .overlay { RoundedRectangle(cornerRadius: size * 0.37).strokeBorder(.white.opacity(0.26), lineWidth: 0.5) }
    }
}

@MainActor
private struct MiniDeck: View {
    let store: EdgeSkinStore
    let skin: EdgeSkinDefinition
    let side: EdgeDockSide
    let detailed: Bool
    @State private var artwork: NSImage?
    @State private var loadedFor: String?
    var body: some View {
        let tokens = EdgeChromePalette.tokens(for: skin)
        return GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let r: CGFloat = detailed ? 10 : 5
            let inset = max(3, w * (side == .top ? 0.035 : 0.065))
            let small = max(4, w * (side == .top ? 0.025 : 0.090))
            ZStack(alignment: .topLeading) {
                LinearGradient(colors: [tokens.shellTop, tokens.baseTint], startPoint: .top, endPoint: .bottom)
                if let artwork, loadedFor == skin.id {
                    if side == .top {
                        Image(nsImage: artwork).resizable().scaledToFit()
                            .frame(width: w * 0.49, height: h)
                            .mask {
                                LinearGradient(colors: [.clear, .white, .white], startPoint: .leading, endPoint: .trailing)
                            }
                            .frame(width: w, height: h, alignment: .trailing)
                    } else {
                        Image(nsImage: artwork).resizable().scaledToFill()
                            .frame(width: w, height: h, alignment: .bottom)
                            .clipped()
                    }
                }
                LinearGradient(colors: [.black.opacity(0.76), .black.opacity(side == .top ? 0.22 : 0.05)],
                               startPoint: .top, endPoint: .bottom)
                if side == .top {
                    HStack(spacing: inset) {
                        Image(systemName: "rectangle.topthird.inset.filled")
                            .foregroundStyle(tokens.accent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("顶栏  ·  \(skin.name)")
                                .lineLimit(1)
                                .foregroundStyle(.white)
                            if detailed { Text("中转架     快速启动").foregroundStyle(.white.opacity(0.73)) }
                        }
                        Spacer(minLength: 0)
                    }
                    .font(.system(size: small, weight: .semibold))
                    .padding(inset)
                } else {
                    VStack(alignment: .leading, spacing: max(2, h * 0.025)) {
                        HStack(spacing: 2) {
                            Image(systemName: side.symbolName).foregroundStyle(tokens.accent)
                            Text(side == .left ? "左栏" : "右栏").foregroundStyle(.white)
                            Spacer(minLength: 0)
                        }.font(.system(size: small, weight: .semibold))
                        Text(skin.name)
                            .font(.system(size: small * 0.80, weight: .medium))
                            .foregroundStyle(.white.opacity(0.92))
                            .lineLimit(1)
                        miniRows(inset: inset, font: small, accent: tokens.accent)
                        Spacer(minLength: 0)
                    }.padding(inset)
                }
            }
            .frame(width: w, height: h)
            .clipShape(RoundedRectangle(cornerRadius: r))
            .overlay { RoundedRectangle(cornerRadius: r).strokeBorder(tokens.accent.opacity(0.73), lineWidth: detailed ? 1 : 0.65) }
            .shadow(color: .black.opacity(0.42), radius: detailed ? 9 : 3, y: 2)
        }
        .task(id: skin.id) {
            artwork = side == .top
                ? EdgeSkinBackgroundCache.shared.islandBannerImage(for: skin, skinStore: store)
                : EdgeSkinBackgroundCache.shared.thumbnailImage(for: skin, skinStore: store)
            loadedFor = skin.id
        }
    }

    private func miniRows(inset: CGFloat, font: CGFloat, accent: Color) -> some View {
        let rows = side == .left ? ["工作台", "应用", "文件"] : ["系统状态", "快捷工具", "随手记"]
        return VStack(alignment: .leading, spacing: max(2, inset * 0.36)) {
            ForEach(rows, id: \.self) { item in
                HStack(spacing: inset * 0.36) {
                    Circle().fill(accent).frame(width: font * 0.45, height: font * 0.45)
                    if detailed { Text(item).font(.system(size: font * 0.76)).lineLimit(1).foregroundStyle(.white) }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, inset * 0.42)
                .frame(height: font * 1.6)
                .background(.black.opacity(0.24), in: RoundedRectangle(cornerRadius: max(2, inset * 0.26)))
            }
        }
    }
}
