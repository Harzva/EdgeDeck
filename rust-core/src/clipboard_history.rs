//! MicroShell-RS L1 native engine for `clipboard-history`.
//!
//! 100% local, zero-TCC, zero-polling clipboard ledger engine:
//! - Ordering & bounding (pinned items first, unpinned capped at `maxHistoryItems - pinned`)
//! - Card & workbench snapshot rendering (`maxCardRows` 3..=8, relative time labels, `📌 ` prefix)
//! - Direct UTF-8 stdin piping to `/usr/bin/pbcopy` for `copy_item`
//! - Atomic `0600` ledger persistence for `toggle_pin`, `delete_item`, `clear_unpinned`, `clear_all`

use crate::json::JsonValue;
use crate::time_util::{
    home_dir_from_env, is_dry_run, load_params_json, load_raw_config_json, now_iso8601_utc,
    now_unix_secs, parse_iso8601_to_unix_secs, run_cmd_with_stdin, truncate_chars,
    write_atomic_0600,
};
use std::collections::HashMap;
use std::fs;
use std::path::{Path, PathBuf};
use std::time::Duration;

const VALID_KINDS: [&str; 5] = ["text", "url", "code", "path", "image"];
const MAX_LEDGER_BYTES: u64 = 16 * 1024 * 1024;

#[derive(Clone, Debug)]
pub struct ClipboardConfig {
    pub max_card_rows: usize,
    pub max_history_items: usize,
}

#[derive(Clone, Debug)]
pub struct ClipboardItem {
    pub id: String,
    pub kind: String,
    pub preview: String,
    pub content: String,
    pub source_app: Option<String>,
    pub copied_at: String,
    pub is_pinned: bool,
}

#[derive(Clone, Debug)]
pub struct ClipboardLedger {
    pub schema_version: i64,
    pub updated_at: String,
    pub items: Vec<ClipboardItem>,
}

fn kind_label(kind: &str) -> &'static str {
    match kind {
        "url" => "链接",
        "code" => "代码",
        "path" => "路径",
        "image" => "图片",
        _ => "文本",
    }
}

pub fn default_history_path(env: &HashMap<String, String>) -> PathBuf {
    if let Some(dir) = env
        .get("EDGEDECK_WIDGET_DATA_DIR")
        .map(|s| s.trim())
        .filter(|s| !s.is_empty())
    {
        return PathBuf::from(dir).join("history.json");
    }
    home_dir_from_env(env)
        .join("Library")
        .join("Application Support")
        .join("EdgeDeck")
        .join("WidgetData")
        .join("clipboard-history")
        .join("history.json")
}

fn json_int_opt(v: Option<&JsonValue>) -> Option<i64> {
    match v? {
        JsonValue::Number(n) if n.is_finite() => Some(*n as i64),
        JsonValue::Str(s) => s.trim().parse::<i64>().ok(),
        _ => None,
    }
}

pub fn load_config(env: &HashMap<String, String>) -> ClipboardConfig {
    let raw = load_raw_config_json(env);
    let max_card_rows = raw
        .as_ref()
        .and_then(|o| json_int_opt(o.get("maxCardRows")))
        .map(|n| n.clamp(3, 8) as usize)
        .unwrap_or(4);
    let max_history_items = raw
        .as_ref()
        .and_then(|o| json_int_opt(o.get("maxHistoryItems")))
        .map(|n| n.clamp(20, 200) as usize)
        .unwrap_or(100);
    ClipboardConfig {
        max_card_rows,
        max_history_items,
    }
}

fn json_scalar_to_string(v: Option<&JsonValue>) -> String {
    match v {
        Some(JsonValue::Str(s)) => s.clone(),
        Some(JsonValue::Number(n)) if n.is_finite() => {
            if n.fract() == 0.0 {
                (*n as i64).to_string()
            } else {
                n.to_string()
            }
        }
        _ => String::new(),
    }
}

pub fn normalize_item(raw: &JsonValue) -> Option<ClipboardItem> {
    if !raw.is_object() {
        return None;
    }
    let item_id = json_scalar_to_string(raw.get("id")).trim().to_string();
    let content = json_scalar_to_string(raw.get("content"));
    if item_id.is_empty() || content.is_empty() {
        return None;
    }
    let raw_kind = json_scalar_to_string(raw.get("kind"))
        .trim()
        .to_ascii_lowercase();
    let kind = if VALID_KINDS.contains(&raw_kind.as_str()) {
        raw_kind
    } else {
        "text".to_string()
    };

    let mut preview = json_scalar_to_string(raw.get("preview")).trim().to_string();
    if preview.is_empty() {
        let collapsed = content.split_whitespace().collect::<Vec<_>>().join(" ");
        preview = truncate_chars(&collapsed, 120);
    }

    let source_app = raw
        .get_str("sourceApp")
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(String::from);

    let copied_at = json_scalar_to_string(raw.get("copiedAt"))
        .trim()
        .to_string();
    let is_pinned = match raw.get("isPinned") {
        Some(JsonValue::Bool(b)) => *b,
        Some(JsonValue::Number(n)) => *n != 0.0,
        Some(JsonValue::Str(s)) => !s.is_empty(),
        _ => false,
    };

    Some(ClipboardItem {
        id: item_id,
        kind,
        preview,
        content,
        source_app,
        copied_at,
        is_pinned,
    })
}

impl ClipboardItem {
    fn to_json(&self) -> JsonValue {
        JsonValue::obj(vec![
            ("id", JsonValue::Str(self.id.clone())),
            ("kind", JsonValue::Str(self.kind.clone())),
            ("preview", JsonValue::Str(self.preview.clone())),
            ("content", JsonValue::Str(self.content.clone())),
            (
                "sourceApp",
                match &self.source_app {
                    Some(app) => JsonValue::Str(app.clone()),
                    None => JsonValue::Null,
                },
            ),
            ("copiedAt", JsonValue::Str(self.copied_at.clone())),
            ("isPinned", JsonValue::Bool(self.is_pinned)),
        ])
    }

    fn to_workbench_json(&self, now_secs: i64) -> JsonValue {
        JsonValue::obj(vec![
            ("id", JsonValue::Str(self.id.clone())),
            ("kind", JsonValue::Str(self.kind.clone())),
            ("preview", JsonValue::Str(self.preview.clone())),
            ("content", JsonValue::Str(self.content.clone())),
            (
                "sourceApp",
                match &self.source_app {
                    Some(app) => JsonValue::Str(app.clone()),
                    None => JsonValue::Null,
                },
            ),
            ("copiedAt", JsonValue::Str(self.copied_at.clone())),
            ("isPinned", JsonValue::Bool(self.is_pinned)),
            ("kindLabel", JsonValue::Str(kind_label(&self.kind).to_string())),
            (
                "relativeTime",
                JsonValue::Str(format_relative_time(&self.copied_at, now_secs)),
            ),
        ])
    }
}

pub fn load_ledger(history_path: &Path) -> ClipboardLedger {
    let empty = ClipboardLedger {
        schema_version: 1,
        updated_at: String::new(),
        items: Vec::new(),
    };
    let Ok(meta) = fs::metadata(history_path) else {
        return empty;
    };
    if !meta.is_file() || meta.len() > MAX_LEDGER_BYTES {
        return empty;
    }
    let Ok(text) = fs::read_to_string(history_path) else {
        return empty;
    };
    let Ok(parsed) = JsonValue::parse(&text) else {
        return empty;
    };
    let Some(raw_items) = parsed.get("items").and_then(JsonValue::as_array) else {
        return empty;
    };
    let mut items = Vec::with_capacity(raw_items.len());
    for raw in raw_items {
        if let Some(norm) = normalize_item(raw) {
            items.push(norm);
        }
    }
    let schema_version = json_int_opt(parsed.get("schemaVersion"))
        .filter(|&v| v > 0)
        .unwrap_or(1);
    let updated_at = parsed.get_str("updatedAt").unwrap_or("").to_string();
    ClipboardLedger {
        schema_version,
        updated_at,
        items,
    }
}

pub fn save_ledger(history_path: &Path, ledger: &ClipboardLedger) -> Result<(), String> {
    let updated = if ledger.updated_at.is_empty() {
        now_iso8601_utc()
    } else {
        ledger.updated_at.clone()
    };
    let payload = JsonValue::obj(vec![
        (
            "schemaVersion",
            JsonValue::Number(ledger.schema_version.max(1) as f64),
        ),
        ("updatedAt", JsonValue::Str(updated)),
        (
            "items",
            JsonValue::Array(ledger.items.iter().map(ClipboardItem::to_json).collect()),
        ),
    ]);
    let serialized = payload.to_json_pretty();
    write_atomic_0600(history_path, serialized.as_bytes())
}

pub fn order_and_bound_items(items: &[ClipboardItem], max_items: usize) -> Vec<ClipboardItem> {
    let mut pinned: Vec<ClipboardItem> = items.iter().filter(|i| i.is_pinned).cloned().collect();
    let unpinned_budget = max_items.saturating_sub(pinned.len());
    pinned.extend(
        items
            .iter()
            .filter(|i| !i.is_pinned)
            .take(unpinned_budget)
            .cloned(),
    );
    pinned
}

pub fn format_relative_time(copied_at: &str, now_secs: i64) -> String {
    if copied_at.is_empty() {
        return String::new();
    }
    if let Some(parsed) = parse_iso8601_to_unix_secs(copied_at) {
        let delta = (now_secs - parsed).max(0);
        if delta < 60 {
            return "刚刚".to_string();
        }
        if delta < 3600 {
            return format!("{} 分钟前", delta / 60);
        }
        if delta < 86400 {
            return format!("{} 小时前", delta / 3600);
        }
        return format!("{} 天前", delta / 86400);
    }
    truncate_chars(copied_at, 16)
}

pub fn compact_label(preview: &str, is_pinned: bool, limit: usize) -> String {
    let clean = preview.split_whitespace().collect::<Vec<_>>().join(" ");
    let truncated = if clean.chars().count() > limit {
        let mut s = truncate_chars(&clean, limit.saturating_sub(1));
        s.push('…');
        s
    } else {
        clean
    };
    if is_pinned {
        format!("📌 {}", truncated)
    } else {
        truncated
    }
}

pub fn build_snapshot(
    history_path: &Path,
    config: &ClipboardConfig,
    mode: &str,
    now_secs: i64,
) -> JsonValue {
    let ledger = load_ledger(history_path);
    let ordered = order_and_bound_items(&ledger.items, config.max_history_items);

    let total_count = ordered.len();
    let pinned_count = ordered.iter().filter(|i| i.is_pinned).count();

    let mut url_cnt = 0usize;
    let mut code_cnt = 0usize;
    let mut path_cnt = 0usize;
    let mut text_cnt = 0usize;
    let mut image_cnt = 0usize;
    for item in &ordered {
        match item.kind.as_str() {
            "url" => url_cnt += 1,
            "code" => code_cnt += 1,
            "path" => path_cnt += 1,
            "image" => image_cnt += 1,
            _ => text_cnt += 1,
        }
    }
    let url_path_count = url_cnt + path_cnt;

    let badge = if total_count > 0 {
        format!("{} 条", total_count)
    } else {
        "等待捕获".to_string()
    };
    let summary = if total_count > 0 {
        format!(
            "已本地记录 {} 条剪贴板历史 · 置顶 {} 条（点击行直接复制）",
            total_count, pinned_count
        )
    } else {
        "零后台轮询：切换应用或展开侧边栏时自动捕获剪贴板，自动跳过密码管理器".to_string()
    };

    let mut card_rows = Vec::new();
    for item in ordered.iter().take(config.max_card_rows) {
        let mut parts = vec![kind_label(&item.kind).to_string()];
        if let Some(app) = &item.source_app {
            parts.push(app.clone());
        }
        let rel = format_relative_time(&item.copied_at, now_secs);
        if !rel.is_empty() {
            parts.push(rel);
        }
        card_rows.push(JsonValue::obj(vec![
            ("id", JsonValue::Str(item.id.clone())),
            ("label", JsonValue::Str(compact_label(&item.preview, item.is_pinned, 56))),
            ("detail", JsonValue::Str(parts.join(" · "))),
            (
                "tone",
                if item.is_pinned {
                    JsonValue::Str("accent".to_string())
                } else {
                    JsonValue::Null
                },
            ),
            ("action", JsonValue::Str("copy_item".to_string())),
            (
                "params",
                JsonValue::obj(vec![("id", JsonValue::Str(item.id.clone()))]),
            ),
        ]));
    }

    let top_tone = if total_count > 0 { "ok" } else { "accent" };
    let metrics = vec![
        JsonValue::obj(vec![
            ("label", JsonValue::Str("总记录".to_string())),
            ("value", JsonValue::Str(format!("{} 条", total_count))),
            ("tone", JsonValue::Str(top_tone.to_string())),
        ]),
        JsonValue::obj(vec![
            ("label", JsonValue::Str("已置顶".to_string())),
            ("value", JsonValue::Str(format!("{} 条", pinned_count))),
            (
                "tone",
                if pinned_count > 0 {
                    JsonValue::Str("accent".to_string())
                } else {
                    JsonValue::Null
                },
            ),
        ]),
        JsonValue::obj(vec![
            ("label", JsonValue::Str("链接 / 路径".to_string())),
            ("value", JsonValue::Str(format!("{} 条", url_path_count))),
            ("tone", JsonValue::Null),
        ]),
    ];

    let mut entries: Vec<(&str, JsonValue)> = vec![
        ("badge", JsonValue::Str(badge)),
        ("tone", JsonValue::Str(top_tone.to_string())),
        ("summary", JsonValue::Str(summary)),
        ("metrics", JsonValue::Array(metrics)),
        ("items", JsonValue::Array(card_rows)),
        ("updatedAt", JsonValue::Str(now_iso8601_utc())),
    ];

    if mode == "workbench" {
        let workbench_items: Vec<JsonValue> = ordered
            .iter()
            .map(|it| it.to_workbench_json(now_secs))
            .collect();
        let state = JsonValue::obj(vec![
            ("items", JsonValue::Array(workbench_items)),
            (
                "counts",
                JsonValue::obj(vec![
                    ("all", JsonValue::Number(total_count as f64)),
                    ("pinned", JsonValue::Number(pinned_count as f64)),
                    ("url", JsonValue::Number(url_cnt as f64)),
                    ("code", JsonValue::Number(code_cnt as f64)),
                    ("path", JsonValue::Number(path_cnt as f64)),
                    ("text", JsonValue::Number(text_cnt as f64)),
                    ("image", JsonValue::Number(image_cnt as f64)),
                ]),
            ),
            (
                "maxCardRows",
                JsonValue::Number(config.max_card_rows as f64),
            ),
            (
                "maxHistoryItems",
                JsonValue::Number(config.max_history_items as f64),
            ),
            (
                "storagePath",
                JsonValue::Str(history_path.to_string_lossy().into_owned()),
            ),
        ]);
        entries.push(("state", state));
    }

    JsonValue::obj(entries)
}

fn run_pbcopy(payload_bytes: &[u8]) -> Result<(), String> {
    let pbcopy_bin = if Path::new("/usr/bin/pbcopy").exists() {
        "/usr/bin/pbcopy"
    } else {
        "pbcopy"
    };
    let out = run_cmd_with_stdin(pbcopy_bin, &[], payload_bytes, Duration::from_secs(3))?;
    if out.code != 0 {
        return Err(format!("pbcopy exited with code {}", out.code));
    }
    Ok(())
}

pub fn action_copy_item(
    history_path: &Path,
    item_id: &str,
    dry_run: bool,
) -> (i32, JsonValue) {
    let clean_id = item_id.trim();
    if clean_id.is_empty() {
        return (
            2,
            JsonValue::obj(vec![
                ("ok", JsonValue::Bool(false)),
                ("error", JsonValue::Str("缺少条目 ID".to_string())),
            ]),
        );
    }
    let ledger = load_ledger(history_path);
    let Some(target) = ledger.items.iter().find(|it| it.id == clean_id) else {
        return (
            1,
            JsonValue::obj(vec![
                ("ok", JsonValue::Bool(false)),
                (
                    "error",
                    JsonValue::Str("未找到对应的剪贴板条目".to_string()),
                ),
            ]),
        );
    };

    if !dry_run {
        if let Err(err) = run_pbcopy(target.content.as_bytes()) {
            return (
                1,
                JsonValue::obj(vec![
                    ("ok", JsonValue::Bool(false)),
                    (
                        "error",
                        JsonValue::Str(format!("写入剪贴板失败：{}", err)),
                    ),
                ]),
            );
        }
    }

    let snippet = compact_label(&target.preview, false, 40);
    (
        0,
        JsonValue::obj(vec![
            ("ok", JsonValue::Bool(true)),
            ("id", JsonValue::Str(clean_id.to_string())),
            (
                "message",
                JsonValue::Str(format!("已复制到剪贴板：{}", snippet)),
            ),
        ]),
    )
}

pub fn action_toggle_pin(history_path: &Path, item_id: &str) -> (i32, JsonValue) {
    let clean_id = item_id.trim();
    if clean_id.is_empty() {
        return (
            2,
            JsonValue::obj(vec![
                ("ok", JsonValue::Bool(false)),
                ("error", JsonValue::Str("缺少条目 ID".to_string())),
            ]),
        );
    }
    let mut ledger = load_ledger(history_path);
    for item in &mut ledger.items {
        if item.id == clean_id {
            item.is_pinned = !item.is_pinned;
            let new_pinned = item.is_pinned;
            ledger.updated_at = now_iso8601_utc();
            if let Err(err) = save_ledger(history_path, &ledger) {
                return (
                    1,
                    JsonValue::obj(vec![
                        ("ok", JsonValue::Bool(false)),
                        ("error", JsonValue::Str(format!("保存失败：{}", err))),
                    ]),
                );
            }
            let state_label = if new_pinned {
                "已置顶该条目"
            } else {
                "已取消置顶"
            };
            return (
                0,
                JsonValue::obj(vec![
                    ("ok", JsonValue::Bool(true)),
                    ("id", JsonValue::Str(clean_id.to_string())),
                    ("isPinned", JsonValue::Bool(new_pinned)),
                    ("message", JsonValue::Str(state_label.to_string())),
                ]),
            );
        }
    }
    (
        1,
        JsonValue::obj(vec![
            ("ok", JsonValue::Bool(false)),
            (
                "error",
                JsonValue::Str("未找到对应的剪贴板条目".to_string()),
            ),
        ]),
    )
}

pub fn action_delete_item(history_path: &Path, item_id: &str) -> (i32, JsonValue) {
    let clean_id = item_id.trim();
    if clean_id.is_empty() {
        return (
            2,
            JsonValue::obj(vec![
                ("ok", JsonValue::Bool(false)),
                ("error", JsonValue::Str("缺少条目 ID".to_string())),
            ]),
        );
    }
    let mut ledger = load_ledger(history_path);
    let before = ledger.items.len();
    ledger.items.retain(|it| it.id != clean_id);
    if ledger.items.len() == before {
        return (
            1,
            JsonValue::obj(vec![
                ("ok", JsonValue::Bool(false)),
                (
                    "error",
                    JsonValue::Str("未找到对应的剪贴板条目".to_string()),
                ),
            ]),
        );
    }
    ledger.updated_at = now_iso8601_utc();
    if let Err(err) = save_ledger(history_path, &ledger) {
        return (
            1,
            JsonValue::obj(vec![
                ("ok", JsonValue::Bool(false)),
                ("error", JsonValue::Str(format!("保存失败：{}", err))),
            ]),
        );
    }
    (
        0,
        JsonValue::obj(vec![
            ("ok", JsonValue::Bool(true)),
            ("id", JsonValue::Str(clean_id.to_string())),
            ("remaining", JsonValue::Number(ledger.items.len() as f64)),
            ("message", JsonValue::Str("已删除该条剪贴板记录".to_string())),
        ]),
    )
}

pub fn action_clear_unpinned(history_path: &Path) -> (i32, JsonValue) {
    let mut ledger = load_ledger(history_path);
    let before = ledger.items.len();
    ledger.items.retain(|it| it.is_pinned);
    let remaining = ledger.items.len();
    let removed = before.saturating_sub(remaining);
    ledger.updated_at = now_iso8601_utc();
    if let Err(err) = save_ledger(history_path, &ledger) {
        return (
            1,
            JsonValue::obj(vec![
                ("ok", JsonValue::Bool(false)),
                ("error", JsonValue::Str(format!("保存失败：{}", err))),
            ]),
        );
    }
    (
        0,
        JsonValue::obj(vec![
            ("ok", JsonValue::Bool(true)),
            ("removed", JsonValue::Number(removed as f64)),
            ("remaining", JsonValue::Number(remaining as f64)),
            (
                "message",
                JsonValue::Str(format!(
                    "已清空 {} 条未置顶记录（保留 {} 条置顶）",
                    removed, remaining
                )),
            ),
        ]),
    )
}

pub fn action_clear_all(history_path: &Path) -> (i32, JsonValue) {
    let mut ledger = load_ledger(history_path);
    let removed = ledger.items.len();
    ledger.items.clear();
    ledger.updated_at = now_iso8601_utc();
    if let Err(err) = save_ledger(history_path, &ledger) {
        return (
            1,
            JsonValue::obj(vec![
                ("ok", JsonValue::Bool(false)),
                ("error", JsonValue::Str(format!("保存失败：{}", err))),
            ]),
        );
    }
    (
        0,
        JsonValue::obj(vec![
            ("ok", JsonValue::Bool(true)),
            ("removed", JsonValue::Number(removed as f64)),
            ("remaining", JsonValue::Number(0.0)),
            (
                "message",
                JsonValue::Str("已清空全部本地剪贴板历史记录".to_string()),
            ),
        ]),
    )
}

pub fn dispatch(argv: &[String], env: &HashMap<String, String>) -> (i32, JsonValue) {
    let mut command = "status".to_string();
    let mut command_set = false;
    let mut mode = "card".to_string();
    let mut cli_id = String::new();
    let mut history_override: Option<PathBuf> = None;
    let mut now_override: Option<i64> = None;
    let mut cli_dry_run = false;

    let mut i = 1usize;
    while i < argv.len() {
        let arg = argv[i].as_str();
        match arg {
            "--mode" => {
                if let Some(val) = argv.get(i + 1) {
                    mode = val.clone();
                    i += 2;
                } else {
                    return (
                        2,
                        JsonValue::obj(vec![
                            ("ok", JsonValue::Bool(false)),
                            ("error", JsonValue::Str("--mode 需要参数".to_string())),
                        ]),
                    );
                }
            }
            "--id" => {
                if let Some(val) = argv.get(i + 1) {
                    cli_id = val.clone();
                    i += 2;
                } else {
                    return (
                        2,
                        JsonValue::obj(vec![
                            ("ok", JsonValue::Bool(false)),
                            ("error", JsonValue::Str("--id 需要参数".to_string())),
                        ]),
                    );
                }
            }
            "--history-path" => {
                if let Some(val) = argv.get(i + 1) {
                    history_override = Some(PathBuf::from(val));
                    i += 2;
                } else {
                    i += 1;
                }
            }
            "--now-epoch" => {
                if let Some(val) = argv.get(i + 1) {
                    now_override = val.parse::<i64>().ok();
                    i += 2;
                } else {
                    i += 1;
                }
            }
            "--dry-run" => {
                cli_dry_run = true;
                i += 1;
            }
            other if !other.starts_with('-') && !command_set => {
                command = other.trim().to_string();
                command_set = true;
                i += 1;
            }
            _ => {
                i += 1;
            }
        }
    }

    if !matches!(mode.as_str(), "card" | "workbench") {
        return (
            2,
            JsonValue::obj(vec![
                ("ok", JsonValue::Bool(false)),
                (
                    "error",
                    JsonValue::Str(format!("Unsupported mode: {}", mode)),
                ),
            ]),
        );
    }

    let history_path = history_override.unwrap_or_else(|| default_history_path(env));
    let config = load_config(env);
    let params = load_params_json(env);
    let dry_run = cli_dry_run || is_dry_run(&params, env);
    let target_id = params
        .get_str("id")
        .filter(|s| !s.trim().is_empty())
        .map(|s| s.trim().to_string())
        .unwrap_or_else(|| cli_id.trim().to_string());
    let now_secs = now_override.unwrap_or_else(now_unix_secs);

    match command.as_str() {
        "status" | "refresh" => (0, build_snapshot(&history_path, &config, &mode, now_secs)),
        "copy_item" => action_copy_item(&history_path, &target_id, dry_run),
        "toggle_pin" => action_toggle_pin(&history_path, &target_id),
        "delete_item" => action_delete_item(&history_path, &target_id),
        "clear_unpinned" => action_clear_unpinned(&history_path),
        "clear_all" => action_clear_all(&history_path),
        other => (
            2,
            JsonValue::obj(vec![
                ("ok", JsonValue::Bool(false)),
                (
                    "error",
                    JsonValue::Str(format!("Unsupported command: {}", other)),
                ),
            ]),
        ),
    }
}
