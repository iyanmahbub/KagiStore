#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 1 ]]; then
  echo "Usage: $0 <derived-data-directory>" >&2
  exit 2
fi
project_root="$(cd "$(dirname "$0")/.." && pwd)"
derived_data="$1"
mkdir -p "$derived_data" "${RUNNER_TEMP:-/tmp}"
device_id="$(python3 - <<'PY'
import json
import subprocess
listing = json.loads(subprocess.check_output(
    ["xcrun", "simctl", "list", "devices", "available", "--json"], text=True
))
choices = []
for runtime, devices in listing.get("devices", {}).items():
    if "iOS" not in runtime:
        continue
    for device in devices:
        if device.get("isAvailable") and device.get("name", "").startswith("iPhone"):
            choices.append((runtime, device["name"], device["udid"]))
if not choices:
    raise SystemExit("No available iOS iPhone simulator runtime/device was found.")
print(sorted(choices, reverse=True)[0][2])
PY
)"

for attempt in 1 2; do
  log="${RUNNER_TEMP:-/tmp}/kagistore-simulator-${attempt}.log"
  echo "Simulator test attempt $attempt/2 on $device_id."
  if xcrun simctl boot "$device_id" 2>/dev/null || xcrun simctl list devices | grep -F "$device_id" | grep -q '(Booted)'; then
    if xcrun simctl bootstatus "$device_id" -b && \
      xcodebuild test \
        -project "$project_root/KagiStore.xcodeproj" \
        -scheme KagiStore \
        -configuration Test \
        -destination "platform=iOS Simulator,id=$device_id" \
        -derivedDataPath "$derived_data" \
        -parallel-testing-enabled YES \
        -maximum-parallel-testing-workers 2 \
        CODE_SIGNING_ALLOWED=NO ARCHS=arm64 2>&1 | tee "$log" && \
      xcrun simctl openurl "$device_id" kagistore://; then
      echo "Simulator tests and kagistore:// launch smoke check passed."
      exit 0
    fi
  else
    echo "Simulator failed to boot on attempt $attempt." | tee "$log"
  fi
  if (( attempt == 1 )); then
    echo "::warning title=Simulator retry::Resetting simulator state and DerivedData after the first failed attempt."
    xcrun simctl shutdown all || true
    xcrun simctl erase all || true
    rm -rf "$derived_data"
    mkdir -p "$derived_data"
  fi
done

echo "::error title=Simulator tests failed::Two attempts failed; inspect simulator logs and the runner image."
exit 1
