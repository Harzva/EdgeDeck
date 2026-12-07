//! Millisecond zero-TCC multi-agent & Git project discovery engine for `project-discovery` (manifest v2).
//!
//! Replaces the 34 KB `project_discovery.py` hot path with native Mach-O execution (`< 3 ms`),
//! read-only immutable `libsqlite3` telemetry queries (`Codex` + `OpenCode`), bounded JSONL/URI
//! scanning (`Claude`, `Antigravity`, `Kimi`), and non-TCC Git directory fallback discovery.

use crate::json::JsonValue;
use crate::sqlite::{ReadonlySqlite, SqlCell};
use crate::time_util::{
    clamp_i64, expand_tilde, home_dir_from_env, is_dry_run, load_params_json, load_raw_config_json,
    now_iso8601_local, now_unix_secs, percent_decode, split_tokens,
};
use std::collections::{HashMap, HashSet, VecDeque};
use std::fs;
use std::io::{BufRead, BufReader, Read, Seek, SeekFrom};
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::time::{Duration, Instant, UNIX_EPOCH};

const TCC_GUARDED_HOME_SUBDIRS: &[&str] = &[
    "desktop",
    "documents",
    "downloads",
    "movies",
    "music",
    "pictures",
];

const NOISE_HOME_DOT_DIRS: &[&str] = &[
    ".codex",
    ".codex-managed-agent",
    ".claude",
    ".claude-accounts",
    ".gemini",
    ".gemini-accounts",
    ".agy",
    ".agy-accounts",
    ".antigravity",
    ".antigravity-accounts",
    ".kimi",
    ".kimi-code",
    ".opencode",
    ".zcode",
    ".cache",
    ".npm",
    ".yarn",
    ".pnpm-store",
    ".trash",
    "library",
];

const AUTO_DEV_DIRS: &[&str] = &["Projects", "Developer", "Code", "Workspace", "WorkBuddy"];

const AGENT_META: &[(&str, &str, &str)] = &[
    ("codex", "Codex", "ok"),
    ("claude", "Claude", "warn"),
    ("antigravity", "Antigravity", "accent"),
    ("opencode", "OpenCode", "info"),
    ("kimi", "Kimi", "violet"),
];

const PROJECT_MARKERS: &[&str] = &[
    ".git",
    "AGENTS.md",
    "CLAUDE.md",
    "Package.swift",
    "package.json",
    "Cargo.toml",
    "pyproject.toml",
];

#[derive(Clone, Debug)]
pub struct ProjectDiscoveryConfig {
    pub extra_scan_dirs: String,
    pub max_projects: i64,
    pub include_git_fallback: bool,
}

impl Default for ProjectDiscoveryConfig {
    fn default() -> Self {
        Self {
            extra_scan_dirs: String::new(),
            max_projects: 24,
            include_git_fallback: true,
        }
    }
}

impl ProjectDiscoveryConfig {
    pub fn from_json(raw: Option<&JsonValue>) -> Self {
        let def = Self::default();
        let Some(obj) = raw else { return def };

        let extra_scan_dirs = obj
            .get_str("extraScanDirs")
            .map(|s| s.trim().chars().take(512).collect::<String>())
            .unwrap_or(def.extra_scan_dirs);
        let max_projects = clamp_i64(obj.get_f64("maxProjects"), def.max_projects, 8, 60);
        let include_git_fallback = obj
            .get_bool("includeGitFallback")
            .unwrap_or(def.include_git_fallback);

        Self {
            extra_scan_dirs,
            max_projects,
            include_git_fallback,
        }
    }

    pub fn to_json(&self) -> JsonValue {
        JsonValue::obj(vec![
            ("extraScanDirs", JsonValue::Str(self.extra_scan_dirs.clone())),
            ("maxProjects", JsonValue::Number(self.max_projects as f64)),
            ("includeGitFallback", JsonValue::Bool(self.include_git_fallback)),
        ])
    }
}

#[derive(Clone, Debug, Default)]
struct AgentRecord {
    sessions: i64,
    last_active_epoch: i64,
}

#[derive(Clone, Debug)]
struct ProjectBucket {
    path: String,
    name: String,
    display_path: String,
    agents: HashMap<String, AgentRecord>,
    last_active_epoch: i64,
    total_sessions: i64,
    has_markers: bool,
}

pub fn shorten_display_path(path_str: &str, home_resolved: &Path) -> String {
    let home_str = home_resolved.to_string_lossy();
    if path_str == home_str {
        return "~".to_string();
    }
    let prefix = format!("{}/", home_str.trim_end_matches('/'));
    if let Some(rest) = path_str.strip_prefix(&prefix) {
        return format!("~/{}", rest);
    }
    path_str.to_string()
}

pub fn format_relative_time(epoch: i64, now_epoch: i64) -> String {
    if epoch <= 0 {
        return "最近".to_string();
    }
    let delta = (now_epoch - epoch).max(0);
    if delta < 60 {
        "刚刚".to_string()
    } else if delta < 3600 {
        format!("{}m 前", delta / 60)
    } else if delta < 86_400 {
        format!("{}h 前", delta / 3600)
    } else if delta < 86_400 * 30 {
        format!("{}d 前", delta / 86_400)
    } else {
        format!("{}mo 前", delta / (86_400 * 30))
    }
}

fn normalize_timestamp_sec_cell(cell: &SqlCell) -> i64 {
    match cell {
        SqlCell::Int(v) => normalize_epoch_int(*v),
        SqlCell::Float(f) if f.is_finite() => normalize_epoch_int(*f as i64),
        SqlCell::Text(s) => normalize_timestamp_str(s),
        _ => 0,
    }
}

fn normalize_timestamp_json(val: Option<&JsonValue>, fallback: i64) -> i64 {
    let Some(v) = val else { return fallback };
    match v {
        JsonValue::Number(n) if n.is_finite() => normalize_epoch_int(*n as i64),
        JsonValue::Str(s) => {
            let parsed = normalize_timestamp_str(s);
            if parsed > 0 { parsed } else { fallback }
        }
        _ => fallback,
    }
}

fn normalize_epoch_int(val: i64) -> i64 {
    if val > 1_000_000_000_000 {
        (val / 1000).max(0)
    } else {
        val.max(0)
    }
}

fn normalize_timestamp_str(raw: &str) -> i64 {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return 0;
    }
    if trimmed.bytes().all(|b| b.is_ascii_digit()) {
        if let Ok(v) = trimmed.parse::<i64>() {
            return normalize_epoch_int(v);
        }
    }
    0
}

pub fn is_useful_project_path(
    raw_path: &str,
    home_resolved: &Path,
    allowed_tcc_roots: &HashSet<PathBuf>,
) -> Option<PathBuf> {
    let expanded = expand_tilde(raw_path, home_resolved);
    if !expanded.is_absolute() {
        return None;
    }
    let resolved = fs::canonicalize(&expanded).ok()?;
    if !resolved.is_dir() {
        return None;
    }
    if resolved == Path::new("/") || resolved == home_resolved {
        return None;
    }
    let resolved_str = resolved.to_string_lossy();
    if matches!(
        resolved_str.as_ref(),
        "/tmp" | "/private/tmp" | "/var" | "/private/var"
    ) {
        return None;
    }
    if resolved_str.contains("/.Trash") || resolved_str.contains("/node_modules") {
        return None;
    }

    if let Ok(rel) = resolved.strip_prefix(home_resolved) {
        if let Some(first) = rel.components().next() {
            let first_low = first.as_os_str().to_string_lossy().to_lowercase();
            if NOISE_HOME_DOT_DIRS.contains(&first_low.as_str()) {
                return None;
            }
            if TCC_GUARDED_HOME_SUBDIRS.contains(&first_low.as_str()) {
                let is_allowed = allowed_tcc_roots
                    .iter()
                    .any(|root| resolved == *root || resolved.starts_with(root));
                if !is_allowed {
                    return None;
                }
            }
        }
    }

    Some(resolved)
}

fn record_project(
    buckets: &mut HashMap<String, ProjectBucket>,
    proj_path: &Path,
    agent_id: Option<&str>,
    sessions: i64,
    updated_epoch: i64,
    home_resolved: &Path,
) {
    let key = proj_path.to_string_lossy().into_owned();
    let entry = buckets.entry(key.clone()).or_insert_with(|| {
        let name = proj_path
            .file_name()
            .map(|s| s.to_string_lossy().into_owned())
            .unwrap_or_else(|| key.clone());
        let has_markers = PROJECT_MARKERS.iter().any(|m| proj_path.join(m).exists());
        ProjectBucket {
            path: key.clone(),
            name,
            display_path: shorten_display_path(&key, home_resolved),
            agents: HashMap::new(),
            last_active_epoch: 0,
            total_sessions: 0,
            has_markers,
        }
    });

    if updated_epoch > entry.last_active_epoch {
        entry.last_active_epoch = updated_epoch;
    }

    if let Some(aid) = agent_id {
        if AGENT_META.iter().any(|(id, _, _)| *id == aid) {
            let add_s = sessions.max(1);
            let rec = entry.agents.entry(aid.to_string()).or_default();
            rec.sessions += add_s;
            if updated_epoch > rec.last_active_epoch {
                rec.last_active_epoch = updated_epoch;
            }
            entry.total_sessions += add_s;
        }
    }
}

fn collect_codex(
    home_resolved: &Path,
    buckets: &mut HashMap<String, ProjectBucket>,
    allowed_tcc_roots: &HashSet<PathBuf>,
) -> Vec<String> {
    let mut sources: HashSet<String> = HashSet::new();
    let mut candidate_dbs = vec![home_resolved.join(".codex/state_5.sqlite")];

    let managed_root = home_resolved.join(".codex-managed-agent/accounts");
    if let Ok(rd) = fs::read_dir(&managed_root) {
        let mut subdirs: Vec<(String, PathBuf)> = rd
            .flatten()
            .filter_map(|e| {
                let ft = e.file_type().ok()?;
                if ft.is_dir() && !ft.is_symlink() {
                    Some((e.file_name().to_string_lossy().to_lowercase(), e.path()))
                } else {
                    None
                }
            })
            .collect();
        subdirs.sort_by(|a, b| a.0.cmp(&b.0));
        for (_, sub) in subdirs.into_iter().take(24) {
            candidate_dbs.push(sub.join("state_5.sqlite"));
        }
    }

    for db_path in candidate_dbs {
        if read_codex_sqlite(&db_path, home_resolved, buckets, allowed_tcc_roots) {
            sources.insert("codex-sqlite".to_string());
        }
    }

    let sessions_dir = home_resolved.join(".codex/sessions");
    if sessions_dir.is_dir() {
        let mut jsonl_files: Vec<(i64, PathBuf)> = Vec::new();
        walk_jsonl_files(&sessions_dir, 120, &mut jsonl_files);
        if !jsonl_files.is_empty() {
            sources.insert("codex-sessions".to_string());
        }
        jsonl_files.sort_by(|a, b| b.0.cmp(&a.0));
        for (mtime, fp) in jsonl_files.into_iter().take(35) {
            let Ok(file) = fs::File::open(&fp) else { continue };
            let reader = BufReader::new(file);
            for line_res in reader.lines().take(8) {
                let Ok(line) = line_res else { break };
                if !line.contains("\"cwd\"") {
                    continue;
                }
                let Ok(obj) = JsonValue::parse(&line) else { continue };
                let cwd = obj
                    .get_str("cwd")
                    .or_else(|| obj.get("payload").and_then(|p| p.get_str("cwd")));
                if let Some(cwd_str) = cwd.filter(|s| s.starts_with('/')) {
                    if let Some(proj) = is_useful_project_path(cwd_str, home_resolved, allowed_tcc_roots) {
                        record_project(buckets, &proj, Some("codex"), 1, mtime, home_resolved);
                        break;
                    }
                }
            }
        }
    }

    let mut out: Vec<String> = sources.into_iter().collect();
    out.sort();
    out
}

fn read_codex_sqlite(
    db_path: &Path,
    home_resolved: &Path,
    buckets: &mut HashMap<String, ProjectBucket>,
    allowed_tcc_roots: &HashSet<PathBuf>,
) -> bool {
    let Some(db) = ReadonlySqlite::open_immutable(db_path) else {
        return false;
    };
    let Some(info_rows) = db.query("PRAGMA table_info(threads)") else {
        return false;
    };
    let cols: HashSet<String> = info_rows
        .iter()
        .filter_map(|r| r.get(1).and_then(SqlCell::as_str).map(|s| s.to_lowercase()))
        .collect();
    if !cols.contains("cwd") {
        return false;
    }
    let ts_col = if cols.contains("updated_at") {
        "updated_at"
    } else if cols.contains("created_at") {
        "created_at"
    } else {
        "0"
    };
    let arch_filter = if cols.contains("archived") {
        "COALESCE(archived, 0) = 0 AND "
    } else {
        ""
    };
    let sql = format!(
        "SELECT cwd, COUNT(*), MAX({}) FROM threads WHERE {}cwd IS NOT NULL AND cwd != '' GROUP BY cwd",
        ts_col, arch_filter
    );
    let Some(rows) = db.query(&sql) else {
        return false;
    };
    for row in rows {
        let Some(cwd_raw) = row.first().and_then(SqlCell::as_str) else {
            continue;
        };
        let cnt = row.get(1).and_then(SqlCell::as_i64).unwrap_or(1).max(1);
        let max_ts = row.get(2).map(normalize_timestamp_sec_cell).unwrap_or(0);
        if let Some(proj) = is_useful_project_path(cwd_raw, home_resolved, allowed_tcc_roots) {
            record_project(buckets, &proj, Some("codex"), cnt, max_ts, home_resolved);
        }
    }
    true
}

fn collect_claude(
    home_resolved: &Path,
    buckets: &mut HashMap<String, ProjectBucket>,
    allowed_tcc_roots: &HashSet<PathBuf>,
) -> Vec<String> {
    let mut roots = vec![home_resolved.join(".claude/projects")];
    let acct_root = home_resolved.join(".claude-accounts");
    if let Ok(rd) = fs::read_dir(&acct_root) {
        let mut subdirs: Vec<(String, PathBuf)> = rd
            .flatten()
            .filter_map(|e| {
                let ft = e.file_type().ok()?;
                if ft.is_dir() && !ft.is_symlink() {
                    Some((e.file_name().to_string_lossy().to_lowercase(), e.path()))
                } else {
                    None
                }
            })
            .collect();
        subdirs.sort_by(|a, b| a.0.cmp(&b.0));
        for (_, sub) in subdirs.into_iter().take(20) {
            roots.push(sub.join(".claude/projects"));
        }
    }

    let mut files_found: Vec<(i64, PathBuf)> = Vec::new();
    for pr in roots {
        if pr.is_dir() {
            walk_jsonl_files(&pr, 160, &mut files_found);
        }
    }
    files_found.sort_by(|a, b| b.0.cmp(&a.0));

    let mut hit = false;
    for (mtime, fp) in files_found.into_iter().take(60) {
        let Ok(file) = fs::File::open(&fp) else { continue };
        let reader = BufReader::new(file);
        for line_res in reader.lines().take(12) {
            let Ok(line) = line_res else { break };
            if !line.contains("\"cwd\"") {
                continue;
            }
            let Ok(obj) = JsonValue::parse(&line) else { continue };
            if let Some(cwd_str) = obj.get_str("cwd").filter(|s| s.starts_with('/')) {
                if let Some(proj) = is_useful_project_path(cwd_str, home_resolved, allowed_tcc_roots) {
                    record_project(buckets, &proj, Some("claude"), 1, mtime, home_resolved);
                    hit = true;
                    break;
                }
            }
        }
    }

    if hit {
        vec!["claude-projects".to_string()]
    } else {
        vec![]
    }
}

fn collect_opencode(
    home_resolved: &Path,
    buckets: &mut HashMap<String, ProjectBucket>,
    allowed_tcc_roots: &HashSet<PathBuf>,
) -> Vec<String> {
    let db_path = home_resolved.join(".local/share/opencode/opencode.db");
    let Some(db) = ReadonlySqlite::open_immutable(&db_path) else {
        return vec![];
    };
    let Some(info_rows) = db.query("PRAGMA table_info(session)") else {
        return vec![];
    };
    let cols: HashSet<String> = info_rows
        .iter()
        .filter_map(|r| r.get(1).and_then(SqlCell::as_str).map(|s| s.to_lowercase()))
        .collect();
    if !cols.contains("directory") {
        return vec![];
    }
    let ts_col = if cols.contains("time_updated") {
        "time_updated"
    } else if cols.contains("time_created") {
        "time_created"
    } else {
        "0"
    };
    let arch = if cols.contains("time_archived") {
        "COALESCE(time_archived, 0) = 0 AND "
    } else {
        ""
    };
    let sql = format!(
        "SELECT directory, COUNT(*), MAX({}) FROM session WHERE {}directory IS NOT NULL AND directory != '' GROUP BY directory",
        ts_col, arch
    );
    let Some(rows) = db.query(&sql) else {
        return vec![];
    };
    let mut hit = false;
    for row in rows {
        let Some(dir_raw) = row.first().and_then(SqlCell::as_str) else {
            continue;
        };
        let cnt = row.get(1).and_then(SqlCell::as_i64).unwrap_or(1).max(1);
        let max_ts = row.get(2).map(normalize_timestamp_sec_cell).unwrap_or(0);
        if let Some(proj) = is_useful_project_path(dir_raw, home_resolved, allowed_tcc_roots) {
            record_project(buckets, &proj, Some("opencode"), cnt, max_ts, home_resolved);
            hit = true;
        }
    }
    if hit {
        vec!["opencode-db".to_string()]
    } else {
        vec![]
    }
}

fn collect_antigravity(
    home_resolved: &Path,
    buckets: &mut HashMap<String, ProjectBucket>,
    allowed_tcc_roots: &HashSet<PathBuf>,
) -> Vec<String> {
    let mut brain_dirs = vec![home_resolved.join(".gemini/antigravity/brain")];
    for acct_root_name in [".gemini-accounts", ".agy-accounts", ".antigravity-accounts"] {
        let acct_root = home_resolved.join(acct_root_name);
        if let Ok(rd) = fs::read_dir(&acct_root) {
            let mut subdirs: Vec<(String, PathBuf)> = rd
                .flatten()
                .filter_map(|e| {
                    let ft = e.file_type().ok()?;
                    if ft.is_dir() && !ft.is_symlink() {
                        Some((e.file_name().to_string_lossy().to_lowercase(), e.path()))
                    } else {
                        None
                    }
                })
                .collect();
            subdirs.sort_by(|a, b| a.0.cmp(&b.0));
            for (_, sub) in subdirs.into_iter().take(16) {
                brain_dirs.push(sub.join(".gemini/antigravity/brain"));
            }
        }
    }

    let mut conv_dirs: Vec<(i64, PathBuf)> = Vec::new();
    for bdir in brain_dirs {
        let Ok(rd) = fs::read_dir(&bdir) else { continue };
        for entry in rd.flatten() {
            let name = entry.file_name().to_string_lossy().into_owned();
            if name.starts_with('.') {
                continue;
            }
            let Ok(meta) = fs::symlink_metadata(entry.path()) else { continue };
            if meta.file_type().is_dir() && !meta.file_type().is_symlink() {
                conv_dirs.push((mtime_sec(&meta), entry.path()));
            }
        }
    }
    conv_dirs.sort_by(|a, b| b.0.cmp(&a.0));

    let mut hit = false;
    for (mtime, cdir) in conv_dirs.into_iter().take(45) {
        let mut transcript = cdir.join(".system_generated/logs/transcript.jsonl");
        if !transcript.is_file() {
            transcript = cdir.join("transcript.jsonl");
        }
        if !transcript.is_file() {
            continue;
        }
        let Ok(mut f) = fs::File::open(&transcript) else { continue };
        let mut head = vec![0u8; 20_480];
        let n_head = f.read(&mut head).unwrap_or(0);
        head.truncate(n_head);
        let mut snippet = String::from_utf8_lossy(&head).into_owned();

        if let Ok(end_pos) = f.seek(SeekFrom::End(0)) {
            if end_pos > 20_480 {
                let tail_start = end_pos.saturating_sub(16_384).max(20_480);
                if f.seek(SeekFrom::Start(tail_start)).is_ok() {
                    let mut tail = Vec::with_capacity(16_384);
                    let _ = f.take(16_384).read_to_end(&mut tail);
                    snippet.push('\n');
                    snippet.push_str(&String::from_utf8_lossy(&tail));
                }
            }
        }

        let mut seen_in_conv: HashSet<PathBuf> = HashSet::new();
        for uri_path in extract_file_uri_paths(&snippet) {
            if uri_path.is_empty() || uri_path.contains("/.system_generated/") {
                continue;
            }
            if let Some(proj) = is_useful_project_path(&uri_path, home_resolved, allowed_tcc_roots) {
                if seen_in_conv.insert(proj.clone()) {
                    record_project(buckets, &proj, Some("antigravity"), 1, mtime, home_resolved);
                    hit = true;
                }
            }
        }
    }

    if hit {
        vec!["antigravity-brain".to_string()]
    } else {
        vec![]
    }
}

fn extract_file_uri_paths(text: &str) -> Vec<String> {
    let mut out = Vec::new();
    let mut rest = text;
    while let Some(idx) = rest.find("file:///") {
        let after_scheme = &rest[idx + 7..]; // keep leading '/'
        let end = after_scheme
            .find(|c: char| {
                c.is_whitespace() || matches!(c, '"' | '\'' | '<' | '>' | '\\' | ']')
            })
            .unwrap_or(after_scheme.len());
        let raw_uri_path = &after_scheme[..end];
        let without_q = raw_uri_path
            .split(['?', '#'])
            .next()
            .unwrap_or(raw_uri_path);
        out.push(percent_decode(without_q));
        rest = &after_scheme[end..];
    }
    out
}

fn collect_kimi(
    home_resolved: &Path,
    buckets: &mut HashMap<String, ProjectBucket>,
    allowed_tcc_roots: &HashSet<PathBuf>,
) -> Vec<String> {
    let mut hit = false;
    for base_name in [".kimi-code", ".kimi"] {
        let root = home_resolved.join(base_name);
        if !root.is_dir() {
            continue;
        }
        for meta_name in ["session_index.jsonl", "projects.json", "workspaces.json"] {
            let mf = root.join(meta_name);
            let Ok(meta) = fs::metadata(&mf) else { continue };
            if !meta.is_file() {
                continue;
            }
            let mtime = mtime_sec(&meta);
            let Ok(bytes) = fs::read(&mf) else { continue };
            let text = String::from_utf8_lossy(&bytes);

            if meta_name.ends_with(".jsonl") {
                let all_lines: Vec<&str> = text.lines().collect();
                let start = all_lines.len().saturating_sub(120);
                for line in &all_lines[start..] {
                    let Ok(obj) = JsonValue::parse(line) else { continue };
                    let raw_p = obj
                        .get_str("cwd")
                        .or_else(|| obj.get_str("workdir"))
                        .or_else(|| obj.get_str("projectPath"))
                        .or_else(|| obj.get_str("path"));
                    if let Some(p_str) = raw_p.filter(|s| s.starts_with('/')) {
                        if let Some(proj) = is_useful_project_path(p_str, home_resolved, allowed_tcc_roots) {
                            let ts = normalize_timestamp_json(
                                obj.get("updated_at")
                                    .or_else(|| obj.get("updatedAt"))
                                    .or_else(|| obj.get("ts")),
                                mtime,
                            );
                            record_project(buckets, &proj, Some("kimi"), 1, ts, home_resolved);
                            hit = true;
                        }
                    }
                }
            } else if let Ok(parsed) = JsonValue::parse(&text) {
                let entries: Vec<&JsonValue> = match &parsed {
                    JsonValue::Array(arr) => arr.iter().take(150).collect(),
                    JsonValue::Object(map) => map.iter().map(|(_, v)| v).take(150).collect(),
                    _ => Vec::new(),
                };
                for item in entries {
                    let (raw_p, ts) = match item {
                        JsonValue::Str(s) => (Some(s.as_str()), mtime),
                        JsonValue::Object(_) => {
                            let p = item
                                .get_str("path")
                                .or_else(|| item.get_str("cwd"))
                                .or_else(|| item.get_str("workdir"))
                                .or_else(|| item.get_str("workspace"));
                            let t = normalize_timestamp_json(
                                item.get("updatedAt").or_else(|| item.get("lastUsedAt")),
                                mtime,
                            );
                            (p, t)
                        }
                        _ => (None, mtime),
                    };
                    if let Some(p_str) = raw_p.filter(|s| s.starts_with('/')) {
                        if let Some(proj) = is_useful_project_path(p_str, home_resolved, allowed_tcc_roots) {
                            record_project(buckets, &proj, Some("kimi"), 1, ts, home_resolved);
                            hit = true;
                        }
                    }
                }
            }
        }
    }

    if hit {
        vec!["kimi-telemetry".to_string()]
    } else {
        vec![]
    }
}

fn collect_git_fallback(
    config: &ProjectDiscoveryConfig,
    home_resolved: &Path,
    buckets: &mut HashMap<String, ProjectBucket>,
    allowed_tcc_roots: &HashSet<PathBuf>,
    volumes_dir: Option<&Path>,
) -> Vec<String> {
    let mut roots: Vec<PathBuf> = Vec::new();
    let mut seen_roots: HashSet<PathBuf> = HashSet::new();

    let mut add_root = |candidate: PathBuf| {
        let Ok(meta) = fs::symlink_metadata(&candidate) else { return };
        if !meta.file_type().is_dir() || meta.file_type().is_symlink() {
            return;
        }
        let Ok(res) = fs::canonicalize(&candidate) else { return };
        if seen_roots.insert(res.clone()) {
            roots.push(res);
        }
    };

    for token in split_tokens(&config.extra_scan_dirs) {
        add_root(expand_tilde(&token, home_resolved));
    }
    for sub in AUTO_DEV_DIRS {
        add_root(home_resolved.join(sub));
    }
    if let Some(vdir) = volumes_dir.filter(|p| p.is_dir()) {
        if let Ok(rd) = fs::read_dir(vdir) {
            let mut vols: Vec<(String, PathBuf)> = rd
                .flatten()
                .filter_map(|e| {
                    let name = e.file_name().to_string_lossy().into_owned();
                    if name.starts_with('.') {
                        return None;
                    }
                    let ft = e.file_type().ok()?;
                    if ft.is_dir() && !ft.is_symlink() {
                        Some((name.to_lowercase(), e.path()))
                    } else {
                        None
                    }
                })
                .collect();
            vols.sort_by(|a, b| a.0.cmp(&b.0));
            for (_, vp) in vols {
                for sub in ["Builds", "Projects", "Developer"] {
                    add_root(vp.join(sub));
                }
            }
        }
    }

    let mut hit = false;
    let started = Instant::now();
    let budget = Duration::from_millis(1200);

    for root in roots {
        let mut queue: VecDeque<(PathBuf, usize)> = VecDeque::new();
        queue.push_back((root, 0));
        while let Some((cur, depth)) = queue.pop_front() {
            if started.elapsed() >= budget {
                break;
            }
            let git_marker = cur.join(".git");
            if git_marker.exists() {
                if let Some(proj) = is_useful_project_path(
                    &cur.to_string_lossy(),
                    home_resolved,
                    allowed_tcc_roots,
                ) {
                    let mtime = fs::metadata(&git_marker)
                        .map(|m| mtime_sec(&m))
                        .unwrap_or(0);
                    record_project(buckets, &proj, None, 0, mtime, home_resolved);
                    hit = true;
                }
                continue;
            }
            if depth >= 2 {
                continue;
            }
            if let Ok(rd) = fs::read_dir(&cur) {
                let mut children: Vec<(String, PathBuf)> = rd
                    .flatten()
                    .filter_map(|e| {
                        let name = e.file_name().to_string_lossy().into_owned();
                        if name.starts_with('.') {
                            return None;
                        }
                        let ft = e.file_type().ok()?;
                        if ft.is_dir() && !ft.is_symlink() {
                            Some((name.to_lowercase(), e.path()))
                        } else {
                            None
                        }
                    })
                    .collect();
                children.sort_by(|a, b| a.0.cmp(&b.0));
                for (_, cp) in children {
                    queue.push_back((cp, depth + 1));
                }
            }
        }
    }

    if hit {
        vec!["git-dirs".to_string()]
    } else {
        vec![]
    }
}

fn walk_jsonl_files(root: &Path, limit: usize, out: &mut Vec<(i64, PathBuf)>) {
    let mut stack = vec![root.to_path_buf()];
    while let Some(cur) = stack.pop() {
        if out.len() >= limit {
            break;
        }
        let Ok(rd) = fs::read_dir(&cur) else { continue };
        for entry in rd.flatten() {
            if out.len() >= limit {
                break;
            }
            let p = entry.path();
            let Ok(meta) = fs::symlink_metadata(&p) else { continue };
            if meta.file_type().is_symlink() {
                continue;
            }
            if meta.file_type().is_dir() {
                stack.push(p);
            } else if meta.file_type().is_file() {
                if p.extension().and_then(|s| s.to_str()) == Some("jsonl") {
                    out.push((mtime_sec(&meta), p));
                }
            }
        }
    }
}

fn mtime_sec(meta: &fs::Metadata) -> i64 {
    meta.modified()
        .ok()
        .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
        .map(|d| d.as_secs() as i64)
        .unwrap_or_else(|| meta.mtime())
}

#[derive(Clone, Debug)]
struct RankedProject {
    path: String,
    name: String,
    display_path: String,
    agents: Vec<(String, String, String, i64, i64)>, // (id, name, tone, sessions, lastActive)
    agent_count: usize,
    total_sessions: i64,
    has_agents: bool,
    has_markers: bool,
    last_active_epoch: i64,
    last_active_relative: String,
    priority_score: f64,
}

pub fn build_snapshot(
    config: &ProjectDiscoveryConfig,
    mode: &str,
    home_dir: &Path,
    volumes_dir: Option<&Path>,
) -> JsonValue {
    let started = Instant::now();
    let home_resolved = fs::canonicalize(home_dir).unwrap_or_else(|_| home_dir.to_path_buf());

    let mut allowed_tcc_roots: HashSet<PathBuf> = HashSet::new();
    for token in split_tokens(&config.extra_scan_dirs) {
        let p = expand_tilde(&token, &home_resolved);
        if let Ok(canon) = fs::canonicalize(&p) {
            if canon.is_dir() {
                allowed_tcc_roots.insert(canon);
            }
        }
    }

    let mut buckets: HashMap<String, ProjectBucket> = HashMap::new();
    let mut sources: Vec<String> = Vec::new();
    sources.extend(collect_codex(&home_resolved, &mut buckets, &allowed_tcc_roots));
    sources.extend(collect_claude(&home_resolved, &mut buckets, &allowed_tcc_roots));
    sources.extend(collect_opencode(&home_resolved, &mut buckets, &allowed_tcc_roots));
    sources.extend(collect_antigravity(&home_resolved, &mut buckets, &allowed_tcc_roots));
    sources.extend(collect_kimi(&home_resolved, &mut buckets, &allowed_tcc_roots));
    if config.include_git_fallback {
        sources.extend(collect_git_fallback(
            config,
            &home_resolved,
            &mut buckets,
            &allowed_tcc_roots,
            volumes_dir,
        ));
    }
    sources.sort();
    sources.dedup();

    let now_epoch = now_unix_secs();
    let mut ranked: Vec<RankedProject> = buckets
        .into_values()
        .map(|entry| {
            let mut agent_list = Vec::new();
            for &(aid, aname, atone) in AGENT_META {
                if let Some(rec) = entry.agents.get(aid) {
                    agent_list.push((
                        aid.to_string(),
                        aname.to_string(),
                        atone.to_string(),
                        rec.sessions,
                        rec.last_active_epoch,
                    ));
                }
            }
            let agent_count = agent_list.len();
            let has_agents = agent_count > 0;
            let age_hours = if entry.last_active_epoch > 0 {
                ((now_epoch - entry.last_active_epoch).max(0) as f64) / 3600.0
            } else {
                9999.0
            };
            let recency_score = (40.0 - (age_hours * 0.45).min(40.0)).max(0.0);
            let raw_score = recency_score
                + (agent_count as f64) * 28.0
                + (entry.total_sessions.min(40) as f64) * 1.2
                + if entry.has_markers { 10.0 } else { 0.0 };
            let priority_score = (raw_score * 10.0).round() / 10.0;

            RankedProject {
                path: entry.path,
                name: entry.name,
                display_path: entry.display_path,
                agents: agent_list,
                agent_count,
                total_sessions: entry.total_sessions,
                has_agents,
                has_markers: entry.has_markers,
                last_active_epoch: entry.last_active_epoch,
                last_active_relative: format_relative_time(entry.last_active_epoch, now_epoch),
                priority_score,
            }
        })
        .collect();

    ranked.sort_by(|a, b| {
        (!a.has_agents)
            .cmp(&(!b.has_agents))
            .then_with(|| {
                b.priority_score
                    .partial_cmp(&a.priority_score)
                    .unwrap_or(std::cmp::Ordering::Equal)
            })
            .then_with(|| b.last_active_epoch.cmp(&a.last_active_epoch))
            .then_with(|| a.name.to_lowercase().cmp(&b.name.to_lowercase()))
    });

    let total_found = ranked.len();
    ranked.truncate(config.max_projects as usize);
    let count = ranked.len();
    let multi = ranked.iter().filter(|p| p.agent_count >= 2).count();
    let elapsed_ms = started.elapsed().as_millis() as i64;

    let (badge, tone, summary) = if count == 0 {
        (
            "待发现".to_string(),
            "neutral".to_string(),
            "暂未发现包含本地 AI 会话或 Git 标记的工程目录，可补充 extraScanDirs".to_string(),
        )
    } else {
        (
            format!("{} 工程", count),
            if multi == 0 { "ok" } else { "accent" }.to_string(),
            format!(
                "已聚合 {} 个活跃工程（{} 个多智能体协同 · {} 类本机来源）",
                count,
                multi,
                sources.len()
            ),
        )
    };

    let metrics = JsonValue::Array(vec![
        JsonValue::obj(vec![
            ("label", JsonValue::Str("活跃工程".to_string())),
            ("value", JsonValue::Str(format!("{} 个", count))),
            ("tone", JsonValue::Str(if count > 0 { "ok" } else { "neutral" }.to_string())),
        ]),
        JsonValue::obj(vec![
            ("label", JsonValue::Str("多智能体协同".to_string())),
            ("value", JsonValue::Str(format!("{} 个", multi))),
            ("tone", JsonValue::Str(if multi > 0 { "accent" } else { "neutral" }.to_string())),
        ]),
        JsonValue::obj(vec![
            ("label", JsonValue::Str("扫描耗时".to_string())),
            ("value", JsonValue::Str(format!("{} ms", elapsed_ms))),
            ("tone", JsonValue::Str("neutral".to_string())),
        ]),
    ]);

    let items: Vec<JsonValue> = ranked
        .iter()
        .map(|proj| {
            let proj_path = Path::new(&proj.path);
            let git_meta = inspect_project_git(proj_path);
            let wb_hit = detect_project_workbench_html(proj_path);

            let mut agent_badges: Vec<JsonValue> = Vec::new();
            if let Some(ref gm) = git_meta {
                let git_lbl = if gm.dirty_count == 0 {
                    format!("⎇ {} · ✓", gm.branch)
                } else {
                    format!("⎇ {} · ●{}", gm.branch, gm.dirty_count)
                };
                agent_badges.push(JsonValue::obj(vec![
                    ("label", JsonValue::Str(git_lbl)),
                    (
                        "tone",
                        JsonValue::Str(if gm.dirty_count == 0 { "ok" } else { "warn" }.to_string()),
                    ),
                ]));
            }
            if wb_hit.is_some() {
                agent_badges.push(JsonValue::obj(vec![
                    ("label", JsonValue::Str("工作台".to_string())),
                    ("tone", JsonValue::Str("info".to_string())),
                ]));
            }

            for (_, aname, atone, sess, _) in &proj.agents {
                let lbl = if *sess > 1 {
                    format!("{} · {}", aname, sess)
                } else {
                    aname.clone()
                };
                agent_badges.push(JsonValue::obj(vec![
                    ("label", JsonValue::Str(lbl)),
                    ("tone", JsonValue::Str(atone.clone())),
                ]));
            }
            if proj.agents.is_empty() {
                agent_badges.push(JsonValue::obj(vec![
                    ("label", JsonValue::Str("Git 工程".to_string())),
                    ("tone", JsonValue::Str("neutral".to_string())),
                ]));
            }

            let mut row_params: Vec<(&str, JsonValue)> = vec![("path", JsonValue::Str(proj.path.clone()))];
            if let Some(ref gm) = git_meta {
                row_params.push(("gitBranch", JsonValue::Str(gm.branch.clone())));
                row_params.push(("gitDirtyCount", JsonValue::Str(gm.dirty_count.to_string())));
                if let Some(ref r) = gm.remote_url {
                    row_params.push(("gitRemote", JsonValue::Str(r.clone())));
                }
                if let Some(ref slug) = gm.repo_slug {
                    row_params.push(("gitRepoSlug", JsonValue::Str(slug.clone())));
                }
            }
            if let Some((ref wb_path, ref wb_lbl)) = wb_hit {
                row_params.push(("workbenchPath", JsonValue::Str(wb_path.clone())));
                row_params.push(("workbenchLabel", JsonValue::Str(wb_lbl.clone())));
            }

            let mut buttons: Vec<JsonValue> = Vec::new();
            if let Some((ref wb_path, _)) = wb_hit {
                buttons.push(JsonValue::obj(vec![
                    ("label", JsonValue::Str("工作台".to_string())),
                    ("kind", JsonValue::Str("web".to_string())),
                    ("action", JsonValue::Str("open_workbench".to_string())),
                    (
                        "params",
                        JsonValue::obj(vec![("path", JsonValue::Str(wb_path.clone()))]),
                    ),
                    ("enabled", JsonValue::Bool(true)),
                ]));
            }
            buttons.push(JsonValue::obj(vec![
                ("label", JsonValue::Str("打开".to_string())),
                ("kind", JsonValue::Str("app".to_string())),
                ("action", JsonValue::Str("open_finder".to_string())),
                (
                    "params",
                    JsonValue::obj(vec![("path", JsonValue::Str(proj.path.clone()))]),
                ),
                ("enabled", JsonValue::Bool(true)),
            ]));
            buttons.push(JsonValue::obj(vec![
                ("label", JsonValue::Str("终端".to_string())),
                ("kind", JsonValue::Str("cli".to_string())),
                ("action", JsonValue::Str("open_terminal".to_string())),
                (
                    "params",
                    JsonValue::obj(vec![("path", JsonValue::Str(proj.path.clone()))]),
                ),
                ("enabled", JsonValue::Bool(true)),
            ]));

            let row_tone = if proj.agent_count >= 2 {
                "accent"
            } else if proj.has_agents {
                "ok"
            } else {
                "neutral"
            };

            JsonValue::obj(vec![
                ("id", JsonValue::Str(proj.path.clone())),
                ("label", JsonValue::Str(proj.name.clone())),
                (
                    "detail",
                    JsonValue::Str(format!("{} · {}", proj.display_path, proj.last_active_relative)),
                ),
                ("tone", JsonValue::Str(row_tone.to_string())),
                ("action", JsonValue::Str("open_finder".to_string())),
                ("params", JsonValue::obj(row_params)),
                ("badges", JsonValue::Array(agent_badges)),
                ("buttons", JsonValue::Array(buttons)),
            ])
        })
        .collect();

    let mut payload_fields: Vec<(&str, JsonValue)> = vec![
        ("badge", JsonValue::Str(badge)),
        ("tone", JsonValue::Str(tone)),
        ("summary", JsonValue::Str(summary)),
        ("metrics", metrics),
        ("items", JsonValue::Array(items)),
        ("updatedAt", JsonValue::Str(now_iso8601_local())),
        ("config", config.to_json()),
    ];

    if mode == "workbench" {
        let projects_json: Vec<JsonValue> = ranked
            .iter()
            .map(|p| {
                let agents_json: Vec<JsonValue> = p
                    .agents
                    .iter()
                    .map(|(aid, aname, atone, sess, last_ep)| {
                        JsonValue::obj(vec![
                            ("id", JsonValue::Str(aid.clone())),
                            ("name", JsonValue::Str(aname.clone())),
                            ("tone", JsonValue::Str(atone.clone())),
                            ("sessions", JsonValue::Number(*sess as f64)),
                            ("lastActiveEpoch", JsonValue::Number(*last_ep as f64)),
                        ])
                    })
                    .collect();
                JsonValue::obj(vec![
                    ("path", JsonValue::Str(p.path.clone())),
                    ("name", JsonValue::Str(p.name.clone())),
                    ("displayPath", JsonValue::Str(p.display_path.clone())),
                    ("agents", JsonValue::Array(agents_json)),
                    ("agentCount", JsonValue::Number(p.agent_count as f64)),
                    ("totalSessions", JsonValue::Number(p.total_sessions as f64)),
                    ("hasAgents", JsonValue::Bool(p.has_agents)),
                    ("hasMarkers", JsonValue::Bool(p.has_markers)),
                    ("lastActiveEpoch", JsonValue::Number(p.last_active_epoch as f64)),
                    ("lastActiveRelative", JsonValue::Str(p.last_active_relative.clone())),
                    ("priorityScore", JsonValue::Number(p.priority_score)),
                ])
            })
            .collect();

        let agent_counts: Vec<(&str, JsonValue)> = AGENT_META
            .iter()
            .map(|&(aid, _, _)| {
                let c = ranked
                    .iter()
                    .filter(|p| p.agents.iter().any(|(id, _, _, _, _)| id == aid))
                    .count();
                (aid, JsonValue::Number(c as f64))
            })
            .collect();

        let state = JsonValue::obj(vec![
            ("projects", JsonValue::Array(projects_json)),
            ("totalFound", JsonValue::Number(total_found as f64)),
            ("multiAgentCount", JsonValue::Number(multi as f64)),
            ("agentCounts", JsonValue::obj(agent_counts)),
            (
                "activeSources",
                JsonValue::Array(sources.into_iter().map(JsonValue::Str).collect()),
            ),
            ("elapsedMs", JsonValue::Number(elapsed_ms as f64)),
        ]);
        payload_fields.push(("state", state));
    }

    JsonValue::obj(payload_fields)
}

pub fn validate_existing_dir(raw_path: Option<&str>, home: &Path) -> Result<PathBuf, String> {
    let Some(raw) = raw_path else {
        return Err("缺少工程目录路径".to_string());
    };
    let cleaned = raw.trim();
    if cleaned.is_empty() || cleaned.contains('\0') || cleaned.len() > 1024 {
        return Err("工程目录路径格式非法".to_string());
    }
    let expanded = expand_tilde(cleaned, home);
    let canon = fs::canonicalize(&expanded).map_err(|_| "目标工程目录不存在或无法访问".to_string())?;
    if !canon.is_dir() {
        return Err("目标路径不是目录".to_string());
    }
    Ok(canon)
}

fn run_open_action(cmd_args: &[String], dry: bool, dry_msg: String, ok_msg: String) -> (i32, JsonValue) {
    if dry {
        return (
            0,
            JsonValue::obj(vec![
                ("ok", JsonValue::Bool(true)),
                ("dryRun", JsonValue::Bool(true)),
                (
                    "command",
                    JsonValue::Array(cmd_args.iter().cloned().map(JsonValue::Str).collect()),
                ),
                ("message", JsonValue::Str(dry_msg)),
            ]),
        );
    }
    let Some((prog, rest)) = cmd_args.split_first() else {
        return (
            1,
            JsonValue::obj(vec![
                ("ok", JsonValue::Bool(false)),
                ("error", JsonValue::Str("empty command".to_string())),
            ]),
        );
    };
    match Command::new(prog).args(rest).output() {
        Ok(out) if out.status.success() => (
            0,
            JsonValue::obj(vec![
                ("ok", JsonValue::Bool(true)),
                ("message", JsonValue::Str(ok_msg)),
            ]),
        ),
        Ok(out) => {
            let err = String::from_utf8_lossy(&out.stderr).trim().to_string();
            (
                1,
                JsonValue::obj(vec![
                    ("ok", JsonValue::Bool(false)),
                    (
                        "error",
                        JsonValue::Str(if err.is_empty() {
                            "open failed".to_string()
                        } else {
                            err
                        }),
                    ),
                ]),
            )
        }
        Err(e) => (
            1,
            JsonValue::obj(vec![
                ("ok", JsonValue::Bool(false)),
                ("error", JsonValue::Str(format!("执行失败：{}", e))),
            ]),
        ),
    }
}

pub fn dispatch(argv: &[String], env: &HashMap<String, String>) -> (i32, JsonValue) {
    let mut command = "status".to_string();
    let mut mode = "card".to_string();
    let mut custom_home: Option<PathBuf> = None;
    let mut disable_volumes = env
        .get("EDGEDECK_NO_VOLUMES")
        .map(|v| matches!(v.trim(), "1" | "true"))
        .unwrap_or(false);

    let mut i = 1;
    while i < argv.len() {
        match argv[i].as_str() {
            "--mode" => {
                if let Some(m) = argv.get(i + 1) {
                    mode = m.clone();
                    i += 2;
                    continue;
                }
            }
            "--home-dir" => {
                if let Some(h) = argv.get(i + 1) {
                    custom_home = Some(PathBuf::from(h));
                    i += 2;
                    continue;
                }
            }
            "--no-volumes" => {
                disable_volumes = true;
                i += 1;
                continue;
            }
            arg if !arg.starts_with('-') => {
                command = arg.to_string();
            }
            _ => {}
        }
        i += 1;
    }

    let home = custom_home.unwrap_or_else(|| home_dir_from_env(env));
    let volumes = if disable_volumes {
        None
    } else {
        Some(Path::new("/Volumes"))
    };
    let config = ProjectDiscoveryConfig::from_json(load_raw_config_json(env).as_ref());
    let params = load_params_json(env);

    match command.as_str() {
        "status" | "refresh" => (0, build_snapshot(&config, &mode, &home, volumes)),
        "open_finder" => {
            let dir = match validate_existing_dir(params.get_str("path"), &home) {
                Ok(p) => p,
                Err(msg) => {
                    return (
                        2,
                        JsonValue::obj(vec![
                            ("ok", JsonValue::Bool(false)),
                            ("error", JsonValue::Str(msg)),
                        ]),
                    );
                }
            };
            let name = dir
                .file_name()
                .map(|s| s.to_string_lossy().into_owned())
                .unwrap_or_default();
            let path_str = dir.to_string_lossy().into_owned();
            run_open_action(
                &["/usr/bin/open".to_string(), path_str],
                is_dry_run(&params, env),
                format!("试运行：在访达打开 {}", name),
                format!("已在访达打开「{}」", name),
            )
        }
        "open_terminal" => {
            let dir = match validate_existing_dir(params.get_str("path"), &home) {
                Ok(p) => p,
                Err(msg) => {
                    return (
                        2,
                        JsonValue::obj(vec![
                            ("ok", JsonValue::Bool(false)),
                            ("error", JsonValue::Str(msg)),
                        ]),
                    );
                }
            };
            let name = dir
                .file_name()
                .map(|s| s.to_string_lossy().into_owned())
                .unwrap_or_default();
            let path_str = dir.to_string_lossy().into_owned();
            run_open_action(
                &[
                    "/usr/bin/open".to_string(),
                    "-a".to_string(),
                    "Terminal".to_string(),
                    path_str,
                ],
                is_dry_run(&params, env),
                format!("试运行：在终端打开 {}", name),
                format!("已在终端打开「{}」", name),
            )
        }
        "open_workbench" => {
            let Some(raw) = params.get_str("path") else {
                return (
                    2,
                    JsonValue::obj(vec![
                        ("ok", JsonValue::Bool(false)),
                        ("error", JsonValue::Str("缺少有效的 HTML 工作台文件路径".to_string())),
                    ]),
                );
            };
            let cleaned = raw.trim();
            if cleaned.is_empty() || cleaned.contains('\0') || cleaned.len() > 1024 {
                return (
                    2,
                    JsonValue::obj(vec![
                        ("ok", JsonValue::Bool(false)),
                        ("error", JsonValue::Str("缺少有效的 HTML 工作台文件路径".to_string())),
                    ]),
                );
            }
            let expanded = expand_tilde(cleaned, &home);
            let Ok(canon) = fs::canonicalize(&expanded) else {
                return (
                    2,
                    JsonValue::obj(vec![
                        ("ok", JsonValue::Bool(false)),
                        ("error", JsonValue::Str("目标工作台 HTML 文件不存在".to_string())),
                    ]),
                );
            };
            let ext_low = canon
                .extension()
                .and_then(|s| s.to_str())
                .unwrap_or("")
                .to_lowercase();
            if !canon.is_file() || (ext_low != "html" && ext_low != "htm") {
                return (
                    2,
                    JsonValue::obj(vec![
                        ("ok", JsonValue::Bool(false)),
                        ("error", JsonValue::Str("仅允许打开 .html / .htm 工作台文件".to_string())),
                    ]),
                );
            }
            let name = canon
                .file_name()
                .map(|s| s.to_string_lossy().into_owned())
                .unwrap_or_default();
            let path_str = canon.to_string_lossy().into_owned();
            run_open_action(
                &["/usr/bin/open".to_string(), path_str],
                is_dry_run(&params, env),
                format!("试运行：打开工作台 {}", name),
                format!("已打开工作台「{}」", name),
            )
        }
        other => (
            2,
            JsonValue::obj(vec![
                ("ok", JsonValue::Bool(false)),
                ("error", JsonValue::Str(format!("Unknown command: {}", other))),
            ]),
        ),
    }
}

struct ProjectGitInfo {
    branch: String,
    dirty_count: usize,
    remote_url: Option<String>,
    repo_slug: Option<String>,
}

fn canonical_repo_slug(raw_url: Option<&str>) -> Option<String> {
    let raw = raw_url?.trim().trim_end_matches('/');
    if raw.is_empty() {
        return None;
    }
    let stripped = if raw.to_lowercase().ends_with(".git") {
        &raw[..raw.len() - 4]
    } else {
        raw
    };
    if !stripped.contains("://") {
        if let Some(colon) = stripped.find(':') {
            let host = stripped[..colon].to_lowercase();
            let path_part = stripped[colon + 1..].trim_matches('/');
            if host.contains("github") || host.starts_with("git@") {
                let parts: Vec<&str> = path_part.split('/').filter(|s| !s.is_empty()).collect();
                if parts.len() >= 2 {
                    return Some(format!("{}/{}", parts[parts.len() - 2], parts[parts.len() - 1]));
                }
            }
        }
    } else if let Some(after_scheme) = stripped.split("://").nth(1) {
        if let Some(slash) = after_scheme.find('/') {
            let parts: Vec<&str> = after_scheme[slash + 1..]
                .trim_matches('/')
                .split('/')
                .filter(|s| !s.is_empty())
                .collect();
            if parts.len() >= 2 {
                return Some(format!("{}/{}", parts[parts.len() - 2], parts[parts.len() - 1]));
            }
        }
    }
    None
}

fn resolve_git_dir(proj_path: &Path) -> Option<PathBuf> {
    let dot_git = proj_path.join(".git");
    let meta = fs::metadata(&dot_git).ok()?;
    if meta.is_dir() {
        return dot_git.join("HEAD").is_file().then_some(dot_git);
    }
    if meta.is_file() {
        let raw = fs::read_to_string(&dot_git).ok()?;
        for ln in raw.lines() {
            let t = ln.trim();
            if t.to_lowercase().starts_with("gitdir:") {
                let rel = t[7..].trim();
                let cand = if rel.starts_with('/') {
                    PathBuf::from(rel)
                } else {
                    fs::canonicalize(proj_path.join(rel)).ok()?
                };
                if cand.join("HEAD").is_file() {
                    return Some(cand);
                }
            }
        }
    }
    None
}

fn parse_origin_remote(config_file: &Path) -> Option<String> {
    let raw = fs::read_to_string(config_file).ok()?;
    let mut in_origin = false;
    let mut fallback: Option<String> = None;
    for line in raw.lines() {
        let ln = line.trim();
        if ln.is_empty() || ln.starts_with('#') || ln.starts_with(';') {
            continue;
        }
        if ln.starts_with('[') && ln.ends_with(']') {
            in_origin = ln.to_lowercase().contains("remote \"origin\"");
            continue;
        }
        if let Some(eq) = ln.find('=') {
            let k = ln[..eq].trim().to_lowercase();
            if k == "url" {
                let val = ln[eq + 1..].trim().trim_matches('"').to_string();
                if !val.is_empty() {
                    if in_origin {
                        return Some(val);
                    }
                    if fallback.is_none() {
                        fallback = Some(val);
                    }
                }
            }
        }
    }
    fallback
}

fn inspect_project_git(proj_path: &Path) -> Option<ProjectGitInfo> {
    let git_dir = resolve_git_dir(proj_path)?;
    let raw_head = fs::read_to_string(git_dir.join("HEAD")).ok()?;
    let head = raw_head.trim();
    if head.is_empty() {
        return None;
    }
    let branch = if let Some(b) = head.strip_prefix("ref: refs/heads/") {
        b.to_string()
    } else if let Some(r) = head.strip_prefix("ref: ") {
        Path::new(r)
            .file_name()
            .map(|s| s.to_string_lossy().into_owned())
            .unwrap_or_else(|| r.to_string())
    } else {
        head.chars().take(7).collect()
    };

    let mut cfg_path = git_dir.join("config");
    let commondir = git_dir.join("commondir");
    if commondir.is_file() {
        if let Ok(rel_raw) = fs::read_to_string(&commondir) {
            let rel = rel_raw.trim();
            if !rel.is_empty() {
                let cdir = if rel.starts_with('/') {
                    PathBuf::from(rel)
                } else {
                    fs::canonicalize(git_dir.join(rel)).unwrap_or_else(|_| git_dir.join(rel))
                };
                if cdir.join("config").is_file() {
                    cfg_path = cdir.join("config");
                }
            }
        }
    }
    let remote_url = parse_origin_remote(&cfg_path);
    let repo_slug = canonical_repo_slug(remote_url.as_deref());

    let mut dirty_count = 0usize;
    if Path::new("/usr/bin/git").is_file() {
        let mut cmd = Command::new("/usr/bin/git");
        cmd.args([
            "-C",
            &proj_path.to_string_lossy(),
            "status",
            "--porcelain",
            "--untracked-files=normal",
        ]);
        cmd.env("GIT_TERMINAL_PROMPT", "0");
        cmd.env("LC_ALL", "C.UTF-8");
        if let Ok(out) = cmd.output() {
            if out.status.success() {
                let text = String::from_utf8_lossy(&out.stdout);
                dirty_count = text.lines().filter(|ln| !ln.trim().is_empty()).count();
            }
        }
    }

    Some(ProjectGitInfo {
        branch,
        dirty_count,
        remote_url,
        repo_slug,
    })
}

fn detect_project_workbench_html(proj_path: &Path) -> Option<(String, String)> {
    let subdirs = ["", "docs", "public", "workbench", "site", "website", "dist"];
    let root_canon = fs::canonicalize(proj_path).ok()?;
    let root_prefix = format!("{}/", root_canon.to_string_lossy());

    for rel in subdirs {
        let cur = if rel.is_empty() {
            proj_path.to_path_buf()
        } else {
            proj_path.join(rel)
        };
        let Ok(cur_meta) = fs::symlink_metadata(&cur) else {
            continue;
        };
        if cur_meta.file_type().is_symlink() || !cur_meta.is_dir() {
            continue;
        }
        let Ok(rd) = fs::read_dir(&cur) else {
            continue;
        };
        let mut files: Vec<(String, PathBuf)> = Vec::new();
        for entry in rd.flatten() {
            let name = entry.file_name().to_string_lossy().into_owned();
            if name.starts_with('.') {
                continue;
            }
            let Ok(ft) = entry.file_type() else {
                continue;
            };
            if ft.is_symlink() || !ft.is_file() {
                continue;
            }
            files.push((name, entry.path()));
        }
        files.sort_by(|a, b| {
            let al = a.0.to_lowercase();
            let bl = b.0.to_lowercase();
            let ascore = if al == "index.html" {
                0
            } else if al.contains("workbench") {
                1
            } else {
                2
            };
            let bscore = if bl == "index.html" {
                0
            } else if bl.contains("workbench") {
                1
            } else {
                2
            };
            ascore.cmp(&bscore).then_with(|| al.cmp(&bl))
        });
        for (name, p) in files {
            let low = name.to_lowercase();
            if !(low.ends_with(".html") || low.ends_with(".htm")) {
                continue;
            }
            if low == "index.html"
                || low == "index.htm"
                || low.contains("workbench")
                || low.contains("dashboard")
            {
                let Ok(full_canon) = fs::canonicalize(&p) else {
                    continue;
                };
                let full_str = full_canon.to_string_lossy().into_owned();
                if !full_str.starts_with(&root_prefix) {
                    continue;
                }
                let rel_lbl = if rel.is_empty() {
                    name
                } else {
                    format!("{}/{}", rel, name)
                };
                return Some((full_str, rel_lbl));
            }
        }
    }
    None
}
