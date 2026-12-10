import Carbon
import Combine
import Foundation

/// Zero-TCC global hotkey manager using Carbon `RegisterEventHotKey` with Combine live re-registration.
@MainActor
public final class EdgeGlobalHotkeyManager {
    public struct RegistrationStatus: Equatable, Sendable {
        public let drawerRegistered: Bool
        public let searchRegistered: Bool
        public let recordRegistered: Bool

        public init(
            drawerRegistered: Bool,
            searchRegistered: Bool,
            recordRegistered: Bool = false
        ) {
            self.drawerRegistered = drawerRegistered
            self.searchRegistered = searchRegistered
            self.recordRegistered = recordRegistered
        }
    }

    private static let hotKeySignature: OSType = 0x4544_434B // "EDCK"
    private static let drawerHotKeyID: UInt32 = 1
    private static let searchHotKeyID: UInt32 = 2
    private static let recordHotKeyID: UInt32 = 3

    private final class CallbackBox: @unchecked Sendable {
        weak var manager: EdgeGlobalHotkeyManager?
        init(manager: EdgeGlobalHotkeyManager) {
            self.manager = manager
        }
    }

    public private(set) var status = RegistrationStatus(drawerRegistered: false, searchRegistered: false, recordRegistered: false)

    private var eventHandlerRef: EventHandlerRef?
    private var drawerHotKeyRef: EventHotKeyRef?
    private var searchHotKeyRef: EventHotKeyRef?
    private var recordHotKeyRef: EventHotKeyRef?
    private var callbackBox: CallbackBox?
    private var onToggleDrawer: (@MainActor () -> Void)?
    private var onToggleSearch: (@MainActor () -> Void)?
    private var onToggleRecord: (@MainActor () -> Void)?
    private var cancellables: Set<AnyCancellable> = []
    private var isEditingRecordingShortcut = false

    public init() {}

    deinit {
        // Explicit cleanup should happen via `stop()` on the main actor.
    }

    public func start(
        preferences: EdgeDeckPreferences,
        onToggleDrawer: @escaping @MainActor () -> Void,
        onToggleSearch: @escaping @MainActor () -> Void,
        onToggleRecord: (@MainActor () -> Void)? = nil
    ) {
        stop()
        self.onToggleDrawer = onToggleDrawer
        self.onToggleSearch = onToggleSearch
        self.onToggleRecord = onToggleRecord

        installCarbonHandler()
        reregister(
            drawer: preferences.drawerShortcut,
            search: preferences.searchShortcut,
            record: preferences.recordShortcut,
            customRecord: preferences.customRecordShortcut
        )

        preferences.$drawerShortcut
            .combineLatest(preferences.$searchShortcut, preferences.$recordShortcut, preferences.$customRecordShortcut)
            .dropFirst()
            .sink { [weak self] drawerPreset, searchPreset, recordPreset, customRecord in
                self?.reregister(drawer: drawerPreset, search: searchPreset, record: recordPreset, customRecord: customRecord)
            }
            .store(in: &cancellables)
    }

    public func reregister(
        drawer: EdgeHotkeyPreset,
        search: EdgeHotkeyPreset,
        record: EdgeHotkeyPreset = .disabled,
        customRecord: EdgeCaptureShortcut? = nil
    ) {
        guard !isEditingRecordingShortcut else { return }
        unregisterAllHotKeys()

        let drawerOK = register(preset: drawer, id: Self.drawerHotKeyID, targetRef: &drawerHotKeyRef)
        let searchOK: Bool
        if search != .disabled,
           drawer != .disabled,
           search.carbonKeyCode == drawer.carbonKeyCode,
           search.carbonModifiers == drawer.carbonModifiers {
            // Avoid registering two identical shortcuts against the same key combo.
            searchOK = false
        } else {
            searchOK = register(preset: search, id: Self.searchHotKeyID, targetRef: &searchHotKeyRef)
        }

        let chord = customRecord ?? EdgeCaptureShortcut(preset: record)
        let recordCollidesWithDrawer = chord != nil && chord == EdgeCaptureShortcut(preset: drawer)
        let recordCollidesWithSearch = chord != nil && chord == EdgeCaptureShortcut(preset: search)
        let recordOK: Bool
        let system = UserDefaults(suiteName: "com.apple.symbolichotkeys")?.dictionary(forKey: "AppleSymbolicHotKeys")
        let systemCaptureKeys = EdgeNativeScreenshotShortcut.configuredCaptureShortcuts(in: system)
        if let chord, chord.isValidRecordingShortcut, !recordCollidesWithDrawer, !recordCollidesWithSearch, !systemCaptureKeys.contains(chord) {
            recordOK = register(chord: chord, id: Self.recordHotKeyID, targetRef: &recordHotKeyRef)
        } else {
            recordOK = false
        }

        status = RegistrationStatus(drawerRegistered: drawerOK, searchRegistered: searchOK, recordRegistered: recordOK)
    }

    /// While the editor owns keyboard focus, prevent existing EdgeDeck global
    /// shortcuts from opening another window or starting a recording.
    public func beginRecordingShortcutEdit() {
        guard eventHandlerRef != nil, !isEditingRecordingShortcut else { return }
        isEditingRecordingShortcut = true
        unregisterAllHotKeys()
    }

    public func endRecordingShortcutEdit(preferences: EdgeDeckPreferences) {
        guard isEditingRecordingShortcut else { return }
        isEditingRecordingShortcut = false
        reregister(drawer: preferences.drawerShortcut, search: preferences.searchShortcut, record: preferences.recordShortcut, customRecord: preferences.customRecordShortcut)
    }

    /// UI edits are validated before saving and restore the old binding on a
    /// Carbon registration failure. No global event tap or accessibility grant.
    public func updateRecordingShortcut(_ chord: EdgeCaptureShortcut?, preferences: EdgeDeckPreferences) -> String? {
        guard eventHandlerRef != nil else { return "快捷键服务尚未启动，请稍后重试。" }
        if let chord {
            guard chord.isValidRecordingShortcut else { return "请选择带 Control、Option 或组合修饰键的按键，避免占用系统快捷键。" }
            guard chord != EdgeCaptureShortcut(preset: preferences.drawerShortcut),
                  chord != EdgeCaptureShortcut(preset: preferences.searchShortcut) else { return "与现有甲板或搜索快捷键冲突。" }
            let system = UserDefaults(suiteName: "com.apple.symbolichotkeys")?.dictionary(forKey: "AppleSymbolicHotKeys")
            guard !EdgeNativeScreenshotShortcut.configuredCaptureShortcuts(in: system).contains(chord) else { return "与 macOS 截图快捷键冲突。" }
        }
        let wasEditing = isEditingRecordingShortcut
        endRecordingShortcutEdit(preferences: preferences)
        let oldPreset = preferences.recordShortcut
        let oldCustom = preferences.customRecordShortcut
        if chord == preferences.effectiveRecordShortcut && (chord == nil || status.recordRegistered) { return nil }
        // Register before writing preferences. The prior key is restored on failure.
        if let ref = recordHotKeyRef { UnregisterEventHotKey(ref); recordHotKeyRef = nil }
        if let chord, !register(chord: chord, id: Self.recordHotKeyID, targetRef: &recordHotKeyRef) {
            reregister(drawer: preferences.drawerShortcut, search: preferences.searchShortcut, record: oldPreset, customRecord: oldCustom)
            if wasEditing { beginRecordingShortcutEdit() }
            return "该快捷键可能已被系统或其他 App 占用，原快捷键已保留。"
        }
        if let chord {
            if let preset = EdgeHotkeyPreset.recordPresets.first(where: { EdgeCaptureShortcut(preset: $0) == chord }) {
                preferences.recordShortcut = preset
            } else {
                preferences.setCustomRecordShortcut(chord)
            }
        } else {
            preferences.recordShortcut = .disabled
        }
        // Covers changes that did not emit a new preset/override value.
        reregister(drawer: preferences.drawerShortcut, search: preferences.searchShortcut, record: preferences.recordShortcut, customRecord: preferences.customRecordShortcut)
        if chord != nil && !status.recordRegistered {
            preferences.recordShortcut = oldPreset
            preferences.setCustomRecordShortcut(oldCustom)
            reregister(drawer: preferences.drawerShortcut, search: preferences.searchShortcut, record: oldPreset, customRecord: oldCustom)
            if wasEditing { beginRecordingShortcutEdit() }
            return "快捷键注册失败，已恢复原设置。"
        }
        return nil
    }

    public func stop() {
        isEditingRecordingShortcut = false
        cancellables.removeAll()
        unregisterAllHotKeys()
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
        callbackBox = nil
        onToggleDrawer = nil
        onToggleSearch = nil
        onToggleRecord = nil
        status = RegistrationStatus(drawerRegistered: false, searchRegistered: false, recordRegistered: false)
    }

    private func installCarbonHandler() {
        let box = CallbackBox(manager: self)
        callbackBox = box

        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let callback: EventHandlerUPP = { _, eventRef, userData in
            guard let eventRef, let userData else {
                return OSStatus(eventNotHandledErr)
            }
            var hotKeyID = EventHotKeyID()
            let err = GetEventParameter(
                eventRef,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hotKeyID
            )
            guard err == noErr, hotKeyID.signature == EdgeGlobalHotkeyManager.hotKeySignature else {
                return OSStatus(eventNotHandledErr)
            }

            let box = Unmanaged<CallbackBox>.fromOpaque(userData).takeUnretainedValue()
            let firedID = hotKeyID.id
            Task { @MainActor in
                box.manager?.dispatchHotKey(id: firedID)
            }
            return noErr
        }

        var installedRef: EventHandlerRef?
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            callback,
            1,
            &eventType,
            Unmanaged.passUnretained(box).toOpaque(),
            &installedRef
        )
        if status == noErr {
            eventHandlerRef = installedRef
        }
    }

    private func register(
        preset: EdgeHotkeyPreset,
        id: UInt32,
        targetRef: inout EventHotKeyRef?
    ) -> Bool {
        guard let chord = EdgeCaptureShortcut(preset: preset) else { return false }
        return register(chord: chord, id: id, targetRef: &targetRef)
    }

    private func register(chord: EdgeCaptureShortcut, id: UInt32, targetRef: inout EventHotKeyRef?) -> Bool {
        let hotKeyID = EventHotKeyID(signature: Self.hotKeySignature, id: id)
        var ref: EventHotKeyRef?
        let result = RegisterEventHotKey(
            chord.keyCode,
            chord.modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        if result == noErr, let ref {
            targetRef = ref
            return true
        }
        return false
    }

    private func unregisterAllHotKeys() {
        if let ref = drawerHotKeyRef {
            UnregisterEventHotKey(ref)
            drawerHotKeyRef = nil
        }
        if let ref = searchHotKeyRef {
            UnregisterEventHotKey(ref)
            searchHotKeyRef = nil
        }
        if let ref = recordHotKeyRef {
            UnregisterEventHotKey(ref)
            recordHotKeyRef = nil
        }
    }

    private func dispatchHotKey(id: UInt32) {
        guard !isEditingRecordingShortcut else { return }
        switch id {
        case Self.drawerHotKeyID:
            onToggleDrawer?()
        case Self.searchHotKeyID:
            onToggleSearch?()
        case Self.recordHotKeyID:
            onToggleRecord?()
        default:
            break
        }
    }
}
