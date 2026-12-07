import CryptoKit
import Darwin
import Foundation

/// Publishes the bundled EdgeDeck skill to the stable path selected by its installer.
public enum EdgeBundledAgentSkills {
    private struct Payload {
        let version: String
        let digest: String
        let files: [String: Data]

        var releaseName: String { "\(version)-\(digest)" }
    }

    private static let versionPattern = #"[0-9]+\.[0-9]+\.[0-9]+(?:[-+][0-9A-Za-z.+-]+)?"#
    private static let releasePattern = #"^releases/"# + versionPattern + #"-[0-9a-f]{64}(?:-[0-9a-f]{32})?$"#

    /// Returns true after changing `current`. Missing resources and unregistered installs are skipped.
    @discardableResult
    public static func sync(
        bundledSkill: URL,
        managedRoot: URL,
        fileManager: FileManager = .default
    ) throws -> Bool {
        guard fileManager.fileExists(atPath: bundledSkill.path) else { return false }
        let enabled = managedRoot.appendingPathComponent("enabled")
        guard try itemType(at: enabled, fileManager: fileManager) == .typeRegular else { return false }
        let releases = managedRoot.appendingPathComponent("releases", isDirectory: true)
        try ensureDirectory(managedRoot, fileManager: fileManager)
        try ensureDirectory(releases, fileManager: fileManager)

        let payload = try readPayload(at: bundledSkill, fileManager: fileManager)
        let current = managedRoot.appendingPathComponent("current")
        let previous = managedRoot.appendingPathComponent("previous")
        let currentTarget = try releaseTarget(at: current, fileManager: fileManager)
        let currentPayload = currentTarget.flatMap {
            healthyRelease($0, in: managedRoot, fileManager: fileManager)
        }
        if currentPayload?.releaseName == payload.releaseName { return false }

        let destination = "releases/\(payload.releaseName)"
        let preferredRelease = managedRoot.appendingPathComponent(destination, isDirectory: true)
        let releaseTarget: String
        if healthyRelease(destination, in: managedRoot, fileManager: fileManager) != nil {
            releaseTarget = destination
        } else {
            let occupied = try itemType(at: preferredRelease, fileManager: fileManager) != nil
            let suffix = occupied ? "-\(UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: ""))" : ""
            releaseTarget = destination + suffix
            try stage(payload, to: managedRoot.appendingPathComponent(releaseTarget), fileManager: fileManager)
        }

        if let currentTarget, currentPayload != nil {
            _ = try self.releaseTarget(at: previous, fileManager: fileManager)
            try switchLink(at: previous, to: currentTarget, fileManager: fileManager)
        }
        try switchLink(at: current, to: releaseTarget, fileManager: fileManager)
        return true
    }

    private static func readPayload(at root: URL, fileManager: FileManager) throws -> Payload {
        guard try itemType(at: root, fileManager: fileManager) == .typeDirectory else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let files = try readFiles(at: root, prefix: "", fileManager: fileManager)
        guard let manifest = files["SKILL.md"],
              files["scripts/edgedeck-handoff.py"] != nil,
              let markdown = String(data: manifest, encoding: .utf8),
              let frontMatter = markdown.components(separatedBy: "---").dropFirst().first,
              let versionRange = frontMatter.range(
                  of: "(?m)^ +version: *\"?" + versionPattern + "\"? *$",
                  options: .regularExpression
              ),
              let valueRange = frontMatter[versionRange].range(of: versionPattern, options: .regularExpression)
        else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let version = String(frontMatter[valueRange])
        var digest = SHA256()
        for path in files.keys.sorted() {
            guard let data = files[path] else { continue }
            digest.update(data: Data("\(path.utf8.count):\(path)\(data.count):".utf8))
            digest.update(data: data)
        }
        let fingerprint = digest.finalize().map { String(format: "%02x", $0) }.joined()
        return Payload(version: version, digest: fingerprint, files: files)
    }

    private static func readFiles(
        at directory: URL,
        prefix: String,
        fileManager: FileManager
    ) throws -> [String: Data] {
        let excludedDirectories = ["__pycache__", "tests"]
        var files: [String: Data] = [:]
        for url in try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [], options: [.skipsHiddenFiles]) {
            let name = url.lastPathComponent
            if excludedDirectories.contains(name) { continue }
            let path = prefix + name
            switch try itemType(at: url, fileManager: fileManager) {
            case FileAttributeType.typeRegular:
                files[path] = try Data(contentsOf: url)
            case FileAttributeType.typeDirectory:
                let nested = try readFiles(at: url, prefix: path + "/", fileManager: fileManager)
                files.merge(nested, uniquingKeysWith: { value, _ in value })
            default:
                throw CocoaError(.fileReadCorruptFile)
            }
        }
        return files
    }

    private static func healthyRelease(_ target: String, in root: URL, fileManager: FileManager) -> Payload? {
        guard let payload = try? readPayload(at: root.appendingPathComponent(target), fileManager: fileManager),
              target == "releases/" + payload.releaseName || target.hasPrefix("releases/" + payload.releaseName + "-") else {
            return nil
        }
        return payload
    }

    private static func stage(_ payload: Payload, to destination: URL, fileManager: FileManager) throws {
        let staging = destination.deletingLastPathComponent().appendingPathComponent(".install-\(UUID().uuidString)")
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? fileManager.removeItem(at: staging) }
        for (path, contents) in payload.files {
            let file = staging.appendingPathComponent(path)
            try fileManager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try contents.write(to: file)
        }
        try fileManager.moveItem(at: staging, to: destination)
    }

    private static func ensureDirectory(_ url: URL, fileManager: FileManager) throws {
        if let type = try itemType(at: url, fileManager: fileManager) {
            guard type == .typeDirectory else { throw CocoaError(.fileWriteFileExists) }
        } else {
            try fileManager.createDirectory(at: url, withIntermediateDirectories: false)
        }
    }

    private static func releaseTarget(at url: URL, fileManager: FileManager) throws -> String? {
        guard let type = try itemType(at: url, fileManager: fileManager) else { return nil }
        guard type == .typeSymbolicLink else { throw CocoaError(.fileWriteFileExists) }
        let target = try fileManager.destinationOfSymbolicLink(atPath: url.path)
        guard target.range(of: releasePattern, options: .regularExpression) != nil else {
            throw CocoaError(.fileWriteFileExists)
        }
        return target
    }

    private static func switchLink(at url: URL, to target: String, fileManager: FileManager) throws {
        let staging = url.deletingLastPathComponent().appendingPathComponent(".link-\(UUID().uuidString)")
        try fileManager.createSymbolicLink(atPath: staging.path, withDestinationPath: target)
        defer { try? fileManager.removeItem(at: staging) }
        guard rename(staging.path, url.path) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
    }

    private static func itemType(at url: URL, fileManager: FileManager) throws -> FileAttributeType? {
        do {
            let attributes = try fileManager.attributesOfItem(atPath: url.path)
            return attributes[.type] as? FileAttributeType
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            return nil
        }
    }
}
