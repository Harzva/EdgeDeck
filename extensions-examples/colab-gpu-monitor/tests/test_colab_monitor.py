import json
import os
import stat
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

EXT_ROOT = Path(__file__).resolve().parent.parent
ACTIONS_DIR = EXT_ROOT / "actions"
SCRIPT_PATH = ACTIONS_DIR / "colab_monitor.py"
sys.path.insert(0, str(ACTIONS_DIR))

import colab_monitor as cm  # noqa: E402


class ColabMonitorTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.tmp_dir = Path(self._tmp.name)
        self.sessions_file = self.tmp_dir / "sessions.json"
        self.cache_file = self.tmp_dir / "cache" / "last-snapshot.json"

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def _make_fake_colab(self, body: str) -> Path:
        script = self.tmp_dir / "fake-colab"
        script.write_text("#!/usr/bin/env python3\n" + body, encoding="utf-8")
        script.chmod(script.stat().st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)
        return script

    def test_popover_summary_zero_sessions_exact_contract(self) -> None:
        self.sessions_file.write_text("{}", encoding="utf-8")
        summary = cm.cmd_popover_summary(self.sessions_file, self.cache_file)
        self.assertEqual(summary["badge"], "零残留")
        self.assertEqual(summary["tone"], "ok")
        self.assertEqual(summary["summary"], "当前无活跃 Colab GPU 会话 · 零算力扣费")
        self.assertEqual(
            summary["metrics"],
            [
                {"label": "活跃会话", "value": "0", "tone": "ok"},
                {"label": "状态", "value": "零扣费", "tone": "ok"},
            ],
        )
        self.assertEqual(summary["items"], [])

    def test_popover_summary_active_local_session_never_leaks_token(self) -> None:
        self.sessions_file.write_text(
            json.dumps({
                "train-a100": {
                    "name": "train-a100",
                    "token": "ya29.super-secret-oauth-token-should-never-appear",
                    "url": "https://example.colab.google/?token=secret_token_987654321",
                    "endpoint": "m-s-abc123",
                    "variant": "GPU",
                    "accelerator": "A100",
                    "machine_shape": "HIGHMEM",
                    "running": "train.py",
                }
            }),
            encoding="utf-8",
        )
        summary = cm.cmd_popover_summary(self.sessions_file, self.cache_file)
        raw = json.dumps(summary, ensure_ascii=False)
        self.assertNotIn("ya29.super-secret", raw)
        self.assertNotIn("secret_token_987654321", raw)
        self.assertEqual(summary["badge"], "1 运行中")
        self.assertEqual(summary["tone"], "warn")
        self.assertEqual(len(summary["items"]), 1)
        self.assertEqual(summary["items"][0]["label"], "train-a100")

    def test_parsers_match_real_colab_cli_output(self) -> None:
        banner_empty = (
            "[colab] A new version of Colab CLI is available: 0.8.1 (current: 0.8.1.dev4)\n"
            "[colab] Run 'colab update' to update.\n"
            "[colab] To silence this check, set \"enable_update_check\": false\n\n"
            "[colab] No active sessions found on server.\n"
        )
        self.assertEqual(cm.parse_colab_sessions_output(banner_empty), [])

        active_out = (
            "[colab] A new version of Colab CLI is available: 0.8.1\n"
            "[exp-l4] m-s-xyz999 | Hardware: L4 | Shape: STANDARD | Variant: GPU\n"
            "[?] m-s-orphan1 | Hardware: T4 | Shape: HIGHMEM | Variant: GPU\n"
        )
        parsed = cm.parse_colab_sessions_output(active_out)
        self.assertEqual(len(parsed), 2)
        self.assertEqual(parsed[0]["name"], "exp-l4")
        self.assertEqual(parsed[0]["hardware"], "L4")
        self.assertFalse(parsed[0]["orphaned"])
        self.assertTrue(parsed[1]["orphaned"])

        usage = cm.parse_colab_usage_output(
            "Current balance: 2653.62 compute units\nUsage rate: 1.96/hr\nActive assignments: 1\n"
        )
        self.assertEqual(usage, {"balanceUnits": 2653.62, "usageRatePerHour": 1.96, "activeAssignments": 1})

        gpus = cm.parse_nvidia_smi_csv("__GPU_BEGIN__\nNVIDIA A100-SXM4-40GB, 72, 18432, 40960, 61\n__GPU_END__\n")
        self.assertEqual(len(gpus), 1)
        self.assertEqual(gpus[0]["utilizationPct"], 72)
        self.assertEqual(gpus[0]["memoryUsedMiB"], 18432)
        self.assertEqual(gpus[0]["temperatureC"], 61)

    def test_live_snapshot_probes_gpu_only_when_active_and_never_creates_vm(self) -> None:
        log_file = self.tmp_dir / "invocations.log"
        fake = self._make_fake_colab(
            f"""
import sys
from pathlib import Path
Path({str(log_file)!r}).open("a").write(" ".join(sys.argv[1:]) + "\\n")
cmd = sys.argv[1] if len(sys.argv) > 1 else ""
if cmd == "sessions":
    print("[exp-a100] m-s-111 | Hardware: A100 | Shape: HIGHMEM | Variant: GPU")
elif cmd == "usage":
    print("Current balance: 2500.00 compute units")
    print("Usage rate: 5.40/hr")
    print("Active assignments: 1")
elif cmd == "exec":
    _ = sys.stdin.read()
    print("__GPU_BEGIN__")
    print("NVIDIA A100-SXM4-80GB, 44, 12000, 81920, 52")
    print("__GPU_END__")
else:
    sys.exit(1)
"""
        )
        self.sessions_file.write_text("{}", encoding="utf-8")
        snap = cm.build_live_snapshot(
            probe_gpu=True,
            sessions_path=self.sessions_file,
            cache_path=self.cache_file,
            colab_bin=fake,
        )
        self.assertTrue(snap["ok"])
        self.assertFalse(snap["zeroResidue"])
        self.assertEqual(snap["activeCount"], 1)
        self.assertEqual(snap["sessions"][0]["gpus"][0]["utilizationPct"], 44)
        self.assertEqual(snap["usage"]["balanceUnits"], 2500.0)
        calls = log_file.read_text(encoding="utf-8").splitlines()
        self.assertFalse(any(c.startswith("new") or c.startswith("run") for c in calls))
        self.assertTrue(any(c.startswith("exec -s exp-a100") for c in calls))
        self.assertEqual(stat.S_IMODE(self.cache_file.stat().st_mode), 0o600)

    def test_auth_expired_and_offline_handled_without_leaking_secrets(self) -> None:
        fake_auth = self._make_fake_colab(
            "import sys\nsys.stderr.write('OAuth error 401 token=ya29.LEAKED_OAUTH_TOKEN_ABCDEF123456')\nsys.exit(1)\n"
        )
        self.sessions_file.write_text("{}", encoding="utf-8")
        snap = cm.build_live_snapshot(
            sessions_path=self.sessions_file,
            cache_path=self.cache_file,
            colab_bin=fake_auth,
        )
        self.assertEqual(snap["serverStatus"], "auth_expired")
        self.assertNotIn("LEAKED_OAUTH_TOKEN", json.dumps(snap, ensure_ascii=False))

    def test_terminate_all_requires_confirmation_then_verifies_zero_residue(self) -> None:
        state_flag = self.tmp_dir / "stopped.flag"
        fake = self._make_fake_colab(
            f"""
import sys
from pathlib import Path
flag = Path({str(state_flag)!r})
cmd = sys.argv[1] if len(sys.argv) > 1 else ""
if cmd == "sessions":
    if flag.exists():
        print("[colab] No active sessions found on server.")
    else:
        print("[gpu-run] m-s-222 | Hardware: L4 | Shape: STANDARD | Variant: GPU")
elif cmd == "stop":
    flag.write_text("stopped")
    print("[colab] Session terminated.")
elif cmd == "usage":
    print("Current balance: 2600.00 compute units\\nUsage rate: 0.00/hr\\nActive assignments: 0")
"""
        )
        self.sessions_file.write_text("{}", encoding="utf-8")
        refused = cm.cmd_terminate_all({}, sessions_path=self.sessions_file, cache_path=self.cache_file, colab_bin=fake)
        self.assertFalse(refused["ok"])
        self.assertTrue(refused["requiresConfirmation"])
        self.assertFalse(state_flag.exists())

        confirmed = cm.cmd_terminate_all(
            {"confirm": True},
            sessions_path=self.sessions_file,
            cache_path=self.cache_file,
            colab_bin=fake,
        )
        self.assertTrue(confirmed["ok"])
        self.assertEqual(confirmed["terminated"], ["gpu-run"])
        self.assertEqual(confirmed["remainingCount"], 0)
        self.assertTrue(confirmed["zeroResidue"])

    def test_manifest_csp_dual_env_and_executable_contract(self) -> None:
        manifest = json.loads((EXT_ROOT / "manifest.json").read_text(encoding="utf-8"))
        self.assertEqual(manifest["id"], "colab-gpu-monitor")
        self.assertEqual(manifest["statusAction"], "popover-summary")
        actions = {a["id"]: a for a in manifest["actions"]}
        self.assertFalse(actions["terminate-all"]["allowURLTrigger"])
        self.assertTrue(actions["refresh-all"]["allowURLTrigger"])
        self.assertTrue(os.access(SCRIPT_PATH, os.X_OK))

        html = (EXT_ROOT / "panel" / "index.html").read_text(encoding="utf-8")
        self.assertIn("default-src 'none'; script-src 'self'; style-src 'self'; base-uri 'none'; form-action 'none'", html)
        js = (EXT_ROOT / "panel" / "app.js").read_text(encoding="utf-8")
        self.assertIn("window.edgedeck", js)
        self.assertIn("window.harvis", js)
        self.assertNotIn("setInterval", js)

        self.sessions_file.write_text("{}", encoding="utf-8")
        env = {k: v for k, v in os.environ.items() if not k.startswith("EDGEDECK_EXT_")}
        env["HARVIS_EXT_DIR"] = str(self.tmp_dir)
        env["HARVIS_EXT_PARAMS_JSON"] = "{}"
        env["COLAB_SESSIONS_FILE"] = str(self.sessions_file)
        env["COLAB_CACHE_FILE"] = str(self.cache_file)
        proc = subprocess.run([sys.executable, str(SCRIPT_PATH), "popover-summary"], env=env, capture_output=True, text=True, check=True)
        out = json.loads(proc.stdout)
        self.assertEqual(out["badge"], "零残留")

        css = (EXT_ROOT / "panel" / "style.css").read_text(encoding="utf-8")
        self.assertIn("[hidden] { display: none !important; }", css)

    def test_detect_macos_proxy_env_parses_scutil_and_respects_existing_env(self) -> None:
        sample = (
            "<dictionary> {\n"
            "  ExceptionsList : <array> {\n"
            "    0 : 127.0.0.1\n"
            "    1 : localhost\n"
            "    2 : *.local\n"
            "    3 : <local>\n"
            "  }\n"
            "  HTTPEnable : 1\n"
            "  HTTPPort : 7890\n"
            "  HTTPProxy : 127.0.0.1\n"
            "  HTTPSEnable : 1\n"
            "  HTTPSPort : 7890\n"
            "  HTTPSProxy : 127.0.0.1\n"
            "  SOCKSEnable : 1\n"
            "  SOCKSPort : 7890\n"
            "  SOCKSProxy : 127.0.0.1\n"
            "}\n"
        )
        parsed = cm.parse_scutil_proxy_output(sample)
        self.assertEqual(parsed["HTTP_PROXY"], "http://127.0.0.1:7890")
        self.assertEqual(parsed["HTTPS_PROXY"], "http://127.0.0.1:7890")
        self.assertIn("127.0.0.1", parsed["NO_PROXY"])
        self.assertNotIn("<local>", parsed["NO_PROXY"])
        self.assertNotIn("ALL_PROXY", parsed)

        fake_scutil = self._make_fake_colab(f"print({sample!r})\n")
        detected = cm.detect_macos_proxy_env({}, scutil_bin=str(fake_scutil))
        self.assertEqual(detected["HTTP_PROXY"], "http://127.0.0.1:7890")
        self.assertEqual(detected["HTTPS_PROXY"], "http://127.0.0.1:7890")

        # When both HTTP_PROXY and HTTPS_PROXY are already set, scutil is skipped.
        failing_scutil = self._make_fake_colab("import sys; sys.exit(9)\n")
        skipped = cm.detect_macos_proxy_env(
            {"HTTP_PROXY": "http://127.0.0.1:9999", "HTTPS_PROXY": "http://127.0.0.1:9999"},
            scutil_bin=str(failing_scutil),
        )
        self.assertEqual(skipped, {})

        # Disabled proxy returns empty dict.
        disabled = cm.parse_scutil_proxy_output("HTTPEnable : 0\nHTTPSEnable : 0\n")
        self.assertEqual(disabled, {})

    def test_parallel_sessions_and_usage_and_fast_cache_hit(self) -> None:
        log_file = self.tmp_dir / "parallel.log"
        marker_dir = self.tmp_dir / "markers"
        marker_dir.mkdir()
        fake = self._make_fake_colab(
            f"""
import sys, time
from pathlib import Path
cmd = sys.argv[1] if len(sys.argv) > 1 else ""
markers = Path({str(marker_dir)!r})
(markers / f"{{cmd}}.started").write_text(str(time.monotonic()), encoding="utf-8")
peer = "usage" if cmd == "sessions" else "sessions"
deadline = time.monotonic() + 1.5
saw_peer = False
while time.monotonic() < deadline:
    if (markers / f"{{peer}}.started").exists():
        saw_peer = True
        break
    time.sleep(0.02)
Path({str(log_file)!r}).open("a").write(f"{{cmd}}:{{'parallel' if saw_peer else 'serial'}}\\n")
if cmd == "sessions":
    print("[colab] No active sessions found on server.")
elif cmd == "usage":
    print("Current balance: 2640.50 compute units\\nUsage rate: 0.00/hr\\nActive assignments: 0")
"""
        )
        self.sessions_file.write_text("{}", encoding="utf-8")

        live = cm.build_live_snapshot(
            probe_gpu=True,
            use_cache=True,
            sessions_path=self.sessions_file,
            cache_path=self.cache_file,
            colab_bin=fake,
        )
        self.assertTrue(live["ok"])
        self.assertFalse(live["fromCache"])
        self.assertTrue(live["zeroResidue"])
        self.assertEqual(live["usage"]["balanceUnits"], 2640.5)

        calls_after_live = sorted(log_file.read_text(encoding="utf-8").splitlines())
        self.assertEqual(calls_after_live, ["sessions:parallel", "usage:parallel"])

        # Immediate second full-snapshot call hits fresh cache (< 50ms) with zero CLI calls.
        t1 = time.monotonic()
        cached = cm.build_live_snapshot(
            probe_gpu=True,
            use_cache=True,
            sessions_path=self.sessions_file,
            cache_path=self.cache_file,
            colab_bin=fake,
        )
        elapsed_cache = time.monotonic() - t1
        self.assertTrue(cached["ok"])
        self.assertTrue(cached["fromCache"])
        self.assertEqual(cached["usage"]["balanceUnits"], 2640.5)
        self.assertLess(elapsed_cache, 0.1)
        self.assertEqual(len(log_file.read_text(encoding="utf-8").splitlines()), 2)

    def test_timeout_falls_back_gracefully_and_skips_gpu_probe_on_busy_session(self) -> None:
        self.sessions_file.write_text(
            json.dumps({
                "train-l4": {
                    "name": "train-l4",
                    "endpoint": "gpu-l4-abc",
                    "variant": "GPU",
                    "accelerator": "L4",
                    "machine_shape": "STANDARD",
                    "running": "exec(stdin)",
                }
            }),
            encoding="utf-8",
        )
        slow_fake = self._make_fake_colab("import time\ntime.sleep(2.0)\n")
        t0 = time.monotonic()
        fallback = cm.build_live_snapshot(
            probe_gpu=True,
            use_cache=False,
            sessions_path=self.sessions_file,
            cache_path=self.cache_file,
            colab_bin=slow_fake,
            command_timeout=0.35,
        )
        elapsed = time.monotonic() - t0
        self.assertTrue(fallback["ok"])
        self.assertEqual(fallback["serverStatus"], "offline")
        self.assertEqual(fallback["activeCount"], 1)
        self.assertEqual(fallback["sessions"][0]["name"], "train-l4")
        self.assertLess(elapsed, 1.2)

        # Active BUSY session must not invoke `colab exec` (avoids blocking active kernel).
        log_file = self.tmp_dir / "busy.log"
        busy_fake = self._make_fake_colab(
            f"""
import sys
from pathlib import Path
cmd = sys.argv[1] if len(sys.argv) > 1 else ""
Path({str(log_file)!r}).open("a").write(cmd + "\\n")
if cmd == "sessions":
    print("[train-l4] gpu-l4-abc | Hardware: L4 | Shape: STANDARD | Variant: GPU")
elif cmd == "usage":
    print("Current balance: 2600.00 compute units\\nUsage rate: 2.00/hr\\nActive assignments: 1")
"""
        )
        snap = cm.build_live_snapshot(
            probe_gpu=True,
            use_cache=False,
            sessions_path=self.sessions_file,
            cache_path=self.cache_file,
            colab_bin=busy_fake,
        )
        self.assertEqual(snap["serverStatus"], "ok")
        self.assertEqual(snap["activeCount"], 1)
        self.assertNotIn("exec", log_file.read_text(encoding="utf-8").splitlines())


if __name__ == "__main__":
    unittest.main()
