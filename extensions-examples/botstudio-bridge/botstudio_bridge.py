#!/usr/bin/env python3
"""EdgeDeck Official Zero-TCC Bot Studio Connector Extension (manifest v2).

Python 3 stdlib only. Read-only discovers local Bot Studio desktop Bots via
dynamic CLI lookup (`PATH` + `~/.local/bin/botstudio`) with strict timeout and
`BOTSTUDIO_SUBAGENT=1` anti-recursion guard. Supports opening a Bot in Bot Studio
or pinning a Bot shortcut with `handoff` metadata onto EdgeDeck's Left Dock via
`edgedeck://dock/pin`. Never auto-dispatches tasks and never fabricates offline data.
"""

from __future__ import annotations

import datetime as dt
import json
import math
import os
import plistlib
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path
from typing import Any, Callable
from urllib.parse import quote

DEFAULT_CONFIG: dict[str, Any] = {
    "maxBots": 16,
    "preferredSide": "left",
    "includeOfflineHint": True,
}

MAX_CONFIG_BYTES = 65536
CLI_TIMEOUT_SECONDS = 1.8
SAFE_BOT_ID_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._:-]{0,79}$")
SECRET_KEY_RE = re.compile(r"(token|secret|api[_-]?key|password|passwd|auth|cookie|credential)", re.IGNORECASE)
TCC_PROTECTED_NAMES: frozenset[str] = frozenset({
    "desktop", "documents", "downloads", "movies", "music", "pictures",
})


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
    side = data.get("preferredSide")
    if side not in ("left", "right"):
        side = str(DEFAULT_CONFIG["preferredSide"])
    inc_hint = data.get("includeOfflineHint")
    if not isinstance(inc_hint, bool):
        inc_hint = bool(DEFAULT_CONFIG["includeOfflineHint"])
    return {
        "maxBots": _clamp_int(data.get("maxBots"), DEFAULT_CONFIG["maxBots"], 4, 40),
        "preferredSide": side,
        "includeOfflineHint": inc_hint,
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
    raw = source.get("EDGEDECK_EXT_PARAMS_JSON") or "{}"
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


def is_subagent_recursion(env: dict[str, str] | None = None) -> bool:
    source = os.environ if env is None else env
    val = source.get("BOTSTUDIO_SUBAGENT", "").strip().lower()
    return val in ("1", "true", "yes")


def _clean_text(value: Any, max_len: int = 120) -> str:
    if not isinstance(value, str):
        return ""
    cleaned = "".join(ch for ch in value if ch.isprintable()).strip()
    return cleaned[:max_len]


def _is_non_tcc_path(raw_path: str, home: Path) -> bool:
    if not raw_path:
        return False
    try:
        resolved = Path(raw_path).expanduser().resolve()
        home_resolved = home.resolve()
    except OSError:
        return False
    try:
        rel = resolved.relative_to(home_resolved)
        if rel.parts and rel.parts[0].lower() in TCC_PROTECTED_NAMES:
            return False
    except ValueError:
        pass
    return True


def resolve_botstudio_cli(
    home: Path | None = None,
    env: dict[str, str] | None = None,
) -> str | None:
    """Dynamically locate `botstudio` CLI without any hardcoded username."""
    source_env = os.environ if env is None else env
    base_home = (home or Path.home()).expanduser()

    candidates: list[Path] = []
    which_hit = shutil.which("botstudio", path=source_env.get("PATH"))
    if which_hit:
        candidates.append(Path(which_hit))

    candidates.extend([
        base_home / ".local" / "bin" / "botstudio",
        Path("/opt/homebrew/bin/botstudio"),
        Path("/usr/local/bin/botstudio"),
    ])

    seen: set[str] = set()
    for cand in candidates:
        key = str(cand)
        if key in seen:
            continue
        seen.add(key)
        try:
            if cand.is_file() and os.access(cand, os.X_OK):
                return str(cand)
        except OSError:
            continue
    return None


def resolve_botstudio_app(
    home: Path | None = None,
    app_dirs: list[Path] | None = None,
) -> str | None:
    """Dynamically locate `Bot Studio.app` (or legacy `OpenBot.app`)."""
    base_home = (home or Path.home()).expanduser()
    roots = app_dirs if app_dirs is not None else [
        Path("/Applications"),
        base_home / "Applications",
    ]
    for bundle_name in ("Bot Studio.app", "BotStudio.app", "OpenBot.app"):
        for root in roots:
            cand = root / bundle_name
            try:
                if cand.is_dir():
                    return str(cand.resolve())
            except OSError:
                continue
    return None


def _default_cli_runner(args: list[str], timeout: float = CLI_TIMEOUT_SECONDS) -> tuple[int, str, str]:
    child_env = dict(os.environ)
    child_env["PYTHONDONTWRITEBYTECODE"] = "1"
    child_env["NO_COLOR"] = "1"
    try:
        proc = subprocess.run(
            args,
            stdin=subprocess.DEVNULL,
            capture_output=True,
            text=True,
            timeout=timeout,
            check=False,
            env=child_env,
        )
        return proc.returncode, proc.stdout or "", proc.stderr or ""
    except (OSError, subprocess.SubprocessError) as exc:
        return 1, "", str(exc)


def _normalize_bot_record(raw: dict[str, Any], index: int, home: Path) -> dict[str, Any] | None:
    # Strictly ignore secret keys and extract only safe display metadata.
    safe_dict = {
        k: v for k, v in raw.items()
        if isinstance(k, str) and not SECRET_KEY_RE.search(k)
    }

    raw_id = (
        safe_dict.get("id")
        or safe_dict.get("botId")
        or safe_dict.get("bot_id")
        or safe_dict.get("slug")
        or safe_dict.get("key")
    )
    bot_id = _clean_text(str(raw_id) if raw_id is not None else "", max_len=80)
    if not bot_id or not SAFE_BOT_ID_RE.match(bot_id):
        name_seed = _clean_text(safe_dict.get("name") or safe_dict.get("title"), max_len=48)
        if not name_seed:
            return None
        slug = re.sub(r"[^A-Za-z0-9._-]+", "-", name_seed).strip("-")
        bot_id = slug if (slug and SAFE_BOT_ID_RE.match(slug)) else f"bot-{index + 1}"

    name = (
        _clean_text(safe_dict.get("name"), max_len=64)
        or _clean_text(safe_dict.get("title"), max_len=64)
        or _clean_text(safe_dict.get("displayName"), max_len=64)
        or bot_id
    )
    role = (
        _clean_text(safe_dict.get("role"), max_len=96)
        or _clean_text(safe_dict.get("description"), max_len=96)
        or _clean_text(safe_dict.get("persona"), max_len=96)
    )
    model = (
        _clean_text(safe_dict.get("model"), max_len=64)
        or _clean_text(safe_dict.get("provider"), max_len=64)
        or _clean_text(safe_dict.get("engine"), max_len=64)
    )
    raw_status = _clean_text(safe_dict.get("status") or safe_dict.get("state"), max_len=24).lower()
    if raw_status in ("running", "busy", "active", "working"):
        status = "running"
    elif raw_status in ("offline", "stopped", "disabled"):
        status = "offline"
    else:
        status = "ready"

    raw_ws = _clean_text(
        safe_dict.get("workspace") or safe_dict.get("projectPath") or safe_dict.get("cwd"),
        max_len=400,
    )
    workspace = raw_ws if (raw_ws and _is_non_tcc_path(raw_ws, home)) else ""

    return {
        "id": bot_id,
        "name": name,
        "role": role,
        "model": model,
        "status": status,
        "workspace": workspace,
    }


def parse_botstudio_bots_output(output: str, home: Path | None = None) -> list[dict[str, Any]]:
    """Parse JSON or tabular output from `botstudio bots` into sanitized Bot entries."""
    text = (output or "").strip()
    if not text:
        return []
    base_home = (home or Path.home()).expanduser()

    # 1. Try JSON array or object wrapper (`bots`, `items`, `data`, `agents`).
    if text[0] in ("[", "{"):
        try:
            parsed = json.loads(text)
            candidates: list[Any] = []
            if isinstance(parsed, list):
                candidates = parsed
            elif isinstance(parsed, dict):
                for key in ("bots", "items", "data", "agents", "profiles"):
                    val = parsed.get(key)
                    if isinstance(val, list):
                        candidates = val
                        break
            bots: list[dict[str, Any]] = []
            seen_ids: set[str] = set()
            for idx, entry in enumerate(candidates):
                if not isinstance(entry, dict):
                    continue
                norm = _normalize_bot_record(entry, idx, base_home)
                if norm and norm["id"] not in seen_ids:
                    seen_ids.add(norm["id"])
                    bots.append(norm)
            return bots
        except json.JSONDecodeError:
            pass

    # 2. Fallback: line-oriented CLI table output (skipping headers / error banners).
    bots = []
    seen_ids = set()
    header_words = {"id", "bot", "name", "status", "model", "---", "───"}
    for idx, raw_line in enumerate(text.splitlines()):
        line = raw_line.strip()
        if not line or line.lower().startswith(("error:", "warn:", "usage:", "错误", "提示")):
            continue
        if set(line) <= {"-", "=", "─", " ", "|", "+"}:
            continue
        cols = [c.strip() for c in re.split(r"\s{2,}|\t|\|", line) if c.strip()]
        if not cols:
            continue
        first_low = cols[0].lower()
        if idx == 0 and (first_low in header_words or "name" in [c.lower() for c in cols[:3]]):
            continue
        cand_id = cols[0]
        if not SAFE_BOT_ID_RE.match(cand_id):
            continue
        name = cols[1] if len(cols) >= 2 else cand_id
        status_or_model = cols[2] if len(cols) >= 3 else ""
        role = cols[3] if len(cols) >= 4 else ""
        rec = _normalize_bot_record(
            {
                "id": cand_id,
                "name": name,
                "model": status_or_model if status_or_model.lower() not in ("ready", "idle", "running", "active", "offline") else "",
                "status": status_or_model if status_or_model.lower() in ("ready", "idle", "running", "active", "offline") else "ready",
                "role": role,
            },
            idx,
            base_home,
        )
        if rec and rec["id"] not in seen_ids:
            seen_ids.add(rec["id"])
            bots.append(rec)
    return bots


def discover_bots(
    config: dict[str, Any],
    *,
    home: Path | None = None,
    env: dict[str, str] | None = None,
    app_dirs: list[Path] | None = None,
    cli_runner: Callable[[list[str]], tuple[int, str, str]] | None = None,
) -> dict[str, Any]:
    """Read-only probe of Bot Studio CLI & desktop Bots with graceful offline degradation."""
    t0 = time.monotonic()
    base_home = (home or Path.home()).expanduser()
    source_env = os.environ if env is None else env
    max_bots = int(config.get("maxBots", DEFAULT_CONFIG["maxBots"]))

    cli_path = resolve_botstudio_cli(home=base_home, env=source_env)
    app_path = resolve_botstudio_app(home=base_home, app_dirs=app_dirs)

    if is_subagent_recursion(source_env):
        return {
            "cliInstalled": cli_path is not None,
            "cliPath": cli_path or "",
            "appInstalled": app_path is not None,
            "appPath": app_path or "",
            "desktopOnline": False,
            "subagentGuarded": True,
            "statusReason": "检测到 BOTSTUDIO_SUBAGENT=1，已自动跳过递归 CLI 调用",
            "elapsedMs": int(round((time.monotonic() - t0) * 1000.0)),
            "bots": [],
        }

    if not cli_path:
        reason = (
            "已安装 Bot Studio 桌面端，未检测到 ~/.local/bin/botstudio CLI"
            if app_path
            else "未检测到本机 Bot Studio 应用或 botstudio CLI"
        )
        return {
            "cliInstalled": False,
            "cliPath": "",
            "appInstalled": app_path is not None,
            "appPath": app_path or "",
            "desktopOnline": False,
            "subagentGuarded": False,
            "statusReason": reason,
            "elapsedMs": int(round((time.monotonic() - t0) * 1000.0)),
            "bots": [],
        }

    runner = cli_runner or (lambda cmd: _default_cli_runner(cmd, timeout=CLI_TIMEOUT_SECONDS))
    probe_commands: list[list[str]] = [
        [cli_path, "bots", "--json"],
        [cli_path, "bots"],
    ]

    bots: list[dict[str, Any]] = []
    desktop_online = False
    last_err = ""

    for idx, cmd in enumerate(probe_commands):
        rc, out, err = runner(cmd)
        combined_err = (err or out or "").strip()
        if rc == 0:
            desktop_online = True
            bots = parse_botstudio_bots_output(out, home=base_home)
            break
        last_err = combined_err.splitlines()[0][:140] if combined_err else f"CLI 退出码 {rc}"
        low_err = combined_err.lower()
        # If desktop is unreachable / offline, fail fast without retrying extra subcommands.
        if (
            "不可达" in combined_err
            or "未运行" in combined_err
            or "已退出" in combined_err
            or "econnrefused" in low_err
            or "connection refused" in low_err
            or "socket" in low_err
        ):
            desktop_online = False
            break
        # Only try fallback `botstudio bots` when `--json` flag was unrecognized.
        if idx == 0 and not any(tok in low_err for tok in ("unknown option", "unrecognized", "--json", "flag")):
            break

    bots = bots[:max_bots]
    elapsed_ms = int(round((time.monotonic() - t0) * 1000.0))

    if desktop_online:
        reason = f"已连接 Bot Studio 桌面端 · 发现 {len(bots)} 个可用 Bot" if bots else "Bot Studio 在线，当前暂无已创建的 Bot"
    else:
        reason = last_err or "Bot Studio 桌面端未运行（离线保护态）"

    return {
        "cliInstalled": True,
        "cliPath": cli_path,
        "appInstalled": app_path is not None,
        "appPath": app_path or "",
        "desktopOnline": desktop_online,
        "subagentGuarded": False,
        "statusReason": reason,
        "elapsedMs": elapsed_ms,
        "bots": bots,
    }


def validate_bot_id(raw_id: Any) -> tuple[str | None, str | None]:
    if not isinstance(raw_id, str) or not raw_id.strip():
        return None, "缺少有效的 botId"
    cleaned = raw_id.strip()
    if not SAFE_BOT_ID_RE.match(cleaned) or ".." in cleaned:
        return None, f"安全拒绝：非法 botId 格式 ({cleaned[:40]})"
    return cleaned, None


def create_bot_shortcut_bundle(
    *,
    bot_id: str,
    bot_name: str,
    cli_path: str | None,
    app_path: str | None,
    shortcuts_root: Path,
) -> Path:
    """Create a lightweight zero-Terminal `.app` launcher bundle for a Bot Studio Bot.

    Clicking this pinned shortcut in EdgeDeck's Left Dock opens Bot Studio focused
    on the selected Bot without spawning Terminal.app or auto-dispatching any task.
    """
    shortcuts_root.mkdir(parents=True, exist_ok=True)
    safe_slug = re.sub(r"[^A-Za-z0-9._-]+", "-", bot_id).strip("-") or "bot"
    bundle_dir = shortcuts_root / f"BotStudio-{safe_slug}.app"
    contents_dir = bundle_dir / "Contents"
    macos_dir = contents_dir / "MacOS"
    resources_dir = contents_dir / "Resources"
    macos_dir.mkdir(parents=True, exist_ok=True)
    resources_dir.mkdir(parents=True, exist_ok=True)

    # Copy extension MIT logo.png (or Bot Studio icon) so EdgeDeck renders a crisp icon.
    ext_logo = Path(__file__).resolve().parent / "logo.png"
    icon_file_key = ""
    if app_path:
        app_res = Path(app_path) / "Contents" / "Resources"
        try:
            icns_list = sorted(app_res.glob("*.icns")) if app_res.is_dir() else []
            if icns_list:
                shutil.copyfile(icns_list[0], resources_dir / "AppIcon.icns")
                icon_file_key = "AppIcon.icns"
        except OSError:
            pass
    if not icon_file_key and ext_logo.is_file():
        try:
            shutil.copyfile(ext_logo, resources_dir / "AppIcon.png")
            icon_file_key = "AppIcon.png"
        except OSError:
            pass

    plist_payload: dict[str, Any] = {
        "CFBundleExecutable": "bot-launcher",
        "CFBundleIdentifier": f"io.edgedeck.botstudio.shortcut.{safe_slug.lower()}",
        "CFBundleName": bot_name[:64],
        "CFBundleDisplayName": bot_name[:64],
        "CFBundlePackageType": "APPL",
        "CFBundleShortVersionString": "1.0",
        "CFBundleVersion": "1",
        "LSUIElement": True,
    }
    if icon_file_key:
        plist_payload["CFBundleIconFile"] = icon_file_key

    with open(contents_dir / "Info.plist", "wb") as fp:
        plistlib.dump(plist_payload, fp)

    def _sh_quote(val: str) -> str:
        return "'" + val.replace("'", "'\\''") + "'"

    deep_link = f"botstudio://bot/{quote(bot_id, safe='')}"
    lines = [
        "#!/bin/sh",
        "# EdgeDeck Bot Studio shortcut launcher (read-only open, never auto-dispatches tasks)",
        f"/usr/bin/open {_sh_quote(deep_link)} >/dev/null 2>&1 && exit 0",
    ]
    if app_path:
        lines.append(f"exec /usr/bin/open -a {_sh_quote(app_path)}")
    else:
        lines.append("exec /usr/bin/open -a 'Bot Studio'")

    launcher_path = macos_dir / "bot-launcher"
    launcher_path.write_text("\n".join(lines) + "\n", encoding="utf-8")
    os.chmod(launcher_path, 0o755)
    return bundle_dir.resolve()


def build_edgedeck_pin_url(
    *,
    target_path: str,
    title: str,
    side: str,
    bot_id: str,
    summary_note: str = "",
    project_path: str = "",
) -> str:
    safe_side = side if side in ("left", "right") else "left"
    parts = [
        f"path={quote(target_path, safe='')}",
        f"title={quote(title[:80], safe='')}",
        f"side={safe_side}",
        "groupTag=ai-agent",
        f"sourceAgent={quote('Bot Studio', safe='')}",
        f"sessionID={quote(bot_id, safe='')}",
    ]
    if summary_note:
        parts.append(f"summaryNote={quote(summary_note[:140], safe='')}")
    if project_path:
        parts.append(f"projectPath={quote(project_path, safe='')}")
    return "edgedeck://dock/pin?" + "&".join(parts)


def action_status(
    config: dict[str, Any],
    *,
    home: Path | None = None,
    env: dict[str, str] | None = None,
    app_dirs: list[Path] | None = None,
    cli_runner: Callable[[list[str]], tuple[int, str, str]] | None = None,
) -> tuple[int, dict[str, Any]]:
    state = discover_bots(
        config,
        home=home,
        env=env,
        app_dirs=app_dirs,
        cli_runner=cli_runner,
    )
    bots: list[dict[str, Any]] = state["bots"]
    side = str(config.get("preferredSide", "left"))
    running_count = sum(1 for b in bots if b.get("status") == "running")

    if state["subagentGuarded"]:
        badge, tone = "防递归保护", "neutral"
    elif state["desktopOnline"]:
        badge = f"{len(bots)} 个 Bot" if bots else "在线 · 0 Bot"
        tone = "ok" if bots else "accent"
    elif state["appInstalled"] or state["cliInstalled"]:
        badge, tone = "离线待机", "neutral"
    else:
        badge, tone = "未安装", "warn"

    metrics = [
        {"label": "可用 Bot", "value": f"{len(bots)}", "tone": "ok" if bots else "neutral"},
        {"label": "运行中", "value": f"{running_count}", "tone": "accent" if running_count else "neutral"},
        {"label": "桌面端", "value": "在线" if state["desktopOnline"] else "离线", "tone": "ok" if state["desktopOnline"] else "neutral"},
        {"label": "探测耗时", "value": f"{state['elapsedMs']} ms", "tone": "neutral"},
    ]

    items: list[dict[str, Any]] = []
    for bot in bots[:8]:
        detail_parts = [p for p in (bot.get("model"), bot.get("role")) if p]
        detail = " · ".join(detail_parts) if detail_parts else f"ID: {bot['id']}"
        bot_params = {
            "botId": bot["id"],
            "name": bot["name"],
            "role": bot.get("role", ""),
            "model": bot.get("model", ""),
            "workspace": bot.get("workspace", ""),
            "side": side,
        }
        items.append({
            "id": f"bot-{bot['id']}",
            "label": bot["name"],
            "detail": detail,
            "value": "运行中" if bot.get("status") == "running" else "",
            "tone": "ok" if bot.get("status") == "running" else "accent",
            "action": "open_bot",
            "params": bot_params,
            "buttons": [
                {"label": "打开", "action": "open_bot", "params": bot_params},
                {"label": "钉入左侧" if side == "left" else "钉入右侧", "action": "pin_bot", "params": bot_params},
            ],
        })

    if not items and config.get("includeOfflineHint", True) and (state["appInstalled"] or state["cliInstalled"]):
        items.append({
            "id": "launch-botstudio",
            "label": "启动 Bot Studio 桌面端",
            "detail": "启动后即可只读同步全部桌面 Bot 并一键固定到侧边栏",
            "tone": "accent",
            "action": "open_app",
            "params": {},
        })

    return 0, {
        "badge": badge,
        "tone": tone,
        "summary": state["statusReason"],
        "metrics": metrics,
        "items": items,
        "updatedAt": _now_iso(),
        "config": config,
        "state": state,
    }


def action_open_app(
    params: dict[str, Any],
    *,
    home: Path | None = None,
    env: dict[str, str] | None = None,
    app_dirs: list[Path] | None = None,
    cmd_runner: Callable[[list[str]], tuple[int, str, str]] | None = None,
) -> tuple[int, dict[str, Any]]:
    if is_subagent_recursion(env):
        return 2, {"ok": False, "error": "检测到 BOTSTUDIO_SUBAGENT=1，已阻止递归拉起应用"}

    app_path = resolve_botstudio_app(home=home, app_dirs=app_dirs)
    cmd = ["/usr/bin/open", "-a", app_path if app_path else "Bot Studio"]
    if is_dry_run(params, env):
        return 0, {
            "ok": True,
            "dryRun": True,
            "command": cmd,
            "message": "试运行：将启动 Bot Studio 桌面端",
        }

    runner = cmd_runner or (lambda c: _default_cli_runner(c, timeout=4.0))
    rc, _, err = runner(cmd)
    if rc != 0:
        return 1, {"ok": False, "error": err.strip() or "无法打开 Bot Studio，请确认已安装"}
    return 0, {"ok": True, "message": "已唤起 Bot Studio 桌面端"}


def action_open_bot(
    params: dict[str, Any],
    *,
    home: Path | None = None,
    env: dict[str, str] | None = None,
    app_dirs: list[Path] | None = None,
    cmd_runner: Callable[[list[str]], tuple[int, str, str]] | None = None,
) -> tuple[int, dict[str, Any]]:
    if is_subagent_recursion(env):
        return 2, {"ok": False, "error": "检测到 BOTSTUDIO_SUBAGENT=1，已阻止递归打开 Bot"}

    bot_id, err = validate_bot_id(params.get("botId"))
    if err or not bot_id:
        return 2, {"ok": False, "error": err or "无效的 botId"}

    bot_name = _clean_text(params.get("name"), max_len=64) or bot_id
    app_path = resolve_botstudio_app(home=home, app_dirs=app_dirs)
    deep_link = f"botstudio://bot/{quote(bot_id, safe='')}"
    primary_cmd = ["/usr/bin/open", deep_link]
    fallback_cmd = ["/usr/bin/open", "-a", app_path if app_path else "Bot Studio"]

    if is_dry_run(params, env):
        return 0, {
            "ok": True,
            "dryRun": True,
            "botId": bot_id,
            "name": bot_name,
            "command": primary_cmd,
            "fallbackCommand": fallback_cmd,
            "message": f"试运行：将在 Bot Studio 打开「{bot_name}」",
        }

    runner = cmd_runner or (lambda c: _default_cli_runner(c, timeout=4.0))
    rc, _, _ = runner(primary_cmd)
    if rc != 0:
        rc2, _, err2 = runner(fallback_cmd)
        if rc2 != 0:
            return 1, {"ok": False, "error": err2.strip() or "打开 Bot Studio 失败"}
    return 0, {
        "ok": True,
        "botId": bot_id,
        "name": bot_name,
        "message": f"已在 Bot Studio 打开「{bot_name}」",
    }


def action_pin_bot(
    params: dict[str, Any],
    config: dict[str, Any],
    *,
    home: Path | None = None,
    env: dict[str, str] | None = None,
    app_dirs: list[Path] | None = None,
    shortcuts_root: Path | None = None,
    cmd_runner: Callable[[list[str]], tuple[int, str, str]] | None = None,
) -> tuple[int, dict[str, Any]]:
    bot_id, err = validate_bot_id(params.get("botId"))
    if err or not bot_id:
        return 2, {"ok": False, "error": err or "无效的 botId"}

    base_home = (home or Path.home()).expanduser()
    bot_name = _clean_text(params.get("name"), max_len=64) or bot_id
    role = _clean_text(params.get("role"), max_len=96)
    model = _clean_text(params.get("model"), max_len=64)
    raw_ws = _clean_text(params.get("workspace"), max_len=400)
    workspace = raw_ws if (raw_ws and _is_non_tcc_path(raw_ws, base_home)) else ""

    raw_side = params.get("side")
    side = raw_side if raw_side in ("left", "right") else str(config.get("preferredSide", "left"))
    if side not in ("left", "right"):
        side = "left"

    summary_parts = [p for p in (model, role) if p]
    summary_note = " · ".join(summary_parts) if summary_parts else f"Bot ID: {bot_id}"

    cli_path = resolve_botstudio_cli(home=base_home, env=env)
    app_path = resolve_botstudio_app(home=base_home, app_dirs=app_dirs)
    resolved_shortcuts_root = shortcuts_root or (
        base_home / "Library" / "Application Support" / "EdgeDeck" / "BotStudioBots"
    )

    try:
        bundle_path = create_bot_shortcut_bundle(
            bot_id=bot_id,
            bot_name=f"Bot · {bot_name}" if not bot_name.lower().startswith("bot") else bot_name,
            cli_path=cli_path,
            app_path=app_path,
            shortcuts_root=resolved_shortcuts_root,
        )
    except OSError as exc:
        return 1, {"ok": False, "error": f"创建快捷启动器失败：{exc}"}

    display_title = f"Bot · {bot_name}" if not bot_name.lower().startswith("bot") else bot_name
    pin_url = build_edgedeck_pin_url(
        target_path=str(bundle_path),
        title=display_title,
        side=side,
        bot_id=bot_id,
        summary_note=summary_note,
        project_path=workspace,
    )
    cmd = ["/usr/bin/open", pin_url]

    if is_dry_run(params, env):
        return 0, {
            "ok": True,
            "dryRun": True,
            "botId": bot_id,
            "title": display_title,
            "side": side,
            "shortcutPath": str(bundle_path),
            "url": pin_url,
            "command": cmd,
            "message": f"试运行：将「{display_title}」固定到 EdgeDeck {'左侧' if side == 'left' else '右侧'}栏",
        }

    runner = cmd_runner or (lambda c: _default_cli_runner(c, timeout=4.0))
    rc, _, err_out = runner(cmd)
    if rc != 0:
        return 1, {"ok": False, "error": err_out.strip() or "调用 edgedeck:// 固定失败"}

    return 0, {
        "ok": True,
        "botId": bot_id,
        "title": display_title,
        "side": side,
        "shortcutPath": str(bundle_path),
        "url": pin_url,
        "message": f"已将「{display_title}」固定到 EdgeDeck {'左侧' if side == 'left' else '右侧'}栏（附带 Bot Studio 来源交接标记）",
    }


def dispatch(argv: list[str], env: dict[str, str] | None = None) -> tuple[int, dict[str, Any]]:
    action = argv[1].strip() if len(argv) > 1 and argv[1].strip() else "status"
    config = load_config(env)
    params = load_params(env)

    if action == "status":
        return action_status(config, env=env)
    if action == "open_app":
        return action_open_app(params, env=env)
    if action == "open_bot":
        return action_open_bot(params, env=env)
    if action == "pin_bot":
        return action_pin_bot(params, config, env=env)

    return 2, {
        "ok": False,
        "error": f"Unknown action: {action}",
        "supportedActions": ["status", "open_app", "open_bot", "pin_bot"],
    }


def main(argv: list[str] | None = None) -> int:
    code, payload = dispatch(sys.argv if argv is None else argv)
    print(json.dumps(payload, ensure_ascii=False))
    return code


if __name__ == "__main__":
    raise SystemExit(main())
