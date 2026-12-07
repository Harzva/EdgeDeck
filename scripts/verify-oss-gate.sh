#!/usr/bin/env bash
# EdgeDeck Open-Source Hygiene & Privacy Release Gate
# Scans tracked + non-ignored workspace files (and optionally --full-history
# across all git commits) for personal paths, private IPs, tokens, and AppleDouble files.
#
# Usage:
#   ./scripts/verify-oss-gate.sh                 # Scan tracked + non-ignored working files
#   ./scripts/verify-oss-gate.sh --tracked-only  # Scan git-tracked files only
#   ./scripts/verify-oss-gate.sh --full-history  # Also scan every commit in git history
#
# Exit codes:
#   0 = clean (zero leaks)
#   1 = one or more leaks or forbidden artifacts detected
#   2 = invalid usage / runtime error

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCAN_HISTORY=0
TRACKED_ONLY=0

for arg in "$@"; do
  case "$arg" in
    --full-history) SCAN_HISTORY=1 ;;
    --tracked-only) TRACKED_ONLY=1 ;;
    -h|--help)
      sed -n '2,15p' "$0"
      exit 0
      ;;
    *)
      echo "[oss-gate] Unknown argument: $arg" >&2
      exit 2
      ;;
  esac
done

exec env PYTHONDONTWRITEBYTECODE=1 python3 -B - "$REPO_ROOT" "$SCAN_HISTORY" "$TRACKED_ONLY" <<'PYEOF'
from __future__ import annotations

import os
import re
import subprocess
import sys
from pathlib import Path

repo_root = Path(sys.argv[1]).resolve()
scan_history = sys.argv[2] == "1"
tracked_only = sys.argv[3] == "1"

# Sensitive leak rules: (rule_id, compiled_regex)
# Note: \bsk- avoids false positives on words like task-manager or disk-usage.
PATTERNS = [
    ("local-volume", re.compile(r"/Volumes/SanDisk")),
    ("local-home", re.compile(r"/Users/mac\b")),
    ("personal-host", re.compile(r"\bhzh4090\b", re.IGNORECASE)),
    ("personal-id", re.compile(r"\bhaozehua\b", re.IGNORECASE)),
    ("personal-ssh", re.compile(r"\baliyun-ts\b", re.IGNORECASE)),
    ("private-mesh-ip", re.compile(r"\b100\.96\.\d{1,3}\.\d{1,3}\b|\b100\.96\.")),
    ("private-lan-ip", re.compile(r"\b192\.168\.31\.\d{1,3}\b|\b192\.168\.31\.")),
    ("personal-cloud-ip", re.compile(r"\b8\.130\.\d{1,3}\.\d{1,3}\b|\b8\.130\.")),
    ("github-token", re.compile(r"\bghp_[A-Za-z0-9_]{8,}|\bghp_")),
    ("google-api-key", re.compile(r"\bAIza[0-9A-Za-z_-]{8,}|\bAIza")),
    ("secret-key-prefix", re.compile(r"(?<![A-Za-z0-9])sk-[A-Za-z0-9_-]{4,}|(?<![A-Za-z0-9])sk-")),
]

FORBIDDEN_BASENAMES = {"LocalSigning.xcconfig", "servers.json"}

# Explicit, narrow allowlist for intentional redaction regexes & unit-test fixtures ONLY.
# Every entry requires both an exact repo-relative path and a line-level structural match.
ALLOWLIST_SELF = {"scripts/verify-oss-gate.sh"}

ALLOWLIST_LINE_RULES = {
    # Redaction regex definitions inside official extension scripts (match [REDACTED_*] replacements)
    "extensions-examples/taskline-bridge/actions/taskline_bridge.py": [
        re.compile(r're\.compile\(.*\)\s*,\s*"\[REDACTED_'),
    ],
    "extensions-examples/colab-gpu-monitor/actions/colab_monitor.py": [
        re.compile(r're\.compile\(.*\)\s*,\s*"\[REDACTED_'),
    ],
    # Intentional negative-assertion test fixtures in extensions-examples/*/tests/
    "extensions-examples/gpu-servers/tests/test_gpu_servers.py": [
        re.compile(r"for\s+forbidden\s+in\s+\("),
    ],
    "extensions-examples/taskline-bridge/tests/test_taskline_bridge.py": [
        re.compile(r"sk-proj-abc1234567890XYZ|ghp_1234567890abcdef1234"),
    ],
    # Benign token-redaction regex and FIDO2 SSH public-key algorithm prefix (`sk-ssh-*`/`sk-ecdsa-*`)
    "Sources/EdgeDeckCore/EdgeGitWorkspaceInspector.swift": [
        re.compile(r'^\s*#"sk-\[A-Za-z0-9_-\]\{16,\}"#,\s*$'),
        re.compile(r'^\s*guard\s+algo\.hasPrefix\("ssh-"\)\s*\|\|\s*algo\.hasPrefix\("ecdsa-"\)\s*\|\|\s*algo\.hasPrefix\("sk-"\)\s+else\s*\{\s*$'),
    ],
}


def run_git(*args: str) -> bytes:
    proc = subprocess.run(
        ["git", "-C", str(repo_root), *args],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        check=True,
    )
    return proc.stdout


def is_allowlisted(rel_path: str, line: str) -> bool:
    if rel_path in ALLOWLIST_SELF:
        return True
    rules = ALLOWLIST_LINE_RULES.get(rel_path)
    if not rules:
        return False
    return any(r.search(line) for r in rules)


def is_forbidden_filename(rel_path: str) -> str | None:
    name = os.path.basename(rel_path)
    if name.startswith("._"):
        return "appledouble-file"
    if name in FORBIDDEN_BASENAMES:
        return f"forbidden-file:{name}"
    return None


def scan_bytes(rel_path: str, data: bytes, prefix: str = "") -> list[str]:
    hits: list[str] = []
    if rel_path in ALLOWLIST_SELF:
        return hits
    if b"\x00" in data[:8192]:
        return hits
    text = data.decode("utf-8", errors="ignore")
    for lineno, line in enumerate(text.splitlines(), start=1):
        if is_allowlisted(rel_path, line):
            continue
        matched_rules = [rid for rid, rx in PATTERNS if rx.search(line)]
        if matched_rules:
            snippet = line.strip()
            if len(snippet) > 120:
                snippet = snippet[:117] + "..."
            loc = f"{prefix}{rel_path}:{lineno}"
            hits.append(f"[{','.join(matched_rules)}] {loc} :: {snippet}")
    return hits


def scan_workspace() -> tuple[int, list[str]]:
    raw_tracked = run_git("ls-files", "-z").decode("utf-8", errors="replace")
    paths = [p for p in raw_tracked.split("\x00") if p]
    if not tracked_only:
        raw_other = run_git("ls-files", "--others", "--exclude-standard", "-z").decode("utf-8", errors="replace")
        seen = set(paths)
        for p in raw_other.split("\x00"):
            if p and p not in seen:
                paths.append(p)
                seen.add(p)

    hits: list[str] = []
    for rel in sorted(paths):
        bad = is_forbidden_filename(rel)
        if bad:
            hits.append(f"[{bad}] {rel}")
        full = repo_root / rel
        if not full.is_file() or full.is_symlink():
            continue
        try:
            data = full.read_bytes()
        except OSError:
            continue
        hits.extend(scan_bytes(rel, data))

    # Also check working tree (outside .git/.build/dist) for stray AppleDouble ._ files
    for dirpath, dirnames, filenames in os.walk(repo_root):
        dirnames[:] = [d for d in dirnames if d not in (".git", ".build", "dist", ".swiftpm")]
        for fn in filenames:
            if fn.startswith("._"):
                rel = os.path.relpath(os.path.join(dirpath, fn), repo_root)
                hits.append(f"[appledouble-worktree] {rel}")

    return len(paths), hits


def scan_git_history() -> tuple[int, list[str]]:
    commits = [
        c for c in run_git("rev-list", "--all").decode("utf-8", errors="replace").splitlines() if c
    ]
    hits: list[str] = []
    blob_cache: dict[tuple[str, str], list[str]] = {}
    for commit in commits:
        short = commit[:8]
        raw_tree = run_git("ls-tree", "-r", "-z", commit).decode("utf-8", errors="replace")
        for entry in raw_tree.split("\x00"):
            if not entry:
                continue
            meta, rel = entry.split("\t", 1)
            parts = meta.split()
            if len(parts) < 3 or parts[1] != "blob":
                continue
            blob_sha = parts[2]
            bad = is_forbidden_filename(rel)
            if bad:
                hits.append(f"[{bad}] {short}:{rel}")
            if rel in ALLOWLIST_SELF:
                continue
            cache_key = (blob_sha, rel)
            if cache_key not in blob_cache:
                data = run_git("cat-file", "-p", blob_sha)
                blob_cache[cache_key] = scan_bytes(rel, data, prefix="")
            for h in blob_cache[cache_key]:
                tag, rest = h.split(" ", 1)
                hits.append(f"{tag} {short}:{rest}")
    return len(commits), hits


file_count, ws_hits = scan_workspace()
mode_label = "tracked-only" if tracked_only else "tracked + non-ignored working tree"
print(f"=== EdgeDeck OSS Gate ({mode_label}: {file_count} files) ===")
if ws_hits:
    for item in ws_hits:
        print(f"  LEAK: {item}")
else:
    print("  CLEAN: 0 hits in workspace.")

hist_hits: list[str] = []
if scan_history:
    commit_count, hist_hits = scan_git_history()
    print(f"\n=== EdgeDeck OSS Gate (full git history: {commit_count} commits) ===")
    if hist_hits:
        for item in hist_hits:
            print(f"  HIST-LEAK: {item}")
    else:
        print("  CLEAN: 0 hits across git history.")

total = len(ws_hits) + len(hist_hits)
print(f"\n[oss-gate] Summary: workspace_hits={len(ws_hits)} history_hits={len(hist_hits)} total={total}")
sys.exit(1 if total > 0 else 0)
PYEOF
