#!/usr/bin/env python3
"""Unit tests for EdgeDeck official html-workbench-radar extension."""

from __future__ import annotations

import importlib.util
import json
import os
import stat
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest import mock
from urllib.parse import parse_qs, urlparse

EXT_ROOT = Path(__file__).resolve().parent.parent
SCRIPT_PATH = EXT_ROOT / "radar.py"
MANIFEST_PATH = EXT_ROOT / "manifest.json"
WORKBENCH_PATH = EXT_ROOT / "workbench" / "index.html"


def _load_module():
    spec = importlib.util.spec_from_file_location("edgedeck_html_workbench_radar", SCRIPT_PATH)
    assert spec is not None and spec.loader is not None
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


radar = _load_module()


class TestManifestAndSecurity(unittest.TestCase):
    def test_manifest_v2_and_closed_primitives(self) -> None:
        manifest = json.loads(MANIFEST_PATH.read_text(encoding="utf-8"))
        self.assertEqual(manifest["schemaVersion"], 2)
        self.assertEqual(manifest["id"], "html-workbench-radar")
        self.assertEqual(manifest["order"], 18)
        self.assertEqual(manifest["icon"], "doc.text.magnifyingglass")
        self.assertEqual(manifest["pinTo"], ["drawer"])
        self.assertEqual(manifest["statusAction"], "status")
        self.assertTrue(manifest["hasWorkbench"])
        self.assertEqual(manifest["quickActionIDs"], ["status"])

        allowed_types = {"boolean", "number", "enum", "multiSelect", "string"}
        keys = set()
        for field in manifest["configSchema"]:
            self.assertIn(field["type"], allowed_types)
            self.assertIn("defaultValue", field)
            keys.add(field["key"])
        self.assertEqual(
            keys,
            {
                "scanDirectories",
                "filenameKeywords",
                "titleKeywords",
                "maxDepth",
                "maxResults",
                "includeIndexHTML",
            },
        )

        action_ids = {a["id"] for a in manifest["actions"]}
        self.assertEqual(action_ids, {"status", "open-external", "pin-to-edgedeck"})

    def test_executable_csp_and_zero_tcc_audit(self) -> None:
        self.assertTrue(bool(SCRIPT_PATH.stat().st_mode & stat.S_IXUSR))
        html_src = WORKBENCH_PATH.read_text(encoding="utf-8")
        self.assertIn("default-src 'none'", html_src)
        self.assertIn("style-src 'unsafe-inline'", html_src)
        self.assertIn("script-src 'unsafe-inline'", html_src)
        self.assertIn("[hidden] { display: none !important; }", html_src)
        self.assertIn("window.edgedeck", html_src)
        self.assertIn("外部浏览器打开", html_src)
        self.assertIn("钉入左侧甲板", html_src)

        py_src = SCRIPT_PATH.read_text(encoding="utf-8")
        for forbidden in ("osascript", "System Events", "sudo", "shell=True"):
            self.assertNotIn(forbidden, py_src)

    def test_empty_scan_directories_never_scans_tcc_folders(self) -> None:
        active, skipped = radar.resolve_scan_directories("")
        all_checked = active + skipped
        for path_str in all_checked:
            low = path_str.lower()
            self.assertNotIn("/desktop", low)
            self.assertNotIn("/documents", low)
            self.assertNotIn("/downloads", low)


class TestRadarDiscovery(unittest.TestCase):
    def test_index_main_and_custom_keywords_with_match_evidence(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            # 1. index.html matching both filename and title
            (root / "proj-alpha").mkdir()
            (root / "proj-alpha" / "index.html").write_text(
                "<!doctype html><html><head><title>素材工作台 &amp; 预览</title></head><body></body></html>",
                encoding="utf-8",
            )
            # 2. main.html matching filename only
            (root / "proj-beta").mkdir()
            (root / "proj-beta" / "main.html").write_text(
                "<html><head><title>Plain App</title></head></html>",
                encoding="utf-8",
            )
            # 3. custom filename matching title keyword only
            (root / "proj-gamma").mkdir()
            (root / "proj-gamma" / "overview.htm").write_text(
                "<html><head><title>Ops Studio Console</title></head></html>",
                encoding="utf-8",
            )
            # 4. custom filename keyword hit
            (root / "proj-delta").mkdir()
            (root / "proj-delta" / "媒体素材总览.html").write_text(
                "<html><head><title>Gallery</title></head></html>",
                encoding="utf-8",
            )
            # 5. unrelated HTML file should NOT match
            (root / "proj-delta" / "notes.html").write_text(
                "<html><head><title>Meeting Notes</title></head></html>",
                encoding="utf-8",
            )

            cfg = radar.sanitize_config({
                "scanDirectories": str(root),
                "filenameKeywords": "素材,workbench.html",
                "titleKeywords": "工作台,console",
                "maxDepth": 3,
                "maxResults": 30,
                "includeIndexHTML": True,
            })
            code, snap = radar.action_status(cfg)
            self.assertEqual(code, 0)
            wbs = snap["state"]["workbenches"]
            by_file = {w["filename"]: w for w in wbs}

            self.assertEqual(set(by_file.keys()), {"index.html", "main.html", "overview.htm", "媒体素材总览.html"})
            self.assertEqual(by_file["index.html"]["matchSource"], "both")
            self.assertEqual(by_file["index.html"]["title"], "素材工作台 & 预览")
            self.assertIn("index.html", by_file["index.html"]["filenameMatches"])
            self.assertIn("工作台", by_file["index.html"]["titleMatches"])

            self.assertEqual(by_file["main.html"]["matchSource"], "filename")
            self.assertEqual(by_file["overview.htm"]["matchSource"], "title")
            self.assertIn("console", by_file["overview.htm"]["titleMatches"])
            self.assertEqual(by_file["媒体素材总览.html"]["matchSource"], "filename")
            self.assertIn("素材", by_file["媒体素材总览.html"]["filenameMatches"])

            # When includeIndexHTML=False and filenameKeywords doesn't include main.html, main.html is excluded
            cfg_no_idx = radar.sanitize_config({
                "scanDirectories": str(root),
                "filenameKeywords": "素材",
                "titleKeywords": "console",
                "includeIndexHTML": False,
            })
            res2 = radar.scan_workbenches(cfg_no_idx)["workbenches"]
            self.assertEqual({w["filename"] for w in res2}, {"overview.htm", "媒体素材总览.html"})

    def test_skips_heavy_dirs_and_symlinks(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            # Valid project
            (root / "clean-proj").mkdir()
            (root / "clean-proj" / "index.html").write_text("<title>Clean Workbench</title>", encoding="utf-8")

            # Ignored heavy directories
            for ignored in (".git", "node_modules", ".build", "DerivedData", "dist", "target", "__pycache__", ".venv", "backups"):
                d = root / ignored
                d.mkdir()
                (d / "index.html").write_text("<title>Should Skip</title>", encoding="utf-8")

            # Symlinked directory pointing outside
            with tempfile.TemporaryDirectory() as outside:
                out_dir = Path(outside)
                (out_dir / "index.html").write_text("<title>Outside Symlink</title>", encoding="utf-8")
                os.symlink(out_dir, root / "linked-dir")
                os.symlink(out_dir / "index.html", root / "clean-proj" / "linked-index.html")

                cfg = radar.sanitize_config({
                    "scanDirectories": str(root),
                    "filenameKeywords": "index.html,linked-index.html",
                    "maxDepth": 4,
                    "maxResults": 30,
                })
                wbs = radar.scan_workbenches(cfg)["workbenches"]
                self.assertEqual(len(wbs), 1)
                self.assertEqual(wbs[0]["projectName"], "clean-proj")
                self.assertEqual(wbs[0]["filename"], "index.html")

    def test_max_depth_max_results_and_4096_byte_title_cap(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            # Depth 0, 1, 2, 3
            (root / "index.html").write_text("<title>Depth 0</title>", encoding="utf-8")
            (root / "d1").mkdir()
            (root / "d1" / "index.html").write_text("<title>Depth 1</title>", encoding="utf-8")
            (root / "d1" / "d2").mkdir()
            (root / "d1" / "d2" / "index.html").write_text("<title>Depth 2</title>", encoding="utf-8")
            (root / "d1" / "d2" / "d3").mkdir()
            (root / "d1" / "d2" / "d3" / "index.html").write_text("<title>Depth 3</title>", encoding="utf-8")

            # Title placed after 4096 bytes should NOT be read
            huge_pad = "<!-- " + ("x" * 5000) + " --><title>Late Console</title>"
            (root / "d1" / "late.html").write_text(huge_pad, encoding="utf-8")
            self.assertEqual(radar.extract_html_title(str(root / "d1" / "late.html")), "")

            cfg_depth1 = radar.sanitize_config({"scanDirectories": str(root), "maxDepth": 1, "maxResults": 30})
            wbs_d1 = radar.scan_workbenches(cfg_depth1)["workbenches"]
            self.assertEqual({w["depth"] for w in wbs_d1}, {0, 1})

            # Create 8 matching HTML files and cap maxResults to 5
            for i in range(8):
                (root / f"workbench_{i}.html").write_text(f"<title>Workbench {i}</title>", encoding="utf-8")
            cfg_cap = radar.sanitize_config({
                "scanDirectories": str(root),
                "filenameKeywords": "workbench",
                "maxDepth": 2,
                "maxResults": 5,
            })
            wbs_cap = radar.scan_workbenches(cfg_cap)["workbenches"]
            self.assertEqual(len(wbs_cap), 5)


class TestRadarActionsAndSecurity(unittest.TestCase):
    def test_open_external_refuses_non_html_traversal_and_executables(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            py_file = root / "script.py"
            py_file.write_text("print(1)\n", encoding="utf-8")
            exec_html = root / "evil.html"
            exec_html.write_text("<title>Exec</title>", encoding="utf-8")
            os.chmod(exec_html, 0o755)
            good_html = root / "workbench.html"
            good_html.write_text("<title>Valid Workbench</title>", encoding="utf-8")
            os.chmod(good_html, 0o644)

            for bad_path in (
                str(py_file),
                str(root / ".." / "etc" / "passwd.html"),
                str(root / "missing.html"),
                str(exec_html),
                "relative/index.html",
                "",
            ):
                code, payload = radar.action_open_external({"path": bad_path, "dryRun": True})
                self.assertEqual(code, 2, f"Should refuse {bad_path!r}")
                self.assertFalse(payload["ok"])

            code_ok, payload_ok = radar.action_open_external({"path": str(good_html), "dryRun": True})
            self.assertEqual(code_ok, 0)
            self.assertTrue(payload_ok["ok"])
            self.assertEqual(payload_ok["command"], ["/usr/bin/open", os.path.abspath(str(good_html))])

            fake_proc = mock.Mock(returncode=0, stdout=b"", stderr=b"")
            with mock.patch.object(radar, "_run_cmd", return_value=fake_proc) as mock_run:
                code_live, payload_live = radar.action_open_external({"path": str(good_html)})
                self.assertEqual(code_live, 0)
                self.assertTrue(payload_live["ok"])
                mock_run.assert_called_once_with(["/usr/bin/open", os.path.abspath(str(good_html))], timeout=4.0)

    def test_pin_to_edgedeck_url_encoding_and_validation(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            sub = root / "素材 工作台"
            sub.mkdir()
            wb = sub / "index.html"
            wb.write_text("<title>媒体 & 素材工作台</title>", encoding="utf-8")
            os.chmod(wb, 0o644)

            code, payload = radar.action_pin_to_edgedeck({
                "path": str(wb),
                "title": "媒体 & 素材工作台",
                "side": "left",
                "dryRun": True,
            })
            self.assertEqual(code, 0)
            self.assertTrue(payload["ok"])
            self.assertTrue(payload["dryRun"])

            pin_url = payload["url"]
            self.assertTrue(pin_url.startswith("edgedeck://workbench/pin?"))
            parsed = urlparse(pin_url)
            qs = parse_qs(parsed.query)
            self.assertEqual(parsed.scheme, "edgedeck")
            self.assertEqual(parsed.netloc, "workbench")
            self.assertEqual(parsed.path, "/pin")
            self.assertEqual(qs["path"][0], os.path.abspath(str(wb)))
            self.assertEqual(qs["title"][0], "媒体 & 素材工作台")
            self.assertEqual(qs["side"][0], "left")
            self.assertEqual(payload["command"], ["/usr/bin/open", pin_url])

            # Non-HTML file must be rejected for pin-to-edgedeck too
            sh_file = root / "run.sh"
            sh_file.write_text("#!/bin/sh\n", encoding="utf-8")
            bad_code, bad_payload = radar.action_pin_to_edgedeck({"path": str(sh_file), "dryRun": True})
            self.assertEqual(bad_code, 2)
            self.assertFalse(bad_payload["ok"])


class TestRustL1RadarParity(unittest.TestCase):
    def test_rust_native_binary_manifest_and_contract_parity(self) -> None:
        manifest = json.loads(MANIFEST_PATH.read_text(encoding="utf-8"))
        bin_path = EXT_ROOT / "bin" / "edgedeck-html-radar"
        self.assertTrue(bin_path.exists(), "Rust L1 binary bin/edgedeck-html-radar must exist")
        self.assertFalse(bin_path.is_symlink(), "Extension binary must be a regular file, never a symlink")
        self.assertTrue(bool(bin_path.stat().st_mode & stat.S_IXUSR), "Binary must be chmod +x")
        self.assertLess(bin_path.stat().st_size, 1_048_576, "Stripped LTO binary must stay < 1 MB")

        for action in manifest["actions"]:
            self.assertEqual(action["path"], "bin/edgedeck-html-radar")

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "proj-alpha").mkdir()
            wb = root / "proj-alpha" / "index.html"
            wb.write_text(
                "<!doctype html><html><head><title>素材工作台 &amp; 预览</title></head><body></body></html>",
                encoding="utf-8",
            )
            os.chmod(wb, 0o644)

            (root / "proj-gamma").mkdir()
            (root / "proj-gamma" / "overview.htm").write_text(
                "<html><head><title>Ops Studio Console</title></head></html>",
                encoding="utf-8",
            )

            cfg_dict = {
                "scanDirectories": str(root),
                "filenameKeywords": "素材,workbench.html",
                "titleKeywords": "工作台,console",
                "maxDepth": 3,
                "maxResults": 30,
                "includeIndexHTML": True,
            }
            env = {
                **os.environ,
                "HOME": str(root),
                "EDGEDECK_EXT_CONFIG_JSON": json.dumps(cfg_dict, ensure_ascii=False),
            }
            proc = subprocess.run([str(bin_path), "status"], env=env, capture_output=True, text=True, timeout=5.0, check=False)
            self.assertEqual(proc.returncode, 0, msg=proc.stderr)
            rust_snap = json.loads(proc.stdout)

            _, py_snap = radar.action_status(radar.sanitize_config(cfg_dict))
            self.assertEqual(rust_snap["badge"], py_snap["badge"])
            self.assertEqual(rust_snap["tone"], py_snap["tone"])
            self.assertEqual(rust_snap["items"], py_snap["items"])

            r_wbs = {w["filename"]: w for w in rust_snap["state"]["workbenches"]}
            p_wbs = {w["filename"]: w for w in py_snap["state"]["workbenches"]}
            self.assertEqual(set(r_wbs.keys()), set(p_wbs.keys()))
            for fname in r_wbs:
                self.assertEqual(r_wbs[fname]["title"], p_wbs[fname]["title"])
                self.assertEqual(r_wbs[fname]["matchSource"], p_wbs[fname]["matchSource"])
                self.assertEqual(r_wbs[fname]["filenameMatches"], p_wbs[fname]["filenameMatches"])
                self.assertEqual(r_wbs[fname]["titleMatches"], p_wbs[fname]["titleMatches"])

            # Verify pin-to-edgedeck URL encoding parity
            pin_env = {
                **os.environ,
                "HOME": str(root),
                "EDGEDECK_EXT_PARAMS_JSON": json.dumps({
                    "path": str(wb),
                    "title": "素材工作台 & 预览",
                    "side": "left",
                    "dryRun": True,
                }, ensure_ascii=False),
            }
            pin_proc = subprocess.run([str(bin_path), "pin-to-edgedeck"], env=pin_env, capture_output=True, text=True, check=False)
            self.assertEqual(pin_proc.returncode, 0)
            pin_res = json.loads(pin_proc.stdout)
            _, py_pin_res = radar.action_pin_to_edgedeck({
                "path": str(wb),
                "title": "素材工作台 & 预览",
                "side": "left",
                "dryRun": True,
            })
            self.assertEqual(pin_res["url"], py_pin_res["url"])


if __name__ == "__main__":
    unittest.main()
