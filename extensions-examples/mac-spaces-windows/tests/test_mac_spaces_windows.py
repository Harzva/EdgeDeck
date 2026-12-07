import importlib.util
import json
import os
from pathlib import Path
import plistlib
import stat
import tempfile
import unittest

MODULE_PATH = Path(__file__).resolve().parent.parent / "spaces_windows.py"
SPEC = importlib.util.spec_from_file_location("spaces_windows", MODULE_PATH)
MODULE = importlib.util.module_from_spec(SPEC)
assert SPEC is not None and SPEC.loader is not None
SPEC.loader.exec_module(MODULE)

SAMPLE_LSAPPINFO = """\
 1) "loginwindow" ASN:0x0-0x1001:
    bundleID="com.apple.loginwindow"
    bundle path="/System/Library/CoreServices/loginwindow.app"
    pid = 175 type="UIElement" flavor=3
 2) "universalaccessd" ASN:0x0-0x8008:
    bundleID=[ NULL ]
    bundle path="/usr/sbin/universalaccessd"
    pid = 452 type="BackgroundOnly" flavor=3
 3) "Safari" ASN:0x0-0xe00e: (in front)
    bundleID="com.apple.Safari"
    bundle path="/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app"
    pid = 510 type="Foreground" flavor=3
 4) "Notes" ASN:0x0-0xf00f:
    bundleID="com.apple.Notes"
    bundle path="/System/Applications/Notes.app"
    pid = 620 type="Foreground" flavor=3
 5) "MenuBarHelper" ASN:0x0-0x1010:
    bundleID="com.example.menubar"
    bundle path="/Applications/MenuBarHelper.app"
    pid = 730 type="UIElement" flavor=3
"""


class MacSpacesWindowsTests(unittest.TestCase):
    def test_missing_and_corrupt_spaces_plist_gracefully_degrade(self):
        with tempfile.TemporaryDirectory() as tmp:
            missing = Path(tmp) / "does-not-exist.plist"
            info = MODULE.read_spaces_configuration(missing)
            self.assertFalse(info["available"])
            self.assertEqual(info["displays"], [])
            self.assertEqual(info["totalSpaces"], 0)

            corrupt = Path(tmp) / "corrupt.plist"
            corrupt.write_bytes(b"not-a-valid-plist")
            info2 = MODULE.read_spaces_configuration(corrupt)
            self.assertFalse(info2["available"])
            self.assertEqual(info2["displays"], [])

    def test_valid_spaces_plist_filters_collapsed_monitors(self):
        with tempfile.TemporaryDirectory() as tmp:
            plist_file = Path(tmp) / "com.apple.spaces.plist"
            payload = {
                "SpacesDisplayConfiguration": {
                    "Management Data": {
                        "Monitors": [
                            {
                                "Display Identifier": "Main",
                                "Current Space": {"ManagedSpaceID": 2},
                                "Spaces": [
                                    {"ManagedSpaceID": 1, "type": 0},
                                    {"ManagedSpaceID": 2, "type": 0},
                                    {"ManagedSpaceID": 3, "type": 4},
                                ],
                            },
                            {
                                "Display Identifier": "OLD-DISCONNECTED-UUID",
                                "Collapsed Space": {"ManagedSpaceID": 99},
                            },
                        ]
                    }
                }
            }
            plist_file.write_bytes(plistlib.dumps(payload))
            info = MODULE.read_spaces_configuration(plist_file)
            self.assertTrue(info["available"])
            self.assertEqual(len(info["displays"]), 1)
            self.assertEqual(info["totalSpaces"], 3)
            spaces = info["displays"][0]["spaces"]
            self.assertFalse(spaces[0]["isCurrent"])
            self.assertTrue(spaces[1]["isCurrent"])
            self.assertEqual(spaces[2]["typeLabel"], "全屏应用")

    def test_lsappinfo_parser_filtering_and_frontmost(self):
        fg_only = MODULE.parse_lsappinfo_apps(SAMPLE_LSAPPINFO, hide_background_agents=True)
        self.assertEqual([a["name"] for a in fg_only], ["Safari", "Notes"])
        self.assertTrue(fg_only[0]["isFront"])
        self.assertEqual(fg_only[0]["bundleID"], "com.apple.Safari")

        with_agents = MODULE.parse_lsappinfo_apps(SAMPLE_LSAPPINFO, hide_background_agents=False)
        names = [a["name"] for a in with_agents]
        self.assertIn("MenuBarHelper", names)
        self.assertNotIn("universalaccessd", names)

    def test_scene_save_load_activate_delete_and_permissions(self):
        with tempfile.TemporaryDirectory() as tmp:
            scenes_file = Path(tmp) / "scenes.json"
            code, saved = MODULE.action_save_scene(
                {
                    "name": "编码工作区",
                    "apps": [
                        {"bundleID": "com.apple.Safari", "name": "Safari"},
                        {"bundleID": "com.apple.Terminal", "name": "Terminal"},
                    ],
                },
                scenes_file,
            )
            self.assertEqual(code, 0)
            self.assertTrue(saved["ok"])
            self.assertTrue(scenes_file.is_file())
            mode = stat.S_IMODE(os.stat(scenes_file).st_mode)
            self.assertEqual(mode, 0o600)

            loaded = MODULE.load_scenes(scenes_file)
            self.assertEqual(len(loaded), 1)
            self.assertEqual(loaded[0]["name"], "编码工作区")

            act_code, act_res = MODULE.action_activate_scene(
                {"name": "编码工作区", "dryRun": True},
                scenes_file,
            )
            self.assertEqual(act_code, 0)
            self.assertEqual(
                act_res["commands"],
                [
                    ["/usr/bin/open", "-b", "com.apple.Safari"],
                    ["/usr/bin/open", "-b", "com.apple.Terminal"],
                ],
            )

            del_code, del_res = MODULE.action_delete_scene({"name": "编码工作区"}, scenes_file)
            self.assertEqual(del_code, 0)
            self.assertTrue(del_res["ok"])
            self.assertEqual(MODULE.load_scenes(scenes_file), [])

    def test_snapshot_schema_and_validation(self):
        with tempfile.TemporaryDirectory() as tmp:
            snap = MODULE.build_snapshot(
                {"hideBackgroundAgents": True},
                mode="workbench",
                plist_path=Path(tmp) / "missing.plist",
                scenes_path=Path(tmp) / "scenes.json",
                lsappinfo_text=SAMPLE_LSAPPINFO,
            )
            self.assertIn("badge", snap)
            self.assertIn("metrics", snap)
            self.assertIn("items", snap)
            self.assertIn("state", snap)
            self.assertIn("零权限版", snap["state"]["honestNotice"])
            self.assertEqual(snap["state"]["frontApp"], "Safari")

            bad_code, _ = MODULE.action_activate_app({"name": "-bad-flag", "dryRun": True})
            self.assertEqual(bad_code, 2)

            mc_code, mc_res = MODULE.action_mission_control({"dryRun": True})
            self.assertEqual(mc_code, 0)
            self.assertEqual(mc_res["command"], ["/usr/bin/open", "-a", "Mission Control"])


if __name__ == "__main__":
    unittest.main()
