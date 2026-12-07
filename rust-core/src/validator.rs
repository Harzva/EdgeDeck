//! Zero-exec static validator (`< 5 ms`) for EdgeDeck `manifest.json` v2 extensions and `skin.json` v1 skins.

use crate::json::JsonValue;
use crate::tree_hash::{compute_tree_sha256, is_safe_identifier, resolve_relative_path};
use std::collections::HashSet;
use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::Path;

const MAX_SKIN_JSON_BYTES: usize = 65_536;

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
        if name.to_ascii_lowercase().ends_with(".json") {
            return validate_skin(path, strict);
        }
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
