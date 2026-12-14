#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 1 ]]; then
  echo "Usage: $0 <simulator-id-output-file>" >&2
  exit 2
fi

output_file="$1"
runner_temp="${RUNNER_TEMP:-/tmp}"
mkdir -p "$(dirname "$output_file")" "$runner_temp"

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
    match = re.search(r"iOS[- ](\d+)[.-](\d+)(?:[.-](\d+))?", runtime)
    version = tuple(int(value or 0) for value in match.groups()) if match else (0, 0, 0)
    for device in devices:
        if device.get("isAvailable") and device.get("name", "").startswith("iPhone"):
            booted = device.get("state") in {"Booted", "Booting"}
            choices.append((version, booted, device["name"], device["udid"]))
if not choices:
    raise SystemExit("No available iPhone simulator found for background pre-boot.")
# Runtime version outranks boot state, ensuring the newest installed iOS SDK is selected.
choices.sort(key=lambda entry: (entry[0], entry[1], entry[2]), reverse=True)
print(choices[0][3])
PY
)"
printf '%s\n' "$device_id" > "$output_file"

state="$(xcrun simctl list devices available --json | python3 -c '
import json, sys
listing = json.load(sys.stdin)
for devices in listing.get("devices", {}).values():
    for device in devices:
        if device.get("udid") == sys.argv[1]:
            print(device.get("state", "Unknown"))
            raise SystemExit(0)
print("Unknown")
' "$device_id")"
if [[ "$state" == Booted || "$state" == Booting ]]; then
  echo "Reusing iPhone simulator $device_id (state: $state)."
else
  log="$runner_temp/simulator-preboot.log"
  nohup xcrun simctl boot "$device_id" > "$log" 2>&1 </dev/null &
  echo "Started background iPhone simulator boot for $device_id (log: $log)."
fi
