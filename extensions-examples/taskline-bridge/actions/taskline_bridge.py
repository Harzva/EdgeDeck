#!/usr/bin/env python3
"""Zero-dependency EdgeDeck / HarvisBar bridge extension for Taskline.app.

Safely reads ~/Library/Application Support/Taskline/tasks.json & agents.json,
redacts accidental secret tokens in previews, honors Taskline's corrupt-file
fuse, and optionally appends schema-compliant TaskCards atomically.
"""

from __future__ import annotations

import datetime as dt
import json
import os
import re
import subprocess
import sys
import tempfile
import time
import urllib.parse
import uuid
from pathlib import Path
from typing import Any

# Swift JSONEncoder default Date epoch: 2001-01-01T00:00:00Z
APPLE_EPOCH_OFFSET = 978307200.0
VALID_STATES = ("待办", "进行中", "完成")

KNOWN_APP_TARGETS: dict[str, dict[str, str]] = {
    "codex": {"bundleID": "com.openai.codex", "name": "Codex"},
    "workbuddy": {"bundleID": "com.tencent.workbuddy.mac", "name": "WorkBuddy"},
}

SECRET_PATTERNS: list[tuple[re.Pattern[str], str]] = [
    (re.compile(r"\b(sk-[A-Za-z0-9_-]{12,}|sk-proj-[A-Za-z0-9_-]{12,})"), "[REDACTED_KEY]"),
    (re.compile(r"\b(ghp_[A-Za-z0-9]{16,}|gho_[A-Za-z0-9]{16,}|github_pat_[A-Za-z0-9_]{16,})"), "[REDACTED_TOKEN]"),
    (re.compile(r"\b(AIza[0-9A-Za-z_-]{20,}|xox[baprs]-[0-9A-Za-z-]{12,}|AKIA[0-9A-Z]{16})"), "[REDACTED_KEY]"),
    (re.compile(r"(?i)(bearer\s+)[A-Za-z0-9._-]{16,}"), r"\1[REDACTED]"),
    (re.compile(r"(?i)\b(api[_-]?key|token|secret|password)\s*[:=]\s*['\"]?[A-Za-z0-9._/+=-]{10,}['\"]?"), r"\1=[REDACTED]"),
]


def redact_secrets(text: str) -> str:
    masked = text
    for pattern, repl in SECRET_PATTERNS:
        masked = pattern.sub(repl, masked)
    return masked


def shorten_home(path_str: str, home: Path | None = None) -> str:
    home_str = str(home or Path.home())
    if path_str == home_str:
        return "~"
    if path_str.startswith(home_str + "/"):
        return "~" + path_str[len(home_str):]
    return path_str


def load_params() -> dict[str, Any]:
    raw = os.environ.get("EDGEDECK_EXT_PARAMS_JSON") or os.environ.get("HARVIS_EXT_PARAMS_JSON") or "{}"
    try:
        parsed = json.loads(raw)
        return parsed if isinstance(parsed, dict) else {}
    except json.JSONDecodeError:
        return {}


def resolve_data_dir() -> Path:
    override = os.environ.get("TASKLINE_DATA_DIR", "").strip()
    if override:
        return Path(override).expanduser()
    return Path.home() / "Library" / "Application Support" / "Taskline"


def resolve_tasks_path(data_dir: Path) -> Path:
    override = os.environ.get("TASKLINE_TASKS_FILE", "").strip()
    return Path(override).expanduser() if override else data_dir / "tasks.json"


def resolve_agents_path(data_dir: Path) -> Path:
    override = os.environ.get("TASKLINE_AGENTS_FILE", "").strip()
    return Path(override).expanduser() if override else data_dir / "agents.json"


def find_taskline_app() -> Path | None:
    override = os.environ.get("TASKLINE_APP_PATH", "").strip()
    if override:
        p = Path(override).expanduser()
        return p if p.exists() else None
    candidates = [
        Path.home() / "Applications" / "Taskline.app",
        Path("/Applications/Taskline.app"),
    ]
    for candidate in candidates:
        if candidate.exists():
            return candidate
    return None


def parse_created_timestamp(raw: Any) -> tuple[float, str]:
    """Parse Swift Apple Reference Date float (or ISO-8601 fallback) into Unix ts & ISO."""
    if isinstance(raw, (int, float)):
        unix_ts = float(raw) + APPLE_EPOCH_OFFSET
        try:
            iso = dt.datetime.fromtimestamp(unix_ts, tz=dt.timezone.utc).astimezone().isoformat(timespec="seconds")
            return unix_ts, iso
        except (OSError, OverflowError, ValueError):
            return 0.0, ""
    if isinstance(raw, str) and raw.strip():
        try:
            parsed = dt.datetime.fromisoformat(raw.replace("Z", "+00:00"))
            return parsed.timestamp(), parsed.astimezone().isoformat(timespec="seconds")
        except ValueError:
            return 0.0, ""
    return 0.0, ""


def is_valid_task_record(item: Any) -> bool:
    if not isinstance(item, dict):
        return False
    if not isinstance(item.get("id"), str) or not item["id"].strip():
        return False
    if not isinstance(item.get("text"), str) or not isinstance(item.get("state"), str):
        return False
    if not isinstance(item.get("thread"), str):
        return False
    if "created" not in item or not isinstance(item["created"], (int, float, str)):
        return False
    if "agent" in item and item["agent"] is not None:
        if not isinstance(item["agent"], str) or not item["agent"].strip():
            return False
    if "resources" in item and item["resources"] is not None:
        if not isinstance(item["resources"], list):
            return False
        for res in item["resources"]:
            if not isinstance(res, dict):
                return False
            if res.get("kind") not in ("file", "web") or not isinstance(res.get("location"), str):
                return False
    return True


def load_tasks_store(tasks_path: Path) -> tuple[str, list[dict[str, Any]], str | None]:
    """Return (status: ok|missing|corrupt, raw_tasks, error_message)."""
    if not tasks_path.exists():
        return "missing", [], None
    try:
        raw_text = tasks_path.read_text(encoding="utf-8")
        data = json.loads(raw_text)
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as exc:
        return "corrupt", [], f"tasks.json 读取失败（已熔断保护，禁止写入）：{exc}"
    if not isinstance(data, list) or not all(is_valid_task_record(x) for x in data):
        return "corrupt", [], "tasks.json 结构不合法（已熔断保护，禁止写入）。"
    return "ok", data, None


def load_agents_store(agents_path: Path) -> tuple[str, list[dict[str, Any]], str | None]:
    """Return (status: ok|default|corrupt, agents_list, error_message)."""
    builtin_codex = {
        "name": "Codex",
        "command": f"{Path.home()}/.local/bin/codex exec --sandbox read-only --skip-git-repo-check -C {{dir}} -- {{prompt}}",
        "isBuiltin": True,
    }
    if not agents_path.exists():
        return "default", [builtin_codex], None
    try:
        raw_text = agents_path.read_text(encoding="utf-8")
        data = json.loads(raw_text)
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as exc:
        return "corrupt", [builtin_codex], f"agents.json 读取失败（已熔断保护）：{exc}"
    if not isinstance(data, list):
        return "corrupt", [builtin_codex], "agents.json 结构不合法（已熔断保护）。"
    parsed: list[dict[str, Any]] = []
    for entry in data:
        if not isinstance(entry, dict):
            return "corrupt", [builtin_codex], "agents.json 含非对象条目（已熔断保护）。"
        name = str(entry.get("name") or "").strip()
        cmd = str(entry.get("command") or "").strip()
        if not name or not cmd or "{prompt}" not in cmd or "\n" in name or "\n" in cmd:
            return "corrupt", [builtin_codex], "agents.json 条目不符合 AgentSpec 契约（已熔断保护）。"
        parsed.append({"name": name, "command": cmd, "isBuiltin": False})
    if not parsed:
        return "default", [builtin_codex], None
    return "ok", parsed, None


def sanitize_resource(res: dict[str, Any]) -> dict[str, Any]:
    kind = res.get("kind", "file")
    loc = str(res.get("location") or "")
    if kind == "file":
        p = Path(loc)
        ext = p.suffix.lstrip(".").upper() if p.suffix else "本地文件"
        return {
            "kind": "file",
            "displayName": p.name or loc,
            "locationShort": redact_secrets(shorten_home(loc)),
            "exists": p.exists(),
            "typeLabel": ext,
        }
    parsed = urllib.parse.urlparse(loc)
    return {
        "kind": "web",
        "displayName": parsed.netloc or redact_secrets(loc),
        "locationShort": redact_secrets(loc),
        "exists": True,
        "typeLabel": "网址",
    }


def sanitize_task(raw: dict[str, Any]) -> dict[str, Any]:
    unix_ts, created_iso = parse_created_timestamp(raw.get("created"))
    resources = [sanitize_resource(r) for r in (raw.get("resources") or [])]
    body = redact_secrets(str(raw.get("text") or "").strip())
    first_line = body.splitlines()[0].strip() if body else ""
    title = first_line or (resources[0]["displayName"] if resources else "空任务")
    if len(title) > 72:
        title = title[:71] + "…"
    preview = body if len(body) <= 220 else body[:219] + "…"
    target_app = raw.get("targetApp") if isinstance(raw.get("targetApp"), dict) else None
    agent = str(raw.get("agent") or "").strip() or None
    return {
        "id": str(raw.get("id") or ""),
        "title": title,
        "preview": preview,
        "state": str(raw.get("state") or "待办"),
        "createdTimestamp": unix_ts,
        "createdISO": created_iso,
        "agent": agent,
        "targetAppName": str(target_app.get("name")) if target_app and target_app.get("name") else None,
        "targetBundleID": str(target_app.get("bundleID")) if target_app and target_app.get("bundleID") else None,
        "hasThread": bool(str(raw.get("thread") or "").strip()),
        "resourceCount": len(resources),
        "resources": resources,
    }


def sanitize_agent(raw: dict[str, Any]) -> dict[str, Any]:
    cmd = str(raw.get("command") or "")
    tokens = cmd.split()
    exe_name = Path(tokens[0]).name if tokens else ""
    preview = redact_secrets(shorten_home(cmd))
    if len(preview) > 96:
        preview = preview[:95] + "…"
    return {
        "name": str(raw.get("name") or ""),
        "executable": exe_name,
        "commandPreview": preview,
        "isBuiltin": bool(raw.get("isBuiltin")),
        "hasPromptPlaceholder": "{prompt}" in cmd,
    }


def build_snapshot(data_dir: Path | None = None) -> dict[str, Any]:
    root = data_dir or resolve_data_dir()
    tasks_path = resolve_tasks_path(root)
    agents_path = resolve_agents_path(root)
    tasks_status, raw_tasks, tasks_err = load_tasks_store(tasks_path)
    agents_status, raw_agents, agents_err = load_agents_store(agents_path)
    warnings = [msg for msg in (tasks_err, agents_err) if msg]

    sanitized_tasks = [sanitize_task(t) for t in raw_tasks]
    sanitized_tasks.sort(key=lambda x: x["createdTimestamp"], reverse=True)
    sanitized_agents = [sanitize_agent(a) for a in raw_agents]

    todo = sum(1 for t in sanitized_tasks if t["state"] == "待办")
    in_progress = sum(1 for t in sanitized_tasks if t["state"] == "进行中")
    done = sum(1 for t in sanitized_tasks if t["state"] == "完成")
    with_res = sum(1 for t in sanitized_tasks if t["resourceCount"] > 0)
    agent_cards = sum(1 for t in sanitized_tasks if t["agent"])
    app_path = find_taskline_app()
    now_iso = dt.datetime.now().astimezone().isoformat(timespec="seconds")

    return {
        "ok": True,
        "updatedAt": now_iso,
        "dataDir": shorten_home(str(root)),
        "tasklineInstalled": app_path is not None,
        "tasklineAppPath": shorten_home(str(app_path)) if app_path else None,
        "tasksStatus": tasks_status,
        "agentsStatus": agents_status,
        "warnings": warnings,
        "counts": {
            "total": len(sanitized_tasks),
            "todo": todo,
            "inProgress": in_progress,
            "done": done,
            "withResources": with_res,
            "agentCards": agent_cards,
        },
        "agents": sanitized_agents,
        "tasks": sanitized_tasks,
    }


def cmd_popover_summary(data_dir: Path | None = None) -> dict[str, Any]:
    snap = build_snapshot(data_dir)
    c = snap["counts"]
    if snap["tasksStatus"] == "corrupt" or snap["agentsStatus"] == "corrupt":
        badge, tone = "熔断保护", "warning"
        summary = snap["warnings"][0]
    elif snap["tasksStatus"] == "missing":
        badge, tone = "未初始化", "muted"
        summary = "尚未检测到 Taskline tasks.json；挂入首条任务或打开 Taskline 后自动同步。"
    else:
        active = c["todo"] + c["inProgress"]
        badge = f"{active} 待处理" if active > 0 else "已清空"
        tone = "ok" if active > 0 else "muted"
        summary = f"待办 {c['todo']} · 进行中 {c['inProgress']} · 完成 {c['done']} · 已挂 Agent {len(snap['agents'])} 个"

    active_tasks = [t for t in snap["tasks"] if t["state"] != "完成"][:5]
    rows = []
    for task in active_tasks:
        detail_parts = []
        if task["agent"]:
            detail_parts.append(task["agent"])
        elif task["targetAppName"]:
            detail_parts.append(task["targetAppName"])
        if task["resourceCount"] > 0:
            detail_parts.append(f"{task['resourceCount']}附件")
        detail_parts.append(task["state"])
        rows.append({
            "id": task["id"],
            "label": task["title"],
            "detail": " · ".join(detail_parts),
            "tone": "ok" if task["state"] == "进行中" else "muted",
            "action": "open-taskline",
        })

    return {
        "badge": badge,
        "tone": tone,
        "summary": summary,
        "metrics": [
            {"label": "待办", "value": str(c["todo"]), "tone": "ok" if c["todo"] > 0 else None},
            {"label": "进行中", "value": str(c["inProgress"])},
            {"label": "附件卡", "value": str(c["withResources"])},
            {"label": "Agents", "value": str(len(snap["agents"]))},
        ],
        "items": rows,
        "updatedAt": snap["updatedAt"],
    }


def detect_resource(text: str) -> dict[str, str] | None:
    trimmed = text.strip()
    if "\n" in trimmed or "\r" in trimmed or "\0" in trimmed:
        return None
    if trimmed.startswith("~/"):
        expanded = str(Path(trimmed).expanduser().resolve())
        return {"kind": "file", "location": expanded} if Path(expanded).exists() else None
    if trimmed.startswith("/"):
        norm = os.path.normpath(trimmed)
        return {"kind": "file", "location": norm} if Path(norm).exists() else None
    parsed = urllib.parse.urlparse(trimmed)
    if parsed.scheme.lower() in ("http", "https") and parsed.netloc and not parsed.username and not parsed.password:
        return {"kind": "web", "location": trimmed}
    return None


def cmd_add_task(params: dict[str, Any], data_dir: Path | None = None) -> dict[str, Any]:
    raw_text = str(params.get("text") or "").strip()
    if not raw_text:
        return {"ok": False, "error": "任务内容不能为空。"}
    root = data_dir or resolve_data_dir()
    tasks_path = resolve_tasks_path(root)
    status, existing, err = load_tasks_store(tasks_path)
    if status == "corrupt":
        return {"ok": False, "error": err or "tasks.json 已损坏，已熔断拒绝写入。"}

    resource = detect_resource(raw_text)
    card: dict[str, Any] = {
        "created": round(time.time() - APPLE_EPOCH_OFFSET, 6),
        "id": str(uuid.uuid4()).upper(),
        "resources": [resource] if resource else [],
        "state": "待办",
        "text": "" if resource else raw_text,
        "thread": "",
    }
    target_key = str(params.get("target") or "").strip().lower()
    if target_key in KNOWN_APP_TARGETS:
        card["targetApp"] = dict(KNOWN_APP_TARGETS[target_key])

    updated = existing + [card]
    root.mkdir(parents=True, exist_ok=True)
    serialized = json.dumps(updated, ensure_ascii=False, indent=2, sort_keys=True) + "\n"
    fd, tmp_name = tempfile.mkstemp(prefix=".tasks-", suffix=".tmp", dir=str(root))
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(serialized)
        os.replace(tmp_name, tasks_path)
    except OSError as exc:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        return {"ok": False, "error": f"原子写入失败：{exc}"}

    return {"ok": True, "message": "已安全挂入 Taskline 晾衣绳。", "task": sanitize_task(card)}


def cmd_open_taskline() -> dict[str, Any]:
    app_path = find_taskline_app()
    if app_path is None:
        return {"ok": False, "installed": False, "message": "未找到 Taskline.app（请检查 ~/Applications 或 /Applications）。"}
    if os.environ.get("TASKLINE_DRY_RUN") == "1":
        return {"ok": True, "installed": True, "dryRun": True, "appPath": shorten_home(str(app_path)), "message": "已定位 Taskline.app（dry-run）"}
    try:
        proc = subprocess.run(["/usr/bin/open", "-a", str(app_path)], capture_output=True, text=True, timeout=6)
    except (OSError, subprocess.SubprocessError) as exc:
        return {"ok": False, "installed": True, "message": f"拉起 Taskline 失败：{exc}"}
    if proc.returncode != 0:
        return {"ok": False, "installed": True, "message": (proc.stderr or f"exit {proc.returncode}").strip()}
    return {"ok": True, "installed": True, "appPath": shorten_home(str(app_path)), "message": "已唤起 Taskline 晾衣绳。"}


def main(argv: list[str] | None = None) -> int:
    args = sys.argv[1:] if argv is None else argv
    mode = args[0] if args else "popover-summary"
    if mode == "popover-summary":
        result = cmd_popover_summary()
    elif mode == "full-snapshot":
        result = build_snapshot()
    elif mode == "add-task":
        result = cmd_add_task(load_params())
    elif mode == "open-taskline":
        result = cmd_open_taskline()
    else:
        print(json.dumps({"ok": False, "error": f"Unknown mode: {mode}"}, ensure_ascii=False))
        return 2
    print(json.dumps(result, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
