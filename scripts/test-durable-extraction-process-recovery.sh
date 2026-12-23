#!/usr/bin/env bash
set -euo pipefail

if ! command -v swift >/dev/null 2>&1; then
  echo "SKIP: Swift toolchain unavailable; real process-recovery harness was not run." >&2
  exit 77
fi

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
package_dir="$repo_root/KagiStoreKit"
swift build --package-path "$package_dir" --product DurableExtractionCrashHarness
bin_dir="$(swift build --package-path "$package_dir" --show-bin-path)"
harness="$bin_dir/DurableExtractionCrashHarness"
if [[ ! -x "$harness" ]]; then
  echo "ERROR: built crash harness is missing: $harness" >&2
  exit 1
fi

work="$(mktemp -d "${TMPDIR:-/tmp}/kagistore-process-recovery.XXXXXX")"
worker_pid=""
cleanup() {
  if [[ -n "$worker_pid" ]] && kill -0 "$worker_pid" 2>/dev/null; then
    kill -KILL "$worker_pid" 2>/dev/null || true
    wait "$worker_pid" 2>/dev/null || true
  fi
  rm -rf "$work"
}
trap cleanup EXIT

python3 - "$work/source.zip" <<'PY'
import sys, zipfile
with zipfile.ZipFile(sys.argv[1], "w", compression=zipfile.ZIP_STORED) as archive:
    archive.writestr("Payload/Demo.app/a", b"member-a")
    archive.writestr("Payload/Demo.app/b", b"member-b")
PY

store="$work/sessions"
marker="$work/member-checkpointed"
"$harness" start "$store" "$work/source.zip" "$marker" >"$work/worker.log" 2>&1 &
worker_pid=$!

ready=0
for _ in $(seq 1 300); do
  if [[ -f "$marker" && -f "$marker.session-id" ]]; then
    ready=1
    break
  fi
  if ! kill -0 "$worker_pid" 2>/dev/null; then
    cat "$work/worker.log" >&2
    echo "ERROR: extraction worker exited before checkpoint marker." >&2
    exit 1
  fi
  sleep 0.1
done
if [[ "$ready" != 1 ]]; then
  cat "$work/worker.log" >&2
  echo "ERROR: timed out waiting for a verified-member checkpoint." >&2
  exit 1
fi

session_id="$(cat "$marker.session-id")"
kill -KILL "$worker_pid"
set +e
wait "$worker_pid" 2>/dev/null
worker_status=$?
set -e
worker_pid=""
if [[ "$worker_status" == 0 ]]; then
  echo "ERROR: worker exited normally; process termination was not demonstrated." >&2
  exit 1
fi

"$harness" recover "$store" "$session_id" "$work/recovered-copy"
printf 'REAL_PROCESS_TERMINATION_RECOVERY_PASSED (worker exit=%s)\n' "$worker_status"
