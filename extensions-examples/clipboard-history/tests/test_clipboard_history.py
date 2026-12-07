from __future__ import annotations

from datetime import datetime, timezone
import importlib.util
import json
from pathlib import Path
import stat
import tempfile
import unittest

MODULE_PATH = Path(__file__).resolve().parent.parent / "clipboard_history.py"
SPEC = importlib.util.spec_from_file_location("clipboard_history", MODULE_PATH)
MODULE = importlib.util.module_from_spec(SPEC)
assert SPEC is not None and SPEC.loader is not None
SPEC.loader.exec_module(MODULE)


def _sample_items() -> list[dict]:
    return [
        {
            "id": "item-1",
            "kind": "url",
            "preview": "https://github.com/apple/swift",
            "content": "https://github.com/apple/swift",
            "sourceApp": "Safari",
            "copiedAt": "2026-12-07T00:20:00Z",
            "isPinned": False,
        },
        {
            "id": "item-2",
            "kind": "code",
            "preview": "func greet() { print(42) }",
            "content": "func greet() {\n  print(42)\n}",
            "sourceApp": "Xcode",
            "copiedAt": "2026-12-07T00:15:00Z",
            "isPinned": True,
        },
        {
            "id": "item-3",
            "kind": "path",
            "preview": "~/Projects/EdgeDeck/Package.swift",
            "content": "~/Projects/EdgeDeck/Package.swift",
            "sourceApp": "Terminal",
            "copiedAt": "2026-12-07T00:10:00Z",
            "isPinned": False,
        },
        {
            "id": "item-4",
            "kind": "text",
            "preview": "Meeting notes for sprint review",
            "content": "Meeting notes for sprint review",
            "sourceApp": "Notes",
            "copiedAt": "2026-12-07T00:05:00Z",
            "isPinned": False,
        },
        {
            "id": "item-5",
            "kind": "text",
            "preview": "Older note beyond maxCardRows",
            "content": "Older note beyond maxCardRows",
            "sourceApp": "Notes",
            "copiedAt": "2026-12-07T00:01:00Z",
            "isPinned": False,
        },
    ]


class ClipboardHistoryTests(unittest.TestCase):
    def test_empty_history_emits_valid_card_and_workbench_snapshots(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            history_file = Path(tmp) / "history.json"
            cfg = {"maxCardRows": 4, "maxHistoryItems": 100}

            card = MODULE.build_snapshot(history_file, cfg, mode="card")
            self.assertEqual(card["badge"], "等待捕获")
            self.assertEqual(card["items"], [])
            self.assertEqual(card["metrics"][0]["value"], "0 条")

            wb = MODULE.build_snapshot(history_file, cfg, mode="workbench")
            self.assertEqual(wb["state"]["items"], [])
            self.assertEqual(wb["state"]["counts"]["all"], 0)
            self.assertEqual(wb["state"]["counts"]["pinned"], 0)

    def test_card_snapshot_orders_pinned_first_caps_rows_and_sets_copy_action(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            history_file = Path(tmp) / "history.json"
            history_file.write_text(
                json.dumps({"schemaVersion": 1, "updatedAt": "2026-12-07T00:20:00Z", "items": _sample_items()}),
                encoding="utf-8",
            )
            cfg = {"maxCardRows": 3, "maxHistoryItems": 100}
            now_dt = datetime(2026, 12, 7, 0, 25, 0, tzinfo=timezone.utc)

            snap = MODULE.build_snapshot(history_file, cfg, mode="card", now_dt=now_dt)
            self.assertEqual(snap["badge"], "5 条")
            self.assertEqual(len(snap["items"]), 3)
            # Pinned item-2 must come first
            self.assertEqual(snap["items"][0]["id"], "item-2")
            self.assertEqual(snap["items"][0]["action"], "copy_item")
            self.assertEqual(snap["items"][0]["params"], {"id": "item-2"})
            self.assertEqual(snap["items"][0]["tone"], "accent")
            self.assertIn("📌", snap["items"][0]["label"])
            # Next two unpinned items in order
            self.assertEqual(snap["items"][1]["id"], "item-1")
            self.assertEqual(snap["items"][1]["action"], "copy_item")
            self.assertEqual(snap["items"][1]["params"], {"id": "item-1"})
            self.assertEqual(snap["items"][2]["id"], "item-3")

    def test_copy_item_passes_utf8_content_to_pbcopy_runner(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            history_file = Path(tmp) / "history.json"
            history_file.write_text(
                json.dumps({"schemaVersion": 1, "items": _sample_items()}),
                encoding="utf-8",
            )
            captured: list[bytes] = []
            code, res = MODULE.action_copy_item(history_file, "item-2", copy_runner=captured.append)
            self.assertEqual(code, 0)
            self.assertTrue(res["ok"])
            self.assertEqual(captured, [b"func greet() {\n  print(42)\n}"])

            miss_code, miss_res = MODULE.action_copy_item(history_file, "non-existent", copy_runner=captured.append)
            self.assertEqual(miss_code, 1)
            self.assertFalse(miss_res["ok"])

    def test_toggle_pin_and_unpin_writes_0600(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            history_file = Path(tmp) / "history.json"
            history_file.write_text(
                json.dumps({"schemaVersion": 1, "items": _sample_items()}),
                encoding="utf-8",
            )
            code1, res1 = MODULE.action_toggle_pin(history_file, "item-1")
            self.assertEqual(code1, 0)
            self.assertTrue(res1["ok"])
            self.assertTrue(res1["isPinned"])
            mode = stat.S_IMODE(history_file.stat().st_mode)
            self.assertEqual(mode, 0o600)

            code2, res2 = MODULE.action_toggle_pin(history_file, "item-1")
            self.assertEqual(code2, 0)
            self.assertTrue(res2["ok"])
            self.assertFalse(res2["isPinned"])

    def test_delete_item_removes_only_target(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            history_file = Path(tmp) / "history.json"
            history_file.write_text(
                json.dumps({"schemaVersion": 1, "items": _sample_items()}),
                encoding="utf-8",
            )
            code, res = MODULE.action_delete_item(history_file, "item-3")
            self.assertEqual(code, 0)
            self.assertTrue(res["ok"])
            self.assertEqual(res["remaining"], 4)
            loaded = json.loads(history_file.read_text(encoding="utf-8"))
            self.assertNotIn("item-3", [it["id"] for it in loaded["items"]])
            self.assertEqual(stat.S_IMODE(history_file.stat().st_mode), 0o600)

    def test_clear_unpinned_preserves_pinned_items(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            history_file = Path(tmp) / "history.json"
            history_file.write_text(
                json.dumps({"schemaVersion": 1, "items": _sample_items()}),
                encoding="utf-8",
            )
            code, res = MODULE.action_clear_unpinned(history_file)
            self.assertEqual(code, 0)
            self.assertTrue(res["ok"])
            self.assertEqual(res["removed"], 4)
            self.assertEqual(res["remaining"], 1)
            loaded = json.loads(history_file.read_text(encoding="utf-8"))
            self.assertEqual([it["id"] for it in loaded["items"]], ["item-2"])
            self.assertEqual(stat.S_IMODE(history_file.stat().st_mode), 0o600)

    def test_clear_all_empties_everything(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            history_file = Path(tmp) / "history.json"
            history_file.write_text(
                json.dumps({"schemaVersion": 1, "items": _sample_items()}),
                encoding="utf-8",
            )
            code, res = MODULE.action_clear_all(history_file)
            self.assertEqual(code, 0)
            self.assertTrue(res["ok"])
            self.assertEqual(res["removed"], 5)
            self.assertEqual(res["remaining"], 0)
            loaded = json.loads(history_file.read_text(encoding="utf-8"))
            self.assertEqual(loaded["items"], [])
            self.assertEqual(stat.S_IMODE(history_file.stat().st_mode), 0o600)


if __name__ == "__main__":
    unittest.main()
