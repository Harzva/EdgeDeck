#!/usr/bin/env python3
"""EdgeDeck Official Zero-TCC Agent Active Sessions Radar (manifest v2).

Probes active local sessions/processes for Antigravity, Bot Studio, Codex,
Claude Code, and Kimi Code using Python 3 stdlib ONLY (zero TCC, zero
hardcoded user paths, <400ms execution) and emits `appBadges` so EdgeDeck
can render crisp active session counts on Left Dock app/CLI icons.
"""

from __future__ import annotations

import datetime as dt
import json
import math
import os
import re
import shutil
import subprocess
import sys
import time
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Callable, Iterable

ALL_AGENTS: tuple[str, ...] = ("antigravity", "botstudio", "codex", "claude", "kimi")

DEFAULT_CONFIG: dict[str, Any] = {
    "enabledAgents": list(ALL_AGENTS),
    "activeWindowMinutes": 15,
    "includeIdleAgents": True,
    "queryBotStudioCLI": True,
}

AGENT_SPECS: dict[str, dict[str, Any]] = {
    "antigravity": {
        "displayName": "Antigravity",
        "bundleIds": ["com.google.antigravity"],
        "appNames": ["Antigravity", "Antigravity CLI", "agy"],
        "kindLabel": "桌面 + CLI",
    },
    "botstudio": {
        "displayName": "Bot Studio",
        "bundleIds": ["app.openbot.desktop"],
        "appNames": ["Bot Studio", "OpenBot", "Bot Studio CLI", "botstudio"],
        "kindLabel": "桌面 + CLI",
    },
    "codex": {
        "displayName": "Codex",
        "bundleIds": ["com.openai.codex"],
        "appNames": ["Codex", "Codex CLI", "codex"],
        "kindLabel": "桌面 + CLI",
    },
    "claude": {
        "displayName": "Claude Code",
        "bundleIds": ["com.anthropic.claudefordesktop"],
        "appNames": ["Claude", "Claude Code", "claude"],
        "kindLabel": "桌面 + CLI",
    },
    "kimi": {
        "displayName": "Kimi Code",
        "bundleIds": [],
        "appNames": ["Kimi", "Kimi Code", "kimi"],
        "kindLabel": "桌面 + CLI",
    },
}


@dataclass(frozen=True)
class ProcessEntry:
    pid: int
    comm: str
    args: str


def _now_iso() -> str:
    return dt.datetime.now().astimezone().isoformat(timespec="seconds")


def sanitize_config(raw: Any) -> dict[str, Any]:
    data = raw if isinstance(raw, dict) else {}

    raw_agents = data.get("enabledAgents")
    if isinstance(raw_agents, list):
        seen: set[str] = set()
        agents: list[str] = []
        for item in raw_agents:
            if isinstance(item, str):
                key = item.strip().lower()
                if key in ALL_AGENTS and key not in seen:
                    seen.add(key)
                    agents.append(key)
    else:
        agents = list(ALL_AGENTS)

    raw_win = data.get("activeWindowMinutes", DEFAULT_CONFIG["activeWindowMinutes"])
    window_mins = int(DEFAULT_CONFIG["activeWindowMinutes"])
    if isinstance(raw_win, (int, float)) and not isinstance(raw_win, bool) and math.isfinite(raw_win):
        window_mins = max(2, min(120, int(round(raw_win))))

    include_idle = data.get("includeIdleAgents")
    if not isinstance(include_idle, bool):
        include_idle = bool(DEFAULT_CONFIG["includeIdleAgents"])

    query_botstudio = data.get("queryBotStudioCLI")
    if not isinstance(query_botstudio, bool):
        query_botstudio = bool(DEFAULT_CONFIG["queryBotStudioCLI"])

    return {
        "enabledAgents": agents,
        "activeWindowMinutes": window_mins,
        "includeIdleAgents": include_idle,
        "queryBotStudioCLI": query_botstudio,
    }


def load_config(env: dict[str, str] | None = None) -> dict[str, Any]:
    source = os.environ if env is None else env
    raw_inline = source.get("EDGEDECK_EXT_CONFIG_JSON") or source.get("HARVIS_EXT_CONFIG_JSON")
    if raw_inline:
        try:
            parsed = json.loads(raw_inline)
            return sanitize_config(parsed)
        except (TypeError, json.JSONDecodeError):
            pass

    raw_path = source.get("EDGEDECK_EXT_CONFIG_PATH") or source.get("HARVIS_EXT_CONFIG_PATH")
    if raw_path:
        try:
            content = Path(raw_path).expanduser().read_text(encoding="utf-8")
            parsed = json.loads(content)
            return sanitize_config(parsed)
        except (OSError, TypeError, json.JSONDecodeError):
            pass

    return sanitize_config(DEFAULT_CONFIG)


def sample_processes() -> list[ProcessEntry]:
    try:
        out = subprocess.check_output(
            ["/bin/ps", "-axo", "pid=,comm=,args="],
            text=True,
            stderr=subprocess.DEVNULL,
            timeout=1.5,
        )
    except (OSError, subprocess.SubprocessError):
        return []
    entries: list[ProcessEntry] = []
    for line in out.splitlines():
        stripped = line.strip()
        if not stripped:
            continue
        parts = stripped.split(None, 2)
        if len(parts) < 2:
            continue
        try:
            pid = int(parts[0])
        except ValueError:
            continue
        comm = parts[1]
        args = parts[2] if len(parts) > 2 else comm
        entries.append(ProcessEntry(pid=pid, comm=comm, args=args))
    return entries


def _safe_mtime(path: Path) -> float | None:
    try:
        return path.stat().st_mtime
    except OSError:
        return None


def _is_helper_process(proc: ProcessEntry) -> bool:
    lower = f"{proc.comm} {proc.args}".lower()
    return (
        "helper" in lower
        or "crashpad" in lower
        or "gpu-process" in lower
        or "renderer" in lower
        or "extension-host" in lower
    )



def _scan_recent_files(
    root: Path,
    cutoff_ts: float,
    *,
    suffixes: tuple[str, ...] = (".jsonl", ".json"),
    max_depth: int = 2,
    max_entries: int = 200,
) -> list[tuple[str, float]]:
    """Shallowly finds recently modified session files without following symlinks."""
    if not root.is_dir():
        return []
    hits: list[tuple[str, float]] = []
    queue: list[tuple[Path, int]] = [(root, 0)]
    scanned = 0
    while queue and scanned < max_entries:
        current, depth = queue.pop(0)
        try:
            with os.scandir(current) as it:
                for entry in it:
                    if scanned >= max_entries:
                        break
                    scanned += 1
                    name = entry.name
                    if name.startswith("."):
                        continue
                    try:
                        if entry.is_symlink():
                            continue
                        if entry.is_dir(follow_symlinks=False):
                            if depth + 1 <= max_depth:
                                queue.append((Path(entry.path), depth + 1))
                        elif entry.is_file(follow_symlinks=False):
                            if suffixes and not name.lower().endswith(suffixes):
                                continue
                            mtime = entry.stat(follow_symlinks=False).st_mtime
                            if mtime >= cutoff_ts:
                                hits.append((entry.path, mtime))
                    except OSError:
                        continue
        except OSError:
            continue
    hits.sort(key=lambda item: item[1], reverse=True)
    return hits


def _probe_antigravity(
    processes: Iterable[ProcessEntry],
    home: Path,
    cutoff_ts: float,
) -> dict[str, Any]:
    app_running = False
    cli_count = 0
    for p in processes:
        low_comm = p.comm.lower()
        low_args = p.args.lower()
        if "/applications/antigravity.app/" in low_comm or "/applications/antigravity.app/" in low_args:
            app_running = True
        elif Path(p.comm).name.lower() == "agy" or re.search(r"(^|[ /\t])agy(\s|$)", low_args):
            if not _is_helper_process(p):
                cli_count += 1

    brain_dir = home / ".gemini" / "antigravity" / "brain"
    recent_sessions: list[tuple[str, float]] = []
    if brain_dir.is_dir():
        try:
            with os.scandir(brain_dir) as it:
                for entry in it:
                    if entry.name.startswith(".") or not entry.is_dir(follow_symlinks=False):
                        continue
                    ep = Path(entry.path)
                    mtimes = [_safe_mtime(ep)]
                    transcript = ep / ".system_generated" / "logs" / "transcript.jsonl"
                    mtimes.append(_safe_mtime(transcript))
                    valid_mtimes = [m for m in mtimes if m is not None]
                    if valid_mtimes:
                        latest = max(valid_mtimes)
                        if latest >= cutoff_ts:
                            recent_sessions.append((entry.name[:8], latest))
        except OSError:
            pass
    recent_sessions.sort(key=lambda item: item[1], reverse=True)
    active = max(len(recent_sessions), cli_count)
    return {
        "id": "antigravity",
        "running": app_running or cli_count > 0,
        "activeSessions": active,
        "cliProcesses": cli_count,
        "recentSessionCount": len(recent_sessions),
        "recentLabels": [label for label, _ in recent_sessions[:4]],
        "source": "~/.gemini/antigravity/brain + 进程",
    }


def _default_botstudio_runner(botstudio_bin: str) -> tuple[int, str]:
    try:
        proc = subprocess.run(
            [botstudio_bin, "tasks", "--status", "running", "--limit", "20"],
            capture_output=True,
            text=True,
            timeout=1.8,
        )
        return proc.returncode, f"{proc.stdout}\n{proc.stderr}".strip()
    except (OSError, subprocess.SubprocessError):
        return 1, ""


def _parse_botstudio_running_count(output: str) -> tuple[int, list[str]]:
    if not output:
        return 0, []
    low = output.lower()
    if "桌面端不可达" in output or "error:" in low or "暂无" in output or "no tasks" in low:
        return 0, []
    try:
        parsed = json.loads(output)
        if isinstance(parsed, dict) and isinstance(parsed.get("tasks"), list):
            tasks = parsed["tasks"]
            return len(tasks), [str(t.get("id") or t.get("title") or "")[:18] for t in tasks[:4]]
        if isinstance(parsed, list):
            return len(parsed), [str(t.get("id") or t.get("title") or "")[:18] for t in parsed[:4]]
    except json.JSONDecodeError:
        pass
    ids = re.findall(r"\b(?:task[-_][A-Za-z0-9-]+|[0-9a-f]{8})\b", output)
    if ids:
        return len(dict.fromkeys(ids)), list(dict.fromkeys(ids))[:4]
    lines = [
        ln.strip()
        for ln in output.splitlines()
        if ln.strip() and not ln.strip().startswith(("─", "═", "ID", "任务"))
    ]
    return len(lines), [ln[:24] for ln in lines[:4]]


def _probe_botstudio(
    processes: Iterable[ProcessEntry],
    home: Path,
    query_cli: bool,
    botstudio_runner: Callable[[str], tuple[int, str]] | None = None,
) -> dict[str, Any]:
    app_running = False
    for p in processes:
        low = f"{p.comm} {p.args}".lower()
        if "bot studio.app" in low or "openbot" in low:
            app_running = True
            break

    running_tasks = 0
    labels: list[str] = []
    cli_status = "未运行" if not app_running else "运行中"

    if app_running and query_cli:
        candidate = shutil.which("botstudio")
        if not candidate:
            local_bin = home / ".local" / "bin" / "botstudio"
            if local_bin.is_file() and os.access(local_bin, os.X_OK):
                candidate = str(local_bin)
        if candidate:
            runner = botstudio_runner or _default_botstudio_runner
            rc, out = runner(candidate)
            if rc == 0:
                running_tasks, labels = _parse_botstudio_running_count(out)
                cli_status = f"CLI 就绪 · {running_tasks} 运行中" if running_tasks else "CLI 在线 · 空闲"
            else:
                cli_status = "桌面端未就绪"

    return {
        "id": "botstudio",
        "running": app_running,
        "activeSessions": running_tasks,
        "cliProcesses": 0,
        "recentSessionCount": running_tasks,
        "recentLabels": labels,
        "source": f"Bot Studio ({cli_status})",
    }


def _probe_codex(processes: Iterable[ProcessEntry], home: Path, cutoff_ts: float) -> dict[str, Any]:
    cli_count = 0
    app_running = False
    for p in processes:
        low = f"{p.comm} {p.args}".lower()
        if "codex" not in low:
            continue
        if "/applications/codex.app/" in low:
            app_running = True
        elif (Path(p.comm).name.lower() == "codex" or "codex-cli" in low) and not _is_helper_process(p):
            cli_count += 1

    recent = _scan_recent_files(home / ".codex" / "sessions", cutoff_ts, suffixes=(".jsonl", ".json"), max_depth=3)
    active = max(cli_count, len(recent))
    return {
        "id": "codex",
        "running": app_running or cli_count > 0,
        "activeSessions": active,
        "cliProcesses": cli_count,
        "recentSessionCount": len(recent),
        "recentLabels": [Path(p).stem[:14] for p, _ in recent[:4]],
        "source": "~/.codex/sessions + 进程",
    }



def _probe_claude(processes: Iterable[ProcessEntry], home: Path, cutoff_ts: float) -> dict[str, Any]:
    cli_count = 0
    app_running = False
    for p in processes:
        low = f"{p.comm} {p.args}".lower()
        if "/applications/claude.app/" in low:
            app_running = True
        elif Path(p.comm).name.lower() == "claude" and not _is_helper_process(p):
            cli_count += 1

    recent = _scan_recent_files(home / ".claude" / "projects", cutoff_ts, suffixes=(".jsonl",), max_depth=2)
    active = max(cli_count, len(recent))
    return {
        "id": "claude",
        "running": app_running or cli_count > 0,
        "activeSessions": active,
        "cliProcesses": cli_count,
        "recentSessionCount": len(recent),
        "recentLabels": [Path(p).parent.name[:16] for p, _ in recent[:4]],
        "source": "~/.claude/projects + 进程",
    }


def _probe_kimi(processes: Iterable[ProcessEntry], home: Path, cutoff_ts: float) -> dict[str, Any]:
    cli_count = 0
    app_running = False
    for p in processes:
        low = f"{p.comm} {p.args}".lower()
        if "/applications/kimi.app/" in low:
            app_running = True
        elif Path(p.comm).name.lower() == "kimi" and not _is_helper_process(p):
            cli_count += 1

    recent = (
        _scan_recent_files(home / ".kimi" / "sessions", cutoff_ts, suffixes=(".jsonl", ".json"), max_depth=2)
        + _scan_recent_files(home / ".kimi-code" / "sessions", cutoff_ts, suffixes=(".jsonl", ".json"), max_depth=2)
    )
    active = max(cli_count, len(recent))
    return {
        "id": "kimi",
        "running": app_running or cli_count > 0,
        "activeSessions": active,
        "cliProcesses": cli_count,
        "recentSessionCount": len(recent),
        "recentLabels": [Path(p).stem[:14] for p, _ in recent[:4]],
        "source": "~/.kimi-code/sessions + 进程",
    }


def build_snapshot(
    config: dict[str, Any],
    *,
    home_dir: Path | None = None,
    processes: list[ProcessEntry] | None = None,
    now_ts: float | None = None,
    botstudio_runner: Callable[[str], tuple[int, str]] | None = None,
) -> dict[str, Any]:
    home = (home_dir or Path.home()).expanduser()
    procs = sample_processes() if processes is None else processes
    current_ts = time.time() if now_ts is None else now_ts
    cutoff_ts = current_ts - config["activeWindowMinutes"] * 60.0

    results: list[dict[str, Any]] = []
    for agent_id in config["enabledAgents"]:
        if agent_id == "antigravity":
            probe = _probe_antigravity(procs, home, cutoff_ts)
        elif agent_id == "botstudio":
            probe = _probe_botstudio(procs, home, config["queryBotStudioCLI"], botstudio_runner=botstudio_runner)
        elif agent_id == "codex":
            probe = _probe_codex(procs, home, cutoff_ts)
        elif agent_id == "claude":
            probe = _probe_claude(procs, home, cutoff_ts)
        elif agent_id == "kimi":
            probe = _probe_kimi(procs, home, cutoff_ts)
        else:
            continue

        spec = AGENT_SPECS[agent_id]
        probe["name"] = spec["displayName"]
        probe["bundleIds"] = spec["bundleIds"]
        probe["appNames"] = spec["appNames"]
        probe["kindLabel"] = spec["kindLabel"]
        results.append(probe)

    total_active = sum(r["activeSessions"] for r in results)
    running_agents = sum(1 for r in results if r["running"])

    app_badges: list[dict[str, Any]] = []
    for r in results:
        if r["activeSessions"] <= 0:
            continue
        detail = f"{r['name']} · {r['activeSessions']} 个活跃会话（近 {config['activeWindowMinutes']} 分钟）"
        app_badges.append({
            "appKey": r["id"],
            "bundleIDs": r["bundleIds"],
            "appNames": r["appNames"],
            "activeSessions": r["activeSessions"],
            "label": str(r["activeSessions"]),
            "detail": detail,
            "tone": "ok" if r["running"] else "accent",
        })

    visible_results = [
        r for r in results if config["includeIdleAgents"] or r["activeSessions"] > 0 or r["running"]
    ]
    items = []
    for r in visible_results:
        if r["activeSessions"] > 0:
            detail = f"{r['activeSessions']} 活跃 · {r['source']}"
            row_tone = "ok" if r["running"] else "accent"
        elif r["running"]:
            detail = f"运行中 · 暂无近期会话（{r['source']}）"
            row_tone = "ok"
        else:
            detail = f"未运行 · {r['source']}"
            row_tone = "neutral"
        items.append({
            "id": f"agent-{r['id']}",
            "label": r["name"],
            "detail": detail,
            "tone": row_tone,
        })

    badge = f"{total_active} 活跃会话" if total_active > 0 else ("运行中" if running_agents > 0 else "全部空闲")
    tone = "accent" if total_active > 0 else ("ok" if running_agents > 0 else "neutral")
    summary = (
        f"监控 {len(results)} 个智能体 · {running_agents} 个进程在线 · {total_active} 个近 {config['activeWindowMinutes']} 分钟活跃会话"
    )

    return {
        "badge": badge,
        "tone": tone,
        "summary": summary,
        "metrics": [
            {"label": "活跃会话", "value": str(total_active), "tone": "accent" if total_active > 0 else "neutral"},
            {"label": "在线进程", "value": f"{running_agents}/{len(results)}", "tone": "ok" if running_agents > 0 else "neutral"},
            {"label": "时间窗", "value": f"{config['activeWindowMinutes']}m", "tone": "neutral"},
        ],
        "items": items,
        "appBadges": app_badges,
        "updatedAt": _now_iso(),
        "config": config,
        "state": {
            "agents": results,
            "totalActiveSessions": total_active,
            "runningAgents": running_agents,
        },
    }


def main(argv: list[str] | None = None) -> int:
    args = sys.argv[1:] if argv is None else argv
    cmd = args[0] if args else "status"
    config = load_config()
    if cmd == "status":
        print(json.dumps(build_snapshot(config), ensure_ascii=False))
        return 0
    print(json.dumps({"ok": False, "error": f"Unknown action: {cmd}"}, ensure_ascii=False))
    return 2


if __name__ == "__main__":
    sys.exit(main())
