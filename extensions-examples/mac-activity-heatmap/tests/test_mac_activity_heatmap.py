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
            self.assertIn("runningAppsUptime", snap["state"])
            self.assertIsInstance(snap["state"]["runningAppsUptime"], list)

    def test_clear_history_resets_ledger(self):
        with tempfile.TemporaryDirectory() as tmp:
            activity_file = Path(tmp) / "activity.json"
            activity_file.write_text(json.dumps({"schemaVersion": 1, "days": {"2026-12-07": {"totalSeconds": 60}}}), encoding="utf-8")
            res = MODULE.clear_history(activity_file)
            self.assertTrue(res["ok"])
            loaded = json.loads(activity_file.read_text(encoding="utf-8"))
            self.assertEqual(loaded["days"], {})

    def test_parse_etime_seconds_and_uptime_formatting(self):
        self.assertEqual(MODULE.parse_etime_seconds("04:30"), 270)
        self.assertEqual(MODULE.parse_etime_seconds("03:15:10"), 3 * 3600 + 15 * 60 + 10)
        self.assertEqual(MODULE.parse_etime_seconds("2-04:05:00"), 2 * 86400 + 4 * 3600 + 5 * 60)
        self.assertEqual(MODULE.parse_etime_seconds("bad"), 0)
        self.assertEqual(MODULE.format_uptime_duration(2 * 86400 + 4 * 3600 + 10), "2d 4h")
        self.assertEqual(MODULE.format_uptime_duration(3 * 3600 + 15 * 60), "3h 15m")

    def test_collect_running_apps_uptime_aggregates_helpers_and_flags(self):
        sample_ps = "\n".join([
            "  PID     ELAPSED    RSS COMM",
            "  101   2-04:00:00 600000 /Applications/BrowserApp.app/Contents/MacOS/BrowserApp",
            "  102     01:00:00 600000 /Applications/BrowserApp.app/Contents/Frameworks/BrowserApp Helper.app/Contents/MacOS/BrowserApp Helper",
            "  201     03:15:00 102400 /System/Applications/Notes.app/Contents/MacOS/Notes",
            "  301     05:00:00  20480 /System/Library/CoreServices/WindowManager.app/Contents/MacOS/WindowManager",
            "  401     00:45:00  51200 /Applications/IgnoredApp.app/Contents/MacOS/IgnoredApp",
        ])
        apps = MODULE.collect_running_apps_uptime(excluded_apps={"ignoredapp"}, ps_text=sample_ps)
        self.assertEqual([a["name"] for a in apps], ["BrowserApp", "Notes"])
        browser = apps[0]
        self.assertEqual(browser["uptimeLabel"], "2d 4h")
        self.assertEqual(browser["processCount"], 2)
        self.assertAlmostEqual(browser["rssMB"], round(1200000 / 1024.0, 1), places=1)
        self.assertTrue(browser["isLongRunning"])
        self.assertTrue(browser["isHighMemory"])

        notes = apps[1]
        self.assertEqual(notes["uptimeLabel"], "3h 15m")
        self.assertFalse(notes["isLongRunning"])
        self.assertFalse(notes["isHighMemory"])

    def test_rust_l1_native_binary_manifest_and_contract_parity(self):
        import stat
        import subprocess

        ext_root = MODULE_PATH.parent
        manifest = json.loads((ext_root / "manifest.json").read_text(encoding="utf-8"))
        bin_rel = "bin/edgedeck-activity-heatmap"
        for action in manifest["actions"]:
            self.assertEqual(action["path"], bin_rel, action["id"])
        bin_path = ext_root / bin_rel
        self.assertTrue(bin_path.is_file() and not bin_path.is_symlink())
        self.assertTrue(os.access(bin_path, os.X_OK))

        sample_ps = "\n".join([
            "  PID     ELAPSED    RSS COMM",
            "  101   2-04:00:00 600000 /Applications/BrowserApp.app/Contents/MacOS/BrowserApp",
            "  102     01:00:00 600000 /Applications/BrowserApp.app/Contents/Frameworks/BrowserApp Helper.app/Contents/MacOS/BrowserApp Helper",
            "  201     03:15:00 102400 /System/Applications/Notes.app/Contents/MacOS/Notes",
            "  401     00:45:00  51200 /Applications/IgnoredApp.app/Contents/MacOS/IgnoredApp",
        ])

        today = date(2026, 12, 7)
        ledger = {
            "schemaVersion": 1,
            "days": {
                (today - timedelta(days=10)).isoformat(): {
                    "totalSeconds": 9000,
                    "apps": {"com.apple.Safari": {"name": "Safari", "seconds": 9000}},
                },
                (today - timedelta(days=2)).isoformat(): {
                    "totalSeconds": 8000,
                    "apps": {
                        "company.thebrowser.Browser": {"name": "Arc", "seconds": 5000},
                        "com.ignored.App": {"name": "IgnoredApp", "seconds": 3000},
                    },
                },
                (today - timedelta(days=1)).isoformat(): {
                    "totalSeconds": 7600,
                    "apps": {"com.apple.dt.Xcode": {"name": "Xcode", "seconds": 7600}},
                },
                today.isoformat(): {
                    "totalSeconds": 15000,
                    "apps": {
                        "company.thebrowser.Browser": {"name": "Arc", "seconds": 10000},
                        "com.cursor.App": {"name": "Cursor", "seconds": 5000},
                    },
                },
            },
        }

        with tempfile.TemporaryDirectory() as tmp:
            data_dir = Path(tmp) / "data"
            data_dir.mkdir()
            activity_file = data_dir / "activity.json"
            activity_file.write_text(json.dumps(ledger), encoding="utf-8")
            ps_file = Path(tmp) / "sample_ps.txt"
            ps_file.write_text(sample_ps, encoding="utf-8")

            env = {
                **os.environ,
                "EDGEDECK_WIDGET_DATA_DIR": str(data_dir),
                "EDGEDECK_EXT_CONFIG_JSON": json.dumps(
                    {"weeksToShow": 16, "productiveMinutes": 120, "excludedApps": "IgnoredApp"}
                ),
            }
            py_cfg = {"weeksToShow": 16, "productiveSeconds": 7200, "excludedApps": {"ignoredapp"}}

            # 1. Card mode parity
            py_card = MODULE.build_snapshot(activity_file, py_cfg, mode="card", today=today)
            rs_card_proc = subprocess.run(
                [str(bin_path), "status", "--mode", "card", "--today", today.isoformat()],
                env=env,
                capture_output=True,
                text=True,
                timeout=5,
                check=True,
            )
            rs_card = json.loads(rs_card_proc.stdout)
            py_card.pop("updatedAt", None)
            rs_card.pop("updatedAt", None)
            self.assertEqual(rs_card, py_card)

            # 2. Workbench mode parity (including 168-day grid, 7d/30d leaderboards & ps uptime)
            py_wb = MODULE.build_snapshot(activity_file, py_cfg, mode="workbench", today=today)
            py_wb["state"]["runningAppsUptime"] = MODULE.collect_running_apps_uptime(
                excluded_apps={"ignoredapp"}, ps_text=sample_ps
            )
            rs_wb_proc = subprocess.run(
                [
                    str(bin_path),
                    "status",
                    "--mode",
                    "workbench",
                    "--today",
                    today.isoformat(),
                    "--ps-file",
                    str(ps_file),
                ],
                env=env,
                capture_output=True,
                text=True,
                timeout=5,
                check=True,
            )
            rs_wb = json.loads(rs_wb_proc.stdout)
            py_wb.pop("updatedAt", None)
            rs_wb.pop("updatedAt", None)
            self.assertEqual(rs_wb, py_wb)

            # 3. Live zero-subprocess Darwin kernel uptime path + clear_history 0600 check
            live_proc = subprocess.run(
                [str(bin_path), "status", "--mode", "workbench"],
                env=env,
                capture_output=True,
                text=True,
                timeout=5,
                check=True,
            )
            live_snap = json.loads(live_proc.stdout)
            self.assertIsInstance(live_snap["state"]["runningAppsUptime"], list)

            clr_proc = subprocess.run(
                [str(bin_path), "clear_history"],
                env=env,
                capture_output=True,
                text=True,
                timeout=5,
                check=True,
            )
            self.assertTrue(json.loads(clr_proc.stdout)["ok"])
            self.assertEqual(stat.S_IMODE(activity_file.stat().st_mode), 0o600)
            self.assertEqual(json.loads(activity_file.read_text(encoding="utf-8"))["days"], {})


if __name__ == "__main__":
    unittest.main()
