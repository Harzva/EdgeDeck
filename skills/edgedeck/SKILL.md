---
name: edgedeck
description: >-
  Pin AI-generated deliverables (websites, local HTML workbenches, PPTX/PDF/Markdown reports,
  project folders, macOS apps, CLI tools, or prompt snippets) directly onto EdgeDeck's edge dock
  with zero-copy managed symlinks and full handoff provenance (`sourceAgent`, `sessionID`,
  `projectName`, `projectPath`, `handedOffAt`, `summaryNote`). Discover, read, and change
  settings through AG Set 0.1. Discover EdgeDeck actions, compose and save reusable workflows, and
  record authorized app windows for handoff, and clean saved screen recordings locally.
metadata:
  version: "1.4.0"
---

# `edgedeck` — Universal AI Agent Handoff & Edge Dock Pinning Skill

将任意 AI 智能体生成的成果——本地 HTML 工作台、Web 预览链接、PPTX/PDF/Markdown 报告、工程目录、macOS 应用、CLI 工具或常用片段——一键交付并钉选到 **EdgeDeck** 屏幕边缘甲板，支持零拷贝软链与完整来源回溯（Agent / 会话 ID / 工程目录 / 交付说明）。

Pin deliverables produced by any AI agent (Antigravity, Codex, Claude Code, Bot Studio, Kimi Code, etc.) straight into EdgeDeck's dock store (`~/Library/Application Support/EdgeDeck/pinned-workbenches.json`) using zero-copy symlinks under `PinnedLinks/`.

---

## 本机录屏净屏与停录

在「录屏」面板勾选「录后自动净屏」，或在某条录屏上点「生成净版」。完成后可直接预览。通过「手动裁切」可在原片上拖选保留区域、定位起止点并另存为 MP4。净版保存在原片旁边，后续导出会避开已有文件名。

录本地视频时，可点「读取视频」从视频文件设置录制时长上限。录支持的播放器窗口时，开启「开录自动从头播放」，录制时长选「自动」即可在启动前读取总时长并用固定倒计时停止；手动秒数是硬上限。无法确认归零、开播或自动时长时明确报错，不持续识别片尾，也不无限录制。普通录制仍可选择不限时长并手动停止。

脚本入口为 `python3 scripts/recording-cleanup/run.py SOURCE OUTPUT`。手选时可加 `--crop X,Y,W,H --keep START,END`。坐标为显示方向的源视频像素，原点在左上，时段以秒计。读取最后一行 JSON 的 `status`。只有 `cleaned` 表示已写入输出，`needs_review` 提示需要人工检查。输出路径须为新的 MP4 路径。该流程在本机运行，读取时长、画面识别、转码和导出均消耗 0 个大模型 token。

## Discover actions and compose workflows

Call `edgedeck_actions_catalog` to discover available actions and their input and output schemas. Use `edgedeck_actions_invoke` with `action` and `args` for an individual action. Recording, pinning, and settings use the same action catalog. Recording requires the existing per-app grant.

Save a reusable plan with `edgedeck_workflow_save`. This example records a granted window, waits for the saved file, and hands the returned path to a separate pin action.

```json
{
  "workflow": {
    "workflowId": "record-and-pin",
    "title": "Record a window and pin the file",
    "mode": "dynamic",
    "inputs": {"app": "io.example.player", "seconds": 10, "side": "left"},
    "steps": [
      {"id": "record", "action": "recording.start", "args": {
        "bundleId": {"$input": "app"},
        "durationSeconds": {"$input": "seconds"}
      }},
      {"id": "saved", "action": "recording.wait", "fixed": true, "args": {
        "recordingId": {"$step": "record", "path": "recordingId"},
        "timeoutSeconds": 120
      }},
      {"id": "deliver", "action": "dock.pin", "args": {
        "filePath": {"$step": "saved", "path": "videoPath"},
        "side": {"$input": "side"}
      }}
    ]
  }
}
```

- Use `edgedeck_workflow_run` with `workflowId` and a caller-generated UUID `requestId`. Set `overrides` to change inputs for this run, such as `{"seconds":20}`. Repeat a timed-out submission with the same `requestId`.
- Use `edgedeck_workflow_status` with the returned `runId` to inspect the step receipts. Report completed output only after EdgeDeck confirms it.
- Use `edgedeck_workflow_list` and `edgedeck_workflow_get` to find a saved flow. To replace a step in a dynamic flow, fetch it, edit its non-fixed step, and pass the returned `revision` as `expectedRevision` when saving.
- Use `mode: "static"` to preserve the full definition and its default inputs. A fixed step in a dynamic workflow preserves its action and argument mapping. A running execution uses the definition it started with.

CLI operation names are `actions.catalog`, `actions.invoke`, `workflow.save`, `workflow.list`, `workflow.get`, `workflow.run`, and `workflow.status`.

## Modify EdgeDeck settings with AG Set

Use the running EdgeDeck app as the authority for setting names, allowed values and confirmation requirements. Call `ag_set_catalog` or use the local command below to discover available settings. The app target is `{"appId":"edgedeck","scope":"app"}`.

1. Call `ag_set_read` for each requested setting and retain the returned `snapshot.revision`.
2. Call `ag_set_propose` with the target, setting ID, revision and requested value. Every operation takes `protocolVersion: "0.1"`.
3. Apply a `ready` proposal using its original `proposalId`. Use `ag_set_status` with the same ID after a timeout. If the setting changed, read it again before proposing a new value.
4. Report what EdgeDeck returned for each setting. A committed value may be effective, pending, or waiting for a restart. Permission statuses are read-only and macOS authorization is completed in EdgeDeck's permission interface.

For a local command-line caller, select a client name for which the user granted access. The bundled command also exposes the same five tools over stdio MCP.

```sh
edgedeck_skill="$HOME/Library/Application Support/EdgeDeck/AgentSkills/current"
python3 -B "$edgedeck_skill/scripts/edgedeck-ag-set.py" --client edgedeck-bot call catalog '{"protocolVersion":"0.1"}'
```

See [EdgeDeck Bot setup](agents/bot-studio.md) for the desktop Bot profile, MCP configuration, and one-time user authorization. Applications and other agents can use the same MCP tools with a separate local grant.

## Record an open window

EdgeDeck needs macOS Screen Recording permission. The owner grants the client recording access to specific app bundle IDs once from a trusted terminal. A settings grant alone does not allow recording. Use the same client name for the MCP session and the grant.

```sh
edgedeck_skill="$HOME/Library/Application Support/EdgeDeck/AgentSkills/current"
python3 -B "$edgedeck_skill/scripts/edgedeck-ag-set.py" grant edgedeck-bot --record-app io.example.player
```

- Call `edgedeck_recording_list_windows` with the authorized `bundleId` to resolve a window. Use a visible window and keep its returned `windowId` when several are available.
- Call `edgedeck_recording_start` with a caller-generated UUID `requestId`, the `bundleId`, the optional `windowId`, and a duration between 1 and 3600 seconds. An optional `crop` uses `x`, `y`, `width`, and `height` in points relative to the window's top-left. Set `capturesSystemAudio` to `true` to include audio from the granted app. Set `pinSide` to `left`, `right`, or `top` to pin the saved video.
- Keep the returned `recordingId`. Call `edgedeck_recording_status` with it to obtain progress and the final local file. The duration stops the recording automatically. Call `edgedeck_recording_stop` with the same ID to finish earlier.
- Repeat a timed-out start with the same `requestId` and arguments. Check status after a timed-out stop. Wait for a completed receipt before handing off the video.

The equivalent CLI uses the operation names `recording.list_windows`, `recording.start`, `recording.status`, and `recording.stop`.

## Enable updates from the app

Use the checkout installer or an existing `edgedeck-pin` to link the official skill to the app-managed location. Pick the agent host you use. On its next normal launch, EdgeDeck publishes the skill bundled with the app. Later app upgrades refresh the same entry automatically. Agents that cache skill text load the refreshed instructions on their next session.

```sh
edgedeck-pin install-skill --managed --target codex
# Or link to the Skills folder of a dedicated local executor:
edgedeck-pin install-skill --managed --skill-dir "/absolute/path/to/executor/skills"
```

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

# 8) Enable app-managed updates for a local agent and install ~/.local/bin/edgedeck-pin
python3 -B scripts/edgedeck-handoff.py install-skill --managed --target codex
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
