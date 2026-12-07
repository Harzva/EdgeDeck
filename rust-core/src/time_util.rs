//! Shared zero-dependency OS utilities: local & UTC ISO-8601 timestamps, civil calendar math,
//! URL percent-coding, tilde expansion, bounded-timeout subprocess runners, atomic `0600`
//! ledger persistence, and EdgeDeck extension config/params loading.

use crate::json::JsonValue;
use std::collections::HashMap;
use std::ffi::{c_int, c_long};
use std::fs::{self, OpenOptions};
use std::io::{Read, Write};
use std::os::unix::fs::{OpenOptionsExt, PermissionsExt};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicU64, Ordering};
use std::thread;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

pub const MAX_CONFIG_BYTES: u64 = 65_536;
static TMP_COUNTER: AtomicU64 = AtomicU64::new(1);

#[repr(C)]
struct LibcTm {
    tm_sec: c_int,
    tm_min: c_int,
    tm_hour: c_int,
    tm_mday: c_int,
    tm_mon: c_int,
    tm_year: c_int,
    tm_wday: c_int,
    tm_yday: c_int,
    tm_isdst: c_int,
    tm_gmtoff: c_long,
    tm_zone: *const i8,
}

extern "C" {
    fn localtime_r(timep: *const i64, result: *mut LibcTm) -> *mut LibcTm;
}

#[derive(Clone, Debug)]
pub struct CmdOutput {
    pub code: i32,
    pub stdout: String,
    pub stderr: String,
}

/// Spawns `program` with `args` (no shell, stdin `/dev/null`), drains `stdout` and `stderr`
/// concurrently to prevent 64 KB OS pipe deadlocks, and enforces a hard `timeout`.
pub fn run_cmd_bounded(
    program: &str,
    args: &[&str],
    timeout: Duration,
) -> Result<CmdOutput, String> {
    let mut child = Command::new(program)
        .args(args)
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .map_err(|e| e.to_string())?;

    let mut out_pipe = child.stdout.take();
    let mut err_pipe = child.stderr.take();

    thread::scope(|s| {
        let out_handle = s.spawn(move || {
            let mut buf = Vec::new();
            if let Some(mut r) = out_pipe.take() {
                let _ = r.read_to_end(&mut buf);
            }
            buf
        });
        let err_handle = s.spawn(move || {
            let mut buf = Vec::new();
            if let Some(mut r) = err_pipe.take() {
                let _ = r.read_to_end(&mut buf);
            }
            buf
        });

        let started = Instant::now();
        let mut polls = 0u32;
        let status = loop {
            match child.try_wait() {
                Ok(Some(st)) => break Ok(st),
                Ok(None) => {
                    if started.elapsed() >= timeout {
                        let _ = child.kill();
                        let _ = child.wait();
                        break Err(format!("command timed out after {} ms", timeout.as_millis()));
                    }
                    let sleep_ms = if polls < 12 { 1 } else { 4 };
                    polls += 1;
                    thread::sleep(Duration::from_millis(sleep_ms));
                }
                Err(e) => {
                    let _ = child.kill();
                    let _ = child.wait();
                    break Err(e.to_string());
                }
            }
        };

        let out_bytes = out_handle.join().unwrap_or_default();
        let err_bytes = err_handle.join().unwrap_or_default();
        let st = status?;
        Ok(CmdOutput {
            code: st.code().unwrap_or(-1),
            stdout: String::from_utf8_lossy(&out_bytes).into_owned(),
            stderr: String::from_utf8_lossy(&err_bytes).into_owned(),
        })
    })
}

/// Spawns `program` with `args`, feeds `input` bytes to stdin (closing stdin immediately for EOF),
/// drains `stdout` and `stderr` concurrently, and enforces `timeout`.
pub fn run_cmd_with_stdin(
    program: &str,
    args: &[&str],
    input: &[u8],
    timeout: Duration,
) -> Result<CmdOutput, String> {
    let mut child = Command::new(program)
        .args(args)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .map_err(|e| e.to_string())?;

    let mut in_pipe = child.stdin.take();
    let mut out_pipe = child.stdout.take();
    let mut err_pipe = child.stderr.take();
    let payload = input.to_vec();

    thread::scope(|s| {
        let in_handle = s.spawn(move || -> Result<(), String> {
            if let Some(mut w) = in_pipe.take() {
                w.write_all(&payload).map_err(|e| e.to_string())?;
                w.flush().map_err(|e| e.to_string())?;
            }
            Ok(())
        });
        let out_handle = s.spawn(move || {
            let mut buf = Vec::new();
            if let Some(mut r) = out_pipe.take() {
                let _ = r.read_to_end(&mut buf);
            }
            buf
        });
        let err_handle = s.spawn(move || {
            let mut buf = Vec::new();
            if let Some(mut r) = err_pipe.take() {
                let _ = r.read_to_end(&mut buf);
            }
            buf
        });

        let started = Instant::now();
        let mut polls = 0u32;
        let status = loop {
            match child.try_wait() {
                Ok(Some(st)) => break Ok(st),
                Ok(None) => {
                    if started.elapsed() >= timeout {
                        let _ = child.kill();
                        let _ = child.wait();
                        break Err(format!("command timed out after {} ms", timeout.as_millis()));
                    }
                    let sleep_ms = if polls < 12 { 1 } else { 4 };
                    polls += 1;
                    thread::sleep(Duration::from_millis(sleep_ms));
                }
                Err(e) => {
                    let _ = child.kill();
                    let _ = child.wait();
                    break Err(e.to_string());
                }
            }
        };

        let write_res = in_handle
            .join()
            .unwrap_or_else(|_| Err("stdin writer panicked".to_string()));
        let out_bytes = out_handle.join().unwrap_or_default();
        let err_bytes = err_handle.join().unwrap_or_default();
        let st = status?;
        write_res?;
        Ok(CmdOutput {
            code: st.code().unwrap_or(-1),
            stdout: String::from_utf8_lossy(&out_bytes).into_owned(),
            stderr: String::from_utf8_lossy(&err_bytes).into_owned(),
        })
    })
}

/// Atomically writes `content` to `target_path` via a sibling `0600` temporary file + `rename`.
pub fn write_atomic_0600(target_path: &Path, content: &[u8]) -> Result<(), String> {
    let parent = target_path
        .parent()
        .ok_or_else(|| "target path missing parent directory".to_string())?;
    fs::create_dir_all(parent).map_err(|e| e.to_string())?;

    let stem = target_path
        .file_name()
        .and_then(|n| n.to_str())
        .unwrap_or("ledger");
    let pid = std::process::id();
    let seq = TMP_COUNTER.fetch_add(1, Ordering::Relaxed);
    let tmp_path = parent.join(format!(".{}-{}-{}.tmp", stem, pid, seq));

    let write_res = (|| -> Result<(), String> {
        let mut file = OpenOptions::new()
            .write(true)
            .create_new(true)
            .mode(0o600)
            .open(&tmp_path)
            .map_err(|e| e.to_string())?;
        file.write_all(content).map_err(|e| e.to_string())?;
        file.flush().map_err(|e| e.to_string())?;
        fs::set_permissions(&tmp_path, fs::Permissions::from_mode(0o600))
            .map_err(|e| e.to_string())?;
        fs::rename(&tmp_path, target_path).map_err(|e| e.to_string())?;
        Ok(())
    })();

    if write_res.is_err() {
        let _ = fs::remove_file(&tmp_path);
    }
    write_res
}

pub fn now_unix_secs() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0)
}

pub fn now_unix_secs_f64() -> f64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs_f64())
        .unwrap_or(0.0)
}

/// Converts proleptic Gregorian `(year, month 1..=12, day 1..=31)` to days since `1970-01-01`.
pub fn ymd_to_days(year: i32, month: u32, day: u32) -> i64 {
    let y = (year as i64) - if month <= 2 { 1 } else { 0 };
    let era = if y >= 0 { y } else { y - 399 } / 400;
    let yoe = (y - era * 400) as u64;
    let m = month as u64;
    let doy = (153 * (if m > 2 { m - 3 } else { m + 9 }) + 2) / 5 + (day as u64) - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    era * 146_097 + (doe as i64) - 719_468
}

/// Converts days since `1970-01-01` to proleptic Gregorian `(year, month 1..=12, day 1..=31)`.
pub fn days_to_ymd(days_since_epoch: i64) -> (i32, u32, u32) {
    let z = days_since_epoch + 719_468;
    let era = if z >= 0 { z } else { z - 146_096 } / 146_097;
    let doe = (z - era * 146_097) as u64;
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365;
    let y = (yoe as i64) + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = (doy - (153 * mp + 2) / 5 + 1) as u32;
    let m = if mp < 10 { mp + 3 } else { mp - 9 } as u32;
    let year = (y + if m <= 2 { 1 } else { 0 }) as i32;
    (year, m, d)
}

/// Returns ISO/Python weekday where Monday = `0` and Sunday = `6`.
pub fn weekday_mon0(days_since_epoch: i64) -> u32 {
    (days_since_epoch + 3).rem_euclid(7) as u32
}

pub fn format_ymd(days_since_epoch: i64) -> String {
    let (y, m, d) = days_to_ymd(days_since_epoch);
    format!("{:04}-{:02}-{:02}", y, m, d)
}

pub fn parse_ymd_days(raw: &str) -> Option<i64> {
    let s = raw.trim();
    if s.len() != 10 {
        return None;
    }
    let b = s.as_bytes();
    if b[4] != b'-' || b[7] != b'-' {
        return None;
    }
    let y = s[0..4].parse::<i32>().ok()?;
    let m = s[5..7].parse::<u32>().ok()?;
    let d = s[8..10].parse::<u32>().ok()?;
    if !(1..=12).contains(&m) || !(1..=31).contains(&d) {
        return None;
    }
    let days = ymd_to_days(y, m, d);
    if days_to_ymd(days) != (y, m, d) {
        return None;
    }
    Some(days)
}

pub fn today_local_days() -> i64 {
    let unix_secs = now_unix_secs();
    let mut tm = LibcTm {
        tm_sec: 0,
        tm_min: 0,
        tm_hour: 0,
        tm_mday: 1,
        tm_mon: 0,
        tm_year: 70,
        tm_wday: 0,
        tm_yday: 0,
        tm_isdst: 0,
        tm_gmtoff: 0,
        tm_zone: std::ptr::null(),
    };
    let ptr = unsafe { localtime_r(&unix_secs, &mut tm) };
    if ptr.is_null() {
        return unix_secs.div_euclid(86400);
    }
    ymd_to_days(tm.tm_year + 1900, (tm.tm_mon + 1) as u32, tm.tm_mday as u32)
}

pub fn format_iso8601_utc(unix_secs: i64) -> String {
    let days = unix_secs.div_euclid(86400);
    let rem = unix_secs.rem_euclid(86400);
    let (y, m, d) = days_to_ymd(days);
    let hh = rem / 3600;
    let mm = (rem % 3600) / 60;
    let ss = rem % 60;
    format!(
        "{:04}-{:02}-{:02}T{:02}:{:02}:{:02}Z",
        y, m, d, hh, mm, ss
    )
}

pub fn now_iso8601_utc() -> String {
    format_iso8601_utc(now_unix_secs())
}

/// Parses ISO-8601 timestamps (`YYYY-MM-DD[T| ]HH:MM[:SS[.fff]][Z|+HH:MM|-HH:MM]`) into UTC epoch seconds.
pub fn parse_iso8601_to_unix_secs(raw: &str) -> Option<i64> {
    let s = raw.trim();
    if s.len() < 10 {
        return None;
    }
    let days = parse_ymd_days(&s[..10])?;
    if s.len() == 10 {
        return Some(days * 86400);
    }
    let sep = s.as_bytes()[10];
    if !matches!(sep, b'T' | b't' | b' ') {
        return None;
    }
    let rest = &s[11..];
    if rest.len() < 5 || rest.as_bytes()[2] != b':' {
        return None;
    }
    let hh = rest[0..2].parse::<i64>().ok()?;
    let mm = rest[3..5].parse::<i64>().ok()?;
    if !(0..=23).contains(&hh) || !(0..=59).contains(&mm) {
        return None;
    }
    let mut idx = 5usize;
    let mut ss = 0i64;
    if rest.as_bytes().get(idx) == Some(&b':') {
        if rest.len() < idx + 3 {
            return None;
        }
        ss = rest[idx + 1..idx + 3].parse::<i64>().ok()?;
        if !(0..=60).contains(&ss) {
            return None;
        }
        idx += 3;
        if matches!(rest.as_bytes().get(idx), Some(b'.' | b',')) {
            idx += 1;
            let frac_start = idx;
            while matches!(rest.as_bytes().get(idx), Some(b'0'..=b'9')) {
                idx += 1;
            }
            if idx == frac_start {
                return None;
            }
        }
    }

    let tz = &rest[idx..];
    let tz_offset_secs: i64 = if tz.is_empty() || tz == "Z" || tz == "z" {
        0
    } else if tz.starts_with('+') || tz.starts_with('-') {
        let sign = if tz.as_bytes()[0] == b'+' { 1i64 } else { -1i64 };
        let body = &tz[1..];
        let (oh, om) = if body.len() == 5 && body.as_bytes()[2] == b':' {
            (
                body[0..2].parse::<i64>().ok()?,
                body[3..5].parse::<i64>().ok()?,
            )
        } else if body.len() == 4 {
            (
                body[0..2].parse::<i64>().ok()?,
                body[2..4].parse::<i64>().ok()?,
            )
        } else if body.len() == 2 {
            (body[0..2].parse::<i64>().ok()?, 0)
        } else {
            return None;
        };
        if !(0..=23).contains(&oh) || !(0..=59).contains(&om) {
            return None;
        }
        sign * (oh * 3600 + om * 60)
    } else {
        return None;
    };

    Some(days * 86400 + hh * 3600 + mm * 60 + ss - tz_offset_secs)
}

pub fn format_iso8601_local(unix_secs: i64) -> String {
    let mut tm = LibcTm {
        tm_sec: 0,
        tm_min: 0,
        tm_hour: 0,
        tm_mday: 1,
        tm_mon: 0,
        tm_year: 70,
        tm_wday: 0,
        tm_yday: 0,
        tm_isdst: 0,
        tm_gmtoff: 0,
        tm_zone: std::ptr::null(),
    };
    let ptr = unsafe { localtime_r(&unix_secs, &mut tm) };
    if ptr.is_null() {
        return format!("{}", unix_secs);
    }
    let year = tm.tm_year + 1900;
    let month = tm.tm_mon + 1;
    let day = tm.tm_mday;
    let hour = tm.tm_hour;
    let min = tm.tm_min;
    let sec = tm.tm_sec;
    let offset_sec = tm.tm_gmtoff;
    let sign = if offset_sec >= 0 { '+' } else { '-' };
    let abs_off = offset_sec.abs();
    let off_h = abs_off / 3600;
    let off_m = (abs_off % 3600) / 60;
    format!(
        "{:04}-{:02}-{:02}T{:02}:{:02}:{:02}{}{:02}:{:02}",
        year, month, day, hour, min, sec, sign, off_h, off_m
    )
}

pub fn now_iso8601_local() -> String {
    format_iso8601_local(now_unix_secs())
}

pub fn home_dir_from_env(env: &HashMap<String, String>) -> PathBuf {
    if let Some(h) = env.get("HOME").filter(|s| !s.trim().is_empty()) {
        return PathBuf::from(h);
    }
    if let Ok(h) = std::env::var("HOME") {
        if !h.trim().is_empty() {
            return PathBuf::from(h);
        }
    }
    PathBuf::from("/")
}

pub fn expand_tilde(raw: &str, home: &Path) -> PathBuf {
    let trimmed = raw.trim();
    if trimmed == "~" {
        return home.to_path_buf();
    }
    if let Some(rest) = trimmed.strip_prefix("~/") {
        return home.join(rest);
    }
    PathBuf::from(trimmed)
}

pub fn split_tokens(raw: &str) -> Vec<String> {
    let mut seen: std::collections::HashSet<String> = std::collections::HashSet::new();
    let mut out = Vec::new();
    for part in raw.split(|c| matches!(c, ',' | '，' | ';' | '\n' | '\r')) {
        let token = part.trim();
        if token.is_empty() {
            continue;
        }
        let low = token.to_lowercase();
        if seen.insert(low) {
            out.push(token.to_string());
        }
    }
    out
}

pub fn percent_encode_all(input: &str) -> String {
    let mut out = String::with_capacity(input.len() * 2);
    for &b in input.as_bytes() {
        match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' => {
                out.push(b as char);
            }
            _ => out.push_str(&format!("%{:02X}", b)),
        }
    }
    out
}

pub fn percent_decode(input: &str) -> String {
    let bytes = input.as_bytes();
    let mut out: Vec<u8> = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' && i + 2 < bytes.len() {
            if let (Some(hi), Some(lo)) = (hex_val(bytes[i + 1]), hex_val(bytes[i + 2])) {
                out.push((hi << 4) | lo);
                i += 3;
                continue;
            }
        }
        out.push(bytes[i]);
        i += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

fn hex_val(b: u8) -> Option<u8> {
    match b {
        b'0'..=b'9' => Some(b - b'0'),
        b'a'..=b'f' => Some(b - b'a' + 10),
        b'A'..=b'F' => Some(b - b'A' + 10),
        _ => None,
    }
}

pub fn env_map_current() -> HashMap<String, String> {
    std::env::vars().collect()
}

pub fn load_raw_config_json(env: &HashMap<String, String>) -> Option<JsonValue> {
    let inline = env
        .get("EDGEDECK_EXT_CONFIG_JSON")
        .or_else(|| env.get("HARVIS_EXT_CONFIG_JSON"))
        .map(|s| s.trim());
    if let Some(raw_json) = inline {
        if !raw_json.is_empty() {
            if let Ok(v) = JsonValue::parse(raw_json) {
                if v.is_object() {
                    return Some(v);
                }
            }
        }
    }
    let cfg_path = env
        .get("EDGEDECK_EXT_CONFIG_PATH")
        .or_else(|| env.get("HARVIS_EXT_CONFIG_PATH"))
        .map(|s| s.trim());
    if let Some(cfg_path_str) = cfg_path {
        if !cfg_path_str.is_empty() {
            let home = home_dir_from_env(env);
            let path = expand_tilde(cfg_path_str, &home);
            if let Ok(meta) = fs::symlink_metadata(&path) {
                if meta.file_type().is_file() && meta.len() <= MAX_CONFIG_BYTES {
                    if let Ok(text) = fs::read_to_string(&path) {
                        if let Ok(v) = JsonValue::parse(&text) {
                            if v.is_object() {
                                return Some(v);
                            }
                        }
                    }
                }
            }
        }
    }
    None
}

pub fn load_params_json(env: &HashMap<String, String>) -> JsonValue {
    let raw = env
        .get("EDGEDECK_EXT_PARAMS_JSON")
        .or_else(|| env.get("HARVIS_EXT_PARAMS_JSON"))
        .map(String::as_str)
        .unwrap_or("{}");
    match JsonValue::parse(raw) {
        Ok(v) if v.is_object() => v,
        _ => JsonValue::Object(Vec::new()),
    }
}

pub fn is_dry_run(params: &JsonValue, env: &HashMap<String, String>) -> bool {
    if params.get_bool("dryRun") == Some(true) {
        return true;
    }
    if let Some(v) = env.get("EDGEDECK_DRY_RUN") {
        let low = v.trim().to_ascii_lowercase();
        if matches!(low.as_str(), "1" | "true" | "yes") {
            return true;
        }
    }
    false
}

pub fn clamp_i64(val: Option<f64>, default_val: i64, lo: i64, hi: i64) -> i64 {
    match val {
        Some(n) if n.is_finite() => (n.round() as i64).clamp(lo, hi),
        _ => default_val,
    }
}

pub fn truncate_chars(s: &str, max_chars: usize) -> String {
    s.chars().take(max_chars).collect()
}
