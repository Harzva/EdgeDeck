#!/usr/bin/env python3
"""EdgeDeck Registry Protocol v1 plugin packager, signing payload builder, and index tool."""
from __future__ import annotations

import sys

sys.dont_write_bytecode = True

import argparse
import datetime
import hashlib
import json
import os
import re
import tempfile
import urllib.parse
import zipfile
from pathlib import Path

MAX_ARCHIVE_BYTES = 10_485_760  # 10 MB
MAX_ARCHIVE_FILES = 128
MAX_INDEX_BYTES = 524_288  # 512 KB
FIXED_ZIP_TIME = (2025, 1, 1, 0, 0, 0)

SAFE_ID_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,79}$")
SEMVER_RE = re.compile(r"^[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?$")
HEX64_RE = re.compile(r"^[0-9a-fA-F]{64}$")
ED25519_PUB_RE = re.compile(r"^ed25519:[A-Za-z0-9+/=]{43,44}$")
ED25519_SIG_RE = re.compile(r"^ed25519:[A-Za-z0-9+/=]{86,88}$")
RFC3339_RE = re.compile(r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:Z|[+-]\d{2}:\d{2})$")

VALID_PLATFORMS = ("any", "darwin-universal", "darwin-arm64", "darwin-x86_64")
VALID_CHANNELS = ("stable", "beta", "canary")
SKIP_DIRS = {"__pycache__", "tests", ".git", ".pytest_cache", "node_modules", ".venv"}


def utc_now_iso() -> str:
    return datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def is_https_url(value: str) -> bool:
    if not isinstance(value, str) or not value.strip():
        return False
    parsed = urllib.parse.urlparse(value.strip())
    return parsed.scheme.lower() == "https" and bool(parsed.netloc)


def parse_bool(value: str) -> bool:
    lowered = value.strip().lower()
    if lowered in ("true", "1", "yes"):
        return True
    if lowered in ("false", "0", "no"):
        return False
    raise argparse.ArgumentTypeError(f"Expected true/false, got: {value!r}")


def should_skip_file(name: str) -> bool:
    return name == ".DS_Store" or name.startswith("._") or name.endswith(".pyc") or name.endswith(".pyo")


def collect_plugin_files(plugin_dir: Path) -> list[tuple[str, Path, int]]:
    entries: list[tuple[str, Path, int]] = []
    total_bytes = 0

    for root, dirnames, filenames in os.walk(plugin_dir, followlinks=False):
        root_path = Path(root)
        # Reject symlinks among subdirectories before pruning or descending.
        kept_dirs: list[str] = []
        for d in sorted(dirnames):
            if d in SKIP_DIRS:
                continue
            full_d = root_path / d
            if os.path.islink(full_d):
                raise ValueError(f"Symlink rejected in plugin directory: {full_d.relative_to(plugin_dir)}")
            kept_dirs.append(d)
        dirnames[:] = kept_dirs

        for fname in sorted(filenames):
            if should_skip_file(fname):
                continue
            full_f = root_path / fname
            rel = full_f.relative_to(plugin_dir).as_posix()
            if os.path.islink(full_f):
                raise ValueError(f"Symlink rejected in plugin directory: {rel}")
            if rel.startswith("/") or ".." in rel.split("/"):
                raise ValueError(f"Unsafe relative path rejected: {rel}")
            st = os.lstat(full_f)
            if not os.path.isfile(full_f):
                raise ValueError(f"Unsupported non-regular file rejected: {rel}")
            total_bytes += st.st_size
            if total_bytes > MAX_ARCHIVE_BYTES:
                raise ValueError(f"Uncompressed size exceeds {MAX_ARCHIVE_BYTES} bytes ({total_bytes})")
            mode = 0o100755 if (st.st_mode & 0o111) else 0o100644
            entries.append((rel, full_f, mode))
            if len(entries) > MAX_ARCHIVE_FILES:
                raise ValueError(f"File count exceeds {MAX_ARCHIVE_FILES} ({len(entries)})")

    entries.sort(key=lambda item: item[0])
    return entries


def cmd_pack(args: argparse.Namespace) -> int:
    plugin_dir = Path(args.plugin_dir).resolve()
    if not plugin_dir.is_dir():
        raise ValueError(f"Plugin directory not found: {plugin_dir}")

    manifest_path = plugin_dir / "manifest.json"
    if not manifest_path.is_file() or os.path.islink(manifest_path):
        raise ValueError(f"manifest.json missing or invalid in {plugin_dir}")

    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    if not isinstance(manifest, dict):
        raise ValueError("manifest.json must be a JSON object")

    plugin_id = manifest.get("id")
    if not isinstance(plugin_id, str) or not SAFE_ID_RE.match(plugin_id):
        raise ValueError(f"Invalid manifest id: {plugin_id!r}")
    if plugin_id != plugin_dir.name:
        raise ValueError(f"manifest.id ({plugin_id!r}) must match directory name ({plugin_dir.name!r})")

    version = manifest.get("version")
    if not isinstance(version, str) or not SEMVER_RE.match(version):
        raise ValueError(f"Invalid manifest SemVer version: {version!r}")

    actions = manifest.get("actions")
    if not isinstance(actions, list):
        raise ValueError("manifest.actions must be a list")

    entries = collect_plugin_files(plugin_dir)
    if not entries:
        raise ValueError("Plugin directory contains no packable files")

    out_path = Path(args.output).resolve()
    out_path.parent.mkdir(parents=True, exist_ok=True)

    tree_hasher = hashlib.sha256()
    with zipfile.ZipFile(out_path, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=9) as zf:
        for rel_path, full_path, posix_mode in entries:
            file_bytes = full_path.read_bytes()
            tree_hasher.update(rel_path.encode("utf-8"))
            tree_hasher.update(b"\x00")
            tree_hasher.update(file_bytes)
            tree_hasher.update(b"\x00")

            zinfo = zipfile.ZipInfo(filename=f"{plugin_id}/{rel_path}", date_time=FIXED_ZIP_TIME)
            zinfo.compress_type = zipfile.ZIP_DEFLATED
            zinfo.create_system = 3
            zinfo.external_attr = posix_mode << 16
            zf.writestr(zinfo, file_bytes)

    archive_bytes = out_path.read_bytes()
    archive_sha256 = hashlib.sha256(archive_bytes).hexdigest()
    tree_sha256 = tree_hasher.hexdigest()

    raw_tags = manifest.get("tags")
    tags = [str(t) for t in raw_tags] if isinstance(raw_tags, list) else []

    meta = {
        "id": plugin_id,
        "name": str(manifest.get("name") or plugin_id),
        "subtitle": str(
            manifest.get("subtitle")
            or manifest.get("description")
            or manifest.get("name")
            or plugin_id
        ),
        "version": version,
        "author": str(manifest.get("author") or "EdgeDeck Official"),
        "icon": str(manifest.get("icon") or "puzzlepiece.extension"),
        "category": str(manifest.get("category") or "workspace"),
        "tags": tags,
        "platform": args.platform,
        "archivePath": str(out_path),
        "sha256": archive_sha256,
        "treeSha256": tree_sha256,
        "sizeBytes": len(archive_bytes),
        "fileCount": len(entries),
    }

    encoded = json.dumps(meta, ensure_ascii=False, indent=2) + "\n"
    if args.meta_out:
        meta_path = Path(args.meta_out).resolve()
        meta_path.parent.mkdir(parents=True, exist_ok=True)
        meta_path.write_text(encoded, encoding="utf-8")

    sys.stdout.write(encoded)
    return 0


def cmd_signing_message(args: argparse.Namespace) -> int:
    tree_val = (args.tree_sha256 or "").strip().lower()
    payload = f"edgedeck-ext-v1\n{args.id}\n{args.version}\n{args.sha256.strip().lower()}\n{tree_val}"
    sys.stdout.buffer.write(payload.encode("utf-8"))
    return 0


def cmd_update_index(args: argparse.Namespace) -> int:
    if not is_https_url(args.download_url):
        raise ValueError(f"--download-url must be https://: {args.download_url!r}")
    mirrors = [m.strip() for m in (args.mirror or []) if m and m.strip()]
    for m in mirrors:
        if not is_https_url(m):
            raise ValueError(f"--mirror must be https://: {m!r}")
    if args.homepage and not is_https_url(args.homepage):
        raise ValueError(f"--homepage must be https://: {args.homepage!r}")
    if args.repository and not is_https_url(args.repository):
        raise ValueError(f"--repository must be https://: {args.repository!r}")

    meta = json.loads(Path(args.meta).read_text(encoding="utf-8"))
    plugin_id = meta["id"]
    platform = meta.get("platform") or "any"
    if platform not in VALID_PLATFORMS:
        raise ValueError(f"Invalid platform in metadata: {platform!r}")

    index_path = Path(args.index).resolve()
    now_iso = utc_now_iso()
    if index_path.is_file():
        index_doc = json.loads(index_path.read_text(encoding="utf-8"))
        if not isinstance(index_doc, dict):
            raise ValueError("Existing index must be a JSON object")
    else:
        index_doc = {
            "protocolVersion": 1,
            "registryId": args.registry_id,
            "name": args.registry_name,
            "generatedAt": now_iso,
            "items": [],
        }

    index_doc["protocolVersion"] = 1
    if not index_doc.get("registryId"):
        index_doc["registryId"] = args.registry_id
    if not index_doc.get("name"):
        index_doc["name"] = args.registry_name
    index_doc["generatedAt"] = now_iso
    if args.public_key and args.public_key.strip():
        index_doc["publicKey"] = args.public_key.strip()

    existing_items = index_doc.get("items")
    if not isinstance(existing_items, list):
        existing_items = []

    other_items = []
    previous_item = None
    for item in existing_items:
        if isinstance(item, dict) and item.get("id") == plugin_id:
            previous_item = item
        else:
            other_items.append(item)

    artifact: dict[str, object] = {
        "url": args.download_url.strip(),
        "format": "zip",
        "sizeBytes": int(meta["sizeBytes"]),
        "sha256": str(meta["sha256"]).lower(),
        "treeSha256": str(meta["treeSha256"]).lower(),
    }
    if mirrors:
        artifact["mirrors"] = mirrors
    if args.signature and args.signature.strip():
        artifact["signature"] = args.signature.strip()

    artifacts: dict[str, object] = {}
    if isinstance(previous_item, dict) and previous_item.get("version") == meta["version"]:
        prev_artifacts = previous_item.get("artifacts")
        if isinstance(prev_artifacts, dict):
            artifacts.update(prev_artifacts)
    artifacts[platform] = artifact

    entry: dict[str, object] = {
        "id": plugin_id,
        "name": meta["name"],
        "subtitle": meta.get("subtitle", ""),
        "version": meta["version"],
        "author": meta.get("author", "EdgeDeck Official"),
        "icon": meta.get("icon", "puzzlepiece.extension"),
        "category": meta.get("category", "workspace"),
        "tags": meta.get("tags", []),
        "isOfficial": args.is_official,
        "channel": args.channel,
        "updatedAt": now_iso,
        "downloadURL": args.download_url.strip(),
        "sha256": str(meta["sha256"]).lower(),
        "treeSha256": str(meta["treeSha256"]).lower(),
        "sizeBytes": int(meta["sizeBytes"]),
        "platforms": sorted(artifacts.keys()),
        "artifacts": artifacts,
    }
    if mirrors:
        entry["mirrors"] = mirrors
    if args.release_notes and args.release_notes.strip():
        entry["releaseNotes"] = args.release_notes.strip()
    if args.min_host_version and args.min_host_version.strip():
        entry["minHostVersion"] = args.min_host_version.strip()
    if args.homepage and args.homepage.strip():
        entry["homepage"] = args.homepage.strip()
    if args.repository and args.repository.strip():
        entry["repository"] = args.repository.strip()
    if args.license and args.license.strip():
        entry["license"] = args.license.strip()
    if args.signature and args.signature.strip():
        entry["signature"] = args.signature.strip()

    all_items = other_items + [entry]
    all_items.sort(key=lambda it: str(it.get("id", "")))
    index_doc["items"] = all_items

    raw_bytes = (json.dumps(index_doc, ensure_ascii=False, indent=2) + "\n").encode("utf-8")
    if len(raw_bytes) > MAX_INDEX_BYTES:
        raise ValueError(f"Index exceeds {MAX_INDEX_BYTES} bytes ({len(raw_bytes)} bytes)")

    index_path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(prefix=".index-", suffix=".tmp", dir=str(index_path.parent))
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(raw_bytes)
        os.replace(tmp_name, index_path)
    except Exception:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise

    summary = {"ok": True, "indexPath": str(index_path), "updatedId": plugin_id, "itemCount": len(all_items), "byteLength": len(raw_bytes)}
    sys.stdout.write(json.dumps(summary, ensure_ascii=False) + "\n")
    return 0


def validate_artifact_dict(art: object, ctx: str, errors: list[str]) -> None:
    if not isinstance(art, dict):
        errors.append(f"{ctx}: artifact must be an object")
        return
    if not is_https_url(art.get("url", "")):
        errors.append(f"{ctx}.url: must be https://")
    for idx, m in enumerate(art.get("mirrors", []) or []):
        if not is_https_url(m):
            errors.append(f"{ctx}.mirrors[{idx}]: must be https://")
    sha = art.get("sha256", "")
    if not isinstance(sha, str) or not HEX64_RE.match(sha):
        errors.append(f"{ctx}.sha256: must be 64-char hex")
    tree_sha = art.get("treeSha256")
    if tree_sha is not None and (not isinstance(tree_sha, str) or not HEX64_RE.match(tree_sha)):
        errors.append(f"{ctx}.treeSha256: must be 64-char hex")
    sig = art.get("signature")
    if sig is not None and (not isinstance(sig, str) or not ED25519_SIG_RE.match(sig)):
        errors.append(f"{ctx}.signature: invalid ed25519 signature format")
    size = art.get("sizeBytes")
    if size is not None and (not isinstance(size, int) or isinstance(size, bool) or size < 1 or size > MAX_ARCHIVE_BYTES):
        errors.append(f"{ctx}.sizeBytes: must be integer in [1, {MAX_ARCHIVE_BYTES}]")


def cmd_validate_index(args: argparse.Namespace) -> int:
    index_path = Path(args.path).resolve()
    raw = index_path.read_bytes()
    errors: list[str] = []
    if len(raw) > MAX_INDEX_BYTES:
        errors.append(f"Index size {len(raw)} exceeds {MAX_INDEX_BYTES} bytes")

    doc = json.loads(raw.decode("utf-8"))
    if not isinstance(doc, dict):
        errors.append("Root must be a JSON object")
    else:
        if doc.get("protocolVersion") != 1:
            errors.append(f"protocolVersion must be 1, got {doc.get('protocolVersion')!r}")
        reg_id = doc.get("registryId")
        if not isinstance(reg_id, str) or not SAFE_ID_RE.match(reg_id):
            errors.append(f"Invalid registryId: {reg_id!r}")
        if not isinstance(doc.get("name"), str) or not doc["name"].strip():
            errors.append("name must be a non-empty string")
        gen_at = doc.get("generatedAt")
        if not isinstance(gen_at, str) or not RFC3339_RE.match(gen_at):
            errors.append(f"generatedAt must be RFC3339 timestamp: {gen_at!r}")
        pub_key = doc.get("publicKey")
        if pub_key is not None and (not isinstance(pub_key, str) or not ED25519_PUB_RE.match(pub_key)):
            errors.append(f"Invalid publicKey format: {pub_key!r}")

        items = doc.get("items")
        if not isinstance(items, list):
            errors.append("items must be a list")
        else:
            seen_ids: set[str] = set()
            for idx, item in enumerate(items):
                ctx = f"items[{idx}]"
                if not isinstance(item, dict):
                    errors.append(f"{ctx}: must be an object")
                    continue
                item_id = item.get("id")
                if not isinstance(item_id, str) or not SAFE_ID_RE.match(item_id):
                    errors.append(f"{ctx}.id: invalid safe id {item_id!r}")
                elif item_id in seen_ids:
                    errors.append(f"{ctx}.id: duplicate id {item_id!r}")
                else:
                    seen_ids.add(item_id)
                ver = item.get("version")
                if not isinstance(ver, str) or not SEMVER_RE.match(ver):
                    errors.append(f"{ctx}.version: invalid SemVer {ver!r}")
                for url_field in ("downloadURL", "homepage", "repository"):
                    val = item.get(url_field)
                    if val is not None and not is_https_url(val):
                        errors.append(f"{ctx}.{url_field}: must be https://")
                for m_idx, m in enumerate(item.get("mirrors", []) or []):
                    if not is_https_url(m):
                        errors.append(f"{ctx}.mirrors[{m_idx}]: must be https://")
                for hex_field in ("sha256", "treeSha256"):
                    val = item.get(hex_field)
                    if val is not None and (not isinstance(val, str) or not HEX64_RE.match(val)):
                        errors.append(f"{ctx}.{hex_field}: must be 64-char hex")
                sig = item.get("signature")
                if sig is not None and (not isinstance(sig, str) or not ED25519_SIG_RE.match(sig)):
                    errors.append(f"{ctx}.signature: invalid ed25519 signature format")
                size = item.get("sizeBytes")
                if size is not None and (not isinstance(size, int) or isinstance(size, bool) or size < 1 or size > MAX_ARCHIVE_BYTES):
                    errors.append(f"{ctx}.sizeBytes: must be integer in [1, {MAX_ARCHIVE_BYTES}]")
                min_host = item.get("minHostVersion")
                if min_host is not None and (not isinstance(min_host, str) or not SEMVER_RE.match(min_host)):
                    errors.append(f"{ctx}.minHostVersion: invalid SemVer {min_host!r}")
                channel = item.get("channel")
                if channel is not None and channel not in VALID_CHANNELS:
                    errors.append(f"{ctx}.channel: invalid channel {channel!r}")
                for p in item.get("platforms", []) or []:
                    if p not in VALID_PLATFORMS:
                        errors.append(f"{ctx}.platforms: invalid platform {p!r}")
                artifacts = item.get("artifacts")
                has_non_empty_artifacts = False
                if artifacts is not None:
                    if not isinstance(artifacts, dict):
                        errors.append(f"{ctx}.artifacts: must be an object")
                    else:
                        has_non_empty_artifacts = len(artifacts) > 0
                        for plat_key, art in artifacts.items():
                            if plat_key not in VALID_PLATFORMS:
                                errors.append(f"{ctx}.artifacts: invalid platform key {plat_key!r}")
                            validate_artifact_dict(art, f"{ctx}.artifacts[{plat_key}]", errors)
                has_download_url = isinstance(item.get("downloadURL"), str) and bool(item["downloadURL"].strip())
                has_bundled = isinstance(item.get("bundledTemplateName"), str) and bool(item["bundledTemplateName"].strip())
                if not (has_download_url or has_non_empty_artifacts or has_bundled):
                    errors.append(f"{ctx}: must specify downloadURL, non-empty artifacts, or bundledTemplateName")

    if errors:
        for err in errors:
            sys.stderr.write(f"ERROR: {err}\n")
        return 1

    summary = {
        "ok": True,
        "registryId": doc.get("registryId"),
        "itemCount": len(doc.get("items", [])),
        "byteLength": len(raw),
    }
    sys.stdout.write(json.dumps(summary, ensure_ascii=False) + "\n")
    return 0


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="EdgeDeck Registry v1 plugin packager & index manager")
    sub = parser.add_subparsers(dest="command", required=True)

    p_pack = sub.add_parser("pack", help="Pack a plugin directory into a deterministic .edgedeckext")
    p_pack.add_argument("--plugin-dir", required=True)
    p_pack.add_argument("--output", required=True)
    p_pack.add_argument("--platform", default="any", choices=VALID_PLATFORMS)
    p_pack.add_argument("--meta-out", default=None)
    p_pack.set_defaults(func=cmd_pack)

    p_sign = sub.add_parser("signing-message", help="Emit canonical Ed25519 signing payload bytes")
    p_sign.add_argument("--id", required=True)
    p_sign.add_argument("--version", required=True)
    p_sign.add_argument("--sha256", required=True)
    p_sign.add_argument("--tree-sha256", default="")
    p_sign.set_defaults(func=cmd_signing_message)

    p_upd = sub.add_parser("update-index", help="Atomically upsert a single plugin entry in index.json")
    p_upd.add_argument("--index", required=True)
    p_upd.add_argument("--meta", required=True)
    p_upd.add_argument("--download-url", required=True)
    p_upd.add_argument("--mirror", action="append", default=[])
    p_upd.add_argument("--release-notes", default="")
    p_upd.add_argument("--channel", default="stable", choices=VALID_CHANNELS)
    p_upd.add_argument("--min-host-version", default="")
    p_upd.add_argument("--homepage", default="")
    p_upd.add_argument("--repository", default="")
    p_upd.add_argument("--license", default="")
    p_upd.add_argument("--signature", default="")
    p_upd.add_argument("--is-official", type=parse_bool, default=True)
    p_upd.add_argument("--registry-id", default="io.edgedeck.official")
    p_upd.add_argument("--registry-name", default="EdgeDeck Official")
    p_upd.add_argument("--public-key", default="")
    p_upd.set_defaults(func=cmd_update_index)

    p_val = sub.add_parser("validate-index", help="Validate a Registry v1 index.json file")
    p_val.add_argument("path")
    p_val.set_defaults(func=cmd_validate_index)
    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    try:
        return args.func(args)
    except Exception as exc:
        sys.stderr.write(f"ERROR: {exc}\n")
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
