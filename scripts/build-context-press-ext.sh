#!/usr/bin/env bash
# Builds the standalone slim `ctxpress-edgedeck` binary from the ContextPress repository
# (`--no-default-features`, LTO + stripped) and installs it as an ad-hoc signed regular file
# into `extensions-examples/context-press/bin/ctxpress-edgedeck`.
#
# Usage:
#   CONTEXTPRESS_DIR=/path/to/ContextPress ./scripts/build-context-press-ext.sh
#   ./scripts/build-context-press-ext.sh /path/to/ContextPress

set -euo pipefail

export COPYFILE_DISABLE=1

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
EXT_DIR="$REPO_ROOT/extensions-examples/context-press"
DEST_DIR="$EXT_DIR/bin"
DEST_BIN="$DEST_DIR/ctxpress-edgedeck"
MAX_BIN_BYTES=5242880 # 5 MB hard cap

# Locate ContextPress repository via CLI arg, env var, or relative fallback.
CONTEXTPRESS_DIR="${1:-${CONTEXTPRESS_DIR:-}}"
if [ -z "$CONTEXTPRESS_DIR" ]; then
  for candidate in \
    "$REPO_ROOT/../ContextPress" \
    "$REPO_ROOT/../../ContextPress"
  do
    if [ -f "$candidate/Cargo.toml" ]; then
      CONTEXTPRESS_DIR="$candidate"
      break
    fi
  done
fi

if [ -z "$CONTEXTPRESS_DIR" ] || [ ! -f "$CONTEXTPRESS_DIR/Cargo.toml" ]; then
  echo "[context-press] ERROR: ContextPress Cargo.toml not found." >&2
  echo "[context-press] Pass the repo path as \$1 or set CONTEXTPRESS_DIR=/path/to/ContextPress." >&2
  exit 1
fi

CONTEXTPRESS_DIR="$(cd "$CONTEXTPRESS_DIR" && pwd)"
MANIFEST_PATH="$CONTEXTPRESS_DIR/Cargo.toml"

# Ensure Cargo toolchain is discoverable in non-interactive shells.
if ! command -v cargo >/dev/null 2>&1; then
  for bin_dir in \
    "${CARGO_HOME:-$HOME/.cargo}/bin" \
    "${RUSTUP_HOME:-$HOME/.rustup}/toolchains/stable-aarch64-apple-darwin/bin" \
    "/opt/homebrew/bin" \
    "/usr/local/bin"
  do
    if [ -x "$bin_dir/cargo" ]; then
      export PATH="$bin_dir:$PATH"
      break
    fi
  done
fi

if ! command -v cargo >/dev/null 2>&1; then
  echo "[context-press] ERROR: cargo not found in PATH." >&2
  exit 1
fi

# Ensure macOS SDKROOT is configured when xcrun is unavailable.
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

echo "[context-press] Running slim unit tests (--no-default-features)..."
cargo test --manifest-path "$MANIFEST_PATH" --no-default-features

echo "[context-press] Building release binary ctxpress-edgedeck (--no-default-features)..."
cargo build --release --manifest-path "$MANIFEST_PATH" --no-default-features --bin ctxpress-edgedeck

TARGET_DIR="${CARGO_TARGET_DIR:-$CONTEXTPRESS_DIR/target}"
SRC_BIN="$TARGET_DIR/release/ctxpress-edgedeck"
if [ ! -f "$SRC_BIN" ]; then
  echo "[context-press] ERROR: release binary missing at $SRC_BIN" >&2
  exit 1
fi

mkdir -p "$DEST_DIR"
rm -f "$DEST_BIN"
# Copy as a clean regular file (dereference any symlink, no AppleDouble sidecars).
cp -fL "$SRC_BIN" "$DEST_BIN"
chmod 0755 "$DEST_BIN"

if [ -L "$DEST_BIN" ] || [ ! -f "$DEST_BIN" ]; then
  echo "[context-press] ERROR: installed binary must be a regular file, not a symlink" >&2
  exit 1
fi

# Strip local/debug symbols if strip is available, then clear xattrs before ad-hoc signing.
if command -v strip >/dev/null 2>&1; then
  strip "$DEST_BIN" >/dev/null 2>&1 || true
fi

if command -v xattr >/dev/null 2>&1; then
  xattr -c "$DEST_BIN" >/dev/null 2>&1 || true
fi

if command -v codesign >/dev/null 2>&1; then
  codesign --force --sign - "$DEST_BIN"
  codesign --verify --strict "$DEST_BIN"
fi

BIN_BYTES="$(wc -c < "$DEST_BIN" | tr -d '[:space:]')"
BIN_KB="$(( (BIN_BYTES + 1023) / 1024 ))"
echo "[context-press] Installed extensions-examples/context-press/bin/ctxpress-edgedeck (${BIN_BYTES} bytes / ${BIN_KB} KB)"

if [ "$BIN_BYTES" -ge "$MAX_BIN_BYTES" ]; then
  echo "[context-press] ERROR: binary size ${BIN_BYTES} bytes exceeds 5 MB (${MAX_BIN_BYTES} bytes) cap" >&2
  exit 1
fi

echo "[context-press] Running static validation via edgedeck-kit..."
"$REPO_ROOT/scripts/edgedeck-kit" validate "$EXT_DIR"

echo "[context-press] Build & validation complete."
