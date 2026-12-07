//! MicroShell-RS L1 native engine for `proxy-rules-radar`.
//!
//! Zero-TCC, zero-crate inspection of ProxyBridge per-app rules (`bplist00` & XML plist)
//! and local Mihomo / Clash controllers over Unix domain sockets (`/tmp/mihomo*.sock`,
//! `/tmp/*clash*.sock`) and loopback TCP (`127.0.0.1` / `localhost`, 400 ms timeout, 8 MB cap).

use crate::json::JsonValue;
use crate::plist::PlistValue;
use crate::time_util::{
    home_dir_from_env, is_dry_run, load_params_json, load_raw_config_json, now_iso8601_local,
    run_cmd_bounded, truncate_chars,
};
use std::collections::HashMap;
use std::fs;
use std::io::{self, Read, Write};
use std::net::{IpAddr, Ipv4Addr, SocketAddr, TcpStream};
use std::os::unix::net::UnixStream;
use std::path::{Path, PathBuf};
use std::time::Duration;

const PROBE_TIMEOUT: Duration = Duration::from_millis(400);
const MAX_BODY_BYTES: usize = 8 * 1024 * 1024;
const MAX_PLIST_BYTES: u64 = 16 * 1024 * 1024;
const DEFAULT_PORTS: [u16; 2] = [9090, 17890];

const PROXYBRIDGE_PLIST_REL: &str =
    "Library/Containers/com.interceptsuite.ProxyBridge/Data/Library/Preferences/com.interceptsuite.ProxyBridge.plist";

const APP_ALLOWLIST: [(&str, &str, &str); 4] = [
    ("proxybridge", "ProxyBridge", "ProxyBridge.app"),
    ("clashperapp", "ClashPerApp", "ClashPerApp.app"),
    ("clash-party", "Clash Party", "Clash Party.app"),
    ("clash-verge", "Clash Verge", "Clash Verge.app"),
];

#[derive(Clone, Debug)]
pub struct ProxyConfig {
    pub controller_port: u16,
    pub show_connections_count: bool,
    pub max_rules_in_workbench: usize,
}

impl ProxyConfig {
    pub fn to_json(&self) -> JsonValue {
        JsonValue::obj(vec![
            (
                "controllerPort",
                JsonValue::Number(self.controller_port as f64),
            ),
            (
                "showConnectionsCount",
                JsonValue::Bool(self.show_connections_count),
            ),
            (
                "maxRulesInWorkbench",
                JsonValue::Number(self.max_rules_in_workbench as f64),
            ),
        ])
    }
}

#[derive(Clone, Debug)]
pub enum ControllerTarget {
    Unix(PathBuf),
    Tcp(String, u16),
}

impl ControllerTarget {
    pub fn describe(&self) -> String {
        match self {
            ControllerTarget::Unix(p) => {
                let name = p
                    .file_name()
                    .and_then(|s| s.to_str())
                    .unwrap_or("socket.sock");
                format!("unix:{}", name)
            }
            ControllerTarget::Tcp(host, port) => format!("{}:{}", host, port),
        }
    }

    pub fn parse_spec(spec: &str) -> Option<ControllerTarget> {
        let s = spec.trim();
        if let Some(rest) = s.strip_prefix("unix:") {
            let p = rest.trim();
            if !p.is_empty() {
                return Some(ControllerTarget::Unix(PathBuf::from(p)));
            }
            return None;
        }
        let body = s.strip_prefix("tcp:").unwrap_or(s);
        let (host, port_str) = body.rsplit_once(':')?;
        let port = port_str.trim().parse::<u16>().ok()?;
        Some(ControllerTarget::Tcp(host.trim().to_string(), port))
    }
}

#[derive(Clone, Debug)]
pub struct ProxyBridgeRule {
    pub id: String,
    pub name: String,
    pub enabled: bool,
    pub processes: Vec<String>,
    pub target_hosts: Vec<String>,
    pub target_ports: Vec<String>,
    pub protocol: String,
    pub action: String,
}

impl ProxyBridgeRule {
    fn to_json(&self) -> JsonValue {
        JsonValue::obj(vec![
            ("id", JsonValue::Str(self.id.clone())),
            ("source", JsonValue::Str("ProxyBridge".to_string())),
            ("name", JsonValue::Str(self.name.clone())),
            ("enabled", JsonValue::Bool(self.enabled)),
            (
                "processes",
                JsonValue::Array(
                    self.processes
                        .iter()
                        .cloned()
                        .map(JsonValue::Str)
                        .collect(),
                ),
            ),
            (
                "targetHosts",
                JsonValue::Array(
                    self.target_hosts
                        .iter()
                        .cloned()
                        .map(JsonValue::Str)
                        .collect(),
                ),
            ),
            (
                "targetPorts",
                JsonValue::Array(
                    self.target_ports
                        .iter()
                        .cloned()
                        .map(JsonValue::Str)
                        .collect(),
                ),
            ),
            ("protocol", JsonValue::Str(self.protocol.clone())),
            ("action", JsonValue::Str(self.action.clone())),
        ])
    }

    fn fmt_detail(&self) -> String {
        let mut procs = if self.processes.is_empty() {
            "任意进程".to_string()
        } else {
            self.processes
                .iter()
                .take(3)
                .cloned()
                .collect::<Vec<_>>()
                .join(", ")
        };
        if self.processes.len() > 3 {
            procs.push_str(&format!(" +{}", self.processes.len() - 3));
        }
        let act = if self.action.is_empty() {
            "—"
        } else {
            self.action.as_str()
        };
        format!("{} · {} · {}", act, self.protocol, procs)
    }
}

#[derive(Clone, Debug)]
pub struct ProxyBridgeInfo {
    pub available: bool,
    pub active_profile: String,
    pub profiles: Vec<String>,
    pub rules: Vec<ProxyBridgeRule>,
    pub proxy_configs: Vec<JsonValue>,
    pub error: String,
}

impl ProxyBridgeInfo {
    fn to_json(&self) -> JsonValue {
        JsonValue::obj(vec![
            ("available", JsonValue::Bool(self.available)),
            ("activeProfile", JsonValue::Str(self.active_profile.clone())),
            (
                "profiles",
                JsonValue::Array(
                    self.profiles.iter().cloned().map(JsonValue::Str).collect(),
                ),
            ),
            (
                "rules",
                JsonValue::Array(self.rules.iter().map(ProxyBridgeRule::to_json).collect()),
            ),
            (
                "proxyConfigs",
                JsonValue::Array(self.proxy_configs.clone()),
            ),
            ("error", JsonValue::Str(self.error.clone())),
        ])
    }
}

#[derive(Clone, Debug)]
pub struct CoreProbeInfo {
    pub online: bool,
    pub endpoint: String,
    pub version: String,
    pub mode: String,
    pub mixed_port: Option<i64>,
    pub rule_count: usize,
    pub connection_count: usize,
    pub rules: Vec<JsonValue>,
    pub connections: Vec<JsonValue>,
    pub upload_total: f64,
    pub download_total: f64,
}

impl CoreProbeInfo {
    fn offline() -> Self {
        Self {
            online: false,
            endpoint: String::new(),
            version: String::new(),
            mode: String::new(),
            mixed_port: None,
            rule_count: 0,
            connection_count: 0,
            rules: Vec::new(),
            connections: Vec::new(),
            upload_total: 0.0,
            download_total: 0.0,
        }
    }

    fn to_json(&self) -> JsonValue {
        JsonValue::obj(vec![
            ("online", JsonValue::Bool(self.online)),
            ("endpoint", JsonValue::Str(self.endpoint.clone())),
            ("version", JsonValue::Str(self.version.clone())),
            ("mode", JsonValue::Str(self.mode.clone())),
            (
                "mixedPort",
                match self.mixed_port {
                    Some(p) => JsonValue::Number(p as f64),
                    None => JsonValue::Null,
                },
            ),
            ("ruleCount", JsonValue::Number(self.rule_count as f64)),
            (
                "connectionCount",
                JsonValue::Number(self.connection_count as f64),
            ),
            ("rules", JsonValue::Array(self.rules.clone())),
            ("connections", JsonValue::Array(self.connections.clone())),
            ("uploadTotal", JsonValue::Number(self.upload_total)),
            ("downloadTotal", JsonValue::Number(self.download_total)),
        ])
    }
}

pub fn sanitize_config(raw: Option<&JsonValue>) -> ProxyConfig {
    let mut cfg = ProxyConfig {
        controller_port: 9090,
        show_connections_count: true,
        max_rules_in_workbench: 200,
    };
    let Some(obj) = raw.filter(|v| v.is_object()) else {
        return cfg;
    };

    if let Some(p) = obj.get_f64("controllerPort") {
        let port = p as i64;
        if (1024..=65535).contains(&port) {
            cfg.controller_port = port as u16;
        }
    }
    if let Some(show) = obj.get_bool("showConnectionsCount") {
        cfg.show_connections_count = show;
    }
    if let Some(mx) = obj.get_f64("maxRulesInWorkbench") {
        let clamped = (mx as i64).clamp(20, 1000) as usize;
        cfg.max_rules_in_workbench = clamped;
    }
    cfg
}

pub fn load_config(env: &HashMap<String, String>) -> ProxyConfig {
    sanitize_config(load_raw_config_json(env).as_ref())
}

// ============================= ProxyBridge Plist =============================

fn plist_scalar_to_string(v: &PlistValue) -> String {
    match v {
        PlistValue::Str(s) => s.clone(),
        PlistValue::Int(n) => n.to_string(),
        PlistValue::Bool(b) => {
            if *b {
                "True".to_string()
            } else {
                "False".to_string()
            }
        }
        PlistValue::Float(f) => f.to_string(),
        _ => String::new(),
    }
}

fn split_plist_list(val: Option<&PlistValue>) -> Vec<String> {
    let Some(v) = val else {
        return Vec::new();
    };
    match v {
        PlistValue::Array(items) => items
            .iter()
            .map(plist_scalar_to_string)
            .map(|s| s.trim().to_string())
            .filter(|s| !s.is_empty())
            .collect(),
        PlistValue::Str(s) => s
            .replace('\n', ";")
            .split(';')
            .map(str::trim)
            .filter(|p| !p.is_empty())
            .map(String::from)
            .collect(),
        _ => Vec::new(),
    }
}

fn decode_pb_rule(raw: &PlistValue, index: usize) -> Option<ProxyBridgeRule> {
    let _ = raw.as_dict()?;
    let raw_name = raw.get_str("name").unwrap_or("").trim();
    let name = if raw_name.is_empty() {
        format!("规则 {}", index + 1)
    } else {
        raw_name.to_string()
    };
    let enabled = raw.get_bool("enabled").unwrap_or(true);
    let processes = split_plist_list(raw.get("processNames"));
    let mut target_hosts = split_plist_list(raw.get("targetHosts"));
    if target_hosts.is_empty() {
        target_hosts.push("*".to_string());
    }
    let mut target_ports = split_plist_list(raw.get("targetPorts"));
    if target_ports.is_empty() {
        target_ports.push("*".to_string());
    }
    let raw_proto = raw.get_str("protocol").unwrap_or("").trim();
    let protocol = if raw_proto.is_empty() {
        "ANY".to_string()
    } else {
        raw_proto.to_uppercase()
    };
    let action = raw.get_str("action").unwrap_or("").trim().to_string();

    Some(ProxyBridgeRule {
        id: format!("pb-{}", index + 1),
        name,
        enabled,
        processes,
        target_hosts,
        target_ports,
        protocol,
        action,
    })
}

pub fn read_proxybridge(home: &Path, plist_override: Option<&Path>) -> ProxyBridgeInfo {
    let path = plist_override
        .map(Path::to_path_buf)
        .unwrap_or_else(|| home.join(PROXYBRIDGE_PLIST_REL));

    let mut info = ProxyBridgeInfo {
        available: false,
        active_profile: String::new(),
        profiles: Vec::new(),
        rules: Vec::new(),
        proxy_configs: Vec::new(),
        error: String::new(),
    };

    let bytes = match fs::metadata(&path) {
        Err(e) if e.kind() == io::ErrorKind::NotFound => {
            info.error = "未找到 ProxyBridge 配置".to_string();
            return info;
        }
        Err(_) => {
            info.error = "无法读取 ProxyBridge 配置: OSError".to_string();
            return info;
        }
        Ok(meta) if meta.len() > MAX_PLIST_BYTES => {
            info.error = "无法读取 ProxyBridge 配置: ValueError".to_string();
            return info;
        }
        Ok(_) => match fs::read(&path) {
            Ok(b) => b,
            Err(e) if e.kind() == io::ErrorKind::NotFound => {
                info.error = "未找到 ProxyBridge 配置".to_string();
                return info;
            }
            Err(_) => {
                info.error = "无法读取 ProxyBridge 配置: OSError".to_string();
                return info;
            }
        },
    };

    let parsed = match PlistValue::parse_bytes(&bytes) {
        Ok(v) => v,
        Err(_) => {
            info.error = "无法读取 ProxyBridge 配置: InvalidFileException".to_string();
            return info;
        }
    };
    if parsed.as_dict().is_none() {
        info.error = "ProxyBridge 配置格式无效".to_string();
        return info;
    }

    let active = parsed.get_str("activeProfile").unwrap_or("").to_string();
    let profiles: Vec<String> = parsed
        .get("profiles")
        .and_then(PlistValue::as_array)
        .map(|arr| {
            arr.iter()
                .filter_map(|v| v.as_str().map(String::from))
                .collect()
        })
        .unwrap_or_default();

    let profile_rules_key = format!("profile.{}.proxyRules", active);
    let raw_rules = if !active.is_empty() {
        parsed
            .get(&profile_rules_key)
            .and_then(PlistValue::as_array)
            .or_else(|| parsed.get("proxyRules").and_then(PlistValue::as_array))
    } else {
        parsed.get("proxyRules").and_then(PlistValue::as_array)
    };

    let mut rules = Vec::new();
    if let Some(arr) = raw_rules {
        for (i, item) in arr.iter().enumerate() {
            if let Some(rule) = decode_pb_rule(item, i) {
                rules.push(rule);
            }
        }
    }

    let profile_cfg_key = format!("profile.{}.proxyConfigs", active);
    let raw_cfg = if !active.is_empty() {
        parsed
            .get(&profile_cfg_key)
            .or_else(|| parsed.get("proxyConfigs"))
    } else {
        parsed.get("proxyConfigs")
    };

    let mut proxy_configs = Vec::new();
    match raw_cfg {
        Some(PlistValue::Data(raw_bytes)) => {
            let text = String::from_utf8_lossy(raw_bytes);
            if let Ok(JsonValue::Array(items)) = JsonValue::parse(&text) {
                for item in items {
                    if item.is_object() {
                        let port_val = match item.get("port") {
                            Some(JsonValue::Number(n)) if n.is_finite() && n.fract() == 0.0 => {
                                JsonValue::Number(*n)
                            }
                            _ => JsonValue::Null,
                        };
                        proxy_configs.push(JsonValue::obj(vec![
                            (
                                "name",
                                JsonValue::Str(item.get_str("name").unwrap_or("").to_string()),
                            ),
                            (
                                "type",
                                JsonValue::Str(item.get_str("type").unwrap_or("").to_string()),
                            ),
                            (
                                "host",
                                JsonValue::Str(item.get_str("host").unwrap_or("").to_string()),
                            ),
                            ("port", port_val),
                        ]));
                    }
                }
            }
        }
        Some(PlistValue::Array(items)) => {
            for item in items {
                if item.as_dict().is_some() {
                    let port_val = match item.get_i64("port") {
                        Some(p) => JsonValue::Number(p as f64),
                        None => JsonValue::Null,
                    };
                    proxy_configs.push(JsonValue::obj(vec![
                        (
                            "name",
                            JsonValue::Str(item.get_str("name").unwrap_or("").to_string()),
                        ),
                        (
                            "type",
                            JsonValue::Str(item.get_str("type").unwrap_or("").to_string()),
                        ),
                        (
                            "host",
                            JsonValue::Str(item.get_str("host").unwrap_or("").to_string()),
                        ),
                        ("port", port_val),
                    ]));
                }
            }
        }
        _ => {}
    }

    info.available = true;
    info.active_profile = active;
    info.profiles = profiles;
    info.rules = rules;
    info.proxy_configs = proxy_configs;
    info
}

// ============================= Mihomo / Clash ==============================

pub fn is_loopback_host(host: &str) -> bool {
    matches!(host.trim().to_ascii_lowercase().as_str(), "127.0.0.1" | "localhost")
}

fn read_bounded_stream<R: Read>(mut reader: R) -> io::Result<Vec<u8>> {
    let mut out = Vec::new();
    let mut chunk = [0u8; 8192];
    loop {
        match reader.read(&mut chunk) {
            Ok(0) => break,
            Ok(n) => {
                let remaining = MAX_BODY_BYTES.saturating_sub(out.len());
                let take = n.min(remaining);
                out.extend_from_slice(&chunk[..take]);
                if out.len() >= MAX_BODY_BYTES {
                    break;
                }
            }
            Err(e) if e.kind() == io::ErrorKind::Interrupted => continue,
            Err(e) => return Err(e),
        }
    }
    Ok(out)
}

fn decode_chunked_body(raw: &[u8]) -> Option<Vec<u8>> {
    let mut pos = 0usize;
    let mut out = Vec::new();
    while pos < raw.len() {
        let rel_end = raw[pos..].windows(2).position(|w| w == b"\r\n")?;
        let size_line = std::str::from_utf8(&raw[pos..pos + rel_end]).ok()?;
        let hex_part = size_line.split(';').next()?.trim();
        let chunk_len = usize::from_str_radix(hex_part, 16).ok()?;
        pos += rel_end + 2;
        if chunk_len == 0 {
            break;
        }
        let end = pos.checked_add(chunk_len)?;
        if end > raw.len() {
            return None;
        }
        let take = chunk_len.min(MAX_BODY_BYTES.saturating_sub(out.len()));
        out.extend_from_slice(&raw[pos..pos + take]);
        pos = end;
        if raw.get(pos..pos + 2) == Some(b"\r\n") {
            pos += 2;
        }
        if out.len() >= MAX_BODY_BYTES {
            break;
        }
    }
    Some(out)
}

pub fn parse_http_200_json(raw_resp: &[u8]) -> Option<JsonValue> {
    let hdr_end = raw_resp.windows(4).position(|w| w == b"\r\n\r\n")?;
    let hdr_str = std::str::from_utf8(&raw_resp[..hdr_end]).ok()?;
    let mut lines = hdr_str.lines();
    let status_line = lines.next()?;
    let mut parts = status_line.split_whitespace();
    let _proto = parts.next()?;
    let code = parts.next()?;
    if code != "200" {
        return None;
    }
    let mut is_chunked = false;
    let mut content_len: Option<usize> = None;
    for line in lines {
        if let Some((k, v)) = line.split_once(':') {
            let kl = k.trim().to_ascii_lowercase();
            let vl = v.trim().to_ascii_lowercase();
            if kl == "transfer-encoding" && vl.contains("chunked") {
                is_chunked = true;
            } else if kl == "content-length" {
                content_len = vl.parse::<usize>().ok();
            }
        }
    }

    let body_raw = &raw_resp[hdr_end + 4..];
    let body_bytes: Vec<u8> = if is_chunked {
        decode_chunked_body(body_raw)?
    } else if let Some(cl) = content_len {
        let take = cl.min(body_raw.len()).min(MAX_BODY_BYTES);
        body_raw[..take].to_vec()
    } else {
        body_raw.to_vec()
    };

    let body_text = String::from_utf8_lossy(&body_bytes);
    JsonValue::parse(&body_text).ok()
}

pub fn http_get_json(target: &ControllerTarget, path: &str) -> Option<JsonValue> {
    let req = format!(
        "GET {} HTTP/1.1\r\nHost: localhost\r\nAccept: application/json\r\nConnection: close\r\n\r\n",
        path
    );
    let raw_resp = match target {
        ControllerTarget::Unix(sock_path) => {
            let mut stream = UnixStream::connect(sock_path).ok()?;
            let _ = stream.set_read_timeout(Some(PROBE_TIMEOUT));
            let _ = stream.set_write_timeout(Some(PROBE_TIMEOUT));
            stream.write_all(req.as_bytes()).ok()?;
            stream.flush().ok()?;
            read_bounded_stream(stream).ok()?
        }
        ControllerTarget::Tcp(host, port) => {
            if !is_loopback_host(host) {
                return None;
            }
            let addr = SocketAddr::new(IpAddr::V4(Ipv4Addr::new(127, 0, 0, 1)), *port);
            let mut stream = TcpStream::connect_timeout(&addr, PROBE_TIMEOUT).ok()?;
            let _ = stream.set_read_timeout(Some(PROBE_TIMEOUT));
            let _ = stream.set_write_timeout(Some(PROBE_TIMEOUT));
            stream.write_all(req.as_bytes()).ok()?;
            stream.flush().ok()?;
            read_bounded_stream(stream).ok()?
        }
    };
    parse_http_200_json(&raw_resp)
}

pub fn candidate_targets(config: &ProxyConfig) -> Vec<ControllerTarget> {
    let mut sock_paths: Vec<PathBuf> = Vec::new();
    if let Ok(entries) = fs::read_dir("/tmp") {
        for entry in entries.flatten() {
            let fname = entry.file_name();
            let Some(name) = fname.to_str() else {
                continue;
            };
            let matches_mihomo = name.starts_with("mihomo") && name.ends_with(".sock");
            let matches_clash = name.contains("clash") && name.ends_with(".sock");
            if matches_mihomo || matches_clash {
                sock_paths.push(PathBuf::from("/tmp").join(name));
            }
        }
    }
    sock_paths.sort();
    sock_paths.dedup();

    let mut targets: Vec<ControllerTarget> =
        sock_paths.into_iter().map(ControllerTarget::Unix).collect();

    let mut ports: Vec<u16> = vec![config.controller_port];
    for p in DEFAULT_PORTS {
        if !ports.contains(&p) {
            ports.push(p);
        }
    }
    for p in ports {
        targets.push(ControllerTarget::Tcp("127.0.0.1".to_string(), p));
    }
    targets
}

fn json_val_to_str(v: Option<&JsonValue>) -> String {
    match v {
        Some(JsonValue::Str(s)) => s.clone(),
        Some(JsonValue::Number(n)) if n.is_finite() => {
            if n.fract() == 0.0 {
                (*n as i64).to_string()
            } else {
                n.to_string()
            }
        }
        Some(JsonValue::Bool(b)) => {
            if *b {
                "True".to_string()
            } else {
                "False".to_string()
            }
        }
        _ => String::new(),
    }
}

fn decode_connection(c: &JsonValue) -> JsonValue {
    let meta = c.get("metadata").filter(|v| v.is_object());
    let chains = c.get("chains").and_then(JsonValue::as_array);

    let id_full = json_val_to_str(c.get("id"));
    let id = truncate_chars(&id_full, 12);

    let process = meta
        .map(|m| json_val_to_str(m.get("process")))
        .unwrap_or_default();
    let host = meta
        .map(|m| {
            let h = json_val_to_str(m.get("host"));
            if !h.is_empty() {
                h
            } else {
                json_val_to_str(m.get("destinationIP"))
            }
        })
        .unwrap_or_default();
    let port = meta
        .map(|m| json_val_to_str(m.get("destinationPort")))
        .unwrap_or_default();
    let network = meta
        .map(|m| json_val_to_str(m.get("network")))
        .unwrap_or_default();

    let chain_str = chains
        .map(|arr| {
            arr.iter()
                .rev()
                .map(|x| json_val_to_str(Some(x)))
                .collect::<Vec<_>>()
                .join(" → ")
        })
        .unwrap_or_default();

    let upload = c.get_f64("upload").unwrap_or(0.0);
    let download = c.get_f64("download").unwrap_or(0.0);

    JsonValue::obj(vec![
        ("id", JsonValue::Str(id)),
        ("process", JsonValue::Str(process)),
        ("host", JsonValue::Str(host)),
        ("port", JsonValue::Str(port)),
        ("network", JsonValue::Str(network)),
        ("rule", JsonValue::Str(json_val_to_str(c.get("rule")))),
        (
            "rulePayload",
            JsonValue::Str(json_val_to_str(c.get("rulePayload"))),
        ),
        ("chain", JsonValue::Str(chain_str)),
        ("upload", JsonValue::Number(upload)),
        ("download", JsonValue::Number(download)),
        ("start", JsonValue::Str(json_val_to_str(c.get("start")))),
    ])
}

pub fn probe_controller(
    config: &ProxyConfig,
    targets: &[ControllerTarget],
    want_details: bool,
) -> CoreProbeInfo {
    probe_controller_with(config, targets, want_details, http_get_json)
}

pub fn probe_controller_with<F>(
    config: &ProxyConfig,
    targets: &[ControllerTarget],
    want_details: bool,
    mut getter: F,
) -> CoreProbeInfo
where
    F: FnMut(&ControllerTarget, &str) -> Option<JsonValue>,
{
    for target in targets {
        let Some(ver) = getter(target, "/version") else {
            continue;
        };
        if !ver.is_object() || ver.get("version").is_none() {
            continue;
        }

        let mut info = CoreProbeInfo::offline();
        info.online = true;
        info.endpoint = target.describe();
        info.version = json_val_to_str(ver.get("version"));

        if let Some(cfg) = getter(target, "/configs").filter(|v| v.is_object()) {
            info.mode = json_val_to_str(cfg.get("mode"));
            let mp = cfg
                .get_f64("mixed-port")
                .map(|n| n as i64)
                .filter(|&n| n != 0)
                .or_else(|| cfg.get_f64("port").map(|n| n as i64).filter(|&n| n != 0));
            info.mixed_port = mp;
        }

        let rules_payload = getter(target, "/rules");
        let raw_rules = rules_payload
            .as_ref()
            .and_then(|v| v.get("rules"))
            .and_then(JsonValue::as_array);
        info.rule_count = raw_rules.map(|r| r.len()).unwrap_or(0);

        let conn_payload = getter(target, "/connections");
        let raw_conns = conn_payload
            .as_ref()
            .and_then(|v| v.get("connections"))
            .and_then(JsonValue::as_array);
        if let Some(cp) = conn_payload.as_ref().filter(|v| v.is_object()) {
            info.connection_count = raw_conns.map(|c| c.len()).unwrap_or(0);
            info.upload_total = cp.get_f64("uploadTotal").unwrap_or(0.0);
            info.download_total = cp.get_f64("downloadTotal").unwrap_or(0.0);
        }

        if want_details {
            if let Some(arr) = raw_rules {
                for (i, r) in arr.iter().take(config.max_rules_in_workbench).enumerate() {
                    if r.is_object() {
                        info.rules.push(JsonValue::obj(vec![
                            ("id", JsonValue::Str(format!("mh-{}", i + 1))),
                            ("source", JsonValue::Str("Mihomo".to_string())),
                            ("type", JsonValue::Str(json_val_to_str(r.get("type")))),
                            ("payload", JsonValue::Str(json_val_to_str(r.get("payload")))),
                            ("proxy", JsonValue::Str(json_val_to_str(r.get("proxy")))),
                        ]));
                    }
                }
            }
            if let Some(arr) = raw_conns {
                for c in arr.iter().take(200) {
                    if c.is_object() {
                        info.connections.push(decode_connection(c));
                    }
                }
            }
        }
        return info;
    }

    CoreProbeInfo::offline()
}

// =============================== App Bundles ===============================

pub fn default_app_search_dirs(home: &Path) -> Vec<PathBuf> {
    vec![PathBuf::from("/Applications"), home.join("Applications")]
}

pub fn find_app_bundle(key: &str, search_dirs: &[PathBuf]) -> Option<PathBuf> {
    let (_, _, bundle_name) = APP_ALLOWLIST.iter().find(|(k, _, _)| *k == key)?;
    for base in search_dirs {
        let candidate = base.join(bundle_name);
        if let Ok(meta) = fs::symlink_metadata(&candidate) {
            if meta.file_type().is_dir()
                && !meta.file_type().is_symlink()
                && candidate.join("Contents").join("Info.plist").is_file()
            {
                return Some(candidate);
            }
        }
    }
    None
}

pub fn detect_apps(search_dirs: &[PathBuf]) -> Vec<(String, String, String, bool)> {
    APP_ALLOWLIST
        .iter()
        .map(|(key, display, bundle)| {
            let installed = find_app_bundle(key, search_dirs).is_some();
            (
                (*key).to_string(),
                (*display).to_string(),
                (*bundle).to_string(),
                installed,
            )
        })
        .collect()
}

pub fn resolve_app_key(raw: Option<&JsonValue>) -> Option<&'static str> {
    let s = raw?.as_str()?.trim();
    if s.is_empty() || s.len() > 64 {
        return None;
    }
    let low = s.to_ascii_lowercase();
    for (key, _, _) in &APP_ALLOWLIST {
        if low == *key {
            return Some(*key);
        }
    }
    for (key, display, bundle) in &APP_ALLOWLIST {
        if s == *display || s == *bundle {
            return Some(*key);
        }
    }
    None
}

pub fn action_open_app(
    params: &JsonValue,
    search_dirs: &[PathBuf],
    dry_run: bool,
) -> (i32, JsonValue) {
    let Some(key) = resolve_app_key(params.get("app")) else {
        let mut allowed: Vec<&str> = APP_ALLOWLIST.iter().map(|(k, _, _)| *k).collect();
        allowed.sort();
        return (
            2,
            JsonValue::obj(vec![
                ("ok", JsonValue::Bool(false)),
                (
                    "error",
                    JsonValue::Str("拒绝：仅允许打开白名单代理应用".to_string()),
                ),
                (
                    "allowed",
                    JsonValue::Array(
                        allowed
                            .into_iter()
                            .map(|k| JsonValue::Str(k.to_string()))
                            .collect(),
                    ),
                ),
            ]),
        );
    };

    let (_, display, bundle_name) = APP_ALLOWLIST
        .iter()
        .find(|(k, _, _)| *k == key)
        .copied()
        .unwrap_or(("proxybridge", "ProxyBridge", "ProxyBridge.app"));

    let Some(bundle) = find_app_bundle(key, search_dirs) else {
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

    if !dry_run {
        let bundle_str = bundle.to_string_lossy().into_owned();
        let ok = run_cmd_bounded(
            "/usr/bin/open",
            &["-a", bundle_str.as_str()],
            Duration::from_secs(4),
        )
        .map(|o| o.code == 0)
        .unwrap_or(false);
        if !ok {
            return (
                1,
                JsonValue::obj(vec![
                    ("ok", JsonValue::Bool(false)),
                    ("error", JsonValue::Str(format!("打开 {} 失败", display))),
                ]),
            );
        }
    }

    (
        0,
        JsonValue::obj(vec![
            ("ok", JsonValue::Bool(true)),
            ("app", JsonValue::Str(key.to_string())),
            ("message", JsonValue::Str(format!("已打开 {}", display))),
        ]),
    )
}

// ================================ Snapshot =================================

pub fn build_snapshot(
    config: &ProxyConfig,
    mode: &str,
    home: &Path,
    plist_override: Option<&Path>,
    targets: &[ControllerTarget],
    search_dirs: &[PathBuf],
) -> JsonValue {
    build_snapshot_with(
        config,
        mode,
        home,
        plist_override,
        targets,
        search_dirs,
        http_get_json,
    )
}

pub fn build_snapshot_with<F>(
    config: &ProxyConfig,
    mode: &str,
    home: &Path,
    plist_override: Option<&Path>,
    targets: &[ControllerTarget],
    search_dirs: &[PathBuf],
    getter: F,
) -> JsonValue
where
    F: FnMut(&ControllerTarget, &str) -> Option<JsonValue>,
{
    let pb = read_proxybridge(home, plist_override);
    let core = probe_controller_with(config, targets, mode == "workbench", getter);
    let apps = detect_apps(search_dirs);

    let enabled_pb = pb.rules.iter().filter(|r| r.enabled).count();
    let total_rules = pb.rules.len() + core.rule_count;
    let show_conn = config.show_connections_count;

    let (badge, tone) = if core.online {
        let b = if show_conn {
            format!("{} 连接", core.connection_count)
        } else {
            "内核在线".to_string()
        };
        (b, "ok")
    } else if pb.available && enabled_pb > 0 {
        (format!("{} 规则", enabled_pb), "accent")
    } else {
        ("内核离线".to_string(), "neutral")
    };

    let core_value = if core.online {
        format!("Mihomo {}", core.version)
    } else {
        "离线".to_string()
    };

    let mut metrics = vec![
        JsonValue::obj(vec![
            ("label", JsonValue::Str("代理内核".to_string())),
            ("value", JsonValue::Str(core_value)),
            (
                "tone",
                JsonValue::Str(if core.online { "ok" } else { "neutral" }.to_string()),
            ),
        ]),
        JsonValue::obj(vec![
            ("label", JsonValue::Str("规则数".to_string())),
            ("value", JsonValue::Str(total_rules.to_string())),
            (
                "tone",
                JsonValue::Str(
                    if total_rules > 0 {
                        "accent"
                    } else {
                        "neutral"
                    }
                    .to_string(),
                ),
            ),
        ]),
    ];
    if show_conn {
        metrics.push(JsonValue::obj(vec![
            ("label", JsonValue::Str("活跃连接".to_string())),
            (
                "value",
                JsonValue::Str(if core.online {
                    core.connection_count.to_string()
                } else {
                    "—".to_string()
                }),
            ),
            (
                "tone",
                JsonValue::Str(
                    if core.connection_count > 0 {
                        "accent"
                    } else {
                        "neutral"
                    }
                    .to_string(),
                ),
            ),
        ]));
    }

    let core_detail = if core.online {
        let mode_disp = if core.mode.is_empty() {
            "—"
        } else {
            core.mode.as_str()
        };
        format!(
            "在线 · {} · 模式 {} · {} 条规则",
            core.endpoint, mode_disp, core.rule_count
        )
    } else {
        "未发现本地控制端点".to_string()
    };

    let mut items = vec![JsonValue::obj(vec![
        ("id", JsonValue::Str("core".to_string())),
        ("label", JsonValue::Str("Mihomo / Clash 内核".to_string())),
        ("detail", JsonValue::Str(core_detail)),
        (
            "tone",
            JsonValue::Str(if core.online { "ok" } else { "neutral" }.to_string()),
        ),
    ])];

    for rule in pb.rules.iter().take(4) {
        let prefix = if rule.enabled {
            "已启用 · "
        } else {
            "已停用 · "
        };
        items.push(JsonValue::obj(vec![
            ("id", JsonValue::Str(rule.id.clone())),
            ("label", JsonValue::Str(rule.name.clone())),
            (
                "detail",
                JsonValue::Str(format!("{}{}", prefix, rule.fmt_detail())),
            ),
            (
                "tone",
                JsonValue::Str(if rule.enabled { "ok" } else { "neutral" }.to_string()),
            ),
        ]));
    }

    if !pb.available {
        let detail = if pb.error.is_empty() {
            "未安装".to_string()
        } else {
            pb.error.clone()
        };
        items.push(JsonValue::obj(vec![
            ("id", JsonValue::Str("pb-missing".to_string())),
            ("label", JsonValue::Str("ProxyBridge".to_string())),
            ("detail", JsonValue::Str(detail)),
            ("tone", JsonValue::Str("neutral".to_string())),
        ]));
    }

    for (key, name, _, installed) in &apps {
        if *installed {
            items.push(JsonValue::obj(vec![
                ("id", JsonValue::Str(format!("app-{}", key))),
                ("label", JsonValue::Str(format!("打开 {}", name))),
                ("detail", JsonValue::Str("已安装".to_string())),
                ("tone", JsonValue::Str("neutral".to_string())),
                ("action", JsonValue::Str("open_app".to_string())),
                (
                    "params",
                    JsonValue::obj(vec![("app", JsonValue::Str(key.clone()))]),
                ),
            ]));
        }
    }

    let mut summary_bits = vec![
        format!("内核{}", if core.online { "在线" } else { "离线" }),
        if pb.available {
            format!("ProxyBridge {}/{} 条规则启用", enabled_pb, pb.rules.len())
        } else {
            "ProxyBridge 未配置".to_string()
        },
    ];
    if core.online && show_conn {
        summary_bits.push(format!("{} 个活跃连接", core.connection_count));
    }

    let state = if mode == "workbench" {
        let apps_json: Vec<JsonValue> = apps
            .iter()
            .map(|(key, name, bundle, installed)| {
                JsonValue::obj(vec![
                    ("key", JsonValue::Str(key.clone())),
                    ("name", JsonValue::Str(name.clone())),
                    ("bundle", JsonValue::Str(bundle.clone())),
                    ("installed", JsonValue::Bool(*installed)),
                ])
            })
            .collect();
        let mut combined_rules: Vec<JsonValue> =
            pb.rules.iter().map(ProxyBridgeRule::to_json).collect();
        combined_rules.extend(core.rules.clone());

        JsonValue::obj(vec![
            ("core", core.to_json()),
            ("proxyBridge", pb.to_json()),
            ("apps", JsonValue::Array(apps_json)),
            ("rules", JsonValue::Array(combined_rules)),
            ("connections", JsonValue::Array(core.connections.clone())),
        ])
    } else {
        JsonValue::obj(vec![
            ("coreOnline", JsonValue::Bool(core.online)),
            ("proxyBridgeRules", JsonValue::Number(pb.rules.len() as f64)),
            ("coreRules", JsonValue::Number(core.rule_count as f64)),
            (
                "connections",
                JsonValue::Number(core.connection_count as f64),
            ),
        ])
    };

    JsonValue::obj(vec![
        ("badge", JsonValue::Str(badge)),
        ("tone", JsonValue::Str(tone.to_string())),
        ("summary", JsonValue::Str(summary_bits.join(" · "))),
        ("metrics", JsonValue::Array(metrics)),
        ("items", JsonValue::Array(items)),
        ("updatedAt", JsonValue::Str(now_iso8601_local())),
        ("config", config.to_json()),
        ("state", state),
    ])
}

pub fn dispatch(argv: &[String], env: &HashMap<String, String>) -> (i32, JsonValue) {
    let mut action = "status".to_string();
    let mut action_set = false;
    let mut mode = "card".to_string();
    let mut plist_override: Option<PathBuf> = None;
    let mut custom_targets: Vec<ControllerTarget> = Vec::new();
    let mut no_default_targets = false;
    let mut custom_app_dirs: Vec<PathBuf> = Vec::new();
    let mut home_override: Option<PathBuf> = None;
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
            "--plist-path" => {
                if let Some(val) = argv.get(i + 1) {
                    plist_override = Some(PathBuf::from(val));
                    i += 2;
                } else {
                    i += 1;
                }
            }
            "--target" => {
                if let Some(val) = argv.get(i + 1) {
                    if let Some(t) = ControllerTarget::parse_spec(val) {
                        custom_targets.push(t);
                    }
                    i += 2;
                } else {
                    i += 1;
                }
            }
            "--no-default-targets" => {
                no_default_targets = true;
                i += 1;
            }
            "--app-dir" => {
                if let Some(val) = argv.get(i + 1) {
                    custom_app_dirs.push(PathBuf::from(val));
                    i += 2;
                } else {
                    i += 1;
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

    let search_dirs = if !custom_app_dirs.is_empty() || no_default_targets && custom_app_dirs.is_empty() {
        custom_app_dirs
    } else {
        default_app_search_dirs(&home)
    };

    match action.as_str() {
        "status" | "refresh" => {
            let targets = if no_default_targets || !custom_targets.is_empty() {
                custom_targets
            } else {
                candidate_targets(&config)
            };
            (
                0,
                build_snapshot(
                    &config,
                    &mode,
                    &home,
                    plist_override.as_deref(),
                    &targets,
                    &search_dirs,
                ),
            )
        }
        "open_app" => action_open_app(&params, &search_dirs, dry_run),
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
                        JsonValue::Str("open_app".to_string()),
                    ]),
                ),
            ]),
        ),
    }
}
