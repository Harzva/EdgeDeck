import Darwin
import Foundation

/// Health classification for EdgeDeck's own Mach physical memory footprint (`phys_footprint`).
public enum EdgeFootprintHealth: String, Equatable, Sendable {
    case optimal
    case elevated
    case anomaly

    public static let elevatedThresholdMB: Double = 80
    public static let anomalyThresholdMB: Double = 160

    public var displayLabel: String {
        switch self {
        case .optimal: return "极低耗"
        case .elevated: return "偏高"
        case .anomaly: return "异常高耗"
        }
    }

    public static func classify(footprintMB: Double) -> EdgeFootprintHealth {
        if footprintMB.isNaN || footprintMB <= elevatedThresholdMB {
            return .optimal
        }
        if footprintMB <= anomalyThresholdMB {
            return .elevated
        }
        return .anomaly
    }
}

/// Immutable snapshot of EdgeDeck's exact macOS physical footprint and resident memory.
public struct EdgeSelfFootprintSnapshot: Equatable, Sendable {
    public static let bytesPerMB: Double = 1_048_576.0

    public let physicalFootprintBytes: UInt64
    public let residentBytes: UInt64
    public let activeWebViewCount: Int
    public let health: EdgeFootprintHealth
    public let sampledAt: Date

    public init(
        physicalFootprintBytes: UInt64,
        residentBytes: UInt64 = 0,
        activeWebViewCount: Int = 0,
        health: EdgeFootprintHealth? = nil,
        sampledAt: Date = Date()
    ) {
        self.physicalFootprintBytes = physicalFootprintBytes
        self.residentBytes = residentBytes
        self.activeWebViewCount = max(0, activeWebViewCount)
        let mb = Double(physicalFootprintBytes) / Self.bytesPerMB
        self.health = health ?? EdgeFootprintHealth.classify(footprintMB: mb)
        self.sampledAt = sampledAt
    }

    public var footprintMB: Double {
        Double(physicalFootprintBytes) / Self.bytesPerMB
    }

    public var residentMB: Double {
        Double(residentBytes) / Self.bytesPerMB
    }

    public var formattedFootprint: String {
        if physicalFootprintBytes == 0 {
            return "0 MB"
        }
        let mb = footprintMB
        if mb < 9.95 {
            return String(format: "%.1f MB", locale: Locale(identifier: "en_US_POSIX"), mb)
        }
        return "\(Int(mb.rounded())) MB"
    }

    public var summaryLine: String {
        if activeWebViewCount > 0 {
            return "自身 \(formattedFootprint) · \(health.displayLabel) · \(activeWebViewCount) 网页"
        }
        return "自身 \(formattedFootprint) · \(health.displayLabel)"
    }

    public var needsOptimizationHint: String? {
        switch health {
        case .optimal:
            return nil
        case .elevated:
            if activeWebViewCount > 0 {
                return "当前挂载 \(activeWebViewCount) 个网页工作台，可点击释放清理闲置内存"
            }
            return "内存占用偏高，可点击释放清理缓存与闲置资源"
        case .anomaly:
            if activeWebViewCount > 0 {
                return "内存占用异常偏高（含 \(activeWebViewCount) 个网页工作台），建议立即释放闲置网页与缓存"
            }
            return "内存占用异常偏高，建议立即释放缓存以回收内存"
        }
    }
}

/// Zero-subprocess, sub-0.05ms Mach `task_info(TASK_VM_INFO)` self-memory sampler.
public struct EdgeSelfFootprintSampler: Sendable {
    public init() {}

    /// Reads the current process's `phys_footprint` and `resident_size` directly from Mach.
    /// Falls back safely to 0 bytes if `task_info` does not return `KERN_SUCCESS`.
    public static func sample(
        activeWebViewCount: Int = 0,
        now: Date = Date()
    ) -> EdgeSelfFootprintSnapshot {
        sample(activeWebViewCount: activeWebViewCount, now: now, reader: readRawTaskVMInfo)
    }

    /// Reclaims URL cache responses without affecting login cookies or storage.
    public static func reclaimURLCache(_ cache: URLCache = .shared) {
        cache.removeAllCachedResponses()
    }

    internal static func sample(
        activeWebViewCount: Int = 0,
        now: Date = Date(),
        reader: () -> (kernResult: kern_return_t, physicalFootprintBytes: UInt64, residentBytes: UInt64)
    ) -> EdgeSelfFootprintSnapshot {
        let reading = reader()
        guard reading.kernResult == KERN_SUCCESS else {
            return EdgeSelfFootprintSnapshot(
                physicalFootprintBytes: 0,
                residentBytes: 0,
                activeWebViewCount: activeWebViewCount,
                health: .optimal,
                sampledAt: now
            )
        }
        return EdgeSelfFootprintSnapshot(
            physicalFootprintBytes: reading.physicalFootprintBytes,
            residentBytes: reading.residentBytes,
            activeWebViewCount: activeWebViewCount,
            sampledAt: now
        )
    }

    private static func readRawTaskVMInfo() -> (
        kernResult: kern_return_t,
        physicalFootprintBytes: UInt64,
        residentBytes: UInt64
    ) {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.stride / MemoryLayout<integer_t>.stride
        )
        let kernResult = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                Darwin.task_info(
                    mach_task_self_,
                    task_flavor_t(TASK_VM_INFO),
                    intPtr,
                    &count
                )
            }
        }
        guard kernResult == KERN_SUCCESS else {
            return (kernResult, 0, 0)
        }
        return (KERN_SUCCESS, UInt64(info.phys_footprint), UInt64(info.resident_size))
    }
}
