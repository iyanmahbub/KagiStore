#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 1 ]]; then
  echo "Usage: $0 <derived-data-directory>" >&2
  exit 2
fi
project_root="$(cd "$(dirname "$0")/.." && pwd)"
derived_data="$1"
runner_temp="${RUNNER_TEMP:-/tmp}"
mkdir -p "$derived_data" "$runner_temp"
test_timeout="${SIMULATOR_TEST_TIMEOUT_SECONDS:-900}"

# Prefer a booted simulator, otherwise select the newest available installed iPhone.
device_id="$(python3 - <<'PY'
import json
import re
import subprocess

listing = json.loads(subprocess.check_output(
    ["xcrun", "simctl", "list", "devices", "available", "--json"], text=True
))
choices = []
for runtime, devices in listing.get("devices", {}).items():
    if "iOS" not in runtime:
        continue
    version_match = re.search(r"iOS[- ](\d+)[.-](\d+)(?:[.-](\d+))?", runtime)
    version = tuple(int(part or 0) for part in version_match.groups()) if version_match else (0, 0, 0)
    for device in devices:
        if device.get("isAvailable") and device.get("name", "").startswith("iPhone"):
            choices.append((device.get("state") == "Booted", version, device["name"], device["udid"]))
if not choices:
    raise SystemExit("No available iOS iPhone simulator runtime/device was found.")
# Stable tie-breaking makes runner selection reproducible.
choices.sort(key=lambda item: (item[0], item[1], item[2]), reverse=True)
print(choices[0][3])
PY
)"

for attempt in 1 2; do
  log="$runner_temp/kagistore-simulator-${attempt}.log"
  echo "Simulator test attempt $attempt/2 on $device_id (timeout ${test_timeout}s)."
  if ! xcrun simctl boot "$device_id" 2>/dev/null; then
    booted="$(xcrun simctl list devices available --json | python3 -c '
import json, sys
listing = json.load(sys.stdin)
print(any(d.get("udid") == sys.argv[1] and d.get("state") in {"Booted", "Booting"}
          for devices in listing.get("devices", {}).values() for d in devices))
' "$device_id")"
    if [[ "$booted" != true ]]; then
      echo "Could not boot selected simulator: $device_id" >&2
      exit 1
    fi
  fi
  if ! python3 "$project_root/scripts/ci-run-with-timeout.py" 180 "$runner_temp/simulator-bootstatus.log" \
    xcrun simctl bootstatus "$device_id" -b; then
    boot_status=1
  else
    boot_status=0
  fi

  test_status=1
  if (( boot_status == 0 )); then
    if python3 "$project_root/scripts/ci-run-with-timeout.py" "$test_timeout" "$log" \
      xcodebuild test \
        -project "$project_root/KagiStore.xcodeproj" \
        -scheme KagiStore \
        -configuration Test \
        -destination "platform=iOS Simulator,id=$device_id" \
        -derivedDataPath "$derived_data" \
        -jobs 2 \
        -parallel-testing-enabled NO \
        CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGNING_IDENTITY="" ARCHS=arm64; then
      test_status=0
    fi
  fi

  if (( test_status == 0 )); then
    app="$(find "$derived_data/Build/Products" -type d -name KagiStore.app -print -quit 2>/dev/null || true)"
    if [[ -z "$app" ]]; then
      echo "Simulator test passed but no built KagiStore.app was found for deep-link smoke testing." >&2
      test_status=1
    else
      bundle_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Info.plist")"
      if xcrun simctl install "$device_id" "$app" && \
        xcrun simctl openurl "$device_id" kagistore:// && \
        xcrun simctl get_app_container "$device_id" "$bundle_id" app >/dev/null; then
        echo "Simulator tests and kagistore:// launch smoke check passed."
        exit 0
      fi
      echo "Deep-link smoke check failed on simulator $device_id." >&2
      test_status=1
    fi
  fi

  if (( attempt == 1 )); then
    echo "::warning title=Simulator retry::Resetting simulator state and DerivedData after the first bounded failure."
    xcrun simctl shutdown all || true
    xcrun simctl erase all || true
    rm -rf "$derived_data"
    mkdir -p "$derived_data"
  fi
done

echo "::error title=Simulator tests failed::Two bounded attempts failed; see the emitted command log tail and step summary." >&2
if [[ -n "${GITHUB_STEP_SUMMARY:-}" && -f "$GITHUB_STEP_SUMMARY" ]]; then
  {
    echo "## Simulator test failure"
    echo
    echo "- Selected simulator UDID: \`$device_id\`"
    echo "- Per-attempt xcodebuild timeout: ${test_timeout}s"
    echo "- Last-attempt log: \`$log\`"
    echo
    echo '```text'
    tail -n 100 "$log" 2>/dev/null || echo 'No xcodebuild log was produced.'
    echo '```'
  } >> "$GITHUB_STEP_SUMMARY"
fi
exit 1
