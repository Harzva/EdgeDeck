#!/usr/bin/env python3
"""Unit tests for scripts/release-plugin-pack.py (EdgeDeck Registry Protocol v1)."""
from __future__ import annotations

import sys

sys.dont_write_bytecode = True

import hashlib
import json
import os
import stat
import subprocess
import tempfile
import unittest
import zipfile
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
SCRIPT_PATH = REPO_ROOT / "scripts" / "release-plugin-pack.py"
EXAMPLE_INDEX_PATH = REPO_ROOT / "docs" / "registry" / "index.example.json"


def run_cli(*args: str) -> subprocess.CompletedProcess[bytes]:
    env = os.environ.copy()
    env["PYTHONDONTWRITEBYTECODE"] = "1"
    return subprocess.run(
        [sys.executable, "-B", str(SCRIPT_PATH), *args],
        capture_output=True,
        env=env,
        check=False,
    )


def create_sample_plugin(
    root: Path,
    plugin_id: str = "demo-widget",
    version: str = "1.2.3",
    manifest_id_override: str | None = None,
) -> Path:
    plugin_dir = root / plugin_id
    plugin_dir.mkdir(parents=True, exist_ok=True)
    manifest = {
        "schemaVersion": 2,
        "id": manifest_id_override if manifest_id_override is not None else plugin_id,
        "name": f"Demo {plugin_id}",
        "subtitle": "Deterministic test plugin",
        "version": version,
        "author": "EdgeDeck Tests",
        "category": "workspace",
        "icon": "hammer",
        "tags": ["test", "v1"],
        "actions": [
            {
                "id": "status",
                "title": "Status",
                "path": "run.sh",
                "args": ["status"],
                "readOnly": True,
            }
        ],
    }
    (plugin_dir / "manifest.json").write_text(
        json.dumps(manifest, ensure_ascii=False, indent=2) + "\n",
        encoding="utf-8",
    )
    run_sh = plugin_dir / "run.sh"
    run_sh.write_text("#!/bin/sh\necho ok\n", encoding="utf-8")
    os.chmod(run_sh, 0o755)
    (plugin_dir / "sub").mkdir(exist_ok=True)
    (plugin_dir / "sub" / "data.txt").write_bytes(b"hello-world\n")
    return plugin_dir


def expected_tree_sha256(files: dict[str, bytes]) -> str:
    h = hashlib.sha256()
    for rel in sorted(files.keys()):
        h.update(rel.encode("utf-8"))
        h.update(b"\x00")
        h.update(files[rel])
        h.update(b"\x00")
    return h.hexdigest()


class ReleasePluginPackTests(unittest.TestCase):
    def test_pack_determinism_tree_sha256_permissions_and_exclusions(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            plugin_dir = create_sample_plugin(tmp_path)

            # Noise that MUST be excluded from archive and treeSha256
            (plugin_dir / ".DS_Store").write_bytes(b"junk")
            (plugin_dir / "._manifest.json").write_bytes(b"appledouble")
            (plugin_dir / "__pycache__").mkdir()
            (plugin_dir / "__pycache__" / "mod.cpython-312.pyc").write_bytes(b"\x00\x01")
            (plugin_dir / "tests").mkdir()
            (plugin_dir / "tests" / "test_demo.py").write_text("pass\n", encoding="utf-8")

            out1 = tmp_path / "out1.edgedeckext"
            out2 = tmp_path / "out2.edgedeckext"
            meta1_path = tmp_path / "meta1.json"

            r1 = run_cli(
                "pack",
                "--plugin-dir",
                str(plugin_dir),
                "--output",
                str(out1),
                "--platform",
                "any",
                "--meta-out",
                str(meta1_path),
            )
            self.assertEqual(r1.returncode, 0, r1.stderr.decode("utf-8", "replace"))

            r2 = run_cli(
                "pack",
                "--plugin-dir",
                str(plugin_dir),
                "--output",
                str(out2),
                "--platform",
                "any",
            )
            self.assertEqual(r2.returncode, 0, r2.stderr.decode("utf-8", "replace"))

            # Byte-for-byte deterministic ZIP output
            self.assertEqual(out1.read_bytes(), out2.read_bytes())

            meta1 = json.loads(meta1_path.read_text(encoding="utf-8"))
            self.assertEqual(meta1["id"], "demo-widget")
            self.assertEqual(meta1["version"], "1.2.3")
            self.assertEqual(meta1["fileCount"], 3)
            self.assertEqual(meta1["sha256"], hashlib.sha256(out1.read_bytes()).hexdigest())

            # Verify exact Rust/Swift treeSha256 formula
            expected_files = {
                "manifest.json": (plugin_dir / "manifest.json").read_bytes(),
                "run.sh": (plugin_dir / "run.sh").read_bytes(),
                "sub/data.txt": (plugin_dir / "sub" / "data.txt").read_bytes(),
            }
            self.assertEqual(meta1["treeSha256"], expected_tree_sha256(expected_files))

            # Verify ZIP entries, fixed timestamp, and POSIX mode bits
            with zipfile.ZipFile(out1, "r") as zf:
                names = zf.namelist()
                self.assertEqual(
                    names,
                    [
                        "demo-widget/manifest.json",
                        "demo-widget/run.sh",
                        "demo-widget/sub/data.txt",
                    ],
                )
                run_info = zf.getinfo("demo-widget/run.sh")
                self.assertEqual(run_info.date_time, (2025, 1, 1, 0, 0, 0))
                self.assertEqual(stat.S_IMODE(run_info.external_attr >> 16), 0o755)
                manifest_info = zf.getinfo("demo-widget/manifest.json")
                self.assertEqual(stat.S_IMODE(manifest_info.external_attr >> 16), 0o644)

    def test_pack_rejects_symlinks_id_mismatch_invalid_semver_and_file_limit(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)

            # 1. Symlink rejection
            sym_dir = create_sample_plugin(tmp_path / "case1", plugin_id="sym-plugin")
            os.symlink("/etc/hosts", sym_dir / "escape.link")
            r_sym = run_cli("pack", "--plugin-dir", str(sym_dir), "--output", str(tmp_path / "sym.edgedeckext"))
            self.assertNotEqual(r_sym.returncode, 0)
            self.assertIn(b"Symlink", r_sym.stderr)

            # 2. manifest.id != directory name rejection
            mismatch_dir = create_sample_plugin(
                tmp_path / "case2",
                plugin_id="dir-name",
                manifest_id_override="other-id",
            )
            r_mis = run_cli("pack", "--plugin-dir", str(mismatch_dir), "--output", str(tmp_path / "mis.edgedeckext"))
            self.assertNotEqual(r_mis.returncode, 0)

            # 3. Invalid SemVer rejection
            badver_dir = create_sample_plugin(tmp_path / "case3", plugin_id="bad-ver", version="v1.0")
            r_ver = run_cli("pack", "--plugin-dir", str(badver_dir), "--output", str(tmp_path / "ver.edgedeckext"))
            self.assertNotEqual(r_ver.returncode, 0)

            # 4. > 128 files rejection
            many_dir = create_sample_plugin(tmp_path / "case4", plugin_id="too-many")
            for i in range(130):
                (many_dir / f"f{i:03d}.txt").write_bytes(b"x")
            r_many = run_cli("pack", "--plugin-dir", str(many_dir), "--output", str(tmp_path / "many.edgedeckext"))
            self.assertNotEqual(r_many.returncode, 0)

    def test_signing_message_canonical_bytes_no_trailing_newline(self) -> None:
        sha_upper = "A" * 64
        tree_upper = "B" * 64
        r_with_tree = run_cli(
            "signing-message",
            "--id",
            "context-press",
            "--version",
            "1.0.0",
            "--sha256",
            sha_upper,
            "--tree-sha256",
            tree_upper,
        )
        self.assertEqual(r_with_tree.returncode, 0)
        expected_with = f"edgedeck-ext-v1\ncontext-press\n1.0.0\n{'a' * 64}\n{'b' * 64}".encode("utf-8")
        self.assertEqual(r_with_tree.stdout, expected_with)
        self.assertFalse(r_with_tree.stdout.endswith(b"\n"))

        r_no_tree = run_cli(
            "signing-message",
            "--id",
            "system-controls",
            "--version",
            "1.0.0",
            "--sha256",
            sha_upper,
        )
        self.assertEqual(r_no_tree.returncode, 0)
        expected_no = f"edgedeck-ext-v1\nsystem-controls\n1.0.0\n{'a' * 64}\n".encode("utf-8")
        self.assertEqual(r_no_tree.stdout, expected_no)

    def test_update_index_incremental_merge_and_validate_index(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            p1 = create_sample_plugin(tmp_path, plugin_id="zeta-tool", version="1.0.0")
            p2 = create_sample_plugin(tmp_path, plugin_id="alpha-tool", version="2.0.0")

            m1 = tmp_path / "m1.json"
            m2 = tmp_path / "m2.json"
            self.assertEqual(
                run_cli("pack", "--plugin-dir", str(p1), "--output", str(tmp_path / "z.edgedeckext"), "--platform", "any", "--meta-out", str(m1)).returncode,
                0,
            )
            self.assertEqual(
                run_cli("pack", "--plugin-dir", str(p2), "--output", str(tmp_path / "a.edgedeckext"), "--platform", "darwin-universal", "--meta-out", str(m2)).returncode,
                0,
            )

            idx_path = tmp_path / "index.json"
            pub_key = "ed25519:" + ("A" * 43) + "="
            sig = "ed25519:" + ("B" * 86) + "=="

            u1 = run_cli(
                "update-index",
                "--index",
                str(idx_path),
                "--meta",
                str(m1),
                "--download-url",
                "https://github.com/Harzva/EdgeDeck/releases/download/ext/zeta-tool@1.0.0/zeta-tool-1.0.0.edgedeckext",
                "--mirror",
                "https://cdn.example.com/zeta-tool-1.0.0.edgedeckext",
                "--release-notes",
                "First release",
                "--channel",
                "stable",
                "--min-host-version",
                "0.3.0",
                "--repository",
                "https://github.com/Harzva/EdgeDeck",
                "--signature",
                sig,
                "--is-official",
                "true",
                "--registry-id",
                "io.edgedeck.official",
                "--registry-name",
                "EdgeDeck Official",
                "--public-key",
                pub_key,
            )
            self.assertEqual(u1.returncode, 0, u1.stderr.decode("utf-8", "replace"))
            first_zeta = json.loads(idx_path.read_text(encoding="utf-8"))["items"][0]

            # Incremental update for alpha-tool must preserve zeta-tool untouched & sort by id
            u2 = run_cli(
                "update-index",
                "--index",
                str(idx_path),
                "--meta",
                str(m2),
                "--download-url",
                "https://github.com/Harzva/EdgeDeck/releases/download/ext/alpha-tool@2.0.0/alpha-tool-2.0.0.edgedeckext",
                "--channel",
                "beta",
                "--min-host-version",
                "0.4.0",
                "--is-official",
                "true",
            )
            self.assertEqual(u2.returncode, 0, u2.stderr.decode("utf-8", "replace"))

            doc = json.loads(idx_path.read_text(encoding="utf-8"))
            self.assertEqual([it["id"] for it in doc["items"]], ["alpha-tool", "zeta-tool"])
            self.assertEqual(doc["items"][1], first_zeta)
            self.assertEqual(doc["publicKey"], pub_key)

            # Validate generated index
            v_ok = run_cli("validate-index", str(idx_path))
            self.assertEqual(v_ok.returncode, 0, v_ok.stderr.decode("utf-8", "replace"))

            # Reject insecure http:// URL in update-index
            u_bad = run_cli(
                "update-index",
                "--index",
                str(idx_path),
                "--meta",
                str(m1),
                "--download-url",
                "http://insecure.example.com/zeta.edgedeckext",
            )
            self.assertNotEqual(u_bad.returncode, 0)

    def test_validate_example_index_and_reject_malformed_feeds(self) -> None:
        v_ex = run_cli("validate-index", str(EXAMPLE_INDEX_PATH))
        self.assertEqual(v_ex.returncode, 0, v_ex.stderr.decode("utf-8", "replace"))

        with tempfile.TemporaryDirectory() as tmp:
            bad_path = Path(tmp) / "bad.json"
            example = json.loads(EXAMPLE_INDEX_PATH.read_text(encoding="utf-8"))

            # Unsupported protocolVersion
            bad_v2 = dict(example, protocolVersion=2)
            bad_path.write_text(json.dumps(bad_v2), encoding="utf-8")
            self.assertNotEqual(run_cli("validate-index", str(bad_path)).returncode, 0)

            # Duplicate item IDs
            bad_dup = dict(example, items=[example["items"][0], example["items"][0]])
            bad_path.write_text(json.dumps(bad_dup), encoding="utf-8")
            self.assertNotEqual(run_cli("validate-index", str(bad_path)).returncode, 0)

            # Non-HTTPS mirror URL
            bad_http = json.loads(EXAMPLE_INDEX_PATH.read_text(encoding="utf-8"))
            bad_http["items"][0]["artifacts"]["darwin-universal"]["mirrors"] = ["http://cdn.example.com/a.edgedeckext"]
            bad_path.write_text(json.dumps(bad_http), encoding="utf-8")
            self.assertNotEqual(run_cli("validate-index", str(bad_path)).returncode, 0)


if __name__ == "__main__":
    unittest.main()
