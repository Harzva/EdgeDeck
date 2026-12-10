import AppKit
import Darwin
import EdgeDeckCore
import SwiftUI
import UniformTypeIdentifiers
import WebKit

// MARK: - 0. Live WebKit & Self-Footprint Memory Registry

/// Tracks live mounted `WKWebView` instances across docks, popouts, and extension workbenches,
/// and coordinates one-click idle WebKit / URLCache reclamation with zero background polling.
@MainActor
public final class EdgeMemoryRegistry: ObservableObject {
    public static let shared = EdgeMemoryRegistry()

    private final class WeakWebViewBox {
        weak var webView: WKWebView?
        init(_ webView: WKWebView) {
            self.webView = webView
        }
    }

    @Published public private(set) var latestSnapshot: EdgeSelfFootprintSnapshot
    @Published public private(set) var activeWebViewCount: Int = 0

    private var mountedWebViews: [ObjectIdentifier: WeakWebViewBox] = [:]
    private var reclaimHandlers: [UUID: @MainActor () -> Void] = [:]

    public init() {
        self.latestSnapshot = EdgeSelfFootprintSampler.sample(activeWebViewCount: 0)
    }

    public func registerWebView(_ webView: WKWebView) {
        let key = ObjectIdentifier(webView)
        mountedWebViews[key] = WeakWebViewBox(webView)
        pruneAndSyncCount()
    }

    public func unregisterWebView(_ webView: WKWebView) {
        let key = ObjectIdentifier(webView)
        mountedWebViews.removeValue(forKey: key)
        pruneAndSyncCount()
    }

    public func registerReclaimHandler(id: UUID, handler: @escaping @MainActor () -> Void) {
        reclaimHandlers[id] = handler
    }

    public func unregisterReclaimHandler(id: UUID) {
        reclaimHandlers.removeValue(forKey: id)
    }

    @discardableResult
    public func refreshSnapshot(now: Date = Date()) -> EdgeSelfFootprintSnapshot {
        pruneAndSyncCount()
        let snap = EdgeSelfFootprintSampler.sample(
            activeWebViewCount: activeWebViewCount,
            now: now
        )
        latestSnapshot = snap
        return snap
    }

    /// Reclaims shared URLCache and invokes registered idle WebView hibernation hooks
    /// without clearing `WKWebsiteDataStore.default()` login cookies.
    @discardableResult
    public func reclaimIdleMemory(now: Date = Date()) -> EdgeSelfFootprintSnapshot {
        EdgeSelfFootprintSampler.reclaimURLCache()
        let handlers = Array(reclaimHandlers.values)
        for handler in handlers {
            handler()
        }
        return refreshSnapshot(now: now)
    }

    private func pruneAndSyncCount() {
        mountedWebViews = mountedWebViews.filter { $0.value.webView != nil }
        let count = mountedWebViews.count
        if activeWebViewCount != count {
            activeWebViewCount = count
        }
    }
}

// MARK: - 1. System Pulse Sampler & Widget

public struct SystemPulseSnapshot: Equatable, Sendable {
    public let cpuUsageRatio: Double
    public let cpuLoad1m: Double
    public let processorCount: Int
    public let memoryUsedRatio: Double
    public let memoryUsedBytes: UInt64
    public let memoryTotalBytes: UInt64
    public let diskFreeRatio: Double
    public let diskFreeBytes: UInt64
    public let diskTotalBytes: UInt64
    public let sampledAt: Date

    public init(
        cpuUsageRatio: Double,
        cpuLoad1m: Double,
        processorCount: Int,
        memoryUsedRatio: Double,
        memoryUsedBytes: UInt64,
        memoryTotalBytes: UInt64,
        diskFreeRatio: Double,
        diskFreeBytes: UInt64,
        diskTotalBytes: UInt64,
        sampledAt: Date = Date()
    ) {
        self.cpuUsageRatio = min(max(cpuUsageRatio, 0), 1)
        self.cpuLoad1m = max(0, cpuLoad1m)
        self.processorCount = max(1, processorCount)
        self.memoryUsedRatio = min(max(memoryUsedRatio, 0), 1)
        self.memoryUsedBytes = memoryUsedBytes
        self.memoryTotalBytes = max(1, memoryTotalBytes)
        self.diskFreeRatio = min(max(diskFreeRatio, 0), 1)
        self.diskFreeBytes = diskFreeBytes
        self.diskTotalBytes = max(1, diskTotalBytes)
        self.sampledAt = sampledAt
    }

    public var cpuPercentText: String {
        "\(Int((cpuUsageRatio * 100).rounded()))%"
    }

    public var cpuDetailText: String {
        String(format: "负载 %.1f", cpuLoad1m)
    }

    public var memoryPercentText: String {
        "\(Int((memoryUsedRatio * 100).rounded()))%"
    }

    public var memoryDetailText: String {
        let usedGB = Double(memoryUsedBytes) / 1_073_741_824.0
        let totalGB = Double(memoryTotalBytes) / 1_073_741_824.0
        return String(format: "%.0f/%.0fG", usedGB, totalGB)
    }

    public var diskFreePercentText: String {
        "\(Int((diskFreeRatio * 100).rounded()))%"
    }

    public var diskDetailText: String {
        let freeGB = Double(diskFreeBytes) / 1_000_000_000.0
        if freeGB >= 1000 {
            return String(format: "%.1fT 剩", freeGB / 1000.0)
        }
        return String(format: "%.0fG 剩", freeGB)
    }
}

/// Zero-subprocess, zero-timer Mach/POSIX system telemetry sampler.
public final class SystemPulseSampler: @unchecked Sendable {
    private struct CPUTicks: Sendable {
        let user: UInt64
        let system: UInt64
        let idle: UInt64
        let nice: UInt64
    }

    private let lock = NSLock()
    private var previousTicks: CPUTicks?
    private let volumePath: String

    public init(volumePath: String = "/") {
        self.volumePath = volumePath
    }

    public func sample(now: Date = Date()) -> SystemPulseSnapshot {
        let cores = max(1, ProcessInfo.processInfo.activeProcessorCount)
        let load1m = readLoadAverage1m()
        let cpuRatio = readCPUUsageRatio(fallbackLoad1m: load1m, cores: cores)
        let (memUsed, memTotal) = readMemoryStats()
        let memRatio = memTotal > 0 ? Double(memUsed) / Double(memTotal) : 0
        let (diskFree, diskTotal) = readDiskStats(path: volumePath)
        let diskRatio = diskTotal > 0 ? Double(diskFree) / Double(diskTotal) : 0

        return SystemPulseSnapshot(
            cpuUsageRatio: cpuRatio,
            cpuLoad1m: load1m,
            processorCount: cores,
            memoryUsedRatio: memRatio,
            memoryUsedBytes: memUsed,
            memoryTotalBytes: memTotal,
            diskFreeRatio: diskRatio,
            diskFreeBytes: diskFree,
            diskTotalBytes: diskTotal,
            sampledAt: now
        )
    }

    private func readLoadAverage1m() -> Double {
        var averages = [Double](repeating: 0, count: 3)
        let count = getloadavg(&averages, 3)
        guard count >= 1, averages[0].isFinite else { return 0 }
        return max(0, averages[0])
    }

    private func readCPUUsageRatio(fallbackLoad1m: Double, cores: Int) -> Double {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(
            MemoryLayout<host_cpu_load_info_data_t>.stride / MemoryLayout<integer_t>.stride
        )
        let status = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }

        let loadNormalized = min(max(fallbackLoad1m / Double(max(1, cores)), 0), 1)
        guard status == KERN_SUCCESS else {
            return loadNormalized
        }

        let current = CPUTicks(
            user: UInt64(info.cpu_ticks.0),
            system: UInt64(info.cpu_ticks.1),
            idle: UInt64(info.cpu_ticks.2),
            nice: UInt64(info.cpu_ticks.3)
        )

        lock.lock()
        let previous = previousTicks
        previousTicks = current
        lock.unlock()

        guard let previous else {
            return loadNormalized
        }

        let dUser = current.user >= previous.user ? current.user - previous.user : 0
        let dSys = current.system >= previous.system ? current.system - previous.system : 0
        let dIdle = current.idle >= previous.idle ? current.idle - previous.idle : 0
        let dNice = current.nice >= previous.nice ? current.nice - previous.nice : 0
        let total = dUser + dSys + dIdle + dNice
        guard total > 0 else {
            return loadNormalized
        }
        return min(max(Double(dUser + dSys + dNice) / Double(total), 0), 1)
    }

    private func readMemoryStats() -> (used: UInt64, total: UInt64) {
        let total = max(1, ProcessInfo.processInfo.physicalMemory)
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride
        )
        let result = withUnsafeMutablePointer(to: &stats) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else {
            return (0, total)
        }
        let rawPageSize = sysconf(_SC_PAGESIZE)
        let pageSize = UInt64(rawPageSize > 0 ? rawPageSize : 4096)
        let appPages = stats.internal_page_count >= stats.purgeable_count
            ? UInt64(stats.internal_page_count - stats.purgeable_count)
            : UInt64(stats.internal_page_count)
        let wiredPages = UInt64(stats.wire_count)
        let compressedPages = UInt64(stats.compressor_page_count)
        let used = min(total, (appPages + wiredPages + compressedPages) &* pageSize)
        return (used, total)
    }

    private func readDiskStats(path: String) -> (free: UInt64, total: UInt64) {
        var fs = statvfs()
        guard statvfs(path, &fs) == 0 else {
            return (0, 1)
        }
        let unit = UInt64(fs.f_frsize > 0 ? fs.f_frsize : fs.f_bsize)
        let total = UInt64(fs.f_blocks).multipliedReportingOverflow(by: unit).partialValue
        let free = UInt64(fs.f_bavail).multipliedReportingOverflow(by: unit).partialValue
        return (min(free, total), max(1, total))
    }
}

@MainActor
public final class SystemPulseModel: ObservableObject {
    @Published public private(set) var snapshot: SystemPulseSnapshot
    @Published public private(set) var selfFootprint: EdgeSelfFootprintSnapshot
    private let sampler: SystemPulseSampler
    private let memoryRegistry: EdgeMemoryRegistry

    public init(
        sampler: SystemPulseSampler = SystemPulseSampler(),
        memoryRegistry: EdgeMemoryRegistry = .shared
    ) {
        self.sampler = sampler
        self.memoryRegistry = memoryRegistry
        self.snapshot = sampler.sample()
        self.selfFootprint = memoryRegistry.refreshSnapshot()
    }

    public func refresh() {
        snapshot = sampler.sample()
        selfFootprint = memoryRegistry.refreshSnapshot()
    }

    public func reclaimIdleMemory() {
        selfFootprint = memoryRegistry.reclaimIdleMemory()
    }
}

public struct SystemPulseWidget: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin
    @ObservedObject public var model: SystemPulseModel
    public let compact: Bool
    public let embeddedInFocusRow: Bool
    public let isExpanded: Bool

    public init(
        model: SystemPulseModel,
        compact: Bool = false,
        embeddedInFocusRow: Bool = false,
        isExpanded: Bool = true
    ) {
        self.model = model
        self.compact = compact
        self.embeddedInFocusRow = embeddedInFocusRow
        self.isExpanded = isExpanded
    }

    public var body: some View {
        let snap = model.snapshot
        let selfSnap = model.selfFootprint
        let tokens = EdgeChromePalette.tokens(for: appearanceMode, activeSkin: activeSkin, colorScheme: colorScheme)
        let ringSize: CGFloat = compact ? 50 : 52
        let healthColor = EdgeChromePalette.footprintHealthColor(
            selfSnap.health,
            for: tokens
        )
        let showsReclaimButton = selfSnap.health != .optimal || selfSnap.activeWebViewCount > 0

        let innerContent = VStack(alignment: .leading, spacing: compact ? 9 : 11) {
            if !embeddedInFocusRow {
                HStack(spacing: 6) {
                    Text(Image(systemName: "gauge.with.dots.needle.67percent"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(tokens.accent)
                    Text("系统状态")
                        .font(.system(size: 12.5, weight: .semibold))
                        .tracking(-0.2)
                        .foregroundStyle(tokens.primaryText)

                    Spacer(minLength: 4)

                    Text(Self.timeFormatter.string(from: snap.sampledAt))
                        .font(.system(size: 10.5, weight: .regular))
                        .monospacedDigit()
                        .foregroundStyle(tokens.tertiaryText)

                    Button {
                        model.refresh()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(EdgeIconButtonStyle(size: 22))
                    .help("刷新系统指标")
                }
            }

            if compact {
                Spacer(minLength: 2)
            }

            HStack(spacing: compact ? 6 : 10) {
                EdgeMetricRing(
                    title: "CPU",
                    valueText: snap.cpuPercentText,
                    subtitle: snap.cpuDetailText,
                    progress: snap.cpuUsageRatio,
                    tint: cpuTint(snap.cpuUsageRatio, tokens: tokens),
                    gradientColors: cpuGradient(snap.cpuUsageRatio, tokens: tokens),
                    size: ringSize
                )

                EdgeMetricRing(
                    title: "内存",
                    valueText: snap.memoryPercentText,
                    subtitle: snap.memoryDetailText,
                    progress: snap.memoryUsedRatio,
                    tint: memoryTint(snap.memoryUsedRatio),
                    gradientColors: memoryGradient(snap.memoryUsedRatio),
                    size: ringSize
                )

                EdgeMetricRing(
                    title: "磁盘余量",
                    valueText: snap.diskFreePercentText,
                    subtitle: snap.diskDetailText,
                    progress: snap.diskFreeRatio,
                    tint: diskTint(snap.diskFreeRatio),
                    gradientColors: diskGradient(snap.diskFreeRatio),
                    size: ringSize
                )
            }

            if compact {
                Spacer(minLength: 2)
            }

            EdgeDeckHairline(horizontalInset: 0)

            HStack(spacing: 6) {
                Circle()
                    .fill(healthColor)
                    .frame(width: 6, height: 6)

                Text(
                    compact
                        ? selfSnap.summaryLine
                        : "EdgeDeck \(selfSnap.summaryLine)"
                )
                .font(.system(size: 10.5, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(tokens.secondaryText)
                .lineLimit(1)
                .truncationMode(.tail)
                .accessibilityIdentifier("edgedeck.systempulse.selffootprint")

                Spacer(minLength: 4)

                if showsReclaimButton {
                    Button("释放") {
                        model.reclaimIdleMemory()
                    }
                    .buttonStyle(EdgeTextActionButtonStyle(prominent: selfSnap.health != .optimal))
                    .help(selfSnap.needsOptimizationHint ?? "释放闲置网页与 URLCache 内存")
                    .accessibilityIdentifier("edgedeck.systempulse.reclaim")
                } else if embeddedInFocusRow {
                    Text(Self.timeFormatter.string(from: snap.sampledAt))
                        .font(.system(size: 10))
                        .monospacedDigit()
                        .foregroundStyle(tokens.tertiaryText)

                    Button {
                        model.refresh()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(EdgeIconButtonStyle(size: 20))
                    .help("刷新系统指标")
                } else if !compact {
                    Text("\(snap.processorCount) 核")
                        .font(.system(size: 10))
                        .monospacedDigit()
                        .foregroundStyle(tokens.tertiaryText)
                }
            }
        }
        .frame(maxHeight: compact ? .infinity : nil, alignment: .top)

        if embeddedInFocusRow {
            innerContent
        } else {
            EdgeDeckSectionContainer(
                cornerRadius: EdgeArchitecturalMetrics.defaultInnerCardRadius,
                cardPadding: compact ? 12 : 14,
                fillHeight: compact,
                showBottomDivider: !compact
            ) {
                innerContent
            }
        }
    }

    private func cpuTint(_ ratio: Double, tokens: EdgeSkinTokens) -> Color {
        if ratio >= 0.85 { return EdgeChromePalette.toneColor("error", for: appearanceMode, colorScheme: colorScheme) }
        if ratio >= 0.65 { return EdgeChromePalette.toneColor("warn", for: appearanceMode, colorScheme: colorScheme) }
        return tokens.accent
    }

    private func cpuGradient(_ ratio: Double, tokens: EdgeSkinTokens) -> [Color] {
        if ratio >= 0.85 {
            return [Color(red: 0.937, green: 0.267, blue: 0.267), Color(red: 0.984, green: 0.443, blue: 0.522)]
        }
        if ratio >= 0.65 {
            return [Color(red: 0.961, green: 0.620, blue: 0.043), Color(red: 0.988, green: 0.827, blue: 0.302)]
        }
        return [tokens.accent, tokens.accentSecondary]
    }

    private func memoryTint(_ ratio: Double) -> Color {
        if ratio >= 0.88 { return EdgeChromePalette.toneColor("error", for: appearanceMode, colorScheme: colorScheme) }
        if ratio >= 0.72 { return EdgeChromePalette.toneColor("warn", for: appearanceMode, colorScheme: colorScheme) }
        return EdgeChromePalette.toneColor("ok", for: appearanceMode, colorScheme: colorScheme)
    }

    private func memoryGradient(_ ratio: Double) -> [Color] {
        if ratio >= 0.88 {
            return [Color(red: 0.937, green: 0.267, blue: 0.267), Color(red: 0.984, green: 0.443, blue: 0.522)]
        }
        if ratio >= 0.72 {
            return [Color(red: 0.961, green: 0.620, blue: 0.043), Color(red: 0.988, green: 0.827, blue: 0.302)]
        }
        return [Color(red: 0.133, green: 0.773, blue: 0.545), Color(red: 0.369, green: 0.918, blue: 0.831)]
    }

    private func diskTint(_ freeRatio: Double) -> Color {
        if freeRatio < 0.10 { return EdgeChromePalette.toneColor("error", for: appearanceMode, colorScheme: colorScheme) }
        if freeRatio < 0.20 { return EdgeChromePalette.toneColor("warn", for: appearanceMode, colorScheme: colorScheme) }
        return EdgeChromePalette.toneColor("violet", for: appearanceMode, colorScheme: colorScheme)
    }

    private func diskGradient(_ freeRatio: Double) -> [Color] {
        if freeRatio < 0.10 {
            return [Color(red: 0.937, green: 0.267, blue: 0.267), Color(red: 0.984, green: 0.443, blue: 0.522)]
        }
        if freeRatio < 0.20 {
            return [Color(red: 0.961, green: 0.620, blue: 0.043), Color(red: 0.988, green: 0.827, blue: 0.302)]
        }
        return [Color(red: 0.545, green: 0.361, blue: 0.965), Color(red: 0.925, green: 0.376, blue: 0.565)]
    }

    @MainActor
    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()
}

// MARK: - 2. Quick Capture Store & Widget

public enum QuickCaptureKind: String, Codable, Equatable, Sendable {
    case note
    case file
    case url

    public var symbolName: String {
        switch self {
        case .note: return "note.text"
        case .file: return "doc"
        case .url: return "link"
        }
    }
}

public struct QuickCaptureItem: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let kind: QuickCaptureKind
    public let title: String
    public let payload: String
    public let createdAt: Date

    public init(
        id: UUID = UUID(),
        kind: QuickCaptureKind,
        title: String,
        payload: String,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.payload = payload
        self.createdAt = createdAt
    }
}

@MainActor
public final class QuickCaptureStore: ObservableObject {
    public static let shared = QuickCaptureStore()
    public static let defaultStorageKey = "EdgeDeck.quickCapture.items"
    public static let maxItems = 24

    @Published public private(set) var items: [QuickCaptureItem] = []
    /// Session-lived unsent input draft kept in the store so switching Grid/List/Focus views never loses text.
    @Published public var draftText: String = ""

    private let defaults: UserDefaults
    private let storageKey: String

    public init(
        defaults: UserDefaults = .standard,
        storageKey: String = QuickCaptureStore.defaultStorageKey
    ) {
        self.defaults = defaults
        self.storageKey = storageKey
        self.items = Self.load(from: defaults, key: storageKey)
    }

    @discardableResult
    public func addText(_ raw: String, now: Date = Date()) -> QuickCaptureItem? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
           ["http", "https", "file"].contains(scheme) {
            if url.isFileURL {
                return addFileURL(url, now: now)
            }
            return addURL(url, now: now)
        }
        return upsert(kind: .note, title: trimmed, payload: trimmed, now: now)
    }

    @discardableResult
    public func addURL(_ url: URL, now: Date = Date()) -> QuickCaptureItem? {
        if url.isFileURL {
            return addFileURL(url, now: now)
        }
        let absolute = url.absoluteString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !absolute.isEmpty else { return nil }
        let hostLabel = url.host ?? absolute
        let title = url.path.isEmpty || url.path == "/" ? hostLabel : "\(hostLabel)\(url.path)"
        return upsert(kind: .url, title: title, payload: absolute, now: now)
    }

    @discardableResult
    public func addFileURL(_ url: URL, now: Date = Date()) -> QuickCaptureItem? {
        let standardized = url.standardizedFileURL
        let path = standardized.path
        guard !path.isEmpty else { return nil }
        let title = standardized.lastPathComponent.isEmpty ? path : standardized.lastPathComponent
        return upsert(kind: .file, title: title, payload: path, now: now)
    }

    public func remove(id: UUID) {
        items.removeAll { $0.id == id }
        persist()
    }

    public func clearAll() {
        items.removeAll()
        persist()
    }

    public func acceptDroppedProviders(_ providers: [NSItemProvider]) -> Bool {
        var accepted = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                accepted = true
                _ = provider.loadObject(ofClass: URL.self) { [weak self] url, _ in
                    guard let url else { return }
                    let resolved = (url as NSURL).filePathURL?.standardizedFileURL ?? url.standardizedFileURL
                    Task { @MainActor [weak self] in
                        self?.addFileURL(resolved)
                    }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                accepted = true
                provider.loadDataRepresentation(forTypeIdentifier: UTType.url.identifier) { [weak self] data, _ in
                    guard let data,
                          let raw = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                          let url = URL(string: raw) else { return }
                    Task { @MainActor [weak self] in
                        self?.addURL(url)
                    }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                accepted = true
                provider.loadDataRepresentation(forTypeIdentifier: UTType.plainText.identifier) { [weak self] data, _ in
                    guard let data, let text = String(data: data, encoding: .utf8) else { return }
                    Task { @MainActor [weak self] in
                        self?.addText(text)
                    }
                }
            }
        }
        return accepted
    }

    public func copyToPasteboard(_ item: QuickCaptureItem) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(item.payload, forType: .string)
    }

    public func revealInFinder(_ item: QuickCaptureItem) {
        guard item.kind == .file else { return }
        let url = URL(fileURLWithPath: item.payload)
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func upsert(
        kind: QuickCaptureKind,
        title: String,
        payload: String,
        now: Date
    ) -> QuickCaptureItem {
        let existingID = items.first(where: { $0.kind == kind && $0.payload == payload })?.id
        items.removeAll { $0.kind == kind && $0.payload == payload }
        let entry = QuickCaptureItem(
            id: existingID ?? UUID(),
            kind: kind,
            title: title,
            payload: payload,
            createdAt: now
        )
        items.insert(entry, at: 0)
        if items.count > Self.maxItems {
            items = Array(items.prefix(Self.maxItems))
        }
        persist()
        return entry
    }

    private func persist() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(items) {
            defaults.set(data, forKey: storageKey)
        }
    }

    private static func load(from defaults: UserDefaults, key: String) -> [QuickCaptureItem] {
        guard let data = defaults.data(forKey: key) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([QuickCaptureItem].self, from: data)) ?? []
    }
}

public struct QuickCaptureWidget: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin
    @Environment(\.edgeSurfaceStyle) private var surfaceStyle
    @ObservedObject public var store: QuickCaptureStore
    public let compact: Bool
    public let embeddedInFocusRow: Bool
    public let isExpanded: Bool

    @State private var isDropTargeted = false
    @State private var copiedItemID: UUID?

    public init(
        store: QuickCaptureStore,
        compact: Bool = false,
        embeddedInFocusRow: Bool = false,
        isExpanded: Bool = true
    ) {
        self.store = store
        self.compact = compact
        self.embeddedInFocusRow = embeddedInFocusRow
        self.isExpanded = isExpanded
    }

    public var body: some View {
        let tokens = EdgeChromePalette.tokens(for: appearanceMode, activeSkin: activeSkin, colorScheme: colorScheme)
        let accent = tokens.accent
        let visibleLimit = compact ? 3 : 5
        let displayedItems = Array(store.items.prefix(visibleLimit))

        let innerContent = VStack(alignment: .leading, spacing: compact ? 8 : 10) {
            if !embeddedInFocusRow {
                HStack(spacing: 6) {
                    Text(Image(systemName: "tray.and.arrow.down"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(accent)
                    Text("随手记与暂存")
                        .font(.system(size: 12.5, weight: .semibold))
                        .tracking(-0.2)
                        .foregroundStyle(tokens.primaryText)

                    if !store.items.isEmpty {
                        Text("\(store.items.count)")
                            .font(.system(size: 10.5, weight: .medium, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(tokens.secondaryText)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(tokens.subtleSurface))
                    }

                    Spacer(minLength: 4)

                    if !store.items.isEmpty {
                        Button("清空") {
                            store.clearAll()
                        }
                        .buttonStyle(EdgeTextActionButtonStyle())
                    }
                }
            }

            // Input row with crisp visible boundary (or sleek transparent hairline in .hairline mode)
            HStack(spacing: 6) {
                TextField("输入便签、链接，或拖入文件/截图…", text: $store.draftText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(tokens.primaryText)
                    .onSubmit {
                        submitDraft()
                    }

                if !store.draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button {
                        submitDraft()
                    } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(accent)
                    }
                    .buttonStyle(.plain)
                    .help("暂存条目")
                } else if embeddedInFocusRow && !store.items.isEmpty {
                    Button("清空") {
                        store.clearAll()
                    }
                    .buttonStyle(EdgeTextActionButtonStyle())
                }
            }
            .padding(.horizontal, surfaceStyle == .hairline ? 6 : 10)
            .padding(.vertical, 7)
            .background {
                if surfaceStyle == .cards {
                    RoundedRectangle(cornerRadius: EdgeArchitecturalMetrics.defaultRowCornerRadius, style: .continuous)
                        .fill(tokens.pillFill)
                } else {
                    Rectangle()
                        .fill(isDropTargeted ? accent.opacity(0.08) : .clear)
                }
            }
            .overlay(alignment: .bottom) {
                if surfaceStyle == .hairline {
                    Rectangle()
                        .fill(isDropTargeted ? accent : tokens.effectiveHairline)
                        .frame(height: isDropTargeted ? 1.5 : 0.75)
                        .allowsHitTesting(false)
                }
            }
            .overlay {
                if surfaceStyle == .cards {
                    RoundedRectangle(cornerRadius: EdgeArchitecturalMetrics.defaultRowCornerRadius, style: .continuous)
                        .strokeBorder(
                            isDropTargeted ? accent : tokens.pillBorder,
                            lineWidth: isDropTargeted ? 1.5 : 0.75
                        )
                        .allowsHitTesting(false)
                }
            }

            if displayedItems.isEmpty {
                if compact {
                    VStack(spacing: 6) {
                        Image(systemName: isDropTargeted ? "plus.circle.fill" : "arrow.down.doc")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(isDropTargeted ? accent : tokens.tertiaryText)
                        Text(isDropTargeted ? "松手暂存文件、截图或链接" : "支持拖入 Finder 文件、Tendedero 截图或链接")
                            .font(.system(size: 11))
                            .foregroundStyle(isDropTargeted ? accent : tokens.secondaryText)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                    }
                    .padding(.horizontal, 10)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(surfaceStyle == .cards ? tokens.subtleSurface.opacity(0.7) : .clear)
                    )
                } else {
                    HStack(spacing: 6) {
                        Image(systemName: isDropTargeted ? "plus.circle.fill" : "arrow.down.doc")
                            .font(.system(size: 11.5))
                            .foregroundStyle(isDropTargeted ? accent : tokens.tertiaryText)
                        Text(isDropTargeted ? "松手暂存文件、截图或链接" : "支持拖入 Finder 文件、Tendedero 截图或链接")
                            .font(.system(size: 11))
                            .foregroundStyle(isDropTargeted ? accent : tokens.secondaryText)
                            .lineLimit(2)
                    }
                    .padding(.vertical, 4)
                }
            } else {
                if compact {
                    ScrollView(.vertical, showsIndicators: false) {
                        captureItemList(displayedItems: displayedItems)
                            .padding(.bottom, 12)
                    }
                    .scrollIndicators(.hidden)
                    .edgeScrollBottomFade(height: 14)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                } else {
                    captureItemList(displayedItems: displayedItems)
                }

                if store.items.count > visibleLimit {
                    Text("还有 \(store.items.count - visibleLimit) 条历史暂存")
                        .font(.system(size: 10.5))
                        .monospacedDigit()
                        .foregroundStyle(tokens.tertiaryText)
                }
            }
        }
        .frame(maxHeight: compact ? .infinity : nil, alignment: .top)

        Group {
            if embeddedInFocusRow {
                innerContent
            } else {
                EdgeDeckSectionContainer(
                    cornerRadius: EdgeArchitecturalMetrics.defaultInnerCardRadius,
                    cardPadding: compact ? 12 : 14,
                    fillHeight: compact,
                    isFocused: isDropTargeted,
                    showBottomDivider: !compact
                ) {
                    innerContent
                }
            }
        }
        .overlay {
            if isDropTargeted && surfaceStyle == .cards {
                RoundedRectangle(cornerRadius: EdgeArchitecturalMetrics.defaultInnerCardRadius, style: .continuous)
                    .strokeBorder(accent, lineWidth: 1.5)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL, .url, .plainText], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers: providers)
        }
    }

    private func captureItemList(displayedItems: [QuickCaptureItem]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(displayedItems.enumerated()), id: \.element.id) { index, item in
                if index > 0 {
                    Divider()
                        .overlay(EdgeChromePalette.hairline(for: colorScheme))
                        .padding(.vertical, 2)
                }
                QuickCaptureRowView(
                    item: item,
                    isCopied: copiedItemID == item.id,
                    onCopy: {
                        store.copyToPasteboard(item)
                        copiedItemID = item.id
                        let copiedID = item.id
                        Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 1_200_000_000)
                            if copiedItemID == copiedID {
                                copiedItemID = nil
                            }
                        }
                    },
                    onReveal: { store.revealInFinder(item) },
                    onRemove: { store.remove(id: item.id) }
                )
            }
        }
    }

    private func submitDraft() {
        if store.addText(store.draftText) != nil {
            store.draftText = ""
        }
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        var accepted = false
        let captureStore = store

        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                accepted = true
                provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
                    guard let data,
                          let raw = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                          let url = URL(string: raw) else { return }
                    Task { @MainActor in
                        captureStore.addFileURL(url)
                    }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                accepted = true
                provider.loadDataRepresentation(forTypeIdentifier: UTType.url.identifier) { data, _ in
                    guard let data,
                          let raw = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                          let url = URL(string: raw) else { return }
                    Task { @MainActor in
                        captureStore.addURL(url)
                    }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                accepted = true
                provider.loadDataRepresentation(forTypeIdentifier: UTType.plainText.identifier) { data, _ in
                    guard let data, let text = String(data: data, encoding: .utf8) else { return }
                    Task { @MainActor in
                        captureStore.addText(text)
                    }
                }
            }
        }
        return accepted
    }
}

private struct QuickCaptureRowView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin
    let item: QuickCaptureItem
    let isCopied: Bool
    let onCopy: @MainActor () -> Void
    let onReveal: @MainActor () -> Void
    let onRemove: @MainActor () -> Void

    @State private var isHovered = false

    var body: some View {
        let tokens = EdgeChromePalette.tokens(for: appearanceMode, activeSkin: activeSkin, colorScheme: colorScheme)
        HStack(spacing: 7) {
            Button(action: onCopy) {
                HStack(spacing: 7) {
                    Image(systemName: item.kind.symbolName)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(tokens.accent)
                        .frame(width: 15)

                    Text(item.title)
                        .font(.system(size: 11.5))
                        .foregroundStyle(tokens.primaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Spacer(minLength: 4)

                    if isCopied {
                        Text("已复制")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(EdgeChromePalette.toneColor("ok", for: appearanceMode, colorScheme: colorScheme))
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("点击复制：\(item.payload)")

            if item.kind == .file {
                Button(action: onReveal) {
                    Image(systemName: "folder")
                }
                .buttonStyle(EdgeIconButtonStyle(size: 20))
                .help("在访达中显示")
            }

            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .semibold))
            }
            .buttonStyle(EdgeIconButtonStyle(size: 20))
            .opacity(isHovered ? 1.0 : 0.45)
            .help("移除此条")
        }
        .padding(.vertical, 3)
        .padding(.horizontal, 4)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isHovered ? tokens.subtleSurface : .clear)
        )
        .onHover { isHovered = $0 }
    }
}

// MARK: - 3. Starter Guide Widget

public struct StarterGuideWidget: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin
    @ObservedObject public var extensionManager: EdgeExtensionManager
    public let compact: Bool
    public let embeddedInFocusRow: Bool
    public let isExpanded: Bool
    public let userNickname: String
    public let assistantName: String
    public let onOpenStarterBundle: (@MainActor () -> Void)?
    public let onDismiss: @MainActor () -> Void

    @State private var feedbackText: String?
    @State private var feedbackIsError = false

    public init(
        extensionManager: EdgeExtensionManager,
        compact: Bool = false,
        embeddedInFocusRow: Bool = false,
        isExpanded: Bool = true,
        userNickname: String = "",
        assistantName: String = EdgeDeckPreferences.defaultAssistantName,
        onOpenStarterBundle: (@MainActor () -> Void)? = nil,
        onDismiss: @escaping @MainActor () -> Void
    ) {
        self.extensionManager = extensionManager
        self.compact = compact
        self.embeddedInFocusRow = embeddedInFocusRow
        self.isExpanded = isExpanded
        self.userNickname = userNickname
        self.assistantName = assistantName
        self.onOpenStarterBundle = onOpenStarterBundle
        self.onDismiss = onDismiss
    }

    public var body: some View {
        let tokens = EdgeChromePalette.tokens(for: appearanceMode, activeSkin: activeSkin, colorScheme: colorScheme)
        let accent = tokens.accent
        let trimmedNick = userNickname.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedAssistant = assistantName.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayAssistant = trimmedAssistant.isEmpty ? EdgeDeckPreferences.defaultAssistantName : trimmedAssistant
        let introText = trimmedNick.isEmpty
            ? "无需编译，放入一个清单和脚本即可在侧边栏拥有实时状态卡片或交互工作台。"
            : "你好，\(trimmedNick)！无需编译，放入清单与脚本即可为 \(displayAssistant) 打造实时状态卡片或交互工作台。"

        let innerContent = VStack(alignment: .leading, spacing: compact ? 7 : 9) {
            if !embeddedInFocusRow {
                HStack(spacing: 6) {
                    Text(Image(systemName: "sparkles"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(accent)
                    Text("30 秒打造专属小组件")
                        .font(.system(size: 12.5, weight: .semibold))
                        .tracking(-0.2)
                        .foregroundStyle(tokens.primaryText)

                    Spacer(minLength: 4)

                    Button(action: onDismiss) {
                        Text(Image(systemName: "xmark"))
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .buttonStyle(EdgeIconButtonStyle(size: 20))
                    .help("隐藏引导卡片")
                }
            }

            Text(introText)
                .font(.system(size: 11))
                .foregroundStyle(tokens.secondaryText)
                .fixedSize(horizontal: false, vertical: true)

            VStack(spacing: 2) {
                if let onOpenStarterBundle {
                    GuideActionRow(
                        symbol: "sparkles.rectangle.stack.fill",
                        title: "查看 5 款零权限推荐插件",
                        detail: "默认勾选 · 交互式手册预览一键启用"
                    ) {
                        onOpenStarterBundle()
                    }
                }

                GuideActionRow(
                    symbol: "plus.rectangle.on.folder",
                    title: "新建示例扩展",
                    detail: "一键生成可运行卡片模板"
                ) {
                    do {
                        let url = try extensionManager.scaffoldStarterExtension(openFinder: false)
                        feedbackIsError = false
                        feedbackText = "已生成示例：\(url.lastPathComponent)"
                    } catch {
                        feedbackIsError = true
                        feedbackText = error.localizedDescription
                    }
                }

                GuideActionRow(
                    symbol: "doc.on.doc",
                    title: "复制 AI 生成扩展提示词",
                    detail: "粘贴给 Codex / Claude / Gemini 即可生成"
                ) {
                    extensionManager.copyAIExtensionPromptToPasteboard()
                    feedbackIsError = false
                    feedbackText = "提示词已复制，直接粘贴给任意 AI Agent 即可"
                }

                GuideActionRow(
                    symbol: "folder",
                    title: "打开扩展目录",
                    detail: "查看或拖入本地扩展文件夹"
                ) {
                    extensionManager.openExtensionsDirectory()
                }
            }

            if let feedbackText {
                Text(feedbackText)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(
                        feedbackIsError
                            ? EdgeChromePalette.toneColor("error", for: colorScheme)
                            : EdgeChromePalette.toneColor("ok", for: colorScheme)
                    )
                    .lineLimit(2)
            }

            if embeddedInFocusRow {
                HStack {
                    Spacer()
                    Button("隐藏引导", action: onDismiss)
                        .buttonStyle(EdgeTextActionButtonStyle())
                }
            }

            if compact {
                Spacer(minLength: 0)
            }
        }
        .frame(maxHeight: compact ? .infinity : nil, alignment: .top)

        if embeddedInFocusRow {
            innerContent
        } else {
            EdgeDeckSectionContainer(
                cornerRadius: EdgeArchitecturalMetrics.innerCardCornerRadius,
                cardPadding: compact ? 12 : 14,
                fillHeight: compact,
                showBottomDivider: !compact
            ) {
                innerContent
            }
        }
    }
}

private struct GuideActionRow: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin
    let symbol: String
    let title: String
    let detail: String
    let action: @MainActor () -> Void

    @State private var isHovered = false

    var body: some View {
        let tokens = EdgeChromePalette.tokens(for: appearanceMode, activeSkin: activeSkin, colorScheme: colorScheme)
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(tokens.accent)
                    .frame(width: 18)

                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(tokens.primaryText)
                        .lineLimit(1)
                    Text(detail)
                        .font(.system(size: 10))
                        .foregroundStyle(tokens.tertiaryText)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                Image(systemName: "arrow.up.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(isHovered ? tokens.accent : tokens.tertiaryText)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: EdgeArchitecturalMetrics.defaultRowCornerRadius, style: .continuous)
                    .fill(isHovered ? tokens.subtleSurface : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

// MARK: - 4. Extension Deck Widget

public struct ExtensionDeckWidget: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin
    @ObservedObject public var extensionManager: EdgeExtensionManager
    public let compact: Bool
    public let embeddedInFocusRow: Bool
    public let isExpanded: Bool
    public let onOpenWorkbench: @MainActor (String?) -> Void

    public init(
        extensionManager: EdgeExtensionManager,
        compact: Bool = false,
        embeddedInFocusRow: Bool = false,
        isExpanded: Bool = true,
        onOpenWorkbench: @escaping @MainActor (String?) -> Void
    ) {
        self.extensionManager = extensionManager
        self.compact = compact
        self.embeddedInFocusRow = embeddedInFocusRow
        self.isExpanded = isExpanded
        self.onOpenWorkbench = onOpenWorkbench
    }

    public var body: some View {
        let tokens = EdgeChromePalette.tokens(for: appearanceMode, activeSkin: activeSkin, colorScheme: colorScheme)
        let accent = tokens.accent
        let displayedItems = extensionManager.items

        let innerContent = VStack(alignment: .leading, spacing: compact ? 8 : 10) {
            if !embeddedInFocusRow {
                HStack(spacing: 6) {
                    Text(Image(systemName: "puzzlepiece.extension"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(accent)
                    Text("扩展工作台")
                        .font(.system(size: 12.5, weight: .semibold))
                        .tracking(-0.2)
                        .foregroundStyle(tokens.primaryText)

                    if !extensionManager.items.isEmpty {
                        Text("\(extensionManager.items.count)")
                            .font(.system(size: 10.5, weight: .medium, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(tokens.secondaryText)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(tokens.subtleSurface))
                    }

                    Spacer(minLength: 4)

                    if !extensionManager.items.isEmpty {
                        Button {
                            Task { @MainActor in
                                await extensionManager.refreshAllCards()
                            }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .buttonStyle(EdgeIconButtonStyle(size: 22))
                        .help("刷新全部扩展卡片")
                    }

                    Button("工作台") {
                        onOpenWorkbench(nil)
                    }
                    .buttonStyle(EdgeTextActionButtonStyle())
                }
            }

            if let bannerError = extensionManager.lastBannerError, !bannerError.isEmpty {
                Text(bannerError)
                    .font(.system(size: 10.5))
                    .foregroundStyle(EdgeChromePalette.toneColor("error", for: colorScheme))
                    .lineLimit(2)
            }

            if displayedItems.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("尚未发现本地扩展。可以一键新建示例，或放入符合清单规范的脚本目录。")
                        .font(.system(size: 11))
                        .foregroundStyle(EdgeChromePalette.secondaryText(for: colorScheme))
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 6) {
                        Button("新建示例扩展") {
                            _ = try? extensionManager.scaffoldStarterExtension(openFinder: false)
                        }
                        .buttonStyle(EdgeTextActionButtonStyle(prominent: true))

                        Button("打开目录") {
                            extensionManager.openExtensionsDirectory()
                        }
                        .buttonStyle(EdgeTextActionButtonStyle())
                    }
                }
                .padding(.vertical, 2)

                if compact {
                    Spacer(minLength: 0)
                }
            } else if compact {
                ScrollView(.vertical, showsIndicators: false) {
                    extensionItemsList(displayedItems)
                        .padding(.bottom, 14)
                }
                .scrollIndicators(.hidden)
                .edgeScrollBottomFade(height: 16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            } else {
                extensionItemsList(displayedItems)
            }
        }
        .frame(maxHeight: compact ? .infinity : nil, alignment: .top)

        if embeddedInFocusRow {
            innerContent
        } else {
            EdgeDeckSectionContainer(
                cornerRadius: EdgeArchitecturalMetrics.defaultInnerCardRadius,
                cardPadding: compact ? 12 : 14,
                fillHeight: compact,
                showBottomDivider: !compact
            ) {
                innerContent
            }
        }
    }

    private func extensionItemsList(_ displayedItems: [EdgeExtensionItem]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(displayedItems.enumerated()), id: \.element.id) { index, item in
                if index > 0 {
                    Divider()
                        .overlay(EdgeChromePalette.hairline(for: colorScheme))
                        .padding(.vertical, 8)
                }
                ExtensionCardItemView(
                    item: item,
                    compact: compact,
                    onTrust: { extensionManager.trust(item.id) },
                    onRefresh: {
                        Task { @MainActor in
                            await extensionManager.refreshCard(extensionID: item.id)
                        }
                    },
                    onInvoke: { actionID, params in
                        Task { @MainActor in
                            let payload: [String: Any] = params
                            _ = try? await extensionManager.invoke(
                                extensionID: item.id,
                                actionID: actionID,
                                params: payload
                            )
                        }
                    },
                    onOpenWorkbench: { onOpenWorkbench(item.id) }
                )
            }
        }
    }
}

public struct ExtensionCardItemView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin
    public let item: EdgeExtensionItem
    public let compact: Bool
    public let showHeader: Bool
    public let onTrust: @MainActor () -> Void
    public let onRefresh: @MainActor () -> Void
    public let onInvoke: @MainActor (String, [String: String]) -> Void
    public let onOpenWorkbench: @MainActor () -> Void

    public init(
        item: EdgeExtensionItem,
        compact: Bool = false,
        showHeader: Bool = true,
        onTrust: @escaping @MainActor () -> Void,
        onRefresh: @escaping @MainActor () -> Void,
        onInvoke: @escaping @MainActor (String, [String: String]) -> Void,
        onOpenWorkbench: @escaping @MainActor () -> Void
    ) {
        self.item = item
        self.compact = compact
        self.showHeader = showHeader
        self.onTrust = onTrust
        self.onRefresh = onRefresh
        self.onInvoke = onInvoke
        self.onOpenWorkbench = onOpenWorkbench
    }

    public var body: some View {
        let tokens = EdgeChromePalette.tokens(for: appearanceMode, activeSkin: activeSkin, colorScheme: colorScheme)
        let manifest = item.descriptor.manifest
        let snapshot = item.cardSnapshot

        VStack(alignment: .leading, spacing: compact ? 6 : 7) {
            if showHeader {
                HStack(spacing: 6) {
                    EdgeExtensionLogoView(
                        extensionID: item.id,
                        rootURL: item.descriptor.rootURL,
                        logoFileName: manifest.logo,
                        fallbackSymbol: manifest.icon,
                        accentColor: tokens.accent,
                        size: 18,
                        framed: false
                    )

                    Text(manifest.name)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(tokens.primaryText)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    if case .pendingReTrust = item.trustStatus {
                        badgePill(text: "待重审", tone: "error")
                    } else if !item.isTrusted {
                        badgePill(text: "待信任", tone: "warn")
                    } else if let badge = snapshot?.badge, !badge.isEmpty {
                        badgePill(text: badge, tone: snapshot?.tone)
                    }

                    if item.isRefreshingCard || item.isRunningAction {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.75)
                    }
                }
            }

            if !item.isTrusted {
                VStack(alignment: .leading, spacing: 6) {
                    if case let .pendingReTrust(prev, curr) = item.trustStatus {
                        Text("代码已变更（\(prev.prefix(8)) → \(curr.prefix(8))），已自动熔断执行，请重新确认信任。")
                            .font(.system(size: 10.5))
                            .foregroundStyle(tokens.secondaryText)
                            .lineLimit(2)
                    } else {
                        Text("本地扩展指纹 \(item.fingerprintSummary)，首次运行前请确认信任。")
                            .font(.system(size: 10.5))
                            .foregroundStyle(tokens.secondaryText)
                            .lineLimit(2)
                    }

                    HStack(spacing: 6) {
                        Button(item.trustStatus == .untrusted ? "信任并启用" : "重新核验并信任", action: onTrust)
                            .buttonStyle(EdgeTextActionButtonStyle(prominent: true))

                        if manifest.hasWorkbench {
                            Button("查看详情", action: onOpenWorkbench)
                                .buttonStyle(EdgeTextActionButtonStyle())
                        }
                    }
                }
            } else {
                if let summary = snapshot?.summary ?? manifest.subtitle, !summary.isEmpty {
                    Text(summary)
                        .font(.system(size: 11))
                        .foregroundStyle(EdgeChromePalette.secondaryText(for: colorScheme))
                        .lineLimit(compact ? 1 : 2)
                }

                if let quotas = snapshot?.quotas, !quotas.isEmpty {
                    EdgeExtensionQuotaRingsView(
                        quotas: quotas,
                        fallbackUpdatedAt: snapshot?.updatedAt
                    )
                }

                if let heatmap = snapshot?.heatmap, !heatmap.days.isEmpty {
                    EdgeExtensionHeatmapView(heatmap: heatmap)
                }

                if let metrics = snapshot?.metrics, !metrics.isEmpty {
                    HStack(spacing: 8) {
                        ForEach(Array(metrics.prefix(3).enumerated()), id: \.offset) { _, metric in
                            VStack(alignment: .leading, spacing: 1) {
                                Text(metric.label)
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(EdgeChromePalette.tertiaryText(for: colorScheme))
                                    .lineLimit(1)
                                Text(metric.value)
                                    .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(
                                        metric.tone != nil
                                            ? EdgeChromePalette.toneColor(metric.tone, for: colorScheme)
                                            : EdgeChromePalette.primaryText(for: colorScheme)
                                    )
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 5)
                            .background(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(tokens.subtleSurface)
                            )
                        }
                    }
                }

                if let rows = snapshot?.items, !rows.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(rows.prefix(Self.visibleRowLimit(for: rows, compact: compact)))) { row in
                            extensionRowView(row)
                        }
                    }
                }

                HStack(spacing: 4) {
                    ForEach(quickActions, id: \.id) { action in
                        Button(action.title) {
                            onInvoke(action.id, [:])
                        }
                        .buttonStyle(EdgeTextActionButtonStyle(prominent: action.style == "primary"))
                        .disabled(item.isRunningAction)
                    }

                    Spacer(minLength: 4)

                    if manifest.statusAction != nil {
                        Button(action: onRefresh) {
                            Image(systemName: "arrow.clockwise")
                        }
                        .buttonStyle(EdgeIconButtonStyle(size: 22))
                        .help("刷新扩展状态")
                    }

                    if manifest.hasWorkbench {
                        Button("打开面板", action: onOpenWorkbench)
                            .buttonStyle(EdgeTextActionButtonStyle())
                    }
                }

                if let lastError = item.lastError, !lastError.isEmpty {
                    Text(lastError)
                        .font(.system(size: 10.5))
                        .foregroundStyle(EdgeChromePalette.toneColor("error", for: colorScheme))
                        .lineLimit(2)
                } else if let lastMessage = item.lastMessage, !lastMessage.isEmpty {
                    Text(lastMessage)
                        .font(.system(size: 10.5))
                        .foregroundStyle(EdgeChromePalette.toneColor("ok", for: colorScheme))
                        .lineLimit(1)
                }
            }
        }
    }

    private var quickActions: [EdgeExtensionAction] {
        let manifest = item.descriptor.manifest
        let actionsByID = Dictionary(uniqueKeysWithValues: manifest.actions.map { ($0.id, $0) })
        if !manifest.quickActionIDs.isEmpty {
            return manifest.quickActionIDs.compactMap { actionsByID[$0] }.prefix(2).map { $0 }
        }
        return manifest.actions
            .filter { $0.id != manifest.statusAction }
            .prefix(2)
            .map { $0 }
    }

    /// Structured rows (provider headers / indented accounts / inline buttons) get a larger budget
    /// so a grouped multi-account list is not truncated mid-group.
    private static func visibleRowLimit(for rows: [EdgeExtensionCardRow], compact: Bool) -> Int {
        let structured = rows.contains { $0.kind == "header" || $0.indented == true || ($0.buttons?.isEmpty == false) }
        if structured {
            return compact ? 4 : 8
        }
        return compact ? 2 : 3
    }

    @ViewBuilder
    private func extensionRowView(_ row: EdgeExtensionCardRow) -> some View {
        if row.kind == "header" {
            extensionHeaderRowView(row)
        } else if row.indented == true {
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 1)
                    .fill(EdgeChromePalette.accent(for: colorScheme).opacity(0.45))
                    .frame(width: 2)
                extensionStandardRowView(row)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, 14)
        } else {
            extensionStandardRowView(row)
        }
    }

    private func extensionHeaderRowView(_ row: EdgeExtensionCardRow) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(EdgeChromePalette.accent(for: colorScheme))
                .frame(width: 5, height: 5)
            Text(row.label)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(EdgeChromePalette.primaryText(for: colorScheme))
                .lineLimit(1)
            Spacer(minLength: 4)
            if let detail = row.detail, !detail.isEmpty {
                Text(detail)
                    .font(.system(size: 10))
                    .monospacedDigit()
                    .foregroundStyle(EdgeChromePalette.tertiaryText(for: colorScheme))
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 6)
        .padding(.top, 4)
        .padding(.bottom, 1)
    }

    private func rowInlineButton(_ btn: EdgeExtensionCardRowButton) -> some View {
        let tint = EdgeChromePalette.accent(for: colorScheme)
        return Button {
            onInvoke(btn.action, btn.params ?? [:])
        } label: {
            Text(btn.label)
                .font(.system(size: 9.5, weight: .semibold))
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(tint)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                    Capsule().fill(tint.opacity(colorScheme == .dark ? 0.18 : 0.12))
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .opacity(btn.enabled ? 1 : 0.38)
        .disabled(!btn.enabled || item.isRunningAction)
        .help(btn.enabled ? btn.label : "\(btn.label)（未安装）")
    }

    @ViewBuilder
    private func extensionStandardRowView(_ row: EdgeExtensionCardRow) -> some View {
        if let buttons = row.buttons, !buttons.isEmpty {
            let labelArea = HStack(spacing: 6) {
                Circle()
                    .fill(EdgeChromePalette.toneColor(row.tone, for: colorScheme))
                    .frame(width: 5, height: 5)
                Text(row.label)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(EdgeChromePalette.primaryText(for: colorScheme))
                    .lineLimit(1)
                    .layoutPriority(1)
                if let detail = row.detail, !detail.isEmpty {
                    Text(detail)
                        .font(.system(size: 10))
                        .foregroundStyle(EdgeChromePalette.tertiaryText(for: colorScheme))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 2)
            }
            .contentShape(Rectangle())

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    if let actionID = row.action, !actionID.isEmpty {
                        Button {
                            onInvoke(actionID, row.params ?? [:])
                        } label: {
                            labelArea
                        }
                        .buttonStyle(.plain)
                        .help(row.detail ?? row.label)
                    } else {
                        labelArea
                    }
                    HStack(spacing: 3) {
                        ForEach(buttons) { btn in
                            rowInlineButton(btn)
                        }
                    }
                    .fixedSize()
                }
                if let badges = row.badges, !badges.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 4) {
                            ForEach(badges) { badge in
                                let badgeColor = EdgeChromePalette.toneColor(badge.tone, for: colorScheme)
                                Text(badge.label)
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(badgeColor)
                                    .padding(.horizontal, 5.5)
                                    .padding(.vertical, 1.5)
                                    .background(
                                        Capsule(style: .continuous)
                                            .fill(badgeColor.opacity(colorScheme == .dark ? 0.16 : 0.11))
                                    )
                            }
                        }
                    }
                    .scrollIndicators(.hidden)
                    .padding(.leading, 11)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(EdgeChromePalette.subtleSurface(for: colorScheme).opacity(0.45))
            )
        } else {
            extensionPlainRowView(row)
        }
    }

    @ViewBuilder
    private func extensionPlainRowView(_ row: EdgeExtensionCardRow) -> some View {
        let rowContent = HStack(spacing: 6) {
            Circle()
                .fill(EdgeChromePalette.toneColor(row.tone, for: colorScheme))
                .frame(width: 5, height: 5)
            Text(row.label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(EdgeChromePalette.primaryText(for: colorScheme))
                .lineLimit(1)
            Spacer(minLength: 4)
            if let detail = row.detail, !detail.isEmpty {
                Text(detail)
                    .font(.system(size: 10.5))
                    .monospacedDigit()
                    .foregroundStyle(EdgeChromePalette.secondaryText(for: colorScheme))
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)

        if let actionID = row.action, !actionID.isEmpty {
            Button {
                onInvoke(actionID, row.params ?? [:])
            } label: {
                rowContent
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(EdgeChromePalette.subtleSurface(for: colorScheme).opacity(0.65))
                    )
            }
            .buttonStyle(.plain)
        } else {
            rowContent
        }
    }

    private func badgePill(text: String, tone: String?) -> some View {
        let tokens = EdgeChromePalette.tokens(for: appearanceMode, activeSkin: activeSkin, colorScheme: colorScheme)
        let tint = EdgeChromePalette.toneColor(tone, for: tokens)
        let isDark = tokens.isDark
        return Text(text)
            .font(.system(size: 10, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(tint)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(
                Capsule()
                    .fill(tint.opacity(isDark ? 0.18 : 0.12))
            )
    }
}

/// Swivora-inspired contribution heatmap rendered natively inside ExtensionCardItemView.
private struct EdgeExtensionHeatmapView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin

    let heatmap: EdgeExtensionCardHeatmap

    @State private var selectedDate: String?
    @State private var hoveredDate: String?

    private static let cellSize: CGFloat = 11
    private static let cellGap: CGFloat = 3
    private static let columnStride: CGFloat = 14
    private static let gutterWidth: CGFloat = 14

    var body: some View {
        let tokens = EdgeChromePalette.tokens(for: appearanceMode, activeSkin: activeSkin, colorScheme: colorScheme)
        let totalWeeks = max(1, (heatmap.days.count + 6) / 7)
        let visibleWeeks = min(max(heatmap.weeks, 8), min(16, totalWeeks))
        let startWeek = max(0, totalWeeks - visibleWeeks)
        let startDayOffset = startWeek * 7
        let visibleDays = Array(heatmap.days.dropFirst(min(startDayOffset, heatmap.days.count)))

        let activeDay = resolvedDay(in: visibleDays)
        let emeraldDot = tokens.isDark
            ? Color(red: 0.204, green: 0.827, blue: 0.600)
            : Color(red: 0.086, green: 0.639, blue: 0.290)

        VStack(alignment: .leading, spacing: 7) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .top, spacing: 4) {
                    VStack(spacing: Self.cellGap) {
                        ForEach(0..<7, id: \.self) { row in
                            Text(weekdayLabel(for: row))
                                .font(.system(size: 8.5, weight: .medium))
                                .foregroundStyle(tokens.tertiaryText)
                                .frame(width: Self.gutterWidth, height: Self.cellSize, alignment: .leading)
                        }
                    }

                    HStack(spacing: Self.cellGap) {
                        ForEach(0..<visibleWeeks, id: \.self) { relCol in
                            VStack(spacing: Self.cellGap) {
                                ForEach(0..<7, id: \.self) { row in
                                    let idx = relCol * 7 + row
                                    if idx < visibleDays.count {
                                        let day = visibleDays[idx]
                                        let isFocused = (hoveredDate ?? selectedDate) == day.date
                                            || (hoveredDate == nil && selectedDate == nil && activeDay?.date == day.date)
                                        heatmapCell(day: day, isFocused: isFocused, tokens: tokens)
                                    } else {
                                        Color.clear
                                            .frame(width: Self.cellSize, height: Self.cellSize)
                                    }
                                }
                            }
                        }
                    }
                }

                if let months = filteredMonthLabels(startWeek: startWeek, visibleWeeks: visibleWeeks),
                   !months.isEmpty {
                    ZStack(alignment: .leading) {
                        Color.clear.frame(height: 11)
                        ForEach(months, id: \.relCol) { entry in
                            Text(entry.label)
                                .font(.system(size: 8.5, weight: .medium))
                                .foregroundStyle(tokens.tertiaryText)
                                .offset(x: Self.gutterWidth + 4 + CGFloat(entry.relCol) * Self.columnStride)
                        }
                    }
                    .frame(height: 11)
                }
            }

            if let day = activeDay {
                VStack(alignment: .leading, spacing: 5.5) {
                    HStack(spacing: 5) {
                        Text(day.title ?? day.date)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(tokens.primaryText)
                            .lineLimit(1)

                        if let streak = heatmap.currentStreak, streak > 0 {
                            Text("连续 \(streak) 天")
                                .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(emeraldDot)
                                .padding(.horizontal, 5.5)
                                .padding(.vertical, 1.5)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(emeraldDot.opacity(tokens.isDark ? 0.16 : 0.11))
                                )
                        } else if let best = heatmap.bestStreak, best > 0 {
                            Text("最长 \(best) 天")
                                .font(.system(size: 9.5, weight: .medium, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(tokens.tertiaryText)
                                .padding(.horizontal, 5.5)
                                .padding(.vertical, 1.5)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(tokens.subtleSurface)
                                )
                        }

                        Spacer(minLength: 4)

                        Circle()
                            .fill(day.seconds > 0 ? emeraldDot : tokens.tertiaryText.opacity(0.5))
                            .frame(width: 6, height: 6)

                        Text(day.durationLabel ?? formatDuration(day.seconds))
                            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(tokens.primaryText)
                    }

                    if let apps = day.topApps, !apps.isEmpty {
                        let maxSeconds = max(1, max(day.seconds, apps.map(\.seconds).max() ?? 1))
                        VStack(alignment: .leading, spacing: 3.5) {
                            ForEach(Array(apps.prefix(4).enumerated()), id: \.element.id) { idx, app in
                                let ratio = min(max(Double(app.seconds) / Double(maxSeconds), 0.04), 1.0)
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 5) {
                                        Circle()
                                            .fill(idx == 0 ? tokens.accent : tokens.tertiaryText.opacity(0.65))
                                            .frame(width: 4.5, height: 4.5)
                                        Text(app.name)
                                            .font(.system(size: 10.5, weight: idx == 0 ? .medium : .regular))
                                            .foregroundStyle(idx == 0 ? tokens.primaryText : tokens.secondaryText)
                                            .lineLimit(1)
                                        Spacer(minLength: 4)
                                        Text(app.label)
                                            .font(.system(size: 10, weight: .medium, design: .rounded))
                                            .monospacedDigit()
                                            .foregroundStyle(tokens.secondaryText)
                                    }
                                    GeometryReader { geo in
                                        ZStack(alignment: .leading) {
                                            Capsule(style: .continuous)
                                                .fill(tokens.isDark ? Color.white.opacity(0.06) : Color.black.opacity(0.05))
                                            Capsule(style: .continuous)
                                                .fill(idx == 0 ? tokens.accent.opacity(0.75) : tokens.accent.opacity(0.38))
                                                .frame(width: max(4, geo.size.width * ratio))
                                        }
                                    }
                                    .frame(height: 3)
                                }
                            }
                        }
                    } else if day.seconds == 0 {
                        Text("当日暂无活跃记录 · 悬停或点击任意日期查看应用时长明细")
                            .font(.system(size: 10))
                            .foregroundStyle(tokens.tertiaryText)
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 7.5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(tokens.subtleSurface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(tokens.hairline, lineWidth: 0.75)
                        .allowsHitTesting(false)
                )
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("edgedeck.extension.heatmap")
    }

    private func heatmapCell(
        day: EdgeExtensionHeatmapDay,
        isFocused: Bool,
        tokens: EdgeSkinTokens
    ) -> some View {
        let fillColor = cellColor(level: day.level, tokens: tokens)
        let ringColor = tokens.isDark ? Color.white : tokens.accent
        return RoundedRectangle(cornerRadius: 2.5, style: .continuous)
            .fill(fillColor)
            .frame(width: Self.cellSize, height: Self.cellSize)
            .overlay(
                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                    .strokeBorder(isFocused ? ringColor : .clear, lineWidth: 1.0)
            )
            .contentShape(Rectangle())
            .onHover { hovering in
                if hovering {
                    hoveredDate = day.date
                } else if hoveredDate == day.date {
                    hoveredDate = nil
                }
            }
            .onTapGesture {
                selectedDate = day.date
            }
            .help("\(day.title ?? day.date) · \(day.durationLabel ?? formatDuration(day.seconds))")
    }

    private func cellColor(level: Int, tokens: EdgeSkinTokens) -> Color {
        if tokens.isDark {
            switch level {
            case 1: return Color.white.opacity(0.24)
            case 2: return Color.white.opacity(0.46)
            case 3: return Color.white.opacity(0.72)
            case 4...: return Color.white.opacity(0.96)
            default: return Color.white.opacity(0.085)
            }
        } else {
            switch level {
            case 1: return tokens.accent.opacity(0.26)
            case 2: return tokens.accent.opacity(0.48)
            case 3: return tokens.accent.opacity(0.74)
            case 4...: return tokens.accent.opacity(0.95)
            default: return Color.black.opacity(0.065)
            }
        }
    }

    private func weekdayLabel(for row: Int) -> String {
        switch row {
        case 0: return "M"
        case 2: return "W"
        case 4: return "F"
        default: return ""
        }
    }

    private func filteredMonthLabels(startWeek: Int, visibleWeeks: Int) -> [(relCol: Int, label: String)]? {
        guard let months = heatmap.months else { return nil }
        var result: [(relCol: Int, label: String)] = []
        var lastRelCol = -3
        for m in months {
            let rel = m.column - startWeek
            guard rel >= 0, rel < visibleWeeks - 1, rel - lastRelCol >= 2 else { continue }
            result.append((rel, m.label))
            lastRelCol = rel
        }
        return result
    }

    private func resolvedDay(in visibleDays: [EdgeExtensionHeatmapDay]) -> EdgeExtensionHeatmapDay? {
        let lookup = Dictionary(uniqueKeysWithValues: heatmap.days.map { ($0.date, $0) })
        if let hoveredDate, let found = lookup[hoveredDate] {
            return found
        }
        if let selectedDate, let found = lookup[selectedDate] {
            return found
        }
        if let defaultDate = heatmap.selectedDate, let found = lookup[defaultDate] {
            return found
        }
        return visibleDays.last(where: { $0.seconds > 0 }) ?? visibleDays.last
    }

    private func formatDuration(_ seconds: Int) -> String {
        let mins = max(0, seconds) / 60
        let h = mins / 60
        let m = mins % 60
        return h > 0 ? "\(h)h \(m)m" : "\(m)m"
    }
}

/// Swivora-inspired multi-ring AI Usage Quota dashboard rendered inside ExtensionCardItemView.
@MainActor
public struct EdgeExtensionQuotaRingsView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.edgeAppearanceMode) private var appearanceMode
    @Environment(\.edgeActiveSkin) private var activeSkin
    @ObservedObject private var preferences: EdgeDeckPreferences

    public let quotas: [EdgeExtensionQuotaRing]
    public let fallbackUpdatedAt: String?

    @State private var hoveredID: String?
    @State private var selectedID: String?

    public init(
        quotas: [EdgeExtensionQuotaRing],
        fallbackUpdatedAt: String? = nil,
        preferences: EdgeDeckPreferences = .shared
    ) {
        self.quotas = quotas
        self.fallbackUpdatedAt = fallbackUpdatedAt
        self.preferences = preferences
    }

    public var body: some View {
        let tokens = EdgeChromePalette.tokens(for: appearanceMode, activeSkin: activeSkin, colorScheme: colorScheme)
        let visibleQuotas = Array(quotas.prefix(5))
        let showRemaining = preferences.aiQuotaDisplayRemaining
        let activeQuota = resolvedQuota(in: visibleQuotas)

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "chart.pie.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(tokens.accent)
                Text("AI USAGE 额度环")
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(0.3)
                    .foregroundStyle(tokens.secondaryText)

                Spacer(minLength: 4)

                Button {
                    preferences.aiQuotaDisplayRemaining.toggle()
                } label: {
                    HStack(spacing: 3.5) {
                        Image(systemName: "arrow.left.arrow.right")
                            .font(.system(size: 8.5, weight: .semibold))
                        Text(showRemaining ? "剩余 %" : "已用 %")
                            .font(.system(size: 9.5, weight: .semibold))
                    }
                    .foregroundStyle(tokens.primaryText)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(
                        Capsule(style: .continuous)
                            .fill(tokens.pillFill)
                    )
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(tokens.pillBorder, lineWidth: 0.75)
                    )
                }
                .buttonStyle(.plain)
                .help("切换百分比显示为「已用 %」或「剩余 %」")
                .accessibilityIdentifier("edgedeck.extension.quotas.toggle")
            }

            HStack(spacing: 6) {
                ForEach(visibleQuotas) { quota in
                    let isFocused = activeQuota?.id == quota.id
                    quotaRingCell(
                        quota: quota,
                        showRemaining: showRemaining,
                        isFocused: isFocused,
                        tokens: tokens
                    )
                }
            }

            if let detail = activeQuota {
                quotaDetailPanel(detail, showRemaining: showRemaining, tokens: tokens)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("edgedeck.extension.quotas")
    }

    private func quotaRingCell(
        quota: EdgeExtensionQuotaRing,
        showRemaining: Bool,
        isFocused: Bool,
        tokens: EdgeSkinTokens
    ) -> some View {
        let palette = providerPalette(for: quota, tokens: tokens)
        let pct = quota.displayPercent(showRemaining: showRemaining)
        let progress = pct.map { min(max($0 / 100.0, 0.0), 1.0) } ?? 0.0
        let hasValue = pct != nil

        return VStack(spacing: 4.5) {
            ZStack {
                Circle()
                    .stroke(
                        tokens.isDark ? Color.white.opacity(0.09) : Color.black.opacity(0.08),
                        lineWidth: 4.2
                    )

                if hasValue {
                    Circle()
                        .trim(from: 0, to: max(progress > 0 ? 0.025 : 0, progress))
                        .stroke(
                            AngularGradient(
                                gradient: Gradient(colors: [palette.primary, palette.secondary, palette.primary]),
                                center: .center
                            ),
                            style: StrokeStyle(lineWidth: 4.2, lineCap: .round)
                        )
                        .rotationEffect(.degrees(-90))
                }

                providerCenterGlyph(for: quota, primaryColor: palette.primary, tokens: tokens)
            }
            .frame(width: 44, height: 44)
            .padding(3)
            .background(
                Circle()
                    .fill(isFocused ? palette.primary.opacity(tokens.isDark ? 0.14 : 0.09) : .clear)
            )
            .overlay(
                Circle()
                    .strokeBorder(isFocused ? palette.primary.opacity(0.55) : .clear, lineWidth: 1.0)
            )

            Text(quota.name)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(isFocused ? tokens.primaryText : tokens.secondaryText)
                .lineLimit(1)

            Text(quota.formattedPercentText(showRemaining: showRemaining))
                .font(.system(size: 10.5, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(hasValue ? palette.primary : tokens.tertiaryText)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onHover { hovering in
            if hovering {
                hoveredID = quota.id
            } else if hoveredID == quota.id {
                hoveredID = nil
            }
        }
        .onTapGesture {
            if selectedID == quota.id {
                selectedID = nil
            } else {
                selectedID = quota.id
            }
        }
        .help("\(quota.name) · 5h: \(quota.fiveHourLimit ?? "—") · Weekly: \(quota.weeklyLimit ?? "—")")
    }

    @ViewBuilder
    private func providerCenterGlyph(
        for quota: EdgeExtensionQuotaRing,
        primaryColor: Color,
        tokens: EdgeSkinTokens
    ) -> some View {
        if let appImage = resolveInstalledAppIcon(for: quota) {
            Image(nsImage: appImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 20, height: 20)
                .clipShape(RoundedRectangle(cornerRadius: 4.5, style: .continuous))
        } else {
            let monogram = providerMonogram(for: quota)
            ZStack {
                Circle()
                    .fill(primaryColor.opacity(tokens.isDark ? 0.18 : 0.12))
                    .frame(width: 22, height: 22)
                Text(monogram)
                    .font(.system(size: 10.5, weight: .bold, design: .rounded))
                    .foregroundStyle(primaryColor)
            }
        }
    }

    private func quotaDetailPanel(
        _ quota: EdgeExtensionQuotaRing,
        showRemaining: Bool,
        tokens: EdgeSkinTokens
    ) -> some View {
        let palette = providerPalette(for: quota, tokens: tokens)
        let updatedText = sanitizedDetailText(quota.updatedAt ?? fallbackUpdatedAt)
        let statusText = quota.statusLabel?.trimmingCharacters(in: .whitespacesAndNewlines)

        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Circle()
                    .fill(palette.primary)
                    .frame(width: 6, height: 6)
                Text(quota.name)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(tokens.primaryText)
                    .lineLimit(1)

                if let statusText, !statusText.isEmpty {
                    Text(statusText)
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(palette.primary)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 1.5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(palette.primary.opacity(tokens.isDark ? 0.16 : 0.11))
                        )
                }

                Spacer(minLength: 4)

                Text("\(showRemaining ? "剩余" : "已用") \(quota.formattedPercentText(showRemaining: showRemaining))")
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(quota.usedPercent != nil ? palette.primary : tokens.tertiaryText)
            }

            VStack(spacing: 3) {
                quotaMetricLine(label: "5-hour limit", value: sanitizedDetailText(quota.fiveHourLimit), tokens: tokens)
                quotaMetricLine(label: "Weekly limit", value: sanitizedDetailText(quota.weeklyLimit), tokens: tokens)
                quotaMetricLine(label: "Resets", value: sanitizedDetailText(quota.resetsAt), tokens: tokens)
                if updatedText != "—" {
                    quotaMetricLine(label: "Updated", value: updatedText, tokens: tokens)
                }
            }
        }
        .padding(.horizontal, 9.5)
        .padding(.vertical, 7.5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(tokens.subtleSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(palette.primary.opacity(0.24), lineWidth: 0.75)
                .allowsHitTesting(false)
        )
    }

    private func quotaMetricLine(label: String, value: String, tokens: EdgeSkinTokens) -> some View {
        HStack(spacing: 6) {
            Text(label)
                .font(.system(size: 10))
                .foregroundStyle(tokens.tertiaryText)
            Spacer(minLength: 6)
            Text(value)
                .font(.system(size: 10, weight: .medium, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(value == "—" ? tokens.tertiaryText : tokens.secondaryText)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    private func sanitizedDetailText(_ raw: String?) -> String {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return "—"
        }
        return trimmed
    }

    private func resolvedQuota(in visible: [EdgeExtensionQuotaRing]) -> EdgeExtensionQuotaRing? {
        if let hoveredID, let match = visible.first(where: { $0.id == hoveredID }) {
            return match
        }
        if let selectedID, let match = visible.first(where: { $0.id == selectedID }) {
            return match
        }
        return visible.first(where: { $0.usedPercent != nil }) ?? visible.first
    }

    private func resolveInstalledAppIcon(for quota: EdgeExtensionQuotaRing) -> NSImage? {
        if let bid = quota.appBundleID?.trimmingCharacters(in: .whitespacesAndNewlines),
           !bid.isEmpty,
           let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid) {
            return EdgePinnedIconCache.shared.fileIcon(forPath: appURL.path)
        }
        return nil
    }

    private func providerMonogram(for quota: EdgeExtensionQuotaRing) -> String {
        let key = quota.id.lowercased()
        if key.contains("claude") { return "C" }
        if key.contains("codex") || key.contains("openai") { return "✦" }
        if key.contains("gemini") || key.contains("antigravity") || key.contains("google") { return "G" }
        if key.contains("kimi") { return "K" }
        return String(quota.name.prefix(1)).uppercased()
    }

    private func providerPalette(
        for quota: EdgeExtensionQuotaRing,
        tokens: EdgeSkinTokens
    ) -> (primary: Color, secondary: Color) {
        let key = quota.id.lowercased()
        if key.contains("claude") {
            return (
                Color(red: 0.898, green: 0.514, blue: 0.357),
                Color(red: 0.957, green: 0.675, blue: 0.435)
            )
        }
        if key.contains("codex") || key.contains("openai") {
            return (
                Color(red: 0.129, green: 0.773, blue: 0.545),
                Color(red: 0.369, green: 0.918, blue: 0.831)
            )
        }
        if key.contains("gemini") || key.contains("antigravity") || key.contains("google") {
            return (
                Color(red: 0.349, green: 0.518, blue: 1.000),
                Color(red: 0.608, green: 0.424, blue: 1.000)
            )
        }
        if key.contains("kimi") {
            return (
                Color(red: 0.655, green: 0.455, blue: 0.988),
                Color(red: 0.259, green: 0.788, blue: 0.965)
            )
        }
        let tone = EdgeChromePalette.toneColor(quota.tone, for: tokens)
        return (tone, tokens.accentSecondary)
    }
}
