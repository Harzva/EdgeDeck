#!/usr/bin/env python3
"""EdgeDeck Official Zero-TCC Multi-Agent Project Discovery Extension (manifest v2).

Python 3.9+ stdlib only (`sqlite3`, `json`, `pathlib`). Read-only aggregation of
project directories touched across Codex, Claude Code, Antigravity, OpenCode,
and Kimi Code plus optional safe non-TCC Git directory discovery.
"""

from __future__ import annotations

import argparse
import datetime as dt
import json
import math
import os
from pathlib import Path
import re
import sqlite3
import subprocess
import sys
import time
from typing import Any
from urllib.parse import quote, unquote, urlparse

DEFAULT_CONFIG: dict[str, Any] = {
    "extraScanDirs": "",
    "maxProjects": 24,
    "includeGitFallback": True,
}

MAX_CONFIG_BYTES = 65536
COLLECTOR_BUDGET_SECONDS = 2.6

TCC_GUARDED_HOME_SUBDIRS: frozenset[str] = frozenset({
    "desktop",
    "documents",
    "downloads",
    "movies",
    "music",
    "pictures",
})

NOISE_HOME_DOT_DIRS: frozenset[str] = frozenset({
    ".codex",
    ".codex-managed-agent",
    ".claude",
    ".claude-accounts",
    ".gemini",
    ".gemini-accounts",
    ".agy",
    ".agy-accounts",
    ".antigravity",
    ".antigravity-accounts",
    ".kimi",
    ".kimi-code",
    ".opencode",
    ".zcode",
    ".cache",
    ".npm",
    ".yarn",
    ".pnpm-store",
    ".trash",
    "library",
})

AUTO_DEV_DIRS: tuple[str, ...] = (
    "Projects",
    "Developer",
    "Code",
    "Workspace",
    "WorkBuddy",
)

AGENTS_META: dict[str, dict[str, str]] = {
    "codex": {"name": "Codex", "tone": "ok"},
    "claude": {"name": "Claude", "tone": "warn"},
    "antigravity": {"name": "Antigravity", "tone": "accent"},
    "opencode": {"name": "OpenCode", "tone": "info"},
    "kimi": {"name": "Kimi", "tone": "violet"},
}
AGENT_ORDER: tuple[str, ...] = ("codex", "claude", "antigravity", "opencode", "kimi")

_SPLIT_RE = re.compile(r"[,，;\n\r]+")
_FILE_URI_RE = re.compile(r"file:///[^\s\"'<>\\\]]+")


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
    out: list[str] = []
    for part in _SPLIT_RE.split(raw or ""):
        token = part.strip()
        if not token:
            continue
        low = token.lower()
        if low not in seen:
            seen.add(low)
            out.append(token)
    return out


def sanitize_config(raw: Any) -> dict[str, Any]:
    data = raw if isinstance(raw, dict) else {}
    extra = data.get("extraScanDirs")
    include_git = data.get("includeGitFallback")
    return {
        "extraScanDirs": extra.strip()[:512] if isinstance(extra, str) else "",
        "maxProjects": _clamp_int(data.get("maxProjects"), DEFAULT_CONFIG["maxProjects"], 8, 60),
        "includeGitFallback": bool(include_git) if isinstance(include_git, bool) else True,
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


def _normalize_timestamp_sec(raw_ts: Any) -> int:
    if isinstance(raw_ts, bool) or raw_ts is None:
        return 0
    if isinstance(raw_ts, (int, float)) and math.isfinite(raw_ts):
        val = int(raw_ts)
        if val > 1_000_000_000_000:
            return val // 1000
        return max(0, val)
    if isinstance(raw_ts, str):
        text = raw_ts.strip()
        if text.isdigit():
            return _normalize_timestamp_sec(int(text))
        if text.endswith("Z"):
            text = text[:-1] + "+00:00"
        try:
            return int(dt.datetime.fromisoformat(text).timestamp())
        except ValueError:
            return 0
    return 0


def format_relative_time(epoch: int | None, now_epoch: int | None = None) -> str:
    if not epoch or epoch <= 0:
        return "最近"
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
    return f"{delta // (86400 * 30)}mo 前"


def shorten_display_path(path_str: str, home_dir: Path | None = None) -> str:
    home = str((home_dir or Path.home()).resolve())
    if path_str == home:
        return "~"
    if path_str.startswith(home + os.sep):
        return "~" + path_str[len(home):]
    return path_str


def is_useful_project_path(
    raw_path: str | Path,
    home_dir: Path,
    *,
    allowed_tcc_roots: set[Path] | None = None,
) -> Path | None:
    try:
        cand = Path(str(raw_path)).expanduser()
        if not cand.is_absolute():
            return None
        resolved = cand.resolve(strict=True)
    except (OSError, RuntimeError, ValueError):
        return None

    if not resolved.is_dir():
        return None

    resolved_str = str(resolved)
    home_resolved = home_dir.resolve()
    if resolved == Path("/") or resolved == home_resolved:
        return None
    if resolved_str in ("/tmp", "/private/tmp", "/var", "/private/var"):
        return None
    if "/.Trash" in resolved_str or "/node_modules" in resolved_str:
        return None

    try:
        rel = resolved.relative_to(home_resolved)
    except ValueError:
        rel = None

    if rel is not None and rel.parts:
        first_low = rel.parts[0].lower()
        if first_low in NOISE_HOME_DOT_DIRS:
            return None
        if first_low in TCC_GUARDED_HOME_SUBDIRS:
            allowed = allowed_tcc_roots or set()
            if not any(resolved == root or root in resolved.parents for root in allowed):
                return None

    return resolved


def _record_project(
    buckets: dict[str, dict[str, Any]],
    proj_path: Path,
    agent_id: str | None,
    *,
    sessions: int = 0,
    updated_epoch: int = 0,
    home_dir: Path,
) -> None:
    key = str(proj_path)
    entry = buckets.get(key)
    if entry is None:
        entry = {
            "path": key,
            "name": proj_path.name or key,
            "displayPath": shorten_display_path(key, home_dir=home_dir),
            "agents": {},
            "lastActiveEpoch": 0,
            "totalSessions": 0,
            "hasMarkers": False,
        }
        for marker in (".git", "AGENTS.md", "CLAUDE.md", "Package.swift", "package.json", "Cargo.toml", "pyproject.toml"):
            try:
                if (proj_path / marker).exists():
                    entry["hasMarkers"] = True
                    break
            except OSError:
                pass
        buckets[key] = entry

    if updated_epoch > entry["lastActiveEpoch"]:
        entry["lastActiveEpoch"] = updated_epoch

    if agent_id and agent_id in AGENTS_META:
        agent_rec = entry["agents"].setdefault(agent_id, {"sessions": 0, "lastActiveEpoch": 0})
        agent_rec["sessions"] += max(1, sessions)
        if updated_epoch > agent_rec["lastActiveEpoch"]:
            agent_rec["lastActiveEpoch"] = updated_epoch
        entry["totalSessions"] += max(1, sessions)


def _open_readonly_sqlite(db_path: Path) -> sqlite3.Connection | None:
    if not db_path.is_file():
        return None
    uri = f"file:{quote(str(db_path))}?mode=ro&immutable=1"
    try:
        return sqlite3.connect(uri, uri=True, timeout=0.8)
    except sqlite3.Error:
        return None


def _read_codex_sqlite(
    db_path: Path,
    buckets: dict[str, dict[str, Any]],
    home_dir: Path,
    allowed_tcc_roots: set[Path],
) -> bool:
    conn = _open_readonly_sqlite(db_path)
    if conn is None:
        return False
    try:
        cols = {row[1].lower() for row in conn.execute("PRAGMA table_info(threads)")}
        if "cwd" not in cols:
            return False
        ts_col = "updated_at" if "updated_at" in cols else ("created_at" if "created_at" in cols else "0")
        archived_filter = "COALESCE(archived, 0) = 0 AND " if "archived" in cols else ""
        sql = f"SELECT cwd, COUNT(*), MAX({ts_col}) FROM threads WHERE {archived_filter}cwd IS NOT NULL AND cwd != '' GROUP BY cwd"
        for cwd_raw, cnt, max_ts in conn.execute(sql):
            proj = is_useful_project_path(cwd_raw, home_dir, allowed_tcc_roots=allowed_tcc_roots)
            if proj:
                _record_project(
                    buckets,
                    proj,
                    "codex",
                    sessions=int(cnt or 1),
                    updated_epoch=_normalize_timestamp_sec(max_ts),
                    home_dir=home_dir,
                )
        return True
    except sqlite3.Error:
        return False
    finally:
        conn.close()


def collect_codex(
    home_dir: Path,
    buckets: dict[str, dict[str, Any]],
    allowed_tcc_roots: set[Path],
) -> list[str]:
    sources: list[str] = []
    candidate_dbs: list[Path] = [home_dir / ".codex" / "state_5.sqlite"]
    managed_root = home_dir / ".codex-managed-agent" / "accounts"
    if managed_root.is_dir():
        try:
            for child in sorted(os.scandir(managed_root), key=lambda e: e.name.lower())[:24]:
                if child.is_dir(follow_symlinks=False):
                    candidate_dbs.append(Path(child.path) / "state_5.sqlite")
        except OSError:
            pass

    for db in candidate_dbs:
        if _read_codex_sqlite(db, buckets, home_dir, allowed_tcc_roots):
            sources.append("codex-sqlite")

    sessions_dir = home_dir / ".codex" / "sessions"
    if sessions_dir.is_dir():
        jsonl_files: list[tuple[float, Path]] = []
        try:
            for root_p, _dirs, files in os.walk(sessions_dir):
                for fname in files:
                    if fname.endswith(".jsonl"):
                        fp = Path(root_p) / fname
                        try:
                            jsonl_files.append((fp.stat().st_mtime, fp))
                        except OSError:
                            pass
                if len(jsonl_files) >= 120:
                    break
        except OSError:
            pass

        jsonl_files.sort(key=lambda item: item[0], reverse=True)
        for mtime, fp in jsonl_files[:35]:
            try:
                with fp.open("r", encoding="utf-8", errors="ignore") as f:
                    for _ in range(8):
                        line = f.readline()
                        if not line:
                            break
                        if '"cwd"' not in line:
                            continue
                        try:
                            obj = json.loads(line)
                        except json.JSONDecodeError:
                            continue
                        cwd = obj.get("cwd") or (obj.get("payload") or {}).get("cwd") if isinstance(obj, dict) else None
                        if isinstance(cwd, str) and cwd.startswith("/"):
                            proj = is_useful_project_path(cwd, home_dir, allowed_tcc_roots=allowed_tcc_roots)
                            if proj:
                                _record_project(
                                    buckets,
                                    proj,
                                    "codex",
                                    sessions=1,
                                    updated_epoch=int(mtime),
                                    home_dir=home_dir,
                                )
                                break
            except OSError:
                continue
        if jsonl_files:
            sources.append("codex-sessions")
    return sorted(set(sources))


def collect_claude(
    home_dir: Path,
    buckets: dict[str, dict[str, Any]],
    allowed_tcc_roots: set[Path],
) -> list[str]:
    roots: list[Path] = [home_dir / ".claude" / "projects"]
    acct_root = home_dir / ".claude-accounts"
    if acct_root.is_dir():
        try:
            for child in sorted(os.scandir(acct_root), key=lambda e: e.name.lower())[:20]:
                if child.is_dir(follow_symlinks=False):
                    roots.append(Path(child.path) / ".claude" / "projects")
        except OSError:
            pass

    files_found: list[tuple[float, Path]] = []
    for pr in roots:
        if not pr.is_dir():
            continue
        try:
            for root_p, _dirs, files in os.walk(pr):
                for fname in files:
                    if fname.endswith(".jsonl"):
                        fp = Path(root_p) / fname
                        try:
                            files_found.append((fp.stat().st_mtime, fp))
                        except OSError:
                            pass
                if len(files_found) >= 160:
                    break
        except OSError:
            continue

    files_found.sort(key=lambda item: item[0], reverse=True)
    hit = False
    for mtime, fp in files_found[:60]:
        try:
            with fp.open("r", encoding="utf-8", errors="ignore") as f:
                for _ in range(12):
                    line = f.readline()
                    if not line:
                        break
                    if '"cwd"' not in line:
                        continue
                    try:
                        obj = json.loads(line)
                    except json.JSONDecodeError:
                        continue
                    cwd = obj.get("cwd") if isinstance(obj, dict) else None
                    if isinstance(cwd, str) and cwd.startswith("/"):
                        proj = is_useful_project_path(cwd, home_dir, allowed_tcc_roots=allowed_tcc_roots)
                        if proj:
                            _record_project(
                                buckets,
                                proj,
                                "claude",
                                sessions=1,
                                updated_epoch=int(mtime),
                                home_dir=home_dir,
                            )
                            hit = True
                            break
        except OSError:
            continue
    return ["claude-projects"] if hit else []


def collect_opencode(
    home_dir: Path,
    buckets: dict[str, dict[str, Any]],
    allowed_tcc_roots: set[Path],
) -> list[str]:
    db_path = home_dir / ".local" / "share" / "opencode" / "opencode.db"
    conn = _open_readonly_sqlite(db_path)
    if conn is None:
        return []
    try:
        cols = {row[1].lower() for row in conn.execute("PRAGMA table_info(session)")}
        if "directory" not in cols:
            return []
        ts_col = "time_updated" if "time_updated" in cols else ("time_created" if "time_created" in cols else "0")
        arch = "COALESCE(time_archived, 0) = 0 AND " if "time_archived" in cols else ""
        sql = f"SELECT directory, COUNT(*), MAX({ts_col}) FROM session WHERE {arch}directory IS NOT NULL AND directory != '' GROUP BY directory"
        hit = False
        for dir_raw, cnt, max_ts in conn.execute(sql):
            proj = is_useful_project_path(dir_raw, home_dir, allowed_tcc_roots=allowed_tcc_roots)
            if proj:
                _record_project(
                    buckets,
                    proj,
                    "opencode",
                    sessions=int(cnt or 1),
                    updated_epoch=_normalize_timestamp_sec(max_ts),
                    home_dir=home_dir,
                )
                hit = True
        return ["opencode-db"] if hit else []
    except sqlite3.Error:
        return []
    finally:
        conn.close()


def collect_antigravity(
    home_dir: Path,
    buckets: dict[str, dict[str, Any]],
    allowed_tcc_roots: set[Path],
) -> list[str]:
    brain_dirs: list[Path] = [home_dir / ".gemini" / "antigravity" / "brain"]
    for acct_root_name in (".gemini-accounts", ".agy-accounts", ".antigravity-accounts"):
        acct_root = home_dir / acct_root_name
        if acct_root.is_dir():
            try:
                for child in sorted(os.scandir(acct_root), key=lambda e: e.name.lower())[:16]:
                    if child.is_dir(follow_symlinks=False):
                        brain_dirs.append(Path(child.path) / ".gemini" / "antigravity" / "brain")
            except OSError:
                pass

    conv_dirs: list[tuple[float, Path]] = []
    for bdir in brain_dirs:
        if not bdir.is_dir():
            continue
        try:
            for child in os.scandir(bdir):
                if child.name.startswith(".") or not child.is_dir(follow_symlinks=False):
                    continue
                try:
                    conv_dirs.append((child.stat().st_mtime, Path(child.path)))
                except OSError:
                    pass
        except OSError:
            pass

    conv_dirs.sort(key=lambda item: item[0], reverse=True)
    hit = False
    for mtime, cdir in conv_dirs[:45]:
        transcript = cdir / ".system_generated" / "logs" / "transcript.jsonl"
        if not transcript.is_file():
            transcript = cdir / "transcript.jsonl"
        if not transcript.is_file():
            continue
        try:
            with transcript.open("r", encoding="utf-8", errors="ignore") as f:
                snippet = f.read(20480)
                f.seek(0, os.SEEK_END)
                size = f.tell()
                if size > 20480:
                    f.seek(max(20480, size - 16384))
                    snippet += "\n" + f.read(16384)
        except OSError:
            continue

        seen_in_conv: set[Path] = set()
        for uri in _FILE_URI_RE.findall(snippet):
            clean = unquote(urlparse(uri).path)
            if not clean or "/.system_generated/" in clean:
                continue
            proj = is_useful_project_path(clean, home_dir, allowed_tcc_roots=allowed_tcc_roots)
            if proj and proj not in seen_in_conv:
                seen_in_conv.add(proj)
                _record_project(
                    buckets,
                    proj,
                    "antigravity",
                    sessions=1,
                    updated_epoch=int(mtime),
                    home_dir=home_dir,
                )
                hit = True
    return ["antigravity-brain"] if hit else []


def collect_kimi(
    home_dir: Path,
    buckets: dict[str, dict[str, Any]],
    allowed_tcc_roots: set[Path],
) -> list[str]:
    hit = False
    for base_name in (".kimi-code", ".kimi"):
        root = home_dir / base_name
        if not root.is_dir():
            continue

        for meta_name in ("session_index.jsonl", "projects.json", "workspaces.json"):
            mf = root / meta_name
            if not mf.is_file():
                continue
            try:
                mtime = int(mf.stat().st_mtime)
                text = mf.read_text(encoding="utf-8", errors="ignore")
            except OSError:
                continue

            if meta_name.endswith(".jsonl"):
                lines = text.splitlines()[-120:]
                for line in lines:
                    try:
                        obj = json.loads(line)
                    except json.JSONDecodeError:
                        continue
                    if not isinstance(obj, dict):
                        continue
                    raw_p = obj.get("cwd") or obj.get("workdir") or obj.get("projectPath") or obj.get("path")
                    if isinstance(raw_p, str) and raw_p.startswith("/"):
                        proj = is_useful_project_path(raw_p, home_dir, allowed_tcc_roots=allowed_tcc_roots)
                        if proj:
                            ts = _normalize_timestamp_sec(obj.get("updated_at") or obj.get("updatedAt") or obj.get("ts") or mtime)
                            _record_project(buckets, proj, "kimi", sessions=1, updated_epoch=ts, home_dir=home_dir)
                            hit = True
            else:
                try:
                    data = json.loads(text)
                except json.JSONDecodeError:
                    continue
                entries = data if isinstance(data, list) else (list(data.values()) if isinstance(data, dict) else [])
                for item in entries[:150]:
                    if isinstance(item, dict):
                        raw_p = item.get("path") or item.get("cwd") or item.get("workdir") or item.get("workspace")
                        ts = _normalize_timestamp_sec(item.get("updatedAt") or item.get("lastUsedAt") or mtime)
                    elif isinstance(item, str):
                        raw_p = item
                        ts = mtime
                    else:
                        continue
                    if isinstance(raw_p, str) and raw_p.startswith("/"):
                        proj = is_useful_project_path(raw_p, home_dir, allowed_tcc_roots=allowed_tcc_roots)
                        if proj:
                            _record_project(buckets, proj, "kimi", sessions=1, updated_epoch=ts, home_dir=home_dir)
                            hit = True
    return ["kimi-telemetry"] if hit else []


def collect_git_fallback(
    config: dict[str, Any],
    home_dir: Path,
    buckets: dict[str, dict[str, Any]],
    allowed_tcc_roots: set[Path],
    volumes_dir: Path | None = Path("/Volumes"),
) -> list[str]:
    roots: list[Path] = []
    seen_roots: set[str] = set()

    def add_root(candidate: Path) -> None:
        try:
            if not candidate.exists() or not candidate.is_dir() or candidate.is_symlink():
                return
            res = candidate.resolve()
        except OSError:
            return
        if str(res) in seen_roots:
            return
        seen_roots.add(str(res))
        roots.append(res)

    for token in _split_tokens(str(config.get("extraScanDirs") or "")):
        add_root(Path(token).expanduser())
    for sub in AUTO_DEV_DIRS:
        add_root(home_dir / sub)
    if volumes_dir and volumes_dir.is_dir():
        try:
            for vol in sorted(os.scandir(volumes_dir), key=lambda e: e.name.lower()):
                if vol.name.startswith(".") or not vol.is_dir(follow_symlinks=False):
                    continue
                vp = Path(vol.path)
                for sub in ("Builds", "Projects", "Developer"):
                    add_root(vp / sub)
        except OSError:
            pass

    hit = False
    started = time.monotonic()
    for root in roots:
        queue: list[tuple[Path, int]] = [(root, 0)]
        while queue and (time.monotonic() - started) < 1.2:
            cur, depth = queue.pop(0)
            if (cur / ".git").exists():
                proj = is_useful_project_path(cur, home_dir, allowed_tcc_roots=allowed_tcc_roots)
                if proj:
                    try:
                        mtime = int((cur / ".git").stat().st_mtime)
                    except OSError:
                        mtime = 0
                    _record_project(buckets, proj, None, sessions=0, updated_epoch=mtime, home_dir=home_dir)
                    hit = True
                continue
            if depth >= 2:
                continue
            try:
                for entry in sorted(os.scandir(cur), key=lambda e: e.name.lower()):
                    if entry.name.startswith(".") or entry.is_symlink():
                        continue
                    if entry.is_dir(follow_symlinks=False):
                        queue.append((Path(entry.path), depth + 1))
            except OSError:
                pass
    return ["git-dirs"] if hit else []


def discover_projects(
    config: dict[str, Any],
    *,
    home_dir: Path | None = None,
    volumes_dir: Path | None = Path("/Volumes"),
) -> dict[str, Any]:
    started = time.monotonic()
    home = (home_dir or Path.home()).resolve()
    allowed_tcc_roots: set[Path] = set()
    for token in _split_tokens(str(config.get("extraScanDirs") or "")):
        try:
            p = Path(token).expanduser().resolve(strict=True)
            if p.is_dir():
                allowed_tcc_roots.add(p)
        except OSError:
            pass

    buckets: dict[str, dict[str, Any]] = {}
    sources: list[str] = []
    sources.extend(collect_codex(home, buckets, allowed_tcc_roots))
    sources.extend(collect_claude(home, buckets, allowed_tcc_roots))
    sources.extend(collect_opencode(home, buckets, allowed_tcc_roots))
    sources.extend(collect_antigravity(home, buckets, allowed_tcc_roots))
    sources.extend(collect_kimi(home, buckets, allowed_tcc_roots))
    if config.get("includeGitFallback", True):
        sources.extend(collect_git_fallback(config, home, buckets, allowed_tcc_roots, volumes_dir=volumes_dir))

    now_epoch = int(time.time())
    projects: list[dict[str, Any]] = []
    for entry in buckets.values():
        agent_list: list[dict[str, Any]] = []
        for aid in AGENT_ORDER:
            info = entry["agents"].get(aid)
            if not info:
                continue
            meta = AGENTS_META[aid]
            agent_list.append({
                "id": aid,
                "name": meta["name"],
                "tone": meta["tone"],
                "sessions": int(info["sessions"]),
                "lastActiveEpoch": int(info["lastActiveEpoch"]),
            })
        has_agents = len(agent_list) > 0
        age_hours = max(0.0, (now_epoch - entry["lastActiveEpoch"]) / 3600.0) if entry["lastActiveEpoch"] > 0 else 9999.0
        recency_score = max(0.0, 40.0 - min(40.0, age_hours * 0.45))
        priority_score = round(
            recency_score
            + len(agent_list) * 28.0
            + min(entry["totalSessions"], 40) * 1.2
            + (10.0 if entry["hasMarkers"] else 0.0),
            1,
        )
        projects.append({
            "path": entry["path"],
            "name": entry["name"],
            "displayPath": entry["displayPath"],
            "agents": agent_list,
            "agentCount": len(agent_list),
            "totalSessions": entry["totalSessions"],
            "hasAgents": has_agents,
            "hasMarkers": entry["hasMarkers"],
            "lastActiveEpoch": entry["lastActiveEpoch"],
            "lastActiveRelative": format_relative_time(entry["lastActiveEpoch"], now_epoch=now_epoch),
            "priorityScore": priority_score,
        })

    projects.sort(
        key=lambda p: (
            not p["hasAgents"],
            -p["priorityScore"],
            -p["lastActiveEpoch"],
            p["name"].lower(),
        )
    )
    max_projects = int(config["maxProjects"])
    limited = projects[:max_projects]
    elapsed_ms = int(round((time.monotonic() - started) * 1000))

    return {
        "projects": limited,
        "totalFound": len(projects),
        "multiAgentCount": sum(1 for p in limited if p["agentCount"] >= 2),
        "agentCounts": {
            aid: sum(1 for p in limited if any(a["id"] == aid for a in p["agents"]))
            for aid in AGENT_ORDER
        },
        "activeSources": sorted(set(sources)),
        "elapsedMs": elapsed_ms,
    }


def validate_existing_dir(raw_path: Any) -> tuple[str | None, str | None]:
    if not isinstance(raw_path, str):
        return None, "缺少工程目录路径"
    cleaned = raw_path.strip()
    if not cleaned or "\x00" in cleaned or len(cleaned) > 1024:
        return None, "工程目录路径格式非法"
    try:
        target = Path(cleaned).expanduser().resolve(strict=True)
    except (OSError, RuntimeError):
        return None, "目标工程目录不存在或无法访问"
    if not target.is_dir():
        return None, "目标路径不是目录"
    return str(target), None


def build_snapshot(
    config: dict[str, Any],
    mode: str = "card",
    home_dir: Path | None = None,
    volumes_dir: Path | None = Path("/Volumes"),
) -> dict[str, Any]:
    scan = discover_projects(config, home_dir=home_dir, volumes_dir=volumes_dir)
    projects = scan["projects"]
    count = len(projects)
    multi = scan["multiAgentCount"]
    sources_count = len(scan["activeSources"])

    if count == 0:
        badge, tone = "待发现", "neutral"
        summary = "暂未发现包含本地 AI 会话或 Git 标记的工程目录，可补充 extraScanDirs"
    else:
        badge, tone = f"{count} 工程", "ok" if multi == 0 else "accent"
        summary = f"已聚合 {count} 个活跃工程（{multi} 个多智能体协同 · {sources_count} 类本机来源）"

    metrics = [
        {"label": "活跃工程", "value": f"{count} 个", "tone": "ok" if count else "neutral"},
        {"label": "多智能体协同", "value": f"{multi} 个", "tone": "accent" if multi else "neutral"},
        {"label": "扫描耗时", "value": f"{scan['elapsedMs']} ms", "tone": "neutral"},
    ]

    items: list[dict[str, Any]] = []
    for proj in projects:
        proj_path = Path(proj["path"])
        git_meta = _inspect_project_git(proj_path)
        wb_hit = _detect_project_workbench_html(proj_path)

        agent_badges: list[dict[str, str]] = []
        if git_meta is not None:
            git_lbl = f"⎇ {git_meta['branch']} · ✓" if git_meta["dirtyCount"] == 0 else f"⎇ {git_meta['branch']} · ●{git_meta['dirtyCount']}"
            agent_badges.append({"label": git_lbl, "tone": "ok" if git_meta["dirtyCount"] == 0 else "warn"})
        if wb_hit is not None:
            agent_badges.append({"label": "工作台", "tone": "info"})

        for a in proj["agents"]:
            lbl = f"{a['name']} · {a['sessions']}" if a["sessions"] > 1 else a["name"]
            agent_badges.append({"label": lbl, "tone": a["tone"]})
        if not proj["agents"]:
            agent_badges.append({"label": "Git 工程", "tone": "neutral"})

        row_params: dict[str, str] = {"path": proj["path"]}
        if git_meta is not None:
            row_params["gitBranch"] = git_meta["branch"]
            row_params["gitDirtyCount"] = str(git_meta["dirtyCount"])
            if git_meta["remoteURL"]:
                row_params["gitRemote"] = git_meta["remoteURL"]
            if git_meta["repoSlug"]:
                row_params["gitRepoSlug"] = git_meta["repoSlug"]
        if wb_hit is not None:
            row_params["workbenchPath"] = wb_hit["filePath"]
            row_params["workbenchLabel"] = wb_hit["relativeLabel"]

        buttons: list[dict[str, Any]] = []
        if wb_hit is not None:
            buttons.append({
                "label": "工作台",
                "kind": "web",
                "action": "open_workbench",
                "params": {"path": wb_hit["filePath"]},
                "enabled": True,
            })
        buttons.extend([
            {
                "label": "打开",
                "kind": "app",
                "action": "open_finder",
                "params": {"path": proj["path"]},
                "enabled": True,
            },
            {
                "label": "终端",
                "kind": "cli",
                "action": "open_terminal",
                "params": {"path": proj["path"]},
                "enabled": True,
            },
        ])

        items.append({
            "id": proj["path"],
            "label": proj["name"],
            "detail": f"{proj['displayPath']} · {proj['lastActiveRelative']}",
            "tone": "accent" if proj["agentCount"] >= 2 else ("ok" if proj["hasAgents"] else "neutral"),
            "action": "open_finder",
            "params": row_params,
            "badges": agent_badges,
            "buttons": buttons,
        })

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


def _canonical_repo_slug(raw_url: str | None) -> str | None:
    if not raw_url:
        return None
    s = raw_url.strip().rstrip("/")
    if s.lower().endswith(".git"):
        s = s[:-4]
    if "://" not in s and ":" in s:
        host_part, path_part = s.split(":", 1)
        if "github" in host_part.lower() or host_part.lower().startswith("git@"):
            parts = [p for p in path_part.strip("/").split("/") if p]
            if len(parts) >= 2:
                return f"{parts[-2]}/{parts[-1]}"
    if "://" in s:
        after_scheme = s.split("://", 1)[1]
        slash_idx = after_scheme.find("/")
        if slash_idx >= 0:
            parts = [p for p in after_scheme[slash_idx + 1 :].strip("/").split("/") if p]
            if len(parts) >= 2:
                return f"{parts[-2]}/{parts[-1]}"
    return None


def _resolve_git_dir(proj_path: Path) -> Path | None:
    dot_git = proj_path / ".git"
    try:
        if dot_git.is_dir():
            return dot_git if (dot_git / "HEAD").is_file() else None
        if dot_git.is_file():
            for ln in dot_git.read_text(encoding="utf-8", errors="ignore").splitlines():
                t = ln.strip()
                if t.lower().startswith("gitdir:"):
                    rel = t[7:].strip()
                    cand = Path(rel) if rel.startswith("/") else (proj_path / rel).resolve()
                    if (cand / "HEAD").is_file():
                        return cand
    except OSError:
        return None
    return None


def _parse_origin_remote(config_file: Path) -> str | None:
    try:
        lines = config_file.read_text(encoding="utf-8", errors="ignore").splitlines()
    except OSError:
        return None
    in_origin = False
    fallback: str | None = None
    for raw in lines:
        ln = raw.strip()
        if not ln or ln.startswith(("#", ";")):
            continue
        if ln.startswith("[") and ln.endswith("]"):
            in_origin = 'remote "origin"' in ln.lower()
            continue
        if "=" in ln:
            k, v = ln.split("=", 1)
            if k.strip().lower() == "url":
                val = v.strip().strip('"')
                if val:
                    if in_origin:
                        return val
                    if fallback is None:
                        fallback = val
    return fallback


def _inspect_project_git(proj_path: Path) -> dict[str, Any] | None:
    git_dir = _resolve_git_dir(proj_path)
    if git_dir is None:
        return None
    try:
        raw_head = (git_dir / "HEAD").read_text(encoding="utf-8", errors="ignore").strip()
    except OSError:
        return None
    if not raw_head:
        return None
    if raw_head.startswith("ref: refs/heads/"):
        branch = raw_head[len("ref: refs/heads/") :]
    elif raw_head.startswith("ref: "):
        branch = Path(raw_head[5:]).name
    else:
        branch = raw_head[:7]

    cfg_path = git_dir / "config"
    commondir = git_dir / "commondir"
    if commondir.is_file():
        try:
            rel = commondir.read_text(encoding="utf-8", errors="ignore").strip()
            if rel:
                cdir = Path(rel) if rel.startswith("/") else (git_dir / rel).resolve()
                if (cdir / "config").is_file():
                    cfg_path = cdir / "config"
        except OSError:
            pass
    remote_url = _parse_origin_remote(cfg_path)
    slug = _canonical_repo_slug(remote_url)

    dirty_count = 0
    if Path("/usr/bin/git").is_file():
        try:
            env = {**os.environ, "GIT_TERMINAL_PROMPT": "0", "LC_ALL": "C.UTF-8"}
            res = subprocess.run(
                ["/usr/bin/git", "-C", str(proj_path), "status", "--porcelain", "--untracked-files=normal"],
                capture_output=True,
                text=True,
                timeout=1.2,
                env=env,
                check=False,
            )
            if res.returncode == 0:
                dirty_count = sum(1 for ln in res.stdout.splitlines() if ln.strip())
        except (OSError, subprocess.TimeoutExpired):
            dirty_count = 0

    return {
        "branch": branch,
        "dirtyCount": dirty_count,
        "remoteURL": remote_url,
        "repoSlug": slug,
    }


def _detect_project_workbench_html(proj_path: Path) -> dict[str, str] | None:
    subdirs = ("", "docs", "public", "workbench", "site", "website", "dist")
    root_resolved = str(proj_path.resolve())
    for rel in subdirs:
        cur = proj_path if not rel else (proj_path / rel)
        try:
            if not cur.is_dir() or cur.is_symlink():
                continue
            entries = [e for e in os.scandir(cur) if not e.name.startswith(".") and not e.is_symlink() and e.is_file(follow_symlinks=False)]
        except OSError:
            continue
        entries.sort(
            key=lambda e: (
                0 if e.name.lower() == "index.html" else (1 if "workbench" in e.name.lower() else 2),
                e.name.lower(),
            )
        )
        for entry in entries:
            low = entry.name.lower()
            if not (low.endswith(".html") or low.endswith(".htm")):
                continue
            if low in ("index.html", "index.htm") or "workbench" in low or "dashboard" in low:
                try:
                    full = str(Path(entry.path).resolve())
                except OSError:
                    continue
                if not full.startswith(root_resolved + "/"):
                    continue
                rel_lbl = entry.name if not rel else f"{rel}/{entry.name}"
                return {"filePath": full, "relativeLabel": rel_lbl}
    return None


def _run_open(args: list[str], dry: bool, dry_msg: str, ok_msg: str) -> tuple[int, dict[str, Any]]:
    if dry:
        return 0, {"ok": True, "dryRun": True, "command": args, "message": dry_msg}
    try:
        res = subprocess.run(args, capture_output=True, text=True, timeout=4.0, check=False)
    except (OSError, subprocess.TimeoutExpired) as exc:
        return 1, {"ok": False, "error": f"执行失败：{exc}"}
    if res.returncode != 0:
        return 1, {"ok": False, "error": (res.stderr or "").strip() or "open failed"}
    return 0, {"ok": True, "message": ok_msg}


def action_open_finder(params: dict[str, Any], env: dict[str, str] | None = None) -> tuple[int, dict[str, Any]]:
    path_str, err = validate_existing_dir(params.get("path"))
    if err or path_str is None:
        return 2, {"ok": False, "error": err or "目录无效"}
    name = Path(path_str).name
    return _run_open(
        ["/usr/bin/open", path_str],
        is_dry_run(params, env),
        f"试运行：在访达打开 {name}",
        f"已在访达打开「{name}」",
    )


def action_open_terminal(params: dict[str, Any], env: dict[str, str] | None = None) -> tuple[int, dict[str, Any]]:
    path_str, err = validate_existing_dir(params.get("path"))
    if err or path_str is None:
        return 2, {"ok": False, "error": err or "目录无效"}
    name = Path(path_str).name
    return _run_open(
        ["/usr/bin/open", "-a", "Terminal", path_str],
        is_dry_run(params, env),
        f"试运行：在终端打开 {name}",
        f"已在终端打开「{name}」",
    )


def action_open_workbench(params: dict[str, Any], env: dict[str, str] | None = None) -> tuple[int, dict[str, Any]]:
    raw = params.get("path")
    if not isinstance(raw, str) or not raw.strip() or "\x00" in raw or len(raw) > 1024:
        return 2, {"ok": False, "error": "缺少有效的 HTML 工作台文件路径"}
    try:
        target = Path(raw.strip()).expanduser().resolve(strict=True)
    except (OSError, RuntimeError):
        return 2, {"ok": False, "error": "目标工作台 HTML 文件不存在"}
    if not target.is_file() or target.suffix.lower() not in (".html", ".htm"):
        return 2, {"ok": False, "error": "仅允许打开 .html / .htm 工作台文件"}
    return _run_open(
        ["/usr/bin/open", str(target)],
        is_dry_run(params, env),
        f"试运行：打开工作台 {target.name}",
        f"已打开工作台「{target.name}」",
    )


def dispatch(argv: list[str], env: dict[str, str] | None = None) -> tuple[int, dict[str, Any]]:
    parser = argparse.ArgumentParser(description="EdgeDeck Project Discovery extension")
    parser.add_argument(
        "command",
        nargs="?",
        default="status",
        choices=["status", "refresh", "open_finder", "open_terminal", "open_workbench"],
    )
    parser.add_argument("--mode", default="card", choices=["card", "workbench"])
    args = parser.parse_args(argv[1:])

    config = load_config(env)
    params = load_params(env)

    if args.command in ("status", "refresh"):
        return 0, build_snapshot(config, mode=args.mode)
    if args.command == "open_finder":
        return action_open_finder(params, env=env)
    if args.command == "open_terminal":
        return action_open_terminal(params, env=env)
    if args.command == "open_workbench":
        return action_open_workbench(params, env=env)
    return 2, {"ok": False, "error": f"Unknown command: {args.command}"}


def main(argv: list[str] | None = None) -> int:
    code, payload = dispatch(sys.argv if argv is None else argv)
    sys.stdout.write(json.dumps(payload, ensure_ascii=False))
    return code


if __name__ == "__main__":
    raise SystemExit(main())
