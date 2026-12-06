#!/usr/bin/env python3
"""EdgeDeck Official Zero-TCC HTML Workbench Radar Extension (manifest v2).

Python 3 stdlib only. Scans configured non-TCC directories for local HTML
workbenches matching filename/title keywords, with safe open-external and
pin-to-edgedeck actions.
"""

from __future__ import annotations

import collections
import datetime as dt
import html
import json
import math
import os
import re
import stat
import subprocess
import sys
import time
from pathlib import Path
from typing import Any
from urllib.parse import quote

DEFAULT_CONFIG: dict[str, Any] = {
    "scanDirectories": "~/Projects,~/Developer",
    "filenameKeywords": "index.html,main.html,workbench.html,dashboard.html,工作台,素材",
    "titleKeywords": "工作台,workbench,dashboard,console,studio,portal,素材",
    "maxDepth": 4,
    "maxResults": 30,
    "includeIndexHTML": True,
}

MAX_CONFIG_BYTES = 65536
TITLE_HEAD_BYTES = 4096
VALID_HTML_SUFFIXES: frozenset[str] = frozenset({".html", ".htm"})
AUTO_INDEX_NAMES: frozenset[str] = frozenset({"index.html", "main.html"})

SKIP_DIR_NAMES: frozenset[str] = frozenset({
    ".git",
    "node_modules",
    ".build",
    "deriveddata",
    "dist",
    "target",
    "__pycache__",
    ".venv",
    "venv",
    ".next",
    "pods",
    "carthage",
    "library",
    "backup",
    "backups",
    ".cache",
    ".turbo",
    ".nuxt",
    ".gradle",
    ".tmp",
    "coverage",
    "vendor",
    "site-packages",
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
    "-deriveddata",
    "-dd",
    "-venv",
)

_TITLE_RE = re.compile(r"<title\b[^>]*>(.*?)</title>", re.IGNORECASE | re.DOTALL)
_WS_RE = re.compile(r"\s+")
_SPLIT_RE = re.compile(r"[,，;\n\r]+")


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

    raw_dirs = data.get("scanDirectories")
    if isinstance(raw_dirs, str):
        scan_dirs = raw_dirs.strip()[:512]
    else:
        scan_dirs = str(DEFAULT_CONFIG["scanDirectories"])

    raw_fn = data.get("filenameKeywords")
    if isinstance(raw_fn, str):
        fn_kw = raw_fn.strip()[:256]
    else:
        fn_kw = str(DEFAULT_CONFIG["filenameKeywords"])

    raw_title = data.get("titleKeywords")
    if isinstance(raw_title, str):
        title_kw = raw_title.strip()[:256]
    else:
        title_kw = str(DEFAULT_CONFIG["titleKeywords"])

    inc_idx = data.get("includeIndexHTML")
    if not isinstance(inc_idx, bool):
        inc_idx = bool(DEFAULT_CONFIG["includeIndexHTML"])

    return {
        "scanDirectories": scan_dirs,
        "filenameKeywords": fn_kw,
        "titleKeywords": title_kw,
        "maxDepth": _clamp_int(data.get("maxDepth"), DEFAULT_CONFIG["maxDepth"], 1, 7),
        "maxResults": _clamp_int(data.get("maxResults"), DEFAULT_CONFIG["maxResults"], 5, 80),
        "includeIndexHTML": inc_idx,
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


def _run_cmd(args: list[str], *, timeout: float = 4.0) -> subprocess.CompletedProcess[bytes]:
    return subprocess.run(args, capture_output=True, timeout=timeout, check=False)


def resolve_scan_directories(raw_dirs: str) -> tuple[list[str], list[str]]:
    """Return (existing_dirs, skipped_dirs). Never defaults to Desktop/Documents."""
    tokens = _split_tokens(raw_dirs)
    if not tokens:
        home = Path.home()
        tokens = [
            str(home / "Projects"),
            str(home / "Developer"),
            str(home / "Code"),
        ]

    active: list[str] = []
    skipped: list[str] = []
    seen: set[str] = set()
    for token in tokens:
        expanded = os.path.abspath(os.path.expanduser(token))
        if expanded in seen:
            continue
        seen.add(expanded)
        if os.path.isdir(expanded):
            active.append(expanded)
        else:
            skipped.append(expanded)
    return active, skipped


def _should_skip_dir(name: str) -> bool:
    low = name.lower()
    if low.startswith("."):
        return True
    if low in SKIP_DIR_NAMES:
        return True
    return any(low.endswith(sfx) for sfx in SKIP_DIR_SUFFIXES)


def extract_html_title(file_path: str) -> str:
    """Safely read at most 4096 bytes of an HTML file and extract <title>."""
    try:
        with open(file_path, "rb") as fh:
            raw = fh.read(TITLE_HEAD_BYTES)
    except OSError:
        return ""
    text = raw.decode("utf-8", errors="ignore")
    m = _TITLE_RE.search(text)
    if not m:
        return ""
    cleaned = html.unescape(m.group(1))
    cleaned = _WS_RE.sub(" ", cleaned).strip()
    return cleaned[:160]


def _format_size(num_bytes: int) -> str:
    if num_bytes >= 1024 * 1024:
        return f"{num_bytes / (1024 * 1024):.1f} MB"
    if num_bytes >= 1024:
        return f"{num_bytes / 1024:.1f} KB"
    return f"{num_bytes} B"


def scan_workbenches(config: dict[str, Any]) -> dict[str, Any]:
    t0 = time.monotonic()
    active_dirs, skipped_dirs = resolve_scan_directories(config["scanDirectories"])
    fn_keywords = _split_tokens(config["filenameKeywords"])
    title_keywords = _split_tokens(config["titleKeywords"])
    max_depth = int(config["maxDepth"])
    max_results = int(config["maxResults"])
    include_index = bool(config["includeIndexHTML"])

    fn_kw_pairs = [(kw, kw.lower()) for kw in fn_keywords]
    title_kw_pairs = [(kw, kw.lower()) for kw in title_keywords]

    results: list[dict[str, Any]] = []
    seen_paths: set[str] = set()
    scanned_dirs = 0
    scanned_html = 0

    for root in active_dirs:
        if len(results) >= max_results:
            break
        queue: collections.deque[tuple[str, int]] = collections.deque([(root, 0)])
        while queue and len(results) < max_results:
            current_dir, depth = queue.popleft()
            scanned_dirs += 1
            try:
                with os.scandir(current_dir) as it:
                    entries = list(it)
            except OSError:
                continue

            child_dirs: list[tuple[float, str]] = []
            html_entries: list[os.DirEntry[str]] = []

            for entry in entries:
                try:
                    if entry.is_symlink():
                        continue
                    if entry.is_dir(follow_symlinks=False):
                        if depth < max_depth and not _should_skip_dir(entry.name):
                            mtime = 0.0
                            if depth == 0:
                                try:
                                    mtime = entry.stat(follow_symlinks=False).st_mtime
                                except OSError:
                                    mtime = 0.0
                            child_dirs.append((mtime, entry.path))
                    elif entry.is_file(follow_symlinks=False):
                        suffix = os.path.splitext(entry.name)[1].lower()
                        if suffix in VALID_HTML_SUFFIXES:
                            html_entries.append(entry)
                except OSError:
                    continue

            html_entries.sort(key=lambda e: e.name.lower())
            for entry in html_entries:
                if len(results) >= max_results:
                    break
                abs_path = os.path.abspath(entry.path)
                if abs_path in seen_paths:
                    continue
                scanned_html += 1

                fname = entry.name
                fname_low = fname.lower()
                fn_hits: list[str] = []
                if include_index and fname_low in AUTO_INDEX_NAMES:
                    fn_hits.append(fname_low)
                for orig_kw, low_kw in fn_kw_pairs:
                    if low_kw in fname_low and orig_kw not in fn_hits and low_kw not in [h.lower() for h in fn_hits]:
                        fn_hits.append(orig_kw)

                if not fn_hits and not title_kw_pairs:
                    continue

                page_title = extract_html_title(abs_path)
                title_low = page_title.lower()
                title_hits: list[str] = []
                if title_low:
                    for orig_kw, low_kw in title_kw_pairs:
                        if low_kw in title_low and orig_kw not in title_hits:
                            title_hits.append(orig_kw)

                if not fn_hits and not title_hits:
                    continue

                if fn_hits and title_hits:
                    match_source = "both"
                elif fn_hits:
                    match_source = "filename"
                else:
                    match_source = "title"

                matched_keywords: list[str] = []
                for kw in fn_hits + title_hits:
                    if kw.lower() not in [m.lower() for m in matched_keywords]:
                        matched_keywords.append(kw)

                try:
                    st = entry.stat(follow_symlinks=False)
                    size_bytes = int(st.st_size)
                    mtime_unix = float(st.st_mtime)
                    mtime_iso = dt.datetime.fromtimestamp(mtime_unix, tz=dt.timezone.utc).astimezone().isoformat(timespec="seconds")
                except OSError:
                    size_bytes = 0
                    mtime_unix = 0.0
                    mtime_iso = ""

                rel_path = os.path.relpath(abs_path, root)
                rel_parts = Path(rel_path).parts
                project_name = rel_parts[0] if len(rel_parts) > 1 else os.path.basename(root.rstrip("/")) or root
                display_title = page_title or f"{project_name} · {fname}"

                seen_paths.add(abs_path)
                results.append({
                    "id": f"wb-{len(results) + 1}",
                    "title": display_title,
                    "pageTitle": page_title,
                    "filename": fname,
                    "projectName": project_name,
                    "path": abs_path,
                    "relativePath": rel_path,
                    "scanRoot": root,
                    "depth": depth,
                    "sizeBytes": size_bytes,
                    "sizeFormatted": _format_size(size_bytes),
                    "modifiedAt": mtime_iso,
                    "modifiedUnix": mtime_unix,
                    "matchedKeywords": matched_keywords,
                    "filenameMatches": fn_hits,
                    "titleMatches": title_hits,
                    "matchSource": match_source,
                })

            if depth == 0:
                child_dirs.sort(key=lambda pair: (-pair[0], pair[1].lower()))
            else:
                child_dirs.sort(key=lambda pair: pair[1].lower())
            for _, child_path in child_dirs:
                queue.append((child_path, depth + 1))

    source_rank = {"both": 0, "title": 1, "filename": 2}
    results.sort(key=lambda r: (source_rank.get(r["matchSource"], 3), r["depth"], -r["modifiedUnix"], r["filename"].lower()))
    elapsed_ms = int(round((time.monotonic() - t0) * 1000.0))

    return {
        "activeDirectories": active_dirs,
        "skippedDirectories": skipped_dirs,
        "filenameKeywords": fn_keywords,
        "titleKeywords": title_keywords,
        "includeIndexHTML": include_index,
        "maxDepth": max_depth,
        "maxResults": max_results,
        "scannedDirs": scanned_dirs,
        "scannedHTMLFiles": scanned_html,
        "elapsedMs": elapsed_ms,
        "workbenches": results,
    }


def validate_html_path(raw_path: Any) -> tuple[str | None, str | None]:
    """Validate an existing, non-executable regular .html/.htm file with no .. traversal."""
    if not isinstance(raw_path, str) or not raw_path.strip():
        return None, "缺少有效的文件路径"
    cleaned = raw_path.strip()
    if "\x00" in cleaned:
        return None, "路径包含非法空字节"

    raw_parts = Path(cleaned).parts
    if ".." in raw_parts:
        return None, "安全拒绝：不允许包含 .. 路径穿越"

    expanded = os.path.expanduser(cleaned)
    if not os.path.isabs(expanded):
        return None, "安全拒绝：必须使用绝对路径"
    if ".." in Path(expanded).parts:
        return None, "安全拒绝：不允许包含 .. 路径穿越"

    suffix = os.path.splitext(expanded)[1].lower()
    if suffix not in VALID_HTML_SUFFIXES:
        return None, f"安全拒绝：仅允许打开 .html / .htm 文件（收到 {suffix or '无扩展名'}）"

    if os.path.islink(expanded):
        return None, "安全拒绝：不允许直接打开符号链接"

    try:
        st = os.lstat(expanded)
    except OSError:
        return None, f"文件不存在：{expanded}"

    if not stat.S_ISREG(st.st_mode):
        return None, "安全拒绝：目标不是普通文件"

    if st.st_mode & (stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH):
        return None, "安全拒绝：拒绝打开带可执行权限的文件"

    return os.path.abspath(expanded), None


def build_pin_url(file_path: str, title: str, side: str = "left") -> str:
    safe_side = side if side in ("left", "right") else "left"
    q_path = quote(file_path, safe="")
    q_title = quote(title, safe="")
    return f"edgedeck://workbench/pin?path={q_path}&title={q_title}&side={safe_side}"


def _evidence_summary(wb: dict[str, Any]) -> str:
    parts: list[str] = []
    if wb["filenameMatches"]:
        parts.append(f"文件名: {', '.join(wb['filenameMatches'][:2])}")
    if wb["titleMatches"]:
        parts.append(f"标题: {', '.join(wb['titleMatches'][:2])}")
    return " · ".join(parts) if parts else wb["matchSource"]


def action_status(config: dict[str, Any]) -> tuple[int, dict[str, Any]]:
    scan = scan_workbenches(config)
    workbenches = scan["workbenches"]
    active_dirs = scan["activeDirectories"]
    count = len(workbenches)

    if not active_dirs:
        badge, tone = "目录不存在", "warn"
        summary = "未找到可扫描的本地目录，请在配置中设置 scanDirectories"
    elif count > 0:
        badge, tone = f"发现 {count} 个工作台", "ok"
        summary = f"已扫描 {len(active_dirs)} 个目录（{scan['elapsedMs']} ms）· 命中 {count} 个 HTML 工作台"
    else:
        badge, tone = "暂无命中", "neutral"
        summary = f"已扫描 {len(active_dirs)} 个目录（{scan['scannedHTMLFiles']} 份 HTML），暂无匹配工作台"

    metrics = [
        {"label": "已发现", "value": f"{count} 个", "tone": "ok" if count else "neutral"},
        {"label": "扫描目录", "value": f"{len(active_dirs)} 个", "tone": "accent" if active_dirs else "warn"},
        {"label": "深度上限", "value": f"L{scan['maxDepth']}", "tone": "neutral"},
        {"label": "扫描耗时", "value": f"{scan['elapsedMs']} ms", "tone": "neutral"},
    ]

    items: list[dict[str, Any]] = []
    for wb in workbenches[:6]:
        items.append({
            "id": wb["id"],
            "label": wb["title"],
            "detail": f"{wb['projectName']} · {_evidence_summary(wb)}",
            "tone": "accent" if wb["matchSource"] == "both" else "neutral",
            "action": "open-external",
            "params": {"path": wb["path"]},
        })

    return 0, {
        "badge": badge,
        "tone": tone,
        "summary": summary,
        "metrics": metrics,
        "items": items,
        "updatedAt": _now_iso(),
        "config": config,
        "state": scan,
    }


def action_open_external(
    params: dict[str, Any],
    argv_path: str | None = None,
    env: dict[str, str] | None = None,
) -> tuple[int, dict[str, Any]]:
    raw_path = params.get("path") if "path" in params else argv_path
    validated, err = validate_html_path(raw_path)
    if err or validated is None:
        return 2, {"ok": False, "error": err or "路径校验失败"}

    dry = is_dry_run(params, env)
    cmd = ["/usr/bin/open", validated]
    if dry:
        return 0, {
            "ok": True,
            "dryRun": True,
            "path": validated,
            "command": cmd,
            "message": f"试运行：将在外部浏览器打开 {os.path.basename(validated)}",
        }

    res = _run_cmd(cmd, timeout=4.0)
    if res.returncode != 0:
        return 1, {"ok": False, "error": res.stderr.decode("utf-8", errors="replace").strip() or "open failed"}
    return 0, {
        "ok": True,
        "path": validated,
        "message": f"已在外部浏览器打开 {os.path.basename(validated)}",
    }


def action_pin_to_edgedeck(
    params: dict[str, Any],
    argv_path: str | None = None,
    env: dict[str, str] | None = None,
) -> tuple[int, dict[str, Any]]:
    raw_path = params.get("path") if "path" in params else argv_path
    validated, err = validate_html_path(raw_path)
    if err or validated is None:
        return 2, {"ok": False, "error": err or "路径校验失败"}

    raw_title = params.get("title")
    if isinstance(raw_title, str) and raw_title.strip():
        title = raw_title.strip()[:120]
    else:
        title = extract_html_title(validated) or Path(validated).stem

    raw_side = params.get("side")
    side = raw_side.strip().lower() if isinstance(raw_side, str) else "left"
    if side not in ("left", "right"):
        side = "left"

    pin_url = build_pin_url(validated, title, side=side)
    dry = is_dry_run(params, env)
    cmd = ["/usr/bin/open", pin_url]
    if dry:
        return 0, {
            "ok": True,
            "dryRun": True,
            "path": validated,
            "title": title,
            "side": side,
            "url": pin_url,
            "command": cmd,
            "message": f"试运行：将「{title}」钉入 EdgeDeck 左侧甲板",
        }

    res = _run_cmd(cmd, timeout=4.0)
    if res.returncode != 0:
        return 1, {"ok": False, "error": res.stderr.decode("utf-8", errors="replace").strip() or "open pin URL failed"}
    return 0, {
        "ok": True,
        "path": validated,
        "title": title,
        "side": side,
        "url": pin_url,
        "message": f"已将「{title}」钉入 EdgeDeck 左侧甲板",
    }


def dispatch(argv: list[str], env: dict[str, str] | None = None) -> tuple[int, dict[str, Any]]:
    action = argv[1].strip() if len(argv) > 1 and argv[1].strip() else "status"
    config = load_config(env)
    params = load_params(env)
    argv_path = argv[2] if len(argv) > 2 else None

    if action == "status":
        return action_status(config)
    if action == "open-external":
        return action_open_external(params, argv_path=argv_path, env=env)
    if action == "pin-to-edgedeck":
        return action_pin_to_edgedeck(params, argv_path=argv_path, env=env)

    return 2, {
        "ok": False,
        "error": f"Unknown action: {action}",
        "supportedActions": ["status", "open-external", "pin-to-edgedeck"],
    }


def main(argv: list[str] | None = None) -> int:
    code, payload = dispatch(sys.argv if argv is None else argv)
    print(json.dumps(payload, ensure_ascii=False))
    return code


if __name__ == "__main__":
    raise SystemExit(main())
