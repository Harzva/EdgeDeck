#!/usr/bin/env python3
"""EdgeDeck Official Zero-TCC Mac Task Manager Extension (manifest v2).

Python 3 stdlib only. Collects system memory, app-bundle aggregated memory,
and categorized background processes with explicit anomaly thresholds and
strictly guarded SIGTERM termination.
"""

from __future__ import annotations

import datetime as dt
import json
import math
import os
import re
import signal
import subprocess
import sys
import threading
from pathlib import Path
from typing import Any

DEFAULT_CONFIG: dict[str, Any] = {
    "appAnomalyThresholdMB": 2048,
    "bgHighlightThresholdMB": 300,
    "bgAnomalyThresholdMB": 800,
    "topN": 15,
    "includeSystemDaemons": True,
    "groupByAppBundle": True,
}

MAX_CONFIG_BYTES = 65536
APP_SHARE_ANOMALY_MIN_MB = 1536.0
APP_SHARE_ANOMALY_PERCENT = 10.0

CRITICAL_PROCESS_NAMES: frozenset[str] = frozenset({
    "launchd",
    "windowserver",
    "finder",
    "dock",
    "loginwindow",
    "systemuiserver",
    "controlcenter",
    "edgedeck",
    "coreaudiod",
    "kernel_task",
})

SUBCATEGORY_LABELS: dict[str, str] = {
    "foreground_app": "前台应用",
    "ui_element": "菜单栏常驻",
    "user_service": "用户后台",
    "system_daemon": "系统守护",
}

_APP_BUNDLE_RE = re.compile(r"^(.+?\.app)(?:/|$)")
_PS_LINE_RE = re.compile(r"^\s*(\d+)\s+(\d+)\s+(\d+)\s+([0-9.]+)\s+(\S+)\s+(.+?)\s*$")
_PS_SINGLE_RE = re.compile(r"^\s*(\d+)\s+(\S+)\s+(.+?)\s*$")
_PAGE_SIZE_RE = re.compile(r"page size of (\d+) bytes", re.IGNORECASE)
_VM_STAT_LINE_RE = re.compile(r'^\s*"?([^":]+?)"?\s*:\s*(\d+)\.?\s*$')
_LS_HEADER_RE = re.compile(r'^\s*\d+\)\s+"([^"]+)"\s+ASN:')
_LS_PID_TYPE_RE = re.compile(r'pid\s*=\s*(\d+).*?type="([^"]+)"')
_LS_BUNDLE_PATH_RE = re.compile(r'bundle path="([^"]+)"')
_LS_BUNDLE_ID_RE = re.compile(r'bundleID="([^"]+)"')
_LS_COALITION_RE = re.compile(r'coalition:\s*\d+\s*\{\s*([^}]+)\}')


def _now_iso() -> str:
    return dt.datetime.now().astimezone().isoformat(timespec="seconds")


def _clamp_int(value: Any, default: int, lo: int, hi: int) -> int:
    if isinstance(value, bool):
        return default
    if isinstance(value, (int, float)) and math.isfinite(value):
        return max(lo, min(hi, int(round(value))))
    return default


def sanitize_config(raw: Any) -> dict[str, Any]:
    data = raw if isinstance(raw, dict) else {}
    include_sys = data.get("includeSystemDaemons")
    if not isinstance(include_sys, bool):
        include_sys = bool(DEFAULT_CONFIG["includeSystemDaemons"])
    group_app = data.get("groupByAppBundle")
    if not isinstance(group_app, bool):
        group_app = bool(DEFAULT_CONFIG["groupByAppBundle"])

    return {
        "appAnomalyThresholdMB": _clamp_int(
            data.get("appAnomalyThresholdMB"),
            DEFAULT_CONFIG["appAnomalyThresholdMB"],
            512,
            8192,
        ),
        "bgHighlightThresholdMB": _clamp_int(
            data.get("bgHighlightThresholdMB"),
            DEFAULT_CONFIG["bgHighlightThresholdMB"],
            100,
            2048,
        ),
        "bgAnomalyThresholdMB": _clamp_int(
            data.get("bgAnomalyThresholdMB"),
            DEFAULT_CONFIG["bgAnomalyThresholdMB"],
            256,
            4096,
        ),
        "topN": _clamp_int(data.get("topN"), DEFAULT_CONFIG["topN"], 5, 40),
        "includeSystemDaemons": include_sys,
        "groupByAppBundle": group_app,
    }


def load_config(env: dict[str, str] | None = None) -> dict[str, Any]:
    source = os.environ if env is None else env
    raw_json = source.get("EDGEDECK_EXT_CONFIG_JSON", "").strip()
    if raw_json:
        try:
            return sanitize_config(json.loads(raw_json))
        except json.JSONDecodeError:
            pass

    cfg_path = source.get("EDGEDECK_EXT_CONFIG_PATH", "").strip()
    if cfg_path:
        path = Path(cfg_path).expanduser()
        try:
            if path.is_file() and not path.is_symlink() and path.stat().st_size <= MAX_CONFIG_BYTES:
                return sanitize_config(json.loads(path.read_text(encoding="utf-8")))
        except (OSError, json.JSONDecodeError):
            pass

    return sanitize_config(None)


def load_params(env: dict[str, str] | None = None) -> dict[str, Any]:
    source = os.environ if env is None else env
    raw = source.get("EDGEDECK_EXT_PARAMS_JSON") or source.get("HARVIS_EXT_PARAMS_JSON") or "{}"
    try:
        parsed = json.loads(raw)
        return parsed if isinstance(parsed, dict) else {}
    except (TypeError, json.JSONDecodeError):
        return {}


def is_dry_run(params: dict[str, Any], env: dict[str, str] | None = None) -> bool:
    source = os.environ if env is None else env
    if params.get("dryRun") is True:
        return True
    return source.get("EDGEDECK_DRY_RUN", "").strip().lower() in ("1", "true", "yes")


def _resolve_host_pid(env: dict[str, str] | None = None) -> int | None:
    source = os.environ if env is None else env
    raw = source.get("EDGEDECK_HOST_PID", "").strip()
    if raw.isdigit():
        pid = int(raw)
        return pid if pid > 0 else None
    return None


def _run_cmd(args: list[str], *, timeout: float = 3.5) -> subprocess.CompletedProcess[bytes]:
    return subprocess.run(args, capture_output=True, timeout=timeout, check=False)


def extract_top_app_bundle(comm: str) -> str | None:
    """Return top-level .app bundle path even for nested Helper.app executables."""
    if not comm:
        return None
    m = _APP_BUNDLE_RE.match(comm.strip())
    return m.group(1) if m else None


def _is_system_user(user: str) -> bool:
    cleaned = (user or "").strip()
    return cleaned == "root" or cleaned.startswith("_")


def _is_critical_name(name: str, bundle_path: str | None = None) -> bool:
    candidates = {name.strip().lower()} if name else set()
    if bundle_path:
        candidates.add(Path(bundle_path).stem.strip().lower())
    return any(c in CRITICAL_PROCESS_NAMES for c in candidates if c)


def format_mb(mb: float) -> str:
    if mb >= 1024.0:
        return f"{mb / 1024.0:.2f} GB"
    return f"{int(round(mb))} MB"


def parse_system_memory(hw_memsize_text: str, vm_stat_text: str) -> dict[str, Any]:
    total_bytes = 0
    try:
        total_bytes = int(hw_memsize_text.strip())
    except (ValueError, TypeError):
        total_bytes = 0

    page_size = 16384
    m_page = _PAGE_SIZE_RE.search(vm_stat_text or "")
    if m_page:
        page_size = int(m_page.group(1))

    stats: dict[str, int] = {}
    for line in (vm_stat_text or "").splitlines():
        m = _VM_STAT_LINE_RE.match(line)
        if m:
            stats[m.group(1).strip().lower()] = int(m.group(2))

    wired_pages = stats.get("pages wired down", 0)
    compressor_pages = stats.get("pages occupied by compressor", 0)
    active_pages = stats.get("pages active", 0)
    inactive_pages = stats.get("pages inactive", 0)
    speculative_pages = stats.get("pages speculative", 0)
    free_pages = stats.get("pages free", 0)
    purgeable_pages = stats.get("pages purgeable", 0)
    anon_pages = stats.get("anonymous pages", 0)
    file_backed_pages = stats.get("file-backed pages", 0)

    if anon_pages > 0:
        app_pages = max(0, anon_pages - purgeable_pages)
    else:
        app_pages = active_pages

    used_bytes = (app_pages + wired_pages + compressor_pages) * page_size
    if total_bytes > 0:
        used_bytes = min(used_bytes, total_bytes)
    cached_bytes = (file_backed_pages + purgeable_pages) * page_size
    free_bytes = max(0, total_bytes - used_bytes) if total_bytes > 0 else (free_pages + inactive_pages + speculative_pages) * page_size

    mib = 1024.0 * 1024.0
    total_mb = round(total_bytes / mib, 1) if total_bytes > 0 else 0.0
    used_mb = round(used_bytes / mib, 1)
    free_mb = round(free_bytes / mib, 1)
    cached_mb = round(cached_bytes / mib, 1)
    wired_mb = round((wired_pages * page_size) / mib, 1)
    compressed_mb = round((compressor_pages * page_size) / mib, 1)
    used_pct = round(min(100.0, max(0.0, (used_mb / total_mb) * 100.0)), 1) if total_mb > 0 else 0.0

    if used_pct >= 90.0:
        pressure, pressure_label, pressure_tone = "critical", "高压", "warn"
    elif used_pct >= 78.0:
        pressure, pressure_label, pressure_tone = "warn", "偏紧", "warn"
    else:
        pressure, pressure_label, pressure_tone = "normal", "平稳", "ok"

    return {
        "totalMB": total_mb,
        "usedMB": used_mb,
        "freeMB": free_mb,
        "cachedMB": cached_mb,
        "wiredMB": wired_mb,
        "compressedMB": compressed_mb,
        "usedPercent": used_pct,
        "totalGB": round(total_mb / 1024.0, 2) if total_mb > 0 else 0.0,
        "usedGB": round(used_mb / 1024.0, 2),
        "freeGB": round(free_mb / 1024.0, 2),
        "pressure": pressure,
        "pressureLabel": pressure_label,
        "pressureTone": pressure_tone,
    }


def parse_lsappinfo(text: str) -> dict[str, Any]:
    """Parse `lsappinfo list` into pid and top-level bundle metadata maps."""
    by_pid: dict[int, dict[str, str]] = {}
    by_bundle: dict[str, dict[str, str]] = {}
    coalition_parent: dict[int, dict[str, str]] = {}

    current: dict[str, Any] | None = None

    def flush(entry: dict[str, Any] | None) -> None:
        if not entry:
            return
        app_type = entry.get("type", "")
        name = entry.get("name", "")
        bundle_path = entry.get("bundlePath", "")
        bundle_id = entry.get("bundleID", "")
        top_bundle = extract_top_app_bundle(bundle_path) if bundle_path else None
        meta = {
            "name": name,
            "type": app_type,
            "bundlePath": top_bundle or bundle_path,
            "bundleID": bundle_id,
        }
        pid = entry.get("pid")
        if isinstance(pid, int) and pid > 0:
            by_pid[pid] = meta
        if top_bundle:
            existing = by_bundle.get(top_bundle)
            if existing is None or (app_type == "Foreground" and existing.get("type") != "Foreground"):
                by_bundle[top_bundle] = meta
        if app_type == "Foreground":
            for cpid in entry.get("coalitionPids", ()):
                if cpid not in coalition_parent:
                    coalition_parent[cpid] = meta

    for line in (text or "").splitlines():
        hm = _LS_HEADER_RE.match(line)
        if hm:
            flush(current)
            current = {"name": hm.group(1), "coalitionPids": []}
            continue
        if current is None:
            continue
        if "bundle path=" in line:
            m = _LS_BUNDLE_PATH_RE.search(line)
            if m:
                current["bundlePath"] = m.group(1)
        elif "bundleID=" in line:
            m = _LS_BUNDLE_ID_RE.search(line)
            if m:
                current["bundleID"] = m.group(1)
        elif "pid =" in line or "pid=" in line:
            m = _LS_PID_TYPE_RE.search(line)
            if m:
                current["pid"] = int(m.group(1))
                current["type"] = m.group(2)
        elif "coalition:" in line and "{" in line:
            m = _LS_COALITION_RE.search(line)
            if m:
                current["coalitionPids"] = [int(tok) for tok in m.group(1).split() if tok.isdigit()]

    flush(current)
    return {
        "byPid": by_pid,
        "byBundle": by_bundle,
        "coalitionParent": coalition_parent,
        "available": bool(by_pid or by_bundle),
    }


def parse_ps_output(text: str) -> list[dict[str, Any]]:
    processes: list[dict[str, Any]] = []
    for line in (text or "").splitlines():
        m = _PS_LINE_RE.match(line)
        if not m:
            continue
        pid = int(m.group(1))
        ppid = int(m.group(2))
        rss_kb = int(m.group(3))
        try:
            cpu_pct = float(m.group(4))
        except ValueError:
            cpu_pct = 0.0
        user = m.group(5)
        comm = m.group(6).strip()
        processes.append({
            "pid": pid,
            "ppid": ppid,
            "rssKB": rss_kb,
            "memMB": rss_kb / 1024.0,
            "cpuPercent": cpu_pct,
            "user": user,
            "comm": comm,
            "name": os.path.basename(comm) or comm,
            "bundlePath": extract_top_app_bundle(comm),
        })
    return processes


def collect_telemetry() -> dict[str, Any]:
    """Collect sysctl, vm_stat, ps, and lsappinfo in parallel (zero TCC)."""
    commands: dict[str, list[str]] = {
        "memsize": ["/usr/sbin/sysctl", "-n", "hw.memsize"],
        "vm_stat": ["/usr/bin/vm_stat"],
        "ps": ["/bin/ps", "-axo", "pid=,ppid=,rss=,%cpu=,user=,comm="],
        "lsappinfo": ["/usr/bin/lsappinfo", "list"],
    }
    outputs: dict[str, str] = {k: "" for k in commands}

    def worker(key: str, cmd: list[str]) -> None:
        try:
            res = _run_cmd(cmd, timeout=3.5)
            if res.returncode == 0:
                outputs[key] = res.stdout.decode("utf-8", errors="replace")
        except (OSError, subprocess.SubprocessError):
            outputs[key] = ""

    threads = [threading.Thread(target=worker, args=(k, cmd), daemon=True) for k, cmd in commands.items()]
    for t in threads:
        t.start()
    for t in threads:
        t.join(timeout=4.0)

    return {
        "systemMemory": parse_system_memory(outputs["memsize"], outputs["vm_stat"]),
        "processes": parse_ps_output(outputs["ps"]),
        "lsappinfo": parse_lsappinfo(outputs["lsappinfo"]),
    }


def _termination_block_reason(
    pid: int,
    user: str,
    name: str,
    bundle_path: str | None,
    *,
    self_pid: int,
    host_pid: int | None,
    parent_pid: int,
) -> str | None:
    if not isinstance(pid, int) or isinstance(pid, bool) or pid <= 100:
        return "系统保留 PID (<= 100)，禁止结束"
    if pid == self_pid or pid == parent_pid:
        return "当前扩展进程，禁止自我结束"
    if host_pid is not None and pid == host_pid:
        return "EdgeDeck 宿主进程，禁止结束"
    if _is_system_user(user):
        return f"系统账户进程 ({user})，禁止结束"
    if _is_critical_name(name, bundle_path):
        return f"系统/宿主关键进程 ({name})，禁止结束"
    return None


def _classify_process(
    proc: dict[str, Any],
    ls_info: dict[str, Any],
) -> tuple[str, str, str | None]:
    """Return (category, subcategory, ls_display_name)."""
    by_pid = ls_info.get("byPid", {})
    by_bundle = ls_info.get("byBundle", {})
    ls_available = bool(ls_info.get("available"))

    pid = proc["pid"]
    bundle = proc.get("bundlePath")
    user = proc.get("user", "")
    comm = proc.get("comm", "")

    ls_pid = by_pid.get(pid)
    ls_bundle = by_bundle.get(bundle) if bundle else None
    ls_meta = ls_bundle or ls_pid
    ls_name = ls_meta.get("name") if ls_meta and ls_meta.get("name") else None

    if (ls_bundle and ls_bundle.get("type") == "Foreground") or (ls_pid and ls_pid.get("type") == "Foreground"):
        return "app", "foreground_app", ls_name

    if not ls_available and bundle and (
        bundle.startswith(("/Applications/", "/System/Applications/")) or "/Applications/" in bundle
    ):
        return "app", "foreground_app", Path(bundle).stem

    if _is_system_user(user):
        return "background", "system_daemon", ls_name

    if (
        (ls_pid and ls_pid.get("type") in ("UIElement", "BackgroundOnly"))
        or (ls_bundle and ls_bundle.get("type") in ("UIElement", "BackgroundOnly"))
        or ".appex/" in comm
    ):
        return "background", "ui_element", ls_name

    return "background", "user_service", ls_name


def _pick_primary_process(members: list[dict[str, Any]], ls_by_pid: dict[int, Any]) -> dict[str, Any]:
    for m in members:
        if m["pid"] in ls_by_pid:
            return m
    non_helpers = [m for m in members if "helper" not in m["comm"].lower() and "/frameworks/" not in m["comm"].lower()]
    if non_helpers:
        return min(non_helpers, key=lambda x: (x["pid"], -x["memMB"]))
    return max(members, key=lambda x: x["memMB"])


def _evaluate_entry_status(
    category: str,
    total_mb: float,
    share_pct: float,
    config: dict[str, Any],
) -> tuple[str, str, str, str | None]:
    """Return (status, statusLabel, tone, reason)."""
    app_anom = float(config["appAnomalyThresholdMB"])
    bg_heavy = float(config["bgHighlightThresholdMB"])
    bg_anom = float(config["bgAnomalyThresholdMB"])

    if category == "app":
        if total_mb > app_anom:
            return "anomaly", "异常高耗", "danger", f"超过应用红线 {int(app_anom)} MB"
        if total_mb > APP_SHARE_ANOMALY_MIN_MB and share_pct > APP_SHARE_ANOMALY_PERCENT:
            return "anomaly", "异常高耗", "danger", f"超过 1536 MB 且占整机 {share_pct:.1f}%"
        if total_mb >= app_anom * 0.5:
            return "watch", "偏高", "warn", f"达到应用红线 50% ({int(app_anom * 0.5)} MB)"
        return "normal", "正常", "neutral", None

    if total_mb > bg_anom:
        return "anomaly", "异常高耗", "danger", f"超过后台红线 {int(bg_anom)} MB"
    if total_mb > bg_heavy:
        return "heavy", "内存较大", "warn", f"超过后台较大阈值 {int(bg_heavy)} MB"
    return "normal", "正常", "neutral", None


def build_snapshot(
    telemetry: dict[str, Any],
    config: dict[str, Any],
    *,
    env: dict[str, str] | None = None,
) -> dict[str, Any]:
    sys_mem = telemetry["systemMemory"]
    total_mem_mb = float(sys_mem.get("totalMB") or 0.0)
    processes = telemetry.get("processes") or []
    ls_info = telemetry.get("lsappinfo") or {"byPid": {}, "byBundle": {}, "available": False}
    ls_by_pid = ls_info.get("byPid", {})

    include_sys = bool(config["includeSystemDaemons"])
    group_by_app = bool(config["groupByAppBundle"])
    top_n = int(config["topN"])

    self_pid = os.getpid()
    parent_pid = os.getppid()
    host_pid = _resolve_host_pid(env)

    groups: dict[tuple[str, str, str], dict[str, Any]] = {}
    for proc in processes:
        category, subcategory, ls_name = _classify_process(proc, ls_info)
        if category == "background" and subcategory == "system_daemon" and not include_sys:
            continue

        bundle = proc.get("bundlePath")
        if group_by_app and bundle:
            group_key = (category, "bundle", bundle)
        else:
            group_key = (category, "pid", str(proc["pid"]))

        bucket = groups.get(group_key)
        if bucket is None:
            bucket = {
                "category": category,
                "subcategory": subcategory,
                "bundlePath": bundle,
                "lsName": ls_name,
                "members": [],
            }
            groups[group_key] = bucket
        else:
            if bucket["subcategory"] != "ui_element" and subcategory == "ui_element":
                bucket["subcategory"] = "ui_element"
            if not bucket["lsName"] and ls_name:
                bucket["lsName"] = ls_name
        bucket["members"].append(proc)

    all_apps: list[dict[str, Any]] = []
    all_bg: list[dict[str, Any]] = []

    for bucket in groups.values():
        members = bucket["members"]
        primary = _pick_primary_process(members, ls_by_pid)
        total_mb = round(sum(m["memMB"] for m in members), 1)
        cpu_pct = round(sum(m["cpuPercent"] for m in members), 1)
        share_pct = round((total_mb / total_mem_mb) * 100.0, 2) if total_mem_mb > 0 else 0.0
        bundle = bucket["bundlePath"]
        category = bucket["category"]
        subcategory = bucket["subcategory"]

        if group_by_app and bundle:
            display_name = bucket["lsName"] or Path(bundle).stem
        else:
            display_name = primary["name"]

        status, status_label, tone, reason = _evaluate_entry_status(category, total_mb, share_pct, config)
        block_reason = _termination_block_reason(
            primary["pid"],
            primary["user"],
            display_name,
            bundle,
            self_pid=self_pid,
            host_pid=host_pid,
            parent_pid=parent_pid,
        )
        # Also verify the primary executable basename itself is not a critical name.
        if block_reason is None and _is_critical_name(primary["name"], bundle):
            block_reason = f"系统/宿主关键进程 ({primary['name']})，禁止结束"

        entry = {
            "id": f"{category}-{primary['pid']}",
            "name": display_name,
            "processName": primary["name"],
            "totalMB": total_mb,
            "memoryFormatted": format_mb(total_mb),
            "sharePercent": share_pct,
            "cpuPercent": cpu_pct,
            "processCount": len(members),
            "primaryPID": primary["pid"],
            "pids": sorted(m["pid"] for m in members),
            "user": primary["user"],
            "bundlePath": bundle,
            "category": category,
            "subcategory": subcategory,
            "subcategoryLabel": SUBCATEGORY_LABELS.get(subcategory, subcategory),
            "status": status,
            "statusLabel": status_label,
            "tone": tone,
            "reason": reason,
            "canTerminate": block_reason is None,
            "terminateBlockReason": block_reason,
        }
        if category == "app":
            all_apps.append(entry)
        else:
            all_bg.append(entry)

    all_apps.sort(key=lambda e: (-e["totalMB"], -e["cpuPercent"], e["name"].lower()))
    all_bg.sort(key=lambda e: (-e["totalMB"], -e["cpuPercent"], e["name"].lower()))

    app_anomalies = [e for e in all_apps if e["status"] == "anomaly"]
    bg_anomalies = [e for e in all_bg if e["status"] == "anomaly"]
    heavy_bg = [e for e in all_bg if e["status"] in ("heavy", "anomaly")]
    all_anomalies = sorted(app_anomalies + bg_anomalies, key=lambda e: (-e["totalMB"], e["name"].lower()))

    thresholds = {
        "appAnomalyThresholdMB": config["appAnomalyThresholdMB"],
        "appWatchThresholdMB": int(round(config["appAnomalyThresholdMB"] * 0.5)),
        "appShareAnomalyMinMB": int(APP_SHARE_ANOMALY_MIN_MB),
        "appShareAnomalyPercent": APP_SHARE_ANOMALY_PERCENT,
        "bgHighlightThresholdMB": config["bgHighlightThresholdMB"],
        "bgAnomalyThresholdMB": config["bgAnomalyThresholdMB"],
        "topN": top_n,
        "includeSystemDaemons": include_sys,
        "groupByAppBundle": group_by_app,
    }

    total_processes = len(processes)
    app_anom_count = len(app_anomalies)
    bg_anom_count = len(bg_anomalies)
    heavy_bg_count = len(heavy_bg)
    total_anom_count = len(all_anomalies)

    if total_anom_count > 0:
        badge, tone = f"{total_anom_count} 项异常高耗", "warn"
    elif heavy_bg_count > 0:
        badge, tone = f"{heavy_bg_count} 后台较大", "accent"
    else:
        badge, tone = "内存平稳", "ok"

    summary = (
        f"整机已用 {sys_mem['usedGB']:.1f}/{sys_mem['totalGB']:.0f} GB ({sys_mem['usedPercent']:.0f}%) · "
        f"应用异常 {app_anom_count} · 后台较大 {heavy_bg_count}"
    )

    metrics = [
        {"label": "整机内存", "value": f"{sys_mem['usedPercent']:.0f}%", "tone": sys_mem["pressureTone"]},
        {"label": "应用异常", "value": f"{app_anom_count} 项", "tone": "warn" if app_anom_count else "ok"},
        {"label": "后台较大", "value": f"{heavy_bg_count} 项", "tone": "warn" if bg_anom_count else ("accent" if heavy_bg_count else "neutral")},
        {"label": "活跃进程", "value": str(total_processes), "tone": "neutral"},
    ]

    spotlight_rows = all_anomalies + [e for e in heavy_bg if e["status"] == "heavy"]
    if not spotlight_rows:
        spotlight_rows = all_apps[:3] + all_bg[:2]

    items: list[dict[str, Any]] = []
    for entry in spotlight_rows[:6]:
        proc_tag = f" · {entry['processCount']} 进程" if entry["processCount"] > 1 else ""
        items.append({
            "id": entry["id"],
            "label": f"{entry['name']} ({entry['memoryFormatted']})",
            "detail": f"{entry['subcategoryLabel']}{proc_tag} · {entry['statusLabel']}",
            "tone": "warn" if entry["status"] in ("anomaly", "heavy") else "neutral",
        })

    return {
        "badge": badge,
        "tone": tone,
        "summary": summary,
        "metrics": metrics,
        "items": items,
        "updatedAt": _now_iso(),
        "config": config,
        "state": {
            "systemMemory": sys_mem,
            "thresholds": thresholds,
            "anomalies": all_anomalies[:top_n],
            "apps": all_apps[:top_n],
            "background": all_bg[:top_n],
            "appAnomalyCount": app_anom_count,
            "bgAnomalyCount": bg_anom_count,
            "heavyBackgroundCount": heavy_bg_count,
            "totalApps": len(all_apps),
            "totalBackground": len(all_bg),
            "totalProcesses": total_processes,
        },
    }


def action_status(config: dict[str, Any], env: dict[str, str] | None = None) -> tuple[int, dict[str, Any]]:
    telemetry = collect_telemetry()
    return 0, build_snapshot(telemetry, config, env=env)


def lookup_live_process(pid: int) -> dict[str, Any] | None:
    try:
        res = _run_cmd(["/bin/ps", "-p", str(pid), "-o", "pid=,user=,comm="], timeout=2.5)
    except (OSError, subprocess.SubprocessError):
        return None
    if res.returncode != 0:
        return None
    for line in res.stdout.decode("utf-8", errors="replace").splitlines():
        m = _PS_SINGLE_RE.match(line)
        if m and int(m.group(1)) == pid:
            comm = m.group(3).strip()
            return {
                "pid": pid,
                "user": m.group(2).strip(),
                "comm": comm,
                "name": os.path.basename(comm) or comm,
                "bundlePath": extract_top_app_bundle(comm),
            }
    return None


def action_terminate_pid(
    params: dict[str, Any],
    env: dict[str, str] | None = None,
) -> tuple[int, dict[str, Any]]:
    raw_pid = params.get("pid")
    if isinstance(raw_pid, bool):
        return 2, {"ok": False, "error": "无效的 PID 参数"}
    if isinstance(raw_pid, int):
        pid = raw_pid
    elif isinstance(raw_pid, str) and raw_pid.strip().isdigit():
        pid = int(raw_pid.strip())
    else:
        return 2, {"ok": False, "error": "缺少有效的整数 PID"}

    expected_name = params.get("expectedName")
    if not isinstance(expected_name, str) or not expected_name.strip():
        return 2, {"ok": False, "error": "缺少 expectedName 校验参数，已拒绝结束操作"}
    expected_clean = expected_name.strip()
    dry = is_dry_run(params, env)

    self_pid = os.getpid()
    parent_pid = os.getppid()
    host_pid = _resolve_host_pid(env)

    if pid <= 100:
        return 2, {"ok": False, "error": f"拒绝结束系统保留进程 PID {pid} (<= 100)"}
    if pid == self_pid or pid == parent_pid:
        return 2, {"ok": False, "error": f"拒绝结束当前扩展自身进程 PID {pid}"}
    if host_pid is not None and pid == host_pid:
        return 2, {"ok": False, "error": f"拒绝结束 EdgeDeck 宿主进程 PID {pid}"}

    live = lookup_live_process(pid)
    if live is None:
        return 1, {"ok": False, "error": f"目标进程 PID {pid} 不存在或已退出"}

    block_reason = _termination_block_reason(
        pid,
        live["user"],
        live["name"],
        live["bundlePath"],
        self_pid=self_pid,
        host_pid=host_pid,
        parent_pid=parent_pid,
    )
    if block_reason is not None:
        return 2, {"ok": False, "error": f"安全策略拒绝：{block_reason}", "pid": pid, "liveName": live["name"]}

    live_candidates = {live["name"].strip().lower()}
    if live["bundlePath"]:
        live_candidates.add(Path(live["bundlePath"]).stem.strip().lower())
    if expected_clean.lower() not in live_candidates:
        return 2, {
            "ok": False,
            "error": f"进程名称校验不匹配（期望 {expected_clean!r}，实测 {live['name']!r}），已拒绝操作以防误杀",
            "pid": pid,
            "liveName": live["name"],
        }

    if dry:
        return 0, {
            "ok": True,
            "dryRun": True,
            "pid": pid,
            "processName": live["name"],
            "signal": "SIGTERM",
            "message": f"试运行：将向 {live['name']} (PID {pid}) 发送温和 SIGTERM",
        }

    try:
        os.kill(pid, signal.SIGTERM)
    except ProcessLookupError:
        return 1, {"ok": False, "error": f"进程 PID {pid} 已先行退出"}
    except PermissionError:
        return 2, {"ok": False, "error": f"无权限结束进程 {live['name']} (PID {pid})"}

    return 0, {
        "ok": True,
        "terminated": True,
        "pid": pid,
        "processName": live["name"],
        "signal": "SIGTERM",
        "message": f"已向 {live['name']} (PID {pid}) 发送温和退出信号 (SIGTERM)",
    }


def dispatch(argv: list[str], env: dict[str, str] | None = None) -> tuple[int, dict[str, Any]]:
    action = argv[1].strip() if len(argv) > 1 and argv[1].strip() else "status"
    config = load_config(env)
    params = load_params(env)

    if action == "status":
        return action_status(config, env)
    if action == "terminate-pid":
        return action_terminate_pid(params, env)

    return 2, {
        "ok": False,
        "error": f"Unknown action: {action}",
        "supportedActions": ["status", "terminate-pid"],
    }


def main(argv: list[str] | None = None) -> int:
    code, payload = dispatch(sys.argv if argv is None else argv)
    print(json.dumps(payload, ensure_ascii=False))
    return code


if __name__ == "__main__":
    raise SystemExit(main())
