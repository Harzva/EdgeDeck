//! Zero-exec static validator (`< 5 ms`) for EdgeDeck `manifest.json` v2 extensions and `skin.json` v1 skins.

use crate::json::JsonValue;
use crate::tree_hash::{compute_tree_sha256, is_safe_identifier, resolve_relative_path};
use std::collections::HashSet;
use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::Path;

const MAX_SKIN_JSON_BYTES: usize = 65_536;
const MAX_SKIN_BACKGROUND_IMAGE_BYTES: u64 = 4_194_304;
const MAX_ICON_PACK_JSON_BYTES: usize = 262_144;
const MAX_ICON_FILE_BYTES: u64 = 524_288;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ValidationReport {
    pub target_kind: String,
    pub target_path: String,
    pub is_valid: bool,
    pub errors: Vec<String>,
    pub warnings: Vec<String>,
    pub sha256: Option<String>,
}

impl ValidationReport {
    pub fn to_json_value(&self) -> JsonValue {
        let mut fields: Vec<(&str, JsonValue)> = vec![
            (
                "errors",
                JsonValue::Array(self.errors.iter().cloned().map(JsonValue::Str).collect()),
            ),
            ("isValid", JsonValue::Bool(self.is_valid)),
            ("targetKind", JsonValue::Str(self.target_kind.clone())),
            ("targetPath", JsonValue::Str(self.target_path.clone())),
            (
                "warnings",
                JsonValue::Array(self.warnings.iter().cloned().map(JsonValue::Str).collect()),
            ),
        ];
        if let Some(ref sha) = self.sha256 {
            fields.push(("sha256", JsonValue::Str(sha.clone())));
        }
        JsonValue::obj(fields)
    }
}

pub fn validate_auto(path: &Path, strict: bool, force_skin: bool, force_ext: bool) -> ValidationReport {
    if force_skin {
        return validate_skin(path, strict);
    }
    if force_ext {
        return validate_extension(path);
    }
    if path.is_file() {
        let name = path.file_name().and_then(|s| s.to_str()).unwrap_or("");
        if name == "manifest.json" {
            return validate_extension(path.parent().unwrap_or(path));
        }
        if name == "pack.json" {
            return validate_icon_pack(path);
        }
        if name.to_ascii_lowercase().ends_with(".json") {
            return validate_skin(path, strict);
        }
    }
    if path.is_dir() && path.join("pack.json").is_file() && !path.join("manifest.json").is_file() {
        return validate_icon_pack(path);
    }
    if path.is_dir() && path.join("skin.json").is_file() && !path.join("manifest.json").is_file() {
        return validate_skin(path, strict);
    }
    validate_extension(path)
}

pub fn validate_extension(dir: &Path) -> ValidationReport {
    let target_path = fs::canonicalize(dir)
        .unwrap_or_else(|_| dir.to_path_buf())
        .to_string_lossy()
        .into_owned();

    let manifest_path = dir.join("manifest.json");
    if !manifest_path.is_file() {
        return ValidationReport {
            target_kind: "extension".to_string(),
            target_path,
            is_valid: false,
            errors: vec![format!("Missing manifest.json at {}", manifest_path.display())],
            warnings: vec![],
            sha256: None,
        };
    }

    let raw_text = match fs::read_to_string(&manifest_path) {
        Ok(t) => t,
        Err(e) => {
            return ValidationReport {
                target_kind: "extension".to_string(),
                target_path,
                is_valid: false,
                errors: vec![format!("Unable to read manifest.json: {}", e)],
                warnings: vec![],
                sha256: None,
            };
        }
    };

    let root = match JsonValue::parse(&raw_text) {
        Ok(v) if v.is_object() => v,
        Ok(_) => {
            return ValidationReport {
                target_kind: "extension".to_string(),
                target_path,
                is_valid: false,
                errors: vec!["Manifest decode failed: top-level JSON must be an object".to_string()],
                warnings: vec![],
                sha256: None,
            };
        }
        Err(e) => {
            return ValidationReport {
                target_kind: "extension".to_string(),
                target_path,
                is_valid: false,
                errors: vec![format!("Manifest decode failed: {}", e)],
                warnings: vec![],
                sha256: None,
            };
        }
    };

    let mut errors: Vec<String> = Vec::new();
    let mut warnings: Vec<String> = Vec::new();

    let schema_version = root
        .get("schemaVersion")
        .or_else(|| root.get("schema_version"))
        .and_then(JsonValue::as_i64)
        .unwrap_or(1);
    if schema_version < 1 {
        errors.push("schemaVersion must be >= 1".to_string());
    }

    let ext_id = root.get_str("id").map(str::trim).unwrap_or("");
    if !is_safe_identifier(ext_id) {
        errors.push(format!("extension id is invalid: {}", ext_id));
    }

    let dir_name = Path::new(&target_path)
        .file_name()
        .and_then(|s| s.to_str())
        .unwrap_or("");
    if !ext_id.is_empty() && dir_name != ext_id {
        errors.push(format!(
            "Directory name '{}' does not match manifest.id '{}'",
            dir_name, ext_id
        ));
    }

    let entry = root
        .get_str("entry")
        .or_else(|| root.get_str("web_entry"))
        .unwrap_or("index.html");
    let has_workbench = root
        .get_bool("hasWorkbench")
        .or_else(|| root.get_bool("workbench"))
        .unwrap_or(true);

    match resolve_relative_path(entry, dir) {
        Ok(entry_url) => {
            if has_workbench && !entry_url.is_file() {
                errors.push(format!("Workbench entry file missing: {}", entry));
            }
        }
        Err(e) => errors.push(e.to_string()),
    }

    let actions_arr = root
        .get("actions")
        .and_then(JsonValue::as_array)
        .unwrap_or(&[]);
    if actions_arr.is_empty() {
        warnings.push("Extension declares no actions".to_string());
    }

    let mut action_ids: HashSet<String> = HashSet::new();
    for action in actions_arr {
        let aid = action.get_str("id").map(str::trim).unwrap_or("");
        if !is_safe_identifier(aid) {
            errors.push(format!("action id is invalid: {}", aid));
            continue;
        }
        action_ids.insert(aid.to_string());

        let exec_rel = action
            .get_str("path")
            .or_else(|| action.get_str("script"))
            .or_else(|| action.get_str("executable"));
        if let Some(exec_path) = exec_rel {
            match resolve_relative_path(exec_path, dir) {
                Ok(resolved) => match fs::metadata(&resolved) {
                    Ok(meta) => {
                        if !meta.is_file() {
                            errors.push(format!("Action '{}' script is not a regular file: {}", aid, exec_path));
                        } else if (meta.permissions().mode() & 0o111) == 0 {
                            errors.push(format!(
                                "Action '{}' script is not executable (chmod +x): {}",
                                aid, exec_path
                            ));
                        }
                    }
                    Err(_) => {
                        errors.push(format!("Action '{}' script missing: {}", aid, exec_path));
                    }
                },
                Err(e) => errors.push(e.to_string()),
            }
        }
    }

    if let Some(status_action) = root.get_str("statusAction").or_else(|| root.get_str("status_action")) {
        if !action_ids.contains(status_action) {
            errors.push(format!("statusAction '{}' is not declared in actions", status_action));
        }
    }

    if let Some(quick_arr) = root
        .get("quickActionIDs")
        .or_else(|| root.get("quick_actions"))
        .and_then(JsonValue::as_array)
    {
        for q in quick_arr {
            if let Some(qid) = q.as_str() {
                if !action_ids.contains(qid) {
                    errors.push(format!("quickActionID '{}' is not declared in actions", qid));
                }
            }
        }
    }

    if let Some(schema_arr) = root
        .get("configSchema")
        .or_else(|| root.get("config_schema"))
        .and_then(JsonValue::as_array)
    {
        let mut seen_keys: HashSet<String> = HashSet::new();
        for field in schema_arr {
            let key = field.get_str("key").map(str::trim).unwrap_or("");
            if !is_safe_identifier(key) || key.len() > 64 {
                errors.push(format!("configSchema key is invalid: {}", key));
                continue;
            }
            if !seen_keys.insert(key.to_string()) {
                errors.push(format!("duplicate configSchema key: {}", key));
            }
            let ftype = field.get_str("type").unwrap_or("");
            if !matches!(ftype, "boolean" | "number" | "enum" | "multiSelect" | "string") {
                errors.push(format!("configSchema '{}' uses unsupported type '{}'", key, ftype));
            }
            if field.get("defaultValue").is_none() {
                errors.push(format!("configSchema '{}' is missing defaultValue", key));
            }
            if let (Some(min_v), Some(max_v)) = (field.get_f64("min"), field.get_f64("max")) {
                if min_v > max_v {
                    errors.push(format!("configSchema '{}' has min ({}) > max ({})", key, min_v, max_v));
                }
            }
            if matches!(ftype, "enum" | "multiSelect") {
                let opts = field.get("options").and_then(JsonValue::as_array);
                if opts.map(|o| o.is_empty()).unwrap_or(true) {
                    errors.push(format!("configSchema '{}' requires non-empty options", key));
                }
            }
        }
    }

    let sha = match compute_tree_sha256(dir) {
        Ok(h) => Some(h),
        Err(e) => {
            errors.push(format!("Tree integrity check failed: {}", e));
            None
        }
    };

    ValidationReport {
        target_kind: "extension".to_string(),
        target_path,
        is_valid: errors.is_empty(),
        errors,
        warnings,
        sha256: sha,
    }
}

pub fn validate_skin(target: &Path, strict: bool) -> ValidationReport {
    let is_dir = target.is_dir();
    let skin_file = if is_dir {
        target.join("skin.json")
    } else {
        target.to_path_buf()
    };
    let target_path = fs::canonicalize(&skin_file)
        .unwrap_or_else(|_| skin_file.clone())
        .to_string_lossy()
        .into_owned();

    if !skin_file.is_file() {
        return ValidationReport {
            target_kind: "skin".to_string(),
            target_path,
            is_valid: false,
            errors: vec![format!("Missing skin.json at {}", skin_file.display())],
            warnings: vec![],
            sha256: None,
        };
    }

    let bytes = match fs::read(&skin_file) {
        Ok(b) => b,
        Err(e) => {
            return ValidationReport {
                target_kind: "skin".to_string(),
                target_path,
                is_valid: false,
                errors: vec![format!("Unable to read skin.json: {}", e)],
                warnings: vec![],
                sha256: None,
            };
        }
    };

    if bytes.len() > MAX_SKIN_JSON_BYTES {
        return ValidationReport {
            target_kind: "skin".to_string(),
            target_path,
            is_valid: false,
            errors: vec![format!("Skin JSON exceeds 64 KB limit ({} bytes)", bytes.len())],
            warnings: vec![],
            sha256: None,
        };
    }

    let text = match std::str::from_utf8(&bytes) {
        Ok(s) => s,
        Err(_) => {
            return ValidationReport {
                target_kind: "skin".to_string(),
                target_path,
                is_valid: false,
                errors: vec!["Skin file is not valid UTF-8 text".to_string()],
                warnings: vec![],
                sha256: None,
            };
        }
    };

    let root = match JsonValue::parse(text) {
        Ok(v) if v.is_object() => v,
        Ok(_) => {
            return ValidationReport {
                target_kind: "skin".to_string(),
                target_path,
                is_valid: false,
                errors: vec!["Invalid skin JSON: top-level must be an object".to_string()],
                warnings: vec![],
                sha256: None,
            };
        }
        Err(e) => {
            return ValidationReport {
                target_kind: "skin".to_string(),
                target_path,
                is_valid: false,
                errors: vec![format!("Invalid skin JSON: {}", e)],
                warnings: vec![],
                sha256: None,
            };
        }
    };

    let mut errors: Vec<String> = Vec::new();
    let mut adjustments: Vec<String> = Vec::new();

    let skin_id = root.get_str("id").map(str::trim).unwrap_or("");
    if !is_safe_identifier(skin_id) {
        adjustments.push(format!("id '{}' would be normalized", skin_id));
    }
    if is_dir {
        if let Some(parent_name) = Path::new(&target_path)
            .parent()
            .and_then(|p| p.file_name())
            .and_then(|s| s.to_str())
        {
            if parent_name != skin_id {
                errors.push(format!(
                    "Skin directory '{}' does not match skin id '{}'",
                    parent_name, skin_id
                ));
            }
        }
    }

    if let Some(palette) = root.get("palette") {
        let hex_keys = [
            "baseHex",
            "surfaceHex",
            "elevatedHex",
            "accentHex",
            "accentSecondaryHex",
            "primaryTextHex",
            "secondaryTextHex",
        ];
        for key in hex_keys {
            match palette.get_str(key).and_then(parse_hex_rgb) {
                Some(_) => {}
                None => adjustments.push(format!("palette.{} invalid or missing hex", key)),
            }
        }
        if let (Some(base), Some(primary)) = (
            palette.get_str("baseHex").and_then(parse_hex_rgb),
            palette.get_str("primaryTextHex").and_then(parse_hex_rgb),
        ) {
            if contrast_ratio(primary, base) < 3.0 {
                adjustments.push("palette.primaryTextHex contrast < 3.0:1 against baseHex".to_string());
            }
        }
        if let (Some(base), Some(secondary)) = (
            palette.get_str("baseHex").and_then(parse_hex_rgb),
            palette.get_str("secondaryTextHex").and_then(parse_hex_rgb),
        ) {
            if contrast_ratio(secondary, base) < 3.0 {
                adjustments.push("palette.secondaryTextHex contrast < 3.0:1 against baseHex".to_string());
            }
        }
    } else {
        errors.push("Invalid skin JSON: missing required 'palette' object".to_string());
    }

    if let Some(bg) = root.get("background") {
        if !bg.is_object() {
            errors.push("Invalid skin JSON: 'background' must be an object".to_string());
        } else {
            let skin_dir = skin_file.parent().unwrap_or(target);
            match bg.get_str("imagePath").map(str::trim) {
                Some(rel_path) if is_safe_asset_relative_path(rel_path, &["png", "webp", "jpg", "jpeg", "heic"]) => {
                    if is_dir {
                        if let Err(msg) = check_no_symlink_and_size(skin_dir, rel_path, MAX_SKIN_BACKGROUND_IMAGE_BYTES) {
                            errors.push(format!("background.imagePath: {}", msg));
                        }
                    }
                }
                Some(bad) => {
                    adjustments.push(format!("background.imagePath invalid or disallowed: '{}'", bad));
                }
                None => {
                    adjustments.push("background.imagePath missing".to_string());
                }
            }
            if let Some(op) = bg.get_f64("opacity") {
                if !(0.05..=0.95).contains(&op) {
                    adjustments.push(format!("background.opacity ({}) outside [0.05, 0.95]", op));
                }
            }
            if let Some(blur) = bg.get_f64("blurRadius") {
                if !(0.0..=24.0).contains(&blur) {
                    adjustments.push(format!("background.blurRadius ({}) outside [0.0, 24.0]", blur));
                }
            }
            if let Some(scrim_op) = bg.get_f64("scrimOpacity") {
                if !(0.15..=0.92).contains(&scrim_op) {
                    adjustments.push(format!("background.scrimOpacity ({}) outside [0.15, 0.92]", scrim_op));
                }
            }
            if let Some(scrim_hex) = bg.get_str("scrimHex") {
                if !scrim_hex.trim().is_empty() && parse_hex_rgb(scrim_hex).is_none() {
                    adjustments.push(format!("background.scrimHex invalid hex '{}'", scrim_hex));
                }
            }
            if let Some(cm) = bg.get_str("contentMode") {
                if !matches!(cm.trim(), "fill" | "fit" | "top" | "bottom") {
                    adjustments.push(format!("background.contentMode '{}' unknown (falls back to 'fill')", cm));
                }
            }
            if let Some(align) = bg.get_str("alignment") {
                if !matches!(
                    align.trim(),
                    "center"
                        | "top"
                        | "bottom"
                        | "leading"
                        | "trailing"
                        | "topLeading"
                        | "topTrailing"
                        | "bottomLeading"
                        | "bottomTrailing"
                ) {
                    adjustments.push(format!("background.alignment '{}' unknown (falls back to 'center')", align));
                }
            }
        }
    }

    if strict && !adjustments.is_empty() {
        for adj in &adjustments {
            errors.push(format!("Strict sanitizer violation: {}", adj));
        }
    }

    ValidationReport {
        target_kind: "skin".to_string(),
        target_path,
        is_valid: errors.is_empty(),
        errors,
        warnings: if strict { vec![] } else { adjustments },
        sha256: None,
    }
}

fn parse_hex_rgb(raw: &str) -> Option<(f64, f64, f64)> {
    let trimmed = raw.trim().strip_prefix('#').unwrap_or(raw.trim());
    let expanded: String = if trimmed.len() == 3 {
        trimmed.chars().flat_map(|c| [c, c]).collect()
    } else {
        trimmed.to_string()
    };
    if expanded.len() != 6 || !expanded.bytes().all(|b| b.is_ascii_hexdigit()) {
        return None;
    }
    let v = u32::from_str_radix(&expanded, 16).ok()?;
    let r = ((v >> 16) & 0xFF) as f64 / 255.0;
    let g = ((v >> 8) & 0xFF) as f64 / 255.0;
    let b = (v & 0xFF) as f64 / 255.0;
    Some((r, g, b))
}

fn relative_luminance((r, g, b): (f64, f64, f64)) -> f64 {
    fn lin(c: f64) -> f64 {
        if c <= 0.04045 {
            c / 12.92
        } else {
            ((c + 0.055) / 1.055).powf(2.4)
        }
    }
    0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
}

fn contrast_ratio(c1: (f64, f64, f64), c2: (f64, f64, f64)) -> f64 {
    let l1 = relative_luminance(c1);
    let l2 = relative_luminance(c2);
    let (hi, lo) = if l1 >= l2 { (l1, l2) } else { (l2, l1) };
    (hi + 0.05) / (lo + 0.05)
}

pub fn validate_icon_pack(target: &Path) -> ValidationReport {
    let is_dir = target.is_dir();
    let pack_file = if is_dir {
        target.join("pack.json")
    } else {
        target.to_path_buf()
    };
    let pack_dir = pack_file.parent().unwrap_or(target);
    let target_path = fs::canonicalize(&pack_file)
        .unwrap_or_else(|_| pack_file.clone())
        .to_string_lossy()
        .into_owned();

    if !pack_file.is_file() {
        return ValidationReport {
            target_kind: "icon-pack".to_string(),
            target_path,
            is_valid: false,
            errors: vec![format!("Missing pack.json at {}", pack_file.display())],
            warnings: vec![],
            sha256: None,
        };
    }

    let bytes = match fs::read(&pack_file) {
        Ok(b) => b,
        Err(e) => {
            return ValidationReport {
                target_kind: "icon-pack".to_string(),
                target_path,
                is_valid: false,
                errors: vec![format!("Unable to read pack.json: {}", e)],
                warnings: vec![],
                sha256: None,
            };
        }
    };

    if bytes.len() > MAX_ICON_PACK_JSON_BYTES {
        return ValidationReport {
            target_kind: "icon-pack".to_string(),
            target_path,
            is_valid: false,
            errors: vec![format!(
                "Logo pack JSON exceeds 256 KB limit ({} bytes)",
                bytes.len()
            )],
            warnings: vec![],
            sha256: None,
        };
    }

    let text = match std::str::from_utf8(&bytes) {
        Ok(s) => s,
        Err(_) => {
            return ValidationReport {
                target_kind: "icon-pack".to_string(),
                target_path,
                is_valid: false,
                errors: vec!["Logo pack file is not valid UTF-8 text".to_string()],
                warnings: vec![],
                sha256: None,
            };
        }
    };

    let root = match JsonValue::parse(text) {
        Ok(v) if v.is_object() => v,
        Ok(_) => {
            return ValidationReport {
                target_kind: "icon-pack".to_string(),
                target_path,
                is_valid: false,
                errors: vec!["Invalid logo pack JSON: top-level must be an object".to_string()],
                warnings: vec![],
                sha256: None,
            };
        }
        Err(e) => {
            return ValidationReport {
                target_kind: "icon-pack".to_string(),
                target_path,
                is_valid: false,
                errors: vec![format!("Invalid logo pack JSON: {}", e)],
                warnings: vec![],
                sha256: None,
            };
        }
    };

    let mut errors: Vec<String> = Vec::new();
    let mut warnings: Vec<String> = Vec::new();

    let schema_version = root
        .get("schemaVersion")
        .and_then(JsonValue::as_i64)
        .unwrap_or(1);
    if schema_version != 1 {
        errors.push(format!("Unsupported icon-pack schemaVersion: {}", schema_version));
    }

    let pack_id = root.get_str("id").map(str::trim).unwrap_or("");
    if !is_safe_identifier(pack_id) {
        errors.push(format!("Logo pack id is invalid: '{}'", pack_id));
    }
    if is_dir {
        if let Some(parent_name) = Path::new(&target_path)
            .parent()
            .and_then(|p| p.file_name())
            .and_then(|s| s.to_str())
        {
            if !pack_id.is_empty() && parent_name != pack_id {
                errors.push(format!(
                    "Logo pack directory '{}' does not match pack id '{}'",
                    parent_name, pack_id
                ));
            }
        }
    }

    match root.get("entries").and_then(JsonValue::as_array) {
        Some(entries) => {
            if entries.is_empty() {
                warnings.push("Logo pack declares no entries".to_string());
            }
            let mut seen_entry_ids: HashSet<String> = HashSet::new();
            for entry in entries {
                let eid = entry.get_str("id").map(str::trim).unwrap_or("");
                if !is_safe_identifier(eid) {
                    errors.push(format!("Invalid logo entry id: '{}'", eid));
                    continue;
                }
                if !seen_entry_ids.insert(eid.to_string()) {
                    errors.push(format!("Duplicate logo entry id: '{}'", eid));
                }
                let icon_file = entry.get_str("iconFile").map(str::trim).unwrap_or("");
                if !is_safe_asset_relative_path(
                    icon_file,
                    &["png", "webp", "jpg", "jpeg", "icns", "svg"],
                ) {
                    errors.push(format!("Entry '{}' has invalid iconFile '{}'", eid, icon_file));
                } else if let Err(msg) = check_no_symlink_and_size(pack_dir, icon_file, MAX_ICON_FILE_BYTES) {
                    errors.push(format!("Entry '{}' iconFile '{}': {}", eid, icon_file, msg));
                }
            }
        }
        None => {
            errors.push("Invalid logo pack JSON: missing required 'entries' array".to_string());
        }
    }

    ValidationReport {
        target_kind: "icon-pack".to_string(),
        target_path,
        is_valid: errors.is_empty(),
        errors,
        warnings,
        sha256: None,
    }
}

fn is_safe_asset_relative_path(raw: &str, allowed_exts: &[&str]) -> bool {
    let trimmed = raw.trim();
    if trimmed.is_empty()
        || trimmed.len() > 240
        || trimmed.starts_with('/')
        || trimmed.starts_with('\\')
        || trimmed.starts_with('~')
        || trimmed.contains('\\')
        || trimmed.contains("://")
        || trimmed.chars().any(|c| c.is_control())
    {
        return false;
    }
    for seg in trimmed.split('/') {
        if seg.is_empty() || seg == "." || seg == ".." || seg.starts_with("._") {
            return false;
        }
    }
    let ext = Path::new(trimmed)
        .extension()
        .and_then(|s| s.to_str())
        .map(|s| s.to_ascii_lowercase())
        .unwrap_or_default();
    allowed_exts.iter().any(|allowed| *allowed == ext)
}

fn check_no_symlink_and_size(root_dir: &Path, rel_path: &str, max_bytes: u64) -> Result<(), String> {
    let resolved_root = fs::canonicalize(root_dir)
        .map_err(|e| format!("unable to resolve directory: {}", e))?;
    let mut cursor = resolved_root.clone();
    let mut last_meta = None;
    for seg in rel_path.split('/') {
        cursor.push(seg);
        let meta = fs::symlink_metadata(&cursor)
            .map_err(|_| format!("asset not found: {}", rel_path))?;
        if meta.file_type().is_symlink() {
            return Err(format!("symlink rejected: {}", rel_path));
        }
        last_meta = Some(meta);
    }
    let meta = last_meta.ok_or_else(|| format!("invalid path: {}", rel_path))?;
    if !meta.file_type().is_file() {
        return Err(format!("not a regular file: {}", rel_path));
    }
    if meta.len() > max_bytes {
        return Err(format!(
            "exceeds size limit ({} > {} bytes)",
            meta.len(),
            max_bytes
        ));
    }
    let canonical = fs::canonicalize(&cursor)
        .map_err(|e| format!("unable to canonicalize asset: {}", e))?;
    if !canonical.starts_with(&resolved_root) {
        return Err(format!("path escapes directory: {}", rel_path));
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::{SystemTime, UNIX_EPOCH};

    fn make_temp_dir(label: &str) -> std::path::PathBuf {
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!("edgedeck-rs-val-{}-{}", label, nanos));
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn validates_skin_with_optional_background_and_rejects_traversal() {
        let root = make_temp_dir("skin-bg");
        let skin_dir = root.join("whale-ocean");
        fs::create_dir_all(&skin_dir).unwrap();
        fs::write(skin_dir.join("bg.png"), &[0x89, b'P', b'N', b'G', 0, 0, 0, 0]).unwrap();

        let valid_json = r##"{
            "schemaVersion": 1,
            "id": "whale-ocean",
            "name": "Whale Ocean",
            "isDark": true,
            "palette": {
                "baseHex": "#07142B",
                "surfaceHex": "#0E2040",
                "elevatedHex": "#162C54",
                "accentHex": "#4D6BFE",
                "accentSecondaryHex": "#7CC7FF",
                "primaryTextHex": "#F4F8FF",
                "secondaryTextHex": "#9EB6DA"
            },
            "background": {
                "imagePath": "bg.png",
                "opacity": 0.42,
                "blurRadius": 4.0,
                "scrimHex": "#07142B",
                "scrimOpacity": 0.55,
                "contentMode": "fill",
                "alignment": "center"
            }
        }"##;
        fs::write(skin_dir.join("skin.json"), valid_json).unwrap();
        let report = validate_skin(&skin_dir, true);
        assert!(report.is_valid, "expected valid skin report, got: {:?}", report);

        let high_opacity_json = valid_json.replace("0.42", "0.95");
        fs::write(skin_dir.join("skin.json"), high_opacity_json).unwrap();
        let high_report = validate_skin(&skin_dir, true);
        assert!(high_report.is_valid, "expected 0.95 opacity valid, got: {:?}", high_report);

        let over_opacity_json = valid_json.replace("0.42", "0.96");
        fs::write(skin_dir.join("skin.json"), over_opacity_json).unwrap();
        let over_report = validate_skin(&skin_dir, true);
        assert!(!over_report.is_valid, "expected 0.96 opacity invalid in strict mode");

        let bad_json = valid_json.replace("\"bg.png\"", "\"../escape.png\"");
        fs::write(skin_dir.join("skin.json"), bad_json).unwrap();
        let bad_report = validate_skin(&skin_dir, true);
        assert!(!bad_report.is_valid);

        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn validates_icon_pack_and_rejects_symlink_icon() {
        let root = make_temp_dir("icon-pack");
        let pack_dir = root.join("demo-pack");
        fs::create_dir_all(pack_dir.join("icons")).unwrap();
        fs::write(pack_dir.join("icons/demo.png"), &[0x89, b'P', b'N', b'G']).unwrap();

        let pack_json = r##"{
            "schemaVersion": 1,
            "id": "demo-pack",
            "name": "Demo Pack",
            "entries": [
                {
                    "id": "demo",
                    "name": "Demo",
                    "iconFile": "icons/demo.png",
                    "match": { "domains": ["example.com"] }
                }
            ]
        }"##;
        fs::write(pack_dir.join("pack.json"), pack_json).unwrap();
        let report = validate_auto(&pack_dir, false, false, false);
        assert_eq!(report.target_kind, "icon-pack");
        assert!(report.is_valid, "expected valid pack report, got: {:?}", report);

        let outside = root.join("secret.png");
        fs::write(&outside, &[0x89, b'P', b'N', b'G']).unwrap();
        std::os::unix::fs::symlink(&outside, pack_dir.join("icons/link.png")).unwrap();
        let link_json = pack_json.replace("icons/demo.png", "icons/link.png");
        fs::write(pack_dir.join("pack.json"), link_json).unwrap();
        let bad_report = validate_icon_pack(&pack_dir);
        assert!(!bad_report.is_valid);

        let _ = fs::remove_dir_all(&root);
    }
}
