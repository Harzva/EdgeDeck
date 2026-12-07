from datetime import date, timedelta
import importlib.util
import json
import os
from pathlib import Path
import tempfile
import unittest

MODULE_PATH = Path(__file__).resolve().parent.parent / "activity_heatmap.py"
SPEC = importlib.util.spec_from_file_location("activity_heatmap", MODULE_PATH)
MODULE = importlib.util.module_from_spec(SPEC)
assert SPEC is not None and SPEC.loader is not None
SPEC.loader.exec_module(MODULE)


class MacActivityHeatmapTests(unittest.TestCase):
    def test_empty_ledger_emits_valid_card_snapshot_and_grid(self):
        with tempfile.TemporaryDirectory() as tmp:
            activity_file = Path(tmp) / "activity.json"
            snap = MODULE.build_snapshot(
                activity_file,
                {"weeksToShow": 16, "productiveSeconds": 7200, "excludedApps": set()},
                mode="card",
                today=date(2026, 12, 7),
            )
            self.assertEqual(len(snap["heatmap"]["days"]), 16 * 7)
            self.assertEqual(snap["heatmap"]["weeks"], 16)
            self.assertEqual(snap["heatmap"]["currentStreak"], 0)
            self.assertEqual(snap["heatmap"]["bestStreak"], 0)
            self.assertEqual(snap["metrics"][0]["value"], "0m")

    def test_streaks_levels_and_app_exclusion_and_workbench(self):
        with tempfile.TemporaryDirectory() as tmp:
            activity_file = Path(tmp) / "activity.json"
            today = date(2026, 12, 7)
            d1 = (today - timedelta(days=2)).isoformat()
            d2 = (today - timedelta(days=1)).isoformat()
            d0 = today.isoformat()
            ledger = {
                "schemaVersion": 1,
                "days": {
                    (today - timedelta(days=10)).isoformat(): {
                        "totalSeconds": 9000,
                        "apps": {"com.apple.Safari": {"name": "Safari", "seconds": 9000}},
                    },
                    d1: {
                        "totalSeconds": 8000,
                        "apps": {
                            "company.thebrowser.Browser": {"name": "Arc", "seconds": 5000},
                            "com.ignored.App": {"name": "IgnoredApp", "seconds": 3000},
                        },
                    },
                    d2: {
                        "totalSeconds": 7600,
                        "apps": {"com.apple.dt.Xcode": {"name": "Xcode", "seconds": 7600}},
                    },
                    d0: {
                        "totalSeconds": 15000,
                        "apps": {
                            "company.thebrowser.Browser": {"name": "Arc", "seconds": 10000},
                            "com.todesktop.230313mzl4w4u92": {"name": "Cursor", "seconds": 5000},
                        },
                    },
                },
            }
            activity_file.write_text(json.dumps(ledger), encoding="utf-8")
            snap = MODULE.build_snapshot(
                activity_file,
                {"weeksToShow": 16, "productiveSeconds": 7200, "excludedApps": {"ignoredapp"}},
                mode="workbench",
                today=today,
            )
            self.assertEqual(snap["heatmap"]["weeks"], 24)
            self.assertEqual(len(snap["heatmap"]["days"]), 24 * 7)
            self.assertEqual(snap["heatmap"]["currentStreak"], 2)
            self.assertEqual(snap["heatmap"]["bestStreak"], 2)
            self.assertEqual(snap["heatmap"]["productiveDays"], 3)
            self.assertEqual(snap["state"]["todayFormatted"], "4h 10m")
            self.assertEqual(snap["items"][0]["label"], "Arc")
            self.assertEqual(snap["state"]["topApps7d"][0]["name"], "Arc")

    def test_clear_history_resets_ledger(self):
        with tempfile.TemporaryDirectory() as tmp:
            activity_file = Path(tmp) / "activity.json"
            activity_file.write_text(json.dumps({"schemaVersion": 1, "days": {"2026-12-07": {"totalSeconds": 60}}}), encoding="utf-8")
            res = MODULE.clear_history(activity_file)
            self.assertTrue(res["ok"])
            loaded = json.loads(activity_file.read_text(encoding="utf-8"))
            self.assertEqual(loaded["days"], {})


if __name__ == "__main__":
    unittest.main()
