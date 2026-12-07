//! Millisecond Zero-TCC GitHub Repo Radar (`github-repo-radar` RepoAtlas v2.0, manifest v2).
//!
//! 1-to-1 contract parity with `extensions-examples/github-repo-radar/repo_radar.py`:
//! - Fast non-TCC BFS local Git checkout discovery across dev roots & external `/Volumes/*`
//! - Zero-subprocess `.git/config` remote URL parser + parallel bounded worker pool for `git status` & `git log`
//! - Concurrent `gh` CLI cloud repository discovery overlapped with local filesystem & Git inspection
//! - RepoAtlas drift classification (`dirty`, `diverged`, `ahead`, `behind`, `synced`, `local-only`, `no-local-copy`)
//! - Context-layer tagging (`Agents`, `Memory`, `Skills`, `MCP`, `Workflow`, `Rules`, `Hooks`, `Other`)
//! - Strictly guarded CLI actions (`auth_status`, `gh_login`, `repo_details`, `open_github`, `open_finder`, `open_terminal`)

use crate::json::JsonValue;
use crate::time_util::{
    clamp_i64, expand_tilde, home_dir_from_env, is_dry_run, load_params_json, load_raw_config_json,
    now_iso8601_local, now_unix_secs, run_cmd_bounded, split_tokens, truncate_chars,
};
use std::collections::{HashMap, HashSet, VecDeque};
use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicUsize, Ordering as AtomicOrdering};
use std::sync::Mutex;
use std::thread;
use std::time::{Duration, Instant};

const GIT_TIMEOUT_MS: u64 = 2000;
const GH_TIMEOUT_MS: u64 = 7000;
const LOCAL_SCAN_BUDGET_MS: u128 = 3500;
const INSPECT_WORKERS: usize = 8;

const TCC_GUARDED_HOME_SUBDIRS: &[&str] = &[
    "desktop",
    "documents",
    "downloads",
    "movies",
    "music",
    "pictures",
];

const AUTO_HOME_DEV_DIRS: &[&str] = &["Projects", "Developer", "Code", "Workspace", "WorkBuddy"];

const SKIP_DIR_NAMES: &[&str] = &[
    "node_modules",
    ".build",
    "deriveddata",
    ".venv",
    "venv",
    "__pycache__",
    "dist",
    "target",
    ".next",
    ".nuxt",
    "pods",
    "carthage",
    ".cache",
    ".turbo",
    ".gradle",
    "vendor",
    "site-packages",
    ".trash",
    "library",
];

const SKIP_DIR_SUFFIXES: &[&str] = &[
    ".app",
    ".framework",
    ".xcarchive",
    ".xcodeproj",
    ".xcworkspace",
    ".bundle",
    ".kext",
    ".dsym",
];

pub const CONTEXT_TAGS_ORDER: &[&str] = &[
    "Agents", "Memory", "Skills", "MCP", "Workflow", "Rules", "Hooks", "Other",
];

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RepoRadarConfig {
    pub gh_accounts: String,
    pub scan_directories: String,
    pub gh_path: String,
    pub max_depth: usize,
    pub max_repos: usize,
}

impl Default for RepoRadarConfig {
    fn default() -> Self {
        Self {
            gh_accounts: String::new(),
            scan_directories: String::new(),
            gh_path: String::new(),
            max_depth: 3,
            max_repos: 40,
        }
    }
}

impl RepoRadarConfig {
    pub fn from_json(raw: Option<&JsonValue>) -> Self {
        let def = Self::default();
        let Some(obj) = raw else {
            return def;
        };
        let clean_str = |key: &str, max_chars: usize| -> String {
            obj.get_str(key)
                .map(|s| truncate_chars(s.trim(), max_chars))
                .unwrap_or_default()
        };
        Self {
            gh_accounts: clean_str("ghAccounts", 256),
            scan_directories: clean_str("scanDirectories", 512),
            gh_path: clean_str("ghPath", 256),
            max_depth: clamp_i64(obj.get_f64("maxDepth"), def.max_depth as i64, 1, 5) as usize,
            max_repos: clamp_i64(obj.get_f64("maxRepos"), def.max_repos as i64, 10, 100) as usize,
        }
    }

    pub fn to_json(&self) -> JsonValue {
        JsonValue::obj(vec![
            ("ghAccounts", JsonValue::Str(self.gh_accounts.clone())),
            (
                "scanDirectories",
                JsonValue::Str(self.scan_directories.clone()),
            ),
            ("ghPath", JsonValue::Str(self.gh_path.clone())),
            ("maxDepth", JsonValue::Number(self.max_depth as f64)),
            ("maxRepos", JsonValue::Number(self.max_repos as f64)),
        ])
    }
}

pub fn is_valid_slug_segment(seg: &str) -> bool {
    if seg.is_empty() || seg.len() > 100 || seg == "." || seg == ".." || seg.contains("..") {
        return false;
    }
    let bytes = seg.as_bytes();
    if !bytes[0].is_ascii_alphanumeric() {
        return false;
    }
    bytes
        .iter()
        .all(|&b| b.is_ascii_alphanumeric() || matches!(b, b'.' | b'_' | b'-'))
}

pub fn validate_repo_slug(raw_slug: Option<&str>) -> Result<String, &'static str> {
    let Some(raw) = raw_slug else {
        return Err("缺少仓库标识（owner/repo）");
    };
    let slug = raw.trim();
    if slug.is_empty() || slug.contains("..") {
        return Err("仓库标识格式非法");
    }
    let Some((owner, repo)) = slug.split_once('/') else {
        return Err("仓库标识格式非法");
    };
    if repo.contains('/') {
        return Err("仓库标识格式非法");
    }
    if !is_valid_slug_segment(owner) || !is_valid_slug_segment(repo) {
        return Err("仓库 owner/repo 名称非法");
    }
    Ok(format!("{}/{}", owner, repo))
}

fn strip_dot_git(s: &str) -> &str {
    if s.len() > 4 && s[s.len() - 4..].eq_ignore_ascii_case(".git") {
        &s[..s.len() - 4]
    } else {
        s
    }
}

pub fn convert_remote_to_github_url(remote_url: &str) -> Option<String> {
    let raw = remote_url.trim();
    if raw.is_empty()
        || raw
            .chars()
            .any(|c| matches!(c, '\n' | '\r' | '\0' | ' ' | '\t'))
    {
        return None;
    }

    // 1. SCP-like SSH: `git@github.com:owner/repo(.git)?/?`
    if raw.len() > 15 && raw[..15].eq_ignore_ascii_case("git@github.com:") {
        let rest = raw[15..].trim_end_matches('/');
        let (owner, repo_raw) = rest.split_once('/')?;
        if repo_raw.contains('/') {
            return None;
        }
        let repo = strip_dot_git(repo_raw);
        if is_valid_slug_segment(owner) && is_valid_slug_segment(repo) {
            return Some(format!("https://github.com/{}/{}", owner, repo));
        }
        return None;
    }

    // 2. ssh:// URL: `ssh://[user@]github.com[:port]/owner/repo(.git)?/?`
    if raw.len() > 6 && raw[..6].eq_ignore_ascii_case("ssh://") {
        let after_scheme = &raw[6..];
        let (authority, path_part) = after_scheme.split_once('/')?;
        let host_port = authority
            .rsplit_once('@')
            .map(|(_, hp)| hp)
            .unwrap_or(authority);
        let host = match host_port.split_once(':') {
            Some((h, port)) => {
                if port.is_empty() || !port.bytes().all(|b| b.is_ascii_digit()) {
                    return None;
                }
                h
            }
            None => host_port,
        };
        if !host.eq_ignore_ascii_case("github.com") {
            return None;
        }
        let clean_path = path_part.trim_end_matches('/');
        let (owner, repo_raw) = clean_path.split_once('/')?;
        if repo_raw.contains('/') {
            return None;
        }
        let repo = strip_dot_git(repo_raw);
        if is_valid_slug_segment(owner) && is_valid_slug_segment(repo) {
            return Some(format!("https://github.com/{}/{}", owner, repo));
        }
        return None;
    }

    // 3. https:// or http://
    let after_scheme = if raw.len() > 8 && raw[..8].eq_ignore_ascii_case("https://") {
        &raw[8..]
    } else if raw.len() > 7 && raw[..7].eq_ignore_ascii_case("http://") {
        &raw[7..]
    } else {
        return None;
    };

    let (authority, path_part) = after_scheme.split_once('/')?;
    let host = authority
        .rsplit_once('@')
        .map(|(_, hp)| hp)
        .unwrap_or(authority)
        .split(':')
        .next()
        .unwrap_or("");
    if !host.eq_ignore_ascii_case("github.com") {
        return None;
    }
    let path_only = path_part.split(&['?', '#'][..]).next().unwrap_or("");
    let segs: Vec<&str> = path_only.split('/').filter(|s| !s.is_empty()).collect();
    if segs.len() < 2 {
        return None;
    }
    let owner = segs[0];
    let repo = strip_dot_git(segs[1]);
    if is_valid_slug_segment(owner) && is_valid_slug_segment(repo) {
        Some(format!("https://github.com/{}/{}", owner, repo))
    } else {
        None
    }
}

pub fn validate_github_url(raw_url: Option<&str>) -> Result<String, &'static str> {
    let Some(raw) = raw_url else {
        return Err("缺少有效的 GitHub URL");
    };
    let url = raw.trim();
    if url.is_empty() || url.len() > 512 {
        return Err("GitHub URL 为空或过长");
    }
    if url
        .chars()
        .any(|c| (c as u32) < 32 || matches!(c, ' ' | '\t' | '\n' | '\r'))
    {
        return Err("GitHub URL 包含非法空白或控制字符");
    }
    if !url.starts_with("https://") {
        return Err("仅允许 https://github.com/ 链接");
    }
    if url.contains('?') || url.contains('#') {
        return Err("不允许附加未知查询参数或片段");
    }
    let after_scheme = &url["https://".len()..];
    let Some((netloc, path_part)) = after_scheme.split_once('/') else {
        return Err("仅允许标准 github.com 域名");
    };
    if netloc != "github.com" {
        return Err("仅允许标准 github.com 域名");
    }
    let parts: Vec<&str> = path_part.split('/').filter(|s| !s.is_empty()).collect();
    if parts.len() < 2 {
        return Err("GitHub URL 必须包含 owner/repo");
    }
    if !is_valid_slug_segment(parts[0]) || !is_valid_slug_segment(parts[1]) {
        return Err("GitHub owner/repo 格式非法");
    }
    for &extra in &parts[2..] {
        if extra == "."
            || extra == ".."
            || extra.is_empty()
            || !extra
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'.' | b'_' | b'-'))
        {
            return Err("GitHub 路径段包含非法字符");
        }
    }
    Ok(format!("https://github.com/{}", parts.join("/")))
}

pub fn validate_existing_dir(raw_path: Option<&str>, home: &Path) -> Result<String, &'static str> {
    let Some(raw) = raw_path else {
        return Err("缺少目录路径");
    };
    let cleaned = raw.trim();
    if cleaned.is_empty() || cleaned.contains('\0') || cleaned.len() > 1024 {
        return Err("目录路径格式非法");
    }
    let expanded = expand_tilde(cleaned, home);
    let Ok(resolved) = fs::canonicalize(&expanded) else {
        return Err("目标目录不存在或无法访问");
    };
    if !resolved.is_dir() {
        return Err("目标路径不是目录");
    }
    Ok(resolved.to_string_lossy().into_owned())
}

fn is_executable_file(path: &Path) -> bool {
    if let Ok(meta) = fs::metadata(path) {
        meta.is_file() && (meta.permissions().mode() & 0o111 != 0)
    } else {
        false
    }
}

pub fn find_gh_binary(
    config: &RepoRadarConfig,
    home: &Path,
    env: &HashMap<String, String>,
) -> Option<String> {
    if !config.gh_path.is_empty() {
        let cand = expand_tilde(&config.gh_path, home);
        if is_executable_file(&cand) {
            return Some(cand.to_string_lossy().into_owned());
        }
    }

    if let Some(path_var) = env
        .get("PATH")
        .cloned()
        .or_else(|| std::env::var("PATH").ok())
    {
        for dir in path_var.split(':') {
            if dir.is_empty() {
                continue;
            }
            let cand = Path::new(dir).join("gh");
            if is_executable_file(&cand) {
                return Some(cand.to_string_lossy().into_owned());
            }
        }
    }

    let mut candidates = vec![
        home.join(".local/bin/gh"),
        PathBuf::from("/opt/homebrew/bin/gh"),
        PathBuf::from("/usr/local/bin/gh"),
        PathBuf::from("/usr/bin/gh"),
    ];
    if let Some(user) = env.get("USER").map(|s| s.trim()) {
        if is_valid_slug_segment(user) {
            candidates.push(PathBuf::from("/Users").join(user).join(".local/bin/gh"));
        }
    }
    for cand in candidates {
        if is_executable_file(&cand) {
            return Some(cand.to_string_lossy().into_owned());
        }
    }
    None
}

pub fn parse_gh_auth_status_output(text: &str) -> (bool, Vec<String>) {
    let needle = "Logged in to github.com account ";
    let mut accounts: Vec<String> = Vec::new();
    let mut seen: HashSet<String> = HashSet::new();

    let mut from = 0usize;
    while let Some(rel) = text[from..].find(needle) {
        let start = from + rel + needle.len();
        let rest = &text[start..];
        let acct: String = rest
            .chars()
            .take(39)
            .take_while(|&c| c.is_ascii_alphanumeric() || c == '-')
            .collect();
        if !acct.is_empty() && acct.as_bytes()[0].is_ascii_alphanumeric() {
            let low = acct.to_lowercase();
            if seen.insert(low) {
                accounts.push(acct);
            }
        }
        from = start;
    }
    (!accounts.is_empty(), accounts)
}

#[derive(Clone, Debug)]
pub struct GhAuthInfo {
    pub installed: bool,
    pub gh_path: String,
    pub authenticated: bool,
    pub accounts: Vec<String>,
    pub error: String,
}

impl GhAuthInfo {
    pub fn to_json(&self) -> JsonValue {
        JsonValue::obj(vec![
            ("installed", JsonValue::Bool(self.installed)),
            ("ghPath", JsonValue::Str(self.gh_path.clone())),
            ("authenticated", JsonValue::Bool(self.authenticated)),
            (
                "accounts",
                JsonValue::Array(
                    self.accounts
                        .iter()
                        .map(|a| JsonValue::Str(a.clone()))
                        .collect(),
                ),
            ),
            ("error", JsonValue::Str(self.error.clone())),
        ])
    }
}

pub fn check_gh_auth(gh_bin: Option<&str>) -> GhAuthInfo {
    let Some(bin) = gh_bin else {
        return GhAuthInfo {
            installed: false,
            gh_path: String::new(),
            authenticated: false,
            accounts: Vec::new(),
            error: "未在本机找到 GitHub CLI（gh），可运行 brew install gh 后再登录".to_string(),
        };
    };
    match run_cmd_bounded(bin, &["auth", "status"], Duration::from_millis(4000)) {
        Ok(res) => {
            let combined = format!("{}\n{}", res.stdout, res.stderr);
            let (mut authenticated, accounts) = parse_gh_auth_status_output(&combined);
            if res.code == 0 && !authenticated {
                authenticated = true;
            }
            let error = if authenticated {
                String::new()
            } else {
                "gh CLI 尚未登录 GitHub 账号".to_string()
            };
            GhAuthInfo {
                installed: true,
                gh_path: bin.to_string(),
                authenticated,
                accounts,
                error,
            }
        }
        Err(e) => GhAuthInfo {
            installed: true,
            gh_path: bin.to_string(),
            authenticated: false,
            accounts: Vec::new(),
            error: format!("检测 gh 登录状态超时或失败：{}", e),
        },
    }
}

/// Parses ISO-8601 UTC/offset timestamps (`2026-12-06T12:34:56Z` or `+08:00`) into Unix epoch seconds.
pub fn parse_iso_epoch(raw_iso: &str) -> i64 {
    let s = raw_iso.trim();
    if s.len() < 19 {
        return 0;
    }
    let bytes = s.as_bytes();
    if bytes[4] != b'-' || bytes[7] != b'-' || !matches!(bytes[10], b'T' | b' ' | b't') {
        return 0;
    }
    let Ok(year) = s[0..4].parse::<i64>() else {
        return 0;
    };
    let Ok(month) = s[5..7].parse::<u32>() else {
        return 0;
    };
    let Ok(day) = s[8..10].parse::<u32>() else {
        return 0;
    };
    let Ok(hour) = s[11..13].parse::<i64>() else {
        return 0;
    };
    let Ok(min) = s[14..16].parse::<i64>() else {
        return 0;
    };
    let Ok(sec) = s[17..19].parse::<i64>() else {
        return 0;
    };
    if !(1..=12).contains(&month) || !(1..=31).contains(&day) {
        return 0;
    }

    // Howard Hinnant civil-from-days inverse (`days_from_civil`)
    let y = year - if month <= 2 { 1 } else { 0 };
    let era = if y >= 0 { y } else { y - 399 } / 400;
    let yoe = (y - era * 400) as u32;
    let mp = if month > 2 { month - 3 } else { month + 9 };
    let doy = (153 * mp + 2) / 5 + day - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    let days = era * 146097 + (doe as i64) - 719468;
    let mut epoch = days * 86400 + hour * 3600 + min * 60 + sec;

    // Optional fractional seconds + timezone offset
    let tail = &s[19..];
    if let Some(pos) = tail.rfind(['+', '-']) {
        let tz = &tail[pos..];
        if tz.len() >= 6 {
            let sign: i64 = if tz.starts_with('+') { 1 } else { -1 };
            let off_h = tz[1..3].parse::<i64>().unwrap_or(0);
            let off_m = tz[4..6].parse::<i64>().unwrap_or(0);
            epoch -= sign * (off_h * 3600 + off_m * 60);
        }
    }
    epoch.max(0)
}

pub fn format_relative_time(epoch: i64, now_epoch: i64) -> String {
    if epoch <= 0 {
        return "暂无记录".to_string();
    }
    let delta = (now_epoch - epoch).max(0);
    if delta < 60 {
        "刚刚".to_string()
    } else if delta < 3600 {
        format!("{}m 前", delta / 60)
    } else if delta < 86400 {
        format!("{}h 前", delta / 3600)
    } else if delta < 86400 * 30 {
        format!("{}d 前", delta / 86400)
    } else if delta < 86400 * 365 {
        format!("{}mo 前", delta / (86400 * 30))
    } else {
        format!("{}y 前", delta / (86400 * 365))
    }
}

#[derive(Clone, Debug)]
pub struct RemoteRepo {
    pub name: String,
    pub name_with_owner: String,
    pub owner: String,
    pub description: String,
    pub github_url: String,
    pub is_private: bool,
    pub language: String,
    pub stars: i64,
    pub updated_at: String,
    pub updated_epoch: i64,
    pub updated_relative: String,
    pub default_branch: String,
    pub is_archived: bool,
    pub is_fork: bool,
    pub topics: Vec<String>,
}

fn parse_remote_repo_entries(arr: &[JsonValue], now_epoch: i64, seen: &mut HashSet<String>, out: &mut Vec<RemoteRepo>) {
    for entry in arr {
        let full_slug = entry.get_str("nameWithOwner").unwrap_or("").trim().to_string();
        let name = entry.get_str("name").unwrap_or("").trim().to_string();
        if full_slug.is_empty() || name.is_empty() {
            continue;
        }
        let key = full_slug.to_lowercase();
        if !seen.insert(key) {
            continue;
        }
        let language = entry
            .get("primaryLanguage")
            .and_then(|o| o.get_str("name"))
            .unwrap_or("")
            .trim()
            .to_string();
        let default_branch = entry
            .get("defaultBranchRef")
            .and_then(|o| o.get_str("name"))
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .unwrap_or("main")
            .to_string();

        let mut topics = Vec::new();
        if let Some(t_arr) = entry.get("repositoryTopics").and_then(JsonValue::as_array) {
            for t in t_arr {
                if let Some(n) = t.get_str("name").map(str::trim).filter(|s| !s.is_empty()) {
                    topics.push(n.to_string());
                } else if let Some(s) = t.as_str().map(str::trim).filter(|s| !s.is_empty()) {
                    topics.push(s.to_string());
                }
                if topics.len() >= 8 {
                    break;
                }
            }
        }

        let updated_at = entry.get_str("updatedAt").unwrap_or("").trim().to_string();
        let updated_epoch = parse_iso_epoch(&updated_at);
        let fallback_url = format!("https://github.com/{}", full_slug);
        let raw_url = entry.get_str("url").unwrap_or(&fallback_url);
        let github_url = validate_github_url(Some(raw_url)).unwrap_or(fallback_url);
        let owner = full_slug.split('/').next().unwrap_or("").to_string();
        let description = truncate_chars(entry.get_str("description").unwrap_or("").trim(), 220);

        out.push(RemoteRepo {
            name,
            name_with_owner: full_slug,
            owner,
            description,
            github_url,
            is_private: entry.get_bool("isPrivate").unwrap_or(false),
            language,
            stars: entry.get_f64("stargazerCount").map(|v| v as i64).unwrap_or(0),
            updated_at,
            updated_epoch,
            updated_relative: format_relative_time(updated_epoch, now_epoch),
            default_branch,
            is_archived: entry.get_bool("isArchived").unwrap_or(false),
            is_fork: entry.get_bool("isFork").unwrap_or(false),
            topics,
        });
    }
}

pub fn fetch_remote_repos(
    gh_bin: Option<&str>,
    accounts: &[String],
    max_repos: usize,
    now_epoch: i64,
) -> (Vec<RemoteRepo>, String) {
    let Some(bin) = gh_bin else {
        return (Vec::new(), "未找到 gh CLI".to_string());
    };
    let fields = "name,nameWithOwner,description,url,isPrivate,primaryLanguage,stargazerCount,updatedAt,defaultBranchRef,isArchived,isFork,repositoryTopics";
    let valid_accounts: Vec<&str> = accounts
        .iter()
        .map(String::as_str)
        .filter(|a| is_valid_slug_segment(a))
        .collect();
    let targets: Vec<Option<&str>> = if valid_accounts.is_empty() {
        vec![None]
    } else {
        valid_accounts.into_iter().map(Some).collect()
    };
    let limit_str = max_repos.clamp(10, 100).to_string();

    let mut repos: Vec<RemoteRepo> = Vec::new();
    let mut seen_slugs: HashSet<String> = HashSet::new();
    let mut first_err = String::new();

    for acct in targets {
        let mut args = vec!["repo", "list"];
        if let Some(a) = acct {
            args.push(a);
        }
        args.extend_from_slice(&["--limit", &limit_str, "--json", fields]);
        match run_cmd_bounded(bin, &args, Duration::from_millis(GH_TIMEOUT_MS)) {
            Ok(res) if res.code == 0 => {
                match JsonValue::parse(&res.stdout) {
                    Ok(JsonValue::Array(arr)) => {
                        parse_remote_repo_entries(&arr, now_epoch, &mut seen_slugs, &mut repos);
                    }
                    _ => {
                        if first_err.is_empty() {
                            first_err = "gh repo list JSON 解析失败".to_string();
                        }
                    }
                }
            }
            Ok(res) => {
                if first_err.is_empty() {
                    let msg = if !res.stderr.trim().is_empty() {
                        res.stderr.trim()
                    } else {
                        res.stdout.trim()
                    };
                    first_err = msg
                        .lines()
                        .next()
                        .filter(|s| !s.is_empty())
                        .unwrap_or("gh repo list 返回非零")
                        .to_string();
                }
            }
            Err(e) => {
                if first_err.is_empty() {
                    first_err = format!("调用 gh 失败：{}", e);
                }
            }
        }
    }

    let err_out = if repos.is_empty() {
        first_err
    } else {
        String::new()
    };
    (repos, err_out)
}

#[derive(Clone, Debug)]
pub struct GitStatusSummary {
    pub branch: String,
    pub upstream: String,
    pub ahead: i64,
    pub behind: i64,
    pub staged: usize,
    pub modified: usize,
    pub untracked: usize,
    pub dirty_count: usize,
    pub is_dirty: bool,
}

fn extract_number_after_word(meta: &str, word: &str) -> i64 {
    let bytes = meta.as_bytes();
    let mut from = 0usize;
    while let Some(rel) = meta[from..].find(word) {
        let idx = from + rel;
        let left_ok = idx == 0 || !bytes[idx - 1].is_ascii_alphanumeric();
        let after = &meta[idx + word.len()..];
        if left_ok {
            let trimmed = after.trim_start();
            if trimmed.len() < after.len() {
                let digits: String = trimmed.chars().take_while(|c| c.is_ascii_digit()).collect();
                if let Ok(n) = digits.parse::<i64>() {
                    return n;
                }
            }
        }
        from = idx + 1;
    }
    0
}

pub fn parse_git_status_porcelain(output: &str) -> GitStatusSummary {
    let mut branch = "HEAD".to_string();
    let mut upstream = String::new();
    let mut ahead = 0i64;
    let mut behind = 0i64;
    let mut staged = 0usize;
    let mut modified = 0usize;
    let mut untracked = 0usize;

    for (idx, line) in output.lines().enumerate() {
        if idx == 0 && line.starts_with("## ") {
            let header = line[3..].trim();
            if let Some(rest) = header.strip_prefix("No commits yet on ") {
                let b = rest.trim();
                branch = if b.is_empty() { "HEAD" } else { b }.to_string();
            } else if let Some(rest) = header.strip_prefix("Initial commit on ") {
                let b = rest.trim();
                branch = if b.is_empty() { "HEAD" } else { b }.to_string();
            } else if header.starts_with("HEAD (no branch)") {
                branch = "HEAD (detached)".to_string();
            } else {
                let (core, meta) = match header.find(" [") {
                    Some(b_idx) if header.ends_with(']') => {
                        (&header[..b_idx], &header[b_idx + 2..header.len() - 1])
                    }
                    _ => (header, ""),
                };
                if let Some((b_part, u_part)) = core.split_once("...") {
                    let b = b_part.trim();
                    branch = if b.is_empty() { "HEAD" } else { b }.to_string();
                    upstream = u_part.trim().to_string();
                } else {
                    let b = core.trim();
                    branch = if b.is_empty() { "HEAD" } else { b }.to_string();
                }
                if !meta.is_empty() {
                    ahead = extract_number_after_word(meta, "ahead");
                    behind = extract_number_after_word(meta, "behind");
                }
            }
            continue;
        }

        let bytes = line.as_bytes();
        if bytes.len() < 2 {
            continue;
        }
        let x = bytes[0];
        let y = bytes[1];
        if x == b'?' && y == b'?' {
            untracked += 1;
        } else {
            if x != b' ' && x != b'?' {
                staged += 1;
            }
            if y != b' ' && y != b'?' {
                modified += 1;
            }
        }
    }

    let dirty_count = staged + modified + untracked;
    GitStatusSummary {
        branch,
        upstream,
        ahead,
        behind,
        staged,
        modified,
        untracked,
        dirty_count,
        is_dirty: dirty_count > 0,
    }
}

pub fn shorten_display_path(path_str: &str, home: &Path) -> String {
    let home_str = home.to_string_lossy();
    let home_clean = home_str.trim_end_matches('/');
    if path_str == home_clean {
        return "~".to_string();
    }
    if !home_clean.is_empty() && path_str.starts_with(home_clean) {
        let rest = &path_str[home_clean.len()..];
        if rest.starts_with('/') {
            return format!("~{}", rest);
        }
    }
    path_str.to_string()
}

/// Fast zero-subprocess `.git/config` parser for `[remote "origin"] url = ...`.
fn read_origin_url_from_git_config(repo_path: &Path) -> Option<String> {
    let dot_git = repo_path.join(".git");
    let config_path = if dot_git.is_dir() {
        dot_git.join("config")
    } else if dot_git.is_file() {
        // Git worktree or submodule `.git` file: `gitdir: <path>`
        let text = fs::read_to_string(&dot_git).ok()?;
        let line = text.lines().next()?.trim();
        let raw_dir = line.strip_prefix("gitdir:")?.trim();
        let git_dir = if Path::new(raw_dir).is_absolute() {
            PathBuf::from(raw_dir)
        } else {
            repo_path.join(raw_dir)
        };
        let commondir_file = git_dir.join("commondir");
        if let Ok(common_rel) = fs::read_to_string(&commondir_file) {
            git_dir.join(common_rel.trim()).join("config")
        } else {
            git_dir.join("config")
        }
    } else {
        return None;
    };

    let content = fs::read_to_string(&config_path).ok()?;
    // If URL rewrite rules exist, defer to `git remote get-url origin` for exact fidelity.
    if content.to_ascii_lowercase().contains("insteadof") {
        return None;
    }

    let mut in_origin = false;
    for raw_line in content.lines() {
        let line = raw_line.trim();
        if line.is_empty() || line.starts_with('#') || line.starts_with(';') {
            continue;
        }
        if line.starts_with('[') && line.ends_with(']') {
            let inner = line[1..line.len() - 1].trim();
            in_origin = inner.eq_ignore_ascii_case("remote \"origin\"");
            continue;
        }
        if in_origin {
            if let Some((k, v)) = line.split_once('=') {
                if k.trim().eq_ignore_ascii_case("url") {
                    let val = v.trim().trim_matches('"').trim();
                    if !val.is_empty() {
                        return Some(val.to_string());
                    }
                }
            }
        }
    }
    None
}

pub fn detect_local_context_markers(repo_path: &Path) -> Vec<String> {
    let mut hits: HashSet<&'static str> = HashSet::new();
    if let Ok(rd) = fs::read_dir(repo_path) {
        for entry in rd.flatten() {
            let low = entry.file_name().to_string_lossy().to_lowercase();
            match low.as_str() {
                "agents.md" | "claude.md" | ".agents" => {
                    hits.insert("Agents");
                }
                "memory" | ".memory" | "memory.md" => {
                    hits.insert("Memory");
                }
                "skills" | "skill.md" => {
                    hits.insert("Skills");
                }
                ".mcp.json" | "mcp" | "mcp.json" => {
                    hits.insert("MCP");
                }
                "hooks" | ".husky" => {
                    hits.insert("Hooks");
                }
                ".cursorrules" | ".cursor" | "rules" => {
                    hits.insert("Rules");
                }
                _ => {}
            }
        }
    }
    if repo_path.join(".github/workflows").is_dir() {
        hits.insert("Workflow");
    }
    if repo_path.join(".agents/skills").is_dir() {
        hits.insert("Skills");
    }
    let mut sorted: Vec<String> = hits.into_iter().map(String::from).collect();
    sorted.sort();
    sorted
}

pub fn classify_context_tags(
    name: &str,
    description: &str,
    topics: &[String],
    local_markers: &[String],
) -> Vec<String> {
    let mut tags: HashSet<&str> = HashSet::new();
    for m in local_markers {
        tags.insert(m.as_str());
    }
    let blob = format!("{} {} {}", name, description, topics.join(" ")).to_lowercase();

    if ["agent", "copilot", "assistant", "bot", "codex", "claude", "swarm"]
        .iter()
        .any(|k| blob.contains(k))
    {
        tags.insert("Agents");
    }
    if ["memory", "recall", "rag", "context", "atlas", "knowledge"]
        .iter()
        .any(|k| blob.contains(k))
    {
        tags.insert("Memory");
    }
    if ["skill", "prompt", "playbook"]
        .iter()
        .any(|k| blob.contains(k))
    {
        tags.insert("Skills");
    }
    if blob.contains("mcp") || blob.contains("model context protocol") {
        tags.insert("MCP");
    }
    if ["workflow", "action", "pipeline", "automation", "ci"]
        .iter()
        .any(|k| blob.contains(k))
    {
        tags.insert("Workflow");
    }
    if ["rule", "policy", "lint", "guard", "spec"]
        .iter()
        .any(|k| blob.contains(k))
    {
        tags.insert("Rules");
    }
    if blob.contains("hook") {
        tags.insert("Hooks");
    }

    let ordered: Vec<String> = CONTEXT_TAGS_ORDER
        .iter()
        .copied()
        .filter(|&t| tags.contains(t))
        .map(String::from)
        .collect();
    if ordered.is_empty() {
        vec!["Other".to_string()]
    } else {
        ordered
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct DriftInfo {
    pub status: &'static str,
    pub label: String,
    pub tone: &'static str,
    pub needs_attention: bool,
}

pub fn compute_drift_status(local_info: Option<&LocalRepo>, has_remote: bool) -> DriftInfo {
    let Some(loc) = local_info else {
        return DriftInfo {
            status: "no-local-copy",
            label: "仅云端".to_string(),
            tone: "neutral",
            needs_attention: false,
        };
    };
    if loc.dirty_count > 0 {
        return DriftInfo {
            status: "dirty",
            label: format!("{} 未提交", loc.dirty_count),
            tone: "warn",
            needs_attention: true,
        };
    }
    if loc.ahead > 0 && loc.behind > 0 {
        return DriftInfo {
            status: "diverged",
            label: format!("分叉 ↑{}/↓{}", loc.ahead, loc.behind),
            tone: "warn",
            needs_attention: true,
        };
    }
    if loc.ahead > 0 {
        return DriftInfo {
            status: "ahead",
            label: format!("领先 ↑{}", loc.ahead),
            tone: "info",
            needs_attention: true,
        };
    }
    if loc.behind > 0 {
        return DriftInfo {
            status: "behind",
            label: format!("落后 ↓{}", loc.behind),
            tone: "info",
            needs_attention: true,
        };
    }
    if loc.github_url.is_none() && !has_remote {
        return DriftInfo {
            status: "local-only",
            label: "本地仓库".to_string(),
            tone: "neutral",
            needs_attention: false,
        };
    }
    DriftInfo {
        status: "synced",
        label: "已同步".to_string(),
        tone: "ok",
        needs_attention: false,
    }
}

#[derive(Clone, Debug)]
pub struct LocalRepo {
    pub name: String,
    pub path: String,
    pub display_path: String,
    pub branch: String,
    pub upstream: String,
    pub ahead: i64,
    pub behind: i64,
    pub staged: usize,
    pub modified: usize,
    pub untracked: usize,
    pub dirty_count: usize,
    pub is_dirty: bool,
    pub remote_origin: String,
    pub github_url: Option<String>,
    pub github_slug: String,
    pub last_commit_epoch: i64,
    pub last_commit_subject: String,
    pub last_commit_relative: String,
    pub local_markers: Vec<String>,
}

pub fn inspect_git_repo(repo_path: &Path, home: &Path, now_epoch: i64) -> LocalRepo {
    let path_str = repo_path.to_string_lossy().into_owned();
    let status_info = match run_cmd_bounded(
        "git",
        &[
            "--no-optional-locks",
            "-C",
            &path_str,
            "status",
            "--porcelain=v1",
            "-b",
        ],
        Duration::from_millis(GIT_TIMEOUT_MS),
    ) {
        Ok(res) if res.code == 0 => parse_git_status_porcelain(&res.stdout),
        _ => parse_git_status_porcelain(""),
    };

    let remote_raw = match read_origin_url_from_git_config(repo_path) {
        Some(url) => url,
        None => run_cmd_bounded(
            "git",
            &["--no-optional-locks", "-C", &path_str, "remote", "get-url", "origin"],
            Duration::from_millis(GIT_TIMEOUT_MS),
        )
        .ok()
        .filter(|r| r.code == 0)
        .map(|r| r.stdout.trim().to_string())
        .unwrap_or_default(),
    };
    let github_url = convert_remote_to_github_url(&remote_raw);

    let mut commit_epoch = 0i64;
    let mut commit_subject = String::new();
    if let Ok(lg_res) = run_cmd_bounded(
        "git",
        &["--no-optional-locks", "-C", &path_str, "log", "-1", "--format=%ct|%s"],
        Duration::from_millis(GIT_TIMEOUT_MS),
    ) {
        if lg_res.code == 0 {
            if let Some(first_line) = lg_res.stdout.trim().lines().next() {
                if let Some((ep_part, subj_part)) = first_line.split_once('|') {
                    if let Ok(ep) = ep_part.trim().parse::<i64>() {
                        commit_epoch = ep;
                    }
                    commit_subject = truncate_chars(subj_part.trim(), 140);
                }
            }
        }
    }

    let github_slug = github_url
        .as_deref()
        .and_then(|u| u.strip_prefix("https://github.com/"))
        .map(String::from)
        .unwrap_or_default();

    let name = repo_path
        .file_name()
        .and_then(|s| s.to_str())
        .unwrap_or(&path_str)
        .to_string();

    LocalRepo {
        name,
        display_path: shorten_display_path(&path_str, home),
        path: path_str,
        branch: status_info.branch,
        upstream: status_info.upstream,
        ahead: status_info.ahead,
        behind: status_info.behind,
        staged: status_info.staged,
        modified: status_info.modified,
        untracked: status_info.untracked,
        dirty_count: status_info.dirty_count,
        is_dirty: status_info.is_dirty,
        remote_origin: remote_raw,
        github_url,
        github_slug,
        last_commit_epoch: commit_epoch,
        last_commit_subject: commit_subject,
        last_commit_relative: format_relative_time(commit_epoch, now_epoch),
        local_markers: detect_local_context_markers(repo_path),
    }
}

fn is_guarded_tcc_dir(candidate: &Path, home_dir: &Path) -> bool {
    let Ok(rel) = candidate.strip_prefix(home_dir) else {
        return false;
    };
    if let Some(first) = rel.components().next() {
        let low = first.as_os_str().to_string_lossy().to_lowercase();
        TCC_GUARDED_HOME_SUBDIRS.contains(&low.as_str())
    } else {
        false
    }
}

fn should_skip_subdir(name: &str) -> bool {
    let low = name.to_lowercase();
    if SKIP_DIR_NAMES.contains(&low.as_str()) {
        return true;
    }
    if low.starts_with('.') && low != ".git" {
        return true;
    }
    SKIP_DIR_SUFFIXES.iter().any(|sfx| low.ends_with(sfx))
}

pub fn resolve_local_scan_roots(
    config: &RepoRadarConfig,
    home_dir: &Path,
    volumes_dir: Option<&Path>,
) -> Vec<(PathBuf, bool)> {
    let home = fs::canonicalize(home_dir).unwrap_or_else(|_| home_dir.to_path_buf());
    let raw_tokens = split_tokens(&config.scan_directories);
    let mut roots: Vec<(PathBuf, bool)> = Vec::new();
    let mut seen: HashSet<PathBuf> = HashSet::new();

    let mut add_root = |candidate: PathBuf, explicit_tcc: bool| {
        let Ok(sym_meta) = fs::symlink_metadata(&candidate) else {
            return;
        };
        if sym_meta.file_type().is_symlink() || !sym_meta.file_type().is_dir() {
            return;
        }
        let Ok(resolved) = fs::canonicalize(&candidate) else {
            return;
        };
        if !explicit_tcc && is_guarded_tcc_dir(&resolved, &home) {
            return;
        }
        if seen.insert(resolved.clone()) {
            roots.push((resolved, explicit_tcc));
        }
    };

    if !raw_tokens.is_empty() {
        for token in raw_tokens {
            let expanded = expand_tilde(&token, &home);
            let explicit = fs::canonicalize(&expanded)
                .map(|r| is_guarded_tcc_dir(&r, &home))
                .unwrap_or(false);
            add_root(expanded, explicit);
        }
    } else {
        for &name in AUTO_HOME_DEV_DIRS {
            add_root(home.join(name), false);
        }
        if let Some(vols) = volumes_dir {
            if vols.is_dir() {
                if let Ok(rd) = fs::read_dir(vols) {
                    let mut vol_entries: Vec<_> = rd.flatten().collect();
                    vol_entries.sort_by_key(|e| e.file_name().to_string_lossy().to_lowercase());
                    for vol in vol_entries {
                        let vname = vol.file_name();
                        let vname_str = vname.to_string_lossy();
                        if vname_str.starts_with('.') {
                            continue;
                        }
                        if let Ok(ft) = vol.file_type() {
                            if ft.is_symlink() || !ft.is_dir() {
                                continue;
                            }
                        }
                        let vpath = vol.path();
                        for sub in ["Builds", "Projects", "Developer", "Code"] {
                            add_root(vpath.join(sub), false);
                        }
                    }
                }
            }
        }
    }
    roots
}

pub struct LocalScanResult {
    pub local_repos: Vec<LocalRepo>,
    pub active_dirs: Vec<String>,
    pub budget_hit: bool,
}

pub fn scan_local_repositories(
    config: &RepoRadarConfig,
    home_dir: &Path,
    volumes_dir: Option<&Path>,
    now_epoch: i64,
) -> LocalScanResult {
    let started = Instant::now();
    let home = fs::canonicalize(home_dir).unwrap_or_else(|_| home_dir.to_path_buf());
    let max_depth = config.max_depth;
    let inspect_cap = (config.max_repos * 2).max(90);
    let roots = resolve_local_scan_roots(config, &home, volumes_dir);

    let mut active_dirs: Vec<String> = Vec::new();
    let mut discovered_paths: Vec<PathBuf> = Vec::new();
    let mut seen_repos: HashSet<PathBuf> = HashSet::new();
    let mut budget_hit = false;

    for (root, explicit_tcc) in roots {
        active_dirs.push(shorten_display_path(&root.to_string_lossy(), &home));
        let mut queue: VecDeque<(PathBuf, usize)> = VecDeque::new();
        queue.push_back((root, 0));

        while let Some((current, depth)) = queue.pop_front() {
            if started.elapsed().as_millis() > LOCAL_SCAN_BUDGET_MS
                || discovered_paths.len() >= inspect_cap
            {
                budget_hit = true;
                break;
            }
            if let Ok(sm) = fs::symlink_metadata(&current) {
                if sm.file_type().is_symlink() {
                    continue;
                }
            }
            if current.join(".git").exists() {
                if seen_repos.insert(current.clone()) {
                    discovered_paths.push(current);
                }
                continue;
            }
            if depth >= max_depth {
                continue;
            }
            let Ok(rd) = fs::read_dir(&current) else {
                continue;
            };
            let mut entries: Vec<_> = rd.flatten().collect();
            entries.sort_by_key(|e| e.file_name().to_string_lossy().to_lowercase());
            for entry in entries {
                let Ok(ft) = entry.file_type() else {
                    continue;
                };
                if ft.is_symlink() || !ft.is_dir() {
                    continue;
                }
                let name = entry.file_name();
                let name_str = name.to_string_lossy();
                if should_skip_subdir(&name_str) {
                    continue;
                }
                let child = entry.path();
                if !explicit_tcc && is_guarded_tcc_dir(&child, &home) {
                    continue;
                }
                queue.push_back((child, depth + 1));
            }
        }
    }

    // Parallel bounded worker pool for local Git repository inspection
    let total_paths = discovered_paths.len();
    let mut slots: Vec<Option<LocalRepo>> = vec![None; total_paths];
    if total_paths > 0 {
        let next_idx = AtomicUsize::new(0);
        let slots_mtx = Mutex::new(&mut slots);
        let worker_count = INSPECT_WORKERS.min(total_paths);

        thread::scope(|s| {
            for _ in 0..worker_count {
                s.spawn(|| loop {
                    if started.elapsed().as_millis() > LOCAL_SCAN_BUDGET_MS + 1500 {
                        break;
                    }
                    let idx = next_idx.fetch_add(1, AtomicOrdering::Relaxed);
                    if idx >= total_paths {
                        break;
                    }
                    let repo = inspect_git_repo(&discovered_paths[idx], &home, now_epoch);
                    if let Ok(mut guard) = slots_mtx.lock() {
                        guard[idx] = Some(repo);
                    }
                });
            }
        });
    }

    let local_repos: Vec<LocalRepo> = slots.into_iter().flatten().collect();
    if local_repos.len() < total_paths {
        budget_hit = true;
    }

    LocalScanResult {
        local_repos,
        active_dirs,
        budget_hit,
    }
}

#[derive(Clone, Debug)]
pub struct MergedRepo {
    pub id: String,
    pub name: String,
    pub name_low: String,
    pub name_with_owner: String,
    pub owner: String,
    pub description: String,
    pub github_url: Option<String>,
    pub is_private: bool,
    pub is_archived: bool,
    pub is_fork: bool,
    pub language: String,
    pub stars: i64,
    pub topics: Vec<String>,
    pub context_tags: Vec<String>,
    pub has_remote: bool,
    pub has_local_copy: bool,
    pub local_path: Option<String>,
    pub display_path: Option<String>,
    pub branch: String,
    pub ahead: i64,
    pub behind: i64,
    pub dirty_count: usize,
    pub is_dirty: bool,
    pub drift_status: &'static str,
    pub drift_label: String,
    pub drift_tone: &'static str,
    pub needs_attention: bool,
    pub last_commit_subject: String,
    pub updated_relative: String,
    pub sort_epoch: i64,
}

impl MergedRepo {
    pub fn to_json(&self) -> JsonValue {
        JsonValue::obj(vec![
            ("id", JsonValue::Str(self.id.clone())),
            ("name", JsonValue::Str(self.name.clone())),
            ("nameWithOwner", JsonValue::Str(self.name_with_owner.clone())),
            ("owner", JsonValue::Str(self.owner.clone())),
            ("description", JsonValue::Str(self.description.clone())),
            (
                "githubUrl",
                match &self.github_url {
                    Some(u) => JsonValue::Str(u.clone()),
                    None => JsonValue::Null,
                },
            ),
            ("isPrivate", JsonValue::Bool(self.is_private)),
            ("isArchived", JsonValue::Bool(self.is_archived)),
            ("isFork", JsonValue::Bool(self.is_fork)),
            ("language", JsonValue::Str(self.language.clone())),
            ("stars", JsonValue::Number(self.stars as f64)),
            (
                "topics",
                JsonValue::Array(
                    self.topics
                        .iter()
                        .map(|t| JsonValue::Str(t.clone()))
                        .collect(),
                ),
            ),
            (
                "contextTags",
                JsonValue::Array(
                    self.context_tags
                        .iter()
                        .map(|t| JsonValue::Str(t.clone()))
                        .collect(),
                ),
            ),
            ("hasRemote", JsonValue::Bool(self.has_remote)),
            ("hasLocalCopy", JsonValue::Bool(self.has_local_copy)),
            (
                "localPath",
                match &self.local_path {
                    Some(p) => JsonValue::Str(p.clone()),
                    None => JsonValue::Null,
                },
            ),
            (
                "displayPath",
                match &self.display_path {
                    Some(p) => JsonValue::Str(p.clone()),
                    None => JsonValue::Null,
                },
            ),
            ("branch", JsonValue::Str(self.branch.clone())),
            ("ahead", JsonValue::Number(self.ahead as f64)),
            ("behind", JsonValue::Number(self.behind as f64)),
            ("dirtyCount", JsonValue::Number(self.dirty_count as f64)),
            ("isDirty", JsonValue::Bool(self.is_dirty)),
            ("driftStatus", JsonValue::Str(self.drift_status.to_string())),
            ("driftLabel", JsonValue::Str(self.drift_label.clone())),
            ("driftTone", JsonValue::Str(self.drift_tone.to_string())),
            ("needsAttention", JsonValue::Bool(self.needs_attention)),
            (
                "lastCommitSubject",
                JsonValue::Str(self.last_commit_subject.clone()),
            ),
            (
                "updatedRelative",
                JsonValue::Str(self.updated_relative.clone()),
            ),
            ("sortEpoch", JsonValue::Number(self.sort_epoch as f64)),
        ])
    }
}

pub fn merge_repo_atlas(
    remote_repos: &[RemoteRepo],
    local_repos: &[LocalRepo],
    max_repos: usize,
) -> Vec<MergedRepo> {
    let mut local_by_slug: HashMap<String, Vec<&LocalRepo>> = HashMap::new();
    let mut slug_order: Vec<String> = Vec::new();
    let mut unmatched_local: Vec<&LocalRepo> = Vec::new();

    for loc in local_repos {
        let slug_low = loc.github_slug.trim().to_lowercase();
        if !slug_low.is_empty() {
            if !local_by_slug.contains_key(&slug_low) {
                slug_order.push(slug_low.clone());
            }
            local_by_slug.entry(slug_low).or_default().push(loc);
        } else {
            unmatched_local.push(loc);
        }
    }

    let mut merged: Vec<MergedRepo> = Vec::new();
    let mut matched_slugs: HashSet<String> = HashSet::new();

    for rem in remote_repos {
        let slug_key = rem.name_with_owner.to_lowercase();
        let best_loc: Option<&LocalRepo> = if let Some(locs) = local_by_slug.get(&slug_key) {
            matched_slugs.insert(slug_key);
            let mut sorted_locs = locs.clone();
            sorted_locs.sort_by(|a, b| {
                (!a.is_dirty)
                    .cmp(&(!b.is_dirty))
                    .then_with(|| b.last_commit_epoch.cmp(&a.last_commit_epoch))
            });
            sorted_locs.first().copied()
        } else {
            None
        };

        let drift = compute_drift_status(best_loc, true);
        let markers: &[String] = best_loc.map(|l| l.local_markers.as_slice()).unwrap_or(&[]);
        let context_tags = classify_context_tags(&rem.name, &rem.description, &rem.topics, markers);
        let sort_ts = rem
            .updated_epoch
            .max(best_loc.map(|l| l.last_commit_epoch).unwrap_or(0));

        let updated_relative = match best_loc {
            Some(l) if l.last_commit_epoch > 0 => l.last_commit_relative.clone(),
            _ if !rem.updated_relative.is_empty() => rem.updated_relative.clone(),
            _ => "最近更新".to_string(),
        };

        merged.push(MergedRepo {
            id: rem.name_with_owner.clone(),
            name_low: rem.name.to_lowercase(),
            name: rem.name.clone(),
            name_with_owner: rem.name_with_owner.clone(),
            owner: rem.owner.clone(),
            description: rem.description.clone(),
            github_url: Some(rem.github_url.clone()),
            is_private: rem.is_private,
            is_archived: rem.is_archived,
            is_fork: rem.is_fork,
            language: rem.language.clone(),
            stars: rem.stars,
            topics: rem.topics.clone(),
            context_tags,
            has_remote: true,
            has_local_copy: best_loc.is_some(),
            local_path: best_loc.map(|l| l.path.clone()),
            display_path: best_loc.map(|l| l.display_path.clone()),
            branch: best_loc
                .map(|l| l.branch.clone())
                .unwrap_or_else(|| rem.default_branch.clone()),
            ahead: best_loc.map(|l| l.ahead).unwrap_or(0),
            behind: best_loc.map(|l| l.behind).unwrap_or(0),
            dirty_count: best_loc.map(|l| l.dirty_count).unwrap_or(0),
            is_dirty: best_loc.map(|l| l.is_dirty).unwrap_or(false),
            drift_status: drift.status,
            drift_label: drift.label,
            drift_tone: drift.tone,
            needs_attention: drift.needs_attention,
            last_commit_subject: best_loc
                .map(|l| l.last_commit_subject.clone())
                .unwrap_or_default(),
            updated_relative,
            sort_epoch: sort_ts,
        });
    }

    let mut all_unmatched: Vec<&LocalRepo> = unmatched_local;
    for slug_key in slug_order {
        if matched_slugs.contains(&slug_key) {
            continue;
        }
        if let Some(locs) = local_by_slug.get(&slug_key) {
            all_unmatched.extend(locs.iter().copied());
        }
    }

    for loc in all_unmatched {
        let has_remote = loc.github_url.is_some();
        let drift = compute_drift_status(Some(loc), has_remote);
        let context_tags = classify_context_tags(
            &loc.name,
            &loc.last_commit_subject,
            &[],
            &loc.local_markers,
        );
        let slug = if loc.github_slug.is_empty() {
            loc.name.clone()
        } else {
            loc.github_slug.clone()
        };
        let owner = if let Some((o, _)) = slug.split_once('/') {
            o.to_string()
        } else {
            "local".to_string()
        };
        let description = if loc.last_commit_subject.is_empty() {
            "本地 Git 仓库".to_string()
        } else {
            loc.last_commit_subject.clone()
        };
        let updated_relative = if loc.last_commit_relative.is_empty() {
            "本地".to_string()
        } else {
            loc.last_commit_relative.clone()
        };

        merged.push(MergedRepo {
            id: loc.path.clone(),
            name_low: loc.name.to_lowercase(),
            name: loc.name.clone(),
            name_with_owner: slug,
            owner,
            description,
            github_url: loc.github_url.clone(),
            is_private: false,
            is_archived: false,
            is_fork: false,
            language: String::new(),
            stars: 0,
            topics: Vec::new(),
            context_tags,
            has_remote,
            has_local_copy: true,
            local_path: Some(loc.path.clone()),
            display_path: Some(loc.display_path.clone()),
            branch: if loc.branch.is_empty() {
                "HEAD".to_string()
            } else {
                loc.branch.clone()
            },
            ahead: loc.ahead,
            behind: loc.behind,
            dirty_count: loc.dirty_count,
            is_dirty: loc.is_dirty,
            drift_status: drift.status,
            drift_label: drift.label,
            drift_tone: drift.tone,
            needs_attention: drift.needs_attention,
            last_commit_subject: loc.last_commit_subject.clone(),
            updated_relative,
            sort_epoch: loc.last_commit_epoch,
        });
    }

    merged.sort_by(|a, b| {
        (!a.needs_attention)
            .cmp(&(!b.needs_attention))
            .then_with(|| (!a.has_local_copy).cmp(&(!b.has_local_copy)))
            .then_with(|| b.sort_epoch.cmp(&a.sort_epoch))
            .then_with(|| a.name_low.cmp(&b.name_low))
    });
    merged.truncate(max_repos);
    merged
}

pub struct GhMockData {
    pub auth: GhAuthInfo,
    pub remote_repos: Vec<RemoteRepo>,
    pub gh_error: String,
}

fn load_gh_mock_file(path: &Path, now_epoch: i64) -> Option<GhMockData> {
    let text = fs::read_to_string(path).ok()?;
    let val = JsonValue::parse(&text).ok()?;
    let auth_obj = val.get("auth")?;
    let accounts: Vec<String> = auth_obj
        .get("accounts")
        .and_then(JsonValue::as_array)
        .map(|arr| {
            arr.iter()
                .filter_map(|v| v.as_str().map(String::from))
                .collect()
        })
        .unwrap_or_default();
    let auth = GhAuthInfo {
        installed: auth_obj.get_bool("installed").unwrap_or(true),
        gh_path: auth_obj.get_str("ghPath").unwrap_or("").to_string(),
        authenticated: auth_obj.get_bool("authenticated").unwrap_or(false),
        accounts,
        error: auth_obj.get_str("error").unwrap_or("").to_string(),
    };
    let mut remote_repos = Vec::new();
    let mut seen = HashSet::new();
    if let Some(arr) = val.get("remoteRepos").and_then(JsonValue::as_array) {
        parse_remote_repo_entries(arr, now_epoch, &mut seen, &mut remote_repos);
    }
    let gh_error = val
        .get_str("ghError")
        .unwrap_or(&auth.error)
        .to_string();
    Some(GhMockData {
        auth,
        remote_repos,
        gh_error,
    })
}

pub fn build_snapshot(
    config: &RepoRadarConfig,
    mode: &str,
    home_dir: &Path,
    volumes_dir: Option<&Path>,
    env: &HashMap<String, String>,
    mock_gh: Option<GhMockData>,
) -> JsonValue {
    let started = Instant::now();
    let now_epoch = now_unix_secs();

    // Overlap `gh` CLI queries with local repository filesystem & Git scanning!
    let ((gh_bin_opt, auth, remote_repos, gh_error), local_scan) = thread::scope(|s| {
        let local_handle = s.spawn(|| {
            scan_local_repositories(config, home_dir, volumes_dir, now_epoch)
        });
        let cloud_res = if let Some(mock) = mock_gh {
            let bin_opt = if mock.auth.gh_path.is_empty() {
                None
            } else {
                Some(mock.auth.gh_path.clone())
            };
            (bin_opt, mock.auth, mock.remote_repos, mock.gh_error)
        } else {
            let gh_bin = find_gh_binary(config, home_dir, env);
            let auth = check_gh_auth(gh_bin.as_deref());
            let configured_accounts = split_tokens(&config.gh_accounts);
            let mut gh_err = auth.error.clone();
            let remotes = if auth.authenticated {
                let (r, f_err) = fetch_remote_repos(
                    gh_bin.as_deref(),
                    &configured_accounts,
                    config.max_repos,
                    now_epoch,
                );
                if !f_err.is_empty() && gh_err.is_empty() {
                    gh_err = f_err;
                }
                r
            } else {
                Vec::new()
            };
            (gh_bin, auth, remotes, gh_err)
        };
        (cloud_res, local_handle.join().unwrap())
    });

    let repos = merge_repo_atlas(&remote_repos, &local_scan.local_repos, config.max_repos);

    let total = repos.len();
    let remote_count = repos.iter().filter(|r| r.has_remote).count();
    let bridged_count = repos
        .iter()
        .filter(|r| r.has_remote && r.has_local_copy)
        .count();
    let drifted_count = repos.iter().filter(|r| r.needs_attention).count();
    let context_hits = repos
        .iter()
        .filter(|r| r.context_tags.iter().any(|t| t != "Other"))
        .count();
    let elapsed_ms = started.elapsed().as_millis() as f64;

    let accounts_display: String = auth
        .accounts
        .iter()
        .map(|a| format!("@{}", a))
        .collect::<Vec<_>>()
        .join(", ");

    let (badge, tone, summary) = if total == 0 && !auth.authenticated {
        (
            "未登录 gh".to_string(),
            "warn",
            "尚未登录 GitHub CLI，点击下方检查/登录 gh 或在配置中添加扫描目录".to_string(),
        )
    } else if drifted_count > 0 {
        let prefix = auth
            .accounts
            .first()
            .map(|a| format!("@{} · ", a))
            .unwrap_or_default();
        (
            format!("{}{} 仓", prefix, total),
            "warn",
            format!(
                "云端 {} · 本地桥接 {} · {} 个待提交/同步（RepoAtlas 图谱）",
                remote_count, bridged_count, drifted_count
            ),
        )
    } else if total > 0 {
        let prefix = auth
            .accounts
            .first()
            .map(|a| format!("@{} · ", a))
            .unwrap_or_default();
        (
            format!("{}{} 仓", prefix, total),
            "ok",
            format!(
                "云端 {} · 本地桥接 {} · 全部已同步 · 命中 {} 个上下文仓库",
                remote_count, bridged_count, context_hits
            ),
        )
    } else {
        let acct_label = if accounts_display.is_empty() {
            "已登录"
        } else {
            &accounts_display
        };
        (
            "暂无仓库".to_string(),
            "neutral",
            format!(
                "当前账号（{}）与 {} 个本地目录暂未发现仓库",
                acct_label,
                local_scan.active_dirs.len()
            ),
        )
    };

    let metrics = JsonValue::Array(vec![
        JsonValue::obj(vec![
            ("label", JsonValue::Str("总仓库".to_string())),
            ("value", JsonValue::Str(format!("{} 个", total))),
            (
                "tone",
                JsonValue::Str(if total > 0 { "ok" } else { "neutral" }.to_string()),
            ),
        ]),
        JsonValue::obj(vec![
            ("label", JsonValue::Str("本地桥接".to_string())),
            ("value", JsonValue::Str(format!("{} 个", bridged_count))),
            (
                "tone",
                JsonValue::Str(
                    if bridged_count > 0 {
                        "accent"
                    } else {
                        "neutral"
                    }
                    .to_string(),
                ),
            ),
        ]),
        JsonValue::obj(vec![
            ("label", JsonValue::Str("待同步/变更".to_string())),
            ("value", JsonValue::Str(format!("{} 个", drifted_count))),
            (
                "tone",
                JsonValue::Str(if drifted_count > 0 { "warn" } else { "ok" }.to_string()),
            ),
        ]),
    ]);

    let mut items: Vec<JsonValue> = Vec::new();
    if !auth.authenticated {
        let has_gh = gh_bin_opt.is_some();
        items.push(JsonValue::obj(vec![
            ("id", JsonValue::Str("gh-login-prompt".to_string())),
            (
                "label",
                JsonValue::Str("一键终端登录 GitHub CLI (gh)".to_string()),
            ),
            (
                "detail",
                JsonValue::Str(
                    if has_gh {
                        "打开终端执行 gh auth login --web"
                    } else {
                        "未检测到 gh，请先 brew install gh"
                    }
                    .to_string(),
                ),
            ),
            ("tone", JsonValue::Str("warn".to_string())),
            (
                "action",
                JsonValue::Str(if has_gh { "gh_login" } else { "open_github" }.to_string()),
            ),
            (
                "params",
                if has_gh {
                    JsonValue::Object(Vec::new())
                } else {
                    JsonValue::obj(vec![(
                        "url",
                        JsonValue::Str("https://github.com/cli/cli".to_string()),
                    )])
                },
            ),
            (
                "buttons",
                JsonValue::Array(vec![
                    JsonValue::obj(vec![
                        ("label", JsonValue::Str("检查登录".to_string())),
                        ("kind", JsonValue::Str("cli".to_string())),
                        ("action", JsonValue::Str("auth_status".to_string())),
                        ("params", JsonValue::Object(Vec::new())),
                        ("enabled", JsonValue::Bool(has_gh)),
                    ]),
                    JsonValue::obj(vec![
                        ("label", JsonValue::Str("去登录".to_string())),
                        ("kind", JsonValue::Str("app".to_string())),
                        ("action", JsonValue::Str("gh_login".to_string())),
                        ("params", JsonValue::Object(Vec::new())),
                        ("enabled", JsonValue::Bool(has_gh)),
                    ]),
                ]),
            ),
        ]));
    }

    for repo in repos.iter().take(6) {
        let mut detail_parts: Vec<String> = Vec::new();
        if !repo.language.is_empty() {
            detail_parts.push(repo.language.clone());
        } else if !repo.branch.is_empty() {
            detail_parts.push(repo.branch.clone());
        }
        detail_parts.push(repo.drift_label.clone());
        if let Some(first_tag) = repo.context_tags.first() {
            if first_tag != "Other" {
                detail_parts.push(first_tag.clone());
            }
        }

        let mut buttons: Vec<JsonValue> = Vec::new();
        if let Some(ref gh_url) = repo.github_url {
            buttons.push(JsonValue::obj(vec![
                ("label", JsonValue::Str("GitHub".to_string())),
                ("kind", JsonValue::Str("app".to_string())),
                ("action", JsonValue::Str("open_github".to_string())),
                (
                    "params",
                    JsonValue::obj(vec![("url", JsonValue::Str(gh_url.clone()))]),
                ),
                ("enabled", JsonValue::Bool(true)),
            ]));
        }
        if let Some(ref lpath) = repo.local_path {
            buttons.push(JsonValue::obj(vec![
                ("label", JsonValue::Str("目录".to_string())),
                ("kind", JsonValue::Str("cli".to_string())),
                ("action", JsonValue::Str("open_finder".to_string())),
                (
                    "params",
                    JsonValue::obj(vec![("path", JsonValue::Str(lpath.clone()))]),
                ),
                ("enabled", JsonValue::Bool(true)),
            ]));
            buttons.push(JsonValue::obj(vec![
                ("label", JsonValue::Str("终端".to_string())),
                ("kind", JsonValue::Str("cli".to_string())),
                ("action", JsonValue::Str("open_terminal".to_string())),
                (
                    "params",
                    JsonValue::obj(vec![("path", JsonValue::Str(lpath.clone()))]),
                ),
                ("enabled", JsonValue::Bool(true)),
            ]));
        }

        let mut item_fields = vec![
            ("id", JsonValue::Str(repo.id.clone())),
            ("label", JsonValue::Str(repo.name.clone())),
            ("detail", JsonValue::Str(detail_parts.join(" · "))),
            ("tone", JsonValue::Str(repo.drift_tone.to_string())),
            ("buttons", JsonValue::Array(buttons)),
        ];
        if let Some(ref gh_url) = repo.github_url {
            item_fields.push(("action", JsonValue::Str("open_github".to_string())));
            item_fields.push((
                "params",
                JsonValue::obj(vec![("url", JsonValue::Str(gh_url.clone()))]),
            ));
        } else if let Some(ref lpath) = repo.local_path {
            item_fields.push(("action", JsonValue::Str("open_finder".to_string())));
            item_fields.push((
                "params",
                JsonValue::obj(vec![("path", JsonValue::Str(lpath.clone()))]),
            ));
        }
        items.push(JsonValue::obj(item_fields));
    }

    let mut payload_fields = vec![
        ("badge", JsonValue::Str(badge)),
        ("tone", JsonValue::Str(tone.to_string())),
        ("summary", JsonValue::Str(summary)),
        ("metrics", metrics),
        ("items", JsonValue::Array(items)),
        ("updatedAt", JsonValue::Str(now_iso8601_local())),
        ("config", config.to_json()),
    ];

    if mode == "workbench" {
        let context_counts: Vec<(&str, JsonValue)> = CONTEXT_TAGS_ORDER
            .iter()
            .map(|&tag| {
                let cnt = repos
                    .iter()
                    .filter(|r| r.context_tags.iter().any(|t| t == tag))
                    .count();
                (tag, JsonValue::Number(cnt as f64))
            })
            .collect();

        let state = JsonValue::obj(vec![
            (
                "repos",
                JsonValue::Array(repos.iter().map(|r| r.to_json()).collect()),
            ),
            ("totalFound", JsonValue::Number(total as f64)),
            ("remoteCount", JsonValue::Number(remote_count as f64)),
            ("bridgedCount", JsonValue::Number(bridged_count as f64)),
            ("driftedCount", JsonValue::Number(drifted_count as f64)),
            ("contextHits", JsonValue::Number(context_hits as f64)),
            ("contextCounts", JsonValue::obj(context_counts)),
            ("auth", auth.to_json()),
            ("ghError", JsonValue::Str(gh_error)),
            (
                "activeDirs",
                JsonValue::Array(
                    local_scan
                        .active_dirs
                        .into_iter()
                        .map(JsonValue::Str)
                        .collect(),
                ),
            ),
            ("elapsedMs", JsonValue::Number(elapsed_ms)),
        ]);
        payload_fields.push(("state", state));
    }

    JsonValue::obj(payload_fields)
}

fn shell_quote_single(s: &str) -> String {
    if !s.is_empty()
        && s.bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'/' | b'.' | b'_' | b'-'))
    {
        return s.to_string();
    }
    format!("'{}'", s.replace('\'', "'\"'\"'"))
}

pub fn action_auth_status(
    config: &RepoRadarConfig,
    home: &Path,
    env: &HashMap<String, String>,
) -> (i32, JsonValue) {
    let gh_bin = find_gh_binary(config, home, env);
    let auth = check_gh_auth(gh_bin.as_deref());
    if auth.authenticated {
        let acct_str = if auth.accounts.is_empty() {
            "当前账号".to_string()
        } else {
            auth.accounts
                .iter()
                .map(|a| format!("@{}", a))
                .collect::<Vec<_>>()
                .join(", ")
        };
        (
            0,
            JsonValue::obj(vec![
                ("ok", JsonValue::Bool(true)),
                ("auth", auth.to_json()),
                (
                    "message",
                    JsonValue::Str(format!("gh CLI 已登录：{}", acct_str)),
                ),
            ]),
        )
    } else {
        let msg = if auth.error.is_empty() {
            "gh CLI 尚未登录".to_string()
        } else {
            auth.error.clone()
        };
        (
            0,
            JsonValue::obj(vec![
                ("ok", JsonValue::Bool(false)),
                ("auth", auth.to_json()),
                ("message", JsonValue::Str(msg)),
            ]),
        )
    }
}

pub fn action_gh_login(
    config: &RepoRadarConfig,
    params: &JsonValue,
    home: &Path,
    env: &HashMap<String, String>,
) -> (i32, JsonValue) {
    let Some(gh_bin) = find_gh_binary(config, home, env) else {
        return (
            2,
            JsonValue::obj(vec![
                ("ok", JsonValue::Bool(false)),
                (
                    "error",
                    JsonValue::Str(
                        "未找到 gh CLI，请先安装 GitHub CLI (brew install gh)".to_string(),
                    ),
                ),
            ]),
        );
    };

    let cache_dir = env
        .get("EDGEDECK_WIDGET_CACHE_DIR")
        .map(|s| s.trim())
        .filter(|s| !s.is_empty())
        .map(|s| expand_tilde(s, home))
        .unwrap_or_else(|| std::env::temp_dir().join("edgedeck-repoatlas"));
    let _ = fs::create_dir_all(&cache_dir);
    let script_path = cache_dir.join("repoatlas-gh-login.command");
    let script_str = script_path.to_string_lossy().into_owned();
    let bin_name = Path::new(&gh_bin)
        .file_name()
        .and_then(|s| s.to_str())
        .unwrap_or("gh");

    if is_dry_run(params, env) {
        return (
            0,
            JsonValue::obj(vec![
                ("ok", JsonValue::Bool(true)),
                ("dryRun", JsonValue::Bool(true)),
                (
                    "command",
                    JsonValue::Array(vec![
                        JsonValue::Str("/usr/bin/open".to_string()),
                        JsonValue::Str(script_str),
                    ]),
                ),
                (
                    "message",
                    JsonValue::Str(format!("试运行：将打开终端执行 {} auth login --web", bin_name)),
                ),
            ]),
        );
    }

    let script_body = format!("#!/bin/bash\n{} auth login --web\n", shell_quote_single(&gh_bin));
    if let Err(e) = fs::write(&script_path, script_body) {
        return (
            1,
            JsonValue::obj(vec![
                ("ok", JsonValue::Bool(false)),
                ("error", JsonValue::Str(format!("写入登录脚本失败：{}", e))),
            ]),
        );
    }
    let _ = fs::set_permissions(&script_path, fs::Permissions::from_mode(0o700));

    match run_cmd_bounded("/usr/bin/open", &[&script_str], Duration::from_millis(5000)) {
        Ok(res) if res.code == 0 => (
            0,
            JsonValue::obj(vec![
                ("ok", JsonValue::Bool(true)),
                (
                    "message",
                    JsonValue::Str(
                        "已在终端启动 gh auth login --web，完成授权后点击刷新即可".to_string(),
                    ),
                ),
            ]),
        ),
        Ok(res) => {
            let err_msg = if res.stderr.trim().is_empty() {
                "打开终端失败".to_string()
            } else {
                res.stderr.trim().to_string()
            };
            (
                1,
                JsonValue::obj(vec![
                    ("ok", JsonValue::Bool(false)),
                    ("error", JsonValue::Str(err_msg)),
                ]),
            )
        }
        Err(e) => (
            1,
            JsonValue::obj(vec![
                ("ok", JsonValue::Bool(false)),
                ("error", JsonValue::Str(e)),
            ]),
        ),
    }
}

pub fn action_repo_details(
    config: &RepoRadarConfig,
    params: &JsonValue,
    home: &Path,
    env: &HashMap<String, String>,
) -> (i32, JsonValue) {
    let slug = match validate_repo_slug(params.get_str("slug")) {
        Ok(s) => s,
        Err(e) => {
            return (
                2,
                JsonValue::obj(vec![
                    ("ok", JsonValue::Bool(false)),
                    ("error", JsonValue::Str(e.to_string())),
                ]),
            );
        }
    };
    let Some(gh_bin) = find_gh_binary(config, home, env) else {
        return (
            2,
            JsonValue::obj(vec![
                ("ok", JsonValue::Bool(false)),
                (
                    "error",
                    JsonValue::Str("未找到 gh CLI，无法拉取实时 Issues/PR".to_string()),
                ),
            ]),
        );
    };

    let run_query = |args: &[&str]| -> JsonValue {
        match run_cmd_bounded(&gh_bin, args, Duration::from_millis(6000)) {
            Ok(res) if res.code == 0 => match JsonValue::parse(&res.stdout) {
                Ok(v @ JsonValue::Array(_)) => v,
                _ => JsonValue::Array(Vec::new()),
            },
            _ => JsonValue::Array(Vec::new()),
        }
    };

    let (issues, prs, releases) = thread::scope(|s| {
        let i_h = s.spawn(|| {
            run_query(&[
                "issue",
                "list",
                "--repo",
                &slug,
                "--limit",
                "6",
                "--json",
                "number,title,url,state,updatedAt",
            ])
        });
        let p_h = s.spawn(|| {
            run_query(&[
                "pr",
                "list",
                "--repo",
                &slug,
                "--limit",
                "6",
                "--json",
                "number,title,url,state,updatedAt",
            ])
        });
        let r_h = s.spawn(|| {
            run_query(&[
                "release",
                "list",
                "--repo",
                &slug,
                "--limit",
                "5",
                "--json",
                "tagName,name,publishedAt",
            ])
        });
        (
            i_h.join().unwrap_or(JsonValue::Array(Vec::new())),
            p_h.join().unwrap_or(JsonValue::Array(Vec::new())),
            r_h.join().unwrap_or(JsonValue::Array(Vec::new())),
        )
    });

    (
        0,
        JsonValue::obj(vec![
            ("ok", JsonValue::Bool(true)),
            ("slug", JsonValue::Str(slug)),
            ("issues", issues),
            ("pullRequests", prs),
            ("releases", releases),
        ]),
    )
}

pub fn action_open_github(params: &JsonValue, env: &HashMap<String, String>) -> (i32, JsonValue) {
    let url = match validate_github_url(params.get_str("url")) {
        Ok(u) => u,
        Err(e) => {
            return (
                2,
                JsonValue::obj(vec![
                    ("ok", JsonValue::Bool(false)),
                    ("error", JsonValue::Str(e.to_string())),
                ]),
            );
        }
    };

    if is_dry_run(params, env) {
        return (
            0,
            JsonValue::obj(vec![
                ("ok", JsonValue::Bool(true)),
                ("dryRun", JsonValue::Bool(true)),
                ("url", JsonValue::Str(url.clone())),
                (
                    "command",
                    JsonValue::Array(vec![
                        JsonValue::Str("/usr/bin/open".to_string()),
                        JsonValue::Str(url.clone()),
                    ]),
                ),
                ("message", JsonValue::Str(format!("试运行：将打开 {}", url))),
            ]),
        );
    }

    match run_cmd_bounded("/usr/bin/open", &[&url], Duration::from_millis(4000)) {
        Ok(res) if res.code == 0 => (
            0,
            JsonValue::obj(vec![
                ("ok", JsonValue::Bool(true)),
                ("url", JsonValue::Str(url.clone())),
                ("message", JsonValue::Str(format!("已在浏览器打开 {}", url))),
            ]),
        ),
        Ok(res) => (
            1,
            JsonValue::obj(vec![
                ("ok", JsonValue::Bool(false)),
                (
                    "error",
                    JsonValue::Str(if res.stderr.trim().is_empty() {
                        "open failed".to_string()
                    } else {
                        res.stderr.trim().to_string()
                    }),
                ),
            ]),
        ),
        Err(e) => (
            1,
            JsonValue::obj(vec![
                ("ok", JsonValue::Bool(false)),
                ("error", JsonValue::Str(format!("打开浏览器失败：{}", e))),
            ]),
        ),
    }
}

pub fn action_open_finder(
    params: &JsonValue,
    home: &Path,
    env: &HashMap<String, String>,
) -> (i32, JsonValue) {
    let path_str = match validate_existing_dir(params.get_str("path"), home) {
        Ok(p) => p,
        Err(e) => {
            return (
                2,
                JsonValue::obj(vec![
                    ("ok", JsonValue::Bool(false)),
                    ("error", JsonValue::Str(e.to_string())),
                ]),
            );
        }
    };
    let dir_name = Path::new(&path_str)
        .file_name()
        .and_then(|s| s.to_str())
        .unwrap_or(&path_str);

    if is_dry_run(params, env) {
        return (
            0,
            JsonValue::obj(vec![
                ("ok", JsonValue::Bool(true)),
                ("dryRun", JsonValue::Bool(true)),
                ("path", JsonValue::Str(path_str.clone())),
                (
                    "command",
                    JsonValue::Array(vec![
                        JsonValue::Str("/usr/bin/open".to_string()),
                        JsonValue::Str(path_str.clone()),
                    ]),
                ),
                (
                    "message",
                    JsonValue::Str(format!("试运行：在访达打开 {}", dir_name)),
                ),
            ]),
        );
    }

    match run_cmd_bounded("/usr/bin/open", &[&path_str], Duration::from_millis(4000)) {
        Ok(res) if res.code == 0 => (
            0,
            JsonValue::obj(vec![
                ("ok", JsonValue::Bool(true)),
                ("path", JsonValue::Str(path_str.clone())),
                ("message", JsonValue::Str(format!("已在访达打开 {}", dir_name))),
            ]),
        ),
        Ok(res) => (
            1,
            JsonValue::obj(vec![
                ("ok", JsonValue::Bool(false)),
                (
                    "error",
                    JsonValue::Str(if res.stderr.trim().is_empty() {
                        "open finder failed".to_string()
                    } else {
                        res.stderr.trim().to_string()
                    }),
                ),
            ]),
        ),
        Err(e) => (
            1,
            JsonValue::obj(vec![
                ("ok", JsonValue::Bool(false)),
                ("error", JsonValue::Str(format!("打开访达失败：{}", e))),
            ]),
        ),
    }
}

pub fn action_open_terminal(
    params: &JsonValue,
    home: &Path,
    env: &HashMap<String, String>,
) -> (i32, JsonValue) {
    let path_str = match validate_existing_dir(params.get_str("path"), home) {
        Ok(p) => p,
        Err(e) => {
            return (
                2,
                JsonValue::obj(vec![
                    ("ok", JsonValue::Bool(false)),
                    ("error", JsonValue::Str(e.to_string())),
                ]),
            );
        }
    };
    let dir_name = Path::new(&path_str)
        .file_name()
        .and_then(|s| s.to_str())
        .unwrap_or(&path_str);

    if is_dry_run(params, env) {
        return (
            0,
            JsonValue::obj(vec![
                ("ok", JsonValue::Bool(true)),
                ("dryRun", JsonValue::Bool(true)),
                ("path", JsonValue::Str(path_str.clone())),
                (
                    "command",
                    JsonValue::Array(vec![
                        JsonValue::Str("/usr/bin/open".to_string()),
                        JsonValue::Str("-a".to_string()),
                        JsonValue::Str("Terminal".to_string()),
                        JsonValue::Str(path_str.clone()),
                    ]),
                ),
                (
                    "message",
                    JsonValue::Str(format!("试运行：在终端打开 {}", dir_name)),
                ),
            ]),
        );
    }

    match run_cmd_bounded(
        "/usr/bin/open",
        &["-a", "Terminal", &path_str],
        Duration::from_millis(4000),
    ) {
        Ok(res) if res.code == 0 => (
            0,
            JsonValue::obj(vec![
                ("ok", JsonValue::Bool(true)),
                ("path", JsonValue::Str(path_str.clone())),
                ("message", JsonValue::Str(format!("已在终端打开 {}", dir_name))),
            ]),
        ),
        Ok(res) => (
            1,
            JsonValue::obj(vec![
                ("ok", JsonValue::Bool(false)),
                (
                    "error",
                    JsonValue::Str(if res.stderr.trim().is_empty() {
                        "open terminal failed".to_string()
                    } else {
                        res.stderr.trim().to_string()
                    }),
                ),
            ]),
        ),
        Err(e) => (
            1,
            JsonValue::obj(vec![
                ("ok", JsonValue::Bool(false)),
                ("error", JsonValue::Str(format!("打开终端失败：{}", e))),
            ]),
        ),
    }
}

pub fn dispatch(argv: &[String], env: &HashMap<String, String>) -> (i32, JsonValue) {
    let mut command = "status";
    let mut mode = "card";
    let mut home_override: Option<PathBuf> = None;
    let mut no_volumes = env
        .get("EDGEDECK_NO_VOLUMES")
        .map(|v| matches!(v.trim(), "1" | "true" | "yes"))
        .unwrap_or(false);
    let mut mock_gh_path: Option<PathBuf> = None;

    let mut i = 1usize;
    while i < argv.len() {
        let arg = argv[i].trim();
        match arg {
            "--mode" => {
                if let Some(m) = argv.get(i + 1) {
                    mode = m.trim();
                    i += 2;
                    continue;
                }
            }
            "--home-dir" => {
                if let Some(p) = argv.get(i + 1) {
                    home_override = Some(PathBuf::from(p));
                    i += 2;
                    continue;
                }
            }
            "--no-volumes" => {
                no_volumes = true;
            }
            "--mock-gh-json" => {
                if let Some(p) = argv.get(i + 1) {
                    mock_gh_path = Some(PathBuf::from(p));
                    i += 2;
                    continue;
                }
            }
            _ if !arg.starts_with('-') && !arg.is_empty() && i == 1 => {
                command = arg;
            }
            _ => {}
        }
        i += 1;
    }

    if !matches!(mode, "card" | "workbench") {
        return (
            2,
            JsonValue::obj(vec![
                ("ok", JsonValue::Bool(false)),
                ("error", JsonValue::Str(format!("Invalid --mode: {}", mode))),
            ]),
        );
    }

    let default_home = home_dir_from_env(env);
    let home = home_override
        .map(|p| expand_tilde(&p.to_string_lossy(), &default_home))
        .unwrap_or(default_home);
    let raw_cfg = load_raw_config_json(env);
    let config = RepoRadarConfig::from_json(raw_cfg.as_ref());
    let params = load_params_json(env);

    match command {
        "status" | "refresh" => {
            let vols = if no_volumes {
                None
            } else {
                Some(Path::new("/Volumes"))
            };
            let mock_gh = mock_gh_path
                .as_deref()
                .and_then(|p| load_gh_mock_file(p, now_unix_secs()));
            (0, build_snapshot(&config, mode, &home, vols, env, mock_gh))
        }
        "auth_status" => action_auth_status(&config, &home, env),
        "gh_login" => action_gh_login(&config, &params, &home, env),
        "repo_details" => action_repo_details(&config, &params, &home, env),
        "open_github" => action_open_github(&params, env),
        "open_finder" => action_open_finder(&params, &home, env),
        "open_terminal" => action_open_terminal(&params, &home, env),
        other => (
            2,
            JsonValue::obj(vec![
                ("ok", JsonValue::Bool(false)),
                (
                    "error",
                    JsonValue::Str(format!("Unknown command: {}", other)),
                ),
            ]),
        ),
    }
}
