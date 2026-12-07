import AppKit
import SwiftUI

struct EdgeRecordableWindowAppIcon: View {
    let window: EdgeRecordableWindow
    let size: CGFloat

    @MainActor
    private var iconImage: NSImage? {
        let workspace = NSWorkspace.shared
        let iconCache = EdgePinnedIconCache.shared

        if let appPath = window.appPath, FileManager.default.fileExists(atPath: appPath) {
            return iconCache.fileIcon(forPath: appPath)
        }

        if let runningApp = workspace.runningApplications.first(where: { $0.processIdentifier == window.pid }) {
            if let bundleURL = runningApp.bundleURL, FileManager.default.fileExists(atPath: bundleURL.path) {
                return iconCache.fileIcon(forPath: bundleURL.path)
            }
            if let icon = runningApp.icon {
                return icon
            }
        }

        if let bundleIdentifier = window.bundleIdentifier,
           let appURL = workspace.urlForApplication(withBundleIdentifier: bundleIdentifier) {
            return iconCache.fileIcon(forPath: appURL.path)
        }

        return nil
    }

    var body: some View {
        Group {
            if let iconImage {
                Image(nsImage: iconImage)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
            } else {
                Image(systemName: "macwindow")
                    .font(.system(size: size * 0.58, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct EdgeRecordableWindowPreview: View {
    let window: EdgeRecordableWindow
    let source: EdgeWindowPreviewSource

    @State private var image: CGImage?
    @State private var expanded = false

    var body: some View {
        Button {
            expanded = true
        } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 5).fill(.secondary.opacity(0.12))
                if let image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .scaledToFit()
                } else {
                    Image(systemName: "macwindow")
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                }
                EdgeRecordableWindowAppIcon(window: window, size: 18)
                    .padding(2)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.62), lineWidth: 0.75)
                    }
                    .shadow(color: .black.opacity(0.24), radius: 2, y: 1)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding(2)
            }
            .frame(width: 68, height: 42)
            .clipShape(RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
        .disabled(image == nil)
        .accessibilityLabel("查看「\(window.displayTitle)」的窗口预览")
        .help(image == nil ? "暂无窗口预览" : "点击放大窗口预览")
        .popover(isPresented: $expanded) {
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 300, height: 200)
                    .padding(6)
                    .accessibilityLabel(window.displayTitle)
            }
        }
        .task(id: ObjectIdentifier(source)) {
            image = nil
            let still = await source.image(for: window)
            guard !Task.isCancelled else { return }
            image = still
        }
    }
}
