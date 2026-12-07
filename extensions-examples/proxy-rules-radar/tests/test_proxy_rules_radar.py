import http.server
import importlib.util
import json
import plistlib
import tempfile
import threading
import unittest
from pathlib import Path

MODULE_PATH = Path(__file__).resolve().parents[1] / "proxy_radar.py"
spec = importlib.util.spec_from_file_location("proxy_radar", MODULE_PATH)
pr = importlib.util.module_from_spec(spec)
spec.loader.exec_module(pr)

RULE = {
    "action": "clash-local", "enabled": True, "name": "Demo rule",
    "processNames": "com.example.App; agy", "protocol": "TCP",
    "targetHosts": "*", "targetPorts": "*",
}


def write_plist(dirpath: Path, data: dict) -> Path:
    p = dirpath / "pb.plist"
    p.write_bytes(plistlib.dumps(data))
    return p


class ProxyBridgeParsingTests(unittest.TestCase):
    def test_active_profile_rules_and_configs(self):
        with tempfile.TemporaryDirectory() as td:
            cfg = json.dumps([{"id": "a", "name": "clash", "type": "http", "host": "127.0.0.1", "port": 7890}]).encode()
            p = write_plist(Path(td), {
                "activeProfile": "P1",
                "profiles": ["P1"],
                "profile.P1.proxyRules": [RULE, dict(RULE, name="Off", enabled=False, action="DIRECT")],
                "profile.P1.proxyConfigs": cfg,
                "proxyRules": [],
            })
            res = pr.read_proxybridge(plist_path=p)
        self.assertTrue(res["available"])
        self.assertEqual(res["activeProfile"], "P1")
        self.assertEqual(len(res["rules"]), 2)
        self.assertEqual(res["rules"][0]["processes"], ["com.example.App", "agy"])
        self.assertFalse(res["rules"][1]["enabled"])
        self.assertEqual(res["rules"][1]["action"], "DIRECT")
        self.assertEqual(res["proxyConfigs"][0]["port"], 7890)

    def test_fallback_to_global_rules(self):
        with tempfile.TemporaryDirectory() as td:
            p = write_plist(Path(td), {"proxyRules": [RULE]})
            res = pr.read_proxybridge(plist_path=p)
        self.assertEqual(len(res["rules"]), 1)

    def test_missing_and_corrupt_plist(self):
        with tempfile.TemporaryDirectory() as td:
            missing = pr.read_proxybridge(plist_path=Path(td) / "none.plist")
            bad = Path(td) / "bad.plist"
            bad.write_bytes(b"not a plist")
            corrupt = pr.read_proxybridge(plist_path=bad)
        for res in (missing, corrupt):
            self.assertFalse(res["available"])
            self.assertEqual(res["rules"], [])
            self.assertTrue(res["error"])


class MihomoProbeTests(unittest.TestCase):
    def test_offline_degradation(self):
        res = pr.probe_controller(pr.sanitize_config({}), targets=[], getter=lambda t, p: None)
        self.assertFalse(res["online"])
        snap = pr.build_snapshot(
            pr.sanitize_config({}), plist_path=Path("/nonexistent/x.plist"),
            targets=[], getter=lambda t, p: None, search_dirs=[],
        )
        self.assertEqual(snap["badge"], "内核离线")
        self.assertEqual([m["label"] for m in snap["metrics"]], ["代理内核", "规则数", "活跃连接"])

    def test_unreachable_loopback_port_is_offline(self):
        res = pr.probe_controller(pr.sanitize_config({}), targets=[("tcp", "127.0.0.1", 1)])
        self.assertFalse(res["online"])

    def test_non_loopback_host_rejected(self):
        self.assertIsNone(pr.http_get_json(("tcp", "192.0.2.1", 9090), "/version"))
        self.assertIsNone(pr.http_get_json(("tcp", "example.com", 9090), "/version"))
        self.assertTrue(pr.is_loopback_host("127.0.0.1"))
        self.assertFalse(pr.is_loopback_host("0.0.0.0"))

    def test_mock_loopback_response(self):
        payloads = {
            "/version": {"meta": True, "version": "v9.9.9"},
            "/configs": {"mode": "rule", "mixed-port": 7890},
            "/rules": {"rules": [{"type": "DOMAIN", "payload": "a.test", "proxy": "DIRECT"}]},
            "/connections": {"uploadTotal": 5, "downloadTotal": 9, "connections": [
                {"id": "abcdef1234567890", "metadata": {"process": "curl", "host": "a.test", "destinationPort": "443", "network": "tcp"},
                 "chains": ["DIRECT"], "rule": "Domain", "rulePayload": "a.test", "upload": 1, "download": 2},
            ]},
        }

        class Handler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                body = payloads.get(self.path)
                self.send_response(200 if body else 404)
                self.send_header("Content-Type", "application/json")
                self.end_headers()
                self.wfile.write(json.dumps(body or {}).encode())

            def log_message(self, *a):
                pass

        try:
            server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
        except PermissionError:
            self.skipTest("loopback socket bind blocked in restricted sandbox")
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            port = server.server_address[1]
            res = pr.probe_controller(
                pr.sanitize_config({}), targets=[("tcp", "127.0.0.1", port)], want_details=True,
            )
        finally:
            server.shutdown()
            server.server_close()
        self.assertTrue(res["online"])
        self.assertEqual(res["version"], "v9.9.9")
        self.assertEqual(res["ruleCount"], 1)
        self.assertEqual(res["connectionCount"], 1)
        self.assertEqual(res["connections"][0]["process"], "curl")
        self.assertEqual(res["rules"][0]["payload"], "a.test")

    def test_snapshot_workbench_mode_with_fake_getter(self):
        data = {
            "/version": {"version": "v1"},
            "/configs": {"mode": "global"},
            "/rules": {"rules": [{"type": "MATCH", "payload": "", "proxy": "X"}]},
            "/connections": {"connections": [{}, {}]},
        }
        snap = pr.build_snapshot(
            pr.sanitize_config({}), mode="workbench", plist_path=Path("/nonexistent/x.plist"),
            targets=[("unix", "/tmp/mihomo-test.sock")], getter=lambda t, p: data.get(p), search_dirs=[],
        )
        self.assertEqual(snap["badge"], "2 连接")
        self.assertEqual(snap["state"]["core"]["ruleCount"], 1)
        self.assertEqual(len(snap["state"]["apps"]), 4)

    def test_config_sanitize(self):
        cfg = pr.sanitize_config({"controllerPort": 80, "showConnectionsCount": "x"})
        self.assertEqual(cfg["controllerPort"], 9090)
        self.assertTrue(cfg["showConnectionsCount"])
        self.assertEqual(pr.sanitize_config({"controllerPort": 19090})["controllerPort"], 19090)


class OpenAppAllowlistTests(unittest.TestCase):
    def make_apps(self, td: str) -> list[Path]:
        base = Path(td)
        (base / "ProxyBridge.app" / "Contents").mkdir(parents=True)
        (base / "ProxyBridge.app" / "Contents" / "Info.plist").write_bytes(plistlib.dumps({}))
        return [base]

    def test_allows_verified_bundle(self):
        opened = []
        with tempfile.TemporaryDirectory() as td:
            dirs = self.make_apps(td)
            code, out = pr.action_open_app({"app": "proxybridge"}, search_dirs=dirs, opener=lambda p: opened.append(p) or 0)
            self.assertEqual(code, 0)
            self.assertTrue(out["ok"])
            self.assertEqual(opened[0].name, "ProxyBridge.app")
            code2, _ = pr.action_open_app({"app": "ProxyBridge.app"}, search_dirs=dirs, opener=lambda p: 0)
            self.assertEqual(code2, 0)

    def test_missing_bundle_nonzero(self):
        with tempfile.TemporaryDirectory() as td:
            code, out = pr.action_open_app({"app": "clash-verge"}, search_dirs=[Path(td)], opener=lambda p: 0)
        self.assertNotEqual(code, 0)
        self.assertFalse(out["ok"])

    def test_rejects_arbitrary_inputs(self):
        called = []
        bad = [
            "file:///etc/passwd", "/etc/passwd", "/Applications/Calculator.app", "../ProxyBridge.app",
            "javascript:alert(1)", "vscode://x", "https://example.com", "Calculator", "", "  ", None, 5,
            ["proxybridge"], "ProxyBridge.app/../../bin/sh",
        ]
        with tempfile.TemporaryDirectory() as td:
            dirs = self.make_apps(td)
            for value in bad:
                code, out = pr.action_open_app({"app": value}, search_dirs=dirs, opener=lambda p: called.append(p) or 0)
                self.assertNotEqual(code, 0, value)
                self.assertFalse(out["ok"])
        self.assertEqual(called, [])

    def test_missing_param_and_cli_dispatch(self):
        code, out = pr.action_open_app({})
        self.assertNotEqual(code, 0)
        env = {"EDGEDECK_EXT_PARAMS_JSON": json.dumps({"app": "file:///etc/passwd"})}
        code, out = pr.dispatch(["proxy_radar.py", "open_app"], env)
        self.assertNotEqual(code, 0)
        code, out = pr.dispatch(["proxy_radar.py", "bogus"], {})
        self.assertEqual(code, 2)

    def test_rust_l1_native_binary_manifest_and_contract_parity(self):
        import os
        import subprocess

        ext_root = MODULE_PATH.parent
        manifest = json.loads((ext_root / "manifest.json").read_text(encoding="utf-8"))
        bin_rel = "bin/edgedeck-proxy-radar"
        for action in manifest["actions"]:
            self.assertEqual(action["path"], bin_rel, action["id"])
        bin_path = ext_root / bin_rel
        self.assertTrue(bin_path.is_file() and not bin_path.is_symlink())
        self.assertTrue(os.access(bin_path, os.X_OK))

        with tempfile.TemporaryDirectory() as td:
            base = Path(td)
            cfg_bytes = json.dumps(
                [{"id": "a", "name": "clash", "type": "http", "host": "127.0.0.1", "port": 7890}]
            ).encode()
            bplist_file = base / "pb_bin.plist"
            bplist_file.write_bytes(
                plistlib.dumps(
                    {
                        "activeProfile": "P1",
                        "profiles": ["P1"],
                        "profile.P1.proxyRules": [
                            RULE,
                            dict(RULE, name="Off", enabled=False, action="DIRECT"),
                        ],
                        "profile.P1.proxyConfigs": cfg_bytes,
                    },
                    fmt=plistlib.FMT_BINARY,
                )
            )
            apps_dir = base / "Apps"
            (apps_dir / "ProxyBridge.app" / "Contents").mkdir(parents=True)
            (apps_dir / "ProxyBridge.app" / "Contents" / "Info.plist").write_bytes(
                plistlib.dumps({}, fmt=plistlib.FMT_BINARY)
            )

            raw_cfg = {"controllerPort": 19090, "showConnectionsCount": True, "maxRulesInWorkbench": 120}
            env = {
                **os.environ,
                "EDGEDECK_EXT_CONFIG_JSON": json.dumps(raw_cfg),
            }
            py_cfg = pr.sanitize_config(raw_cfg)

            for mode in ("card", "workbench"):
                py_snap = pr.build_snapshot(
                    py_cfg,
                    mode=mode,
                    plist_path=bplist_file,
                    targets=[],
                    getter=lambda t, p: None,
                    search_dirs=[apps_dir],
                )
                proc = subprocess.run(
                    [
                        str(bin_path),
                        "status",
                        "--mode",
                        mode,
                        "--plist-path",
                        str(bplist_file),
                        "--no-default-targets",
                        "--app-dir",
                        str(apps_dir),
                    ],
                    env=env,
                    capture_output=True,
                    text=True,
                    timeout=5,
                    check=True,
                )
                rs_snap = json.loads(proc.stdout)
                py_snap.pop("updatedAt", None)
                rs_snap.pop("updatedAt", None)
                self.assertEqual(rs_snap, py_snap, f"Parity mismatch in mode={mode}")

            bad_proc = subprocess.run(
                [str(bin_path), "open_app", "--app-dir", str(apps_dir), "--dry-run"],
                env={**env, "EDGEDECK_EXT_PARAMS_JSON": json.dumps({"app": "../Calculator.app"})},
                capture_output=True,
                text=True,
                timeout=5,
            )
            self.assertEqual(bad_proc.returncode, 2)

            ok_proc = subprocess.run(
                [str(bin_path), "open_app", "--app-dir", str(apps_dir), "--dry-run"],
                env={**env, "EDGEDECK_EXT_PARAMS_JSON": json.dumps({"app": "ProxyBridge.app"})},
                capture_output=True,
                text=True,
                timeout=5,
            )
            self.assertEqual(ok_proc.returncode, 0)
            self.assertEqual(json.loads(ok_proc.stdout)["app"], "proxybridge")


if __name__ == "__main__":
    unittest.main()
