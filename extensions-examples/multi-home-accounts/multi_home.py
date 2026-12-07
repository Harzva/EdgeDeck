#!/usr/bin/env python3
"""EdgeDeck Zero-TCC Multi-Home / Multi-Account Agent Manager (manifest v2).

Groups local AI agents (Google / Codex / Claude / Kimi / OpenCode) by provider,
discovers the default HOME plus isolated per-account HOME directories that live
strictly inside the current user's HOME, and launches CLIs / desktop Apps against
a chosen HOME. Python 3 stdlib only.

Privacy / TCC contract:
  * never scans Desktop / Documents / Downloads / Movies / Music / Pictures;
  * never uses AppleScript or Accessibility; launches go through `/usr/bin/open`;
  * every launch parameter is allowlisted and validated; commands are list-args only.
"""

from __future__ import annotations

import datetime as dt
import json
import os
import shlex
import shutil
import stat
import subprocess
import sys
import tempfile
import time
from pathlib import Path
from typing import Any, Callable

OPEN_BIN = "/usr/bin/open"
MAX_CHILDREN_PER_ROOT = 40
TCC_DIR_NAMES = frozenset({"Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures"})

DEFAULT_CONFIG: dict[str, Any] = {
    "extraHomeDirs": "",
    "showSingleAccountFlat": True,
}

# provider key -> display metadata
PROVIDERS: dict[str, dict[str, Any]] = {
    "google": {
        "name": "Google",
        "cli": "agy",
        "cliLabel": "AGY CLI",
        "apps": [("antigravity", "Antigravity", "Antigravity.app"), ("gemini", "Gemini", "Gemini.app")],
        "markers": (".gemini", ".agy", ".antigravity"),
        "roots": (".gemini-accounts", ".agy-accounts", ".antigravity-accounts"),
    },
    "codex": {
        "name": "Codex",
        "cli": "codex",
        "cliLabel": "CLI",
        "apps": [("codex", "APP", "Codex.app")],
        "markers": (".codex",),
        "roots": (".codex-managed-agent/accounts",),
    },
    "claude": {
        "name": "Claude",
        "cli": "claude",
        "cliLabel": "CLI",
        "apps": [("claude", "APP", "Claude.app")],
        "markers": (".claude", ".claude.json"),
        "roots": (".claude-accounts",),
    },
    "kimi": {
        "name": "Kimi",
        "cli": "kimi",
        "cliLabel": "CLI",
        "apps": [("kimi", "APP", "Kimi.app")],
        "markers": (".kimi", ".kimi-code"),
        "roots": (),
    },
    "opencode": {
        "name": "OpenCode",
        "cli": "opencode",
        "cliLabel": "CLI",
        "apps": [("opencode", "APP", "OpenCode.app")],
        "markers": (".opencode", ".config/opencode"),
        "roots": (),
    },
}
PROVIDER_ORDER: tuple[str, ...] = ("google", "codex", "claude", "kimi", "opencode")
CLI_ALLOWLIST: frozenset[str] = frozenset(PROVIDERS)
APP_ALLOWLIST: dict[str, tuple[str, str, str]] = {
    key: (provider, label, bundle)
    for provider, meta in PROVIDERS.items()
    for key, label, bundle in meta["apps"]
}
# app key -> macOS application name used with `open -a`
APP_NAMES: dict[str, str] = {key: bundle[:-4] for key, (_p, _l, bundle) in APP_ALLOWLIST.items()}

CLI_EXTRA_DIRS = (
    ".local/bin", ".kimi-code/bin", ".opencode/bin", ".bun/bin", ".cargo/bin",
    ".claude/local", ".npm-global/bin", ".antigravity/bin",
)
SYSTEM_PATH_DIRS = ("/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin")


def _now_iso() -> str:
    return dt.datetime.now().astimezone().isoformat(timespec="seconds")


# ---------------------------------------------------------------- config ----

def sanitize_config(raw: Any) -> dict[str, Any]:
    data = raw if isinstance(raw, dict) else {}
    cfg = dict(DEFAULT_CONFIG)
    extra = data.get("extraHomeDirs")
    if isinstance(extra, str):
        cfg["extraHomeDirs"] = extra.strip()[:512]
    flat = data.get("showSingleAccountFlat")
    if isinstance(flat, bool):
        cfg["showSingleAccountFlat"] = flat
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


# ------------------------------------------------------------ path safety ----

def home_dir() -> Path:
    return Path(os.path.expanduser("~"))


def has_control_chars(value: str) -> bool:
    return any(ord(ch) < 32 or ord(ch) == 127 for ch in value)


def _resolve(path: Path) -> Path | None:
    try:
        return path.resolve()
    except (OSError, RuntimeError):
        return None


def is_safe_home_path(path: Path, home: Path | None = None) -> bool:
    """True if `path` resolves strictly inside (or equal to) $HOME and avoids TCC folders."""
    base = _resolve(home or home_dir())
    target = _resolve(path)
    if base is None or target is None:
        return False
    try:
        rel = target.relative_to(base)
    except ValueError:
        return False
    return not any(part in TCC_DIR_NAMES for part in rel.parts[:1])


def _safe_isdir(path: Path) -> bool:
    try:
        return path.is_dir()
    except OSError:
        return False


def _safe_exists(path: Path) -> bool:
    try:
        return path.exists()
    except OSError:
        return False


def abbreviate_home(path: Path, home: Path | None = None) -> str:
    base = str(home or home_dir())
    text = str(path)
    if text == base:
        return "~"
    if text.startswith(base.rstrip("/") + "/"):
        return "~" + text[len(base.rstrip("/")):]
    return text


# ------------------------------------------------------------- discovery ----

def cli_search_dirs(home: Path | None = None) -> list[str]:
    base = home or home_dir()
    dirs: list[str] = [str(base / rel) for rel in CLI_EXTRA_DIRS]
    dirs.extend(SYSTEM_PATH_DIRS)
    for part in (os.environ.get("PATH") or "").split(os.pathsep):
        if part and part not in dirs:
            dirs.append(part)
    return dirs


def find_cli(provider: str, home: Path | None = None, search_dirs: list[str] | None = None) -> str | None:
    meta = PROVIDERS.get(provider)
    if meta is None:
        return None
    dirs = search_dirs if search_dirs is not None else cli_search_dirs(home)
    return shutil.which(meta["cli"], path=os.pathsep.join(dirs))


def find_app_bundle(app_key: str, home: Path | None = None, app_dirs: list[Path] | None = None) -> Path | None:
    entry = APP_ALLOWLIST.get(app_key)
    if entry is None:
        return None
    dirs = app_dirs if app_dirs is not None else [Path("/Applications"), (home or home_dir()) / "Applications"]
    for directory in dirs:
        candidate = directory / entry[2]
        if _safe_isdir(candidate):
            return candidate
    return None


def _has_marker(directory: Path, markers: tuple[str, ...]) -> bool:
    return any(_safe_exists(directory / marker) for marker in markers)


def _list_children(root: Path) -> list[Path]:
    try:
        names = sorted(os.listdir(root))
    except OSError:
        return []
    children: list[Path] = []
    for name in names:
        if name.startswith("._") or name == ".DS_Store":
            continue
        child = root / name
        if _safe_isdir(child):
            children.append(child)
        if len(children) >= MAX_CHILDREN_PER_ROOT:
            break
    return children


def parse_extra_dirs(raw: str, home: Path | None = None) -> list[Path]:
    base = home or home_dir()
    result: list[Path] = []
    for piece in (raw or "").split(","):
        text = piece.strip()
        if not text or has_control_chars(text):
            continue
        if text == "~" or text.startswith("~/"):
            candidate = base / text[2:] if text != "~" else base
        else:
            candidate = Path(text)
        if not candidate.is_absolute():
            continue
        if not is_safe_home_path(candidate, base) or not _safe_isdir(candidate):
            continue
        result.append(candidate)
    return result


def discover_homes(config: dict[str, Any], home: Path | None = None) -> dict[str, list[dict[str, Any]]]:
    """Return provider -> [account dict] (default account first, isolated accounts sorted)."""
    base = home or home_dir()
    base_real = _resolve(base) or base
    found: dict[str, list[dict[str, Any]]] = {key: [] for key in PROVIDER_ORDER}
    seen: dict[str, set[str]] = {key: set() for key in PROVIDER_ORDER}

    def add(provider: str, path: Path, name: str, is_default: bool) -> None:
        real = _resolve(path) or path
        key = str(real)
        if key in seen[provider]:
            return
        seen[provider].add(key)
        found[provider].append({
            "provider": provider,
            "name": name,
            "home": str(path),
            "homeShort": abbreviate_home(path, base),
            "isDefault": is_default,
        })

    # Default HOME: included when the provider has an installed CLI/App or local state.
    for provider in PROVIDER_ORDER:
        meta = PROVIDERS[provider]
        has_cli = find_cli(provider, base) is not None
        has_app = any(find_app_bundle(key, base) for key, _l, _b in meta["apps"])
        if has_cli or has_app or _has_marker(base, meta["markers"]):
            add(provider, base, "默认", True)

    # Standard isolated roots (strictly inside $HOME).
    for provider in PROVIDER_ORDER:
        for rel in PROVIDERS[provider]["roots"]:
            root = base / rel
            if not is_safe_home_path(root, base) or not _safe_isdir(root):
                continue
            for child in _list_children(root):
                if not is_safe_home_path(child, base):
                    continue
                add(provider, child, child.name, False)

    # User-supplied extra roots: infer provider from marker dirs inside each child.
    for root in parse_extra_dirs(str(config.get("extraHomeDirs") or ""), base):
        candidates = [root] + _list_children(root)
        for child in candidates:
            if not is_safe_home_path(child, base):
                continue
            if (_resolve(child) or child) == base_real:
                continue
            for provider in PROVIDER_ORDER:
                if _has_marker(child, PROVIDERS[provider]["markers"]):
                    add(provider, child, child.name, False)

    for provider in PROVIDER_ORDER:
        found[provider].sort(key=lambda a: (not a["isDefault"], a["name"].lower()))
    return found


# --------------------------------------------------------------- buttons ----

def build_buttons(provider: str, account: dict[str, Any], cli_ok: bool, app_ok: dict[str, bool]) -> list[dict[str, Any]]:
    meta = PROVIDERS[provider]
    home = account["home"]
    buttons: list[dict[str, Any]] = [{
        "label": meta["cliLabel"],
        "kind": "cli",
        "action": "launch_cli",
        "params": {"provider": provider, "home": home},
        "enabled": bool(cli_ok),
    }]
    for key, label, _bundle in meta["apps"]:
        buttons.append({
            "label": label,
            "kind": "app",
            "action": "launch_app",
            "params": {"provider": provider, "app": key, "home": home},
            "enabled": bool(app_ok.get(key)),
        })
    return buttons


def build_groups(config: dict[str, Any], home: Path | None = None) -> list[dict[str, Any]]:
    base = home or home_dir()
    homes = discover_homes(config, base)
    flat_single = bool(config.get("showSingleAccountFlat", True))
    groups: list[dict[str, Any]] = []
    for provider in PROVIDER_ORDER:
        accounts = homes.get(provider) or []
        if not accounts:
            continue
        meta = PROVIDERS[provider]
        cli_ok = find_cli(provider, base) is not None
        app_ok = {key: find_app_bundle(key, base) is not None for key, _l, _b in meta["apps"]}
        multi = len(accounts) >= 2 or not flat_single
        rows: list[dict[str, Any]] = []
        for acct in accounts:
            row = dict(acct)
            row["indented"] = bool(multi)
            row["buttons"] = build_buttons(provider, acct, cli_ok, app_ok)
            rows.append(row)
        groups.append({
            "provider": provider,
            "name": meta["name"],
            "accountCount": len(accounts),
            "indented": bool(multi),
            "cliInstalled": cli_ok,
            "appsInstalled": [key for key, ok in app_ok.items() if ok],
            "accounts": rows,
        })
    return groups


# -------------------------------------------------------------- snapshot ----

def build_snapshot(
    config: dict[str, Any],
    *,
    mode: str = "card",
    home: Path | None = None,
) -> dict[str, Any]:
    base = home or home_dir()
    groups = build_groups(config, base)
    agent_count = len(groups)
    isolated = sum(1 for g in groups for a in g["accounts"] if not a["isDefault"])
    total_accounts = sum(g["accountCount"] for g in groups)
    cli_count = sum(1 for g in groups if g["cliInstalled"])
    app_count = sum(len(g["appsInstalled"]) for g in groups)

    items: list[dict[str, Any]] = []
    for g in groups:
        if g["indented"]:
            items.append({
                "id": f"hdr-{g['provider']}",
                "label": g["name"],
                "detail": f"{g['accountCount']} 个账号",
                "tone": "accent",
                "kind": "header",
                "indented": False,
            })
        for acct in g["accounts"]:
            if g["indented"]:
                label, detail = acct["name"], acct["homeShort"]
            else:
                label, detail = g["name"], acct["homeShort"]
            items.append({
                "id": f"acct-{g['provider']}-{acct['name']}",
                "label": label,
                "detail": detail,
                "tone": "ok" if any(b["enabled"] for b in acct["buttons"]) else "neutral",
                "kind": "account",
                "provider": g["provider"],
                "indented": g["indented"],
                "buttons": acct["buttons"],
                "action": "open_home",
                "params": {"home": acct["home"]},
            })

    if agent_count == 0:
        summary = "未发现已安装的智能体 CLI / App 或隔离 Home 账号"
        badge, tone = "未发现", "neutral"
    else:
        summary = f"{agent_count} 个智能体 · {total_accounts} 个账号（{isolated} 个隔离 Home）"
        badge, tone = f"{total_accounts} 账号", ("ok" if isolated else "accent")

    snap: dict[str, Any] = {
        "badge": badge,
        "tone": tone,
        "summary": summary,
        "metrics": [
            {"label": "已发现智能体", "value": str(agent_count), "tone": "accent" if agent_count else "neutral"},
            {"label": "隔离 Home 账号", "value": str(isolated), "tone": "ok" if isolated else "neutral"},
            {"label": "可用 CLI / APP", "value": f"{cli_count} / {app_count}", "tone": "accent" if cli_count or app_count else "neutral"},
        ],
        "items": items,
        "updatedAt": _now_iso(),
        "config": config,
    }
    if mode == "workbench":
        snap["state"] = {
            "groups": groups,
            "agentCount": agent_count,
            "isolatedCount": isolated,
            "cliCount": cli_count,
            "appCount": app_count,
        }
    else:
        snap["state"] = {"agentCount": agent_count, "isolatedCount": isolated, "accountCount": total_accounts}
    return snap


# --------------------------------------------------------------- actions ----

def _default_runner(argv: list[str]) -> int:
    try:
        return subprocess.run(
            argv, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL, timeout=5, check=False,
        ).returncode
    except (OSError, subprocess.SubprocessError):
        return 1


def validate_home(raw: Any, home: Path | None = None) -> tuple[Path | None, str]:
    if not isinstance(raw, str) or not raw.strip():
        return None, "缺少 home 参数"
    text = raw.strip()
    if has_control_chars(text):
        return None, "拒绝：home 含控制字符"
    if text == "~" or text.startswith("~/"):
        text = str((home or home_dir()) / text[2:]) if text != "~" else str(home or home_dir())
    path = Path(text)
    if not path.is_absolute():
        return None, "拒绝：home 必须为绝对路径"
    if not _safe_isdir(path):
        return None, "拒绝：home 目录不存在"
    if not is_safe_home_path(path, home):
        return None, "拒绝：home 必须位于当前用户 HOME 内且不含 TCC 目录"
    return path, ""


def _cache_dir(env: dict[str, str] | None = None) -> Path:
    source = os.environ if env is None else env
    raw = (source.get("EDGEDECK_WIDGET_CACHE_DIR") or "").strip()
    return Path(raw) if raw else Path(tempfile.gettempdir())


def write_launcher(cli_path: str, home: Path, cache_dir: Path) -> Path:
    cache_dir.mkdir(parents=True, exist_ok=True)
    cutoff = time.time() - 3600
    for old in cache_dir.glob("multihome-*.command"):
        try:
            if old.stat().st_mtime < cutoff:
                old.unlink()
        except OSError:
            pass
    fd, name = tempfile.mkstemp(prefix="multihome-", suffix=".command", dir=str(cache_dir))
    script = (
        "#!/bin/zsh\n"
        f"export HOME={shlex.quote(str(home))}\n"
        'cd "$HOME" 2>/dev/null || true\n'
        f"exec {shlex.quote(cli_path)}\n"
    )
    with os.fdopen(fd, "w", encoding="utf-8") as handle:
        handle.write(script)
    os.chmod(name, stat.S_IRWXU)
    return Path(name)


def action_launch_cli(
    params: dict[str, Any],
    *,
    home: Path | None = None,
    env: dict[str, str] | None = None,
    runner: Callable[[list[str]], int] | None = None,
    search_dirs: list[str] | None = None,
) -> tuple[int, dict[str, Any]]:
    provider = params.get("provider")
    if not isinstance(provider, str) or provider.strip().lower() not in CLI_ALLOWLIST:
        return 2, {"ok": False, "error": "拒绝：仅允许白名单智能体", "allowed": sorted(CLI_ALLOWLIST)}
    provider = provider.strip().lower()
    target, err = validate_home(params.get("home"), home)
    if target is None:
        return 2, {"ok": False, "error": err}
    cli = find_cli(provider, home, search_dirs)
    if cli is None:
        return 1, {"ok": False, "error": f"未找到 {PROVIDERS[provider]['cli']} 命令行工具"}
    try:
        launcher = write_launcher(cli, target, _cache_dir(env))
    except OSError:
        return 1, {"ok": False, "error": "无法写入临时启动脚本"}
    if (runner or _default_runner)([OPEN_BIN, str(launcher)]) != 0:
        return 1, {"ok": False, "error": f"拉起 {PROVIDERS[provider]['name']} CLI 失败"}
    return 0, {"ok": True, "provider": provider, "message": f"已在终端拉起 {PROVIDERS[provider]['cli']}（{abbreviate_home(target, home)}）"}


def action_launch_app(
    params: dict[str, Any],
    *,
    home: Path | None = None,
    runner: Callable[[list[str]], int] | None = None,
    app_dirs: list[Path] | None = None,
) -> tuple[int, dict[str, Any]]:
    provider = params.get("provider")
    app = params.get("app")
    if not isinstance(provider, str) or provider.strip().lower() not in CLI_ALLOWLIST:
        return 2, {"ok": False, "error": "拒绝：仅允许白名单智能体", "allowed": sorted(CLI_ALLOWLIST)}
    provider = provider.strip().lower()
    if not isinstance(app, str) or app.strip().lower() not in APP_ALLOWLIST:
        return 2, {"ok": False, "error": "拒绝：仅允许白名单桌面应用", "allowed": sorted(APP_ALLOWLIST)}
    app = app.strip().lower()
    if APP_ALLOWLIST[app][0] != provider:
        return 2, {"ok": False, "error": "拒绝：应用与智能体不匹配"}
    target, err = validate_home(params.get("home"), home)
    if target is None:
        return 2, {"ok": False, "error": err}
    bundle = find_app_bundle(app, home, app_dirs)
    if bundle is None:
        return 1, {"ok": False, "error": f"未在 /Applications 或 ~/Applications 找到 {APP_ALLOWLIST[app][2]}"}
    base_real = _resolve(home or home_dir()) or (home or home_dir())
    is_default = (_resolve(target) or target) == base_real
    if is_default:
        argv = [OPEN_BIN, "-a", str(bundle)]
    else:
        argv = [OPEN_BIN, "-n", "--env", f"HOME={target}", "-a", str(bundle)]
    if (runner or _default_runner)(argv) != 0:
        return 1, {"ok": False, "error": f"打开 {APP_NAMES[app]} 失败"}
    return 0, {"ok": True, "provider": provider, "app": app, "message": f"已打开 {APP_NAMES[app]}（{abbreviate_home(target, home)}）"}


def action_open_home(
    params: dict[str, Any],
    *,
    home: Path | None = None,
    runner: Callable[[list[str]], int] | None = None,
) -> tuple[int, dict[str, Any]]:
    target, err = validate_home(params.get("home"), home)
    if target is None:
        return 2, {"ok": False, "error": err}
    if (runner or _default_runner)([OPEN_BIN, str(target)]) != 0:
        return 1, {"ok": False, "error": "打开目录失败"}
    return 0, {"ok": True, "message": f"已在访达中打开 {abbreviate_home(target, home)}"}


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
    if action == "launch_cli":
        return action_launch_cli(load_params(env), env=env)
    if action == "launch_app":
        return action_launch_app(load_params(env))
    if action == "open_home":
        return action_open_home(load_params(env))
    return 2, {
        "ok": False,
        "error": f"Unknown action: {action}",
        "supportedActions": ["status", "refresh", "launch_cli", "launch_app", "open_home"],
    }


def main(argv: list[str] | None = None) -> int:
    code, payload = dispatch(sys.argv if argv is None else argv)
    print(json.dumps(payload, ensure_ascii=False))
    return code


if __name__ == "__main__":
    raise SystemExit(main())
