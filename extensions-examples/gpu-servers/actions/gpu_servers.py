#!/usr/bin/env python3
"""Zero-dependency EdgeDeck / HarvisBar universal GPU & SSH Server monitor.

Reads config/servers.json (falling back to config/servers.example.json with an
unconfigured notice), probes enabled SSH host aliases in parallel using strict
non-interactive BatchMode flags, caches sanitized snapshots at mode 0600 (60s
TTL), and launches macOS Terminal via a zero-TCC .command helper.
"""

from __future__ import annotations

import concurrent.futures
import datetime as dt
import json
import os
import re
import shlex
import subprocess
import sys
import tempfile
import time
from pathlib import Path
from typing import Any

DEFAULT_CACHE_TTL = 60.0
DEFAULT_CONNECT_TIMEOUT = 2
SAFE_ALIAS_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$")

SECRET_PATTERNS: list[tuple[re.Pattern[str], str]] = [
    (re.compile(r"(?i)(bearer\s+)[A-Za-z0-9._-]{12,}"), r"\1[REDACTED]"),
    (re.compile(r"(?i)\b(api[_-]?key|token|secret|password|passphrase)\s*[:=]\s*['\"]?[A-Za-z0-9._/+=-]{8,}['\"]?"), r"\1=[REDACTED]"),
    (re.compile(r"-----BEGIN [A-Z ]+PRIVATE KEY-----[\s\S]*?-----END [A-Z ]+PRIVATE KEY-----"), "[REDACTED_PRIVATE_KEY]"),
    (re.compile(r"\b\d{1,3}(?:\.\d{1,3}){3}\b"), "[IP]"),
]

REMOTE_PROBE_SCRIPT = (
    "printf '__HOST__\\n'; hostname 2>/dev/null || echo unknown; "
    "printf '__GPU__\\n'; "
    "if command -v nvidia-smi >/dev/null 2>&1; then "
    "nvidia-smi --query-gpu=name,utilization.gpu,memory.used,memory.total,temperature.gpu "
    "--format=csv,noheader,nounits 2>/dev/null || true; "
    "fi; "
    "printf '__SYS__\\n'; "
    "uname -s 2>/dev/null || true; "
    "if [ -r /proc/loadavg ]; then "
    "awk '{print \"LOAD:\" $1 \",\" $2 \",\" $3}' /proc/loadavg; "
    "else "
    "sysctl -n vm.loadavg 2>/dev/null | awk '{gsub(/[{}]/,\"\"); print \"LOAD:\" $1 \",\" $2 \",\" $3}'; "
    "fi; "
    "if [ -r /proc/meminfo ]; then "
    "awk '/^MemTotal:/{t=$2} /^MemAvailable:/{a=$2} END{if(t>0) printf \"MEM:%d:%d\\n\", int((t-a)/1024), int(t/1024)}' /proc/meminfo; "
    "else "
    "psize=$(sysctl -n hw.pagesize 2>/dev/null || echo 16384); "
    "tot=$(sysctl -n hw.memsize 2>/dev/null || echo 0); "
    "vm_stat 2>/dev/null | awk -v ps=\"$psize\" -v tot=\"$tot\" "
    "'/Pages active:|Pages wired down:/{gsub(/\\./,\"\",$NF); u+=$NF} "
    "END{if(tot>0) printf \"MEM:%d:%d\\n\", int(u*ps/1048576), int(tot/1048576)}'; "
    "fi"
)


def now_iso() -> str:
    return dt.datetime.now().astimezone().isoformat(timespec="seconds")


def redact_secrets(text: str) -> str:
    masked = text
    for pattern, repl in SECRET_PATTERNS:
        masked = pattern.sub(repl, masked)
    return masked


def shorten_home(path_str: str) -> str:
    home_str = str(Path.home())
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


def resolve_ext_dir() -> Path:
    raw = os.environ.get("EDGEDECK_EXT_DIR") or os.environ.get("HARVIS_EXT_DIR") or ""
    if raw.strip():
        return Path(raw).expanduser().resolve()
    return Path(__file__).resolve().parent.parent


def resolve_config_paths(ext_dir: Path | None = None) -> tuple[Path, Path]:
    override = os.environ.get("GPU_SERVERS_CONFIG_FILE", "").strip()
    base = ext_dir or resolve_ext_dir()
    example = base / "config" / "servers.example.json"
    if override:
        return Path(override).expanduser(), example
    return base / "config" / "servers.json", example


def resolve_cache_path(ext_dir: Path | None = None) -> Path:
    override = os.environ.get("GPU_SERVERS_CACHE_FILE", "").strip()
    if override:
        return Path(override).expanduser()
    base = ext_dir or resolve_ext_dir()
    return base / "cache" / "last-snapshot.json"


def resolve_ssh_bin() -> str:
    override = os.environ.get("GPU_SERVERS_SSH_BIN", "").strip()
    return override if override else "/usr/bin/ssh"


def is_safe_alias(alias: str) -> bool:
    return bool(SAFE_ALIAS_RE.match(alias.strip()))


def load_servers_config(ext_dir: Path | None = None) -> dict[str, Any]:
    primary_path, example_path = resolve_config_paths(ext_dir)
    configured = primary_path.exists()
    source_path = primary_path if configured else example_path
    if not source_path.exists():
        return {
            "configured": False,
            "configPath": shorten_home(str(primary_path)),
            "cacheTtlSeconds": DEFAULT_CACHE_TTL,
            "connectTimeoutSeconds": DEFAULT_CONNECT_TIMEOUT,
            "servers": [],
            "error": "未找到 config/servers.json 或 servers.example.json。",
        }
    try:
        data = json.loads(source_path.read_text(encoding="utf-8"))
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as exc:
        return {
            "configured": configured,
            "configPath": shorten_home(str(source_path)),
            "cacheTtlSeconds": DEFAULT_CACHE_TTL,
            "connectTimeoutSeconds": DEFAULT_CONNECT_TIMEOUT,
            "servers": [],
            "error": f"配置文件读取失败：{redact_secrets(str(exc))}",
        }
    if not isinstance(data, dict) or not isinstance(data.get("servers"), list):
        return {
            "configured": configured,
            "configPath": shorten_home(str(source_path)),
            "cacheTtlSeconds": DEFAULT_CACHE_TTL,
            "connectTimeoutSeconds": DEFAULT_CONNECT_TIMEOUT,
            "servers": [],
            "error": "servers.json 结构无效：缺少 servers 列表。",
        }

    ttl = float(data.get("cacheTtlSeconds") or DEFAULT_CACHE_TTL)
    ttl = max(5.0, min(ttl, 600.0))
    timeout = int(data.get("connectTimeoutSeconds") or DEFAULT_CONNECT_TIMEOUT)
    timeout = max(1, min(timeout, 10))

    servers: list[dict[str, Any]] = []
    for raw in data["servers"]:
        if not isinstance(raw, dict):
            continue
        alias = str(raw.get("sshAlias") or "").strip()
        if not alias or not is_safe_alias(alias):
            continue
        sid = str(raw.get("id") or alias).strip()
        name = str(raw.get("name") or alias).strip()
        role = str(raw.get("role") or "gpu").strip().lower()
        tags = [str(t).strip() for t in (raw.get("tags") or []) if str(t).strip()][:4]
        servers.append({
            "id": sid,
            "name": name,
            "sshAlias": alias,
            "role": role,
            "tags": tags,
            "enabled": bool(raw.get("enabled", True)),
        })

    return {
        "configured": configured,
        "configPath": shorten_home(str(source_path)),
        "cacheTtlSeconds": ttl,
        "connectTimeoutSeconds": timeout,
        "servers": servers,
        "error": None,
    }


def parse_probe_output(stdout: str) -> dict[str, Any]:
    sections: dict[str, list[str]] = {"HOST": [], "GPU": [], "SYS": []}
    current: str | None = None
    for raw_line in stdout.splitlines():
        line = raw_line.strip()
        if line == "__HOST__":
            current = "HOST"
            continue
        if line == "__GPU__":
            current = "GPU"
            continue
        if line == "__SYS__":
            current = "SYS"
            continue
        if current and line:
            sections[current].append(line)

    hostname = redact_secrets(sections["HOST"][0]) if sections["HOST"] else None
    gpus: list[dict[str, Any]] = []
    for line in sections["GPU"]:
        parts = [p.strip() for p in line.split(",")]
        if len(parts) < 5:
            continue
        try:
            util = int(float(parts[1]))
            mem_used = int(float(parts[2]))
            mem_total = int(float(parts[3]))
            temp = int(float(parts[4]))
        except ValueError:
            continue
        gpus.append({
            "name": redact_secrets(parts[0]),
            "utilizationPct": max(0, min(100, util)),
            "memoryUsedMiB": max(0, mem_used),
            "memoryTotalMiB": max(0, mem_total),
            "temperatureC": temp,
        })

    os_name = None
    load_avg: list[float] | None = None
    mem_used_mib: int | None = None
    mem_total_mib: int | None = None
    for line in sections["SYS"]:
        if line.startswith("LOAD:"):
            raw_vals = line[5:].split(",")
            parsed_load: list[float] = []
            for v in raw_vals[:3]:
                try:
                    parsed_load.append(round(float(v.strip()), 2))
                except ValueError:
                    pass
            if parsed_load:
                load_avg = parsed_load
        elif line.startswith("MEM:"):
            parts = line[4:].split(":")
            if len(parts) == 2:
                try:
                    mem_used_mib = int(parts[0])
                    mem_total_mib = int(parts[1])
                except ValueError:
                    pass
        elif os_name is None and line in ("Linux", "Darwin", "FreeBSD"):
            os_name = line

    return {
        "hostname": hostname,
        "os": os_name,
        "gpus": gpus,
        "loadAvg": load_avg,
        "memUsedMiB": mem_used_mib,
        "memTotalMiB": mem_total_mib,
    }


def classify_ssh_error(stderr: str, returncode: int) -> str:
    cleaned = redact_secrets(stderr.strip())
    lower = cleaned.lower()
    if returncode == 124 or "timed out" in lower or "timeout" in lower:
        return "连接超时"
    if "permission denied" in lower or "publickey" in lower:
        return "密钥认证未通过"
    if "could not resolve hostname" in lower or "nodename nor servname" in lower:
        return "主机名不可解析"
    if "connection refused" in lower:
        return "SSH 端口拒绝连接"
    if "no route to host" in lower or "network is unreachable" in lower:
        return "网络不可达"
    if "host key verification failed" in lower:
        return "HostKey 校验失败"
    first = next((ln.strip() for ln in cleaned.splitlines() if ln.strip()), "")
    return first[:90] if first else f"SSH 退出码 {returncode}"


def probe_server(
    server: dict[str, Any],
    *,
    connect_timeout: int = DEFAULT_CONNECT_TIMEOUT,
    ssh_bin: str | None = None,
) -> dict[str, Any]:
    alias = server["sshAlias"]
    base = {
        "id": server["id"],
        "name": server["name"],
        "sshAlias": alias,
        "role": server["role"],
        "tags": server["tags"],
        "enabled": server["enabled"],
        "online": False,
        "status": "disabled" if not server["enabled"] else "offline",
        "latencyMs": None,
        "hostname": None,
        "os": None,
        "gpus": [],
        "loadAvg": None,
        "memUsedMiB": None,
        "memTotalMiB": None,
        "error": None,
    }
    if not server["enabled"]:
        return base
    if not is_safe_alias(alias):
        base["error"] = "非法 SSH 别名"
        return base

    binary = ssh_bin or resolve_ssh_bin()
    cmd = [
        binary,
        "-o", "BatchMode=yes",
        "-o", f"ConnectTimeout={connect_timeout}",
        "-o", "StrictHostKeyChecking=accept-new",
        alias,
        REMOTE_PROBE_SCRIPT,
    ]
    start = time.monotonic()
    try:
        proc = subprocess.run(
            cmd,
            capture_output=True,
            text=True,
            timeout=float(connect_timeout) + 4.0,
            stdin=subprocess.DEVNULL,
        )
        elapsed_ms = int(round((time.monotonic() - start) * 1000))
    except subprocess.TimeoutExpired:
        base["error"] = "连接超时"
        return base
    except OSError as exc:
        base["error"] = redact_secrets(str(exc))[:90]
        return base

    if proc.returncode != 0:
        base["error"] = classify_ssh_error(proc.stderr or proc.stdout or "", proc.returncode)
        return base

    parsed = parse_probe_output(proc.stdout or "")
    base.update({
        "online": True,
        "status": "online",
        "latencyMs": elapsed_ms,
        "hostname": parsed["hostname"],
        "os": parsed["os"],
        "gpus": parsed["gpus"],
        "loadAvg": parsed["loadAvg"],
        "memUsedMiB": parsed["memUsedMiB"],
        "memTotalMiB": parsed["memTotalMiB"],
        "error": None,
    })
    return base


def load_fresh_cache(cache_path: Path, ttl_seconds: float) -> dict[str, Any] | None:
    if not cache_path.exists():
        return None
    try:
        data = json.loads(cache_path.read_text(encoding="utf-8"))
    except (OSError, UnicodeDecodeError, json.JSONDecodeError):
        return None
    if not isinstance(data, dict):
        return None
    cached_at = float(data.get("cachedAtEpoch") or 0.0)
    age = time.time() - cached_at
    if 0.0 <= age <= ttl_seconds:
        result = dict(data)
        result["fromCache"] = True
        return result
    return None


def save_cache(snapshot: dict[str, Any], cache_path: Path) -> None:
    try:
        cache_path.parent.mkdir(parents=True, exist_ok=True)
        payload = dict(snapshot)
        payload["cachedAtEpoch"] = time.time()
        serialized = json.dumps(payload, ensure_ascii=False, indent=2) + "\n"
        fd, tmp_name = tempfile.mkstemp(prefix=".gpu-cache-", suffix=".tmp", dir=str(cache_path.parent))
        try:
            os.fchmod(fd, 0o600)
            with os.fdopen(fd, "w", encoding="utf-8") as fh:
                fh.write(serialized)
            os.replace(tmp_name, cache_path)
            try:
                os.chmod(cache_path, 0o600)
            except OSError:
                pass
        except OSError:
            try:
                os.unlink(tmp_name)
            except OSError:
                pass
    except OSError:
        pass


def build_snapshot(
    *,
    force_refresh: bool = False,
    ext_dir: Path | None = None,
    ssh_bin: str | None = None,
) -> dict[str, Any]:
    cfg = load_servers_config(ext_dir)
    cache_path = resolve_cache_path(ext_dir)
    warnings: list[str] = [cfg["error"]] if cfg.get("error") else []

    if not cfg["configured"]:
        warnings.append("当前为示例配置（servers.example.json），请复制为 config/servers.json 并填入你的 ~/.ssh/config 别名。")
        unconfigured_servers = [
            {
                "id": s["id"],
                "name": s["name"],
                "sshAlias": s["sshAlias"],
                "role": s["role"],
                "tags": s["tags"],
                "enabled": s["enabled"],
                "online": False,
                "status": "unconfigured",
                "latencyMs": None,
                "hostname": None,
                "os": None,
                "gpus": [],
                "loadAvg": None,
                "memUsedMiB": None,
                "memTotalMiB": None,
                "error": "未配置本地 servers.json",
            }
            for s in cfg["servers"]
        ]
        return {
            "ok": True,
            "configured": False,
            "fromCache": False,
            "updatedAt": now_iso(),
            "configPath": cfg["configPath"],
            "counts": {"total": len(unconfigured_servers), "enabled": 0, "online": 0, "gpuCount": 0},
            "servers": unconfigured_servers,
            "warnings": warnings,
        }

    if not force_refresh:
        cached = load_fresh_cache(cache_path, cfg["cacheTtlSeconds"])
        if cached and cached.get("configured") is True:
            return cached

    servers = cfg["servers"]
    probed: list[dict[str, Any]] = []
    if servers:
        max_workers = min(8, max(1, len(servers)))
        with concurrent.futures.ThreadPoolExecutor(max_workers=max_workers) as pool:
            futures = [
                pool.submit(
                    probe_server,
                    srv,
                    connect_timeout=cfg["connectTimeoutSeconds"],
                    ssh_bin=ssh_bin,
                )
                for srv in servers
            ]
            probed = [f.result() for f in futures]

    enabled_count = sum(1 for s in probed if s["enabled"])
    online_count = sum(1 for s in probed if s["online"])
    gpu_count = sum(len(s.get("gpus") or []) for s in probed if s["online"])
    snapshot = {
        "ok": True,
        "configured": True,
        "fromCache": False,
        "updatedAt": now_iso(),
        "configPath": cfg["configPath"],
        "counts": {
            "total": len(probed),
            "enabled": enabled_count,
            "online": online_count,
            "gpuCount": gpu_count,
        },
        "servers": probed,
        "warnings": warnings,
    }
    save_cache(snapshot, cache_path)
    return snapshot


def format_server_detail(srv: dict[str, Any]) -> str:
    if not srv.get("enabled"):
        return "已禁用"
    if not srv.get("online"):
        return str(srv.get("error") or "离线")
    gpus = srv.get("gpus") or []
    if gpus:
        g0 = gpus[0]
        vram_used_g = g0["memoryUsedMiB"] / 1024.0
        vram_tot_g = g0["memoryTotalMiB"] / 1024.0
        prefix = f"{len(gpus)}× " if len(gpus) > 1 else ""
        return f"{prefix}GPU {g0['utilizationPct']}% · {vram_used_g:.1f}/{vram_tot_g:.0f}G · {g0['temperatureC']}°C"
    parts: list[str] = []
    if srv.get("loadAvg"):
        parts.append(f"负载 {srv['loadAvg'][0]:.2f}")
    if srv.get("memUsedMiB") is not None and srv.get("memTotalMiB"):
        parts.append(f"内存 {srv['memUsedMiB'] / 1024.0:.1f}/{srv['memTotalMiB'] / 1024.0:.0f}G")
    if srv.get("latencyMs") is not None:
        parts.append(f"{srv['latencyMs']}ms")
    return " · ".join(parts) if parts else "在线"


def cmd_popover_summary(ext_dir: Path | None = None, ssh_bin: str | None = None) -> dict[str, Any]:
    snap = build_snapshot(force_refresh=False, ext_dir=ext_dir, ssh_bin=ssh_bin)
    c = snap["counts"]
    if not snap["configured"]:
        return {
            "badge": "待配置",
            "tone": "muted",
            "summary": "尚未创建 config/servers.json · 已加载示例模板",
            "metrics": [
                {"label": "示例主机", "value": str(c["total"])},
                {"label": "状态", "value": "待配置"},
            ],
            "items": [],
            "updatedAt": snap["updatedAt"],
        }

    enabled = c["enabled"]
    online = c["online"]
    gpu_count = c["gpuCount"]
    if enabled == 0:
        badge, tone = "无启用", "muted"
        summary = "servers.json 中尚无已启用的 SSH 服务器。"
    elif online == enabled:
        badge, tone = f"{online}/{enabled} 在线", "ok"
        summary = f"全部 {online} 台算力节点在线 · 探测到 {gpu_count} 张 GPU"
    elif online > 0:
        badge, tone = f"{online}/{enabled} 在线", "warn"
        summary = f"{online} 台在线 · {enabled - online} 台离线或不可达 · {gpu_count} 张 GPU"
    else:
        badge, tone = f"0/{enabled} 离线", "error"
        summary = "全部已启用 SSH 节点当前不可达（请检查网络 / Tailscale）。"

    rows = []
    for srv in snap["servers"][:5]:
        if not srv.get("enabled"):
            continue
        row_tone = "ok" if srv["online"] else "error"
        if srv["online"] and srv.get("gpus"):
            max_temp = max(g["temperatureC"] for g in srv["gpus"])
            if max_temp >= 80:
                row_tone = "warn"
        rows.append({
            "id": srv["id"],
            "label": srv["name"],
            "detail": format_server_detail(srv),
            "tone": row_tone,
            "action": "open-ssh",
            "params": {"alias": srv["sshAlias"]},
        })

    return {
        "badge": badge,
        "tone": tone,
        "summary": summary,
        "metrics": [
            {"label": "在线节点", "value": f"{online}/{enabled}", "tone": tone},
            {"label": "活跃 GPU", "value": str(gpu_count), "tone": "ok" if gpu_count > 0 else None},
        ],
        "items": rows,
        "updatedAt": snap["updatedAt"],
    }


def cmd_open_ssh(params: dict[str, Any], ext_dir: Path | None = None) -> dict[str, Any]:
    cfg = load_servers_config(ext_dir)
    if not cfg["configured"]:
        return {"ok": False, "message": "尚未配置 config/servers.json，请先填入真实 SSH 别名。"}

    requested = str(params.get("alias") or params.get("sshAlias") or params.get("id") or "").strip()
    if not requested:
        return {"ok": False, "message": "缺少目标服务器别名（alias）。"}

    matched = next(
        (s for s in cfg["servers"] if s["sshAlias"] == requested or s["id"] == requested),
        None,
    )
    if matched is None:
        return {"ok": False, "message": f"未在 servers.json 白名单中找到主机：{redact_secrets(requested)}"}

    alias = matched["sshAlias"]
    if not is_safe_alias(alias):
        return {"ok": False, "message": "目标 SSH 别名包含非法字符，已拒绝执行。"}

    if os.environ.get("GPU_SERVERS_DRY_RUN") == "1":
        return {
            "ok": True,
            "dryRun": True,
            "alias": alias,
            "message": f"已准备打开 Terminal 连接 {alias}（dry-run）",
        }

    base_dir = ext_dir or resolve_ext_dir()
    cache_dir = base_dir / "cache"
    cache_dir.mkdir(parents=True, exist_ok=True)
    launcher = cache_dir / f"open-{alias}.command"
    script_body = (
        "#!/bin/sh\n"
        "set -eu\n"
        f"exec /usr/bin/ssh {shlex.quote(alias)}\n"
    )
    launcher.write_text(script_body, encoding="utf-8")
    os.chmod(launcher, 0o700)

    try:
        proc = subprocess.run(
            ["/usr/bin/open", "-a", "/System/Applications/Utilities/Terminal.app", str(launcher)],
            capture_output=True,
            text=True,
            timeout=6,
        )
    except (OSError, subprocess.SubprocessError) as exc:
        return {"ok": False, "message": f"拉起 Terminal 失败：{redact_secrets(str(exc))}"}
    if proc.returncode != 0:
        return {"ok": False, "message": redact_secrets((proc.stderr or f"exit {proc.returncode}").strip())}
    return {"ok": True, "alias": alias, "message": f"已打开 Terminal，正在连接 {alias}。"}


def main(argv: list[str] | None = None) -> int:
    args = sys.argv[1:] if argv is None else argv
    mode = args[0] if args else "popover-summary"
    if mode == "popover-summary":
        result = cmd_popover_summary()
    elif mode == "full-snapshot":
        result = build_snapshot(force_refresh=False)
    elif mode == "refresh-all":
        result = build_snapshot(force_refresh=True)
    elif mode == "open-ssh":
        result = cmd_open_ssh(load_params())
    else:
        print(json.dumps({"ok": False, "error": f"Unknown mode: {mode}"}, ensure_ascii=False))
        return 2
    print(json.dumps(result, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
