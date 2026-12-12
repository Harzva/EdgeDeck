import AppKit
import EdgeDeckCore
import SwiftUI

/// Shared media destination and migration controls for the dock and drawer settings surfaces.
internal struct EdgeMediaLocationSettingsCardView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    @State private var isAvailable = false
    @State private var freeBytes: Int64 = 0
    @State private var statusMessage = "正在检查存储位置…"
    @State private var isMigrating = false
    @State private var feedbackMessage: String?
    @State private var feedbackIsError = false

    private var paths: EdgeAppPaths { .shared }

    private var tokens: EdgeSkinTokens {
        EdgeChromePalette.tokens(for: appearanceMode, activeSkin: activeSkin, colorScheme: colorScheme)
    }

    var body: some View {
        let tokens = self.tokens
        EdgeGlassCard(cornerRadius: EdgeArchitecturalMetrics.innerCardCornerRadius, padding: 13) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 7) {
                    Image(systemName: "externaldrive")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(tokens.accent)
                    Text("媒体保存位置")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(tokens.primaryText)
                    Spacer(minLength: 6)
                    Circle()
                        .fill(isAvailable ? Color.green : Color.orange)
                        .frame(width: 7, height: 7)
                    Text(isAvailable ? "已连接" : (paths.hasMediaLocation ? "不可用" : "未设置外置盘"))
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(isAvailable ? tokens.secondaryText : tokens.tertiaryText)
                }

                Text(paths.mediaRootURL.path)
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(tokens.secondaryText)
                    .textSelection(.enabled)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .accessibilityIdentifier("edgedeck.media.rootPath")

                HStack(spacing: 5) {
                    Image(systemName: isAvailable ? "internaldrive" : "exclamationmark.triangle")
                        .font(.system(size: 9.5, weight: .semibold))
                    Text(isAvailable ? "剩余空间 \(Self.formatBytes(freeBytes))" : statusMessage)
                        .font(.system(size: 10.5))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button {
                        refreshStatus()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .buttonStyle(EdgeIconButtonStyle(size: 22))
                    .help("重新检查外置媒体存储")
                    .accessibilityIdentifier("edgedeck.media.refresh")
                }
                .foregroundStyle(isAvailable ? tokens.secondaryText : tokens.tertiaryText)

                Text("配置后，截图、剪贴板图片、导入图片、收藏图片、录屏、GIF 和净版视频会保存在这里。系统截图仍由 macOS 决定保存位置，EdgeDeck 只读取你授权的目录。")
                    .font(.system(size: 10))
                    .foregroundStyle(tokens.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)

                Text("外置存储不可用时，相关写入会停止，不会改存到内置盘。")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(tokens.tertiaryText)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 7) {
                    Button(paths.hasMediaLocation ? "更改位置…" : "选择位置…") {
                        chooseMediaLocation()
                    }
                    .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                    .accessibilityIdentifier("edgedeck.media.chooseLocation")

                    Button("打开目录") {
                        NSWorkspace.shared.open(paths.mediaRootURL)
                    }
                    .buttonStyle(EdgeTextActionButtonStyle())
                    .disabled(!isAvailable && paths.hasMediaLocation)
                    .accessibilityIdentifier("edgedeck.media.openLocation")
                }

                HStack(spacing: 7) {
                    Spacer(minLength: 0)
                    Button {
                        migrateHistory()
                    } label: {
                        if isMigrating {
                            ProgressView().controlSize(.small).scaleEffect(0.8)
                        } else {
                            Text("迁移历史素材…")
                        }
                    }
                    .buttonStyle(EdgeTextActionButtonStyle())
                    .disabled(!isAvailable || isMigrating)
                    .help("复制并核验旧素材，完成前会保留旧文件")
                    .accessibilityIdentifier("edgedeck.media.migrateHistory")
                }

                if let feedbackMessage {
                    Text(feedbackMessage)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(feedbackIsError ? Color.orange : tokens.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("edgedeck.media.feedback")
                }
            }
        }
        .task {
            refreshStatus()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                guard !Task.isCancelled else { break }
                refreshStatus()
            }
        }
    }

    private func refreshStatus() {
        let status = paths.mediaStatus()
        isAvailable = status.available
        freeBytes = status.freeBytes
        statusMessage = status.message
    }

    private func chooseMediaLocation() {
        let panel = NSOpenPanel()
        panel.title = "选择媒体保存目录"
        panel.message = "选择已挂载的外置磁盘根目录，或磁盘上的现有媒体文件夹。设置会立即用于新的截图和录屏。"
        panel.prompt = "设为保存位置"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.directoryURL = paths.hasMediaLocation ? paths.mediaRootURL : nil

        guard panel.runModal() == .OK, let selectedURL = panel.url else { return }
        do {
            try EdgeMediaMigration.shared.select(selectedURL)
            feedbackIsError = false
            feedbackMessage = "媒体保存位置已更新。历史文件会保留，迁移可单独启动。"
            refreshStatus()
        } catch {
            feedbackIsError = true
            feedbackMessage = error.localizedDescription
            refreshStatus()
        }
    }

    private func migrateHistory() {
        guard !isMigrating else { return }
        isMigrating = true
        feedbackMessage = nil
        Task { @MainActor in
            defer { isMigrating = false }
            do {
                feedbackMessage = try await EdgeMediaMigration.shared.migrate()
                feedbackIsError = false
            } catch {
                feedbackMessage = error.localizedDescription
                feedbackIsError = true
            }
            refreshStatus()
        }
    }

    private static func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useGB, .useTB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: max(0, bytes))
    }
}
