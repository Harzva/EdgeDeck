from __future__ import annotations

import json
import os
from pathlib import Path
import sqlite3
import stat
import subprocess
import sys
import tempfile
import unittest

EXT_DIR = Path(__file__).resolve().parent.parent
if str(EXT_DIR) not in sys.path:
    sys.path.insert(0, str(EXT_DIR))

import project_discovery as pd  # noqa: E402


class TestProjectDiscovery(unittest.TestCase):
    def _populate_fixture_home(self, home: Path) -> tuple[Path, Path]:
        proj_a = home / "Projects" / "EdgeDeckDemo"
        proj_b = home / "Projects" / "SoloApp"
        desktop_proj = home / "Desktop" / "PrivateRepo"
        (proj_a / ".git").mkdir(parents=True)
        (proj_b / ".git").mkdir(parents=True)
        (desktop_proj / ".git").mkdir(parents=True)

        # 1. Codex state_5.sqlite pointing to proj_a, noise $HOME, and TCC Desktop
        codex_dir = home / ".codex"
        codex_dir.mkdir()
        conn = sqlite3.connect(str(codex_dir / "state_5.sqlite"))
        conn.execute("CREATE TABLE threads (id TEXT, cwd TEXT, updated_at INTEGER, archived INTEGER)")
        conn.execute("INSERT INTO threads VALUES ('1', ?, 1765000000, 0)", (str(proj_a),))
        conn.execute("INSERT INTO threads VALUES ('2', ?, 1765000010, 0)", (str(proj_a),))
        conn.execute("INSERT INTO threads VALUES ('3', ?, 1765000020, 0)", (str(home),))
        conn.execute("INSERT INTO threads VALUES ('4', ?, 1765000030, 0)", (str(desktop_proj),))
        conn.commit()
        conn.close()

        # 2. Claude Code JSONL pointing to proj_a
        claude_dir = home / ".claude" / "projects" / "slug"
        claude_dir.mkdir(parents=True)
        (claude_dir / "session1.jsonl").write_text(
            json.dumps({"cwd": str(proj_a), "type": "user"}) + "\n",
            encoding="utf-8",
        )

        # 3. Antigravity brain transcript pointing to proj_a
        ag_dir = home / ".gemini" / "antigravity" / "brain" / "conv-1" / ".system_generated" / "logs"
        ag_dir.mkdir(parents=True)
        (ag_dir / "transcript.jsonl").write_text(
            json.dumps({"content": f"Active Workspaces: {proj_a.as_uri()}"}) + "\n",
            encoding="utf-8",
        )

        # 4. OpenCode opencode.db pointing to proj_a
        oc_dir = home / ".local" / "share" / "opencode"
        oc_dir.mkdir(parents=True)
        oconn = sqlite3.connect(str(oc_dir / "opencode.db"))
        oconn.execute("CREATE TABLE session (id TEXT, directory TEXT, time_updated INTEGER, time_archived INTEGER)")
        oconn.execute("INSERT INTO session VALUES ('s1', ?, 1765000005000, 0)", (str(proj_a),))
        oconn.commit()
        oconn.close()

        # 5. Kimi telemetry pointing to proj_b
        kimi_dir = home / ".kimi-code"
        kimi_dir.mkdir()
        (kimi_dir / "session_index.jsonl").write_text(
            json.dumps({"cwd": str(proj_b), "updated_at": 1764999900}) + "\n",
            encoding="utf-8",
        )
        return proj_a, proj_b

    def test_multi_agent_aggregation_noise_filter_and_tcc_skip(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp) / "home"
            home.mkdir()
            self._populate_fixture_home(home)

            cfg = pd.sanitize_config({"maxProjects": 20, "includeGitFallback": True})
            snap = pd.build_snapshot(cfg, mode="workbench", home_dir=home, volumes_dir=None)
            self.assertEqual(snap["badge"], "2 工程")
            items = snap["items"]
            self.assertEqual(items[0]["label"], "EdgeDeckDemo")
            badge_labels = [b["label"] for b in items[0]["badges"]]
            self.assertEqual(badge_labels, ["Codex · 2", "Claude", "Antigravity", "OpenCode"])
            self.assertEqual([b["label"] for b in items[0]["buttons"]], ["打开", "终端"])

            self.assertEqual(items[1]["label"], "SoloApp")
            self.assertEqual([b["label"] for b in items[1]["badges"]], ["Kimi"])

    def test_rust_l1_native_binary_manifest_and_contract_parity(self) -> None:
        manifest = json.loads((EXT_DIR / "manifest.json").read_text(encoding="utf-8"))
        bin_path = EXT_DIR / "bin" / "edgedeck-project-discovery"
        self.assertTrue(bin_path.exists(), "Rust L1 binary bin/edgedeck-project-discovery must exist")
        self.assertFalse(bin_path.is_symlink(), "Extension binary must be a regular file, never a symlink")
        self.assertTrue(bool(bin_path.stat().st_mode & stat.S_IXUSR), "Binary must be chmod +x")
        self.assertLess(bin_path.stat().st_size, 1_048_576, "Stripped LTO binary must stay < 1 MB")

        for action in manifest["actions"]:
            self.assertEqual(action["path"], "bin/edgedeck-project-discovery")

        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp) / "home"
            home.mkdir()
            self._populate_fixture_home(home)

            env = {
                **os.environ,
                "HOME": str(home),
                "EDGEDECK_EXT_CONFIG_JSON": json.dumps({"maxProjects": 20, "includeGitFallback": True}),
                "EDGEDECK_NO_VOLUMES": "1",
            }
            proc = subprocess.run(
                [str(bin_path), "status", "--mode", "workbench", "--home-dir", str(home), "--no-volumes"],
                env=env,
                capture_output=True,
                text=True,
                timeout=5.0,
                check=False,
            )
            self.assertEqual(proc.returncode, 0, msg=proc.stderr)
            rust_snap = json.loads(proc.stdout)

            py_cfg = pd.sanitize_config({"maxProjects": 20, "includeGitFallback": True})
            py_snap = pd.build_snapshot(py_cfg, mode="workbench", home_dir=home, volumes_dir=None)

            self.assertEqual(rust_snap["badge"], py_snap["badge"])
            self.assertEqual(rust_snap["tone"], py_snap["tone"])
            self.assertEqual(rust_snap["summary"], py_snap["summary"])
            self.assertEqual(len(rust_snap["items"]), len(py_snap["items"]))
            for r_item, p_item in zip(rust_snap["items"], py_snap["items"]):
                self.assertEqual(r_item["label"], p_item["label"])
                self.assertEqual(r_item["tone"], p_item["tone"])
                self.assertEqual(r_item["badges"], p_item["badges"])
                self.assertEqual(r_item["buttons"], p_item["buttons"])

            self.assertEqual(rust_snap["state"]["totalFound"], py_snap["state"]["totalFound"])
            self.assertEqual(rust_snap["state"]["multiAgentCount"], py_snap["state"]["multiAgentCount"])
            self.assertEqual(rust_snap["state"]["agentCounts"], py_snap["state"]["agentCounts"])
            self.assertEqual(rust_snap["state"]["activeSources"], py_snap["state"]["activeSources"])

            # Verify open_finder / open_terminal dry-run & invalid-path rejection via Rust binary
            ok_env = {
                **os.environ,
                "HOME": str(home),
                "EDGEDECK_EXT_PARAMS_JSON": json.dumps({"path": str(home), "dryRun": True}),
            }
            ok_proc = subprocess.run([str(bin_path), "open_finder"], env=ok_env, capture_output=True, text=True, check=False)
            self.assertEqual(ok_proc.returncode, 0)
            self.assertTrue(json.loads(ok_proc.stdout)["dryRun"])

            bad_env = {
                **os.environ,
                "HOME": str(home),
                "EDGEDECK_EXT_PARAMS_JSON": json.dumps({"path": "/nonexistent_edgedeck_dir_123", "dryRun": True}),
            }
            bad_proc = subprocess.run([str(bin_path), "open_finder"], env=bad_env, capture_output=True, text=True, check=False)
            self.assertEqual(bad_proc.returncode, 2)

    def test_open_finder_and_terminal_dry_run_validation(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            code, res = pd.action_open_finder({"path": tmp, "dryRun": True})
            self.assertEqual(code, 0)
            self.assertTrue(res["dryRun"])

            code2, res2 = pd.action_open_terminal({"path": tmp, "dryRun": True})
            self.assertEqual(code2, 0)
            self.assertTrue(res2["dryRun"])

            bad_code, _ = pd.action_open_finder({"path": "/nonexistent_edgedeck_dir_123"})
            self.assertEqual(bad_code, 2)


if __name__ == "__main__":
    unittest.main()
