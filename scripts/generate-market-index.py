#!/usr/bin/env python3
"""Deterministic EdgeDeck Official Plugin Marketplace Index & Archive Generator.

Scans `extensions-examples/*`, validates manifests and path/symlink safety,
packages each extension into a deterministic `<id>-<version>.edgedeckext` ZIP
compatible with `EdgeMarketplaceCatalog.preflightArchive` and `/usr/bin/ditto`,
computes SHA-256 digests, and writes `market-index.json`.

Zero third-party dependencies (Python 3 stdlib only).
"""

from __future__ import annotations

import argparse
import datetime
import hashlib
import json
import os
import re
import stat
import sys
import urllib.parse
import zipfile
from pathlib import Path
from typing import Any

sys.dont_write_bytecode = True

DEFAULT_BASE_URL = "https://github.com/Harzva/EdgeDeck/releases/download/market-latest"
MAX_FEED_BYTES = 524_288        # 512 KB (EdgeMarketplaceCatalog.maxFeedBytes)
MAX_ARCHIVE_BYTES = 10_485_760  # 10 MB  (EdgeMarketplaceCatalog.maxArchiveBytes)
MAX_ARCHIVE_FILES = 128         #        (EdgeMarketplaceCatalog.maxArchiveFileCount)
FIXED_ZIP_TIMESTAMP = (2025, 1, 1, 0, 0, 0)

SAFE_ID_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,79}$")

EXCLUDED_DIRS = {
    "__pycache__",
    ".pytest_cache",
    ".git",
    "tests",
    "node_modules",
    ".venv",
    "venv",
}
EXCLUDED_FILE_NAMES = {".DS_Store"}
EXCLUDED_SUFFIXES = (".pyc", ".pyo")

# Extensions migrated into native EdgeDeckCore/App services; kept in extensions-examples/
# for reference/compatibility only and excluded from the remote curated market feed.
RETIRED_BUILTIN_EXTENSION_IDS = {"multi-home-accounts"}

# Explicit official publishing registry matching EdgeMarketplaceCatalog.curatedItems.
# Adding a directory to the developer checkout does not publish it by itself.
# Manifest fields take precedence whenever explicitly provided.
OFFICIAL_METADATA: dict[str, dict[str, Any]] = {
    "system-controls": {
        "category": "system",
        "tags": ["zero-tcc", "caffeinate", "finder", "settings"],
    },
    "mac-task-manager": {
        "category": "system",
        "tags": ["内存", "后台", "异常监控", "零TCC"],
    },
    "mac-activity-heatmap": {
        "category": "system",
        "tags": ["热力图", "活跃时长", "纯本地", "零TCC"],
    },
    "botstudio-bridge": {
        "category": "connector",
        "tags": ["Bot Studio", "Bot", "连接器", "零TCC"],
    },
    "clipboard-history": {
        "category": "workspace",
        "tags": ["剪贴板", "历史", "零轮询", "隐私保护"],
    },
    "github-repo-radar": {
        "category": "workspace",
        "tags": ["GitHub", "Git", "仓库", "gh"],
    },
    "mac-spaces-windows": {
        "category": "system",
        "tags": ["多屏", "Spaces", "窗口切换", "零TCC"],
    },
    "project-discovery": {
        "category": "workspace",
        "tags": ["工程发现", "AI智能体", "目录直达", "零TCC"],
    },
    "html-workbench-radar": {
        "category": "workspace",
        "tags": ["index.html", "main.html", "自定义关键字", "工作台"],
    },
    "colab-gpu-monitor": {
        "category": "ai",
        "tags": ["gpu", "colab", "compute"],
    },
    "gpu-servers": {
        "category": "ai",
        "tags": ["ssh", "gpu", "cluster"],
    },
    "taskline-bridge": {
        "category": "connector",
        "tags": ["tasks", "agent", "bridge"],
    },
    "agent-sessions-radar": {
        "category": "connector",
        "tags": ["AI会话", "角标", "连接器", "零TCC"],
    },
    "proxy-rules-radar": {
        "category": "connector",
        "tags": ["proxy", "ProxyBridge", "Clash", "Mihomo", "零TCC"],
    },
    "context-press": {
        "category": "workspace",
        "tags": ["选题工坊", "StoryPack", "公众号", "小红书", "AI会话", "脱敏"],
    },
    "devspace-roots": {
        "category": "workspace",
        "tags": ["DevSpace", "授权目录", "工作区", "零TCC"],
    },
    "hello-widget": {
        "category": "workspace",
        "tags": ["starter", "template", "python"],
    },
}


def validate_safe_id(ext_id: str) -> None:
    if not ext_id or ext_id in {".", ".."} or ext_id.startswith(".") or not SAFE_ID_RE.match(ext_id):
        raise ValueError(f"Unsafe extension identifier: {ext_id!r}")


def resolve_inside(root: Path, relative_path: str) -> Path:
    if not relative_path or relative_path.startswith("/") or "\\" in relative_path:
        raise ValueError(f"Unsafe relative path in manifest: {relative_path!r}")
    parts = relative_path.split("/")
    if ".." in parts:
        raise ValueError(f"Path traversal in manifest: {relative_path!r}")
    root_resolved = root.resolve()
    candidate = (root_resolved / relative_path).resolve()
    try:
        candidate.relative_to(root_resolved)
    except ValueError as exc:
        raise ValueError(f"Path escapes extension root: {relative_path!r}") from exc
    return candidate


def should_skip_file(filename: str) -> bool:
    if filename in EXCLUDED_FILE_NAMES or filename.startswith("._"):
        return True
    lower = filename.lower()
    return any(lower.endswith(suffix) for suffix in EXCLUDED_SUFFIXES)


def collect_extension_files(ext_dir: Path) -> list[tuple[Path, str]]:
    """Collect regular files inside `ext_dir`, rejecting any symlink."""
    files: list[tuple[Path, str]] = []
    root_resolved = ext_dir.resolve()

    for dirpath, dirnames, filenames in os.walk(ext_dir, followlinks=False):
        current_dir = Path(dirpath)
        kept_dirs: list[str] = []
        for dirname in sorted(dirnames):
            if dirname in EXCLUDED_DIRS or dirname.startswith("._"):
                continue
            full_sub = current_dir / dirname
            if full_sub.is_symlink():
                raise ValueError(f"Symlink directory rejected in {ext_dir.name}: {full_sub}")
            kept_dirs.append(dirname)
        dirnames[:] = kept_dirs

        for filename in sorted(filenames):
            if should_skip_file(filename):
                continue
            full_file = current_dir / filename
            if full_file.is_symlink():
                raise ValueError(f"Symlink file rejected in {ext_dir.name}: {full_file}")
            st = full_file.lstat()
            if not stat.S_ISREG(st.st_mode):
                raise ValueError(f"Non-regular file rejected in {ext_dir.name}: {full_file}")
            rel_posix = full_file.resolve().relative_to(root_resolved).as_posix()
            if rel_posix.startswith("/") or ".." in rel_posix.split("/"):
                raise ValueError(f"Unsafe archive entry path: {rel_posix!r}")
            files.append((full_file, rel_posix))

    files.sort(key=lambda pair: pair[1])
    return files


def validate_manifest(ext_dir: Path) -> dict[str, Any]:
    manifest_path = ext_dir / "manifest.json"
    if not manifest_path.is_file() or manifest_path.is_symlink():
        raise ValueError(f"Missing manifest.json in {ext_dir}")

    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    if not isinstance(manifest, dict):
        raise ValueError(f"manifest.json in {ext_dir} must be a JSON object")

    ext_id = str(manifest.get("id", "")).strip()
    validate_safe_id(ext_id)
    if ext_id != ext_dir.name:
        raise ValueError(f"manifest id {ext_id!r} does not match directory name {ext_dir.name!r}")

    entry = str(manifest.get("entry") or manifest.get("web_entry") or "index.html")
    _ = resolve_inside(ext_dir, entry)

    actions = manifest.get("actions") or []
    if not isinstance(actions, list):
        raise ValueError(f"manifest.actions must be a list in {ext_id}")
    for action in actions:
        if not isinstance(action, dict):
            continue
        exec_path = action.get("path") or action.get("script") or action.get("executable")
        if exec_path:
            resolved_exec = resolve_inside(ext_dir, str(exec_path))
            if not resolved_exec.is_file():
                raise ValueError(f"Action executable missing in {ext_id}: {exec_path}")

    return manifest


def package_extension(ext_dir: Path, ext_id: str, version: str, output_dir: Path) -> tuple[Path, str, int, int]:
    """Package `ext_dir` into deterministic `<output_dir>/<ext_id>-<version>.edgedeckext`."""
    files = collect_extension_files(ext_dir)
    if len(files) > MAX_ARCHIVE_FILES:
        raise ValueError(f"{ext_id} exceeds {MAX_ARCHIVE_FILES}-file limit ({len(files)} files)")

    total_uncompressed = 0
    for full_file, _ in files:
        total_uncompressed += full_file.stat().st_size
    if total_uncompressed > MAX_ARCHIVE_BYTES:
        raise ValueError(
            f"{ext_id} exceeds {MAX_ARCHIVE_BYTES}-byte uncompressed limit ({total_uncompressed} bytes)"
        )

    archive_name = f"{ext_id}-{version}.edgedeckext"
    archive_path = output_dir / archive_name

    with zipfile.ZipFile(archive_path, mode="w", compression=zipfile.ZIP_DEFLATED, compresslevel=9) as zf:
        for full_file, rel_posix in files:
            arcname = f"{ext_id}/{rel_posix}"
            mode = full_file.lstat().st_mode
            is_exec = bool(mode & (stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH))
            unix_mode = 0o100755 if is_exec else 0o100644

            info = zipfile.ZipInfo(filename=arcname, date_time=FIXED_ZIP_TIMESTAMP)
            info.compress_type = zipfile.ZIP_DEFLATED
            info.create_system = 3  # Unix (required for ditto/preflight POSIX mode fidelity)
            info.external_attr = unix_mode << 16

            data = full_file.read_bytes()
            zf.writestr(info, data)

    archive_bytes = archive_path.read_bytes()
    if len(archive_bytes) > MAX_ARCHIVE_BYTES:
        raise ValueError(f"Archive {archive_name} exceeds 10 MB limit ({len(archive_bytes)} bytes)")
    sha256 = hashlib.sha256(archive_bytes).hexdigest()
    return archive_path, sha256, len(files), total_uncompressed


def build_index(
    examples_dir: Path,
    output_dir: Path,
    base_url: str,
    updated_at: str,
) -> tuple[Path, list[dict[str, Any]]]:
    parsed_base = urllib.parse.urlparse(base_url)
    if parsed_base.scheme.lower() != "https" or not parsed_base.netloc:
        raise ValueError(f"--base-url must use https:// with a valid host: {base_url!r}")
    normalized_base = base_url.rstrip("/")

    if not examples_dir.is_dir():
        raise FileNotFoundError(f"Examples directory not found: {examples_dir}")

    output_dir.mkdir(parents=True, exist_ok=True)

    items: list[dict[str, Any]] = []
    for child in sorted(examples_dir.iterdir(), key=lambda p: p.name):
        if not child.is_dir() or child.is_symlink() or child.name.startswith("."):
            continue
        if child.name not in OFFICIAL_METADATA or child.name in RETIRED_BUILTIN_EXTENSION_IDS:
            continue
        if not (child / "manifest.json").is_file():
            continue

        manifest = validate_manifest(child)
        ext_id = str(manifest["id"]).strip()
        if ext_id != child.name:
            raise ValueError(f"Official extension directory/manifest ID mismatch: {child.name}")
        version = str(manifest.get("version") or "1.0.0").strip()
        name = str(manifest.get("name") or manifest.get("title") or ext_id).strip()
        subtitle = str(manifest.get("subtitle") or manifest.get("description") or "").strip()
        icon = str(manifest.get("icon") or "puzzlepiece.extension").strip()

        defaults = OFFICIAL_METADATA.get(ext_id, {})
        category = str(manifest.get("category") or defaults.get("category") or "workspace").strip()
        raw_tags = manifest.get("tags")
        tags = (
            [str(t) for t in raw_tags if str(t).strip()]
            if isinstance(raw_tags, list) and raw_tags
            else list(defaults.get("tags", []))
        )
        author = str(manifest.get("author") or "EdgeDeck Official").strip()
        changelog = manifest.get("changelog") or manifest.get("releaseNotes")

        archive_path, sha256, file_count, uncompressed_bytes = package_extension(
            child, ext_id, version, output_dir
        )
        download_url = f"{normalized_base}/{archive_path.name}"

        entry: dict[str, Any] = {
            "id": ext_id,
            "name": name,
            "subtitle": subtitle,
            "version": version,
            "author": author,
            "icon": icon,
            "category": category,
            "tags": tags,
            "downloadURL": download_url,
            "sha256": sha256,
            "isOfficial": True,
            "updatedAt": updated_at,
        }
        if isinstance(changelog, str) and changelog.strip():
            entry["changelog"] = changelog.strip()

        items.append(entry)
        print(
            f"  packed {archive_path.name} "
            f"({file_count} files, {uncompressed_bytes} B raw, sha256={sha256[:12]}...)"
        )

    if not items:
        raise RuntimeError(f"No valid extensions found under {examples_dir}")

    payload = {
        "schemaVersion": 1,
        "generatedAt": updated_at,
        "items": items,
    }
    encoded = (json.dumps(payload, ensure_ascii=False, indent=2) + "\n").encode("utf-8")
    if len(encoded) > MAX_FEED_BYTES:
        raise ValueError(f"market-index.json exceeds 512 KB limit ({len(encoded)} bytes)")

    index_path = output_dir / "market-index.json"
    index_path.write_bytes(encoded)
    print(f"Wrote {index_path} ({len(items)} items, {len(encoded)} bytes)")
    return index_path, items


def main(argv: list[str] | None = None) -> int:
    repo_root = Path(__file__).resolve().parent.parent
    parser = argparse.ArgumentParser(
        description="Package EdgeDeck official extensions and emit market-index.json."
    )
    parser.add_argument(
        "--examples-dir",
        type=Path,
        default=repo_root / "extensions-examples",
        help="Path to extensions-examples directory",
    )
    parser.add_argument(
        "--output-dir",
        type=Path,
        default=repo_root / "dist-market",
        help="Directory where .edgedeckext archives and market-index.json will be written",
    )
    parser.add_argument(
        "--base-url",
        type=str,
        default=DEFAULT_BASE_URL,
        help="HTTPS base URL where packaged .edgedeckext archives will be hosted",
    )
    parser.add_argument(
        "--updated-at",
        type=str,
        default=None,
        help="ISO-8601 UTC timestamp for updatedAt/generatedAt (defaults to current UTC time)",
    )

    args = parser.parse_args(argv)
    updated_at = args.updated_at or datetime.datetime.now(datetime.timezone.utc).strftime(
        "%Y-%m-%dT%H:%M:%SZ"
    )

    try:
        build_index(
            examples_dir=args.examples_dir,
            output_dir=args.output_dir,
            base_url=args.base_url,
            updated_at=updated_at,
        )
    except Exception as exc:
        print(f"[generate-market-index] ERROR: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
