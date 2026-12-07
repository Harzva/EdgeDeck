from __future__ import annotations

import json
from pathlib import Path
import sqlite3
import sys
import tempfile
import unittest

EXT_DIR = Path(__file__).resolve().parent.parent
if str(EXT_DIR) not in sys.path:
    sys.path.insert(0, str(EXT_DIR))

import project_discovery as pd  # noqa: E402


class TestProjectDiscovery(unittest.TestCase):
    def test_multi_agent_aggregation_noise_filter_and_tcc_skip(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp) / "home"
            home.mkdir()

            proj_a = home / "Projects" / "EdgeDeckDemo"
            proj_b = home / "Projects" / "SoloApp"
            desktop_proj = home / "Desktop" / "PrivateRepo"
            (proj_a / ".git").mkdir(parents=True)
            (proj_b / ".git").mkdir(parents=True)
            (desktop_proj / ".git").mkdir(parents=True)

            # 1. Codex state_5.sqlite pointing to proj_a and noise $HOME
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
