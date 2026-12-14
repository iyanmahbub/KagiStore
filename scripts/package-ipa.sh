#!/bin/bash
set -euo pipefail
if [[ $# -lt 2 || $# -gt 3 ]]; then
  echo "Usage: $0 <archive.xcarchive> <output.ipa> [test|dev|beta|rc|stable|nightly]" >&2
  exit 2
fi

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
archive="$1"
output="$2"
channel="${KAGISTORE_CHANNEL:-${3:-}}"
app="$archive/Products/Applications/KagiStore.app"
[[ -d "$app" ]] || { echo "App not found: $app" >&2; exit 1; }
[[ "$output" == *.ipa ]] || { echo "Output path must end in .ipa: $output" >&2; exit 2; }

if [[ -n "$channel" ]]; then
  case "$channel" in
    test|dev|beta|rc|stable|nightly) ;;
    *) echo "Unsupported KAGISTORE_CHANNEL: $channel" >&2; exit 2 ;;
  esac
  python3 - "$app/Info.plist" "$ROOT/config/Brand.xcconfig" "$channel" "${CI:-false}" <<'PY'
import plistlib
import sys
from pathlib import Path

info_path, brand_path, channel, ci = Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3], sys.argv[4].lower()
with info_path.open("rb") as stream:
    info = plistlib.load(stream)
brand = {}
for line in brand_path.read_text(encoding="utf-8").splitlines():
    if "=" in line and not line.lstrip().startswith("//"):
        key, value = line.split("=", 1)
        brand[key.strip()] = value.strip().strip('"')
base_name = brand.get("APP_BASE_DISPLAY_NAME", brand.get("APP_DISPLAY_NAME", "KagiStore"))
base_bundle = brand.get("BASE_BUNDLE_ID", "")
suffixes = {"test": ".test", "dev": ".dev", "nightly": ".dev", "beta": ".beta", "rc": ".rc", "stable": ""}
binary_channels = {"nightly": "dev"}
labels = {"test": "Test", "dev": "Dev", "nightly": "Dev", "beta": "Beta", "rc": "RC", "stable": ""}
expected_name = base_name if channel == "stable" else f"{base_name} {labels[channel]}"
expected_channel = binary_channels.get(channel, channel)
identifier = info.get("CFBundleIdentifier", "")
if info.get("CFBundleDisplayName") != expected_name:
    raise SystemExit(f"Archive display name does not match {channel}: {info.get('CFBundleDisplayName')!r} != {expected_name!r}")
if info.get("KagiStoreChannel") != expected_channel:
    raise SystemExit(f"Archive channel metadata does not match {channel}.")
suffix = suffixes[channel]
expected_bundle = f"{base_bundle}{suffix}"
if not base_bundle or identifier != expected_bundle:
    raise SystemExit(f"Archive bundle identifier does not match {channel}: {identifier!r} != {expected_bundle!r}")
if ci == "true" and channel in {"dev", "beta", "nightly"} and info.get("KagiStoreChannelRibbon") != "YES":
    raise SystemExit("CI Dev/Beta archive is missing its channel-ribbon build setting.")
PY
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/Payload"
ditto "$app" "$tmp/Payload/KagiStore.app"
if command -v lipo >/dev/null 2>&1; then
  while IFS= read -r -d '' binary; do
    if file "$binary" | grep -q "Mach-O"; then
      archs="$(lipo -archs "$binary" 2>/dev/null || true)"
      if [[ "$archs" == *i386* || "$archs" == *x86_64* ]]; then
        lipo -remove i386 -remove x86_64 "$binary" -output "$binary.tmp" 2>/dev/null \
          && mv "$binary.tmp" "$binary" || true
      fi
    fi
  done < <(find "$tmp/Payload/KagiStore.app" -type f -print0)
fi
mkdir -p "$(dirname "$output")"
output="$(cd "$(dirname "$output")" && pwd)/$(basename "$output")"
(cd "$tmp" && /usr/bin/zip -qry "$output" Payload)
echo "Packaged ${channel:-unspecified} IPA at $output"
