//! Millisecond native directory radar for `html-workbench-radar` (manifest v2).
//!
//! Zero-TCC, symlink-safe BFS HTML scanner with `4096`-byte bounded `<title>` extraction,
//! HTML entity unescaping, `both > title > filename` ranking, and strict `.html/.htm`
//! non-executable regular-file guards on `open-external` and `pin-to-edgedeck`.

use crate::json::JsonValue;
use crate::time_util::{
    clamp_i64, expand_tilde, format_iso8601_local, home_dir_from_env, is_dry_run,
    load_params_json, load_raw_config_json, now_iso8601_local, percent_encode_all, split_tokens,
};
use std::collections::{HashMap, HashSet, VecDeque};
use std::fs;
use std::io::Read;
use std::os::unix::fs::{MetadataExt, PermissionsExt};
use std::path::{Component, Path, PathBuf};
use std::process::Command;
use std::time::{Instant, UNIX_EPOCH};

const TITLE_HEAD_BYTES: usize = 4096;

const SKIP_DIR_NAMES: &[&str] = &[
    ".git",
    "node_modules",
    ".build",
    "deriveddata",
    "dist",
    "target",
    "__pycache__",
    ".venv",
    "venv",
    ".next",
    "pods",
    "carthage",
    "library",
    "backup",
    "backups",
    ".cache",
    ".turbo",
    ".nuxt",
    ".gradle",
    ".tmp",
    "coverage",
    "vendor",
    "site-packages",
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
    "-deriveddata",
    "-dd",
    "-venv",
];

#[derive(Clone, Debug)]
pub struct HtmlRadarConfig {
    pub scan_directories: String,
    pub filename_keywords: String,
    pub title_keywords: String,
    pub max_depth: i64,
    pub max_results: i64,
    pub include_index_html: bool,
}

impl Default for HtmlRadarConfig {
    fn default() -> Self {
        Self {
            scan_directories: "~/Projects,~/Developer".to_string(),
            filename_keywords: "index.html,main.html,workbench.html,dashboard.html,工作台,素材".to_string(),
            title_keywords: "工作台,workbench,dashboard,console,studio,portal,素材".to_string(),
            max_depth: 4,
            max_results: 30,
            include_index_html: true,
        }
    }
}

impl HtmlRadarConfig {
    pub fn from_json(raw: Option<&JsonValue>) -> Self {
        let def = Self::default();
        let Some(obj) = raw else { return def };

        let scan_directories = obj
            .get_str("scanDirectories")
            .map(|s| truncate_chars(s.trim(), 512))
            .unwrap_or(def.scan_directories);
        let filename_keywords = obj
            .get_str("filenameKeywords")
            .map(|s| truncate_chars(s.trim(), 256))
            .unwrap_or(def.filename_keywords);
        let title_keywords = obj
            .get_str("titleKeywords")
            .map(|s| truncate_chars(s.trim(), 256))
            .unwrap_or(def.title_keywords);
        let max_depth = clamp_i64(obj.get_f64("maxDepth"), def.max_depth, 1, 7);
        let max_results = clamp_i64(obj.get_f64("maxResults"), def.max_results, 5, 80);
        let include_index_html = obj
            .get_bool("includeIndexHTML")
            .unwrap_or(def.include_index_html);

        Self {
            scan_directories,
            filename_keywords,
            title_keywords,
            max_depth,
            max_results,
            include_index_html,
        }
    }

    pub fn to_json(&self) -> JsonValue {
        JsonValue::obj(vec![
            ("scanDirectories", JsonValue::Str(self.scan_directories.clone())),
            ("filenameKeywords", JsonValue::Str(self.filename_keywords.clone())),
            ("titleKeywords", JsonValue::Str(self.title_keywords.clone())),
            ("maxDepth", JsonValue::Number(self.max_depth as f64)),
            ("maxResults", JsonValue::Number(self.max_results as f64)),
            ("includeIndexHTML", JsonValue::Bool(self.include_index_html)),
        ])
    }
}

fn truncate_chars(s: &str, max_chars: usize) -> String {
    s.chars().take(max_chars).collect()
}

pub fn resolve_scan_directories(raw_dirs: &str, home: &Path) -> (Vec<String>, Vec<String>) {
    let mut tokens = split_tokens(raw_dirs);
    if tokens.is_empty() {
        tokens = vec![
            home.join("Projects").to_string_lossy().into_owned(),
            home.join("Developer").to_string_lossy().into_owned(),
            home.join("Code").to_string_lossy().into_owned(),
        ];
    }

    let mut active = Vec::new();
    let mut skipped = Vec::new();
    let mut seen: HashSet<String> = HashSet::new();

    for token in tokens {
        let expanded = expand_tilde(&token, home);
        let abs = make_abspath(&expanded);
        let abs_str = abs.to_string_lossy().into_owned();
        if !seen.insert(abs_str.clone()) {
            continue;
        }
        if abs.is_dir() {
            active.push(abs_str);
        } else {
            skipped.push(abs_str);
        }
    }

    (active, skipped)
}

fn make_abspath(p: &Path) -> PathBuf {
    let base = if p.is_absolute() {
        p.to_path_buf()
    } else {
        std::env::current_dir()
            .unwrap_or_else(|_| PathBuf::from("/"))
            .join(p)
    };
    let mut out = PathBuf::new();
    for comp in base.components() {
        match comp {
            Component::CurDir => {}
            Component::ParentDir => {
                out.pop();
            }
            other => out.push(other.as_os_str()),
        }
    }
    out
}

fn should_skip_dir(name: &str) -> bool {
    let low = name.to_lowercase();
    if low.starts_with('.') {
        return true;
    }
    if SKIP_DIR_NAMES.contains(&low.as_str()) {
        return true;
    }
    SKIP_DIR_SUFFIXES.iter().any(|sfx| low.ends_with(sfx))
}

pub fn extract_html_title(path: &Path) -> String {
    let Ok(mut file) = fs::File::open(path) else {
        return String::new();
    };
    let mut buf = [0u8; TITLE_HEAD_BYTES];
    let mut total = 0;
    while total < TITLE_HEAD_BYTES {
        match file.read(&mut buf[total..]) {
            Ok(0) => break,
            Ok(n) => total += n,
            Err(_) => break,
        }
    }
    if total == 0 {
        return String::new();
    }

    let text = String::from_utf8_lossy(&buf[..total]);
    let lower = text.to_ascii_lowercase();
    let Some(open_idx) = find_title_tag_open(&lower) else {
        return String::new();
    };
    let after_open = &text[open_idx..];
    let Some(gt_rel) = after_open.find('>') else {
        return String::new();
    };
    let content_start = open_idx + gt_rel + 1;
    let rest_lower = &lower[content_start..];
    let Some(close_rel) = rest_lower.find("</title") else {
        return String::new();
    };
    let raw_inner = &text[content_start..content_start + close_rel];
    let unescaped = unescape_html_entities(raw_inner);
    let collapsed = unescaped.split_whitespace().collect::<Vec<_>>().join(" ");
    truncate_chars(collapsed.trim(), 160)
}

fn find_title_tag_open(lower_ascii: &str) -> Option<usize> {
    let bytes = lower_ascii.as_bytes();
    let mut pos = 0;
    while let Some(rel) = lower_ascii[pos..].find("<title") {
        let idx = pos + rel;
        let next = bytes.get(idx + 6).copied();
        if matches!(next, Some(b'>' | b' ' | b'\t' | b'\r' | b'\n' | b'/')) {
            return Some(idx);
        }
        pos = idx + 6;
    }
    None
}

pub fn unescape_html_entities(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    let mut rest = input;
    while let Some(amp) = rest.find('&') {
        out.push_str(&rest[..amp]);
        let after_amp = &rest[amp + 1..];
        if let Some(semi) = after_amp.find(';') {
            if semi <= 12 {
                let entity = &after_amp[..semi];
                if let Some(decoded) = decode_single_entity(entity) {
                    out.push(decoded);
                    rest = &after_amp[semi + 1..];
                    continue;
                }
            }
        }
        out.push('&');
        rest = after_amp;
    }
    out.push_str(rest);
    out
}

fn decode_single_entity(entity: &str) -> Option<char> {
    match entity {
        "amp" | "AMP" => Some('&'),
        "lt" | "LT" => Some('<'),
        "gt" | "GT" => Some('>'),
        "quot" | "QUOT" => Some('"'),
        "apos" | "#39" => Some('\''),
        "nbsp" => Some(' '),
        "middot" => Some('·'),
        "mdash" => Some('—'),
        "ndash" => Some('–'),
        _ if entity.starts_with("#x") || entity.starts_with("#X") => {
            u32::from_str_radix(&entity[2..], 16).ok().and_then(char::from_u32)
        }
        _ if entity.starts_with('#') => {
            entity[1..].parse::<u32>().ok().and_then(char::from_u32)
        }
        _ => None,
    }
}

fn format_size(num_bytes: u64) -> String {
    if num_bytes >= 1024 * 1024 {
        format!("{:.1} MB", (num_bytes as f64) / (1024.0 * 1024.0))
    } else if num_bytes >= 1024 {
        format!("{:.1} KB", (num_bytes as f64) / 1024.0)
    } else {
        format!("{} B", num_bytes)
    }
}

#[derive(Clone, Debug)]
struct WorkbenchHit {
    id: String,
    title: String,
    page_title: String,
    filename: String,
    project_name: String,
    path: String,
    relative_path: String,
    scan_root: String,
    depth: i64,
    size_bytes: u64,
    size_formatted: String,
    modified_at: String,
    modified_unix: f64,
    matched_keywords: Vec<String>,
    filename_matches: Vec<String>,
    title_matches: Vec<String>,
    match_source: String,
}

pub fn action_status(config: &HtmlRadarConfig, home: &Path) -> (i32, JsonValue) {
    let t0 = Instant::now();
    let (active_dirs, skipped_dirs) = resolve_scan_directories(&config.scan_directories, home);
    let fn_keywords = split_tokens(&config.filename_keywords);
    let title_keywords = split_tokens(&config.title_keywords);
    let max_depth = config.max_depth;
    let max_results = config.max_results as usize;
    let include_index = config.include_index_html;

    let fn_kw_pairs: Vec<(String, String)> = fn_keywords
        .iter()
        .map(|k| (k.clone(), k.to_lowercase()))
        .collect();
    let title_kw_pairs: Vec<(String, String)> = title_keywords
        .iter()
        .map(|k| (k.clone(), k.to_lowercase()))
        .collect();

    let mut hits: Vec<WorkbenchHit> = Vec::new();
    let mut seen_paths: HashSet<String> = HashSet::new();
    let mut scanned_dirs: u64 = 0;
    let mut scanned_html: u64 = 0;

    for root_str in &active_dirs {
        if hits.len() >= max_results {
            break;
        }
        let root_path = PathBuf::from(root_str);
        let mut queue: VecDeque<(PathBuf, i64)> = VecDeque::new();
        queue.push_back((root_path.clone(), 0));

        while let Some((current_dir, depth)) = queue.pop_front() {
            if hits.len() >= max_results {
                break;
            }
            scanned_dirs += 1;
            let Ok(rd) = fs::read_dir(&current_dir) else {
                continue;
            };

            let mut child_dirs: Vec<(f64, PathBuf)> = Vec::new();
            let mut html_files: Vec<(String, PathBuf, fs::Metadata)> = Vec::new();

            for entry_res in rd.flatten() {
                let p = entry_res.path();
                let Ok(meta) = fs::symlink_metadata(&p) else {
                    continue;
                };
                if meta.file_type().is_symlink() {
                    continue;
                }
                let name = entry_res.file_name().to_string_lossy().into_owned();
                if meta.file_type().is_dir() {
                    if depth < max_depth && !should_skip_dir(&name) {
                        let mtime = if depth == 0 { mtime_f64(&meta) } else { 0.0 };
                        child_dirs.push((mtime, p));
                    }
                } else if meta.file_type().is_file() {
                    let low_name = name.to_ascii_lowercase();
                    if low_name.ends_with(".html") || low_name.ends_with(".htm") {
                        html_files.push((name, p, meta));
                    }
                }
            }

            html_files.sort_by(|a, b| a.0.to_lowercase().cmp(&b.0.to_lowercase()));

            for (fname, fpath, meta) in html_files {
                if hits.len() >= max_results {
                    break;
                }
                let abs = make_abspath(&fpath);
                let abs_str = abs.to_string_lossy().into_owned();
                if seen_paths.contains(&abs_str) {
                    continue;
                }
                scanned_html += 1;

                let fname_low = fname.to_lowercase();
                let mut fn_hits: Vec<String> = Vec::new();
                if include_index && (fname_low == "index.html" || fname_low == "main.html") {
                    fn_hits.push(fname_low.clone());
                }
                for (orig_kw, low_kw) in &fn_kw_pairs {
                    if fname_low.contains(low_kw)
                        && !fn_hits.iter().any(|h| h.to_lowercase() == *low_kw)
                    {
                        fn_hits.push(orig_kw.clone());
                    }
                }

                if fn_hits.is_empty() && title_kw_pairs.is_empty() {
                    continue;
                }

                let page_title = extract_html_title(&abs);
                let title_low = page_title.to_lowercase();
                let mut title_hits: Vec<String> = Vec::new();
                if !title_low.is_empty() {
                    for (orig_kw, low_kw) in &title_kw_pairs {
                        if title_low.contains(low_kw) && !title_hits.contains(orig_kw) {
                            title_hits.push(orig_kw.clone());
                        }
                    }
                }

                if fn_hits.is_empty() && title_hits.is_empty() {
                    continue;
                }

                let match_source = if !fn_hits.is_empty() && !title_hits.is_empty() {
                    "both"
                } else if !fn_hits.is_empty() {
                    "filename"
                } else {
                    "title"
                };

                let mut matched_keywords: Vec<String> = Vec::new();
                for kw in fn_hits.iter().chain(title_hits.iter()) {
                    let kw_low = kw.to_lowercase();
                    if !matched_keywords.iter().any(|m| m.to_lowercase() == kw_low) {
                        matched_keywords.push(kw.clone());
                    }
                }

                let size_bytes = meta.len();
                let modified_unix = mtime_f64(&meta);
                let modified_at = format_iso8601_local(modified_unix as i64);

                let rel_path_buf = abs
                    .strip_prefix(&root_path)
                    .map(Path::to_path_buf)
                    .unwrap_or_else(|_| PathBuf::from(&fname));
                let rel_path_str = rel_path_buf.to_string_lossy().into_owned();
                let rel_comps: Vec<String> = rel_path_buf
                    .components()
                    .map(|c| c.as_os_str().to_string_lossy().into_owned())
                    .collect();
                let project_name = if rel_comps.len() > 1 {
                    rel_comps[0].clone()
                } else {
                    root_path
                        .file_name()
                        .map(|s| s.to_string_lossy().into_owned())
                        .unwrap_or_else(|| root_str.clone())
                };
                let display_title = if !page_title.is_empty() {
                    page_title.clone()
                } else {
                    format!("{} · {}", project_name, fname)
                };

                seen_paths.insert(abs_str.clone());
                let hit_id = format!("wb-{}", hits.len() + 1);
                hits.push(WorkbenchHit {
                    id: hit_id,
                    title: display_title,
                    page_title,
                    filename: fname,
                    project_name,
                    path: abs_str,
                    relative_path: rel_path_str,
                    scan_root: root_str.clone(),
                    depth,
                    size_bytes,
                    size_formatted: format_size(size_bytes),
                    modified_at,
                    modified_unix,
                    matched_keywords,
                    filename_matches: fn_hits,
                    title_matches: title_hits,
                    match_source: match_source.to_string(),
                });
            }

            if depth == 0 {
                child_dirs.sort_by(|a, b| {
                    b.0.partial_cmp(&a.0)
                        .unwrap_or(std::cmp::Ordering::Equal)
                        .then_with(|| {
                            a.1.to_string_lossy()
                                .to_lowercase()
                                .cmp(&b.1.to_string_lossy().to_lowercase())
                        })
                });
            } else {
                child_dirs.sort_by(|a, b| {
                    a.1.to_string_lossy()
                        .to_lowercase()
                        .cmp(&b.1.to_string_lossy().to_lowercase())
                });
            }

            for (_, cp) in child_dirs {
                queue.push_back((cp, depth + 1));
            }
        }
    }

    hits.sort_by(|a, b| {
        let rank_a = source_rank(&a.match_source);
        let rank_b = source_rank(&b.match_source);
        rank_a
            .cmp(&rank_b)
            .then_with(|| a.depth.cmp(&b.depth))
            .then_with(|| {
                b.modified_unix
                    .partial_cmp(&a.modified_unix)
                    .unwrap_or(std::cmp::Ordering::Equal)
            })
            .then_with(|| a.filename.to_lowercase().cmp(&b.filename.to_lowercase()))
    });

    let elapsed_ms = t0.elapsed().as_millis() as i64;
    let count = hits.len();

    let workbench_json: Vec<JsonValue> = hits
        .iter()
        .map(|wb| {
            JsonValue::obj(vec![
                ("id", JsonValue::Str(wb.id.clone())),
                ("title", JsonValue::Str(wb.title.clone())),
                ("pageTitle", JsonValue::Str(wb.page_title.clone())),
                ("filename", JsonValue::Str(wb.filename.clone())),
                ("projectName", JsonValue::Str(wb.project_name.clone())),
                ("path", JsonValue::Str(wb.path.clone())),
                ("relativePath", JsonValue::Str(wb.relative_path.clone())),
                ("scanRoot", JsonValue::Str(wb.scan_root.clone())),
                ("depth", JsonValue::Number(wb.depth as f64)),
                ("sizeBytes", JsonValue::Number(wb.size_bytes as f64)),
                ("sizeFormatted", JsonValue::Str(wb.size_formatted.clone())),
                ("modifiedAt", JsonValue::Str(wb.modified_at.clone())),
                ("modifiedUnix", JsonValue::Number(wb.modified_unix)),
                (
                    "matchedKeywords",
                    JsonValue::Array(wb.matched_keywords.iter().cloned().map(JsonValue::Str).collect()),
                ),
                (
                    "filenameMatches",
                    JsonValue::Array(wb.filename_matches.iter().cloned().map(JsonValue::Str).collect()),
                ),
                (
                    "titleMatches",
                    JsonValue::Array(wb.title_matches.iter().cloned().map(JsonValue::Str).collect()),
                ),
                ("matchSource", JsonValue::Str(wb.match_source.clone())),
            ])
        })
        .collect();

    let (badge, tone, summary) = if active_dirs.is_empty() {
        (
            "目录不存在".to_string(),
            "warn".to_string(),
            "未找到可扫描的本地目录，请在配置中设置 scanDirectories".to_string(),
        )
    } else if count > 0 {
        (
            format!("发现 {} 个工作台", count),
            "ok".to_string(),
            format!(
                "已扫描 {} 个目录（{} ms）· 命中 {} 个 HTML 工作台",
                active_dirs.len(),
                elapsed_ms,
                count
            ),
        )
    } else {
        (
            "暂无命中".to_string(),
            "neutral".to_string(),
            format!(
                "已扫描 {} 个目录（{} 份 HTML），暂无匹配工作台",
                active_dirs.len(),
                scanned_html
            ),
        )
    };

    let metrics = JsonValue::Array(vec![
        JsonValue::obj(vec![
            ("label", JsonValue::Str("已发现".to_string())),
            ("value", JsonValue::Str(format!("{} 个", count))),
            ("tone", JsonValue::Str(if count > 0 { "ok" } else { "neutral" }.to_string())),
        ]),
        JsonValue::obj(vec![
            ("label", JsonValue::Str("扫描目录".to_string())),
            ("value", JsonValue::Str(format!("{} 个", active_dirs.len()))),
            (
                "tone",
                JsonValue::Str(if !active_dirs.is_empty() { "accent" } else { "warn" }.to_string()),
            ),
        ]),
        JsonValue::obj(vec![
            ("label", JsonValue::Str("深度上限".to_string())),
            ("value", JsonValue::Str(format!("L{}", max_depth))),
            ("tone", JsonValue::Str("neutral".to_string())),
        ]),
        JsonValue::obj(vec![
            ("label", JsonValue::Str("扫描耗时".to_string())),
            ("value", JsonValue::Str(format!("{} ms", elapsed_ms))),
            ("tone", JsonValue::Str("neutral".to_string())),
        ]),
    ]);

    let items: Vec<JsonValue> = hits
        .iter()
        .take(6)
        .map(|wb| {
            let mut ev_parts = Vec::new();
            if !wb.filename_matches.is_empty() {
                let joined = wb.filename_matches.iter().take(2).cloned().collect::<Vec<_>>().join(", ");
                ev_parts.push(format!("文件名: {}", joined));
            }
            if !wb.title_matches.is_empty() {
                let joined = wb.title_matches.iter().take(2).cloned().collect::<Vec<_>>().join(", ");
                ev_parts.push(format!("标题: {}", joined));
            }
            let ev = if ev_parts.is_empty() {
                wb.match_source.clone()
            } else {
                ev_parts.join(" · ")
            };

            JsonValue::obj(vec![
                ("id", JsonValue::Str(wb.id.clone())),
                ("label", JsonValue::Str(wb.title.clone())),
                ("detail", JsonValue::Str(format!("{} · {}", wb.project_name, ev))),
                (
                    "tone",
                    JsonValue::Str(if wb.match_source == "both" { "accent" } else { "neutral" }.to_string()),
                ),
                ("action", JsonValue::Str("open-external".to_string())),
                (
                    "params",
                    JsonValue::obj(vec![("path", JsonValue::Str(wb.path.clone()))]),
                ),
            ])
        })
        .collect();

    let state = JsonValue::obj(vec![
        (
            "activeDirectories",
            JsonValue::Array(active_dirs.into_iter().map(JsonValue::Str).collect()),
        ),
        (
            "skippedDirectories",
            JsonValue::Array(skipped_dirs.into_iter().map(JsonValue::Str).collect()),
        ),
        (
            "filenameKeywords",
            JsonValue::Array(fn_keywords.into_iter().map(JsonValue::Str).collect()),
        ),
        (
            "titleKeywords",
            JsonValue::Array(title_keywords.into_iter().map(JsonValue::Str).collect()),
        ),
        ("includeIndexHTML", JsonValue::Bool(include_index)),
        ("maxDepth", JsonValue::Number(max_depth as f64)),
        ("maxResults", JsonValue::Number(config.max_results as f64)),
        ("scannedDirs", JsonValue::Number(scanned_dirs as f64)),
        ("scannedHTMLFiles", JsonValue::Number(scanned_html as f64)),
        ("elapsedMs", JsonValue::Number(elapsed_ms as f64)),
        ("workbenches", JsonValue::Array(workbench_json)),
    ]);

    let snapshot = JsonValue::obj(vec![
        ("badge", JsonValue::Str(badge)),
        ("tone", JsonValue::Str(tone)),
        ("summary", JsonValue::Str(summary)),
        ("metrics", metrics),
        ("items", JsonValue::Array(items)),
        ("updatedAt", JsonValue::Str(now_iso8601_local())),
        ("config", config.to_json()),
        ("state", state),
    ]);

    (0, snapshot)
}

fn source_rank(source: &str) -> u8 {
    match source {
        "both" => 0,
        "title" => 1,
        "filename" => 2,
        _ => 3,
    }
}

fn mtime_f64(meta: &fs::Metadata) -> f64 {
    meta.modified()
        .ok()
        .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
        .map(|d| d.as_secs_f64())
        .unwrap_or_else(|| meta.mtime() as f64)
}

pub fn validate_html_path(raw_path: Option<&str>, home: &Path) -> Result<PathBuf, String> {
    let Some(raw) = raw_path else {
        return Err("缺少有效的文件路径".to_string());
    };
    let cleaned = raw.trim();
    if cleaned.is_empty() {
        return Err("缺少有效的文件路径".to_string());
    }
    if cleaned.contains('\0') {
        return Err("路径包含非法空字节".to_string());
    }
    if Path::new(cleaned)
        .components()
        .any(|c| matches!(c, Component::ParentDir))
    {
        return Err("安全拒绝：不允许包含 .. 路径穿越".to_string());
    }

    let expanded = expand_tilde(cleaned, home);
    if !expanded.is_absolute() {
        return Err("安全拒绝：必须使用绝对路径".to_string());
    }
    if expanded
        .components()
        .any(|c| matches!(c, Component::ParentDir))
    {
        return Err("安全拒绝：不允许包含 .. 路径穿越".to_string());
    }

    let ext = expanded
        .extension()
        .and_then(|s| s.to_str())
        .map(|s| format!(".{}", s.to_ascii_lowercase()))
        .unwrap_or_default();
    if ext != ".html" && ext != ".htm" {
        let shown = if ext.is_empty() { "无扩展名" } else { &ext };
        return Err(format!(
            "安全拒绝：仅允许打开 .html / .htm 文件（收到 {}）",
            shown
        ));
    }

    let meta = fs::symlink_metadata(&expanded)
        .map_err(|_| format!("文件不存在：{}", expanded.display()))?;
    if meta.file_type().is_symlink() {
        return Err("安全拒绝：不允许直接打开符号链接".to_string());
    }
    if !meta.file_type().is_file() {
        return Err("安全拒绝：目标不是普通文件".to_string());
    }
    if (meta.permissions().mode() & 0o111) != 0 {
        return Err("安全拒绝：拒绝打开带可执行权限的文件".to_string());
    }

    Ok(make_abspath(&expanded))
}

pub fn build_pin_url(file_path: &str, title: &str, side: &str) -> String {
    let safe_side = if matches!(side, "left" | "right") {
        side
    } else {
        "left"
    };
    format!(
        "edgedeck://workbench/pin?path={}&title={}&side={}",
        percent_encode_all(file_path),
        percent_encode_all(title),
        safe_side
    )
}

pub fn dispatch(argv: &[String], env: &HashMap<String, String>) -> (i32, JsonValue) {
    let action = argv
        .get(1)
        .map(|s| s.trim())
        .filter(|s| !s.is_empty())
        .unwrap_or("status");
    let argv_path = argv.get(2).map(String::as_str);

    let home = home_dir_from_env(env);
    let config = HtmlRadarConfig::from_json(load_raw_config_json(env).as_ref());
    let params = load_params_json(env);

    match action {
        "status" => action_status(&config, &home),
        "open-external" => {
            let raw_path = if params.get("path").is_some() {
                params.get_str("path")
            } else {
                argv_path
            };
            let validated = match validate_html_path(raw_path, &home) {
                Ok(p) => p,
                Err(msg) => {
                    return (
                        2,
                        JsonValue::obj(vec![
                            ("ok", JsonValue::Bool(false)),
                            ("error", JsonValue::Str(msg)),
                        ]),
                    );
                }
            };
            let abs_str = validated.to_string_lossy().into_owned();
            let base_name = validated
                .file_name()
                .map(|s| s.to_string_lossy().into_owned())
                .unwrap_or_else(|| abs_str.clone());
            let dry = is_dry_run(&params, env);
            if dry {
                return (
                    0,
                    JsonValue::obj(vec![
                        ("ok", JsonValue::Bool(true)),
                        ("dryRun", JsonValue::Bool(true)),
                        ("path", JsonValue::Str(abs_str.clone())),
                        (
                            "command",
                            JsonValue::Array(vec![
                                JsonValue::Str("/usr/bin/open".to_string()),
                                JsonValue::Str(abs_str),
                            ]),
                        ),
                        (
                            "message",
                            JsonValue::Str(format!("试运行：将在外部浏览器打开 {}", base_name)),
                        ),
                    ]),
                );
            }
            match Command::new("/usr/bin/open").arg(&abs_str).output() {
                Ok(out) if out.status.success() => (
                    0,
                    JsonValue::obj(vec![
                        ("ok", JsonValue::Bool(true)),
                        ("path", JsonValue::Str(abs_str)),
                        (
                            "message",
                            JsonValue::Str(format!("已在外部浏览器打开 {}", base_name)),
                        ),
                    ]),
                ),
                Ok(out) => {
                    let err = String::from_utf8_lossy(&out.stderr).trim().to_string();
                    (
                        1,
                        JsonValue::obj(vec![
                            ("ok", JsonValue::Bool(false)),
                            (
                                "error",
                                JsonValue::Str(if err.is_empty() {
                                    "open failed".to_string()
                                } else {
                                    err
                                }),
                            ),
                        ]),
                    )
                }
                Err(e) => (
                    1,
                    JsonValue::obj(vec![
                        ("ok", JsonValue::Bool(false)),
                        ("error", JsonValue::Str(format!("open failed: {}", e))),
                    ]),
                ),
            }
        }
        "pin-to-edgedeck" => {
            let raw_path = if params.get("path").is_some() {
                params.get_str("path")
            } else {
                argv_path
            };
            let validated = match validate_html_path(raw_path, &home) {
                Ok(p) => p,
                Err(msg) => {
                    return (
                        2,
                        JsonValue::obj(vec![
                            ("ok", JsonValue::Bool(false)),
                            ("error", JsonValue::Str(msg)),
                        ]),
                    );
                }
            };
            let abs_str = validated.to_string_lossy().into_owned();
            let title = if let Some(t) = params.get_str("title").map(str::trim).filter(|s| !s.is_empty()) {
                truncate_chars(t, 120)
            } else {
                let extracted = extract_html_title(&validated);
                if !extracted.is_empty() {
                    extracted
                } else {
                    validated
                        .file_stem()
                        .map(|s| s.to_string_lossy().into_owned())
                        .unwrap_or_else(|| "workbench".to_string())
                }
            };
            let raw_side = params
                .get_str("side")
                .map(|s| s.trim().to_ascii_lowercase())
                .unwrap_or_else(|| "left".to_string());
            let side = if matches!(raw_side.as_str(), "left" | "right") {
                raw_side
            } else {
                "left".to_string()
            };
            let pin_url = build_pin_url(&abs_str, &title, &side);
            let dry = is_dry_run(&params, env);
            if dry {
                return (
                    0,
                    JsonValue::obj(vec![
                        ("ok", JsonValue::Bool(true)),
                        ("dryRun", JsonValue::Bool(true)),
                        ("path", JsonValue::Str(abs_str)),
                        ("title", JsonValue::Str(title.clone())),
                        ("side", JsonValue::Str(side)),
                        ("url", JsonValue::Str(pin_url.clone())),
                        (
                            "command",
                            JsonValue::Array(vec![
                                JsonValue::Str("/usr/bin/open".to_string()),
                                JsonValue::Str(pin_url),
                            ]),
                        ),
                        (
                            "message",
                            JsonValue::Str(format!("试运行：将「{}」钉入 EdgeDeck 左侧甲板", title)),
                        ),
                    ]),
                );
            }
            match Command::new("/usr/bin/open").arg(&pin_url).output() {
                Ok(out) if out.status.success() => (
                    0,
                    JsonValue::obj(vec![
                        ("ok", JsonValue::Bool(true)),
                        ("path", JsonValue::Str(abs_str)),
                        ("title", JsonValue::Str(title.clone())),
                        ("side", JsonValue::Str(side)),
                        ("url", JsonValue::Str(pin_url)),
                        (
                            "message",
                            JsonValue::Str(format!("已将「{}」钉入 EdgeDeck 左侧甲板", title)),
                        ),
                    ]),
                ),
                Ok(out) => {
                    let err = String::from_utf8_lossy(&out.stderr).trim().to_string();
                    (
                        1,
                        JsonValue::obj(vec![
                            ("ok", JsonValue::Bool(false)),
                            (
                                "error",
                                JsonValue::Str(if err.is_empty() {
                                    "open pin URL failed".to_string()
                                } else {
                                    err
                                }),
                            ),
                        ]),
                    )
                }
                Err(e) => (
                    1,
                    JsonValue::obj(vec![
                        ("ok", JsonValue::Bool(false)),
                        ("error", JsonValue::Str(format!("open pin URL failed: {}", e))),
                    ]),
                ),
            }
        }
        other => (
            2,
            JsonValue::obj(vec![
                ("ok", JsonValue::Bool(false)),
                ("error", JsonValue::Str(format!("Unknown action: {}", other))),
                (
                    "supportedActions",
                    JsonValue::Array(vec![
                        JsonValue::Str("status".to_string()),
                        JsonValue::Str("open-external".to_string()),
                        JsonValue::Str("pin-to-edgedeck".to_string()),
                    ]),
                ),
            ]),
        ),
    }
}
