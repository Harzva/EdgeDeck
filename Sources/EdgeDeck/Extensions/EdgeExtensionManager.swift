import AppKit
import CFNetwork
import Darwin
import EdgeDeckCore
import Foundation

public struct EdgeExtensionItem: Identifiable, Sendable {
    public var id: String { descriptor.id }
    public let descriptor: EdgeExtensionDescriptor
    public let isTrusted: Bool
    public let trustStatus: EdgeExtensionTrustStatus
    public let fingerprintSummary: String
    public var cardSnapshot: EdgeExtensionCardSnapshot?
    public var isRefreshingCard: Bool
    public var isRunningAction: Bool
    public var lastMessage: String?
    public var lastError: String?

    public init(
        descriptor: EdgeExtensionDescriptor,
        isTrusted: Bool,
        trustStatus: EdgeExtensionTrustStatus? = nil,
        fingerprintSummary: String,
        cardSnapshot: EdgeExtensionCardSnapshot? = nil,
        isRefreshingCard: Bool = false,
        isRunningAction: Bool = false,
        lastMessage: String? = nil,
        lastError: String? = nil
    ) {
        let resolvedStatus = trustStatus ?? (isTrusted ? .trusted : .untrusted)
        self.descriptor = descriptor
        self.trustStatus = resolvedStatus
        self.isTrusted = resolvedStatus.isTrusted
        self.fingerprintSummary = fingerprintSummary
        self.cardSnapshot = cardSnapshot
        self.isRefreshingCard = isRefreshingCard
        self.isRunningAction = isRunningAction
        self.lastMessage = lastMessage
        self.lastError = lastError
    }
}

private struct EdgeExtensionProcessRequest: Sendable {
    let executableURL: URL
    let arguments: [String]
    let environment: [String: String]
    let workingDirectoryURL: URL
    let timeoutSeconds: TimeInterval
    let stdoutLimit: Int
    let stderrLimit: Int
}

private struct EdgeExtensionProcessOutput: Sendable {
    let terminationStatus: Int32
    let standardOutput: Data
    let standardError: Data
    let timedOut: Bool
}

private final class BoundedDataCollector: @unchecked Sendable {
    private let lock = NSLock()
    private let limit: Int
    private var buffer = Data()

    init(limit: Int) {
        self.limit = max(1024, limit)
    }

    func append(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        let remaining = limit - buffer.count
        guard remaining > 0 else { return }
        if chunk.count <= remaining {
            buffer.append(chunk)
        } else {
            buffer.append(chunk.prefix(remaining))
        }
    }

    func snapshot() -> Data {
        lock.lock()
        defer { lock.unlock() }
        return buffer
    }
}

private final class ProcessFinishBox: @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false
    private var timedOut = false

    func markTimedOutIfPending() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !finished else { return false }
        timedOut = true
        return true
    }

    func markFinished() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        finished = true
        return timedOut
    }
}

private enum EdgeExtensionProcessRunner {
    static func run(_ request: EdgeExtensionProcessRequest) async throws -> EdgeExtensionProcessOutput {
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

    private static func runSync(_ request: EdgeExtensionProcessRequest) throws -> EdgeExtensionProcessOutput {
        let process = Process()
        process.executableURL = request.executableURL
        process.arguments = request.arguments
        process.environment = request.environment
        process.currentDirectoryURL = request.workingDirectoryURL

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        process.standardInput = FileHandle.nullDevice

        let stdoutCollector = BoundedDataCollector(limit: request.stdoutLimit)
        let stderrCollector = BoundedDataCollector(limit: request.stderrLimit)
        let finishBox = ProcessFinishBox()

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

        do {
            try process.run()
        } catch {
            stdoutPipe.fileHandleForWriting.closeFile()
            stderrPipe.fileHandleForWriting.closeFile()
            throw EdgeExtensionError.io("无法启动扩展脚本：\(error.localizedDescription)")
        }

        let timeoutMs = max(500, Int(request.timeoutSeconds * 1000))
        let timeoutItem = DispatchWorkItem {
            if finishBox.markTimedOutIfPending(), process.isRunning {
                process.terminate()
            }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(
            deadline: .now() + .milliseconds(timeoutMs),
            execute: timeoutItem
        )

        process.waitUntilExit()
        timeoutItem.cancel()
        let didTimeOut = finishBox.markFinished()
        readGroup.wait()

        return EdgeExtensionProcessOutput(
            terminationStatus: process.terminationStatus,
            standardOutput: stdoutCollector.snapshot(),
            standardError: stderrCollector.snapshot(),
            timedOut: didTimeOut
        )
    }
}

@MainActor
public final class EdgeExtensionManager: ObservableObject {
    public static let shared = EdgeExtensionManager()

    @Published public private(set) var items: [EdgeExtensionItem] = []
    @Published public private(set) var loadErrors: [String] = []
    @Published public private(set) var revision: Int = 0
    @Published public private(set) var isBatchTrusting: Bool = false
    @Published public var lastBannerMessage: String?
    @Published public var lastBannerError: String?

    public var onBeforeInvoke: (@MainActor (String, String) -> Void)?
    public var onAfterInvoke: (@MainActor (String, String) -> Void)?

    public var pendingTrustItems: [EdgeExtensionItem] {
        items.filter { item in
            switch item.trustStatus {
            case .untrusted, .pendingReTrust:
                return true
            case .trusted:
                return false
            }
        }
    }

    public static let legacyPycacheMigrationKey = "edgedeck.migrated.purgeLegacyPycache.v040"

    public let catalog: EdgeExtensionCatalog
    public let trustStore: EdgeExtensionTrustStore
    public let configStore: EdgeExtensionConfigStore
    private let userDefaults: UserDefaults

    private var watcherSource: DispatchSourceFileSystemObject?
    private var watcherDebounceTask: Task<Void, Never>?
    private var started = false

    public init(
        catalog: EdgeExtensionCatalog = EdgeExtensionCatalog(),
        trustStore: EdgeExtensionTrustStore = EdgeExtensionTrustStore(),
        configStore: EdgeExtensionConfigStore = .shared,
        userDefaults: UserDefaults = .standard
    ) {
        self.catalog = catalog
        self.trustStore = trustStore
        self.configStore = configStore
        self.userDefaults = userDefaults
    }

    public func start(autoRefresh: Bool = true, useInternalWatcher: Bool = true) {
        ensureDirectoryExists()
        _ = runLegacyPycacheMigrationIfNeeded()
        reload()
        guard !started else { return }
        started = true
        if useInternalWatcher {
            startDirectoryWatcher()
        }
        if autoRefresh {
            Task { @MainActor [weak self] in
                await self?.refreshAllCards()
            }
        }
    }

    /// One-time v0.4.0 migration: purges stale legacy `__pycache__` / `*.pyc` / `*.pyo` inside `Extensions/`
    /// ONCE so upgrading users aren't falsely flagged, while any newly planted bytecode post-trust still
    /// trips `PendingReTrust` immediately.
    @discardableResult
    public func runLegacyPycacheMigrationIfNeeded() -> Int {
        guard !userDefaults.bool(forKey: Self.legacyPycacheMigrationKey) else {
            return 0
        }
        let purged = EdgeExtensionTrustStore.purgePythonBytecodeCaches(in: catalog.directoryURL)
        userDefaults.set(true, forKey: Self.legacyPycacheMigrationKey)
        return purged
    }

    public func stop() {
        watcherDebounceTask?.cancel()
        watcherDebounceTask = nil
        watcherSource?.cancel()
        watcherSource = nil
        started = false
    }

    public func ensureDirectoryExists() {
        try? FileManager.default.createDirectory(
            at: catalog.directoryURL,
            withIntermediateDirectories: true
        )
    }

    public func reloadExtensions() {
        reload()
    }

    public func reload() {
        ensureDirectoryExists()
        let previousByID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        loadErrors = catalog.reloadResilient()

        items = catalog.descriptors.map { descriptor in
            let existing = previousByID[descriptor.id]
            let status = (try? trustStore.trustStatus(for: descriptor)) ?? .untrusted
            let trusted = status.isTrusted
            let summary: String
            if let fp = try? trustStore.fingerprint(for: descriptor) {
                summary = fp.shortSummary
            } else {
                summary = "unavailable"
            }
            return EdgeExtensionItem(
                descriptor: descriptor,
                isTrusted: trusted,
                trustStatus: status,
                fingerprintSummary: summary,
                cardSnapshot: trusted ? existing?.cardSnapshot : nil,
                isRefreshingCard: false,
                isRunningAction: false,
                lastMessage: existing?.lastMessage,
                lastError: existing?.lastError
            )
        }
        revision &+= 1
    }

    public func item(for extensionID: String) -> EdgeExtensionItem? {
        items.first { $0.id == extensionID }
    }

    public func trust(_ extensionID: String) {
        guard let descriptor = catalog.descriptor(for: extensionID) else {
            lastBannerError = "未找到扩展：\(extensionID)"
            return
        }
        if let status = try? trustStore.trustStatus(for: descriptor), case .pendingReTrust = status {
            retrust(extensionID)
            return
        }
        do {
            try trustStore.trust(descriptor)
            lastBannerError = nil
            lastBannerMessage = "已信任并启用「\(descriptor.manifest.name)」"
            reload()
            Task { @MainActor [weak self] in
                await self?.refreshCard(extensionID: extensionID)
            }
        } catch {
            lastBannerError = error.localizedDescription
        }
    }

    /// Explicit user re-trust after file change / pendingReTrust: purges stale Python bytecode caches
    /// before recomputing and persisting the SHA-256 fingerprint.
    public func retrust(_ extensionID: String) {
        guard let descriptor = catalog.descriptor(for: extensionID) else {
            lastBannerError = "未找到扩展：\(extensionID)"
            return
        }
        do {
            try trustStore.retrust(descriptor, purgeBytecodeCaches: true)
            lastBannerError = nil
            lastBannerMessage = "已重新信任并启用「\(descriptor.manifest.name)」"
            reload()
            Task { @MainActor [weak self] in
                await self?.refreshCard(extensionID: extensionID)
            }
        } catch {
            lastBannerError = error.localizedDescription
        }
    }

    @discardableResult
    public func trustBatch(_ extensionIDs: [String]) -> Int {
        guard !isBatchTrusting else { return 0 }
        var seen: Set<String> = []
        let orderedUniqueIDs = extensionIDs.filter { seen.insert($0).inserted }
        guard !orderedUniqueIDs.isEmpty else { return 0 }

        let pendingByID = Dictionary(uniqueKeysWithValues: pendingTrustItems.map { ($0.id, $0) })
        isBatchTrusting = true
        defer { isBatchTrusting = false }

        var trustedIDs: [String] = []
        var errors: [String] = []

        for extensionID in orderedUniqueIDs {
            guard let pendingItem = pendingByID[extensionID] else { continue }
            let descriptor = catalog.descriptor(for: extensionID) ?? pendingItem.descriptor
            do {
                switch pendingItem.trustStatus {
                case .pendingReTrust:
                    try trustStore.retrust(descriptor, purgeBytecodeCaches: true)
                case .untrusted:
                    try trustStore.trust(descriptor)
                case .trusted:
                    continue
                }
                trustedIDs.append(extensionID)
            } catch {
                errors.append("\(descriptor.manifest.name)：\(error.localizedDescription)")
            }
        }

        if !trustedIDs.isEmpty {
            reload()
            lastBannerMessage = "已批量信任并启用 \(trustedIDs.count) 项扩展"
            lastBannerError = errors.isEmpty ? nil : errors.joined(separator: "；")
            let idsToRefresh = trustedIDs
            Task { @MainActor [weak self] in
                guard let self else { return }
                for id in idsToRefresh {
                    await self.refreshCard(extensionID: id)
                }
            }
        } else if !errors.isEmpty {
            lastBannerError = errors.joined(separator: "；")
        }

        return trustedIDs.count
    }

    public func revoke(_ extensionID: String) {
        do {
            try trustStore.revoke(id: extensionID)
            lastBannerError = nil
            lastBannerMessage = "已停用扩展信任：\(extensionID)"
            reload()
        } catch {
            lastBannerError = error.localizedDescription
        }
    }

    @MainActor
    public func uninstallExtension(id: String, removeConfig: Bool = false) throws {
        let displayName = item(for: id)?.descriptor.manifest.name ?? id
        do {
            try EdgeMarketplaceCatalog.uninstallExtension(
                id: id,
                extensionsDirectory: catalog.directoryURL,
                extensionConfigsDirectory: configStore.directoryURL,
                trustStore: trustStore,
                removeConfig: removeConfig
            )
        } catch {
            lastBannerError = error.localizedDescription
            throw error
        }

        // Clear any stale cached card/error state before reloading the catalog.
        items.removeAll { $0.id == id }
        lastBannerError = nil
        lastBannerMessage = removeConfig
            ? "已卸载「\(displayName)」并删除参数配置"
            : "已卸载「\(displayName)」（保留参数配置）"
        reloadExtensions()
    }

    public func openExtensionsDirectory() {
        ensureDirectoryExists()
        NSWorkspace.shared.open(catalog.directoryURL)
    }

    @discardableResult
    public func invoke(
        extensionID: String,
        actionID: String,
        params: [String: Any] = [:]
    ) async throws -> Any {
        guard let descriptor = catalog.descriptor(for: extensionID) else {
            throw EdgeExtensionError.extensionNotFound(extensionID)
        }
        let status = (try? trustStore.trustStatus(for: descriptor)) ?? .untrusted
        switch status {
        case .trusted:
            break
        case .untrusted:
            throw EdgeExtensionError.notTrusted(extensionID)
        case .pendingReTrust:
            throw EdgeExtensionError.pendingReTrust(extensionID)
        }
        guard let action = descriptor.manifest.actions.first(where: { $0.id == actionID }) else {
            throw EdgeExtensionError.actionNotAllowed("\(extensionID)/\(actionID)")
        }
        guard let executablePath = action.executablePath else {
            throw EdgeExtensionError.actionNotAllowed("\(extensionID)/\(actionID)")
        }
        let execURL = try EdgeExtensionPathPolicy.resolve(
            relativePath: executablePath,
            inside: descriptor.rootURL
        )
        guard FileManager.default.isExecutableFile(atPath: execURL.path) else {
            throw EdgeExtensionError.io("扩展脚本不可执行：\(executablePath)")
        }

        let paramsJSON = Self.encodeParamsJSON(params)
        onBeforeInvoke?(extensionID, actionID)
        let configVars = (try? configStore.runtimeInjection(for: descriptor))?.environmentVariables ?? [:]
        let environment = Self.buildExtensionEnvironment(
            descriptor: descriptor,
            action: action,
            paramsJSON: paramsJSON,
            configVariables: configVars,
            ensureRuntimeDirectories: true
        )
        let resolvedArguments = Self.resolvedProcessArguments(
            executableURL: execURL,
            rawArguments: action.args
        )

        setItemState(extensionID) { item in
            item.isRunningAction = true
            item.lastError = nil
        }
        defer {
            setItemState(extensionID) { item in
                item.isRunningAction = false
            }
        }

        let request = EdgeExtensionProcessRequest(
            executableURL: execURL,
            arguments: resolvedArguments,
            environment: environment,
            workingDirectoryURL: descriptor.rootURL,
            timeoutSeconds: action.timeoutSeconds,
            stdoutLimit: 2_097_152,
            stderrLimit: 524_288
        )

        let result: EdgeExtensionProcessOutput
        do {
            result = try await EdgeExtensionProcessRunner.run(request)
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            setItemState(extensionID) { $0.lastError = message }
            throw EdgeExtensionError.io(message)
        }

        if result.timedOut {
            let message = "扩展动作超时（>\(Int(action.timeoutSeconds))s）：\(actionID)"
            setItemState(extensionID) { $0.lastError = message }
            throw EdgeExtensionError.io(message)
        }

        let stdout = String(data: result.standardOutput, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let stderr = String(data: result.standardError, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        guard result.terminationStatus == 0 else {
            let detail = !stderr.isEmpty ? stderr : (!stdout.isEmpty ? stdout : "exit \(result.terminationStatus)")
            setItemState(extensionID) { $0.lastError = detail }
            throw EdgeExtensionError.io(detail)
        }

        let payload: Any
        if let data = stdout.data(using: .utf8),
           !data.isEmpty,
           let parsed = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) {
            payload = parsed
            if let dict = parsed as? [String: Any], let msg = dict["message"] as? String, !msg.isEmpty {
                setItemState(extensionID) { $0.lastMessage = msg }
            }
        } else {
            payload = ["ok": true, "output": stdout]
            if !stdout.isEmpty {
                setItemState(extensionID) { $0.lastMessage = String(stdout.prefix(160)) }
            }
        }

        onAfterInvoke?(extensionID, actionID)
        if !action.readOnly && action.id != descriptor.manifest.statusAction {
            Task { @MainActor [weak self] in
                await self?.refreshCard(extensionID: extensionID)
            }
        }
        return payload
    }

    public func refreshCard(extensionID: String) async {
        guard let current = item(for: extensionID),
              current.isTrusted,
              let statusAction = current.descriptor.manifest.statusAction else {
            return
        }
        setItemState(extensionID) { $0.isRefreshingCard = true }
        defer { setItemState(extensionID) { $0.isRefreshingCard = false } }

        do {
            let raw = try await invoke(extensionID: extensionID, actionID: statusAction)
            let data = try JSONSerialization.data(withJSONObject: raw, options: [])
            let snapshot = try JSONDecoder().decode(EdgeExtensionCardSnapshot.self, from: data)
            setItemState(extensionID) {
                $0.cardSnapshot = snapshot
                $0.lastError = nil
            }
        } catch {
            setItemState(extensionID) { $0.lastError = error.localizedDescription }
        }
    }

    public func refreshAllCards() async {
        let targets = items.filter { $0.isTrusted && $0.descriptor.manifest.statusAction != nil }.map(\.id)
        for id in targets {
            await refreshCard(extensionID: id)
        }
    }

    @discardableResult
    public func scaffoldStarterExtension(openFinder: Bool = true) throws -> URL {
        ensureDirectoryExists()
        let createdURL = try EdgeExtensionScaffolder.createStarterExtension(in: catalog.directoryURL)
        reload()
        let createdID = createdURL.lastPathComponent
        if let descriptor = catalog.descriptor(for: createdID) {
            try? trustStore.trust(descriptor)
            reload()
            Task { @MainActor [weak self] in
                await self?.refreshCard(extensionID: createdID)
            }
        }
        lastBannerError = nil
        lastBannerMessage = "已新建示例扩展「\(createdID)」并热加载完成"
        if openFinder {
            NSWorkspace.shared.open(createdURL)
        }
        return createdURL
    }

    public var aiExtensionPromptText: String {
        Self.makeAIExtensionPrompt(extensionsDirectoryPath: catalog.directoryURL.path)
    }

    public static var aiExtensionPromptText: String {
        makeAIExtensionPrompt(extensionsDirectoryPath: EdgeExtensionCatalog.defaultDirectoryURL.path)
    }

    public static func makeAIExtensionPrompt(extensionsDirectoryPath: String) -> String {
        """
        请帮我为 macOS 边缘侧边栏应用 EdgeDeck 编写一个免编译扩展（Zero-Compile Extension）。

        ## 目录要求
        - 扩展根目录：\(extensionsDirectoryPath)/<extension-id>/
        - `<extension-id>` 仅使用小写字母、数字和连字符（例如 `pomodoro-timer`），目录名必须与 `manifest.json` 的 `id` 完全一致。

        ## 必需文件
        1. `manifest.json`：
        ```json
        {
          "id": "<extension-id>",
          "name": "中文展示名称",
          "version": "1.0.0",
          "subtitle": "一句话说明这个小组件能做什么",
          "icon": "sparkles",
          "order": 30,
          "entry": "panel/index.html",
          "statusAction": "status",
          "quickActionIDs": ["run"],
          "hasWorkbench": true,
          "actions": [
            {
              "id": "status",
              "title": "刷新状态",
              "path": "actions/main.py",
              "args": ["status"],
              "readOnly": true,
              "timeoutSeconds": 10
            },
            {
              "id": "run",
              "title": "执行主动作",
              "path": "actions/main.py",
              "args": ["run"],
              "allowURLTrigger": true,
              "timeoutSeconds": 15
            }
          ]
        }
        ```
        2. `actions/main.py`（必须以 `#!/usr/bin/env python3` 开头并执行 `chmod +x`）：
           - 可读取环境变量：`EDGEDECK_EXT_ID`、`EDGEDECK_EXT_DIR`、`EDGEDECK_EXT_ACTION`、`EDGEDECK_EXT_PARAMS_JSON`。
           - `status` 动作需向 stdout 输出 JSON：`{"badge": "状态标签", "tone": "ok|warn|error|info", "summary": "一行摘要", "metrics": [{"label": "指标", "value": "数值", "tone": "ok"}], "items": [{"id": "row-1", "label": "条目", "detail": "说明", "action": "run"}]}`。
           - 其他动作向 stdout 输出 `{"ok": true, "message": "操作反馈"}`。
        3. `panel/index.html`（自适应浅色/深色主题 `color-scheme: light dark`）：
           - 通过 `await window.edgedeck.invoke('run', { key: 'value' })` 调用动作脚本并渲染交互界面。

        ## 我的需求
        请在此描述你想做的边缘小组件功能（如：番茄钟 / Git 待审 PR / 本地服务开关 / 每日剪贴板整理）：
        """
    }

    public func copyAIExtensionPromptToPasteboard() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(aiExtensionPromptText, forType: .string)
        lastBannerError = nil
        lastBannerMessage = "已复制 AI 生成扩展提示词，可直接粘贴给 Codex / Claude / Gemini / Cursor / Kimi"
    }

    public func handleURL(
        _ url: URL,
        onOpenWorkbench: (@MainActor (String?) -> Void)? = nil
    ) {
        do {
            let route = try EdgeExtensionURLRouter.parse(url)
            switch route {
            case .reload:
                reload()
                lastBannerError = nil
                lastBannerMessage = "已热重载 \(items.count) 个扩展"
                Task { @MainActor [weak self] in
                    await self?.refreshAllCards()
                }
            case let .open(extensionID):
                if catalog.descriptor(for: extensionID) == nil {
                    reload()
                }
                guard catalog.descriptor(for: extensionID) != nil else {
                    throw EdgeExtensionError.extensionNotFound(extensionID)
                }
                lastBannerError = nil
                if let onOpenWorkbench {
                    onOpenWorkbench(extensionID)
                } else {
                    EdgeWorkbenchWindowController.shared.show(
                        extensionManager: self,
                        selectedExtensionID: extensionID
                    )
                }
            case let .run(extensionID, actionID):
                if catalog.descriptor(for: extensionID) == nil {
                    reload()
                }
                try EdgeExtensionURLRouter.authorize(route, catalog: catalog, trustStore: trustStore)
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    do {
                        _ = try await self.invoke(extensionID: extensionID, actionID: actionID)
                        self.lastBannerError = nil
                        self.lastBannerMessage = "已执行 \(extensionID)/\(actionID)"
                    } catch {
                        self.lastBannerError = error.localizedDescription
                    }
                }
            }
        } catch {
            lastBannerError = error.localizedDescription
        }
    }

    private func setItemState(_ extensionID: String, mutate: (inout EdgeExtensionItem) -> Void) {
        guard let index = items.firstIndex(where: { $0.id == extensionID }) else { return }
        var copy = items[index]
        mutate(&copy)
        items[index] = copy
    }

    private func startDirectoryWatcher() {
        let fd = open(catalog.directoryURL.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .delete, .extend],
            queue: DispatchQueue.global(qos: .utility)
        )
        source.setEventHandler { [weak self] in
            guard let self else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.watcherDebounceTask?.cancel()
                self.watcherDebounceTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(300))
                    guard !Task.isCancelled, let self else { return }
                    self.reload()
                    await self.refreshAllCards()
                }
            }
        }
        source.setCancelHandler {
            close(fd)
        }
        watcherSource = source
        source.resume()
    }

    public static func widgetDataDirectoryURL(
        for extensionID: String,
        homeDirectoryPath: String = NSHomeDirectory()
    ) -> URL {
        URL(fileURLWithPath: homeDirectoryPath, isDirectory: true)
            .appendingPathComponent("Library/Application Support/EdgeDeck/WidgetData", isDirectory: true)
            .appendingPathComponent(extensionID, isDirectory: true)
    }

    public static func widgetCacheDirectoryURL(
        for extensionID: String,
        homeDirectoryPath: String = NSHomeDirectory()
    ) -> URL {
        URL(fileURLWithPath: homeDirectoryPath, isDirectory: true)
            .appendingPathComponent("Library/Caches/EdgeDeck/Widgets", isDirectory: true)
            .appendingPathComponent(extensionID, isDirectory: true)
    }

    public static func resolvedProcessArguments(executableURL: URL, rawArguments: [String]) -> [String] {
        let baseName = executableURL.lastPathComponent.lowercased()
        let isPythonExecutable = baseName == "python3"
            || baseName == "python"
            || baseName.hasPrefix("python3.")
            || executableURL.path == "/usr/bin/python3"
        if isPythonExecutable && !rawArguments.contains("-B") {
            return ["-B"] + rawArguments
        }
        return rawArguments
    }

    public static func buildExtensionEnvironment(
        descriptor: EdgeExtensionDescriptor,
        action: EdgeExtensionAction,
        paramsJSON: String,
        configVariables: [String: String] = [:],
        ensureRuntimeDirectories: Bool = false,
        homeDirectoryPath: String = NSHomeDirectory()
    ) -> [String: String] {
        let dataDir = widgetDataDirectoryURL(for: descriptor.id, homeDirectoryPath: homeDirectoryPath)
        let cacheDir = widgetCacheDirectoryURL(for: descriptor.id, homeDirectoryPath: homeDirectoryPath)
        if ensureRuntimeDirectories {
            try? FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
            try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        }
        var environment: [String: String] = [
            "HOME": homeDirectoryPath,
            "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
            "LANG": "en_US.UTF-8",
            "LC_ALL": "en_US.UTF-8",
            "TERM": "dumb",
            // Bytecode write suppression & isolated widget runtime dirs (read-only extension code contract).
            "PYTHONDONTWRITEBYTECODE": "1",
            "PYTHONNOUSERSITE": "1",
            "EDGEDECK_WIDGET_DATA_DIR": dataDir.path,
            "EDGEDECK_WIDGET_CACHE_DIR": cacheDir.path,
            "EDGEDECK_EXT_ID": descriptor.id,
            "EDGEDECK_EXT_DIR": descriptor.rootURL.path,
            "EDGEDECK_EXT_ACTION": action.id,
            "EDGEDECK_EXT_PARAMS_JSON": paramsJSON,
            "EDGEDECK_HOST_PID": String(ProcessInfo.processInfo.processIdentifier),
            // Compatibility aliases so HarvisBar extensions run unmodified inside EdgeDeck.
            "HARVIS_EXT_ID": descriptor.id,
            "HARVIS_EXT_DIR": descriptor.rootURL.path,
            "HARVIS_EXT_ACTION": action.id,
            "HARVIS_EXT_PARAMS_JSON": paramsJSON,
        ]
        for (key, value) in configVariables {
            environment[key] = value
        }
        if let user = ProcessInfo.processInfo.environment["USER"] {
            environment["USER"] = user
        }
        if let logname = ProcessInfo.processInfo.environment["LOGNAME"] {
            environment["LOGNAME"] = logname
        }
        for (key, value) in Self.resolvedProxyEnvironment() {
            environment[key] = value
        }
        return environment
    }

    private static func encodeParamsJSON(_ params: [String: Any]) -> String {
        guard !params.isEmpty,
              JSONSerialization.isValidJSONObject(params),
              let data = try? JSONSerialization.data(withJSONObject: params, options: []),
              let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }

    public static let defaultNoProxyList = "localhost,127.0.0.1,::1,.local"

    /// Reads live macOS Network proxy settings via `CFNetworkCopySystemProxySettings()` (zero subprocesses)
    /// so GUI-launched extension scripts seamlessly route through Clash / system proxies when enabled.
    public static func systemProxyEnvironment() -> [String: String] {
        guard let rawSettings = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any] else {
            return [:]
        }
        return proxyEnvironment(from: rawSettings)
    }

    /// Pure parser turning a `CFNetworkCopySystemProxySettings()` dictionary into child-process proxy variables.
    public static func proxyEnvironment(from settings: [String: Any]?) -> [String: String] {
        guard let settings else { return [:] }

        var env: [String: String] = [:]
        var httpProxyURL: String?
        var httpsProxyURL: String?
        var socksProxyURL: String?

        if proxyFlagEnabled(settings["HTTPEnable"]),
           let host = sanitizedProxyHost(settings["HTTPProxy"]),
           let port = validProxyPort(settings["HTTPPort"]) {
            let url = "http://\(host):\(port)"
            httpProxyURL = url
            env["HTTP_PROXY"] = url
            env["http_proxy"] = url
        }

        if proxyFlagEnabled(settings["HTTPSEnable"]),
           let host = sanitizedProxyHost(settings["HTTPSProxy"]),
           let port = validProxyPort(settings["HTTPSPort"]) {
            let url = "http://\(host):\(port)"
            httpsProxyURL = url
            env["HTTPS_PROXY"] = url
            env["https_proxy"] = url
        }

        if proxyFlagEnabled(settings["SOCKSEnable"]),
           let host = sanitizedProxyHost(settings["SOCKSProxy"]),
           let port = validProxyPort(settings["SOCKSPort"]) {
            let url = "socks5://\(host):\(port)"
            socksProxyURL = url
            env["ALL_PROXY"] = url
            env["all_proxy"] = url
        } else if let fallback = httpsProxyURL ?? httpProxyURL {
            env["ALL_PROXY"] = fallback
            env["all_proxy"] = fallback
        }

        if httpProxyURL != nil || httpsProxyURL != nil || socksProxyURL != nil {
            env["NO_PROXY"] = defaultNoProxyList
            env["no_proxy"] = defaultNoProxyList
        }

        return env
    }

    private static func resolvedProxyEnvironment(
        parentEnvironment: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String: String] {
        let systemEnv = systemProxyEnvironment()
        if !systemEnv.isEmpty {
            return systemEnv
        }
        let proxyKeys = [
            "HTTP_PROXY", "http_proxy",
            "HTTPS_PROXY", "https_proxy",
            "ALL_PROXY", "all_proxy",
            "NO_PROXY", "no_proxy",
        ]
        var inherited: [String: String] = [:]
        for key in proxyKeys {
            if let value = parentEnvironment[key], !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                inherited[key] = value
            }
        }
        if !inherited.isEmpty && inherited["NO_PROXY"] == nil && inherited["no_proxy"] == nil {
            inherited["NO_PROXY"] = defaultNoProxyList
            inherited["no_proxy"] = defaultNoProxyList
        }
        return inherited
    }

    private static func proxyFlagEnabled(_ value: Any?) -> Bool {
        if let boolValue = value as? Bool {
            return boolValue
        }
        if let number = value as? NSNumber {
            return number.intValue != 0
        }
        if let text = value as? String {
            let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return normalized == "1" || normalized == "true" || normalized == "yes"
        }
        return false
    }

    private static func sanitizedProxyHost(_ value: Any?) -> String? {
        guard let raw = value as? String else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains("/"),
              !trimmed.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0) }) else {
            return nil
        }
        if trimmed.contains(":") && !trimmed.hasPrefix("[") {
            return "[\(trimmed)]"
        }
        return trimmed
    }

    private static func validProxyPort(_ value: Any?) -> Int? {
        let parsed: Int?
        if let intValue = value as? Int {
            parsed = intValue
        } else if let number = value as? NSNumber {
            parsed = number.intValue
        } else if let text = value as? String {
            parsed = Int(text.trimmingCharacters(in: .whitespacesAndNewlines))
        } else {
            parsed = nil
        }
        guard let port = parsed, (1...65535).contains(port) else {
            return nil
        }
        return port
    }

    /// Returns the highest-count active session badge emitted by any trusted extension matching `item`.
    public func activeSessionBadge(for item: EdgePinnedItem) -> EdgeExtensionAppBadge? {
        guard item.kind == .application || item.kind == .cliAgent else {
            return nil
        }
        let bundleIdentifier: String?
        if item.kind == .application {
            bundleIdentifier = Bundle(url: URL(fileURLWithPath: item.target))?.bundleIdentifier
        } else {
            bundleIdentifier = nil
        }
        var bestBadge: EdgeExtensionAppBadge?
        for extensionItem in items where extensionItem.isTrusted {
            guard let badges = extensionItem.cardSnapshot?.appBadges, !badges.isEmpty else {
                continue
            }
            for badge in badges where badge.matches(
                title: item.title,
                targetPath: item.target,
                bundleIdentifier: bundleIdentifier
            ) {
                if let currentBest = bestBadge {
                    if badge.activeSessions > currentBest.activeSessions {
                        bestBadge = badge
                    }
                } else {
                    bestBadge = badge
                }
            }
        }
        return bestBadge
    }
}
