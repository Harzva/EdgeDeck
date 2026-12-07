#!/usr/bin/env bash
# Builds MicroShell-RS L1 `rust-core` (`lto = true`, `strip = true`, `panic = "abort"`)
# and syncs standalone native Mach-O binaries into `extensions-examples/*/bin/`
# (regular files, 0755 permissions, zero symlinks, zero AppleDouble metadata).

set -euo pipefail

export COPYFILE_DISABLE=1
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MANIFEST_PATH="$REPO_ROOT/rust-core/Cargo.toml"

if ! command -v cargo >/dev/null 2>&1; then
  if [ -x "${CARGO_HOME:-$HOME/.cargo}/bin/cargo" ]; then
    export PATH="${CARGO_HOME:-$HOME/.cargo}/bin:$PATH"
  elif [ -x "/opt/homebrew/bin/cargo" ]; then
    export PATH="/opt/homebrew/bin:$PATH"
  elif [ -x "/usr/local/bin/cargo" ]; then
    export PATH="/usr/local/bin:$PATH"
  fi
fi

if ! command -v xcrun >/dev/null 2>&1 || ! xcrun --show-sdk-path >/dev/null 2>&1; then
  for sdk_cand in \
    "/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk" \
    "/Library/Developer/CommandLineTools/SDKs/MacOSX13.3.sdk"
  do
    if [ -d "$sdk_cand" ]; then
      export SDKROOT="$sdk_cand"
      break
    fi
  done
fi

echo "[rust-core] Running unit & contract tests..."
cargo test --manifest-path "$MANIFEST_PATH" --offline

echo "[rust-core] Building LTO + stripped release binary..."
cargo build --release --manifest-path "$MANIFEST_PATH" --offline

SRC_BIN="$REPO_ROOT/rust-core/target/release/edgedeck-rs"
if [ ! -f "$SRC_BIN" ]; then
  echo "[rust-core] ERROR: release binary missing at $SRC_BIN" >&2
  exit 1
fi

install_ext_bin() {
  local ext_id="$1"
  local bin_name="$2"
  local dest_dir="$REPO_ROOT/extensions-examples/$ext_id/bin"
  local dest_bin="$dest_dir/$bin_name"

  mkdir -p "$dest_dir"
  rm -f "$dest_bin"
  cp "$SRC_BIN" "$dest_bin"
  chmod 0755 "$dest_bin"
  # Ensure ad-hoc code signature is valid on arm64 macOS after copy
  if command -v codesign >/dev/null 2>&1; then
    codesign --force --sign - "$dest_bin" >/dev/null 2>&1 || true
  fi
  local size_kb
  size_kb=$(du -k "$dest_bin" | awk '{print $1}')
  echo "[rust-core] Synced extensions-examples/$ext_id/bin/$bin_name (${size_kb} KB)"
}

install_ext_bin "project-discovery" "edgedeck-project-discovery"
install_ext_bin "html-workbench-radar" "edgedeck-html-radar"
install_ext_bin "mac-task-manager" "edgedeck-task-manager"
install_ext_bin "agent-sessions-radar" "edgedeck-agent-sessions"
install_ext_bin "github-repo-radar" "edgedeck-repo-radar"
install_ext_bin "clipboard-history" "edgedeck-clipboard-history"
install_ext_bin "mac-activity-heatmap" "edgedeck-activity-heatmap"
install_ext_bin "proxy-rules-radar" "edgedeck-proxy-radar"
install_ext_bin "multi-home-accounts" "edgedeck-multi-home"

echo "[rust-core] Done."
