from __future__ import annotations

import importlib.util
import json
import os
import stat
import tempfile
import unittest
from pathlib import Path
from unittest import mock

MODULE_PATH = Path(__file__).resolve().parents[1] / "multi_home.py"
spec = importlib.util.spec_from_file_location("multi_home", MODULE_PATH)
mh = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mh)


class Fixture:
    """Isolated temp HOME with a fake bin dir and fake Applications dir."""

    def __init__(self) -> None:
        self._td = tempfile.TemporaryDirectory()
        self.home = Path(self._td.name) / "home"
        self.home.mkdir()
        self.bin = self.home / "fakebin"
        self.bin.mkdir()
        self.apps = self.home / "Applications"
        self.apps.mkdir()
        self.cache = Path(self._td.name) / "cache"

    def cli(self, name: str) -> None:
        p = self.bin / name
        p.write_text("#!/bin/sh\nexit 0\n")
        p.chmod(0o755)

    def app(self, bundle: str) -> None:
        (self.apps / bundle).mkdir()

    def mkdir(self, rel: str) -> Path:
        p = self.home / rel
        p.mkdir(parents=True, exist_ok=True)
        return p

    def patches(self):
        orig_find_app = mh.find_app_bundle
        return [
            mock.patch.object(mh, "cli_search_dirs", lambda home=None: [str(self.bin)]),
            mock.patch.object(
                mh, "find_app_bundle",
                lambda key, home=None, app_dirs=None: orig_find_app(key, home, [self.apps]),
            ),
            mock.patch.dict(os.environ, {"HOME": str(self.home), "EDGEDECK_WIDGET_CACHE_DIR": str(self.cache)}),
        ]

    def __enter__(self):
        for p in self.patches():
            p.start()
        return self

    def __exit__(self, *exc):
        mock.patch.stopall()
        self._td.cleanup()


def group_of(snap_groups, provider):
    return next(g for g in snap_groups if g["provider"] == provider)


class GroupingTests(unittest.TestCase):
    def test_single_account_is_flat_with_cli_and_app(self):
        with Fixture() as fx:
            fx.cli("codex")
            fx.app("Codex.app")
            groups = mh.build_groups(mh.sanitize_config({}), fx.home)
        self.assertEqual([g["provider"] for g in groups], ["codex"])
        g = groups[0]
        self.assertFalse(g["indented"])
        self.assertEqual(len(g["accounts"]), 1)
        row = g["accounts"][0]
        self.assertFalse(row["indented"])
        self.assertEqual([b["label"] for b in row["buttons"]], ["CLI", "APP"])
        self.assertTrue(all(b["enabled"] for b in row["buttons"]))

    def test_multi_account_is_indented_each_row_has_buttons(self):
        with Fixture() as fx:
            fx.cli("claude")
            fx.mkdir(".claude-accounts/work")
            fx.mkdir(".claude-accounts/personal")
            groups = mh.build_groups(mh.sanitize_config({}), fx.home)
        g = group_of(groups, "claude")
        self.assertTrue(g["indented"])
        self.assertEqual(g["accountCount"], 3)
        self.assertEqual([a["name"] for a in g["accounts"]], ["默认", "personal", "work"])
        for row in g["accounts"]:
            self.assertTrue(row["indented"])
            self.assertEqual([b["label"] for b in row["buttons"]], ["CLI", "APP"])
            self.assertEqual(row["buttons"][0]["params"]["home"], row["home"])
        # APP not installed -> disabled, CLI enabled
        self.assertTrue(g["accounts"][0]["buttons"][0]["enabled"])
        self.assertFalse(g["accounts"][0]["buttons"][1]["enabled"])

    def test_google_has_three_buttons(self):
        with Fixture() as fx:
            fx.cli("agy")
            fx.app("Antigravity.app")
            fx.mkdir(".gemini-accounts/second")
            groups = mh.build_groups(mh.sanitize_config({}), fx.home)
            single_groups = None
        g = group_of(groups, "google")
        self.assertTrue(g["indented"])
        for row in g["accounts"]:
            self.assertEqual([b["label"] for b in row["buttons"]], ["AGY CLI", "Antigravity", "Gemini"])
            self.assertEqual([b["enabled"] for b in row["buttons"]], [True, True, False])
        self.assertIsNone(single_groups)

    def test_google_single_account_flat_three_buttons(self):
        with Fixture() as fx:
            fx.cli("agy")
            groups = mh.build_groups(mh.sanitize_config({}), fx.home)
        g = group_of(groups, "google")
        self.assertFalse(g["indented"])
        self.assertEqual(len(g["accounts"][0]["buttons"]), 3)

    def test_show_single_account_flat_false_indents(self):
        with Fixture() as fx:
            fx.cli("kimi")
            groups = mh.build_groups(mh.sanitize_config({"showSingleAccountFlat": False}), fx.home)
        self.assertTrue(group_of(groups, "kimi")["indented"])

    def test_extra_home_dirs_and_tcc_and_outside_home_skipped(self):
        with Fixture() as fx:
            fx.mkdir("extra/acct1/.codex")
            fx.mkdir("extra/acct2/.opencode")
            fx.mkdir("Desktop/leak/.codex")
            outside = tempfile.TemporaryDirectory()
            try:
                os.makedirs(os.path.join(outside.name, "x", ".codex"))
                raw = f"~/extra, ~/Desktop, ~/missing, {outside.name}"
                homes = mh.discover_homes(mh.sanitize_config({"extraHomeDirs": raw}), fx.home)
            finally:
                outside.cleanup()
        self.assertEqual([a["name"] for a in homes["codex"]], ["acct1"])
        self.assertEqual([a["name"] for a in homes["opencode"]], ["acct2"])

    def test_nothing_installed_yields_no_groups(self):
        with Fixture() as fx:
            self.assertEqual(mh.build_groups(mh.sanitize_config({}), fx.home), [])


class SnapshotTests(unittest.TestCase):
    def test_card_snapshot_schema(self):
        with Fixture() as fx:
            fx.cli("codex")
            fx.cli("claude")
            fx.mkdir(".claude-accounts/a")
            snap = mh.build_snapshot(mh.sanitize_config({}), mode="card", home=fx.home)
        json.dumps(snap)
        self.assertEqual([m["label"] for m in snap["metrics"]], ["已发现智能体", "隔离 Home 账号", "可用 CLI / APP"])
        self.assertEqual(snap["metrics"][0]["value"], "2")
        self.assertEqual(snap["metrics"][1]["value"], "1")
        self.assertEqual(snap["metrics"][2]["value"], "2 / 0")
        kinds = [(i["kind"], i["indented"]) for i in snap["items"]]
        # codex flat single row, then claude header + 2 indented rows
        self.assertEqual(kinds, [("account", False), ("header", False), ("account", True), ("account", True)])
        for item in snap["items"]:
            self.assertTrue(set(item) >= {"id", "label", "tone", "indented"})
        self.assertEqual(snap["items"][0]["label"], "Codex")
        self.assertNotIn("groups", snap["state"])

    def test_workbench_snapshot_has_groups(self):
        with Fixture() as fx:
            fx.cli("agy")
            snap = mh.build_snapshot(mh.sanitize_config({}), mode="workbench", home=fx.home)
        self.assertEqual(snap["state"]["groups"][0]["provider"], "google")
        self.assertIn("~", snap["state"]["groups"][0]["accounts"][0]["homeShort"])


class ActionTests(unittest.TestCase):
    def test_launch_cli_rejects_bad_provider_and_home(self):
        with Fixture() as fx:
            fx.cli("codex")
            calls = []
            run = lambda argv: calls.append(argv) or 0
            code, res = mh.action_launch_cli({"provider": "bash", "home": str(fx.home)}, home=fx.home, runner=run)
            self.assertEqual(code, 2)
            code, _ = mh.action_launch_cli({"provider": "codex", "home": str(fx.home / "nope")}, home=fx.home, runner=run)
            self.assertEqual(code, 2)
            code, _ = mh.action_launch_cli({"provider": "codex", "home": str(fx.home) + "\nx"}, home=fx.home, runner=run)
            self.assertEqual(code, 2)
            code, _ = mh.action_launch_cli({"provider": "codex", "home": "relative/path"}, home=fx.home, runner=run)
            self.assertEqual(code, 2)
            outside = tempfile.TemporaryDirectory()
            try:
                code, _ = mh.action_launch_cli({"provider": "codex", "home": outside.name}, home=fx.home, runner=run)
            finally:
                outside.cleanup()
            self.assertEqual(code, 2)
            code, _ = mh.action_launch_cli({"provider": "codex", "home": str(fx.mkdir("Desktop/x"))}, home=fx.home, runner=run)
            self.assertEqual(code, 2)
            self.assertEqual(calls, [])

    def test_launch_cli_writes_command_and_opens(self):
        with Fixture() as fx:
            fx.cli("codex")
            acct = fx.mkdir("my accounts/it's one")
            calls = []
            run = lambda argv: calls.append(argv) or 0
            code, res = mh.action_launch_cli(
                {"provider": "codex", "home": str(acct)}, home=fx.home,
                env={"EDGEDECK_WIDGET_CACHE_DIR": str(fx.cache)}, runner=run,
            )
            self.assertEqual(code, 0, res)
            self.assertEqual(len(calls), 1)
            self.assertEqual(calls[0][0], "/usr/bin/open")
            launcher = Path(calls[0][1])
            self.assertTrue(launcher.is_file())
            self.assertEqual(launcher.parent, fx.cache)
            self.assertTrue(launcher.stat().st_mode & stat.S_IXUSR)
            text = launcher.read_text()
            import shlex
            self.assertIn("export HOME=" + shlex.quote(str(acct)), text)
            self.assertIn("exec " + shlex.quote(str(fx.bin / "codex")), text)

    def test_launch_cli_missing_binary(self):
        with Fixture() as fx:
            code, res = mh.action_launch_cli({"provider": "kimi", "home": str(fx.home)}, home=fx.home, runner=lambda a: 0)
        self.assertEqual(code, 1)
        self.assertFalse(res["ok"])

    def test_launch_app_allowlist_and_env(self):
        with Fixture() as fx:
            fx.app("Antigravity.app")
            fx.app("Codex.app")
            iso = fx.mkdir(".gemini-accounts/two")
            calls = []
            run = lambda argv: calls.append(argv) or 0
            kw = dict(home=fx.home, runner=run, app_dirs=[fx.apps])
            self.assertEqual(mh.action_launch_app({"provider": "google", "app": "terminal", "home": str(fx.home)}, **kw)[0], 2)
            self.assertEqual(mh.action_launch_app({"provider": "evil", "app": "codex", "home": str(fx.home)}, **kw)[0], 2)
            self.assertEqual(mh.action_launch_app({"provider": "google", "app": "codex", "home": str(fx.home)}, **kw)[0], 2)
            self.assertEqual(calls, [])
            code, _ = mh.action_launch_app({"provider": "google", "app": "antigravity", "home": str(fx.home)}, **kw)
            self.assertEqual(code, 0)
            self.assertEqual(calls[-1], ["/usr/bin/open", "-a", str(fx.apps / "Antigravity.app")])
            code, _ = mh.action_launch_app({"provider": "google", "app": "antigravity", "home": str(iso)}, **kw)
            self.assertEqual(code, 0)
            self.assertEqual(
                calls[-1],
                ["/usr/bin/open", "-n", "--env", f"HOME={iso}", "-a", str(fx.apps / "Antigravity.app")],
            )
            code, _ = mh.action_launch_app({"provider": "google", "app": "gemini", "home": str(fx.home)}, **kw)
            self.assertEqual(code, 1)

    def test_open_home(self):
        with Fixture() as fx:
            calls = []
            code, _ = mh.action_open_home({"home": str(fx.home)}, home=fx.home, runner=lambda a: calls.append(a) or 0)
            self.assertEqual(code, 0)
            self.assertEqual(calls, [["/usr/bin/open", str(fx.home)]])
            self.assertEqual(mh.action_open_home({"home": "/"}, home=fx.home, runner=lambda a: 0)[0], 2)
            self.assertEqual(mh.action_open_home({}, home=fx.home, runner=lambda a: 0)[0], 2)

    def test_dispatch_unknown_action(self):
        code, res = mh.dispatch(["multi_home.py", "rm"])
        self.assertEqual(code, 2)
        self.assertFalse(res["ok"])

    def test_rust_l1_native_binary_manifest_and_contract_parity(self):
        import shlex
        import subprocess

        ext_root = MODULE_PATH.parent
        manifest = json.loads((ext_root / "manifest.json").read_text(encoding="utf-8"))
        bin_rel = "bin/edgedeck-multi-home"
        for action in manifest["actions"]:
            self.assertEqual(action["path"], bin_rel, action["id"])
        bin_path = ext_root / bin_rel
        self.assertTrue(bin_path.is_file() and not bin_path.is_symlink())
        self.assertTrue(os.access(bin_path, os.X_OK))

        with Fixture() as fx:
            fx.cli("agy")
            fx.cli("claude")
            fx.app("Antigravity.app")
            fx.mkdir(".gemini-accounts/second")
            fx.mkdir(".claude-accounts/work")
            fx.mkdir("extra/acct1/.codex")
            fx.mkdir("Desktop/leak/.codex")

            raw_cfg = {"extraHomeDirs": "~/extra, ~/Desktop", "showSingleAccountFlat": True}
            py_cfg = mh.sanitize_config(raw_cfg)
            base_env = {
                **os.environ,
                "HOME": str(fx.home),
                "EDGEDECK_WIDGET_CACHE_DIR": str(fx.cache),
                "EDGEDECK_EXT_CONFIG_JSON": json.dumps(raw_cfg),
            }

            for mode in ("card", "workbench"):
                py_snap = mh.build_snapshot(py_cfg, mode=mode, home=fx.home)
                proc = subprocess.run(
                    [
                        str(bin_path),
                        "status",
                        "--mode",
                        mode,
                        "--home-dir",
                        str(fx.home),
                        "--cli-dir",
                        str(fx.bin),
                        "--app-dir",
                        str(fx.apps),
                    ],
                    env=base_env,
                    capture_output=True,
                    text=True,
                    timeout=5,
                    check=True,
                )
                rs_snap = json.loads(proc.stdout)
                py_snap.pop("updatedAt", None)
                rs_snap.pop("updatedAt", None)
                self.assertEqual(rs_snap, py_snap, f"Parity mismatch in mode={mode}")

            special_acct = fx.mkdir("my accounts/it's one")
            cli_proc = subprocess.run(
                [
                    str(bin_path),
                    "launch_cli",
                    "--home-dir",
                    str(fx.home),
                    "--cli-dir",
                    str(fx.bin),
                    "--cache-dir",
                    str(fx.cache),
                    "--dry-run",
                ],
                env={
                    **base_env,
                    "EDGEDECK_EXT_PARAMS_JSON": json.dumps(
                        {"provider": "claude", "home": str(special_acct)}
                    ),
                },
                capture_output=True,
                text=True,
                timeout=5,
            )
            self.assertEqual(cli_proc.returncode, 0, cli_proc.stdout)
            launchers = list(fx.cache.glob("multihome-*.command"))
            self.assertEqual(len(launchers), 1)
            self.assertEqual(stat.S_IMODE(launchers[0].stat().st_mode), 0o700)
            script_text = launchers[0].read_text(encoding="utf-8")
            self.assertIn("export HOME=" + shlex.quote(str(special_acct)), script_text)

            tcc_proc = subprocess.run(
                [
                    str(bin_path),
                    "launch_cli",
                    "--home-dir",
                    str(fx.home),
                    "--cli-dir",
                    str(fx.bin),
                    "--dry-run",
                ],
                env={
                    **base_env,
                    "EDGEDECK_EXT_PARAMS_JSON": json.dumps(
                        {"provider": "claude", "home": str(fx.home / "Desktop/leak")}
                    ),
                },
                capture_output=True,
                text=True,
                timeout=5,
            )
            self.assertEqual(tcc_proc.returncode, 2)


if __name__ == "__main__":
    unittest.main()
