---
name: edgedeck
description: >-
  Pin AI-generated deliverables (websites, local HTML workbenches, PPTX/PDF/Markdown reports,
  project folders, macOS apps, CLI tools, or prompt snippets) directly onto EdgeDeck's edge dock
  with zero-copy managed symlinks and full handoff provenance (`sourceAgent`, `sessionID`,
  `projectName`, `projectPath`, `handedOffAt`, `summaryNote`). Use whenever an AI agent finishes
  generating a deliverable or wants to hand off a live preview, file, or workspace to the user.
metadata:
  version: "1.0.0"
---

# `edgedeck` — Universal AI Agent Handoff & Edge Dock Pinning Skill

将任意 AI 智能体生成的成果——本地 HTML 工作台、Web 预览链接、PPTX/PDF/Markdown 报告、工程目录、macOS 应用、CLI 工具或常用片段——一键交付并钉选到 **EdgeDeck** 屏幕边缘甲板，支持零拷贝软链与完整来源回溯（Agent / 会话 ID / 工程目录 / 交付说明）。

Pin deliverables produced by any AI agent (Antigravity, Codex, Claude Code, Bot Studio, Kimi Code, etc.) straight into EdgeDeck's dock store (`~/Library/Application Support/EdgeDeck/pinned-workbenches.json`) using zero-copy symlinks under `PinnedLinks/`.

---

## 1. When to Use

Call `edgedeck-pin` (or `python3 -B scripts/edgedeck-handoff.py`) right after generating or locating a user-facing deliverable:

- **Websites & local dev servers**: `https://...`, `http://localhost:3000`, `http://127.0.0.1:8080`
- **Local HTML workbenches / reports**: `~/Projects/acme-app/dist/index.html`, `./workbench.html`
- **Documents & slides**: `~/Reports/Q4-review.pptx`, `./architecture.pdf`, `./summary.md`
- **Project folders**: `~/Projects/acme-app` (use `--kind folder` to force a folder link even if `index.html` exists inside)
- **macOS Apps & CLI agents**: `/Applications/Visual Studio Code.app`, `~/.local/bin/my-tool`
- **Reusable text snippets**: prompt templates, commands, or status notes (`--kind text`)

---

## 2. Quick Command Reference

```sh
# 1) Pin a generated local HTML workbench with handoff context
edgedeck-pin pin ./dist/workbench.html \
  --title "Q4 Analytics Workbench" \
  --side left \
  --note "Generated interactive charts and CSV export panel"

# 2) Pin a live local preview URL or HTTPS site
edgedeck-pin pin "http://localhost:3000" \
  --title "Docs Preview" \
  --side right \
  --width 920 \
  --note "Dev server started for live review"

# 3) Pin a generated PPTX / PDF / report (zero-copy symlink under PinnedLinks/)
edgedeck-pin pin ./deliverables/release-deck.pptx \
  --title "Release Deck" \
  --note "12-slide product launch presentation"

# 4) Pin a project folder explicitly as a folder link
edgedeck-pin pin ./my-project --kind folder --title "My Project"

# 5) Pin a reusable text snippet
edgedeck-pin pin "git status --short" --kind text --title "Quick Git Status" --group snippet

# 6) Inspect pinned items (human-readable or JSON)
edgedeck-pin list --side left
edgedeck-pin list --json

# 7) Unpin by UUID or target path/URL (also cleans up its managed symlink)
edgedeck-pin unpin ./deliverables/release-deck.pptx
edgedeck-pin unpin <ITEM-UUID>

# 8) Install this skill into local agent skill directories & install ~/.local/bin/edgedeck-pin
PYTHONDONTWRITEBYTECODE=1 python3 -B scripts/edgedeck-handoff.py install-skill --target all
```

---

## 3. Auto-Classification & Zero-Copy Symlinks

`edgedeck-handoff.py` matches `EdgePinnedDockStore.swift` 1:1:

| Input | `--kind auto` Classification | Managed Artifact |
|---|---|---|
| `https://...` or `http://localhost:...` / private LAN | `webURL` | `faviconURLString` derived from origin; insecure remote `http://` rejected |
| `.webloc` file | `webURL` | Extracts plist `URL` safely |
| `.html` / `.htm` file | `localHTML` | Sets `readAccessDirectory` to parent folder |
| Directory containing `index.html` / `index.htm` | `localHTML` (or `folderLink` with `--kind folder`) | Scopes `readAccessDirectory` to directory |
| `.app` bundle directory | `application` | Canonical realpath |
| Regular file (`.pptx`, `.pdf`, `.md`, etc.) | `fileLink` | Zero-copy symlink `<store>/PinnedLinks/<uuid-lower>-<sanitized-leaf>` |
| Directory without `index.html` (or `--kind folder`) | `folderLink` | Zero-copy symlink `<store>/PinnedLinks/<uuid-lower>-<sanitized-leaf>` |
| Executable with `--kind cli` | `cliAgent` | Verified executable path, `groupTag: "cli-agent"` |
| Plain text (or `--kind text`) | `textSnippet` | Trimmed text payload |

---

## 4. Automatic Handoff Provenance & Deduplication

Every `pin` attaches a `handoff` metadata block:

```json
{
  "sourceAgent": "Antigravity",
  "sessionID": "session-uuid-or-thread-id",
  "projectName": "my-project",
  "projectPath": "/path/to/my-project",
  "handedOffAt": "2026-12-06T20:00:00Z",
  "summaryNote": "Generated interactive Q4 report"
}
```

- **`sourceAgent`**: Resolved from `--agent`, `EDGEDECK_SOURCE_AGENT`, or environment hints (`AGY_CONVERSATION_ID` → `Antigravity`, `CODEX_THREAD_ID` → `Codex`, `CLAUDE_SESSION_ID` → `Claude Code`, `OPENBOT_TASK_ID` → `Bot Studio`, fallback `AI Agent`).
- **`sessionID`**: Resolved from `--session` or `AGY_CONVERSATION_ID` / `CODEX_THREAD_ID` / `CLAUDE_SESSION_ID` / `OPENBOT_TASK_ID` / `EDGEDECK_SESSION_ID`.
- **`projectName` / `projectPath`**: Resolved from `--project` or by walking up the current working directory to the nearest `.git` root.
- **Deduplication**: Items are deduplicated by `(side, kind, canonical_target)`. Re-pinning updates `title` (when provided), `groupTag`, and `handoff` while preserving the original `id`, `createdAt`, and `copyCount`.
- **Atomic Persistence**: Writes via a temporary file inside `--store-dir`, `fsync`, `0o600` permissions, and `os.replace`. No temporary files or `__pycache__` bytecode are ever written inside the skill directory.
