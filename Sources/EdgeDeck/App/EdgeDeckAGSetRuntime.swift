import Combine
import EdgeDeckCore
import Foundation
import os

/// Binds AG Set to the same preferences and controllers used by the settings UI.
@MainActor
final class EdgeDeckAGSetRuntime {
    let host: EdgeAGSetHost

    private var observations: Set<AnyCancellable> = []
    private static let logger = Logger(subsystem: "io.edgedeck.app", category: "AGSet")

    private struct Binding {
        let setting: EdgeAGSetSetting
        let changes: AnyPublisher<EdgeAGSetValue, Never>?

        init(_ setting: EdgeAGSetSetting, changes: AnyPublisher<EdgeAGSetValue, Never>? = nil) {
            self.setting = setting
            self.changes = changes
        }
    }

    init(
        storageURL: URL,
        preferences: EdgeDeckPreferences,
        skinStore: EdgeSkinStore,
        permissionManager: EdgePermissionManager? = nil,
        hotkeys: EdgeGlobalHotkeyManager? = nil,
        applyAppearance: @escaping @MainActor () -> Void = {}
    ) throws {
        let bindings = Self.bindings(
            preferences: preferences,
            skinStore: skinStore,
            permissionManager: permissionManager,
            hotkeys: hotkeys,
            applyAppearance: applyAppearance
        )
        let host = try EdgeAGSetHost(storageURL: storageURL, settings: bindings.map(\.setting))
        self.host = host

        for binding in bindings {
            let id = binding.setting.id
            binding.changes?
                .removeDuplicates()
                .dropFirst()
                .sink { [weak host] value in
                    do {
                        try host?.recordManualChange(settingID: id, value: value)
                    } catch {
                        Self.logger.error("Could not persist the AG Set revision for \(id, privacy: .public)")
                    }
                }
                .store(in: &observations)
        }
    }

    private static func bindings(
        preferences: EdgeDeckPreferences,
        skinStore: EdgeSkinStore,
        permissionManager: EdgePermissionManager?,
        hotkeys: EdgeGlobalHotkeyManager?,
        applyAppearance: @escaping @MainActor () -> Void
    ) -> [Binding] {
        var result = [
            theme(preferences, skinStore: skinStore, applyAppearance: applyAppearance),
            preferenceChoice("appearance.surface-style", "表面样式", preferences, \.surfaceStyleOverride, preferences.$surfaceStyleOverride),
            preferenceBool("appearance.venom-edge", "边缘动效", preferences, \.venomEdgeEnabled, preferences.$venomEdgeEnabled),
            preferenceBool("appearance.perimeter-venom", "面板三边外沿毒液动效", preferences, \.perimeterVenomEnabled, preferences.$perimeterVenomEnabled),
            preferenceChoice("appearance.perimeter-venom-preset", "外沿毒液手感预设档位", preferences, \.perimeterVenomPreset, preferences.$perimeterVenomPreset),
            integer(
                "appearance.perimeter-venom-protrusion-pt", "外沿毒液最大外凸幅度（pt）",
                range: 8...34,
                read: { Int(preferences.perimeterVenomMaxProtrusion.rounded()) },
                write: { preferences.perimeterVenomMaxProtrusion = Double($0) },
                changes: preferences.$perimeterVenomMaxProtrusion.map { Int($0.rounded()) }.eraseToAnyPublisher()
            ),
            integer(
                "appearance.perimeter-venom-damping-pct", "外沿毒液弹簧阻尼比（%）",
                range: 55...135,
                read: { Int((preferences.perimeterVenomDampingRatio * 100.0).rounded()) },
                write: { preferences.perimeterVenomDampingRatio = Double($0) / 100.0 },
                changes: preferences.$perimeterVenomDampingRatio.map { Int(($0 * 100.0).rounded()) }.eraseToAnyPublisher()
            ),
            integer(
                "appearance.perimeter-venom-glow-pct", "外沿毒液主题色高光强度（%）",
                range: 30...200,
                read: { Int((preferences.perimeterVenomGlowIntensity * 100.0).rounded()) },
                write: { preferences.perimeterVenomGlowIntensity = Double($0) / 100.0 },
                changes: preferences.$perimeterVenomGlowIntensity.map { Int(($0 * 100.0).rounded()) }.eraseToAnyPublisher()
            ),
            preferenceBool("appearance.edge-indicator", "边缘状态指示", preferences, \.ambientEdgeIndicator, preferences.$ambientEdgeIndicator),
            preferenceBool("island.enabled", "启用顶部扁平空投灵动岛", preferences, \.dynamicIslandEnabled, preferences.$dynamicIslandEnabled),
            preferenceBool("island.auto-hide-non-notch", "无刘海屏静默折叠顶部灵动岛", preferences, \.dynamicIslandAutoHideOnNonNotch, preferences.$dynamicIslandAutoHideOnNonNotch),
            preferenceChoice("deck.pin-behavior", "甲板固定方式", preferences, \.pinBehaviorMode, preferences.$pinBehaviorMode),
            integer(
                "deck.hover-delay-ms", "悬停触发延时（毫秒）",
                range: EdgeDeckPreferences.dwellRange,
                read: { preferences.edgeTriggerDwellMs }, write: { preferences.edgeTriggerDwellMs = $0 },
                changes: preferences.$edgeTriggerDwellMs.eraseToAnyPublisher()
            ),
            preferenceBool("workbench.open-web-externally", "使用外部浏览器打开网页", preferences, \.openWebInExternalBrowserByDefault, preferences.$openWebInExternalBrowserByDefault),
            preferenceBool("workbench.group-pinned", "固定项分组", preferences, \.pinnedGroupedView, preferences.$pinnedGroupedView),
            preferenceChoice("workbench.pinned-sort", "固定项排序", preferences, \.pinnedSortMode, preferences.$pinnedSortMode),
            preferenceChoice("workbench.pinned-layout", "固定项排版", preferences, \.pinnedLayoutMode, preferences.$pinnedLayoutMode),
            preferenceChoice("workbench.projects-layout", "项目排版", preferences, \.projectsLayoutMode, preferences.$projectsLayoutMode),
            preferenceChoice("media.screenshot-auto-copy", "截图自动复制", preferences, \.screenshotAutoCopyMode, preferences.$screenshotAutoCopyMode),
            preferenceChoice("media.import-auto-copy", "导入图片自动复制", preferences, \.importedImageAutoCopyMode, preferences.$importedImageAutoCopyMode),
            preferenceBool("media.reveal-new-screenshot", "新截图自动展示", preferences, \.autoRevealDrawerOnNewScreenshot, preferences.$autoRevealDrawerOnNewScreenshot),
            preferenceBool("updates.automatic-check", "自动检查 EdgeDeck 更新", preferences, \.autoCheckAppUpdates, preferences.$autoCheckAppUpdates),
            preferenceChoice(
                "shortcuts.drawer", "甲板快捷键", preferences, \.drawerShortcut, preferences.$drawerShortcut,
                options: EdgeHotkeyPreset.drawerPresets,
                activation: hotkeyActivation(preferences, \.drawerShortcut, hotkeys, \.drawerRegistered)
            ),
            preferenceChoice(
                "shortcuts.search", "全局搜索快捷键", preferences, \.searchShortcut, preferences.$searchShortcut,
                options: EdgeHotkeyPreset.searchPresets,
                activation: hotkeyActivation(preferences, \.searchShortcut, hotkeys, \.searchRegistered)
            ),
            preferenceChoice(
                "shortcuts.record", "录屏快捷键预设（设置后替换自定义按键）", preferences, \.recordShortcut, preferences.$recordShortcut,
                options: EdgeHotkeyPreset.recordPresets,
                activation: {
                    guard preferences.customRecordShortcut == nil else { return .unknown }
                    return hotkeyActivation(preferences, \.recordShortcut, hotkeys, \.recordRegistered)()
                }
            ),
            readOnly("shortcuts.record-effective", "当前录屏快捷键") { preferences.recordShortcutDisplayName },
        ]

        for side in EdgeDockSide.allCases {
            let prefix = "deck.\(side.rawValue)"
            let name = side.displayName
            result.append(contentsOf: [
                sideBool("\(prefix).enabled", "启用\(name)甲板", side, \.enabled, preferences),
                sideBool("\(prefix).hover-enabled", "\(name)悬停触发", side, \.edgeTriggerEnabled, preferences),
                sideBool("\(prefix).pinned", "固定\(name)甲板", side, \.pinned, preferences),
                choice(
                    "\(prefix).role", "\(name)甲板用途",
                    options: EdgeSideRole.allCases,
                    read: { preferences.config(for: side).role },
                    write: { preferences.setSideRole(side, role: $0) },
                    changes: sideChanges(side, \.role, preferences)
                ),
            ])
        }

        if let permissionManager {
            for kind in [EdgePermissionKind.accessibility, .screenRecording, .screenshotFolder] {
                let id: String
                let title: String
                switch kind {
                case .accessibility: (id, title) = ("accessibility", "辅助功能")
                case .screenRecording: (id, title) = ("screen-recording", "屏幕录制")
                case .screenshotFolder: (id, title) = ("screenshot-folder", "截图目录授权")
                case .zeroTCCCore: continue
                }
                result.append(readOnly("permissions.\(id)", title) {
                    permissionManager.refreshStatuses(preferences: preferences)
                    return permissionManager.status(for: kind).rawValue
                })
            }
            result.append(readOnly("permissions.launch-at-login", "开机启动状态") {
                permissionManager.refreshStatuses(preferences: preferences)
                return permissionManager.loginItemStatus.rawValue
            })
        }
        return result
    }

    private static func readOnly(_ id: String, _ title: String, read: @escaping () -> String) -> Binding {
        Binding(EdgeAGSetSetting(
            id: id, title: title, schema: { ["type": "string"] },
            accepts: { value in
                if case .string = value { return true }
                return false
            },
            read: { .string(read()) }
        ))
    }

    private static func theme(
        _ preferences: EdgeDeckPreferences,
        skinStore: EdgeSkinStore,
        applyAppearance: @escaping @MainActor () -> Void
    ) -> Binding {
        let read: @MainActor () -> EdgeAGSetValue = {
            .string(preferences.appearanceMode == .system ? "system" : skinStore.activeSkinID)
        }
        return Binding(
            EdgeAGSetSetting(
                id: "appearance.theme",
                title: "主题与皮肤",
                schema: { ["type": "string", "enum": ["system"] + skinStore.skins.map(\.id)] },
                accepts: { value in
                    guard case let .string(id) = value else { return false }
                    return id == "system" || skinStore.skin(for: id) != nil
                },
                read: read,
                project: { value in
                    guard case let .string(id) = value else { return .unknown }
                    if id == "system" {
                        preferences.appearanceMode = .system
                    } else {
                        guard skinStore.skin(for: id) != nil else { return .unknown }
                        if preferences.appearanceMode == .system {
                            preferences.appearanceMode = .obsidian
                        }
                        skinStore.selectSkin(id: id)
                    }
                    applyAppearance()
                    return read() == value ? .effective : .unknown
                }
            ),
            changes: preferences.$appearanceMode
                .combineLatest(skinStore.$activeSkinID)
                .map { mode, id in EdgeAGSetValue.string(mode == .system ? "system" : id) }
                .eraseToAnyPublisher()
        )
    }

    private static func sideChanges<Value>(
        _ side: EdgeDockSide,
        _ keyPath: KeyPath<EdgeSideConfig, Value>,
        _ preferences: EdgeDeckPreferences
    ) -> AnyPublisher<Value, Never> {
        preferences.$sideConfigs
            .map { ($0[side] ?? .defaultConfig(for: side))[keyPath: keyPath] }
            .eraseToAnyPublisher()
    }

    private static func sideBool(
        _ id: String,
        _ title: String,
        _ side: EdgeDockSide,
        _ keyPath: WritableKeyPath<EdgeSideConfig, Bool>,
        _ preferences: EdgeDeckPreferences
    ) -> Binding {
        bool(
            id, title,
            read: { preferences.config(for: side)[keyPath: keyPath] },
            write: { value in preferences.updateSideConfig(side) { $0[keyPath: keyPath] = value } },
            changes: sideChanges(side, keyPath, preferences)
        )
    }

    private static func preferenceBool(
        _ id: String,
        _ title: String,
        _ preferences: EdgeDeckPreferences,
        _ keyPath: ReferenceWritableKeyPath<EdgeDeckPreferences, Bool>,
        _ changes: Published<Bool>.Publisher
    ) -> Binding {
        bool(
            id, title, read: { preferences[keyPath: keyPath] },
            write: { preferences[keyPath: keyPath] = $0 }, changes: changes.eraseToAnyPublisher()
        )
    }

    private static func bool(
        _ id: String,
        _ title: String,
        read: @escaping () -> Bool,
        write: @escaping (Bool) -> Void,
        changes: AnyPublisher<Bool, Never>
    ) -> Binding {
        Binding(
            EdgeAGSetSetting(
                id: id, title: title, schema: { ["type": "boolean"] },
                accepts: { value in
                    if case .boolean = value { return true }
                    return false
                },
                read: { .boolean(read()) },
                project: { value in
                    guard case let .boolean(next) = value else { return .unknown }
                    write(next)
                    return read() == next ? .effective : .unknown
                }
            ),
            changes: changes.map(EdgeAGSetValue.boolean).eraseToAnyPublisher()
        )
    }

    private static func integer(
        _ id: String,
        _ title: String,
        range: ClosedRange<Int>,
        read: @escaping () -> Int,
        write: @escaping (Int) -> Void,
        changes: AnyPublisher<Int, Never>
    ) -> Binding {
        Binding(
            EdgeAGSetSetting(
                id: id, title: title,
                schema: { ["type": "integer", "minimum": range.lowerBound, "maximum": range.upperBound] },
                accepts: { value in
                    guard case let .integer(next) = value else { return false }
                    return range.contains(next)
                },
                read: { .integer(read()) },
                project: { value in
                    guard case let .integer(next) = value else { return .unknown }
                    write(next)
                    return read() == next ? .effective : .unknown
                }
            ),
            changes: changes.map(EdgeAGSetValue.integer).eraseToAnyPublisher()
        )
    }

    private static func preferenceChoice<Value: RawRepresentable & CaseIterable>(
        _ id: String,
        _ title: String,
        _ preferences: EdgeDeckPreferences,
        _ keyPath: ReferenceWritableKeyPath<EdgeDeckPreferences, Value>,
        _ changes: Published<Value>.Publisher,
        options: [Value] = Array(Value.allCases),
        activation: (@MainActor () -> EdgeAGSetActivation)? = nil
    ) -> Binding where Value.RawValue == String {
        choice(
            id, title, options: options,
            read: { preferences[keyPath: keyPath] }, write: { preferences[keyPath: keyPath] = $0 },
            changes: changes.eraseToAnyPublisher(), activation: activation
        )
    }

    private static func choice<Value: RawRepresentable>(
        _ id: String,
        _ title: String,
        options: [Value],
        read: @escaping () -> Value,
        write: @escaping (Value) -> Void,
        changes: AnyPublisher<Value, Never>,
        activation: (@MainActor () -> EdgeAGSetActivation)? = nil
    ) -> Binding where Value.RawValue == String {
        let values = options.map(\.rawValue)
        return Binding(
            EdgeAGSetSetting(
                id: id, title: title, schema: { ["type": "string", "enum": values] },
                accepts: { value in
                    guard case let .string(next) = value else { return false }
                    return values.contains(next)
                },
                read: { .string(read().rawValue) },
                project: { value in
                    guard case let .string(next) = value, let preset = Value(rawValue: next) else { return .unknown }
                    write(preset)
                    guard read().rawValue == next else { return .unknown }
                    return activation?() ?? .effective
                },
                activation: activation
            ),
            changes: changes.map { .string($0.rawValue) }.eraseToAnyPublisher()
        )
    }

    private static func hotkeyActivation(
        _ preferences: EdgeDeckPreferences,
        _ preference: KeyPath<EdgeDeckPreferences, EdgeHotkeyPreset>,
        _ manager: EdgeGlobalHotkeyManager?,
        _ status: KeyPath<EdgeGlobalHotkeyManager.RegistrationStatus, Bool>
    ) -> @MainActor () -> EdgeAGSetActivation {
        {
            guard let manager else { return .unknown }
            return preferences[keyPath: preference] == .disabled || manager.status[keyPath: status] ? .effective : .unknown
        }
    }
}
