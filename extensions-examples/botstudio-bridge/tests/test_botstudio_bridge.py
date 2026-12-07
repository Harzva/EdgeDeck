from __future__ import annotations

import importlib.util
import json
import os
import plistlib
import sys
import tempfile
import unittest
from pathlib import Path
from urllib.parse import parse_qs, urlparse


def _load_bridge_module():
    script_path = Path(__file__).resolve().parent.parent / "botstudio_bridge.py"
    spec = importlib.util.spec_from_file_location("botstudio_bridge", script_path)
    assert spec and spec.loader
    mod = importlib.util.module_from_spec(spec)
    sys.modules["botstudio_bridge"] = mod
    spec.loader.exec_module(mod)
    return mod


bridge = _load_bridge_module()


class BotStudioBridgeTests(unittest.TestCase):
    def _make_fake_env(self, root: Path) -> tuple[Path, Path, Path]:
        home = root / "home"
        bin_dir = home / ".local" / "bin"
        bin_dir.mkdir(parents=True)
        cli = bin_dir / "botstudio"
        cli.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
        os.chmod(cli, 0o755)

        apps_dir = root / "Applications"
        app_bundle = apps_dir / "Bot Studio.app" / "Contents"
        app_bundle.mkdir(parents=True)
        return home, cli, apps_dir

    def test_sanitize_config_clamps_bounds(self) -> None:
        cfg = bridge.sanitize_config({"maxBots": 999, "preferredSide": "bottom", "includeOfflineHint": "bad"})
        self.assertEqual(cfg["maxBots"], 40)
        self.assertEqual(cfg["preferredSide"], "left")
        self.assertTrue(cfg["includeOfflineHint"])

    def test_subagent_recursion_guard_never_calls_cli(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            home, _, apps_dir = self._make_fake_env(Path(tmp))
            called = False

            def forbidden_runner(_cmd: list[str]) -> tuple[int, str, str]:
                nonlocal called
                called = True
                return 0, "[]", ""

            rc, snap = bridge.action_status(
                bridge.DEFAULT_CONFIG,
                home=home,
                env={"BOTSTUDIO_SUBAGENT": "1", "PATH": ""},
                app_dirs=[apps_dir],
                cli_runner=forbidden_runner,
            )
            self.assertEqual(rc, 0)
            self.assertFalse(called, "CLI must NOT be invoked when BOTSTUDIO_SUBAGENT=1")
            self.assertTrue(snap["state"]["subagentGuarded"])
            self.assertEqual(snap["badge"], "防递归保护")
            self.assertEqual(snap["state"]["bots"], [])

    def test_json_discovery_strips_secrets_and_filters_tcc_workspace(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            home, _, apps_dir = self._make_fake_env(Path(tmp))
            safe_proj = home / "Projects" / "EdgeDeck"
            safe_proj.mkdir(parents=True)
            tcc_proj = home / "Desktop" / "SecretDoc"
            tcc_proj.mkdir(parents=True)

            payload = {
                "bots": [
                    {
                        "id": "architect-bot",
                        "name": "架构师 Bot",
                        "role": "Swift & Rust 架构评审",
                        "model": "claude-opus-4-6",
                        "status": "running",
                        "workspace": str(safe_proj),
                        "apiKey": "CANARY_API_CREDENTIAL_99",
                        "access_token": "CANARY_BEARER_CREDENTIAL_88",
                    },
                    {
                        "id": "writer-bot",
                        "name": "选题主笔",
                        "role": "内容策划",
                        "model": "gemini-3-pro",
                        "status": "idle",
                        "workspace": str(tcc_proj),
                    },
                ]
            }

            rc, snap = bridge.action_status(
                bridge.DEFAULT_CONFIG,
                home=home,
                env={"PATH": ""},
                app_dirs=[apps_dir],
                cli_runner=lambda _cmd: (0, json.dumps(payload, ensure_ascii=False), ""),
            )
            self.assertEqual(rc, 0)
            self.assertEqual(snap["tone"], "ok")
            self.assertEqual(snap["badge"], "2 个 Bot")
            serialized = json.dumps(snap, ensure_ascii=False)
            self.assertNotIn("CANARY_API_CREDENTIAL_99", serialized)
            self.assertNotIn("CANARY_BEARER_CREDENTIAL_88", serialized)

            bots = snap["state"]["bots"]
            self.assertEqual(len(bots), 2)
            self.assertEqual(bots[0]["id"], "architect-bot")
            self.assertEqual(bots[0]["status"], "running")
            self.assertEqual(bots[0]["workspace"], str(safe_proj))
            # Desktop TCC path must be stripped from workspace metadata.
            self.assertEqual(bots[1]["workspace"], "")
            self.assertEqual(len(snap["items"]), 2)
            self.assertEqual(len(snap["items"][0]["buttons"]), 2)

    def test_offline_desktop_graceful_degradation_zero_fake_bots(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            home, _, apps_dir = self._make_fake_env(Path(tmp))
            calls: list[list[str]] = []

            def offline_runner(cmd: list[str]) -> tuple[int, str, str]:
                calls.append(cmd)
                return 1, "", "error: 桌面端不可达：应用可能已退出。"

            rc, snap = bridge.action_status(
                bridge.DEFAULT_CONFIG,
                home=home,
                env={"PATH": ""},
                app_dirs=[apps_dir],
                cli_runner=offline_runner,
            )
            self.assertEqual(rc, 0)
            self.assertEqual(len(calls), 1, "Should fail fast on desktop-offline without redundant retries")
            self.assertFalse(snap["state"]["desktopOnline"])
            self.assertEqual(snap["state"]["bots"], [])
            self.assertEqual(snap["badge"], "离线待机")
            self.assertEqual(snap["items"][0]["action"], "open_app")

    def test_pin_bot_builds_shortcut_bundle_and_edgedeck_handoff_url(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            home, _, apps_dir = self._make_fake_env(root)
            shortcuts_dir = root / "Shortcuts"
            proj_dir = home / "Developer" / "WatchPaw"
            proj_dir.mkdir(parents=True)

            dispatched: list[list[str]] = []
            rc, res = bridge.action_pin_bot(
                {
                    "botId": "watchpaw-vet",
                    "name": "宠物临床顾问",
                    "role": "猫犬临床知识库问答",
                    "model": "gemini-3-pro",
                    "workspace": str(proj_dir),
                    "side": "left",
                },
                bridge.DEFAULT_CONFIG,
                home=home,
                env={"PATH": ""},
                app_dirs=[apps_dir],
                shortcuts_root=shortcuts_dir,
                cmd_runner=lambda cmd: (dispatched.append(cmd) or (0, "", "")),
            )
            self.assertEqual(rc, 0)
            self.assertTrue(res["ok"])
            self.assertEqual(len(dispatched), 1)
            self.assertEqual(dispatched[0][0], "/usr/bin/open")

            shortcut_path = Path(res["shortcutPath"])
            self.assertTrue((shortcut_path / "Contents" / "Info.plist").is_file())
            launcher = shortcut_path / "Contents" / "MacOS" / "bot-launcher"
            self.assertTrue(os.access(launcher, os.X_OK))
            with open(shortcut_path / "Contents" / "Info.plist", "rb") as fp:
                plist = plistlib.load(fp)
            self.assertTrue(plist.get("LSUIElement"))

            parsed = urlparse(res["url"])
            self.assertEqual(parsed.scheme, "edgedeck")
            self.assertEqual(parsed.netloc, "dock")
            self.assertEqual(parsed.path, "/pin")
            qs = parse_qs(parsed.query)
            self.assertEqual(qs["sourceAgent"], ["Bot Studio"])
            self.assertEqual(qs["sessionID"], ["watchpaw-vet"])
            self.assertEqual(qs["groupTag"], ["ai-agent"])
            self.assertEqual(qs["side"], ["left"])
            self.assertEqual(qs["projectPath"], [str(proj_dir)])
            self.assertIn("gemini-3-pro", qs["summaryNote"][0])

            # Reject path traversal / malformed botId
            bad_rc, bad_res = bridge.action_pin_bot(
                {"botId": "../evil;rm -rf"},
                bridge.DEFAULT_CONFIG,
                home=home,
                shortcuts_root=shortcuts_dir,
            )
            self.assertEqual(bad_rc, 2)
            self.assertFalse(bad_res["ok"])


if __name__ == "__main__":
    unittest.main()
