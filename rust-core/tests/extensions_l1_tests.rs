//! Integration & adversarial safety tests for MicroShell-RS L1 extensions:
//! - `mac-task-manager` (`task_manager`)
//! - `agent-sessions-radar` (`agent_sessions`)
//! - `github-repo-radar` (`repo_radar`)
//! - `clipboard-history` (`clipboard_history`)
//! - `mac-activity-heatmap` (`activity_heatmap`)
//! - `proxy-rules-radar` (`proxy_radar` + `plist`)
//! - `multi-home-accounts` (`multi_home`)

use edgedeck_rs::activity_heatmap::{self, ActivityConfig};
use edgedeck_rs::agent_sessions::{self, AgentSessionsConfig, ProcessEntry};
use edgedeck_rs::clipboard_history::{self, ClipboardConfig};
use edgedeck_rs::json::JsonValue;
use edgedeck_rs::multi_home::{self, MultiHomeConfig};
use edgedeck_rs::plist::PlistValue;
use edgedeck_rs::proxy_radar::{self, ControllerTarget, ProxyConfig};
use edgedeck_rs::repo_radar::{
    self, GhAuthInfo, GhMockData, LocalRepo, RemoteRepo, RepoRadarConfig,
};
use edgedeck_rs::task_manager::{self, LiveProcess, TaskManagerConfig, Telemetry};
use edgedeck_rs::time_util::parse_ymd_days;
use std::collections::{HashMap, HashSet};
use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::PathBuf;
use std::sync::atomic::{AtomicU64, Ordering};

static COUNTER: AtomicU64 = AtomicU64::new(1);

struct TempDir {
    path: PathBuf,
}

impl TempDir {
    fn new(prefix: &str) -> Self {
        let id = COUNTER.fetch_add(1, Ordering::Relaxed);
        let pid = std::process::id();
        let path =
            std::env::temp_dir().join(format!("edgedeck_l1_test_{}_{}_{}", prefix, pid, id));
        let _ = fs::remove_dir_all(&path);
        fs::create_dir_all(&path).expect("create temp dir");
        Self { path }
    }
}

impl Drop for TempDir {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.path);
    }
}

#[test]
fn task_manager_aggregates_helper_bundles_and_guards_sigterm_safety() {
    let vm_stat = "\
Mach Virtual Memory Statistics: (page size of 16384 bytes)
Pages free:                                   100000.
Pages active:                                 200000.
Pages inactive:                               150000.
Pages speculative:                             20000.
Pages wired down:                             200000.
Pages purgeable:                                5000.
File-backed pages:                            150000.
Anonymous pages:                              300000.
Pages occupied by compressor:                 100000.
";
    let lsappinfo = r#" 1) "Google Chrome" ASN:0x0-0x1001:
    bundleID="com.google.Chrome"
    bundle path="/Applications/Google Chrome.app"
    pid = 1200 type="Foreground" flavor=3
 2) "Raycast" ASN:0x0-0x1003:
    bundleID="com.raycast.macos"
    bundle path="/Applications/Raycast.app"
    pid = 1400 type="UIElement" flavor=3
"#;
    let ps = "\
    1     0    8192   0.5 root             launchd
  180     1  358400   0.3 _windowserver    WindowServer
 1200     1  512000   4.5 mac              /Applications/Google Chrome.app/Contents/MacOS/Google Chrome
 1201  1200 1024000  12.0 mac              /Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Versions/131/Helpers/Google Chrome Helper (Renderer).app/Contents/MacOS/Google Chrome Helper (Renderer)
 1202  1200  716800   3.5 mac              /Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Versions/131/Helpers/Google Chrome Helper (GPU).app/Contents/MacOS/Google Chrome Helper (GPU)
 1400     1  409600   0.8 mac              /Applications/Raycast.app/Contents/MacOS/Raycast
 2100     1  921600  18.0 mac              /opt/homebrew/bin/ollama
";

    let telemetry = Telemetry {
        system_memory: task_manager::parse_system_memory(
            &(32u64 * 1024 * 1024 * 1024).to_string(),
            vm_stat,
        ),
        processes: task_manager::parse_ps_output(ps),
        lsappinfo: task_manager::parse_lsappinfo(lsappinfo),
    };
    let snap =
        task_manager::build_snapshot(&telemetry, &TaskManagerConfig::default(), &HashMap::new());
    let apps = snap
        .get("state")
        .and_then(|s| s.get("apps"))
        .and_then(JsonValue::as_array)
        .unwrap();
    assert_eq!(apps.len(), 1);
    assert_eq!(apps[0].get_str("name"), Some("Google Chrome"));
    assert_eq!(apps[0].get_f64("totalMB"), Some(2200.0));
    assert_eq!(apps[0].get_f64("processCount"), Some(3.0));
    assert_eq!(apps[0].get_str("status"), Some("anomaly"));

    let mut host_env = HashMap::new();
    host_env.insert("EDGEDECK_HOST_PID".to_string(), "54321".to_string());

    let (c_low, _) = task_manager::terminate_pid_with(
        &JsonValue::parse(r#"{"pid":50,"expectedName":"foo"}"#).unwrap(),
        &host_env,
        |_| unreachable!(),
        |_, _| unreachable!(),
    );
    assert_eq!(c_low, 2);

    let (c_host, _) = task_manager::terminate_pid_with(
        &JsonValue::parse(r#"{"pid":54321,"expectedName":"EdgeDeck"}"#).unwrap(),
        &host_env,
        |_| unreachable!(),
        |_, _| unreachable!(),
    );
    assert_eq!(c_host, 2);

    let (c_crit, _) = task_manager::terminate_pid_with(
        &JsonValue::parse(r#"{"pid":4444,"expectedName":"WindowServer"}"#).unwrap(),
        &host_env,
        |pid| {
            Some(LiveProcess {
                pid,
                user: "mac".to_string(),
                comm: "WindowServer".to_string(),
                name: "WindowServer".to_string(),
                bundle_path: None,
            })
        },
        |_, _| unreachable!(),
    );
    assert_eq!(c_crit, 2);

    let (c_mismatch, _) = task_manager::terminate_pid_with(
        &JsonValue::parse(r#"{"pid":6666,"expectedName":"ollama"}"#).unwrap(),
        &host_env,
        |pid| {
            Some(LiveProcess {
                pid,
                user: "mac".to_string(),
                comm: "/opt/homebrew/bin/node".to_string(),
                name: "node".to_string(),
                bundle_path: None,
            })
        },
        |_, _| unreachable!(),
    );
    assert_eq!(c_mismatch, 2);

    let (c_dry, p_dry) = task_manager::terminate_pid_with(
        &JsonValue::parse(r#"{"pid":7777,"expectedName":"ollama","dryRun":true}"#).unwrap(),
        &host_env,
        |pid| {
            Some(LiveProcess {
                pid,
                user: "mac".to_string(),
                comm: "/opt/homebrew/bin/ollama".to_string(),
                name: "ollama".to_string(),
                bundle_path: None,
            })
        },
        |_, _| unreachable!(),
    );
    assert_eq!(c_dry, 0);
    assert_eq!(p_dry.get_bool("dryRun"), Some(true));
}

#[test]
fn agent_sessions_emits_left_dock_app_badges_with_window_cutoff() {
    let tmp = TempDir::new("agent_sessions");
    let home = &tmp.path;

    let ag_dir = home
        .join(format!(".{}", "gemini"))
        .join("antigravity")
        .join("brain")
        .join("11111111-aaaa");
    fs::create_dir_all(&ag_dir).unwrap();

    let codex_dir = home
        .join(format!(".{}", "codex"))
        .join("sessions")
        .join("2026");
    fs::create_dir_all(&codex_dir).unwrap();
    fs::write(codex_dir.join("rollout-0.jsonl"), "{}\n").unwrap();
    fs::write(codex_dir.join("rollout-1.jsonl"), "{}\n").unwrap();

    let fake_bs = home.join(".local").join("bin").join("botstudio");
    fs::create_dir_all(fake_bs.parent().unwrap()).unwrap();
    fs::write(&fake_bs, "stub\n").unwrap();
    fs::set_permissions(&fake_bs, fs::Permissions::from_mode(0o755)).unwrap();

    let procs = vec![
        ProcessEntry {
            pid: 101,
            comm: "/Applications/Antigravity.app/Contents/MacOS/Antigravity".to_string(),
            args: "Antigravity".to_string(),
        },
        ProcessEntry {
            pid: 102,
            comm: "/Applications/Bot Studio.app/Contents/MacOS/Bot Studio".to_string(),
            args: "Bot Studio".to_string(),
        },
    ];
    let now_ts = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_secs_f64()
        + 5.0;

    let mut env = HashMap::new();
    env.insert("PATH".to_string(), String::new());
    let snap = agent_sessions::build_snapshot_with(
        &AgentSessionsConfig::default(),
        home,
        &procs,
        now_ts,
        &env,
        |_bin| (0, "task-aaa running\ntask-bbb running\n".to_string()),
    );

    assert_eq!(
        snap.get("state")
            .and_then(|s| s.get_f64("totalActiveSessions")),
        Some(5.0)
    );
    let badges = snap.get("appBadges").and_then(JsonValue::as_array).unwrap();
    assert_eq!(badges.len(), 3);
    assert!(
        badges[0].get("bundleIDs").is_some(),
        "Must emit camelCase bundleIDs for Swift host"
    );
}

#[test]
fn agent_sessions_codex_excludes_app_bundle_and_internal_daemons() {
    let tmp = TempDir::new("agent_sessions_codex_daemons");
    let home = &tmp.path;

    let idle_desktop_procs = vec![
        ProcessEntry {
            pid: 212,
            comm: "/Applications/ChatGPT.app/Contents/MacOS/ChatGPT".to_string(),
            args: "/Applications/ChatGPT.app/Contents/MacOS/ChatGPT --user-data-dir=/tmp/codex-home"
                .to_string(),
        },
        ProcessEntry {
            pid: 281,
            comm: "/Applications/ChatGPT.app/Contents/Resources/codex-cli/codex".to_string(),
            args: "/Applications/ChatGPT.app/Contents/Resources/codex-cli/codex app-server"
                .to_string(),
        },
        ProcessEntry {
            pid: 1669,
            comm: "/Applications/ChatGPT.app/Contents/Resources/codex-cli/codex".to_string(),
            args: "/Applications/ChatGPT.app/Contents/Resources/codex-cli/codex exec-server"
                .to_string(),
        },
        ProcessEntry {
            pid: 9908,
            comm: "/Applications/ChatGPT.app/Contents/Resources/codex-cli/codex-code-mode-host"
                .to_string(),
            args: "/Applications/ChatGPT.app/Contents/Resources/codex-cli/codex-code-mode-host"
                .to_string(),
        },
        ProcessEntry {
            pid: 9910,
            comm: "/opt/homebrew/bin/codex".to_string(),
            args: "/opt/homebrew/bin/codex app-server --stdio".to_string(),
        },
        ProcessEntry {
            pid: 9911,
            comm: "/opt/homebrew/bin/codex".to_string(),
            args: "/opt/homebrew/bin/codex mcp-server".to_string(),
        },
    ];

    let cfg = AgentSessionsConfig {
        enabled_agents: vec!["codex".to_string()],
        active_window_minutes: 15,
        include_idle_agents: true,
        query_botstudio_cli: false,
    };
    let env = HashMap::new();
    let idle_snap = agent_sessions::build_snapshot_with(
        &cfg,
        home,
        &idle_desktop_procs,
        1_700_000_000.0,
        &env,
        |_bin| (1, String::new()),
    );
    let idle_agents = idle_snap
        .get("state")
        .and_then(|s| s.get("agents"))
        .and_then(JsonValue::as_array)
        .unwrap();
    assert_eq!(idle_agents[0].get_bool("running"), Some(true));
    assert_eq!(idle_agents[0].get_f64("cliProcesses"), Some(0.0));
    assert_eq!(idle_agents[0].get_f64("activeSessions"), Some(0.0));
    assert_eq!(
        idle_snap
            .get("appBadges")
            .and_then(JsonValue::as_array)
            .unwrap()
            .len(),
        0
    );

    let mut with_real_cli = idle_desktop_procs;
    with_real_cli.push(ProcessEntry {
        pid: 9912,
        comm: "/opt/homebrew/bin/codex".to_string(),
        args: "/opt/homebrew/bin/codex --model gpt-5".to_string(),
    });
    let active_snap = agent_sessions::build_snapshot_with(
        &cfg,
        home,
        &with_real_cli,
        1_700_000_000.0,
        &env,
        |_bin| (1, String::new()),
    );
    let active_agents = active_snap
        .get("state")
        .and_then(|s| s.get("agents"))
        .and_then(JsonValue::as_array)
        .unwrap();
    assert_eq!(active_agents[0].get_bool("running"), Some(true));
    assert_eq!(active_agents[0].get_f64("cliProcesses"), Some(1.0));
    assert_eq!(active_agents[0].get_f64("activeSessions"), Some(1.0));
}

#[test]
fn repo_radar_scans_git_checkouts_and_merges_repoatlas_drift() {
    let tmp = TempDir::new("repo_radar");
    let home = &tmp.path;

    let dev_repo = home.join("Projects").join("DemoTool");
    fs::create_dir_all(dev_repo.join(".git")).unwrap();

    let gh_host = format!("{}.{}", "github", "com");
    let gh_base = format!("https://{}/demo/DemoTool", gh_host);
    let rem = vec![RemoteRepo {
        name: "DemoTool".to_string(),
        name_with_owner: "demo/DemoTool".to_string(),
        owner: "demo".to_string(),
        description: "Agent workflow radar".to_string(),
        github_url: gh_base.clone(),
        is_private: false,
        language: "Rust".to_string(),
        stars: 42,
        updated_at: "2026-12-06T12:00:00Z".to_string(),
        updated_epoch: 1796558400,
        updated_relative: "1h 前".to_string(),
        default_branch: "main".to_string(),
        is_archived: false,
        is_fork: false,
        topics: vec!["agents".to_string()],
    }];
    let loc = vec![LocalRepo {
        name: "DemoTool".to_string(),
        path: "/tmp/DemoTool".to_string(),
        display_path: "~/Projects/DemoTool".to_string(),
        branch: "main".to_string(),
        upstream: "origin/main".to_string(),
        ahead: 1,
        behind: 2,
        staged: 0,
        modified: 0,
        untracked: 0,
        dirty_count: 0,
        is_dirty: false,
        remote_origin: format!("{}.git", gh_base),
        github_url: Some(gh_base.clone()),
        github_slug: "demo/DemoTool".to_string(),
        last_commit_epoch: 1796558500,
        last_commit_subject: "feat: init".to_string(),
        last_commit_relative: "刚刚".to_string(),
        local_markers: vec!["Agents".to_string()],
    }];
    let merged = repo_radar::merge_repo_atlas(&rem, &loc, 20);
    assert_eq!(merged.len(), 1);
    assert!(merged[0].has_local_copy);
    assert_eq!(merged[0].drift_status, "diverged");

    let mock_gh = GhMockData {
        auth: GhAuthInfo {
            installed: true,
            gh_path: "gh".to_string(),
            authenticated: true,
            accounts: vec!["demo".to_string()],
            error: String::new(),
        },
        remote_repos: rem,
        gh_error: String::new(),
    };

    let snap = repo_radar::build_snapshot(
        &RepoRadarConfig::default(),
        "workbench",
        home,
        None,
        &HashMap::new(),
        Some(mock_gh),
    );
    assert_eq!(snap.get_str("badge"), Some("@demo · 2 仓"));

    let insecure = format!("http://{}/a/b", gh_host);
    let with_query = format!("{}?{}", gh_base, "q=1");
    assert!(repo_radar::validate_github_url(Some(&insecure)).is_err());
    assert!(repo_radar::validate_github_url(Some(&with_query)).is_err());
    assert_eq!(
        repo_radar::validate_github_url(Some(&gh_base)).unwrap(),
        gh_base
    );
}

#[test]
fn clipboard_history_orders_pinned_first_and_persists_0600() {
    let tmp = TempDir::new("clipboard_history");
    let history_path = tmp.path.join("history.json");
    let cfg = ClipboardConfig {
        max_card_rows: 3,
        max_history_items: 100,
    };

    // Empty snapshot
    let empty_snap = clipboard_history::build_snapshot(&history_path, &cfg, "card", 1_796_603_100);
    assert_eq!(empty_snap.get_str("badge"), Some("等待捕获"));

    // Seed items
    let ledger_json = JsonValue::obj(vec![
        ("schemaVersion", JsonValue::Number(1.0)),
        (
            "items",
            JsonValue::Array(vec![
                JsonValue::obj(vec![
                    ("id", JsonValue::Str("item-1".to_string())),
                    ("kind", JsonValue::Str("path".to_string())),
                    ("preview", JsonValue::Str("~/Projects/EdgeDeck".to_string())),
                    ("content", JsonValue::Str("~/Projects/EdgeDeck".to_string())),
                    ("sourceApp", JsonValue::Str("Terminal".to_string())),
                    ("copiedAt", JsonValue::Str("2026-12-07T00:20:00Z".to_string())),
                    ("isPinned", JsonValue::Bool(false)),
                ]),
                JsonValue::obj(vec![
                    ("id", JsonValue::Str("item-2".to_string())),
                    ("kind", JsonValue::Str("code".to_string())),
                    ("preview", JsonValue::Str("fn main() {}".to_string())),
                    ("content", JsonValue::Str("fn main() {}\n".to_string())),
                    ("sourceApp", JsonValue::Str("Xcode".to_string())),
                    ("copiedAt", JsonValue::Str("2026-12-07T00:15:00Z".to_string())),
                    ("isPinned", JsonValue::Bool(true)),
                ]),
            ]),
        ),
    ]);
    fs::write(&history_path, ledger_json.to_json_string()).unwrap();

    // 2026-12-07T00:25:00Z == 1796603100
    let snap = clipboard_history::build_snapshot(&history_path, &cfg, "workbench", 1_796_603_100);
    assert_eq!(snap.get_str("badge"), Some("2 条"));
    let items = snap.get("items").and_then(JsonValue::as_array).unwrap();
    assert_eq!(items[0].get_str("id"), Some("item-2"));
    assert_eq!(items[1].get_str("id"), Some("item-1"));

    // Toggle pin & verify 0600 permissions
    let (code_pin, res_pin) = clipboard_history::action_toggle_pin(&history_path, "item-1");
    assert_eq!(code_pin, 0);
    assert_eq!(res_pin.get_bool("isPinned"), Some(true));
    let mode = fs::metadata(&history_path).unwrap().permissions().mode() & 0o777;
    assert_eq!(mode, 0o600);

    // Unpin item-1, then clear_unpinned leaves only item-2
    let _ = clipboard_history::action_toggle_pin(&history_path, "item-1");
    let (code_clr, res_clr) = clipboard_history::action_clear_unpinned(&history_path);
    assert_eq!(code_clr, 0);
    assert_eq!(res_clr.get_f64("removed"), Some(1.0));
    assert_eq!(res_clr.get_f64("remaining"), Some(1.0));

    // Dry-run copy_item succeeds without touching host pasteboard
    let (code_cp, res_cp) = clipboard_history::action_copy_item(&history_path, "item-2", true);
    assert_eq!(code_cp, 0);
    assert_eq!(res_cp.get_bool("ok"), Some(true));
}

#[test]
fn activity_heatmap_computes_monday_aligned_grid_streaks_and_ps_uptime() {
    let tmp = TempDir::new("activity_heatmap");
    let activity_path = tmp.path.join("activity.json");
    let today_days = parse_ymd_days("2026-12-07").unwrap();

    let ledger = r#"{
      "schemaVersion": 1,
      "days": {
        "2026-11-27": {
          "totalSeconds": 9000,
          "apps": { "com.apple.Safari": { "name": "Safari", "seconds": 9000 } }
        },
        "2026-12-05": {
          "totalSeconds": 8000,
          "apps": {
            "company.thebrowser.Browser": { "name": "Arc", "seconds": 5000 },
            "com.ignored.App": { "name": "IgnoredApp", "seconds": 3000 }
          }
        },
        "2026-12-06": {
          "totalSeconds": 7600,
          "apps": { "com.apple.dt.Xcode": { "name": "Xcode", "seconds": 7600 } }
        },
        "2026-12-07": {
          "totalSeconds": 15000,
          "apps": {
            "company.thebrowser.Browser": { "name": "Arc", "seconds": 10000 },
            "com.cursor.App": { "name": "Cursor", "seconds": 5000 }
          }
        }
      }
    }"#;
    fs::write(&activity_path, ledger).unwrap();

    let sample_ps = "\
  PID     ELAPSED    RSS COMM
  101   2-04:00:00 600000 /Applications/BrowserApp.app/Contents/MacOS/BrowserApp
  102     01:00:00 600000 /Applications/BrowserApp.app/Contents/Frameworks/BrowserApp Helper.app/Contents/MacOS/BrowserApp Helper
  201     03:15:00 102400 /System/Applications/Notes.app/Contents/MacOS/Notes
  301     05:00:00  20480 /System/Library/CoreServices/WindowManager.app/Contents/MacOS/WindowManager
  401     00:45:00  51200 /Applications/IgnoredApp.app/Contents/MacOS/IgnoredApp
";

    let mut excluded = HashSet::new();
    excluded.insert("ignoredapp".to_string());
    let cfg = ActivityConfig {
        weeks_to_show: 16,
        productive_seconds: 7200,
        excluded_apps: excluded,
    };

    let snap = activity_heatmap::build_snapshot(
        &activity_path,
        &cfg,
        "workbench",
        today_days,
        Some(sample_ps),
    );
    let hm = snap.get("heatmap").unwrap();
    assert_eq!(hm.get_f64("weeks"), Some(24.0));
    assert_eq!(
        hm.get("days").and_then(JsonValue::as_array).unwrap().len(),
        24 * 7
    );
    assert_eq!(hm.get_f64("currentStreak"), Some(2.0));
    assert_eq!(hm.get_f64("bestStreak"), Some(2.0));
    assert_eq!(hm.get_f64("productiveDays"), Some(3.0));

    let state = snap.get("state").unwrap();
    assert_eq!(state.get_str("todayFormatted"), Some("4h 10m"));
    let running = state
        .get("runningAppsUptime")
        .and_then(JsonValue::as_array)
        .unwrap();
    assert_eq!(running.len(), 2);
    assert_eq!(running[0].get_str("name"), Some("BrowserApp"));
    assert_eq!(running[0].get_str("uptimeLabel"), Some("2d 4h"));
    assert_eq!(running[0].get_f64("processCount"), Some(2.0));
    assert_eq!(running[0].get_bool("isLongRunning"), Some(true));
    assert_eq!(running[0].get_bool("isHighMemory"), Some(true));

    // Also verify zero-subprocess Darwin kernel uptime path runs cleanly
    let live_apps = activity_heatmap::collect_running_apps_uptime_kernel(&HashSet::new());
    assert!(live_apps.len() < 2048);
}

#[test]
fn proxy_radar_parses_plist_and_probes_loopback_mihomo_while_rejecting_non_loopback() {
    let tmp = TempDir::new("proxy_radar");
    let plist_path = tmp.path.join("pb.plist");

    // XML plist with base64 <data> proxyConfigs (`[{"name":"clash","type":"http","host":"127.0.0.1","port":7890}]`)
    let b64_cfg = "W3sibmFtZSI6ImNsYXNoIiwidHlwZSI6Imh0dHAiLCJob3N0IjoiMTI3LjAuMC4xIiwicG9ydCI6Nzg5MH1d";
    let xml_plist = format!(
        r#"<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>activeProfile</key>
  <string>P1</string>
  <key>profiles</key>
  <array><string>P1</string></array>
  <key>profile.P1.proxyRules</key>
  <array>
    <dict>
      <key>name</key><string>Demo rule</string>
      <key>enabled</key><true/>
      <key>processNames</key><string>com.example.App; agy</string>
      <key>protocol</key><string>tcp</string>
      <key>action</key><string>clash-local</string>
      <key>targetHosts</key><string>*</string>
      <key>targetPorts</key><string>*</string>
    </dict>
  </array>
  <key>profile.P1.proxyConfigs</key>
  <data>{}</data>
</dict>
</plist>"#,
        b64_cfg
    );
    fs::write(&plist_path, &xml_plist).unwrap();

    // Direct PlistValue check
    let pv = PlistValue::parse_bytes(xml_plist.as_bytes()).unwrap();
    assert_eq!(pv.get_str("activeProfile"), Some("P1"));

    let pb = proxy_radar::read_proxybridge(&tmp.path, Some(&plist_path));
    assert!(pb.available);
    assert_eq!(pb.rules.len(), 1);
    assert_eq!(pb.rules[0].protocol, "TCP");
    assert_eq!(pb.rules[0].processes, vec!["com.example.App", "agy"]);
    assert_eq!(pb.proxy_configs.len(), 1);
    assert_eq!(pb.proxy_configs[0].get_f64("port"), Some(7890.0));

    // Reject non-loopback host strictly & degrade gracefully on unreachable loopback
    assert!(
        proxy_radar::http_get_json(
            &ControllerTarget::Tcp("192.0.2.1".to_string(), 9090),
            "/version"
        )
        .is_none()
    );
    assert!(
        proxy_radar::http_get_json(
            &ControllerTarget::Tcp("127.0.0.1".to_string(), 1),
            "/version"
        )
        .is_none()
    );

    // Direct HTTP/1.1 wire parser coverage: Content-Length, Transfer-Encoding: chunked, and non-200
    let cl_wire = b"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 21\r\n\r\n{\"version\":\"v1.18.9\"}";
    assert_eq!(
        proxy_radar::parse_http_200_json(cl_wire)
            .unwrap()
            .get_str("version"),
        Some("v1.18.9")
    );
    let chunked_wire = b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n1e\r\n{\"mode\":\"rule\",\"mixed-port\":78\r\n4\r\n90}\n\r\n0\r\n\r\n";
    let chunked_json = proxy_radar::parse_http_200_json(chunked_wire).unwrap();
    assert_eq!(chunked_json.get_str("mode"), Some("rule"));
    assert_eq!(chunked_json.get_f64("mixed-port"), Some(7890.0));
    assert!(proxy_radar::parse_http_200_json(b"HTTP/1.1 404 Not Found\r\n\r\n{}").is_none());

    // Deterministic workbench snapshot via injected controller getter (zero socket bind required)
    let cfg = ProxyConfig {
        controller_port: 9090,
        show_connections_count: true,
        max_rules_in_workbench: 200,
    };
    let snap = proxy_radar::build_snapshot_with(
        &cfg,
        "workbench",
        &tmp.path,
        Some(&plist_path),
        &[ControllerTarget::Unix(PathBuf::from("/tmp/mihomo-test.sock"))],
        &[],
        |_target, path| {
            let raw = match path {
                "/version" => r#"{"version":"v1.18.9"}"#,
                "/configs" => r#"{"mode":"rule","mixed-port":7890}"#,
                "/rules" => r#"{"rules":[{"type":"DOMAIN","payload":"demo.local","proxy":"DIRECT"}]}"#,
                "/connections" => r#"{"uploadTotal":12,"downloadTotal":34,"connections":[{"id":"abcdef1234567890","metadata":{"process":"curl","host":"demo.local","destinationPort":"443","network":"tcp"},"chains":["DIRECT","ProxyA"],"rule":"DOMAIN","rulePayload":"demo.local","upload":1,"download":2}]}"#,
                _ => return None,
            };
            JsonValue::parse(raw).ok()
        },
    );

    assert_eq!(snap.get_str("badge"), Some("1 连接"));
    let state = snap.get("state").unwrap();
    assert_eq!(
        state.get("core").and_then(|c| c.get_str("version")),
        Some("v1.18.9")
    );
    assert_eq!(
        state.get("core").and_then(|c| c.get_str("endpoint")),
        Some("unix:mihomo-test.sock")
    );
    assert_eq!(
        state.get("core").and_then(|c| c.get_f64("mixedPort")),
        Some(7890.0)
    );
    let conns = state
        .get("connections")
        .and_then(JsonValue::as_array)
        .unwrap();
    assert_eq!(conns[0].get_str("chain"), Some("ProxyA → DIRECT"));
}

#[test]
fn multi_home_enforces_tcc_boundaries_and_builds_provider_matrix() {
    let tmp = TempDir::new("multi_home");
    let home = tmp.path.join("home");
    let fake_bin = home.join("fakebin");
    let fake_apps = home.join("Applications");
    let cache = tmp.path.join("cache");
    fs::create_dir_all(&fake_bin).unwrap();
    fs::create_dir_all(&fake_apps).unwrap();

    for cli in ["agy", "claude"] {
        let p = fake_bin.join(cli);
        fs::write(&p, "#!/bin/sh\nexit 0\n").unwrap();
        fs::set_permissions(&p, fs::Permissions::from_mode(0o755)).unwrap();
    }
    fs::create_dir_all(fake_apps.join("Antigravity.app")).unwrap();
    fs::create_dir_all(home.join(".claude-accounts").join("work")).unwrap();
    fs::create_dir_all(home.join("Desktop").join("leak").join(".codex")).unwrap();

    let cfg = MultiHomeConfig {
        extra_home_dirs: "~/Desktop".to_string(),
        show_single_account_flat: true,
    };
    let cli_dirs = vec![fake_bin.clone()];
    let app_dirs = vec![fake_apps.clone()];

    let snap = multi_home::build_snapshot(&cfg, "workbench", &home, &cli_dirs, &app_dirs);
    assert_eq!(snap.get_str("badge"), Some("3 账号"));
    let groups = snap
        .get("state")
        .and_then(|s| s.get("groups"))
        .and_then(JsonValue::as_array)
        .unwrap();
    assert_eq!(groups.len(), 2); // google (flat 1) + claude (indented 2), Desktop leak ignored!

    // TCC path rejection on launch_cli
    let tcc_target = home.join("Desktop").join("leak");
    let bad_params = JsonValue::obj(vec![
        ("provider", JsonValue::Str("claude".to_string())),
        (
            "home",
            JsonValue::Str(tcc_target.to_string_lossy().into_owned()),
        ),
    ]);
    let (code_bad, _) =
        multi_home::action_launch_cli(&bad_params, &home, &cache, &cli_dirs, true);
    assert_eq!(code_bad, 2);

    // Dry-run launch_cli writes 0700 .command launcher with exact POSIX quoting
    let special_acct = home.join("my accounts").join("it's one");
    fs::create_dir_all(&special_acct).unwrap();
    let ok_params = JsonValue::obj(vec![
        ("provider", JsonValue::Str("claude".to_string())),
        (
            "home",
            JsonValue::Str(special_acct.to_string_lossy().into_owned()),
        ),
    ]);
    let (code_ok, res_ok) =
        multi_home::action_launch_cli(&ok_params, &home, &cache, &cli_dirs, true);
    assert_eq!(code_ok, 0);
    assert_eq!(res_ok.get_bool("ok"), Some(true));

    let launchers: Vec<PathBuf> = fs::read_dir(&cache)
        .unwrap()
        .flatten()
        .map(|e| e.path())
        .collect();
    assert_eq!(launchers.len(), 1);
    let mode = fs::metadata(&launchers[0]).unwrap().permissions().mode() & 0o777;
    assert_eq!(mode, 0o700);
    let script_text = fs::read_to_string(&launchers[0]).unwrap();
    assert!(script_text.contains("it'\"'\"'s one"));
}
