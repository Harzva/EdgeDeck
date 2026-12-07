//! MicroShell-RS L1 native engine for `mac-activity-heatmap`.
//!
//! Zero-subprocess, zero-TCC activity heatmap & running-app uptime engine:
//! - Builds 16-week (`card`) or 24-week (`workbench`, 168 slots) Monday-aligned activity grids
//! - Computes current/best streaks, productive days, and 7d/30d app duration leaderboards
//! - Replaces `/bin/ps -axo pid,etime,rss,comm` subprocess spawning with direct Darwin kernel
//!   `proc_pidinfo` (`start_tvsec` + `rss_kb`) telemetry for `< 5 ms` workbench snapshots

use crate::darwin_proc::list_all_kernel_processes;
use crate::json::JsonValue;
use crate::time_util::{
    days_to_ymd, format_ymd, home_dir_from_env, load_raw_config_json, now_iso8601_utc,
    now_unix_secs, parse_ymd_days, today_local_days, weekday_mon0, write_atomic_0600,
};
use std::collections::{HashMap, HashSet};
use std::fs;
use std::path::{Path, PathBuf};

const MONTH_NAMES: [&str; 12] = [
    "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
];
const WEEKDAY_NAMES: [&str; 7] = [
    "Monday",
    "Tuesday",
    "Wednesday",
    "Thursday",
    "Friday",
    "Saturday",
    "Sunday",
];
const SYSTEM_DAEMON_PREFIXES: [&str; 4] = [
    "/System/Library/",
    "/Library/Apple/",
    "/Library/PrivilegedHelperTools/",
    "/Library/Application Support/",
];
const MAX_LEDGER_BYTES: u64 = 16 * 1024 * 1024;

#[derive(Clone, Debug)]
pub struct ActivityConfig {
    pub weeks_to_show: usize,
    pub productive_seconds: i64,
    pub excluded_apps: HashSet<String>,
}

#[derive(Clone, Debug)]
pub struct AppDuration {
    pub name: String,
    pub seconds: i64,
    pub label: String,
}

impl AppDuration {
    fn to_json(&self) -> JsonValue {
        JsonValue::obj(vec![
            ("name", JsonValue::Str(self.name.clone())),
            ("seconds", JsonValue::Number(self.seconds as f64)),
            ("label", JsonValue::Str(self.label.clone())),
        ])
    }
}

#[derive(Clone, Debug)]
struct UptimeBucket {
    name: String,
    uptime_seconds: i64,
    rss_kb: u64,
    process_count: usize,
}

pub fn default_activity_path(env: &HashMap<String, String>) -> PathBuf {
    if let Some(dir) = env
        .get("EDGEDECK_WIDGET_DATA_DIR")
        .map(|s| s.trim())
        .filter(|s| !s.is_empty())
    {
        return PathBuf::from(dir).join("activity.json");
    }
    home_dir_from_env(env)
        .join("Library")
        .join("Application Support")
        .join("EdgeDeck")
        .join("WidgetData")
        .join("mac-activity-heatmap")
        .join("activity.json")
}

fn json_int_opt(v: Option<&JsonValue>) -> Option<i64> {
    match v? {
        JsonValue::Number(n) if n.is_finite() => Some(*n as i64),
        JsonValue::Str(s) => s.trim().parse::<i64>().ok(),
        _ => None,
    }
}

pub fn load_config(env: &HashMap<String, String>) -> ActivityConfig {
    let raw = load_raw_config_json(env);
    let weeks_to_show = raw
        .as_ref()
        .and_then(|o| json_int_opt(o.get("weeksToShow")))
        .map(|n| n.clamp(8, 24) as usize)
        .unwrap_or(16);
    let productive_minutes = raw
        .as_ref()
        .and_then(|o| json_int_opt(o.get("productiveMinutes")))
        .map(|n| n.clamp(15, 480))
        .unwrap_or(120);
    let raw_excluded = raw
        .as_ref()
        .and_then(|o| o.get_str("excludedApps"))
        .unwrap_or("");
    let excluded_apps: HashSet<String> = raw_excluded
        .split(',')
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(|s| s.to_lowercase())
        .collect();

    ActivityConfig {
        weeks_to_show,
        productive_seconds: productive_minutes * 60,
        excluded_apps,
    }
}

fn load_ledger_days(activity_path: &Path) -> JsonValue {
    let Ok(meta) = fs::metadata(activity_path) else {
        return JsonValue::Object(Vec::new());
    };
    if !meta.is_file() || meta.len() > MAX_LEDGER_BYTES {
        return JsonValue::Object(Vec::new());
    }
    let Ok(text) = fs::read_to_string(activity_path) else {
        return JsonValue::Object(Vec::new());
    };
    let Ok(parsed) = JsonValue::parse(&text) else {
        return JsonValue::Object(Vec::new());
    };
    if let Some(days) = parsed.get("days").filter(|v| v.is_object()) {
        return days.clone();
    }
    JsonValue::Object(Vec::new())
}

pub fn format_duration(seconds: i64) -> String {
    let clamped = seconds.max(0);
    let mins = clamped / 60;
    let hours = mins / 60;
    let rem_mins = mins % 60;
    if hours > 0 {
        format!("{}h {}m", hours, rem_mins)
    } else if mins > 0 {
        format!("{}m", mins)
    } else if seconds > 0 {
        format!("{}s", seconds)
    } else {
        "0m".to_string()
    }
}

/// Parses BSD/macOS `ps` `etime` (`DD-HH:MM:SS`, `HH:MM:SS`, or `MM:SS`) into seconds.
pub fn parse_etime_seconds(etime_str: &str) -> i64 {
    let raw = etime_str.trim();
    if raw.is_empty() {
        return 0;
    }
    let (days, time_part) = if let Some((d_str, rest)) = raw.split_once('-') {
        if d_str.is_empty() || !d_str.bytes().all(|b| b.is_ascii_digit()) {
            return 0;
        }
        let Ok(d) = d_str.parse::<i64>() else {
            return 0;
        };
        (d, rest)
    } else {
        (0, raw)
    };

    let parts: Vec<&str> = time_part.split(':').collect();
    if !parts
        .iter()
        .all(|p| !p.is_empty() && p.bytes().all(|b| b.is_ascii_digit()))
    {
        return 0;
    }
    let (hours, mins, secs) = match parts.as_slice() {
        [mm, ss] => (
            0,
            mm.parse::<i64>().unwrap_or(0),
            ss.parse::<i64>().unwrap_or(0),
        ),
        [hh, mm, ss] => (
            hh.parse::<i64>().unwrap_or(0),
            mm.parse::<i64>().unwrap_or(0),
            ss.parse::<i64>().unwrap_or(0),
        ),
        _ => return 0,
    };
    days * 86400 + hours * 3600 + mins * 60 + secs
}

pub fn format_uptime_duration(seconds: i64) -> String {
    let total = seconds.max(0);
    let days = total / 86400;
    let hours = (total % 86400) / 3600;
    let mins = (total % 3600) / 60;
    if days > 0 {
        format!("{}d {}h", days, hours)
    } else if hours > 0 {
        format!("{}h {}m", hours, mins)
    } else if mins > 0 {
        format!("{}m", mins)
    } else if total > 0 {
        format!("{}s", total)
    } else {
        "0m".to_string()
    }
}

pub fn format_rss_mb(rss_mb: f64) -> String {
    if rss_mb >= 1024.0 {
        format!("{:.2} GB", rss_mb / 1024.0)
    } else {
        format!("{} MB", rss_mb.round() as i64)
    }
}

fn extract_outer_app_name(comm: &str) -> Option<String> {
    if !comm.contains(".app/Contents/MacOS/") {
        return None;
    }
    if SYSTEM_DAEMON_PREFIXES
        .iter()
        .any(|prefix| comm.starts_with(prefix))
    {
        return None;
    }
    let idx = comm.find(".app/Contents/")?;
    let outer_bundle = &comm[..idx + 4];
    let stem = Path::new(outer_bundle)
        .file_stem()
        .and_then(|s| s.to_str())?
        .trim();
    if stem.is_empty() {
        None
    } else {
        Some(stem.to_string())
    }
}

fn finalize_uptime_buckets(aggregated: HashMap<String, UptimeBucket>) -> Vec<JsonValue> {
    struct Row {
        name: String,
        name_low: String,
        uptime_sec: i64,
        rss_mb: f64,
        process_count: usize,
    }

    let mut rows: Vec<Row> = aggregated
        .into_values()
        .map(|b| {
            let rss_mb = ((b.rss_kb as f64 / 1024.0) * 10.0).round() / 10.0;
            Row {
                name_low: b.name.to_lowercase(),
                name: b.name,
                uptime_sec: b.uptime_seconds,
                rss_mb,
                process_count: b.process_count,
            }
        })
        .collect();

    rows.sort_by(|a, b| {
        b.uptime_sec
            .cmp(&a.uptime_sec)
            .then_with(|| {
                b.rss_mb
                    .partial_cmp(&a.rss_mb)
                    .unwrap_or(std::cmp::Ordering::Equal)
            })
            .then_with(|| a.name_low.cmp(&b.name_low))
    });

    rows.into_iter()
        .map(|r| {
            JsonValue::obj(vec![
                ("name", JsonValue::Str(r.name)),
                ("uptimeSeconds", JsonValue::Number(r.uptime_sec as f64)),
                (
                    "uptimeLabel",
                    JsonValue::Str(format_uptime_duration(r.uptime_sec)),
                ),
                ("rssMB", JsonValue::Number(r.rss_mb)),
                ("rssLabel", JsonValue::Str(format_rss_mb(r.rss_mb))),
                ("processCount", JsonValue::Number(r.process_count as f64)),
                ("isLongRunning", JsonValue::Bool(r.uptime_sec >= 12 * 3600)),
                ("isHighMemory", JsonValue::Bool(r.rss_mb >= 1024.0)),
            ])
        })
        .collect()
}

pub fn collect_running_apps_uptime_from_ps(
    excluded_apps: &HashSet<String>,
    ps_text: &str,
) -> Vec<JsonValue> {
    let mut aggregated: HashMap<String, UptimeBucket> = HashMap::new();
    for line in ps_text.lines() {
        let trimmed = line.trim();
        if trimmed.is_empty() {
            continue;
        }
        // Match `^\s*(\d+)\s+(\S+)\s+(\d+)\s+(.+?)\s*$`
        let mut iter = trimmed.char_indices().peekable();
        let pid_end = loop {
            match iter.peek() {
                Some((_, ch)) if ch.is_ascii_digit() => {
                    iter.next();
                }
                Some(&(idx, ch)) if ch.is_whitespace() => break idx,
                _ => break 0,
            }
        };
        if pid_end == 0 {
            continue;
        }
        let after_pid = trimmed[pid_end..].trim_start();
        let Some(etime_end) = after_pid.find(char::is_whitespace) else {
            continue;
        };
        let etime_raw = &after_pid[..etime_end];
        let after_etime = after_pid[etime_end..].trim_start();
        let Some(rss_end) = after_etime.find(char::is_whitespace) else {
            continue;
        };
        let rss_str = &after_etime[..rss_end];
        if !rss_str.bytes().all(|b| b.is_ascii_digit()) {
            continue;
        }
        let Ok(rss_kb) = rss_str.parse::<u64>() else {
            continue;
        };
        let comm = after_etime[rss_end..].trim();
        let Some(app_name) = extract_outer_app_name(comm) else {
            continue;
        };
        if excluded_apps.contains(&app_name.to_lowercase()) {
            continue;
        }
        let uptime_sec = parse_etime_seconds(etime_raw);
        let entry = aggregated.entry(app_name.clone()).or_insert(UptimeBucket {
            name: app_name,
            uptime_seconds: uptime_sec,
            rss_kb: 0,
            process_count: 0,
        });
        if uptime_sec > entry.uptime_seconds {
            entry.uptime_seconds = uptime_sec;
        }
        entry.rss_kb += rss_kb;
        entry.process_count += 1;
    }
    finalize_uptime_buckets(aggregated)
}

pub fn collect_running_apps_uptime_kernel(excluded_apps: &HashSet<String>) -> Vec<JsonValue> {
    let now_secs = now_unix_secs();
    let procs = list_all_kernel_processes();
    let mut aggregated: HashMap<String, UptimeBucket> = HashMap::new();
    for p in procs {
        let Some(app_name) = extract_outer_app_name(&p.comm) else {
            continue;
        };
        if excluded_apps.contains(&app_name.to_lowercase()) {
            continue;
        }
        let uptime_sec = if p.start_tvsec > 0 && now_secs >= (p.start_tvsec as i64) {
            now_secs - (p.start_tvsec as i64)
        } else {
            0
        };
        let entry = aggregated.entry(app_name.clone()).or_insert(UptimeBucket {
            name: app_name,
            uptime_seconds: uptime_sec,
            rss_kb: 0,
            process_count: 0,
        });
        if uptime_sec > entry.uptime_seconds {
            entry.uptime_seconds = uptime_sec;
        }
        entry.rss_kb += p.rss_kb;
        entry.process_count += 1;
    }
    finalize_uptime_buckets(aggregated)
}

fn format_day_title(day_epoch: i64) -> String {
    let (_, m, d) = days_to_ymd(day_epoch);
    let wd = weekday_mon0(day_epoch) as usize;
    let month_idx = (m.saturating_sub(1) as usize).min(11);
    format!("{}, {} {}", WEEKDAY_NAMES[wd], d, MONTH_NAMES[month_idx])
}

pub fn compute_level(seconds: i64, productive_seconds: i64) -> i64 {
    if seconds <= 0 {
        return 0;
    }
    let s = seconds as f64;
    let p = productive_seconds as f64;
    if s < (p * 0.25).max(300.0) {
        return 1;
    }
    if s < p.max(1800.0) {
        return 2;
    }
    if s < (p * 2.0).max(3600.0) {
        return 3;
    }
    4
}

fn normalize_day_apps(
    raw_day: &JsonValue,
    excluded_apps: &HashSet<String>,
) -> (i64, Vec<AppDuration>) {
    let Some(raw_apps_val) = raw_day.get("apps") else {
        let total = if excluded_apps.is_empty() {
            json_int_opt(raw_day.get("totalSeconds"))
                .unwrap_or(0)
                .max(0)
        } else {
            0
        };
        return (total, Vec::new());
    };
    let Some(raw_apps) = raw_apps_val.as_object() else {
        return (0, Vec::new());
    };

    let mut merged: HashMap<String, i64> = HashMap::new();
    let mut total_sec = 0i64;
    for (_, entry) in raw_apps {
        if !entry.is_object() {
            continue;
        }
        let name = entry.get_str("name").unwrap_or("").trim();
        let sec = json_int_opt(entry.get("seconds")).unwrap_or(0);
        if name.is_empty() || sec <= 0 {
            continue;
        }
        if excluded_apps.contains(&name.to_lowercase()) {
            continue;
        }
        total_sec += sec;
        *merged.entry(name.to_string()).or_insert(0) += sec;
    }

    if raw_apps.is_empty() && excluded_apps.is_empty() {
        total_sec = json_int_opt(raw_day.get("totalSeconds"))
            .unwrap_or(0)
            .max(0);
    }

    let mut sorted: Vec<(String, i64)> = merged.into_iter().collect();
    sorted.sort_by(|a, b| {
        b.1.cmp(&a.1)
            .then_with(|| a.0.to_lowercase().cmp(&b.0.to_lowercase()))
    });

    let formatted = sorted
        .into_iter()
        .map(|(name, seconds)| AppDuration {
            label: format_duration(seconds),
            name,
            seconds,
        })
        .collect();
    (total_sec, formatted)
}

fn aggregate_period_apps(
    days_map: &JsonValue,
    end_day: i64,
    num_days: i64,
    excluded_apps: &HashSet<String>,
) -> Vec<JsonValue> {
    let mut totals: HashMap<String, i64> = HashMap::new();
    for offset in 0..num_days {
        let key = format_ymd(end_day - offset);
        let Some(raw_day) = days_map.get(&key).filter(|v| v.is_object()) else {
            continue;
        };
        let (_, apps) = normalize_day_apps(raw_day, excluded_apps);
        for app in apps {
            *totals.entry(app.name).or_insert(0) += app.seconds;
        }
    }
    let mut ordered: Vec<(String, i64)> = totals.into_iter().collect();
    ordered.sort_by(|a, b| {
        b.1.cmp(&a.1)
            .then_with(|| a.0.to_lowercase().cmp(&b.0.to_lowercase()))
    });
    ordered
        .into_iter()
        .take(12)
        .map(|(name, sec)| {
            JsonValue::obj(vec![
                ("name", JsonValue::Str(name)),
                ("seconds", JsonValue::Number(sec as f64)),
                ("label", JsonValue::Str(format_duration(sec))),
            ])
        })
        .collect()
}

pub fn compute_streaks(
    days_totals: &HashMap<i64, i64>,
    today: i64,
    productive_seconds: i64,
) -> (i64, i64, i64) {
    let productive_days = days_totals
        .values()
        .filter(|&&sec| sec >= productive_seconds)
        .count() as i64;

    let mut best_streak = 0i64;
    if let (Some(&min_d), Some(&max_recorded)) =
        (days_totals.keys().min(), days_totals.keys().max())
    {
        let end_d = today.max(max_recorded);
        let mut run = 0i64;
        let mut cursor = min_d;
        while cursor <= end_d {
            if days_totals.get(&cursor).copied().unwrap_or(0) >= productive_seconds {
                run += 1;
                if run > best_streak {
                    best_streak = run;
                }
            } else {
                run = 0;
            }
            cursor += 1;
        }
    }

    let mut cursor = today;
    if days_totals.get(&cursor).copied().unwrap_or(0) < productive_seconds {
        let yesterday = cursor - 1;
        if days_totals.get(&yesterday).copied().unwrap_or(0) >= productive_seconds {
            cursor = yesterday;
        } else {
            return (0, best_streak, productive_days);
        }
    }

    let mut current_streak = 0i64;
    while days_totals.get(&cursor).copied().unwrap_or(0) >= productive_seconds {
        current_streak += 1;
        cursor -= 1;
    }

    (current_streak, best_streak, productive_days)
}

pub fn build_snapshot(
    activity_path: &Path,
    config: &ActivityConfig,
    mode: &str,
    today_days: i64,
    ps_override: Option<&str>,
) -> JsonValue {
    let days_map = load_ledger_days(activity_path);
    let weeks = if mode == "workbench" {
        24
    } else {
        config.weeks_to_show
    };
    let productive_seconds = config.productive_seconds;

    let mut normalized_days: HashMap<String, (i64, Vec<AppDuration>)> = HashMap::new();
    let mut totals_by_epoch: HashMap<i64, i64> = HashMap::new();

    if let Some(entries) = days_map.as_object() {
        for (key, raw_day) in entries {
            if !raw_day.is_object() {
                continue;
            }
            let (sec, apps) = normalize_day_apps(raw_day, &config.excluded_apps);
            if let Some(day_num) = parse_ymd_days(key) {
                totals_by_epoch.insert(day_num, sec);
            }
            normalized_days.insert(key.clone(), (sec, apps));
        }
    }

    let (current_streak, best_streak, productive_days) =
        compute_streaks(&totals_by_epoch, today_days, productive_seconds);

    let current_monday = today_days - (weekday_mon0(today_days) as i64);
    let start_monday = current_monday - ((weeks as i64 - 1) * 7);

    let total_slots = weeks * 7;
    let mut grid_days: Vec<JsonValue> = Vec::with_capacity(total_slots);
    let mut months: Vec<JsonValue> = Vec::new();
    let mut last_month: Option<u32> = None;
    let today_iso = format_ymd(today_days);
    let mut last_active_date = today_iso.clone();
    let top_cap = if mode == "workbench" { 8 } else { 4 };

    for idx in 0..total_slots {
        let d = start_monday + (idx as i64);
        let iso = format_ymd(d);
        let col = idx / 7;
        let wd = weekday_mon0(d);
        let (_, m, _) = days_to_ymd(d);

        if wd == 0 && last_month != Some(m) {
            let m_idx = (m.saturating_sub(1) as usize).min(11);
            months.push(JsonValue::obj(vec![
                ("column", JsonValue::Number(col as f64)),
                ("label", JsonValue::Str(MONTH_NAMES[m_idx].to_string())),
            ]));
            last_month = Some(m);
        }

        let (sec, top_apps, level) = if d > today_days {
            (0i64, Vec::new(), 0i64)
        } else if let Some((s, apps)) = normalized_days.get(&iso) {
            if *s > 0 {
                last_active_date = iso.clone();
            }
            let top: Vec<JsonValue> = apps.iter().take(top_cap).map(AppDuration::to_json).collect();
            (*s, top, compute_level(*s, productive_seconds))
        } else {
            (0i64, Vec::new(), 0i64)
        };

        grid_days.push(JsonValue::obj(vec![
            ("date", JsonValue::Str(iso)),
            ("weekday", JsonValue::Number(wd as f64)),
            ("seconds", JsonValue::Number(sec as f64)),
            ("level", JsonValue::Number(level as f64)),
            ("title", JsonValue::Str(format_day_title(d))),
            ("durationLabel", JsonValue::Str(format_duration(sec))),
            ("topApps", JsonValue::Array(top_apps)),
        ]));
    }

    let (today_sec, today_apps) = normalized_days
        .get(&today_iso)
        .cloned()
        .unwrap_or_else(|| (0, Vec::new()));
    let selected_date = if today_sec > 0 {
        today_iso
    } else {
        last_active_date
    };

    let badge = if today_sec > 0 {
        format_duration(today_sec)
    } else {
        "本地记录中".to_string()
    };
    let summary = if today_sec > 0 || productive_days > 0 {
        format!(
            "今日活跃 {} · 连续 {} 天 · 高效 {} 天（纯本地零权限）",
            format_duration(today_sec),
            current_streak,
            productive_days
        )
    } else {
        "已开启事件驱动本机活跃记录 · 切屏与用机将自动点亮热力图（纯本地零权限）".to_string()
    };

    let items: Vec<JsonValue> = if mode == "workbench" {
        today_apps
            .iter()
            .take(3)
            .enumerate()
            .map(|(idx, app)| {
                JsonValue::obj(vec![
                    ("label", JsonValue::Str(app.name.clone())),
                    ("detail", JsonValue::Str(app.label.clone())),
                    (
                        "tone",
                        if idx == 0 {
                            JsonValue::Str("accent".to_string())
                        } else {
                            JsonValue::Null
                        },
                    ),
                ])
            })
            .collect()
    } else {
        Vec::new()
    };

    let mut entries: Vec<(&str, JsonValue)> = vec![
        ("badge", JsonValue::Str(badge)),
        (
            "tone",
            JsonValue::Str(
                if today_sec >= productive_seconds {
                    "ok"
                } else {
                    "accent"
                }
                .to_string(),
            ),
        ),
        ("summary", JsonValue::Str(summary)),
        (
            "metrics",
            JsonValue::Array(vec![
                JsonValue::obj(vec![
                    ("label", JsonValue::Str("今日活跃".to_string())),
                    ("value", JsonValue::Str(format_duration(today_sec))),
                    (
                        "tone",
                        JsonValue::Str(
                            if today_sec > 0 { "ok" } else { "accent" }.to_string(),
                        ),
                    ),
                ]),
                JsonValue::obj(vec![
                    ("label", JsonValue::Str("当前连续".to_string())),
                    ("value", JsonValue::Str(format!("{} 天", current_streak))),
                    (
                        "tone",
                        if current_streak > 0 {
                            JsonValue::Str("accent".to_string())
                        } else {
                            JsonValue::Null
                        },
                    ),
                ]),
                JsonValue::obj(vec![
                    ("label", JsonValue::Str("历史最长".to_string())),
                    ("value", JsonValue::Str(format!("{} 天", best_streak))),
                    ("tone", JsonValue::Null),
                ]),
            ]),
        ),
        (
            "heatmap",
            JsonValue::obj(vec![
                ("weeks", JsonValue::Number(weeks as f64)),
                ("days", JsonValue::Array(grid_days)),
                ("months", JsonValue::Array(months)),
                ("selectedDate", JsonValue::Str(selected_date)),
                ("currentStreak", JsonValue::Number(current_streak as f64)),
                ("bestStreak", JsonValue::Number(best_streak as f64)),
                ("productiveDays", JsonValue::Number(productive_days as f64)),
                (
                    "footnote",
                    JsonValue::Str("仅统计本机前台激活时长，从不离开这台 Mac".to_string()),
                ),
            ]),
        ),
        ("items", JsonValue::Array(items)),
        ("updatedAt", JsonValue::Str(now_iso8601_utc())),
    ];

    if mode == "workbench" {
        let running_uptime = match ps_override {
            Some(ps_text) => collect_running_apps_uptime_from_ps(&config.excluded_apps, ps_text),
            None => collect_running_apps_uptime_kernel(&config.excluded_apps),
        };
        let state = JsonValue::obj(vec![
            ("todaySeconds", JsonValue::Number(today_sec as f64)),
            ("todayFormatted", JsonValue::Str(format_duration(today_sec))),
            ("currentStreak", JsonValue::Number(current_streak as f64)),
            ("bestStreak", JsonValue::Number(best_streak as f64)),
            ("productiveDays", JsonValue::Number(productive_days as f64)),
            (
                "productiveThresholdLabel",
                JsonValue::Str(format_duration(productive_seconds)),
            ),
            (
                "topApps7d",
                JsonValue::Array(aggregate_period_apps(
                    &days_map,
                    today_days,
                    7,
                    &config.excluded_apps,
                )),
            ),
            (
                "topApps30d",
                JsonValue::Array(aggregate_period_apps(
                    &days_map,
                    today_days,
                    30,
                    &config.excluded_apps,
                )),
            ),
            ("runningAppsUptime", JsonValue::Array(running_uptime)),
            (
                "storagePath",
                JsonValue::Str(activity_path.to_string_lossy().into_owned()),
            ),
        ]);
        entries.push(("state", state));
    }

    JsonValue::obj(entries)
}

pub fn clear_history(activity_path: &Path) -> Result<JsonValue, String> {
    let payload = JsonValue::obj(vec![
        ("schemaVersion", JsonValue::Number(1.0)),
        ("updatedAt", JsonValue::Str(now_iso8601_utc())),
        ("days", JsonValue::Object(Vec::new())),
    ]);
    write_atomic_0600(activity_path, payload.to_json_pretty().as_bytes())?;
    Ok(JsonValue::obj(vec![
        ("ok", JsonValue::Bool(true)),
        (
            "message",
            JsonValue::Str("已清空本地 Mac 活跃热力图历史记录".to_string()),
        ),
    ]))
}

pub fn dispatch(argv: &[String], env: &HashMap<String, String>) -> (i32, JsonValue) {
    let mut command = "status".to_string();
    let mut command_set = false;
    let mut mode = "card".to_string();
    let mut activity_override: Option<PathBuf> = None;
    let mut today_override: Option<i64> = None;
    let mut ps_file: Option<PathBuf> = None;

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
            "--activity-path" => {
                if let Some(val) = argv.get(i + 1) {
                    activity_override = Some(PathBuf::from(val));
                    i += 2;
                } else {
                    i += 1;
                }
            }
            "--today" => {
                if let Some(val) = argv.get(i + 1) {
                    today_override = parse_ymd_days(val);
                    i += 2;
                } else {
                    i += 1;
                }
            }
            "--ps-file" => {
                if let Some(val) = argv.get(i + 1) {
                    ps_file = Some(PathBuf::from(val));
                    i += 2;
                } else {
                    i += 1;
                }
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

    let activity_path = activity_override.unwrap_or_else(|| default_activity_path(env));
    let config = load_config(env);
    let today_days = today_override.unwrap_or_else(today_local_days);
    let ps_text_opt = ps_file.and_then(|p| fs::read_to_string(p).ok());

    match command.as_str() {
        "status" | "refresh" => (
            0,
            build_snapshot(
                &activity_path,
                &config,
                &mode,
                today_days,
                ps_text_opt.as_deref(),
            ),
        ),
        "clear_history" => match clear_history(&activity_path) {
            Ok(v) => (0, v),
            Err(e) => (
                1,
                JsonValue::obj(vec![
                    ("ok", JsonValue::Bool(false)),
                    ("error", JsonValue::Str(e)),
                ]),
            ),
        },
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
