import AppKit
import Foundation

public enum EdgeAgentTaskMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case createExtension
    case tweakExtension
    case createSkin

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .createExtension: return "新建插件小组件"
        case .tweakExtension: return "改造已有扩展"
        case .createSkin: return "定制主题皮肤"
        }
    }
}

public struct EdgeDetectedCLIAgent: Equatable, Identifiable, Sendable {
    public let id: String
    public let displayName: String
    public let executableURL: URL

    public init(id: String, displayName: String, executableURL: URL) {
        self.id = id
        self.displayName = displayName
        self.executableURL = executableURL.standardizedFileURL
    }

    /// Returns direct argv arguments for spawning this CLI without any shell interpolation.
    public func launchArguments(prompt: String) -> [String] {
        switch id {
        case "agy":
            return ["-p", prompt]
        case "codex":
            return ["exec", prompt]
        case "claude":
            return ["-p", prompt]
        case "kimi":
            return ["--print", "-p", prompt]
        default:
            return [prompt]
        }
    }
}

public struct EdgeValidationReport: Codable, Equatable, Sendable {
    public let targetKind: String
    public let targetPath: String
    public let isValid: Bool
    public let errors: [String]
    public let warnings: [String]
    public let sha256: String?

    public init(
        targetKind: String,
        targetPath: String,
        isValid: Bool,
        errors: [String] = [],
        warnings: [String] = [],
        sha256: String? = nil
    ) {
        self.targetKind = targetKind
        self.targetPath = targetPath
        self.isValid = isValid
        self.errors = errors
        self.warnings = warnings
        self.sha256 = sha256
    }
}

public struct EdgeCLIResult: Equatable, Sendable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String

    public init(exitCode: Int32, stdout: String = "", stderr: String = "") {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }
}

/// Canonical schema & guide synchronization for local Agent discovery (`Schemas/`).
public enum EdgeAgentBridge {
    public static let extensionSchemaFilename = "extension-manifest.v2.schema.json"
    public static let skinSchemaFilename = "skin.v1.schema.json"
    public static let iconPackSchemaFilename = "icon-pack.v1.schema.json"
    public static let registrySchemaFilename = "edgedeck-registry.v1.schema.json"
    public static let agentGuideFilename = "AGENT-GUIDE.md"

    @discardableResult
    public static func syncSchemas(
        to schemasDirectory: URL = EdgeAppPaths.shared.schemasDirectory
    ) throws -> [URL] {
        let dir = schemasDirectory.standardizedFileURL
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let files: [(String, String)] = [
            (extensionSchemaFilename, extensionManifestV2SchemaJSON),
            (skinSchemaFilename, skinV1SchemaJSON),
            (registrySchemaFilename, registryV1SchemaJSON),
            (agentGuideFilename, agentGuideMarkdown),
        ]
        var written: [URL] = []
        for (name, content) in files {
            let destination = dir.appendingPathComponent(name, isDirectory: false)
            try Data(content.utf8).write(to: destination, options: .atomic)
            written.append(destination)
        }
        // Also keep the declarative icon-pack schema synchronized on disk without changing
        // the legacy 4-item return contract asserted by v3 schema tests.
        _ = try syncIconPackSchema(to: dir)
        return written
    }

    @discardableResult
    public static func syncIconPackSchema(
        to schemasDirectory: URL = EdgeAppPaths.shared.schemasDirectory
    ) throws -> URL {
        let dir = schemasDirectory.standardizedFileURL
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let destination = dir.appendingPathComponent(iconPackSchemaFilename, isDirectory: false)
        try Data(iconPackV1SchemaJSON.utf8).write(to: destination, options: .atomic)
        return destination
    }

    public static let extensionManifestV2SchemaJSON: String = """
    {
      "$schema": "https://json-schema.org/draft/2020-12/schema",
      "$id": "https://edgedeck.local/schemas/extension-manifest.v2.schema.json",
      "title": "EdgeDeck Extension Manifest v2",
      "type": "object",
      "required": ["id", "name", "actions"],
      "properties": {
        "schemaVersion": { "type": "integer", "minimum": 1, "default": 2 },
        "id": { "type": "string", "pattern": "^[A-Za-z0-9][A-Za-z0-9._-]{0,79}$" },
        "name": { "type": "string", "minLength": 1, "maxLength": 80 },
        "version": { "type": "string", "default": "1.0.0" },
        "subtitle": { "type": "string", "maxLength": 160 },
        "icon": { "type": "string", "default": "puzzlepiece.extension" },
        "order": { "type": "integer", "default": 100 },
        "entry": { "type": "string", "default": "index.html" },
        "pinTo": { "type": "array", "items": { "type": "string" } },
        "statusAction": { "type": "string" },
        "quickActionIDs": { "type": "array", "items": { "type": "string" } },
        "hasWorkbench": { "type": "boolean", "default": true },
        "actions": {
          "type": "array",
          "items": {
            "type": "object",
            "required": ["id"],
            "properties": {
              "id": { "type": "string", "pattern": "^[A-Za-z0-9][A-Za-z0-9._-]{0,79}$" },
              "title": { "type": "string" },
              "path": { "type": "string" },
              "args": { "type": "array", "items": { "type": "string" } },
              "allowURLTrigger": { "type": "boolean", "default": false },
              "readOnly": { "type": "boolean", "default": false },
              "timeoutSeconds": { "type": "number", "minimum": 1, "maximum": 120 },
              "style": { "type": "string" },
              "icon": { "type": "string" }
            }
          }
        },
        "configSchema": {
          "type": "array",
          "items": {
            "type": "object",
            "required": ["key", "type", "title", "defaultValue"],
            "properties": {
              "key": { "type": "string", "pattern": "^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$" },
              "type": { "enum": ["boolean", "number", "enum", "multiSelect", "string"] },
              "title": { "type": "string" },
              "description": { "type": "string" },
              "defaultValue": {},
              "min": { "type": "number" },
              "max": { "type": "number" },
              "step": { "type": "number" },
              "options": {
                "type": "array",
                "items": {
                  "type": "object",
                  "required": ["value", "label"],
                  "properties": {
                    "value": { "type": "string" },
                    "label": { "type": "string" }
                  }
                }
              },
              "maxLength": { "type": "integer", "minimum": 1, "maximum": 4096 },
              "pattern": { "type": "string" }
            }
          }
        }
      }
    }
    """

    public static let skinV1SchemaJSON: String = """
    {
      "$schema": "https://json-schema.org/draft/2020-12/schema",
      "$id": "https://edgedeck.local/schemas/skin.v1.schema.json",
      "title": "EdgeDeck Declarative Skin v1",
      "type": "object",
      "required": ["id", "name", "isDark", "palette"],
      "properties": {
        "schemaVersion": { "type": "integer", "const": 1 },
        "id": { "type": "string", "pattern": "^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$" },
        "name": { "type": "string", "minLength": 1, "maxLength": 48 },
        "subtitle": { "type": "string", "maxLength": 120 },
        "author": { "type": "string", "maxLength": 48 },
        "isDark": { "type": "boolean" },
        "palette": {
          "type": "object",
          "required": ["baseHex", "surfaceHex", "elevatedHex", "accentHex", "accentSecondaryHex", "primaryTextHex", "secondaryTextHex"],
          "properties": {
            "baseHex": { "type": "string", "pattern": "^#[0-9A-Fa-f]{6}$" },
            "surfaceHex": { "type": "string", "pattern": "^#[0-9A-Fa-f]{6}$" },
            "elevatedHex": { "type": "string", "pattern": "^#[0-9A-Fa-f]{6}$" },
            "accentHex": { "type": "string", "pattern": "^#[0-9A-Fa-f]{6}$" },
            "accentSecondaryHex": { "type": "string", "pattern": "^#[0-9A-Fa-f]{6}$" },
            "primaryTextHex": { "type": "string", "pattern": "^#[0-9A-Fa-f]{6}$" },
            "secondaryTextHex": { "type": "string", "pattern": "^#[0-9A-Fa-f]{6}$" }
          }
        },
        "material": {
          "type": "object",
          "properties": {
            "style": { "enum": ["hudWindow", "sidebar", "popover", "underWindowBackground", "headerView"] },
            "baseTintOpacity": { "type": "number", "minimum": 0.35, "maximum": 0.98 },
            "rimOpacity": { "type": "number", "minimum": 0.0, "maximum": 1.0 },
            "hairlineOpacity": { "type": "number", "minimum": 0.0, "maximum": 0.8 },
            "surfaceStyle": { "enum": ["cards", "hairline"] }
          }
        },
        "liquid": {
          "type": "object",
          "properties": {
            "bulgeIntensity": { "type": "number", "minimum": 0.0, "maximum": 1.5 },
            "bulgeSpread": { "type": "number", "minimum": 0.5, "maximum": 1.5 },
            "glowOpacity": { "type": "number", "minimum": 0.0, "maximum": 1.0 }
          }
        },
        "background": {
          "type": "object",
          "required": ["imagePath"],
          "properties": {
            "imagePath": { "type": "string", "minLength": 1, "maxLength": 240 },
            "opacity": { "type": "number", "minimum": 0.05, "maximum": 0.85 },
            "blurRadius": { "type": "number", "minimum": 0.0, "maximum": 24.0 },
            "scrimHex": { "type": "string", "pattern": "^#([0-9A-Fa-f]{6}|[0-9A-Fa-f]{3})$" },
            "scrimOpacity": { "type": "number", "minimum": 0.15, "maximum": 0.92 },
            "contentMode": { "enum": ["fill", "fit", "top", "bottom"] },
            "alignment": { "enum": ["center", "top", "bottom", "leading", "trailing", "topLeading", "topTrailing", "bottomLeading", "bottomTrailing"] }
          }
        }
      }
    }
    """

    public static let iconPackV1SchemaJSON: String = """
    {
      "$schema": "https://json-schema.org/draft/2020-12/schema",
      "$id": "https://edgedeck.local/schemas/icon-pack.v1.schema.json",
      "title": "EdgeDeck Declarative Logo Pack v1",
      "type": "object",
      "required": ["schemaVersion", "id", "name", "entries"],
      "properties": {
        "schemaVersion": { "type": "integer", "const": 1 },
        "id": { "type": "string", "pattern": "^[A-Za-z0-9][A-Za-z0-9._-]{0,79}$" },
        "name": { "type": "string", "minLength": 1, "maxLength": 64 },
        "subtitle": { "type": "string", "maxLength": 160 },
        "version": { "type": "string", "maxLength": 32 },
        "author": { "type": "string", "maxLength": 64 },
        "category": { "type": "string", "maxLength": 40 },
        "enabledByDefault": { "type": "boolean", "default": true },
        "entries": {
          "type": "array",
          "maxItems": 256,
          "items": {
            "type": "object",
            "required": ["id", "name", "iconFile", "match"],
            "properties": {
              "id": { "type": "string", "pattern": "^[A-Za-z0-9][A-Za-z0-9._-]{0,79}$" },
              "name": { "type": "string", "minLength": 1, "maxLength": 80 },
              "iconFile": { "type": "string", "minLength": 1, "maxLength": 240 },
              "badgeStyle": {
                "type": "object",
                "properties": {
                  "backgroundHex": { "type": "string", "pattern": "^#([0-9A-Fa-f]{6}|[0-9A-Fa-f]{3})$" },
                  "paddingRatio": { "type": "number", "minimum": 0.0, "maximum": 0.35 },
                  "cornerStyle": { "enum": ["rounded", "fullBleed"] }
                }
              },
              "match": {
                "type": "object",
                "properties": {
                  "hostPorts": { "type": "array", "items": { "type": "string" } },
                  "domains": { "type": "array", "items": { "type": "string" } },
                  "urlPatterns": { "type": "array", "items": { "type": "string" } },
                  "ports": { "type": "array", "items": { "type": "integer", "minimum": 1, "maximum": 65535 } },
                  "pathKeywords": { "type": "array", "items": { "type": "string" } },
                  "titleKeywords": { "type": "array", "items": { "type": "string" } },
                  "priorityBoost": { "type": "integer", "minimum": -50, "maximum": 50 }
                }
              }
            }
          }
        }
      }
    }
    """

    public static let registryV1SchemaJSON: String = """
    {
      "$schema": "https://json-schema.org/draft/2020-12/schema",
      "$id": "https://edgedeck.local/schemas/edgedeck-registry.v1.schema.json",
      "title": "EdgeDeck Registry Feed Protocol v1",
      "type": "object",
      "required": ["items"],
      "properties": {
        "protocolVersion": { "type": "integer", "const": 1 },
        "registryId": { "type": "string" },
        "name": { "type": "string" },
        "generatedAt": { "type": "string", "format": "date-time" },
        "publicKey": { "type": "string", "pattern": "^(ed25519:)?[A-Za-z0-9+/=]+$" },
        "items": {
          "type": "array",
          "items": {
            "type": "object",
            "required": ["id", "name", "version"],
            "properties": {
              "id": { "type": "string", "pattern": "^[A-Za-z0-9][A-Za-z0-9._-]{0,79}$" },
              "name": { "type": "string" },
              "subtitle": { "type": "string" },
              "description": { "type": "string" },
              "version": { "type": "string" },
              "author": { "type": "string" },
              "icon": { "type": "string" },
              "category": { "type": "string" },
              "tags": { "type": "array", "items": { "type": "string" } },
              "isOfficial": { "type": "boolean" },
              "isRecommendedDefault": { "type": "boolean" },
              "downloadURL": { "type": "string", "pattern": "^https://" },
              "mirrors": { "type": "array", "items": { "type": "string", "pattern": "^https://" } },
              "sha256": { "type": "string" },
              "treeSha256": { "type": "string" },
              "sizeBytes": { "type": "integer", "minimum": 1 },
              "signature": { "type": "string" },
              "minHostVersion": { "type": "string" },
              "channel": { "type": "string", "default": "stable" },
              "homepage": { "type": "string", "pattern": "^https://" },
              "repository": { "type": "string", "pattern": "^https://" },
              "license": { "type": "string" },
              "platforms": { "type": "array", "items": { "type": "string" } },
              "artifacts": {
                "type": "object",
                "additionalProperties": {
                  "type": "object",
                  "required": ["url", "sha256"],
                  "properties": {
                    "url": { "type": "string", "pattern": "^https://" },
                    "mirrors": { "type": "array", "items": { "type": "string", "pattern": "^https://" } },
                    "format": { "type": "string", "default": "zip" },
                    "sizeBytes": { "type": "integer", "minimum": 1 },
                    "sha256": { "type": "string" },
                    "treeSha256": { "type": "string" },
                    "signature": { "type": "string" }
                  }
                }
              },
              "releaseNotes": { "type": "string" },
              "changelog": { "type": "string" },
              "updatedAt": { "type": "string" }
            }
          }
        }
      }
    }
    """

    public static let agentGuideMarkdown: String = """
    # EdgeDeck v0.3.0 Agent Extension & Skin Guide

    ## Directory Layout (`~/Library/Application Support/EdgeDeck/`)
    - `Extensions/<id>/`: Immutable extension code (`manifest.json`, executable scripts, HTML workbench). Any byte change resets SHA-256 trust to `pendingReTrust`.
    - `ExtensionConfigs/<id>.json`: Mutable user tweaks validated against `configSchema`. Never write config files inside `Extensions/<id>/`.
    - `Skins/<id>/skin.json`: Pure-data declarative skin (`<= 64 KB`, optional local background image `<= 4 MB`, zero scripts). Hot-reloads immediately without SHA-256 prompts.
    - `IconPacks/<id>/pack.json`: Pure-data declarative Logo Icon Pack (`<= 256 KB`, icon assets `<= 512 KB`, zero scripts). Hot-reloads immediately via FSEvents.
    - `Schemas/`: Local source of truth (`extension-manifest.v2.schema.json`, `skin.v1.schema.json`, `icon-pack.v1.schema.json`, `AGENT-GUIDE.md`).

    ## Extension Rules (Manifest v2)
    - Directory name MUST equal `manifest.id` (ASCII letters, digits, `-`, `_`, `.`).
    - All paths must be relative inside the extension folder (no `..`, no `/`, no escaping symlinks).
    - `configSchema` closed primitives: `boolean`, `number` (`min/max/step`), `enum` (`options`), `multiSelect` (`options`), `string` (`maxLength/pattern`).
    - Runtime config is injected read-only via `EDGEDECK_EXT_CONFIG_PATH`, `EDGEDECK_EXT_CONFIG_JSON` (when `< 16 KB`), and `window.edgedeck.getConfig()`.
    - Card status action prints JSON to stdout (`badge`, `tone`, `summary`, `metrics`, `items`). Stay zero-TCC: never call `System Events` or silently scan `~/Desktop`.

    ## Skin Rules (`skin.json` v1)
    - Pure hex colors (`#RRGGBB`), WCAG text contrast `>= 3.0:1` against `baseHex`.
    - Clamped bounds: `baseTintOpacity` `[0.35, 0.98]`, `rimOpacity` `[0, 1]`, `hairlineOpacity` `[0, 0.8]`, `bulgeIntensity` `[0, 1.5]`, `bulgeSpread` `[0.5, 1.5]`, `glowOpacity` `[0, 1]`.

    ## Deterministic Verification
    1. Static validation (zero code execution, `< 50ms`): `edgedeck-kit validate <path>`
    2. Optional explicit dynamic run: `edgedeck-kit test-run <ext-dir> --allow-exec`
    3. Trigger hot-reload without restarting EdgeDeck: `edgedeck-kit reload` (or `open edgedeck://reload`)
    """
}

/// Generates compact `< 800 tokens` structured task briefs for external CLI / Web AI Agents
/// and discovers installed local CLI Agents without shell interpolation.
public enum EdgeAgentTaskBriefGenerator {
    public static let defaultMaxTokenBudget = 800

    public static func generateBrief(
        mode: EdgeAgentTaskMode,
        userGoal: String,
        targetID: String? = nil,
        paths: EdgeAppPaths = .shared,
        includeInlineSpec: Bool = false
    ) -> String {
        let cleanGoal = userGoal.trimmingCharacters(in: .whitespacesAndNewlines)
        let goalText = cleanGoal.isEmpty ? defaultGoalPlaceholder(for: mode) : cleanGoal
        let homePath = paths.homeDirectoryURL.standardizedFileURL.path
        let guidePath = abbreviateHomePath(
            paths.schemasDirectory.appendingPathComponent(EdgeAgentBridge.agentGuideFilename).path,
            homePath: homePath
        )
        let extSchemaPath = abbreviateHomePath(
            paths.schemasDirectory.appendingPathComponent(EdgeAgentBridge.extensionSchemaFilename).path,
            homePath: homePath
        )
        let skinSchemaPath = abbreviateHomePath(
            paths.schemasDirectory.appendingPathComponent(EdgeAgentBridge.skinSchemaFilename).path,
            homePath: homePath
        )

        let resolvedTargetID: String
        if let targetID, !targetID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            resolvedTargetID = EdgeSkinSanitizer.sanitizeIdentifier(targetID)
        } else {
            resolvedTargetID = mode == .createSkin ? "my-custom-skin" : "my-custom-widget"
        }

        var lines: [String] = []
        switch mode {
        case .createExtension:
            let targetDir = abbreviateHomePath(
                paths.extensionDirectory(for: resolvedTargetID).path,
                homePath: homePath
            )
            lines = [
                "# EdgeDeck Task: Create Zero-Compile Extension",
                "Goal: \(goalText)",
                "Target dir: `\(targetDir)` (folder name MUST match `manifest.id`: `\(resolvedTargetID)`)",
                "Local specs: `\(guidePath)` and `\(extSchemaPath)`",
                "Constraints:",
                "- Immutable code only inside target dir (`manifest.json` schemaVersion 2 + `chmod +x` script + strict-CSP HTML).",
                "- Expose user settings via `configSchema` (`boolean|number|enum|multiSelect|string`); read runtime config from `EDGEDECK_EXT_CONFIG_JSON` / `EDGEDECK_EXT_CONFIG_PATH`. Never write config into `Extensions/`.",
                "- Zero TCC: never call `System Events`, private APIs, or silently scan `~/Desktop|Documents|Downloads`.",
                "Verify:",
                "1. `edgedeck-kit validate \"\(targetDir)\"`",
                "2. `edgedeck-kit reload` (or `open edgedeck://reload`)",
            ]
            if includeInlineSpec {
                lines.append("")
                lines.append("Inline Spec (v2):")
                lines.append("manifest keys: schemaVersion(2), id, name, version, subtitle, icon, entry, statusAction, quickActionIDs, hasWorkbench, actions[{id,title,path,args,readOnly,allowURLTrigger,timeoutSeconds}], configSchema[{key,type,title,defaultValue,min,max,step,options,maxLength,pattern}].")
                lines.append("statusAction stdout JSON: {badge,tone,summary,metrics:[{label,value,tone}],items:[{id,label,detail,tone,action}]}.")
            }

        case .tweakExtension:
            let targetDir = abbreviateHomePath(
                paths.extensionDirectory(for: resolvedTargetID).path,
                homePath: homePath
            )
            let configFile = abbreviateHomePath(
                paths.extensionConfigFileURL(for: resolvedTargetID).path,
                homePath: homePath
            )
            lines = [
                "# EdgeDeck Task: Tweak Existing Extension",
                "Goal: \(goalText)",
                "Extension dir: `\(targetDir)`",
                "User config file (separate from code): `\(configFile)`",
                "Local specs: `\(guidePath)` and `\(extSchemaPath)`",
                "Constraints:",
                "- Keep `manifest.id` equal to folder name; keep all paths relative without `..` or escaping symlinks.",
                "- Put user-editable toggles/thresholds in `configSchema` rather than hardcoding secrets or personal paths.",
                "- Editing code triggers `pendingReTrust` (user re-approves once in EdgeDeck).",
                "Verify:",
                "1. `edgedeck-kit validate \"\(targetDir)\"`",
                "2. `edgedeck-kit reload`",
            ]
            if includeInlineSpec {
                lines.append("")
                lines.append("Inline Spec (configSchema): types = boolean | number(min,max,step) | enum(options) | multiSelect(options) | string(maxLength,pattern). Runtime env: EDGEDECK_EXT_CONFIG_PATH, EDGEDECK_EXT_CONFIG_JSON (<16KB).")
            }

        case .createSkin:
            let targetFile = abbreviateHomePath(
                paths.skinFileURL(for: resolvedTargetID).path,
                homePath: homePath
            )
            lines = [
                "# EdgeDeck Task: Create Declarative Skin (skin.json v1)",
                "Goal: \(goalText)",
                "Target file: `\(targetFile)` (folder name MUST match `id`: `\(resolvedTargetID)`, UTF-8 JSON <= 64 KB)",
                "Local specs: `\(guidePath)` and `\(skinSchemaPath)`",
                "Constraints:",
                "- Pure data JSON only (no images/fonts/URLs/scripts); hot-reloads immediately without signing.",
                "- Palette hex `#RRGGBB` with WCAG text contrast >= 3.0:1 against `baseHex`.",
                "- Bounds: `baseTintOpacity` [0.35,0.98], `rimOpacity` [0,1], `hairlineOpacity` [0,0.8], `bulgeIntensity` [0,1.5], `bulgeSpread` [0.5,1.5], `glowOpacity` [0,1].",
                "Verify:",
                "1. `edgedeck-kit validate \"\(targetFile)\"`",
                "2. `edgedeck-kit reload`",
            ]
            if includeInlineSpec {
                lines.append("")
                lines.append("Inline Spec (skin.json v1): {schemaVersion:1, id, name, subtitle, author, isDark, palette:{baseHex,surfaceHex,elevatedHex,accentHex,accentSecondaryHex,primaryTextHex,secondaryTextHex}, material:{style:hudWindow|sidebar|popover|underWindowBackground|headerView, baseTintOpacity, rimOpacity, hairlineOpacity}, liquid:{bulgeIntensity, bulgeSpread, glowOpacity}}.")
            }
        }

        return lines.joined(separator: "\n")
    }

    private static func abbreviateHomePath(_ rawPath: String, homePath: String) -> String {
        let normalizedHome = homePath.hasSuffix("/") ? String(homePath.dropLast()) : homePath
        guard !normalizedHome.isEmpty else { return rawPath }
        if rawPath == normalizedHome {
            return "~"
        }
        if rawPath.hasPrefix(normalizedHome + "/") {
            return "~" + String(rawPath.dropFirst(normalizedHome.count))
        }
        return rawPath
    }

    /// Conservative BPE token estimator for mixed English/CJK prompts.
    public static func estimatedTokenCount(_ text: String) -> Int {
        var asciiChars = 0
        var nonASCIIScalars = 0
        for scalar in text.unicodeScalars {
            if scalar.isASCII {
                asciiChars += 1
            } else {
                nonASCIIScalars += 1
            }
        }
        let asciiTokens = Double(asciiChars) / 4.0
        let cjkTokens = Double(nonASCIIScalars) * 1.35
        return Int(ceil(asciiTokens + cjkTokens))
    }

    @discardableResult
    public static func writeTaskMarkdown(
        _ brief: String,
        to directoryURL: URL = EdgeAppPaths.shared.schemasDirectory,
        filename: String = "TASK.md"
    ) throws -> URL {
        let dir = directoryURL.standardizedFileURL
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let target = dir.appendingPathComponent(filename, isDirectory: false)
        try Data(brief.utf8).write(to: target, options: .atomic)
        return target
    }

    /// Detects installed local CLI Agents (`agy`, `codex`, `claude`, `kimi`) via direct executable probing
    /// without shell invocation or hardcoded personal home paths.
    public static func detectInstalledAgents(
        homeDirectoryURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        pathEnvironment: String? = ProcessInfo.processInfo.environment["PATH"],
        additionalSearchDirectories: [URL] = []
    ) -> [EdgeDetectedCLIAgent] {
        let manager = FileManager.default
        let home = homeDirectoryURL.standardizedFileURL

        var searchDirs: [URL] = additionalSearchDirectories.map(\.standardizedFileURL)
        searchDirs.append(contentsOf: [
            home.appendingPathComponent(".local/bin", isDirectory: true),
            home.appendingPathComponent(".kimi-code/bin", isDirectory: true),
            URL(fileURLWithPath: "/opt/homebrew/bin", isDirectory: true),
            URL(fileURLWithPath: "/usr/local/bin", isDirectory: true),
        ])
        if let pathEnvironment, !pathEnvironment.isEmpty {
            for entry in pathEnvironment.split(separator: ":") {
                let path = String(entry).trimmingCharacters(in: .whitespacesAndNewlines)
                if !path.isEmpty {
                    searchDirs.append(URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL)
                }
            }
        }

        let specs: [(id: String, name: String, binary: String)] = [
            ("agy", "Antigravity CLI", "agy"),
            ("codex", "Codex CLI", "codex"),
            ("claude", "Claude Code", "claude"),
            ("kimi", "Kimi Code", "kimi"),
            ("botstudio", "Bot Studio CLI", "botstudio"),
        ]

        var found: [EdgeDetectedCLIAgent] = []
        for spec in specs {
            for dir in searchDirs {
                let candidate = dir.appendingPathComponent(spec.binary, isDirectory: false)
                var isDir: ObjCBool = false
                if manager.fileExists(atPath: candidate.path, isDirectory: &isDir),
                   !isDir.boolValue,
                   manager.isExecutableFile(atPath: candidate.path) {
                    found.append(EdgeDetectedCLIAgent(
                        id: spec.id,
                        displayName: spec.name,
                        executableURL: candidate
                    ))
                    break
                }
            }
        }
        return found
    }

    private static func defaultGoalPlaceholder(for mode: EdgeAgentTaskMode) -> String {
        switch mode {
        case .createExtension:
            return "Build a compact edge widget with configurable options"
        case .tweakExtension:
            return "Refine layout, status metrics, or configurable options"
        case .createSkin:
            return "Design a cohesive glass skin palette with accessible contrast"
        }
    }
}

/// Headless同源 CLI engine powering `EdgeDeck --cli ...` and `scripts/edgedeck-kit`.
/// `validate` is strictly static (zero script execution, `< 50ms`); dynamic execution requires `test-run --allow-exec`.
public enum EdgeHeadlessCLIEngine {
    public static let maxTestRunOutputBytes = 262_144 // 256 KB

    public static func run(
        arguments: [String],
        paths: EdgeAppPaths = .shared,
        urlOpener: ((URL) -> Bool)? = nil
    ) -> EdgeCLIResult {
        guard let command = arguments.first?.lowercased() else {
            return EdgeCLIResult(exitCode: 2, stdout: "", stderr: usageText)
        }
        let rest = Array(arguments.dropFirst())

        switch command {
        case "help", "--help", "-h":
            return EdgeCLIResult(exitCode: 0, stdout: usageText, stderr: "")

        case "validate":
            return runValidate(arguments: rest)

        case "scaffold":
            return runScaffold(arguments: rest, paths: paths)

        case "pack":
            return runPack(arguments: rest)

        case "reload":
            let reloadURL = URL(string: "edgedeck://reload")!
            let opened: Bool
            if let urlOpener {
                opened = urlOpener(reloadURL)
            } else {
                opened = NSWorkspace.shared.open(reloadURL)
            }
            if opened {
                return EdgeCLIResult(exitCode: 0, stdout: "Dispatched edgedeck://reload\n", stderr: "")
            } else {
                return EdgeCLIResult(exitCode: 1, stdout: "", stderr: "Failed to dispatch edgedeck://reload\n")
            }

        case "sync-schemas":
            let dirPath = optionValue(for: "--dir", in: rest)
            let targetDir = dirPath.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? paths.schemasDirectory
            do {
                let written = try EdgeAgentBridge.syncSchemas(to: targetDir)
                let summary = written.map(\.path).joined(separator: "\n") + "\n"
                return EdgeCLIResult(exitCode: 0, stdout: summary, stderr: "")
            } catch {
                return EdgeCLIResult(exitCode: 1, stdout: "", stderr: "\(error.localizedDescription)\n")
            }

        case "test-run":
            return runTestRun(arguments: rest, paths: paths)

        default:
            return EdgeCLIResult(
                exitCode: 2,
                stdout: "",
                stderr: "Unknown edgedeck-kit subcommand: \(command)\n\n\(usageText)"
            )
        }
    }

    /// 100% static extension validation — ZERO script execution.
    public static func validateExtension(at directoryURL: URL) -> EdgeValidationReport {
        let rootURL = directoryURL.standardizedFileURL
        let manager = FileManager.default
        var errors: [String] = []
        var warnings: [String] = []

        let manifestURL = rootURL.appendingPathComponent("manifest.json", isDirectory: false)
        guard manager.fileExists(atPath: manifestURL.path) else {
            return EdgeValidationReport(
                targetKind: "extension",
                targetPath: rootURL.path,
                isValid: false,
                errors: ["Missing manifest.json at \(manifestURL.path)"]
            )
        }

        let manifest: EdgeExtensionManifest
        do {
            let data = try Data(contentsOf: manifestURL)
            manifest = try JSONDecoder().decode(EdgeExtensionManifest.self, from: data)
        } catch {
            return EdgeValidationReport(
                targetKind: "extension",
                targetPath: rootURL.path,
                isValid: false,
                errors: ["Manifest decode failed: \(error.localizedDescription)"]
            )
        }

        if manifest.id != rootURL.lastPathComponent {
            errors.append("Directory name '\(rootURL.lastPathComponent)' does not match manifest.id '\(manifest.id)'")
        }

        do {
            try EdgeExtensionPathPolicy.validate(manifest: manifest, rootURL: rootURL)
        } catch {
            errors.append(error.localizedDescription)
        }

        if manifest.hasWorkbench {
            if let entryURL = try? EdgeExtensionPathPolicy.resolve(relativePath: manifest.entry, inside: rootURL) {
                if !manager.fileExists(atPath: entryURL.path) {
                    errors.append("Workbench entry file missing: \(manifest.entry)")
                }
            }
        }

        let actionIDs = Set(manifest.actions.map(\.id))
        if let statusAction = manifest.statusAction, !actionIDs.contains(statusAction) {
            errors.append("statusAction '\(statusAction)' is not declared in actions")
        }
        for quickID in manifest.quickActionIDs where !actionIDs.contains(quickID) {
            errors.append("quickActionID '\(quickID)' is not declared in actions")
        }

        for action in manifest.actions {
            if let execPath = action.executablePath {
                if let resolved = try? EdgeExtensionPathPolicy.resolve(relativePath: execPath, inside: rootURL) {
                    if !manager.fileExists(atPath: resolved.path) {
                        errors.append("Action '\(action.id)' script missing: \(execPath)")
                    } else if !manager.isExecutableFile(atPath: resolved.path) {
                        errors.append("Action '\(action.id)' script is not executable (chmod +x): \(execPath)")
                    }
                }
            }
        }

        for field in manifest.configSchema {
            if let minVal = field.min, let maxVal = field.max, minVal > maxVal {
                errors.append("configSchema '\(field.key)' has min (\(minVal)) > max (\(maxVal))")
            }
            if (field.type == .enumOption || field.type == .multiSelect) && field.options.isEmpty {
                errors.append("configSchema '\(field.key)' requires non-empty options")
            }
            if let pattern = field.pattern, !pattern.isEmpty,
               (try? NSRegularExpression(pattern: pattern, options: [])) == nil {
                errors.append("configSchema '\(field.key)' has invalid regex pattern: \(pattern)")
            }
        }

        let descriptor = EdgeExtensionDescriptor(rootURL: rootURL, manifest: manifest)
        let tempTrust = EdgeExtensionTrustStore(
            fileURL: FileManager.default.temporaryDirectory.appendingPathComponent("edgedeck-static-check.json")
        )
        var sha: String?
        do {
            sha = try tempTrust.fingerprint(for: descriptor).combinedHash
        } catch {
            errors.append("Tree integrity check failed: \(error.localizedDescription)")
        }

        if manifest.actions.isEmpty {
            warnings.append("Extension declares no actions")
        }

        return EdgeValidationReport(
            targetKind: "extension",
            targetPath: rootURL.path,
            isValid: errors.isEmpty,
            errors: errors,
            warnings: warnings,
            sha256: sha
        )
    }

    /// 100% static declarative skin validation using `EdgeSkinSanitizer`.
    public static func validateSkin(at targetURL: URL, strict: Bool = false) -> EdgeValidationReport {
        let resolvedURL: URL
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: targetURL.path, isDirectory: &isDir), isDir.boolValue {
            resolvedURL = targetURL.standardizedFileURL.appendingPathComponent("skin.json", isDirectory: false)
        } else {
            resolvedURL = targetURL.standardizedFileURL
        }

        guard FileManager.default.fileExists(atPath: resolvedURL.path) else {
            return EdgeValidationReport(
                targetKind: "skin",
                targetPath: resolvedURL.path,
                isValid: false,
                errors: ["Missing skin.json at \(resolvedURL.path)"]
            )
        }

        do {
            let data = try Data(contentsOf: resolvedURL)
            let result = try EdgeSkinSanitizer.decodeSkinJSON(from: data)
            var errors: [String] = []
            let parentName = resolvedURL.deletingLastPathComponent().lastPathComponent
            if isDir.boolValue && result.skin.id != parentName {
                errors.append("Skin directory '\(parentName)' does not match skin id '\(result.skin.id)'")
            }
            if isDir.boolValue, let bg = result.skin.background {
                if EdgeSkinSanitizer.resolveBackgroundImageURL(for: result.skin, in: resolvedURL.deletingLastPathComponent()) == nil {
                    errors.append("Skin background image missing, oversized (> 4 MB), or unsafe: \(bg.imagePath)")
                }
            }
            if strict && !result.adjustments.isEmpty {
                errors.append(contentsOf: result.adjustments.map { "Strict sanitizer violation: \($0)" })
            }
            return EdgeValidationReport(
                targetKind: "skin",
                targetPath: resolvedURL.path,
                isValid: errors.isEmpty,
                errors: errors,
                warnings: strict ? [] : result.adjustments
            )
        } catch {
            return EdgeValidationReport(
                targetKind: "skin",
                targetPath: resolvedURL.path,
                isValid: false,
                errors: [error.localizedDescription]
            )
        }
    }

    /// 100% static declarative Logo Pack validation (`pack.json` v1 + icon assets).
    public static func validateIconPack(at targetURL: URL) -> EdgeValidationReport {
        let packDir: URL
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: targetURL.path, isDirectory: &isDir), isDir.boolValue {
            packDir = targetURL.standardizedFileURL
        } else {
            packDir = targetURL.standardizedFileURL.deletingLastPathComponent()
        }
        let manifestURL = packDir.appendingPathComponent("pack.json", isDirectory: false)
        guard FileManager.default.fileExists(atPath: manifestURL.path) else {
            return EdgeValidationReport(
                targetKind: "icon-pack",
                targetPath: manifestURL.path,
                isValid: false,
                errors: ["Missing pack.json at \(manifestURL.path)"]
            )
        }
        do {
            let (pack, _) = try EdgeLogoPackValidator.loadPack(
                from: packDir,
                isBundled: false,
                requireDirectoryNameMatch: isDir.boolValue
            )
            var warnings: [String] = []
            if pack.entries.isEmpty {
                warnings.append("Logo pack declares no entries")
            }
            return EdgeValidationReport(
                targetKind: "icon-pack",
                targetPath: manifestURL.path,
                isValid: true,
                errors: [],
                warnings: warnings
            )
        } catch {
            return EdgeValidationReport(
                targetKind: "icon-pack",
                targetPath: manifestURL.path,
                isValid: false,
                errors: [error.localizedDescription]
            )
        }
    }

    private static func runValidate(arguments: [String]) -> EdgeCLIResult {
        let strict = arguments.contains("--strict")
        let forceSkin = arguments.contains("--skin")
        let forceExt = arguments.contains("--extension")
        let forceIconPack = arguments.contains("--icon-pack")
        let positional = positionalArguments(in: arguments, flagsWithValue: [])
        guard let rawPath = positional.first else {
            return EdgeCLIResult(exitCode: 2, stdout: "", stderr: "Usage: edgedeck-kit validate <path> [--strict] [--skin|--icon-pack|--extension]\n")
        }

        let targetURL = URL(fileURLWithPath: (rawPath as NSString).expandingTildeInPath).standardizedFileURL
        let report: EdgeValidationReport
        if forceSkin {
            report = validateSkin(at: targetURL, strict: strict)
        } else if forceIconPack {
            report = validateIconPack(at: targetURL)
        } else if forceExt {
            report = validateExtension(at: targetURL)
        } else {
            var isDir: ObjCBool = false
            let exists = FileManager.default.fileExists(atPath: targetURL.path, isDirectory: &isDir)
            if exists && !isDir.boolValue && targetURL.lastPathComponent == "pack.json" {
                report = validateIconPack(at: targetURL)
            } else if exists && isDir.boolValue && FileManager.default.fileExists(atPath: targetURL.appendingPathComponent("pack.json").path) {
                report = validateIconPack(at: targetURL)
            } else if exists && !isDir.boolValue && targetURL.pathExtension.lowercased() == "json" && targetURL.lastPathComponent != "manifest.json" {
                report = validateSkin(at: targetURL, strict: strict)
            } else if exists && isDir.boolValue && FileManager.default.fileExists(atPath: targetURL.appendingPathComponent("skin.json").path) {
                report = validateSkin(at: targetURL, strict: strict)
            } else if targetURL.lastPathComponent == "manifest.json" {
                report = validateExtension(at: targetURL.deletingLastPathComponent())
            } else {
                report = validateExtension(at: targetURL)
            }
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let jsonOut = (try? encoder.encode(report)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        return EdgeCLIResult(
            exitCode: report.isValid ? 0 : 1,
            stdout: jsonOut + "\n",
            stderr: report.isValid ? "" : (report.errors.joined(separator: "\n") + "\n")
        )
    }

    private static func runScaffold(arguments: [String], paths: EdgeAppPaths) -> EdgeCLIResult {
        let positional = positionalArguments(in: arguments, flagsWithValue: ["--name", "--dir"])
        guard positional.count >= 2 else {
            return EdgeCLIResult(
                exitCode: 2,
                stdout: "",
                stderr: "Usage: edgedeck-kit scaffold <extension|skin> <id> [--name <name>] [--dir <dir>]\n"
            )
        }
        let kind = positional[0].lowercased()
        let rawID = positional[1]
        let displayName = optionValue(for: "--name", in: arguments) ?? rawID
        let customDir = optionValue(for: "--dir", in: arguments).map {
            URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true)
        }

        switch kind {
        case "extension", "ext":
            let baseDir = customDir ?? paths.extensionsDirectory
            do {
                let created = try EdgeExtensionScaffolder.createStarterExtension(
                    in: baseDir,
                    id: rawID,
                    name: displayName
                )
                return EdgeCLIResult(exitCode: 0, stdout: "Scaffolded extension at \(created.path)\n", stderr: "")
            } catch {
                return EdgeCLIResult(exitCode: 1, stdout: "", stderr: "\(error.localizedDescription)\n")
            }

        case "skin":
            let safeID = EdgeSkinSanitizer.sanitizeIdentifier(rawID)
            guard !EdgeSkinPresets.builtInIDs.contains(safeID) else {
                return EdgeCLIResult(exitCode: 1, stdout: "", stderr: "Cannot scaffold over built-in skin id: \(safeID)\n")
            }
            let baseDir = customDir ?? paths.skinsDirectory
            let skinDir = baseDir.appendingPathComponent(safeID, isDirectory: true)
            let skinFile = skinDir.appendingPathComponent("skin.json", isDirectory: false)
            var template = EdgeSkinPresets.obsidian
            template.id = safeID
            template.name = displayName
            template.subtitle = "Custom declarative skin"
            template.author = "Custom"
            template.isBuiltIn = false
            do {
                try FileManager.default.createDirectory(at: skinDir, withIntermediateDirectories: true)
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                let data = try encoder.encode(EdgeSkinSanitizer.sanitize(template))
                try data.write(to: skinFile, options: .atomic)
                return EdgeCLIResult(exitCode: 0, stdout: "Scaffolded skin at \(skinFile.path)\n", stderr: "")
            } catch {
                return EdgeCLIResult(exitCode: 1, stdout: "", stderr: "\(error.localizedDescription)\n")
            }

        default:
            return EdgeCLIResult(exitCode: 2, stdout: "", stderr: "Unknown scaffold kind: \(kind) (expected extension or skin)\n")
        }
    }

    private static func runPack(arguments: [String]) -> EdgeCLIResult {
        let positional = positionalArguments(in: arguments, flagsWithValue: ["--output", "-o"])
        guard let rawDir = positional.first else {
            return EdgeCLIResult(exitCode: 2, stdout: "", stderr: "Usage: edgedeck-kit pack <extension-dir> [--output <file.edgedeckext>]\n")
        }
        let extDir = URL(fileURLWithPath: (rawDir as NSString).expandingTildeInPath, isDirectory: true).standardizedFileURL
        let outputPath = optionValue(for: "--output", in: arguments) ?? optionValue(for: "-o", in: arguments)
        let archiveURL = outputPath.map {
            URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: false)
        } ?? extDir.deletingLastPathComponent().appendingPathComponent("\(extDir.lastPathComponent).edgedeckext")

        do {
            let exported = try EdgeMarketplaceCatalog.exportExtensionArchive(
                extensionDirectory: extDir,
                to: archiveURL
            )
            return EdgeCLIResult(exitCode: 0, stdout: "Packed archive at \(exported.path)\n", stderr: "")
        } catch {
            return EdgeCLIResult(exitCode: 1, stdout: "", stderr: "\(error.localizedDescription)\n")
        }
    }

    private static func runTestRun(arguments: [String], paths: EdgeAppPaths) -> EdgeCLIResult {
        guard arguments.contains("--allow-exec") else {
            return EdgeCLIResult(
                exitCode: 2,
                stdout: "",
                stderr: "Refused: dynamic execution requires explicit --allow-exec flag (use 'edgedeck-kit validate' for zero-exec static checks).\n"
            )
        }
        let positional = positionalArguments(in: arguments, flagsWithValue: [])
        guard let rawDir = positional.first else {
            return EdgeCLIResult(
                exitCode: 2,
                stdout: "",
                stderr: "Usage: edgedeck-kit test-run <extension-dir> [action-id] --allow-exec\n"
            )
        }

        let extDir = URL(fileURLWithPath: (rawDir as NSString).expandingTildeInPath, isDirectory: true).standardizedFileURL
        let validation = validateExtension(at: extDir)
        guard validation.isValid else {
            return EdgeCLIResult(
                exitCode: 1,
                stdout: "",
                stderr: "Static preflight failed:\n" + validation.errors.joined(separator: "\n") + "\n"
            )
        }

        let manifestURL = extDir.appendingPathComponent("manifest.json")
        guard let data = try? Data(contentsOf: manifestURL),
              let manifest = try? JSONDecoder().decode(EdgeExtensionManifest.self, from: data) else {
            return EdgeCLIResult(exitCode: 1, stdout: "", stderr: "Unable to decode manifest.json\n")
        }
        let targetActionID = positional.count >= 2 ? positional[1] : (manifest.statusAction ?? manifest.actions.first?.id)
        guard let actionID = targetActionID,
              let action = manifest.actions.first(where: { $0.id == actionID }),
              let execPath = action.executablePath else {
            return EdgeCLIResult(exitCode: 1, stdout: "", stderr: "No executable action found to test-run\n")
        }
        guard let execURL = try? EdgeExtensionPathPolicy.resolve(relativePath: execPath, inside: extDir) else {
            return EdgeCLIResult(exitCode: 1, stdout: "", stderr: "Action path escapes extension directory\n")
        }

        let configStore = EdgeExtensionConfigStore(directoryURL: paths.extensionConfigsDirectory)
        let configEnv = (try? configStore.runtimeInjection(for: manifest.id, schema: manifest.configSchema).environmentVariables) ?? [:]

        var env: [String: String] = [
            "HOME": paths.homeDirectoryURL.path,
            "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
            "LANG": "en_US.UTF-8",
            "LC_ALL": "en_US.UTF-8",
            "TERM": "dumb",
            "EDGEDECK_EXT_ID": manifest.id,
            "EDGEDECK_EXT_DIR": extDir.path,
            "EDGEDECK_EXT_ACTION": action.id,
            "EDGEDECK_EXT_PARAMS_JSON": "{}",
            "EDGEDECK_HOST_PID": String(ProcessInfo.processInfo.processIdentifier),
        ]
        for (key, value) in configEnv {
            env[key] = value
        }

        let timeoutCap: TimeInterval = (action.id == manifest.statusAction) ? 10.0 : 30.0
        let timeout = min(max(1.0, action.timeoutSeconds), timeoutCap)

        let process = Process()
        process.executableURL = execURL
        process.arguments = action.args
        process.environment = env
        process.currentDirectoryURL = extDir
        process.standardInput = FileHandle.nullDevice

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let stdoutBox = BoundedCLIOutputBox(limit: maxTestRunOutputBytes)
        let stderrBox = BoundedCLIOutputBox(limit: maxTestRunOutputBytes)
        let group = DispatchGroup()

        group.enter()
        DispatchQueue.global(qos: .utility).async {
            defer { group.leave() }
            let handle = stdoutPipe.fileHandleForReading
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { break }
                stdoutBox.append(chunk)
            }
        }

        group.enter()
        DispatchQueue.global(qos: .utility).async {
            defer { group.leave() }
            let handle = stderrPipe.fileHandleForReading
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { break }
                stderrBox.append(chunk)
            }
        }

        do {
            try process.run()
        } catch {
            return EdgeCLIResult(exitCode: 1, stdout: "", stderr: "Failed to launch action: \(error.localizedDescription)\n")
        }

        let timeoutFlag = AtomicBoolBox()
        let timeoutItem = DispatchWorkItem {
            if process.isRunning {
                timeoutFlag.setTrue()
                process.terminate()
            }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: timeoutItem)

        process.waitUntilExit()
        timeoutItem.cancel()
        group.wait()

        let outText = String(data: stdoutBox.snapshot(), encoding: .utf8) ?? ""
        var errText = String(data: stderrBox.snapshot(), encoding: .utf8) ?? ""
        if timeoutFlag.isTrue {
            errText += "\nTimed out after \(Int(timeout))s\n"
            return EdgeCLIResult(exitCode: 124, stdout: outText, stderr: errText)
        }
        return EdgeCLIResult(exitCode: process.terminationStatus, stdout: outText, stderr: errText)
    }

    private static func optionValue(for flag: String, in arguments: [String]) -> String? {
        for index in arguments.indices {
            if arguments[index] == flag, index + 1 < arguments.count {
                return arguments[index + 1]
            }
            if arguments[index].hasPrefix(flag + "=") {
                return String(arguments[index].dropFirst(flag.count + 1))
            }
        }
        return nil
    }

    private static func positionalArguments(in arguments: [String], flagsWithValue: Set<String>) -> [String] {
        var result: [String] = []
        var skipNext = false
        for arg in arguments {
            if skipNext {
                skipNext = false
                continue
            }
            if flagsWithValue.contains(arg) {
                skipNext = true
                continue
            }
            if arg.hasPrefix("-") {
                continue
            }
            result.append(arg)
        }
        return result
    }

    private static let usageText = """
    Usage: edgedeck-kit <subcommand> [options]

    Subcommands:
      validate <path> [--strict] [--skin|--extension]   Static zero-exec validation (< 50ms)
      scaffold <extension|skin> <id> [--name <name>]    Create starter v2 extension or v1 skin
      pack <extension-dir> [--output <archive>]         Export clean .edgedeckext (excludes ExtensionConfigs)
      reload                                            Dispatch edgedeck://reload hot-reload
      sync-schemas [--dir <path>]                       Write canonical schemas & AGENT-GUIDE.md
      test-run <extension-dir> [action] --allow-exec    Explicit bounded dynamic action test
    """
}

private final class BoundedCLIOutputBox: @unchecked Sendable {
    private let lock = NSLock()
    private let limit: Int
    private var buffer = Data()

    init(limit: Int) {
        self.limit = limit
    }

    func append(_ data: Data) {
        lock.lock()
        defer { lock.unlock() }
        let remaining = limit - buffer.count
        guard remaining > 0 else { return }
        if data.count <= remaining {
            buffer.append(data)
        } else {
            buffer.append(data.prefix(remaining))
        }
    }

    func snapshot() -> Data {
        lock.lock()
        defer { lock.unlock() }
        return buffer
    }
}

private final class AtomicBoolBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    func setTrue() {
        lock.lock()
        value = true
        lock.unlock()
    }

    var isTrue: Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}
