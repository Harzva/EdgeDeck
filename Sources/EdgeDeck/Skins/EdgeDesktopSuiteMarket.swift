import AppKit
import EdgeDeckCore
import SwiftUI

@MainActor
struct EdgeDesktopSuiteMarket: View {
    @ObservedObject var store: EdgeSkinStore
    @ObservedObject var preferences: EdgeDeckPreferences
    let tokens: EdgeChromeTokens
    let showSuites: Bool
    let onSkinApplied: (@MainActor (EdgeSkinDefinition) -> Void)?

    @State private var preview: PreviewItem?
    @State private var pending: Pending?
    @State private var feedback: String?
    @State private var feedbackIsError = false
    @State private var includeWallpaper = false

    private struct PreviewItem: Identifiable {
        let id: String
        let name: String
        let draft: EdgeThemePreviewDraft
    }

    private var snapshotComposition: PreviewItem? {
        let args = ProcessInfo.processInfo.arguments
        guard EdgeDeckLaunchArguments.isSkinsSnapshot(args),
              let param = args.first(where: { $0.hasPrefix("--snapshot-preview-suite=") }) else { return nil }
        let id = String(param.dropFirst("--snapshot-preview-suite=".count))
        guard let set = store.triEdgeSets.first(where: { $0.setId == id }) else { return nil }
        var draft = EdgeThemePreviewDraft(wallpaperID: set.wallpaper?.id, left: set.edges.left,
                                          right: set.edges.right, top: set.edges.top)
        if let opt = args.first(where: { $0.hasPrefix("--snapshot-preview-right=") }),
           let replacement = store.skin(for: String(opt.dropFirst("--snapshot-preview-right=".count))) {
            draft.right = replacement.id
        }
        return PreviewItem(id: id, name: set.setName, draft: draft)
    }

    private struct Pending {
        let wallpaper: EdgeDesktopWallpaper
        let set: EdgeTriEdgeSkinSet?
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(showSuites ? "主题四件套" : "桌面壁纸")
                    .font(.system(size: 21, weight: .bold))
                    .foregroundStyle(tokens.primaryText)
                Text(showSuites
                     ? "卡片展示桌面与三边。点图可换件预览，整套应用时默认不换系统壁纸。"
                     : "按当前三边皮肤预览。设为桌面只换主屏，不改变边栏。")
                    .font(.system(size: 12))
                    .foregroundStyle(tokens.secondaryText)
                if let feedback {
                    Text(feedback)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(feedbackIsError ? Color.red : tokens.accent)
                        .accessibilityIdentifier("edgedeck.skins.applyFeedback")
                }
                if showSuites {
                    Toggle("整套应用时也换桌面壁纸", isOn: $includeWallpaper)
                        .font(.system(size: 12))
                        .foregroundStyle(tokens.primaryText)
                        .accessibilityIdentifier("edgedeck.skins.includeDesktopWallpaper")
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 270), spacing: 12)], spacing: 12) {
                        ForEach(store.triEdgeSets) { set in
                            suiteCard(set)
                        }
                    }
                } else if store.desktopWallpapers.isEmpty {
                    Text("当前没有可用的桌面壁纸。")
                        .foregroundStyle(tokens.secondaryText)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 238), spacing: 12)], spacing: 12) {
                        ForEach(store.desktopWallpapers) { wallpaper in
                            wallpaperCard(wallpaper)
                        }
                    }
                }
            }
            .padding(8)
        }
        .accessibilityIdentifier(showSuites ? "edgedeck.skins.suiteMarket" : "edgedeck.skins.desktopWallpaperMarket")
        .sheet(item: $preview) { item in
            CompositionSheet(store: store, name: item.name, initial: item.draft)
        }
        .overlay {
            if let item = snapshotComposition {
                ZStack {
                    Color.black.opacity(0.56)
                    CompositionSheet(store: store, name: item.name, initial: item.draft)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                        .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(tokens.hairline, lineWidth: 1) }
                }
            }
        }
        .confirmationDialog(pending?.set == nil ? "更换主屏桌面壁纸？" : "应用四件套并更换主屏桌面？",
                            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
                            titleVisibility: .visible, presenting: pending) { item in
            Button(item.set == nil ? "确认更换壁纸" : "确认应用四件套") {
                applyWallpaper(item)
            }
            Button("取消", role: .cancel) {}
        } message: { item in
            Text("壁纸：「\(item.wallpaper.name)」。\(item.set == nil ? "边栏不变。" : "同时更换左栏、右栏和顶栏皮肤。")")
        }
    }

    private func title(_ name: String) -> some View {
        Text(name)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(tokens.primaryText)
    }

    private func compositionButton(_ wallpaper: EdgeDesktopWallpaper?, set: EdgeTriEdgeSkinSet? = nil) -> some View {
        let draft = EdgeThemePreviewDraft(
            wallpaperID: wallpaper?.id,
            left: set?.edges.left ?? store.resolvedSkinID(for: .left),
            right: set?.edges.right ?? store.resolvedSkinID(for: .right),
            top: set?.edges.top ?? store.resolvedSkinID(for: .top)
        )
        let label = set?.setName ?? wallpaper?.name ?? "桌面组合"
        return Button {
            preview = PreviewItem(id: set?.setId ?? wallpaper?.id ?? "desktop", name: label, draft: draft)
        } label: {
            EdgeDesktopSetPreview(store: store, draft: draft, detailed: false)
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(6)
                        .background(.black.opacity(0.53), in: RoundedRectangle(cornerRadius: 5))
                        .padding(5)
                }
        }
        .buttonStyle(.plain)
        .help("展开组合预览，可临时换件")
        .accessibilityLabel("预览 \(label) 的桌面和三边")
        .accessibilityIdentifier("edgedeck.skins.preview.\(set?.setId ?? wallpaper?.id ?? "desktop")")
    }

    private func wallpaperCard(_ wallpaper: EdgeDesktopWallpaper) -> some View {
        EdgeGlassCard(cornerRadius: 12, padding: 10) {
            VStack(alignment: .leading, spacing: 8) {
                compositionButton(wallpaper)
                HStack {
                    title(wallpaper.name).lineLimit(1)
                    Spacer(minLength: 5)
                    Button("设为桌面") { pending = Pending(wallpaper: wallpaper, set: nil) }
                        .buttonStyle(EdgeTextActionButtonStyle())
                        .accessibilityIdentifier("edgedeck.skins.setWallpaper.\(wallpaper.id)")
                }
            }
        }
    }

    private func suiteCard(_ set: EdgeTriEdgeSkinSet) -> some View {
        let wallpaper = set.wallpaper.flatMap { store.desktopWallpaperURL(for: $0) == nil ? nil : $0 }
        return EdgeGlassCard(cornerRadius: 12, padding: 10) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    title(set.setName)
                    Spacer()
                    Text(wallpaper == nil ? "三边" : "四件套")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(tokens.accent)
                }
                compositionButton(wallpaper, set: set)
                ForEach(EdgeDockSide.allCases) { side in
                    let id = set.edges.skinID(for: side)
                    let applied = preferences.edgeSkinOverrides[side.rawValue] == id
                    HStack(spacing: 6) {
                        Text(sideLabel(side))
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(tokens.accent)
                        Text(store.skin(for: id)?.name ?? "皮肤缺失")
                            .font(.system(size: 11))
                            .foregroundStyle(tokens.secondaryText)
                            .lineLimit(1)
                        Spacer(minLength: 3)
                        Button(applied ? "取消独立应用" : "只用此栏") {
                            if store.selectEdgeSkin(id: applied ? nil : id, for: side) {
                                onSkinApplied?(store.activeSkin)
                                report(applied ? "\(sideLabel(side))恢复跟随默认" : "只更换了\(sideLabel(side))")
                            }
                        }
                        .buttonStyle(EdgeTextActionButtonStyle())
                        .disabled(store.skin(for: id) == nil)
                        .accessibilityIdentifier("edgedeck.skins.suiteSide.\(set.setId).\(side.rawValue)")
                    }
                }
                HStack {
                    if let wallpaper {
                        Button("只用壁纸") { pending = Pending(wallpaper: wallpaper, set: nil) }
                            .buttonStyle(EdgeTextActionButtonStyle())
                    }
                    Spacer(minLength: 0)
                    Button(includeWallpaper && wallpaper != nil ? "应用整套" : "应用三边") {
                        if includeWallpaper, let wallpaper {
                            pending = Pending(wallpaper: wallpaper, set: set)
                        } else if store.applySetEdges(set) {
                            onSkinApplied?(store.activeSkin)
                            report("已应用「\(set.setName)」三边，桌面壁纸未改")
                        }
                    }
                    .buttonStyle(EdgeTextActionButtonStyle())
                    .disabled(!store.canApplyEdges(in: set))
                    .accessibilityIdentifier("edgedeck.skins.useSuite.\(set.setId)")
                }
            }
        }
    }

    private func sideLabel(_ side: EdgeDockSide) -> String {
        switch side {
        case .left: "左栏"
        case .right: "右栏"
        case .top: "顶栏"
        }
    }

    private func applyWallpaper(_ request: Pending) {
        guard let source = store.desktopWallpaperURL(for: request.wallpaper),
              let screen = NSScreen.screens.first,
              request.set.map(store.canApplyEdges(in:)) ?? true else {
            report("桌面壁纸、主屏或边栏资源不可用，尚未应用", error: true)
            return
        }
        do {
            let local = try EdgeDesktopWallpaperFiles.prepare(source, in: store.paths.baseURL)
            let workspace = NSWorkspace.shared
            let options = workspace.desktopImageOptions(for: screen) ?? [:]
            try workspace.setDesktopImageURL(local, for: screen, options: options)
            if let set = request.set {
                store.applySetEdges(set)
                onSkinApplied?(store.activeSkin)
                report("已应用「\(set.setName)」四件套")
            } else {
                report("已更换主屏桌面，边栏未改")
            }
        } catch {
            report("macOS 未能设置壁纸：\(error.localizedDescription)", error: true)
        }
    }

    private func report(_ text: String, error: Bool = false) {
        feedback = text
        feedbackIsError = error
    }

    private struct CompositionSheet: View {
        @ObservedObject var store: EdgeSkinStore
        @Environment(\.dismiss) private var dismiss
        let name: String
        let initial: EdgeThemePreviewDraft
        @State private var draft: EdgeThemePreviewDraft

        init(store: EdgeSkinStore, name: String, initial: EdgeThemePreviewDraft) {
            self.store = store
            self.name = name
            self.initial = initial
            self._draft = State(initialValue: initial)
        }

        var body: some View {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(name).font(.title2.bold())
                        Text("搭配预览 · 不改变已应用的皮肤、边栏开关或系统壁纸")
                            .foregroundStyle(.secondary)
                            .font(.caption)
                    }
                    Spacer()
                    Menu("载入套件") {
                        ForEach(store.triEdgeSets) { set in
                            Button(set.setName) {
                                let wallpaper = set.wallpaper.flatMap { store.desktopWallpaperURL(for: $0) == nil ? nil : $0 }
                                draft = EdgeThemePreviewDraft(wallpaperID: wallpaper?.id,
                                                             left: set.edges.left, right: set.edges.right, top: set.edges.top)
                            }
                        }
                    }
                    .accessibilityIdentifier("edgedeck.preview.loadSuite")
                }
                EdgeDesktopSetPreview(store: store, draft: draft, detailed: true)
                HStack(alignment: .top, spacing: 14) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("桌面壁纸").font(.caption.bold())
                        Picker("桌面壁纸", selection: $draft.wallpaperID) {
                            Text("中性背景").tag(String?.none)
                            ForEach(store.desktopWallpapers) { wallpaper in
                                Text(wallpaper.name).tag(Optional(wallpaper.id))
                            }
                        }.labelsHidden().accessibilityIdentifier("edgedeck.preview.wallpaper")
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    skinPicker("左栏", selection: $draft.left, id: "left")
                    skinPicker("右栏", selection: $draft.right, id: "right")
                    skinPicker("顶栏", selection: $draft.top, id: "top")
                }
                HStack {
                    Button("恢复原搭配") { draft = initial }.disabled(draft == initial)
                    Spacer()
                    Button("关闭预览") { dismiss() }.keyboardShortcut(.cancelAction)
                }
            }
            .padding(20)
            .frame(width: 720)
            .accessibilityIdentifier("edgedeck.preview.compositionSheet")
        }

        private func skinPicker(_ title: String, selection: Binding<String>, id: String) -> some View {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.caption.bold())
                Picker(title, selection: selection) {
                    ForEach(store.skins) { skin in
                        Text(skin.name).tag(skin.id)
                    }
                }.labelsHidden().accessibilityIdentifier("edgedeck.preview.\(id)")
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
