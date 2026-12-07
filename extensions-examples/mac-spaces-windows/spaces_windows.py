#!/usr/bin/env python3
"""EdgeDeck Official Zero-TCC Mac Spaces & Window Switcher Extension (manifest v2).

Python 3.9+ stdlib only. Zero Accessibility / Screen Recording TCC.
Reads macOS spaces plist gracefully via plistlib, lists running GUI apps via
lsappinfo, opens Mission Control, and manages user-defined Workspace Scenes.
"""

from __future__ import annotations

import argparse
import datetime as dt
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile
from typing import Any

DEFAULT_CONFIG: dict[str, Any] = {
    "hideBackgroundAgents": True,
}

HONEST_COPY = "零权限版：多桌面概览 + 应用速切 + 工作区场景（不申请屏幕录制权限）"
MAX_CONFIG_BYTES = 65536
MAX_SCENES = 30
MAX_APPS_PER_SCENE = 20

_LS_HEADER_RE = re.compile(r'^\s*\d+\)\s+"([^"]+)"\s+ASN:')
_LS_PID_TYPE_RE = re.compile(r'\bpid\s*=\s*(\d+).*?\btype="([^"]+)"')
_LS_BUNDLE_ID_RE = re.compile(r'bundleID="([^"]+)"')
_LS_BUNDLE_PATH_RE = re.compile(r'bundle path="([^"]+)"')
_BUNDLE_ID_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{1,127}$")


def _now_iso() -> str:
    return dt.datetime.now().astimezone().isoformat(timespec="seconds")


def default_spaces_plist_path() -> Path:
    return Path.home() / "Library" / "Preferences" / "com.apple.spaces.plist"


def default_scenes_path(env: dict[str, str] | None = None) -> Path:
    source = os.environ if env is None else env
    data_dir = source.get("EDGEDECK_WIDGET_DATA_DIR", "").strip()
    if data_dir:
        return Path(data_dir) / "scenes.json"
    return (
        Path.home()
        / "Library"
        / "Application Support"
        / "EdgeDeck"
        / "WidgetData"
        / "mac-spaces-windows"
        / "scenes.json"
    )


def sanitize_config(raw: Any) -> dict[str, Any]:
    data = raw if isinstance(raw, dict) else {}
    hide_bg = data.get("hideBackgroundAgents")
    if not isinstance(hide_bg, bool):
        hide_bg = bool(DEFAULT_CONFIG["hideBackgroundAgents"])
    return {"hideBackgroundAgents": hide_bg}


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


def _run_cmd(args: list[str], *, timeout: float = 4.0) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        args,
        capture_output=True,
        text=True,
        timeout=timeout,
        check=False,
    )


def _space_type_label(space_type: int) -> str:
    if space_type == 0:
        return "桌面"
    if space_type == 4:
        return "全屏应用"
    return "空间"


def read_spaces_configuration(plist_path: Path | None = None) -> dict[str, Any]:
    """Safely read com.apple.spaces.plist; gracefully degrade to empty displays if unreadable."""
    target = plist_path if plist_path is not None else default_spaces_plist_path()
    try:
        if not target.is_file():
            return {"available": False, "displays": [], "totalSpaces": 0, "note": "未找到系统空间配置，已自动降级为应用速切模式"}
        raw_bytes = target.read_bytes()
        data = plistlib.loads(raw_bytes)
    except Exception:
        return {"available": False, "displays": [], "totalSpaces": 0, "note": "系统空间配置当前不可读，已自动降级为应用速切模式"}

    if not isinstance(data, dict):
        return {"available": False, "displays": [], "totalSpaces": 0, "note": "系统空间配置格式异常"}

    sdc = data.get("SpacesDisplayConfiguration")
    if not isinstance(sdc, dict):
        return {"available": False, "displays": [], "totalSpaces": 0, "note": "未检测到 SpacesDisplayConfiguration"}

    mgmt = sdc.get("Management Data")
    monitors = mgmt.get("Monitors") if isinstance(mgmt, dict) else None
    if not isinstance(monitors, list):
        return {"available": False, "displays": [], "totalSpaces": 0, "note": "未检测到显示器空间记录"}

    displays: list[dict[str, Any]] = []
    total_spaces = 0
    for mon in monitors:
        if not isinstance(mon, dict):
            continue
        raw_spaces = mon.get("Spaces")
        if not isinstance(raw_spaces, list) or not raw_spaces:
            continue

        display_id = str(mon.get("Display Identifier", "") or "").strip() or f"Display-{len(displays) + 1}"
        current_space_obj = mon.get("Current Space")
        current_id = current_space_obj.get("ManagedSpaceID") if isinstance(current_space_obj, dict) else None

        spaces_list: list[dict[str, Any]] = []
        desktop_counter = 0
        for idx, sp in enumerate(raw_spaces):
            if not isinstance(sp, dict):
                continue
            sp_id = sp.get("ManagedSpaceID")
            sp_type = int(sp.get("type", 0) or 0)
            if sp_type == 0:
                desktop_counter += 1
                label = f"桌面 {desktop_counter}"
            else:
                label = f"{_space_type_label(sp_type)} {idx + 1}"
            is_current = current_id is not None and sp_id == current_id
            spaces_list.append({
                "index": idx + 1,
                "spaceId": sp_id,
                "type": sp_type,
                "typeLabel": _space_type_label(sp_type),
                "label": label,
                "isCurrent": is_current,
            })

        if not spaces_list:
            continue
        total_spaces += len(spaces_list)
        display_label = "主显示器" if display_id.lower() == "main" else f"外接显示器 {len(displays) + 1}"
        displays.append({
            "displayId": display_id,
            "label": display_label,
            "currentSpaceId": current_id,
            "spaces": spaces_list,
        })

    return {
        "available": True,
        "displays": displays,
        "totalSpaces": total_spaces,
        "note": "",
    }


def parse_lsappinfo_apps(text: str, *, hide_background_agents: bool = True) -> list[dict[str, Any]]:
    """Parse `lsappinfo list` output into clean GUI app entries (zero TCC)."""
    entries: list[dict[str, Any]] = []
    current: dict[str, Any] | None = None

    def flush(item: dict[str, Any] | None) -> None:
        if not item:
            return
        app_type = str(item.get("type", "") or "")
        name = str(item.get("name", "") or "").strip()
        bundle_id = str(item.get("bundleID", "") or "").strip()
        bundle_path = str(item.get("bundlePath", "") or "").strip()
        pid = item.get("pid")
        is_front = bool(item.get("isFront", False))

        if not name:
            return
        if hide_background_agents:
            if app_type != "Foreground":
                return
        else:
            if app_type not in ("Foreground", "UIElement"):
                return
            if app_type == "UIElement" and ".app" not in bundle_path:
                return

        entries.append({
            "name": name,
            "bundleID": bundle_id,
            "bundlePath": bundle_path,
            "pid": pid if isinstance(pid, int) else 0,
            "type": app_type,
            "isFront": is_front,
        })

    for line in (text or "").splitlines():
        hm = _LS_HEADER_RE.match(line)
        if hm:
            flush(current)
            current = {
                "name": hm.group(1),
                "isFront": "(in front)" in line,
            }
            continue
        if current is None:
            continue
        if "bundleID=" in line:
            m = _LS_BUNDLE_ID_RE.search(line)
            if m:
                current["bundleID"] = m.group(1)
        elif "bundle path=" in line:
            m = _LS_BUNDLE_PATH_RE.search(line)
            if m:
                current["bundlePath"] = m.group(1)
        elif "pid =" in line or "pid=" in line:
            m = _LS_PID_TYPE_RE.search(line)
            if m:
                current["pid"] = int(m.group(1))
                current["type"] = m.group(2)

    flush(current)

    deduped: dict[str, dict[str, Any]] = {}
    for entry in entries:
        key = (entry["bundleID"] or entry["name"]).lower()
        prev = deduped.get(key)
        if prev is None:
            deduped[key] = entry
        elif entry["isFront"] and not prev["isFront"]:
            deduped[key] = entry
        elif entry["type"] == "Foreground" and prev["type"] != "Foreground":
            deduped[key] = entry

    ordered = sorted(
        deduped.values(),
        key=lambda a: (not a["isFront"], a["type"] != "Foreground", a["name"].lower()),
    )
    return ordered


def collect_running_apps(*, hide_background_agents: bool = True, lsappinfo_text: str | None = None) -> list[dict[str, Any]]:
    text = lsappinfo_text
    if text is None:
        try:
            res = _run_cmd(["/usr/bin/lsappinfo", "list"], timeout=3.5)
            text = res.stdout if res.returncode == 0 else ""
        except (OSError, subprocess.TimeoutExpired):
            text = ""
    return parse_lsappinfo_apps(text, hide_background_agents=hide_background_agents)


def _validate_bundle_id(raw: Any) -> str | None:
    if not isinstance(raw, str):
        return None
    cleaned = raw.strip()
    if cleaned and _BUNDLE_ID_RE.match(cleaned):
        return cleaned
    return None


def _validate_app_name(raw: Any) -> str | None:
    if not isinstance(raw, str):
        return None
    cleaned = raw.strip()
    if not cleaned or len(cleaned) > 120:
        return None
    if cleaned.startswith("-"):
        return None
    if any(ord(ch) < 32 or ch in ("/", "\x00") for ch in cleaned):
        return None
    return cleaned


def _validate_scene_name(raw: Any) -> tuple[str | None, str | None]:
    if not isinstance(raw, str):
        return None, "请输入场景名称"
    cleaned = raw.strip()
    if not cleaned:
        return None, "场景名称不能为空"
    if len(cleaned) > 60:
        return None, "场景名称不能超过 60 个字符"
    if any(ord(ch) < 32 for ch in cleaned):
        return None, "场景名称包含非法控制字符"
    return cleaned, None


def load_scenes(scenes_path: Path) -> list[dict[str, Any]]:
    if not scenes_path.is_file():
        return []
    try:
        parsed = json.loads(scenes_path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        return []
    raw_scenes = parsed.get("scenes") if isinstance(parsed, dict) else None
    if not isinstance(raw_scenes, list):
        return []
    valid: list[dict[str, Any]] = []
    for item in raw_scenes:
        if not isinstance(item, dict):
            continue
        name, err = _validate_scene_name(item.get("name"))
        if err or not name:
            continue
        apps_clean = _normalize_scene_apps(item.get("apps"))
        if not apps_clean:
            continue
        valid.append({
            "name": name,
            "apps": apps_clean,
            "updatedAt": str(item.get("updatedAt", "") or ""),
        })
    return valid[:MAX_SCENES]


def _write_scenes_atomic(scenes_path: Path, scenes: list[dict[str, Any]]) -> None:
    scenes_path.parent.mkdir(parents=True, exist_ok=True)
    payload = {
        "schemaVersion": 1,
        "updatedAt": _now_iso(),
        "scenes": scenes[:MAX_SCENES],
    }
    fd, tmp_name = tempfile.mkstemp(prefix=".scenes-", suffix=".tmp", dir=str(scenes_path.parent))
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            json.dump(payload, handle, ensure_ascii=False, indent=2)
        os.chmod(tmp_name, 0o600)
        os.replace(tmp_name, scenes_path)
    finally:
        if os.path.exists(tmp_name):
            try:
                os.unlink(tmp_name)
            except OSError:
                pass


def _normalize_scene_apps(raw_apps: Any) -> list[dict[str, str]]:
    if not isinstance(raw_apps, list):
        return []
    seen: set[str] = set()
    normalized: list[dict[str, str]] = []
    for item in raw_apps:
        bundle_id = None
        name = None
        if isinstance(item, str):
            maybe_bid = _validate_bundle_id(item)
            if maybe_bid and "." in maybe_bid:
                bundle_id = maybe_bid
                name = maybe_bid.rsplit(".", 1)[-1]
            else:
                name = _validate_app_name(item)
        elif isinstance(item, dict):
            bundle_id = _validate_bundle_id(item.get("bundleID"))
            name = _validate_app_name(item.get("name"))
            if not name and bundle_id:
                name = bundle_id.rsplit(".", 1)[-1]
        if not bundle_id and not name:
            continue
        key = (bundle_id or name or "").lower()
        if key in seen:
            continue
        seen.add(key)
        normalized.append({"bundleID": bundle_id or "", "name": name or (bundle_id or "")})
        if len(normalized) >= MAX_APPS_PER_SCENE:
            break
    return normalized


def build_snapshot(
    config: dict[str, Any],
    *,
    mode: str = "card",
    plist_path: Path | None = None,
    scenes_path: Path | None = None,
    lsappinfo_text: str | None = None,
) -> dict[str, Any]:
    hide_bg = bool(config.get("hideBackgroundAgents", True))
    spaces_info = read_spaces_configuration(plist_path)
    apps = collect_running_apps(hide_background_agents=hide_bg, lsappinfo_text=lsappinfo_text)
    scenes = load_scenes(scenes_path if scenes_path is not None else default_scenes_path())

    displays = spaces_info["displays"]
    total_spaces = int(spaces_info["totalSpaces"])
    front_app = next((a["name"] for a in apps if a["isFront"]), apps[0]["name"] if apps else "—")

    badge = f"{len(apps)} 应用 · {total_spaces} 空间" if total_spaces > 0 else f"{len(apps)} 运行中应用"
    summary = (
        f"当前聚焦 {front_app} · {len(displays)} 块屏幕 / {total_spaces} 个桌面空间 · {len(scenes)} 个场景"
        if total_spaces > 0
        else f"当前聚焦 {front_app} · {len(apps)} 个前台应用 · {len(scenes)} 个场景（{HONEST_COPY}）"
    )

    metrics = [
        {"label": "运行应用", "value": f"{len(apps)} 个", "tone": "accent" if apps else "neutral"},
        {"label": "桌面空间", "value": f"{total_spaces} 个" if total_spaces else "降级模式", "tone": "ok" if total_spaces else "neutral"},
        {"label": "工作区场景", "value": f"{len(scenes)} 个", "tone": "ok" if scenes else "neutral"},
        {"label": "当前聚焦", "value": front_app, "tone": "accent"},
    ]

    items: list[dict[str, Any]] = []
    for scene in scenes[:2]:
        items.append({
            "id": f"scene:{scene['name']}",
            "label": f"场景 · {scene['name']}",
            "detail": f"一键切换 {len(scene['apps'])} 个应用",
            "tone": "ok",
            "action": "activate_scene",
            "params": {"name": scene["name"]},
        })
    for app in apps[: max(0, 6 - len(items))]:
        params_obj: dict[str, str] = {"name": app["name"]}
        if app["bundleID"]:
            params_obj["bundleID"] = app["bundleID"]
        items.append({
            "id": app["bundleID"] or app["name"],
            "label": app["name"],
            "detail": "当前前台" if app["isFront"] else (app["bundleID"] or app["type"]),
            "tone": "accent" if app["isFront"] else "neutral",
            "action": "activate_app",
            "params": params_obj,
        })

    payload: dict[str, Any] = {
        "badge": badge,
        "tone": "ok" if apps else "neutral",
        "summary": summary,
        "metrics": metrics,
        "items": items,
        "updatedAt": _now_iso(),
        "config": config,
    }
    if mode == "workbench":
        payload["state"] = {
            "honestNotice": HONEST_COPY,
            "spacesAvailable": spaces_info["available"],
            "spacesNote": spaces_info["note"],
            "displays": displays,
            "totalSpaces": total_spaces,
            "apps": apps,
            "scenes": scenes,
            "frontApp": front_app,
        }
    return payload


def _build_open_app_command(bundle_id: str | None, name: str | None) -> tuple[list[str] | None, str | None]:
    valid_bid = _validate_bundle_id(bundle_id) if bundle_id is not None else None
    valid_name = _validate_app_name(name) if name is not None else None
    if valid_bid:
        return ["/usr/bin/open", "-b", valid_bid], None
    if valid_name:
        return ["/usr/bin/open", "-a", valid_name], None
    return None, "请提供合法的 bundleID 或应用名称"


def action_activate_app(params: dict[str, Any], env: dict[str, str] | None = None) -> tuple[int, dict[str, Any]]:
    cmd, err = _build_open_app_command(params.get("bundleID"), params.get("name"))
    if err or cmd is None:
        return 2, {"ok": False, "error": err or "应用参数非法"}

    target_label = str(params.get("name") or params.get("bundleID") or "")
    if is_dry_run(params, env):
        return 0, {"ok": True, "dryRun": True, "command": cmd, "message": f"试运行：将切换至 {target_label}"}

    try:
        res = _run_cmd(cmd, timeout=4.0)
    except (OSError, subprocess.TimeoutExpired) as exc:
        return 1, {"ok": False, "error": f"切换应用失败：{exc}"}
    if res.returncode != 0:
        return 1, {"ok": False, "error": (res.stderr or "").strip() or f"无法切换至 {target_label}"}
    return 0, {"ok": True, "message": f"已切换至 {target_label}"}


def action_mission_control(params: dict[str, Any], env: dict[str, str] | None = None) -> tuple[int, dict[str, Any]]:
    cmd = ["/usr/bin/open", "-a", "Mission Control"]
    if is_dry_run(params, env):
        return 0, {"ok": True, "dryRun": True, "command": cmd, "message": "试运行：将打开调度中心 (Mission Control)"}

    try:
        res = _run_cmd(cmd, timeout=4.0)
    except (OSError, subprocess.TimeoutExpired) as exc:
        return 1, {"ok": False, "error": f"打开调度中心失败：{exc}"}
    if res.returncode != 0:
        return 1, {"ok": False, "error": (res.stderr or "").strip() or "打开调度中心失败"}
    return 0, {"ok": True, "message": "已打开调度中心 (Mission Control)"}


def action_save_scene(params: dict[str, Any], scenes_path: Path) -> tuple[int, dict[str, Any]]:
    name, err = _validate_scene_name(params.get("name"))
    if err or name is None:
        return 2, {"ok": False, "error": err or "场景名称非法"}

    apps = _normalize_scene_apps(params.get("apps"))
    if not apps:
        return 2, {"ok": False, "error": "请至少选择 1 个有效应用保存到场景"}

    scenes = load_scenes(scenes_path)
    updated = False
    new_entry = {"name": name, "apps": apps, "updatedAt": _now_iso()}
    for idx, existing in enumerate(scenes):
        if existing["name"].lower() == name.lower():
            scenes[idx] = new_entry
            updated = True
            break
    if not updated:
        if len(scenes) >= MAX_SCENES:
            return 2, {"ok": False, "error": f"工作区场景已达上限（最多 {MAX_SCENES} 个）"}
        scenes.append(new_entry)

    try:
        _write_scenes_atomic(scenes_path, scenes)
    except OSError as exc:
        return 1, {"ok": False, "error": f"保存场景失败：{exc}"}

    return 0, {
        "ok": True,
        "scene": new_entry,
        "scenesCount": len(scenes),
        "message": f"已{'更新' if updated else '保存'}场景「{name}」（含 {len(apps)} 个应用）",
    }


def action_activate_scene(
    params: dict[str, Any],
    scenes_path: Path,
    env: dict[str, str] | None = None,
) -> tuple[int, dict[str, Any]]:
    name, err = _validate_scene_name(params.get("name"))
    if err or name is None:
        return 2, {"ok": False, "error": err or "请指定要切换的场景名称"}

    scenes = load_scenes(scenes_path)
    target = next((s for s in scenes if s["name"].lower() == name.lower()), None)
    if target is None:
        return 1, {"ok": False, "error": f"未找到工作区场景「{name}」"}

    dry = is_dry_run(params, env)
    activated: list[str] = []
    failed: list[str] = []
    commands: list[list[str]] = []

    for app in target["apps"]:
        cmd, cmd_err = _build_open_app_command(app.get("bundleID") or None, app.get("name") or None)
        label = app.get("name") or app.get("bundleID") or ""
        if cmd_err or cmd is None:
            failed.append(label)
            continue
        commands.append(cmd)
        if dry:
            activated.append(label)
            continue
        try:
            res = _run_cmd(cmd, timeout=3.5)
            if res.returncode == 0:
                activated.append(label)
            else:
                failed.append(label)
        except (OSError, subprocess.TimeoutExpired):
            failed.append(label)

    if dry:
        return 0, {
            "ok": True,
            "dryRun": True,
            "scene": target["name"],
            "activated": activated,
            "commands": commands,
            "message": f"试运行：将切换场景「{target['name']}」（{len(activated)} 个应用）",
        }

    ok = len(activated) > 0
    msg = f"已切换至场景「{target['name']}」（唤醒 {len(activated)} 个应用" + (f"，{len(failed)} 个失败" if failed else "") + "）"
    return (0 if ok else 1), {"ok": ok, "scene": target["name"], "activated": activated, "failed": failed, "message": msg}


def action_delete_scene(params: dict[str, Any], scenes_path: Path) -> tuple[int, dict[str, Any]]:
    name, err = _validate_scene_name(params.get("name"))
    if err or name is None:
        return 2, {"ok": False, "error": err or "请指定要删除的场景名称"}

    scenes = load_scenes(scenes_path)
    remaining = [s for s in scenes if s["name"].lower() != name.lower()]
    if len(remaining) == len(scenes):
        return 1, {"ok": False, "error": f"未找到工作区场景「{name}」"}

    try:
        _write_scenes_atomic(scenes_path, remaining)
    except OSError as exc:
        return 1, {"ok": False, "error": f"删除场景失败：{exc}"}

    return 0, {"ok": True, "scenesCount": len(remaining), "message": f"已删除场景「{name}」"}


def dispatch(argv: list[str], env: dict[str, str] | None = None) -> tuple[int, dict[str, Any]]:
    parser = argparse.ArgumentParser(description="EdgeDeck Mac Spaces & Window Switcher extension")
    parser.add_argument(
        "command",
        nargs="?",
        default="status",
        choices=[
            "status",
            "refresh",
            "activate_app",
            "mission_control",
            "save_scene",
            "activate_scene",
            "delete_scene",
        ],
    )
    parser.add_argument("--mode", default="card", choices=["card", "workbench"])
    args = parser.parse_args(argv[1:])

    config = load_config(env)
    params = load_params(env)
    scenes_path = default_scenes_path(env)

    if args.command in ("status", "refresh"):
        return 0, build_snapshot(config, mode=args.mode, scenes_path=scenes_path)
    if args.command == "activate_app":
        return action_activate_app(params, env=env)
    if args.command == "mission_control":
        return action_mission_control(params, env=env)
    if args.command == "save_scene":
        return action_save_scene(params, scenes_path)
    if args.command == "activate_scene":
        return action_activate_scene(params, scenes_path, env=env)
    if args.command == "delete_scene":
        return action_delete_scene(params, scenes_path)
    return 2, {"ok": False, "error": f"Unknown command: {args.command}"}


def main(argv: list[str] | None = None) -> int:
    code, payload = dispatch(sys.argv if argv is None else argv)
    sys.stdout.write(json.dumps(payload, ensure_ascii=False))
    return code


if __name__ == "__main__":
    raise SystemExit(main())
