//! Deterministic content-addressed tree SHA-256 & path-traversal / symlink policy.
//!
//! Matches `EdgeExtensionTrustStore.computeTreeSHA256` and `EdgeExtensionPathPolicy.resolve`
//! in `Sources/EdgeDeckCore/EdgeExtensionEngine.swift` byte-for-byte:
//! - Whitelists ONLY `.DS_Store` and AppleDouble `._*`.
//! - Strictly hashes `*.pyc`, `*.pyo`, `__pycache__/*`, `*.so`, `*.dylib`, etc. so planted
//!   bytecode or native artifacts immediately trip `PendingReTrust`.
//! - Rejects `..`, absolute paths, and symlinks resolving outside the extension root.

use crate::sha256::Sha256;
use std::fmt;
use std::fs;
use std::path::{Component, Path, PathBuf};

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum TreeHashError {
    PathTraversal(String),
    Io(String),
}

impl fmt::Display for TreeHashError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            TreeHashError::PathTraversal(rel) => {
                write!(f, "Extension path escapes its directory: {}", rel)
            }
            TreeHashError::Io(msg) => write!(f, "{}", msg),
        }
    }
}

impl std::error::Error for TreeHashError {}

/// Checks whether an identifier matches `EdgeExtensionManifest.isSafeIdentifier`.
pub fn is_safe_identifier(id: &str) -> bool {
    if id.is_empty() || id.len() > 80 || id == "." || id == ".." || id.starts_with('.') {
        return false;
    }
    id.bytes().all(|b| {
        b.is_ascii_alphanumeric() || b == b'-' || b == b'_' || b == b'.'
    })
}

/// Resolves a manifest-relative path inside `root` while rejecting absolute paths,
/// `..` traversal, and symlinks pointing outside the canonicalized `root`.
pub fn resolve_relative_path(relative_path: &str, root: &Path) -> Result<PathBuf, TreeHashError> {
    if relative_path.is_empty() || relative_path.starts_with('/') || relative_path.contains('\0') {
        return Err(TreeHashError::PathTraversal(relative_path.to_string()));
    }

    let rel = Path::new(relative_path);
    for comp in rel.components() {
        match comp {
            Component::Normal(_) => {}
            Component::CurDir => {}
            _ => return Err(TreeHashError::PathTraversal(relative_path.to_string())),
        }
    }

    let resolved_root = fs::canonicalize(root)
        .map_err(|e| TreeHashError::Io(format!("Unable to resolve root {}: {}", root.display(), e)))?;

    let lexical = normalize_lexical(&resolved_root.join(rel));
    if !is_inside(&lexical, &resolved_root) {
        return Err(TreeHashError::PathTraversal(relative_path.to_string()));
    }

    // Walk upward until an existing path component is found (via lstat/symlink_metadata),
    // then resolve symlinks to verify no ancestor or leaf symlink escapes `resolved_root`.
    let mut probe = lexical.clone();
    while fs::symlink_metadata(&probe).is_err()
        && probe != Path::new("/")
        && probe != resolved_root
    {
        if !probe.pop() {
            break;
        }
    }

    if let Ok(meta) = fs::symlink_metadata(&probe) {
        let resolved_probe = if meta.file_type().is_symlink() {
            resolve_symlink_target(&probe)?
        } else {
            fs::canonicalize(&probe).unwrap_or_else(|_| probe.clone())
        };
        if !is_inside(&resolved_probe, &resolved_root) {
            return Err(TreeHashError::PathTraversal(relative_path.to_string()));
        }
        if probe == lexical {
            return Ok(resolved_probe);
        }
    }

    Ok(lexical)
}

fn resolve_symlink_target(link_path: &Path) -> Result<PathBuf, TreeHashError> {
    // If target exists, `fs::canonicalize` resolves the entire symlink chain accurately.
    if let Ok(canon) = fs::canonicalize(link_path) {
        return Ok(canon);
    }
    // Dangling symlink: resolve link destination lexically against parent directory,
    // canonicalizing the longest existing prefix.
    let raw_target = fs::read_link(link_path)
        .map_err(|e| TreeHashError::Io(format!("Unable to read symlink {}: {}", link_path.display(), e)))?;
    let joined = if raw_target.is_absolute() {
        raw_target
    } else {
        link_path
            .parent()
            .unwrap_or_else(|| Path::new("/"))
            .join(raw_target)
    };
    let normalized = normalize_lexical(&joined);
    let mut existing = normalized.clone();
    let mut tail: Vec<std::ffi::OsString> = Vec::new();
    while !existing.exists() && existing != Path::new("/") {
        if let Some(name) = existing.file_name() {
            tail.push(name.to_os_string());
        }
        if !existing.pop() {
            break;
        }
    }
    let mut base = fs::canonicalize(&existing).unwrap_or(existing);
    for comp in tail.into_iter().rev() {
        base.push(comp);
    }
    Ok(base)
}

fn normalize_lexical(path: &Path) -> PathBuf {
    let mut out = PathBuf::new();
    for comp in path.components() {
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

fn is_inside(candidate: &Path, root: &Path) -> bool {
    candidate == root || candidate.starts_with(root)
}

/// Computes the deterministic SHA-256 tree digest of `root`, matching Swift's
/// `EdgeExtensionTrustStore.computeTreeSHA256(for:)` bit-for-bit.
pub fn compute_tree_sha256(root: &Path) -> Result<String, TreeHashError> {
    let resolved_root = fs::canonicalize(root).map_err(|e| {
        TreeHashError::Io(format!(
            "Unable to enumerate extension tree at {}: {}",
            root.display(),
            e
        ))
    })?;

    let mut relative_files: Vec<(String, PathBuf)> = Vec::new();
    walk_tree(&resolved_root, &resolved_root, &mut relative_files)?;

    relative_files.sort_by(|a, b| a.0.cmp(&b.0));

    let mut hasher = Sha256::new();
    for (rel_path, file_path) in relative_files {
        hasher.update(rel_path.as_bytes());
        hasher.update(&[0u8]);
        let data = fs::read(&file_path).map_err(|e| {
            TreeHashError::Io(format!(
                "Unable to fingerprint {}: {}",
                file_path.display(),
                e
            ))
        })?;
        hasher.update(&data);
        hasher.update(&[0u8]);
    }

    Ok(hasher.finalize_hex())
}

fn walk_tree(
    resolved_root: &Path,
    current_dir: &Path,
    out: &mut Vec<(String, PathBuf)>,
) -> Result<(), TreeHashError> {
    let entries = fs::read_dir(current_dir).map_err(|e| {
        TreeHashError::Io(format!(
            "Unable to enumerate extension tree at {}: {}",
            current_dir.display(),
            e
        ))
    })?;

    for entry_res in entries {
        let entry = entry_res.map_err(|e| {
            TreeHashError::Io(format!(
                "Unable to read directory entry in {}: {}",
                current_dir.display(),
                e
            ))
        })?;
        let item_path = entry.path();
        let file_name = match entry.file_name().into_string() {
            Ok(s) => s,
            Err(_) => {
                entry.file_name().to_string_lossy().into_owned()
            }
        };

        // Whitelist ONLY non-executable macOS metadata (.DS_Store and AppleDouble ._*).
        // STRICTLY DO NOT ignore *.pyc, *.pyo, __pycache__, or .so/.dylib.
        if file_name == ".DS_Store" || file_name.starts_with("._") {
            continue;
        }

        let rel_path = item_path
            .strip_prefix(resolved_root)
            .map(|p| {
                p.components()
                    .map(|c| c.as_os_str().to_string_lossy().into_owned())
                    .collect::<Vec<_>>()
                    .join("/")
            })
            .unwrap_or_else(|_| file_name.clone());

        let meta = fs::symlink_metadata(&item_path).map_err(|e| {
            TreeHashError::Io(format!("Unable to stat {}: {}", item_path.display(), e))
        })?;
        let ft = meta.file_type();

        if ft.is_symlink() {
            // Verify symlink stays inside `resolved_root`, then skip descending/hashing it.
            let _ = resolve_relative_path(&rel_path, resolved_root)?;
            continue;
        }

        if ft.is_dir() {
            walk_tree(resolved_root, &item_path, out)?;
        } else if ft.is_file() {
            out.push((rel_path, item_path));
        }
    }

    Ok(())
}
