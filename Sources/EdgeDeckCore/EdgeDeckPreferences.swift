import AppKit
import Combine
import Foundation

/// Built-in starter widgets included with universal EdgeDeck.
public enum EdgeStarterWidgetID: String, CaseIterable, Codable, Identifiable, Sendable {
    case systemPulse
    case quickCapture
    case extensions
    case starterGuide

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .systemPulse: return "系统状态环"
        case .quickCapture: return "随手记与暂存"
        case .extensions: return "扩展工作台"
        case .starterGuide: return "扩展引导"
        }
    }

    public var symbolName: String {
        switch self {
        case .systemPulse: return "gauge.with.dots.needle.67percent"
        case .quickCapture: return "tray.and.arrow.down"
        case .extensions: return "puzzlepiece.extension"
        case .starterGuide: return "sparkles"
        }
    }

    public static let defaultOrder: [EdgeStarterWidgetID] = [
        .systemPulse,
        .quickCapture,
        .extensions,
        .starterGuide,
    ]
}

/// Post-capture or post-import automatic clipboard behavior for screenshots & imported image stacks.
public enum EdgeMediaAutoCopyMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case none
    case image
    case filePath

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .none: return "不自动复制"
        case .image: return "复制图片"
        case .filePath: return "复制路径（分号隔开）"
        }
    }
}

/// Window behavior when an EdgeDeck drawer is pinned open on the left or right edge.
public enum EdgePinBehaviorMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case floatingOverlay
    case pushAside

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .floatingOverlay: return "普通固定置顶"
        case .pushAside: return "固定并排推开（共用一屏）"
        }
    }

    public var symbolName: String {
        switch self {
        case .floatingOverlay: return "rectangle.on.rectangle"
        case .pushAside: return "rectangle.split.2x1"
        }
    }
}

/// Safe macOS Carbon hotkey presets for Drawer and Quick Search (zero Accessibility/TCC required).
public enum EdgeHotkeyPreset: String, CaseIterable, Codable, Identifiable, Sendable {
    case controlOptionE
    case controlOptionD
    case controlOptionRightBracket
    case controlOptionSpace
    case optionShiftSpace
    case controlOptionK
    case controlOptionR
    case optionShiftR
    case disabled

    public var id: String { rawValue }

    public static let drawerPresets: [EdgeHotkeyPreset] = [
        .controlOptionE,
        .controlOptionD,
        .controlOptionRightBracket,
        .disabled,
    ]

    public static let searchPresets: [EdgeHotkeyPreset] = [
        .controlOptionSpace,
        .optionShiftSpace,
        .controlOptionK,
        .disabled,
    ]

    public static let recordPresets: [EdgeHotkeyPreset] = [
        .controlOptionR,
        .optionShiftR,
        .disabled,
    ]

    public var displayName: String {
        switch self {
        case .controlOptionE: return "⌃⌥E"
        case .controlOptionD: return "⌃⌥D"
        case .controlOptionRightBracket: return "⌃⌥]"
        case .controlOptionSpace: return "⌃⌥Space"
        case .optionShiftSpace: return "⌥⇧Space"
        case .controlOptionK: return "⌃⌥K"
        case .controlOptionR: return "⌃⌥R"
        case .optionShiftR: return "⌥⇧R"
        case .disabled: return "已关闭"
        }
    }

    public var keyComboBadge: String {
        switch self {
        case .disabled: return "未启用"
        default: return displayName
        }
    }

    /// Carbon virtual key code (`kVK_*`).
    public var carbonKeyCode: UInt32? {
        switch self {
        case .controlOptionE: return 14            // kVK_ANSI_E
        case .controlOptionD: return 2             // kVK_ANSI_D
        case .controlOptionRightBracket: return 30 // kVK_ANSI_RightBracket
        case .controlOptionSpace: return 49        // kVK_Space
        case .optionShiftSpace: return 49          // kVK_Space
        case .controlOptionK: return 40            // kVK_ANSI_K
        case .controlOptionR: return 15            // kVK_ANSI_R
        case .optionShiftR: return 15              // kVK_ANSI_R
        case .disabled: return nil
        }
    }

    /// Carbon modifier bitmask (`controlKey = 4096`, `optionKey = 2048`, `shiftKey = 512`).
    public var carbonModifiers: UInt32 {
        let controlMask: UInt32 = 4096
        let optionMask: UInt32 = 2048
        let shiftMask: UInt32 = 512

        switch self {
        case .controlOptionE, .controlOptionD, .controlOptionRightBracket, .controlOptionSpace, .controlOptionK, .controlOptionR:
            return controlMask | optionMask
        case .optionShiftSpace, .optionShiftR:
            return optionMask | shiftMask
        case .disabled:
            return 0
        }
    }
}

/// Preferred visual appearance / architectural skin for EdgeDeck surfaces.
/// Defaults to `.obsidian` so the curved obsidian wing blends seamlessly with the dark screen bezel.
public enum EdgeAppearanceMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case obsidian
    case midnight
    case graphite
    case emerald
    case amethyst
    case porcelain
    case system

    public var id: String { rawValue }

    public static let darkSkins: [EdgeAppearanceMode] = [
        .obsidian,
        .midnight,
        .graphite,
        .emerald,
        .amethyst,
    ]

    public static let orderedForPicker: [EdgeAppearanceMode] = [
        .obsidian,
        .midnight,
        .graphite,
        .emerald,
        .amethyst,
        .porcelain,
        .system,
    ]

    public var displayName: String {
        switch self {
        case .obsidian: return "曜石纯黑"
        case .midnight: return "午夜深蓝"
        case .graphite: return "钛金石墨"
        case .emerald: return "幽谷墨绿"
        case .amethyst: return "暮夜紫晶"
        case .porcelain: return "素瓷浅色"
        case .system: return "跟随系统"
        }
    }

    public var subtitle: String {
        switch self {
        case .obsidian: return "零缝隙黑边融合"
        case .midnight: return "深邃午夜铝感"
        case .graphite: return "温润钛黑琥珀"
        case .emerald: return "护眼松石深绿"
        case .amethyst: return "极光暗紫质感"
        case .porcelain: return "通透磨砂瓷白"
        case .system: return "自动匹配外观"
        }
    }

    public var isDarkSkin: Bool {
        switch self {
        case .obsidian, .midnight, .graphite, .emerald, .amethyst:
            return true
        case .porcelain, .system:
            return false
        }
    }

    public var swatchSurfaceHex: UInt32 {
        switch self {
        case .obsidian: return 0x06060A
        case .midnight: return 0x081020
        case .graphite: return 0x15171C
        case .emerald: return 0x071512
        case .amethyst: return 0x120B20
        case .porcelain: return 0xF5F6FA
        case .system: return 0x7A7A88
        }
    }

    public var swatchAccentHex: UInt32 {
        switch self {
        case .obsidian: return 0x6E9BFF
        case .midnight: return 0x5EA8FF
        case .graphite: return 0xE5A95C
        case .emerald: return 0x34D399
        case .amethyst: return 0xB27CFF
        case .porcelain: return 0x3B5BFF
        case .system: return 0x5B8CFF
        }
    }

    public var symbolName: String {
        switch self {
        case .obsidian: return "moon.fill"
        case .midnight: return "moon.stars.fill"
        case .graphite: return "circle.hexagongrid.fill"
        case .emerald: return "leaf.fill"
        case .amethyst: return "sparkles"
        case .porcelain: return "sun.max.fill"
        case .system: return "circle.lefthalf.filled"
        }
    }

    public var nsAppearanceName: NSAppearance.Name? {
        switch self {
        case .obsidian, .midnight, .graphite, .emerald, .amethyst:
            return .darkAqua
        case .porcelain:
            return .aqua
        case .system:
            return nil
        }
    }
}

/// Persistent user preferences for EdgeDeck with injectable `UserDefaults` for deterministic testing.
@MainActor
public final class EdgeDeckPreferences: ObservableObject {
    public static let shared = EdgeDeckPreferences()

    nonisolated public static let dwellRange: ClosedRange<Int> = 80...800
    nonisolated public static let tendederoBundleIdentifier = "app.tendedero.Tendedero"
    nonisolated public static let defaultAssistantName = "EdgeDeck"
    nonisolated public static let maxPersonaNameLength = 40

    private enum Keys {
        static let dockSide = "EdgeDeck.dockSide"
        static let edgeTriggerEnabled = "EdgeDeck.edgeTriggerEnabled"
        static let edgeTriggerDwellMs = "EdgeDeck.edgeTriggerDwellMs"
        static let pinned = "EdgeDeck.pinned"
        static let pinBehaviorMode = "EdgeDeck.pinBehaviorMode"
        static let ambientEdgeIndicator = "EdgeDeck.ambientEdgeIndicator"
        static let drawerShortcut = "EdgeDeck.drawerShortcut"
        static let searchShortcut = "EdgeDeck.searchShortcut"
        static let recordShortcut = "EdgeDeck.recordShortcut"
        static let recordingMaxDurationSeconds = "EdgeDeck.recordingMaxDurationSeconds"
        static let recordingCaptureSystemAudio = "EdgeDeck.recordingCaptureSystemAudio"
        static let recordingCaptureMicrophone = "EdgeDeck.recordingCaptureMicrophone"
        static let recordingAutoExportGIF = "EdgeDeck.recordingAutoExportGIF"
        static let recordingAutoCopyPath = "EdgeDeck.recordingAutoCopyPath"
        static let recordingOutputFolderPath = "EdgeDeck.recordingOutputFolderPath"
        static let widgetOrder = "EdgeDeck.widgetOrder"
        static let hiddenWidgetIDs = "EdgeDeck.hiddenWidgetIDs"
        static let assistantName = "EdgeDeck.assistantName"
        static let userNickname = "EdgeDeck.userNickname"
        static let sideConfigs = "EdgeDeck.sideConfigs"
        static let appearanceMode = "EdgeDeck.appearanceMode"
        static let activeSkinID = "EdgeDeck.activeSkinID"
        static let surfaceStyleOverride = "EdgeDeck.surfaceStyleOverride"
        static let widgetFocusPreferences = "EdgeDeck.widgetFocusPreferences"
        static let venomEdgeEnabled = "EdgeDeck.venomEdgeEnabled"
        static let perimeterVenomEnabled = "EdgeDeck.perimeterVenomEnabled"
        static let perimeterVenomPreset = "EdgeDeck.perimeterVenomPreset"
        static let perimeterVenomMaxProtrusion = "EdgeDeck.perimeterVenomMaxProtrusion"
        static let perimeterVenomDampingRatio = "EdgeDeck.perimeterVenomDampingRatio"
        static let perimeterVenomGlowIntensity = "EdgeDeck.perimeterVenomGlowIntensity"
        static let dynamicIslandEnabled = "EdgeDeck.dynamicIslandEnabled"
        static let dynamicIslandAutoHideOnNonNotch = "EdgeDeck.dynamicIslandAutoHideOnNonNotch"
        static let screenshotAuthorizedFolderPath = "EdgeDeck.screenshotAuthorizedFolderPath"
        static let screenshotAuthorizedFolderBookmark = "EdgeDeck.screenshotAuthorizedFolderBookmark"
        static let customImportedImagesFolderPath = "edgedeck.importedImages.folderPath"
        static let customImportedImagesFolderBookmark = "edgedeck.importedImages.folderBookmark"
        static let marketplaceFeedURLs = "EdgeDeck.marketplaceFeedURLs"
        static let hasDismissedStarterBundlePrompt = "EdgeDeck.hasDismissedStarterBundlePrompt"
        static let openWebInExternalBrowserByDefault = "EdgeDeck.openWebInExternalBrowserByDefault"
        static let pinnedSortMode = "EdgeDeck.pinnedSortMode"
        static let pinnedGroupedView = "EdgeDeck.pinnedGroupedView"
        static let pinnedLayoutMode = "EdgeDeck.pinnedLayoutMode"
        static let autoCopyNewScreenshotToClipboard = "edgedeck.screenshots.autoCopyClipboard"
        static let autoRevealDrawerOnNewScreenshot = "edgedeck.screenshots.autoRevealDrawer"
        static let screenshotAutoCopyMode = "edgedeck.screenshots.autoCopyMode"
        static let importedImageAutoCopyMode = "edgedeck.importedImages.autoCopyMode"
        static let workbenchKeywords = "EdgeDeck.workbenchKeywords"
        static let workbenchScanDirectories = "EdgeDeck.workbenchScanDirectories"
        static let aiQuotaDisplayRemaining = "EdgeDeck.aiQuotaDisplayRemaining"
        static let hasCompletedPermissionOnboarding = "EdgeDeck.hasCompletedPermissionOnboarding"
        static let autoCheckAppUpdates = "EdgeDeck.autoCheckAppUpdates"
        static let officialMarketplaceFeedEnabled = EdgeMarketplaceUpdatePersistenceKeys.officialMarketplaceFeedEnabled
        static let marketplaceIndexETag = EdgeMarketplaceUpdatePersistenceKeys.marketplaceIndexETag
        static let lastMarketplaceUpdateCheckAt = EdgeMarketplaceUpdatePersistenceKeys.lastMarketplaceUpdateCheckAt
        static let projectsLayoutMode = "EdgeDeck.projectsLayoutMode"
        static let multiHomeAgentDiscoveryEnabled = "EdgeDeck.multiHomeAgentDiscoveryEnabled"
        static let multiHomeExtraDirectories = "EdgeDeck.multiHomeExtraDirectories"
    }

    public let defaults: UserDefaults
    private var isRestoring = false
    private var isSyncingLegacySideProperties = false
    private var isSyncingSkinProperties = false
    private var isSyncingAutoCopyMode = false
    private var isSyncingPerimeterVenomTuning = false

    @Published public var assistantName: String {
        didSet {
            guard !isRestoring else { return }
            guard let sanitized = Self.sanitizeAssistantName(assistantName) else {
                let fallback = Self.sanitizeAssistantName(oldValue) ?? Self.defaultAssistantName
                if assistantName != fallback {
                    assistantName = fallback
                }
                return
            }
            if sanitized != assistantName {
                assistantName = sanitized
                return
            }
            defaults.set(sanitized, forKey: Keys.assistantName)
        }
    }

    @Published public var userNickname: String {
        didSet {
            guard !isRestoring else { return }
            guard let sanitized = Self.sanitizeUserNickname(userNickname) else {
                let fallback = Self.sanitizeUserNickname(oldValue) ?? ""
                if userNickname != fallback {
                    userNickname = fallback
                }
                return
            }
            if sanitized != userNickname {
                userNickname = sanitized
                return
            }
            defaults.set(sanitized, forKey: Keys.userNickname)
        }
    }

    @Published public private(set) var sideConfigs: [EdgeDockSide: EdgeSideConfig]

    @Published public var dockSide: EdgeDockSide {
        didSet {
            persistIfReady {
                defaults.set(dockSide.rawValue, forKey: Keys.dockSide)
                guard !isSyncingLegacySideProperties else { return }
                isSyncingLegacySideProperties = true
                var updated = sideConfigs
                var cfg = updated[dockSide] ?? EdgeSideConfig.defaultConfig(for: dockSide)
                cfg.enabled = true
                cfg.pinned = pinned
                cfg.edgeTriggerEnabled = edgeTriggerEnabled
                updated[dockSide] = cfg.clamped(for: dockSide)
                sideConfigs = updated
                persistSideConfigs()
                isSyncingLegacySideProperties = false
            }
        }
    }

    @Published public var edgeTriggerEnabled: Bool {
        didSet {
            persistIfReady {
                defaults.set(edgeTriggerEnabled, forKey: Keys.edgeTriggerEnabled)
                guard !isSyncingLegacySideProperties else { return }
                isSyncingLegacySideProperties = true
                var updated = sideConfigs
                var cfg = updated[dockSide] ?? EdgeSideConfig.defaultConfig(for: dockSide)
                cfg.edgeTriggerEnabled = edgeTriggerEnabled
                updated[dockSide] = cfg.clamped(for: dockSide)
                sideConfigs = updated
                persistSideConfigs()
                isSyncingLegacySideProperties = false
            }
        }
    }

    @Published public var edgeTriggerDwellMs: Int {
        didSet {
            let clamped = Self.clampDwell(edgeTriggerDwellMs)
            if clamped != edgeTriggerDwellMs {
                edgeTriggerDwellMs = clamped
                return
            }
            persistIfReady { defaults.set(clamped, forKey: Keys.edgeTriggerDwellMs) }
        }
    }

    @Published public var pinned: Bool {
        didSet {
            persistIfReady {
                defaults.set(pinned, forKey: Keys.pinned)
                guard !isSyncingLegacySideProperties else { return }
                isSyncingLegacySideProperties = true
                var updated = sideConfigs
                var cfg = updated[dockSide] ?? EdgeSideConfig.defaultConfig(for: dockSide)
                cfg.pinned = pinned
                updated[dockSide] = cfg.clamped(for: dockSide)
                sideConfigs = updated
                persistSideConfigs()
                isSyncingLegacySideProperties = false
            }
        }
    }

    @Published public var pinBehaviorMode: EdgePinBehaviorMode {
        didSet {
            persistIfReady {
                defaults.set(pinBehaviorMode.rawValue, forKey: Keys.pinBehaviorMode)
            }
        }
    }

    @Published public var appearanceMode: EdgeAppearanceMode {
        didSet {
            persistIfReady {
                defaults.set(appearanceMode.rawValue, forKey: Keys.appearanceMode)
                guard !isSyncingSkinProperties else { return }
                isSyncingSkinProperties = true
                if appearanceMode != .system {
                    let mappedID = EdgeSkinPresets.preset(forLegacyAppearance: appearanceMode).id
                    if activeSkinID != mappedID {
                        activeSkinID = mappedID
                    }
                    defaults.set(mappedID, forKey: Keys.activeSkinID)
                }
                isSyncingSkinProperties = false
            }
        }
    }

    @Published public var activeSkinID: String {
        didSet {
            let trimmed = activeSkinID.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolved = EdgeExtensionManifest.isSafeIdentifier(trimmed)
                ? trimmed
                : EdgeSkinPresets.obsidian.id
            if resolved != activeSkinID {
                activeSkinID = resolved
                return
            }
            persistIfReady {
                defaults.set(resolved, forKey: Keys.activeSkinID)
                guard !isSyncingSkinProperties else { return }
                isSyncingSkinProperties = true
                if let legacy = EdgeSkinPresets.legacyAppearance(forSkinID: resolved) {
                    if appearanceMode != legacy {
                        appearanceMode = legacy
                    }
                    defaults.set(legacy.rawValue, forKey: Keys.appearanceMode)
                } else if let preset = EdgeSkinPresets.preset(id: resolved) {
                    let fallbackMode: EdgeAppearanceMode = preset.isDark ? .obsidian : .porcelain
                    if appearanceMode != fallbackMode {
                        appearanceMode = fallbackMode
                    }
                    defaults.set(fallbackMode.rawValue, forKey: Keys.appearanceMode)
                }
                isSyncingSkinProperties = false
            }
        }
    }

    @Published public var surfaceStyleOverride: EdgeSurfaceStyleOverride {
        didSet {
            persistIfReady {
                defaults.set(surfaceStyleOverride.rawValue, forKey: Keys.surfaceStyleOverride)
            }
        }
    }

    @Published public var widgetFocusPreferences: [String: EdgeWidgetFocusItemPreference] {
        didSet {
            persistIfReady {
                persistWidgetFocusPreferences()
            }
        }
    }

    @Published public var venomEdgeEnabled: Bool {
        didSet { persistIfReady { defaults.set(venomEdgeEnabled, forKey: Keys.venomEdgeEnabled) } }
    }

    @Published public var perimeterVenomEnabled: Bool {
        didSet { persistIfReady { defaults.set(perimeterVenomEnabled, forKey: Keys.perimeterVenomEnabled) } }
    }

    @Published public var perimeterVenomPreset: EdgePerimeterVenomPreset {
        didSet {
            persistIfReady {
                defaults.set(perimeterVenomPreset.rawValue, forKey: Keys.perimeterVenomPreset)
                guard !isSyncingPerimeterVenomTuning, perimeterVenomPreset != .custom else { return }
                isSyncingPerimeterVenomTuning = true
                let presetTuning = perimeterVenomPreset.defaultTuning
                perimeterVenomMaxProtrusion = presetTuning.maxProtrusionPt
                perimeterVenomDampingRatio = presetTuning.dampingRatio
                perimeterVenomGlowIntensity = presetTuning.glowIntensity
                isSyncingPerimeterVenomTuning = false
            }
        }
    }

    @Published public var perimeterVenomMaxProtrusion: Double {
        didSet {
            let clamped = min(max(perimeterVenomMaxProtrusion.isFinite ? perimeterVenomMaxProtrusion : 21.0, EdgePerimeterVenomTuning.protrusionRange.lowerBound), EdgePerimeterVenomTuning.protrusionRange.upperBound)
            if abs(clamped - perimeterVenomMaxProtrusion) > 1e-6 {
                perimeterVenomMaxProtrusion = clamped
                return
            }
            persistIfReady {
                defaults.set(clamped, forKey: Keys.perimeterVenomMaxProtrusion)
                syncPerimeterPresetFromSliders()
            }
        }
    }

    @Published public var perimeterVenomDampingRatio: Double {
        didSet {
            let clamped = min(max(perimeterVenomDampingRatio.isFinite ? perimeterVenomDampingRatio : 1.0, EdgePerimeterVenomTuning.dampingRange.lowerBound), EdgePerimeterVenomTuning.dampingRange.upperBound)
            if abs(clamped - perimeterVenomDampingRatio) > 1e-6 {
                perimeterVenomDampingRatio = clamped
                return
            }
            persistIfReady {
                defaults.set(clamped, forKey: Keys.perimeterVenomDampingRatio)
                syncPerimeterPresetFromSliders()
            }
        }
    }

    @Published public var perimeterVenomGlowIntensity: Double {
        didSet {
            let clamped = min(max(perimeterVenomGlowIntensity.isFinite ? perimeterVenomGlowIntensity : 1.0, EdgePerimeterVenomTuning.glowRange.lowerBound), EdgePerimeterVenomTuning.glowRange.upperBound)
            if abs(clamped - perimeterVenomGlowIntensity) > 1e-6 {
                perimeterVenomGlowIntensity = clamped
                return
            }
            persistIfReady {
                defaults.set(clamped, forKey: Keys.perimeterVenomGlowIntensity)
                syncPerimeterPresetFromSliders()
            }
        }
    }

    public var perimeterVenomTuning: EdgePerimeterVenomTuning {
        EdgePerimeterVenomTuning(
            maxProtrusionPt: perimeterVenomMaxProtrusion,
            dampingRatio: perimeterVenomDampingRatio,
            glowIntensity: perimeterVenomGlowIntensity
        )
    }

    public func applyPerimeterVenomPreset(_ preset: EdgePerimeterVenomPreset) {
        guard preset != .custom else { return }
        isSyncingPerimeterVenomTuning = true
        let target = preset.defaultTuning
        perimeterVenomPreset = preset
        perimeterVenomMaxProtrusion = target.maxProtrusionPt
        perimeterVenomDampingRatio = target.dampingRatio
        perimeterVenomGlowIntensity = target.glowIntensity
        defaults.set(preset.rawValue, forKey: Keys.perimeterVenomPreset)
        defaults.set(target.maxProtrusionPt, forKey: Keys.perimeterVenomMaxProtrusion)
        defaults.set(target.dampingRatio, forKey: Keys.perimeterVenomDampingRatio)
        defaults.set(target.glowIntensity, forKey: Keys.perimeterVenomGlowIntensity)
        isSyncingPerimeterVenomTuning = false
    }

    private func syncPerimeterPresetFromSliders() {
        guard !isSyncingPerimeterVenomTuning else { return }
        isSyncingPerimeterVenomTuning = true
        let matched = perimeterVenomTuning.matchedPreset
        if perimeterVenomPreset != matched {
            perimeterVenomPreset = matched
            defaults.set(matched.rawValue, forKey: Keys.perimeterVenomPreset)
        }
        isSyncingPerimeterVenomTuning = false
    }

    @Published public var dynamicIslandEnabled: Bool {
        didSet { persistIfReady { defaults.set(dynamicIslandEnabled, forKey: Keys.dynamicIslandEnabled) } }
    }

    @Published public var dynamicIslandAutoHideOnNonNotch: Bool {
        didSet { persistIfReady { defaults.set(dynamicIslandAutoHideOnNonNotch, forKey: Keys.dynamicIslandAutoHideOnNonNotch) } }
    }

    @Published public var screenshotAuthorizedFolderPath: String? {
        didSet {
            persistIfReady {
                if let path = screenshotAuthorizedFolderPath, !path.isEmpty {
                    defaults.set(path, forKey: Keys.screenshotAuthorizedFolderPath)
                } else {
                    defaults.removeObject(forKey: Keys.screenshotAuthorizedFolderPath)
                }
            }
        }
    }

    @Published public var screenshotAuthorizedFolderBookmark: Data? {
        didSet {
            persistIfReady {
                if let bookmark = screenshotAuthorizedFolderBookmark, !bookmark.isEmpty {
                    defaults.set(bookmark, forKey: Keys.screenshotAuthorizedFolderBookmark)
                } else {
                    defaults.removeObject(forKey: Keys.screenshotAuthorizedFolderBookmark)
                }
            }
        }
    }

    @Published public var customImportedImagesFolderPath: String? {
        didSet {
            persistIfReady {
                if let path = customImportedImagesFolderPath, !path.isEmpty {
                    defaults.set(path, forKey: Keys.customImportedImagesFolderPath)
                } else {
                    defaults.removeObject(forKey: Keys.customImportedImagesFolderPath)
                }
            }
        }
    }

    @Published public var customImportedImagesFolderBookmark: Data? {
        didSet {
            persistIfReady {
                if let bookmark = customImportedImagesFolderBookmark, !bookmark.isEmpty {
                    defaults.set(bookmark, forKey: Keys.customImportedImagesFolderBookmark)
                } else {
                    defaults.removeObject(forKey: Keys.customImportedImagesFolderBookmark)
                }
            }
        }
    }

    @Published public var workbenchKeywords: [String] {
        didSet {
            let normalized = Self.normalizeWorkbenchKeywords(workbenchKeywords)
            if normalized != workbenchKeywords {
                workbenchKeywords = normalized
                return
            }
            persistIfReady {
                defaults.set(normalized, forKey: Keys.workbenchKeywords)
            }
        }
    }

    @Published public var workbenchScanDirectories: [String] {
        didSet {
            let normalized = Self.normalizeWorkbenchScanDirectories(workbenchScanDirectories)
            if normalized != workbenchScanDirectories {
                workbenchScanDirectories = normalized
                return
            }
            persistIfReady {
                defaults.set(normalized, forKey: Keys.workbenchScanDirectories)
            }
        }
    }

    @Published public var marketplaceFeedURLs: [String] {
        didSet {
            let normalized = Self.normalizeMarketplaceFeedURLs(marketplaceFeedURLs)
            if normalized != marketplaceFeedURLs {
                marketplaceFeedURLs = normalized
                return
            }
            persistIfReady {
                defaults.set(normalized, forKey: Keys.marketplaceFeedURLs)
            }
        }
    }

    @Published public var hasDismissedStarterBundlePrompt: Bool {
        didSet {
            persistIfReady {
                defaults.set(hasDismissedStarterBundlePrompt, forKey: Keys.hasDismissedStarterBundlePrompt)
            }
        }
    }

    @Published public var openWebInExternalBrowserByDefault: Bool {
        didSet {
            persistIfReady {
                defaults.set(openWebInExternalBrowserByDefault, forKey: Keys.openWebInExternalBrowserByDefault)
            }
        }
    }

    @Published public var pinnedSortMode: EdgePinnedSortMode {
        didSet {
            persistIfReady {
                defaults.set(pinnedSortMode.rawValue, forKey: Keys.pinnedSortMode)
            }
        }
    }

    @Published public var pinnedGroupedView: Bool {
        didSet {
            persistIfReady {
                defaults.set(pinnedGroupedView, forKey: Keys.pinnedGroupedView)
            }
        }
    }

    @Published public var pinnedLayoutMode: EdgePinnedLayoutMode {
        didSet {
            persistIfReady {
                defaults.set(pinnedLayoutMode.rawValue, forKey: Keys.pinnedLayoutMode)
            }
        }
    }

    @Published public var projectsLayoutMode: EdgePinnedLayoutMode {
        didSet {
            persistIfReady {
                defaults.set(projectsLayoutMode.rawValue, forKey: Keys.projectsLayoutMode)
            }
        }
    }

    @Published public var aiQuotaDisplayRemaining: Bool {
        didSet {
            persistIfReady {
                defaults.set(aiQuotaDisplayRemaining, forKey: Keys.aiQuotaDisplayRemaining)
            }
        }
    }

    @Published public var hasCompletedPermissionOnboarding: Bool {
        didSet {
            persistIfReady {
                defaults.set(hasCompletedPermissionOnboarding, forKey: Keys.hasCompletedPermissionOnboarding)
            }
        }
    }

    @Published public var autoCheckAppUpdates: Bool {
        didSet {
            persistIfReady {
                defaults.set(autoCheckAppUpdates, forKey: Keys.autoCheckAppUpdates)
            }
        }
    }

    @Published public var officialMarketplaceFeedEnabled: Bool {
        didSet {
            persistIfReady {
                defaults.set(officialMarketplaceFeedEnabled, forKey: Keys.officialMarketplaceFeedEnabled)
            }
        }
    }

    @Published public var marketplaceIndexETag: String? {
        didSet {
            persistIfReady {
                if let etag = marketplaceIndexETag, !etag.isEmpty {
                    defaults.set(etag, forKey: Keys.marketplaceIndexETag)
                } else {
                    defaults.removeObject(forKey: Keys.marketplaceIndexETag)
                }
            }
        }
    }

    @Published public var lastMarketplaceUpdateCheckAt: Date? {
        didSet {
            persistIfReady {
                if let date = lastMarketplaceUpdateCheckAt {
                    defaults.set(date, forKey: Keys.lastMarketplaceUpdateCheckAt)
                } else {
                    defaults.removeObject(forKey: Keys.lastMarketplaceUpdateCheckAt)
                }
            }
        }
    }

    @Published public var multiHomeAgentDiscoveryEnabled: Bool {
        didSet {
            persistIfReady {
                defaults.set(multiHomeAgentDiscoveryEnabled, forKey: Keys.multiHomeAgentDiscoveryEnabled)
            }
        }
    }

    @Published public var multiHomeExtraDirectories: String {
        didSet {
            persistIfReady {
                defaults.set(multiHomeExtraDirectories, forKey: Keys.multiHomeExtraDirectories)
            }
        }
    }

    @Published public var autoCopyNewScreenshotToClipboard: Bool {
        didSet {
            persistIfReady {
                defaults.set(autoCopyNewScreenshotToClipboard, forKey: Keys.autoCopyNewScreenshotToClipboard)
                if !isSyncingAutoCopyMode {
                    isSyncingAutoCopyMode = true
                    if autoCopyNewScreenshotToClipboard && screenshotAutoCopyMode == .none {
                        screenshotAutoCopyMode = .image
                    } else if !autoCopyNewScreenshotToClipboard && screenshotAutoCopyMode != .none {
                        screenshotAutoCopyMode = .none
                    }
                    isSyncingAutoCopyMode = false
                }
            }
        }
    }

    @Published public var screenshotAutoCopyMode: EdgeMediaAutoCopyMode {
        didSet {
            persistIfReady {
                defaults.set(screenshotAutoCopyMode.rawValue, forKey: Keys.screenshotAutoCopyMode)
                if !isSyncingAutoCopyMode {
                    isSyncingAutoCopyMode = true
                    let expectedBool = (screenshotAutoCopyMode != .none)
                    if autoCopyNewScreenshotToClipboard != expectedBool {
                        autoCopyNewScreenshotToClipboard = expectedBool
                    }
                    isSyncingAutoCopyMode = false
                }
            }
        }
    }

    @Published public var importedImageAutoCopyMode: EdgeMediaAutoCopyMode {
        didSet {
            persistIfReady {
                defaults.set(importedImageAutoCopyMode.rawValue, forKey: Keys.importedImageAutoCopyMode)
            }
        }
    }

    @Published public var autoRevealDrawerOnNewScreenshot: Bool {
        didSet {
            persistIfReady {
                defaults.set(autoRevealDrawerOnNewScreenshot, forKey: Keys.autoRevealDrawerOnNewScreenshot)
            }
        }
    }

    @Published public var ambientEdgeIndicator: Bool {
        didSet { persistIfReady { defaults.set(ambientEdgeIndicator, forKey: Keys.ambientEdgeIndicator) } }
    }

    @Published public var drawerShortcut: EdgeHotkeyPreset {
        didSet { persistIfReady { defaults.set(drawerShortcut.rawValue, forKey: Keys.drawerShortcut) } }
    }

    @Published public var searchShortcut: EdgeHotkeyPreset {
        didSet { persistIfReady { defaults.set(searchShortcut.rawValue, forKey: Keys.searchShortcut) } }
    }

    @Published public var recordShortcut: EdgeHotkeyPreset {
        didSet { persistIfReady { defaults.set(recordShortcut.rawValue, forKey: Keys.recordShortcut) } }
    }

    @Published public var recordingMaxDurationSeconds: Int {
        didSet {
            let clamped = min(max(recordingMaxDurationSeconds, 0), 3600)
            if clamped != recordingMaxDurationSeconds {
                recordingMaxDurationSeconds = clamped
                return
            }
            persistIfReady { defaults.set(clamped, forKey: Keys.recordingMaxDurationSeconds) }
        }
    }

    @Published public var recordingCaptureSystemAudio: Bool {
        didSet { persistIfReady { defaults.set(recordingCaptureSystemAudio, forKey: Keys.recordingCaptureSystemAudio) } }
    }

    @Published public var recordingCaptureMicrophone: Bool {
        didSet { persistIfReady { defaults.set(recordingCaptureMicrophone, forKey: Keys.recordingCaptureMicrophone) } }
    }

    @Published public var recordingAutoExportGIF: Bool {
        didSet { persistIfReady { defaults.set(recordingAutoExportGIF, forKey: Keys.recordingAutoExportGIF) } }
    }

    @Published public var recordingAutoCopyPath: Bool {
        didSet { persistIfReady { defaults.set(recordingAutoCopyPath, forKey: Keys.recordingAutoCopyPath) } }
    }

    @Published public var recordingOutputFolderPath: String? {
        didSet {
            persistIfReady {
                if let path = recordingOutputFolderPath, !path.isEmpty {
                    defaults.set(path, forKey: Keys.recordingOutputFolderPath)
                } else {
                    defaults.removeObject(forKey: Keys.recordingOutputFolderPath)
                }
            }
        }
    }

    @Published public var widgetOrder: [EdgeStarterWidgetID] {
        didSet {
            let normalized = Self.normalizeOrder(widgetOrder)
            if normalized != widgetOrder {
                widgetOrder = normalized
                return
            }
            persistIfReady {
                defaults.set(normalized.map(\.rawValue), forKey: Keys.widgetOrder)
            }
        }
    }

    @Published public var hiddenWidgetIDs: Set<EdgeStarterWidgetID> {
        didSet {
            persistIfReady {
                defaults.set(hiddenWidgetIDs.map(\.rawValue).sorted(), forKey: Keys.hiddenWidgetIDs)
            }
        }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.isRestoring = true

        let storedSideRaw = defaults.string(forKey: Keys.dockSide)
        let storedSide = storedSideRaw.flatMap(EdgeDockSide.init(rawValue:)) ?? .right
        let storedTriggerObj = defaults.object(forKey: Keys.edgeTriggerEnabled) as? Bool
        let storedDwell = defaults.object(forKey: Keys.edgeTriggerDwellMs) as? Int ?? 180
        let storedPinnedObj = defaults.object(forKey: Keys.pinned) as? Bool
        let storedPinBehaviorMode = defaults.string(forKey: Keys.pinBehaviorMode)
            .flatMap(EdgePinBehaviorMode.init(rawValue:)) ?? .floatingOverlay
        let storedAmbient = defaults.object(forKey: Keys.ambientEdgeIndicator) as? Bool ?? true
        let storedDrawerKey = defaults.string(forKey: Keys.drawerShortcut)
            .flatMap(EdgeHotkeyPreset.init(rawValue:)) ?? .controlOptionE
        let storedSearchKey = defaults.string(forKey: Keys.searchShortcut)
            .flatMap(EdgeHotkeyPreset.init(rawValue:)) ?? .controlOptionSpace
        let storedRecordKey = defaults.string(forKey: Keys.recordShortcut)
            .flatMap(EdgeHotkeyPreset.init(rawValue:)) ?? .controlOptionR
        let storedRecMaxDuration = min(max(defaults.object(forKey: Keys.recordingMaxDurationSeconds) as? Int ?? 0, 0), 3600)
        let storedRecSystemAudio = defaults.object(forKey: Keys.recordingCaptureSystemAudio) as? Bool ?? true
        let storedRecMicrophone = defaults.object(forKey: Keys.recordingCaptureMicrophone) as? Bool ?? false
        let storedRecAutoGIF = defaults.object(forKey: Keys.recordingAutoExportGIF) as? Bool ?? false
        let storedRecAutoCopy = defaults.object(forKey: Keys.recordingAutoCopyPath) as? Bool ?? true
        let storedRecOutputPath = defaults.string(forKey: Keys.recordingOutputFolderPath)
        let rawOrder = (defaults.stringArray(forKey: Keys.widgetOrder) ?? [])
            .compactMap(EdgeStarterWidgetID.init(rawValue:))
        let rawHidden = (defaults.stringArray(forKey: Keys.hiddenWidgetIDs) ?? [])
            .compactMap(EdgeStarterWidgetID.init(rawValue:))
        let storedAssistantName = defaults.string(forKey: Keys.assistantName)
            .flatMap(Self.sanitizeAssistantName) ?? Self.defaultAssistantName
        let storedUserNickname = defaults.string(forKey: Keys.userNickname)
            .flatMap(Self.sanitizeUserNickname) ?? ""
        let storedAppearanceMode = defaults.string(forKey: Keys.appearanceMode)
            .flatMap(EdgeAppearanceMode.init(rawValue:)) ?? .obsidian
        let storedActiveSkinID: String = {
            if let raw = defaults.string(forKey: Keys.activeSkinID)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
               EdgeExtensionManifest.isSafeIdentifier(raw) {
                return raw
            }
            return EdgeSkinPresets.preset(forLegacyAppearance: storedAppearanceMode).id
        }()
        let storedSurfaceStyleOverride = defaults.string(forKey: Keys.surfaceStyleOverride)
            .flatMap(EdgeSurfaceStyleOverride.init(rawValue:)) ?? .followSkin
        let storedWidgetFocusPreferences: [String: EdgeWidgetFocusItemPreference] = {
            if let data = defaults.data(forKey: Keys.widgetFocusPreferences),
               let decoded = try? JSONDecoder().decode([String: EdgeWidgetFocusItemPreference].self, from: data) {
                return decoded
            }
            return Self.defaultWidgetFocusPreferences()
        }()
        let storedVenomEdgeEnabled = defaults.object(forKey: Keys.venomEdgeEnabled) as? Bool ?? true
        let storedPerimeterVenomEnabled = defaults.object(forKey: Keys.perimeterVenomEnabled) as? Bool ?? true
        let storedPerimeterPreset = defaults.string(forKey: Keys.perimeterVenomPreset)
            .flatMap(EdgePerimeterVenomPreset.init(rawValue:))
        let fallbackPerimeterTuning = (storedPerimeterPreset ?? .balanced).defaultTuning
        let storedPerimeterMaxProtrusion = (defaults.object(forKey: Keys.perimeterVenomMaxProtrusion) as? Double)
            ?? fallbackPerimeterTuning.maxProtrusionPt
        let storedPerimeterDamping = (defaults.object(forKey: Keys.perimeterVenomDampingRatio) as? Double)
            ?? fallbackPerimeterTuning.dampingRatio
        let storedPerimeterGlow = (defaults.object(forKey: Keys.perimeterVenomGlowIntensity) as? Double)
            ?? fallbackPerimeterTuning.glowIntensity
        let initialPerimeterTuning = EdgePerimeterVenomTuning(
            maxProtrusionPt: storedPerimeterMaxProtrusion,
            dampingRatio: storedPerimeterDamping,
            glowIntensity: storedPerimeterGlow
        )
        let resolvedPerimeterPreset = storedPerimeterPreset ?? initialPerimeterTuning.matchedPreset
        let storedDynamicIslandEnabled = defaults.object(forKey: Keys.dynamicIslandEnabled) as? Bool ?? true
        let storedDynamicIslandAutoHide = defaults.object(forKey: Keys.dynamicIslandAutoHideOnNonNotch) as? Bool ?? false
        let storedScreenshotFolderPath = defaults.string(forKey: Keys.screenshotAuthorizedFolderPath)
        let storedScreenshotFolderBookmark = defaults.data(forKey: Keys.screenshotAuthorizedFolderBookmark)
        let storedImportedFolderPath = defaults.string(forKey: Keys.customImportedImagesFolderPath)
        let storedImportedFolderBookmark = defaults.data(forKey: Keys.customImportedImagesFolderBookmark)
        let storedWorkbenchKeywords = Self.normalizeWorkbenchKeywords(
            defaults.stringArray(forKey: Keys.workbenchKeywords) ?? Self.defaultWorkbenchKeywords
        )
        let storedWorkbenchScanDirs = Self.normalizeWorkbenchScanDirectories(
            defaults.stringArray(forKey: Keys.workbenchScanDirectories) ?? []
        )
        let storedFeedURLs = Self.normalizeMarketplaceFeedURLs(
            defaults.stringArray(forKey: Keys.marketplaceFeedURLs) ?? []
        )
        let storedDismissedStarterPrompt = defaults.object(forKey: Keys.hasDismissedStarterBundlePrompt) as? Bool ?? false
        let storedOpenWebExternal = defaults.object(forKey: Keys.openWebInExternalBrowserByDefault) as? Bool ?? true
        let storedPinnedSortMode = defaults.string(forKey: Keys.pinnedSortMode)
            .flatMap(EdgePinnedSortMode.init(rawValue:)) ?? .frequency
        let storedPinnedGroupedView = defaults.object(forKey: Keys.pinnedGroupedView) as? Bool ?? true
        let storedPinnedLayoutMode = defaults.string(forKey: Keys.pinnedLayoutMode)
            .flatMap(EdgePinnedLayoutMode.init(rawValue:)) ?? .list
        let storedProjectsLayoutMode = defaults.string(forKey: Keys.projectsLayoutMode)
            .flatMap(EdgePinnedLayoutMode.init(rawValue:)) ?? .list
        let storedAIQuotaDisplayRemaining = defaults.object(forKey: Keys.aiQuotaDisplayRemaining) as? Bool ?? false
        let storedCompletedPermissionOnboarding = defaults.object(forKey: Keys.hasCompletedPermissionOnboarding) as? Bool ?? false
        let storedAutoCheckAppUpdates = defaults.object(forKey: Keys.autoCheckAppUpdates) as? Bool ?? true
        let storedOfficialMarketplaceFeedEnabled = defaults.object(forKey: Keys.officialMarketplaceFeedEnabled) as? Bool ?? true
        let storedMarketplaceIndexETag = defaults.string(forKey: Keys.marketplaceIndexETag)
        let storedLastMarketplaceUpdateCheckAt = defaults.object(forKey: Keys.lastMarketplaceUpdateCheckAt) as? Date
        let storedMultiHomeDiscoveryEnabled = defaults.object(forKey: Keys.multiHomeAgentDiscoveryEnabled) as? Bool ?? true
        let storedMultiHomeExtraDirs = defaults.string(forKey: Keys.multiHomeExtraDirectories) ?? ""
        let storedAutoCopyMode = defaults.string(forKey: Keys.screenshotAutoCopyMode)
            .flatMap(EdgeMediaAutoCopyMode.init(rawValue:))
        let storedAutoCopyNewScreenshot = defaults.object(forKey: Keys.autoCopyNewScreenshotToClipboard) as? Bool
        let resolvedAutoCopyMode = storedAutoCopyMode ?? ((storedAutoCopyNewScreenshot ?? true) ? .image : .none)
        let resolvedAutoCopyBool = storedAutoCopyMode.map { $0 != .none } ?? (storedAutoCopyNewScreenshot ?? true)
        let storedImportedAutoCopyMode = defaults.string(forKey: Keys.importedImageAutoCopyMode)
            .flatMap(EdgeMediaAutoCopyMode.init(rawValue:)) ?? .none
        let storedAutoRevealDrawer = defaults.object(forKey: Keys.autoRevealDrawerOnNewScreenshot) as? Bool ?? true

        var resolvedConfigs = Self.defaultSideConfigs()
        if let data = defaults.data(forKey: Keys.sideConfigs),
           let decoded = try? JSONDecoder().decode([String: EdgeSideConfig].self, from: data) {
            for (rawKey, cfg) in decoded {
                if let side = EdgeDockSide(rawValue: rawKey) {
                    resolvedConfigs[side] = cfg.clamped(for: side)
                }
            }
        } else if storedSideRaw != nil || storedPinnedObj != nil || storedTriggerObj != nil {
            var legacySideCfg = resolvedConfigs[storedSide] ?? EdgeSideConfig.defaultConfig(for: storedSide)
            if storedSideRaw != nil {
                legacySideCfg.enabled = true
            }
            if let storedPinnedObj {
                legacySideCfg.pinned = storedPinnedObj
            }
            if let storedTriggerObj {
                legacySideCfg.edgeTriggerEnabled = storedTriggerObj
            }
            resolvedConfigs[storedSide] = legacySideCfg.clamped(for: storedSide)
        }

        let primarySideCfg = resolvedConfigs[storedSide] ?? EdgeSideConfig.defaultConfig(for: storedSide)

        self.assistantName = storedAssistantName
        self.userNickname = storedUserNickname
        self.sideConfigs = resolvedConfigs
        self.dockSide = storedSide
        self.edgeTriggerEnabled = primarySideCfg.edgeTriggerEnabled
        self.edgeTriggerDwellMs = Self.clampDwell(storedDwell)
        self.pinned = primarySideCfg.pinned
        self.pinBehaviorMode = storedPinBehaviorMode
        self.appearanceMode = storedAppearanceMode
        self.activeSkinID = storedActiveSkinID
        self.surfaceStyleOverride = storedSurfaceStyleOverride
        self.widgetFocusPreferences = storedWidgetFocusPreferences
        self.venomEdgeEnabled = storedVenomEdgeEnabled
        self.perimeterVenomEnabled = storedPerimeterVenomEnabled
        self.perimeterVenomPreset = resolvedPerimeterPreset
        self.perimeterVenomMaxProtrusion = initialPerimeterTuning.maxProtrusionPt
        self.perimeterVenomDampingRatio = initialPerimeterTuning.dampingRatio
        self.perimeterVenomGlowIntensity = initialPerimeterTuning.glowIntensity
        self.dynamicIslandEnabled = storedDynamicIslandEnabled
        self.dynamicIslandAutoHideOnNonNotch = storedDynamicIslandAutoHide
        self.screenshotAuthorizedFolderPath = storedScreenshotFolderPath
        self.screenshotAuthorizedFolderBookmark = storedScreenshotFolderBookmark
        self.customImportedImagesFolderPath = storedImportedFolderPath
        self.customImportedImagesFolderBookmark = storedImportedFolderBookmark
        self.workbenchKeywords = storedWorkbenchKeywords
        self.workbenchScanDirectories = storedWorkbenchScanDirs
        self.marketplaceFeedURLs = storedFeedURLs
        self.hasDismissedStarterBundlePrompt = storedDismissedStarterPrompt
        self.openWebInExternalBrowserByDefault = storedOpenWebExternal
        self.pinnedSortMode = storedPinnedSortMode
        self.pinnedGroupedView = storedPinnedGroupedView
        self.pinnedLayoutMode = storedPinnedLayoutMode
        self.projectsLayoutMode = storedProjectsLayoutMode
        self.aiQuotaDisplayRemaining = storedAIQuotaDisplayRemaining
        self.hasCompletedPermissionOnboarding = storedCompletedPermissionOnboarding
        self.autoCheckAppUpdates = storedAutoCheckAppUpdates
        self.officialMarketplaceFeedEnabled = storedOfficialMarketplaceFeedEnabled
        self.marketplaceIndexETag = storedMarketplaceIndexETag
        self.lastMarketplaceUpdateCheckAt = storedLastMarketplaceUpdateCheckAt
        self.multiHomeAgentDiscoveryEnabled = storedMultiHomeDiscoveryEnabled
        self.multiHomeExtraDirectories = storedMultiHomeExtraDirs
        self.autoCopyNewScreenshotToClipboard = resolvedAutoCopyBool
        self.screenshotAutoCopyMode = resolvedAutoCopyMode
        self.importedImageAutoCopyMode = storedImportedAutoCopyMode
        self.autoRevealDrawerOnNewScreenshot = storedAutoRevealDrawer
        self.ambientEdgeIndicator = storedAmbient
        self.drawerShortcut = storedDrawerKey
        self.searchShortcut = storedSearchKey
        self.recordShortcut = storedRecordKey
        self.recordingMaxDurationSeconds = storedRecMaxDuration
        self.recordingCaptureSystemAudio = storedRecSystemAudio
        self.recordingCaptureMicrophone = storedRecMicrophone
        self.recordingAutoExportGIF = storedRecAutoGIF
        self.recordingAutoCopyPath = storedRecAutoCopy
        self.recordingOutputFolderPath = storedRecOutputPath
        self.widgetOrder = Self.normalizeOrder(rawOrder)
        self.hiddenWidgetIDs = Set(rawHidden)

        self.isRestoring = false
    }

    // MARK: - Bidirectional Persona Naming

    @discardableResult
    public func setAssistantName(_ raw: String) -> Bool {
        guard let sanitized = Self.sanitizeAssistantName(raw) else {
            return false
        }
        assistantName = sanitized
        return true
    }

    @discardableResult
    public func setUserNickname(_ raw: String) -> Bool {
        guard let sanitized = Self.sanitizeUserNickname(raw) else {
            return false
        }
        userNickname = sanitized
        return true
    }

    public func resetPersonaNames() {
        assistantName = Self.defaultAssistantName
        userNickname = ""
    }

    public func greetingText(for date: Date = Date(), calendar: Calendar = .current) -> String? {
        guard !userNickname.isEmpty else { return nil }
        let hour = calendar.component(.hour, from: date)
        let prefix: String
        switch hour {
        case 5..<11:
            prefix = "早上好"
        case 11..<14:
            prefix = "中午好"
        case 14..<18:
            prefix = "下午好"
        case 18..<23:
            prefix = "晚上好"
        default:
            prefix = "夜深了"
        }
        return "\(prefix)，\(userNickname)"
    }

    // MARK: - Independent Multi-Side Configuration

    public var enabledSides: [EdgeDockSide] {
        EdgeDockSide.allCases.filter { config(for: $0).enabled }
    }

    public func config(for side: EdgeDockSide) -> EdgeSideConfig {
        (sideConfigs[side] ?? EdgeSideConfig.defaultConfig(for: side)).clamped(for: side)
    }

    public func updateSideConfig(_ side: EdgeDockSide, _ mutate: (inout EdgeSideConfig) -> Void) {
        var updated = sideConfigs
        var cfg = (updated[side] ?? EdgeSideConfig.defaultConfig(for: side)).clamped(for: side)
        mutate(&cfg)
        let clamped = cfg.clamped(for: side)
        updated[side] = clamped
        sideConfigs = updated
        persistIfReady {
            persistSideConfigs()
            if side == dockSide && !isSyncingLegacySideProperties {
                isSyncingLegacySideProperties = true
                if pinned != clamped.pinned {
                    pinned = clamped.pinned
                    defaults.set(clamped.pinned, forKey: Keys.pinned)
                }
                if edgeTriggerEnabled != clamped.edgeTriggerEnabled {
                    edgeTriggerEnabled = clamped.edgeTriggerEnabled
                    defaults.set(clamped.edgeTriggerEnabled, forKey: Keys.edgeTriggerEnabled)
                }
                isSyncingLegacySideProperties = false
            }
        }
    }

    public func setSideEnabled(_ side: EdgeDockSide, enabled: Bool) {
        updateSideConfig(side) { $0.enabled = enabled }
    }

    public func setSidePinned(_ side: EdgeDockSide, pinned: Bool) {
        updateSideConfig(side) { $0.pinned = pinned }
    }

    public func setSideExpandedWidth(_ side: EdgeDockSide, width: CGFloat) {
        updateSideConfig(side) { $0.expandedWidth = width }
    }

    public func setSideRailWidth(_ side: EdgeDockSide, width: CGFloat) {
        updateSideConfig(side) { $0.railWidth = width }
    }

    public func setSideEdgeTriggerEnabled(_ side: EdgeDockSide, enabled: Bool) {
        updateSideConfig(side) { $0.edgeTriggerEnabled = enabled }
    }

    public func setSideRole(_ side: EdgeDockSide, role: EdgeSideRole) {
        updateSideConfig(side) { $0.role = role }
    }

    public var visibleWidgetOrder: [EdgeStarterWidgetID] {
        widgetOrder.filter { !hiddenWidgetIDs.contains($0) }
    }

    public func isWidgetVisible(_ id: EdgeStarterWidgetID) -> Bool {
        !hiddenWidgetIDs.contains(id)
    }

    public func setWidgetVisible(_ id: EdgeStarterWidgetID, visible: Bool) {
        if visible {
            hiddenWidgetIDs.remove(id)
        } else {
            hiddenWidgetIDs.insert(id)
        }
    }

    public func canMoveWidget(_ id: EdgeStarterWidgetID, direction: Int) -> Bool {
        guard direction != 0, let index = widgetOrder.firstIndex(of: id) else { return false }
        let target = index + (direction < 0 ? -1 : 1)
        return widgetOrder.indices.contains(target)
    }

    public func moveWidget(_ id: EdgeStarterWidgetID, direction: Int) {
        guard direction != 0, let index = widgetOrder.firstIndex(of: id) else { return }
        let target = index + (direction < 0 ? -1 : 1)
        guard widgetOrder.indices.contains(target) else { return }
        var updated = widgetOrder
        updated.swapAt(index, target)
        widgetOrder = updated
    }

    public func setAuthorizedScreenshotFolder(url: URL, bookmark: Data? = nil) {
        screenshotAuthorizedFolderPath = url.standardizedFileURL.path
        screenshotAuthorizedFolderBookmark = bookmark
    }

    public func clearAuthorizedScreenshotFolder() {
        screenshotAuthorizedFolderPath = nil
        screenshotAuthorizedFolderBookmark = nil
    }

    public func setCustomImportedImagesFolder(url: URL, bookmark: Data? = nil) {
        customImportedImagesFolderPath = url.standardizedFileURL.path
        customImportedImagesFolderBookmark = bookmark
    }

    public func clearCustomImportedImagesFolder() {
        customImportedImagesFolderPath = nil
        customImportedImagesFolderBookmark = nil
    }

    public func resetWidgets() {
        widgetOrder = EdgeStarterWidgetID.defaultOrder
        hiddenWidgetIDs = []
        widgetFocusPreferences = Self.defaultWidgetFocusPreferences()
    }

    // MARK: - Focus-Mode Widget Preferences

    public func widgetFocusPreference(for id: String) -> EdgeWidgetFocusItemPreference {
        if let stored = widgetFocusPreferences[id] {
            return stored
        }
        if let starterDefault = Self.defaultWidgetFocusPreferences()[id] {
            return starterDefault
        }
        let nextOrder = widgetFocusPreferences.values
            .filter { !$0.isPinned }
            .map(\.sortOrder)
            .max()
            .map { $0 + 1 } ?? 0
        return EdgeWidgetFocusItemPreference(
            id: id,
            isPinned: false,
            expandPolicy: .hover,
            sortOrder: nextOrder
        )
    }

    public func setWidgetPinned(_ id: String, isPinned: Bool, allIDs: [String] = []) {
        let scope = allIDs.isEmpty
            ? Array(Set(widgetFocusPreferences.keys).union([id])).sorted()
            : allIDs
        widgetFocusPreferences = EdgeWidgetOrdering.setPinned(
            id: id,
            isPinned: isPinned,
            allIDs: scope,
            preferences: widgetFocusPreferences,
            defaultOrder: scope
        )
    }

    public func setWidgetExpandPolicy(_ id: String, policy: EdgeWidgetExpandPolicy) {
        widgetFocusPreferences = EdgeWidgetOrdering.setExpandPolicy(
            id: id,
            policy: policy,
            preferences: widgetFocusPreferences
        )
    }

    public func moveWidget(_ id: String, delta: Int, allIDs: [String]) {
        widgetFocusPreferences = EdgeWidgetOrdering.move(
            id: id,
            direction: delta,
            allIDs: allIDs,
            preferences: widgetFocusPreferences,
            defaultOrder: allIDs
        )
    }

    public func canMoveWidget(_ id: String, delta: Int, allIDs: [String]) -> Bool {
        EdgeWidgetOrdering.canMove(
            id: id,
            direction: delta,
            allIDs: allIDs,
            preferences: widgetFocusPreferences,
            defaultOrder: allIDs
        )
    }

    public func orderedWidgetIDs(from allIDs: [String], defaultOrder: [String] = []) -> [String] {
        EdgeWidgetOrdering.orderedIDs(
            allIDs: allIDs,
            preferences: widgetFocusPreferences,
            defaultOrder: defaultOrder.isEmpty ? allIDs : defaultOrder
        )
    }

    public func reorderWidget(
        draggedID: String,
        beforeTargetID: String?,
        allIDs: [String],
        allowCrossPartition: Bool = true
    ) {
        let scope = allIDs.isEmpty
            ? Array(Set(widgetFocusPreferences.keys).union([draggedID])).sorted()
            : allIDs
        widgetFocusPreferences = EdgeWidgetOrdering.reorder(
            draggedID: draggedID,
            beforeTargetID: beforeTargetID,
            allIDs: scope,
            preferences: widgetFocusPreferences,
            defaultOrder: scope,
            allowCrossPartition: allowCrossPartition
        )
    }

    public func collapseAllWidgets(allIDs: [String], keepPinnedOpen: Bool = false) {
        let scope = allIDs.isEmpty
            ? Array(widgetFocusPreferences.keys).sorted()
            : allIDs
        widgetFocusPreferences = EdgeWidgetOrdering.collapseAll(
            allIDs: scope,
            preferences: widgetFocusPreferences,
            keepPinnedOpen: keepPinnedOpen
        )
    }

    /// Detects whether Tendedero is currently running so top-edge docking can surface a polite coexistence notice.
    public static func detectTendederoRunning() -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: tendederoBundleIdentifier).isEmpty
    }

    public func detectTendederoRunning() -> Bool {
        Self.detectTendederoRunning()
    }

    private func persistIfReady(_ block: () -> Void) {
        guard !isRestoring else { return }
        block()
    }

    private func persistSideConfigs() {
        var encodedMap: [String: EdgeSideConfig] = [:]
        for side in EdgeDockSide.allCases {
            encodedMap[side.rawValue] = config(for: side)
        }
        if let data = try? JSONEncoder().encode(encodedMap) {
            defaults.set(data, forKey: Keys.sideConfigs)
        }
    }

    private func persistWidgetFocusPreferences() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        if let data = try? encoder.encode(widgetFocusPreferences) {
            defaults.set(data, forKey: Keys.widgetFocusPreferences)
        }
    }

    nonisolated public static func defaultWidgetFocusPreferences() -> [String: EdgeWidgetFocusItemPreference] {
        [
            EdgeStarterWidgetID.systemPulse.rawValue: EdgeWidgetFocusItemPreference(
                id: EdgeStarterWidgetID.systemPulse.rawValue,
                isPinned: true,
                expandPolicy: .pinnedOpen,
                sortOrder: 0
            ),
            EdgeStarterWidgetID.quickCapture.rawValue: EdgeWidgetFocusItemPreference(
                id: EdgeStarterWidgetID.quickCapture.rawValue,
                isPinned: false,
                expandPolicy: .hover,
                sortOrder: 0
            ),
            EdgeStarterWidgetID.extensions.rawValue: EdgeWidgetFocusItemPreference(
                id: EdgeStarterWidgetID.extensions.rawValue,
                isPinned: false,
                expandPolicy: .hover,
                sortOrder: 1
            ),
            EdgeStarterWidgetID.starterGuide.rawValue: EdgeWidgetFocusItemPreference(
                id: EdgeStarterWidgetID.starterGuide.rawValue,
                isPinned: false,
                expandPolicy: .hover,
                sortOrder: 2
            ),
        ]
    }

    nonisolated public static func defaultSideConfigs() -> [EdgeDockSide: EdgeSideConfig] {
        var map: [EdgeDockSide: EdgeSideConfig] = [:]
        for side in EdgeDockSide.allCases {
            map[side] = EdgeSideConfig.defaultConfig(for: side)
        }
        return map
    }

    nonisolated public static func sanitizeAssistantName(_ raw: String) -> String? {
        guard !raw.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(maxPersonaNameLength))
    }

    nonisolated public static func sanitizeUserNickname(_ raw: String) -> String? {
        guard !raw.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        return String(trimmed.prefix(maxPersonaNameLength))
    }

    private static func clampDwell(_ value: Int) -> Int {
        min(max(value, dwellRange.lowerBound), dwellRange.upperBound)
    }

    private static func normalizeOrder(_ input: [EdgeStarterWidgetID]) -> [EdgeStarterWidgetID] {
        var seen: Set<EdgeStarterWidgetID> = []
        var result: [EdgeStarterWidgetID] = []
        for item in input where seen.insert(item).inserted {
            result.append(item)
        }
        for item in EdgeStarterWidgetID.defaultOrder where seen.insert(item).inserted {
            result.append(item)
        }
        return result
    }

    nonisolated public static let defaultWorkbenchKeywords: [String] = [
        "html", "index", "idx", "工作台", "workbench", "dashboard", "素材",
    ]

    nonisolated public static func normalizeWorkbenchKeywords(_ input: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for raw in input {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
                continue
            }
            let key = trimmed.lowercased()
            if seen.insert(key).inserted {
                result.append(trimmed)
            }
        }
        return result
    }

    nonisolated public static func normalizeWorkbenchScanDirectories(_ input: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for raw in input {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let expanded = (trimmed as NSString).expandingTildeInPath
            let standardized = URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL.path
            if seen.insert(standardized.lowercased()).inserted {
                result.append(standardized)
            }
        }
        return result
    }

    nonisolated public static func normalizeMarketplaceFeedURLs(_ input: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for raw in input {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  let url = URL(string: trimmed),
                  url.scheme?.lowercased() == "https",
                  let host = url.host,
                  !host.isEmpty else {
                continue
            }
            if seen.insert(trimmed).inserted {
                result.append(trimmed)
            }
        }
        return result
    }
}
