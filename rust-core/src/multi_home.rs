//! MicroShell-RS L1 native engine for `multi-home-accounts`.
//!
//! Zero-TCC multi-account AI agent matrix (`google`, `codex`, `claude`, `kimi`, `opencode`):
//! - Discovers default `$HOME`, standard isolated account roots, and `extraHomeDirs`
//!   strictly inside `$HOME` while hard-rejecting TCC directories (`Desktop`, `Documents`, etc.)
//! - Locates CLIs & `.app` bundles without spawning shells
//! - Safely writes `0700` `#!/bin/zsh` `.command` launchers and executes `/usr/bin/open`

use crate::json::JsonValue;
use crate::time_util::{
    home_dir_from_env, is_dry_run, load_params_json, load_raw_config_json, now_iso8601_local,
    run_cmd_bounded, truncate_chars,
};
use std::collections::{HashMap, HashSet};
use std::fs::{self, OpenOptions};
use std::io::Write;
use std::os::unix::fs::{OpenOptionsExt, PermissionsExt};
use std::path::{Component, Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{Duration, SystemTime};

const OPEN_BIN: &str = "/usr/bin/open";
const MAX_CHILDREN_PER_ROOT: usize = 40;
const TCC_DIR_NAMES: [&str; 6] = [
    "Desktop",
    "Documents",
    "Downloads",
    "Movies",
    "Music",
    "Pictures",
];

const CLI_EXTRA_DIRS: [&str; 8] = [
    ".local/bin",
    ".kimi-code/bin",
    ".opencode/bin",
    ".bun/bin",
    ".cargo/bin",
    ".claude/local",
    ".npm-global/bin",
    ".antigravity/bin",
];
const SYSTEM_PATH_DIRS: [&str; 4] = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"];

static LAUNCHER_SEQ: AtomicU64 = AtomicU64::new(1);

struct ProviderSpec {
    key: &'static str,
    name: &'static str,
    cli: &'static str,
    cli_label: &'static str,
    apps: &'static [(&'static str, &'static str, &'static str)], // (app_key, button_label, bundle)
    markers: &'static [&'static str],
    roots: &'static [&'static str],
}

const PROVIDERS: [ProviderSpec; 5] = [
    ProviderSpec {
        key: "google",
        name: "Google",
        cli: "agy",
        cli_label: "AGY CLI",
        apps: &[
            ("antigravity", "Antigravity", "Antigravity.app"),
            ("gemini", "Gemini", "Gemini.app"),
        ],
        markers: &[".gemini", ".agy", ".antigravity"],
        roots: &[".gemini-accounts", ".agy-accounts", ".antigravity-accounts"],
    },
    ProviderSpec {
        key: "codex",
        name: "Codex",
        cli: "codex",
        cli_label: "CLI",
        apps: &[("codex", "APP", "Codex.app")],
        markers: &[".codex"],
        roots: &[".codex-managed-agent/accounts"],
    },
    ProviderSpec {
        key: "claude",
        name: "Claude",
        cli: "claude",
        cli_label: "CLI",
        apps: &[("claude", "APP", "Claude.app")],
        markers: &[".claude", ".claude.json"],
        roots: &[".claude-accounts"],
    },
    ProviderSpec {
        key: "kimi",
        name: "Kimi",
        cli: "kimi",
        cli_label: "CLI",
        apps: &[("kimi", "APP", "Kimi.app")],
        markers: &[".kimi", ".kimi-code"],
        roots: &[],
    },
    ProviderSpec {
        key: "opencode",
        name: "OpenCode",
        cli: "opencode",
        cli_label: "CLI",
        apps: &[("opencode", "APP", "OpenCode.app")],
        markers: &[".opencode", ".config/opencode"],
        roots: &[],
    },
];

fn find_provider(key: &str) -> Option<&'static ProviderSpec> {
    PROVIDERS.iter().find(|p| p.key == key)
}

fn find_app_entry(app_key: &str) -> Option<(&'static str, &'static str, &'static str, &'static str)> {
    for p in &PROVIDERS {
        for &(ak, label, bundle) in p.apps {
            if ak == app_key {
                return Some((p.key, ak, label, bundle));
            }
        }
    }
    None
}

#[derive(Clone, Debug)]
pub struct MultiHomeConfig {
    pub extra_home_dirs: String,
    pub show_single_account_flat: bool,
}

impl MultiHomeConfig {
    pub fn to_json(&self) -> JsonValue {
        JsonValue::obj(vec![
            ("extraHomeDirs", JsonValue::Str(self.extra_home_dirs.clone())),
            (
                "showSingleAccountFlat",
                JsonValue::Bool(self.show_single_account_flat),
            ),
        ])
    }
}

pub fn sanitize_config(raw: Option<&JsonValue>) -> MultiHomeConfig {
    let mut cfg = MultiHomeConfig {
        extra_home_dirs: String::new(),
        show_single_account_flat: true,
    };
    let Some(obj) = raw.filter(|v| v.is_object()) else {
        return cfg;
    };
    if let Some(extra) = obj.get_str("extraHomeDirs") {
        cfg.extra_home_dirs = truncate_chars(extra.trim(), 512);
    }
    if let Some(flat) = obj.get_bool("showSingleAccountFlat") {
        cfg.show_single_account_flat = flat;
    }
    cfg
}

pub fn load_config(env: &HashMap<String, String>) -> MultiHomeConfig {
    sanitize_config(load_raw_config_json(env).as_ref())
}

// =============================== Path Safety ===============================

pub fn has_control_chars(value: &str) -> bool {
    value
        .chars()
        .any(|ch| (ch as u32) < 32 || (ch as u32) == 127)
}

pub fn is_safe_home_path(path: &Path, home: &Path) -> bool {
    let Ok(base) = fs::canonicalize(home) else {
        return false;
    };
    let Ok(target) = fs::canonicalize(path) else {
        return false;
    };
    let Ok(rel) = target.strip_prefix(&base) else {
        return false;
    };
    if let Some(Component::Normal(first)) = rel.components().next() {
        if let Some(first_str) = first.to_str() {
            if TCC_DIR_NAMES.contains(&first_str) {
                return false;
            }
        }
    }
    true
}

pub fn abbreviate_home(path: &Path, home: &Path) -> String {
    let base = home.to_string_lossy();
    let text = path.to_string_lossy();
    if text == base {
        return "~".to_string();
    }
    let trimmed_base = base.trim_end_matches('/');
    let prefix = format!("{}/", trimmed_base);
    if text.starts_with(&prefix) {
        return format!("~{}", &text[trimmed_base.len()..]);
    }
    text.into_owned()
}

/// Exact POSIX shell quoting matching Python `shlex.quote`.
pub fn shlex_quote(s: &str) -> String {
    if s.is_empty() {
        return "''".to_string();
    }
    let all_safe = s.bytes().all(|b| {
        matches!(
            b,
            b'A'..=b'Z'
                | b'a'..=b'z'
                | b'0'..=b'9'
                | b'_'
                | b'@'
                | b'%'
                | b'+'
                | b'='
                | b':'
                | b','
                | b'.'
                | b'/'
                | b'-'
        )
    });
    if all_safe {
        s.to_string()
    } else {
        format!("'{}'", s.replace('\'', "'\"'\"'"))
    }
}

// ================================ Discovery ================================

pub fn default_cli_search_dirs(home: &Path, env: &HashMap<String, String>) -> Vec<PathBuf> {
    let mut dirs: Vec<PathBuf> = CLI_EXTRA_DIRS.iter().map(|rel| home.join(rel)).collect();
    for sys in SYSTEM_PATH_DIRS {
        dirs.push(PathBuf::from(sys));
    }
    let raw_path = env
        .get("PATH")
        .cloned()
        .or_else(|| std::env::var("PATH").ok())
        .unwrap_or_default();
    for part in raw_path.split(':') {
        if !part.is_empty() {
            let p = PathBuf::from(part);
            if !dirs.contains(&p) {
                dirs.push(p);
            }
        }
    }
    dirs
}

pub fn find_cli(provider_key: &str, search_dirs: &[PathBuf]) -> Option<PathBuf> {
    let spec = find_provider(provider_key)?;
    for dir in search_dirs {
        let candidate = dir.join(spec.cli);
        if let Ok(meta) = fs::metadata(&candidate) {
            if meta.is_file() && (meta.permissions().mode() & 0o111) != 0 {
                return Some(candidate);
            }
        }
    }
    None
}

pub fn default_app_dirs(home: &Path) -> Vec<PathBuf> {
    vec![PathBuf::from("/Applications"), home.join("Applications")]
}

pub fn find_app_bundle(app_key: &str, app_dirs: &[PathBuf]) -> Option<PathBuf> {
    let (_, _, _, bundle_name) = find_app_entry(app_key)?;
    for dir in app_dirs {
        let candidate = dir.join(bundle_name);
        if candidate.is_dir() {
            return Some(candidate);
        }
    }
    None
}

fn has_marker(dir: &Path, markers: &[&str]) -> bool {
    markers.iter().any(|m| dir.join(m).exists())
}

fn list_children(root: &Path) -> Vec<PathBuf> {
    let Ok(entries) = fs::read_dir(root) else {
        return Vec::new();
    };
    let mut names: Vec<String> = entries
        .flatten()
        .filter_map(|e| e.file_name().into_string().ok())
        .collect();
    names.sort();

    let mut out = Vec::new();
    for name in names {
        if name.starts_with("._") || name == ".DS_Store" {
            continue;
        }
        let child = root.join(&name);
        if child.is_dir() {
            out.push(child);
            if out.len() >= MAX_CHILDREN_PER_ROOT {
                break;
            }
        }
    }
    out
}

pub fn parse_extra_dirs(raw: &str, home: &Path) -> Vec<PathBuf> {
    let mut out = Vec::new();
    for piece in raw.split(',') {
        let text = piece.trim();
        if text.is_empty() || has_control_chars(text) {
            continue;
        }
        let candidate = if text == "~" {
            home.to_path_buf()
        } else if let Some(rest) = text.strip_prefix("~/") {
            home.join(rest)
        } else {
            PathBuf::from(text)
        };
        if !candidate.is_absolute() {
            continue;
        }
        if !candidate.is_dir() || !is_safe_home_path(&candidate, home) {
            continue;
        }
        out.push(candidate);
    }
    out
}

#[derive(Clone, Debug)]
pub struct AccountInfo {
    pub provider: String,
    pub name: String,
    pub home: String,
    pub home_short: String,
    pub is_default: bool,
}

#[derive(Clone, Debug)]
pub struct AccountRow {
    pub info: AccountInfo,
    pub indented: bool,
    pub buttons: Vec<ButtonSpec>,
}

#[derive(Clone, Debug)]
pub struct ButtonSpec {
    pub label: String,
    pub kind: &'static str,
    pub action: &'static str,
    pub params: JsonValue,
    pub enabled: bool,
}

impl ButtonSpec {
    fn to_json(&self) -> JsonValue {
        JsonValue::obj(vec![
            ("label", JsonValue::Str(self.label.clone())),
            ("kind", JsonValue::Str(self.kind.to_string())),
            ("action", JsonValue::Str(self.action.to_string())),
            ("params", self.params.clone()),
            ("enabled", JsonValue::Bool(self.enabled)),
        ])
    }
}

#[derive(Clone, Debug)]
pub struct ProviderGroup {
    pub provider: String,
    pub name: String,
    pub account_count: usize,
    pub indented: bool,
    pub cli_installed: bool,
    pub apps_installed: Vec<String>,
    pub accounts: Vec<AccountRow>,
}

impl ProviderGroup {
    fn to_json(&self) -> JsonValue {
        let accounts_json: Vec<JsonValue> = self
            .accounts
            .iter()
            .map(|r| {
                JsonValue::obj(vec![
                    ("provider", JsonValue::Str(r.info.provider.clone())),
                    ("name", JsonValue::Str(r.info.name.clone())),
                    ("home", JsonValue::Str(r.info.home.clone())),
                    ("homeShort", JsonValue::Str(r.info.home_short.clone())),
                    ("isDefault", JsonValue::Bool(r.info.is_default)),
                    ("indented", JsonValue::Bool(r.indented)),
                    (
                        "buttons",
                        JsonValue::Array(r.buttons.iter().map(ButtonSpec::to_json).collect()),
                    ),
                ])
            })
            .collect();

        JsonValue::obj(vec![
            ("provider", JsonValue::Str(self.provider.clone())),
            ("name", JsonValue::Str(self.name.clone())),
            ("accountCount", JsonValue::Number(self.account_count as f64)),
            ("indented", JsonValue::Bool(self.indented)),
            ("cliInstalled", JsonValue::Bool(self.cli_installed)),
            (
                "appsInstalled",
                JsonValue::Array(
                    self.apps_installed
                        .iter()
                        .cloned()
                        .map(JsonValue::Str)
                        .collect(),
                ),
            ),
            ("accounts", JsonValue::Array(accounts_json)),
        ])
    }
}

pub fn discover_homes(
    config: &MultiHomeConfig,
    home: &Path,
    cli_dirs: &[PathBuf],
    app_dirs: &[PathBuf],
) -> HashMap<String, Vec<AccountInfo>> {
    let base_real = fs::canonicalize(home).unwrap_or_else(|_| home.to_path_buf());
    let mut found: HashMap<String, Vec<AccountInfo>> = PROVIDERS
        .iter()
        .map(|p| (p.key.to_string(), Vec::new()))
        .collect();
    let mut seen: HashMap<String, HashSet<PathBuf>> = PROVIDERS
        .iter()
        .map(|p| (p.key.to_string(), HashSet::new()))
        .collect();

    let mut add = |provider: &str, path: &Path, name: &str, is_default: bool| {
        let real = fs::canonicalize(path).unwrap_or_else(|_| path.to_path_buf());
        if let Some(set) = seen.get_mut(provider) {
            if !set.insert(real) {
                return;
            }
        }
        if let Some(list) = found.get_mut(provider) {
            list.push(AccountInfo {
                provider: provider.to_string(),
                name: name.to_string(),
                home: path.to_string_lossy().into_owned(),
                home_short: abbreviate_home(path, home),
                is_default,
            });
        }
    };

    // 1. Default HOME
    for spec in &PROVIDERS {
        let has_cli = find_cli(spec.key, cli_dirs).is_some();
        let has_app = spec
            .apps
            .iter()
            .any(|(ak, _, _)| find_app_bundle(ak, app_dirs).is_some());
        if has_cli || has_app || has_marker(home, spec.markers) {
            add(spec.key, home, "默认", true);
        }
    }

    // 2. Standard isolated roots inside $HOME
    for spec in &PROVIDERS {
        for rel in spec.roots {
            let root = home.join(rel);
            if !root.is_dir() || !is_safe_home_path(&root, home) {
                continue;
            }
            for child in list_children(&root) {
                if !is_safe_home_path(&child, home) {
                    continue;
                }
                if let Some(child_name) = child.file_name().and_then(|s| s.to_str()) {
                    add(spec.key, &child, child_name, false);
                }
            }
        }
    }

    // 3. Extra home dirs
    for root in parse_extra_dirs(&config.extra_home_dirs, home) {
        let mut candidates = vec![root.clone()];
        candidates.extend(list_children(&root));
        for child in candidates {
            if !is_safe_home_path(&child, home) {
                continue;
            }
            let child_real = fs::canonicalize(&child).unwrap_or_else(|_| child.clone());
            if child_real == base_real {
                continue;
            }
            let Some(child_name) = child.file_name().and_then(|s| s.to_str()) else {
                continue;
            };
            for spec in &PROVIDERS {
                if has_marker(&child, spec.markers) {
                    add(spec.key, &child, child_name, false);
                }
            }
        }
    }

    for spec in &PROVIDERS {
        if let Some(list) = found.get_mut(spec.key) {
            list.sort_by(|a, b| {
                (!a.is_default)
                    .cmp(&(!b.is_default))
                    .then_with(|| a.name.to_lowercase().cmp(&b.name.to_lowercase()))
            });
        }
    }

    found
}

fn build_buttons(
    spec: &ProviderSpec,
    acct: &AccountInfo,
    cli_ok: bool,
    app_ok: &HashMap<&'static str, bool>,
) -> Vec<ButtonSpec> {
    let mut buttons = vec![ButtonSpec {
        label: spec.cli_label.to_string(),
        kind: "cli",
        action: "launch_cli",
        params: JsonValue::obj(vec![
            ("provider", JsonValue::Str(spec.key.to_string())),
            ("home", JsonValue::Str(acct.home.clone())),
        ]),
        enabled: cli_ok,
    }];
    for &(ak, label, _) in spec.apps {
        buttons.push(ButtonSpec {
            label: label.to_string(),
            kind: "app",
            action: "launch_app",
            params: JsonValue::obj(vec![
                ("provider", JsonValue::Str(spec.key.to_string())),
                ("app", JsonValue::Str(ak.to_string())),
                ("home", JsonValue::Str(acct.home.clone())),
            ]),
            enabled: app_ok.get(ak).copied().unwrap_or(false),
        });
    }
    buttons
}

pub fn build_groups(
    config: &MultiHomeConfig,
    home: &Path,
    cli_dirs: &[PathBuf],
    app_dirs: &[PathBuf],
) -> Vec<ProviderGroup> {
    let homes = discover_homes(config, home, cli_dirs, app_dirs);
    let flat_single = config.show_single_account_flat;
    let mut groups = Vec::new();

    for spec in &PROVIDERS {
        let Some(accounts) = homes.get(spec.key).filter(|a| !a.is_empty()) else {
            continue;
        };
        let cli_ok = find_cli(spec.key, cli_dirs).is_some();
        let mut app_ok: HashMap<&'static str, bool> = HashMap::new();
        let mut apps_installed = Vec::new();
        for &(ak, _, _) in spec.apps {
            let ok = find_app_bundle(ak, app_dirs).is_some();
            app_ok.insert(ak, ok);
            if ok {
                apps_installed.push(ak.to_string());
            }
        }
        let multi = accounts.len() >= 2 || !flat_single;
        let rows: Vec<AccountRow> = accounts
            .iter()
            .map(|acct| AccountRow {
                info: acct.clone(),
                indented: multi,
                buttons: build_buttons(spec, acct, cli_ok, &app_ok),
            })
            .collect();

        groups.push(ProviderGroup {
            provider: spec.key.to_string(),
            name: spec.name.to_string(),
            account_count: accounts.len(),
            indented: multi,
            cli_installed: cli_ok,
            apps_installed,
            accounts: rows,
        });
    }
    groups
}

pub fn build_snapshot(
    config: &MultiHomeConfig,
    mode: &str,
    home: &Path,
    cli_dirs: &[PathBuf],
    app_dirs: &[PathBuf],
) -> JsonValue {
    let groups = build_groups(config, home, cli_dirs, app_dirs);
    let agent_count = groups.len();
    let isolated: usize = groups
        .iter()
        .flat_map(|g| g.accounts.iter())
        .filter(|a| !a.info.is_default)
        .count();
    let total_accounts: usize = groups.iter().map(|g| g.account_count).sum();
    let cli_count = groups.iter().filter(|g| g.cli_installed).count();
    let app_count: usize = groups.iter().map(|g| g.apps_installed.len()).sum();

    let mut items = Vec::new();
    for g in &groups {
        if g.indented {
            items.push(JsonValue::obj(vec![
                ("id", JsonValue::Str(format!("hdr-{}", g.provider))),
                ("label", JsonValue::Str(g.name.clone())),
                (
                    "detail",
                    JsonValue::Str(format!("{} 个账号", g.account_count)),
                ),
                ("tone", JsonValue::Str("accent".to_string())),
                ("kind", JsonValue::Str("header".to_string())),
                ("indented", JsonValue::Bool(false)),
            ]));
        }
        for acct in &g.accounts {
            let (label, detail) = if g.indented {
                (acct.info.name.clone(), acct.info.home_short.clone())
            } else {
                (g.name.clone(), acct.info.home_short.clone())
            };
            let any_enabled = acct.buttons.iter().any(|b| b.enabled);
            items.push(JsonValue::obj(vec![
                (
                    "id",
                    JsonValue::Str(format!("acct-{}-{}", g.provider, acct.info.name)),
                ),
                ("label", JsonValue::Str(label)),
                ("detail", JsonValue::Str(detail)),
                (
                    "tone",
                    JsonValue::Str(if any_enabled { "ok" } else { "neutral" }.to_string()),
                ),
                ("kind", JsonValue::Str("account".to_string())),
                ("provider", JsonValue::Str(g.provider.clone())),
                ("indented", JsonValue::Bool(g.indented)),
                (
                    "buttons",
                    JsonValue::Array(acct.buttons.iter().map(ButtonSpec::to_json).collect()),
                ),
                ("action", JsonValue::Str("open_home".to_string())),
                (
                    "params",
                    JsonValue::obj(vec![("home", JsonValue::Str(acct.info.home.clone()))]),
                ),
            ]));
        }
    }

    let (summary, badge, tone) = if agent_count == 0 {
        (
            "未发现已安装的智能体 CLI / App 或隔离 Home 账号".to_string(),
            "未发现".to_string(),
            "neutral",
        )
    } else {
        (
            format!(
                "{} 个智能体 · {} 个账号（{} 个隔离 Home）",
                agent_count, total_accounts, isolated
            ),
            format!("{} 账号", total_accounts),
            if isolated > 0 { "ok" } else { "accent" },
        )
    };

    let metrics = vec![
        JsonValue::obj(vec![
            ("label", JsonValue::Str("已发现智能体".to_string())),
            ("value", JsonValue::Str(agent_count.to_string())),
            (
                "tone",
                JsonValue::Str(if agent_count > 0 { "accent" } else { "neutral" }.to_string()),
            ),
        ]),
        JsonValue::obj(vec![
            ("label", JsonValue::Str("隔离 Home 账号".to_string())),
            ("value", JsonValue::Str(isolated.to_string())),
            (
                "tone",
                JsonValue::Str(if isolated > 0 { "ok" } else { "neutral" }.to_string()),
            ),
        ]),
        JsonValue::obj(vec![
            ("label", JsonValue::Str("可用 CLI / APP".to_string())),
            (
                "value",
                JsonValue::Str(format!("{} / {}", cli_count, app_count)),
            ),
            (
                "tone",
                JsonValue::Str(
                    if cli_count > 0 || app_count > 0 {
                        "accent"
                    } else {
                        "neutral"
                    }
                    .to_string(),
                ),
            ),
        ]),
    ];

    let state = if mode == "workbench" {
        JsonValue::obj(vec![
            (
                "groups",
                JsonValue::Array(groups.iter().map(ProviderGroup::to_json).collect()),
            ),
            ("agentCount", JsonValue::Number(agent_count as f64)),
            ("isolatedCount", JsonValue::Number(isolated as f64)),
            ("cliCount", JsonValue::Number(cli_count as f64)),
            ("appCount", JsonValue::Number(app_count as f64)),
        ])
    } else {
        JsonValue::obj(vec![
            ("agentCount", JsonValue::Number(agent_count as f64)),
            ("isolatedCount", JsonValue::Number(isolated as f64)),
            ("accountCount", JsonValue::Number(total_accounts as f64)),
        ])
    };

    JsonValue::obj(vec![
        ("badge", JsonValue::Str(badge)),
        ("tone", JsonValue::Str(tone.to_string())),
        ("summary", JsonValue::Str(summary)),
        ("metrics", JsonValue::Array(metrics)),
        ("items", JsonValue::Array(items)),
        ("updatedAt", JsonValue::Str(now_iso8601_local())),
        ("config", config.to_json()),
        ("state", state),
    ])
}

// ================================= Actions =================================

pub fn validate_home(raw: Option<&JsonValue>, home: &Path) -> Result<PathBuf, String> {
    let Some(s) = raw.and_then(JsonValue::as_str).map(str::trim) else {
        return Err("缺少 home 参数".to_string());
    };
    if s.is_empty() {
        return Err("缺少 home 参数".to_string());
    }
    if has_control_chars(s) {
        return Err("拒绝：home 含控制字符".to_string());
    }
    let path = if s == "~" {
        home.to_path_buf()
    } else if let Some(rest) = s.strip_prefix("~/") {
        home.join(rest)
    } else {
        PathBuf::from(s)
    };
    if !path.is_absolute() {
        return Err("拒绝：home 必须为绝对路径".to_string());
    }
    if !path.is_dir() {
        return Err("拒绝：home 目录不存在".to_string());
    }
    if !is_safe_home_path(&path, home) {
        return Err("拒绝：home 必须位于当前用户 HOME 内且不含 TCC 目录".to_string());
    }
    Ok(path)
}

fn resolve_cache_dir(env: &HashMap<String, String>) -> PathBuf {
    if let Some(raw) = env
        .get("EDGEDECK_WIDGET_CACHE_DIR")
        .map(|s| s.trim())
        .filter(|s| !s.is_empty())
    {
        return PathBuf::from(raw);
    }
    if let Some(tmp) = env
        .get("TMPDIR")
        .map(|s| s.trim())
        .filter(|s| !s.is_empty())
    {
        return PathBuf::from(tmp);
    }
    std::env::temp_dir()
}

pub fn write_launcher(cli_path: &Path, target_home: &Path, cache_dir: &Path) -> Result<PathBuf, String> {
    fs::create_dir_all(cache_dir).map_err(|e| e.to_string())?;

    // Prune multihome-*.command files older than 3600s
    let cutoff = SystemTime::now()
        .checked_sub(Duration::from_secs(3600))
        .unwrap_or(SystemTime::UNIX_EPOCH);
    if let Ok(entries) = fs::read_dir(cache_dir) {
        for entry in entries.flatten() {
            let p = entry.path();
            let Some(name) = p.file_name().and_then(|s| s.to_str()) else {
                continue;
            };
            if name.starts_with("multihome-") && name.ends_with(".command") {
                if let Ok(meta) = fs::metadata(&p) {
                    if let Ok(mtime) = meta.modified() {
                        if mtime < cutoff {
                            let _ = fs::remove_file(&p);
                        }
                    }
                }
            }
        }
    }

    let pid = std::process::id();
    let seq = LAUNCHER_SEQ.fetch_add(1, Ordering::Relaxed);
    let nanos = SystemTime::now()
        .duration_since(SystemTime::UNIX_EPOCH)
        .map(|d| d.subsec_nanos())
        .unwrap_or(0);
    let launcher_path = cache_dir.join(format!("multihome-{}-{}-{}.command", pid, nanos, seq));

    let home_quoted = shlex_quote(&target_home.to_string_lossy());
    let cli_quoted = shlex_quote(&cli_path.to_string_lossy());
    let script = format!(
        "#!/bin/zsh\nexport HOME={}\ncd \"$HOME\" 2>/dev/null || true\nexec {}\n",
        home_quoted, cli_quoted
    );

    let mut file = OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o700)
        .open(&launcher_path)
        .map_err(|e| e.to_string())?;
    file.write_all(script.as_bytes())
        .map_err(|e| e.to_string())?;
    file.flush().map_err(|e| e.to_string())?;
    fs::set_permissions(&launcher_path, fs::Permissions::from_mode(0o700))
        .map_err(|e| e.to_string())?;

    Ok(launcher_path)
}

fn sorted_cli_allowlist() -> Vec<JsonValue> {
    let mut keys: Vec<&str> = PROVIDERS.iter().map(|p| p.key).collect();
    keys.sort();
    keys.into_iter()
        .map(|k| JsonValue::Str(k.to_string()))
        .collect()
}

fn sorted_app_allowlist() -> Vec<JsonValue> {
    let mut keys: Vec<&str> = PROVIDERS
        .iter()
        .flat_map(|p| p.apps.iter().map(|(ak, _, _)| *ak))
        .collect();
    keys.sort();
    keys.into_iter()
        .map(|k| JsonValue::Str(k.to_string()))
        .collect()
}

pub fn action_launch_cli(
    params: &JsonValue,
    home: &Path,
    cache_dir: &Path,
    cli_dirs: &[PathBuf],
    dry_run: bool,
) -> (i32, JsonValue) {
    let raw_prov = params
        .get_str("provider")
        .map(|s| s.trim().to_ascii_lowercase())
        .unwrap_or_default();
    let Some(spec) = find_provider(&raw_prov) else {
        return (
            2,
            JsonValue::obj(vec![
                ("ok", JsonValue::Bool(false)),
                (
                    "error",
                    JsonValue::Str("拒绝：仅允许白名单智能体".to_string()),
                ),
                ("allowed", JsonValue::Array(sorted_cli_allowlist())),
            ]),
        );
    };

    let target = match validate_home(params.get("home"), home) {
        Ok(p) => p,
        Err(err) => {
            return (
                2,
                JsonValue::obj(vec![
                    ("ok", JsonValue::Bool(false)),
                    ("error", JsonValue::Str(err)),
                ]),
            );
        }
    };

    let Some(cli_path) = find_cli(spec.key, cli_dirs) else {
        return (
            1,
            JsonValue::obj(vec![
                ("ok", JsonValue::Bool(false)),
                (
                    "error",
                    JsonValue::Str(format!("未找到 {} 命令行工具", spec.cli)),
                ),
            ]),
        );
    };

    let launcher = match write_launcher(&cli_path, &target, cache_dir) {
        Ok(p) => p,
        Err(_) => {
            return (
                1,
                JsonValue::obj(vec![
                    ("ok", JsonValue::Bool(false)),
                    (
                        "error",
                        JsonValue::Str("无法写入临时启动脚本".to_string()),
                    ),
                ]),
            );
        }
    };

    if !dry_run {
        let launcher_str = launcher.to_string_lossy().into_owned();
        let ok = run_cmd_bounded(OPEN_BIN, &[launcher_str.as_str()], Duration::from_secs(5))
            .map(|o| o.code == 0)
            .unwrap_or(false);
        if !ok {
            return (
                1,
                JsonValue::obj(vec![
                    ("ok", JsonValue::Bool(false)),
                    (
                        "error",
                        JsonValue::Str(format!("拉起 {} CLI 失败", spec.name)),
                    ),
                ]),
            );
        }
    }

    (
        0,
        JsonValue::obj(vec![
            ("ok", JsonValue::Bool(true)),
            ("provider", JsonValue::Str(spec.key.to_string())),
            (
                "message",
                JsonValue::Str(format!(
                    "已在终端拉起 {}（{}）",
                    spec.cli,
                    abbreviate_home(&target, home)
                )),
            ),
        ]),
    )
}

pub fn action_launch_app(
    params: &JsonValue,
    home: &Path,
    app_dirs: &[PathBuf],
    dry_run: bool,
) -> (i32, JsonValue) {
    let raw_prov = params
        .get_str("provider")
        .map(|s| s.trim().to_ascii_lowercase())
        .unwrap_or_default();
    if find_provider(&raw_prov).is_none() {
        return (
            2,
            JsonValue::obj(vec![
                ("ok", JsonValue::Bool(false)),
                (
                    "error",
                    JsonValue::Str("拒绝：仅允许白名单智能体".to_string()),
                ),
                ("allowed", JsonValue::Array(sorted_cli_allowlist())),
            ]),
        );
    }

    let raw_app = params
        .get_str("app")
        .map(|s| s.trim().to_ascii_lowercase())
        .unwrap_or_default();
    let Some((owner_prov, app_key, _, bundle_name)) = find_app_entry(&raw_app) else {
        return (
            2,
            JsonValue::obj(vec![
                ("ok", JsonValue::Bool(false)),
                (
                    "error",
                    JsonValue::Str("拒绝：仅允许白名单桌面应用".to_string()),
                ),
                ("allowed", JsonValue::Array(sorted_app_allowlist())),
            ]),
        );
    };

    if owner_prov != raw_prov {
        return (
            2,
            JsonValue::obj(vec![
                ("ok", JsonValue::Bool(false)),
                (
                    "error",
                    JsonValue::Str("拒绝：应用与智能体不匹配".to_string()),
                ),
            ]),
        );
    }

    let target = match validate_home(params.get("home"), home) {
        Ok(p) => p,
        Err(err) => {
            return (
                2,
                JsonValue::obj(vec![
                    ("ok", JsonValue::Bool(false)),
                    ("error", JsonValue::Str(err)),
                ]),
            );
        }
    };

    let Some(bundle) = find_app_bundle(app_key, app_dirs) else {
        return (
            1,
            JsonValue::obj(vec![
                ("ok", JsonValue::Bool(false)),
                (
                    "error",
                    JsonValue::Str(format!(
                        "未在 /Applications 或 ~/Applications 找到 {}",
                        bundle_name
                    )),
                ),
            ]),
        );
    };

    let app_display_name = bundle_name.strip_suffix(".app").unwrap_or(bundle_name);
    let base_real = fs::canonicalize(home).unwrap_or_else(|_| home.to_path_buf());
    let target_real = fs::canonicalize(&target).unwrap_or_else(|_| target.clone());
    let is_default = target_real == base_real;

    if !dry_run {
        let bundle_str = bundle.to_string_lossy().into_owned();
        let env_arg = format!("HOME={}", target.to_string_lossy());
        let ok = if is_default {
            run_cmd_bounded(
                OPEN_BIN,
                &["-a", bundle_str.as_str()],
                Duration::from_secs(5),
            )
        } else {
            run_cmd_bounded(
                OPEN_BIN,
                &["-n", "--env", env_arg.as_str(), "-a", bundle_str.as_str()],
                Duration::from_secs(5),
            )
        }
        .map(|o| o.code == 0)
        .unwrap_or(false);

        if !ok {
            return (
                1,
                JsonValue::obj(vec![
                    ("ok", JsonValue::Bool(false)),
                    (
                        "error",
                        JsonValue::Str(format!("打开 {} 失败", app_display_name)),
                    ),
                ]),
            );
        }
    }

    (
        0,
        JsonValue::obj(vec![
            ("ok", JsonValue::Bool(true)),
            ("provider", JsonValue::Str(raw_prov)),
            ("app", JsonValue::Str(app_key.to_string())),
            (
                "message",
                JsonValue::Str(format!(
                    "已打开 {}（{}）",
                    app_display_name,
                    abbreviate_home(&target, home)
                )),
            ),
        ]),
    )
}

pub fn action_open_home(params: &JsonValue, home: &Path, dry_run: bool) -> (i32, JsonValue) {
    let target = match validate_home(params.get("home"), home) {
        Ok(p) => p,
        Err(err) => {
            return (
                2,
                JsonValue::obj(vec![
                    ("ok", JsonValue::Bool(false)),
                    ("error", JsonValue::Str(err)),
                ]),
            );
        }
    };

    if !dry_run {
        let target_str = target.to_string_lossy().into_owned();
        let ok = run_cmd_bounded(OPEN_BIN, &[target_str.as_str()], Duration::from_secs(5))
            .map(|o| o.code == 0)
            .unwrap_or(false);
        if !ok {
            return (
                1,
                JsonValue::obj(vec![
                    ("ok", JsonValue::Bool(false)),
                    ("error", JsonValue::Str("打开目录失败".to_string())),
                ]),
            );
        }
    }

    (
        0,
        JsonValue::obj(vec![
            ("ok", JsonValue::Bool(true)),
            (
                "message",
                JsonValue::Str(format!(
                    "已在访达中打开 {}",
                    abbreviate_home(&target, home)
                )),
            ),
        ]),
    )
}

// ================================== CLI ====================================

pub fn dispatch(argv: &[String], env: &HashMap<String, String>) -> (i32, JsonValue) {
    let mut action = "status".to_string();
    let mut action_set = false;
    let mut mode = "card".to_string();
    let mut home_override: Option<PathBuf> = None;
    let mut custom_cli_dirs: Vec<PathBuf> = Vec::new();
    let mut custom_app_dirs: Vec<PathBuf> = Vec::new();
    let mut cache_override: Option<PathBuf> = None;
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
            "--home-dir" => {
                if let Some(val) = argv.get(i + 1) {
                    home_override = Some(PathBuf::from(val));
                    i += 2;
                } else {
                    i += 1;
                }
            }
            "--cli-dir" => {
                if let Some(val) = argv.get(i + 1) {
                    custom_cli_dirs.push(PathBuf::from(val));
                    i += 2;
                } else {
                    i += 1;
                }
            }
            "--app-dir" => {
                if let Some(val) = argv.get(i + 1) {
                    custom_app_dirs.push(PathBuf::from(val));
                    i += 2;
                } else {
                    i += 1;
                }
            }
            "--cache-dir" => {
                if let Some(val) = argv.get(i + 1) {
                    cache_override = Some(PathBuf::from(val));
                    i += 2;
                } else {
                    i += 1;
                }
            }
            "--dry-run" => {
                cli_dry_run = true;
                i += 1;
            }
            other if !other.starts_with('-') && !action_set => {
                let trimmed = other.trim();
                if !trimmed.is_empty() {
                    action = trimmed.to_string();
                    action_set = true;
                }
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
                ("error", JsonValue::Str(format!("Unknown mode: {}", mode))),
            ]),
        );
    }

    let home = home_override.unwrap_or_else(|| home_dir_from_env(env));
    let config = load_config(env);
    let params = load_params_json(env);
    let dry_run = cli_dry_run || is_dry_run(&params, env);

    let cli_dirs = if !custom_cli_dirs.is_empty() {
        custom_cli_dirs
    } else {
        default_cli_search_dirs(&home, env)
    };
    let app_dirs = if !custom_app_dirs.is_empty() {
        custom_app_dirs
    } else {
        default_app_dirs(&home)
    };
    let cache_dir = cache_override.unwrap_or_else(|| resolve_cache_dir(env));

    match action.as_str() {
        "status" | "refresh" => (
            0,
            build_snapshot(&config, &mode, &home, &cli_dirs, &app_dirs),
        ),
        "launch_cli" => action_launch_cli(&params, &home, &cache_dir, &cli_dirs, dry_run),
        "launch_app" => action_launch_app(&params, &home, &app_dirs, dry_run),
        "open_home" => action_open_home(&params, &home, dry_run),
        other => (
            2,
            JsonValue::obj(vec![
                ("ok", JsonValue::Bool(false)),
                (
                    "error",
                    JsonValue::Str(format!("Unknown action: {}", other)),
                ),
                (
                    "supportedActions",
                    JsonValue::Array(vec![
                        JsonValue::Str("status".to_string()),
                        JsonValue::Str("refresh".to_string()),
                        JsonValue::Str("launch_cli".to_string()),
                        JsonValue::Str("launch_app".to_string()),
                        JsonValue::Str("open_home".to_string()),
                    ]),
                ),
            ]),
        ),
    }
}
