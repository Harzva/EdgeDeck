#!/usr/bin/env python3
"""Zero-dependency EdgeDeck / HarvisBar extension for Google Colab CLI monitoring.

Monitors ~/.config/colab-cli/sessions.json and live `colab sessions` / `colab usage`
without ever spawning a new Colab VM. Probes `nvidia-smi` strictly inside already-
running GPU sessions and provides a confirmation-gated `terminate-all` safeguard.
"""

from __future__ import annotations

import datetime as dt
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
from collections.abc import Mapping
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from typing import Any

CACHE_TTL_SECONDS = 60.0
COLAB_COMMAND_TIMEOUT_SECONDS = 6.0
GPU_PROBE_TIMEOUT_SECONDS = 4.5
SCUTIL_TIMEOUT_SECONDS = 1.0
SAFE_PROXY_HOST_RE = re.compile(r"^[A-Za-z0-9._:\[\]-]{1,253}$")
SCUTIL_KV_RE = re.compile(r"^\s*([A-Za-z0-9_]+)\s*:\s*(.+?)\s*$")

SECRET_PATTERNS: list[tuple[re.Pattern[str], str]] = [
    (re.compile(r"\bya29\.[A-Za-z0-9._-]{16,}"), "[REDACTED_OAUTH]"),
    (re.compile(r"\b1//[A-Za-z0-9._-]{16,}"), "[REDACTED_REFRESH]"),
    (re.compile(r"\b(AIza[0-9A-Za-z_-]{20,}|sk-[A-Za-z0-9_-]{12,}|ghp_[A-Za-z0-9]{16,})"), "[REDACTED_KEY]"),
    (re.compile(r"(?i)(bearer\s+)[A-Za-z0-9._-]{12,}"), r"\1[REDACTED]"),
    (re.compile(r"(?i)\b(access_token|refresh_token|id_token|token|api[_-]?key|secret|password)\s*[:=]\s*['\"]?[A-Za-z0-9._/+=-]{8,}['\"]?"), r"\1=[REDACTED]"),
    (re.compile(r"(?i)(https?://[^\s?]+)\?[^\s]*token=[^\s&]+"), r"\1?[REDACTED]"),
]

SESSION_LINE_RE = re.compile(
    r"^\[(?P<name>[^\]]+)\]\s+(?P<endpoint>\S+)\s*\|\s*"
    r"Hardware:\s*(?P<hardware>[^|]+?)\s*\|\s*"
    r"Shape:\s*(?P<shape>[^|]+?)\s*\|\s*"
    r"Variant:\s*(?P<variant>[^|]+?)"
    r"(?:\s*\|\s*Status:\s*(?P<status>.+))?$"
)

BALANCE_RE = re.compile(r"Current balance:\s*([0-9]+(?:\.[0-9]+)?)\s*compute units", re.IGNORECASE)
RATE_RE = re.compile(r"Usage rate:\s*([0-9]+(?:\.[0-9]+)?)/hr", re.IGNORECASE)
ASSIGNMENTS_RE = re.compile(r"Active assignments:\s*(\d+)", re.IGNORECASE)
SAFE_SESSION_NAME_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$")

NVIDIA_SMI_SNIPPET = (
    "import subprocess\n"
    "try:\n"
    "    out = subprocess.check_output([\n"
    "        'nvidia-smi',\n"
    "        '--query-gpu=name,utilization.gpu,memory.used,memory.total,temperature.gpu',\n"
    "        '--format=csv,noheader,nounits',\n"
    "    ], text=True, timeout=6).strip()\n"
    "    print('__GPU_BEGIN__')\n"
    "    print(out)\n"
    "    print('__GPU_END__')\n"
    "except Exception as exc:\n"
    "    print('__GPU_ERR__:' + type(exc).__name__)\n"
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


def resolve_sessions_path() -> Path:
    override = os.environ.get("COLAB_SESSIONS_FILE", "").strip()
    if override:
        return Path(override).expanduser()
    return Path.home() / ".config" / "colab-cli" / "sessions.json"


def resolve_cache_path() -> Path:
    override = os.environ.get("COLAB_CACHE_FILE", "").strip()
    if override:
        return Path(override).expanduser()
    return resolve_ext_dir() / "cache" / "last-snapshot.json"


def find_colab_binary() -> Path | None:
    override = os.environ.get("COLAB_CLI_PATH", "").strip()
    if override:
        p = Path(override).expanduser()
        return p if p.exists() and os.access(p, os.X_OK) else None
    candidates = [
        Path.home() / ".local" / "bin" / "colab",
        Path("/opt/homebrew/bin/colab"),
        Path("/usr/local/bin/colab"),
    ]
    for candidate in candidates:
        if candidate.exists() and os.access(candidate, os.X_OK):
            return candidate
    found = shutil.which("colab")
    return Path(found) if found else None


def normalize_hardware(accelerator: str) -> str:
    val = (accelerator or "").strip().upper()
    if not val or val == "NONE":
        return "CPU"
    return val


def sanitize_local_session(name: str, entry: dict[str, Any]) -> dict[str, Any]:
    accel = str(entry.get("accelerator") or "NONE")
    variant = str(entry.get("variant") or "DEFAULT")
    shape = str(entry.get("machine_shape") or "STANDARD")
    endpoint = redact_secrets(str(entry.get("endpoint") or ""))
    running = entry.get("running")
    status = f"BUSY ({redact_secrets(str(running))})" if running else "IDLE"
    last_exec = entry.get("last_execution")
    last_exec_summary = None
    if isinstance(last_exec, list) and len(last_exec) >= 3:
        exec_file = Path(str(last_exec[0])).name if last_exec[0] else "stdin"
        exec_time = str(last_exec[2] or "")
        last_exec_summary = f"{exec_file} @ {exec_time[:19]}"
    return {
        "name": str(entry.get("name") or name),
        "endpoint": endpoint,
        "hardware": normalize_hardware(accel),
        "accelerator": accel,
        "shape": shape,
        "variant": variant,
        "status": status,
        "orphaned": False,
        "source": "local",
        "lastExecution": last_exec_summary,
        "gpus": [],
    }


def load_local_sessions(path: Path | None = None) -> tuple[str, list[dict[str, Any]], str | None]:
    target = path or resolve_sessions_path()
    if not target.exists():
        return "missing", [], None
    try:
        raw_text = target.read_text(encoding="utf-8").strip()
        if not raw_text:
            return "ok", [], None
        data = json.loads(raw_text)
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as exc:
        return "corrupt", [], f"sessions.json 读取失败：{redact_secrets(str(exc))}"
    if not isinstance(data, dict):
        return "corrupt", [], "sessions.json 格式异常（应为 JSON 对象）。"
    sessions: list[dict[str, Any]] = []
    for name, value in data.items():
        if isinstance(value, dict):
            sessions.append(sanitize_local_session(str(name), value))
    sessions.sort(key=lambda s: s["name"])
    return "ok", sessions, None


def load_cache(cache_path: Path | None = None) -> dict[str, Any] | None:
    target = cache_path or resolve_cache_path()
    if not target.exists():
        return None
    try:
        data = json.loads(target.read_text(encoding="utf-8"))
        return data if isinstance(data, dict) else None
    except (OSError, UnicodeDecodeError, json.JSONDecodeError):
        return None


def save_cache(snapshot: dict[str, Any], cache_path: Path | None = None) -> None:
    target = cache_path or resolve_cache_path()
    try:
        target.parent.mkdir(parents=True, exist_ok=True)
        payload = dict(snapshot)
        payload["cachedAtEpoch"] = time.time()
        serialized = json.dumps(payload, ensure_ascii=False, indent=2) + "\n"
        fd, tmp_name = tempfile.mkstemp(prefix=".colab-cache-", suffix=".tmp", dir=str(target.parent))
        try:
            os.fchmod(fd, 0o600)
            with os.fdopen(fd, "w", encoding="utf-8") as fh:
                fh.write(serialized)
            os.replace(tmp_name, target)
            try:
                os.chmod(target, 0o600)
            except OSError:
                pass
        except OSError:
            try:
                os.unlink(tmp_name)
            except OSError:
                pass
    except OSError:
        pass


def strip_colab_banners(text: str) -> list[str]:
    cleaned: list[str] = []
    for raw_line in text.splitlines():
        line = raw_line.strip()
        if not line:
            continue
        if line.startswith("[colab] A new version of Colab CLI is available:"):
            continue
        if line.startswith("[colab] Run 'colab update'"):
            continue
        if line.startswith("[colab] To silence this check"):
            continue
        cleaned.append(line)
    return cleaned


def parse_colab_sessions_output(stdout: str) -> list[dict[str, Any]]:
    sessions: list[dict[str, Any]] = []
    for line in strip_colab_banners(stdout):
        if "No active sessions found on server" in line or "No active sessions." in line:
            return []
        match = SESSION_LINE_RE.match(line)
        if not match:
            continue
        name = match.group("name").strip()
        hardware = normalize_hardware(match.group("hardware"))
        sessions.append({
            "name": name,
            "endpoint": redact_secrets(match.group("endpoint").strip()),
            "hardware": hardware,
            "accelerator": hardware,
            "shape": match.group("shape").strip(),
            "variant": match.group("variant").strip(),
            "status": (match.group("status") or "ACTIVE").strip(),
            "orphaned": name == "?",
            "source": "server",
            "lastExecution": None,
            "gpus": [],
        })
    return sessions


def parse_colab_usage_output(stdout: str) -> dict[str, Any] | None:
    text = "\n".join(strip_colab_banners(stdout))
    bal = BALANCE_RE.search(text)
    rate = RATE_RE.search(text)
    active = ASSIGNMENTS_RE.search(text)
    if not (bal or rate or active):
        return None
    return {
        "balanceUnits": float(bal.group(1)) if bal else None,
        "usageRatePerHour": float(rate.group(1)) if rate else None,
        "activeAssignments": int(active.group(1)) if active else None,
    }


def parse_nvidia_smi_csv(text: str) -> list[dict[str, Any]]:
    if "__GPU_BEGIN__" in text and "__GPU_END__" in text:
        text = text.split("__GPU_BEGIN__", 1)[1].split("__GPU_END__", 1)[0]
    gpus: list[dict[str, Any]] = []
    for raw_line in text.splitlines():
        line = raw_line.strip()
        if not line or line.startswith("[colab]") or line.startswith("__GPU_"):
            continue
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
            "utilizationPct": util,
            "memoryUsedMiB": mem_used,
            "memoryTotalMiB": mem_total,
            "temperatureC": temp,
        })
    return gpus


def classify_cli_error(stderr: str, stdout: str) -> tuple[str, str]:
    combined = redact_secrets(f"{stderr}\n{stdout}".strip())
    lower = combined.lower()
    if any(k in lower for k in ("oauth", "credential", "unauthenticated", "401", "invalid_grant", "login", "token expired", "re-authenticate")):
        return "auth_expired", "Colab 登录态已过期，请在终端执行 `colab sessions` 重新授权。"
    if any(k in lower for k in ("timeout", "timed out", "connectionerror", "nodename nor servname", "network is unreachable", "failed to establish", "ssl")):
        return "offline", "当前无法连接 Google Colab 服务（离线或网络受限），已回退本地状态。"
    first_line = next((ln for ln in strip_colab_banners(combined) if ln), "Colab CLI 执行失败")
    return "error", first_line[:180]


def _format_http_proxy_url(host: str, port_raw: str) -> str | None:
    clean_host = host.strip()
    clean_port = port_raw.strip()
    if not clean_host or not clean_port or not SAFE_PROXY_HOST_RE.match(clean_host):
        return None
    if not clean_port.isdigit():
        return None
    port = int(clean_port)
    if not (1 <= port <= 65535):
        return None
    if ":" in clean_host and not (clean_host.startswith("[") and clean_host.endswith("]")):
        clean_host = f"[{clean_host}]"
    return f"http://{clean_host}:{port}"


def parse_scutil_proxy_output(text: str) -> dict[str, str]:
    values: dict[str, str] = {}
    exceptions: list[str] = []
    in_exceptions = False
    for raw_line in text.splitlines():
        stripped = raw_line.strip()
        if not stripped:
            continue
        if stripped.startswith("ExceptionsList") and "<array>" in stripped:
            in_exceptions = True
            continue
        if in_exceptions:
            if stripped == "}":
                in_exceptions = False
                continue
            item_match = re.match(r"^\d+\s*:\s*(.+?)\s*$", stripped)
            if item_match:
                entry = item_match.group(1).strip()
                if entry and entry != "<local>" and " " not in entry:
                    exceptions.append(entry)
            continue
        match = SCUTIL_KV_RE.match(raw_line)
        if not match:
            continue
        key, val = match.group(1), match.group(2).strip()
        if val.startswith("<"):
            continue
        values[key] = val

    proxy_env: dict[str, str] = {}
    if values.get("HTTPEnable") == "1":
        http_url = _format_http_proxy_url(values.get("HTTPProxy", ""), values.get("HTTPPort", ""))
        if http_url:
            proxy_env["HTTP_PROXY"] = http_url
            proxy_env["http_proxy"] = http_url
    if values.get("HTTPSEnable") == "1":
        https_url = _format_http_proxy_url(values.get("HTTPSProxy", ""), values.get("HTTPSPort", ""))
        if https_url:
            proxy_env["HTTPS_PROXY"] = https_url
            proxy_env["https_proxy"] = https_url

    if proxy_env:
        no_proxy_items = ["localhost", "127.0.0.1", "::1", ".local"]
        for entry in exceptions:
            normalized = entry[1:] if entry.startswith("*.") else entry
            if normalized and normalized not in no_proxy_items:
                no_proxy_items.append(normalized)
        no_proxy = ",".join(no_proxy_items)
        proxy_env["NO_PROXY"] = no_proxy
        proxy_env["no_proxy"] = no_proxy

    return proxy_env


def detect_macos_proxy_env(
    env: Mapping[str, str] | None = None,
    *,
    scutil_bin: str | None = None,
) -> dict[str, str]:
    """Detect active macOS HTTP/HTTPS system proxy via `scutil --proxy` when env lacks proxies."""
    base = os.environ if env is None else env
    has_http = bool((base.get("HTTP_PROXY") or base.get("http_proxy") or "").strip())
    has_https = bool((base.get("HTTPS_PROXY") or base.get("https_proxy") or "").strip())
    if has_http and has_https:
        return {}
    if sys.platform != "darwin" and scutil_bin is None:
        return {}

    cmd = scutil_bin or ("/usr/sbin/scutil" if Path("/usr/sbin/scutil").exists() else "scutil")
    try:
        proc = subprocess.run(
            [cmd, "--proxy"],
            capture_output=True,
            text=True,
            timeout=SCUTIL_TIMEOUT_SECONDS,
        )
    except (OSError, subprocess.TimeoutExpired):
        return {}
    if proc.returncode != 0 or not proc.stdout:
        return {}

    parsed = parse_scutil_proxy_output(proc.stdout)
    result: dict[str, str] = {}
    if not has_http and "HTTP_PROXY" in parsed:
        result["HTTP_PROXY"] = parsed["HTTP_PROXY"]
        result["http_proxy"] = parsed["http_proxy"]
    if not has_https and "HTTPS_PROXY" in parsed:
        result["HTTPS_PROXY"] = parsed["HTTPS_PROXY"]
        result["https_proxy"] = parsed["https_proxy"]
    has_no_proxy = bool((base.get("NO_PROXY") or base.get("no_proxy") or "").strip())
    if result and not has_no_proxy and "NO_PROXY" in parsed:
        result["NO_PROXY"] = parsed["NO_PROXY"]
        result["no_proxy"] = parsed["no_proxy"]
    return result


def run_colab_command(
    colab_bin: Path,
    args: list[str],
    *,
    timeout: float = COLAB_COMMAND_TIMEOUT_SECONDS,
    stdin_text: str | None = None,
    extra_env: Mapping[str, str] | None = None,
) -> tuple[int, str, str]:
    env = dict(os.environ)
    detected = detect_macos_proxy_env(env) if extra_env is None else extra_env
    if detected:
        env.update(detected)
    env["NO_COLOR"] = "1"
    env["TERM"] = "dumb"
    try:
        proc = subprocess.run(
            [str(colab_bin), *args],
            input=stdin_text,
            capture_output=True,
            text=True,
            timeout=timeout,
            env=env,
        )
        return proc.returncode, proc.stdout or "", proc.stderr or ""
    except subprocess.TimeoutExpired:
        return 124, "", f"colab {' '.join(args)} timed out after {timeout:.1f}s"
    except OSError as exc:
        return 127, "", str(exc)


def probe_running_gpu(
    colab_bin: Path,
    session_name: str,
    *,
    extra_env: Mapping[str, str] | None = None,
) -> list[dict[str, Any]]:
    if not SAFE_SESSION_NAME_RE.match(session_name):
        return []
    rc, stdout, _stderr = run_colab_command(
        colab_bin,
        ["exec", "-s", session_name, "--timeout", "3"],
        timeout=GPU_PROBE_TIMEOUT_SECONDS,
        stdin_text=NVIDIA_SMI_SNIPPET,
        extra_env=extra_env,
    )
    if rc != 0:
        return []
    return parse_nvidia_smi_csv(stdout)


def load_fresh_snapshot_cache(
    cache_path: Path,
    sessions_path: Path,
    *,
    ttl_seconds: float = CACHE_TTL_SECONDS,
) -> dict[str, Any] | None:
    cached = load_cache(cache_path)
    if not cached or cached.get("ok") is not True or cached.get("serverStatus") != "ok":
        return None
    if not isinstance(cached.get("sessions"), list):
        return None
    try:
        cached_epoch = float(cached.get("cachedAtEpoch") or 0.0)
    except (TypeError, ValueError):
        return None
    age = time.time() - cached_epoch
    if not (0.0 <= age <= ttl_seconds):
        return None
    try:
        if sessions_path.exists() and sessions_path.stat().st_mtime > cached_epoch + 1.0:
            return None
    except OSError:
        pass
    payload = dict(cached)
    payload["fromCache"] = True
    return payload


def merge_sessions(local_sessions: list[dict[str, Any]], server_sessions: list[dict[str, Any]]) -> list[dict[str, Any]]:
    local_by_ep = {s["endpoint"]: s for s in local_sessions if s.get("endpoint")}
    local_by_name = {s["name"]: s for s in local_sessions}
    merged: list[dict[str, Any]] = []
    for srv in server_sessions:
        item = dict(srv)
        local_match = local_by_ep.get(srv.get("endpoint", "")) or local_by_name.get(srv["name"])
        if local_match:
            item["lastExecution"] = local_match.get("lastExecution")
            if local_match.get("status"):
                item["status"] = local_match["status"]
        merged.append(item)
    merged.sort(key=lambda s: (s.get("orphaned", False), s["name"]))
    return merged


def build_live_snapshot(
    *,
    probe_gpu: bool = True,
    use_cache: bool = False,
    sessions_path: Path | None = None,
    cache_path: Path | None = None,
    colab_bin: Path | None = None,
    command_timeout: float = COLAB_COMMAND_TIMEOUT_SECONDS,
) -> dict[str, Any]:
    s_path = sessions_path or resolve_sessions_path()
    c_path = cache_path or resolve_cache_path()
    if use_cache:
        cached_snap = load_fresh_snapshot_cache(c_path, s_path)
        if cached_snap is not None:
            return cached_snap

    local_status, local_sessions, local_err = load_local_sessions(s_path)
    binary = colab_bin if colab_bin is not None else find_colab_binary()
    warnings: list[str] = [local_err] if local_err else []
    usage: dict[str, Any] | None = None
    server_status = "ok"
    sessions: list[dict[str, Any]] = list(local_sessions)

    if binary is None:
        server_status = "cli_missing"
        warnings.append("未找到 colab CLI（已检查 ~/.local/bin/colab 与 PATH），仅展示本地 sessions.json。")
    else:
        proxy_env = detect_macos_proxy_env(os.environ)
        with ThreadPoolExecutor(max_workers=2) as pool:
            fut_sessions = pool.submit(
                run_colab_command,
                binary,
                ["sessions"],
                timeout=command_timeout,
                extra_env=proxy_env,
            )
            fut_usage = pool.submit(
                run_colab_command,
                binary,
                ["usage"],
                timeout=command_timeout,
                extra_env=proxy_env,
            )
            rc, out, err = fut_sessions.result()
            u_rc, u_out, _u_err = fut_usage.result()

        if u_rc == 0:
            usage = parse_colab_usage_output(u_out)

        if rc == 0:
            server_sessions = parse_colab_sessions_output(out)
            sessions = merge_sessions(local_sessions, server_sessions)
            # Only probe nvidia-smi inside ALREADY-RUNNING idle named GPU sessions
            # (never spawn new VMs and never block on BUSY kernels).
            if probe_gpu and sessions:
                probe_targets = [
                    sess
                    for sess in sessions
                    if not sess.get("orphaned")
                    and sess.get("hardware", "CPU") != "CPU"
                    and not str(sess.get("status") or "").upper().startswith("BUSY")
                ]
                if probe_targets:
                    with ThreadPoolExecutor(max_workers=min(4, len(probe_targets))) as gpu_pool:
                        futs = {
                            gpu_pool.submit(probe_running_gpu, binary, sess["name"], extra_env=proxy_env): sess
                            for sess in probe_targets
                        }
                        for fut, sess in futs.items():
                            sess["gpus"] = fut.result()
        else:
            server_status, msg = classify_cli_error(err, out)
            warnings.append(msg)
            if usage is None:
                cached = load_cache(c_path)
                if cached and isinstance(cached.get("usage"), dict):
                    usage = cached["usage"]

    active_count = len(sessions)
    zero_residue = active_count == 0
    snapshot = {
        "ok": True,
        "fromCache": False,
        "updatedAt": now_iso(),
        "cliInstalled": binary is not None,
        "cliPath": shorten_home(str(binary)) if binary else None,
        "sessionsFile": shorten_home(str(s_path)),
        "localStatus": local_status,
        "serverStatus": server_status,
        "zeroResidue": zero_residue,
        "activeCount": active_count,
        "sessions": sessions,
        "usage": usage,
        "warnings": warnings,
    }
    if server_status == "ok" or not c_path.exists():
        save_cache(snapshot, c_path)
    return snapshot


def cmd_popover_summary(
    sessions_path: Path | None = None,
    cache_path: Path | None = None,
) -> dict[str, Any]:
    s_path = sessions_path or resolve_sessions_path()
    c_path = cache_path or resolve_cache_path()
    local_status, local_sessions, local_err = load_local_sessions(s_path)
    cached = load_cache(c_path)

    sessions = list(local_sessions)
    if not sessions and cached:
        age = time.time() - float(cached.get("cachedAtEpoch") or 0.0)
        cached_sessions = cached.get("sessions")
        if 0.0 <= age <= CACHE_TTL_SECONDS and isinstance(cached_sessions, list) and cached_sessions:
            sessions = cached_sessions

    ts = now_iso()
    if local_status == "corrupt" and not sessions:
        return {
            "badge": "读取异常",
            "tone": "warn",
            "summary": local_err or "sessions.json 解析失败，请点击刷新核验云端会话。",
            "metrics": [
                {"label": "活跃会话", "value": "?", "tone": "warn"},
                {"label": "状态", "value": "待核验", "tone": "warn"},
            ],
            "items": [],
            "updatedAt": ts,
        }

    if not sessions:
        return {
            "badge": "零残留",
            "tone": "ok",
            "summary": "当前无活跃 Colab GPU 会话 · 零算力扣费",
            "metrics": [
                {"label": "活跃会话", "value": "0", "tone": "ok"},
                {"label": "状态", "value": "零扣费", "tone": "ok"},
            ],
            "items": [],
            "updatedAt": ts,
        }

    hw_labels = sorted({str(s.get("hardware") or "GPU") for s in sessions})
    hw_text = "/".join(hw_labels[:2])
    rows = []
    for sess in sessions[:5]:
        detail_parts = [str(sess.get("hardware") or "GPU"), str(sess.get("shape") or "STANDARD")]
        gpus = sess.get("gpus") or []
        if gpus and isinstance(gpus[0], dict):
            g0 = gpus[0]
            detail_parts.append(f"{g0.get('utilizationPct', 0)}% · {g0.get('memoryUsedMiB', 0)}/{g0.get('memoryTotalMiB', 0)}MiB")
        elif sess.get("status"):
            detail_parts.append(str(sess["status"]))
        rows.append({
            "id": str(sess.get("endpoint") or sess.get("name")),
            "label": str(sess.get("name") or "未命名会话"),
            "detail": " · ".join(detail_parts),
            "tone": "warn",
            "action": "refresh-all",
        })

    return {
        "badge": f"{len(sessions)} 运行中",
        "tone": "warn",
        "summary": f"当前有 {len(sessions)} 个活跃 Colab 会话（{hw_text}）· 正在消耗算力",
        "metrics": [
            {"label": "活跃会话", "value": str(len(sessions)), "tone": "warn"},
            {"label": "加速卡", "value": hw_text, "tone": "warn"},
        ],
        "items": rows,
        "updatedAt": ts,
    }


def cmd_terminate_all(
    params: dict[str, Any],
    *,
    sessions_path: Path | None = None,
    cache_path: Path | None = None,
    colab_bin: Path | None = None,
) -> dict[str, Any]:
    if params.get("confirm") is not True:
        return {
            "ok": False,
            "requiresConfirmation": True,
            "message": "安全保护：请先在工作台内显式确认（confirm: true）后再终止 Colab 会话。",
        }

    s_path = sessions_path or resolve_sessions_path()
    c_path = cache_path or resolve_cache_path()
    binary = colab_bin if colab_bin is not None else find_colab_binary()
    if binary is None:
        return {"ok": False, "message": "未找到 colab CLI，无法执行云端停机。"}

    target_single = str(params.get("session") or "").strip()
    if target_single and not SAFE_SESSION_NAME_RE.match(target_single):
        return {"ok": False, "message": "非法的会话名称，已拒绝执行。"}

    snap = build_live_snapshot(probe_gpu=False, sessions_path=s_path, cache_path=c_path, colab_bin=binary)
    active_sessions = snap["sessions"]
    if not active_sessions:
        return {
            "ok": True,
            "terminated": [],
            "failed": [],
            "orphaned": [],
            "remainingCount": 0,
            "zeroResidue": True,
            "message": "当前已无活跃 Colab 会话 · 零残留确认。",
        }

    to_stop: list[str] = []
    orphaned: list[str] = []
    for sess in active_sessions:
        name = str(sess.get("name") or "")
        if target_single and name != target_single:
            continue
        if sess.get("orphaned") or not SAFE_SESSION_NAME_RE.match(name):
            orphaned.append(str(sess.get("endpoint") or name))
        elif name not in to_stop:
            to_stop.append(name)

    terminated: list[str] = []
    failed: list[dict[str, str]] = []
    for name in to_stop:
        rc, out, err = run_colab_command(binary, ["stop", "-s", name], timeout=15.0)
        if rc == 0:
            terminated.append(name)
        else:
            _, err_msg = classify_cli_error(err, out)
            failed.append({"session": name, "error": err_msg})

    after = build_live_snapshot(probe_gpu=False, sessions_path=s_path, cache_path=c_path, colab_bin=binary)
    remaining = after["activeCount"]
    zero_residue = remaining == 0 and after["serverStatus"] == "ok"
    if zero_residue:
        msg = f"已停止 {len(terminated)} 个会话并复核云端零残留。"
    elif orphaned:
        msg = f"已停止 {len(terminated)} 个本地会话；仍有 {len(orphaned)} 个无本地记录的孤立云端分配需在 Colab 网页确认。"
    else:
        msg = f"已停止 {len(terminated)} 个会话，当前剩余 {remaining} 个活跃会话。"

    return {
        "ok": len(failed) == 0 and (zero_residue or bool(target_single)),
        "terminated": terminated,
        "failed": failed,
        "orphaned": orphaned,
        "remainingCount": remaining,
        "zeroResidue": zero_residue,
        "snapshot": after,
        "message": msg,
    }


def main(argv: list[str] | None = None) -> int:
    args = sys.argv[1:] if argv is None else argv
    mode = args[0] if args else "popover-summary"
    if mode == "popover-summary":
        result = cmd_popover_summary()
    elif mode == "full-snapshot":
        result = build_live_snapshot(probe_gpu=True, use_cache=True)
    elif mode == "refresh-all":
        result = build_live_snapshot(probe_gpu=True, use_cache=False)
    elif mode == "terminate-all":
        result = cmd_terminate_all(load_params())
    else:
        print(json.dumps({"ok": False, "error": f"Unknown mode: {mode}"}, ensure_ascii=False))
        return 2
    print(json.dumps(result, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
