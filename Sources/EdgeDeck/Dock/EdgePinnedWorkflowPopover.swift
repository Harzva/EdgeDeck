import AppKit
import EdgeDeckCore
import Foundation
import SwiftUI

/// Executes a pinned website's configured local CLI workflow (e.g. `wx-fetch auto <url>`)
/// without shell interpolation, tracking per-item state across popover opens/closes.
@MainActor
internal final class EdgePinnedWorkflowRunner: ObservableObject {
    enum RunState: Equatable {
        case idle
        case running(input: String, startedAt: Date)
        case succeeded(title: String, detail: String, outputPath: String?)
        case failed(message: String)
    }

    static let shared = EdgePinnedWorkflowRunner()

    @Published private(set) var states: [UUID: RunState] = [:]
    private var runningProcesses: [UUID: Process] = [:]

    private init() {}

    func state(for itemID: UUID) -> RunState {
        states[itemID] ?? .idle
    }

    func reset(for itemID: UUID) {
        if case .running = state(for: itemID) { return }
        states[itemID] = .idle
    }

    func cancel(for itemID: UUID) {
        if let proc = runningProcesses[itemID] {
            proc.terminate()
            runningProcesses.removeValue(forKey: itemID)
        }
        states[itemID] = .failed(message: "已取消工作流下载")
    }

    func run(itemID: UUID, commandSpec: String, userInput: String) {
        let trimmedInput = userInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedInput.isEmpty else {
            states[itemID] = .failed(message: "请先输入或粘贴视频号 / 公众号链接")
            return
        }
        if case .running = state(for: itemID) {
            return
        }

        let tokens = commandSpec
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
        guard let executablePath = tokens.first,
              FileManager.default.isExecutableFile(atPath: executablePath) else {
            states[itemID] = .failed(message: "找不到可执行工作流命令：\(tokens.first ?? commandSpec)")
            return
        }

        let fixedArgs = Array(tokens.dropFirst())
        let finalArgs = fixedArgs + [trimmedInput]
        states[itemID] = .running(input: trimmedInput, startedAt: Date())

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = finalArgs

        var env = ProcessInfo.processInfo.environment
        let userHome = NSHomeDirectory()
        env["HOME"] = userHome
        let basePath = env["PATH"] ?? "/usr/bin:/bin"
        env["PATH"] = "\(userHome)/.local/bin:/opt/homebrew/bin:/usr/local/bin:\(basePath)"
        process.environment = env

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        runningProcesses[itemID] = process

        Task.detached(priority: .userInitiated) {
            do {
                try process.run()
            } catch {
                await MainActor.run {
                    self.runningProcesses.removeValue(forKey: itemID)
                    self.states[itemID] = .failed(message: "启动工作流失败：\(error.localizedDescription)")
                }
                return
            }

            let outData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()

            let exitCode = process.terminationStatus
            let outText = String(data: outData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let errText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

            let parsedResult = Self.interpretOutput(exitCode: exitCode, stdout: outText, stderr: errText)
            await MainActor.run {
                self.runningProcesses.removeValue(forKey: itemID)
                if case .failed(let msg) = self.states[itemID], msg == "已取消工作流下载" {
                    return
                }
                self.states[itemID] = parsedResult
            }
        }
    }

    private nonisolated static func interpretOutput(exitCode: Int32, stdout: String, stderr: String) -> RunState {
        if let jsonStart = stdout.firstIndex(of: "{"),
           let data = String(stdout[jsonStart...]).data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let ok = (obj["ok"] as? Bool) ?? (exitCode == 0)
            if !ok {
                let err = (obj["error"] as? String) ?? "工作流执行失败（退出码 \(exitCode)）"
                return .failed(message: String(err.prefix(180)))
            }
            let kind = obj["kind"] as? String ?? ""
            if kind == "sph", let video = obj["video"] as? [String: Any] {
                let creator = (video["creator"] as? String) ?? "视频号"
                let duration = (video["duration_sec"] as? Double) ?? 0
                let sizeBytes = (video["size"] as? Int) ?? 0
                let sizeMB = Double(sizeBytes) / 1_048_576.0
                let filePath = video["file_path"] as? String
                let title = (video["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let shortTitle = title.isEmpty ? creator : String(title.prefix(34))
                let detail = String(format: "%@ · %.1fs · %.2f MB", creator, duration, sizeMB)
                return .succeeded(title: shortTitle, detail: detail, outputPath: filePath)
            }
            if let articles = obj["articles"] as? [[String: Any]], let first = articles.first {
                let count = (obj["count"] as? Int) ?? articles.count
                let account = (first["account"] as? String) ?? "公众号"
                let title = (first["title"] as? String) ?? "导出完成"
                let mdPath = first["article_md"] as? String
                return .succeeded(
                    title: String(title.prefix(34)),
                    detail: "\(account) · 共导出 \(count) 篇（含本地图片）",
                    outputPath: mdPath
                )
            }
            return .succeeded(title: "工作流已完成", detail: "已落盘到本地导出目录", outputPath: nil)
        }

        if exitCode == 0 {
            let snippet = stdout.isEmpty ? "已执行完毕" : String(stdout.prefix(80))
            return .succeeded(title: "工作流已完成", detail: snippet, outputPath: nil)
        }
        let errMsg = !stderr.isEmpty ? stderr : (!stdout.isEmpty ? stdout : "退出码 \(exitCode)")
        return .failed(message: String(errMsg.prefix(180)))
    }
}

/// Compact pill placed beside a pinned web workbench URL that opens a clean URL-input workflow popover.
internal struct EdgePinnedWorkflowTriggerButton: View {
    let item: EdgePinnedItem
    let workflowCommand: String
    let tokens: EdgeSkinTokens
    let emerald: Color
    let errorColor: Color

    @ObservedObject private var runner = EdgePinnedWorkflowRunner.shared
    @State private var isPopoverPresented: Bool = false
    @State private var inputURL: String = ""

    private var runState: EdgePinnedWorkflowRunner.RunState {
        runner.state(for: item.id)
    }

    var body: some View {
        let isDark = tokens.isDark
        let pillTint: Color = {
            switch runState {
            case .idle: return tokens.accent
            case .running: return tokens.accent
            case .succeeded: return emerald
            case .failed: return errorColor
            }
        }()

        Button {
            isPopoverPresented.toggle()
        } label: {
            HStack(spacing: 3.5) {
                switch runState {
                case .running:
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.72)
                        .frame(width: 11, height: 11)
                    Text("下载中")
                case .succeeded:
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 9.5, weight: .semibold))
                    Text("工作流")
                case .failed:
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 9.5, weight: .semibold))
                    Text("工作流")
                case .idle:
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 9.5, weight: .semibold))
                    Text("工作流")
                }
            }
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(pillTint)
            .padding(.horizontal, 7.5)
            .padding(.vertical, 3.5)
            .background(
                Capsule(style: .continuous)
                    .fill(pillTint.opacity(isDark ? 0.18 : 0.12))
            )
            .overlay(
                Capsule(style: .continuous)
                    .stroke(pillTint.opacity(isDark ? 0.34 : 0.24), lineWidth: 0.75)
            )
        }
        .buttonStyle(.plain)
        .help("打开工作流输入框，粘贴链接自动下载")
        .accessibilityLabel("\(item.title) 工作流下载")
        .popover(isPresented: $isPopoverPresented, arrowEdge: .trailing) {
            popoverBody
                .edgeTrackAuxiliarySurface(supportsCopyRoundTrip: true)
        }
    }

    private var popoverBody: some View {
        let isRunning: Bool = {
            if case .running = runState { return true }
            return false
        }()

        return VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 6) {
                Image(systemName: "bolt.horizontal.circle.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(tokens.accent)
                Text("自动下载工作流")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                Spacer()
                Text("零证书 · 零代理")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(emerald)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(
                        Capsule(style: .continuous)
                            .fill(emerald.opacity(0.14))
                    )
            }

            HStack(spacing: 6) {
                TextField(item.effectiveWorkflowPlaceholder, text: $inputURL)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12))
                    .disabled(isRunning)
                    .onSubmit {
                        triggerDownload()
                    }

                Button("粘贴") {
                    if let clip = NSPasteboard.general.string(forType: .string) {
                        inputURL = clip.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isRunning)
            }

            HStack(spacing: 8) {
                Button {
                    triggerDownload()
                } label: {
                    HStack(spacing: 5) {
                        if isRunning {
                            ProgressView()
                                .controlSize(.small)
                                .scaleEffect(0.75)
                        } else {
                            Image(systemName: "arrow.down.circle.fill")
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                        Text(isRunning ? "工作流运行中…" : "运行工作流下载")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .disabled(isRunning || inputURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                if isRunning {
                    Button("取消") {
                        runner.cancel(for: item.id)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                }
            }

            statusView
        }
        .padding(14)
        .frame(width: 350)
    }

    @ViewBuilder
    private var statusView: some View {
        switch runState {
        case .idle:
            Text("输入视频号（weixin.qq.com/sph/...）或公众号链接，回车即自动下载并校验落盘至本地导出目录。")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

        case .running(let input, _):
            VStack(alignment: .leading, spacing: 3) {
                Text("正在解析并下载（大视频约需 30–180 秒，关闭气泡仍会在后台继续）：")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                Text(input)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

        case .succeeded(let title, let detail, let outputPath):
            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(emerald)
                        .font(.system(size: 13))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(.system(size: 12, weight: .semibold))
                            .lineLimit(2)
                        Text(detail)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
                HStack(spacing: 8) {
                    if let outputPath, !outputPath.isEmpty {
                        Button("打开文件") {
                            NSWorkspace.shared.open(URL(fileURLWithPath: outputPath))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button("访达显示") {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: outputPath)])
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    } else {
                        Button("打开导出目录") {
                            NSWorkspace.shared.open(EdgeAppPaths.shared.mediaDownloadsDirectory)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(emerald.opacity(0.10))
            )

        case .failed(let message):
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(errorColor)
                    .font(.system(size: 12.5))
                Text(message)
                    .font(.system(size: 11))
                    .foregroundStyle(errorColor)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(errorColor.opacity(0.10))
            )
        }
    }

    private func triggerDownload() {
        runner.run(itemID: item.id, commandSpec: workflowCommand, userInput: inputURL)
    }
}
