# EdgeDeck Agent Guide (v0.3.0)

> Zero-compile authoring contract for AI Agents (Antigravity, Codex, Claude Code, Cursor, Kimi, Gemini).
> Read local canonical schemas alongside this file: `Schemas/extension-manifest.v2.schema.json` and `Schemas/skin.v1.schema.json`.

---

## 1. Canonical Directory Layout

All user-space EdgeDeck assets live under `~/Library/Application Support/EdgeDeck/`:

```text
~/Library/Application Support/EdgeDeck/
├── Extensions/<ext-id>/             # Immutable extension bundle (SHA-256 fingerprinted)
│   ├── manifest.json                # Schema v2 (required; id MUST equal folder name)
│   ├── <script>                     # Executable (chmod +x), zero shell interpolation
│   └── workbench/index.html         # Optional strict-CSP HTML UI
├── ExtensionConfigs/<ext-id>.json   # Mutable user config (physically separate from code!)
├── Skins/<skin-id>/skin.json        # Declarative pure-data skin v1 (instant hot-reload)
├── Screenshots/{Staging,Pinned}/    # Non-TCC screenshot shelf storage
└── Schemas/                         # Host-synced truth: schemas + this guide
```

**Why `ExtensionConfigs/` is physically separated from `Extensions/`:**
1. Tweaking config parameters NEVER invalidates the extension's SHA-256 trust hash.
2. Reinstalling or upgrading `Extensions/<ext-id>/` preserves user settings.
3. Exporting `.edgedeckext` via `/usr/bin/ditto` packs ONLY `Extensions/<ext-id>/`, preventing private config leaks.
4. **Never write user config inside `Extensions/<ext-id>/`** — write user overrides only to `ExtensionConfigs/<ext-id>.json`.

---

## 2. Zero-Compile Extension Workflow (`manifest.json` v2)

### Minimal `manifest.json` v2

```json
{
  "schemaVersion": 2,
  "id": "my-tool",
  "name": "My Tool",
  "subtitle": "Concise one-line description",
  "version": "1.0.0",
  "icon": "sparkles",
  "order": 30,
  "entry": "workbench/index.html",
  "pinTo": ["drawer"],
  "statusAction": "status",
  "hasWorkbench": true,
  "quickActionIDs": ["run"],
  "configSchema": [
    { "key": "enabled", "type": "boolean", "title": "Enable", "defaultValue": true },
    { "key": "interval", "type": "number", "title": "Minutes", "defaultValue": 30, "min": 5, "max": 240, "step": 5 },
    { "key": "mode", "type": "enum", "title": "Mode", "defaultValue": "fast", "options": [{"value": "fast", "label": "Fast"}, {"value": "deep", "label": "Deep"}] },
    { "key": "tags", "type": "multiSelect", "title": "Modules", "defaultValue": ["a"], "options": [{"value": "a", "label": "A"}, {"value": "b", "label": "B"}] },
    { "key": "label", "type": "string", "title": "Label", "defaultValue": "Status", "maxLength": 32 }
  ],
  "actions": [
    { "id": "status", "title": "Refresh", "path": "tool.py", "args": ["status"], "readOnly": true, "timeoutSeconds": 6 },
    { "id": "run", "title": "Run", "path": "tool.py", "args": ["run"], "allowURLTrigger": true, "timeoutSeconds": 15 }
  ]
}
```

### Closed `configSchema` Primitives (5 ONLY)
Only these 5 pure-data types are allowed: `boolean`, `number` (`min`/`max`/`step`), `enum` (`options`), `multiSelect` (`options`), `string` (`maxLength`/`pattern`). Host clamps and validates values before writing `ExtensionConfigs/<id>.json`.

### Runtime Injection & Card Snapshot Contract
- **Environment variables passed to action scripts:**
  - `EDGEDECK_EXT_ID`, `EDGEDECK_EXT_DIR`, `EDGEDECK_EXT_ACTION`, `EDGEDECK_EXT_PARAMS_JSON`
  - `EDGEDECK_EXT_CONFIG_PATH` (always set when config exists)
  - `EDGEDECK_EXT_CONFIG_JSON` (set when serialized JSON `< 16 KB`)
  - `EDGEDECK_HOST_PID` (optional host PID for lifecycle binding, e.g. `caffeinate -w`)
- **`statusAction` stdout JSON** (`<= 256 KB`, valid UTF-8 JSON):
  ```json
  {
    "badge": "Ready",
    "tone": "ok",
    "summary": "One crisp status line",
    "metrics": [{"label": "State", "value": "Active", "tone": "ok"}],
    "items": [{"id": "row-1", "label": "Run Task", "detail": "One click", "action": "run", "params": {"k": "v"}}],
    "updatedAt": "2026-12-06T21:00:00+08:00"
  }
  ```
  Allowed `tone` values: `"ok"`, `"accent"`, `"warn"`, `"error"`, `"neutral"`.
- **Workbench JS Bridge** (`workbench/index.html`):
  - Mandatory strict CSP: `<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; base-uri 'none'; form-action 'none'">`
  - Invoke actions via `await window.edgedeck.runAction(actionId, params)` (fallback: `window.edgedeck.invoke(actionId, params)`).
  - Read live config via `window.edgedeck.getConfig()`.

---

## 3. Declarative Skin Workflow (`skin.json` v1)

Create `~/Library/Application Support/EdgeDeck/Skins/<skin-id>/skin.json` (`<= 64 KB`, pure UTF-8 JSON, zero images/fonts/URLs/scripts).

Required fields: `schemaVersion: 1`, `id` (matching folder name), `name`, `isDark`, and `palette` (`baseHex`, `surfaceHex`, `elevatedHex`, `accentHex`, `accentSecondaryHex`, `primaryTextHex`, `secondaryTextHex`).

`EdgeSkinSanitizer` enforces hard safety bounds:
- `material.style`: `hudWindow` | `sidebar` | `popover` | `underWindowBackground` | `headerView`
- `material.surfaceStyle` (optional, default `"cards"`): `"cards"` | `"hairline"` (100% v1 backward-compatible; missing or unknown values fall back to `"cards"`)
- `material.baseTintOpacity ∈ [0.35, 0.98]`, `rimOpacity ∈ [0.0, 1.0]`, `hairlineOpacity ∈ [0.0, 0.8]`
- `liquid.bulgeIntensity ∈ [0.0, 1.5]`, `bulgeSpread ∈ [0.5, 1.5]`, `glowOpacity ∈ [0.0, 1.0]`
- Non-finite floats (`NaN`/`Inf`) are stripped; `primaryTextHex` and `secondaryTextHex` are auto-repaired if WCAG contrast against `baseHex` is `< 3.0:1`.
- Skins hot-reload immediately with zero SHA-256 approval prompt.

---

## 4. Validate & Hot-Reload (Zero Restart)

Always validate statically BEFORE asking the user to trust or reload:

```sh
# 1. Pure static validation (< 50ms, ZERO script execution)
./scripts/edgedeck-kit validate ~/Library/Application\ Support/EdgeDeck/Extensions/<ext-id>
./scripts/edgedeck-kit validate ~/Library/Application\ Support/EdgeDeck/Skins/<skin-id>/skin.json

# 2. Optional explicit dynamic test run (NEVER runs during validate)
./scripts/edgedeck-kit test-run ~/Library/Application\ Support/EdgeDeck/Extensions/<ext-id> --allow-exec

# 3. Scaffold or pack clean archive (.edgedeckext)
./scripts/edgedeck-kit scaffold <new-id>
./scripts/edgedeck-kit pack ~/Library/Application\ Support/EdgeDeck/Extensions/<ext-id>

# 4. Trigger zero-restart host reload (FSEventStream also auto-detects in ~0.25s)
./scripts/edgedeck-kit reload
# or directly:
open "edgedeck://reload"
```

---

## 5. Non-Negotiable Security & Zero-TCC Invariants

1. **Trust & Re-Trust Gate**: Any 1-byte change in `Extensions/<id>/` immediately blocks execution as `PendingReTrust` until the user re-approves its SHA-256 digest in EdgeDeck.
2. **No Shell Injection**: Never pass config values or params through `sh -c` or `shell=True`; treat config strictly as parsed JSON data and validate targets against explicit allowlists.
3. **Strict Zero-TCC Hygiene**: Never invoke `osascript` `System Events`, private `CGS` APIs, `CGEventTap`, or unprompted scans of `~/Desktop`, `~/Documents`, or `~/Downloads`. Prefer stdlib Python 3 / POSIX tools and allowlisted `x-apple.systempreferences:` deep links.
4. **Clean Process Lifecycle**: Mark scripts `chmod +x`; if spawning background helpers (e.g. `caffeinate`), bind `-w $EDGEDECK_HOST_PID` and redirect stdin/stdout/stderr to `DEVNULL` so the host action pipe closes cleanly.
5. **Archive Safety**: `.edgedeckext` packages must contain no `..`, no absolute paths, no symlinks (`S_IFLNK`), `<= 10 MB` uncompressed, and `<= 128` files.
