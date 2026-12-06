#!/usr/bin/env python3
"""Comprehensive unit test suite for EdgeDeck official system-controls extension."""

from __future__ import annotations

import importlib.util
import json
import os
import stat
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

EXT_ROOT = Path(__file__).resolve().parent.parent
CONTROLS_PATH = EXT_ROOT / "controls.py"
MANIFEST_PATH = EXT_ROOT / "manifest.json"
WORKBENCH_PATH = EXT_ROOT / "workbench" / "index.html"


def _load_controls_module():
    spec = importlib.util.spec_from_file_location("edgedeck_system_controls", CONTROLS_PATH)
    assert spec is not None and spec.loader is not None
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


controls = _load_controls_module()


class TestManifestAndSecurity(unittest.TestCase):
    def test_manifest_v2_structure_and_closed_primitives(self) -> None:
        manifest = json.loads(MANIFEST_PATH.read_text(encoding="utf-8"))
        self.assertEqual(manifest["schemaVersion"], 2)
        self.assertEqual(manifest["id"], "system-controls")
        self.assertEqual(manifest["order"], 15)
        self.assertEqual(manifest["pinTo"], ["drawer"])
        self.assertEqual(manifest["statusAction"], "status")
        self.assertTrue(manifest["hasWorkbench"])
        self.assertEqual(
            manifest["quickActionIDs"],
            ["toggle-caffeinate", "toggle-hidden-files", "clear-clipboard"],
        )

        action_ids = {a["id"] for a in manifest["actions"]}
        self.assertIn(manifest["statusAction"], action_ids)
        for qid in manifest["quickActionIDs"]:
            self.assertIn(qid, action_ids)

        schema = manifest["configSchema"]
        allowed_types = {"boolean", "number", "enum", "multiSelect", "string"}
        seen_types = set()
        seen_keys = set()
        for field in schema:
            self.assertIn(field["type"], allowed_types)
            seen_types.add(field["type"])
            seen_keys.add(field["key"])
            self.assertIn("defaultValue", field)

        self.assertEqual(seen_types, allowed_types)
        for required_key in (
            "enabledModules",
            "caffeinateMinutes",
            "showProxyAddress",
            "compactCardMode",
            "customSettingsLabel",
        ):
            self.assertIn(required_key, seen_keys)

    def test_files_exist_executable_and_strict_csp(self) -> None:
        self.assertTrue(CONTROLS_PATH.is_file())
        mode = CONTROLS_PATH.stat().st_mode
        self.assertTrue(bool(mode & stat.S_IXUSR), "controls.py must be executable")
        self.assertTrue(WORKBENCH_PATH.is_file())

        html = WORKBENCH_PATH.read_text(encoding="utf-8")
        self.assertIn("default-src 'none'", html)
        self.assertIn("style-src 'unsafe-inline'", html)
        self.assertIn("script-src 'unsafe-inline'", html)
        self.assertIn("window.edgedeck", html)
        self.assertIn("runAction", html)
        self.assertIn("getConfig", html)

    def test_zero_tcc_static_audit(self) -> None:
        py_src = CONTROLS_PATH.read_text(encoding="utf-8")
        # Exclude docstring comment lines when checking forbidden runtime invocations
        code_lines = [
            line for line in py_src.splitlines()
            if not line.strip().startswith("#") and "NEVER calls" not in line
        ]
        code_only = "\n".join(code_lines)
        for forbidden in ("osascript", "System Events", "CGSSetAppearance", "CGEventTap", "shell=True"):
            self.assertNotIn(forbidden, code_only)


class TestConfigParsing(unittest.TestCase):
    def test_defaults_when_env_empty(self) -> None:
        cfg = controls.load_config({})
        self.assertEqual(cfg["enabledModules"], list(controls.ALL_MODULES))
        self.assertEqual(cfg["caffeinateMinutes"], 60)
        self.assertTrue(cfg["showProxyAddress"])
        self.assertFalse(cfg["compactCardMode"])
        self.assertEqual(cfg["customSettingsLabel"], "系统设置")

    def test_env_json_parsing_and_clamping(self) -> None:
        raw = {
            "enabledModules": ["caffeinate", "invalid_mod", "caffeinate", "clipboard"],
            "caffeinateMinutes": 999,
            "defaultSettingsTarget": "PRIVACY",
            "showProxyAddress": False,
            "compactCardMode": True,
            "customSettingsLabel": "  " + ("A" * 50) + "  ",
        }
        cfg = controls.load_config({"EDGEDECK_EXT_CONFIG_JSON": json.dumps(raw)})
        self.assertEqual(cfg["enabledModules"], ["caffeinate", "clipboard"])
        self.assertEqual(cfg["caffeinateMinutes"], 480)
        self.assertEqual(cfg["defaultSettingsTarget"], "privacy")
        self.assertFalse(cfg["showProxyAddress"])
        self.assertTrue(cfg["compactCardMode"])
        self.assertEqual(cfg["customSettingsLabel"], "A" * 32)

    def test_caffeinate_minutes_zero_and_min_bounds(self) -> None:
        self.assertEqual(controls.sanitize_config({"caffeinateMinutes": 0})["caffeinateMinutes"], 0)
        self.assertEqual(controls.sanitize_config({"caffeinateMinutes": -10})["caffeinateMinutes"], 0)
        self.assertEqual(controls.sanitize_config({"caffeinateMinutes": 5})["caffeinateMinutes"], 15)
        self.assertEqual(controls.sanitize_config({"caffeinateMinutes": True})["caffeinateMinutes"], 60)
        self.assertEqual(controls.sanitize_config({"caffeinateMinutes": float("nan")})["caffeinateMinutes"], 60)

    def test_config_path_fallback_and_symlink_rejection(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            cfg_file = Path(tmp) / "system-controls.json"
            cfg_file.write_text(
                json.dumps({"compactCardMode": True, "caffeinateMinutes": 30, "enabledModules": ["clipboard"]}),
                encoding="utf-8",
            )
            cfg = controls.load_config({"EDGEDECK_EXT_CONFIG_PATH": str(cfg_file)})
            self.assertTrue(cfg["compactCardMode"])
            self.assertEqual(cfg["caffeinateMinutes"], 30)
            self.assertEqual(cfg["enabledModules"], ["clipboard"])

            link_path = Path(tmp) / "link.json"
            link_path.symlink_to(cfg_file)
            cfg_from_link = controls.load_config({"EDGEDECK_EXT_CONFIG_PATH": str(link_path)})
            self.assertFalse(cfg_from_link["compactCardMode"])


class TestNetworkAndProxyParsers(unittest.TestCase):
    SAMPLE_NWI = """Network information

IPv4 network interface information
     en1 : flags      : 0x5 (IPv4,DNS)
           address    : 192.168.1.42
           reach      : 0x00000002 (Reachable)

Network interfaces: en1 utun4
"""

    SAMPLE_PROXY = """<dictionary> {
  HTTPEnable : 1
  HTTPPort : 7890
  HTTPProxy : user:supersecret@127.0.0.1?token=leak
  HTTPSEnable : 1
  HTTPSPort : 7890
  HTTPSProxy : 127.0.0.1
  SOCKSEnable : 1
  SOCKSPort : 7890
  SOCKSProxy : 127.0.0.1
  ProxyAutoConfigEnable : 0
}
"""

    def test_parse_scutil_nwi(self) -> None:
        parsed = controls.parse_scutil_nwi(self.SAMPLE_NWI)
        self.assertTrue(parsed["online"])
        self.assertEqual(parsed["primaryInterface"], "en1")
        self.assertEqual(parsed["primaryIP"], "192.168.1.42")
        self.assertTrue(parsed["vpnActive"])
        self.assertEqual(parsed["vpnInterfaces"], ["utun4"])

    def test_parse_scutil_proxy_sanitizes_and_masks(self) -> None:
        visible = controls.parse_scutil_proxy(self.SAMPLE_PROXY, show_address=True)
        self.assertTrue(visible["enabled"])
        self.assertEqual(visible["protocols"], ["HTTP", "HTTPS", "SOCKS"])
        self.assertEqual(visible["endpoints"], ["127.0.0.1:7890"])
        self.assertNotIn("supersecret", visible["summary"])
        self.assertNotIn("leak", visible["summary"])

        masked = controls.parse_scutil_proxy(self.SAMPLE_PROXY, show_address=False)
        self.assertTrue(masked["enabled"])
        self.assertEqual(masked["endpoints"], [])
        self.assertNotIn("127.0.0.1", masked["summary"])
        self.assertNotIn("7890", masked["summary"])


class TestStatusAndActionRouting(unittest.TestCase):
    def test_status_schema_and_module_filtering(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            env = {
                "EDGEDECK_SYSTEM_CONTROLS_STATE_FILE": str(Path(tmp) / "caff.json"),
                "EDGEDECK_EXT_CONFIG_JSON": json.dumps({
                    "enabledModules": ["caffeinate", "settings_links"],
                    "compactCardMode": True,
                    "defaultSettingsTarget": "sound",
                    "customSettingsLabel": "快捷偏好",
                }),
            }
            code, payload = controls.dispatch(["controls.py", "status"], env=env)
            self.assertEqual(code, 0)
            for key in ("badge", "tone", "summary", "metrics", "items", "updatedAt"):
                self.assertIn(key, payload)
            self.assertIsInstance(payload["metrics"], list)
            self.assertLessEqual(len(payload["metrics"]), 3)

            item_ids = [item["id"] for item in payload["items"]]
            self.assertIn("mod-caffeinate", item_ids)
            self.assertIn("settings-sound", item_ids)
            self.assertNotIn("mod-hidden-files", item_ids)
            self.assertNotIn("mod-network-proxy", item_ids)
            self.assertNotIn("mod-clipboard", item_ids)

            sound_row = next(i for i in payload["items"] if i["id"] == "settings-sound")
            self.assertTrue(sound_row["label"].startswith("快捷偏好"))

    def test_open_settings_allowlist_and_rejection(self) -> None:
        for target, meta in controls.SETTINGS_ALLOWLIST.items():
            env = {
                "EDGEDECK_DRY_RUN": "1",
                "EDGEDECK_EXT_PARAMS_JSON": json.dumps({"target": target}),
            }
            code, payload = controls.dispatch(["controls.py", "open-settings"], env=env)
            self.assertEqual(code, 0)
            self.assertTrue(payload["ok"])
            self.assertEqual(payload["url"], meta["url"])
            self.assertTrue(payload["url"].startswith("x-apple.systempreferences:"))

        invalid_targets = [
            "",
            "https://example.com",
            "file:///etc/passwd",
            "x-apple.systempreferences:com.apple.Appearance-Settings.extension",
            "../privacy",
            "sound; rm -rf /",
        ]
        for bad in invalid_targets:
            env = {
                "EDGEDECK_DRY_RUN": "1",
                "EDGEDECK_EXT_PARAMS_JSON": json.dumps({"target": bad}),
            }
            code, payload = controls.dispatch(["controls.py", "open-settings"], env=env)
            self.assertEqual(code, 2, f"Expected rejection for {bad!r}")
            self.assertFalse(payload["ok"])
            self.assertIn("allowedTargets", payload)

    def test_caffeinate_dry_run_commands_and_stop_path(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            state_path = Path(tmp) / "caff.json"
            my_pid = str(os.getpid())

            # Start timed + host-bound
            env = {
                "EDGEDECK_DRY_RUN": "1",
                "EDGEDECK_HOST_PID": my_pid,
                "EDGEDECK_SYSTEM_CONTROLS_STATE_FILE": str(state_path),
                "EDGEDECK_EXT_CONFIG_JSON": json.dumps({"caffeinateMinutes": 90}),
            }
            code, payload = controls.dispatch(["controls.py", "toggle-caffeinate"], env=env)
            self.assertEqual(code, 0)
            self.assertTrue(payload["ok"])
            self.assertTrue(payload["active"])
            self.assertEqual(payload["command"], ["/usr/bin/caffeinate", "-di", "-t", "5400", "-w", my_pid])

            # Start indefinite (0 minutes)
            env["EDGEDECK_EXT_CONFIG_JSON"] = json.dumps({"caffeinateMinutes": 0})
            code, payload = controls.dispatch(["controls.py", "toggle-caffeinate"], env=env)
            self.assertEqual(code, 0)
            self.assertEqual(payload["command"], ["/usr/bin/caffeinate", "-di", "-w", my_pid])

            # Stop existing tracked state (dry-run)
            state_path.write_text(json.dumps({"pid": 999999, "minutes": 60}), encoding="utf-8")
            code, payload = controls.dispatch(["controls.py", "toggle-caffeinate"], env=env)
            self.assertEqual(code, 0)
            self.assertFalse(payload["active"])
            self.assertEqual(payload["stoppedPid"], 999999)

    def test_other_actions_dry_run_and_unknown_action(self) -> None:
        env = {"EDGEDECK_DRY_RUN": "1"}
        with mock.patch.object(controls, "get_hidden_files_state", return_value=False):
            code, payload = controls.dispatch(["controls.py", "toggle-hidden-files"], env=env)
            self.assertEqual(code, 0)
            self.assertTrue(payload["showHiddenFiles"])
            self.assertEqual(
                payload["command"],
                ["/usr/bin/defaults", "write", "com.apple.finder", "AppleShowAllFiles", "-bool", "true"],
            )

        code, payload = controls.dispatch(["controls.py", "clear-clipboard"], env=env)
        self.assertEqual(code, 0)
        self.assertTrue(payload["ok"])
        self.assertTrue(payload["cleared"])

        code, payload = controls.dispatch(["controls.py", "nonexistent-action"], env=env)
        self.assertEqual(code, 2)
        self.assertFalse(payload["ok"])

    def test_subprocess_cli_dry_run_end_to_end(self) -> None:
        env = dict(os.environ)
        env["EDGEDECK_DRY_RUN"] = "1"
        env["EDGEDECK_EXT_PARAMS_JSON"] = json.dumps({"target": "displays"})
        res = subprocess.run(
            [str(CONTROLS_PATH), "open-settings"],
            env=env,
            capture_output=True,
            text=True,
            timeout=5,
            check=False,
        )
        self.assertEqual(res.returncode, 0, msg=res.stderr)
        data = json.loads(res.stdout)
        self.assertTrue(data["ok"])
        self.assertEqual(data["target"], "displays")


if __name__ == "__main__":
    unittest.main()
