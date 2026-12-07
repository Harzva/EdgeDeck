import Foundation

/// Pure-local JSON ledger for daily active frontmost macOS application durations.
/// Stored at `~/Library/Application Support/EdgeDeck/WidgetData/mac-activity-heatmap/activity.json`
/// with zero TCC access and zero background polling timers.
public final class EdgeMacActivityStore: @unchecked Sendable {
    public static let extensionID = "mac-activity-heatmap"
    public static let maxSingleSegmentSeconds: TimeInterval = 3600
    public static let retentionDays: Int = 365

    public struct AppEntry: Codable, Equatable, Sendable {
        public var name: String
        public var bundleID: String
        public var seconds: Int

        public init(name: String, bundleID: String, seconds: Int) {
            self.name = name
            self.bundleID = bundleID
            self.seconds = seconds
        }
    }

    public struct DayRecord: Codable, Equatable, Sendable {
        public var totalSeconds: Int
        public var apps: [String: AppEntry]

        public init(totalSeconds: Int = 0, apps: [String: AppEntry] = [:]) {
            self.totalSeconds = totalSeconds
            self.apps = apps
        }
    }

    public struct Ledger: Codable, Equatable, Sendable {
        public var schemaVersion: Int
        public var updatedAt: String
        public var days: [String: DayRecord]

        public init(
            schemaVersion: Int = 1,
            updatedAt: String = "",
            days: [String: DayRecord] = [:]
        ) {
            self.schemaVersion = schemaVersion
            self.updatedAt = updatedAt
            self.days = days
        }
    }

    public let fileURL: URL
    private let lock = NSLock()
    private var ledger: Ledger
    private var lastKnownFileModifiedAt: Date?

    public init(fileURL: URL) {
        self.fileURL = fileURL.standardizedFileURL
        self.ledger = Ledger()
        reload()
    }

    public convenience init(homeDirectoryPath: String = NSHomeDirectory()) {
        let url = URL(fileURLWithPath: homeDirectoryPath, isDirectory: true)
            .appendingPathComponent("Library/Application Support/EdgeDeck/WidgetData/\(Self.extensionID)/activity.json")
        self.init(fileURL: url)
    }

    public func currentLedger() -> Ledger {
        lock.lock()
        defer { lock.unlock() }
        return ledger
    }

    public func reload() {
        lock.lock()
        defer { lock.unlock() }
        loadFromDiskLocked()
    }

    public func reloadIfModifiedExternally() {
        lock.lock()
        defer { lock.unlock() }
        let modDate = (try? fileURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        if modDate != lastKnownFileModifiedAt {
            loadFromDiskLocked()
        }
    }

    public func clearHistory() throws {
        lock.lock()
        ledger = Ledger(schemaVersion: 1, updatedAt: Self.iso8601String(Date()), days: [:])
        lock.unlock()
        try save()
    }

    /// Records an active interval `[start, end]` attributed to `(appName, bundleID)`,
    /// capping a single uninterrupted segment at `maxSingleSegmentSeconds` and splitting cleanly across local midnight.
    @discardableResult
    public func recordSegment(
        appName: String,
        bundleID: String,
        start: Date,
        end: Date,
        calendar: Calendar = .current
    ) -> Int {
        guard end > start else { return 0 }
        let totalElapsed = end.timeIntervalSince(start)
        let cappedTotal = min(totalElapsed, Self.maxSingleSegmentSeconds)
        guard cappedTotal >= 1.0 else { return 0 }
        let effectiveEnd = start.addingTimeInterval(cappedTotal)

        let cleanName = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanBundleID = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = cleanName.isEmpty ? (cleanBundleID.isEmpty ? "Unknown App" : cleanBundleID) : cleanName
        let appKey = cleanBundleID.isEmpty ? resolvedName.lowercased() : cleanBundleID

        var cursor = start
        var totalRecorded = 0

        lock.lock()
        while cursor < effectiveEnd {
            let startOfDay = calendar.startOfDay(for: cursor)
            guard let nextDay = calendar.date(byAdding: .day, value: 1, to: startOfDay) else {
                break
            }
            let sliceEnd = min(effectiveEnd, nextDay)
            let seconds = Int(sliceEnd.timeIntervalSince(cursor).rounded(.down))
            if seconds > 0 {
                let key = Self.dayKey(for: startOfDay, calendar: calendar)
                var day = ledger.days[key] ?? DayRecord()
                day.totalSeconds += seconds
                var app = day.apps[appKey] ?? AppEntry(name: resolvedName, bundleID: cleanBundleID, seconds: 0)
                app.name = resolvedName
                app.seconds += seconds
                day.apps[appKey] = app
                ledger.days[key] = day
                totalRecorded += seconds
            }
            cursor = sliceEnd
        }

        if totalRecorded > 0 {
            pruneOldDaysLocked(referenceDate: effectiveEnd, calendar: calendar)
            ledger.updatedAt = Self.iso8601String(effectiveEnd)
        }
        lock.unlock()

        return totalRecorded
    }

    public func save() throws {
        lock.lock()
        var snapshot = ledger
        if snapshot.updatedAt.isEmpty {
            snapshot.updatedAt = Self.iso8601String(Date())
            ledger.updatedAt = snapshot.updatedAt
        }
        lock.unlock()

        let manager = FileManager.default
        let dir = fileURL.deletingLastPathComponent()
        try manager.createDirectory(at: dir, withIntermediateDirectories: true)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(snapshot)
        try data.write(to: fileURL, options: .atomic)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)

        let modDate = (try? fileURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        lock.lock()
        lastKnownFileModifiedAt = modDate
        lock.unlock()
    }

    private func loadFromDiskLocked() {
        let manager = FileManager.default
        guard manager.fileExists(atPath: fileURL.path),
              let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode(Ledger.self, from: data) else {
            ledger = Ledger()
            lastKnownFileModifiedAt = nil
            return
        }
        ledger = decoded
        lastKnownFileModifiedAt = (try? fileURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    private func pruneOldDaysLocked(referenceDate: Date, calendar: Calendar) {
        guard let cutoff = calendar.date(byAdding: .day, value: -Self.retentionDays, to: calendar.startOfDay(for: referenceDate)) else {
            return
        }
        let cutoffKey = Self.dayKey(for: cutoff, calendar: calendar)
        ledger.days = ledger.days.filter { $0.key >= cutoffKey }
    }

    public static func dayKey(for date: Date, calendar: Calendar = .current) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        let y = comps.year ?? 1970
        let m = comps.month ?? 1
        let d = comps.day ?? 1
        return String(format: "%04d-%02d-%02d", y, m, d)
    }

    private static func iso8601String(_ date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }
}
