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
            record: preferences.recordShortcut
        )

        preferences.$drawerShortcut
            .combineLatest(preferences.$searchShortcut, preferences.$recordShortcut)
            .dropFirst()
            .sink { [weak self] drawerPreset, searchPreset, recordPreset in
                self?.reregister(drawer: drawerPreset, search: searchPreset, record: recordPreset)
            }
            .store(in: &cancellables)
    }

    public func reregister(
        drawer: EdgeHotkeyPreset,
        search: EdgeHotkeyPreset,
        record: EdgeHotkeyPreset = .disabled
    ) {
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

        let recordCollidesWithDrawer = record != .disabled
            && drawer != .disabled
            && record.carbonKeyCode == drawer.carbonKeyCode
            && record.carbonModifiers == drawer.carbonModifiers
        let recordCollidesWithSearch = record != .disabled
            && search != .disabled
            && record.carbonKeyCode == search.carbonKeyCode
            && record.carbonModifiers == search.carbonModifiers
        let recordOK: Bool
        if record == .disabled || recordCollidesWithDrawer || recordCollidesWithSearch {
            recordOK = false
        } else {
            recordOK = register(preset: record, id: Self.recordHotKeyID, targetRef: &recordHotKeyRef)
        }

        status = RegistrationStatus(drawerRegistered: drawerOK, searchRegistered: searchOK, recordRegistered: recordOK)
    }

    public func stop() {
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
        guard let keyCode = preset.carbonKeyCode else { return false }
        let hotKeyID = EventHotKeyID(signature: Self.hotKeySignature, id: id)
        var ref: EventHotKeyRef?
        let result = RegisterEventHotKey(
            keyCode,
            preset.carbonModifiers,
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
