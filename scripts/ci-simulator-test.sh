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

log="$runner_temp/kagistore-simulator.log"
result_bundle="$runner_temp/KagiStore-Simulator.xcresult"
rm -rf "$result_bundle"
echo "Running simulator tests on $device_id (timeout ${test_timeout}s)."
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
  python3 "$project_root/scripts/ci-report-failure.py" 'Simulator boot failed' "$runner_temp/simulator-bootstatus.log"
  exit 1
fi

if python3 "$project_root/scripts/ci-run-with-timeout.py" "$test_timeout" "$log" \
  xcodebuild test \
    -project "$project_root/KagiStore.xcodeproj" \
    -scheme KagiStore \
    -configuration Test \
    -destination "platform=iOS Simulator,id=$device_id" \
    -derivedDataPath "$derived_data" \
    -resultBundlePath "$result_bundle" \
    -jobs 2 \
    -parallelizeTargets \
    -parallel-testing-enabled NO \
    COMPILER_INDEX_STORE_ENABLE=NO \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGNING_IDENTITY="" ARCHS=arm64; then
  app="$(find "$derived_data/Build/Products" -type d -name KagiStore.app -print -quit 2>/dev/null || true)"
  if [[ -n "$app" ]]; then
    bundle_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Info.plist")"
    if xcrun simctl install "$device_id" "$app" && \
      xcrun simctl openurl "$device_id" kagistore:// && \
      xcrun simctl get_app_container "$device_id" "$bundle_id" app >/dev/null; then
      echo "Simulator tests and kagistore:// launch smoke check passed."
      exit 0
    fi
  fi
  echo "Simulator tests passed but deep-link smoke verification failed." >&2
else
  echo "Simulator tests failed on $device_id." >&2
fi

xcrun simctl shutdown all || true
if [[ -d "$result_bundle" ]]; then
  xcrun xcresulttool get test-results summary --path "$result_bundle" --format json \
    > "$runner_temp/simulator-test-summary.json" 2> "$runner_temp/simulator-test-summary-error.log" || true
  if [[ -s "$runner_temp/simulator-test-summary.json" ]]; then
    python3 "$project_root/scripts/ci-report-failure.py" \
      'Simulator test result summary' "$runner_temp/simulator-test-summary.json"
  elif [[ -s "$runner_temp/simulator-test-summary-error.log" ]]; then
    python3 "$project_root/scripts/ci-report-failure.py" \
      'Simulator test result summary export failed' "$runner_temp/simulator-test-summary-error.log"
  fi
fi
python3 "$project_root/scripts/ci-report-failure.py" 'Simulator tests and deep-link smoke test failed' "$log"
exit 1
