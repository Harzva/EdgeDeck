#!/usr/bin/env python3
"""EdgeDeck Official Zero-TCC GitHub Repo Radar (RepoAtlas v2.0, manifest v2).

Python 3.9+ stdlib only. Combines `gh` CLI remote repository discovery with safe,
non-TCC local Git checkout bridging, RepoAtlas drift signals, context-layer
tagging (Agents/Memory/Skills/MCP/Workflow/Rules/Hooks), and live Issues/PR/Release
inspection without ever storing credentials inside EdgeDeck.
"""

from __future__ import annotations

import argparse
import datetime as dt
import json
import math
import os
from pathlib import Path
import re
import shlex
import shutil
import stat
import subprocess
import sys
import tempfile
import time
from typing import Any
from urllib.parse import urlparse

DEFAULT_CONFIG: dict[str, Any] = {
    "ghAccounts": "",
    "scanDirectories": "",
    "ghPath": "",
    "maxDepth": 3,
    "maxRepos": 40,
}

MAX_CONFIG_BYTES = 65536
GIT_TIMEOUT_SECONDS = 2.0
GH_TIMEOUT_SECONDS = 7.0
LOCAL_SCAN_BUDGET_SECONDS = 3.5

TCC_GUARDED_HOME_SUBDIRS: frozenset[str] = frozenset({
    "desktop",
    "documents",
    "downloads",
    "movies",
    "music",
    "pictures",
})

AUTO_HOME_DEV_DIRS: tuple[str, ...] = (
    "Projects",
    "Developer",
    "Code",
    "Workspace",
    "WorkBuddy",
)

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

CONTEXT_TAGS_ORDER: tuple[str, ...] = (
    "Agents",
    "Memory",
    "Skills",
    "MCP",
    "Workflow",
    "Rules",
    "Hooks",
    "Other",
)

_SPLIT_RE = re.compile(r"[,，;\n\r]+")
_GH_SSH_RE = re.compile(r"^git@github\.com:([A-Za-z0-9._-]+)/([A-Za-z0-9._-]+?)(?:\.git)?/?$", re.IGNORECASE)
_GH_SSH_URL_RE = re.compile(
    r"^ssh://(?:[^@/\s]+@)?github\.com(?::\d+)?/([A-Za-z0-9._-]+)/([A-Za-z0-9._-]+?)(?:\.git)?/?$",
    re.IGNORECASE,
)
_GH_SLUG_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,99}$")
_GH_FULL_SLUG_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,99}/[A-Za-z0-9._-]{1,100}$")
_GH_AUTH_ACCOUNT_RE = re.compile(r"Logged in to github\.com account ([A-Za-z0-9][A-Za-z0-9-]{0,38})")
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


def _split_tokens(raw: str) -> list[str]:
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
    accounts = data.get("ghAccounts")
    dirs = data.get("scanDirectories")
    gh_path = data.get("ghPath")
    return {
        "ghAccounts": accounts.strip()[:256] if isinstance(accounts, str) else "",
        "scanDirectories": dirs.strip()[:512] if isinstance(dirs, str) else "",
        "ghPath": gh_path.strip()[:256] if isinstance(gh_path, str) else "",
        "maxDepth": _clamp_int(data.get("maxDepth"), DEFAULT_CONFIG["maxDepth"], 1, 5),
        "maxRepos": _clamp_int(data.get("maxRepos"), DEFAULT_CONFIG["maxRepos"], 10, 100),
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


def _run_cmd(
    args: list[str],
    *,
    timeout: float = GIT_TIMEOUT_SECONDS,
    env: dict[str, str] | None = None,
) -> subprocess.CompletedProcess[str]:
    merged_env = None
    if env is not None:
        merged_env = dict(os.environ)
        merged_env.update(env)
    return subprocess.run(
        args,
        capture_output=True,
        text=True,
        timeout=timeout,
        check=False,
        env=merged_env,
    )


def _is_valid_slug(segment: str) -> bool:
    if not segment or segment in (".", "..") or ".." in segment:
        return False
    return bool(_GH_SLUG_RE.match(segment))


def validate_repo_slug(raw_slug: Any) -> tuple[str | None, str | None]:
    if not isinstance(raw_slug, str):
        return None, "缺少仓库标识（owner/repo）"
    slug = raw_slug.strip()
    if not slug or ".." in slug or not _GH_FULL_SLUG_RE.match(slug):
        return None, "仓库标识格式非法"
    owner, repo = slug.split("/", 1)
    if not (_is_valid_slug(owner) and _is_valid_slug(repo)):
        return None, "仓库 owner/repo 名称非法"
    return f"{owner}/{repo}", None


def find_gh_binary(config: dict[str, Any] | None = None, home_dir: Path | None = None) -> str | None:
    """Locate `gh` CLI even when launched from GUI apps with minimal PATH."""
    cfg_path = str((config or {}).get("ghPath") or "").strip()
    if cfg_path:
        cand = Path(cfg_path).expanduser()
        if cand.is_file() and os.access(cand, os.X_OK):
            return str(cand)

    which_hit = shutil.which("gh")
    if which_hit and os.access(which_hit, os.X_OK):
        return which_hit

    home = (home_dir or Path.home()).expanduser()
    candidates = [
        home / ".local/bin/gh",
        Path("/opt/homebrew/bin/gh"),
        Path("/usr/local/bin/gh"),
        Path("/usr/bin/gh"),
    ]
    user_name = os.environ.get("USER", "").strip()
    if user_name and _is_valid_slug(user_name):
        candidates.append(Path("/Users") / user_name / ".local/bin/gh")
    for cand in candidates:
        if cand.is_file() and os.access(cand, os.X_OK):
            return str(cand)
    return None


def parse_gh_auth_status_output(text: str) -> tuple[bool, list[str]]:
    accounts: list[str] = []
    seen: set[str] = set()
    for match in _GH_AUTH_ACCOUNT_RE.finditer(text or ""):
        acct = match.group(1)
        if acct.lower() not in seen:
            seen.add(acct.lower())
            accounts.append(acct)
    return len(accounts) > 0, accounts


def check_gh_auth(gh_bin: str | None) -> dict[str, Any]:
    if not gh_bin:
        return {
            "installed": False,
            "ghPath": "",
            "authenticated": False,
            "accounts": [],
            "error": "未在本机找到 GitHub CLI（gh），可运行 brew install gh 后再登录",
        }
    try:
        res = _run_cmd([gh_bin, "auth", "status"], timeout=4.0)
    except (OSError, subprocess.TimeoutExpired) as exc:
        return {
            "installed": True,
            "ghPath": gh_bin,
            "authenticated": False,
            "accounts": [],
            "error": f"检测 gh 登录状态超时或失败：{exc}",
        }
    combined = f"{res.stdout or ''}\n{res.stderr or ''}".strip()
    authenticated, accounts = parse_gh_auth_status_output(combined)
    if res.returncode == 0 and not authenticated:
        authenticated = True
    err_msg = ""
    if not authenticated:
        err_msg = "gh CLI 尚未登录 GitHub 账号"
    return {
        "installed": True,
        "ghPath": gh_bin,
        "authenticated": authenticated,
        "accounts": accounts,
        "error": err_msg,
    }


def _parse_iso_epoch(raw_iso: str | None) -> int:
    text = (raw_iso or "").strip()
    if not text:
        return 0
    if text.endswith("Z"):
        text = text[:-1] + "+00:00"
    try:
        parsed = dt.datetime.fromisoformat(text)
        return int(parsed.timestamp())
    except ValueError:
        return 0


def format_relative_time(epoch: int | None, now_epoch: int | None = None) -> str:
    if not epoch or epoch <= 0:
        return "暂无记录"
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


def fetch_remote_repos(
    gh_bin: str | None,
    accounts: list[str],
    max_repos: int,
    *,
    now_epoch: int | None = None,
) -> tuple[list[dict[str, Any]], str]:
    if not gh_bin:
        return [], "未找到 gh CLI"

    fields = "name,nameWithOwner,description,url,isPrivate,primaryLanguage,stargazerCount,updatedAt,defaultBranchRef,isArchived,isFork,repositoryTopics"
    targets: list[str | None] = [a for a in accounts if _is_valid_slug(a)] if accounts else [None]
    per_limit = max(10, min(100, max_repos))

    repos: list[dict[str, Any]] = []
    seen_slugs: set[str] = set()
    first_err = ""

    for acct in targets:
        cmd = [gh_bin, "repo", "list"]
        if acct:
            cmd.append(acct)
        cmd.extend(["--limit", str(per_limit), "--json", fields])
        try:
            res = _run_cmd(cmd, timeout=GH_TIMEOUT_SECONDS)
        except (OSError, subprocess.TimeoutExpired) as exc:
            if not first_err:
                first_err = f"调用 gh 失败：{exc}"
            continue
        if res.returncode != 0:
            if not first_err:
                msg = (res.stderr or res.stdout or "").strip()
                first_err = msg.splitlines()[0] if msg else "gh repo list 返回非零"
            continue
        try:
            raw_list = json.loads(res.stdout or "[]")
        except json.JSONDecodeError:
            if not first_err:
                first_err = "gh repo list JSON 解析失败"
            continue
        if not isinstance(raw_list, list):
            continue

        for entry in raw_list:
            if not isinstance(entry, dict):
                continue
            full_slug = str(entry.get("nameWithOwner") or "").strip()
            name = str(entry.get("name") or "").strip()
            if not full_slug or not name:
                continue
            key = full_slug.lower()
            if key in seen_slugs:
                continue
            seen_slugs.add(key)

            lang_obj = entry.get("primaryLanguage")
            language = str(lang_obj.get("name") or "").strip() if isinstance(lang_obj, dict) else ""
            branch_obj = entry.get("defaultBranchRef")
            default_branch = str(branch_obj.get("name") or "").strip() if isinstance(branch_obj, dict) else "main"
            topics_raw = entry.get("repositoryTopics") or []
            topics: list[str] = []
            if isinstance(topics_raw, list):
                for topic in topics_raw:
                    if isinstance(topic, dict):
                        t_name = str(topic.get("name") or "").strip()
                        if t_name:
                            topics.append(t_name)
                    elif isinstance(topic, str) and topic.strip():
                        topics.append(topic.strip())

            updated_at = str(entry.get("updatedAt") or "").strip()
            updated_epoch = _parse_iso_epoch(updated_at)
            url, _err = validate_github_url(entry.get("url") or f"https://github.com/{full_slug}")

            repos.append({
                "name": name,
                "nameWithOwner": full_slug,
                "owner": full_slug.split("/", 1)[0],
                "description": str(entry.get("description") or "").strip()[:220],
                "githubUrl": url or f"https://github.com/{full_slug}",
                "isPrivate": bool(entry.get("isPrivate")),
                "language": language,
                "stars": int(entry.get("stargazerCount") or 0),
                "updatedAt": updated_at,
                "updatedEpoch": updated_epoch,
                "updatedRelative": format_relative_time(updated_epoch, now_epoch=now_epoch),
                "defaultBranch": default_branch or "main",
                "isArchived": bool(entry.get("isArchived")),
                "isFork": bool(entry.get("isFork")),
                "topics": topics[:8],
            })

    return repos, ("" if repos else first_err)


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


def shorten_display_path(path_str: str) -> str:
    home = str(Path.home())
    if path_str == home:
        return "~"
    if path_str.startswith(home + os.sep):
        return "~" + path_str[len(home):]
    return path_str


def detect_local_context_markers(repo_path: Path) -> set[str]:
    """Detect RepoAtlas-style context markers inside a local checkout without deep walks."""
    hits: set[str] = set()
    try:
        top_names = {entry.name.lower() for entry in os.scandir(repo_path)}
    except OSError:
        return hits

    if "agents.md" in top_names or "claude.md" in top_names or ".agents" in top_names:
        hits.add("Agents")
    if "memory" in top_names or ".memory" in top_names or "memory.md" in top_names:
        hits.add("Memory")
    if "skills" in top_names or "skill.md" in top_names:
        hits.add("Skills")
    if ".mcp.json" in top_names or "mcp" in top_names or "mcp.json" in top_names:
        hits.add("MCP")
    if "hooks" in top_names or ".husky" in top_names:
        hits.add("Hooks")
    if ".cursorrules" in top_names or ".cursor" in top_names or "rules" in top_names:
        hits.add("Rules")
    workflows_dir = repo_path / ".github" / "workflows"
    if workflows_dir.is_dir():
        hits.add("Workflow")
    agents_skills_dir = repo_path / ".agents" / "skills"
    if agents_skills_dir.is_dir():
        hits.add("Skills")
    return hits


def classify_context_tags(
    name: str,
    description: str = "",
    topics: list[str] | None = None,
    local_markers: set[str] | None = None,
) -> list[str]:
    tags: set[str] = set(local_markers or set())
    blob = " ".join([name or "", description or "", " ".join(topics or [])]).lower()

    if any(k in blob for k in ("agent", "copilot", "assistant", "bot", "codex", "claude", "swarm")):
        tags.add("Agents")
    if any(k in blob for k in ("memory", "recall", "rag", "context", "atlas", "knowledge")):
        tags.add("Memory")
    if any(k in blob for k in ("skill", "prompt", "playbook")):
        tags.add("Skills")
    if "mcp" in blob or "model context protocol" in blob:
        tags.add("MCP")
    if any(k in blob for k in ("workflow", "action", "pipeline", "automation", "ci")):
        tags.add("Workflow")
    if any(k in blob for k in ("rule", "policy", "lint", "guard", "spec")):
        tags.add("Rules")
    if "hook" in blob:
        tags.add("Hooks")

    ordered = [tag for tag in CONTEXT_TAGS_ORDER if tag in tags]
    return ordered or ["Other"]


def compute_drift_status(local_info: dict[str, Any] | None, has_remote: bool) -> dict[str, Any]:
    if local_info is None:
        return {
            "status": "no-local-copy",
            "label": "仅云端",
            "tone": "neutral",
            "needsAttention": False,
        }
    ahead = int(local_info.get("ahead") or 0)
    behind = int(local_info.get("behind") or 0)
    dirty_count = int(local_info.get("dirtyCount") or 0)

    if dirty_count > 0:
        return {
            "status": "dirty",
            "label": f"{dirty_count} 未提交",
            "tone": "warn",
            "needsAttention": True,
        }
    if ahead > 0 and behind > 0:
        return {
            "status": "diverged",
            "label": f"分叉 ↑{ahead}/↓{behind}",
            "tone": "warn",
            "needsAttention": True,
        }
    if ahead > 0:
        return {
            "status": "ahead",
            "label": f"领先 ↑{ahead}",
            "tone": "info",
            "needsAttention": True,
        }
    if behind > 0:
        return {
            "status": "behind",
            "label": f"落后 ↓{behind}",
            "tone": "info",
            "needsAttention": True,
        }
    if not local_info.get("githubUrl") and not has_remote:
        return {
            "status": "local-only",
            "label": "本地仓库",
            "tone": "neutral",
            "needsAttention": False,
        }
    return {
        "status": "synced",
        "label": "已同步",
        "tone": "ok",
        "needsAttention": False,
    }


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

    markers = detect_local_context_markers(repo_path)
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
        "localMarkers": sorted(markers),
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


def resolve_local_scan_roots(
    config: dict[str, Any],
    home_dir: Path | None = None,
    volumes_dir: Path | None = Path("/Volumes"),
) -> list[tuple[Path, bool]]:
    home = (home_dir or Path.home()).resolve()
    raw_tokens = _split_tokens(str(config.get("scanDirectories") or ""))
    roots: list[tuple[Path, bool]] = []
    seen: set[str] = set()

    def add_root(candidate: Path, explicit_tcc: bool) -> None:
        try:
            if not candidate.exists() or not candidate.is_dir() or candidate.is_symlink():
                return
            resolved = candidate.resolve()
        except OSError:
            return
        key = str(resolved)
        if key in seen:
            return
        if not explicit_tcc and _is_guarded_tcc_dir(resolved, home):
            return
        seen.add(key)
        roots.append((resolved, explicit_tcc))

    if raw_tokens:
        for token in raw_tokens:
            expanded = Path(token).expanduser()
            explicit = _is_guarded_tcc_dir(expanded.resolve(), home) if expanded.exists() else False
            add_root(expanded, explicit_tcc=explicit)
    else:
        for name in AUTO_HOME_DEV_DIRS:
            add_root(home / name, explicit_tcc=False)
        if volumes_dir and volumes_dir.is_dir():
            try:
                for vol in sorted(os.scandir(volumes_dir), key=lambda e: e.name.lower()):
                    if vol.name.startswith(".") or not vol.is_dir(follow_symlinks=False):
                        continue
                    vpath = Path(vol.path)
                    for sub in ("Builds", "Projects", "Developer", "Code"):
                        add_root(vpath / sub, explicit_tcc=False)
            except OSError:
                pass
    return roots


def scan_local_repositories(
    config: dict[str, Any],
    home_dir: Path | None = None,
    volumes_dir: Path | None = Path("/Volumes"),
) -> dict[str, Any]:
    started = time.monotonic()
    home = (home_dir or Path.home()).resolve()
    max_depth = int(config["maxDepth"])
    max_repos = int(config["maxRepos"])
    roots = resolve_local_scan_roots(config, home_dir=home, volumes_dir=volumes_dir)

    active_dirs: list[str] = []
    discovered_paths: list[Path] = []
    seen_real_repos: set[str] = set()
    budget_hit = False
    inspect_cap = max(max_repos * 2, 90)

    for root, explicit_tcc in roots:
        active_dirs.append(shorten_display_path(str(root)))
        queue: list[tuple[Path, int]] = [(root, 0)]
        while queue:
            if (time.monotonic() - started) > LOCAL_SCAN_BUDGET_SECONDS or len(discovered_paths) >= inspect_cap:
                budget_hit = True
                break
            current, depth = queue.pop(0)
            if current.is_symlink():
                continue

            if (current / ".git").exists():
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
                if not explicit_tcc and _is_guarded_tcc_dir(child, home):
                    continue
                queue.append((child, depth + 1))

    now_epoch = int(time.time())
    repos: list[dict[str, Any]] = []
    for repo_path in discovered_paths:
        if (time.monotonic() - started) > (LOCAL_SCAN_BUDGET_SECONDS + 1.5):
            budget_hit = True
            break
        repos.append(inspect_git_repo(repo_path, now_epoch=now_epoch))

    return {
        "localRepos": repos,
        "activeDirs": active_dirs,
        "budgetHit": budget_hit,
    }


def merge_repo_atlas(
    remote_repos: list[dict[str, Any]],
    local_repos: list[dict[str, Any]],
    *,
    max_repos: int,
) -> list[dict[str, Any]]:
    """Merge GitHub remote inventory with local Git checkouts via githubSlug."""
    local_by_slug: dict[str, list[dict[str, Any]]] = {}
    unmatched_local: list[dict[str, Any]] = []

    for loc in local_repos:
        slug = str(loc.get("githubSlug") or "").strip().lower()
        if slug:
            local_by_slug.setdefault(slug, []).append(loc)
        else:
            unmatched_local.append(loc)

    merged: list[dict[str, Any]] = []
    matched_slugs: set[str] = set()

    for rem in remote_repos:
        slug_key = str(rem.get("nameWithOwner") or "").lower()
        locals_for_slug = local_by_slug.get(slug_key, [])
        if locals_for_slug:
            matched_slugs.add(slug_key)
        loc = sorted(
            locals_for_slug,
            key=lambda item: (not item.get("isDirty"), -(item.get("lastCommitEpoch") or 0)),
        )[0] if locals_for_slug else None

        drift = compute_drift_status(loc, has_remote=True)
        markers = set(loc.get("localMarkers") or []) if loc else set()
        context_tags = classify_context_tags(
            rem["name"],
            rem.get("description") or "",
            rem.get("topics") or [],
            local_markers=markers,
        )
        sort_ts = max(int(rem.get("updatedEpoch") or 0), int(loc.get("lastCommitEpoch") or 0) if loc else 0)
        merged.append({
            "id": rem["nameWithOwner"],
            "name": rem["name"],
            "nameWithOwner": rem["nameWithOwner"],
            "owner": rem.get("owner") or "",
            "description": rem.get("description") or "",
            "githubUrl": rem["githubUrl"],
            "isPrivate": bool(rem.get("isPrivate")),
            "isArchived": bool(rem.get("isArchived")),
            "isFork": bool(rem.get("isFork")),
            "language": rem.get("language") or "",
            "stars": int(rem.get("stars") or 0),
            "topics": rem.get("topics") or [],
            "contextTags": context_tags,
            "hasRemote": True,
            "hasLocalCopy": loc is not None,
            "localPath": loc["path"] if loc else None,
            "displayPath": loc["displayPath"] if loc else None,
            "branch": (loc["branch"] if loc else rem.get("defaultBranch") or "main"),
            "ahead": int(loc.get("ahead") or 0) if loc else 0,
            "behind": int(loc.get("behind") or 0) if loc else 0,
            "dirtyCount": int(loc.get("dirtyCount") or 0) if loc else 0,
            "isDirty": bool(loc.get("isDirty")) if loc else False,
            "driftStatus": drift["status"],
            "driftLabel": drift["label"],
            "driftTone": drift["tone"],
            "needsAttention": drift["needsAttention"],
            "lastCommitSubject": loc.get("lastCommitSubject") if loc else "",
            "updatedRelative": (loc.get("lastCommitRelative") if loc and loc.get("lastCommitEpoch") else rem.get("updatedRelative")) or "最近更新",
            "sortEpoch": sort_ts,
        })

    # Remaining local checkouts that have a GitHub remote not returned in remote_repos + pure local repos
    for slug_key, locs in local_by_slug.items():
        if slug_key in matched_slugs:
            continue
        for loc in locs:
            unmatched_local.append(loc)

    for loc in unmatched_local:
        drift = compute_drift_status(loc, has_remote=bool(loc.get("githubUrl")))
        context_tags = classify_context_tags(
            loc["name"],
            loc.get("lastCommitSubject") or "",
            local_markers=set(loc.get("localMarkers") or []),
        )
        slug = loc.get("githubSlug") or loc["name"]
        merged.append({
            "id": loc["path"],
            "name": loc["name"],
            "nameWithOwner": slug,
            "owner": slug.split("/", 1)[0] if "/" in slug else "local",
            "description": loc.get("lastCommitSubject") or "本地 Git 仓库",
            "githubUrl": loc.get("githubUrl"),
            "isPrivate": False,
            "isArchived": False,
            "isFork": False,
            "language": "",
            "stars": 0,
            "topics": [],
            "contextTags": context_tags,
            "hasRemote": bool(loc.get("githubUrl")),
            "hasLocalCopy": True,
            "localPath": loc["path"],
            "displayPath": loc["displayPath"],
            "branch": loc.get("branch") or "HEAD",
            "ahead": int(loc.get("ahead") or 0),
            "behind": int(loc.get("behind") or 0),
            "dirtyCount": int(loc.get("dirtyCount") or 0),
            "isDirty": bool(loc.get("isDirty")),
            "driftStatus": drift["status"],
            "driftLabel": drift["label"],
            "driftTone": drift["tone"],
            "needsAttention": drift["needsAttention"],
            "lastCommitSubject": loc.get("lastCommitSubject") or "",
            "updatedRelative": loc.get("lastCommitRelative") or "本地",
            "sortEpoch": int(loc.get("lastCommitEpoch") or 0),
        })

    merged.sort(
        key=lambda r: (
            not r["needsAttention"],
            not r["hasLocalCopy"],
            -(int(r["sortEpoch"]) or 0),
            r["name"].lower(),
        )
    )
    return merged[:max_repos]


def build_snapshot(
    config: dict[str, Any],
    mode: str = "card",
    home_dir: Path | None = None,
    volumes_dir: Path | None = Path("/Volumes"),
) -> dict[str, Any]:
    started = time.monotonic()
    gh_bin = find_gh_binary(config, home_dir=home_dir)
    auth = check_gh_auth(gh_bin)

    configured_accounts = _split_tokens(str(config.get("ghAccounts") or ""))
    remote_repos: list[dict[str, Any]] = []
    gh_error = auth.get("error") or ""

    if auth.get("authenticated"):
        remote_repos, fetch_err = fetch_remote_repos(
            gh_bin,
            configured_accounts,
            max_repos=int(config["maxRepos"]),
        )
        if fetch_err and not gh_error:
            gh_error = fetch_err

    local_scan = scan_local_repositories(config, home_dir=home_dir, volumes_dir=volumes_dir)
    repos = merge_repo_atlas(
        remote_repos,
        local_scan["localRepos"],
        max_repos=int(config["maxRepos"]),
    )

    total = len(repos)
    remote_count = sum(1 for r in repos if r["hasRemote"])
    bridged_count = sum(1 for r in repos if r["hasRemote"] and r["hasLocalCopy"])
    drifted_count = sum(1 for r in repos if r["needsAttention"])
    context_hits = sum(1 for r in repos if any(t != "Other" for t in r.get("contextTags") or []))
    elapsed_ms = int(round((time.monotonic() - started) * 1000))

    accounts_display = ", ".join(f"@{a}" for a in (auth.get("accounts") or []))
    if total == 0 and not auth.get("authenticated"):
        badge, tone = "未登录 gh", "warn"
        summary = "尚未登录 GitHub CLI，点击下方检查/登录 gh 或在配置中添加扫描目录"
    elif drifted_count > 0:
        prefix = f"@{auth['accounts'][0]} · " if auth.get("accounts") else ""
        badge, tone = f"{prefix}{total} 仓", "warn"
        summary = f"云端 {remote_count} · 本地桥接 {bridged_count} · {drifted_count} 个待提交/同步（RepoAtlas 图谱）"
    elif total > 0:
        prefix = f"@{auth['accounts'][0]} · " if auth.get("accounts") else ""
        badge, tone = f"{prefix}{total} 仓", "ok"
        summary = f"云端 {remote_count} · 本地桥接 {bridged_count} · 全部已同步 · 命中 {context_hits} 个上下文仓库"
    else:
        badge, tone = "暂无仓库", "neutral"
        summary = f"当前账号（{accounts_display or '已登录'}）与 {len(local_scan['activeDirs'])} 个本地目录暂未发现仓库"

    metrics = [
        {"label": "总仓库", "value": f"{total} 个", "tone": "ok" if total else "neutral"},
        {"label": "本地桥接", "value": f"{bridged_count} 个", "tone": "accent" if bridged_count else "neutral"},
        {"label": "待同步/变更", "value": f"{drifted_count} 个", "tone": "warn" if drifted_count else "ok"},
    ]

    items: list[dict[str, Any]] = []
    if not auth.get("authenticated"):
        items.append({
            "id": "gh-login-prompt",
            "label": "一键终端登录 GitHub CLI (gh)",
            "detail": "打开终端执行 gh auth login --web" if gh_bin else "未检测到 gh，请先 brew install gh",
            "tone": "warn",
            "action": "gh_login" if gh_bin else "open_github",
            "params": {} if gh_bin else {"url": "https://github.com/cli/cli"},
            "buttons": [
                {
                    "label": "检查登录",
                    "kind": "cli",
                    "action": "auth_status",
                    "params": {},
                    "enabled": bool(gh_bin),
                },
                {
                    "label": "去登录",
                    "kind": "app",
                    "action": "gh_login",
                    "params": {},
                    "enabled": bool(gh_bin),
                },
            ],
        })

    for repo in repos[:6]:
        detail_parts: list[str] = []
        if repo["language"]:
            detail_parts.append(repo["language"])
        elif repo["branch"]:
            detail_parts.append(repo["branch"])
        detail_parts.append(repo["driftLabel"])
        if repo["contextTags"] and repo["contextTags"][0] != "Other":
            detail_parts.append(repo["contextTags"][0])

        buttons: list[dict[str, Any]] = []
        if repo.get("githubUrl"):
            buttons.append({
                "label": "GitHub",
                "kind": "app",
                "action": "open_github",
                "params": {"url": repo["githubUrl"]},
                "enabled": True,
            })
        if repo.get("localPath"):
            buttons.append({
                "label": "目录",
                "kind": "cli",
                "action": "open_finder",
                "params": {"path": repo["localPath"]},
                "enabled": True,
            })
            buttons.append({
                "label": "终端",
                "kind": "cli",
                "action": "open_terminal",
                "params": {"path": repo["localPath"]},
                "enabled": True,
            })

        item: dict[str, Any] = {
            "id": str(repo["id"]),
            "label": repo["name"],
            "detail": " · ".join(detail_parts),
            "tone": repo["driftTone"],
            "buttons": buttons,
        }
        if repo.get("githubUrl"):
            item["action"] = "open_github"
            item["params"] = {"url": repo["githubUrl"]}
        elif repo.get("localPath"):
            item["action"] = "open_finder"
            item["params"] = {"path": repo["localPath"]}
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
        payload["state"] = {
            "repos": repos,
            "totalFound": total,
            "remoteCount": remote_count,
            "bridgedCount": bridged_count,
            "driftedCount": drifted_count,
            "contextHits": context_hits,
            "contextCounts": {
                tag: sum(1 for r in repos if tag in (r.get("contextTags") or []))
                for tag in CONTEXT_TAGS_ORDER
            },
            "auth": auth,
            "ghError": gh_error,
            "activeDirs": local_scan["activeDirs"],
            "elapsedMs": elapsed_ms,
        }
    return payload


def action_auth_status(config: dict[str, Any]) -> tuple[int, dict[str, Any]]:
    gh_bin = find_gh_binary(config)
    auth = check_gh_auth(gh_bin)
    if auth["authenticated"]:
        acct_str = ", ".join(f"@{a}" for a in auth["accounts"]) or "当前账号"
        return 0, {"ok": True, "auth": auth, "message": f"gh CLI 已登录：{acct_str}"}
    return 0, {"ok": False, "auth": auth, "message": auth.get("error") or "gh CLI 尚未登录"}


def action_gh_login(
    config: dict[str, Any],
    params: dict[str, Any],
    env: dict[str, str] | None = None,
) -> tuple[int, dict[str, Any]]:
    gh_bin = find_gh_binary(config)
    if not gh_bin:
        return 2, {"ok": False, "error": "未找到 gh CLI，请先安装 GitHub CLI (brew install gh)"}

    source = os.environ if env is None else env
    cache_raw = (source.get("EDGEDECK_WIDGET_CACHE_DIR") or "").strip()
    cache_dir = Path(cache_raw).expanduser() if cache_raw else Path(tempfile.gettempdir()) / "edgedeck-repoatlas"
    cache_dir.mkdir(parents=True, exist_ok=True)
    script_path = cache_dir / "repoatlas-gh-login.command"
    script_body = f"#!/bin/bash\n{shlex.quote(gh_bin)} auth login --web\n"

    if is_dry_run(params, env):
        return 0, {
            "ok": True,
            "dryRun": True,
            "command": ["/usr/bin/open", str(script_path)],
            "message": f"试运行：将打开终端执行 {Path(gh_bin).name} auth login --web",
        }

    script_path.write_text(script_body, encoding="utf-8")
    script_path.chmod(stat.S_IRWXU)
    res = _run_cmd(["/usr/bin/open", str(script_path)], timeout=5.0)
    if res.returncode != 0:
        return 1, {"ok": False, "error": (res.stderr or "").strip() or "打开终端失败"}
    return 0, {"ok": True, "message": "已在终端启动 gh auth login --web，完成授权后点击刷新即可"}


def action_repo_details(
    config: dict[str, Any],
    params: dict[str, Any],
) -> tuple[int, dict[str, Any]]:
    slug, err = validate_repo_slug(params.get("slug"))
    if err or slug is None:
        return 2, {"ok": False, "error": err or "仓库标识无效"}

    gh_bin = find_gh_binary(config)
    if not gh_bin:
        return 2, {"ok": False, "error": "未找到 gh CLI，无法拉取实时 Issues/PR"}

    def run_json_query(args: list[str]) -> list[dict[str, Any]]:
        try:
            res = _run_cmd(args, timeout=6.0)
            if res.returncode != 0:
                return []
            data = json.loads(res.stdout or "[]")
            return data if isinstance(data, list) else []
        except (OSError, subprocess.TimeoutExpired, json.JSONDecodeError):
            return []

    issues = run_json_query([gh_bin, "issue", "list", "--repo", slug, "--limit", "6", "--json", "number,title,url,state,updatedAt"])
    prs = run_json_query([gh_bin, "pr", "list", "--repo", slug, "--limit", "6", "--json", "number,title,url,state,updatedAt"])
    releases = run_json_query([gh_bin, "release", "list", "--repo", slug, "--limit", "5", "--json", "tagName,name,publishedAt"])

    return 0, {
        "ok": True,
        "slug": slug,
        "issues": issues,
        "pullRequests": prs,
        "releases": releases,
    }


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
    parser = argparse.ArgumentParser(description="EdgeDeck GitHub Repo Radar (RepoAtlas v2)")
    parser.add_argument(
        "command",
        nargs="?",
        default="status",
        choices=[
            "status",
            "refresh",
            "auth_status",
            "gh_login",
            "repo_details",
            "open_github",
            "open_finder",
            "open_terminal",
        ],
    )
    parser.add_argument("--mode", default="card", choices=["card", "workbench"])
    args = parser.parse_args(argv[1:])

    config = load_config(env)
    params = load_params(env)

    if args.command in ("status", "refresh"):
        return 0, build_snapshot(config, mode=args.mode)
    if args.command == "auth_status":
        return action_auth_status(config)
    if args.command == "gh_login":
        return action_gh_login(config, params, env=env)
    if args.command == "repo_details":
        return action_repo_details(config, params)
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
