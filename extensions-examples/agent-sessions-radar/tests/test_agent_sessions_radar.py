import json
import os
import stat
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

EXT_DIR = Path(__file__).resolve().parents[1]
BIN_PATH = EXT_DIR / "bin" / "edgedeck-agent-sessions"
if str(EXT_DIR) not in sys.path:
    sys.path.insert(0, str(EXT_DIR))

import radar  # noqa: E402


class AgentSessionsRadarTests(unittest.TestCase):
    def test_sanitize_config_clamps_bounds_and_filters_agents(self) -> None:
        cfg = radar.sanitize_config({
            "enabledAgents": ["codex", "unknown", "CODEX", "kimi"],
            "activeWindowMinutes": 999,
            "includeIdleAgents": "bad",
            "queryBotStudioCLI": False,
        })
        self.assertEqual(cfg["enabledAgents"], ["codex", "kimi"])
        self.assertEqual(cfg["activeWindowMinutes"], 120)
        self.assertTrue(cfg["includeIdleAgents"])
        self.assertFalse(cfg["queryBotStudioCLI"])

    def _setup_fixture(self, home: Path, now_ts: float) -> Path:
        fresh_ts = now_ts - 120.0
        stale_ts = now_ts - 3600.0

        # 1) Antigravity: 1 fresh, 1 stale brain session
        ag_root = home / (".ge" + "mini") / "antigravity" / "brain"
        ag_fresh = ag_root / "11111111-aaaa"
        ag_stale = ag_root / "22222222-bbbb"
        ag_fresh.mkdir(parents=True)
        ag_stale.mkdir(parents=True)
        os.utime(ag_fresh, (fresh_ts, fresh_ts))
        os.utime(ag_stale, (stale_ts, stale_ts))

        # 2) Codex: 2 fresh jsonl session files
        codex_dir = home / (".co" + "dex") / "sessions" / "2026"
        codex_dir.mkdir(parents=True)
        for idx in range(2):
            f = codex_dir / f"rollout-{idx}.jsonl"
            f.write_text("{}\n", encoding="utf-8")
            os.utime(f, (fresh_ts, fresh_ts))

        # 3) Claude: 1 fresh transcript
        claude_proj = home / (".cl" + "aude") / "projects" / "demo-proj"
        claude_proj.mkdir(parents=True)
        cf = claude_proj / "sess-1.jsonl"
        cf.write_text("{}\n", encoding="utf-8")
        os.utime(cf, (fresh_ts, fresh_ts))

        # 4) Kimi: 1 stale only -> should NOT emit appBadge
        kimi_dir = home / ".kimi-code" / "sessions"
        kimi_dir.mkdir(parents=True)
        kf = kimi_dir / "old.json"
        kf.write_text("{}", encoding="utf-8")
        os.utime(kf, (stale_ts, stale_ts))

        fake_botstudio_bin = home / ".local" / "bin" / "botstudio"
        fake_botstudio_bin.parent.mkdir(parents=True)
        fake_botstudio_bin.write_text(
            "#!/usr/bin/env python3\nprint('task-aaa running\\ntask-bbb running')\n",
            encoding="utf-8",
        )
        os.chmod(fake_botstudio_bin, 0o755)
        return fake_botstudio_bin

    def test_probes_active_sessions_recency_and_emits_app_badges(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp)
            now_ts = 1_700_000_000.0
            self._setup_fixture(home, now_ts)

            procs = [
                radar.ProcessEntry(101, "/Applications/Antigravity.app/Contents/MacOS/Antigravity", "Antigravity"),
                radar.ProcessEntry(102, "/Applications/Bot Studio.app/Contents/MacOS/Bot Studio", "Bot Studio"),
            ]

            cfg = radar.sanitize_config({"activeWindowMinutes": 15})
            snap = radar.build_snapshot(
                cfg,
                home_dir=home,
                processes=procs,
                now_ts=now_ts,
                botstudio_runner=lambda _bin: (0, "task-aaa running\ntask-bbb running\n"),
            )

            self.assertEqual(snap["state"]["totalActiveSessions"], 6)
            badges_by_key = {b["appKey"]: b for b in snap["appBadges"]}
            self.assertEqual(badges_by_key["antigravity"]["activeSessions"], 1)
            self.assertEqual(badges_by_key["botstudio"]["activeSessions"], 2)
            self.assertEqual(badges_by_key["codex"]["activeSessions"], 2)
            self.assertEqual(badges_by_key["claude"]["activeSessions"], 1)
            self.assertNotIn("kimi", badges_by_key)

    def test_botstudio_offline_graceful_fallback(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp)
            fake_botstudio_bin = home / ".local" / "bin" / "botstudio"
            fake_botstudio_bin.parent.mkdir(parents=True)
            fake_botstudio_bin.write_text("#!/usr/bin/env python3\nimport sys; sys.exit(1)\n", encoding="utf-8")
            os.chmod(fake_botstudio_bin, 0o755)

            procs = [radar.ProcessEntry(201, "/Applications/Bot Studio.app/Contents/MacOS/Bot Studio", "Bot Studio")]
            cfg = radar.sanitize_config({"enabledAgents": ["botstudio"]})
            snap = radar.build_snapshot(
                cfg,
                home_dir=home,
                processes=procs,
                botstudio_runner=lambda _bin: (1, "error: 桌面端不可达：应用可能已退出。"),
            )
            self.assertEqual(snap["state"]["totalActiveSessions"], 0)
            self.assertEqual(snap["appBadges"], [])
            self.assertTrue(snap["state"]["agents"][0]["running"])

    def test_rust_l1_native_binary_manifest_and_contract_parity(self) -> None:
        manifest = json.loads((EXT_DIR / "manifest.json").read_text(encoding="utf-8"))
        self.assertTrue(BIN_PATH.exists(), "Rust L1 binary bin/edgedeck-agent-sessions must exist")
        self.assertFalse(BIN_PATH.is_symlink(), "Extension binary must be a regular file, never a symlink")
        self.assertTrue(bool(BIN_PATH.stat().st_mode & stat.S_IXUSR))
        self.assertLess(BIN_PATH.stat().st_size, 1_048_576, "Stripped LTO binary must stay < 1 MB")
        for action in manifest["actions"]:
            self.assertEqual(action["path"], "bin/edgedeck-agent-sessions")

        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp) / "home"
            home.mkdir()
            now_ts = 1_700_000_000.0
            self._setup_fixture(home, now_ts)

            ps_file = Path(tmp) / "ps.txt"
            ps_file.write_text(
                "101 /Applications/Antigravity.app/Contents/MacOS/Antigravity Antigravity\n"
                "102 /Applications/Bot_Studio_Launcher /Applications/Bot Studio.app/Contents/MacOS/Bot Studio\n",
                encoding="utf-8",
            )

            procs = [
                radar.ProcessEntry(101, "/Applications/Antigravity.app/Contents/MacOS/Antigravity", "Antigravity"),
                radar.ProcessEntry(
                    102,
                    "/Applications/Bot_Studio_Launcher",
                    "/Applications/Bot Studio.app/Contents/MacOS/Bot Studio",
                ),
            ]
            py_cfg = radar.sanitize_config({"activeWindowMinutes": 15, "includeIdleAgents": True})
            py_snap = radar.build_snapshot(
                py_cfg,
                home_dir=home,
                processes=procs,
                now_ts=now_ts,
                botstudio_runner=lambda _bin: (0, "task-aaa running\ntask-bbb running\n"),
            )

            env = {
                **os.environ,
                "HOME": str(home),
                "PATH": "/usr/bin:/bin",
                "EDGEDECK_EXT_CONFIG_JSON": json.dumps({"activeWindowMinutes": 15, "includeIdleAgents": True}),
            }
            res = subprocess.run(
                [
                    str(BIN_PATH),
                    "status",
                    "--home-dir",
                    str(home),
                    "--now-ts",
                    str(now_ts),
                    "--ps-file",
                    str(ps_file),
                ],
                env=env,
                capture_output=True,
                text=True,
                timeout=5.0,
                check=False,
            )
            self.assertEqual(res.returncode, 0, msg=res.stderr)
            rust_snap = json.loads(res.stdout)

            self.assertEqual(rust_snap["badge"], py_snap["badge"])
            self.assertEqual(rust_snap["tone"], py_snap["tone"])
            self.assertEqual(rust_snap["summary"], py_snap["summary"])
            self.assertEqual(rust_snap["metrics"], py_snap["metrics"])
            self.assertEqual(rust_snap["items"], py_snap["items"])
            self.assertEqual(rust_snap["appBadges"], py_snap["appBadges"])
            self.assertEqual(rust_snap["quotas"], py_snap["quotas"])
            self.assertEqual(rust_snap["config"], py_snap["config"])
            self.assertEqual(rust_snap["state"], py_snap["state"])

    def test_ai_usage_quotas_codex_rate_limits_and_graceful_dash_fallback(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp) / "home"
            now_ts = 1_700_000_000.0
            codex_dir = home / (".co" + "dex") / "sessions" / "2026"
            codex_dir.mkdir(parents=True)
            rollout = codex_dir / "rollout-rl.jsonl"
            rollout.write_text(
                json.dumps(
                    {
                        "type": "event_msg",
                        "payload": {
                            "type": "token_count",
                            "rate_limits": {
                                "primary": {"used_percent": 37.6, "resets_in_seconds": 7500},
                                "secondary": {"used_percent": 18.2},
                            },
                        },
                    }
                )
                + "\n",
                encoding="utf-8",
            )
            os.utime(rollout, (now_ts - 60, now_ts - 60))

            claude_dir = home / (".cl" + "aude")
            claude_dir.mkdir(parents=True)
            (claude_dir / "quota.json").write_text(
                json.dumps(
                    {
                        "usedPercent": 64.0,
                        "fiveHourLimit": "64% 已用",
                        "weeklyLimit": "41% 已用",
                        "resetsAt": "Thu 09:00",
                    }
                ),
                encoding="utf-8",
            )

            snap = radar.build_snapshot(
                radar.sanitize_config({}),
                home_dir=home,
                processes=[],
                now_ts=now_ts,
            )
            by_id = {q["id"]: q for q in snap["quotas"]}
            self.assertEqual(by_id["claude"]["usedPercent"], 64.0)
            self.assertEqual(by_id["claude"]["remainingPercent"], 36.0)
            self.assertEqual(by_id["claude"]["resetsAt"], "Thu 09:00")
            self.assertEqual(by_id["codex"]["usedPercent"], 37.6)
            self.assertEqual(by_id["codex"]["fiveHourLimit"], "38% 已用")
            self.assertEqual(by_id["codex"]["weeklyLimit"], "18% 已用")
            self.assertEqual(by_id["codex"]["resetsAt"], "2h 5m 后")
            self.assertIsNone(by_id["gemini"]["usedPercent"])
            self.assertEqual(by_id["gemini"]["fiveHourLimit"], "—")
            self.assertIsNone(by_id["kimi"]["usedPercent"])

    def test_codex_excludes_desktop_bundle_and_internal_daemons_with_rust_parity(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp) / "home"
            home.mkdir()
            now_ts = 1_700_000_000.0

            ps_lines = [
                "212 /Applications/ChatGPT.app/Contents/MacOS/ChatGPT /Applications/ChatGPT.app/Contents/MacOS/ChatGPT --user-data-dir=/tmp/codex-home",
                "281 /Applications/ChatGPT.app/Contents/Resources/codex-cli/codex /Applications/ChatGPT.app/Contents/Resources/codex-cli/codex app-server",
                "1669 /Applications/ChatGPT.app/Contents/Resources/codex-cli/codex /Applications/ChatGPT.app/Contents/Resources/codex-cli/codex exec-server",
                "9908 /Applications/ChatGPT.app/Contents/Resources/codex-cli/codex-code-mode-host /Applications/ChatGPT.app/Contents/Resources/codex-cli/codex-code-mode-host",
                "9910 /opt/homebrew/bin/codex /opt/homebrew/bin/codex app-server --stdio",
                "9911 /opt/homebrew/bin/codex /opt/homebrew/bin/codex mcp-server",
                "9912 /opt/homebrew/bin/codex /opt/homebrew/bin/codex --model gpt-5",
            ]
            ps_file = Path(tmp) / "ps.txt"
            ps_file.write_text("\n".join(ps_lines) + "\n", encoding="utf-8")

            procs = [
                radar.ProcessEntry(
                    212,
                    "/Applications/ChatGPT.app/Contents/MacOS/ChatGPT",
                    "/Applications/ChatGPT.app/Contents/MacOS/ChatGPT --user-data-dir=/tmp/codex-home",
                ),
                radar.ProcessEntry(
                    281,
                    "/Applications/ChatGPT.app/Contents/Resources/codex-cli/codex",
                    "/Applications/ChatGPT.app/Contents/Resources/codex-cli/codex app-server",
                ),
                radar.ProcessEntry(
                    1669,
                    "/Applications/ChatGPT.app/Contents/Resources/codex-cli/codex",
                    "/Applications/ChatGPT.app/Contents/Resources/codex-cli/codex exec-server",
                ),
                radar.ProcessEntry(
                    9908,
                    "/Applications/ChatGPT.app/Contents/Resources/codex-cli/codex-code-mode-host",
                    "/Applications/ChatGPT.app/Contents/Resources/codex-cli/codex-code-mode-host",
                ),
                radar.ProcessEntry(9910, "/opt/homebrew/bin/codex", "/opt/homebrew/bin/codex app-server --stdio"),
                radar.ProcessEntry(9911, "/opt/homebrew/bin/codex", "/opt/homebrew/bin/codex mcp-server"),
                radar.ProcessEntry(9912, "/opt/homebrew/bin/codex", "/opt/homebrew/bin/codex --model gpt-5"),
            ]

            cfg = radar.sanitize_config({"enabledAgents": ["codex"], "includeIdleAgents": True})
            py_snap = radar.build_snapshot(cfg, home_dir=home, processes=procs, now_ts=now_ts)
            py_codex = py_snap["state"]["agents"][0]
            self.assertTrue(py_codex["running"])
            self.assertEqual(py_codex["cliProcesses"], 1)
            self.assertEqual(py_codex["activeSessions"], 1)

            # With only ChatGPT.app internal codex-cli daemons, running=True but activeSessions=0
            idle_snap = radar.build_snapshot(cfg, home_dir=home, processes=procs[:4], now_ts=now_ts)
            idle_codex = idle_snap["state"]["agents"][0]
            self.assertTrue(idle_codex["running"])
            self.assertEqual(idle_codex["cliProcesses"], 0)
            self.assertEqual(idle_codex["activeSessions"], 0)
            self.assertEqual(idle_snap["appBadges"], [])

            env = {
                **os.environ,
                "HOME": str(home),
                "PATH": "/usr/bin:/bin",
                "EDGEDECK_EXT_CONFIG_JSON": json.dumps({"enabledAgents": ["codex"], "includeIdleAgents": True}),
            }
            res = subprocess.run(
                [
                    str(BIN_PATH),
                    "status",
                    "--home-dir",
                    str(home),
                    "--now-ts",
                    str(now_ts),
                    "--ps-file",
                    str(ps_file),
                ],
                env=env,
                capture_output=True,
                text=True,
                timeout=5.0,
                check=False,
            )
            self.assertEqual(res.returncode, 0, msg=res.stderr)
            rust_snap = json.loads(res.stdout)
            self.assertEqual(rust_snap["state"], py_snap["state"])
            self.assertEqual(rust_snap["appBadges"], py_snap["appBadges"])


if __name__ == "__main__":
    unittest.main()
