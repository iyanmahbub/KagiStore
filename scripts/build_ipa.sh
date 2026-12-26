#!/usr/bin/env bash
# Build a release IPA for KagiStore.
#
# Requires macOS with Xcode, xcodegen, and (optionally) a signing
# configuration. Produces:
#
#   build/<ipa_filename>
#   build/manifest.plist        (OTA manifest, when --manifest-url is given)
#
# Usage:
#   ./scripts/build_ipa.sh [--configuration Release] \
#                          [--version 1.0.0] [--build 1] \
#                          [--package-url https://example.com/KagiStore.ipa] \
#                          [--manifest-url https://example.com/manifests/app.plist]
#
# The OTA manifest names --package-url as its software-package asset; iOS
# downloads the IPA from that URL. --manifest-url is only the OTA manifest's own
# location, kept for reference in the build log.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

CONFIGURATION="Release"
MANIFEST_URL=""
PACKAGE_URL=""
VERSION="1.0.0"
BUILD_NUMBER="1"
BRANDING_VALUES="$(python3 -c 'import json; from pathlib import Path; print(json.dumps(json.loads(Path("config/branding.json").read_text(encoding="utf-8"))))')"
APP_DISPLAY_NAME="$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["display_name"])' "$BRANDING_VALUES")"
APP_BUNDLE_ID="$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["bundle_identifier"])' "$BRANDING_VALUES")"
IPA_FILENAME="$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["ipa_filename"])' "$BRANDING_VALUES")"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --configuration) CONFIGURATION="$2"; shift 2 ;;
    --manifest-url)  MANIFEST_URL="$2"; shift 2 ;;
    --package-url)   PACKAGE_URL="$2"; shift 2 ;;
    --version)       VERSION="$2"; shift 2 ;;
    --build)         BUILD_NUMBER="$2"; shift 2 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

if ! command -v xcodebuild >/dev/null 2>&1; then
  echo "build_ipa: xcodebuild not found — this script needs macOS with Xcode." >&2
  exit 1
fi

if ! command -v xcodegen >/dev/null 2>&1; then
  echo "build_ipa: xcodegen not found (brew install xcodegen)." >&2
  exit 1
fi

echo "==> Generating Xcode project"
xcodegen generate

ARCHIVE="build/KagiStore.xcarchive"
EXPORT_DIR="build/export"
rm -rf "$ARCHIVE" "$EXPORT_DIR"
mkdir -p build

echo "==> Archiving ($CONFIGURATION)"
xcodebuild archive \
  -project KagiStore.xcodeproj \
  -scheme KagiStore \
  -configuration "$CONFIGURATION" \
  -archivePath "$ARCHIVE" \
  -destination 'generic/platform=iOS' \
  SKIP_INSTALL=NO \
  BUILD_LIBRARY_FOR_DISTRIBUTION=YES \
  | xcbeautify 2>/dev/null || true

if [[ ! -d "$ARCHIVE" ]]; then
  echo "build_ipa: archive was not produced" >&2
  exit 1
fi

echo "==> Exporting IPA"
cat > build/ExportOptions.plist <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>development</string>
  <key>signingStyle</key><string>automatic</string>
</dict>
</plist>
PLIST

xcodebuild -exportArchive \
  -archivePath "$ARCHIVE" \
  -exportOptionsPlist build/ExportOptions.plist \
  -exportPath "$EXPORT_DIR"

IPA="$(find "$EXPORT_DIR" -name '*.ipa' | head -n 1)"
if [[ -z "$IPA" ]]; then
  echo "build_ipa: no IPA produced by the export step" >&2
  exit 1
fi
cp "$IPA" "build/$IPA_FILENAME"
echo "==> build/$IPA_FILENAME ready"

if [[ -n "$MANIFEST_URL" && -z "$PACKAGE_URL" ]]; then
  echo "build_ipa: --manifest-url needs --package-url (the IPA the manifest points at)." >&2
  exit 2
fi

if [[ -n "$PACKAGE_URL" ]]; then
  echo "==> Writing OTA manifest"
  python3 scripts/ota_manifest.py \
    --package-url "$PACKAGE_URL" \
    --bundle-identifier "$APP_BUNDLE_ID" \
    --title "$APP_DISPLAY_NAME" \
    --version "$VERSION" \
    --build "$BUILD_NUMBER" \
    -o build/manifest.plist
  echo "==> build/manifest.plist points at $PACKAGE_URL"
fi

echo "build_ipa: done"
