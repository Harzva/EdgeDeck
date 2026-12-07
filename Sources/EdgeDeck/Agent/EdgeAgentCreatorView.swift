import AppKit
import Combine
import EdgeDeckCore
import Foundation
import SwiftUI

// MARK: - Safe Direct-Argv CLI Process Launcher (Zero Shell Interpolation)

private struct EdgeAgentCLIExecutionRequest: Sendable {
    let executableURL: URL
    let arguments: [String]
    let workingDirectoryURL: URL
    let timeoutSeconds: TimeInterval
}

private struct EdgeAgentCLIExecutionResult: Sendable {
    let exitCode: Int32
    let outputSnippet: String
    let timedOut: Bool
}

private final class EdgeBoundedCLIOutput: @unchecked Sendable {
    private let lock = NSLock()
    private let limit: Int
    private var data = Data()

    init(limit: Int = 65_536) {
        self.limit = max(1024, limit)
    }

    func append(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        let remaining = limit - data.count
        guard remaining > 0 else { return }
        if chunk.count <= remaining {
            data.append(chunk)
        } else {
            data.append(chunk.prefix(remaining))
        }
    }

    func text() -> String {
        lock.lock()
        let copy = data
        lock.unlock()
        return String(data: copy, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
}

private final class EdgeCLIProcessTimeoutState: @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false
    private var timedOut = false

    func markTimedOutIfActive() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !finished else { return false }
        timedOut = true
        return true
    }

    func finish() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        finished = true
        return timedOut
    }
}

private enum EdgeSafeCLILauncher {
    static func run(_ request: EdgeAgentCLIExecutionRequest) async throws -> EdgeAgentCLIExecutionResult {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    continuation.resume(returning: try runSync(request))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func runSync(_ request: EdgeAgentCLIExecutionRequest) throws -> EdgeAgentCLIExecutionResult {
        let process = Process()
        process.executableURL = request.executableURL
        process.arguments = request.arguments
        process.currentDirectoryURL = request.workingDirectoryURL

        var env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let extraPaths = [
            "\(home)/.local/bin",
            "\(home)/.kimi-code/bin",
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/usr/bin",
            "/bin",
            "/usr/sbin",
            "/sbin",
        ]
        let existingPath = env["PATH"] ?? ""
        let merged = (extraPaths + existingPath.split(separator: ":").map(String.init))
            .filter { !$0.isEmpty }
        var seen: Set<String> = []
        env["PATH"] = merged.filter { seen.insert($0).inserted }.joined(separator: ":")
        process.environment = env

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        process.standardInput = FileHandle.nullDevice

        let stdoutCollector = EdgeBoundedCLIOutput()
        let stderrCollector = EdgeBoundedCLIOutput()
        let timeoutState = EdgeCLIProcessTimeoutState()
        let readGroup = DispatchGroup()

        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            defer { readGroup.leave() }
            let handle = stdoutPipe.fileHandleForReading
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { break }
                stdoutCollector.append(chunk)
            }
        }

        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            defer { readGroup.leave() }
            let handle = stderrPipe.fileHandleForReading
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { break }
                stderrCollector.append(chunk)
            }
        }

        try process.run()

        let timeoutMs = max(2000, Int(request.timeoutSeconds * 1000))
        let timeoutWork = DispatchWorkItem {
            if timeoutState.markTimedOutIfActive(), process.isRunning {
                process.terminate()
            }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(
            deadline: .now() + .milliseconds(timeoutMs),
            execute: timeoutWork
        )

        process.waitUntilExit()
        timeoutWork.cancel()
        let didTimeout = timeoutState.finish()
        readGroup.wait()

        let stdoutText = stdoutCollector.text()
        let stderrText = stderrCollector.text()
        let combined = !stdoutText.isEmpty ? stdoutText : stderrText
        let snippet = combined.count > 360 ? String(combined.prefix(360)) + "…" : combined

        return EdgeAgentCLIExecutionResult(
            exitCode: process.terminationStatus,
            outputSnippet: snippet,
            timedOut: didTimeout
        )
    }
}

// MARK: - Agent-Native 「让 Agent 创造 / 微调」 Studio

@MainActor
public struct EdgeAgentCreatorView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    @ObservedObject public var extensionManager: EdgeExtensionManager
    @ObservedObject public var skinStore: EdgeSkinStore
    @ObservedObject public var fileWatchCoordinator: EdgeFileWatchCoordinator
    public let paths: EdgeAppPaths
    public let onReloadRequested: (@MainActor () -> Void)?

    @State private var mode: EdgeAgentTaskMode
    @State private var selectedExtensionID: String
    @State private var customTargetIDDraft: String
    @State private var userGoalText: String
    @State private var includeInlineSpec: Bool = false
    @State private var detectedAgents: [EdgeDetectedCLIAgent] = []
    @State private var pendingLaunchAgent: EdgeDetectedCLIAgent?
    @State private var isExecutingAgent: Bool = false
    @State private var toastText: String?
    @State private var toastTone: String = "info"
    @State private var lastTaskFileURL: URL?
    @State private var liveDiscoveryMessage: String?

    public init(
        extensionManager: EdgeExtensionManager? = nil,
        skinStore: EdgeSkinStore? = nil,
        fileWatchCoordinator: EdgeFileWatchCoordinator? = nil,
        paths: EdgeAppPaths = .shared,
        initialMode: EdgeAgentTaskMode = .createExtension,
        initialTargetExtensionID: String? = nil,
        initialGoal: String = "",
        onReloadRequested: (@MainActor () -> Void)? = nil
    ) {
        self.extensionManager = extensionManager ?? .shared
        self.skinStore = skinStore ?? .shared
        self.fileWatchCoordinator = fileWatchCoordinator ?? .shared
        self.paths = paths
        self.onReloadRequested = onReloadRequested
        self._mode = State(initialValue: initialMode)
        self._selectedExtensionID = State(initialValue: initialTargetExtensionID ?? "")
        self._customTargetIDDraft = State(initialValue: "")
        self._userGoalText = State(initialValue: initialGoal)
    }

    private var tokens: EdgeSkinTokens {
        if let activeSkin {
            return EdgeChromePalette.tokens(for: activeSkin)
        }
        return EdgeChromePalette.tokens(for: appearanceMode, colorScheme: colorScheme)
    }

    private var effectiveColorScheme: ColorScheme {
        tokens.isDark ? .dark : .light
    }

    private var resolvedTargetID: String? {
        switch mode {
        case .tweakExtension:
            let trimmed = selectedExtensionID.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
            return extensionManager.items.first?.id
        case .createExtension, .createSkin:
            let trimmed = customTargetIDDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
    }

    private var generatedBrief: String {
        EdgeAgentTaskBriefGenerator.generateBrief(
            mode: mode,
            userGoal: userGoalText,
            targetID: resolvedTargetID,
            paths: paths,
            includeInlineSpec: includeInlineSpec
        )
    }

    private var estimatedTokens: Int {
        EdgeAgentTaskBriefGenerator.estimatedTokenCount(generatedBrief)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            headerSection

            modeSelectorStrip

            if let toastText, !toastText.isEmpty {
                toastBanner(text: toastText, tone: toastTone)
            }

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 11) {
                    targetSelectionSection

                    promptInputSection

                    inlineSpecToggleRow

                    liveBriefPreviewCard

                    actionBarAndCLISection

                    if let agent = pendingLaunchAgent {
                        cliConfirmationCard(for: agent)
                    }

                    hotReloadFooterCard
                }
                .padding(.bottom, 18)
            }
            .edgeScrollBottomFade(height: 14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            if extensionManager.items.isEmpty {
                extensionManager.reload()
            }
            if selectedExtensionID.isEmpty, let first = extensionManager.items.first {
                selectedExtensionID = first.id
            }
            refreshDetectedAgents()
        }
        .onReceive(fileWatchCoordinator.eventsPublisher) { categories in
            handleLiveWatchCategories(categories)
        }
    }

    // MARK: - Header & Mode Selector Pills

    private var headerSection: some View {
        HStack(alignment: .center, spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                tokens.accent.opacity(tokens.isDark ? 0.28 : 0.16),
                                tokens.accentSecondary.opacity(tokens.isDark ? 0.18 : 0.10),
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 30, height: 30)
                Image(systemName: "wand.and.stars")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(tokens.accent)
            }

            VStack(alignment: .leading, spacing: 1.5) {
                Text("让 Agent 创造 / 微调")
                    .font(.system(size: 14, weight: .semibold))
                    .tracking(-0.2)
                    .foregroundStyle(tokens.primaryText)

                Text("零内置对话负担 · 生成 < 800 tokens 极简任务包 · 写完即热重载")
                    .font(.system(size: 10.5))
                    .foregroundStyle(tokens.secondaryText)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)
        }
    }

    private var modeSelectorStrip: some View {
        HStack(spacing: 5) {
            ForEach(EdgeAgentTaskMode.allCases) { option in
                let isSelected = mode == option
                Button {
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.92)) {
                        mode = option
                        pendingLaunchAgent = nil
                    }
                } label: {
                    HStack(spacing: 4.5) {
                        Image(systemName: modeSymbol(option))
                            .font(.system(size: 10, weight: .semibold))
                        Text(modePillTitle(option))
                            .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(isSelected ? tokens.activePillText : tokens.secondaryText)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 5.5)
                    .background(
                        Capsule(style: .continuous)
                            .fill(isSelected ? tokens.activePillFill : tokens.inactivePillFill)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("edgedeck.agent.mode.\(option.rawValue)")
            }

            Spacer(minLength: 0)
        }
    }

    private func modePillTitle(_ option: EdgeAgentTaskMode) -> String {
        switch option {
        case .createExtension: return "新增小组件"
        case .tweakExtension: return "微调现有组件"
        case .createSkin: return "定制新皮肤"
        }
    }

    private func modeSymbol(_ option: EdgeAgentTaskMode) -> String {
        switch option {
        case .createExtension: return "puzzlepiece.extension"
        case .tweakExtension: return "slider.horizontal.3"
        case .createSkin: return "paintpalette"
        }
    }

    // MARK: - Target Selector & Multiline Prompt Input

    @ViewBuilder
    private var targetSelectionSection: some View {
        switch mode {
        case .tweakExtension:
            VStack(alignment: .leading, spacing: 6) {
                Text("选择要微调的已安装组件")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(tokens.primaryText)

                if extensionManager.items.isEmpty {
                    Text("当前尚未安装扩展；将使用默认标识，或切换到「新增小组件」新建。")
                        .font(.system(size: 10.5))
                        .foregroundStyle(tokens.secondaryText)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(extensionManager.items) { item in
                                let isSelected = resolvedTargetID == item.id
                                Button {
                                    selectedExtensionID = item.id
                                } label: {
                                    HStack(spacing: 4.5) {
                                        EdgeExtensionLogoView(
                                            extensionID: item.id,
                                            rootURL: item.descriptor.rootURL,
                                            logoFileName: item.descriptor.manifest.logo,
                                            fallbackSymbol: item.descriptor.manifest.icon,
                                            accentColor: isSelected ? tokens.activePillText : tokens.secondaryText,
                                            size: 14,
                                            framed: false
                                        )
                                        Text(item.descriptor.manifest.name)
                                            .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                                            .lineLimit(1)
                                    }
                                    .foregroundStyle(isSelected ? tokens.activePillText : tokens.secondaryText)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(
                                        Capsule(style: .continuous)
                                            .fill(isSelected ? tokens.activePillFill : tokens.inactivePillFill)
                                    )
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("edgedeck.agent.target.\(item.id)")
                            }
                        }
                    }
                }
            }

        case .createExtension, .createSkin:
            HStack(spacing: 8) {
                Text(mode == .createSkin ? "皮肤 ID（可选）" : "扩展 ID（可选）")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(tokens.secondaryText)

                TextField(
                    mode == .createSkin ? "如 starlight-blue" : "如 pomodoro-timer",
                    text: $customTargetIDDraft
                )
                .textFieldStyle(.plain)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(tokens.primaryText)
                .padding(.horizontal, 9)
                .padding(.vertical, 5.5)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(tokens.pillFill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(tokens.pillBorder, lineWidth: 0.75)
                        .allowsHitTesting(false)
                )
                .accessibilityIdentifier("edgedeck.agent.customID")
            }
        }
    }

    private var promptInputSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("一句话描述你的需求")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(tokens.primaryText)

                Spacer()

                if !userGoalText.isEmpty {
                    Button {
                        userGoalText = ""
                    } label: {
                        Text("清空")
                    }
                    .buttonStyle(EdgeTextActionButtonStyle())
                }
            }

            ZStack(alignment: .topLeading) {
                TextEditor(text: $userGoalText)
                    .font(.system(size: 12))
                    .foregroundStyle(tokens.primaryText)
                    .scrollContentBackground(.hidden)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 5)
                    .frame(minHeight: 68, maxHeight: 96)
                    .accessibilityIdentifier("edgedeck.agent.goalInput")

                if userGoalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(promptPlaceholder)
                        .font(.system(size: 11.5))
                        .foregroundStyle(tokens.tertiaryText)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 9)
                        .allowsHitTesting(false)
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(tokens.pillFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(tokens.pillBorder, lineWidth: 0.75)
                    .allowsHitTesting(false)
            )

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(quickExamples, id: \.self) { example in
                        Button {
                            userGoalText = example
                        } label: {
                            Text(example)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(tokens.secondaryText)
                                .padding(.horizontal, 8.5)
                                .padding(.vertical, 4)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(tokens.subtleSurface)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var inlineSpecToggleRow: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("内联精简规范（供网页端 AI 粘贴用）")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(tokens.primaryText)
                Text("默认关闭以保持任务包 < 800 tokens，本机 CLI Agent 会直接读取 Schemas/AGENT-GUIDE.md。")
                    .font(.system(size: 10))
                    .foregroundStyle(tokens.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 6)

            Toggle("", isOn: $includeInlineSpec)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .accessibilityIdentifier("edgedeck.agent.includeInlineSpec")
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8.5)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(tokens.subtleSurface)
        )
    }

    // MARK: - Live Task Brief Preview + Token Budget Badge

    private var liveBriefPreviewCard: some View {
        let underBudget = estimatedTokens <= EdgeAgentTaskBriefGenerator.defaultMaxTokenBudget
        let badgeColor = underBudget
            ? EdgeChromePalette.toneColor("ok", for: effectiveColorScheme)
            : EdgeChromePalette.toneColor("warn", for: effectiveColorScheme)
        let specHint = includeInlineSpec ? "已内联精简规范" : "引用本地 Schemas/AGENT-GUIDE.md"

        return EdgeGlassCard(cornerRadius: 14, padding: 12) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text("实时任务包预览")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(tokens.primaryText)

                    Spacer(minLength: 4)

                    HStack(spacing: 4) {
                        Circle()
                            .fill(badgeColor)
                            .frame(width: 5.5, height: 5.5)
                        Text("约 \(estimatedTokens) tokens · \(specHint)")
                            .font(.system(size: 10, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(badgeColor)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        Capsule(style: .continuous)
                            .fill(badgeColor.opacity(tokens.isDark ? 0.16 : 0.11))
                    )
                    .accessibilityIdentifier("edgedeck.agent.tokenBadge")
                }

                ScrollView(.vertical, showsIndicators: false) {
                    Text(generatedBrief)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(tokens.secondaryText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(minHeight: 96, maxHeight: 146)
                .padding(9)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(tokens.subtleSurface)
                )
            }
        }
    }

    // MARK: - 3 Clean Actions + Local CLI Agent Launchers

    private var actionBarAndCLISection: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Button {
                    copyTaskBrief()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 11, weight: .semibold))
                        Text("复制任务包")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .foregroundStyle(tokens.activePillText)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6.5)
                    .background(
                        Capsule(style: .continuous)
                            .fill(tokens.activePillFill)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("edgedeck.agent.copyBrief")

                Button {
                    writeTaskMarkdownFile()
                } label: {
                    Label("写入 TASK.md", systemImage: "doc.badge.plus")
                }
                .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                .accessibilityIdentifier("edgedeck.agent.writeTask")

                Spacer(minLength: 0)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "terminal")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(tokens.accent)
                    Text("直发本机 CLI Agent")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(tokens.primaryText)

                    Text("（点击后先核对精确可执行路径与 argv，零 Shell 字符串拼接）")
                        .font(.system(size: 9.5))
                        .foregroundStyle(tokens.tertiaryText)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    Button {
                        refreshDetectedAgents()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(EdgeIconButtonStyle(size: 22))
                    .help("重新扫描本机已安装的 CLI Agent")
                }

                if detectedAgents.isEmpty {
                    Text("未检测到已安装的本机 CLI（支持 agy / codex / claude / kimi）。可使用上方「复制任务包」或「写入 TASK.md」。")
                        .font(.system(size: 10.5))
                        .foregroundStyle(tokens.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(detectedAgents) { agent in
                                let isSelected = pendingLaunchAgent?.id == agent.id
                                Button {
                                    withAnimation(.spring(response: 0.24, dampingFraction: 0.92)) {
                                        pendingLaunchAgent = isSelected ? nil : agent
                                    }
                                } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: "bolt.horizontal.circle.fill")
                                            .font(.system(size: 10.5, weight: .semibold))
                                            .foregroundStyle(isSelected ? tokens.activePillText : tokens.accent)
                                        Text(agent.displayName)
                                            .font(.system(size: 11, weight: .semibold))
                                        Text(agent.id)
                                            .font(.system(size: 9.5, design: .monospaced))
                                            .opacity(0.75)
                                    }
                                    .foregroundStyle(isSelected ? tokens.activePillText : tokens.primaryText)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5.5)
                                    .background(
                                        Capsule(style: .continuous)
                                            .fill(isSelected ? tokens.activePillFill : tokens.subtleSurface)
                                    )
                                }
                                .buttonStyle(.plain)
                                .disabled(isExecutingAgent)
                                .help(agent.executableURL.path)
                                .accessibilityIdentifier("edgedeck.agent.cli.\(agent.id)")
                            }
                        }
                    }
                }
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(tokens.subtleSurface)
            )
        }
    }

    // MARK: - Explicit Inline CLI Launch Confirmation Card (Direct Argv, Zero Shell)

    private func cliConfirmationCard(for agent: EdgeDetectedCLIAgent) -> some View {
        let brief = generatedBrief
        let argv = agent.launchArguments(prompt: brief)

        return EdgeGlassCard(cornerRadius: 14, padding: 12) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.shield.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(tokens.accent)
                    Text("确认直接调用 \(agent.displayName)（Process 直启）")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(tokens.primaryText)
                    Spacer()
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Executable：\(agent.executableURL.path)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(tokens.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Text("Working Dir：\(abbreviatedPath(paths.baseURL))")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(tokens.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Text("Arguments（argv 数组，共 \(argv.count) 项，零 Shell 拼接）：")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(tokens.tertiaryText)

                    ForEach(Array(argv.enumerated()), id: \.offset) { idx, arg in
                        let displayArg = arg.count > 72
                            ? String(arg.prefix(72)).replacingOccurrences(of: "\n", with: " ") + "…（完整任务包，约 \(estimatedTokens) tokens）"
                            : arg
                        Text("argv[\(idx)] = \(displayArg)")
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundStyle(tokens.primaryText)
                            .lineLimit(2)
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(tokens.subtleSurface)
                )

                HStack(spacing: 8) {
                    Button {
                        Task { @MainActor in
                            await executeCLIAgent(agent, arguments: argv)
                        }
                    } label: {
                        HStack(spacing: 5) {
                            if isExecutingAgent {
                                ProgressView()
                                    .controlSize(.mini)
                            } else {
                                Image(systemName: "play.fill")
                                    .font(.system(size: 10, weight: .semibold))
                            }
                            Text(isExecutingAgent ? "正在运行…" : "确认直跑")
                        }
                    }
                    .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
                    .disabled(isExecutingAgent)
                    .accessibilityIdentifier("edgedeck.agent.cli.confirmRun")

                    Button {
                        openTerminalWithTaskFile(for: agent)
                    } label: {
                        Label("写 TASK.md 并开终端", systemImage: "macwindow")
                    }
                    .buttonStyle(EdgeTextActionButtonStyle())
                    .disabled(isExecutingAgent)

                    Button {
                        pendingLaunchAgent = nil
                    } label: {
                        Text("取消")
                    }
                    .buttonStyle(EdgeTextActionButtonStyle())
                    .disabled(isExecutingAgent)

                    Spacer(minLength: 0)
                }
            }
        }
    }

    // MARK: - Live Hot-Reload Footer & Toast

    private var hotReloadFooterCard: some View {
        let isWatching = fileWatchCoordinator.isRunning
        let watchColor = EdgeChromePalette.toneColor(isWatching ? "ok" : "info", for: effectiveColorScheme)

        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Circle()
                    .fill(watchColor)
                    .frame(width: 6, height: 6)

                Text(isWatching ? "FSEventStream 热发现运行中（闲置 0% CPU）" : "本地规范与热发现")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(tokens.primaryText)

                Spacer(minLength: 4)

                Button {
                    openAgentGuide()
                } label: {
                    Label("打开 AGENT-GUIDE.md", systemImage: "doc.text")
                }
                .buttonStyle(EdgeTextActionButtonStyle())
                .accessibilityIdentifier("edgedeck.agent.openGuide")

                Button {
                    triggerManualHotReload()
                } label: {
                    Label("热重载", systemImage: "arrow.triangle.2.circlepath")
                }
                .buttonStyle(EdgeTextActionButtonStyle())
            }

            Text("规范同步目录：\(abbreviatedPath(paths.schemasDirectory))")
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(tokens.tertiaryText)
                .lineLimit(1)
                .truncationMode(.middle)

            if let liveDiscoveryMessage {
                let okColor = EdgeChromePalette.toneColor("ok", for: effectiveColorScheme)
                HStack(spacing: 6) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(okColor)
                    Text(liveDiscoveryMessage)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(tokens.primaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5.5)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(okColor.opacity(tokens.isDark ? 0.14 : 0.09))
                )
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(tokens.subtleSurface)
        )
    }

    private func toastBanner(text: String, tone: String) -> some View {
        let color = EdgeChromePalette.toneColor(tone, for: effectiveColorScheme)
        return HStack(spacing: 7) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)

            Text(text)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(tokens.primaryText)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 4)

            if let lastTaskFileURL {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([lastTaskFileURL])
                } label: {
                    Text("在访达中显示")
                }
                .buttonStyle(EdgeTextActionButtonStyle(prominent: true))
            }

            Button {
                toastText = nil
                lastTaskFileURL = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(tokens.tertiaryText)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("关闭提示")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(color.opacity(tokens.isDark ? 0.14 : 0.09))
        )
    }

    // MARK: - Prompt Helpers & Actions

    private var promptPlaceholder: String {
        switch mode {
        case .createExtension:
            return "例如：加一个系统代理 + 防休眠快捷控制卡片，带可调定时滑块与模块勾选"
        case .tweakExtension:
            return "例如：为当前组件增加 configSchema 参数开关，并优化窄侧栏紧凑指标显示"
        case .createSkin:
            return "例如：做一套星际蓝暗色玻璃皮肤，强调青蓝高光与高对比文字"
        }
    }

    private var quickExamples: [String] {
        switch mode {
        case .createExtension:
            return [
                "加一个系统代理+防休眠快捷控制卡片",
                "做一个 25 分钟番茄钟专注计时器卡片",
                "做一个本地开发端口状态与一键打开卡片",
            ]
        case .tweakExtension:
            return [
                "为组件补齐 configSchema 开关与滑块参数",
                "精简卡片指标布局以适配 300pt 窄侧栏",
                "补充只读状态摘要与清晰错误提示",
            ]
        case .createSkin:
            return [
                "做一套星际蓝暗色玻璃皮肤",
                "做一套暖纸复古浅色终端皮肤",
                "做一套极光翡翠深色液态皮肤",
            ]
        }
    }

    private func copyTaskBrief() {
        lastTaskFileURL = nil
        let brief = generatedBrief
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(brief, forType: .string)
        showToast("已复制任务包（约 \(estimatedTokens) tokens），可直接粘贴给任意 AI Agent", tone: "ok")
    }

    private func writeTaskMarkdownFile() {
        do {
            try paths.ensureCoreDirectories()
            _ = try? EdgeAgentBridge.syncSchemas(to: paths.schemasDirectory)
            let fileURL = try EdgeAgentTaskBriefGenerator.writeTaskMarkdown(
                generatedBrief,
                to: paths.schemasDirectory
            )
            lastTaskFileURL = fileURL
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(fileURL.path, forType: .string)
            showToast("已写入 TASK.md 并复制路径：\(abbreviatedPath(fileURL))", tone: "ok")
        } catch {
            lastTaskFileURL = nil
            showToast("写入 TASK.md 失败：\(error.localizedDescription)", tone: "error")
        }
    }

    private func refreshDetectedAgents() {
        detectedAgents = EdgeAgentTaskBriefGenerator.detectInstalledAgents()
        if let selected = pendingLaunchAgent,
           !detectedAgents.contains(where: { $0.id == selected.id }) {
            pendingLaunchAgent = nil
        }
    }

    private func executeCLIAgent(_ agent: EdgeDetectedCLIAgent, arguments: [String]) async {
        lastTaskFileURL = nil
        isExecutingAgent = true
        defer { isExecutingAgent = false }

        do {
            try paths.ensureCoreDirectories()
            _ = try? EdgeAgentBridge.syncSchemas(to: paths.schemasDirectory)
            let request = EdgeAgentCLIExecutionRequest(
                executableURL: agent.executableURL,
                arguments: arguments,
                workingDirectoryURL: paths.baseURL,
                timeoutSeconds: 120
            )
            let result = try await EdgeSafeCLILauncher.run(request)
            pendingLaunchAgent = nil
            triggerManualHotReload()

            if result.timedOut {
                showToast("\(agent.displayName) 运行超过 120s 已停止；可检查目标目录或改用终端模式", tone: "warn")
            } else if result.exitCode == 0 {
                let detail = result.outputSnippet.isEmpty ? "已触发热重载" : result.outputSnippet
                showToast("\(agent.displayName) 执行完成：\(detail)", tone: "ok")
            } else {
                let detail = result.outputSnippet.isEmpty ? "exit \(result.exitCode)" : result.outputSnippet
                showToast("\(agent.displayName) 返回非零状态（\(result.exitCode)）：\(detail)", tone: "error")
            }
        } catch {
            showToast("启动 \(agent.displayName) 失败：\(error.localizedDescription)", tone: "error")
        }
    }

    private func openTerminalWithTaskFile(for agent: EdgeDetectedCLIAgent) {
        do {
            try paths.ensureCoreDirectories()
            _ = try? EdgeAgentBridge.syncSchemas(to: paths.schemasDirectory)
            let taskURL = try EdgeAgentTaskBriefGenerator.writeTaskMarkdown(
                generatedBrief,
                to: paths.schemasDirectory
            )
            lastTaskFileURL = taskURL
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(generatedBrief, forType: .string)

            let terminalURL = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
            let config = NSWorkspace.OpenConfiguration()
            NSWorkspace.shared.open(
                [paths.baseURL],
                withApplicationAt: terminalURL,
                configuration: config,
                completionHandler: nil
            )
            pendingLaunchAgent = nil
            showToast("已写入 TASK.md、复制任务包并打开终端（目标 Agent：\(agent.id)）", tone: "ok")
        } catch {
            showToast("打开终端失败：\(error.localizedDescription)", tone: "error")
        }
    }

    private func openAgentGuide() {
        do {
            try paths.ensureCoreDirectories()
            let guideURL = paths.schemasDirectory.appendingPathComponent(EdgeAgentBridge.agentGuideFilename)
            if !FileManager.default.fileExists(atPath: guideURL.path) {
                _ = try EdgeAgentBridge.syncSchemas(to: paths.schemasDirectory)
            }
            NSWorkspace.shared.open(guideURL)
        } catch {
            showToast("打开 AGENT-GUIDE.md 失败：\(error.localizedDescription)", tone: "error")
        }
    }

    private func triggerManualHotReload() {
        extensionManager.reload()
        skinStore.reloadCustomSkins()
        onReloadRequested?()
        showToast("已热重载 \(extensionManager.items.count) 个扩展与 \(skinStore.customSkins.count) 套自定义皮肤", tone: "ok")
    }

    private func handleLiveWatchCategories(_ categories: Set<EdgeFileWatchCategory>) {
        var parts: [String] = []
        if categories.contains(.extensions) {
            parts.append("扩展变更（新代码需 SHA-256 确认）")
        }
        if categories.contains(.skins) {
            parts.append("自定义皮肤变更（已免重启热加载）")
        }
        guard !parts.isEmpty else { return }
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        let stamp = formatter.string(from: Date())
        liveDiscoveryMessage = "[\(stamp)] FSEventStream 实时发现\(parts.joined(separator: " & "))"
    }

    private func abbreviatedPath(_ url: URL) -> String {
        let home = paths.homeDirectoryURL.path
        let raw = url.path
        if raw.hasPrefix(home) {
            return "~" + raw.dropFirst(home.count)
        }
        return raw
    }

    private func showToast(_ text: String, tone: String) {
        toastText = text
        toastTone = tone
    }
}
