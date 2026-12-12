#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 2 ]]; then
  echo "Usage: $0 <derived-data-directory> <build-configuration>" >&2
  exit 2
fi
project_root="$(cd "$(dirname "$0")/.." && pwd)"
derived_data="$1"
if [[ "$derived_data" != /* ]]; then
  derived_data="$project_root/$derived_data"
fi
configuration="$2"
runner_temp="${RUNNER_TEMP:-/tmp}"
crash_reports="$runner_temp/preipa-launch-crash-reports"
launch_console="$runner_temp/preipa-launch-console.log"
process_check_log="$runner_temp/preipa-process-check.log"
build_log="$runner_temp/preipa-simulator-build.log"
mkdir -p "$derived_data" "$runner_temp" "$crash_reports"
started_epoch="$(date +%s)"
device_id=""
launch_command_pid=""
crashes_captured=false
failure_reported=false

capture_crashes() {
  python3 - "$crash_reports" "$started_epoch" "$device_id" <<'PYCRASH'
import shutil
import sys
from pathlib import Path

output = Path(sys.argv[1])
started = float(sys.argv[2])
device_id = sys.argv[3]
roots = [Path.home() / "Library/Logs/DiagnosticReports"]
if device_id:
    device_data = Path.home() / "Library/Developer/CoreSimulator/Devices" / device_id / "data"
    roots.extend((device_data / "Library/Logs/CrashReporter", device_data / "Library/Logs/CrashReporter/Retired"))
for root in roots:
    if not root.is_dir():
        continue
    for source in root.rglob("*.ips"):
        try:
            if source.stat().st_mtime < started:
                continue
            destination = output / source.name
            if destination.exists():
                destination = output / f"{source.parent.parent.name}-{source.name}"
            shutil.copy2(source, destination)
            print(f"Captured crash report: {destination}")
        except OSError as error:
            print(f"Unable to copy crash report {source}: {error}", file=sys.stderr)
PYCRASH
  crashes_captured=true
}

stop_console() {
  if [[ -n "$launch_command_pid" ]]; then
    kill "$launch_command_pid" 2>/dev/null || true
    wait "$launch_command_pid" 2>/dev/null || true
    launch_command_pid=""
  fi
}

fail_with_diagnostics() {
  local reason="$1"
  stop_console
  capture_crashes
  if [[ -n "$device_id" ]]; then
    xcrun simctl spawn "$device_id" log show --last 1m --style compact \
      --predicate 'process CONTAINS[c] "KagiStore" OR process == "SpringBoard" OR process == "amfid" OR process == "installd" OR process == "runningboardd" OR process == "launchd"' \
      > "$runner_temp/preipa-simulator-unified.log" 2>&1 || true
  fi
  if ! compgen -G "$crash_reports/*.ips" > /dev/null; then
    # Simulator diagnostics may land shortly after SpringBoard has reported the exit.
    sleep 2
    crashes_captured=false
    capture_crashes
  fi
  echo "::error title=Pre-IPA launch smoke failed::$reason"
  for report in "$crash_reports"/*.ips; do
    [[ -f "$report" ]] || continue
    python3 "$project_root/scripts/ci-report-failure.py" 'Pre-IPA simulator crash report' "$report"
  done
  if [[ -s "$launch_console" ]]; then
    python3 "$project_root/scripts/ci-report-failure.py" 'Pre-IPA simulator console' "$launch_console"
  fi
  if [[ -s "$process_check_log" ]]; then
    python3 "$project_root/scripts/ci-report-failure.py" 'Pre-IPA simulator process checks' "$process_check_log"
  fi
  if [[ -s "$runner_temp/preipa-codesign.log" ]]; then
    python3 "$project_root/scripts/ci-report-failure.py" 'Pre-IPA simulator app signature' "$runner_temp/preipa-codesign.log"
  fi
  if [[ -s "$runner_temp/preipa-simulator-unified.log" ]]; then
    python3 "$project_root/scripts/ci-report-failure.py" 'Pre-IPA simulator system log' "$runner_temp/preipa-simulator-unified.log"
  fi
  if [[ -s "$build_log" ]]; then
    python3 "$project_root/scripts/ci-report-failure.py" 'Pre-IPA simulator build' "$build_log"
  fi
  failure_reported=true
  exit 1
}

on_exit() {
  local exit_status=$?
  if (( exit_status != 0 )); then
    stop_console
    capture_crashes
    if [[ "$failure_reported" != true ]]; then
      echo "::error title=Pre-IPA launch smoke failed::Unexpected smoke-script failure (exit $exit_status)."
      for report in "$crash_reports"/*.ips; do
        [[ -f "$report" ]] || continue
        python3 "$project_root/scripts/ci-report-failure.py" 'Pre-IPA simulator crash report' "$report" || true
      done
      [[ ! -s "$launch_console" ]] || python3 "$project_root/scripts/ci-report-failure.py" 'Pre-IPA simulator console' "$launch_console" || true
      [[ ! -s "$build_log" ]] || python3 "$project_root/scripts/ci-report-failure.py" 'Pre-IPA simulator build' "$build_log" || true
    fi
  fi
  return "$exit_status"
}
trap on_exit EXIT

# Choose the newest available iPhone, preferring an already-booted device.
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
            choices.append((device.get("state") == "Booted", version, device["name"], device["udid"]))
if not choices:
    raise SystemExit("No available iPhone simulator found for pre-IPA launch smoke check.")
choices.sort(key=lambda entry: (entry[0], entry[1], entry[2]), reverse=True)
print(choices[0][3])
PY
)"

preboot_device_id_file="$runner_temp/ci-preboot-simulator-id"
if [[ -s "$preboot_device_id_file" ]]; then
  preboot_device_id="$(tr -d '\r\n' < "$preboot_device_id_file")"
  if xcrun simctl list devices available --json | python3 -c '
import json, sys
listing = json.load(sys.stdin)
print(any(device.get("udid") == sys.argv[1] and device.get("isAvailable")
          for devices in listing.get("devices", {}).values() for device in devices))
' "$preboot_device_id" | grep -q true; then
    device_id="$preboot_device_id"
  fi
fi

echo "Building/reusing the arm64 simulator app for pre-IPA launch check on $device_id."
if ! xcodebuild build \
  -project "$project_root/KagiStore.xcodeproj" \
  -scheme KagiStore \
  -configuration "$configuration" \
  -destination "platform=iOS Simulator,id=$device_id" \
  -derivedDataPath "$derived_data" \
  -jobs 2 \
  -parallelizeTargets \
  COMPILER_INDEX_STORE_ENABLE=NO \
  ONLY_ACTIVE_ARCH=YES \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGNING_IDENTITY='' ARCHS=arm64 \
  > "$build_log" 2>&1; then
  fail_with_diagnostics "Could not build the simulator app required for the launch check."
fi

app="$(python3 - "$derived_data/Build/Products" <<'PYAPP'
import sys
from pathlib import Path
products = Path(sys.argv[1])
for candidate in products.rglob("KagiStore.app"):
    if candidate.is_dir() and "iphonesimulator" in str(candidate).lower():
        print(candidate)
        break
PYAPP
)"
if [[ -z "$app" ]]; then
  fail_with_diagnostics "xcodebuild succeeded but no iOS Simulator KagiStore.app was found in DerivedData."
fi
simulator_entitlements="$runner_temp/preipa-simulator-entitlements.plist"
python3 - "$simulator_entitlements" <<'PYENTITLEMENTS'
import plistlib
import sys
from pathlib import Path

# The smoke test needs no capabilities. In particular, omit device-only signing
# entitlements and provisioning metadata that can invalidate a simulator launch.
Path(sys.argv[1]).write_bytes(plistlib.dumps({}, fmt=plistlib.FMT_XML, sort_keys=True))
PYENTITLEMENTS

# Build unsigned above, then clear any signatures/provisioning data restored from
# DerivedData before applying one clean ad-hoc simulator signature.
while IFS= read -r -d '' code_bundle; do
  /usr/bin/codesign --remove-signature "$code_bundle" >> "$runner_temp/preipa-codesign.log" 2>&1 || true
done < <(find "$app" -type d \
  \( -name '*.app' -o -name '*.appex' -o -name '*.framework' -o -name '*.xpc' \) -print0)
find "$app" -type d -name _CodeSignature -prune -exec rm -rf {} +
find "$app" -type f -name embedded.mobileprovision -delete
if ! /usr/bin/codesign --force --deep --sign - \
  --entitlements "$simulator_entitlements" --timestamp=none "$app" \
  >> "$runner_temp/preipa-codesign.log" 2>&1; then
  fail_with_diagnostics "Could not apply an ad-hoc signature to the simulator-only app."
fi
if ! /usr/bin/codesign --verify --deep --strict "$app" >> "$runner_temp/preipa-codesign.log" 2>&1; then
  fail_with_diagnostics "The simulator-only app signature did not verify."
fi
bundle_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Info.plist")"

# Use one booted simulator so `simctl launch ... booted` is deterministic.
if ! xcrun simctl boot "$device_id" 2> "$runner_temp/preipa-simulator-boot.log"; then
  if ! xcrun simctl list devices available --json | python3 -c '
import json, sys
listing = json.load(sys.stdin)
print(any(device.get("udid") == sys.argv[1] and device.get("state") in {"Booted", "Booting"}
          for devices in listing.get("devices", {}).values() for device in devices))
' "$device_id" | grep -q true; then
    fail_with_diagnostics "Could not boot simulator $device_id."
  fi
fi
if ! xcrun simctl bootstatus "$device_id" -b > "$runner_temp/preipa-simulator-bootstatus.log" 2>&1; then
  fail_with_diagnostics "Simulator did not finish booting."
fi

if ! xcrun simctl install "$device_id" "$app"; then
  fail_with_diagnostics "Could not install the built app on simulator $device_id."
fi
xcrun simctl launch --console-pty booted "$bundle_id" > "$launch_console" 2>&1 &
launch_command_pid=$!
app_pid=""
for _ in $(seq 1 30); do
  app_pid="$(python3 - "$launch_console" "$bundle_id" <<'PYPID'
import re
import sys
from pathlib import Path
content = Path(sys.argv[1]).read_text(encoding="utf-8", errors="replace")
bundle_id = re.escape(sys.argv[2])
match = re.search(rf"^{bundle_id}:\s*(?:pid\s*)?(\d+)\s*$", content, re.IGNORECASE | re.MULTILINE)
print(match.group(1) if match else "")
PYPID
)"
  [[ -n "$app_pid" ]] && break
  if ! kill -0 "$launch_command_pid" 2>/dev/null; then
    break
  fi
  sleep 0.5
done
if [[ -z "$app_pid" ]]; then
  fail_with_diagnostics "simctl launch did not return an application PID."
fi

process_is_alive() {
  local host_processes simulator_processes
  host_processes="$(/bin/ps -p "$app_pid" -o pid= 2>&1 || true)"
  simulator_processes="$(xcrun simctl spawn booted /bin/ps -p "$app_pid" -o pid= 2>&1 || true)"
  printf 'Host process table:\n%s\nSimulator process table:\n%s\n' \
    "$host_processes" "$simulator_processes" >> "$process_check_log"
  if awk -v pid="$app_pid" '$1 == pid { found=1 } END { exit !found }' <<< "$host_processes"; then
    return 0
  fi
  awk -v pid="$app_pid" '$1 == pid { found=1 } END { exit !found }' <<< "$simulator_processes"
}

# Check once per second so a force-close is reported immediately rather than after the full interval.
for second in $(seq 1 5); do
  sleep 1
  if ! process_is_alive; then
    fail_with_diagnostics "KagiStore PID $app_pid exited after ${second}s (required: 5s)."
  fi
done
if ! xcrun simctl terminate booted "$bundle_id" >> "$process_check_log" 2>&1; then
  fail_with_diagnostics "KagiStore PID $app_pid survived five seconds but could not be terminated cleanly."
fi
stop_console
capture_crashes
echo "Pre-IPA live simulator launch passed: $bundle_id (PID $app_pid survived five seconds and was terminated)."
