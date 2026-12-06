import json
import os
import stat
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

EXT_ROOT = Path(__file__).resolve().parent.parent
ACTIONS_DIR = EXT_ROOT / "actions"
SCRIPT_PATH = ACTIONS_DIR / "gpu_servers.py"
sys.path.insert(0, str(ACTIONS_DIR))

import gpu_servers as gs  # noqa: E402


class GpuServersTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.ext_dir = Path(self._tmp.name) / "gpu-servers"
        (self.ext_dir / "config").mkdir(parents=True)
        (self.ext_dir / "config" / "servers.example.json").write_text(
            (EXT_ROOT / "config" / "servers.example.json").read_text(encoding="utf-8"),
            encoding="utf-8",
        )

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def _make_fake_ssh(self, body: str) -> Path:
        script = self.ext_dir / "fake-ssh"
        script.write_text("#!/usr/bin/env python3\n" + body, encoding="utf-8")
        script.chmod(script.stat().st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)
        return script

    def _write_config(self, servers: list[dict]) -> Path:
        cfg_path = self.ext_dir / "config" / "servers.json"
        cfg_path.write_text(
            json.dumps({
                "version": 1,
                "cacheTtlSeconds": 60,
                "connectTimeoutSeconds": 2,
                "servers": servers,
            }),
            encoding="utf-8",
        )
        return cfg_path

    def test_unconfigured_falls_back_to_example_without_probing_ssh(self) -> None:
        log_file = self.ext_dir / "ssh.log"
        fake_ssh = self._make_fake_ssh(f"from pathlib import Path\nPath({str(log_file)!r}).write_text('CALLED')\n")
        summary = gs.cmd_popover_summary(ext_dir=self.ext_dir, ssh_bin=str(fake_ssh))
        self.assertEqual(summary["badge"], "待配置")
        self.assertEqual(summary["tone"], "muted")
        self.assertFalse(log_file.exists())

        snap = gs.build_snapshot(force_refresh=True, ext_dir=self.ext_dir, ssh_bin=str(fake_ssh))
        self.assertFalse(snap["configured"])
        self.assertEqual(len(snap["servers"]), 3)
        self.assertTrue(any("servers.example.json" in w for w in snap["warnings"]))

    def test_parallel_probe_gpu_cpu_offline_cache_and_flags(self) -> None:
        argv_log = self.ext_dir / "argv.log"
        fake_ssh = self._make_fake_ssh(
            f"""
import sys
from pathlib import Path
Path({str(argv_log)!r}).open("a").write(repr(sys.argv[1:]) + "\\n")
alias = sys.argv[-2]
if alias == "gpu-node":
    print("__HOST__\\ngpu-node-01\\n__GPU__\\nNVIDIA GeForce RTX 4090, 63, 14336, 24564, 67\\n__SYS__\\nLinux\\nLOAD:1.42,1.10,0.95\\nMEM:18432:65536")
elif alias == "cpu-node":
    print("__HOST__\\nmac-mini-01\\n__GPU__\\n__SYS__\\nDarwin\\nLOAD:2.05,1.80,1.60\\nMEM:12288:32768")
else:
    sys.stderr.write("ssh: connect to host 10.20.30.40 port 22: Operation timed out\\n")
    sys.exit(255)
"""
        )
        self._write_config([
            {"id": "gpu-node", "name": "Lab 4090", "sshAlias": "gpu-node", "role": "gpu", "tags": ["4090"], "enabled": True},
            {"id": "cpu-node", "name": "Build Mini", "sshAlias": "cpu-node", "role": "compute", "tags": ["macOS"], "enabled": True},
            {"id": "down-node", "name": "Offline Box", "sshAlias": "down-node", "role": "compute", "tags": [], "enabled": True},
            {"id": "off-node", "name": "Disabled Box", "sshAlias": "off-node", "role": "compute", "tags": [], "enabled": False},
        ])

        snap = gs.build_snapshot(force_refresh=True, ext_dir=self.ext_dir, ssh_bin=str(fake_ssh))
        self.assertTrue(snap["configured"])
        self.assertFalse(snap["fromCache"])
        self.assertEqual(snap["counts"], {"total": 4, "enabled": 3, "online": 2, "gpuCount": 1})

        by_id = {s["id"]: s for s in snap["servers"]}
        self.assertTrue(by_id["gpu-node"]["online"])
        self.assertEqual(by_id["gpu-node"]["gpus"][0]["utilizationPct"], 63)
        self.assertEqual(by_id["gpu-node"]["gpus"][0]["temperatureC"], 67)
        self.assertTrue(by_id["cpu-node"]["online"])
        self.assertEqual(by_id["cpu-node"]["os"], "Darwin")
        self.assertEqual(by_id["cpu-node"]["loadAvg"][0], 2.05)
        self.assertFalse(by_id["down-node"]["online"])
        self.assertEqual(by_id["down-node"]["error"], "连接超时")
        self.assertNotIn("10.20.30.40", json.dumps(snap, ensure_ascii=False))
        self.assertEqual(by_id["off-node"]["status"], "disabled")

        # Verify strict non-interactive SSH flags were passed
        logged = argv_log.read_text(encoding="utf-8")
        self.assertIn("BatchMode=yes", logged)
        self.assertIn("ConnectTimeout=2", logged)
        self.assertIn("StrictHostKeyChecking=accept-new", logged)

        # Verify 0600 cache file and TTL hit without re-probing
        cache_path = self.ext_dir / "cache" / "last-snapshot.json"
        self.assertTrue(cache_path.exists())
        self.assertEqual(stat.S_IMODE(cache_path.stat().st_mode), 0o600)
        count_before = len(argv_log.read_text(encoding="utf-8").splitlines())
        cached_snap = gs.build_snapshot(force_refresh=False, ext_dir=self.ext_dir, ssh_bin=str(fake_ssh))
        self.assertTrue(cached_snap["fromCache"])
        self.assertEqual(len(argv_log.read_text(encoding="utf-8").splitlines()), count_before)

        # Popover summary uses cache and formats rows cleanly
        summary = gs.cmd_popover_summary(ext_dir=self.ext_dir, ssh_bin=str(fake_ssh))
        self.assertEqual(summary["badge"], "2/3 在线")
        self.assertEqual(summary["tone"], "warn")
        self.assertEqual(len(summary["items"]), 3)
        self.assertEqual(summary["items"][0]["action"], "open-ssh")
        self.assertEqual(summary["items"][0]["params"], {"alias": "gpu-node"})

    def test_open_ssh_enforces_allowlist_and_blocks_flag_injection(self) -> None:
        self._write_config([
            {"id": "gpu-dev-1", "name": "GPU Dev", "sshAlias": "gpu-dev-1", "role": "gpu", "enabled": True},
        ])
        bad1 = gs.cmd_open_ssh({"alias": "-oProxyCommand=id"}, ext_dir=self.ext_dir)
        self.assertFalse(bad1["ok"])
        bad2 = gs.cmd_open_ssh({"alias": "not-in-allowlist"}, ext_dir=self.ext_dir)
        self.assertFalse(bad2["ok"])

        prev = os.environ.get("GPU_SERVERS_DRY_RUN")
        os.environ["GPU_SERVERS_DRY_RUN"] = "1"
        try:
            ok = gs.cmd_open_ssh({"alias": "gpu-dev-1"}, ext_dir=self.ext_dir)
            self.assertTrue(ok["ok"])
            self.assertEqual(ok["alias"], "gpu-dev-1")
        finally:
            if prev is None:
                os.environ.pop("GPU_SERVERS_DRY_RUN", None)
            else:
                os.environ["GPU_SERVERS_DRY_RUN"] = prev

    def test_public_example_clean_manifest_csp_and_dual_env(self) -> None:
        example_raw = (EXT_ROOT / "config" / "servers.example.json").read_text(encoding="utf-8")
        for forbidden in ("hzh4090", "aliyun", "harzva", "100.96.", "192.168."):
            self.assertNotIn(forbidden, example_raw.lower())

        manifest = json.loads((EXT_ROOT / "manifest.json").read_text(encoding="utf-8"))
        self.assertEqual(manifest["id"], "gpu-servers")
        self.assertEqual(manifest["statusAction"], "popover-summary")
        self.assertTrue(os.access(SCRIPT_PATH, os.X_OK))

        html = (EXT_ROOT / "panel" / "index.html").read_text(encoding="utf-8")
        self.assertIn("default-src 'none'; script-src 'self'; style-src 'self'; base-uri 'none'; form-action 'none'", html)
        js = (EXT_ROOT / "panel" / "app.js").read_text(encoding="utf-8")
        self.assertIn("window.edgedeck", js)
        self.assertIn("window.harvis", js)
        self.assertNotIn("setInterval", js)

        env = {k: v for k, v in os.environ.items() if not k.startswith("EDGEDECK_EXT_")}
        env["HARVIS_EXT_DIR"] = str(self.ext_dir)
        env["HARVIS_EXT_PARAMS_JSON"] = "{}"
        proc = subprocess.run([sys.executable, str(SCRIPT_PATH), "popover-summary"], env=env, capture_output=True, text=True, check=True)
        out = json.loads(proc.stdout)
        self.assertEqual(out["badge"], "待配置")


if __name__ == "__main__":
    unittest.main()
