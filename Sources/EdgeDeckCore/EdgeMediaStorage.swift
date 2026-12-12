import Darwin
import Foundation

public extension Notification.Name {
    static let edgeMediaLocationDidChange = Notification.Name("EdgeDeck.mediaLocationDidChange")
}

enum EdgeMediaError: LocalizedError {
    case unavailable, readOnly, insufficient, unsafePath, busy, conflict

    var errorDescription: String? {
        switch self {
        case .unavailable: "外置存储不可用，请重新连接原磁盘并检查保存位置。已停止写入。"
        case .readOnly: "媒体目录只读或没有写入权限，已停止写入。"
        case .insufficient: "媒体磁盘剩余空间不足，已停止写入。"
        case .unsafePath: "请在已挂载的磁盘上选择独立媒体文件夹，不能使用链接或应用数据目录。"
        case .busy: "正在迁移媒体，请等待迁移完成。"
        case .conflict: "文件发生变化或索引冲突，迁移已停止。原件已保留。"
        }
    }
}

/// A path alone cannot identify removable media. Never resolve a missing mount by
/// creating ancestors, or accept a different disk mounted under the same name.
struct EdgeMediaVolume: Codable, Equatable, Sendable {
    let path: String
    let mount: String
    let uuid: String
    var url: URL { URL(fileURLWithPath: path, isDirectory: true) }

    init(_ folder: URL) throws {
        let canonical = folder.standardizedFileURL.resolvingSymlinksInPath()
        guard folder.isFileURL, canonical.hasDirectoryPath || FileManager.default.fileExists(atPath: canonical.path),
              let values = try? canonical.resourceValues(forKeys: [.volumeUUIDStringKey, .volumeURLKey, .isDirectoryKey]),
              values.isDirectory == true, let id = values.volumeUUIDString, !id.isEmpty,
              let volume = values.volume else { throw EdgeMediaError.unavailable }
        path = canonical.path
        mount = volume.standardizedFileURL.path
        uuid = id
        guard path != "/Volumes", path != "/" else { throw EdgeMediaError.unsafePath }
        if path.hasPrefix("/Volumes/") {
            let components = canonical.pathComponents
            guard components.count >= 3, mount == "/Volumes/" + components[2] else {
                throw EdgeMediaError.unavailable
            }
        }
    }

    func check(requiredBytes: Int64) throws -> Int64 {
        guard try EdgeMediaVolume(url) == self,
              let values = try? url.resourceValues(forKeys: [.volumeIsReadOnlyKey, .volumeAvailableCapacityKey]),
              let capacity = values.volumeAvailableCapacity else { throw EdgeMediaError.unavailable }
        guard values.volumeIsReadOnly == false, access(path, W_OK | X_OK) == 0 else {
            throw EdgeMediaError.readOnly
        }
        let free = Int64(capacity)
        guard free - 128 * 1024 * 1024 >= max(0, requiredBytes) else { throw EdgeMediaError.insufficient }
        return free
    }

    // Walk from an already-open root. A concurrent unmount cannot redirect
    // mkdirat to the parent disk. O_NOFOLLOW also rejects links within the tree.
    func ensure(_ directory: URL, requiredBytes: Int64) throws {
        let target = directory.standardizedFileURL
        guard target.isFileURL, target.path == path || target.path.hasPrefix(path + "/") else {
            throw EdgeMediaError.unsafePath
        }
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        var fd = open(path, flags)
        guard fd >= 0 else { throw EdgeMediaError.unavailable }
        defer { close(fd) }
        _ = try check(requiredBytes: requiredBytes)
        var original = stat()
        guard fstat(fd, &original) == 0 else { throw EdgeMediaError.unavailable }
        for name in target.pathComponents.dropFirst(url.pathComponents.count) {
            guard name != ".", name != "..", !name.contains("/") else { throw EdgeMediaError.unsafePath }
            guard mkdirat(fd, name, 0o700) == 0 || errno == EEXIST else {
                throw errno == ENOSPC ? EdgeMediaError.insufficient : EdgeMediaError.unavailable
            }
            let child = openat(fd, name, flags)
            guard child >= 0 else { throw EdgeMediaError.unsafePath }
            close(fd)
            fd = child
            var s = stat()
            guard fstat(fd, &s) == 0, s.st_dev == original.st_dev else { throw EdgeMediaError.unsafePath }
        }
        guard faccessat(fd, ".", W_OK | X_OK, 0) == 0 else { throw EdgeMediaError.readOnly }
    }
}

struct EdgeMediaConfiguration: Codable, Sendable {
    var current: EdgeMediaVolume
    var previous: [EdgeMediaVolume]
}

extension EdgeAppPaths {
    var mediaConfigurationURL: URL { baseURL.appendingPathComponent("media-location.json") }

    func mediaConfiguration() throws -> EdgeMediaConfiguration? {
        do {
            return try JSONDecoder().decode(EdgeMediaConfiguration.self, from: Data(contentsOf: mediaConfigurationURL))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        } catch {
            throw EdgeMediaError.unavailable
        }
    }

    public var hasMediaLocation: Bool {
        do { return try mediaConfiguration() != nil } catch { return true }
    }

    public var mediaRootURL: URL {
        do { return try mediaConfiguration()?.current.url ?? baseURL }
        catch { return URL(fileURLWithPath: "/dev/null/unavailable", isDirectory: true) }
    }

    public var mediaTemporaryDirectory: URL { mediaRootURL.appendingPathComponent("Temporary", isDirectory: true) }
    public var recordingCleanupDirectory: URL { mediaRootURL.appendingPathComponent("RecordingCleanup", isDirectory: true) }

    public func configureMediaLocation(at url: URL) throws {
        let next = try EdgeMediaVolume(url)
        _ = try next.check(requiredBytes: 0)
        let local = baseURL.resolvingSymlinksInPath().path
        guard next.path != next.mount, next.path != local, !next.path.hasPrefix(local + "/"), !local.hasPrefix(next.path + "/") else {
            throw EdgeMediaError.unsafePath
        }
        let prior = try mediaConfiguration()
        if prior?.current == next { return }
        var pending = prior?.previous ?? []
        if let old = prior?.current { pending.append(old) }
        pending.removeAll { $0 == next }
        for old in pending {
            guard old.path != next.path, !next.path.hasPrefix(old.path + "/"), !old.path.hasPrefix(next.path + "/") else {
                throw EdgeMediaError.unsafePath
            }
        }
        let config = EdgeMediaConfiguration(current: next, previous: pending)
        for name in ["Screenshots/Staging", "Screenshots/Imported", "Screenshots/Pinned", "Recordings",
                     "RecordingCleanup", "MediaDownloads", "Staging", "Temporary", "DropRelay"] {
            try next.ensure(next.url.appendingPathComponent(name, isDirectory: true), requiredBytes: 0)
        }
        try FileManager.default.createDirectory(at: baseURL, withIntermediateDirectories: true)
        try saveMediaConfiguration(config)
    }

    func saveMediaConfiguration(_ config: EdgeMediaConfiguration) throws {
        try JSONEncoder().encode(config).write(to: mediaConfigurationURL, options: .atomic)
        NotificationCenter.default.post(name: .edgeMediaLocationDidChange, object: nil)
    }

    public func mediaStatus() -> (available: Bool, freeBytes: Int64, message: String) {
        do {
            guard let volume = try mediaConfiguration()?.current else {
                return (false, 0, "尚未设置，当前使用应用默认目录。")
            }
            return (true, try volume.check(requiredBytes: 0), "已连接")
        } catch { return (false, 0, error.localizedDescription) }
    }

    public func validateMediaStorage(requiredBytes: Int64 = 0) throws {
        _ = try mediaConfiguration()?.current.check(requiredBytes: requiredBytes)
    }

    public func ensureMediaDirectory(_ directory: URL, requiredBytes: Int64 = 0) throws {
        if let volume = try mediaConfiguration()?.current {
            try volume.ensure(directory, requiredBytes: requiredBytes)
        } else {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
    }
}
