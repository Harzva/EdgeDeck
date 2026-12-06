#!/usr/bin/env python3
"""EdgeDeck Official Zero-TCC System Controls Extension (manifest v2).

Zero third-party dependencies (Python 3 stdlib only).
Strictly zero-TCC: NEVER calls osascript, System Events, or private CGS APIs.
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
import tempfile
import time
from pathlib import Path
from typing import Any

ALL_MODULES: tuple[str, ...] = (
    "caffeinate",
    "hidden_files",
    "network_proxy",
    "clipboard",
    "settings_links",
)

DEFAULT_CONFIG: dict[str, Any] = {
    "enabledModules": list(ALL_MODULES),
    "caffeinateMinutes": 60,
    "defaultSettingsTarget": "appearance",
    "showProxyAddress": True,
    "compactCardMode": False,
    "customSettingsLabel": "系统设置",
}

SETTINGS_ALLOWLIST: dict[str, dict[str, str]] = {
    "appearance": {
        "title": "外观",
        "icon": "circle.lefthalf.filled",
        "url": "x-apple.systempreferences:com.apple.Appearance-Settings.extension",
    },
    "sound": {
        "title": "声音",
        "icon": "speaker.wave.2",
        "url": "x-apple.systempreferences:com.apple.Sound-Settings.extension",
    },
    "network": {
        "title": "网络",
        "icon": "network",
        "url": "x-apple.systempreferences:com.apple.Network-Settings.extension",
    },
    "displays": {
        "title": "显示器",
        "icon": "display",
        "url": "x-apple.systempreferences:com.apple.Displays-Settings.extension",
    },
    "bluetooth": {
        "title": "蓝牙",
        "icon": "bolt.horizontal.circle",
        "url": "x-apple.systempreferences:com.apple.BluetoothSettings",
    },
    "privacy": {
        "title": "隐私与安全性",
        "icon": "hand.raised",
        "url": "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension",
    },
}

MAX_CONFIG_BYTES = 65536


def _now_iso() -> str:
    return dt.datetime.now().astimezone().isoformat(timespec="seconds")


def load_params(env: dict[str, str] | None = None) -> dict[str, Any]:
    source = os.environ if env is None else env
    raw = source.get("EDGEDECK_EXT_PARAMS_JSON") or source.get("HARVIS_EXT_PARAMS_JSON") or "{}"
    try:
        parsed = json.loads(raw)
        return parsed if isinstance(parsed, dict) else {}
    except (TypeError, json.JSONDecodeError):
        return {}


def sanitize_config(raw: Any) -> dict[str, Any]:
    data = raw if isinstance(raw, dict) else {}

    raw_modules = data.get("enabledModules")
    if isinstance(raw_modules, list):
        seen: set[str] = set()
        modules: list[str] = []
        for item in raw_modules:
            if isinstance(item, str) and item in ALL_MODULES and item not in seen:
                seen.add(item)
                modules.append(item)
    else:
        modules = list(ALL_MODULES)

    raw_minutes = data.get("caffeinateMinutes", DEFAULT_CONFIG["caffeinateMinutes"])
    minutes = int(DEFAULT_CONFIG["caffeinateMinutes"])
    if isinstance(raw_minutes, (int, float)) and not isinstance(raw_minutes, bool) and math.isfinite(raw_minutes):
        rounded = int(round(raw_minutes))
        if rounded <= 0:
            minutes = 0
        else:
            minutes = max(15, min(480, rounded))

    raw_target = data.get("defaultSettingsTarget")
    if isinstance(raw_target, str) and raw_target.strip().lower() in SETTINGS_ALLOWLIST:
        default_target = raw_target.strip().lower()
    else:
        default_target = str(DEFAULT_CONFIG["defaultSettingsTarget"])

    show_proxy = data.get("showProxyAddress")
    if not isinstance(show_proxy, bool):
        show_proxy = bool(DEFAULT_CONFIG["showProxyAddress"])

    compact = data.get("compactCardMode")
    if not isinstance(compact, bool):
        compact = bool(DEFAULT_CONFIG["compactCardMode"])

    raw_label = data.get("customSettingsLabel")
    if isinstance(raw_label, str):
        label = raw_label.strip()[:32] or str(DEFAULT_CONFIG["customSettingsLabel"])
    else:
        label = str(DEFAULT_CONFIG["customSettingsLabel"])

    return {
        "enabledModules": modules,
        "caffeinateMinutes": minutes,
        "defaultSettingsTarget": default_target,
        "showProxyAddress": show_proxy,
        "compactCardMode": compact,
        "customSettingsLabel": label,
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


def is_dry_run(params: dict[str, Any], env: dict[str, str] | None = None) -> bool:
    source = os.environ if env is None else env
    if params.get("dryRun") is True:
        return True
    return source.get("EDGEDECK_DRY_RUN", "").strip().lower() in ("1", "true", "yes")


def state_file_path(env: dict[str, str] | None = None) -> Path:
    source = os.environ if env is None else env
    override = source.get("EDGEDECK_SYSTEM_CONTROLS_STATE_FILE", "").strip()
    if override:
        return Path(override).expanduser()
    tmp_dir = source.get("TMPDIR") or tempfile.gettempdir()
    return Path(tmp_dir) / "edgedeck-system-controls-caffeinate.json"


def _run_cmd(args: list[str], *, timeout: float = 4.0, input_bytes: bytes | None = None) -> subprocess.CompletedProcess[bytes]:
    return subprocess.run(
        args,
        input=input_bytes,
        capture_output=True,
        timeout=timeout,
        check=False,
    )


def _is_verified_caffeinate_pid(pid: int) -> bool:
    if not isinstance(pid, int) or pid <= 1:
        return False
    try:
        os.kill(pid, 0)
    except OSError:
        return False
    try:
        res = _run_cmd(["/bin/ps", "-p", str(pid), "-o", "comm=,args="], timeout=2.0)
        if res.returncode != 0:
            return False
        info = res.stdout.decode("utf-8", errors="replace").strip().lower()
        return "caffeinate" in info
    except (OSError, subprocess.SubprocessError):
        return False


def read_caffeinate_state(env: dict[str, str] | None = None, *, verify_pid: bool = True) -> dict[str, Any]:
    path = state_file_path(env)
    if not path.is_file():
        return {"active": False, "pid": None, "minutes": None, "expiresAt": None}
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
        if not isinstance(data, dict):
            return {"active": False, "pid": None, "minutes": None, "expiresAt": None}
    except (OSError, json.JSONDecodeError):
        return {"active": False, "pid": None, "minutes": None, "expiresAt": None}

    pid = data.get("pid")
    if not isinstance(pid, int) or pid <= 1:
        return {"active": False, "pid": None, "minutes": None, "expiresAt": None}

    if verify_pid and not _is_verified_caffeinate_pid(pid):
        try:
            path.unlink(missing_ok=True)
        except OSError:
            pass
        return {"active": False, "pid": None, "minutes": None, "expiresAt": None}

    expires_ts = data.get("expiresAtUnix")
    remaining_min: int | None = None
    if isinstance(expires_ts, (int, float)) and math.isfinite(expires_ts):
        rem_sec = max(0.0, float(expires_ts) - time.time())
        remaining_min = int(math.ceil(rem_sec / 60.0))

    return {
        "active": True,
        "pid": pid,
        "hostPid": data.get("hostPid"),
        "minutes": data.get("minutes"),
        "remainingMinutes": remaining_min,
        "startedAt": data.get("startedAt"),
        "expiresAt": data.get("expiresAt"),
    }


def _write_state_atomic(path: Path, payload: dict[str, Any]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(prefix=".edgedeck-caff-", dir=str(path.parent))
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            json.dump(payload, handle, ensure_ascii=False, indent=2)
        os.chmod(tmp_name, 0o600)
        os.replace(tmp_name, path)
    except Exception:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise


def _resolve_host_pid(env: dict[str, str] | None = None) -> int | None:
    source = os.environ if env is None else env
    raw = source.get("EDGEDECK_HOST_PID", "").strip()
    if not raw or not raw.isdigit():
        return None
    pid = int(raw)
    if pid <= 1:
        return None
    try:
        os.kill(pid, 0)
        return pid
    except OSError:
        return None


def build_caffeinate_command(minutes: int, host_pid: int | None) -> list[str]:
    cmd = ["/usr/bin/caffeinate", "-di"]
    if minutes > 0:
        cmd.extend(["-t", str(minutes * 60)])
    if host_pid is not None and host_pid > 1:
        cmd.extend(["-w", str(host_pid)])
    return cmd


def get_hidden_files_state() -> bool:
    try:
        res = _run_cmd(["/usr/bin/defaults", "read", "com.apple.finder", "AppleShowAllFiles"], timeout=3.0)
        if res.returncode != 0:
            return False
        raw = res.stdout.decode("utf-8", errors="replace").strip().lower()
        return raw in ("1", "true", "yes")
    except (OSError, subprocess.SubprocessError):
        return False


def _sanitize_host(raw: str) -> str:
    cleaned = raw.strip()
    if "@" in cleaned:
        cleaned = cleaned.rsplit("@", 1)[-1]
    cleaned = cleaned.split("?", 1)[0].split("#", 1)[0]
    cleaned = re.sub(r"[^A-Za-z0-9._:\-\[\]]", "", cleaned)
    return cleaned[:64]


def parse_scutil_nwi(text: str) -> dict[str, Any]:
    interfaces: list[str] = []
    primary_if = ""
    primary_ip = ""
    reachable = False

    for line in text.splitlines():
        stripped = line.strip()
        if stripped.startswith("Network interfaces:"):
            raw_ifs = stripped.split(":", 1)[1].strip()
            interfaces = [tok for tok in raw_ifs.split() if tok]
        if "(Reachable)" in stripped:
            reachable = True

    iface_match = re.search(
        r"^\s+([a-zA-Z0-9]+)\s*:\s*flags\s*:.*?\n(?:\s+address\s*:\s*([0-9a-fA-F.:]+))?",
        text,
        flags=re.MULTILINE,
    )
    if iface_match:
        primary_if = iface_match.group(1) or ""
        primary_ip = iface_match.group(2) or ""

    vpn_ifaces = [name for name in interfaces if name.startswith(("utun", "ppp", "ipsec"))]
    return {
        "online": reachable or bool(primary_ip),
        "primaryInterface": primary_if or (interfaces[0] if interfaces else ""),
        "primaryIP": primary_ip,
        "interfaces": interfaces,
        "vpnActive": bool(vpn_ifaces),
        "vpnInterfaces": vpn_ifaces,
    }


def parse_scutil_proxy(text: str, *, show_address: bool = True) -> dict[str, Any]:
    kv: dict[str, str] = {}
    for line in text.splitlines():
        m = re.match(r"^\s*([A-Za-z0-9_]+)\s*:\s*(.+?)\s*$", line)
        if m:
            kv[m.group(1)] = m.group(2)

    protocols: list[str] = []
    endpoints: list[str] = []

    for label, enable_key, host_key, port_key in (
        ("HTTP", "HTTPEnable", "HTTPProxy", "HTTPPort"),
        ("HTTPS", "HTTPSEnable", "HTTPSProxy", "HTTPSPort"),
        ("SOCKS", "SOCKSEnable", "SOCKSProxy", "SOCKSPort"),
    ):
        if kv.get(enable_key) == "1":
            protocols.append(label)
            host = _sanitize_host(kv.get(host_key, ""))
            port = re.sub(r"[^0-9]", "", kv.get(port_key, ""))[:5]
            if host and port:
                endpoint = f"{host}:{port}"
                if endpoint not in endpoints:
                    endpoints.append(endpoint)

    pac_enabled = kv.get("ProxyAutoConfigEnable") == "1"
    if pac_enabled:
        protocols.append("PAC")

    enabled = bool(protocols)
    if not enabled:
        summary = "直连（未开启系统代理）"
    elif show_address and endpoints:
        summary = f"{'/'.join(protocols)} · {endpoints[0]}"
    else:
        summary = f"{'/'.join(protocols)} · 已启用（地址已隐藏）"

    return {
        "enabled": enabled,
        "protocols": protocols,
        "endpoints": endpoints if show_address else [],
        "pacEnabled": pac_enabled,
        "summary": summary,
    }


def probe_network_and_proxy(*, show_address: bool = True) -> dict[str, Any]:
    nwi_text = ""
    proxy_text = ""
    try:
        nwi_res = _run_cmd(["/usr/sbin/scutil", "--nwi"], timeout=3.0)
        if nwi_res.returncode == 0:
            nwi_text = nwi_res.stdout.decode("utf-8", errors="replace")
    except (OSError, subprocess.SubprocessError):
        pass
    try:
        proxy_res = _run_cmd(["/usr/sbin/scutil", "--proxy"], timeout=3.0)
        if proxy_res.returncode == 0:
            proxy_text = proxy_res.stdout.decode("utf-8", errors="replace")
    except (OSError, subprocess.SubprocessError):
        pass
    return {
        "network": parse_scutil_nwi(nwi_text),
        "proxy": parse_scutil_proxy(proxy_text, show_address=show_address),
    }


def action_status(config: dict[str, Any], env: dict[str, str] | None = None) -> tuple[int, dict[str, Any]]:
    enabled = set(config["enabledModules"])
    compact = bool(config["compactCardMode"])
    show_proxy_addr = bool(config["showProxyAddress"])
    settings_label = str(config["customSettingsLabel"])

    caff_state = read_caffeinate_state(env) if "caffeinate" in enabled else {"active": False}
    hidden_shown = get_hidden_files_state() if "hidden_files" in enabled else False
    net_proxy = probe_network_and_proxy(show_address=show_proxy_addr) if "network_proxy" in enabled else {
        "network": {"online": False, "primaryInterface": "", "primaryIP": "", "interfaces": [], "vpnActive": False, "vpnInterfaces": []},
        "proxy": {"enabled": False, "protocols": [], "endpoints": [], "pacEnabled": False, "summary": ""},
    }

    metrics: list[dict[str, str]] = []
    items: list[dict[str, Any]] = []
    summary_parts: list[str] = []

    if "caffeinate" in enabled:
        if caff_state["active"]:
            rem = caff_state.get("remainingMinutes")
            val = f"剩余 {rem}m" if isinstance(rem, int) and rem > 0 else "常亮中"
            metrics.append({"label": "防休眠", "value": val, "tone": "ok"})
            summary_parts.append(f"防休眠运行中（{val}）")
            detail = f"PID {caff_state['pid']} · 点击停止"
            row_tone = "ok"
        else:
            mins = config["caffeinateMinutes"]
            preset = "不限时" if mins == 0 else f"{mins} 分钟"
            metrics.append({"label": "防休眠", "value": "关闭", "tone": "neutral"})
            detail = f"点击开启（默认 {preset}）"
            row_tone = "neutral"
        items.append({
            "id": "mod-caffeinate",
            "label": "切换防休眠 (Caffeinate)",
            "detail": detail,
            "tone": row_tone,
            "action": "toggle-caffeinate",
        })

    if "hidden_files" in enabled:
        metrics.append({
            "label": "隐藏文件",
            "value": "已显示" if hidden_shown else "已隐藏",
            "tone": "accent" if hidden_shown else "neutral",
        })
        items.append({
            "id": "mod-hidden-files",
            "label": "访达隐藏文件",
            "detail": "当前显示 · 点击隐藏并刷新访达" if hidden_shown else "当前隐藏 · 点击显示并刷新访达",
            "tone": "accent" if hidden_shown else "neutral",
            "action": "toggle-hidden-files",
        })

    if "network_proxy" in enabled:
        net = net_proxy["network"]
        proxy = net_proxy["proxy"]
        net_val = "在线" if net["online"] else "离线"
        if net["online"] and net["primaryInterface"]:
            net_val = f"{net['primaryInterface']}" + (" · VPN" if net["vpnActive"] else "")
        metrics.append({"label": "网络", "value": net_val, "tone": "ok" if net["online"] else "warn"})
        if not compact:
            metrics.append({
                "label": "代理",
                "value": "/".join(proxy["protocols"]) if proxy["enabled"] else "直连",
                "tone": "accent" if proxy["enabled"] else "neutral",
            })
        summary_parts.append(proxy["summary"])
        items.append({
            "id": "mod-network-proxy",
            "label": f"网络与代理（{net_val}）",
            "detail": proxy["summary"],
            "tone": "ok" if net["online"] else "warn",
            "action": "open-settings",
            "params": {"target": "network"},
        })

    if "clipboard" in enabled:
        items.append({
            "id": "mod-clipboard",
            "label": "清空剪贴板",
            "detail": "使用 pbcopy 安全清零当前剪贴板",
            "tone": "neutral",
            "action": "clear-clipboard",
        })

    if "settings_links" in enabled:
        primary_target = str(config.get("defaultSettingsTarget", "appearance"))
        if primary_target not in SETTINGS_ALLOWLIST:
            primary_target = "appearance"
        if compact:
            targets: tuple[str, ...] = (primary_target,)
        else:
            ordered = [primary_target] + [k for k in ("appearance", "sound", "displays", "privacy") if k != primary_target]
            targets = tuple(ordered[:4])
        for key in targets:
            meta = SETTINGS_ALLOWLIST[key]
            items.append({
                "id": f"settings-{key}",
                "label": f"{settings_label} · {meta['title']}",
                "detail": "零权限直达系统设置",
                "tone": "neutral",
                "action": "open-settings",
                "params": {"target": key},
            })

    if compact and len(metrics) > 3:
        metrics = metrics[:3]

    badge = "防休眠中" if caff_state.get("active") else ("已精简" if compact else "零 TCC 就绪")
    tone = "ok" if caff_state.get("active") else "accent"
    summary = " · ".join(summary_parts) if summary_parts else f"已启用 {len(enabled)}/{len(ALL_MODULES)} 个零权限系统模块"

    return 0, {
        "badge": badge,
        "tone": tone,
        "summary": summary,
        "metrics": metrics,
        "items": items,
        "updatedAt": _now_iso(),
        "config": config,
        "state": {
            "caffeinate": caff_state,
            "hiddenFilesShown": hidden_shown,
            "network": net_proxy["network"],
            "proxy": net_proxy["proxy"],
            "settingsLinks": [
                {"id": key, "title": meta["title"], "icon": meta["icon"]}
                for key, meta in SETTINGS_ALLOWLIST.items()
            ],
        },
    }


def action_toggle_caffeinate(
    config: dict[str, Any],
    params: dict[str, Any],
    env: dict[str, str] | None = None,
) -> tuple[int, dict[str, Any]]:
    dry = is_dry_run(params, env)
    state_path = state_file_path(env)
    current = read_caffeinate_state(env, verify_pid=not dry)

    if current["active"]:
        pid = int(current["pid"])
        if not dry:
            if not _is_verified_caffeinate_pid(pid):
                state_path.unlink(missing_ok=True)
                return 0, {"ok": True, "active": False, "message": "防休眠进程已结束，已清理状态"}
            try:
                os.kill(pid, signal.SIGTERM)
            except ProcessLookupError:
                pass
            state_path.unlink(missing_ok=True)
        return 0, {
            "ok": True,
            "active": False,
            "stoppedPid": pid,
            "dryRun": dry,
            "message": f"已停止防休眠（PID {pid}）",
        }

    raw_override = params.get("minutes")
    if isinstance(raw_override, (int, float)) and not isinstance(raw_override, bool) and math.isfinite(raw_override):
        minutes = 0 if int(round(raw_override)) <= 0 else max(15, min(480, int(round(raw_override))))
    else:
        minutes = int(config["caffeinateMinutes"])

    host_pid = _resolve_host_pid(env)
    cmd = build_caffeinate_command(minutes, host_pid)

    if dry:
        return 0, {
            "ok": True,
            "active": True,
            "dryRun": True,
            "command": cmd,
            "minutes": minutes,
            "hostPid": host_pid,
            "message": "试运行：将启动防休眠",
        }

    proc = subprocess.Popen(
        cmd,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        close_fds=True,
        start_new_session=True,
    )
    now_ts = time.time()
    expires_unix = (now_ts + minutes * 60) if minutes > 0 else None
    expires_iso = (
        dt.datetime.fromtimestamp(expires_unix, tz=dt.timezone.utc).astimezone().isoformat(timespec="seconds")
        if expires_unix is not None
        else None
    )
    record = {
        "pid": proc.pid,
        "hostPid": host_pid,
        "minutes": minutes,
        "startedAt": _now_iso(),
        "expiresAtUnix": expires_unix,
        "expiresAt": expires_iso,
        "cmd": cmd,
    }
    _write_state_atomic(state_path, record)
    duration_text = "持续直至手动关闭" if minutes == 0 else f"{minutes} 分钟"
    return 0, {
        "ok": True,
        "active": True,
        "pid": proc.pid,
        "hostPid": host_pid,
        "minutes": minutes,
        "expiresAt": expires_iso,
        "message": f"已开启防休眠（{duration_text}，PID {proc.pid}）",
    }


def action_toggle_hidden_files(
    params: dict[str, Any],
    env: dict[str, str] | None = None,
) -> tuple[int, dict[str, Any]]:
    dry = is_dry_run(params, env)
    current = get_hidden_files_state()
    next_state = not current
    bool_str = "true" if next_state else "false"
    write_cmd = ["/usr/bin/defaults", "write", "com.apple.finder", "AppleShowAllFiles", "-bool", bool_str]

    if dry:
        return 0, {
            "ok": True,
            "dryRun": True,
            "showHiddenFiles": next_state,
            "command": write_cmd,
            "message": f"试运行：将切换隐藏文件为 {'显示' if next_state else '隐藏'}",
        }

    res = _run_cmd(write_cmd, timeout=4.0)
    if res.returncode != 0:
        return 1, {"ok": False, "error": res.stderr.decode("utf-8", errors="replace").strip() or "defaults write failed"}
    _run_cmd(["/usr/bin/killall", "Finder"], timeout=4.0)
    return 0, {
        "ok": True,
        "showHiddenFiles": next_state,
        "message": "已显示访达隐藏文件并刷新访达" if next_state else "已隐藏访达隐藏文件并刷新访达",
    }


def action_clear_clipboard(
    params: dict[str, Any],
    env: dict[str, str] | None = None,
) -> tuple[int, dict[str, Any]]:
    dry = is_dry_run(params, env)
    if dry:
        return 0, {"ok": True, "dryRun": True, "cleared": True, "message": "试运行：将使用 pbcopy 清空剪贴板"}
    res = _run_cmd(["/usr/bin/pbcopy"], timeout=3.0, input_bytes=b"")
    if res.returncode != 0:
        return 1, {"ok": False, "error": res.stderr.decode("utf-8", errors="replace").strip() or "pbcopy failed"}
    return 0, {"ok": True, "cleared": True, "message": "已安全清空系统剪贴板"}


def action_open_settings(
    params: dict[str, Any],
    argv_target: str | None = None,
    env: dict[str, str] | None = None,
) -> tuple[int, dict[str, Any]]:
    dry = is_dry_run(params, env)
    raw_target = params.get("target") if isinstance(params.get("target"), str) else (argv_target or "")
    target = raw_target.strip().lower()
    if target not in SETTINGS_ALLOWLIST:
        return 2, {
            "ok": False,
            "error": f"Disallowed settings target: {raw_target!r}",
            "allowedTargets": list(SETTINGS_ALLOWLIST.keys()),
        }

    entry = SETTINGS_ALLOWLIST[target]
    cmd = ["/usr/bin/open", entry["url"]]
    if dry:
        return 0, {
            "ok": True,
            "dryRun": True,
            "target": target,
            "url": entry["url"],
            "command": cmd,
            "message": f"试运行：将打开系统设置 · {entry['title']}",
        }

    res = _run_cmd(cmd, timeout=4.0)
    if res.returncode != 0:
        return 1, {"ok": False, "error": res.stderr.decode("utf-8", errors="replace").strip() or "open settings failed"}
    return 0, {
        "ok": True,
        "target": target,
        "url": entry["url"],
        "message": f"已打开系统设置 · {entry['title']}",
    }


def dispatch(argv: list[str], env: dict[str, str] | None = None) -> tuple[int, dict[str, Any]]:
    action = argv[1].strip() if len(argv) > 1 and argv[1].strip() else "status"
    config = load_config(env)
    params = load_params(env)

    if action == "status":
        return action_status(config, env)
    if action == "toggle-caffeinate":
        return action_toggle_caffeinate(config, params, env)
    if action == "toggle-hidden-files":
        return action_toggle_hidden_files(params, env)
    if action == "clear-clipboard":
        return action_clear_clipboard(params, env)
    if action == "open-settings":
        argv_target = argv[2] if len(argv) > 2 else None
        return action_open_settings(params, argv_target=argv_target, env=env)

    return 2, {
        "ok": False,
        "error": f"Unknown action: {action}",
        "supportedActions": ["status", "toggle-caffeinate", "toggle-hidden-files", "clear-clipboard", "open-settings"],
    }


def main(argv: list[str] | None = None) -> int:
    code, payload = dispatch(sys.argv if argv is None else argv)
    print(json.dumps(payload, ensure_ascii=False))
    return code


if __name__ == "__main__":
    raise SystemExit(main())
