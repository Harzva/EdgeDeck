import Carbon
import Combine
import Foundation

/// Zero-TCC global hotkey manager using Carbon `RegisterEventHotKey` with Combine live re-registration.
@MainActor
public final class EdgeGlobalHotkeyManager {
    public struct RegistrationStatus: Equatable, Sendable {
        public let drawerRegistered: Bool
        public let searchRegistered: Bool

        public init(drawerRegistered: Bool, searchRegistered: Bool) {
            self.drawerRegistered = drawerRegistered
            self.searchRegistered = searchRegistered
        }
    }

    private static let hotKeySignature: OSType = 0x4544_434B // "EDCK"
    private static let drawerHotKeyID: UInt32 = 1
    private static let searchHotKeyID: UInt32 = 2

    private final class CallbackBox: @unchecked Sendable {
        weak var manager: EdgeGlobalHotkeyManager?
        init(manager: EdgeGlobalHotkeyManager) {
            self.manager = manager
        }
    }

    public private(set) var status = RegistrationStatus(drawerRegistered: false, searchRegistered: false)

    private var eventHandlerRef: EventHandlerRef?
    private var drawerHotKeyRef: EventHotKeyRef?
    private var searchHotKeyRef: EventHotKeyRef?
    private var callbackBox: CallbackBox?
    private var onToggleDrawer: (@MainActor () -> Void)?
    private var onToggleSearch: (@MainActor () -> Void)?
    private var cancellables: Set<AnyCancellable> = []

    public init() {}

    deinit {
        // Explicit cleanup should happen via `stop()` on the main actor.
    }

    public func start(
        preferences: EdgeDeckPreferences,
        onToggleDrawer: @escaping @MainActor () -> Void,
        onToggleSearch: @escaping @MainActor () -> Void
    ) {
        stop()
        self.onToggleDrawer = onToggleDrawer
        self.onToggleSearch = onToggleSearch

        installCarbonHandler()
        reregister(drawer: preferences.drawerShortcut, search: preferences.searchShortcut)

        preferences.$drawerShortcut
            .combineLatest(preferences.$searchShortcut)
            .dropFirst()
            .sink { [weak self] drawerPreset, searchPreset in
                self?.reregister(drawer: drawerPreset, search: searchPreset)
            }
            .store(in: &cancellables)
    }

    public func reregister(drawer: EdgeHotkeyPreset, search: EdgeHotkeyPreset) {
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

        status = RegistrationStatus(drawerRegistered: drawerOK, searchRegistered: searchOK)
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
        status = RegistrationStatus(drawerRegistered: false, searchRegistered: false)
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
    }

    private func dispatchHotKey(id: UInt32) {
        switch id {
        case Self.drawerHotKeyID:
            onToggleDrawer?()
        case Self.searchHotKeyID:
            onToggleSearch?()
        default:
            break
        }
    }
}
