//! `edgedeck-rs` — MicroShell-RS L1 Performance Core for EdgeDeck.
//!
//! Zero external crates (`std` + macOS `libSystem.B.dylib` / `libsqlite3.dylib` only):
//! - `sha256`: Pure Rust FIPS 180-4 SHA-256
//! - `json`: RFC 8259 JSON parser, ordered DOM & serializer
//! - `plist`: Binary (`bplist00`) & XML v1.0 Apple Property List reader
//! - `tree_hash`: Content-addressed deterministic tree SHA-256 & symlink escape guard
//! - `validator`: Zero-exec `< 5 ms` static validator for `manifest.json` v2 & `skin.json` v1
//! - `html_radar`: Millisecond directory radar for `html-workbench-radar`
//! - `project_discovery`: Millisecond multi-agent SQLite/JSONL/Git radar for `project-discovery`
//! - `task_manager`: Millisecond zero-TCC process/memory bundle aggregator for `mac-task-manager`
//! - `agent_sessions`: Millisecond multi-agent active session & Left-Dock badge radar for `agent-sessions-radar`
//! - `repo_radar`: Millisecond RepoAtlas v2 local Git + `gh` graph radar for `github-repo-radar`
//! - `clipboard_history`: Millisecond atomic `0600` clipboard ledger & `pbcopy` engine for `clipboard-history`
//! - `activity_heatmap`: Millisecond zero-subprocess activity grid & app uptime engine for `mac-activity-heatmap`
//! - `proxy_radar`: Millisecond ProxyBridge plist & Mihomo Unix/loopback prober for `proxy-rules-radar`
//! - `multi_home`: Millisecond multi-account agent matrix & launcher engine for `multi-home-accounts`

pub mod activity_heatmap;
pub mod agent_sessions;
pub mod clipboard_history;
pub mod darwin_proc;
pub mod html_radar;
pub mod json;
pub mod multi_home;
pub mod plist;
pub mod project_discovery;
pub mod proxy_radar;
pub mod repo_radar;
pub mod sha256;
pub mod sqlite;
pub mod task_manager;
pub mod time_util;
pub mod tree_hash;
pub mod validator;
