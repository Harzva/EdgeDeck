//! Multi-call native CLI entrypoint (`edgedeck-rs`).
//!
//! Supports both explicit subcommands (`edgedeck-rs <subcommand> ...`) and BusyBox-style
//! `argv[0]` dispatch when copied into `Extensions/<id>/bin/`:
//! - `edgedeck-project-discovery` -> `project_discovery::dispatch`
//! - `edgedeck-html-radar`        -> `html_radar::dispatch`
//! - `edgedeck-task-manager`      -> `task_manager::dispatch`
//! - `edgedeck-agent-sessions`    -> `agent_sessions::dispatch`
//! - `edgedeck-repo-radar`        -> `repo_radar::dispatch`
//! - `edgedeck-clipboard-history` -> `clipboard_history::dispatch`
//! - `edgedeck-activity-heatmap`  -> `activity_heatmap::dispatch`
//! - `edgedeck-proxy-radar`       -> `proxy_radar::dispatch`
//! - `edgedeck-multi-home`        -> `multi_home::dispatch`

use edgedeck_rs::json::JsonValue;
use edgedeck_rs::time_util::{env_map_current, expand_tilde, home_dir_from_env};
use edgedeck_rs::tree_hash::compute_tree_sha256;
use edgedeck_rs::validator::validate_auto;
use std::path::Path;
use std::process::ExitCode;
use std::time::Instant;

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().collect();
    let env = env_map_current();

    let argv0_stem = args
        .first()
        .and_then(|p| Path::new(p).file_stem())
        .and_then(|s| s.to_str())
        .unwrap_or("edgedeck-rs");

    // BusyBox-style direct extension binary invocation inside `Extensions/<id>/bin/`
    match argv0_stem {
        "edgedeck-project-discovery" => {
            let (code, payload) = edgedeck_rs::project_discovery::dispatch(&args, &env);
            print!("{}", payload.to_json_string());
            return ExitCode::from(code as u8);
        }
        "edgedeck-html-radar" => {
            let (code, payload) = edgedeck_rs::html_radar::dispatch(&args, &env);
            println!("{}", payload.to_json_string());
            return ExitCode::from(code as u8);
        }
        "edgedeck-task-manager" => {
            let (code, payload) = edgedeck_rs::task_manager::dispatch(&args, &env);
            println!("{}", payload.to_json_string());
            return ExitCode::from(code as u8);
        }
        "edgedeck-agent-sessions" => {
            let (code, payload) = edgedeck_rs::agent_sessions::dispatch(&args, &env);
            println!("{}", payload.to_json_string());
            return ExitCode::from(code as u8);
        }
        "edgedeck-repo-radar" => {
            let (code, payload) = edgedeck_rs::repo_radar::dispatch(&args, &env);
            print!("{}", payload.to_json_string());
            return ExitCode::from(code as u8);
        }
        "edgedeck-clipboard-history" => {
            let (code, payload) = edgedeck_rs::clipboard_history::dispatch(&args, &env);
            print!("{}", payload.to_json_string());
            return ExitCode::from(code as u8);
        }
        "edgedeck-activity-heatmap" => {
            let (code, payload) = edgedeck_rs::activity_heatmap::dispatch(&args, &env);
            print!("{}", payload.to_json_string());
            return ExitCode::from(code as u8);
        }
        "edgedeck-proxy-radar" => {
            let (code, payload) = edgedeck_rs::proxy_radar::dispatch(&args, &env);
            println!("{}", payload.to_json_string());
            return ExitCode::from(code as u8);
        }
        "edgedeck-multi-home" => {
            let (code, payload) = edgedeck_rs::multi_home::dispatch(&args, &env);
            println!("{}", payload.to_json_string());
            return ExitCode::from(code as u8);
        }
        _ => {}
    }

    let Some(subcmd) = args.get(1).map(String::as_str) else {
        eprint!("{}", USAGE);
        return ExitCode::from(2);
    };

    let forward = |args: &[String]| -> Vec<String> {
        let mut out = vec![args[0].clone()];
        if args.len() > 2 {
            out.extend_from_slice(&args[2..]);
        }
        out
    };

    match subcmd {
        "-h" | "--help" | "help" => {
            print!("{}", USAGE);
            ExitCode::SUCCESS
        }
        "-V" | "--version" | "version" => {
            println!("edgedeck-rs {}", env!("CARGO_PKG_VERSION"));
            ExitCode::SUCCESS
        }
        "tree-sha256" => run_tree_sha256(&args[2..], &env),
        "validate" => run_validate(&args[2..], &env),
        "project-discovery" => {
            let (code, payload) = edgedeck_rs::project_discovery::dispatch(&forward(&args), &env);
            print!("{}", payload.to_json_string());
            ExitCode::from(code as u8)
        }
        "html-workbench-radar" | "html-radar" => {
            let (code, payload) = edgedeck_rs::html_radar::dispatch(&forward(&args), &env);
            println!("{}", payload.to_json_string());
            ExitCode::from(code as u8)
        }
        "mac-task-manager" | "task-manager" => {
            let (code, payload) = edgedeck_rs::task_manager::dispatch(&forward(&args), &env);
            println!("{}", payload.to_json_string());
            ExitCode::from(code as u8)
        }
        "agent-sessions-radar" | "agent-sessions" => {
            let (code, payload) = edgedeck_rs::agent_sessions::dispatch(&forward(&args), &env);
            println!("{}", payload.to_json_string());
            ExitCode::from(code as u8)
        }
        "github-repo-radar" | "repo-radar" => {
            let (code, payload) = edgedeck_rs::repo_radar::dispatch(&forward(&args), &env);
            print!("{}", payload.to_json_string());
            ExitCode::from(code as u8)
        }
        "clipboard-history" => {
            let (code, payload) = edgedeck_rs::clipboard_history::dispatch(&forward(&args), &env);
            print!("{}", payload.to_json_string());
            ExitCode::from(code as u8)
        }
        "mac-activity-heatmap" | "activity-heatmap" => {
            let (code, payload) = edgedeck_rs::activity_heatmap::dispatch(&forward(&args), &env);
            print!("{}", payload.to_json_string());
            ExitCode::from(code as u8)
        }
        "proxy-rules-radar" | "proxy-radar" => {
            let (code, payload) = edgedeck_rs::proxy_radar::dispatch(&forward(&args), &env);
            println!("{}", payload.to_json_string());
            ExitCode::from(code as u8)
        }
        "multi-home-accounts" | "multi-home" => {
            let (code, payload) = edgedeck_rs::multi_home::dispatch(&forward(&args), &env);
            println!("{}", payload.to_json_string());
            ExitCode::from(code as u8)
        }
        other => {
            eprintln!("edgedeck-rs: unknown subcommand '{}'\n\n{}", other, USAGE);
            ExitCode::from(2)
        }
    }
}

fn run_tree_sha256(rest: &[String], env: &std::collections::HashMap<String, String>) -> ExitCode {
    let as_json = rest.iter().any(|a| a == "--json");
    let Some(raw_path) = rest.iter().find(|a| !a.starts_with('-')) else {
        eprintln!("Usage: edgedeck-rs tree-sha256 <directory> [--json]");
        return ExitCode::from(2);
    };
    let home = home_dir_from_env(env);
    let target = expand_tilde(raw_path, &home);
    let started = Instant::now();
    match compute_tree_sha256(&target) {
        Ok(hash) => {
            let elapsed_us = started.elapsed().as_micros() as f64;
            if as_json {
                let out = JsonValue::obj(vec![
                    ("ok", JsonValue::Bool(true)),
                    ("path", JsonValue::Str(target.to_string_lossy().into_owned())),
                    ("sha256", JsonValue::Str(hash)),
                    ("elapsedUs", JsonValue::Number(elapsed_us)),
                ]);
                println!("{}", out.to_json_string());
            } else {
                println!("{}", hash);
            }
            ExitCode::SUCCESS
        }
        Err(e) => {
            if as_json {
                let out = JsonValue::obj(vec![
                    ("ok", JsonValue::Bool(false)),
                    ("error", JsonValue::Str(e.to_string())),
                ]);
                println!("{}", out.to_json_string());
            } else {
                eprintln!("{}", e);
            }
            ExitCode::from(1)
        }
    }
}

fn run_validate(rest: &[String], env: &std::collections::HashMap<String, String>) -> ExitCode {
    let strict = rest.iter().any(|a| a == "--strict");
    let force_skin = rest.iter().any(|a| a == "--skin");
    let force_ext = rest.iter().any(|a| a == "--extension");
    let compact = rest.iter().any(|a| a == "--json");

    let Some(raw_path) = rest.iter().find(|a| !a.starts_with('-')) else {
        eprintln!("Usage: edgedeck-rs validate <path> [--strict] [--skin|--extension] [--json]");
        return ExitCode::from(2);
    };

    let home = home_dir_from_env(env);
    let target = expand_tilde(raw_path, &home);
    let report = validate_auto(&target, strict, force_skin, force_ext);
    let val = report.to_json_value();
    if compact {
        println!("{}", val.to_json_string());
    } else {
        println!("{}", val.to_json_pretty());
    }
    if !report.is_valid {
        for err in &report.errors {
            eprintln!("{}", err);
        }
        ExitCode::from(1)
    } else {
        ExitCode::SUCCESS
    }
}

const USAGE: &str = "\
Usage: edgedeck-rs <subcommand> [options]

MicroShell-RS L1 Performance Core (zero external crates, LTO + stripped):
  tree-sha256 <dir> [--json]                       Deterministic content-addressed tree SHA-256
  validate <path> [--strict] [--skin|--extension]  Static zero-exec validation (< 5ms)
  project-discovery [status|refresh|open_*]        Millisecond multi-agent & Git project radar
  html-workbench-radar [status|open-external|...]  Millisecond local HTML workbench radar
  mac-task-manager [status|terminate-pid]          Millisecond zero-TCC process & memory radar
  agent-sessions-radar [status]                    Millisecond multi-agent active session radar
  github-repo-radar [status|auth_status|...]       Millisecond RepoAtlas v2 Git + gh graph radar
  clipboard-history [status|copy_item|...]         Millisecond atomic 0600 clipboard ledger
  mac-activity-heatmap [status|clear_history]      Millisecond zero-subprocess activity heatmap
  proxy-rules-radar [status|refresh|open_app]      Millisecond ProxyBridge & Mihomo proxy radar
  multi-home-accounts [status|launch_cli|...]      Millisecond multi-home agent matrix & launcher
";
