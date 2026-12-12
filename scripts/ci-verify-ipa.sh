#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 1 || ! -f "$1" ]]; then
  echo "Usage: $0 <package.ipa>" >&2
  exit 2
fi
ipa="$1"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
unzip -t "$ipa" >/dev/null
unzip -q "$ipa" -d "$tmp"
app="$tmp/Payload/KagiStore.app"
[[ -d "$app" ]] || { echo "IPA has no Payload/KagiStore.app." >&2; exit 1; }
info="$app/Info.plist"
[[ -f "$info" ]] || { echo "IPA is missing KagiStore.app/Info.plist." >&2; exit 1; }
plutil -lint "$info"
executable="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$info")"
binary="$app/$executable"
[[ -f "$binary" ]] || { echo "IPA executable is missing: $executable" >&2; exit 1; }
architectures="$(lipo -archs "$binary")"
grep -qw arm64 <<< "$architectures" || {
  echo "IPA executable has no arm64 slice: $architectures" >&2
  exit 1
}
python3 - "$info" <<'PY'
import plistlib
import sys
from pathlib import Path
info = plistlib.loads(Path(sys.argv[1]).read_bytes())
required = ("CFBundleIdentifier", "CFBundleShortVersionString", "CFBundleVersion")
missing = [key for key in required if not str(info.get(key, "")).strip()]
if missing:
    raise SystemExit("IPA Info.plist missing required values: " + ", ".join(missing))
print("IPA payload metadata is valid.")
PY
printf 'IPA smoke test passed: %s (architectures: %s)\n' "$ipa" "$architectures"
