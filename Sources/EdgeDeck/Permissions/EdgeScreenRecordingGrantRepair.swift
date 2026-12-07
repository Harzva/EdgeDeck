import AppKit
import EdgeDeckCore
import Foundation

@MainActor
enum EdgeScreenRecordingGrantRepair {
    private static var isRepairing = false

    static func confirmAndRepair(preferences: EdgeDeckPreferences) async {
        guard !isRepairing else { return }
        isRepairing = true
        defer { isRepairing = false }

        let bundle = Bundle.main
        guard let identifier = bundle.bundleIdentifier, identifier == "io.edgedeck.app",
              bundle.bundleURL.pathExtension.lowercased() == "app",
              NSRunningApplication.current.bundleURL?.standardizedFileURL == bundle.bundleURL.standardizedFileURL else {
            showError("请从已安装的 EdgeDeck.app 打开录屏面板，再修复授权。")
            return
        }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "修复 EdgeDeck 的旧录屏授权？"
        alert.informativeText = "这会清除 EdgeDeck 的「录屏与系统录音」授权记录。随后请在系统设置中重新允许当前版本。"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "清除并重新授权")
        alert.window.level = .modalPanel
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertSecondButtonReturn else { return }

        do {
            try await Task.detached(priority: .userInitiated) {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
                process.arguments = ["reset", "ScreenCapture", identifier]
                let diagnostics = Pipe()
                process.standardOutput = diagnostics
                process.standardError = diagnostics
                try process.run()
                let output = diagnostics.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                guard process.terminationReason == .exit, process.terminationStatus == 0 else {
                    let detail = String(decoding: output, as: UTF8.self)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let reason = detail.isEmpty ? "系统工具退出码为 \(process.terminationStatus)。" : detail
                    throw NSError(domain: "EdgeDeck.ScreenRecordingGrantRepair",
                                  code: Int(process.terminationStatus),
                                  userInfo: [NSLocalizedDescriptionKey: reason])
                }
            }.value
        } catch {
            showError(error.localizedDescription)
            return
        }

        EdgePermissionManager.shared.authorizeScreenRecording(preferences: preferences)
    }

    private static func showError(_ detail: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "未能修复 EdgeDeck 录屏授权"
        alert.informativeText = detail
        alert.addButton(withTitle: "好")
        alert.window.level = .modalPanel
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}
