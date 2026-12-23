#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
scripts/check_swift_toolchain.sh
swift test --package-path KagiStoreKit

if [[ "$(uname -s)" == Darwin ]] && command -v xcodebuild >/dev/null 2>&1; then
  if command -v xcodegen >/dev/null 2>&1; then
    xcodegen generate
  elif [[ ! -d KagiStore.xcodeproj ]]; then
    echo "test: install xcodegen or provide a generated Xcode project" >&2
    exit 1
  fi
  destination="${SIMULATOR_DESTINATION:-platform=iOS Simulator,name=iPhone 16}"
  xcodebuild test \
    -project KagiStore.xcodeproj \
    -scheme KagiStore \
    -destination "$destination" \
    CODE_SIGNING_ALLOWED=NO
fi
