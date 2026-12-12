import Combine
import Foundation

// MARK: - Duration Presets & Recorded Clip Model

public enum EdgeRecordingDurationPreset: Int, CaseIterable, Identifiable, Sendable {
    case unlimited = 0
    case sec15 = 15
    case sec30 = 30
    case sec60 = 60
    case sec180 = 180

    public var id: Int { rawValue }

    public var displayName: String {
        switch self {
        case .unlimited: return "不限"
        case .sec15: return "15s"
        case .sec30: return "30s"
        case .sec60: return "60s"
        case .sec180: return "3m"
        }
    }
}

public struct EdgeRecordingItem: Identifiable, Equatable, Codable, Sendable {
    public let id: UUID
    public let videoPath: String
    public var gifPath: String?
    public let title: String
    public let appName: String?
    public let windowTitle: String?
    public let durationSeconds: Double
    public let fileSizeBytes: Int64
    public let width: Int
    public let height: Int
    public let createdAt: Date

    public init(
        id: UUID = UUID(),
        videoPath: String,
        gifPath: String? = nil,
        title: String,
        appName: String? = nil,
        windowTitle: String? = nil,
        durationSeconds: Double,
        fileSizeBytes: Int64,
        width: Int,
        height: Int,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.videoPath = videoPath
        self.gifPath = gifPath
        self.title = title
        self.appName = appName
        self.windowTitle = windowTitle
        self.durationSeconds = durationSeconds
        self.fileSizeBytes = fileSizeBytes
        self.width = width
        self.height = height
        self.createdAt = createdAt
    }

    public var videoURL: URL {
        URL(fileURLWithPath: videoPath)
    }

    public var gifURL: URL? {
        guard let gifPath, !gifPath.isEmpty else { return nil }
        return URL(fileURLWithPath: gifPath)
    }

    public var formattedDuration: String {
        let total = max(0, Int(durationSeconds.rounded()))
        let mins = total / 60
        let secs = total % 60
        return String(format: "%02d:%02d", mins, secs)
    }

    public var formattedSize: String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: max(0, fileSizeBytes))
    }

    public var formattedDimensions: String {
        guard width > 0, height > 0 else { return "" }
        return "\(width)×\(height)"
    }
}

// MARK: - Screen Recording Store (Index + Custom Output Directory)

@MainActor
public final class EdgeScreenRecordingStore: ObservableObject {
    public static let shared = EdgeScreenRecordingStore()

    nonisolated public static let maxStoredItems = 80

    @Published public private(set) var items: [EdgeRecordingItem] = []

    public let paths: EdgeAppPaths
    public let preferences: EdgeDeckPreferences
    private let fileManager: FileManager
    private var mediaChanges: AnyCancellable?

    public init(
        paths: EdgeAppPaths = .shared,
        preferences: EdgeDeckPreferences = .shared,
        fileManager: FileManager = .default
    ) {
        self.paths = paths
        self.preferences = preferences
        self.fileManager = fileManager
        loadIndex()
        mediaChanges = NotificationCenter.default.publisher(for: .edgeMediaLocationDidChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }
    }

    public var indexFileURL: URL {
        paths.baseURL.appendingPathComponent("recordings-index.json", isDirectory: false)
    }

    public var customOutputFolderURL: URL? {
        guard !paths.hasMediaLocation,
              let raw = preferences.recordingOutputFolderPath?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        // An offline selection must not silently become the local default.
        return URL(fileURLWithPath: (raw as NSString).expandingTildeInPath, isDirectory: true)
            .standardizedFileURL
    }

    public var effectiveOutputDirectory: URL {
        customOutputFolderURL ?? paths.recordingsDirectory
    }

    public func ensureOutputDirectory() throws -> URL {
        if let custom = customOutputFolderURL {
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: custom.path, isDirectory: &isDirectory),
                  isDirectory.boolValue, fileManager.isWritableFile(atPath: custom.path) else {
                throw NSError(domain: "EdgeDeckRecorder", code: 210, userInfo: [
                    NSLocalizedDescriptionKey: "录屏保存位置不可用，请检查磁盘连接和写入权限。"
                ])
            }
            return custom
        }
        let directory = paths.recordingsDirectory
        try paths.ensureMediaDirectory(directory)
        return directory
    }

    public func setCustomOutputFolder(_ url: URL) {
        let standardized = url.standardizedFileURL.path
        preferences.recordingOutputFolderPath = standardized
    }

    public func clearCustomOutputFolder() {
        preferences.recordingOutputFolderPath = nil
    }

    public func refresh() {
        loadIndex()
    }

    public func addRecording(_ item: EdgeRecordingItem) {
        var next = items.filter { $0.id != item.id && $0.videoPath != item.videoPath }
        next.insert(item, at: 0)
        if !paths.hasMediaLocation, next.count > Self.maxStoredItems {
            next = Array(next.prefix(Self.maxStoredItems))
        }
        items = next
        saveIndex()
    }

    public func attachGIF(id: UUID, gifURL: URL) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        var updated = items
        updated[idx].gifPath = gifURL.standardizedFileURL.path
        items = updated
        saveIndex()
    }

    public func deleteRecording(id: UUID, removeFiles: Bool = true) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        let removed = items[idx]
        if removeFiles {
            guard (try? paths.validateMediaStorage()) != nil,
                  (try? fileManager.removeItem(at: removed.videoURL)) != nil else { return }
            if let gifURL = removed.gifURL {
                try? fileManager.removeItem(at: gifURL)
            }
        }
        var updated = items
        updated.remove(at: idx)
        items = updated
        saveIndex()
    }

    public func generateOutputURL(
        appName: String?,
        windowTitle: String?,
        date: Date = Date()
    ) -> URL {
        // Naming is side-effect free. The recorder must preflight the volume before opening a writer.
        let dir = effectiveOutputDirectory
        let rawLabel = (appName?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? (windowTitle?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? "Screen"
        let sanitizedLabel = Self.sanitizeFilenameComponent(rawLabel)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: date)
        let baseName = "EdgeDeck_\(sanitizedLabel)_\(stamp)"

        var candidate = dir.appendingPathComponent("\(baseName).mp4", isDirectory: false)
        var suffix = 2
        while fileManager.fileExists(atPath: candidate.path) {
            candidate = dir.appendingPathComponent("\(baseName)-\(suffix).mp4", isDirectory: false)
            suffix += 1
        }
        return candidate
    }

    private func loadIndex() {
        guard let data = try? Data(contentsOf: indexFileURL) else {
            return
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let decoded = try? decoder.decode([EdgeRecordingItem].self, from: data) else {
            return
        }
        // An unavailable file is not evidence of deletion. Retain both the MP4 and GIF
        // references so that a detached drive can be remounted without rebuilding the index.
        items = decoded
    }

    private func saveIndex() {
        try? fileManager.createDirectory(at: paths.baseURL, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(items) else { return }
        try? data.write(to: indexFileURL, options: .atomic)
    }

    private static func sanitizeFilenameComponent(_ raw: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:?%*|\"<> \t\r\n")
        let cleaned = raw.unicodeScalars.map { scalar in
            forbidden.contains(scalar) ? "_" : String(scalar)
        }.joined()
        let collapsed = cleaned.replacingOccurrences(of: "__+", with: "_", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "._-"))
        let prefix = String(collapsed.prefix(32))
        return prefix.isEmpty ? "Clip" : prefix
    }
}
