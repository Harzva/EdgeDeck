#!/usr/bin/env python3
"""Unit & Rust L1 parity tests for EdgeDeck official mac-task-manager extension."""

from __future__ import annotations

import importlib.util
import json
import os
import signal
import stat
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest import mock

EXT_ROOT = Path(__file__).resolve().parent.parent
SCRIPT_PATH = EXT_ROOT / "task_manager.py"
BIN_PATH = EXT_ROOT / "bin" / "edgedeck-task-manager"
MANIFEST_PATH = EXT_ROOT / "manifest.json"
WORKBENCH_PATH = EXT_ROOT / "workbench" / "index.html"


def _load_module():
    spec = importlib.util.spec_from_file_location("edgedeck_mac_task_manager", SCRIPT_PATH)
    assert spec is not None and spec.loader is not None
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


tm = _load_module()

SAMPLE_VM_STAT = """Mach Virtual Memory Statistics: (page size of 16384 bytes)
Pages free:                                   100000.
Pages active:                                 200000.
Pages inactive:                               150000.
Pages speculative:                             20000.
Pages wired down:                             200000.
Pages purgeable:                                5000.
File-backed pages:                            150000.
Anonymous pages:                              300000.
Pages occupied by compressor:                 100000.
"""

SAMPLE_LSAPPINFO = """ 1) "Google Chrome" ASN:0x0-0x1001:
    bundleID="com.google.Chrome"
    bundle path="/Applications/Google Chrome.app"
    pid = 1200 type="Foreground" flavor=3
 2) "Notes" ASN:0x0-0x1002:
    bundleID="com.apple.Notes"
    bundle path="/System/Applications/Notes.app"
    pid = 1300 type="Foreground" flavor=3
 3) "Raycast" ASN:0x0-0x1003:
    bundleID="com.raycast.macos"
    bundle path="/Applications/Raycast.app"
    pid = 1400 type="UIElement" flavor=3
 4) "HelperAgent" ASN:0x0-0x1004:
    bundleID="com.example.agent"
    bundle path="/usr/local/bin/helper-agent"
    pid = 1450 type="BackgroundOnly" flavor=3
"""

SAMPLE_PS = "\n".join([
    "    1     0    8192   0.5 root             launchd",
    "  120     1  921600   2.0 root             mds_stores",
    "  180     1  358400   0.3 _windowserver    WindowServer",
    " 1200     1  512000   4.5 mac              /Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
    " 1201  1200 1024000  12.0 mac              /Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Versions/131/Helpers/Google Chrome Helper (Renderer).app/Contents/MacOS/Google Chrome Helper (Renderer)",
    " 1202  1200  716800   3.5 mac              /Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Versions/131/Helpers/Google Chrome Helper (GPU).app/Contents/MacOS/Google Chrome Helper (GPU)",
    " 1300     1 1228800   1.0 mac              /System/Applications/Notes.app/Contents/MacOS/Notes",
    " 1400     1  409600   0.8 mac              /Applications/Raycast.app/Contents/MacOS/Raycast",
    " 1450     1  102400   0.2 mac              /usr/local/bin/helper-agent",
    " 2100     1  921600  18.0 mac              /opt/homebrew/bin/ollama",
    " 2200     1  153600   1.2 mac              python3",
])


class TestManifestAndSecurity(unittest.TestCase):
    def test_manifest_v2_and_closed_primitives(self) -> None:
        manifest = json.loads(MANIFEST_PATH.read_text(encoding="utf-8"))
        self.assertEqual(manifest["schemaVersion"], 2)
        self.assertEqual(manifest["id"], "mac-task-manager")
        self.assertEqual(manifest["order"], 12)
        self.assertEqual(manifest["icon"], "memorychip")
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
                "appAnomalyThresholdMB",
                "bgHighlightThresholdMB",
                "bgAnomalyThresholdMB",
                "topN",
                "includeSystemDaemons",
                "groupByAppBundle",
            },
        )

        actions = {a["id"]: a for a in manifest["actions"]}
        self.assertIn("status", actions)
        self.assertIn("terminate-pid", actions)
        self.assertEqual(actions["status"]["path"], "bin/edgedeck-task-manager")
        self.assertEqual(actions["terminate-pid"]["path"], "bin/edgedeck-task-manager")
        self.assertTrue(actions["status"]["readOnly"])
        self.assertFalse(actions["status"]["allowURLTrigger"])
        self.assertFalse(actions["terminate-pid"]["readOnly"])
        self.assertFalse(actions["terminate-pid"]["allowURLTrigger"])

    def test_executable_csp_and_zero_tcc_audit(self) -> None:
        self.assertTrue(BIN_PATH.exists(), "Rust L1 binary bin/edgedeck-task-manager must exist")
        self.assertFalse(BIN_PATH.is_symlink(), "Extension binary must be a regular file, never a symlink")
        self.assertTrue(bool(BIN_PATH.stat().st_mode & stat.S_IXUSR))
        self.assertLess(BIN_PATH.stat().st_size, 1_048_576, "Stripped LTO binary must stay < 1 MB")

        html = WORKBENCH_PATH.read_text(encoding="utf-8")
        self.assertIn("default-src 'none'", html)
        self.assertIn("style-src 'unsafe-inline'", html)
        self.assertIn("script-src 'unsafe-inline'", html)
        self.assertIn("[hidden] { display: none !important; }", html)
        self.assertIn("window.edgedeck", html)

        src = SCRIPT_PATH.read_text(encoding="utf-8")
        for forbidden in ("osascript", "System Events", "sudo", "shell=True"):
            self.assertNotIn(forbidden, src)


class TestConfigAndAggregation(unittest.TestCase):
    def test_config_clamping_and_file_loading(self) -> None:
        cfg = tm.load_config({
            "EDGEDECK_EXT_CONFIG_JSON": json.dumps({
                "appAnomalyThresholdMB": 99999,
                "bgHighlightThresholdMB": 10,
                "bgAnomalyThresholdMB": 50000,
                "topN": 1,
                "includeSystemDaemons": False,
                "groupByAppBundle": False,
            })
        })
        self.assertEqual(cfg["appAnomalyThresholdMB"], 8192)
        self.assertEqual(cfg["bgHighlightThresholdMB"], 100)
        self.assertEqual(cfg["bgAnomalyThresholdMB"], 4096)
        self.assertEqual(cfg["topN"], 5)
        self.assertFalse(cfg["includeSystemDaemons"])
        self.assertFalse(cfg["groupByAppBundle"])

        with tempfile.TemporaryDirectory() as tmp:
            p = Path(tmp) / "cfg.json"
            p.write_text(json.dumps({"appAnomalyThresholdMB": 1024, "topN": 20}), encoding="utf-8")
            cfg2 = tm.load_config({"EDGEDECK_EXT_CONFIG_PATH": str(p)})
            self.assertEqual(cfg2["appAnomalyThresholdMB"], 1024)
            self.assertEqual(cfg2["topN"], 20)

    def _sample_telemetry(self, *, total_gb: int = 32, lsappinfo_text: str = SAMPLE_LSAPPINFO):
        return {
            "systemMemory": tm.parse_system_memory(str(total_gb * 1024 * 1024 * 1024), SAMPLE_VM_STAT),
            "processes": tm.parse_ps_output(SAMPLE_PS),
            "lsappinfo": tm.parse_lsappinfo(lsappinfo_text),
        }

    def test_app_helper_aggregation_and_anomaly_rules(self) -> None:
        cfg = tm.sanitize_config(None)
        snap = tm.build_snapshot(self._sample_telemetry(total_gb=32), cfg, env={})
        st = snap["state"]

        chrome = next(a for a in st["apps"] if a["name"] == "Google Chrome")
        self.assertEqual(chrome["processCount"], 3)
        self.assertAlmostEqual(chrome["totalMB"], 2200.0, places=1)
        self.assertAlmostEqual(chrome["cpuPercent"], 20.0, places=1)
        self.assertEqual(chrome["primaryPID"], 1200)
        self.assertEqual(chrome["pids"], [1200, 1201, 1202])
        self.assertEqual(chrome["bundlePath"], "/Applications/Google Chrome.app")
        self.assertEqual(chrome["status"], "anomaly")
        self.assertTrue(chrome["canTerminate"])

        notes = next(a for a in st["apps"] if a["name"] == "Notes")
        self.assertEqual(notes["status"], "watch")

        bg_by_name = {b["name"]: b for b in st["background"]}
        self.assertEqual(bg_by_name["Raycast"]["subcategory"], "ui_element")
        self.assertEqual(bg_by_name["Raycast"]["status"], "heavy")
        self.assertEqual(bg_by_name["helper-agent"]["subcategory"], "ui_element")
        self.assertEqual(bg_by_name["helper-agent"]["status"], "normal")
        self.assertEqual(bg_by_name["ollama"]["subcategory"], "user_service")
        self.assertEqual(bg_by_name["ollama"]["status"], "anomaly")
        self.assertEqual(bg_by_name["mds_stores"]["subcategory"], "system_daemon")
        self.assertEqual(bg_by_name["mds_stores"]["status"], "anomaly")
        self.assertFalse(bg_by_name["mds_stores"]["canTerminate"])
        self.assertFalse(bg_by_name["WindowServer"]["canTerminate"])
        self.assertEqual(st["heavyBackgroundCount"], 4)
        self.assertEqual(st["totalProcesses"], 11)
        self.assertEqual(st["thresholds"]["appAnomalyThresholdMB"], 2048)
        self.assertEqual(len(snap["metrics"]), 4)

    def test_app_share_percent_anomaly_rule(self) -> None:
        cfg = tm.sanitize_config({"appAnomalyThresholdMB": 4096})
        snap = tm.build_snapshot(self._sample_telemetry(total_gb=16), cfg, env={})
        chrome = next(a for a in snap["state"]["apps"] if a["name"] == "Google Chrome")
        self.assertEqual(chrome["status"], "anomaly")
        self.assertGreater(chrome["sharePercent"], 10.0)

    def test_include_system_daemons_toggle_and_ungrouped_mode(self) -> None:
        cfg = tm.sanitize_config({"includeSystemDaemons": False, "groupByAppBundle": False})
        snap = tm.build_snapshot(self._sample_telemetry(), cfg, env={})
        st = snap["state"]

        for bg in st["background"]:
            self.assertNotEqual(bg["subcategory"], "system_daemon")
            self.assertFalse(bg["user"] == "root" or bg["user"].startswith("_"))

        chrome_entries = [a for a in st["apps"] if a["bundlePath"] == "/Applications/Google Chrome.app"]
        self.assertEqual(len(chrome_entries), 3)
        self.assertTrue(all(e["processCount"] == 1 for e in chrome_entries))

    def test_graceful_fallback_when_lsappinfo_fails(self) -> None:
        cfg = tm.sanitize_config(None)
        snap = tm.build_snapshot(self._sample_telemetry(lsappinfo_text=""), cfg, env={})
        app_names = {a["name"] for a in snap["state"]["apps"]}
        self.assertIn("Google Chrome", app_names)
        self.assertIn("Notes", app_names)


class TestTerminatePidSafety(unittest.TestCase):
    def _call(self, params: dict, *, env: dict | None = None, live: dict | None = None):
        merged_env = {"EDGEDECK_EXT_PARAMS_JSON": json.dumps(params)}
        if env:
            merged_env.update(env)
        with mock.patch.object(tm, "lookup_live_process", return_value=live), \
             mock.patch.object(tm.os, "kill") as mock_kill:
            code, payload = tm.dispatch(["task_manager.py", "terminate-pid"], env=merged_env)
            return code, payload, mock_kill

    def test_refuses_pid_at_or_below_100(self) -> None:
        for pid in (0, 1, 50, 100):
            code, payload, kill = self._call({"pid": pid, "expectedName": "foo"})
            self.assertEqual(code, 2)
            self.assertFalse(payload["ok"])
            kill.assert_not_called()

    def test_refuses_self_pid_and_host_pid(self) -> None:
        code1, p1, kill1 = self._call({"pid": os.getpid(), "expectedName": "python3"})
        self.assertEqual(code1, 2)
        self.assertFalse(p1["ok"])
        kill1.assert_not_called()

        code2, p2, kill2 = self._call(
            {"pid": 54321, "expectedName": "EdgeDeck"},
            env={"EDGEDECK_HOST_PID": "54321"},
        )
        self.assertEqual(code2, 2)
        self.assertFalse(p2["ok"])
        kill2.assert_not_called()

    def test_refuses_root_and_underscore_system_users(self) -> None:
        for user in ("root", "_windowserver", "_spotlight"):
            live = {"pid": 3333, "user": user, "comm": "/opt/demo", "name": "demo", "bundlePath": None}
            code, payload, kill = self._call({"pid": 3333, "expectedName": "demo"}, live=live)
            self.assertEqual(code, 2)
            self.assertFalse(payload["ok"])
            kill.assert_not_called()

    def test_refuses_all_critical_process_names(self) -> None:
        for crit in (
            "launchd",
            "WindowServer",
            "Finder",
            "Dock",
            "loginwindow",
            "SystemUIServer",
            "ControlCenter",
            "EdgeDeck",
            "coreaudiod",
            "kernel_task",
        ):
            live = {"pid": 4444, "user": "mac", "comm": crit, "name": crit, "bundlePath": None}
            code, payload, kill = self._call({"pid": 4444, "expectedName": crit}, live=live)
            self.assertEqual(code, 2, f"Must refuse critical process {crit}")
            self.assertFalse(payload["ok"])
            kill.assert_not_called()

    def test_refuses_name_mismatch_and_invalid_params(self) -> None:
        live = {"pid": 6666, "user": "mac", "comm": "/opt/homebrew/bin/node", "name": "node", "bundlePath": None}
        code, payload, kill = self._call({"pid": 6666, "expectedName": "ollama"}, live=live)
        self.assertEqual(code, 2)
        self.assertFalse(payload["ok"])
        kill.assert_not_called()

        code2, payload2, kill2 = self._call({"pid": True, "expectedName": "node"}, live=live)
        self.assertEqual(code2, 2)
        self.assertFalse(payload2["ok"])
        kill2.assert_not_called()

        code3, payload3, kill3 = self._call({"pid": 6666, "expectedName": ""}, live=live)
        self.assertEqual(code3, 2)
        self.assertFalse(payload3["ok"])
        kill3.assert_not_called()

    def test_dry_run_and_gentle_sigterm_for_valid_user_process(self) -> None:
        live = {"pid": 7777, "user": "mac", "comm": "/opt/homebrew/bin/ollama", "name": "ollama", "bundlePath": None}
        code_dry, payload_dry, kill_dry = self._call(
            {"pid": 7777, "expectedName": "ollama", "dryRun": True},
            live=live,
        )
        self.assertEqual(code_dry, 0)
        self.assertTrue(payload_dry["ok"])
        self.assertTrue(payload_dry["dryRun"])
        self.assertEqual(payload_dry["signal"], "SIGTERM")
        kill_dry.assert_not_called()

        code_live, payload_live, kill_live = self._call(
            {"pid": 7777, "expectedName": "ollama", "dryRun": False},
            live=live,
        )
        self.assertEqual(code_live, 0)
        self.assertTrue(payload_live["ok"])
        self.assertTrue(payload_live["terminated"])
        kill_live.assert_called_once_with(7777, signal.SIGTERM)


class TestRustL1CrossEngineParity(unittest.TestCase):
    def test_fixture_snapshot_parity_between_python_and_rust(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            fix = Path(tmp)
            (fix / "memsize.txt").write_text(str(32 * 1024 * 1024 * 1024), encoding="utf-8")
            (fix / "vm_stat.txt").write_text(SAMPLE_VM_STAT, encoding="utf-8")
            (fix / "ps.txt").write_text(SAMPLE_PS, encoding="utf-8")
            (fix / "lsappinfo.txt").write_text(SAMPLE_LSAPPINFO, encoding="utf-8")

            for raw_cfg in (
                {},
                {"appAnomalyThresholdMB": 4096, "includeSystemDaemons": False, "groupByAppBundle": False},
            ):
                env = {
                    **os.environ,
                    "EDGEDECK_EXT_CONFIG_JSON": json.dumps(raw_cfg),
                }
                proc = subprocess.run(
                    [str(BIN_PATH), "status", "--fixture-dir", str(fix)],
                    env=env,
                    capture_output=True,
                    text=True,
                    timeout=5.0,
                    check=False,
                )
                self.assertEqual(proc.returncode, 0, msg=proc.stderr)
                rust_snap = json.loads(proc.stdout)

                py_cfg = tm.sanitize_config(raw_cfg)
                py_telemetry = {
                    "systemMemory": tm.parse_system_memory(str(32 * 1024 * 1024 * 1024), SAMPLE_VM_STAT),
                    "processes": tm.parse_ps_output(SAMPLE_PS),
                    "lsappinfo": tm.parse_lsappinfo(SAMPLE_LSAPPINFO),
                }
                py_snap = tm.build_snapshot(py_telemetry, py_cfg, env={})

                self.assertEqual(rust_snap["badge"], py_snap["badge"])
                self.assertEqual(rust_snap["tone"], py_snap["tone"])
                self.assertEqual(rust_snap["summary"], py_snap["summary"])
                self.assertEqual(rust_snap["metrics"], py_snap["metrics"])
                self.assertEqual(rust_snap["items"], py_snap["items"])
                self.assertEqual(rust_snap["config"], py_snap["config"])
                self.assertEqual(rust_snap["state"]["systemMemory"], py_snap["state"]["systemMemory"])
                self.assertEqual(rust_snap["state"]["thresholds"], py_snap["state"]["thresholds"])
                self.assertEqual(rust_snap["state"]["apps"], py_snap["state"]["apps"])
                self.assertEqual(rust_snap["state"]["background"], py_snap["state"]["background"])
                self.assertEqual(rust_snap["state"]["anomalies"], py_snap["state"]["anomalies"])

    def test_live_status_and_terminate_pid_end_to_end_on_rust_binary(self) -> None:
        # 1. Live zero-TCC telemetry smoke check
        live_proc = subprocess.run(
            [str(BIN_PATH), "status"],
            capture_output=True,
            text=True,
            timeout=6.0,
            check=False,
        )
        self.assertEqual(live_proc.returncode, 0, msg=live_proc.stderr)
        live_snap = json.loads(live_proc.stdout)
        self.assertGreater(live_snap["state"]["systemMemory"]["totalMB"], 1024.0)
        self.assertGreater(live_snap["state"]["totalProcesses"], 10)

        # 2. Safety blocks (PID <= 100 and EDGEDECK_HOST_PID)
        low_env = {**os.environ, "EDGEDECK_EXT_PARAMS_JSON": json.dumps({"pid": 1, "expectedName": "launchd"})}
        low_res = subprocess.run([str(BIN_PATH), "terminate-pid"], env=low_env, capture_output=True, text=True, check=False)
        self.assertEqual(low_res.returncode, 2)

        host_env = {
            **os.environ,
            "EDGEDECK_HOST_PID": "65432",
            "EDGEDECK_EXT_PARAMS_JSON": json.dumps({"pid": 65432, "expectedName": "EdgeDeck"}),
        }
        host_res = subprocess.run([str(BIN_PATH), "terminate-pid"], env=host_env, capture_output=True, text=True, check=False)
        self.assertEqual(host_res.returncode, 2)

        # 3. Spawn harmless child process (`sleep 30`), verify mismatch block, dry-run, then real SIGTERM
        sleeper = subprocess.Popen(["sleep", "30"])
        try:
            mismatch_env = {
                **os.environ,
                "EDGEDECK_EXT_PARAMS_JSON": json.dumps({"pid": sleeper.pid, "expectedName": "wrong_name"}),
            }
            mis_res = subprocess.run([str(BIN_PATH), "terminate-pid"], env=mismatch_env, capture_output=True, text=True, check=False)
            self.assertEqual(mis_res.returncode, 2)
            self.assertIsNone(sleeper.poll(), "Process must stay alive on name mismatch")

            dry_env = {
                **os.environ,
                "EDGEDECK_EXT_PARAMS_JSON": json.dumps({"pid": sleeper.pid, "expectedName": "sleep", "dryRun": True}),
            }
            dry_res = subprocess.run([str(BIN_PATH), "terminate-pid"], env=dry_env, capture_output=True, text=True, check=False)
            self.assertEqual(dry_res.returncode, 0, msg=dry_res.stdout)
            self.assertTrue(json.loads(dry_res.stdout)["dryRun"])
            self.assertIsNone(sleeper.poll(), "Process must stay alive on dryRun")

            term_env = {
                **os.environ,
                "EDGEDECK_EXT_PARAMS_JSON": json.dumps({"pid": sleeper.pid, "expectedName": "sleep", "dryRun": False}),
            }
            term_res = subprocess.run([str(BIN_PATH), "terminate-pid"], env=term_env, capture_output=True, text=True, check=False)
            self.assertEqual(term_res.returncode, 0, msg=term_res.stdout)
            self.assertTrue(json.loads(term_res.stdout)["terminated"])
            sleeper.wait(timeout=3.0)
        finally:
            if sleeper.poll() is None:
                sleeper.kill()
                sleeper.wait()


if __name__ == "__main__":
    unittest.main()
