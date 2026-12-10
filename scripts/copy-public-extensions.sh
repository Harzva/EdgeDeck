#!/usr/bin/env bash
# Universal packages only contain reviewed public templates, never arbitrary
# extensions found in a developer's checkout or installed user directory.
set -euo pipefail
export COPYFILE_DISABLE=1
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SOURCE="${1:?source directory required}"
DEST="${2:?destination directory required}"
[ -d "$SOURCE" ]
[ ! -e "$DEST" ]
mkdir -p "$DEST"
while IFS= read -r id || [ -n "$id" ]; do
  [ -n "$id" ] || continue
  case "$id" in
    *[!a-zA-Z0-9._-]*|.*|botstudio-bridge|multi-home-accounts)
      echo "[public-extensions] Invalid/non-bundled ID: $id" >&2
      exit 2 ;;
  esac
  src="$SOURCE/$id"
  [ -d "$src" ] && [ ! -L "$src" ] && [ -f "$src/manifest.json" ]
  python3 - "$src/manifest.json" "$id" <<'PYID'
import json, sys
with open(sys.argv[1], encoding="utf-8") as file:
    manifest = json.load(file)
if manifest.get("id") != sys.argv[2]:
    raise SystemExit("Public extension manifest ID mismatch")
PYID
  rsync -a --exclude '__pycache__' --exclude '*.pyc' --exclude '*.pyo' \
    --exclude '.pytest_cache' --exclude '._*' --exclude '.DS_Store' \
    --exclude 'tests' --exclude '.git' --exclude '.env*' \
    --exclude '*.local.json' --exclude 'servers.json' --exclude 'config.local.*' \
    "$src/" "$DEST/$id/"
done < "$ROOT/public-bundled-extensions.txt"
[ ! -e "$DEST/botstudio-bridge" ]
echo "[public-extensions] Copied reviewed templates only"
