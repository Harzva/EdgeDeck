import CryptoKit
import Foundation

/// Copy first, update references only after verifying every destination, and
/// always retain originals. Interrupted copies are safe to retry.
@MainActor
public final class EdgeMediaMigration {
    public static let shared = EdgeMediaMigration()
    private let paths: EdgeAppPaths
    private let preferences: EdgeDeckPreferences
    private var running = false

    init(paths: EdgeAppPaths = .shared, preferences: EdgeDeckPreferences = .shared) {
        self.paths = paths
        self.preferences = preferences
    }

    public func select(_ folder: URL) throws {
        guard !running else { throw EdgeMediaError.busy }
        let volume = try EdgeMediaVolume(folder)
        var target = volume.url
        if volume.path == volume.mount {
            target.appendPathComponent("EdgeDeck-Media", isDirectory: true)
            try volume.ensure(target, requiredBytes: 0)
        }
        try paths.configureMediaLocation(at: target)
    }

    public func migrate() async throws -> String {
        guard !running else { throw EdgeMediaError.busy }
        guard var config = try paths.mediaConfiguration() else { throw EdgeMediaError.unavailable }
        running = true
        defer { running = false }
        let local = paths.baseURL
        let result = try await Task.detached(priority: .utility) { [config] in
            try Self.copyHistory(from: local, config: config)
        }.value
        guard try paths.mediaConfiguration()?.current == config.current else { throw EdgeMediaError.conflict }
        try paths.validateMediaStorage()
        try updateReferences(result.moves)
        config.previous = []
        try paths.saveMediaConfiguration(config)
        if paths == .shared { EdgePinnedDockStore.shared.reload() }
        return "已核验 \(result.count) 个文件的大小和 SHA-256，原件已保留。"
    }

    private nonisolated static func digest(_ file: URL) throws -> SHA256.Digest {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        while let data = try handle.read(upToCount: 1_048_576), !data.isEmpty { hash.update(data: data) }
        return hash.finalize()
    }

    private nonisolated static func copyHistory(from local: URL, config: EdgeMediaConfiguration) throws
        -> (moves: [String: String], count: Int) {
        let fm = FileManager.default
        let target = config.current
        var moves = [String: String]()
        var count = 0
        let excluded = Set(["Screenshots/screenshot-tags.json", "Screenshots/.shelf-metadata.json",
                            "Staging/index.json", "RecordingCleanup/uv-cache"])
        let roots = ["Screenshots", "Recordings", "RecordingCleanup", "MediaDownloads", "Staging", "DropRelay"]
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        func copy(_ base: URL, _ relative: String) throws {
            guard !excluded.contains(relative) else { return }
            let src = base.appendingPathComponent(relative)
            let meta = try src.resourceValues(forKeys: keys)
            guard meta.isSymbolicLink != true else { throw EdgeMediaError.unsafePath }
            let dest = target.url.appendingPathComponent(relative)
            if meta.isDirectory == true {
                try target.ensure(dest, requiredBytes: 0)
                moves[src.path] = dest.path
                for child in try fm.contentsOfDirectory(at: src, includingPropertiesForKeys: Array(keys)) {
                    try copy(base, relative + "/" + child.lastPathComponent)
                }
                return
            }
            guard meta.isRegularFile == true, let size = meta.fileSize else { throw EdgeMediaError.conflict }
            let hash = try digest(src)
            var candidate = dest
            var suffix = 1
            while fm.fileExists(atPath: candidate.path) {
                let props = try candidate.resourceValues(forKeys: keys)
                guard props.isSymbolicLink != true else { throw EdgeMediaError.unsafePath }
                if props.isRegularFile == true, props.fileSize == size, try digest(candidate) == hash { break }
                suffix += 1
                let stem = dest.deletingPathExtension().lastPathComponent
                candidate = dest.deletingLastPathComponent().appendingPathComponent("\(stem)-\(suffix)")
                if !dest.pathExtension.isEmpty { candidate.appendPathExtension(dest.pathExtension) }
            }
            if !fm.fileExists(atPath: candidate.path) {
                try target.ensure(candidate.deletingLastPathComponent(), requiredBytes: Int64(size))
                let partial = candidate.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).part")
                defer { try? fm.removeItem(at: partial) }
                try fm.copyItem(at: src, to: partial)
                _ = try target.check(requiredBytes: 0)
                try fm.moveItem(at: partial, to: candidate)
            }
            let after = try src.resourceValues(forKeys: keys)
            guard after.fileSize == size, after.contentModificationDate == meta.contentModificationDate,
                  try candidate.resourceValues(forKeys: keys).fileSize == size,
                  try digest(candidate) == hash else { throw EdgeMediaError.conflict }
            moves[src.path] = candidate.path
            count += 1
        }
        for previous in config.previous { _ = try previous.check(requiredBytes: 0) }
        for base in [local] + config.previous.map(\.url) {
            for folder in roots where fm.fileExists(atPath: base.appendingPathComponent(folder).path) {
                try copy(base, folder)
            }
        }
        return (moves, count)
    }

    private func updateReferences(_ moves: [String: String]) throws {
        func rewrite(_ text: String) -> String {
            if let path = moves[text] { return path }
            if text.hasPrefix("file:"), let old = URL(string: text), let new = moves[old.path] {
                return URL(fileURLWithPath: new, isDirectory: old.hasDirectoryPath).absoluteString
            }
            return text
        }
        func mapped(_ value: Any) throws -> Any {
            if let dict = value as? [String: Any] {
                var result = [String: Any]()
                for (key, item) in dict {
                    let name = rewrite(key)
                    guard result[name] == nil else { throw EdgeMediaError.conflict }
                    result[name] = try mapped(item)
                }
                return result
            }
            if let array = value as? [Any] { return try array.map(mapped) }
            if let text = value as? String { return rewrite(text) }
            return value
        }

        let files = ["recordings-index.json", "Screenshots/screenshot-tags.json",
                     "Screenshots/.shelf-metadata.json", "Staging/index.json",
                     "screenshot-index.json", "pinned-workbenches.json"]
        var updates = [(url: URL, before: Data, after: Data)]()
        let fm = FileManager.default
        for name in files {
            let url = paths.baseURL.appendingPathComponent(name)
            guard fm.fileExists(atPath: url.path) else { continue }
            let before = try Data(contentsOf: url)
            let json = try JSONSerialization.jsonObject(with: before)
            let changed = try mapped(json)
            if (json as? NSObject)?.isEqual(changed) == true { continue }
            let after = try JSONSerialization.data(withJSONObject: changed, options: [.prettyPrinted, .sortedKeys])
            updates.append((url, before, after))
        }
        var written = 0
        do {
            for update in updates {
                guard try Data(contentsOf: update.url) == update.before else { throw EdgeMediaError.conflict }
                try update.after.write(to: update.url, options: .atomic)
                written += 1
            }
            try preferences.relocateMediaPreferences(moves)
        } catch {
            for update in updates.prefix(written) where (try? Data(contentsOf: update.url)) == update.after {
                try? update.before.write(to: update.url, options: .atomic)
            }
            throw error
        }
    }
}
