#!/usr/bin/env python3
"""Minimal ~40-line zero-compile starter extension for EdgeDeck & HarvisBar."""

from __future__ import annotations

import datetime as dt
import json
import os
import platform
import sys


def load_params() -> dict:
    raw = os.environ.get("EDGEDECK_EXT_PARAMS_JSON") or os.environ.get("HARVIS_EXT_PARAMS_JSON") or "{}"
    try:
        parsed = json.loads(raw)
        return parsed if isinstance(parsed, dict) else {}
    except json.JSONDecodeError:
        return {}


def main() -> int:
    mode = sys.argv[1] if len(sys.argv) > 1 else "popover-summary"
    now = dt.datetime.now().astimezone()
    clock = now.strftime("%H:%M:%S")
    host = platform.node().split(".")[0] or "Mac"

    if mode == "popover-summary":
        payload = {
            "badge": "就绪",
            "tone": "ok",
            "summary": f"{host} · 改完脚本即可在 EdgeDeck 热生效，无需 Xcode 编译。",
            "metrics": [
                {"label": "状态", "value": "正常", "tone": "ok"},
                {"label": "刷新", "value": clock},
            ],
            "items": [
                {"id": "ping-row", "label": "点击触发示例动作", "detail": "ping", "tone": "ok", "action": "ping", "params": {"from": "card"}}
            ],
            "updatedAt": now.isoformat(timespec="seconds"),
        }
    else:
        params = load_params()
        who = str(params.get("from") or "EdgeDeck").strip()[:40]
        payload = {"ok": True, "message": f"你好，{who}！（{clock}）", "host": host, "time": clock, "params": params}

    print(json.dumps(payload, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
