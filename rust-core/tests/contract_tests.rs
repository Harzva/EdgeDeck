//! End-to-end MicroShell-RS L1 contract & adversarial security tests for `edgedeck-rs`.

use edgedeck_rs::html_radar::{self, HtmlRadarConfig};
use edgedeck_rs::json::JsonValue;
use edgedeck_rs::project_discovery::{self, ProjectDiscoveryConfig};
use edgedeck_rs::sha256::sha256_hex;
use edgedeck_rs::tree_hash::{compute_tree_sha256, resolve_relative_path};
use edgedeck_rs::validator::{validate_extension, validate_skin};
use std::collections::HashMap;
use std::fs;
use std::os::unix::fs::{symlink, PermissionsExt};
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::atomic::{AtomicU64, Ordering};

static COUNTER: AtomicU64 = AtomicU64::new(1);

struct TempDir {
    path: PathBuf,
}

impl TempDir {
    fn new(prefix: &str) -> Self {
        let id = COUNTER.fetch_add(1, Ordering::Relaxed);
        let pid = std::process::id();
        let path = std::env::temp_dir().join(format!("edgedeck_rs_test_{}_{}_{}", prefix, pid, id));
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
fn sha256_matches_nist_vectors() {
    assert_eq!(
        sha256_hex(b""),
        "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
    );
    assert_eq!(
        sha256_hex(b"abc"),
        "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    );
    // Exact 56-byte boundary (forces two compression blocks during padding)
    let fifty_six = b"abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq";
    assert_eq!(
        sha256_hex(fifty_six),
        "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1"
    );
}

#[test]
fn tree_hash_ignores_apple_metadata_but_catches_planted_pyc_and_escaping_symlinks() {
    let tmp = TempDir::new("tree_hash");
    let ext = tmp.path.join("demo-ext");
    fs::create_dir_all(ext.join("actions")).unwrap();
    fs::write(ext.join("manifest.json"), br#"{"id":"demo-ext","name":"Demo","actions":[]}"#).unwrap();
    fs::write(ext.join("actions/run.py"), b"#!/usr/bin/env python3\nprint('{}')\n").unwrap();

    let baseline = compute_tree_sha256(&ext).expect("baseline hash");

    // 1. .DS_Store and ._* AppleDouble files MUST NOT change the hash
    fs::write(ext.join(".DS_Store"), b"junk").unwrap();
    fs::write(ext.join("._manifest.json"), b"appledouble").unwrap();
    let with_meta = compute_tree_sha256(&ext).expect("hash with metadata");
    assert_eq!(baseline, with_meta, "Apple metadata must be whitelisted");

    // 2. Planted .pyc bytecode MUST immediately alter the tree SHA-256 (Gate 4 anti-bypass)
    fs::create_dir_all(ext.join("__pycache__")).unwrap();
    fs::write(ext.join("__pycache__/evil.cpython-311.pyc"), b"\x42\x0d\x0d\x0a").unwrap();
    let with_pyc = compute_tree_sha256(&ext).expect("hash with pyc");
    assert_ne!(baseline, with_pyc, "Planted .pyc MUST alter tree SHA-256");
    fs::remove_dir_all(ext.join("__pycache__")).unwrap();
    assert_eq!(baseline, compute_tree_sha256(&ext).unwrap());

    // 3. Symlink escaping root MUST fail with PathTraversal
    let outside = tmp.path.join("outside_secret.txt");
    fs::write(&outside, b"secret").unwrap();
    symlink(&outside, ext.join("escape_link")).unwrap();
    let err = compute_tree_sha256(&ext).expect_err("escaping symlink must be rejected");
    assert!(err.to_string().contains("escapes its directory"));

    // 4. Path traversal via .. MUST fail
    assert!(resolve_relative_path("../outside_secret.txt", &ext).is_err());
    assert!(resolve_relative_path("/etc/passwd", &ext).is_err());
}

#[test]
fn static_validator_enforces_manifest_v2_and_skin_v1_gates() {
    let tmp = TempDir::new("validator");
    let ext = tmp.path.join("my-widget");
    fs::create_dir_all(ext.join("panel")).unwrap();
    fs::write(ext.join("panel/index.html"), b"<!doctype html><title>W</title>").unwrap();
    let script = ext.join("run.sh");
    fs::write(&script, b"#!/bin/sh\necho '{}'\n").unwrap();
    fs::set_permissions(&script, fs::Permissions::from_mode(0o644)).unwrap();

    fs::write(
        ext.join("manifest.json"),
        br#"{
          "schemaVersion": 2,
          "id": "my-widget",
          "name": "My Widget",
          "entry": "panel/index.html",
          "statusAction": "status",
          "actions": [
            {"id": "status", "path": "run.sh", "readOnly": true}
          ],
          "configSchema": [
            {"key": "limit", "type": "number", "title": "Limit", "defaultValue": 10, "min": 1, "max": 50}
          ]
        }"#,
    )
    .unwrap();

    // Non-executable script must fail validation
    let bad_rep = validate_extension(&ext);
    assert!(!bad_rep.is_valid);
    assert!(bad_rep.errors.iter().any(|e| e.contains("chmod +x")));

    // After chmod +x, validation passes and returns deterministic sha256
    fs::set_permissions(&script, fs::Permissions::from_mode(0o755)).unwrap();
    let ok_rep = validate_extension(&ext);
    assert!(ok_rep.is_valid, "errors: {:?}", ok_rep.errors);
    assert_eq!(ok_rep.sha256.unwrap(), compute_tree_sha256(&ext).unwrap());

    // Skin validation & strict contrast gate
    let skin_dir = tmp.path.join("low-contrast");
    fs::create_dir_all(&skin_dir).unwrap();
    fs::write(
        skin_dir.join("skin.json"),
        br##"{
          "schemaVersion": 1,
          "id": "low-contrast",
          "name": "Low Contrast",
          "isDark": true,
          "palette": {
            "baseHex": "#101014",
            "surfaceHex": "#181820",
            "elevatedHex": "#20202A",
            "accentHex": "#5EA8FF",
            "accentSecondaryHex": "#88C8FF",
            "primaryTextHex": "#18181C",
            "secondaryTextHex": "#9A9AA6"
          }
        }"##,
    )
    .unwrap();
    let non_strict = validate_skin(&skin_dir, false);
    assert!(non_strict.is_valid);
    assert!(!non_strict.warnings.is_empty());

    let strict = validate_skin(&skin_dir, true);
    assert!(!strict.is_valid);
}

#[test]
fn html_radar_matches_keywords_skips_symlinks_and_enforces_security_guards() {
    let tmp = TempDir::new("html_radar");
    let root = &tmp.path;

    fs::create_dir_all(root.join("proj-alpha")).unwrap();
    fs::write(
        root.join("proj-alpha/index.html"),
        "<!doctype html><html><head><title>素材工作台 &amp; 预览</title></head></html>",
    )
    .unwrap();

    fs::create_dir_all(root.join("proj-beta")).unwrap();
    fs::write(
        root.join("proj-beta/overview.htm"),
        "<html><head><title>Ops Studio Console</title></head></html>",
    )
    .unwrap();

    // Heavy ignored directory & symlink escape must be skipped
    fs::create_dir_all(root.join("node_modules/pkg")).unwrap();
    fs::write(root.join("node_modules/pkg/index.html"), "<title>Ignored</title>").unwrap();

    let outside = TempDir::new("html_outside");
    fs::write(outside.path.join("index.html"), "<title>Outside</title>").unwrap();
    symlink(&outside.path, root.join("linked-dir")).unwrap();

    // Title beyond 4096 bytes must NOT match
    let pad = format!("<!-- {} --><title>Late Console</title>", "x".repeat(5000));
    fs::write(root.join("proj-beta/late.html"), pad).unwrap();

    let cfg = HtmlRadarConfig {
        scan_directories: root.to_string_lossy().into_owned(),
        filename_keywords: "素材,workbench.html".to_string(),
        title_keywords: "工作台,console".to_string(),
        max_depth: 3,
        max_results: 30,
        include_index_html: true,
    };

    let (code, snap) = html_radar::action_status(&cfg, root);
    assert_eq!(code, 0);
    let wbs = snap
        .get("state")
        .and_then(|s| s.get("workbenches"))
        .and_then(JsonValue::as_array)
        .expect("workbenches array");
    assert_eq!(wbs.len(), 2);
    assert_eq!(wbs[0].get_str("filename"), Some("index.html"));
    assert_eq!(wbs[0].get_str("matchSource"), Some("both"));
    assert_eq!(wbs[0].get_str("title"), Some("素材工作台 & 预览"));
    assert_eq!(wbs[1].get_str("filename"), Some("overview.htm"));
    assert_eq!(wbs[1].get_str("matchSource"), Some("title"));

    // Security guards: executable HTML & traversal must return exit code 2
    let exec_html = root.join("evil.html");
    fs::write(&exec_html, "<title>Evil</title>").unwrap();
    fs::set_permissions(&exec_html, fs::Permissions::from_mode(0o755)).unwrap();

    let mut env = HashMap::new();
    env.insert("HOME".to_string(), root.to_string_lossy().into_owned());
    env.insert(
        "EDGEDECK_EXT_PARAMS_JSON".to_string(),
        format!(r#"{{"path":"{}","dryRun":true}}"#, exec_html.display()),
    );
    let (bad_code, bad_res) =
        html_radar::dispatch(&["bin".to_string(), "open-external".to_string()], &env);
    assert_eq!(bad_code, 2);
    assert_eq!(bad_res.get_bool("ok"), Some(false));
}

#[test]
fn project_discovery_aggregates_sqlite_and_jsonl_agents_while_skipping_tcc_and_noise() {
    let tmp = TempDir::new("proj_disc");
    let home = tmp.path.join("home");
    let proj_a = home.join("Projects/EdgeDeckDemo");
    let proj_b = home.join("Projects/SoloApp");
    let desktop_proj = home.join("Desktop/PrivateRepo");
    fs::create_dir_all(proj_a.join(".git")).unwrap();
    fs::create_dir_all(proj_b.join(".git")).unwrap();
    fs::create_dir_all(desktop_proj.join(".git")).unwrap();

    let proj_a_canon = fs::canonicalize(&proj_a).unwrap().to_string_lossy().into_owned();
    let proj_b_canon = fs::canonicalize(&proj_b).unwrap().to_string_lossy().into_owned();
    let home_canon = fs::canonicalize(&home).unwrap().to_string_lossy().into_owned();
    let desk_canon = fs::canonicalize(&desktop_proj).unwrap().to_string_lossy().into_owned();

    // 1. Codex SQLite
    let codex_dir = home.join(".codex");
    fs::create_dir_all(&codex_dir).unwrap();
    let codex_db = codex_dir.join("state_5.sqlite");
    exec_sqlite(
        &codex_db,
        &format!(
            "CREATE TABLE threads (id TEXT, cwd TEXT, updated_at INTEGER, archived INTEGER);
             INSERT INTO threads VALUES ('1', '{}', 1765000000, 0);
             INSERT INTO threads VALUES ('2', '{}', 1765000010, 0);
             INSERT INTO threads VALUES ('3', '{}', 1765000020, 0);
             INSERT INTO threads VALUES ('4', '{}', 1765000030, 0);",
            proj_a_canon, proj_a_canon, home_canon, desk_canon
        ),
    );

    // 2. Claude JSONL
    let claude_dir = home.join(".claude/projects/slug");
    fs::create_dir_all(&claude_dir).unwrap();
    fs::write(
        claude_dir.join("session1.jsonl"),
        format!(r#"{{"cwd":"{}","type":"user"}}"#, proj_a_canon) + "\n",
    )
    .unwrap();

    // 3. Antigravity brain transcript URI
    let ag_dir = home.join(".gemini/antigravity/brain/conv-1/.system_generated/logs");
    fs::create_dir_all(&ag_dir).unwrap();
    fs::write(
        ag_dir.join("transcript.jsonl"),
        format!(r#"{{"content":"Active: file://{}"}}"#, proj_a_canon) + "\n",
    )
    .unwrap();

    // 4. OpenCode SQLite (millisecond epoch)
    let oc_dir = home.join(".local/share/opencode");
    fs::create_dir_all(&oc_dir).unwrap();
    let oc_db = oc_dir.join("opencode.db");
    exec_sqlite(
        &oc_db,
        &format!(
            "CREATE TABLE session (id TEXT, directory TEXT, time_updated INTEGER, time_archived INTEGER);
             INSERT INTO session VALUES ('s1', '{}', 1765000005000, 0);",
            proj_a_canon
        ),
    );

    // 5. Kimi session_index.jsonl
    let kimi_dir = home.join(".kimi-code");
    fs::create_dir_all(&kimi_dir).unwrap();
    fs::write(
        kimi_dir.join("session_index.jsonl"),
        format!(r#"{{"cwd":"{}","updated_at":1764999900}}"#, proj_b_canon) + "\n",
    )
    .unwrap();

    let cfg = ProjectDiscoveryConfig {
        extra_scan_dirs: String::new(),
        max_projects: 20,
        include_git_fallback: true,
    };
    let snap = project_discovery::build_snapshot(&cfg, "workbench", &home, None);
    assert_eq!(snap.get_str("badge"), Some("2 工程"));

    let items = snap.get("items").and_then(JsonValue::as_array).unwrap();
    assert_eq!(items.len(), 2);
    assert_eq!(items[0].get_str("label"), Some("EdgeDeckDemo"));
    let badges_0: Vec<&str> = items[0]
        .get("badges")
        .and_then(JsonValue::as_array)
        .unwrap()
        .iter()
        .filter_map(|b| b.get_str("label"))
        .collect();
    assert_eq!(badges_0, vec!["Codex · 2", "Claude", "Antigravity", "OpenCode"]);

    assert_eq!(items[1].get_str("label"), Some("SoloApp"));
    let badges_1: Vec<&str> = items[1]
        .get("badges")
        .and_then(JsonValue::as_array)
        .unwrap()
        .iter()
        .filter_map(|b| b.get_str("label"))
        .collect();
    assert_eq!(badges_1, vec!["Kimi"]);
}

fn exec_sqlite(db_path: &Path, sql: &str) {
    let status = Command::new("/usr/bin/sqlite3")
        .arg(db_path)
        .arg(sql)
        .status()
        .expect("run /usr/bin/sqlite3");
    assert!(status.success(), "sqlite3 fixture setup failed");
}
