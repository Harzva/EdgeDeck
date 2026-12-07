#!/usr/bin/env python3
"""EdgeDeck official extension: Clipboard History (100% local, zero TCC, zero polling)."""

from __future__ import annotations

import argparse
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
from typing import Any, Callable

VALID_KINDS = ("text", "url", "code", "path", "image")

KIND_LABELS: dict[str, str] = {
    "text": "文本",
    "url": "链接",
    "code": "代码",
    "path": "路径",
    "image": "图片",
}


def now_iso() -> str:
    return datetime.now(timezone.utc).isoformat(timespec="seconds").replace("+00:00", "Z")


def default_history_path(env: dict[str, str] | None = None) -> Path:
    source = os.environ if env is None else env
    data_dir = (source.get("EDGEDECK_WIDGET_DATA_DIR") or "").strip()
    if data_dir:
        return Path(data_dir) / "history.json"
    return (
        Path.home()
        / "Library"
        / "Application Support"
        / "EdgeDeck"
        / "WidgetData"
        / "clipboard-history"
        / "history.json"
    )


def load_config(env: dict[str, str] | None = None) -> dict[str, int]:
    source = os.environ if env is None else env
    raw_json = (source.get("EDGEDECK_EXT_CONFIG_JSON") or source.get("HARVIS_EXT_CONFIG_JSON") or "").strip()
    cfg_path = (source.get("EDGEDECK_EXT_CONFIG_PATH") or source.get("HARVIS_EXT_CONFIG_PATH") or "").strip()
    data: dict[str, Any] = {}
    if raw_json:
        try:
            parsed = json.loads(raw_json)
            if isinstance(parsed, dict):
                data = parsed
        except (TypeError, ValueError):
            data = {}
    elif cfg_path and Path(cfg_path).is_file():
        try:
            parsed = json.loads(Path(cfg_path).read_text(encoding="utf-8"))
            if isinstance(parsed, dict):
                data = parsed
        except (OSError, TypeError, ValueError):
            data = {}

    raw_rows = data.get("maxCardRows", 4)
    try:
        max_card_rows = max(3, min(8, int(raw_rows)))
    except (TypeError, ValueError):
        max_card_rows = 4

    raw_max = data.get("maxHistoryItems", 100)
    try:
        max_history_items = max(20, min(200, int(raw_max)))
    except (TypeError, ValueError):
        max_history_items = 100

    return {
        "maxCardRows": max_card_rows,
        "maxHistoryItems": max_history_items,
    }


def load_params(env: dict[str, str] | None = None) -> dict[str, Any]:
    source = os.environ if env is None else env
    raw = (source.get("EDGEDECK_EXT_PARAMS_JSON") or source.get("HARVIS_EXT_PARAMS_JSON") or "").strip()
    if not raw:
        return {}
    try:
        parsed = json.loads(raw)
        if isinstance(parsed, dict):
            return parsed
    except (TypeError, ValueError):
        pass
    return {}


def normalize_item(raw: Any) -> dict[str, Any] | None:
    if not isinstance(raw, dict):
        return None
    item_id = str(raw.get("id") or "").strip()
    content = str(raw.get("content") or "")
    if not item_id or not content:
        return None
    raw_kind = str(raw.get("kind") or "text").strip().lower()
    kind = raw_kind if raw_kind in VALID_KINDS else "text"
    preview = str(raw.get("preview") or "").strip()
    if not preview:
        preview = " ".join(content.split())[:120]
    source_app_raw = raw.get("sourceApp")
    source_app = str(source_app_raw).strip() if isinstance(source_app_raw, str) and source_app_raw.strip() else None
    copied_at = str(raw.get("copiedAt") or "").strip()
    is_pinned = bool(raw.get("isPinned", False))
    return {
        "id": item_id,
        "kind": kind,
        "preview": preview,
        "content": content,
        "sourceApp": source_app,
        "copiedAt": copied_at,
        "isPinned": is_pinned,
    }


def load_ledger(history_path: Path) -> dict[str, Any]:
    if not history_path.is_file():
        return {"schemaVersion": 1, "updatedAt": "", "items": []}
    try:
        parsed = json.loads(history_path.read_text(encoding="utf-8"))
        if isinstance(parsed, dict) and isinstance(parsed.get("items"), list):
            items: list[dict[str, Any]] = []
            for raw in parsed["items"]:
                norm = normalize_item(raw)
                if norm is not None:
                    items.append(norm)
            return {
                "schemaVersion": int(parsed.get("schemaVersion") or 1),
                "updatedAt": str(parsed.get("updatedAt") or ""),
                "items": items,
            }
    except (OSError, TypeError, ValueError):
        pass
    return {"schemaVersion": 1, "updatedAt": "", "items": []}


def save_ledger(history_path: Path, ledger: dict[str, Any]) -> None:
    history_path.parent.mkdir(parents=True, exist_ok=True)
    payload = {
        "schemaVersion": int(ledger.get("schemaVersion") or 1),
        "updatedAt": str(ledger.get("updatedAt") or now_iso()),
        "items": ledger.get("items", []),
    }
    fd, tmp_name = tempfile.mkstemp(prefix=".history-", suffix=".tmp", dir=str(history_path.parent))
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            json.dump(payload, handle, ensure_ascii=False, indent=2, sort_keys=True)
        os.chmod(tmp_name, 0o600)
        os.replace(tmp_name, history_path)
    finally:
        if os.path.exists(tmp_name):
            try:
                os.unlink(tmp_name)
            except OSError:
                pass


def order_and_bound_items(items: list[dict[str, Any]], max_items: int) -> list[dict[str, Any]]:
    pinned = [item for item in items if item.get("isPinned")]
    unpinned = [item for item in items if not item.get("isPinned")]
    unpinned_budget = max(0, max_items - len(pinned))
    return pinned + unpinned[:unpinned_budget]


def format_relative_time(copied_at: str, now_dt: datetime | None = None) -> str:
    if not copied_at:
        return ""
    try:
        parsed = datetime.fromisoformat(copied_at.replace("Z", "+00:00"))
        if parsed.tzinfo is None:
            parsed = parsed.replace(tzinfo=timezone.utc)
        ref = now_dt or datetime.now(timezone.utc)
        delta = max(0, int((ref - parsed).total_seconds()))
        if delta < 60:
            return "刚刚"
        if delta < 3600:
            return f"{delta // 60} 分钟前"
        if delta < 86400:
            return f"{delta // 3600} 小时前"
        return f"{delta // 86400} 天前"
    except ValueError:
        return copied_at[:16]


def compact_label(preview: str, is_pinned: bool, limit: int = 56) -> str:
    clean = " ".join(preview.split())
    if len(clean) > limit:
        clean = clean[: limit - 1] + "…"
    return f"📌 {clean}" if is_pinned else clean


def build_snapshot(
    history_path: Path,
    config: dict[str, int],
    mode: str = "card",
    now_dt: datetime | None = None,
) -> dict[str, Any]:
    ledger = load_ledger(history_path)
    ordered = order_and_bound_items(ledger["items"], config["maxHistoryItems"])

    total_count = len(ordered)
    pinned_count = sum(1 for item in ordered if item["isPinned"])
    kind_counts = {k: 0 for k in VALID_KINDS}
    for item in ordered:
        kind_counts[item["kind"]] = kind_counts.get(item["kind"], 0) + 1
    url_path_count = kind_counts["url"] + kind_counts["path"]

    badge = f"{total_count} 条" if total_count > 0 else "等待捕获"
    if total_count > 0:
        summary = f"已本地记录 {total_count} 条剪贴板历史 · 置顶 {pinned_count} 条（点击行直接复制）"
    else:
        summary = "零后台轮询：切换应用或展开侧边栏时自动捕获剪贴板，自动跳过密码管理器"

    card_rows: list[dict[str, Any]] = []
    for item in ordered[: config["maxCardRows"]]:
        kind_label = KIND_LABELS.get(item["kind"], "文本")
        parts = [kind_label]
        if item.get("sourceApp"):
            parts.append(str(item["sourceApp"]))
        rel = format_relative_time(item.get("copiedAt", ""), now_dt=now_dt)
        if rel:
            parts.append(rel)
        card_rows.append(
            {
                "id": item["id"],
                "label": compact_label(item["preview"], bool(item["isPinned"])),
                "detail": " · ".join(parts),
                "tone": "accent" if item["isPinned"] else None,
                "action": "copy_item",
                "params": {"id": item["id"]},
            }
        )

    snapshot: dict[str, Any] = {
        "badge": badge,
        "tone": "ok" if total_count > 0 else "accent",
        "summary": summary,
        "metrics": [
            {"label": "总记录", "value": f"{total_count} 条", "tone": "ok" if total_count > 0 else "accent"},
            {"label": "已置顶", "value": f"{pinned_count} 条", "tone": "accent" if pinned_count > 0 else None},
            {"label": "链接 / 路径", "value": f"{url_path_count} 条", "tone": None},
        ],
        "items": card_rows,
        "updatedAt": now_iso(),
    }

    if mode == "workbench":
        workbench_items = [
            {
                **item,
                "kindLabel": KIND_LABELS.get(item["kind"], "文本"),
                "relativeTime": format_relative_time(item.get("copiedAt", ""), now_dt=now_dt),
            }
            for item in ordered
        ]
        snapshot["state"] = {
            "items": workbench_items,
            "counts": {
                "all": total_count,
                "pinned": pinned_count,
                "url": kind_counts["url"],
                "code": kind_counts["code"],
                "path": kind_counts["path"],
                "text": kind_counts["text"],
                "image": kind_counts["image"],
            },
            "maxCardRows": config["maxCardRows"],
            "maxHistoryItems": config["maxHistoryItems"],
            "storagePath": str(history_path),
        }

    return snapshot


def run_pbcopy(payload_bytes: bytes) -> None:
    pbcopy_bin = "/usr/bin/pbcopy" if os.path.exists("/usr/bin/pbcopy") else "pbcopy"
    subprocess.run(
        [pbcopy_bin],
        input=payload_bytes,
        check=True,
        timeout=3,
    )


def action_copy_item(
    history_path: Path,
    item_id: str,
    copy_runner: Callable[[bytes], None] | None = None,
) -> tuple[int, dict[str, Any]]:
    clean_id = item_id.strip()
    if not clean_id:
        return 2, {"ok": False, "error": "缺少条目 ID"}
    ledger = load_ledger(history_path)
    target = next((item for item in ledger["items"] if item["id"] == clean_id), None)
    if target is None:
        return 1, {"ok": False, "error": "未找到对应的剪贴板条目"}

    runner = copy_runner or run_pbcopy
    try:
        runner(target["content"].encode("utf-8"))
    except (OSError, subprocess.SubprocessError) as exc:
        return 1, {"ok": False, "error": f"写入剪贴板失败：{exc}"}

    snippet = compact_label(target["preview"], False, limit=40)
    return 0, {
        "ok": True,
        "id": clean_id,
        "message": f"已复制到剪贴板：{snippet}",
    }


def action_toggle_pin(history_path: Path, item_id: str) -> tuple[int, dict[str, Any]]:
    clean_id = item_id.strip()
    if not clean_id:
        return 2, {"ok": False, "error": "缺少条目 ID"}
    ledger = load_ledger(history_path)
    for item in ledger["items"]:
        if item["id"] == clean_id:
            item["isPinned"] = not bool(item.get("isPinned", False))
            ledger["updatedAt"] = now_iso()
            save_ledger(history_path, ledger)
            state_label = "已置顶该条目" if item["isPinned"] else "已取消置顶"
            return 0, {
                "ok": True,
                "id": clean_id,
                "isPinned": item["isPinned"],
                "message": state_label,
            }
    return 1, {"ok": False, "error": "未找到对应的剪贴板条目"}


def action_delete_item(history_path: Path, item_id: str) -> tuple[int, dict[str, Any]]:
    clean_id = item_id.strip()
    if not clean_id:
        return 2, {"ok": False, "error": "缺少条目 ID"}
    ledger = load_ledger(history_path)
    before = len(ledger["items"])
    ledger["items"] = [item for item in ledger["items"] if item["id"] != clean_id]
    if len(ledger["items"]) == before:
        return 1, {"ok": False, "error": "未找到对应的剪贴板条目"}
    ledger["updatedAt"] = now_iso()
    save_ledger(history_path, ledger)
    return 0, {
        "ok": True,
        "id": clean_id,
        "remaining": len(ledger["items"]),
        "message": "已删除该条剪贴板记录",
    }


def action_clear_unpinned(history_path: Path) -> tuple[int, dict[str, Any]]:
    ledger = load_ledger(history_path)
    before = len(ledger["items"])
    kept = [item for item in ledger["items"] if item.get("isPinned")]
    removed = before - len(kept)
    ledger["items"] = kept
    ledger["updatedAt"] = now_iso()
    save_ledger(history_path, ledger)
    return 0, {
        "ok": True,
        "removed": removed,
        "remaining": len(kept),
        "message": f"已清空 {removed} 条未置顶记录（保留 {len(kept)} 条置顶）",
    }


def action_clear_all(history_path: Path) -> tuple[int, dict[str, Any]]:
    ledger = load_ledger(history_path)
    removed = len(ledger["items"])
    ledger["items"] = []
    ledger["updatedAt"] = now_iso()
    save_ledger(history_path, ledger)
    return 0, {
        "ok": True,
        "removed": removed,
        "remaining": 0,
        "message": "已清空全部本地剪贴板历史记录",
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="EdgeDeck Clipboard History extension")
    parser.add_argument(
        "command",
        nargs="?",
        default="status",
        choices=["status", "copy_item", "toggle_pin", "delete_item", "clear_unpinned", "clear_all"],
    )
    parser.add_argument("--mode", default="card", choices=["card", "workbench"])
    parser.add_argument("--id", dest="item_id", default="")
    args = parser.parse_args(argv)

    history_path = default_history_path()
    config = load_config()
    params = load_params()
    target_id = str(params.get("id") or args.item_id or "").strip()

    exit_code = 0
    if args.command == "status":
        result: dict[str, Any] = build_snapshot(history_path, config, mode=args.mode)
    elif args.command == "copy_item":
        exit_code, result = action_copy_item(history_path, target_id)
    elif args.command == "toggle_pin":
        exit_code, result = action_toggle_pin(history_path, target_id)
    elif args.command == "delete_item":
        exit_code, result = action_delete_item(history_path, target_id)
    elif args.command == "clear_unpinned":
        exit_code, result = action_clear_unpinned(history_path)
    elif args.command == "clear_all":
        exit_code, result = action_clear_all(history_path)
    else:
        exit_code, result = 2, {"ok": False, "error": f"Unsupported command: {args.command}"}

    sys.stdout.write(json.dumps(result, ensure_ascii=False))
    return exit_code


if __name__ == "__main__":
    raise SystemExit(main())
