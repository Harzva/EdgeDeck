import Foundation
import XCTest
@testable import EdgeDeckCore

final class EdgeCaptureShortcutsTests: XCTestCase {
    func testNativeAreaDefaultCustomAndDisabled() {
        XCTAssertEqual(EdgeNativeScreenshotShortcut.area(in: [:]).displayName, "⇧⌘4")
        let entries: [String: Any] = ["30": ["enabled": true, "value": ["parameters": [65535, 15, (1 << 18) | (1 << 19)]]]]
        XCTAssertEqual(EdgeNativeScreenshotShortcut.area(in: entries).displayName, "⌃⌥R")
        XCTAssertEqual(EdgeNativeScreenshotShortcut.area(in: ["30": ["enabled": false]]), .disabled)
        XCTAssertEqual(EdgeNativeScreenshotShortcut.area(in: ["30": ["enabled": true]]), .unavailable)
        XCTAssertTrue(EdgeNativeScreenshotShortcut.configuredCaptureShortcuts(in: entries).contains(EdgeCaptureShortcut(keyCode: 15, modifiers: 4096 | 2048)))
    }

    func testRecordingShortcutRejectsPlainKeysAndReservedCaptureKeys() {
        XCTAssertFalse(EdgeCaptureShortcut(keyCode: 15, modifiers: 0).isValidRecordingShortcut)
        XCTAssertFalse(EdgeCaptureShortcut(keyCode: 15, modifiers: EdgeCaptureShortcut.command).isValidRecordingShortcut)
        XCTAssertFalse(EdgeNativeScreenshotShortcut.defaultArea.isValidRecordingShortcut)
        XCTAssertFalse(EdgeCaptureShortcut(keyCode: 65535, modifiers: 4096 | 2048).isValidRecordingShortcut)
        XCTAssertTrue(EdgeCaptureShortcut(keyCode: 15, modifiers: 4096 | 2048).isValidRecordingShortcut)
        XCTAssertEqual(EdgeCaptureShortcut(keyCode: 15, modifiers: 4096 | 2048).displayName, "⌃⌥R")
    }

    @MainActor
    func testCustomRecordingShortcutPersistsAndPresetReplacesIt() throws {
        let suite = "EdgeDeck.CaptureShortcutTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = EdgeDeckPreferences(defaults: defaults)
        let custom = EdgeCaptureShortcut(keyCode: 12, modifiers: EdgeCaptureShortcut.control | EdgeCaptureShortcut.shift)
        prefs.setCustomRecordShortcut(custom)
        XCTAssertEqual(prefs.effectiveRecordShortcut, custom)
        XCTAssertEqual(prefs.recordShortcutDisplayName, "⌃⇧Q")
        XCTAssertEqual(EdgeDeckPreferences(defaults: defaults).effectiveRecordShortcut, custom)
        prefs.recordShortcut = .optionShiftR
        XCTAssertNil(prefs.customRecordShortcut)
        XCTAssertEqual(EdgeDeckPreferences(defaults: defaults).recordShortcutDisplayName, "⌥⇧R")
        prefs.recordShortcut = .disabled
        XCTAssertNil(prefs.effectiveRecordShortcut)
    }

    @MainActor
    func testCustomShortcutCannotReplaceDrawerOrSearch() {
        let manager = EdgeGlobalHotkeyManager()
        defer { manager.stop() }
        manager.reregister(drawer: .controlOptionE, search: .controlOptionSpace, record: .controlOptionR,
                           customRecord: EdgeCaptureShortcut(preset: .controlOptionE))
        XCTAssertFalse(manager.status.recordRegistered)
        manager.reregister(drawer: .controlOptionE, search: .controlOptionSpace, record: .controlOptionR,
                           customRecord: EdgeCaptureShortcut(preset: .controlOptionSpace))
        XCTAssertFalse(manager.status.recordRegistered)
    }
}
