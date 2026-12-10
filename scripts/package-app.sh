#!/usr/bin/env bash
# Reproducible macOS packager for EdgeDeck.app with Sparkle 2 embedding,
# strict inside-out Developer ID / ad-hoc signing, optional Apple Notarization + Stapling,
# ZIP/DMG packaging, and Sparkle EdDSA appcast generation.
#
# Usage:
#   ./scripts/package-app.sh                                     # Local build -> dist/EdgeDeck.app
#   ./scripts/package-app.sh --version 0.8.0 --build 42 --create-zip --create-dmg
#   ./scripts/package-app.sh --version 0.8.0 --build 42 \
#       --sign-identity "Developer ID Application: Example Corp (TEAMID)" \
#       --su-public-ed-key "<BASE64_PUBLIC_KEY>" \
#       --notarize --create-zip --create-dmg --generate-appcast

set -euo pipefail

CLEANUP_PATHS=()
cleanup_tmp() {
  if [ "${#CLEANUP_PATHS[@]}" -gt 0 ]; then
    rm -rf "${CLEANUP_PATHS[@]}"
  fi
}
trap cleanup_tmp EXIT

export COPYFILE_DISABLE=1
export PYTHONDONTWRITEBYTECODE=1

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

if [ -z "${DEVELOPER_DIR:-}" ] && [ -d "/Applications/Xcode.app/Contents/Developer" ]; then
  export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi

# Defaults (override via CLI flags or environment variables)
VERSION="${EDGEDECK_VERSION:-}"
BUILD_NUMBER="${EDGEDECK_BUILD:-}"
SIGN_IDENTITY="${APPLE_SIGN_IDENTITY:-}"
ENTITLEMENTS_PATH="$REPO_ROOT/packaging/EdgeDeck.entitlements"
INFO_PLIST_TEMPLATE="$REPO_ROOT/packaging/Info.plist.template"
SU_FEED_URL="${SU_FEED_URL:-https://github.com/Harzva/EdgeDeck/releases/latest/download/appcast.xml}"
SU_PUBLIC_ED_KEY="${SPARKLE_EDDSA_PUBLIC_KEY:-}"
OUTPUT_DIR="$REPO_ROOT/dist"
DOWNLOAD_URL_PREFIX="${EDGEDECK_DOWNLOAD_URL_PREFIX:-}"
RELEASE_LINK="${EDGEDECK_RELEASE_LINK:-}"
FULL_RELEASE_NOTES_URL="${EDGEDECK_FULL_RELEASE_NOTES_URL:-https://github.com/Harzva/EdgeDeck/releases}"
RELEASE_NOTES_FILE=""
ED_KEY_FILE=""

DO_NOTARIZE=0
CREATE_ZIP=0
CREATE_DMG=0
GENERATE_APPCAST=0
SKIP_RUST=0

usage() {
  cat <<'EOF'
Usage: ./scripts/package-app.sh [OPTIONS]

Options:
  --version <X.Y.Z>             App short version (CFBundleShortVersionString)
  --build <N>                   Build number (CFBundleVersion)
  --sign-identity <ID>          Signing identity (auto: unique Developer ID Application, else ad-hoc; "-" forces ad-hoc)
  --entitlements <PATH>         Entitlements plist (default: packaging/EdgeDeck.entitlements)
  --su-feed-url <URL>           Sparkle SUFeedURL (default: Harzva/EdgeDeck latest appcast)
  --su-public-ed-key <KEY>      Sparkle SUPublicEDKey (base64 Ed25519 public key)
  --notarize                    Submit to Apple notarization service and staple ticket
  --create-zip                  Produce Sparkle-compatible EdgeDeck-<version>.zip
  --create-dmg                  Produce distributable EdgeDeck-<version>.dmg
  --generate-appcast            Generate EdDSA-signed appcast.xml via Sparkle generate_appcast
  --download-url-prefix <URL>   Download URL prefix for appcast enclosure links
  --release-link <URL>          Release HTML link for appcast item
  --release-notes-file <PATH>   Optional Markdown/HTML release notes file for appcast embedding
  --ed-key-file <PATH>          Optional EdDSA private key file (else uses SPARKLE_EDDSA_PRIVATE_KEY env or Keychain)
  --output-dir <DIR>            Output directory (default: dist)
  --skip-rust                   Skip rebuilding rust-core helper binaries
  -h, --help                    Show this help message
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --version)
      VERSION="$2"; shift 2 ;;
    --build)
      BUILD_NUMBER="$2"; shift 2 ;;
    --sign-identity)
      SIGN_IDENTITY="$2"; shift 2 ;;
    --entitlements)
      ENTITLEMENTS_PATH="$2"; shift 2 ;;
    --su-feed-url)
      SU_FEED_URL="$2"; shift 2 ;;
    --su-public-ed-key)
      SU_PUBLIC_ED_KEY="$2"; shift 2 ;;
    --notarize)
      DO_NOTARIZE=1; shift ;;
    --create-zip)
      CREATE_ZIP=1; shift ;;
    --create-dmg)
      CREATE_DMG=1; shift ;;
    --generate-appcast)
      GENERATE_APPCAST=1; shift ;;
    --download-url-prefix)
      DOWNLOAD_URL_PREFIX="$2"; shift 2 ;;
    --release-link)
      RELEASE_LINK="$2"; shift 2 ;;
    --release-notes-file)
      RELEASE_NOTES_FILE="$2"; shift 2 ;;
    --ed-key-file)
      ED_KEY_FILE="$2"; shift 2 ;;
    --output-dir)
      OUTPUT_DIR="$2"; shift 2 ;;
    --skip-rust)
      SKIP_RUST=1; shift ;;
    -h|--help)
      usage; exit 0 ;;
    *)
      echo "[package-app] Unknown argument: $1" >&2
      usage >&2
      exit 2 ;;
  esac
done

# Reuse a stable identity across local builds so macOS can recognize previous privacy grants.
if [ -z "$SIGN_IDENTITY" ]; then
  identities="$(security find-identity -v -p codesigning 2>/dev/null)" || identities=""
  SIGN_IDENTITY="$(printf '%s\n' "$identities" | awk '
    /^[[:space:]]*[0-9]+\)[[:space:]]+[[:xdigit:]]+[[:space:]]+"Developer ID Application: / &&
      length($2) == 40 && !seen[$2]++ { identity = $2; count++ }
    END { if (count == 1) print identity }
  ')"
  if [ -z "$SIGN_IDENTITY" ]; then
    echo "[package-app] No unique Developer ID Application identity; using ad-hoc signing. Set --sign-identity to reuse a specific identity." >&2
    SIGN_IDENTITY="-"
  fi
fi

# Derive default version & build number cleanly from git when omitted.
if [ -z "$VERSION" ]; then
  if git -C "$REPO_ROOT" describe --tags --exact-match HEAD >/dev/null 2>&1; then
    VERSION="$(git -C "$REPO_ROOT" describe --tags --exact-match HEAD | sed 's/^[vV]//')"
  elif [ -f "$REPO_ROOT/packaging/release-version.json" ]; then
    VERSION="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["version"])' "$REPO_ROOT/packaging/release-version.json")"
  elif [ -f "$REPO_ROOT/rust-core/Cargo.toml" ]; then
    VERSION="$(awk -F'"' '/^version[[:space:]]*=/ {print $2; exit}' "$REPO_ROOT/rust-core/Cargo.toml")"
  fi
  VERSION="${VERSION:-0.8.0}"
fi
VERSION="${VERSION#v}"
VERSION="${VERSION#V}"

if [ -z "$BUILD_NUMBER" ]; then
  if [ -f "$REPO_ROOT/packaging/release-version.json" ]; then
    BUILD_NUMBER="$(python3 - "$REPO_ROOT/packaging/release-version.json" "$VERSION" <<'PYVERSION'
import json, sys
manifest = json.load(open(sys.argv[1]))
if manifest["version"] != sys.argv[2]:
    raise SystemExit("Version differs from release manifest; specify --build explicitly")
print(manifest["build"])
PYVERSION
    )"
  elif git -C "$REPO_ROOT" rev-list --count HEAD >/dev/null 2>&1; then
    BUILD_NUMBER="$(git -C "$REPO_ROOT" rev-list --count HEAD | tr -d '[:space:]')"
  else
    BUILD_NUMBER="1"
  fi
fi

TAG_NAME="v${VERSION}"
if [ -z "$DOWNLOAD_URL_PREFIX" ]; then
  DOWNLOAD_URL_PREFIX="https://github.com/Harzva/EdgeDeck/releases/download/${TAG_NAME}/"
fi
if [ -z "$RELEASE_LINK" ]; then
  RELEASE_LINK="https://github.com/Harzva/EdgeDeck/releases/tag/${TAG_NAME}"
fi

if [ ! -f "$INFO_PLIST_TEMPLATE" ]; then
  echo "[package-app] ERROR: Info.plist template missing at $INFO_PLIST_TEMPLATE" >&2
  exit 1
fi
if [ "$SIGN_IDENTITY" != "-" ] && [ ! -f "$ENTITLEMENTS_PATH" ]; then
  echo "[package-app] ERROR: Entitlements file missing at $ENTITLEMENTS_PATH" >&2
  exit 1
fi
if [ "$DO_NOTARIZE" -eq 1 ] && [ "$SIGN_IDENTITY" = "-" ]; then
  echo "[package-app] ERROR: --notarize requires a Developer ID --sign-identity (cannot notarize ad-hoc '-')." >&2
  exit 1
fi

echo "[package-app] Packaging EdgeDeck v${VERSION} (build ${BUILD_NUMBER})"
echo "[package-app] Signing identity: ${SIGN_IDENTITY}"
echo "[package-app] SUFeedURL: ${SU_FEED_URL}"
if [ -n "$SU_PUBLIC_ED_KEY" ]; then
  echo "[package-app] SUPublicEDKey: configured (${#SU_PUBLIC_ED_KEY} chars)"
else
  echo "[package-app] SUPublicEDKey: empty (Sparkle auto-install disabled; read-only release fallback active)"
fi

# 1. Build Rust L1 helper binaries if toolchain is present.
if [ "$SKIP_RUST" -eq 0 ] && [ -x "$REPO_ROOT/scripts/build-rust-core.sh" ]; then
  if command -v cargo >/dev/null 2>&1 \
     || [ -x "${CARGO_HOME:-$HOME/.cargo}/bin/cargo" ] \
     || [ -x "/opt/homebrew/bin/cargo" ] \
     || [ -x "/usr/local/bin/cargo" ]; then
    echo "[package-app] Step 1/5: Building Rust core helper binaries..."
    "$REPO_ROOT/scripts/build-rust-core.sh"
  else
    echo "[package-app] Step 1/5: cargo not found; using prebuilt helper binaries in extensions-examples/."
  fi
else
  echo "[package-app] Step 1/5: Skipping Rust core rebuild."
fi

# 2. Build Swift release binary.
echo "[package-app] Step 2/5: Building Swift release binary (EdgeDeck)..."
(cd "$REPO_ROOT" && swift build -c release --product EdgeDeck)
SWIFT_BIN_DIR="$(cd "$REPO_ROOT" && swift build -c release --show-bin-path)"
BUILT_EXECUTABLE="$SWIFT_BIN_DIR/EdgeDeck"
if [ ! -x "$BUILT_EXECUTABLE" ]; then
  echo "[package-app] ERROR: Built executable not found at $BUILT_EXECUTABLE" >&2
  exit 1
fi

# Locate Sparkle.framework inside SwiftPM binary artifacts.
SPARKLE_FRAMEWORK="$REPO_ROOT/.build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework"
if [ ! -d "$SPARKLE_FRAMEWORK" ]; then
  SPARKLE_FRAMEWORK="$(find "$REPO_ROOT/.build/artifacts" -type d -name "Sparkle.framework" | head -n 1 || true)"
fi
if [ -z "$SPARKLE_FRAMEWORK" ] || [ ! -d "$SPARKLE_FRAMEWORK" ]; then
  echo "[package-app] ERROR: Sparkle.framework not found under .build/artifacts. Run 'swift package resolve' first." >&2
  exit 1
fi

# 3. Assemble dist/EdgeDeck.app bundle cleanly.
echo "[package-app] Step 3/5: Assembling EdgeDeck.app bundle..."
mkdir -p "$OUTPUT_DIR"
APP_BUNDLE="$OUTPUT_DIR/EdgeDeck.app"
APP_CONTENTS="$APP_BUNDLE/Contents"
APP_MACOS="$APP_CONTENTS/MacOS"
APP_FRAMEWORKS="$APP_CONTENTS/Frameworks"
APP_RESOURCES="$APP_CONTENTS/Resources"
APP_EXECUTABLE="$APP_MACOS/EdgeDeck"
APP_SPARKLE="$APP_FRAMEWORKS/Sparkle.framework"

rm -rf "$APP_BUNDLE"
mkdir -p "$APP_MACOS" "$APP_FRAMEWORKS" "$APP_RESOURCES"

cp -f "$BUILT_EXECUTABLE" "$APP_EXECUTABLE"
chmod 0755 "$APP_EXECUTABLE"

# Preserve Sparkle.framework internal symlinks faithfully via ditto.
ditto "$SPARKLE_FRAMEWORK" "$APP_SPARKLE"

# Idempotently add @executable_path/../Frameworks rpath so dyld locates embedded Sparkle.framework.
if ! otool -l "$APP_EXECUTABLE" | awk '/cmd LC_RPATH/{f=1;next} f && /path /{print $2; f=0}' | grep -Fxq "@executable_path/../Frameworks"; then
  install_name_tool -add_rpath "@executable_path/../Frameworks" "$APP_EXECUTABLE"
fi

# Copy only reviewed public bundled templates. Optional marketplace connectors
# and arbitrary local additions are not part of the universal package.
if [ -d "$REPO_ROOT/extensions-examples" ]; then
  /bin/bash "$REPO_ROOT/scripts/copy-public-extensions.sh" \
    "$REPO_ROOT/extensions-examples" "$APP_RESOURCES/extensions-examples"
fi

if [ -d "$REPO_ROOT/skills" ]; then
  rsync -a \
    --exclude '._*' \
    --exclude '.DS_Store' \
    "$REPO_ROOT/skills/" "$APP_RESOURCES/skills/"
fi

if [ -d "$REPO_ROOT/bundled-skins" ]; then
  rsync -a \
    --exclude '._*' \
    --exclude '.DS_Store' \
    "$REPO_ROOT/bundled-skins/" "$APP_RESOURCES/bundled-skins/"
fi

if [ -d "$REPO_ROOT/bundled-icon-packs" ]; then
  rsync -a \
    --exclude '._*' \
    --exclude '.DS_Store' \
    "$REPO_ROOT/bundled-icon-packs/" "$APP_RESOURCES/bundled-icon-packs/"
fi

# Render Info.plist safely with XML escaping.
python3 -B - "$INFO_PLIST_TEMPLATE" "$APP_CONTENTS/Info.plist" "$VERSION" "$BUILD_NUMBER" "$SU_FEED_URL" "$SU_PUBLIC_ED_KEY" <<'PYEOF'
import sys
from pathlib import Path
from xml.sax.saxutils import escape

template_path, output_path, version, build, feed_url, pub_key = sys.argv[1:7]
content = Path(template_path).read_text(encoding="utf-8")
replacements = {
    "__VERSION__": escape(version),
    "__BUILD__": escape(build),
    "__SU_FEED_URL__": escape(feed_url),
    "__SU_PUBLIC_ED_KEY__": escape(pub_key),
}
for token, value in replacements.items():
    content = content.replace(token, value)

Path(output_path).write_text(content, encoding="utf-8")
PYEOF

plutil -lint "$APP_CONTENTS/Info.plist" >/dev/null

# Strip extended attributes & stray AppleDouble metadata before signing.
find "$APP_BUNDLE" -name '._*' -delete 2>/dev/null || true
xattr -cr "$APP_BUNDLE" 2>/dev/null || true

# 4. Strict inside-out code signing (required for Developer ID + Hardened Runtime + Apple Notarization).
echo "[package-app] Step 4/5: Signing EdgeDeck.app strictly inside-out..."

sign_item() {
  local target="$1"
  shift
  if [ "$SIGN_IDENTITY" = "-" ]; then
    codesign --force --sign - "$target"
  else
    codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$@" "$target"
  fi
}

# 4a. Sign bundled native Mach-O binaries inside extensions-examples/*/bin/*
if [ -d "$APP_RESOURCES/extensions-examples" ]; then
  while IFS= read -r -d '' helper_bin; do
    if file "$helper_bin" | grep -q "Mach-O"; then
      chmod 0755 "$helper_bin"
      sign_item "$helper_bin"
    fi
  done < <(find "$APP_RESOURCES/extensions-examples" -type f -path "*/bin/*" -print0)
fi

# 4b. Sign Sparkle 2 embedded components strictly inside-out:
#     Installer.xpc -> Downloader.xpc -> Autoupdate -> Updater.app -> Sparkle.framework
SPARKLE_VER_B="$APP_SPARKLE/Versions/B"
if [ -d "$SPARKLE_VER_B/XPCServices/Installer.xpc" ]; then
  sign_item "$SPARKLE_VER_B/XPCServices/Installer.xpc"
fi
if [ -d "$SPARKLE_VER_B/XPCServices/Downloader.xpc" ]; then
  if [ "$SIGN_IDENTITY" = "-" ]; then
    sign_item "$SPARKLE_VER_B/XPCServices/Downloader.xpc"
  else
    sign_item "$SPARKLE_VER_B/XPCServices/Downloader.xpc" --preserve-metadata=entitlements
  fi
fi
if [ -f "$SPARKLE_VER_B/Autoupdate" ]; then
  sign_item "$SPARKLE_VER_B/Autoupdate"
fi
if [ -d "$SPARKLE_VER_B/Updater.app" ]; then
  sign_item "$SPARKLE_VER_B/Updater.app"
fi
sign_item "$APP_SPARKLE"

# 4c. Sign the outer EdgeDeck.app bundle last (with Hardened Runtime entitlements for Developer ID).
if [ "$SIGN_IDENTITY" = "-" ]; then
  codesign --force --sign - "$APP_BUNDLE"
else
  codesign --force --options runtime --timestamp \
    --entitlements "$ENTITLEMENTS_PATH" \
    --sign "$SIGN_IDENTITY" \
    "$APP_BUNDLE"
fi

echo "[package-app] Verifying deep strict code signature..."
codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE"

# 5. Optional Notarization, ZIP, DMG, and Sparkle Appcast.
notarize_artifact() {
  local artifact_path="$1"
  echo "[package-app] Submitting $(basename "$artifact_path") to Apple notarization service..."
  if [ -n "${NOTARYTOOL_PROFILE:-}" ]; then
    xcrun notarytool submit "$artifact_path" \
      --keychain-profile "$NOTARYTOOL_PROFILE" \
      --wait
  elif [ -n "${APPLE_ASC_KEY_ID:-}" ] && [ -n "${APPLE_ASC_ISSUER_ID:-}" ] \
       && { [ -n "${APPLE_ASC_KEY_PATH:-}" ] || [ -n "${APPLE_ASC_KEY_P8_BASE64:-}" ]; }; then
    local key_file="${APPLE_ASC_KEY_PATH:-}"
    local temp_key_file=""
    if [ -z "$key_file" ] || [ ! -f "$key_file" ]; then
      if [ -z "${APPLE_ASC_KEY_P8_BASE64:-}" ]; then
        echo "[package-app] ERROR: APPLE_ASC_KEY_PATH does not exist and APPLE_ASC_KEY_P8_BASE64 is empty." >&2
        exit 1
      fi
      temp_key_file="$(mktemp -t edgedeck-asc-key.XXXXXX)"
      chmod 600 "$temp_key_file"
      CLEANUP_PATHS+=("$temp_key_file")
      printf '%s' "$APPLE_ASC_KEY_P8_BASE64" | base64 --decode > "$temp_key_file"
      chmod 600 "$temp_key_file"
      key_file="$temp_key_file"
    fi
    xcrun notarytool submit "$artifact_path" \
      --key "$key_file" \
      --key-id "$APPLE_ASC_KEY_ID" \
      --issuer "$APPLE_ASC_ISSUER_ID" \
      --wait
    if [ -n "$temp_key_file" ]; then
      rm -f "$temp_key_file"
    fi
  elif [ -n "${APPLE_ID:-}" ] && [ -n "${APPLE_TEAM_ID:-}" ] && [ -n "${APPLE_APP_SPECIFIC_PASSWORD:-}" ]; then
    xcrun notarytool submit "$artifact_path" \
      --apple-id "$APPLE_ID" \
      --team-id "$APPLE_TEAM_ID" \
      --password "$APPLE_APP_SPECIFIC_PASSWORD" \
      --wait
  else
    echo "[package-app] ERROR: --notarize requires NOTARYTOOL_PROFILE, ASC API Key (APPLE_ASC_KEY_ID, APPLE_ASC_ISSUER_ID, APPLE_ASC_KEY_PATH/APPLE_ASC_KEY_P8_BASE64), or Apple ID (APPLE_ID, APPLE_TEAM_ID, APPLE_APP_SPECIFIC_PASSWORD)." >&2
    exit 1
  fi
}

if [ "$DO_NOTARIZE" -eq 1 ]; then
  NOTARY_TMP_ZIP="$(mktemp -t edgedeck-notary.XXXXXX).zip"
  CLEANUP_PATHS+=("$NOTARY_TMP_ZIP")
  ditto -c -k --keepParent "$APP_BUNDLE" "$NOTARY_TMP_ZIP"
  notarize_artifact "$NOTARY_TMP_ZIP"
  rm -f "$NOTARY_TMP_ZIP"
  echo "[package-app] Stapling notarization ticket to EdgeDeck.app..."
  xcrun stapler staple "$APP_BUNDLE"
  xcrun stapler validate "$APP_BUNDLE"
fi

ZIP_PATH="$OUTPUT_DIR/EdgeDeck-${VERSION}.zip"
if [ "$CREATE_ZIP" -eq 1 ] || [ "$GENERATE_APPCAST" -eq 1 ]; then
  echo "[package-app] Creating Sparkle archive: $ZIP_PATH"
  rm -f "$ZIP_PATH"
  ditto -c -k --keepParent "$APP_BUNDLE" "$ZIP_PATH"
fi

DMG_PATH="$OUTPUT_DIR/EdgeDeck-${VERSION}.dmg"
if [ "$CREATE_DMG" -eq 1 ]; then
  echo "[package-app] Creating distributable DMG: $DMG_PATH"
  DMG_STAGE="$(mktemp -d -t edgedeck-dmg.XXXXXX)"
  CLEANUP_PATHS+=("$DMG_STAGE")
  ditto "$APP_BUNDLE" "$DMG_STAGE/EdgeDeck.app"
  ln -s /Applications "$DMG_STAGE/Applications"
  rm -f "$DMG_PATH"
  hdiutil create \
    -volname "EdgeDeck" \
    -srcfolder "$DMG_STAGE" \
    -ov \
    -format UDZO \
    "$DMG_PATH" >/dev/null
  rm -rf "$DMG_STAGE"
  if [ "$SIGN_IDENTITY" != "-" ]; then
    codesign --force --timestamp --sign "$SIGN_IDENTITY" "$DMG_PATH"
    if [ "$DO_NOTARIZE" -eq 1 ]; then
      notarize_artifact "$DMG_PATH"
      xcrun stapler staple "$DMG_PATH"
      xcrun stapler validate "$DMG_PATH"
    fi
  fi
fi

if [ "$GENERATE_APPCAST" -eq 1 ]; then
  GENERATE_APPCAST_BIN="$REPO_ROOT/.build/artifacts/sparkle/Sparkle/bin/generate_appcast"
  if [ ! -x "$GENERATE_APPCAST_BIN" ]; then
    GENERATE_APPCAST_BIN="$(find "$REPO_ROOT/.build/artifacts" -type f -name "generate_appcast" | head -n 1 || true)"
  fi
  if [ -z "$GENERATE_APPCAST_BIN" ] || [ ! -x "$GENERATE_APPCAST_BIN" ]; then
    echo "[package-app] ERROR: Sparkle generate_appcast binary not found under .build/artifacts." >&2
    exit 1
  fi

  APPCAST_STAGE="$(mktemp -d -t edgedeck-appcast.XXXXXX)"
  CLEANUP_PATHS+=("$APPCAST_STAGE")
  cp -f "$ZIP_PATH" "$APPCAST_STAGE/$(basename "$ZIP_PATH")"
  if [ -n "$RELEASE_NOTES_FILE" ] && [ -f "$RELEASE_NOTES_FILE" ]; then
    NOTES_EXT="${RELEASE_NOTES_FILE##*.}"
    cp -f "$RELEASE_NOTES_FILE" "$APPCAST_STAGE/EdgeDeck-${VERSION}.${NOTES_EXT}"
  fi

  APPCAST_OUT="$OUTPUT_DIR/appcast.xml"
  rm -f "$APPCAST_OUT"

  APPCAST_ARGS=(
    --download-url-prefix "$DOWNLOAD_URL_PREFIX"
    --link "$RELEASE_LINK"
    --full-release-notes-url "$FULL_RELEASE_NOTES_URL"
    --embed-release-notes
    -o "$APPCAST_OUT"
  )

  echo "[package-app] Generating EdDSA-signed Sparkle appcast: $APPCAST_OUT"
  if [ -n "$ED_KEY_FILE" ]; then
    "$GENERATE_APPCAST_BIN" "${APPCAST_ARGS[@]}" --ed-key-file "$ED_KEY_FILE" "$APPCAST_STAGE"
  elif [ -n "${SPARKLE_EDDSA_PRIVATE_KEY:-}" ]; then
    printf '%s\n' "$SPARKLE_EDDSA_PRIVATE_KEY" | \
      "$GENERATE_APPCAST_BIN" "${APPCAST_ARGS[@]}" --ed-key-file - "$APPCAST_STAGE"
  else
    "$GENERATE_APPCAST_BIN" "${APPCAST_ARGS[@]}" "$APPCAST_STAGE"
  fi

  rm -rf "$APPCAST_STAGE"
fi

echo "[package-app] Step 5/5: Done -> $APP_BUNDLE"
