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
crash_reports="$runner_temp/kagistore-crash-reports"
mkdir -p "$crash_reports"
started_epoch="$(date +%s)"
phase="initializing simulator test runner"

capture_crash_reports() {
  python3 - "$crash_reports" "$started_epoch" "${device_id:-}" <<'PYCRASH'
import shutil
import sys
from pathlib import Path

output = Path(sys.argv[1])
started = float(sys.argv[2])
device_id = sys.argv[3]
roots = [Path.home() / "Library/Logs/DiagnosticReports"]
if device_id:
    device_root = Path.home() / "Library/Developer/CoreSimulator/Devices" / device_id / "data"
    roots.extend([
        device_root / "Library/Logs/CrashReporter",
        device_root / "Library/Logs/CrashReporter/Retired",
    ])
for root in roots:
    if not root.is_dir():
        continue
    for report in root.rglob("*.ips"):
        try:
            if report.stat().st_mtime < started:
                continue
            destination = output / report.name
            if destination.exists():
                destination = output / f"{report.parent.parent.name}-{report.name}"
            shutil.copy2(report, destination)
            print(f"Captured simulator crash report: {destination}")
        except OSError as error:
            print(f"Could not capture {report}: {error}", file=sys.stderr)
PYCRASH
}
report_test_failure() {
  local status=$?
  if ((status != 0)); then
    printf '::error title=Simulator test failure phase::%s (exit status %s)\n' "$phase" "$status"
  fi
  capture_crash_reports
  return "$status"
}
trap report_test_failure EXIT

# Prefer a booted simulator, otherwise select the newest available installed iPhone.
phase="selecting an available iPhone simulator"
device_id="$(python3 - "$runner_temp/ci-preboot-simulator-id" <<'PY'
import json
import re
import subprocess
import sys
from pathlib import Path

listing = json.loads(subprocess.check_output(
    ["xcrun", "simctl", "list", "devices", "available", "--json"], text=True
))
choices = []
preboot_id_file = Path(sys.argv[1])
if preboot_id_file.is_file():
    preboot_id = preboot_id_file.read_text(encoding="utf-8").strip()
    for devices in listing.get("devices", {}).values():
        for device in devices:
            if device.get("udid") == preboot_id and device.get("isAvailable"):
                print(preboot_id)
                raise SystemExit(0)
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
simulator_state() {
  xcrun simctl list devices available --json | python3 -c '
import json, sys
listing = json.load(sys.stdin)
for devices in listing.get("devices", {}).values():
    for device in devices:
        if device.get("udid") == sys.argv[1]:
            print(device.get("state", "Unknown"))
            raise SystemExit(0)
print("Unknown")
' "$1"
}

phase="checking selected simulator state"
state="$(simulator_state "$device_id")"
if [[ "$state" == Booted || "$state" == Booting ]]; then
  echo "Reusing simulator $device_id (state: $state)."
else
  phase="booting selected simulator"
  boot_log="$runner_temp/simulator-boot.log"
  if ! xcrun simctl boot "$device_id" > "$boot_log" 2>&1; then
    state="$(simulator_state "$device_id")"
    if [[ "$state" != Booted && "$state" != Booting ]]; then
      scripts/ci-report-failure.py 'Simulator boot failed' "$boot_log"
      exit 1
    fi
  fi
fi

phase="waiting for simulator boot completion"
if ! python3 "$project_root/scripts/ci-run-with-timeout.py" 180 "$runner_temp/simulator-bootstatus.log" \
  xcrun simctl bootstatus "$device_id" -b; then
  python3 "$project_root/scripts/ci-report-failure.py" 'Simulator boot failed' "$runner_temp/simulator-bootstatus.log"
  exit 1
fi

phase="building and running simulator test suite"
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
  phase="installing and launching built app"
  app="$(find "$derived_data/Build/Products" -type d -name KagiStore.app -print -quit 2>/dev/null || true)"
  if [[ -n "$app" ]]; then
    bundle_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Info.plist")"
    if xcrun simctl install "$device_id" "$app"; then
      launch_log="$runner_temp/simulator-launch-console.log"
      xcrun simctl launch --console-pty booted "$bundle_id" > "$launch_log" 2>&1 &
      launch_command_pid=$!
      app_pid=""
      for _ in $(seq 1 30); do
        app_pid="$(python3 - "$launch_log" <<'PYPID'
import re
import sys
from pathlib import Path
text = Path(sys.argv[1]).read_text(encoding="utf-8", errors="replace")
match = re.search(r":\s*(?:pid\s*)?(\d+)\s*$", text, re.IGNORECASE | re.MULTILINE)
print(match.group(1) if match else "")
PYPID
)"
        [[ -n "$app_pid" ]] && break
        kill -0 "$launch_command_pid" 2>/dev/null || break
        sleep 0.5
      done
      if [[ -n "$app_pid" ]]; then
        # Start the survival interval only after simctl has reported a launched PID.
        sleep 8
        if xcrun simctl spawn booted /bin/ps -p "$app_pid" -o pid= \
          | awk -v pid="$app_pid" '$1 == pid { found=1 } END { exit !found }'; then
          kill "$launch_command_pid" 2>/dev/null || true
          wait "$launch_command_pid" 2>/dev/null || true
          echo "Live simulator launch passed: $bundle_id (PID $app_pid remained alive for at least eight seconds)."
          exit 0
        fi
        kill "$launch_command_pid" 2>/dev/null || true
        wait "$launch_command_pid" 2>/dev/null || true
        echo "Launched app PID $app_pid exited before the eight-second smoke check completed." >&2
      else
        kill "$launch_command_pid" 2>/dev/null || true
        wait "$launch_command_pid" 2>/dev/null || true
        echo "simctl launch did not report an app PID." >&2
      fi
      if [[ -s "$launch_log" ]]; then
        python3 "$project_root/scripts/ci-report-failure.py" 'Simulator launch console output' "$launch_log"
      fi
    fi
  fi
  echo "Simulator tests passed but live app launch smoke verification failed." >&2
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
python3 "$project_root/scripts/ci-report-failure.py" 'Simulator tests and live launch smoke test failed' "$log"
exit 1
