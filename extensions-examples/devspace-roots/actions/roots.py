#!/usr/bin/env python3
"""Update DevSpace's allowed roots using its installed configuration API."""

from contextlib import contextmanager
import fcntl
import json
import os
from pathlib import Path
import subprocess
import sys
import time
from urllib.parse import unquote, urlsplit
from urllib.request import build_opener, ProxyHandler


HOME = Path.home()
CONFIG_DIR = Path(os.environ.get("DEVSPACE_CONFIG_DIR", HOME / ".devspace"))
DEVSPACE_MODULE = HOME / ".local/share/devspace/install/npm/lib/node_modules/@waishnav/devspace/dist/user-config.js"
NODE = HOME / ".hermes/node/bin/node"
LAUNCHD_LABEL = "local.devspace.server"
SYSTEM_ROOTS = tuple(Path(path) for path in (
    "/System", "/Library", "/Applications", "/etc", "/private/etc", "/usr",
    "/bin", "/sbin", "/dev", "/var", "/private/var",
))
PRIVATE_HOME_ROOTS = (
    ".ssh", ".gnupg", ".aws", ".kube", ".devspace", ".cloudflared",
    ".codex", ".codex-managed-agent", ".gemini", ".harvis", "Library",
)
TOP_LEVEL_ROOTS = {Path(path) for path in (
    "/", "/Users", "/Volumes", "/private", "/cores", "/opt", "/tmp",
    "/private/tmp", "/System/Volumes/Data",
)}
CONFIG_SCRIPT = """
import { readFileSync } from 'node:fs';
import { pathToFileURL } from 'node:url';
const api = await import(pathToFileURL(process.argv[1]).href);
const roots = JSON.parse(readFileSync(0, 'utf8'));
if (roots !== null) api.setDevspaceConfigValue(['workspaces', 'allowedRoots'], roots);
const files = api.loadDevspaceFiles();
const { workspaces, server } = files.config;
process.stdout.write(JSON.stringify({ roots: workspaces.allowedRoots, port: server.port }));
"""


def devspace_config(roots=None):
    if not (CONFIG_DIR / "config.jsonc").is_file() or not DEVSPACE_MODULE.is_file() or not NODE.is_file():
        raise ValueError("找不到本机 DevSpace 安装或配置。")
    process = subprocess.run(
        [str(NODE), "--input-type=module", "-e", CONFIG_SCRIPT, str(DEVSPACE_MODULE)],
        input=json.dumps(roots),
        text=True,
        capture_output=True,
        timeout=6,
        env={**os.environ, "DEVSPACE_CONFIG_DIR": str(CONFIG_DIR)},
    )
    if process.returncode:
        raise ValueError("DevSpace 配置读写失败，请检查本机 config.jsonc。")
    return json.loads(process.stdout)


def validate_folder(value):
    value = value.strip()
    if len(value) >= 2 and value[0] in "\"'`" and value[0] == value[-1]:
        value = value[1:-1]
    if value.startswith("file:"):
        uri = urlsplit(value)
        if uri.scheme != "file" or uri.netloc not in ("", "localhost") or uri.query or uri.fragment:
            raise ValueError("请输入本机目录路径。")
        value = unquote(uri.path)
    path = Path(value).expanduser()
    if not path.is_absolute():
        raise ValueError("请输入以 / 或 ~/ 开头的完整目录路径。")
    real = path.resolve(strict=True)
    home_paths = (HOME, HOME.resolve())
    blocked_exact = {str(item).casefold() for item in (*TOP_LEVEL_ROOTS, *home_paths)}
    blocked_trees = {
        str(item).casefold() for item in
        (*SYSTEM_ROOTS, *(home / name for home in home_paths for name in PRIVATE_HOME_ROOTS))
    }
    for candidate in (Path(os.path.normpath(path)), real):
        tree = {str(item).casefold() for item in (candidate, *candidate.parents)}
        if str(candidate).casefold() in blocked_exact or tree & blocked_trees:
            raise ValueError("请选择具体的项目目录，系统与凭据目录无法添加。")
    if not real.is_dir():
        raise ValueError("请选择文件夹。")
    return real


def reload_server(port):
    if os.environ.get("DEVSPACE_ROOTS_SKIP_RESTART") == "1":
        return True
    try:
        subprocess.run(
            ["/bin/launchctl", "kickstart", "-k", f"gui/{os.getuid()}/{LAUNCHD_LABEL}"],
            capture_output=True, check=True, timeout=8,
        )
    except (OSError, subprocess.SubprocessError):
        return False
    health_url = f"http://127.0.0.1:{int(port)}/healthz"
    opener = build_opener(ProxyHandler({}))
    deadline = time.monotonic() + 5
    while time.monotonic() < deadline:
        try:
            with opener.open(health_url, timeout=0.4) as response:
                if json.load(response).get("ok") is True:
                    return True
        except (OSError, ValueError):
            pass
        time.sleep(0.2)
    return False


@contextmanager
def config_lock():
    if not CONFIG_DIR.is_dir():
        raise ValueError("找不到本机 DevSpace 配置。")
    # Serialize configuration and service updates across workbench windows.
    lock_path = CONFIG_DIR / ".edgedeck-roots.lock"
    with os.fdopen(os.open(lock_path, os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o600), "r+") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError as error:
            raise ValueError("DevSpace 正在更新，请稍后重试。") from error
        yield


def add_roots():
    params = json.loads(os.environ.get("EDGEDECK_EXT_PARAMS_JSON", "{}"))
    text = params.get("text") if isinstance(params, dict) else None
    if not isinstance(text, str) or not text.strip():
        raise ValueError("请粘贴目录路径。")
    lines = [line.strip() for line in text.splitlines() if line.strip()]
    folders = []
    for line in lines:
        try:
            folders.append(validate_folder(line))
        except (OSError, ValueError, RuntimeError) as error:
            reason = "目录不存在或无法访问。" if isinstance(error, OSError) else str(error)
            raise ValueError(f"{line} · {reason}") from error

    with config_lock():
        config = devspace_config()
        roots = config["roots"]
        existing = [Path(root).expanduser().resolve() for root in roots]
        added = []
        for folder in folders:
            if not any(root == folder or root in folder.parents for root in existing):
                added.append(str(folder))
                existing.append(folder)
        if not added:
            return {"roots": roots, "message": "这些目录已可访问。"}
        config = devspace_config(roots + added)
        activated = reload_server(config["port"])
        return {
            "roots": config["roots"], "added": added, "activated": activated,
            "message": f"已添加 {len(added)} 个目录。DevSpace 已重载。" if activated else
            "目录已写入配置。DevSpace 重载失败，请重试。",
        }


def main():
    action = sys.argv[1] if len(sys.argv) > 1 else "status"
    if action == "status":
        result = {"roots": devspace_config()["roots"]}
    elif action == "add-roots":
        result = add_roots()
    elif action == "reload":
        with config_lock():
            config = devspace_config()
            activated = reload_server(config["port"])
        result = {
            "roots": config["roots"], "activated": activated,
            "message": "DevSpace 已重载。" if activated else "DevSpace 重载失败，请重试。",
        }
    else:
        raise ValueError("未知操作。")
    print(json.dumps(result, ensure_ascii=False))


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        print(str(error), file=sys.stderr)
        sys.exit(1)
