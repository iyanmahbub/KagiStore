#!/usr/bin/env bash
# Build a release IPA for KagiStore.
#
# Requires macOS with Xcode, xcodegen and a signing identity. Produces:
#
#   build/<ipa_filename>
#   build/manifest.plist        (OTA manifest, when --package-url is given)
#   build/xcodebuild-archive.log, build/xcodebuild-export.log
#
# Usage:
#   ./scripts/build_ipa.sh [--configuration Release] \
#                          [--export-method development|ad-hoc|app-store|app-store-connect|enterprise] \
#                          [--team-id ABCDE12345] [--profile-specifier NAME] \
#                          [--keychain PATH] \
#                          [--version 1.0.0] [--build 1] \
#                          [--package-url https://example.com/KagiStore.ipa] \
#                          [--manifest-url https://example.com/manifest.plist]
#
# The OTA manifest names --package-url as its software-package asset; iOS
# downloads the IPA from that URL. --manifest-url is only the OTA manifest's own
# location, kept for reference in the build log.
#
# Failures are terminal. A failing archive or export stops the script with the
# xcodebuild status and the end of its log, and an exported package whose
# signature does not belong to --team-id is deleted rather than published.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

CONFIGURATION="Release"
MANIFEST_URL=""
PACKAGE_URL=""
VERSION="1.0.0"
BUILD_NUMBER="1"
EXPORT_METHOD="development"
TEAM_ID=""
PROFILE_SPECIFIER=""
KEYCHAIN_PATH=""

# Methods Xcode accepts across versions; passed through unchanged.
SUPPORTED_EXPORT_METHODS="development ad-hoc app-store app-store-connect enterprise release-testing debugging"

fail() {
  echo "build_ipa: $*" >&2
  exit 1
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --configuration) CONFIGURATION="$2"; shift 2 ;;
    --manifest-url)  MANIFEST_URL="$2"; shift 2 ;;
    --package-url)   PACKAGE_URL="$2"; shift 2 ;;
    --version)       VERSION="$2"; shift 2 ;;
    --build)         BUILD_NUMBER="$2"; shift 2 ;;
    --export-method) EXPORT_METHOD="$2"; shift 2 ;;
    --team-id)       TEAM_ID="$2"; shift 2 ;;
    --profile-specifier) PROFILE_SPECIFIER="$2"; shift 2 ;;
    --keychain)      KEYCHAIN_PATH="$2"; shift 2 ;;
    -h|--help) sed -n '2,26p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "build_ipa: unknown argument: $1" >&2; exit 2 ;;
  esac
done

case " $SUPPORTED_EXPORT_METHODS " in
  *" $EXPORT_METHOD "*) ;;
  *) fail "unsupported --export-method '$EXPORT_METHOD' (expected one of: $SUPPORTED_EXPORT_METHODS)." ;;
esac

[[ -n "$VERSION" ]] || fail "--version must not be empty."
[[ -n "$BUILD_NUMBER" ]] || fail "--build must not be empty."
if [[ -n "$MANIFEST_URL" && -z "$PACKAGE_URL" ]]; then
  fail "--manifest-url needs --package-url (the IPA the manifest points at)."
fi

if ! command -v xcodebuild >/dev/null 2>&1; then
  echo "build_ipa: xcodebuild not found — this script needs macOS with Xcode." >&2
  exit 1
fi

if ! command -v xcodegen >/dev/null 2>&1; then
  echo "build_ipa: xcodegen not found (brew install xcodegen)." >&2
  exit 1
fi

APP_DISPLAY_NAME="$(python3 -c 'import json; print(json.load(open("config/branding.json"))["display_name"])')"
APP_BUNDLE_ID="$(python3 -c 'import json; print(json.load(open("config/branding.json"))["bundle_identifier"])')"
IPA_FILENAME="$(python3 -c 'import json; print(json.load(open("config/branding.json"))["ipa_filename"])')"

ARCHIVE="build/KagiStore.xcarchive"
EXPORT_DIR="build/export"
ARCHIVE_LOG="build/xcodebuild-archive.log"
EXPORT_LOG="build/xcodebuild-export.log"

mkdir -p build
rm -rf "$ARCHIVE" "$EXPORT_DIR"

echo "==> Generating Xcode project"
xcodegen generate || fail "xcodegen could not generate the project."

# Signing settings are only passed when the caller knows them, so a local build
# with automatic signing keeps working.
SIGNING_ARGUMENTS=()
if [[ -n "$TEAM_ID" ]]; then
  SIGNING_ARGUMENTS+=("DEVELOPMENT_TEAM=$TEAM_ID")
fi
if [[ -n "$PROFILE_SPECIFIER" ]]; then
  SIGNING_ARGUMENTS+=(
    "PROVISIONING_PROFILE_SPECIFIER=$PROFILE_SPECIFIER"
    CODE_SIGN_STYLE=Manual
  )
fi
# With more than one keychain in the search list, codesign may pick an identity
# the caller did not mean; naming the keychain removes the choice.
if [[ -n "$KEYCHAIN_PATH" ]]; then
  SIGNING_ARGUMENTS+=("OTHER_CODE_SIGN_FLAGS=--keychain $KEYCHAIN_PATH")
fi

# `set -o pipefail` plus the exit status of xcodebuild itself: a pretty-printer
# must never turn a failed build into a successful script. The full log is kept
# so the failure that matters can be printed.
run_xcodebuild() {
  local log="$1" status=0
  shift
  # Callers disable errexit around this call; the exit status is returned so the
  # caller can report it. Re-enabling errexit inside the function would exit on
  # the `return` itself and lose the reason.
  if command -v xcbeautify >/dev/null 2>&1; then
    xcodebuild "$@" 2>&1 | tee "$log" | xcbeautify
    status=${PIPESTATUS[0]}
  else
    xcodebuild "$@" 2>&1 | tee "$log"
    status=${PIPESTATUS[0]}
  fi
  return "$status"
}

report_failure() {
  local stage="$1" status="$2" log="$3"
  echo "build_ipa: $stage failed with status $status. Nothing was published." >&2
  if [[ -f "$log" ]]; then
    echo "build_ipa: last lines of $log" >&2
    # Diagnostics must not change the exit status this function ends with, so errexit is
    # suspended once here instead of every command being suffixed with `|| true`.
    set +e
    tail -n 40 "$log" >&2
    local errors
    errors="$(grep -E "error:|error " "$log" | head -n 20)"
    if [[ -n "$errors" ]]; then
      echo "build_ipa: errors reported by xcodebuild" >&2
      printf '%s\n' "$errors" >&2
    fi
  fi
  exit 1
}

echo "==> Archiving ($CONFIGURATION, method $EXPORT_METHOD)"
# errexit stays on for the whole run: the status is captured explicitly so a failed
# archive is reported and stops the script, and nothing swallows it.
ARCHIVE_STATUS=0
run_xcodebuild "$ARCHIVE_LOG" archive \
  -project KagiStore.xcodeproj \
  -scheme KagiStore \
  -configuration "$CONFIGURATION" \
  -archivePath "$ARCHIVE" \
  -destination 'generic/platform=iOS' \
  -allowProvisioningUpdates \
  SKIP_INSTALL=NO \
  BUILD_LIBRARY_FOR_DISTRIBUTION=YES \
  "${SIGNING_ARGUMENTS[@]}" || ARCHIVE_STATUS=$?
if [[ "$ARCHIVE_STATUS" -ne 0 ]]; then
  report_failure "archive" "$ARCHIVE_STATUS" "$ARCHIVE_LOG"
fi

if [[ ! -d "$ARCHIVE" ]]; then
  report_failure "archive" 1 "$ARCHIVE_LOG"
fi

echo "==> Exporting IPA"
cat > build/ExportOptions.plist <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>$EXPORT_METHOD</string>
  <key>signingStyle</key><string>automatic</string>
  <key>manageAppVersionAndBuildNumber</key><false/>
</dict>
</plist>
PLIST
if [[ -n "$TEAM_ID" ]]; then
  python3 - "$TEAM_ID" <<'PY'
import plistlib
import sys

path = "build/ExportOptions.plist"
with open(path, "rb") as handle:
    options = plistlib.load(handle)
options["teamID"] = sys.argv[1]
with open(path, "wb") as handle:
    plistlib.dump(options, handle, fmt=plistlib.FMT_XML, sort_keys=True)
PY
fi

EXPORT_STATUS=0
run_xcodebuild "$EXPORT_LOG" -exportArchive \
  -archivePath "$ARCHIVE" \
  -exportOptionsPlist build/ExportOptions.plist \
  -exportPath "$EXPORT_DIR" \
  -allowProvisioningUpdates || EXPORT_STATUS=$?
if [[ "$EXPORT_STATUS" -ne 0 ]]; then
  report_failure "export" "$EXPORT_STATUS" "$EXPORT_LOG"
fi

IPA="$(find "$EXPORT_DIR" -name '*.ipa' -type f | head -n 1)"
if [[ -z "$IPA" ]]; then
  report_failure "export" 1 "$EXPORT_LOG"
fi
if [[ ! -s "$IPA" ]]; then
  fail "the exported package is empty: $IPA"
fi

cp "$IPA" "build/$IPA_FILENAME"

# An exported package that does not carry the identity it was asked for is not
# this project's artifact. Refuse it here rather than publish it.
if command -v codesign >/dev/null 2>&1; then
  echo "==> Verifying the package signature"
  SIGNATURE_INFO=""
  if ! SIGNATURE_INFO="$(codesign -dvvv "build/$IPA_FILENAME" 2>&1)"; then
    # codesign exits non-zero when it cannot describe a package. The empty capture fails
    # the check below, so an unreadable signature still stops the script.
    SIGNATURE_INFO=""
  fi
  if [[ -z "$SIGNATURE_INFO" ]] || ! grep -qi "Authority=" <<<"$SIGNATURE_INFO"; then
    rm -f "build/$IPA_FILENAME"
    fail "the exported package is not signed. Nothing was published."
  fi
  if [[ -n "$TEAM_ID" ]] && ! grep -q "TeamIdentifier=$TEAM_ID" <<<"$SIGNATURE_INFO"; then
    rm -f "build/$IPA_FILENAME"
    fail "the exported package is not signed by team $TEAM_ID. Nothing was published."
  fi
  printf '%s\n' "$SIGNATURE_INFO" | grep -E "Authority=|TeamIdentifier=" | sed 's/^/   /'
else
  rm -f "build/$IPA_FILENAME"
  fail "codesign is unavailable, so the package signature cannot be verified. Nothing was published."
fi

echo "==> build/$IPA_FILENAME ready"

if [[ -n "$PACKAGE_URL" ]]; then
  echo "==> Writing OTA manifest"
  python3 scripts/ota_manifest.py \
    --package-url "$PACKAGE_URL" \
    --bundle-identifier "$APP_BUNDLE_ID" \
    --title "$APP_DISPLAY_NAME" \
    --version "$VERSION" \
    --build "$BUILD_NUMBER" \
    -o build/manifest.plist || fail "the OTA manifest could not be written."
  echo "==> build/manifest.plist points at $PACKAGE_URL"
fi

if [[ -n "$MANIFEST_URL" ]]; then
  echo "==> OTA manifest will be served at $MANIFEST_URL"
fi

echo "build_ipa: done"
