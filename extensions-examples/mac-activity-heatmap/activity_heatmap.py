#!/usr/bin/env python3
"""EdgeDeck official extension: Mac Activity Heatmap (100% local, zero TCC, zero polling)."""

from __future__ import annotations

import argparse
from datetime import date, datetime, timedelta, timezone
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

MONTH_NAMES = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
WEEKDAY_NAMES = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]

_PS_UPTIME_LINE_RE = re.compile(r"^\s*(\d+)\s+(\S+)\s+(\d+)\s+(.+?)\s*$")
_TOP_APP_BUNDLE_RE = re.compile(r"^(.+?\.app)/Contents/")
_SYSTEM_DAEMON_PREFIXES = (
    "/System/Library/",
    "/Library/Apple/",
    "/Library/PrivilegedHelperTools/",
    "/Library/Application Support/",
)


def default_activity_path() -> Path:
    data_dir = os.environ.get("EDGEDECK_WIDGET_DATA_DIR", "").strip()
    if data_dir:
        return Path(data_dir) / "activity.json"
    return (
        Path.home()
        / "Library"
        / "Application Support"
        / "EdgeDeck"
        / "WidgetData"
        / "mac-activity-heatmap"
        / "activity.json"
    )


def load_config() -> dict:
    raw_json = os.environ.get("EDGEDECK_EXT_CONFIG_JSON", "").strip()
    cfg_path = os.environ.get("EDGEDECK_EXT_CONFIG_PATH", "").strip()
    data = {}
    if raw_json:
        try:
            parsed = json.loads(raw_json)
            if isinstance(parsed, dict):
                data = parsed
        except json.JSONDecodeError:
            data = {}
    elif cfg_path and Path(cfg_path).is_file():
        try:
            parsed = json.loads(Path(cfg_path).read_text(encoding="utf-8"))
            if isinstance(parsed, dict):
                data = parsed
        except (OSError, json.JSONDecodeError):
            data = {}

    weeks = data.get("weeksToShow", 16)
    try:
        weeks = max(8, min(24, int(weeks)))
    except (TypeError, ValueError):
        weeks = 16

    productive_minutes = data.get("productiveMinutes", 120)
    try:
        productive_minutes = max(15, min(480, int(productive_minutes)))
    except (TypeError, ValueError):
        productive_minutes = 120

    raw_excluded = str(data.get("excludedApps", "") or "")
    excluded = {part.strip().lower() for part in raw_excluded.split(",") if part.strip()}
    return {
        "weeksToShow": weeks,
        "productiveSeconds": productive_minutes * 60,
        "excludedApps": excluded,
    }


def load_ledger(activity_path: Path) -> dict:
    if not activity_path.is_file():
        return {"schemaVersion": 1, "updatedAt": "", "days": {}}
    try:
        parsed = json.loads(activity_path.read_text(encoding="utf-8"))
        if isinstance(parsed, dict) and isinstance(parsed.get("days"), dict):
            return parsed
    except (OSError, json.JSONDecodeError):
        pass
    return {"schemaVersion": 1, "updatedAt": "", "days": {}}


def format_duration(seconds: int) -> str:
    mins = max(0, int(seconds)) // 60
    hours = mins // 60
    rem_mins = mins % 60
    if hours > 0:
        return f"{hours}h {rem_mins}m"
    if mins > 0:
        return f"{mins}m"
    if seconds > 0:
        return f"{int(seconds)}s"
    return "0m"


def parse_etime_seconds(etime_str: str) -> int:
    """Parse BSD/macOS ps etime (`DD-HH:MM:SS`, `HH:MM:SS`, or `MM:SS`) into seconds."""
    raw = (etime_str or "").strip()
    if not raw:
        return 0
    days = 0
    time_part = raw
    if "-" in raw:
        day_str, time_part = raw.split("-", 1)
        if not day_str.isdigit():
            return 0
        days = int(day_str)
    parts = time_part.split(":")
    if len(parts) == 2:
        if not all(p.isdigit() for p in parts):
            return 0
        hours, mins, secs = 0, int(parts[0]), int(parts[1])
    elif len(parts) == 3:
        if not all(p.isdigit() for p in parts):
            return 0
        hours, mins, secs = int(parts[0]), int(parts[1]), int(parts[2])
    else:
        return 0
    return days * 86400 + hours * 3600 + mins * 60 + secs


def format_uptime_duration(seconds: int) -> str:
    total = max(0, int(seconds))
    days = total // 86400
    hours = (total % 86400) // 3600
    mins = (total % 3600) // 60
    if days > 0:
        return f"{days}d {hours}h"
    if hours > 0:
        return f"{hours}h {mins}m"
    if mins > 0:
        return f"{mins}m"
    if total > 0:
        return f"{total}s"
    return "0m"


def format_rss_mb(rss_mb: float) -> str:
    if rss_mb >= 1024.0:
        return f"{rss_mb / 1024.0:.2f} GB"
    return f"{int(round(rss_mb))} MB"


def collect_running_apps_uptime(
    excluded_apps: set | None = None,
    ps_text: str | None = None,
) -> list[dict]:
    """On-demand zero-TCC collection of currently running macOS app uptimes & RSS MB."""
    excluded = excluded_apps or set()
    output = ps_text
    if output is None:
        try:
            proc = subprocess.run(
                ["/bin/ps", "-axo", "pid,etime,rss,comm"],
                capture_output=True,
                text=True,
                timeout=3.0,
                check=False,
            )
            output = proc.stdout if proc.returncode == 0 else ""
        except (OSError, subprocess.TimeoutExpired):
            return []

    aggregated: dict[str, dict] = {}
    for line in (output or "").splitlines():
        m = _PS_UPTIME_LINE_RE.match(line)
        if not m:
            continue
        etime_raw = m.group(2)
        rss_kb = int(m.group(3))
        comm = m.group(4).strip()
        if ".app/Contents/MacOS/" not in comm:
            continue
        if any(comm.startswith(prefix) for prefix in _SYSTEM_DAEMON_PREFIXES):
            continue
        top_match = _TOP_APP_BUNDLE_RE.match(comm)
        if not top_match:
            continue
        app_name = Path(top_match.group(1)).stem.strip()
        if not app_name or app_name.lower() in excluded:
            continue

        uptime_sec = parse_etime_seconds(etime_raw)
        bucket = aggregated.get(app_name)
        if bucket is None:
            aggregated[app_name] = {
                "name": app_name,
                "uptimeSeconds": uptime_sec,
                "rssKB": rss_kb,
                "processCount": 1,
            }
        else:
            if uptime_sec > bucket["uptimeSeconds"]:
                bucket["uptimeSeconds"] = uptime_sec
            bucket["rssKB"] += rss_kb
            bucket["processCount"] += 1

    results: list[dict] = []
    for item in aggregated.values():
        rss_mb = round(item["rssKB"] / 1024.0, 1)
        sec = item["uptimeSeconds"]
        results.append(
            {
                "name": item["name"],
                "uptimeSeconds": sec,
                "uptimeLabel": format_uptime_duration(sec),
                "rssMB": rss_mb,
                "rssLabel": format_rss_mb(rss_mb),
                "processCount": item["processCount"],
                "isLongRunning": sec >= 12 * 3600,
                "isHighMemory": rss_mb >= 1024.0,
            }
        )

    results.sort(key=lambda x: (-x["uptimeSeconds"], -x["rssMB"], x["name"].lower()))
    return results


def format_day_title(day_obj: date) -> str:
    return f"{WEEKDAY_NAMES[day_obj.weekday()]}, {day_obj.day} {MONTH_NAMES[day_obj.month - 1]}"


def compute_level(seconds: int, productive_seconds: int) -> int:
    if seconds <= 0:
        return 0
    if seconds < max(300, productive_seconds * 0.25):
        return 1
    if seconds < max(1800, productive_seconds):
        return 2
    if seconds < max(3600, productive_seconds * 2):
        return 3
    return 4


def normalize_day_apps(raw_day: dict, excluded_apps: set) -> tuple[int, list[dict]]:
    raw_apps = raw_day.get("apps", {})
    if not isinstance(raw_apps, dict):
        return 0, []
    merged: dict[str, dict] = {}
    total_sec = 0
    for entry in raw_apps.values():
        if not isinstance(entry, dict):
            continue
        name = str(entry.get("name", "") or "").strip()
        sec = int(entry.get("seconds", 0) or 0)
        if not name or sec <= 0:
            continue
        if name.lower() in excluded_apps:
            continue
        total_sec += sec
        bucket = merged.get(name)
        if bucket is None:
            merged[name] = {"name": name, "seconds": sec}
        else:
            bucket["seconds"] += sec

    if not raw_apps and not excluded_apps:
        total_sec = max(0, int(raw_day.get("totalSeconds", 0) or 0))

    sorted_apps = sorted(merged.values(), key=lambda x: (-x["seconds"], x["name"].lower()))
    formatted_apps = [
        {"name": item["name"], "seconds": item["seconds"], "label": format_duration(item["seconds"])}
        for item in sorted_apps
    ]
    return total_sec, formatted_apps


def aggregate_period_apps(days_map: dict, end_day: date, num_days: int, excluded_apps: set) -> list[dict]:
    totals: dict[str, int] = {}
    for offset in range(num_days):
        key = (end_day - timedelta(days=offset)).isoformat()
        raw_day = days_map.get(key)
        if not isinstance(raw_day, dict):
            continue
        _, app_list = normalize_day_apps(raw_day, excluded_apps)
        for app in app_list:
            totals[app["name"]] = totals.get(app["name"], 0) + app["seconds"]
    ordered = sorted(totals.items(), key=lambda kv: (-kv[1], kv[0].lower()))
    return [{"name": name, "seconds": sec, "label": format_duration(sec)} for name, sec in ordered[:12]]


def compute_streaks(days_totals: dict[str, int], today: date, productive_seconds: int) -> tuple[int, int, int]:
    all_dates = sorted(days_totals.keys())
    productive_days = sum(1 for sec in days_totals.values() if sec >= productive_seconds)

    best_streak = 0
    if all_dates:
        start_d = date.fromisoformat(all_dates[0])
        end_d = max(today, date.fromisoformat(all_dates[-1]))
        run = 0
        cursor = start_d
        while cursor <= end_d:
            if days_totals.get(cursor.isoformat(), 0) >= productive_seconds:
                run += 1
                best_streak = max(best_streak, run)
            else:
                run = 0
            cursor += timedelta(days=1)

    current_streak = 0
    cursor = today
    if days_totals.get(cursor.isoformat(), 0) < productive_seconds:
        yesterday = cursor - timedelta(days=1)
        if days_totals.get(yesterday.isoformat(), 0) >= productive_seconds:
            cursor = yesterday
        else:
            return 0, best_streak, productive_days

    while days_totals.get(cursor.isoformat(), 0) >= productive_seconds:
        current_streak += 1
        cursor -= timedelta(days=1)

    return current_streak, best_streak, productive_days


def build_snapshot(activity_path: Path, config: dict, mode: str = "card", today: date | None = None) -> dict:
    today = today or date.today()
    ledger = load_ledger(activity_path)
    days_map = ledger.get("days", {})
    excluded_apps = config["excludedApps"]
    productive_seconds = config["productiveSeconds"]
    weeks = 24 if mode == "workbench" else config["weeksToShow"]

    # Normalize totals for all recorded days cleanly
    normalized_days: dict[str, tuple[int, list[dict]]] = {}
    totals_only: dict[str, int] = {}
    for key, raw_day in days_map.items():
        if not isinstance(raw_day, dict):
            continue
        sec, apps = normalize_day_apps(raw_day, excluded_apps)
        normalized_days[key] = (sec, apps)
        totals_only[key] = sec

    current_streak, best_streak, productive_days = compute_streaks(totals_only, today, productive_seconds)

    # Align grid so column 0 begins on a Monday and the final week contains today.
    current_monday = today - timedelta(days=today.weekday())
    start_monday = current_monday - timedelta(weeks=weeks - 1)

    grid_days: list[dict] = []
    months: list[dict] = []
    last_month = None
    last_active_date = today.isoformat()

    total_slots = weeks * 7
    for idx in range(total_slots):
        d = start_monday + timedelta(days=idx)
        iso = d.isoformat()
        col = idx // 7
        if d.weekday() == 0 and d.month != last_month:
            months.append({"column": col, "label": MONTH_NAMES[d.month - 1]})
            last_month = d.month

        if d > today:
            sec, apps, level = 0, [], 0
        else:
            sec, apps = normalized_days.get(iso, (0, []))
            level = compute_level(sec, productive_seconds)
            if sec > 0:
                last_active_date = iso

        grid_days.append(
            {
                "date": iso,
                "weekday": d.weekday(),
                "seconds": sec,
                "level": level,
                "title": format_day_title(d),
                "durationLabel": format_duration(sec),
                "topApps": apps[: (8 if mode == "workbench" else 4)],
            }
        )

    today_iso = today.isoformat()
    today_sec, today_apps = normalized_days.get(today_iso, (0, []))
    selected_date = today_iso if today_sec > 0 else last_active_date

    badge = f"{format_duration(today_sec)}" if today_sec > 0 else "本地记录中"
    summary = (
        f"今日活跃 {format_duration(today_sec)} · 连续 {current_streak} 天 · 高效 {productive_days} 天（纯本地零权限）"
        if today_sec > 0 or productive_days > 0
        else "已开启事件驱动本机活跃记录 · 切屏与用机将自动点亮热力图（纯本地零权限）"
    )

    snapshot = {
        "badge": badge,
        "tone": "ok" if today_sec >= productive_seconds else "accent",
        "summary": summary,
        "metrics": [
            {"label": "今日活跃", "value": format_duration(today_sec), "tone": "ok" if today_sec > 0 else "accent"},
            {"label": "当前连续", "value": f"{current_streak} 天", "tone": "accent" if current_streak > 0 else None},
            {"label": "历史最长", "value": f"{best_streak} 天", "tone": None},
        ],
        "heatmap": {
            "weeks": weeks,
            "days": grid_days,
            "months": months,
            "selectedDate": selected_date,
            "currentStreak": current_streak,
            "bestStreak": best_streak,
            "productiveDays": productive_days,
            "footnote": "仅统计本机前台激活时长，从不离开这台 Mac",
        },
        "items": [
            {"label": app["name"], "detail": app["label"], "tone": "accent" if idx == 0 else None}
            for idx, app in enumerate(today_apps[:3])
        ]
        if mode == "workbench"
        else [],
        "updatedAt": datetime.now(timezone.utc).isoformat(),
    }

    if mode == "workbench":
        snapshot["state"] = {
            "todaySeconds": today_sec,
            "todayFormatted": format_duration(today_sec),
            "currentStreak": current_streak,
            "bestStreak": best_streak,
            "productiveDays": productive_days,
            "productiveThresholdLabel": format_duration(productive_seconds),
            "topApps7d": aggregate_period_apps(days_map, today, 7, excluded_apps),
            "topApps30d": aggregate_period_apps(days_map, today, 30, excluded_apps),
            "runningAppsUptime": collect_running_apps_uptime(excluded_apps),
            "storagePath": str(activity_path),
        }

    return snapshot


def clear_history(activity_path: Path) -> dict:
    activity_path.parent.mkdir(parents=True, exist_ok=True)
    payload = {"schemaVersion": 1, "updatedAt": datetime.now(timezone.utc).isoformat(), "days": {}}
    fd, tmp_name = tempfile.mkstemp(prefix=".activity-", suffix=".tmp", dir=str(activity_path.parent))
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            json.dump(payload, handle, ensure_ascii=False, indent=2)
        os.chmod(tmp_name, 0o600)
        os.replace(tmp_name, activity_path)
    finally:
        if os.path.exists(tmp_name):
            try:
                os.unlink(tmp_name)
            except OSError:
                pass
    return {"ok": True, "message": "已清空本地 Mac 活跃热力图历史记录"}


def main() -> int:
    parser = argparse.ArgumentParser(description="EdgeDeck Mac Activity Heatmap extension")
    parser.add_argument("command", nargs="?", default="status", choices=["status", "clear_history"])
    parser.add_argument("--mode", default="card", choices=["card", "workbench"])
    args = parser.parse_args()

    activity_path = default_activity_path()
    config = load_config()
    if args.command == "clear_history":
        result = clear_history(activity_path)
    else:
        result = build_snapshot(activity_path, config, mode=args.mode)

    sys.stdout.write(json.dumps(result, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
