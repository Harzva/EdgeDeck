import Foundation

/// A physical keyboard key plus Carbon modifier flags. Kept independent of the
/// original preset enum so existing user preferences remain compatible.
public struct EdgeCaptureShortcut: Codable, Equatable, Sendable {
    public let keyCode: UInt32
    public let modifiers: UInt32

    public init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    public init?(preset: EdgeHotkeyPreset) {
        guard let keyCode = preset.carbonKeyCode else { return nil }
        self.init(keyCode: keyCode, modifiers: preset.carbonModifiers)
    }

    public static let command: UInt32 = 256
    public static let shift: UInt32 = 512
    public static let option: UInt32 = 2048
    public static let control: UInt32 = 4096
    private static let allowedModifiers = command | shift | option | control

    // Standard macOS virtual key codes (ANSI physical-key labels).
    private static let keyNames: [UInt32: String] = [
        0:"A", 1:"S", 2:"D", 3:"F", 4:"H", 5:"G", 6:"Z", 7:"X", 8:"C", 9:"V",
        11:"B", 12:"Q", 13:"W", 14:"E", 15:"R", 16:"Y", 17:"T", 18:"1", 19:"2",
        20:"3", 21:"4", 22:"6", 23:"5", 24:"=", 25:"9", 26:"7", 27:"-", 28:"8",
        29:"0", 30:"]", 31:"O", 32:"U", 33:"[", 34:"I", 35:"P", 37:"L", 38:"J",
        39:"'", 40:"K", 41:";", 42:"\\", 43:",", 44:"/", 45:"N", 46:"M", 47:".",
        49:"Space", 50:"`", 96:"F5", 97:"F6", 98:"F7", 99:"F3", 100:"F8", 101:"F9",
        103:"F11", 105:"F13", 106:"F16", 107:"F14", 109:"F10", 111:"F12", 113:"F15",
        118:"F4", 120:"F2", 122:"F1", 123:"←", 124:"→", 125:"↓", 126:"↑"
    ]

    public var keyName: String? { Self.keyNames[keyCode] }

    public var displayName: String {
        var result = ""
        if modifiers & Self.control != 0 { result += "⌃" }
        if modifiers & Self.option != 0 { result += "⌥" }
        if modifiers & Self.shift != 0 { result += "⇧" }
        if modifiers & Self.command != 0 { result += "⌘" }
        return result + (keyName ?? "Key \(keyCode)")
    }

    public var isValidRecordingShortcut: Bool {
        guard keyName != nil, modifiers & ~Self.allowedModifiers == 0,
              modifiers.nonzeroBitCount >= 2,
              modifiers & (Self.command | Self.option | Self.control) != 0 else { return false }
        // Preserve conventional Apple capture shortcuts even when absent from
        // the symbolic hotkey preference domain (the OS supplies defaults).
        if modifiers & (Self.command | Self.shift) == (Self.command | Self.shift),
           [20, 21, 23, 22].contains(keyCode) { return false }
        return true
    }
}

public enum EdgeNativeScreenshotShortcut: Equatable, Sendable {
    case assigned(EdgeCaptureShortcut)
    case disabled
    case unavailable

    public static let defaultArea = EdgeCaptureShortcut(keyCode: 21, modifiers: EdgeCaptureShortcut.command | EdgeCaptureShortcut.shift)

    /// macOS owns these shortcuts. Reading preferences does not grant or alter
    /// system permissions. Unspecified entries use macOS's standard defaults.
    public static func area(in symbolicHotkeys: [String: Any]?) -> Self {
        resolve(id: "30", defaultShortcut: defaultArea, in: symbolicHotkeys)
    }

    public static func currentArea() -> Self {
        area(in: UserDefaults(suiteName: "com.apple.symbolichotkeys")?.dictionary(forKey: "AppleSymbolicHotKeys"))
    }

    public static func configuredCaptureShortcuts(in symbolicHotkeys: [String: Any]?) -> [EdgeCaptureShortcut] {
        let defaults: [(String, UInt32, UInt32)] = [("28",20,0), ("29",20,EdgeCaptureShortcut.control), ("30",21,0), ("31",21,EdgeCaptureShortcut.control), ("184",23,0)]
        return defaults.compactMap { id, key, extra in
            let fallback = EdgeCaptureShortcut(keyCode: key, modifiers: EdgeCaptureShortcut.command | EdgeCaptureShortcut.shift | extra)
            if case .assigned(let chord) = resolve(id: id, defaultShortcut: fallback, in: symbolicHotkeys) { return chord }
            return nil
        }
    }

    private static func resolve(id: String, defaultShortcut: EdgeCaptureShortcut, in entries: [String: Any]?) -> Self {
        guard let raw = entries?[id] else { return .assigned(defaultShortcut) }
        guard let entry = raw as? [String: Any], let enabled = entry["enabled"] as? NSNumber else { return .unavailable }
        guard enabled.boolValue else { return .disabled }
        guard let value = entry["value"] as? [String: Any],
              let parameters = value["parameters"] as? [NSNumber], parameters.count >= 3,
              let code = UInt32(exactly: parameters[1].int64Value),
              let cocoaFlags = UInt32(exactly: parameters[2].int64Value) else { return .unavailable }
        var modifiers: UInt32 = 0
        if cocoaFlags & (1 << 17) != 0 { modifiers |= EdgeCaptureShortcut.shift }
        if cocoaFlags & (1 << 18) != 0 { modifiers |= EdgeCaptureShortcut.control }
        if cocoaFlags & (1 << 19) != 0 { modifiers |= EdgeCaptureShortcut.option }
        if cocoaFlags & (1 << 20) != 0 { modifiers |= EdgeCaptureShortcut.command }
        let chord = EdgeCaptureShortcut(keyCode: code, modifiers: modifiers)
        return chord.keyName != nil ? .assigned(chord) : .unavailable
    }

    public var displayName: String {
        switch self {
        case .assigned(let chord): return chord.displayName
        case .disabled: return "已关闭"
        case .unavailable: return "查看系统设置"
        }
    }
}
