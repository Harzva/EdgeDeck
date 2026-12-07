from __future__ import annotations

import base64
import datetime as dt
import hashlib
import json
import os
import sqlite3
import stat
import struct
import subprocess
import tempfile
import unittest
import zlib
from pathlib import Path

EXT_DIR = Path(__file__).resolve().parents[1]
BIN_PATH = EXT_DIR / "bin" / "ctxpress-edgedeck"
MAX_BIN_BYTES = 5 * 1024 * 1024
MAX_STATUS_BYTES = 256 * 1024
MAX_STORY_PACK_BYTES = 184_320
MAX_THUMB_BYTES = 512 * 1024


def make_png_bytes(width: int = 32, height: int = 24, rgb: tuple[int, int, int] = (15, 106, 82)) -> bytes:
    """Create a valid minimal RGB PNG using Python stdlib only."""
    r, g, b = rgb
    row = b"\x00" + bytes([r, g, b]) * width
    raw = row * height

    def chunk(tag: bytes, data: bytes) -> bytes:
        crc = zlib.crc32(tag + data) & 0xFFFFFFFF
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", crc)

    ihdr = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    return (
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", ihdr)
        + chunk(b"IDAT", zlib.compress(raw, level=6))
        + chunk(b"IEND", b"")
    )


def compute_tree_sha256(root: Path) -> str:
    """Deterministic SHA-256 over every entry path, file type, mode, and content under root."""
    hasher = hashlib.sha256()
    entries: list[Path] = []
    for dirpath, dirnames, filenames in os.walk(root, followlinks=False):
        dirnames.sort()
        filenames.sort()
        base = Path(dirpath)
        for name in dirnames:
            entries.append(base / name)
        for name in filenames:
            entries.append(base / name)
    entries.sort(key=lambda p: p.relative_to(root).as_posix())

    for path in entries:
        rel = path.relative_to(root).as_posix().encode("utf-8")
        st = os.lstat(path)
        hasher.update(rel + b"\x00")
        hasher.update(f"{stat.S_IFMT(st.st_mode):o}:{stat.S_IMODE(st.st_mode):o}\n".encode("ascii"))
        if stat.S_ISREG(st.st_mode):
            hasher.update(path.read_bytes())
            hasher.update(b"\x00")
        elif stat.S_ISLNK(st.st_mode):
            hasher.update(os.readlink(path).encode("utf-8") + b"\x00")
    return hasher.hexdigest()


def build_synthetic_home(home: Path) -> str:
    """Populate isolated synthetic Antigravity + Claude sessions with zero personal paths."""
    now = dt.datetime.now(dt.timezone.utc).replace(microsecond=0)
    t0 = (now - dt.timedelta(hours=3, minutes=20)).isoformat().replace("+00:00", "Z")
    t1 = (now - dt.timedelta(hours=3, minutes=15)).isoformat().replace("+00:00", "Z")
    t2 = (now - dt.timedelta(hours=3, minutes=10)).isoformat().replace("+00:00", "Z")
    t3 = (now - dt.timedelta(hours=3, minutes=5)).isoformat().replace("+00:00", "Z")
    t4 = (now - dt.timedelta(hours=3, minutes=2)).isoformat().replace("+00:00", "Z")
    t5 = (now - dt.timedelta(hours=3)).isoformat().replace("+00:00", "Z")

    # 1) Synthetic Antigravity database + brain directory with before/after PNGs & redaction target.
    conv_id = "11111111-2222-3333-4444-555555555555"
    agy_root = home / ".gemini" / "antigravity"
    brain_dir = agy_root / "brain" / conv_id
    logs_dir = brain_dir / ".system_generated" / "logs"
    logs_dir.mkdir(parents=True, exist_ok=True)

    db_path = agy_root / "conversation_summaries.db"
    conn = sqlite3.connect(db_path)
    try:
        conn.execute(
            """
            CREATE TABLE conversation_summaries (
                conversation_id TEXT PRIMARY KEY,
                title TEXT,
                preview TEXT,
                step_count INTEGER,
                last_modified_time TEXT,
                workspace_uris TEXT,
                agent_name TEXT,
                last_user_input_time TEXT
            )
            """
        )
        conn.execute(
            """
            INSERT INTO conversation_summaries VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            """,
            (
                conv_id,
                "重构选题工作台与前后对比视图",
                "把本地历史工程会话整理为脱敏图文草稿",
                6,
                t5,
                json.dumps(["file:///Users/alice/projects/demo-press"]),
                "default",
                t0,
            ),
        )
        conn.commit()
    finally:
        conn.close()

    synthetic_secret = "sk" + "-proj-fixtureToken0123456789ABCDEF"
    transcript_events = [
        {
            "step_index": 0,
            "source": "USER_EXPLICIT",
            "type": "USER_INPUT",
            "created_at": t0,
            "content": (
                "<USER_REQUEST>\n"
                "帮我把 /Users/alice/projects/demo-press 的交互面板重做一遍，保留 @before-ui.png 和 @after-ui.png 对比图。"
                f" 临时调试键 {synthetic_secret} 不要出现在导出内容里。\n"
                "</USER_REQUEST>"
            ),
        },
        {
            "step_index": 1,
            "source": "MODEL",
            "type": "PLANNER_RESPONSE",
            "created_at": t1,
            "content": "开始整理布局并运行本地构建检查。",
        },
        {
            "step_index": 2,
            "source": "MODEL",
            "type": "GENERIC",
            "created_at": t2,
            "content": "Command exited with code 1.\n\nCommand output:\nerror: layout overflow at 880px",
        },
        {
            "step_index": 3,
            "source": "USER_EXPLICIT",
            "type": "USER_INPUT",
            "created_at": t3,
            "content": "严禁使用原生下拉框，全部改成平铺筛选胶囊，并核对 @after-ui.png 的对齐效果。",
        },
        {
            "step_index": 4,
            "source": "MODEL",
            "type": "GENERIC",
            "created_at": t4,
            "content": "Command exited with code 0.\n\nCommand output:\nAll 12 checks passed cleanly.",
        },
        {
            "step_index": 5,
            "source": "MODEL",
            "type": "PLANNER_RESPONSE",
            "created_at": t5,
            "content": "已完成改造并通过全量验证，改后界面已保存到 after-ui.png。",
        },
    ]
    transcript_path = logs_dir / "transcript.jsonl"
    transcript_path.write_text(
        "\n".join(json.dumps(ev, ensure_ascii=False) for ev in transcript_events) + "\n",
        encoding="utf-8",
    )

    (brain_dir / "before-ui.png").write_bytes(make_png_bytes(48, 36, (180, 90, 70)))
    (brain_dir / "after-ui.png").write_bytes(make_png_bytes(48, 36, (15, 106, 82)))
    (brain_dir / "walkthrough.md").write_text("# 改动复盘\n\n完成前后视觉对比验证。\n", encoding="utf-8")

    # 2) Synthetic Claude Code session to exercise multi-source aggregation.
    claude_dir = home / ".claude" / "projects" / "-Users-alice-projects-demo-press"
    claude_dir.mkdir(parents=True, exist_ok=True)
    claude_events = [
        {
            "type": "user",
            "isSidechain": False,
            "sessionId": "claude-demo-001",
            "cwd": "/Users/alice/projects/demo-press",
            "timestamp": t1,
            "message": {"role": "user", "content": "请检查导出脚本并确认不会写入扩展源码目录。"},
        },
        {
            "type": "assistant",
            "sessionId": "claude-demo-001",
            "timestamp": t4,
            "message": {
                "role": "assistant",
                "content": [{"type": "text", "text": "已核对所有导出路径均指向数据目录，源码目录保持只读。"}],
            },
        },
    ]
    (claude_dir / "claude-demo-001.jsonl").write_text(
        "\n".join(json.dumps(ev, ensure_ascii=False) for ev in claude_events) + "\n",
        encoding="utf-8",
    )

    return f"antigravity:{conv_id}"


class ContextPressExtensionTests(unittest.TestCase):
    def _run_action(
        self,
        action: str,
        *,
        home_dir: Path,
        cache_dir: Path,
        data_dir: Path,
        params: dict | None = None,
        config: dict | None = None,
    ) -> subprocess.CompletedProcess[bytes]:
        env = {
            "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
            "HOME": str(home_dir),
            "TMPDIR": str(cache_dir),
            "EDGEDECK_EXT_DIR": str(EXT_DIR),
            "EDGEDECK_WIDGET_CACHE_DIR": str(cache_dir),
            "EDGEDECK_WIDGET_DATA_DIR": str(data_dir),
            "PYTHONDONTWRITEBYTECODE": "1",
        }
        if params is not None:
            env["EDGEDECK_EXT_PARAMS_JSON"] = json.dumps(params, ensure_ascii=False)
        if config is not None:
            env["EDGEDECK_EXT_CONFIG_JSON"] = json.dumps(config, ensure_ascii=False)
        return subprocess.run(
            [str(BIN_PATH), action],
            env=env,
            capture_output=True,
            timeout=25.0,
            check=False,
        )

    def test_manifest_and_binary_hygiene(self) -> None:
        manifest_path = EXT_DIR / "manifest.json"
        self.assertTrue(manifest_path.is_file(), "manifest.json must exist")
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
        self.assertEqual(manifest.get("schemaVersion"), 2)
        self.assertEqual(manifest.get("id"), "context-press")
        self.assertEqual(manifest.get("statusAction"), "status")
        self.assertTrue(manifest.get("hasWorkbench"))
        self.assertTrue((EXT_DIR / manifest["entry"]).is_file(), "workbench entry must exist")

        self.assertTrue(BIN_PATH.exists(), "bin/ctxpress-edgedeck must exist")
        self.assertFalse(BIN_PATH.is_symlink(), "bin/ctxpress-edgedeck must be a regular file, not a symlink")
        self.assertTrue(BIN_PATH.is_file())
        self.assertTrue(bool(BIN_PATH.stat().st_mode & stat.S_IXUSR), "bin/ctxpress-edgedeck must be executable")
        self.assertLess(BIN_PATH.stat().st_size, MAX_BIN_BYTES, "bin/ctxpress-edgedeck must stay < 5 MB")

        action_ids = {action["id"] for action in manifest.get("actions", [])}
        expected_actions = {
            "status",
            "rescan",
            "list",
            "detail",
            "story-pack",
            "drafts",
            "thumb",
            "copy-text",
            "export-pack",
            "push-wemediabot",
        }
        self.assertTrue(expected_actions.issubset(action_ids), f"Missing actions: {expected_actions - action_ids}")
        for action in manifest["actions"]:
            self.assertEqual(action["path"], "bin/ctxpress-edgedeck", action["id"])

    def test_actions_cache_redaction_security_and_tree_immutability(self) -> None:
        tree_before = compute_tree_sha256(EXT_DIR)

        with tempfile.TemporaryDirectory(prefix="ctxpress-ext-test-") as td:
            root = Path(td)
            home_dir = root / "home"
            cache_dir = root / "cache"
            data_dir = root / "data"
            home_dir.mkdir()
            cache_dir.mkdir()
            data_dir.mkdir()

            primary_session_id = build_synthetic_home(home_dir)
            base_cfg = {"minScore": 0, "windowDays": 30, "maxCardItems": 5}

            # 1) Cold status scan
            cold_res = self._run_action(
                "status",
                home_dir=home_dir,
                cache_dir=cache_dir,
                data_dir=data_dir,
                config=base_cfg,
            )
            self.assertEqual(cold_res.returncode, 0, msg=cold_res.stderr.decode("utf-8", errors="replace"))
            self.assertLessEqual(len(cold_res.stdout), MAX_STATUS_BYTES)
            cold_snap = json.loads(cold_res.stdout.decode("utf-8"))
            for key in ("badge", "tone", "summary", "metrics", "items", "updatedAt", "config", "state"):
                self.assertIn(key, cold_snap)
            self.assertFalse(cold_snap["state"]["cacheHit"])
            self.assertGreaterEqual(cold_snap["state"]["totals"]["sessions"], 2)
            self.assertGreaterEqual(cold_snap["state"]["totals"]["images"], 2)
            self.assertNotIn("/Users/alice", cold_res.stdout.decode("utf-8"))

            # 2) Warm status scan (must hit persistent cache and finish < 150ms)
            warm_res = self._run_action(
                "status",
                home_dir=home_dir,
                cache_dir=cache_dir,
                data_dir=data_dir,
                config=base_cfg,
            )
            self.assertEqual(warm_res.returncode, 0, msg=warm_res.stderr.decode("utf-8", errors="replace"))
            self.assertLessEqual(len(warm_res.stdout), MAX_STATUS_BYTES)
            warm_snap = json.loads(warm_res.stdout.decode("utf-8"))
            self.assertTrue(warm_snap["state"]["cacheHit"], "Warm status must return cacheHit == True")
            self.assertLess(
                warm_snap["state"]["elapsedMs"],
                150,
                f"Warm status elapsedMs too slow: {warm_snap['state']['elapsedMs']}",
            )

            # 3) Rescan forces fresh scan and refreshes cache
            rescan_res = self._run_action(
                "rescan",
                home_dir=home_dir,
                cache_dir=cache_dir,
                data_dir=data_dir,
                config=base_cfg,
            )
            self.assertEqual(rescan_res.returncode, 0, msg=rescan_res.stderr.decode("utf-8", errors="replace"))
            self.assertLessEqual(len(rescan_res.stdout), MAX_STATUS_BYTES)
            rescan_snap = json.loads(rescan_res.stdout.decode("utf-8"))
            self.assertFalse(rescan_snap["state"]["cacheHit"])
            self.assertGreaterEqual(rescan_snap["state"]["totals"]["sessions"], 2)

            # 4) List with filters
            list_res = self._run_action(
                "list",
                home_dir=home_dir,
                cache_dir=cache_dir,
                data_dir=data_dir,
                params={"source": "antigravity", "hasMedia": True, "offset": 0, "limit": 10},
                config=base_cfg,
            )
            self.assertEqual(list_res.returncode, 0, msg=list_res.stderr.decode("utf-8", errors="replace"))
            list_payload = json.loads(list_res.stdout.decode("utf-8"))
            self.assertTrue(list_payload["cacheHit"])
            self.assertGreaterEqual(list_payload["total"], 1)
            self.assertTrue(any(item["id"] == primary_session_id for item in list_payload["items"]))

            # 5) Detail (full redacted turns + no private path fields serialized)
            detail_res = self._run_action(
                "detail",
                home_dir=home_dir,
                cache_dir=cache_dir,
                data_dir=data_dir,
                params={"sessionId": primary_session_id},
            )
            self.assertEqual(detail_res.returncode, 0, msg=detail_res.stderr.decode("utf-8", errors="replace"))
            detail_text = detail_res.stdout.decode("utf-8")
            detail = json.loads(detail_text)
            self.assertEqual(detail["summary"]["id"], primary_session_id)
            self.assertGreaterEqual(len(detail["turns"]), 4)
            self.assertGreaterEqual(len(detail["media"]), 2)
            self.assertTrue(detail["redaction_audit"]["zero_leak_passed"])
            self.assertNotIn("/Users/alice", detail_text)
            self.assertNotIn("fixtureToken0123456789ABCDEF", detail_text)
            self.assertNotIn("source_file", detail["summary"])
            self.assertNotIn("brain_dir", detail["summary"])
            for media_item in detail["media"]:
                self.assertNotIn("abs_path", media_item)

            # 6) StoryPack (< 184320 bytes & zero_leak_passed == True)
            pack_res = self._run_action(
                "story-pack",
                home_dir=home_dir,
                cache_dir=cache_dir,
                data_dir=data_dir,
                params={"sessionId": primary_session_id},
            )
            self.assertEqual(pack_res.returncode, 0, msg=pack_res.stderr.decode("utf-8", errors="replace"))
            self.assertLess(len(pack_res.stdout), MAX_STORY_PACK_BYTES)
            pack_text = pack_res.stdout.decode("utf-8")
            pack = json.loads(pack_text)
            self.assertLess(pack["bytes_size"], MAX_STORY_PACK_BYTES)
            self.assertTrue(pack["redaction_audit"]["zero_leak_passed"])
            self.assertNotIn("/Users/alice", pack_text)
            self.assertNotIn("fixtureToken0123456789ABCDEF", pack_text)

            # 7) Drafts (WeChat 5 sections + Xiaohongshu titles/slides + lint)
            drafts_res = self._run_action(
                "drafts",
                home_dir=home_dir,
                cache_dir=cache_dir,
                data_dir=data_dir,
                params={"sessionId": primary_session_id},
            )
            self.assertEqual(drafts_res.returncode, 0, msg=drafts_res.stderr.decode("utf-8", errors="replace"))
            drafts = json.loads(drafts_res.stdout.decode("utf-8"))
            self.assertEqual(len(drafts["wechat"]["sections"]), 5)
            self.assertTrue(drafts["wechat"]["markdown"].strip())
            self.assertEqual(len(drafts["xiaohongshu"]["titles"]), 3)
            self.assertEqual(len(drafts["xiaohongshu"]["slides"]), 7)
            self.assertTrue(drafts["lint"]["zero_leak_passed"])

            # 8) Thumb: valid image token returns compact JPEG data URI
            image_media = [m for m in detail["media"] if m.get("kind") == "image"]
            self.assertGreaterEqual(len(image_media), 1)
            valid_token = image_media[0]["token"]
            self.assertEqual(len(valid_token), 24)
            thumb_res = self._run_action(
                "thumb",
                home_dir=home_dir,
                cache_dir=cache_dir,
                data_dir=data_dir,
                params={"token": valid_token},
            )
            self.assertEqual(thumb_res.returncode, 0, msg=thumb_res.stderr.decode("utf-8", errors="replace"))
            self.assertLess(len(thumb_res.stdout), MAX_THUMB_BYTES)
            thumb = json.loads(thumb_res.stdout.decode("utf-8"))
            self.assertTrue(thumb["ok"])
            self.assertEqual(thumb["token"], valid_token)
            self.assertEqual(thumb["mime"], "image/jpeg")
            self.assertTrue(thumb["dataUri"].startswith("data:image/jpeg;base64,"))
            jpeg_bytes = base64.b64decode(thumb["dataUri"].split(",", 1)[1])
            self.assertTrue(jpeg_bytes.startswith(b"\xff\xd8"), "Thumbnail dataUri must decode to valid JPEG")

            # 9) Thumb security: reject path traversal and non-hex / invalid tokens
            for bad_token in (
                "../../etc/passwd",
                "../before-ui.png",
                "not-hex",
                "0123456789abcdef",
                "0123456789ABCDEF01234567",
                "0123456789abcdef0123456g",
                "",
            ):
                bad_res = self._run_action(
                    "thumb",
                    home_dir=home_dir,
                    cache_dir=cache_dir,
                    data_dir=data_dir,
                    params={"token": bad_token},
                )
                self.assertNotEqual(bad_res.returncode, 0, f"thumb must reject invalid token: {bad_token!r}")
                raw_out = (bad_res.stdout or bad_res.stderr).decode("utf-8", errors="replace").strip()
                self.assertTrue(raw_out, f"thumb must return error JSON for {bad_token!r}")
                err_payload = json.loads(raw_out)
                self.assertFalse(err_payload.get("ok"), f"thumb ok must be False for {bad_token!r}")

            # 10) Export pack writes solely into EDGEDECK_WIDGET_DATA_DIR
            export_res = self._run_action(
                "export-pack",
                home_dir=home_dir,
                cache_dir=cache_dir,
                data_dir=data_dir,
                params={"sessionId": primary_session_id, "reveal": False},
            )
            self.assertEqual(export_res.returncode, 0, msg=export_res.stderr.decode("utf-8", errors="replace"))
            exported = json.loads(export_res.stdout.decode("utf-8"))
            self.assertTrue(exported["ok"])
            export_dir = Path(exported["exportDir"]).resolve()
            self.assertTrue(
                str(export_dir).startswith(str(data_dir.resolve())),
                f"exportDir {export_dir} escaped EDGEDECK_WIDGET_DATA_DIR {data_dir}",
            )
            for fname in ("story-pack.json", "wechat.md", "xiaohongshu.json"):
                fpath = export_dir / fname
                self.assertTrue(fpath.is_file() and fpath.stat().st_size > 0, f"Missing exported file {fname}")
            exported_pack = json.loads((export_dir / "story-pack.json").read_text(encoding="utf-8"))
            self.assertTrue(exported_pack["redaction_audit"]["zero_leak_passed"])

        tree_after = compute_tree_sha256(EXT_DIR)
        self.assertEqual(tree_before, tree_after, "Extension code directory MUST remain 100% read-only")


if __name__ == "__main__":
    unittest.main()
