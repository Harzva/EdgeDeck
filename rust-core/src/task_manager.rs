//! Millisecond Zero-TCC Mac Task Manager engine (`mac-task-manager`, manifest v2).
//!
//! 1-to-1 contract parity with `extensions-examples/mac-task-manager/task_manager.py`:
//! - Direct `sysctlbyname("hw.memsize")` + parallel `vm_stat`, `ps`, `lsappinfo` telemetry
//! - Nested `.app` Helper bundle aggregation (`Google Chrome Helper (Renderer).app` -> `Google Chrome.app`)
//! - Foreground app / Menu-bar UIElement / User background / System daemon classification
//! - Anomaly & memory share redline rules (`appAnomalyThresholdMB`, `1536 MB + >10%` share, `bgAnomalyThresholdMB`)
//! - Multi-layer guarded `SIGTERM` termination (`PID <= 100`, self/parent/host PID, `root`/`_*` users,
//!   10 critical macOS/host process names, live `expectedName` anti-PID-reuse check, `dryRun` support)

use crate::json::JsonValue;
use crate::time_util::{
    clamp_i64, is_dry_run, load_params_json, load_raw_config_json, now_iso8601_local,
    run_cmd_bounded,
};
use std::cmp::Ordering;
use std::collections::{HashMap, HashSet};
use std::ffi::{c_char, c_int, c_void};
use std::fs;
use std::path::Path;
use std::thread;
use std::time::Duration;

const APP_SHARE_ANOMALY_MIN_MB: f64 = 1536.0;
const APP_SHARE_ANOMALY_PERCENT: f64 = 10.0;
const SIGTERM_NUM: c_int = 15;

const CRITICAL_PROCESS_NAMES: &[&str] = &[
    "launchd",
    "windowserver",
    "finder",
    "dock",
    "loginwindow",
    "systemuiserver",
    "controlcenter",
    "edgedeck",
    "coreaudiod",
    "kernel_task",
];

extern "C" {
    fn getppid() -> c_int;
    fn kill(pid: c_int, sig: c_int) -> c_int;
    fn sysctlbyname(
        name: *const c_char,
        oldp: *mut c_void,
        oldlenp: *mut usize,
        newp: *const c_void,
        newlen: usize,
    ) -> c_int;
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct TaskManagerConfig {
    pub app_anomaly_threshold_mb: i64,
    pub bg_highlight_threshold_mb: i64,
    pub bg_anomaly_threshold_mb: i64,
    pub top_n: usize,
    pub include_system_daemons: bool,
    pub group_by_app_bundle: bool,
}

impl Default for TaskManagerConfig {
    fn default() -> Self {
        Self {
            app_anomaly_threshold_mb: 2048,
            bg_highlight_threshold_mb: 300,
            bg_anomaly_threshold_mb: 800,
            top_n: 15,
            include_system_daemons: true,
            group_by_app_bundle: true,
        }
    }
}

impl TaskManagerConfig {
    pub fn from_json(raw: Option<&JsonValue>) -> Self {
        let def = Self::default();
        let Some(obj) = raw else {
            return def;
        };
        Self {
            app_anomaly_threshold_mb: clamp_i64(
                obj.get_f64("appAnomalyThresholdMB"),
                def.app_anomaly_threshold_mb,
                512,
                8192,
            ),
            bg_highlight_threshold_mb: clamp_i64(
                obj.get_f64("bgHighlightThresholdMB"),
                def.bg_highlight_threshold_mb,
                100,
                2048,
            ),
            bg_anomaly_threshold_mb: clamp_i64(
                obj.get_f64("bgAnomalyThresholdMB"),
                def.bg_anomaly_threshold_mb,
                256,
                4096,
            ),
            top_n: clamp_i64(obj.get_f64("topN"), def.top_n as i64, 5, 40) as usize,
            include_system_daemons: obj
                .get_bool("includeSystemDaemons")
                .unwrap_or(def.include_system_daemons),
            group_by_app_bundle: obj
                .get_bool("groupByAppBundle")
                .unwrap_or(def.group_by_app_bundle),
        }
    }

    pub fn to_json(&self) -> JsonValue {
        JsonValue::obj(vec![
            (
                "appAnomalyThresholdMB",
                JsonValue::Number(self.app_anomaly_threshold_mb as f64),
            ),
            (
                "bgHighlightThresholdMB",
                JsonValue::Number(self.bg_highlight_threshold_mb as f64),
            ),
            (
                "bgAnomalyThresholdMB",
                JsonValue::Number(self.bg_anomaly_threshold_mb as f64),
            ),
            ("topN", JsonValue::Number(self.top_n as f64)),
            (
                "includeSystemDaemons",
                JsonValue::Bool(self.include_system_daemons),
            ),
            (
                "groupByAppBundle",
                JsonValue::Bool(self.group_by_app_bundle),
            ),
        ])
    }
}

#[derive(Clone, Debug)]
pub struct SystemMemory {
    pub total_mb: f64,
    pub used_mb: f64,
    pub free_mb: f64,
    pub cached_mb: f64,
    pub wired_mb: f64,
    pub compressed_mb: f64,
    pub used_percent: f64,
    pub total_gb: f64,
    pub used_gb: f64,
    pub free_gb: f64,
    pub pressure: String,
    pub pressure_label: String,
    pub pressure_tone: String,
}

impl SystemMemory {
    pub fn to_json(&self) -> JsonValue {
        JsonValue::obj(vec![
            ("totalMB", JsonValue::Number(self.total_mb)),
            ("usedMB", JsonValue::Number(self.used_mb)),
            ("freeMB", JsonValue::Number(self.free_mb)),
            ("cachedMB", JsonValue::Number(self.cached_mb)),
            ("wiredMB", JsonValue::Number(self.wired_mb)),
            ("compressedMB", JsonValue::Number(self.compressed_mb)),
            ("usedPercent", JsonValue::Number(self.used_percent)),
            ("totalGB", JsonValue::Number(self.total_gb)),
            ("usedGB", JsonValue::Number(self.used_gb)),
            ("freeGB", JsonValue::Number(self.free_gb)),
            ("pressure", JsonValue::Str(self.pressure.clone())),
            ("pressureLabel", JsonValue::Str(self.pressure_label.clone())),
            ("pressureTone", JsonValue::Str(self.pressure_tone.clone())),
        ])
    }
}

#[derive(Clone, Debug)]
pub struct LsAppMeta {
    pub name: String,
    pub app_type: String,
    pub bundle_path: String,
    pub bundle_id: String,
}

#[derive(Clone, Debug, Default)]
pub struct LsAppInfo {
    pub by_pid: HashMap<i64, LsAppMeta>,
    pub by_bundle: HashMap<String, LsAppMeta>,
    pub coalition_parent: HashMap<i64, LsAppMeta>,
    pub available: bool,
}

#[derive(Clone, Debug)]
pub struct ProcessRecord {
    pub pid: i64,
    pub ppid: i64,
    pub rss_kb: u64,
    pub mem_mb: f64,
    pub cpu_percent: f64,
    pub user: String,
    pub comm: String,
    pub name: String,
    pub bundle_path: Option<String>,
}

#[derive(Clone, Debug)]
pub struct LiveProcess {
    pub pid: i64,
    pub user: String,
    pub comm: String,
    pub name: String,
    pub bundle_path: Option<String>,
}

#[derive(Clone, Debug)]
pub struct Telemetry {
    pub system_memory: SystemMemory,
    pub processes: Vec<ProcessRecord>,
    pub lsappinfo: LsAppInfo,
}

fn round1(v: f64) -> f64 {
    (v * 10.0).round() / 10.0
}

fn round2(v: f64) -> f64 {
    (v * 100.0).round() / 100.0
}

/// Rounds to nearest integer using Python 3 round-half-to-even semantics for exact formatting parity.
fn round_ties_even(v: f64) -> i64 {
    let floor = v.floor();
    let diff = v - floor;
    if (diff - 0.5).abs() < 1e-9 {
        let f_i = floor as i64;
        if f_i % 2 == 0 {
            f_i
        } else {
            f_i + 1
        }
    } else {
        v.round() as i64
    }
}

pub fn format_mb(mb: f64) -> String {
    if mb >= 1024.0 {
        format!("{:.2} GB", mb / 1024.0)
    } else {
        format!("{} MB", round_ties_even(mb))
    }
}

/// Extract top-level `.app` bundle path even for nested `Helper.app` executables.
/// Matches Python `^(.+?\.app)(?:/|$)` (non-greedy first `.app` boundary).
pub fn extract_top_app_bundle(comm: &str) -> Option<String> {
    let trimmed = comm.trim();
    if trimmed.len() < 5 {
        return None;
    }
    let bytes = trimmed.as_bytes();
    let mut search_from = 1usize; // At least 1 char before `.app`
    while search_from + 4 <= bytes.len() {
        let rel = trimmed[search_from..].find(".app")?;
        let idx = search_from + rel;
        let end = idx + 4;
        if end == bytes.len() || bytes[end] == b'/' {
            return Some(trimmed[..end].to_string());
        }
        search_from = idx + 1;
    }
    None
}

fn basename_str(comm: &str) -> String {
    let trimmed = comm.trim_end_matches('/');
    if let Some(pos) = trimmed.rfind('/') {
        let tail = &trimmed[pos + 1..];
        if !tail.is_empty() {
            return tail.to_string();
        }
    }
    comm.to_string()
}

fn bundle_stem(bundle_path: &str) -> String {
    Path::new(bundle_path)
        .file_stem()
        .and_then(|s| s.to_str())
        .unwrap_or(bundle_path)
        .trim()
        .to_string()
}

fn is_system_user(user: &str) -> bool {
    let cleaned = user.trim();
    cleaned == "root" || cleaned.starts_with('_')
}

fn is_critical_name(name: &str, bundle_path: Option<&str>) -> bool {
    let n_low = name.trim().to_lowercase();
    if !n_low.is_empty() && CRITICAL_PROCESS_NAMES.contains(&n_low.as_str()) {
        return true;
    }
    if let Some(bp) = bundle_path {
        let stem_low = bundle_stem(bp).to_lowercase();
        if !stem_low.is_empty() && CRITICAL_PROCESS_NAMES.contains(&stem_low.as_str()) {
            return true;
        }
    }
    false
}

pub fn parse_system_memory(hw_memsize_text: &str, vm_stat_text: &str) -> SystemMemory {
    let total_bytes: u64 = hw_memsize_text.trim().parse::<u64>().unwrap_or(0);

    let mut page_size: u64 = 16384;
    let low_header = vm_stat_text
        .lines()
        .next()
        .unwrap_or("")
        .to_ascii_lowercase();
    if let Some(idx) = low_header.find("page size of ") {
        let after = &low_header[idx + "page size of ".len()..];
        let digits: String = after.chars().take_while(|c| c.is_ascii_digit()).collect();
        if let Ok(ps) = digits.parse::<u64>() {
            if ps > 0 {
                page_size = ps;
            }
        }
    }

    let mut stats: HashMap<String, u64> = HashMap::new();
    for line in vm_stat_text.lines() {
        let Some((left, right)) = line.split_once(':') else {
            continue;
        };
        let key = left.trim().trim_matches('"').trim().to_ascii_lowercase();
        let val_str = right.trim().trim_end_matches('.');
        if !val_str.is_empty() && val_str.bytes().all(|b| b.is_ascii_digit()) {
            if let Ok(v) = val_str.parse::<u64>() {
                stats.insert(key, v);
            }
        }
    }

    let wired_pages = *stats.get("pages wired down").unwrap_or(&0);
    let compressor_pages = *stats.get("pages occupied by compressor").unwrap_or(&0);
    let active_pages = *stats.get("pages active").unwrap_or(&0);
    let inactive_pages = *stats.get("pages inactive").unwrap_or(&0);
    let speculative_pages = *stats.get("pages speculative").unwrap_or(&0);
    let free_pages = *stats.get("pages free").unwrap_or(&0);
    let purgeable_pages = *stats.get("pages purgeable").unwrap_or(&0);
    let anon_pages = *stats.get("anonymous pages").unwrap_or(&0);
    let file_backed_pages = *stats.get("file-backed pages").unwrap_or(&0);

    let app_pages = if anon_pages > 0 {
        anon_pages.saturating_sub(purgeable_pages)
    } else {
        active_pages
    };

    let mut used_bytes = (app_pages + wired_pages + compressor_pages).saturating_mul(page_size);
    if total_bytes > 0 && used_bytes > total_bytes {
        used_bytes = total_bytes;
    }
    let cached_bytes = (file_backed_pages + purgeable_pages).saturating_mul(page_size);
    let free_bytes = if total_bytes > 0 {
        total_bytes.saturating_sub(used_bytes)
    } else {
        (free_pages + inactive_pages + speculative_pages).saturating_mul(page_size)
    };

    let mib = 1024.0 * 1024.0;
    let total_mb = if total_bytes > 0 {
        round1(total_bytes as f64 / mib)
    } else {
        0.0
    };
    let used_mb = round1(used_bytes as f64 / mib);
    let free_mb = round1(free_bytes as f64 / mib);
    let cached_mb = round1(cached_bytes as f64 / mib);
    let wired_mb = round1((wired_pages.saturating_mul(page_size)) as f64 / mib);
    let compressed_mb = round1((compressor_pages.saturating_mul(page_size)) as f64 / mib);
    let used_pct = if total_mb > 0.0 {
        round1(((used_mb / total_mb) * 100.0).clamp(0.0, 100.0))
    } else {
        0.0
    };

    let (pressure, pressure_label, pressure_tone) = if used_pct >= 90.0 {
        ("critical", "高压", "warn")
    } else if used_pct >= 78.0 {
        ("warn", "偏紧", "warn")
    } else {
        ("normal", "平稳", "ok")
    };

    SystemMemory {
        total_mb,
        used_mb,
        free_mb,
        cached_mb,
        wired_mb,
        compressed_mb,
        used_percent: used_pct,
        total_gb: if total_mb > 0.0 {
            round2(total_mb / 1024.0)
        } else {
            0.0
        },
        used_gb: round2(used_mb / 1024.0),
        free_gb: round2(free_mb / 1024.0),
        pressure: pressure.to_string(),
        pressure_label: pressure_label.to_string(),
        pressure_tone: pressure_tone.to_string(),
    }
}

fn extract_quoted_after(line: &str, needle: &str) -> Option<String> {
    let pos = line.find(needle)?;
    let rest = &line[pos + needle.len()..];
    let end = rest.find('"')?;
    Some(rest[..end].to_string())
}

pub fn parse_lsappinfo(text: &str) -> LsAppInfo {
    let mut info = LsAppInfo::default();

    struct EntryBuilder {
        name: String,
        app_type: String,
        bundle_path: String,
        bundle_id: String,
        pid: Option<i64>,
        coalition_pids: Vec<i64>,
    }

    let flush = |entry: Option<EntryBuilder>, out: &mut LsAppInfo| {
        let Some(e) = entry else { return };
        let top_bundle = if !e.bundle_path.is_empty() {
            extract_top_app_bundle(&e.bundle_path)
        } else {
            None
        };
        let meta = LsAppMeta {
            name: e.name,
            app_type: e.app_type.clone(),
            bundle_path: top_bundle.clone().unwrap_or(e.bundle_path),
            bundle_id: e.bundle_id,
        };
        if let Some(pid) = e.pid {
            if pid > 0 {
                out.by_pid.insert(pid, meta.clone());
            }
        }
        if let Some(tb) = top_bundle {
            let should_insert = match out.by_bundle.get(&tb) {
                None => true,
                Some(existing) => e.app_type == "Foreground" && existing.app_type != "Foreground",
            };
            if should_insert {
                out.by_bundle.insert(tb, meta.clone());
            }
        }
        if e.app_type == "Foreground" {
            for cpid in e.coalition_pids {
                out.coalition_parent.entry(cpid).or_insert_with(|| meta.clone());
            }
        }
    };

    let mut current: Option<EntryBuilder> = None;
    for line in text.lines() {
        let trimmed = line.trim_start();
        // Header pattern: `1) "Google Chrome" ASN:...`
        if let Some(paren_idx) = trimmed.find(')') {
            let digits = &trimmed[..paren_idx];
            if !digits.is_empty()
                && digits.bytes().all(|b| b.is_ascii_digit())
                && trimmed.contains("ASN:")
            {
                let after_paren = trimmed[paren_idx + 1..].trim_start();
                if let Some(rest) = after_paren.strip_prefix('"') {
                    if let Some(q_end) = rest.find('"') {
                        flush(current.take(), &mut info);
                        current = Some(EntryBuilder {
                            name: rest[..q_end].to_string(),
                            app_type: String::new(),
                            bundle_path: String::new(),
                            bundle_id: String::new(),
                            pid: None,
                            coalition_pids: Vec::new(),
                        });
                        continue;
                    }
                }
            }
        }

        let Some(cur) = current.as_mut() else {
            continue;
        };

        if line.contains("bundle path=\"") {
            if let Some(bp) = extract_quoted_after(line, "bundle path=\"") {
                cur.bundle_path = bp;
            }
        } else if line.contains("bundleID=\"") {
            if let Some(bid) = extract_quoted_after(line, "bundleID=\"") {
                cur.bundle_id = bid;
            }
        } else if line.contains("pid =") || line.contains("pid=") {
            if let Some(pid_pos) = line.find("pid") {
                let after_pid = &line[pid_pos + 3..];
                if let Some(eq_pos) = after_pid.find('=') {
                    let after_eq = after_pid[eq_pos + 1..].trim_start();
                    let pid_digits: String =
                        after_eq.chars().take_while(|c| c.is_ascii_digit()).collect();
                    if let Ok(p) = pid_digits.parse::<i64>() {
                        if let Some(t) = extract_quoted_after(after_eq, "type=\"") {
                            cur.pid = Some(p);
                            cur.app_type = t;
                        }
                    }
                }
            }
        } else if line.contains("coalition:") && line.contains('{') {
            if let (Some(lbrace), Some(rbrace)) = (line.find('{'), line.find('}')) {
                if lbrace < rbrace {
                    cur.coalition_pids = line[lbrace + 1..rbrace]
                        .split_whitespace()
                        .filter_map(|tok| tok.parse::<i64>().ok())
                        .collect();
                }
            }
        }
    }
    flush(current.take(), &mut info);
    info.available = !info.by_pid.is_empty() || !info.by_bundle.is_empty();
    info
}

pub fn parse_ps_output(text: &str) -> Vec<ProcessRecord> {
    let mut out = Vec::new();
    for line in text.lines() {
        let s = line.trim();
        if s.is_empty() {
            continue;
        }
        // Parse 5 whitespace-separated fields (pid, ppid, rss, %cpu, user) + remainder (comm)
        let mut idx = 0usize;
        let bytes = s.as_bytes();
        let mut fields: [&str; 5] = [""; 5];
        let mut ok = true;
        for slot in &mut fields {
            while idx < bytes.len() && bytes[idx].is_ascii_whitespace() {
                idx += 1;
            }
            let start = idx;
            while idx < bytes.len() && !bytes[idx].is_ascii_whitespace() {
                idx += 1;
            }
            if start == idx {
                ok = false;
                break;
            }
            *slot = &s[start..idx];
        }
        if !ok {
            continue;
        }
        let comm = s[idx..].trim();
        if comm.is_empty() {
            continue;
        }
        let Ok(pid) = fields[0].parse::<i64>() else {
            continue;
        };
        let Ok(ppid) = fields[1].parse::<i64>() else {
            continue;
        };
        let Ok(rss_kb) = fields[2].parse::<u64>() else {
            continue;
        };
        let cpu_percent = fields[3].parse::<f64>().unwrap_or(0.0);
        let user = fields[4].to_string();
        let name = basename_str(comm);
        let bundle_path = extract_top_app_bundle(comm);

        out.push(ProcessRecord {
            pid,
            ppid,
            rss_kb,
            mem_mb: rss_kb as f64 / 1024.0,
            cpu_percent,
            user,
            comm: comm.to_string(),
            name,
            bundle_path,
        });
    }
    out
}

fn read_hw_memsize_fast() -> Option<u64> {
    let mut val: u64 = 0;
    let mut len: usize = std::mem::size_of::<u64>();
    let name = b"hw.memsize\0";
    let rc = unsafe {
        sysctlbyname(
            name.as_ptr() as *const c_char,
            &mut val as *mut u64 as *mut c_void,
            &mut len,
            std::ptr::null(),
            0,
        )
    };
    if rc == 0 && val > 0 {
        Some(val)
    } else {
        None
    }
}

fn system_memory_from_kernel(vm: &crate::darwin_proc::KernelVmSnapshot) -> SystemMemory {
    let synth_vm = format!(
        "Mach Virtual Memory Statistics: (page size of {} bytes)\n\
         Pages free: {}.\n\
         Pages active: {}.\n\
         Pages inactive: {}.\n\
         Pages speculative: {}.\n\
         Pages wired down: {}.\n\
         Pages purgeable: {}.\n\
         File-backed pages: {}.\n\
         Anonymous pages: {}.\n\
         Pages occupied by compressor: {}.\n",
        vm.page_size,
        vm.free_pages,
        vm.active_pages,
        vm.inactive_pages,
        vm.speculative_pages,
        vm.wired_pages,
        vm.purgeable_pages,
        vm.external_pages,
        vm.internal_pages,
        vm.compressor_pages,
    );
    parse_system_memory(&vm.total_bytes.to_string(), &synth_vm)
}

fn build_lsappinfo_from_bundles(processes: &[ProcessRecord]) -> LsAppInfo {
    let mut info = LsAppInfo::default();
    for p in processes {
        let Some(ref bp) = p.bundle_path else {
            continue;
        };
        if !info.by_bundle.contains_key(bp) {
            let summary = crate::darwin_proc::inspect_app_bundle_plist(bp);
            let meta = LsAppMeta {
                name: summary.display_name,
                app_type: summary.app_type.to_string(),
                bundle_path: bp.clone(),
                bundle_id: summary.bundle_id,
            };
            info.by_bundle.insert(bp.clone(), meta);
        }
        // Register direct bundle executable `<App>.app/Contents/MacOS/<Exec>` as primary PID
        let macos_prefix = format!("{}/Contents/MacOS/", bp);
        if p.comm.starts_with(&macos_prefix) && !p.comm[macos_prefix.len()..].contains('/') {
            if let Some(meta) = info.by_bundle.get(bp).cloned() {
                info.by_pid.entry(p.pid).or_insert(meta);
            }
        }
    }
    info.available = !info.by_bundle.is_empty() || !info.by_pid.is_empty();
    info
}

pub fn collect_telemetry() -> Telemetry {
    let system_memory = match crate::darwin_proc::query_kernel_vm() {
        Some(k_vm) => system_memory_from_kernel(&k_vm),
        None => {
            let mem_s = read_hw_memsize_fast().map(|b| b.to_string()).unwrap_or_default();
            let vm_s = run_cmd_bounded("/usr/bin/vm_stat", &[], Duration::from_millis(2500))
                .ok()
                .filter(|o| o.code == 0)
                .map(|o| o.stdout)
                .unwrap_or_default();
            parse_system_memory(&mem_s, &vm_s)
        }
    };

    let k_procs = crate::darwin_proc::list_all_kernel_processes();
    if !k_procs.is_empty() {
        let processes: Vec<ProcessRecord> = k_procs
            .into_iter()
            .map(|kp| ProcessRecord {
                pid: kp.pid,
                ppid: kp.ppid,
                rss_kb: kp.rss_kb,
                mem_mb: kp.rss_kb as f64 / 1024.0,
                cpu_percent: 0.0,
                user: kp.user,
                bundle_path: extract_top_app_bundle(&kp.comm),
                comm: kp.comm,
                name: kp.name,
            })
            .collect();
        let lsappinfo = build_lsappinfo_from_bundles(&processes);
        return Telemetry {
            system_memory,
            processes,
            lsappinfo,
        };
    }

    let (ps_out, ls_out) = thread::scope(|s| {
        let ps_h = s.spawn(|| {
            run_cmd_bounded(
                "/bin/ps",
                &["-axo", "pid=,ppid=,rss=,%cpu=,user=,comm="],
                Duration::from_millis(2500),
            )
            .ok()
            .filter(|o| o.code == 0)
            .map(|o| o.stdout)
            .unwrap_or_default()
        });
        let ls_h = s.spawn(|| {
            run_cmd_bounded("/usr/bin/lsappinfo", &["list"], Duration::from_millis(2500))
                .ok()
                .filter(|o| o.code == 0)
                .map(|o| o.stdout)
                .unwrap_or_default()
        });
        (
            ps_h.join().unwrap_or_default(),
            ls_h.join().unwrap_or_default(),
        )
    });

    Telemetry {
        system_memory,
        processes: parse_ps_output(&ps_out),
        lsappinfo: parse_lsappinfo(&ls_out),
    }
}

pub fn load_telemetry_from_fixture_dir(dir: &Path) -> Telemetry {
    let memsize = fs::read_to_string(dir.join("memsize.txt")).unwrap_or_default();
    let vm_stat = fs::read_to_string(dir.join("vm_stat.txt")).unwrap_or_default();
    let ps = fs::read_to_string(dir.join("ps.txt")).unwrap_or_default();
    let lsappinfo = fs::read_to_string(dir.join("lsappinfo.txt")).unwrap_or_default();
    Telemetry {
        system_memory: parse_system_memory(&memsize, &vm_stat),
        processes: parse_ps_output(&ps),
        lsappinfo: parse_lsappinfo(&lsappinfo),
    }
}

fn resolve_host_pid(env: &HashMap<String, String>) -> Option<i64> {
    let raw = env.get("EDGEDECK_HOST_PID")?.trim();
    if !raw.is_empty() && raw.bytes().all(|b| b.is_ascii_digit()) {
        if let Ok(pid) = raw.parse::<i64>() {
            if pid > 0 {
                return Some(pid);
            }
        }
    }
    None
}

fn termination_block_reason(
    pid: i64,
    user: &str,
    name: &str,
    bundle_path: Option<&str>,
    self_pid: i64,
    host_pid: Option<i64>,
    parent_pid: i64,
) -> Option<String> {
    if pid <= 100 {
        return Some("系统保留 PID (<= 100)，禁止结束".to_string());
    }
    if pid == self_pid || pid == parent_pid {
        return Some("当前扩展进程，禁止自我结束".to_string());
    }
    if host_pid == Some(pid) {
        return Some("EdgeDeck 宿主进程，禁止结束".to_string());
    }
    if is_system_user(user) {
        return Some(format!("系统账户进程 ({})，禁止结束", user));
    }
    if is_critical_name(name, bundle_path) {
        return Some(format!("系统/宿主关键进程 ({})，禁止结束", name));
    }
    None
}

fn classify_process(proc_rec: &ProcessRecord, ls_info: &LsAppInfo) -> (&'static str, &'static str, Option<String>) {
    let ls_pid = ls_info.by_pid.get(&proc_rec.pid);
    let ls_bundle = proc_rec
        .bundle_path
        .as_deref()
        .and_then(|b| ls_info.by_bundle.get(b));
    let ls_meta = ls_bundle.or(ls_pid);
    let ls_name = ls_meta
        .map(|m| m.name.as_str())
        .filter(|s| !s.is_empty())
        .map(String::from);

    if ls_bundle.map(|m| m.app_type.as_str()) == Some("Foreground")
        || ls_pid.map(|m| m.app_type.as_str()) == Some("Foreground")
    {
        return ("app", "foreground_app", ls_name);
    }

    if !ls_info.available {
        if let Some(bundle) = proc_rec.bundle_path.as_deref() {
            if bundle.starts_with("/Applications/")
                || bundle.starts_with("/System/Applications/")
                || bundle.contains("/Applications/")
            {
                return ("app", "foreground_app", Some(bundle_stem(bundle)));
            }
        }
    }

    if is_system_user(&proc_rec.user) {
        return ("background", "system_daemon", ls_name);
    }

    let pid_ui = ls_pid
        .map(|m| matches!(m.app_type.as_str(), "UIElement" | "BackgroundOnly"))
        .unwrap_or(false);
    let bundle_ui = ls_bundle
        .map(|m| matches!(m.app_type.as_str(), "UIElement" | "BackgroundOnly"))
        .unwrap_or(false);
    if pid_ui || bundle_ui || proc_rec.comm.contains(".appex/") {
        return ("background", "ui_element", ls_name);
    }

    ("background", "user_service", ls_name)
}

fn pick_primary_process<'a>(
    members: &'a [&'a ProcessRecord],
    ls_by_pid: &HashMap<i64, LsAppMeta>,
) -> &'a ProcessRecord {
    for &m in members {
        if ls_by_pid.contains_key(&m.pid) {
            return m;
        }
    }
    let non_helpers: Vec<&ProcessRecord> = members
        .iter()
        .copied()
        .filter(|m| {
            let low = m.comm.to_lowercase();
            !low.contains("helper") && !low.contains("/frameworks/")
        })
        .collect();
    if !non_helpers.is_empty() {
        return non_helpers
            .into_iter()
            .min_by(|a, b| {
                a.pid
                    .cmp(&b.pid)
                    .then_with(|| b.mem_mb.partial_cmp(&a.mem_mb).unwrap_or(Ordering::Equal))
            })
            .unwrap();
    }
    members
        .iter()
        .copied()
        .max_by(|a, b| a.mem_mb.partial_cmp(&b.mem_mb).unwrap_or(Ordering::Equal))
        .unwrap()
}

fn evaluate_entry_status(
    category: &str,
    total_mb: f64,
    share_pct: f64,
    config: &TaskManagerConfig,
) -> (&'static str, &'static str, &'static str, Option<String>) {
    let app_anom = config.app_anomaly_threshold_mb as f64;
    let bg_heavy = config.bg_highlight_threshold_mb as f64;
    let bg_anom = config.bg_anomaly_threshold_mb as f64;

    if category == "app" {
        if total_mb > app_anom {
            return (
                "anomaly",
                "异常高耗",
                "danger",
                Some(format!("超过应用红线 {} MB", config.app_anomaly_threshold_mb)),
            );
        }
        if total_mb > APP_SHARE_ANOMALY_MIN_MB && share_pct > APP_SHARE_ANOMALY_PERCENT {
            return (
                "anomaly",
                "异常高耗",
                "danger",
                Some(format!("超过 1536 MB 且占整机 {:.1}%", share_pct)),
            );
        }
        if total_mb >= app_anom * 0.5 {
            return (
                "watch",
                "偏高",
                "warn",
                Some(format!(
                    "达到应用红线 50% ({} MB)",
                    (app_anom * 0.5) as i64
                )),
            );
        }
        return ("normal", "正常", "neutral", None);
    }

    if total_mb > bg_anom {
        return (
            "anomaly",
            "异常高耗",
            "danger",
            Some(format!("超过后台红线 {} MB", config.bg_anomaly_threshold_mb)),
        );
    }
    if total_mb > bg_heavy {
        return (
            "heavy",
            "内存较大",
            "warn",
            Some(format!(
                "超过后台较大阈值 {} MB",
                config.bg_highlight_threshold_mb
            )),
        );
    }
    ("normal", "正常", "neutral", None)
}

fn subcategory_label(sub: &str) -> &'static str {
    match sub {
        "foreground_app" => "前台应用",
        "ui_element" => "菜单栏常驻",
        "user_service" => "用户后台",
        "system_daemon" => "系统守护",
        _ => "其他",
    }
}

struct GroupEntry {
    id: String,
    name: String,
    name_low: String,
    process_name: String,
    total_mb: f64,
    memory_formatted: String,
    share_percent: f64,
    cpu_percent: f64,
    process_count: usize,
    primary_pid: i64,
    pids: Vec<i64>,
    user: String,
    bundle_path: Option<String>,
    category: &'static str,
    subcategory: &'static str,
    subcategory_label: &'static str,
    status: &'static str,
    status_label: &'static str,
    tone: &'static str,
    reason: Option<String>,
    can_terminate: bool,
    terminate_block_reason: Option<String>,
}

impl GroupEntry {
    fn to_json(&self) -> JsonValue {
        JsonValue::obj(vec![
            ("id", JsonValue::Str(self.id.clone())),
            ("name", JsonValue::Str(self.name.clone())),
            ("processName", JsonValue::Str(self.process_name.clone())),
            ("totalMB", JsonValue::Number(self.total_mb)),
            (
                "memoryFormatted",
                JsonValue::Str(self.memory_formatted.clone()),
            ),
            ("sharePercent", JsonValue::Number(self.share_percent)),
            ("cpuPercent", JsonValue::Number(self.cpu_percent)),
            ("processCount", JsonValue::Number(self.process_count as f64)),
            ("primaryPID", JsonValue::Number(self.primary_pid as f64)),
            (
                "pids",
                JsonValue::Array(
                    self.pids
                        .iter()
                        .map(|&p| JsonValue::Number(p as f64))
                        .collect(),
                ),
            ),
            ("user", JsonValue::Str(self.user.clone())),
            (
                "bundlePath",
                match &self.bundle_path {
                    Some(b) => JsonValue::Str(b.clone()),
                    None => JsonValue::Null,
                },
            ),
            ("category", JsonValue::Str(self.category.to_string())),
            ("subcategory", JsonValue::Str(self.subcategory.to_string())),
            (
                "subcategoryLabel",
                JsonValue::Str(self.subcategory_label.to_string()),
            ),
            ("status", JsonValue::Str(self.status.to_string())),
            ("statusLabel", JsonValue::Str(self.status_label.to_string())),
            ("tone", JsonValue::Str(self.tone.to_string())),
            (
                "reason",
                match &self.reason {
                    Some(r) => JsonValue::Str(r.clone()),
                    None => JsonValue::Null,
                },
            ),
            ("canTerminate", JsonValue::Bool(self.can_terminate)),
            (
                "terminateBlockReason",
                match &self.terminate_block_reason {
                    Some(r) => JsonValue::Str(r.clone()),
                    None => JsonValue::Null,
                },
            ),
        ])
    }
}

pub fn build_snapshot(
    telemetry: &Telemetry,
    config: &TaskManagerConfig,
    env: &HashMap<String, String>,
) -> JsonValue {
    let sys_mem = &telemetry.system_memory;
    let total_mem_mb = sys_mem.total_mb;
    let processes = &telemetry.processes;
    let ls_info = &telemetry.lsappinfo;

    let self_pid = std::process::id() as i64;
    let parent_pid = unsafe { getppid() } as i64;
    let host_pid = resolve_host_pid(env);

    struct Bucket<'a> {
        category: &'static str,
        subcategory: &'static str,
        bundle_path: Option<String>,
        ls_name: Option<String>,
        members: Vec<&'a ProcessRecord>,
    }

    let mut bucket_index: HashMap<(String, String, String), usize> = HashMap::new();
    let mut buckets: Vec<Bucket> = Vec::new();

    for proc_rec in processes {
        let (category, subcategory, ls_name) = classify_process(proc_rec, ls_info);
        if category == "background" && subcategory == "system_daemon" && !config.include_system_daemons {
            continue;
        }
        let group_key = if config.group_by_app_bundle {
            if let Some(ref bp) = proc_rec.bundle_path {
                (category.to_string(), "bundle".to_string(), bp.clone())
            } else {
                (category.to_string(), "pid".to_string(), proc_rec.pid.to_string())
            }
        } else {
            (category.to_string(), "pid".to_string(), proc_rec.pid.to_string())
        };

        if let Some(&b_idx) = bucket_index.get(&group_key) {
            let b = &mut buckets[b_idx];
            if b.subcategory != "ui_element" && subcategory == "ui_element" {
                b.subcategory = "ui_element";
            }
            if b.ls_name.is_none() && ls_name.is_some() {
                b.ls_name = ls_name;
            }
            b.members.push(proc_rec);
        } else {
            let idx = buckets.len();
            bucket_index.insert(group_key, idx);
            buckets.push(Bucket {
                category,
                subcategory,
                bundle_path: proc_rec.bundle_path.clone(),
                ls_name,
                members: vec![proc_rec],
            });
        }
    }

    let mut all_apps: Vec<GroupEntry> = Vec::new();
    let mut all_bg: Vec<GroupEntry> = Vec::new();

    for bucket in buckets {
        let primary = pick_primary_process(&bucket.members, &ls_info.by_pid);
        let raw_mem_sum: f64 = bucket.members.iter().map(|m| m.mem_mb).sum();
        let total_mb = round1(raw_mem_sum);
        let raw_cpu_sum: f64 = bucket.members.iter().map(|m| m.cpu_percent).sum();
        let cpu_pct = round1(raw_cpu_sum);
        let share_pct = if total_mem_mb > 0.0 {
            round2((total_mb / total_mem_mb) * 100.0)
        } else {
            0.0
        };

        let display_name = if config.group_by_app_bundle {
            if let Some(ref bp) = bucket.bundle_path {
                bucket.ls_name.clone().unwrap_or_else(|| bundle_stem(bp))
            } else {
                primary.name.clone()
            }
        } else {
            primary.name.clone()
        };

        let (status, status_label, tone, reason) =
            evaluate_entry_status(bucket.category, total_mb, share_pct, config);

        let mut block_reason = termination_block_reason(
            primary.pid,
            &primary.user,
            &display_name,
            bucket.bundle_path.as_deref(),
            self_pid,
            host_pid,
            parent_pid,
        );
        if block_reason.is_none() && is_critical_name(&primary.name, bucket.bundle_path.as_deref()) {
            block_reason = Some(format!("系统/宿主关键进程 ({})，禁止结束", primary.name));
        }

        let mut pids: Vec<i64> = bucket.members.iter().map(|m| m.pid).collect();
        pids.sort_unstable();

        let entry = GroupEntry {
            id: format!("{}-{}", bucket.category, primary.pid),
            name_low: display_name.to_lowercase(),
            name: display_name,
            process_name: primary.name.clone(),
            total_mb,
            memory_formatted: format_mb(total_mb),
            share_percent: share_pct,
            cpu_percent: cpu_pct,
            process_count: bucket.members.len(),
            primary_pid: primary.pid,
            pids,
            user: primary.user.clone(),
            bundle_path: bucket.bundle_path,
            category: bucket.category,
            subcategory: bucket.subcategory,
            subcategory_label: subcategory_label(bucket.subcategory),
            status,
            status_label,
            tone,
            reason,
            can_terminate: block_reason.is_none(),
            terminate_block_reason: block_reason,
        };

        if bucket.category == "app" {
            all_apps.push(entry);
        } else {
            all_bg.push(entry);
        }
    }

    let sort_entries = |list: &mut Vec<GroupEntry>| {
        list.sort_by(|a, b| {
            b.total_mb
                .partial_cmp(&a.total_mb)
                .unwrap_or(Ordering::Equal)
                .then_with(|| {
                    b.cpu_percent
                        .partial_cmp(&a.cpu_percent)
                        .unwrap_or(Ordering::Equal)
                })
                .then_with(|| a.name_low.cmp(&b.name_low))
        });
    };
    sort_entries(&mut all_apps);
    sort_entries(&mut all_bg);

    let app_anom_indices: Vec<usize> = all_apps
        .iter()
        .enumerate()
        .filter(|(_, e)| e.status == "anomaly")
        .map(|(i, _)| i)
        .collect();
    let bg_anom_indices: Vec<usize> = all_bg
        .iter()
        .enumerate()
        .filter(|(_, e)| e.status == "anomaly")
        .map(|(i, _)| i)
        .collect();
    let heavy_bg_indices: Vec<usize> = all_bg
        .iter()
        .enumerate()
        .filter(|(_, e)| matches!(e.status, "heavy" | "anomaly"))
        .map(|(i, _)| i)
        .collect();

    let mut all_anomalies: Vec<&GroupEntry> = app_anom_indices
        .iter()
        .map(|&i| &all_apps[i])
        .chain(bg_anom_indices.iter().map(|&i| &all_bg[i]))
        .collect();
    all_anomalies.sort_by(|a, b| {
        b.total_mb
            .partial_cmp(&a.total_mb)
            .unwrap_or(Ordering::Equal)
            .then_with(|| a.name_low.cmp(&b.name_low))
    });

    let total_processes = processes.len();
    let app_anom_count = app_anom_indices.len();
    let bg_anom_count = bg_anom_indices.len();
    let heavy_bg_count = heavy_bg_indices.len();
    let total_anom_count = all_anomalies.len();

    let (badge, tone) = if total_anom_count > 0 {
        (format!("{} 项异常高耗", total_anom_count), "warn")
    } else if heavy_bg_count > 0 {
        (format!("{} 后台较大", heavy_bg_count), "accent")
    } else {
        ("内存平稳".to_string(), "ok")
    };

    let summary = format!(
        "整机已用 {:.1}/{:.0} GB ({:.0}%) · 应用异常 {} · 后台较大 {}",
        sys_mem.used_gb, sys_mem.total_gb, sys_mem.used_percent, app_anom_count, heavy_bg_count
    );

    let bg_metric_tone = if bg_anom_count > 0 {
        "warn"
    } else if heavy_bg_count > 0 {
        "accent"
    } else {
        "neutral"
    };

    let metrics = JsonValue::Array(vec![
        JsonValue::obj(vec![
            ("label", JsonValue::Str("整机内存".to_string())),
            ("value", JsonValue::Str(format!("{:.0}%", sys_mem.used_percent))),
            ("tone", JsonValue::Str(sys_mem.pressure_tone.clone())),
        ]),
        JsonValue::obj(vec![
            ("label", JsonValue::Str("应用异常".to_string())),
            ("value", JsonValue::Str(format!("{} 项", app_anom_count))),
            (
                "tone",
                JsonValue::Str(if app_anom_count > 0 { "warn" } else { "ok" }.to_string()),
            ),
        ]),
        JsonValue::obj(vec![
            ("label", JsonValue::Str("后台较大".to_string())),
            ("value", JsonValue::Str(format!("{} 项", heavy_bg_count))),
            ("tone", JsonValue::Str(bg_metric_tone.to_string())),
        ]),
        JsonValue::obj(vec![
            ("label", JsonValue::Str("活跃进程".to_string())),
            ("value", JsonValue::Str(total_processes.to_string())),
            ("tone", JsonValue::Str("neutral".to_string())),
        ]),
    ]);

    let mut spotlight: Vec<&GroupEntry> = all_anomalies.clone();
    for &idx in &heavy_bg_indices {
        if all_bg[idx].status == "heavy" {
            spotlight.push(&all_bg[idx]);
        }
    }
    if spotlight.is_empty() {
        for e in all_apps.iter().take(3) {
            spotlight.push(e);
        }
        for e in all_bg.iter().take(2) {
            spotlight.push(e);
        }
    }

    let items: Vec<JsonValue> = spotlight
        .into_iter()
        .take(6)
        .map(|entry| {
            let proc_tag = if entry.process_count > 1 {
                format!(" · {} 进程", entry.process_count)
            } else {
                String::new()
            };
            let item_tone = if matches!(entry.status, "anomaly" | "heavy") {
                "warn"
            } else {
                "neutral"
            };
            JsonValue::obj(vec![
                ("id", JsonValue::Str(entry.id.clone())),
                (
                    "label",
                    JsonValue::Str(format!("{} ({})", entry.name, entry.memory_formatted)),
                ),
                (
                    "detail",
                    JsonValue::Str(format!(
                        "{}{} · {}",
                        entry.subcategory_label, proc_tag, entry.status_label
                    )),
                ),
                ("tone", JsonValue::Str(item_tone.to_string())),
            ])
        })
        .collect();

    let app_watch_mb = round_ties_even(config.app_anomaly_threshold_mb as f64 * 0.5);
    let thresholds = JsonValue::obj(vec![
        (
            "appAnomalyThresholdMB",
            JsonValue::Number(config.app_anomaly_threshold_mb as f64),
        ),
        ("appWatchThresholdMB", JsonValue::Number(app_watch_mb as f64)),
        (
            "appShareAnomalyMinMB",
            JsonValue::Number(APP_SHARE_ANOMALY_MIN_MB),
        ),
        (
            "appShareAnomalyPercent",
            JsonValue::Number(APP_SHARE_ANOMALY_PERCENT),
        ),
        (
            "bgHighlightThresholdMB",
            JsonValue::Number(config.bg_highlight_threshold_mb as f64),
        ),
        (
            "bgAnomalyThresholdMB",
            JsonValue::Number(config.bg_anomaly_threshold_mb as f64),
        ),
        ("topN", JsonValue::Number(config.top_n as f64)),
        (
            "includeSystemDaemons",
            JsonValue::Bool(config.include_system_daemons),
        ),
        (
            "groupByAppBundle",
            JsonValue::Bool(config.group_by_app_bundle),
        ),
    ]);

    let top_n = config.top_n;
    let state = JsonValue::obj(vec![
        ("systemMemory", sys_mem.to_json()),
        ("thresholds", thresholds),
        (
            "anomalies",
            JsonValue::Array(all_anomalies.into_iter().take(top_n).map(|e| e.to_json()).collect()),
        ),
        (
            "apps",
            JsonValue::Array(all_apps.iter().take(top_n).map(|e| e.to_json()).collect()),
        ),
        (
            "background",
            JsonValue::Array(all_bg.iter().take(top_n).map(|e| e.to_json()).collect()),
        ),
        ("appAnomalyCount", JsonValue::Number(app_anom_count as f64)),
        ("bgAnomalyCount", JsonValue::Number(bg_anom_count as f64)),
        (
            "heavyBackgroundCount",
            JsonValue::Number(heavy_bg_count as f64),
        ),
        ("totalApps", JsonValue::Number(all_apps.len() as f64)),
        ("totalBackground", JsonValue::Number(all_bg.len() as f64)),
        ("totalProcesses", JsonValue::Number(total_processes as f64)),
    ]);

    JsonValue::obj(vec![
        ("badge", JsonValue::Str(badge)),
        ("tone", JsonValue::Str(tone.to_string())),
        ("summary", JsonValue::Str(summary)),
        ("metrics", metrics),
        ("items", JsonValue::Array(items)),
        ("updatedAt", JsonValue::Str(now_iso8601_local())),
        ("config", config.to_json()),
        ("state", state),
    ])
}

pub fn lookup_live_process(pid: i64) -> Option<LiveProcess> {
    if let Some(kp) = crate::darwin_proc::query_single_process(pid) {
        return Some(LiveProcess {
            pid: kp.pid,
            user: kp.user,
            bundle_path: extract_top_app_bundle(&kp.comm),
            comm: kp.comm,
            name: kp.name,
        });
    }
    None
}

pub fn terminate_pid_with<F, K>(
    params: &JsonValue,
    env: &HashMap<String, String>,
    lookup_fn: F,
    kill_fn: K,
) -> (i32, JsonValue)
where
    F: FnOnce(i64) -> Option<LiveProcess>,
    K: FnOnce(i64, c_int) -> Result<(), std::io::Error>,
{
    let pid: i64 = match params.get("pid") {
        Some(JsonValue::Bool(_)) => {
            return (
                2,
                JsonValue::obj(vec![
                    ("ok", JsonValue::Bool(false)),
                    ("error", JsonValue::Str("无效的 PID 参数".to_string())),
                ]),
            );
        }
        Some(JsonValue::Number(n)) if n.is_finite() && n.fract() == 0.0 => *n as i64,
        Some(JsonValue::Str(s)) => {
            let trimmed = s.trim();
            if !trimmed.is_empty() && trimmed.bytes().all(|b| b.is_ascii_digit()) {
                match trimmed.parse::<i64>() {
                    Ok(p) => p,
                    Err(_) => {
                        return (
                            2,
                            JsonValue::obj(vec![
                                ("ok", JsonValue::Bool(false)),
                                ("error", JsonValue::Str("缺少有效的整数 PID".to_string())),
                            ]),
                        );
                    }
                }
            } else {
                return (
                    2,
                    JsonValue::obj(vec![
                        ("ok", JsonValue::Bool(false)),
                        ("error", JsonValue::Str("缺少有效的整数 PID".to_string())),
                    ]),
                );
            }
        }
        _ => {
            return (
                2,
                JsonValue::obj(vec![
                    ("ok", JsonValue::Bool(false)),
                    ("error", JsonValue::Str("缺少有效的整数 PID".to_string())),
                ]),
            );
        }
    };

    let Some(expected_raw) = params.get_str("expectedName") else {
        return (
            2,
            JsonValue::obj(vec![
                ("ok", JsonValue::Bool(false)),
                (
                    "error",
                    JsonValue::Str("缺少 expectedName 校验参数，已拒绝结束操作".to_string()),
                ),
            ]),
        );
    };
    let expected_clean = expected_raw.trim();
    if expected_clean.is_empty() {
        return (
            2,
            JsonValue::obj(vec![
                ("ok", JsonValue::Bool(false)),
                (
                    "error",
                    JsonValue::Str("缺少 expectedName 校验参数，已拒绝结束操作".to_string()),
                ),
            ]),
        );
    }

    let dry = is_dry_run(params, env);
    let self_pid = std::process::id() as i64;
    let parent_pid = unsafe { getppid() } as i64;
    let host_pid = resolve_host_pid(env);

    if pid <= 100 {
        return (
            2,
            JsonValue::obj(vec![
                ("ok", JsonValue::Bool(false)),
                (
                    "error",
                    JsonValue::Str(format!("拒绝结束系统保留进程 PID {} (<= 100)", pid)),
                ),
            ]),
        );
    }
    if pid == self_pid || pid == parent_pid {
        return (
            2,
            JsonValue::obj(vec![
                ("ok", JsonValue::Bool(false)),
                (
                    "error",
                    JsonValue::Str(format!("拒绝结束当前扩展自身进程 PID {}", pid)),
                ),
            ]),
        );
    }
    if host_pid == Some(pid) {
        return (
            2,
            JsonValue::obj(vec![
                ("ok", JsonValue::Bool(false)),
                (
                    "error",
                    JsonValue::Str(format!("拒绝结束 EdgeDeck 宿主进程 PID {}", pid)),
                ),
            ]),
        );
    }

    let Some(live) = lookup_fn(pid) else {
        return (
            1,
            JsonValue::obj(vec![
                ("ok", JsonValue::Bool(false)),
                (
                    "error",
                    JsonValue::Str(format!("目标进程 PID {} 不存在或已退出", pid)),
                ),
            ]),
        );
    };

    if let Some(block_reason) = termination_block_reason(
        pid,
        &live.user,
        &live.name,
        live.bundle_path.as_deref(),
        self_pid,
        host_pid,
        parent_pid,
    ) {
        return (
            2,
            JsonValue::obj(vec![
                ("ok", JsonValue::Bool(false)),
                (
                    "error",
                    JsonValue::Str(format!("安全策略拒绝：{}", block_reason)),
                ),
                ("pid", JsonValue::Number(pid as f64)),
                ("liveName", JsonValue::Str(live.name)),
            ]),
        );
    }

    let mut live_candidates: HashSet<String> = HashSet::new();
    live_candidates.insert(live.name.trim().to_lowercase());
    if let Some(ref bp) = live.bundle_path {
        live_candidates.insert(bundle_stem(bp).to_lowercase());
    }
    if !live_candidates.contains(&expected_clean.to_lowercase()) {
        return (
            2,
            JsonValue::obj(vec![
                ("ok", JsonValue::Bool(false)),
                (
                    "error",
                    JsonValue::Str(format!(
                        "进程名称校验不匹配（期望 '{}'，实测 '{}'），已拒绝操作以防误杀",
                        expected_clean, live.name
                    )),
                ),
                ("pid", JsonValue::Number(pid as f64)),
                ("liveName", JsonValue::Str(live.name)),
            ]),
        );
    }

    if dry {
        return (
            0,
            JsonValue::obj(vec![
                ("ok", JsonValue::Bool(true)),
                ("dryRun", JsonValue::Bool(true)),
                ("pid", JsonValue::Number(pid as f64)),
                ("processName", JsonValue::Str(live.name.clone())),
                ("signal", JsonValue::Str("SIGTERM".to_string())),
                (
                    "message",
                    JsonValue::Str(format!(
                        "试运行：将向 {} (PID {}) 发送温和 SIGTERM",
                        live.name, pid
                    )),
                ),
            ]),
        );
    }

    match kill_fn(pid, SIGTERM_NUM) {
        Ok(()) => (
            0,
            JsonValue::obj(vec![
                ("ok", JsonValue::Bool(true)),
                ("terminated", JsonValue::Bool(true)),
                ("pid", JsonValue::Number(pid as f64)),
                ("processName", JsonValue::Str(live.name.clone())),
                ("signal", JsonValue::Str("SIGTERM".to_string())),
                (
                    "message",
                    JsonValue::Str(format!(
                        "已向 {} (PID {}) 发送温和退出信号 (SIGTERM)",
                        live.name, pid
                    )),
                ),
            ]),
        ),
        Err(err) => {
            if err.raw_os_error() == Some(3) {
                // ESRCH
                (
                    1,
                    JsonValue::obj(vec![
                        ("ok", JsonValue::Bool(false)),
                        (
                            "error",
                            JsonValue::Str(format!("进程 PID {} 已先行退出", pid)),
                        ),
                    ]),
                )
            } else {
                // EPERM or other
                (
                    2,
                    JsonValue::obj(vec![
                        ("ok", JsonValue::Bool(false)),
                        (
                            "error",
                            JsonValue::Str(format!("无权限结束进程 {} (PID {})", live.name, pid)),
                        ),
                    ]),
                )
            }
        }
    }
}

pub fn action_terminate_pid(params: &JsonValue, env: &HashMap<String, String>) -> (i32, JsonValue) {
    terminate_pid_with(params, env, lookup_live_process, |pid, sig| {
        let rc = unsafe { kill(pid as c_int, sig) };
        if rc == 0 {
            Ok(())
        } else {
            Err(std::io::Error::last_os_error())
        }
    })
}

pub fn dispatch(argv: &[String], env: &HashMap<String, String>) -> (i32, JsonValue) {
    let mut action = "status";
    let mut fixture_dir: Option<&str> = None;

    let mut i = 1usize;
    while i < argv.len() {
        let arg = argv[i].trim();
        if arg == "--fixture-dir" {
            if let Some(dir) = argv.get(i + 1) {
                fixture_dir = Some(dir.as_str());
                i += 2;
                continue;
            }
        } else if !arg.starts_with('-') && !arg.is_empty() && action == "status" && i == 1 {
            action = arg;
        } else if !arg.starts_with('-') && !arg.is_empty() && i == 1 {
            action = arg;
        }
        i += 1;
    }

    let raw_cfg = load_raw_config_json(env);
    let config = TaskManagerConfig::from_json(raw_cfg.as_ref());
    let params = load_params_json(env);

    match action {
        "status" => {
            let telemetry = if let Some(dir) = fixture_dir {
                load_telemetry_from_fixture_dir(Path::new(dir))
            } else {
                collect_telemetry()
            };
            (0, build_snapshot(&telemetry, &config, env))
        }
        "terminate-pid" => action_terminate_pid(&params, env),
        other => (
            2,
            JsonValue::obj(vec![
                ("ok", JsonValue::Bool(false)),
                ("error", JsonValue::Str(format!("Unknown action: {}", other))),
                (
                    "supportedActions",
                    JsonValue::Array(vec![
                        JsonValue::Str("status".to_string()),
                        JsonValue::Str("terminate-pid".to_string()),
                    ]),
                ),
            ]),
        ),
    }
}
