import Darwin
import EdgeDeckCore
import Foundation

/// Stage a movie or GIF on the selected volume. Publish it only after the
/// encoder has finished and without replacing a file created in the meantime.
struct EdgeRecordingDestination: Sendable {
    let output: URL
    let temporary: URL
    let paths: EdgeAppPaths
    private let mediaRoot: URL?

    init(output: URL, paths: EdgeAppPaths, requiredBytes: Int64 = 0) throws {
        self.output = output
        self.paths = paths
        let directory = output.deletingLastPathComponent()
        let workspace: URL
        if paths.hasMediaLocation {
            mediaRoot = paths.mediaRootURL
            workspace = paths.mediaTemporaryDirectory
            try paths.ensureMediaDirectory(directory, requiredBytes: requiredBytes)
            try paths.ensureMediaDirectory(workspace)
        } else {
            mediaRoot = nil
            // The store prepares the directory. Do not recursively create a missing mount.
            workspace = directory
        }
        temporary = workspace.appendingPathComponent(".edgedeck-\(UUID().uuidString).\(output.pathExtension)")
        try validate()
    }

    func validate() throws {
        guard mediaRoot == (paths.hasMediaLocation ? paths.mediaRootURL : nil) else {
            throw NSError(domain: "EdgeDeckRecorder", code: 211, userInfo: [
                NSLocalizedDescriptionKey: "媒体保存位置已更改，请重新开始。"
            ])
        }
        if mediaRoot != nil { try paths.validateMediaStorage() }
    }

    func publish() throws {
        try validate()
        // An exclusive rename cannot copy across volumes, even if a mount changes.
        guard renamex_np(temporary.path, output.path, UInt32(RENAME_EXCL)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    func discard() {
        guard (try? validate()) != nil else { return }
        try? FileManager.default.removeItem(at: temporary)
    }
}
