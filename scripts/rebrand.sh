#!/usr/bin/env bash
# Zero-trace project rebrander.
#
#   make rebrand NAME=NewApp USER=newuser AUTHOR="New Author" \
#                BUNDLE_PREFIX=com.newuser ICON=/path/to/icon.png
#
# Rewrites headers, Swift symbols and imports, bundle identifiers, URL schemes,
# entitlements, OSLog subsystems, task identifiers, docs, and workflows; renames
# every KagiStore* directory and file; swaps the master artwork and regenerates
# the full icon set. The result carries no reference to the previous identity.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"

for assignment in "$@"; do
  case "$assignment" in
    *=*) key="${assignment%%=*}"; value="${assignment#*=}" ;;
    *) echo "Invalid rebrand override: $assignment" >&2; exit 2 ;;
  esac
  case "$key" in
    NAME) NAME="$value" ;;
    USER) USER="$value" ;;
    AUTHOR) AUTHOR="$value" ;;
    BUNDLE_PREFIX) BUNDLE_PREFIX="$value" ;;
    ICON) ICON="$value" ;;
    *) echo "Unknown rebrand override: $key" >&2; exit 2 ;;
  esac
done

NAME="${NAME:-}"
USER="${USER:-}"
AUTHOR="${AUTHOR:-}"
BUNDLE_PREFIX="${BUNDLE_PREFIX:-}"
ICON="${ICON:-}"

usage() {
  cat >&2 <<'USAGE'
Usage: make rebrand NAME=NewApp USER=newuser AUTHOR="New Author" BUNDLE_PREFIX=com.newuser [ICON=/path/to/icon.png]

  NAME           New project/app name (alphanumeric, leading letter). Renames KagiStore* dirs and symbols.
  USER           GitHub username or org that will own the new repository.
  AUTHOR         Copyright holder written into the file headers and LICENSE.
  BUNDLE_PREFIX  New bundle identifier prefix, e.g. com.newuser.
  ICON           Optional 1024x1024 PNG. Copied to docs/assets/{app-icon,repo-icon}.png.
USAGE
}

if [[ -z "$NAME" || -z "$USER" || -z "$AUTHOR" || -z "$BUNDLE_PREFIX" ]]; then
  usage
  exit 2
fi

REPORT="$(mktemp)"
trap 'rm -f "$REPORT"' EXIT

python3 "$ROOT/scripts/rebrand.py" \
  --root "$ROOT" \
  --name "$NAME" \
  --user "$USER" \
  --author "$AUTHOR" \
  --bundle-prefix "$BUNDLE_PREFIX" \
  ${ICON:+--icon "$ICON"} \
  --allow "scripts/rebrand.py,scripts/rebrand.sh,scripts/generate-icons.sh" \
  --report "$REPORT"

LOWER="$(printf '%s' "$NAME" | tr '[:upper:]' '[:lower:]')"

# --- Brand configuration layer -------------------------------------------------
# Version keys are project history, not identity: carry them across the rewrite.
BRAND_FILE="$ROOT/config/Brand.xcconfig"
MARKETING_VERSION=""
CURRENT_PROJECT_VERSION=""
if [[ -f "$BRAND_FILE" ]]; then
  MARKETING_VERSION="$(sed -nE 's/^[[:space:]]*MARKETING_VERSION[[:space:]]*=[[:space:]]*//p' "$BRAND_FILE" | head -n 1 || true)"
  CURRENT_PROJECT_VERSION="$(sed -nE 's/^[[:space:]]*CURRENT_PROJECT_VERSION[[:space:]]*=[[:space:]]*//p' "$BRAND_FILE" | head -n 1 || true)"
fi
[[ -n "$MARKETING_VERSION" ]] || MARKETING_VERSION="1.0.0"
[[ -n "$CURRENT_PROJECT_VERSION" ]] || CURRENT_PROJECT_VERSION="1"

cat > "$BRAND_FILE" <<EOF
APP_BASE_DISPLAY_NAME = $NAME
APP_DISPLAY_NAME = $NAME
BASE_BUNDLE_ID = $BUNDLE_PREFIX.app
URL_SCHEME = $LOWER
APP_REPOSITORY_URL = https://github.com/$USER/$NAME
APP_REPOSITORY_FEED_URL = https://$USER.github.io/$NAME/app-repo.json
MARKETING_VERSION = $MARKETING_VERSION
CURRENT_PROJECT_VERSION = $CURRENT_PROJECT_VERSION
EOF

# --- Owner-facing credit surfaces ----------------------------------------------
printf '* @%s\n' "$USER" > "$ROOT/.github/CODEOWNERS"

SITE_CONFIG="$ROOT/docs/website/site-config.json"
if [[ -f "$SITE_CONFIG" ]]; then
  python3 - "$SITE_CONFIG" "$USER" "$NAME" <<'PY'
import json, sys
from pathlib import Path
path, user, name = Path(sys.argv[1]), sys.argv[2], sys.argv[3]
data = json.loads(path.read_text(encoding="utf-8"))
data["repositoryURL"] = f"https://github.com/{user}/{name}"
path.write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")
PY
fi

# --- Legal notice ---------------------------------------------------------------
# The GPL text itself is left verbatim; the project attribution is prepended once.
YEAR="$(date -u +%Y)"
if ! grep -qF "Copyright (C) $YEAR $AUTHOR" "$ROOT/LICENSE" 2>/dev/null; then
  python3 - "$ROOT/LICENSE" "$YEAR" "$AUTHOR" "$NAME" <<'PY'
import sys
from pathlib import Path
path, year, author, name = Path(sys.argv[1]), sys.argv[2], sys.argv[3], sys.argv[4]
text = path.read_text(encoding="utf-8")
banner = f"{name}\nCopyright (C) {year} {author}\n\nThis program is free software: you can redistribute it and/or modify it under\n"
if banner not in text:
    path.write_text(banner + text, encoding="utf-8")
PY
fi

# --- Icon pipeline --------------------------------------------------------------
if [[ -n "$ICON" ]]; then
  bash "$ROOT/scripts/generate-icons.sh"
else
  bash "$ROOT/scripts/generate-icons.sh"
fi

cat > "$ROOT/.rebrand-report.json" <<EOF
$(cat "$REPORT")
EOF

cat <<EOF
Rebranded to $NAME for @$USER (bundle prefix $BUNDLE_PREFIX, scheme ${LOWER}://).
  directories and files : $(find "$ROOT" -maxdepth 1 -name "${NAME}*" | wc -l | tr -d ' ') top-level entries renamed
  contents rewritten    : $(python3 -c "import json,sys;print(json.load(open('$ROOT/.rebrand-report.json'))['filesRewritten'])")
  icon master           : ${ICON:-unchanged (regenerated from docs/assets/app-icon.png)}
Next: make generate && make lint
EOF
