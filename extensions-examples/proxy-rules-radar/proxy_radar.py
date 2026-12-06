#!/usr/bin/env python3
"""EdgeDeck Zero-TCC Proxy Rules Radar (manifest v2).

Read-only inspection of ProxyBridge per-app rules and a local Mihomo / Clash
controller using Python 3 stdlib only. Controller probing is restricted to
local unix sockets (/tmp/mihomo*.sock, /tmp/*clash*.sock) and loopback TCP.
The only side effect is `open_app`, strictly allowlisted to existing, verified
proxy app bundles in /Applications or ~/Applications.
"""

from __future__ import annotations

import datetime as dt
import glob
import http.client
import json
import os
import plistlib
import socket
import subprocess
import sys
from pathlib import Path
from typing import Any, Callable

PROBE_TIMEOUT = 0.4
MAX_BODY_BYTES = 8 * 1024 * 1024
DEFAULT_PORTS: tuple[int, ...] = (9090, 17890)
LOOPBACK_HOSTS = frozenset({"127.0.0.1", "localhost"})
SOCKET_PATTERNS: tuple[str, ...] = ("/tmp/mihomo*.sock", "/tmp/*clash*.sock")

PROXYBRIDGE_PLIST_REL = (
    "Library/Containers/com.interceptsuite.ProxyBridge/Data/Library/Preferences/"
    "com.interceptsuite.ProxyBridge.plist"
)

DEFAULT_CONFIG: dict[str, Any] = {
    "controllerPort": 9090,
    "showConnectionsCount": True,
    "maxRulesInWorkbench": 200,
}

# key -> (display name, bundle directory name)
APP_ALLOWLIST: dict[str, tuple[str, str]] = {
    "proxybridge": ("ProxyBridge", "ProxyBridge.app"),
    "clashperapp": ("ClashPerApp", "ClashPerApp.app"),
    "clash-party": ("Clash Party", "Clash Party.app"),
    "clash-verge": ("Clash Verge", "Clash Verge.app"),
}


def _now_iso() -> str:
    return dt.datetime.now().astimezone().isoformat(timespec="seconds")


# ---------------------------------------------------------------- config ----

def sanitize_config(raw: Any) -> dict[str, Any]:
    data = raw if isinstance(raw, dict) else {}
    cfg = dict(DEFAULT_CONFIG)

    port = data.get("controllerPort")
    if isinstance(port, (int, float)) and not isinstance(port, bool) and port == port:
        p = int(port)
        if 1024 <= p <= 65535:
            cfg["controllerPort"] = p

    show = data.get("showConnectionsCount")
    if isinstance(show, bool):
        cfg["showConnectionsCount"] = show

    mx = data.get("maxRulesInWorkbench")
    if isinstance(mx, (int, float)) and not isinstance(mx, bool) and mx == mx:
        cfg["maxRulesInWorkbench"] = max(20, min(1000, int(mx)))
    return cfg


def load_config(env: dict[str, str] | None = None) -> dict[str, Any]:
    source = os.environ if env is None else env
    raw_inline = source.get("EDGEDECK_EXT_CONFIG_JSON") or source.get("HARVIS_EXT_CONFIG_JSON")
    if raw_inline:
        try:
            return sanitize_config(json.loads(raw_inline))
        except (TypeError, ValueError):
            pass
    raw_path = source.get("EDGEDECK_EXT_CONFIG_PATH") or source.get("HARVIS_EXT_CONFIG_PATH")
    if raw_path:
        try:
            return sanitize_config(json.loads(Path(raw_path).expanduser().read_text(encoding="utf-8")))
        except (OSError, TypeError, ValueError):
            pass
    return sanitize_config(DEFAULT_CONFIG)


def load_params(env: dict[str, str] | None = None) -> dict[str, Any]:
    source = os.environ if env is None else env
    raw = source.get("EDGEDECK_EXT_PARAMS_JSON") or source.get("HARVIS_EXT_PARAMS_JSON")
    if not raw:
        return {}
    try:
        parsed = json.loads(raw)
    except (TypeError, ValueError):
        return {}
    return parsed if isinstance(parsed, dict) else {}


# ------------------------------------------------------------ ProxyBridge ----

def split_list(value: Any) -> list[str]:
    """Split ProxyBridge's `a; b; c` style strings into clean items."""
    if isinstance(value, (list, tuple)):
        return [str(v).strip() for v in value if str(v).strip()]
    if not isinstance(value, str):
        return []
    return [p.strip() for p in value.replace("\n", ";").split(";") if p.strip()]


def decode_rule(raw: Any, index: int) -> dict[str, Any] | None:
    if not isinstance(raw, dict):
        return None
    name = str(raw.get("name") or f"规则 {index + 1}").strip()
    enabled = raw.get("enabled")
    processes = split_list(raw.get("processNames"))
    hosts = split_list(raw.get("targetHosts")) or ["*"]
    ports = split_list(raw.get("targetPorts")) or ["*"]
    return {
        "id": f"pb-{index + 1}",
        "source": "ProxyBridge",
        "name": name,
        "enabled": enabled if isinstance(enabled, bool) else True,
        "processes": processes,
        "targetHosts": hosts,
        "targetPorts": ports,
        "protocol": str(raw.get("protocol") or "ANY").strip().upper(),
        "action": str(raw.get("action") or "").strip(),
    }


def read_proxybridge(home: Path | None = None, plist_path: Path | None = None) -> dict[str, Any]:
    """Parse the ProxyBridge preferences plist; degrade gracefully if absent."""
    path = plist_path or ((home or Path.home()) / PROXYBRIDGE_PLIST_REL)
    result: dict[str, Any] = {
        "available": False,
        "activeProfile": "",
        "profiles": [],
        "rules": [],
        "proxyConfigs": [],
        "error": "",
    }
    try:
        data = plistlib.loads(path.read_bytes())
    except FileNotFoundError:
        result["error"] = "未找到 ProxyBridge 配置"
        return result
    except (OSError, plistlib.InvalidFileException, ValueError, Exception) as exc:  # noqa: BLE001
        result["error"] = f"无法读取 ProxyBridge 配置: {type(exc).__name__}"
        return result
    if not isinstance(data, dict):
        result["error"] = "ProxyBridge 配置格式无效"
        return result

    active = data.get("activeProfile")
    active = active if isinstance(active, str) else ""
    profiles = data.get("profiles")
    raw_rules = data.get(f"profile.{active}.proxyRules") if active else None
    if not isinstance(raw_rules, list):
        raw_rules = data.get("proxyRules")
    rules: list[dict[str, Any]] = []
    for i, raw in enumerate(raw_rules if isinstance(raw_rules, list) else []):
        rule = decode_rule(raw, i)
        if rule:
            rules.append(rule)

    raw_cfg = data.get(f"profile.{active}.proxyConfigs") if active else None
    if raw_cfg is None:
        raw_cfg = data.get("proxyConfigs")
    configs: list[dict[str, Any]] = []
    try:
        if isinstance(raw_cfg, (bytes, bytearray)):
            raw_cfg = json.loads(bytes(raw_cfg).decode("utf-8", "replace"))
        if isinstance(raw_cfg, list):
            for item in raw_cfg:
                if isinstance(item, dict):
                    configs.append({
                        "name": str(item.get("name") or ""),
                        "type": str(item.get("type") or ""),
                        "host": str(item.get("host") or ""),
                        "port": item.get("port") if isinstance(item.get("port"), int) else None,
                    })
    except (ValueError, TypeError):
        configs = []

    result.update({
        "available": True,
        "activeProfile": active,
        "profiles": [p for p in profiles if isinstance(p, str)] if isinstance(profiles, list) else [],
        "rules": rules,
        "proxyConfigs": configs,
    })
    return result


# ------------------------------------------------------- Mihomo / Clash ----

def is_loopback_host(host: Any) -> bool:
    return isinstance(host, str) and host.strip().lower() in LOOPBACK_HOSTS


class _UnixHTTPConnection(http.client.HTTPConnection):
    def __init__(self, sock_path: str, timeout: float = PROBE_TIMEOUT) -> None:
        super().__init__("localhost", timeout=timeout)
        self._sock_path = sock_path

    def connect(self) -> None:
        s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        s.settimeout(self.timeout)
        try:
            s.connect(self._sock_path)
        except OSError:
            s.close()
            raise
        self.sock = s


def _open_connection(target: tuple) -> http.client.HTTPConnection:
    if target[0] == "unix":
        return _UnixHTTPConnection(target[1], timeout=PROBE_TIMEOUT)
    if target[0] == "tcp":
        host, port = target[1], target[2]
        if not is_loopback_host(host):
            raise ValueError("non-loopback controller host rejected")
        return http.client.HTTPConnection("127.0.0.1" if host != "localhost" else "localhost", int(port), timeout=PROBE_TIMEOUT)
    raise ValueError("unknown target kind")


def http_get_json(target: tuple, path: str) -> Any | None:
    """GET JSON from a controller target; None on any failure."""
    try:
        conn = _open_connection(target)
    except (ValueError, OSError):
        return None
    try:
        conn.request("GET", path, headers={"Accept": "application/json"})
        resp = conn.getresponse()
        if resp.status != 200:
            resp.read(512)
            return None
        body = resp.read(MAX_BODY_BYTES)
        return json.loads(body.decode("utf-8", "replace"))
    except (OSError, ValueError, http.client.HTTPException):
        return None
    finally:
        try:
            conn.close()
        except OSError:
            pass


def candidate_targets(config: dict[str, Any], socket_paths: list[str] | None = None) -> list[tuple]:
    if socket_paths is None:
        found: list[str] = []
        for pattern in SOCKET_PATTERNS:
            found.extend(glob.glob(pattern))
        socket_paths = sorted(dict.fromkeys(found))
    targets: list[tuple] = [("unix", p) for p in socket_paths]
    ports: list[int] = []
    for p in (config.get("controllerPort"), *DEFAULT_PORTS):
        if isinstance(p, int) and p not in ports:
            ports.append(p)
    targets.extend(("tcp", "127.0.0.1", p) for p in ports)
    return targets


def describe_target(target: tuple) -> str:
    if target[0] == "unix":
        return f"unix:{os.path.basename(target[1])}"
    return f"{target[1]}:{target[2]}"


def probe_controller(
    config: dict[str, Any],
    *,
    targets: list[tuple] | None = None,
    getter: Callable[[tuple, str], Any] | None = None,
    want_details: bool = False,
) -> dict[str, Any]:
    """Find the first responding Mihomo/Clash controller. Offline -> online False."""
    get = getter or http_get_json
    offline: dict[str, Any] = {
        "online": False,
        "endpoint": "",
        "version": "",
        "mode": "",
        "mixedPort": None,
        "ruleCount": 0,
        "connectionCount": 0,
        "rules": [],
        "connections": [],
        "uploadTotal": 0,
        "downloadTotal": 0,
    }
    for target in (targets if targets is not None else candidate_targets(config)):
        ver = get(target, "/version")
        if not isinstance(ver, dict) or "version" not in ver:
            continue
        info = dict(offline)
        info.update({
            "online": True,
            "endpoint": describe_target(target),
            "version": str(ver.get("version") or ""),
        })
        cfg = get(target, "/configs")
        if isinstance(cfg, dict):
            info["mode"] = str(cfg.get("mode") or "")
            mp = cfg.get("mixed-port") or cfg.get("port")
            info["mixedPort"] = mp if isinstance(mp, int) else None

        rules_payload = get(target, "/rules")
        raw_rules = rules_payload.get("rules") if isinstance(rules_payload, dict) else None
        raw_rules = raw_rules if isinstance(raw_rules, list) else []
        info["ruleCount"] = len(raw_rules)

        conn_payload = get(target, "/connections")
        if isinstance(conn_payload, dict):
            raw_conns = conn_payload.get("connections")
            raw_conns = raw_conns if isinstance(raw_conns, list) else []
            info["connectionCount"] = len(raw_conns)
            up, down = conn_payload.get("uploadTotal"), conn_payload.get("downloadTotal")
            info["uploadTotal"] = up if isinstance(up, (int, float)) else 0
            info["downloadTotal"] = down if isinstance(down, (int, float)) else 0
        else:
            raw_conns = []

        if want_details:
            limit = int(config.get("maxRulesInWorkbench", 200))
            info["rules"] = [
                {
                    "id": f"mh-{i + 1}",
                    "source": "Mihomo",
                    "type": str(r.get("type") or ""),
                    "payload": str(r.get("payload") or ""),
                    "proxy": str(r.get("proxy") or ""),
                }
                for i, r in enumerate(raw_rules[:limit]) if isinstance(r, dict)
            ]
            info["connections"] = [_decode_connection(c) for c in raw_conns[:200] if isinstance(c, dict)]
        return info
    return offline


def _decode_connection(c: dict[str, Any]) -> dict[str, Any]:
    meta = c.get("metadata") if isinstance(c.get("metadata"), dict) else {}
    chains = c.get("chains") if isinstance(c.get("chains"), list) else []
    return {
        "id": str(c.get("id") or "")[:12],
        "process": str(meta.get("process") or ""),
        "host": str(meta.get("host") or meta.get("destinationIP") or ""),
        "port": str(meta.get("destinationPort") or ""),
        "network": str(meta.get("network") or ""),
        "rule": str(c.get("rule") or ""),
        "rulePayload": str(c.get("rulePayload") or ""),
        "chain": " → ".join(str(x) for x in reversed(chains)),
        "upload": c.get("upload") if isinstance(c.get("upload"), (int, float)) else 0,
        "download": c.get("download") if isinstance(c.get("download"), (int, float)) else 0,
        "start": str(c.get("start") or ""),
    }


# ----------------------------------------------------------------- apps ----

def app_search_dirs(home: Path | None = None) -> list[Path]:
    return [Path("/Applications"), (home or Path.home()) / "Applications"]


def find_app_bundle(key: str, search_dirs: list[Path] | None = None) -> Path | None:
    entry = APP_ALLOWLIST.get(key)
    if not entry:
        return None
    for base in (search_dirs if search_dirs is not None else app_search_dirs()):
        candidate = base / entry[1]
        try:
            if (
                candidate.is_dir()
                and not candidate.is_symlink()
                and (candidate / "Contents" / "Info.plist").is_file()
            ):
                return candidate
        except OSError:
            continue
    return None


def detect_apps(search_dirs: list[Path] | None = None) -> list[dict[str, Any]]:
    out = []
    for key, (display, bundle) in APP_ALLOWLIST.items():
        found = find_app_bundle(key, search_dirs)
        out.append({"key": key, "name": display, "bundle": bundle, "installed": found is not None})
    return out


def resolve_app_key(raw: Any) -> str | None:
    """Map a user-provided identifier to an allowlisted key, else None."""
    if not isinstance(raw, str):
        return None
    cleaned = raw.strip()
    if not cleaned or len(cleaned) > 64:
        return None
    lowered = cleaned.lower()
    if lowered in APP_ALLOWLIST:
        return lowered
    for key, (display, bundle) in APP_ALLOWLIST.items():
        if cleaned in (display, bundle):
            return key
    return None


def _default_open(app_path: Path) -> int:
    try:
        return subprocess.run(
            ["/usr/bin/open", "-a", str(app_path)],
            capture_output=True,
            timeout=4,
            check=False,
        ).returncode
    except (OSError, subprocess.SubprocessError):
        return 1


def action_open_app(
    params: dict[str, Any],
    *,
    search_dirs: list[Path] | None = None,
    opener: Callable[[Path], int] | None = None,
) -> tuple[int, dict[str, Any]]:
    raw = params.get("app")
    key = resolve_app_key(raw)
    if key is None:
        return 2, {
            "ok": False,
            "error": "拒绝：仅允许打开白名单代理应用",
            "allowed": sorted(APP_ALLOWLIST),
        }
    bundle = find_app_bundle(key, search_dirs)
    if bundle is None:
        return 1, {"ok": False, "error": f"未在 /Applications 或 ~/Applications 找到 {APP_ALLOWLIST[key][1]}"}
    if (opener or _default_open)(bundle) != 0:
        return 1, {"ok": False, "error": f"打开 {APP_ALLOWLIST[key][0]} 失败"}
    return 0, {"ok": True, "app": key, "message": f"已打开 {APP_ALLOWLIST[key][0]}"}


# -------------------------------------------------------------- snapshot ----

def _fmt_rule_detail(rule: dict[str, Any]) -> str:
    procs = ", ".join(rule["processes"][:3]) or "任意进程"
    if len(rule["processes"]) > 3:
        procs += f" +{len(rule['processes']) - 3}"
    return f"{rule['action'] or '—'} · {rule['protocol']} · {procs}"


def build_snapshot(
    config: dict[str, Any],
    *,
    mode: str = "card",
    home: Path | None = None,
    plist_path: Path | None = None,
    targets: list[tuple] | None = None,
    getter: Callable[[tuple, str], Any] | None = None,
    search_dirs: list[Path] | None = None,
) -> dict[str, Any]:
    pb = read_proxybridge(home=home, plist_path=plist_path)
    core = probe_controller(config, targets=targets, getter=getter, want_details=(mode == "workbench"))
    apps = detect_apps(search_dirs)

    pb_rules = pb["rules"]
    enabled_pb = sum(1 for r in pb_rules if r["enabled"])
    total_rules = len(pb_rules) + core["ruleCount"]
    show_conn = bool(config.get("showConnectionsCount", True))

    if core["online"]:
        badge, tone = f"{core['connectionCount']} 连接" if show_conn else "内核在线", "ok"
    elif pb["available"] and enabled_pb:
        badge, tone = f"{enabled_pb} 规则", "accent"
    else:
        badge, tone = "内核离线", "neutral"

    core_value = f"Mihomo {core['version']}" if core["online"] else "离线"
    metrics = [
        {"label": "代理内核", "value": core_value, "tone": "ok" if core["online"] else "neutral"},
        {"label": "规则数", "value": str(total_rules), "tone": "accent" if total_rules else "neutral"},
    ]
    if show_conn:
        metrics.append({
            "label": "活跃连接",
            "value": str(core["connectionCount"]) if core["online"] else "—",
            "tone": "accent" if core["connectionCount"] else "neutral",
        })

    items: list[dict[str, Any]] = [{
        "id": "core",
        "label": "Mihomo / Clash 内核",
        "detail": (f"在线 · {core['endpoint']} · 模式 {core['mode'] or '—'} · {core['ruleCount']} 条规则"
                   if core["online"] else "未发现本地控制端点"),
        "tone": "ok" if core["online"] else "neutral",
    }]
    for rule in pb_rules[:4]:
        items.append({
            "id": rule["id"],
            "label": rule["name"],
            "detail": ("已启用 · " if rule["enabled"] else "已停用 · ") + _fmt_rule_detail(rule),
            "tone": "ok" if rule["enabled"] else "neutral",
        })
    if not pb["available"]:
        items.append({"id": "pb-missing", "label": "ProxyBridge", "detail": pb["error"] or "未安装", "tone": "neutral"})
    for app in apps:
        if app["installed"]:
            items.append({
                "id": f"app-{app['key']}",
                "label": f"打开 {app['name']}",
                "detail": "已安装",
                "tone": "neutral",
                "action": "open_app",
                "params": {"app": app["key"]},
            })

    summary_bits = [
        f"内核{'在线' if core['online'] else '离线'}",
        f"ProxyBridge {enabled_pb}/{len(pb_rules)} 条规则启用" if pb["available"] else "ProxyBridge 未配置",
    ]
    if core["online"] and show_conn:
        summary_bits.append(f"{core['connectionCount']} 个活跃连接")

    snap: dict[str, Any] = {
        "badge": badge,
        "tone": tone,
        "summary": " · ".join(summary_bits),
        "metrics": metrics,
        "items": items,
        "updatedAt": _now_iso(),
        "config": config,
    }
    if mode == "workbench":
        snap["state"] = {
            "core": core,
            "proxyBridge": pb,
            "apps": apps,
            "rules": pb_rules + core["rules"],
            "connections": core["connections"],
        }
    else:
        snap["state"] = {
            "coreOnline": core["online"],
            "proxyBridgeRules": len(pb_rules),
            "coreRules": core["ruleCount"],
            "connections": core["connectionCount"],
        }
    return snap


# ------------------------------------------------------------------ main ----

def dispatch(argv: list[str], env: dict[str, str] | None = None) -> tuple[int, dict[str, Any]]:
    args = list(argv[1:])
    mode = "card"
    if "--mode" in args:
        i = args.index("--mode")
        if i + 1 < len(args):
            mode = args[i + 1]
            del args[i:i + 2]
        else:
            return 2, {"ok": False, "error": "--mode 需要参数"}
    if mode not in ("card", "workbench"):
        return 2, {"ok": False, "error": f"Unknown mode: {mode}"}
    action = args[0].strip() if args and args[0].strip() else "status"

    if action in ("status", "refresh"):
        return 0, build_snapshot(load_config(env), mode=mode)
    if action == "open_app":
        return action_open_app(load_params(env))
    return 2, {"ok": False, "error": f"Unknown action: {action}", "supportedActions": ["status", "refresh", "open_app"]}


def main(argv: list[str] | None = None) -> int:
    code, payload = dispatch(sys.argv if argv is None else argv)
    print(json.dumps(payload, ensure_ascii=False))
    return code


if __name__ == "__main__":
    raise SystemExit(main())
