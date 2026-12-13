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
[[ "$executable" == "KagiStore" ]] || {
  echo "Unexpected IPA executable name: $executable (expected KagiStore)." >&2
  exit 1
}
binary="$app/$executable"
[[ -f "$binary" ]] || { echo "IPA executable is missing: $executable" >&2; exit 1; }
architectures="$(lipo -archs "$binary")"
grep -qw arm64 <<< "$architectures" || {
  echo "IPA executable has no arm64 slice: $architectures" >&2
  exit 1
}

check_test_runner_linkage() {
  local candidate="$1"
  local linkage
  linkage="$(otool -L "$candidate")"
  if grep -E '(XCTest|Testing)\.framework/' <<< "$linkage"; then
    echo "Device IPA binary links against a test framework: $candidate" >&2
    exit 1
  fi
}

check_test_runner_linkage "$binary"
if [[ -d "$app/PlugIns" ]]; then
  while IFS= read -r -d '' candidate; do
    if file "$candidate" | grep -q 'Mach-O'; then
      check_test_runner_linkage "$candidate"
    fi
  done < <(find "$app/PlugIns" -type f -print0)
fi

python3 - "$info" "$app" <<'PY'
import plistlib
import sys
from pathlib import Path
info_path, app_path = Path(sys.argv[1]), Path(sys.argv[2])
info = plistlib.loads(info_path.read_bytes())
required = ("CFBundleIdentifier", "CFBundleShortVersionString", "CFBundleVersion")
missing = [key for key in required if not str(info.get(key, "")).strip()]
if missing:
    raise SystemExit("IPA Info.plist missing required values: " + ", ".join(missing))
app_identifier = info["CFBundleIdentifier"]
app_group = info.get("AppGroupIdentifier")
for extension, suffix in (("KagiStoreWidgets.appex", ".widgets"), ("KagiStoreShare.appex", ".share")):
    extension_path = app_path / "PlugIns" / extension
    extension_info_path = extension_path / "Info.plist"
    if not extension_info_path.is_file():
        raise SystemExit(f"IPA is missing embedded extension metadata: {extension}")
    extension_info = plistlib.loads(extension_info_path.read_bytes())
    expected_identifier = app_identifier + suffix
    if extension_info.get("CFBundleIdentifier") != expected_identifier:
        raise SystemExit(
            f"{extension} bundle identifier mismatch: "
            f"{extension_info.get('CFBundleIdentifier')!r} != {expected_identifier!r}"
        )
    extension_group = extension_info.get("AppGroupIdentifier")
    if app_group:
        if extension_group != app_group:
            raise SystemExit(f"{extension} App Group metadata does not match the containing app.")
    elif extension_group not in (None, ""):
        raise SystemExit(f"{extension} requests an App Group while the containing app has none.")
print("IPA payload metadata and embedded extension identities are valid.")
PY
printf 'IPA smoke test passed: %s (architectures: %s)\n' "$ipa" "$architectures"
