#!/usr/bin/env python3
"""EdgeDeck Official Zero-TCC GitHub Repo Radar Extension (manifest v2).

Python 3.9+ stdlib only. Scans configured non-TCC directories for Git repos,
collects branch/ahead-behind/dirty status, latest commit, and GitHub HTTPS URLs,
with strictly validated open_github / open_finder / open_terminal actions.
"""

from __future__ import annotations

import argparse
import datetime as dt
import json
import math
import os
from pathlib import Path
import re
import subprocess
import sys
import time
from typing import Any
from urllib.parse import urlparse

DEFAULT_CONFIG: dict[str, Any] = {
    "scanDirectories": "~/Projects,~/Developer",
    "maxDepth": 3,
    "maxRepos": 30,
}

MAX_CONFIG_BYTES = 65536
GIT_TIMEOUT_SECONDS = 2.0
SCAN_BUDGET_SECONDS = 5.0

TCC_GUARDED_HOME_SUBDIRS: frozenset[str] = frozenset({
    "desktop",
    "documents",
    "downloads",
})

SKIP_DIR_NAMES: frozenset[str] = frozenset({
    "node_modules",
    ".build",
    "deriveddata",
    ".venv",
    "venv",
    "__pycache__",
    "dist",
    "target",
    ".next",
    ".nuxt",
    "pods",
    "carthage",
    ".cache",
    ".turbo",
    ".gradle",
    "vendor",
    "site-packages",
    ".trash",
    "library",
})

SKIP_DIR_SUFFIXES: tuple[str, ...] = (
    ".app",
    ".framework",
    ".xcarchive",
    ".xcodeproj",
    ".xcworkspace",
    ".bundle",
    ".kext",
    ".dsym",
)

_SPLIT_RE = re.compile(r"[,，;\n\r]+")
_GH_SSH_RE = re.compile(r"^git@github\.com:([A-Za-z0-9._-]+)/([A-Za-z0-9._-]+?)(?:\.git)?/?$", re.IGNORECASE)
_GH_SSH_URL_RE = re.compile(
    r"^ssh://(?:[^@/\s]+@)?github\.com(?::\d+)?/([A-Za-z0-9._-]+)/([A-Za-z0-9._-]+?)(?:\.git)?/?$",
    re.IGNORECASE,
)
_GH_SLUG_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,99}$")
_AHEAD_RE = re.compile(r"\bahead\s+(\d+)\b")
_BEHIND_RE = re.compile(r"\bbehind\s+(\d+)\b")


def _now_iso() -> str:
    return dt.datetime.now().astimezone().isoformat(timespec="seconds")


def _clamp_int(value: Any, default: int, lo: int, hi: int) -> int:
    if isinstance(value, bool):
        return default
    if isinstance(value, (int, float)) and math.isfinite(value):
        return max(lo, min(hi, int(round(value))))
    return default


def _split_directories(raw: str) -> list[str]:
    seen: set[str] = set()
    result: list[str] = []
    for part in _SPLIT_RE.split(raw or ""):
        token = part.strip()
        if not token:
            continue
        key = token.lower()
        if key not in seen:
            seen.add(key)
            result.append(token)
    return result


def sanitize_config(raw: Any) -> dict[str, Any]:
    data = raw if isinstance(raw, dict) else {}
    raw_dirs = data.get("scanDirectories")
    if isinstance(raw_dirs, str):
        scan_dirs = raw_dirs.strip()[:512]
    else:
        scan_dirs = str(DEFAULT_CONFIG["scanDirectories"])

    return {
        "scanDirectories": scan_dirs,
        "maxDepth": _clamp_int(data.get("maxDepth"), DEFAULT_CONFIG["maxDepth"], 1, 5),
        "maxRepos": _clamp_int(data.get("maxRepos"), DEFAULT_CONFIG["maxRepos"], 5, 80),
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


def _run_cmd(args: list[str], *, timeout: float = GIT_TIMEOUT_SECONDS) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        args,
        capture_output=True,
        text=True,
        timeout=timeout,
        check=False,
    )


def _is_valid_slug(segment: str) -> bool:
    if not segment or segment in (".", "..") or ".." in segment:
        return False
    return bool(_GH_SLUG_RE.match(segment))


def convert_remote_to_github_url(remote_url: str | None) -> str | None:
    """Convert GitHub SSH or HTTPS remote URL to canonical https://github.com/owner/repo."""
    raw = (remote_url or "").strip()
    if not raw or any(ch in raw for ch in ("\n", "\r", "\x00", " ", "\t")):
        return None

    m = _GH_SSH_RE.match(raw) or _GH_SSH_URL_RE.match(raw)
    if m:
        owner, repo = m.group(1), m.group(2)
        if _is_valid_slug(owner) and _is_valid_slug(repo):
            return f"https://github.com/{owner}/{repo}"
        return None

    parsed = urlparse(raw)
    if parsed.scheme.lower() not in ("https", "http"):
        return None
    host = (parsed.hostname or "").lower()
    if host != "github.com":
        return None
    parts = [seg for seg in parsed.path.split("/") if seg]
    if len(parts) < 2:
        return None
    owner = parts[0]
    repo = parts[1][:-4] if parts[1].lower().endswith(".git") else parts[1]
    if not (_is_valid_slug(owner) and _is_valid_slug(repo)):
        return None
    return f"https://github.com/{owner}/{repo}"


def validate_github_url(raw_url: Any) -> tuple[str | None, str | None]:
    """Strictly allow only clean https://github.com/<owner>/<repo>[/...] URLs."""
    if not isinstance(raw_url, str):
        return None, "缺少有效的 GitHub URL"
    url = raw_url.strip()
    if not url or len(url) > 512:
        return None, "GitHub URL 为空或过长"
    if any(ord(ch) < 32 or ch in (" ", "\t", "\n", "\r") for ch in url):
        return None, "GitHub URL 包含非法空白或控制字符"

    parsed = urlparse(url)
    if parsed.scheme != "https":
        return None, "仅允许 https://github.com/ 链接"
    if parsed.netloc != "github.com" or parsed.username or parsed.password or parsed.port:
        return None, "仅允许标准 github.com 域名"
    if parsed.query or parsed.fragment:
        return None, "不允许附加未知查询参数或片段"

    parts = [seg for seg in parsed.path.split("/") if seg]
    if len(parts) < 2:
        return None, "GitHub URL 必须包含 owner/repo"
    owner, repo = parts[0], parts[1]
    if not (_is_valid_slug(owner) and _is_valid_slug(repo)):
        return None, "GitHub owner/repo 格式非法"
    for extra in parts[2:]:
        if extra in (".", "..") or not re.match(r"^[A-Za-z0-9._-]+$", extra):
            return None, "GitHub 路径段包含非法字符"

    canonical = "https://github.com/" + "/".join(parts)
    return canonical, None


def validate_existing_dir(raw_path: Any) -> tuple[str | None, str | None]:
    if not isinstance(raw_path, str):
        return None, "缺少目录路径"
    cleaned = raw_path.strip()
    if not cleaned or "\x00" in cleaned or len(cleaned) > 1024:
        return None, "目录路径格式非法"
    try:
        target = Path(cleaned).expanduser().resolve(strict=True)
    except (OSError, RuntimeError):
        return None, "目标目录不存在或无法访问"
    if not target.is_dir():
        return None, "目标路径不是目录"
    return str(target), None


def parse_git_status_porcelain(output: str) -> dict[str, Any]:
    """Parse `git status --porcelain=v1 -b` output into branch/ahead/behind/dirty counts."""
    branch = "HEAD"
    upstream = ""
    ahead = 0
    behind = 0
    staged = 0
    modified = 0
    untracked = 0

    for idx, line in enumerate((output or "").splitlines()):
        if idx == 0 and line.startswith("## "):
            header = line[3:].strip()
            if header.startswith("No commits yet on "):
                branch = header[len("No commits yet on "):].strip() or "HEAD"
            elif header.startswith("Initial commit on "):
                branch = header[len("Initial commit on "):].strip() or "HEAD"
            elif header.startswith("HEAD (no branch)"):
                branch = "HEAD (detached)"
            else:
                bracket_idx = header.find(" [")
                meta = ""
                core = header
                if bracket_idx != -1 and header.endswith("]"):
                    core = header[:bracket_idx]
                    meta = header[bracket_idx + 2 : -1]
                if "..." in core:
                    branch, upstream = core.split("...", 1)
                else:
                    branch = core
                branch = branch.strip() or "HEAD"
                upstream = upstream.strip()
                if meta:
                    m_ahead = _AHEAD_RE.search(meta)
                    m_behind = _BEHIND_RE.search(meta)
                    if m_ahead:
                        ahead = int(m_ahead.group(1))
                    if m_behind:
                        behind = int(m_behind.group(1))
            continue

        if len(line) < 2:
            continue
        x, y = line[0], line[1]
        if x == "?" and y == "?":
            untracked += 1
        else:
            if x not in (" ", "?"):
                staged += 1
            if y not in (" ", "?"):
                modified += 1

    dirty_count = staged + modified + untracked
    return {
        "branch": branch,
        "upstream": upstream,
        "ahead": ahead,
        "behind": behind,
        "staged": staged,
        "modified": modified,
        "untracked": untracked,
        "dirtyCount": dirty_count,
        "isDirty": dirty_count > 0,
    }


def format_relative_time(epoch: int | None, now_epoch: int | None = None) -> str:
    if not epoch or epoch <= 0:
        return "暂无提交"
    now = int(time.time()) if now_epoch is None else int(now_epoch)
    delta = max(0, now - int(epoch))
    if delta < 60:
        return "刚刚"
    if delta < 3600:
        return f"{delta // 60}m 前"
    if delta < 86400:
        return f"{delta // 3600}h 前"
    if delta < 86400 * 30:
        return f"{delta // 86400}d 前"
    if delta < 86400 * 365:
        return f"{delta // (86400 * 30)}mo 前"
    return f"{delta // (86400 * 365)}y 前"


def shorten_display_path(path_str: str) -> str:
    home = str(Path.home())
    if path_str == home:
        return "~"
    if path_str.startswith(home + os.sep):
        return "~" + path_str[len(home):]
    return path_str


def inspect_git_repo(repo_path: Path, now_epoch: int | None = None) -> dict[str, Any]:
    path_str = str(repo_path)
    status_info = parse_git_status_porcelain("")
    try:
        st_res = _run_cmd(["git", "-C", path_str, "status", "--porcelain=v1", "-b"])
        if st_res.returncode == 0:
            status_info = parse_git_status_porcelain(st_res.stdout)
    except (OSError, subprocess.TimeoutExpired):
        pass

    remote_raw = ""
    github_url = None
    try:
        rm_res = _run_cmd(["git", "-C", path_str, "remote", "get-url", "origin"])
        if rm_res.returncode == 0:
            remote_raw = rm_res.stdout.strip()
            github_url = convert_remote_to_github_url(remote_raw)
    except (OSError, subprocess.TimeoutExpired):
        pass

    commit_epoch = 0
    commit_subject = ""
    try:
        lg_res = _run_cmd(["git", "-C", path_str, "log", "-1", "--format=%ct|%s"])
        if lg_res.returncode == 0 and lg_res.stdout.strip():
            line = lg_res.stdout.strip().splitlines()[0]
            if "|" in line:
                ep_part, subj_part = line.split("|", 1)
                if ep_part.strip().isdigit():
                    commit_epoch = int(ep_part.strip())
                commit_subject = subj_part.strip()[:140]
    except (OSError, subprocess.TimeoutExpired):
        pass

    github_slug = ""
    if github_url:
        parts = [seg for seg in urlparse(github_url).path.split("/") if seg]
        if len(parts) >= 2:
            github_slug = f"{parts[0]}/{parts[1]}"

    return {
        "name": repo_path.name,
        "path": path_str,
        "displayPath": shorten_display_path(path_str),
        "branch": status_info["branch"],
        "upstream": status_info["upstream"],
        "ahead": status_info["ahead"],
        "behind": status_info["behind"],
        "staged": status_info["staged"],
        "modified": status_info["modified"],
        "untracked": status_info["untracked"],
        "dirtyCount": status_info["dirtyCount"],
        "isDirty": status_info["isDirty"],
        "remoteOrigin": remote_raw,
        "githubUrl": github_url,
        "githubSlug": github_slug,
        "lastCommitEpoch": commit_epoch,
        "lastCommitSubject": commit_subject,
        "lastCommitRelative": format_relative_time(commit_epoch, now_epoch=now_epoch),
    }


def _is_guarded_tcc_dir(candidate: Path, home_dir: Path) -> bool:
    try:
        rel = candidate.relative_to(home_dir)
    except ValueError:
        return False
    return len(rel.parts) >= 1 and rel.parts[0].lower() in TCC_GUARDED_HOME_SUBDIRS


def _should_skip_subdir(name: str) -> bool:
    low = name.lower()
    if low in SKIP_DIR_NAMES:
        return True
    if low.startswith(".") and low != ".git":
        return True
    return any(low.endswith(sfx) for sfx in SKIP_DIR_SUFFIXES)


def scan_repositories(config: dict[str, Any], home_dir: Path | None = None) -> dict[str, Any]:
    started = time.monotonic()
    home = (home_dir or Path.home()).resolve()
    max_depth = int(config["maxDepth"])
    max_repos = int(config["maxRepos"])
    raw_tokens = _split_directories(str(config.get("scanDirectories", "")))

    active_dirs: list[str] = []
    missing_dirs: list[str] = []
    skipped_tcc_dirs: list[str] = []
    discovered_paths: list[Path] = []
    seen_real_repos: set[str] = set()
    budget_hit = False
    inspect_cap = max(max_repos * 2, 100)

    for token in raw_tokens:
        expanded = Path(token).expanduser()
        if not expanded.exists() or not expanded.is_dir():
            missing_dirs.append(token)
            continue
        try:
            root = expanded.resolve()
        except OSError:
            missing_dirs.append(token)
            continue

        explicitly_tcc = _is_guarded_tcc_dir(root, home)
        active_dirs.append(shorten_display_path(str(root)))

        queue: list[tuple[Path, int]] = [(root, 0)]
        while queue:
            if (time.monotonic() - started) > SCAN_BUDGET_SECONDS or len(discovered_paths) >= inspect_cap:
                budget_hit = True
                break
            current, depth = queue.pop(0)
            if current.is_symlink():
                continue

            git_marker = current / ".git"
            if git_marker.exists():
                real_key = str(current)
                if real_key not in seen_real_repos:
                    seen_real_repos.add(real_key)
                    discovered_paths.append(current)
                continue

            if depth >= max_depth:
                continue

            try:
                entries = sorted(os.scandir(current), key=lambda e: e.name.lower())
            except OSError:
                continue

            for entry in entries:
                if entry.is_symlink():
                    continue
                try:
                    if not entry.is_dir(follow_symlinks=False):
                        continue
                except OSError:
                    continue
                if _should_skip_subdir(entry.name):
                    continue
                child = Path(entry.path)
                if not explicitly_tcc and _is_guarded_tcc_dir(child, home):
                    skipped_tcc_dirs.append(shorten_display_path(str(child)))
                    continue
                queue.append((child, depth + 1))

    now_epoch = int(time.time())
    repos: list[dict[str, Any]] = []
    for repo_path in discovered_paths:
        if (time.monotonic() - started) > (SCAN_BUDGET_SECONDS + 2.0):
            budget_hit = True
            break
        repos.append(inspect_git_repo(repo_path, now_epoch=now_epoch))

    repos.sort(key=lambda r: (not r["isDirty"], -(r["lastCommitEpoch"] or 0), r["name"].lower()))
    total_found = len(repos)
    repos = repos[:max_repos]

    dirty_total = sum(1 for r in repos if r["isDirty"])
    github_total = sum(1 for r in repos if r["githubUrl"])
    elapsed_ms = int(round((time.monotonic() - started) * 1000))

    return {
        "repos": repos,
        "totalFound": total_found,
        "dirtyCount": dirty_total,
        "githubCount": github_total,
        "activeDirs": active_dirs,
        "missingDirs": missing_dirs,
        "skippedTccDirs": skipped_tcc_dirs,
        "maxDepth": max_depth,
        "maxRepos": max_repos,
        "budgetHit": budget_hit,
        "elapsedMs": elapsed_ms,
    }


def build_snapshot(config: dict[str, Any], mode: str = "card", home_dir: Path | None = None) -> dict[str, Any]:
    scan = scan_repositories(config, home_dir=home_dir)
    repos = scan["repos"]
    count = len(repos)
    dirty = scan["dirtyCount"]
    gh_count = scan["githubCount"]
    active_dirs = scan["activeDirs"]

    if not active_dirs:
        badge, tone = "未配置目录", "warn"
        summary = "未检测到存在的扫描目录，请在配置中设置 scanDirectories（默认 ~/Projects,~/Developer）"
    elif dirty > 0:
        badge, tone = f"{dirty} 个有变更", "warn"
        summary = f"已扫描 {len(active_dirs)} 个目录 · 发现 {count} 个仓库（{dirty} 个未提交，{gh_count} 个关联 GitHub）"
    elif count > 0:
        badge, tone = f"{count} 个仓库", "ok"
        summary = f"已扫描 {len(active_dirs)} 个目录 · {count} 个仓库全部干净（{gh_count} 个关联 GitHub）"
    else:
        badge, tone = "暂无仓库", "neutral"
        summary = f"已扫描 {len(active_dirs)} 个目录（深度 L{scan['maxDepth']}），暂未发现 Git 仓库"

    metrics = [
        {"label": "已发现", "value": f"{count} 个", "tone": "ok" if count else "neutral"},
        {"label": "有变更", "value": f"{dirty} 个", "tone": "warn" if dirty else "ok"},
        {"label": "含 GitHub", "value": f"{gh_count} 个", "tone": "accent" if gh_count else "neutral"},
        {"label": "耗时", "value": f"{scan['elapsedMs']} ms", "tone": "neutral"},
    ]

    items: list[dict[str, Any]] = []
    for repo in repos[:6]:
        parts = [repo["branch"]]
        if repo["dirtyCount"] > 0:
            parts.append(f"{repo['dirtyCount']} 变更")
        if repo["ahead"] > 0:
            parts.append(f"↑{repo['ahead']}")
        if repo["behind"] > 0:
            parts.append(f"↓{repo['behind']}")
        if repo["lastCommitRelative"]:
            parts.append(repo["lastCommitRelative"])

        item: dict[str, Any] = {
            "id": repo["path"],
            "label": repo["name"],
            "detail": " · ".join(parts),
            "tone": "warn" if repo["isDirty"] else ("accent" if repo["githubUrl"] else "neutral"),
        }
        if repo["githubUrl"]:
            item["action"] = "open_github"
            item["params"] = {"url": repo["githubUrl"]}
        else:
            item["action"] = "open_finder"
            item["params"] = {"path": repo["path"]}
        items.append(item)

    payload: dict[str, Any] = {
        "badge": badge,
        "tone": tone,
        "summary": summary,
        "metrics": metrics,
        "items": items,
        "updatedAt": _now_iso(),
        "config": config,
    }
    if mode == "workbench":
        payload["state"] = scan
    return payload


def action_open_github(params: dict[str, Any], env: dict[str, str] | None = None) -> tuple[int, dict[str, Any]]:
    url, err = validate_github_url(params.get("url"))
    if err or url is None:
        return 2, {"ok": False, "error": err or "GitHub URL 校验失败"}

    cmd = ["/usr/bin/open", url]
    if is_dry_run(params, env):
        return 0, {"ok": True, "dryRun": True, "url": url, "command": cmd, "message": f"试运行：将打开 {url}"}

    try:
        res = _run_cmd(cmd, timeout=4.0)
    except (OSError, subprocess.TimeoutExpired) as exc:
        return 1, {"ok": False, "error": f"打开浏览器失败：{exc}"}
    if res.returncode != 0:
        return 1, {"ok": False, "error": (res.stderr or "").strip() or "open failed"}
    return 0, {"ok": True, "url": url, "message": f"已在浏览器打开 {url}"}


def action_open_finder(params: dict[str, Any], env: dict[str, str] | None = None) -> tuple[int, dict[str, Any]]:
    path_str, err = validate_existing_dir(params.get("path"))
    if err or path_str is None:
        return 2, {"ok": False, "error": err or "目录路径校验失败"}

    cmd = ["/usr/bin/open", path_str]
    if is_dry_run(params, env):
        return 0, {"ok": True, "dryRun": True, "path": path_str, "command": cmd, "message": f"试运行：在访达打开 {Path(path_str).name}"}

    try:
        res = _run_cmd(cmd, timeout=4.0)
    except (OSError, subprocess.TimeoutExpired) as exc:
        return 1, {"ok": False, "error": f"打开访达失败：{exc}"}
    if res.returncode != 0:
        return 1, {"ok": False, "error": (res.stderr or "").strip() or "open finder failed"}
    return 0, {"ok": True, "path": path_str, "message": f"已在访达打开 {Path(path_str).name}"}


def action_open_terminal(params: dict[str, Any], env: dict[str, str] | None = None) -> tuple[int, dict[str, Any]]:
    path_str, err = validate_existing_dir(params.get("path"))
    if err or path_str is None:
        return 2, {"ok": False, "error": err or "目录路径校验失败"}

    cmd = ["/usr/bin/open", "-a", "Terminal", path_str]
    if is_dry_run(params, env):
        return 0, {"ok": True, "dryRun": True, "path": path_str, "command": cmd, "message": f"试运行：在终端打开 {Path(path_str).name}"}

    try:
        res = _run_cmd(cmd, timeout=4.0)
    except (OSError, subprocess.TimeoutExpired) as exc:
        return 1, {"ok": False, "error": f"打开终端失败：{exc}"}
    if res.returncode != 0:
        return 1, {"ok": False, "error": (res.stderr or "").strip() or "open terminal failed"}
    return 0, {"ok": True, "path": path_str, "message": f"已在终端打开 {Path(path_str).name}"}


def dispatch(argv: list[str], env: dict[str, str] | None = None) -> tuple[int, dict[str, Any]]:
    parser = argparse.ArgumentParser(description="EdgeDeck GitHub Repo Radar extension")
    parser.add_argument(
        "command",
        nargs="?",
        default="status",
        choices=["status", "refresh", "open_github", "open_finder", "open_terminal"],
    )
    parser.add_argument("--mode", default="card", choices=["card", "workbench"])
    args = parser.parse_args(argv[1:])

    config = load_config(env)
    params = load_params(env)

    if args.command in ("status", "refresh"):
        return 0, build_snapshot(config, mode=args.mode)
    if args.command == "open_github":
        return action_open_github(params, env=env)
    if args.command == "open_finder":
        return action_open_finder(params, env=env)
    if args.command == "open_terminal":
        return action_open_terminal(params, env=env)
    return 2, {"ok": False, "error": f"Unknown command: {args.command}"}


def main(argv: list[str] | None = None) -> int:
    code, payload = dispatch(sys.argv if argv is None else argv)
    sys.stdout.write(json.dumps(payload, ensure_ascii=False))
    return code


if __name__ == "__main__":
    raise SystemExit(main())
