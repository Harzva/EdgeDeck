import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

EXT_ROOT = Path(__file__).resolve().parent.parent
ACTIONS_DIR = EXT_ROOT / "actions"
SCRIPT_PATH = ACTIONS_DIR / "taskline_bridge.py"
sys.path.insert(0, str(ACTIONS_DIR))

import taskline_bridge as tb  # noqa: E402


class TasklineBridgeTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.data_dir = Path(self._tmp.name)
        self.sample_file = self.data_dir / "note.md"
        self.sample_file.write_text("hello", encoding="utf-8")

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def _write_tasks(self, payload: object) -> Path:
        p = self.data_dir / "tasks.json"
        p.write_text(json.dumps(payload, ensure_ascii=False, indent=2), encoding="utf-8")
        return p

    def test_popover_summary_and_full_snapshot_real_schema(self) -> None:
        self._write_tasks([
            {
                "id": "806DC850-F37A-4CF7-AD80-4B8FC5B8FF94",
                "text": "整理 EdgeDeck 发布清单",
                "state": "待办",
                "thread": "",
                "created": 815069650.766536,
                "resources": [],
            },
            {
                "id": "A773AF3C-DC64-4AEE-B36F-73C23D11D2CB",
                "text": "核对设计稿",
                "state": "进行中",
                "thread": "codex://threads/806DC850-F37A-4CF7-AD80-4B8FC5B8FF94",
                "created": 815109990.5,
                "targetApp": {"bundleID": "com.openai.codex", "name": "Codex"},
                "resources": [{"kind": "file", "location": str(self.sample_file)}],
            },
            {
                "id": "2885D7E9-CF53-45AB-BB1A-C2E5DB52B72D",
                "text": "已完成的历史任务",
                "state": "完成",
                "thread": "",
                "created": 815000000.0,
                "agent": "Codex",
                "resources": [{"kind": "web", "location": "https://example.com/spec"}],
            },
        ])
        summary = tb.cmd_popover_summary(self.data_dir)
        self.assertEqual(summary["badge"], "2 待处理")
        self.assertEqual(summary["tone"], "ok")
        self.assertEqual(len(summary["metrics"]), 4)
        self.assertEqual(len(summary["items"]), 2)
        self.assertEqual(summary["items"][0]["label"], "核对设计稿")
        self.assertEqual(summary["items"][0]["action"], "open-taskline")

        snap = tb.build_snapshot(self.data_dir)
        self.assertEqual(snap["tasksStatus"], "ok")
        self.assertEqual(snap["agentsStatus"], "default")
        self.assertEqual(snap["counts"], {"total": 3, "todo": 1, "inProgress": 1, "done": 1, "withResources": 2, "agentCards": 1})
        self.assertEqual(snap["agents"][0]["name"], "Codex")
        self.assertTrue(snap["tasks"][0]["hasThread"])
        self.assertTrue(snap["tasks"][0]["resources"][0]["exists"])
        self.assertTrue(snap["tasks"][0]["createdISO"].startswith("2026-"))

    def test_corrupt_tasks_fuse_protects_original_bytes(self) -> None:
        tasks_path = self.data_dir / "tasks.json"
        tasks_path.write_text("{broken json", encoding="utf-8")

        summary = tb.cmd_popover_summary(self.data_dir)
        self.assertEqual(summary["badge"], "熔断保护")
        self.assertEqual(summary["tone"], "warning")

        res = tb.cmd_add_task({"text": "绝不能覆盖损坏文件"}, self.data_dir)
        self.assertFalse(res["ok"])
        self.assertEqual(tasks_path.read_text(encoding="utf-8"), "{broken json")

    def test_corrupt_agents_json_trips_fuse_gracefully(self) -> None:
        self._write_tasks([])
        (self.data_dir / "agents.json").write_text('[{"name": "Bad", "command": "/bin/echo"}]', encoding="utf-8")
        snap = tb.build_snapshot(self.data_dir)
        self.assertEqual(snap["agentsStatus"], "corrupt")
        self.assertEqual(len(snap["warnings"]), 1)
        self.assertEqual(snap["agents"][0]["name"], "Codex")

    def test_safe_add_task_matches_swift_taskcard_schema(self) -> None:
        self._write_tasks([])
        r1 = tb.cmd_add_task({"text": "验证三边吸附手感", "target": "codex"}, self.data_dir)
        self.assertTrue(r1["ok"])
        r2 = tb.cmd_add_task({"text": "https://swivora.app"}, self.data_dir)
        self.assertTrue(r2["ok"])
        r3 = tb.cmd_add_task({"text": "   "}, self.data_dir)
        self.assertFalse(r3["ok"])

        stored = json.loads((self.data_dir / "tasks.json").read_text(encoding="utf-8"))
        self.assertEqual(len(stored), 2)
        first, second = stored[0], stored[1]
        self.assertEqual(first["id"], first["id"].upper())
        self.assertEqual(first["state"], "待办")
        self.assertEqual(first["targetApp"], {"bundleID": "com.openai.codex", "name": "Codex"})
        self.assertNotIn("agent", first)
        self.assertIsInstance(first["created"], float)
        self.assertGreater(first["created"], 700_000_000.0)
        self.assertEqual(second["text"], "")
        self.assertEqual(second["resources"], [{"kind": "web", "location": "https://swivora.app"}])

    def test_secret_redaction_in_task_and_agent_preview(self) -> None:
        self._write_tasks([
            {
                "id": "11111111-1111-4111-8111-111111111111",
                "text": "请勿泄露 sk-proj-abc1234567890XYZ 或 Bearer eyJhbGciOiJIUzI1NiJ9.payload",
                "state": "待办",
                "thread": "",
                "created": 815100000.0,
                "resources": [],
            }
        ])
        (self.data_dir / "agents.json").write_text(
            json.dumps([{"name": "Custom", "command": "/usr/local/bin/bot --api_key=ghp_1234567890abcdef1234 {prompt}"}]),
            encoding="utf-8",
        )
        snap = tb.build_snapshot(self.data_dir)
        self.assertNotIn("sk-proj-abc1234567890XYZ", snap["tasks"][0]["preview"])
        self.assertNotIn("eyJhbGciOiJIUzI1NiJ9", snap["tasks"][0]["preview"])
        self.assertNotIn("ghp_1234567890abcdef1234", snap["agents"][0]["commandPreview"])

    def test_cli_subprocess_dual_env_and_open_dry_run(self) -> None:
        self._write_tasks([])
        env = dict(os.environ)
        env["TASKLINE_DATA_DIR"] = str(self.data_dir)
        env["EDGEDECK_EXT_PARAMS_JSON"] = json.dumps({"text": "来自 CLI 的任务", "target": "workbuddy"})
        proc = subprocess.run([sys.executable, str(SCRIPT_PATH), "add-task"], env=env, capture_output=True, text=True, check=True)
        out = json.loads(proc.stdout)
        self.assertTrue(out["ok"])
        self.assertEqual(out["task"]["targetAppName"], "WorkBuddy")

        env["TASKLINE_APP_PATH"] = str(self.data_dir / "Missing.app")
        proc2 = subprocess.run([sys.executable, str(SCRIPT_PATH), "open-taskline"], env=env, capture_output=True, text=True, check=True)
        self.assertFalse(json.loads(proc2.stdout)["ok"])

        fake_app = self.data_dir / "Taskline.app"
        fake_app.mkdir()
        env["TASKLINE_APP_PATH"] = str(fake_app)
        env["TASKLINE_DRY_RUN"] = "1"
        proc3 = subprocess.run([sys.executable, str(SCRIPT_PATH), "open-taskline"], env=env, capture_output=True, text=True, check=True)
        self.assertTrue(json.loads(proc3.stdout)["ok"])

    def test_harvis_env_alias_and_manifest_contract(self) -> None:
        self._write_tasks([])
        env = {k: v for k, v in os.environ.items() if k != "EDGEDECK_EXT_PARAMS_JSON"}
        env["TASKLINE_DATA_DIR"] = str(self.data_dir)
        env["HARVIS_EXT_PARAMS_JSON"] = json.dumps({"text": "来自 Harvis 兼容环境变量"})
        proc = subprocess.run([sys.executable, str(SCRIPT_PATH), "add-task"], env=env, capture_output=True, text=True, check=True)
        self.assertTrue(json.loads(proc.stdout)["ok"])

        manifest = json.loads((EXT_ROOT / "manifest.json").read_text(encoding="utf-8"))
        self.assertEqual(manifest["id"], EXT_ROOT.name)
        self.assertEqual(manifest["statusAction"], "popover-summary")
        self.assertTrue(os.access(SCRIPT_PATH, os.X_OK))
        html = (EXT_ROOT / "panel" / "index.html").read_text(encoding="utf-8")
        self.assertIn("script-src 'self'", html)
        self.assertIn("style-src 'self'", html)


if __name__ == "__main__":
    unittest.main()
