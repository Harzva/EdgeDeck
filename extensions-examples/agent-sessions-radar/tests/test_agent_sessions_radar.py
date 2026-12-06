import os
import sys
import tempfile
import time
import unittest
from pathlib import Path

EXT_DIR = Path(__file__).resolve().parents[1]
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

    def test_probes_active_sessions_recency_and_emits_app_badges(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp)
            now_ts = 1_700_000_000.0
            fresh_ts = now_ts - 120.0
            stale_ts = now_ts - 3600.0

            # 1) Antigravity: 1 fresh, 1 stale brain session
            ag_fresh = home / ".gemini" / "antigravity" / "brain" / "11111111-aaaa"
            ag_stale = home / ".gemini" / "antigravity" / "brain" / "22222222-bbbb"
            ag_fresh.mkdir(parents=True)
            ag_stale.mkdir(parents=True)
            os.utime(ag_fresh, (fresh_ts, fresh_ts))
            os.utime(ag_stale, (stale_ts, stale_ts))

            # 2) Codex: 2 fresh jsonl session files
            codex_dir = home / ".codex" / "sessions" / "2026"
            codex_dir.mkdir(parents=True)
            for idx in range(2):
                f = codex_dir / f"rollout-{idx}.jsonl"
                f.write_text("{}\n", encoding="utf-8")
                os.utime(f, (fresh_ts, fresh_ts))

            # 3) Claude: 1 fresh transcript
            claude_proj = home / ".claude" / "projects" / "demo-proj"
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
            fake_botstudio_bin.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
            os.chmod(fake_botstudio_bin, 0o755)

            procs = [
                radar.ProcessEntry(101, "/Applications/Antigravity.app/Contents/MacOS/Antigravity", "Antigravity"),
                radar.ProcessEntry(102, "~/Applications/Bot Studio.app/Contents/MacOS/Bot Studio", "Bot Studio"),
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
            fake_botstudio_bin.write_text("#!/bin/sh\nexit 1\n", encoding="utf-8")
            os.chmod(fake_botstudio_bin, 0o755)

            procs = [radar.ProcessEntry(201, "~/Applications/Bot Studio.app/Contents/MacOS/Bot Studio", "Bot Studio")]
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


if __name__ == "__main__":
    unittest.main()
