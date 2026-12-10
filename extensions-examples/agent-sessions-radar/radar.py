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


_CODEX_DAEMON_TOKENS = frozenset({"app-server", "exec-server", "mcp-server"})


def _is_codex_internal_daemon(proc: ProcessEntry) -> bool:
    if Path(proc.comm).name.lower() == "codex-code-mode-host":
        return True
    low = f"{proc.comm} {proc.args}".lower()
    if "codex-code-mode-host" in low:
        return True
    return any(tok in _CODEX_DAEMON_TOKENS for tok in proc.args.lower().split())


def _probe_codex(processes: Iterable[ProcessEntry], home: Path, cutoff_ts: float) -> dict[str, Any]:
    cli_count = 0
    app_running = False
    for p in processes:
        low = f"{p.comm} {p.args}".lower()
        if "codex" not in low:
            continue
        if "/applications/codex.app/" in low or "/applications/chatgpt.app/" in low:
            app_running = True
            continue
        if ".app/contents/" in low:
            if "codex.app/contents/" in low or "chatgpt.app/contents/" in low:
                app_running = True
            continue
        if (
            (Path(p.comm).name.lower() == "codex" or "codex-cli" in low)
            and not _is_helper_process(p)
            and not _is_codex_internal_daemon(p)
        ):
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
    quotas = _build_ai_quotas(home, current_ts)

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
        "quotas": quotas,
        "updatedAt": _now_iso(),
        "config": config,
        "state": {
            "agents": results,
            "totalActiveSessions": total_active,
            "runningAgents": running_agents,
        },
    }


def _clamp_pct(val: Any) -> float | None:
    if isinstance(val, (int, float)) and not isinstance(val, bool) and math.isfinite(val):
        return round(max(0.0, min(100.0, float(val))), 1)
    return None


def _format_reset_delta(seconds_left: float) -> str:
    sec = max(0, int(round(seconds_left)))
    if sec <= 0:
        return "即将重置"
    hours = sec // 3600
    mins = (sec % 3600) // 60
    if hours >= 24:
        days = hours // 24
        rem_h = hours % 24
        return f"{days}d {rem_h}h 后"
    if hours > 0:
        return f"{hours}h {mins}m 后"
    return f"{mins}m 后"


def _read_local_quota_json(paths: list[Path]) -> dict[str, Any] | None:
    """Reads optional local quota summary JSON (never touches auth/token files)."""
    for p in paths:
        try:
            if not p.is_file() or p.is_symlink():
                continue
            raw = json.loads(p.read_text(encoding="utf-8"))
            if isinstance(raw, dict):
                return raw
        except (OSError, json.JSONDecodeError):
            continue
    return None


def _extract_codex_jsonl_rate_limits(codex_sessions_root: Path, now_ts: float) -> dict[str, Any] | None:
    """Scans the newest Codex session .jsonl tail (<=16 KB) for `rate_limits` telemetry."""
    recent = _scan_recent_files(
        codex_sessions_root,
        now_ts - 7 * 86400.0,
        suffixes=(".jsonl",),
        max_depth=3,
        max_entries=120,
    )
    for file_path_str, _mtime in recent[:4]:
        p = Path(file_path_str)
        try:
            size = p.stat().st_size
            with p.open("rb") as fh:
                if size > 16384:
                    fh.seek(size - 16384)
                chunk = fh.read().decode("utf-8", errors="ignore")
        except OSError:
            continue
        lines = [ln.strip() for ln in chunk.splitlines() if ln.strip() and "rate_limits" in ln]
        for ln in reversed(lines):
            try:
                obj = json.loads(ln)
            except json.JSONDecodeError:
                continue
            payload = obj.get("payload") if isinstance(obj, dict) else None
            rl = (
                (payload.get("rate_limits") if isinstance(payload, dict) else None)
                or (obj.get("rate_limits") if isinstance(obj, dict) else None)
            )
            if not isinstance(rl, dict):
                continue
            primary = rl.get("primary") if isinstance(rl.get("primary"), dict) else {}
            secondary = rl.get("secondary") if isinstance(rl.get("secondary"), dict) else {}
            used_5h = _clamp_pct(primary.get("used_percent"))
            used_week = _clamp_pct(secondary.get("used_percent"))
            if used_5h is None and used_week is None:
                continue
            resets_label = "—"
            resets_in = primary.get("resets_in_seconds")
            resets_at = primary.get("resets_at")
            if isinstance(resets_in, (int, float)) and not isinstance(resets_in, bool):
                resets_label = _format_reset_delta(float(resets_in))
            elif isinstance(resets_at, (int, float)) and not isinstance(resets_at, bool):
                resets_label = _format_reset_delta(float(resets_at) - now_ts)
            elif isinstance(resets_at, str) and resets_at.strip():
                resets_label = resets_at.strip()[:24]
            primary_pct = used_5h if used_5h is not None else used_week
            return {
                "usedPercent": primary_pct,
                "fiveHourLimit": f"{int(round(used_5h))}% 已用" if used_5h is not None else "—",
                "weeklyLimit": f"{int(round(used_week))}% 已用" if used_week is not None else "—",
                "resetsAt": resets_label,
                "statusLabel": "本地账本",
            }
    return None


def _build_provider_quota_entry(
    *,
    provider_id: str,
    name: str,
    tone: str,
    bundle_id: str,
    quota_files: list[Path],
    sessions_5h: int,
    sessions_7d: int,
    extra_probe: dict[str, Any] | None = None,
) -> dict[str, Any]:
    explicit = _read_local_quota_json(quota_files)
    source_data = explicit if explicit is not None else extra_probe

    used_pct: float | None = None
    rem_pct: float | None = None
    five_h = f"本地 {sessions_5h} 会话" if sessions_5h > 0 else "—"
    weekly = f"本地 {sessions_7d} 会话" if sessions_7d > 0 else "—"
    resets = "—"
    updated_at: str | None = None
    status = "活跃中" if sessions_5h > 0 else ("近7天活跃" if sessions_7d > 0 else "未配置")

    if isinstance(source_data, dict):
        used_pct = _clamp_pct(source_data.get("usedPercent", source_data.get("used_percent")))
        rem_pct = _clamp_pct(source_data.get("remainingPercent", source_data.get("remaining_percent")))
        if used_pct is None and rem_pct is not None:
            used_pct = round(max(0.0, 100.0 - rem_pct), 1)
        if rem_pct is None and used_pct is not None:
            rem_pct = round(max(0.0, 100.0 - used_pct), 1)
        raw_5h = source_data.get("fiveHourLimit", source_data.get("five_hour_limit"))
        if isinstance(raw_5h, str) and raw_5h.strip():
            five_h = raw_5h.strip()
        elif used_pct is not None and five_h == "—":
            five_h = f"{int(round(used_pct))}% 已用"
        raw_wk = source_data.get("weeklyLimit", source_data.get("weekly_limit"))
        if isinstance(raw_wk, str) and raw_wk.strip():
            weekly = raw_wk.strip()
        raw_resets = source_data.get("resetsAt", source_data.get("resets_at"))
        if isinstance(raw_resets, str) and raw_resets.strip():
            resets = raw_resets.strip()
        raw_upd = source_data.get("updatedAt", source_data.get("updated_at"))
        if isinstance(raw_upd, str) and raw_upd.strip():
            updated_at = raw_upd.strip()
        raw_status = source_data.get("statusLabel", source_data.get("status_label"))
        if isinstance(raw_status, str) and raw_status.strip():
            status = raw_status.strip()
        elif used_pct is not None:
            status = "本地账本"

    entry: dict[str, Any] = {
        "id": provider_id,
        "name": name,
        "usedPercent": used_pct,
        "remainingPercent": rem_pct,
        "fiveHourLimit": five_h,
        "weeklyLimit": weekly,
        "resetsAt": resets,
        "statusLabel": status,
        "tone": tone,
    }
    if bundle_id:
        entry["appBundleID"] = bundle_id
    if updated_at:
        entry["updatedAt"] = updated_at
    return entry


def _count_antigravity_sessions_since(brain_dir: Path, cutoff_ts: float) -> int:
    if not brain_dir.is_dir():
        return 0
    count = 0
    try:
        with os.scandir(brain_dir) as it:
            for entry in it:
                if entry.name.startswith(".") or not entry.is_dir(follow_symlinks=False):
                    continue
                ep = Path(entry.path)
                mtimes = [
                    _safe_mtime(ep),
                    _safe_mtime(ep / ".system_generated" / "logs" / "transcript.jsonl"),
                ]
                valid = [m for m in mtimes if m is not None]
                if valid and max(valid) >= cutoff_ts:
                    count += 1
    except OSError:
        return 0
    return count


def _build_ai_quotas(home: Path, now_ts: float) -> list[dict[str, Any]]:
    cutoff_5h = now_ts - 5 * 3600.0
    cutoff_7d = now_ts - 7 * 86400.0

    claude_5h = len(_scan_recent_files(home / ".claude" / "projects", cutoff_5h, suffixes=(".jsonl",), max_depth=2))
    claude_7d = len(_scan_recent_files(home / ".claude" / "projects", cutoff_7d, suffixes=(".jsonl",), max_depth=2))

    codex_root = home / ".codex" / "sessions"
    codex_5h = len(_scan_recent_files(codex_root, cutoff_5h, suffixes=(".jsonl", ".json"), max_depth=3))
    codex_7d = len(_scan_recent_files(codex_root, cutoff_7d, suffixes=(".jsonl", ".json"), max_depth=3))
    codex_rl = _extract_codex_jsonl_rate_limits(codex_root, now_ts)

    brain_dir = home / ".gemini" / "antigravity" / "brain"
    gemini_5h = _count_antigravity_sessions_since(brain_dir, cutoff_5h)
    gemini_7d = _count_antigravity_sessions_since(brain_dir, cutoff_7d)

    kimi_5h = len(_scan_recent_files(home / ".kimi" / "sessions", cutoff_5h, suffixes=(".jsonl", ".json"), max_depth=2)) + len(
        _scan_recent_files(home / ".kimi-code" / "sessions", cutoff_5h, suffixes=(".jsonl", ".json"), max_depth=2)
    )
    kimi_7d = len(_scan_recent_files(home / ".kimi" / "sessions", cutoff_7d, suffixes=(".jsonl", ".json"), max_depth=2)) + len(
        _scan_recent_files(home / ".kimi-code" / "sessions", cutoff_7d, suffixes=(".jsonl", ".json"), max_depth=2)
    )

    return [
        _build_provider_quota_entry(
            provider_id="claude",
            name="Claude",
            tone="warn",
            bundle_id="com.anthropic.claudefordesktop",
            quota_files=[home / ".claude" / "quota.json"],
            sessions_5h=claude_5h,
            sessions_7d=claude_7d,
        ),
        _build_provider_quota_entry(
            provider_id="codex",
            name="Codex",
            tone="ok",
            bundle_id="com.openai.codex",
            quota_files=[home / ".codex" / "quota.json"],
            sessions_5h=codex_5h,
            sessions_7d=codex_7d,
            extra_probe=codex_rl,
        ),
        _build_provider_quota_entry(
            provider_id="gemini",
            name="Gemini",
            tone="accent",
            bundle_id="com.google.antigravity",
            quota_files=[home / ".gemini" / "quota.json"],
            sessions_5h=gemini_5h,
            sessions_7d=gemini_7d,
        ),
        _build_provider_quota_entry(
            provider_id="kimi",
            name="Kimi",
            tone="violet",
            bundle_id="",
            quota_files=[home / ".kimi-code" / "quota.json", home / ".kimi" / "quota.json"],
            sessions_5h=kimi_5h,
            sessions_7d=kimi_7d,
        ),
    ]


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
