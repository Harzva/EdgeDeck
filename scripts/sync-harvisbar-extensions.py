#!/usr/bin/env python3
"""Stage official EdgeDeck and compatible HarvisBar extensions into EdgeDeck.

Copies selected zero-compile extensions cleanly into:
    ~/Library/Application Support/EdgeDeck/Extensions/

Safety guarantees:
  - Read-only on HarvisBar (never modifies HarvisBar.app or HarvisBar data).
  - Never touches extensions-trust.json (users approve SHA-256 fingerprints
    explicitly inside EdgeDeck's native Trust UI).
  - Rejects symlinks escaping an extension's root directory.
  - Skips runtime caches, logs, __pycache__, and .DS_Store files.
  - Never writes personal servers.json inside the git repository.
"""

from __future__ import annotations

import argparse
import datetime as dt
import html
import json
import os
import re
import shutil
import socket
import sys
import tempfile
import urllib.error
import urllib.parse
import urllib.request
import uuid
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from typing import Any

REPO_ROOT = Path(__file__).resolve().parent.parent
REPO_EXTENSIONS_DIR = REPO_ROOT / "extensions-examples"
DEFAULT_HARVIS_DIR = Path.home() / "Library" / "Application Support" / "HarvisBar" / "Extensions"
DEFAULT_DEST_DIR = Path.home() / "Library" / "Application Support" / "EdgeDeck" / "Extensions"
DEFAULT_PINNED_FILE = Path.home() / "Library" / "Application Support" / "EdgeDeck" / "pinned-workbenches.json"
DEFAULT_SSH_CONFIG = Path.home() / ".ssh" / "config"

RECOMMENDED_REPO_IDS = ("colab-gpu-monitor", "gpu-servers", "taskline-bridge")
RECOMMENDED_HARVIS_IDS = ("agent-quotas", "mesh-port-hub", "mac-health-doctor", "wemediabot")

# Generic loopback web workbenches probed only if actively listening on 127.0.0.1.
# Tuple: (port, target_suffix, probe_path, preferred_title, sf_symbol, preferred_width)
LOCAL_WEB_WORKBENCH_PROBES: tuple[tuple[int, str, str, str | None, str, int], ...] = (
    (3847, "/#overview", "/", "WeMediaBot", "paperplane", 920),
    (5678, "", "/", "n8n", "arrow.triangle.branch", 960),
    (7860, "", "/", None, "sparkles", 960),
    (8188, "", "/", None, "wand.and.stars", 980),
    (8888, "", "/", None, "book.pages", 960),
)
STANDALONE_HTML_CANDIDATE_NAMES = ("素材工作台.html", "project-media-workbench.html", "media-workbench.html")
HTML_TITLE_RE = re.compile(r"<title[^>]*>(.*?)</title>", re.IGNORECASE | re.DOTALL)
WORKBENCH_SNAPSHOT_RE = re.compile(
    r'<script\s+id=["\']workbench-snapshot["\']\s+type=["\']application/json["\']\s*>(.*?)</script>',
    re.IGNORECASE | re.DOTALL,
)
VALID_DOCK_SIDES = ("left", "right", "top")

SKIP_NAMES = {".DS_Store", "__pycache__", "cache", "last-run.log"}
SKIP_SUFFIXES = {".pyc", ".pyo"}
SAFE_ID_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,79}$")
SAFE_ALIAS_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$")
IPV4_RE = re.compile(r"^\d{1,3}(?:\.\d{1,3}){3}$")
SSH_CMD_TARGET_RE = re.compile(r"\bssh\s+(?:-[^\s]+\s+)*([A-Za-z0-9][A-Za-z0-9._-]{0,63})\b")


def is_safe_id(ext_id: str) -> bool:
    return bool(SAFE_ID_RE.match(ext_id)) and ext_id not in (".", "..")


def read_manifest(ext_dir: Path) -> dict[str, Any] | None:
    manifest_path = ext_dir / "manifest.json"
    if not manifest_path.is_file() or manifest_path.is_symlink():
        return None
    try:
        data = json.loads(manifest_path.read_text(encoding="utf-8"))
    except (OSError, UnicodeDecodeError, json.JSONDecodeError):
        return None
    if not isinstance(data, dict):
        return None
    ext_id = str(data.get("id") or "").strip()
    if ext_id != ext_dir.name or not is_safe_id(ext_id):
        return None
    return data


def discover_sources(repo_dir: Path, harvis_dir: Path) -> dict[str, dict[str, Any]]:
    catalog: dict[str, dict[str, Any]] = {}
    for source_kind, root in (("harvisbar", harvis_dir), ("official", repo_dir)):
        if not root.is_dir():
            continue
        for child in sorted(root.iterdir(), key=lambda p: p.name):
            if child.name.startswith(".") or child.is_symlink() or not child.is_dir():
                continue
            manifest = read_manifest(child)
            if manifest is None:
                continue
            catalog[child.name] = {
                "id": child.name,
                "name": str(manifest.get("name") or child.name),
                "subtitle": str(manifest.get("subtitle") or ""),
                "source": source_kind,
                "path": child,
                "manifest": manifest,
            }
    return catalog


def validate_no_escaping_symlinks(src_root: Path) -> None:
    resolved_root = src_root.resolve()
    for dirpath, dirnames, filenames in os.walk(src_root, followlinks=False):
        dirnames[:] = [d for d in dirnames if d not in SKIP_NAMES]
        base = Path(dirpath)
        for entry in list(dirnames) + list(filenames):
            if entry in SKIP_NAMES or Path(entry).suffix in SKIP_SUFFIXES:
                continue
            full = base / entry
            if full.is_symlink():
                target = full.resolve()
                try:
                    target.relative_to(resolved_root)
                except ValueError as exc:
                    raise ValueError(f"Symlink escapes extension root: {full} -> {target}") from exc


def copy_extension_safely(src_root: Path, dest_root: Path, *, dry_run: bool = False) -> int:
    validate_no_escaping_symlinks(src_root)
    if dry_run:
        return sum(
            1
            for dp, dns, fns in os.walk(src_root, followlinks=False)
            for _ in [dns.__setitem__(slice(None), [d for d in dns if d not in SKIP_NAMES])]
            for fn in fns
            if fn not in SKIP_NAMES and Path(fn).suffix not in SKIP_SUFFIXES
        )

    # Preserve existing local config/servers.json if updating gpu-servers in place.
    preserved_servers_json: bytes | None = None
    existing_servers = dest_root / "config" / "servers.json"
    if dest_root.name == "gpu-servers" and existing_servers.is_file() and not existing_servers.is_symlink():
        preserved_servers_json = existing_servers.read_bytes()

    dest_root.parent.mkdir(parents=True, exist_ok=True)
    staging = dest_root.parent / f".{dest_root.name}.staging-{os.getpid()}"
    if staging.exists():
        shutil.rmtree(staging)
    copied = 0
    try:
        for dirpath, dirnames, filenames in os.walk(src_root, followlinks=False):
            dirnames[:] = [d for d in dirnames if d not in SKIP_NAMES]
            rel_dir = Path(dirpath).relative_to(src_root)
            out_dir = staging / rel_dir
            out_dir.mkdir(parents=True, exist_ok=True)
            for fn in filenames:
                if fn in SKIP_NAMES or Path(fn).suffix in SKIP_SUFFIXES:
                    continue
                src_file = Path(dirpath) / fn
                if src_file.is_symlink():
                    # Materialize only validated in-root symlinks as real files.
                    src_file = src_file.resolve()
                if not src_file.is_file():
                    continue
                dst_file = out_dir / fn
                shutil.copy2(src_file, dst_file)
                copied += 1

        if preserved_servers_json is not None:
            (staging / "config").mkdir(parents=True, exist_ok=True)
            restored = staging / "config" / "servers.json"
            restored.write_bytes(preserved_servers_json)
            os.chmod(restored, 0o600)

        if dest_root.exists():
            shutil.rmtree(dest_root)
        staging.rename(dest_root)
    finally:
        if staging.exists():
            shutil.rmtree(staging, ignore_errors=True)
    return copied


def parse_ssh_config_aliases(ssh_config_path: Path) -> list[str]:
    if not ssh_config_path.is_file():
        return []
    aliases: list[str] = []
    seen: set[str] = set()
    try:
        lines = ssh_config_path.read_text(encoding="utf-8", errors="ignore").splitlines()
    except OSError:
        return []
    for raw in lines:
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        parts = line.split()
        if len(parts) < 2 or parts[0].lower() != "host":
            continue
        for token in parts[1:]:
            if "*" in token or "?" in token or "!" in token:
                continue
            if IPV4_RE.match(token) or ":" in token or "." in token:
                continue
            if not SAFE_ALIAS_RE.match(token):
                continue
            if token not in seen:
                seen.add(token)
                aliases.append(token)
    return aliases


def discover_harvisbar_ssh_hints(harvis_dir: Path) -> tuple[list[tuple[str, str]], set[str]]:
    """Inspect local HarvisBar extensions read-only for SSH alias hints & dashboard prefixes."""
    ssh_entries: list[tuple[str, str]] = []
    dashboard_prefixes: set[str] = set()
    if not harvis_dir.is_dir():
        return ssh_entries, dashboard_prefixes
    for child in sorted(harvis_dir.iterdir(), key=lambda p: p.name):
        if not child.is_dir() or child.is_symlink():
            continue
        manifest = read_manifest(child)
        if manifest is None:
            continue
        if child.name.endswith("-dashboard"):
            prefix = child.name[: -len("-dashboard")].strip().lower()
            if prefix:
                dashboard_prefixes.add(prefix)
        if child.name.endswith("-ssh"):
            label = str(manifest.get("name") or child.name[: -len("-ssh")]).strip()
            for cmd_file in sorted(child.glob("*.command")):
                try:
                    text = cmd_file.read_text(encoding="utf-8", errors="ignore")
                except OSError:
                    continue
                m = SSH_CMD_TARGET_RE.search(text)
                if m:
                    alias = m.group(1).strip()
                    if SAFE_ALIAS_RE.match(alias):
                        ssh_entries.append((alias, label))
                        break
    return ssh_entries, dashboard_prefixes


def infer_role_and_tags(alias: str, display_name: str) -> tuple[str, list[str]]:
    lower = f"{alias} {display_name}".lower()
    if any(k in lower for k in ("4090", "3090", "5090", "a100", "h100", "gpu", "cuda", "train")):
        tags = ["GPU"]
        if "4090" in lower:
            tags.append("RTX 4090")
        if alias.endswith("-ts"):
            tags.append("Tailscale")
        return "gpu", tags
    tags = ["Compute"]
    if "mini" in lower:
        tags = ["macOS", "Build"]
    elif alias.endswith("-ts"):
        tags.append("Tailscale")
    return "compute", tags


def build_local_gpu_servers_config(
    *,
    ssh_config_path: Path,
    harvis_dir: Path,
    explicit_hosts: list[str] | None = None,
) -> dict[str, Any]:
    ssh_aliases = parse_ssh_config_aliases(ssh_config_path)
    alias_set = set(ssh_aliases)
    servers: list[dict[str, Any]] = []
    added: set[str] = set()

    def add_server(alias: str, display_name: str | None = None, enabled: bool = True) -> None:
        if not SAFE_ALIAS_RE.match(alias) or alias in added:
            return
        name = display_name or alias
        role, tags = infer_role_and_tags(alias, name)
        servers.append({
            "id": alias,
            "name": name,
            "sshAlias": alias,
            "role": role,
            "tags": tags,
            "enabled": enabled,
        })
        added.add(alias)

    if explicit_hosts:
        for host in explicit_hosts:
            add_server(host.strip())
    else:
        # 1. Primary SSH targets from local HarvisBar *-ssh extensions (read-only)
        harvis_ssh, dash_prefixes = discover_harvisbar_ssh_hints(harvis_dir)
        for alias, label in harvis_ssh:
            if not alias_set or alias in alias_set:
                add_server(alias, display_name=label, enabled=True)

        # 2. Primary GPU aliases in ~/.ssh/config
        for alias in ssh_aliases:
            if any(k in alias.lower() for k in ("4090", "gpu", "a100", "h100", "cuda")):
                add_server(alias, enabled=True)

        # 3. Local mini / workstation alias if present
        for alias in ssh_aliases:
            if alias.lower() == "mini":
                add_server(alias, display_name="Mac mini", enabled=True)

        # 4. Dashboard-matched Tailscale/primary aliases (e.g. <prefix>-ts)
        for prefix in sorted(dash_prefixes):
            for candidate in (f"{prefix}-ts", prefix):
                if candidate in alias_set:
                    add_server(candidate, enabled=True)
                    break

        # 5. Fallback if user has no HarvisBar hints: pick first few safe SSH aliases
        if not servers:
            for alias in ssh_aliases[:4]:
                add_server(alias, enabled=True)

    return {
        "version": 1,
        "cacheTtlSeconds": 60,
        "connectTimeoutSeconds": 2,
        "servers": servers,
    }


def write_local_gpu_servers_config(
    dest_dir: Path,
    payload: dict[str, Any],
    *,
    dry_run: bool = False,
) -> Path:
    resolved_dest = dest_dir.resolve()
    resolved_repo = REPO_ROOT.resolve()
    try:
        resolved_dest.relative_to(resolved_repo)
        raise RuntimeError("Refusing to write personal servers.json inside the git repository!")
    except ValueError:
        pass

    target = dest_dir / "gpu-servers" / "config" / "servers.json"
    if dry_run:
        return target
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    os.chmod(target, 0o600)
    return target


def iso8601_utc_now() -> str:
    """ISO-8601 UTC timestamp matching Swift JSONDecoder.dateDecodingStrategy = .iso8601."""
    return dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def clean_pin_title(raw: str, fallback: str) -> str:
    cleaned = "".join(ch for ch in html.unescape(raw) if ord(ch) >= 32 and ord(ch) != 127)
    cleaned = re.sub(r"\s+", " ", cleaned).strip()
    if not cleaned:
        cleaned = fallback
    return cleaned[:80]


def clamp_preferred_width(width: int | float) -> int:
    return int(min(max(round(width), 420), 1200))


def is_local_or_lan_host(host: str) -> bool:
    h = host.strip().lower().strip("[]")
    if h in ("localhost", "::1", "0:0:0:0:0:0:0:1") or h.endswith(".localhost") or h.endswith(".local"):
        return True
    if IPV4_RE.match(h):
        octets = [int(p) for p in h.split(".")]
        if all(0 <= o <= 255 for o in octets):
            if octets[0] in (127, 10, 100):
                return True
            if octets[0] == 192 and octets[1] == 168:
                return True
            if octets[0] == 172 and 16 <= octets[1] <= 31:
                return True
    return False


def make_pinned_web_item(
    url_string: str,
    title: str,
    *,
    side: str = "left",
    icon_symbol: str = "globe",
    preferred_width: int = 860,
    created_at: str | None = None,
) -> dict[str, Any]:
    parsed = urllib.parse.urlsplit(url_string.strip())
    scheme = parsed.scheme.lower()
    host = parsed.hostname or ""
    if scheme not in ("https", "http") or not host:
        raise ValueError(f"Invalid workbench URL: {url_string}")
    if scheme == "http" and not is_local_or_lan_host(host):
        raise ValueError(f"Plain HTTP restricted to localhost/LAN: {url_string}")
    port_suffix = f":{parsed.port}" if parsed.port else ""
    fmt_host = f"[{host}]" if ":" in host else host
    favicon = f"{scheme}://{fmt_host}{port_suffix}/favicon.ico"
    canonical_target = url_string.strip()
    item_id = str(uuid.uuid5(uuid.NAMESPACE_URL, f"edgedeck:{side}:webURL:{canonical_target}")).upper()
    return {
        "createdAt": created_at or iso8601_utc_now(),
        "faviconURLString": favicon,
        "iconSymbol": icon_symbol,
        "id": item_id,
        "kind": "webURL",
        "preferredWidth": clamp_preferred_width(preferred_width),
        "side": side,
        "target": canonical_target,
        "title": clean_pin_title(title, f"{fmt_host}{port_suffix}"),
    }


def make_pinned_local_html_item(
    html_path: Path,
    title: str,
    *,
    side: str = "left",
    icon_symbol: str = "doc.richtext",
    preferred_width: int = 900,
    created_at: str | None = None,
) -> dict[str, Any]:
    resolved = html_path.expanduser().resolve()
    if not resolved.is_file():
        raise FileNotFoundError(f"HTML file does not exist: {resolved}")
    target = str(resolved)
    item_id = str(uuid.uuid5(uuid.NAMESPACE_URL, f"edgedeck:{side}:localHTML:{target}")).upper()
    return {
        "createdAt": created_at or iso8601_utc_now(),
        "iconSymbol": icon_symbol,
        "id": item_id,
        "kind": "localHTML",
        "preferredWidth": clamp_preferred_width(preferred_width),
        "readAccessDirectory": str(resolved.parent),
        "side": side,
        "target": target,
        "title": clean_pin_title(title, resolved.stem),
    }


def _probe_single_local_web_service(
    spec: tuple[int, str, str, str | None, str, int],
    *,
    connect_timeout: float = 0.5,
    http_timeout: float = 2.5,
) -> dict[str, Any] | None:
    port, target_suffix, probe_path, preferred_title, icon_symbol, preferred_width = spec
    try:
        with socket.create_connection(("127.0.0.1", port), timeout=connect_timeout):
            pass
    except OSError:
        return None

    probe_url = f"http://127.0.0.1:{port}{probe_path}"
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    req = urllib.request.Request(probe_url, headers={"User-Agent": "EdgeDeck-Discovery/1.0"})
    try:
        with opener.open(req, timeout=http_timeout) as resp:
            status = getattr(resp, "status", 200)
            if not (200 <= int(status) < 400):
                return None
            content_type = (resp.headers.get("Content-Type") or "").lower()
            body = resp.read(16384).decode("utf-8", errors="ignore")
    except (urllib.error.URLError, TimeoutError, OSError):
        return None

    if "html" not in content_type and "<html" not in body.lower() and "<!doctype" not in body.lower():
        return None

    title = preferred_title
    if not title:
        match = HTML_TITLE_RE.search(body)
        title = match.group(1) if match else f"127.0.0.1:{port}"
    target = f"http://127.0.0.1:{port}{target_suffix}"
    return {
        "target": target,
        "title": clean_pin_title(title, f"127.0.0.1:{port}"),
        "iconSymbol": icon_symbol,
        "preferredWidth": preferred_width,
    }


def discover_listening_local_web_workbenches(
    *,
    side: str = "left",
    timeout: float = 2.5,
) -> list[dict[str, Any]]:
    discovered: list[dict[str, Any]] = []
    with ThreadPoolExecutor(max_workers=len(LOCAL_WEB_WORKBENCH_PROBES)) as pool:
        results = list(
            pool.map(lambda s: _probe_single_local_web_service(s, http_timeout=timeout), LOCAL_WEB_WORKBENCH_PROBES)
        )
    for hit in results:
        if hit:
            discovered.append(
                make_pinned_web_item(
                    hit["target"],
                    hit["title"],
                    side=side,
                    icon_symbol=hit["iconSymbol"],
                    preferred_width=hit["preferredWidth"],
                )
            )
    return discovered


def _inspect_standalone_workbench_html(html_file: Path) -> tuple[bool, int]:
    """Verify an HTML file embeds a standalone JSON snapshot and return (is_standalone, item_count)."""
    try:
        text = html_file.read_text(encoding="utf-8", errors="ignore")
    except OSError:
        return False, 0
    match = WORKBENCH_SNAPSHOT_RE.search(text)
    if not match:
        return False, 0
    try:
        data = json.loads(match.group(1))
    except json.JSONDecodeError:
        return False, 0
    if not isinstance(data, dict) or not isinstance(data.get("items"), list):
        return False, 0
    return True, len(data["items"])


def discover_standalone_html_workbenches(
    harvis_dir: Path,
    *,
    side: str = "left",
    max_project_workbenches: int = 4,
    include_repo_website: bool = True,
) -> list[dict[str, Any]]:
    items: list[dict[str, Any]] = []
    seen_targets: set[str] = set()

    if include_repo_website:
        repo_site = (REPO_ROOT / "website" / "index.html").resolve()
        if repo_site.is_file():
            items.append(
                make_pinned_local_html_item(
                    repo_site,
                    "EdgeDeck 主页",
                    side=side,
                    icon_symbol="sparkles",
                    preferred_width=900,
                )
            )
            seen_targets.add(str(repo_site))

    if max_project_workbenches <= 0 or not harvis_dir.is_dir():
        return items

    candidates: list[tuple[int, str, Path]] = []
    for child in sorted(harvis_dir.iterdir(), key=lambda p: p.name):
        if not child.is_dir() or child.is_symlink() or not child.name.startswith("project-media-"):
            continue
        meta_file = child / ".project-media-workbench.json"
        manifest = read_manifest(child)
        if not meta_file.is_file() or manifest is None:
            continue
        try:
            meta = json.loads(meta_file.read_text(encoding="utf-8"))
        except (OSError, UnicodeDecodeError, json.JSONDecodeError):
            continue
        project_raw = str(meta.get("project") or "").strip()
        if not project_raw:
            continue
        project_dir = Path(project_raw).expanduser()
        if not project_dir.is_dir():
            continue
        resolved_project = project_dir.resolve()
        display_name = str(manifest.get("name") or resolved_project.name).strip()

        for filename in STANDALONE_HTML_CANDIDATE_NAMES:
            candidate_html = resolved_project / filename
            if not candidate_html.is_file():
                continue
            resolved_html = candidate_html.resolve()
            try:
                resolved_html.relative_to(resolved_project)
            except ValueError:
                continue
            is_standalone, item_count = _inspect_standalone_workbench_html(resolved_html)
            if is_standalone and item_count > 0:
                candidates.append((item_count, display_name, resolved_html))
                break

    candidates.sort(key=lambda entry: (-entry[0], entry[1]))
    added_projects = 0
    for _count, display_name, html_path in candidates:
        target = str(html_path)
        if target in seen_targets:
            continue
        items.append(
            make_pinned_local_html_item(
                html_path,
                display_name,
                side=side,
                icon_symbol="photo.on.rectangle.angled",
                preferred_width=940,
            )
        )
        seen_targets.add(target)
        added_projects += 1
        if added_projects >= max_project_workbenches:
            break

    return items


def merge_pinned_workbenches(
    pinned_file: Path,
    new_items: list[dict[str, Any]],
    *,
    dry_run: bool = False,
) -> tuple[list[dict[str, Any]], int]:
    resolved_target = pinned_file.expanduser().resolve()
    resolved_repo = REPO_ROOT.resolve()
    try:
        resolved_target.relative_to(resolved_repo)
        raise RuntimeError("Refusing to write personal pinned-workbenches.json inside the git repository!")
    except ValueError:
        pass

    existing: list[dict[str, Any]] = []
    if pinned_file.is_file():
        raw = pinned_file.read_text(encoding="utf-8").strip()
        if raw:
            parsed = json.loads(raw)
            if not isinstance(parsed, list):
                raise ValueError(f"Expected JSON array in {pinned_file}")
            existing = [item for item in parsed if isinstance(item, dict)]

    existing_keys = {
        (str(item.get("kind") or ""), str(item.get("target") or ""), str(item.get("side") or "left"))
        for item in existing
    }
    merged = list(existing)
    added = 0
    for item in new_items:
        key = (str(item.get("kind") or ""), str(item.get("target") or ""), str(item.get("side") or "left"))
        if key in existing_keys:
            continue
        merged.append(item)
        existing_keys.add(key)
        added += 1

    if not dry_run:
        pinned_file.parent.mkdir(parents=True, exist_ok=True)
        serialized = json.dumps(merged, ensure_ascii=False, indent=2, sort_keys=True) + "\n"
        fd, tmp_name = tempfile.mkstemp(prefix=".pinned-workbenches-", suffix=".tmp", dir=str(pinned_file.parent))
        try:
            os.fchmod(fd, 0o600)
            with os.fdopen(fd, "w", encoding="utf-8") as fh:
                fh.write(serialized)
            os.replace(tmp_name, pinned_file)
            os.chmod(pinned_file, 0o600)
        except OSError:
            try:
                os.unlink(tmp_name)
            except OSError:
                pass
            raise

    return merged, added


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Stage official EdgeDeck and compatible HarvisBar extensions cleanly (never touches extensions-trust.json)."
    )
    parser.add_argument("--list", action="store_true", help="List available official and HarvisBar extensions.")
    parser.add_argument("--dry-run", action="store_true", help="Preview actions without copying or writing files.")
    parser.add_argument("--sync", nargs="+", metavar="ID", help="Sync specific extension IDs into EdgeDeck.")
    parser.add_argument(
        "--sync-recommended",
        action="store_true",
        help="Sync recommended extensions (colab-gpu-monitor, gpu-servers, taskline-bridge + available HarvisBar ops extensions).",
    )
    parser.add_argument(
        "--configure-local-gpu-servers",
        action="store_true",
        help="Generate local ~/Library/Application Support/EdgeDeck/Extensions/gpu-servers/config/servers.json from local ~/.ssh/config.",
    )
    parser.add_argument(
        "--pin-local-workbenches",
        action="store_true",
        help="Discover listening local HTTP workbenches and standalone local HTML workbenches, merging idempotently into pinned-workbenches.json.",
    )
    parser.add_argument("--pinned-file", default=str(DEFAULT_PINNED_FILE), help="Destination EdgeDeck pinned-workbenches.json path.")
    parser.add_argument("--side", default="left", choices=VALID_DOCK_SIDES, help="Dock side for --pin-local-workbenches (default: left).")
    parser.add_argument(
        "--max-html-workbenches",
        type=int,
        default=4,
        help="Max discovered standalone project HTML workbenches to pin (default: 4).",
    )
    parser.add_argument("--hosts", default="", help="Optional comma-separated SSH aliases for --configure-local-gpu-servers.")
    parser.add_argument("--harvis-dir", default=str(DEFAULT_HARVIS_DIR), help="Source HarvisBar Extensions directory (read-only).")
    parser.add_argument("--dest-dir", default=str(DEFAULT_DEST_DIR), help="Destination EdgeDeck Extensions directory.")
    args = parser.parse_args(argv)

    harvis_dir = Path(args.harvis_dir).expanduser()
    dest_dir = Path(args.dest_dir).expanduser()
    pinned_file = Path(args.pinned_file).expanduser()
    catalog = discover_sources(REPO_EXTENSIONS_DIR, harvis_dir)

    if args.list or not (args.sync or args.sync_recommended or args.configure_local_gpu_servers or args.pin_local_workbenches):
        print(f"Destination: {dest_dir}")
        print(f"{'ID':<28} {'SOURCE':<10} {'STAGED':<8} NAME")
        print("-" * 78)
        for ext_id, meta in sorted(catalog.items()):
            staged = "yes" if (dest_dir / ext_id / "manifest.json").is_file() else "no"
            print(f"{ext_id:<28} {meta['source']:<10} {staged:<8} {meta['name']}")
        return 0

    selected: list[str] = []
    if args.sync_recommended:
        for ext_id in RECOMMENDED_REPO_IDS + RECOMMENDED_HARVIS_IDS:
            if ext_id in catalog and ext_id not in selected:
                selected.append(ext_id)
    if args.sync:
        for ext_id in args.sync:
            if ext_id not in catalog:
                print(f"[error] Extension not found: {ext_id}", file=sys.stderr)
                return 2
            if ext_id not in selected:
                selected.append(ext_id)

    for ext_id in selected:
        meta = catalog[ext_id]
        dst = dest_dir / ext_id
        count = copy_extension_safely(meta["path"], dst, dry_run=args.dry_run)
        prefix = "[dry-run] Would stage" if args.dry_run else "[ok] Staged"
        print(f"{prefix} {ext_id} ({meta['source']}, {count} files) -> {dst}")

    if args.configure_local_gpu_servers:
        explicit = [h.strip() for h in args.hosts.split(",") if h.strip()] if args.hosts else None
        cfg_payload = build_local_gpu_servers_config(
            ssh_config_path=DEFAULT_SSH_CONFIG,
            harvis_dir=harvis_dir,
            explicit_hosts=explicit,
        )
        cfg_path = write_local_gpu_servers_config(dest_dir, cfg_payload, dry_run=args.dry_run)
        aliases = [s["sshAlias"] for s in cfg_payload["servers"]]
        prefix = "[dry-run] Would write" if args.dry_run else "[ok] Configured"
        print(f"{prefix} local gpu-servers config -> {cfg_path} (aliases: {', '.join(aliases) or 'none'})")

    if args.pin_local_workbenches:
        web_items = discover_listening_local_web_workbenches(side=args.side)
        html_items = discover_standalone_html_workbenches(
            harvis_dir,
            side=args.side,
            max_project_workbenches=max(0, args.max_html_workbenches),
            include_repo_website=True,
        )
        discovered = web_items + html_items
        merged, added = merge_pinned_workbenches(pinned_file, discovered, dry_run=args.dry_run)
        prefix = "[dry-run] Would merge" if args.dry_run else "[ok] Pinned"
        print(f"{prefix} {added} new workbench(es) ({len(merged)} total) -> {pinned_file}")
        for item in merged:
            print(f"  - [{item['kind']}] {item['title']} -> {item['target']}")

    if not args.dry_run and (selected or args.configure_local_gpu_servers or args.pin_local_workbenches):
        print("\n[security] extensions-trust.json was NOT modified.")
        if selected:
            print("[next] Open EdgeDeck, verify each extension's SHA-256 fingerprint, and click '信任并启用'.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
