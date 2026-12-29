#!/bin/sh
# KagiStore terminal bootstrapper — entry point.
#
# This file is served from the KagiStore site and is meant to be read before it is
# run. It does three things, in this order:
#
#   1. finds a runtime it can use on this device (python3, then node);
#   2. fetches the bootstrapper that matches that runtime from the same site;
#   3. runs it, which starts a console on http://127.0.0.1:8848.
#
# Nothing is installed, no certificate is created and no Apple ID is touched by
# this script. The console it starts explains what the app will do and hands the
# work to KagiStore through its own URL scheme.
#
# Usage:
#   sh install.sh                 # normal run
#   sh install.sh --check         # only report what this device can do
#   sh install.sh --ipa-url URL   # download the package from this address
#   sh install.sh --ipa FILE      # use a package already on this device
#   KAGIBOOT_BASE=... sh install.sh
#
# The script is served from the site and from the repository mirror. When DNS
# cannot resolve the site — curl reports `curl: (6) Could not resolve host` — the
# mirror is used instead, so a filtered network still reaches the same code.
#
# Exit codes: 0 ran, 2 no usable runtime, 3 download failed, 6 DNS failure on
# both origins.

set -eu

BASE_URL="${KAGIBOOT_BASE:-https://iyanmahbub.github.io/KagiStore/kagiboot}"
MIRROR_URL="${KAGIBOOT_MIRROR:-https://raw.githubusercontent.com/iyanmahbub/KagiStore/arena/a12cfe26-kagistore/scripts/bootstrap}"
PORT="${KAGIBOOT_PORT:-8848}"
MODE="${1:-run}"

say() { printf '%s\n' "$*"; }
fail() {
  printf 'kagiboot: %s\n' "$*" >&2
  exit "${2:-1}"
}

say "KagiStore bootstrapper"
say "  site:     $BASE_URL"
say "  console:  http://127.0.0.1:$PORT"
say ""

RUNTIME=""
if command -v python3 >/dev/null 2>&1; then
  RUNTIME="python3"
elif command -v python >/dev/null 2>&1; then
  RUNTIME="python"
elif command -v node >/dev/null 2>&1; then
  RUNTIME="node"
fi

if [ -z "$RUNTIME" ]; then
  fail "no python3 or node found. Install a terminal with one of them, or open the site's Step 1 page instead." 2
fi
say "  runtime:  $RUNTIME"

if [ "$MODE" = "--check" ] || [ "$MODE" = "check" ]; then
  if [ "$RUNTIME" = "node" ]; then
    say "  script:   $BASE_URL/kagiboot.js"
    say "  mirror:   $MIRROR_URL/kagiboot.js"
  else
    say "  script:   $BASE_URL/kagiboot.py"
    say "  mirror:   $MIRROR_URL/kagiboot.py"
  fi
  say "  result:   this device can run the bootstrapper"
  exit 0
fi

# A temporary directory keeps the download out of the user's home, and the trap
# removes it on every exit path, including Ctrl-C.
WORKDIR="$(mktemp -d 2>/dev/null || mktemp -d -t kagiboot)"
cleanup() { rm -rf "$WORKDIR"; }
trap cleanup EXIT INT TERM

# fetch writes the file and returns the downloader's own status, so the caller can
# tell a name that does not resolve from a file that is missing.
fetch() {
  src="$1"
  dst="$2"
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL --max-time 60 "$src" -o "$dst"
  elif command -v wget >/dev/null 2>&1; then
    wget -q -T 60 -O "$dst" "$src"
  else
    fail "neither curl nor wget is available to fetch $src" 3
  fi
}

# fetch_with_fallback tries the site first, then the repository mirror. Both serve
# the same bytes; only the host differs.
fetch_with_fallback() {
  rel="$1"
  dst="$2"
  if fetch "$BASE_URL/$rel" "$dst"; then
    ORIGIN="$BASE_URL"
    return 0
  else
    status=$?
  fi
  say ""
  if [ "$status" -eq 6 ]; then
    say "  note:     the site address did not resolve (curl: (6)); trying the mirror"
  else
    say "  note:     the site did not serve $rel; trying the mirror"
  fi
  if fetch "$MIRROR_URL/$rel" "$dst"; then
    ORIGIN="$MIRROR_URL"
    return 0
  fi
  return 6
}

if [ "$RUNTIME" = "node" ]; then
  SCRIPT_NAME="kagiboot.js"
else
  SCRIPT_NAME="kagiboot.py"
fi
SCRIPT="$WORKDIR/$SCRIPT_NAME"

say "  fetching: $BASE_URL/$SCRIPT_NAME"
ORIGIN=""
if ! fetch_with_fallback "$SCRIPT_NAME" "$SCRIPT"; then
  fail "could not download $SCRIPT_NAME from the site or the mirror. Check the network, then run sh install.sh --check." 6
fi
say "  fetched:  $(wc -c <"$SCRIPT" | tr -d ' ') bytes from $ORIGIN"
say ""

# The base URL names the directory this script was fetched from, and the script
# is served from two of them: `/bootstrap` and `/kagiboot`. Strip either, so the
# site address handed to the console is the site — not a 404 waiting to happen.
# The console is opened at the published site, whichever origin served the file.
SITE="https://iyanmahbub.github.io/KagiStore"
if [ "$ORIGIN" != "$MIRROR_URL" ]; then
  SITE="${BASE_URL%/bootstrap}"
  SITE="${SITE%/kagiboot}"
else
  say "  note:     running from the mirror; the console will open $SITE"
fi

"$RUNTIME" "$SCRIPT" --port "$PORT" --base-url "$SITE" "$@"
