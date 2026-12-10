//! Millisecond Zero-TCC Agent Active Sessions Radar (`agent-sessions-radar`, manifest v2).
//!
//! 1-to-1 contract parity with `extensions-examples/agent-sessions-radar/radar.py`:
//! - Probes active local sessions & processes for Antigravity, Bot Studio, Codex, Claude Code, Kimi Code
//! - Emits `appBadges` (`bundleIDs`, `appNames`, `activeSessions`, `tone`) consumed by Left Dock live badges
//! - Bounded 1.8s timeout protection when querying `botstudio tasks --status running`
//! - Shallow non-symlink filesystem session mtime probes (`~/.gemini/antigravity/brain`, `~/.codex/sessions`,
//!   `~/.claude/projects`, `~/.kimi/sessions`, `~/.kimi-code/sessions`)

use crate::json::JsonValue;
use crate::time_util::{
    clamp_i64, expand_tilde, home_dir_from_env, load_raw_config_json, now_iso8601_local,
    now_unix_secs_f64, run_cmd_bounded, truncate_chars,
};
use std::cmp::Ordering;
use std::collections::{HashMap, HashSet, VecDeque};
use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::time::{Duration, UNIX_EPOCH};

pub const ALL_AGENTS: &[&str] = &["antigravity", "botstudio", "codex", "claude", "kimi"];

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct AgentSessionsConfig {
    pub enabled_agents: Vec<String>,
    pub active_window_minutes: i64,
    pub include_idle_agents: bool,
    pub query_botstudio_cli: bool,
}

impl Default for AgentSessionsConfig {
    fn default() -> Self {
        Self {
            enabled_agents: ALL_AGENTS.iter().map(|&s| s.to_string()).collect(),
            active_window_minutes: 15,
            include_idle_agents: true,
            query_botstudio_cli: true,
        }
    }
}

impl AgentSessionsConfig {
    pub fn from_json(raw: Option<&JsonValue>) -> Self {
        let def = Self::default();
        let Some(obj) = raw else {
            return def;
        };

        let enabled_agents = if let Some(arr) = obj.get("enabledAgents").and_then(JsonValue::as_array) {
            let mut seen = HashSet::new();
            let mut list = Vec::new();
            for item in arr {
                if let Some(s) = item.as_str() {
                    let key = s.trim().to_lowercase();
                    if ALL_AGENTS.contains(&key.as_str()) && seen.insert(key.clone()) {
                        list.push(key);
                    }
                }
            }
            list
        } else {
            def.enabled_agents
        };

        Self {
            enabled_agents,
            active_window_minutes: clamp_i64(
                obj.get_f64("activeWindowMinutes"),
                def.active_window_minutes,
                2,
                120,
            ),
            include_idle_agents: obj
                .get_bool("includeIdleAgents")
                .unwrap_or(def.include_idle_agents),
            query_botstudio_cli: obj
                .get_bool("queryBotStudioCLI")
                .unwrap_or(def.query_botstudio_cli),
        }
    }

    pub fn to_json(&self) -> JsonValue {
        JsonValue::obj(vec![
            (
                "enabledAgents",
                JsonValue::Array(
                    self.enabled_agents
                        .iter()
                        .map(|s| JsonValue::Str(s.clone()))
                        .collect(),
                ),
            ),
            (
                "activeWindowMinutes",
                JsonValue::Number(self.active_window_minutes as f64),
            ),
            (
                "includeIdleAgents",
                JsonValue::Bool(self.include_idle_agents),
            ),
            (
                "queryBotStudioCLI",
                JsonValue::Bool(self.query_botstudio_cli),
            ),
        ])
    }
}

#[derive(Clone, Debug)]
pub struct ProcessEntry {
    pub pid: i64,
    pub comm: String,
    pub args: String,
}

struct AgentSpec {
    display_name: &'static str,
    bundle_ids: &'static [&'static str],
    app_names: &'static [&'static str],
    kind_label: &'static str,
}

fn agent_spec(id: &str) -> Option<AgentSpec> {
    match id {
        "antigravity" => Some(AgentSpec {
            display_name: "Antigravity",
            bundle_ids: &["com.google.antigravity"],
            app_names: &["Antigravity", "Antigravity CLI", "agy"],
            kind_label: "桌面 + CLI",
        }),
        "botstudio" => Some(AgentSpec {
            display_name: "Bot Studio",
            bundle_ids: &["app.openbot.desktop"],
            app_names: &["Bot Studio", "OpenBot", "Bot Studio CLI", "botstudio"],
            kind_label: "桌面 + CLI",
        }),
        "codex" => Some(AgentSpec {
            display_name: "Codex",
            bundle_ids: &["com.openai.codex"],
            app_names: &["Codex", "Codex CLI", "codex"],
            kind_label: "桌面 + CLI",
        }),
        "claude" => Some(AgentSpec {
            display_name: "Claude Code",
            bundle_ids: &["com.anthropic.claudefordesktop"],
            app_names: &["Claude", "Claude Code", "claude"],
            kind_label: "桌面 + CLI",
        }),
        "kimi" => Some(AgentSpec {
            display_name: "Kimi Code",
            bundle_ids: &[],
            app_names: &["Kimi", "Kimi Code", "kimi"],
            kind_label: "桌面 + CLI",
        }),
        _ => None,
    }
}

pub fn parse_ps_entries(text: &str) -> Vec<ProcessEntry> {
    let mut entries = Vec::new();
    for line in text.lines() {
        let stripped = line.trim();
        if stripped.is_empty() {
            continue;
        }
        let bytes = stripped.as_bytes();
        let mut idx = 0usize;
        // 1. pid
        while idx < bytes.len() && bytes[idx].is_ascii_whitespace() {
            idx += 1;
        }
        let p_start = idx;
        while idx < bytes.len() && !bytes[idx].is_ascii_whitespace() {
            idx += 1;
        }
        let Ok(pid) = stripped[p_start..idx].parse::<i64>() else {
            continue;
        };
        // 2. comm
        while idx < bytes.len() && bytes[idx].is_ascii_whitespace() {
            idx += 1;
        }
        let c_start = idx;
        while idx < bytes.len() && !bytes[idx].is_ascii_whitespace() {
            idx += 1;
        }
        if c_start == idx {
            continue;
        }
        let comm = stripped[c_start..idx].to_string();
        let rest = stripped[idx..].trim();
        let args = if rest.is_empty() {
            comm.clone()
        } else {
            rest.to_string()
        };
        entries.push(ProcessEntry { pid, comm, args });
    }
    entries
}

pub fn sample_processes() -> Vec<ProcessEntry> {
    let k_procs = crate::darwin_proc::list_all_kernel_processes();
    if !k_procs.is_empty() {
        return k_procs
            .into_iter()
            .map(|kp| ProcessEntry {
                pid: kp.pid,
                args: kp.comm.clone(),
                comm: kp.comm,
            })
            .collect();
    }
    match run_cmd_bounded(
        "/bin/ps",
        &["-axo", "pid=,comm=,args="],
        Duration::from_millis(1500),
    ) {
        Ok(out) if out.code == 0 => parse_ps_entries(&out.stdout),
        _ => Vec::new(),
    }
}

fn safe_mtime_f64(path: &Path) -> Option<f64> {
    let meta = fs::metadata(path).ok()?;
    let modified = meta.modified().ok()?;
    modified.duration_since(UNIX_EPOCH).ok().map(|d| d.as_secs_f64())
}

fn is_helper_process(proc_entry: &ProcessEntry) -> bool {
    let low = format!("{} {}", proc_entry.comm, proc_entry.args).to_lowercase();
    low.contains("helper")
        || low.contains("crashpad")
        || low.contains("gpu-process")
        || low.contains("renderer")
        || low.contains("extension-host")
}

fn comm_basename_lower(comm: &str) -> String {
    Path::new(comm)
        .file_name()
        .and_then(|s| s.to_str())
        .unwrap_or(comm)
        .to_lowercase()
}

/// Matches Python `re.search(r"(^|[ /\t])agy(\s|$)", low_args)`.
fn contains_agy_command(low_args: &str) -> bool {
    let bytes = low_args.as_bytes();
    let mut from = 0usize;
    while from + 3 <= bytes.len() {
        let Some(rel) = low_args[from..].find("agy") else {
            return false;
        };
        let idx = from + rel;
        let end = idx + 3;
        let left_ok = idx == 0 || matches!(bytes[idx - 1], b' ' | b'/' | b'\t');
        let right_ok = end == bytes.len()
            || low_args[end..]
                .chars()
                .next()
                .map(|c| c.is_whitespace())
                .unwrap_or(true);
        if left_ok && right_ok {
            return true;
        }
        from = idx + 1;
    }
    false
}

fn scan_recent_files(
    root: &Path,
    cutoff_ts: f64,
    suffixes: &[&str],
    max_depth: usize,
    max_entries: usize,
) -> Vec<(PathBuf, f64)> {
    if !root.is_dir() {
        return Vec::new();
    }
    let mut hits: Vec<(PathBuf, f64)> = Vec::new();
    let mut queue: VecDeque<(PathBuf, usize)> = VecDeque::new();
    queue.push_back((root.to_path_buf(), 0));
    let mut scanned = 0usize;

    while let Some((current, depth)) = queue.pop_front() {
        if scanned >= max_entries {
            break;
        }
        let Ok(rd) = fs::read_dir(&current) else {
            continue;
        };
        for entry_res in rd {
            if scanned >= max_entries {
                break;
            }
            let Ok(entry) = entry_res else {
                continue;
            };
            scanned += 1;
            let name = entry.file_name();
            let name_str = name.to_string_lossy();
            if name_str.starts_with('.') {
                continue;
            }
            let Ok(ft) = entry.file_type() else {
                continue;
            };
            if ft.is_symlink() {
                continue;
            }
            let path = entry.path();
            if ft.is_dir() {
                if depth + 1 <= max_depth {
                    queue.push_back((path, depth + 1));
                }
            } else if ft.is_file() {
                let name_low = name_str.to_lowercase();
                if !suffixes.is_empty() && !suffixes.iter().any(|sfx| name_low.ends_with(sfx)) {
                    continue;
                }
                if let Ok(meta) = fs::symlink_metadata(&path) {
                    if let Ok(mod_time) = meta.modified() {
                        if let Ok(dur) = mod_time.duration_since(UNIX_EPOCH) {
                            let mtime = dur.as_secs_f64();
                            if mtime >= cutoff_ts {
                                hits.push((path, mtime));
                            }
                        }
                    }
                }
            }
        }
    }

    hits.sort_by(|a, b| {
        b.1.partial_cmp(&a.1)
            .unwrap_or(Ordering::Equal)
            .then_with(|| a.0.cmp(&b.0))
    });
    hits
}

struct AgentProbe {
    id: &'static str,
    running: bool,
    active_sessions: usize,
    cli_processes: usize,
    recent_session_count: usize,
    recent_labels: Vec<String>,
    source: String,
}

fn probe_antigravity(processes: &[ProcessEntry], home: &Path, cutoff_ts: f64) -> AgentProbe {
    let mut app_running = false;
    let mut cli_count = 0usize;

    for p in processes {
        let low_comm = p.comm.to_lowercase();
        let low_args = p.args.to_lowercase();
        if low_comm.contains("/applications/antigravity.app/")
            || low_args.contains("/applications/antigravity.app/")
        {
            app_running = true;
        } else if (comm_basename_lower(&p.comm) == "agy" || contains_agy_command(&low_args))
            && !is_helper_process(p)
        {
            cli_count += 1;
        }
    }

    let brain_dir = home.join(".gemini/antigravity/brain");
    let mut recent_sessions: Vec<(String, f64)> = Vec::new();
    if brain_dir.is_dir() {
        if let Ok(rd) = fs::read_dir(&brain_dir) {
            for entry_res in rd.flatten() {
                let name_os = entry_res.file_name();
                let name = name_os.to_string_lossy();
                if name.starts_with('.') {
                    continue;
                }
                let Ok(ft) = entry_res.file_type() else {
                    continue;
                };
                if ft.is_symlink() || !ft.is_dir() {
                    continue;
                }
                let ep = entry_res.path();
                let m1 = safe_mtime_f64(&ep);
                let transcript = ep.join(".system_generated/logs/transcript.jsonl");
                let m2 = safe_mtime_f64(&transcript);
                let latest = match (m1, m2) {
                    (Some(a), Some(b)) => Some(a.max(b)),
                    (Some(a), None) => Some(a),
                    (None, Some(b)) => Some(b),
                    (None, None) => None,
                };
                if let Some(ts) = latest {
                    if ts >= cutoff_ts {
                        recent_sessions.push((truncate_chars(&name, 8), ts));
                    }
                }
            }
        }
    }

    recent_sessions.sort_by(|a, b| {
        b.1.partial_cmp(&a.1)
            .unwrap_or(Ordering::Equal)
            .then_with(|| a.0.cmp(&b.0))
    });
    let recent_count = recent_sessions.len();
    let active = recent_count.max(cli_count);

    AgentProbe {
        id: "antigravity",
        running: app_running || cli_count > 0,
        active_sessions: active,
        cli_processes: cli_count,
        recent_session_count: recent_count,
        recent_labels: recent_sessions.into_iter().take(4).map(|(l, _)| l).collect(),
        source: "~/.gemini/antigravity/brain + 进程".to_string(),
    }
}

fn is_executable_file(path: &Path) -> bool {
    if let Ok(meta) = fs::metadata(path) {
        meta.is_file() && (meta.permissions().mode() & 0o111 != 0)
    } else {
        false
    }
}

fn which_in_env(bin_name: &str, env: &HashMap<String, String>) -> Option<PathBuf> {
    let path_var = env
        .get("PATH")
        .cloned()
        .or_else(|| std::env::var("PATH").ok())?;
    for dir in path_var.split(':') {
        if dir.is_empty() {
            continue;
        }
        let cand = Path::new(dir).join(bin_name);
        if is_executable_file(&cand) {
            return Some(cand);
        }
    }
    None
}

fn extract_botstudio_task_tokens(output: &str) -> Vec<String> {
    // Matches `\b(?:task[-_][A-Za-z0-9-]+|[0-9a-f]{8})\b` preserving order & deduplicating
    let bytes = output.as_bytes();
    let is_word = |b: u8| b.is_ascii_alphanumeric() || b == b'_';
    let mut seen = HashSet::new();
    let mut found = Vec::new();
    let mut i = 0usize;

    while i < bytes.len() {
        let at_boundary = i == 0 || !is_word(bytes[i - 1]);
        if at_boundary {
            // Branch 1: `task[-_][A-Za-z0-9-]+`
            if i + 6 <= bytes.len()
                && &bytes[i..i + 4] == b"task"
                && (bytes[i + 4] == b'-' || bytes[i + 4] == b'_')
                && (bytes[i + 5].is_ascii_alphanumeric() || bytes[i + 5] == b'-')
            {
                let mut end = i + 6;
                while end < bytes.len()
                    && (bytes[end].is_ascii_alphanumeric() || bytes[end] == b'-')
                {
                    end += 1;
                }
                let right_boundary = end == bytes.len() || !is_word(bytes[end]);
                if right_boundary {
                    let tok = output[i..end].to_string();
                    if seen.insert(tok.clone()) {
                        found.push(tok);
                    }
                    i = end;
                    continue;
                }
            }
            // Branch 2: `[0-9a-f]{8}`
            if i + 8 <= bytes.len()
                && bytes[i..i + 8]
                    .iter()
                    .all(|&b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
            {
                let end = i + 8;
                let right_boundary = end == bytes.len() || !is_word(bytes[end]);
                if right_boundary {
                    let tok = output[i..end].to_string();
                    if seen.insert(tok.clone()) {
                        found.push(tok);
                    }
                    i = end;
                    continue;
                }
            }
        }
        i += 1;
    }
    found
}

pub fn parse_botstudio_running_count(output: &str) -> (usize, Vec<String>) {
    let trimmed = output.trim();
    if trimmed.is_empty() {
        return (0, Vec::new());
    }
    let low = trimmed.to_lowercase();
    if trimmed.contains("桌面端不可达")
        || low.contains("error:")
        || trimmed.contains("暂无")
        || low.contains("no tasks")
    {
        return (0, Vec::new());
    }

    if let Ok(parsed) = JsonValue::parse(trimmed) {
        let tasks_opt = if let Some(arr) = parsed.get("tasks").and_then(JsonValue::as_array) {
            Some(arr)
        } else {
            parsed.as_array()
        };
        if let Some(tasks) = tasks_opt {
            let labels: Vec<String> = tasks
                .iter()
                .take(4)
                .map(|t| {
                    let s = t
                        .get_str("id")
                        .or_else(|| t.get_str("title"))
                        .unwrap_or("");
                    truncate_chars(s, 18)
                })
                .collect();
            return (tasks.len(), labels);
        }
    }

    let ids = extract_botstudio_task_tokens(trimmed);
    if !ids.is_empty() {
        let count = ids.len();
        return (count, ids.into_iter().take(4).collect());
    }

    let lines: Vec<&str> = trimmed
        .lines()
        .map(str::trim)
        .filter(|ln| {
            !ln.is_empty()
                && !ln.starts_with('─')
                && !ln.starts_with('═')
                && !ln.starts_with("ID")
                && !ln.starts_with("任务")
        })
        .collect();
    let count = lines.len();
    let labels = lines.into_iter().take(4).map(|ln| truncate_chars(ln, 24)).collect();
    (count, labels)
}

fn default_botstudio_runner(botstudio_bin: &Path) -> (i32, String) {
    let Some(bin_str) = botstudio_bin.to_str() else {
        return (1, String::new());
    };
    match run_cmd_bounded(
        bin_str,
        &["tasks", "--status", "running", "--limit", "20"],
        Duration::from_millis(1800),
    ) {
        Ok(out) => {
            let combined = format!("{}\n{}", out.stdout, out.stderr).trim().to_string();
            (out.code, combined)
        }
        Err(_) => (1, String::new()),
    }
}

fn probe_botstudio<R>(
    processes: &[ProcessEntry],
    home: &Path,
    query_cli: bool,
    env: &HashMap<String, String>,
    runner: &R,
) -> AgentProbe
where
    R: Fn(&Path) -> (i32, String),
{
    let app_running = processes.iter().any(|p| {
        let low = format!("{} {}", p.comm, p.args).to_lowercase();
        low.contains("bot studio.app") || low.contains("openbot")
    });

    let mut running_tasks = 0usize;
    let mut labels: Vec<String> = Vec::new();
    let mut cli_status = if app_running {
        "运行中".to_string()
    } else {
        "未运行".to_string()
    };

    if app_running && query_cli {
        let candidate = which_in_env("botstudio", env).or_else(|| {
            let local_bin = home.join(".local/bin/botstudio");
            if is_executable_file(&local_bin) {
                Some(local_bin)
            } else {
                None
            }
        });

        if let Some(cand) = candidate {
            let (rc, out) = runner(&cand);
            if rc == 0 {
                let (cnt, lbls) = parse_botstudio_running_count(&out);
                running_tasks = cnt;
                labels = lbls;
                cli_status = if running_tasks > 0 {
                    format!("CLI 就绪 · {} 运行中", running_tasks)
                } else {
                    "CLI 在线 · 空闲".to_string()
                };
            } else {
                cli_status = "桌面端未就绪".to_string();
            }
        }
    }

    AgentProbe {
        id: "botstudio",
        running: app_running,
        active_sessions: running_tasks,
        cli_processes: 0,
        recent_session_count: running_tasks,
        recent_labels: labels,
        source: format!("Bot Studio ({})", cli_status),
    }
}

fn is_codex_internal_daemon(proc_entry: &ProcessEntry) -> bool {
    if comm_basename_lower(&proc_entry.comm) == "codex-code-mode-host" {
        return true;
    }
    let low = format!("{} {}", proc_entry.comm, proc_entry.args).to_lowercase();
    if low.contains("codex-code-mode-host") {
        return true;
    }
    proc_entry.args.split_whitespace().any(|tok| {
        matches!(
            tok.to_lowercase().as_str(),
            "app-server" | "exec-server" | "mcp-server"
        )
    })
}

fn probe_codex(processes: &[ProcessEntry], home: &Path, cutoff_ts: f64) -> AgentProbe {
    let mut cli_count = 0usize;
    let mut app_running = false;

    for p in processes {
        let low = format!("{} {}", p.comm, p.args).to_lowercase();
        if !low.contains("codex") {
            continue;
        }
        if low.contains("/applications/codex.app/") || low.contains("/applications/chatgpt.app/") {
            app_running = true;
            continue;
        }
        if low.contains(".app/contents/") {
            if low.contains("codex.app/contents/") || low.contains("chatgpt.app/contents/") {
                app_running = true;
            }
            continue;
        }
        if (comm_basename_lower(&p.comm) == "codex" || low.contains("codex-cli"))
            && !is_helper_process(p)
            && !is_codex_internal_daemon(p)
        {
            cli_count += 1;
        }
    }

    let recent = scan_recent_files(
        &home.join(".codex/sessions"),
        cutoff_ts,
        &[".jsonl", ".json"],
        3,
        200,
    );
    let recent_count = recent.len();
    let active = cli_count.max(recent_count);
    let recent_labels = recent
        .into_iter()
        .take(4)
        .map(|(p, _)| {
            let stem = p.file_stem().and_then(|s| s.to_str()).unwrap_or("");
            truncate_chars(stem, 14)
        })
        .collect();

    AgentProbe {
        id: "codex",
        running: app_running || cli_count > 0,
        active_sessions: active,
        cli_processes: cli_count,
        recent_session_count: recent_count,
        recent_labels,
        source: "~/.codex/sessions + 进程".to_string(),
    }
}

fn probe_claude(processes: &[ProcessEntry], home: &Path, cutoff_ts: f64) -> AgentProbe {
    let mut cli_count = 0usize;
    let mut app_running = false;

    for p in processes {
        let low = format!("{} {}", p.comm, p.args).to_lowercase();
        if low.contains("/applications/claude.app/") {
            app_running = true;
        } else if comm_basename_lower(&p.comm) == "claude" && !is_helper_process(p) {
            cli_count += 1;
        }
    }

    let recent = scan_recent_files(
        &home.join(".claude/projects"),
        cutoff_ts,
        &[".jsonl"],
        2,
        200,
    );
    let recent_count = recent.len();
    let active = cli_count.max(recent_count);
    let recent_labels = recent
        .into_iter()
        .take(4)
        .map(|(p, _)| {
            let parent_name = p
                .parent()
                .and_then(|par| par.file_name())
                .and_then(|s| s.to_str())
                .unwrap_or("");
            truncate_chars(parent_name, 16)
        })
        .collect();

    AgentProbe {
        id: "claude",
        running: app_running || cli_count > 0,
        active_sessions: active,
        cli_processes: cli_count,
        recent_session_count: recent_count,
        recent_labels,
        source: "~/.claude/projects + 进程".to_string(),
    }
}

fn probe_kimi(processes: &[ProcessEntry], home: &Path, cutoff_ts: f64) -> AgentProbe {
    let mut cli_count = 0usize;
    let mut app_running = false;

    for p in processes {
        let low = format!("{} {}", p.comm, p.args).to_lowercase();
        if low.contains("/applications/kimi.app/") {
            app_running = true;
        } else if comm_basename_lower(&p.comm) == "kimi" && !is_helper_process(p) {
            cli_count += 1;
        }
    }

    let mut recent = scan_recent_files(
        &home.join(".kimi/sessions"),
        cutoff_ts,
        &[".jsonl", ".json"],
        2,
        200,
    );
    recent.extend(scan_recent_files(
        &home.join(".kimi-code/sessions"),
        cutoff_ts,
        &[".jsonl", ".json"],
        2,
        200,
    ));
    let recent_count = recent.len();
    let active = cli_count.max(recent_count);
    let recent_labels = recent
        .into_iter()
        .take(4)
        .map(|(p, _)| {
            let stem = p.file_stem().and_then(|s| s.to_str()).unwrap_or("");
            truncate_chars(stem, 14)
        })
        .collect();

    AgentProbe {
        id: "kimi",
        running: app_running || cli_count > 0,
        active_sessions: active,
        cli_processes: cli_count,
        recent_session_count: recent_count,
        recent_labels,
        source: "~/.kimi-code/sessions + 进程".to_string(),
    }
}

pub fn build_snapshot_with<R>(
    config: &AgentSessionsConfig,
    home: &Path,
    processes: &[ProcessEntry],
    now_ts: f64,
    env: &HashMap<String, String>,
    botstudio_runner: R,
) -> JsonValue
where
    R: Fn(&Path) -> (i32, String),
{
    let cutoff_ts = now_ts - (config.active_window_minutes as f64) * 60.0;

    struct FullAgent {
        probe: AgentProbe,
        spec: AgentSpec,
    }

    let mut results: Vec<FullAgent> = Vec::new();
    for agent_id in &config.enabled_agents {
        let Some(spec) = agent_spec(agent_id) else {
            continue;
        };
        let probe = match agent_id.as_str() {
            "antigravity" => probe_antigravity(processes, home, cutoff_ts),
            "botstudio" => probe_botstudio(
                processes,
                home,
                config.query_botstudio_cli,
                env,
                &botstudio_runner,
            ),
            "codex" => probe_codex(processes, home, cutoff_ts),
            "claude" => probe_claude(processes, home, cutoff_ts),
            "kimi" => probe_kimi(processes, home, cutoff_ts),
            _ => continue,
        };
        results.push(FullAgent { probe, spec });
    }

    let total_active: usize = results.iter().map(|r| r.probe.active_sessions).sum();
    let running_agents: usize = results.iter().filter(|r| r.probe.running).count();

    let mut app_badges: Vec<JsonValue> = Vec::new();
    for r in &results {
        if r.probe.active_sessions == 0 {
            continue;
        }
        let detail = format!(
            "{} · {} 个活跃会话（近 {} 分钟）",
            r.spec.display_name, r.probe.active_sessions, config.active_window_minutes
        );
        app_badges.push(JsonValue::obj(vec![
            ("appKey", JsonValue::Str(r.probe.id.to_string())),
            (
                "bundleIDs",
                JsonValue::Array(
                    r.spec
                        .bundle_ids
                        .iter()
                        .map(|&s| JsonValue::Str(s.to_string()))
                        .collect(),
                ),
            ),
            (
                "appNames",
                JsonValue::Array(
                    r.spec
                        .app_names
                        .iter()
                        .map(|&s| JsonValue::Str(s.to_string()))
                        .collect(),
                ),
            ),
            (
                "activeSessions",
                JsonValue::Number(r.probe.active_sessions as f64),
            ),
            (
                "label",
                JsonValue::Str(r.probe.active_sessions.to_string()),
            ),
            ("detail", JsonValue::Str(detail)),
            (
                "tone",
                JsonValue::Str(
                    if r.probe.running { "ok" } else { "accent" }.to_string(),
                ),
            ),
        ]));
    }

    let mut items: Vec<JsonValue> = Vec::new();
    for r in &results {
        if !config.include_idle_agents && r.probe.active_sessions == 0 && !r.probe.running {
            continue;
        }
        let (detail, row_tone) = if r.probe.active_sessions > 0 {
            (
                format!("{} 活跃 · {}", r.probe.active_sessions, r.probe.source),
                if r.probe.running { "ok" } else { "accent" },
            )
        } else if r.probe.running {
            (
                format!("运行中 · 暂无近期会话（{}）", r.probe.source),
                "ok",
            )
        } else {
            (format!("未运行 · {}", r.probe.source), "neutral")
        };
        items.push(JsonValue::obj(vec![
            ("id", JsonValue::Str(format!("agent-{}", r.probe.id))),
            ("label", JsonValue::Str(r.spec.display_name.to_string())),
            ("detail", JsonValue::Str(detail)),
            ("tone", JsonValue::Str(row_tone.to_string())),
        ]));
    }

    let (badge, tone) = if total_active > 0 {
        (format!("{} 活跃会话", total_active), "accent")
    } else if running_agents > 0 {
        ("运行中".to_string(), "ok")
    } else {
        ("全部空闲".to_string(), "neutral")
    };

    let summary = format!(
        "监控 {} 个智能体 · {} 个进程在线 · {} 个近 {} 分钟活跃会话",
        results.len(),
        running_agents,
        total_active,
        config.active_window_minutes
    );

    let agents_json: Vec<JsonValue> = results
        .iter()
        .map(|r| {
            JsonValue::obj(vec![
                ("id", JsonValue::Str(r.probe.id.to_string())),
                ("running", JsonValue::Bool(r.probe.running)),
                (
                    "activeSessions",
                    JsonValue::Number(r.probe.active_sessions as f64),
                ),
                (
                    "cliProcesses",
                    JsonValue::Number(r.probe.cli_processes as f64),
                ),
                (
                    "recentSessionCount",
                    JsonValue::Number(r.probe.recent_session_count as f64),
                ),
                (
                    "recentLabels",
                    JsonValue::Array(
                        r.probe
                            .recent_labels
                            .iter()
                            .map(|l| JsonValue::Str(l.clone()))
                            .collect(),
                    ),
                ),
                ("source", JsonValue::Str(r.probe.source.clone())),
                ("name", JsonValue::Str(r.spec.display_name.to_string())),
                (
                    "bundleIds",
                    JsonValue::Array(
                        r.spec
                            .bundle_ids
                            .iter()
                            .map(|&s| JsonValue::Str(s.to_string()))
                            .collect(),
                    ),
                ),
                (
                    "appNames",
                    JsonValue::Array(
                        r.spec
                            .app_names
                            .iter()
                            .map(|&s| JsonValue::Str(s.to_string()))
                            .collect(),
                    ),
                ),
                ("kindLabel", JsonValue::Str(r.spec.kind_label.to_string())),
            ])
        })
        .collect();

    let quotas = build_ai_quotas(home, now_ts);

    JsonValue::obj(vec![
        ("badge", JsonValue::Str(badge)),
        ("tone", JsonValue::Str(tone.to_string())),
        ("summary", JsonValue::Str(summary)),
        (
            "metrics",
            JsonValue::Array(vec![
                JsonValue::obj(vec![
                    ("label", JsonValue::Str("活跃会话".to_string())),
                    ("value", JsonValue::Str(total_active.to_string())),
                    (
                        "tone",
                        JsonValue::Str(
                            if total_active > 0 { "accent" } else { "neutral" }.to_string(),
                        ),
                    ),
                ]),
                JsonValue::obj(vec![
                    ("label", JsonValue::Str("在线进程".to_string())),
                    (
                        "value",
                        JsonValue::Str(format!("{}/{}", running_agents, results.len())),
                    ),
                    (
                        "tone",
                        JsonValue::Str(
                            if running_agents > 0 { "ok" } else { "neutral" }.to_string(),
                        ),
                    ),
                ]),
                JsonValue::obj(vec![
                    ("label", JsonValue::Str("时间窗".to_string())),
                    (
                        "value",
                        JsonValue::Str(format!("{}m", config.active_window_minutes)),
                    ),
                    ("tone", JsonValue::Str("neutral".to_string())),
                ]),
            ]),
        ),
        ("items", JsonValue::Array(items)),
        ("appBadges", JsonValue::Array(app_badges)),
        ("quotas", JsonValue::Array(quotas)),
        ("updatedAt", JsonValue::Str(now_iso8601_local())),
        ("config", config.to_json()),
        (
            "state",
            JsonValue::obj(vec![
                ("agents", JsonValue::Array(agents_json)),
                (
                    "totalActiveSessions",
                    JsonValue::Number(total_active as f64),
                ),
                ("runningAgents", JsonValue::Number(running_agents as f64)),
            ]),
        ),
    ])
}

fn clamp_pct_opt(val: Option<f64>) -> Option<f64> {
    let v = val?;
    if !v.is_finite() {
        return None;
    }
    let clamped = v.clamp(0.0, 100.0);
    Some((clamped * 10.0).round() / 10.0)
}

fn format_reset_delta(seconds_left: f64) -> String {
    let sec = seconds_left.round().max(0.0) as i64;
    if sec <= 0 {
        return "即将重置".to_string();
    }
    let hours = sec / 3600;
    let mins = (sec % 3600) / 60;
    if hours >= 24 {
        return format!("{}d {}h 后", hours / 24, hours % 24);
    }
    if hours > 0 {
        return format!("{}h {}m 后", hours, mins);
    }
    format!("{}m 后", mins)
}

fn read_local_quota_json(paths: &[PathBuf]) -> Option<JsonValue> {
    for p in paths {
        let Ok(meta) = fs::symlink_metadata(p) else {
            continue;
        };
        if meta.file_type().is_symlink() || !meta.is_file() {
            continue;
        }
        let Ok(raw) = fs::read_to_string(p) else {
            continue;
        };
        if let Ok(parsed) = JsonValue::parse(&raw) {
            if parsed.as_object().is_some() {
                return Some(parsed);
            }
        }
    }
    None
}

fn extract_codex_jsonl_rate_limits(codex_sessions_root: &Path, now_ts: f64) -> Option<JsonValue> {
    use std::io::{Read, Seek, SeekFrom};
    let recent = scan_recent_files(
        codex_sessions_root,
        now_ts - 7.0 * 86400.0,
        &[".jsonl"],
        3,
        120,
    );
    for (p, _) in recent.into_iter().take(4) {
        let Ok(mut fh) = fs::File::open(&p) else {
            continue;
        };
        let Ok(meta) = fh.metadata() else {
            continue;
        };
        let size = meta.len();
        if size > 16384 {
            let _ = fh.seek(SeekFrom::Start(size - 16384));
        }
        let mut buf = Vec::new();
        if fh.read_to_end(&mut buf).is_err() {
            continue;
        }
        let chunk = String::from_utf8_lossy(&buf);
        let lines: Vec<&str> = chunk
            .lines()
            .map(str::trim)
            .filter(|ln| !ln.is_empty() && ln.contains("rate_limits"))
            .collect();
        for ln in lines.into_iter().rev() {
            let Ok(obj) = JsonValue::parse(ln) else {
                continue;
            };
            let rl = obj
                .get("payload")
                .and_then(|pl| pl.get("rate_limits"))
                .or_else(|| obj.get("rate_limits"));
            let Some(rl_obj) = rl else {
                continue;
            };
            let primary = rl_obj.get("primary");
            let secondary = rl_obj.get("secondary");
            let used_5h = clamp_pct_opt(primary.and_then(|p| p.get_f64("used_percent")));
            let used_week = clamp_pct_opt(secondary.and_then(|s| s.get_f64("used_percent")));
            if used_5h.is_none() && used_week.is_none() {
                continue;
            }
            let resets_label = if let Some(in_sec) = primary.and_then(|p| p.get_f64("resets_in_seconds")) {
                format_reset_delta(in_sec)
            } else if let Some(at_sec) = primary.and_then(|p| p.get_f64("resets_at")) {
                format_reset_delta(at_sec - now_ts)
            } else if let Some(at_str) = primary.and_then(|p| p.get_str("resets_at")) {
                let t = at_str.trim();
                if t.is_empty() {
                    "—".to_string()
                } else {
                    truncate_chars(t, 24)
                }
            } else {
                "—".to_string()
            };
            let primary_pct = used_5h.or(used_week);
            let five_str = used_5h
                .map(|v| format!("{}% 已用", v.round() as i64))
                .unwrap_or_else(|| "—".to_string());
            let week_str = used_week
                .map(|v| format!("{}% 已用", v.round() as i64))
                .unwrap_or_else(|| "—".to_string());
            return Some(JsonValue::obj(vec![
                (
                    "usedPercent",
                    primary_pct.map(JsonValue::Number).unwrap_or(JsonValue::Null),
                ),
                ("fiveHourLimit", JsonValue::Str(five_str)),
                ("weeklyLimit", JsonValue::Str(week_str)),
                ("resetsAt", JsonValue::Str(resets_label)),
                ("statusLabel", JsonValue::Str("本地账本".to_string())),
            ]));
        }
    }
    None
}

fn count_antigravity_sessions_since(brain_dir: &Path, cutoff_ts: f64) -> usize {
    if !brain_dir.is_dir() {
        return 0;
    }
    let Ok(rd) = fs::read_dir(brain_dir) else {
        return 0;
    };
    let mut count = 0usize;
    for entry_res in rd.flatten() {
        let name = entry_res.file_name();
        if name.to_string_lossy().starts_with('.') {
            continue;
        }
        let Ok(ft) = entry_res.file_type() else {
            continue;
        };
        if ft.is_symlink() || !ft.is_dir() {
            continue;
        }
        let ep = entry_res.path();
        let m1 = safe_mtime_f64(&ep);
        let m2 = safe_mtime_f64(&ep.join(".system_generated/logs/transcript.jsonl"));
        let latest = match (m1, m2) {
            (Some(a), Some(b)) => Some(a.max(b)),
            (Some(a), None) => Some(a),
            (None, Some(b)) => Some(b),
            (None, None) => None,
        };
        if let Some(ts) = latest {
            if ts >= cutoff_ts {
                count += 1;
            }
        }
    }
    count
}

#[allow(clippy::too_many_arguments)]
fn build_provider_quota_entry(
    provider_id: &str,
    name: &str,
    tone: &str,
    bundle_id: &str,
    quota_files: &[PathBuf],
    sessions_5h: usize,
    sessions_7d: usize,
    extra_probe: Option<JsonValue>,
) -> JsonValue {
    let explicit = read_local_quota_json(quota_files);
    let source_data = explicit.or(extra_probe);

    let mut used_pct: Option<f64> = None;
    let mut rem_pct: Option<f64> = None;
    let mut five_h = if sessions_5h > 0 {
        format!("本地 {} 会话", sessions_5h)
    } else {
        "—".to_string()
    };
    let mut weekly = if sessions_7d > 0 {
        format!("本地 {} 会话", sessions_7d)
    } else {
        "—".to_string()
    };
    let mut resets = "—".to_string();
    let mut updated_at: Option<String> = None;
    let mut status = if sessions_5h > 0 {
        "活跃中".to_string()
    } else if sessions_7d > 0 {
        "近7天活跃".to_string()
    } else {
        "未配置".to_string()
    };

    if let Some(ref src) = source_data {
        used_pct = clamp_pct_opt(src.get_f64("usedPercent").or_else(|| src.get_f64("used_percent")));
        rem_pct = clamp_pct_opt(
            src.get_f64("remainingPercent")
                .or_else(|| src.get_f64("remaining_percent")),
        );
        if used_pct.is_none() {
            if let Some(r) = rem_pct {
                used_pct = Some(((100.0 - r).max(0.0) * 10.0).round() / 10.0);
            }
        }
        if rem_pct.is_none() {
            if let Some(u) = used_pct {
                rem_pct = Some(((100.0 - u).max(0.0) * 10.0).round() / 10.0);
            }
        }
        if let Some(s) = src
            .get_str("fiveHourLimit")
            .or_else(|| src.get_str("five_hour_limit"))
            .map(str::trim)
            .filter(|s| !s.is_empty())
        {
            five_h = s.to_string();
        } else if let Some(u) = used_pct {
            if five_h == "—" {
                five_h = format!("{}% 已用", u.round() as i64);
            }
        }
        if let Some(s) = src
            .get_str("weeklyLimit")
            .or_else(|| src.get_str("weekly_limit"))
            .map(str::trim)
            .filter(|s| !s.is_empty())
        {
            weekly = s.to_string();
        }
        if let Some(s) = src
            .get_str("resetsAt")
            .or_else(|| src.get_str("resets_at"))
            .map(str::trim)
            .filter(|s| !s.is_empty())
        {
            resets = s.to_string();
        }
        if let Some(s) = src
            .get_str("updatedAt")
            .or_else(|| src.get_str("updated_at"))
            .map(str::trim)
            .filter(|s| !s.is_empty())
        {
            updated_at = Some(s.to_string());
        }
        if let Some(s) = src
            .get_str("statusLabel")
            .or_else(|| src.get_str("status_label"))
            .map(str::trim)
            .filter(|s| !s.is_empty())
        {
            status = s.to_string();
        } else if used_pct.is_some() {
            status = "本地账本".to_string();
        }
    }

    let mut fields: Vec<(&str, JsonValue)> = vec![
        ("id", JsonValue::Str(provider_id.to_string())),
        ("name", JsonValue::Str(name.to_string())),
        (
            "usedPercent",
            used_pct.map(JsonValue::Number).unwrap_or(JsonValue::Null),
        ),
        (
            "remainingPercent",
            rem_pct.map(JsonValue::Number).unwrap_or(JsonValue::Null),
        ),
        ("fiveHourLimit", JsonValue::Str(five_h)),
        ("weeklyLimit", JsonValue::Str(weekly)),
        ("resetsAt", JsonValue::Str(resets)),
        ("statusLabel", JsonValue::Str(status)),
        ("tone", JsonValue::Str(tone.to_string())),
    ];
    if !bundle_id.is_empty() {
        fields.push(("appBundleID", JsonValue::Str(bundle_id.to_string())));
    }
    if let Some(upd) = updated_at {
        fields.push(("updatedAt", JsonValue::Str(upd)));
    }
    JsonValue::obj(fields)
}

fn build_ai_quotas(home: &Path, now_ts: f64) -> Vec<JsonValue> {
    let cutoff_5h = now_ts - 5.0 * 3600.0;
    let cutoff_7d = now_ts - 7.0 * 86400.0;

    let claude_proj = home.join(".claude/projects");
    let claude_5h = scan_recent_files(&claude_proj, cutoff_5h, &[".jsonl"], 2, 200).len();
    let claude_7d = scan_recent_files(&claude_proj, cutoff_7d, &[".jsonl"], 2, 200).len();

    let codex_root = home.join(".codex/sessions");
    let codex_5h = scan_recent_files(&codex_root, cutoff_5h, &[".jsonl", ".json"], 3, 200).len();
    let codex_7d = scan_recent_files(&codex_root, cutoff_7d, &[".jsonl", ".json"], 3, 200).len();
    let codex_rl = extract_codex_jsonl_rate_limits(&codex_root, now_ts);

    let brain_dir = home.join(".gemini/antigravity/brain");
    let gemini_5h = count_antigravity_sessions_since(&brain_dir, cutoff_5h);
    let gemini_7d = count_antigravity_sessions_since(&brain_dir, cutoff_7d);

    let kimi_5h = scan_recent_files(&home.join(".kimi/sessions"), cutoff_5h, &[".jsonl", ".json"], 2, 200).len()
        + scan_recent_files(&home.join(".kimi-code/sessions"), cutoff_5h, &[".jsonl", ".json"], 2, 200).len();
    let kimi_7d = scan_recent_files(&home.join(".kimi/sessions"), cutoff_7d, &[".jsonl", ".json"], 2, 200).len()
        + scan_recent_files(&home.join(".kimi-code/sessions"), cutoff_7d, &[".jsonl", ".json"], 2, 200).len();

    vec![
        build_provider_quota_entry(
            "claude",
            "Claude",
            "warn",
            "com.anthropic.claudefordesktop",
            &[home.join(".claude/quota.json")],
            claude_5h,
            claude_7d,
            None,
        ),
        build_provider_quota_entry(
            "codex",
            "Codex",
            "ok",
            "com.openai.codex",
            &[home.join(".codex/quota.json")],
            codex_5h,
            codex_7d,
            codex_rl,
        ),
        build_provider_quota_entry(
            "gemini",
            "Gemini",
            "accent",
            "com.google.antigravity",
            &[home.join(".gemini/quota.json")],
            gemini_5h,
            gemini_7d,
            None,
        ),
        build_provider_quota_entry(
            "kimi",
            "Kimi",
            "violet",
            "",
            &[home.join(".kimi-code/quota.json"), home.join(".kimi/quota.json")],
            kimi_5h,
            kimi_7d,
            None,
        ),
    ]
}

pub fn dispatch(argv: &[String], env: &HashMap<String, String>) -> (i32, JsonValue) {
    let mut cmd = "status";
    let mut home_override: Option<PathBuf> = None;
    let mut now_override: Option<f64> = None;
    let mut ps_file: Option<PathBuf> = None;

    let mut i = 1usize;
    while i < argv.len() {
        let arg = argv[i].trim();
        match arg {
            "--home-dir" => {
                if let Some(p) = argv.get(i + 1) {
                    home_override = Some(PathBuf::from(p));
                    i += 2;
                    continue;
                }
            }
            "--now-ts" => {
                if let Some(v) = argv.get(i + 1) {
                    if let Ok(ts) = v.parse::<f64>() {
                        now_override = Some(ts);
                    }
                    i += 2;
                    continue;
                }
            }
            "--ps-file" => {
                if let Some(p) = argv.get(i + 1) {
                    ps_file = Some(PathBuf::from(p));
                    i += 2;
                    continue;
                }
            }
            _ if !arg.starts_with('-') && !arg.is_empty() && i == 1 => {
                cmd = arg;
            }
            _ => {}
        }
        i += 1;
    }

    if cmd != "status" {
        return (
            2,
            JsonValue::obj(vec![
                ("ok", JsonValue::Bool(false)),
                ("error", JsonValue::Str(format!("Unknown action: {}", cmd))),
            ]),
        );
    }

    let default_home = home_dir_from_env(env);
    let home = home_override
        .map(|p| expand_tilde(&p.to_string_lossy(), &default_home))
        .unwrap_or(default_home);
    let raw_cfg = load_raw_config_json(env);
    let config = AgentSessionsConfig::from_json(raw_cfg.as_ref());
    let procs = if let Some(ref pf) = ps_file {
        fs::read_to_string(pf)
            .map(|s| parse_ps_entries(&s))
            .unwrap_or_default()
    } else {
        sample_processes()
    };
    let now_ts = now_override.unwrap_or_else(now_unix_secs_f64);

    let snap = build_snapshot_with(&config, &home, &procs, now_ts, env, default_botstudio_runner);
    (0, snap)
}
