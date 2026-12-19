#!/usr/bin/env bash
# Build a release IPA for KagiStore.
#
# Requires macOS with Xcode, xcodegen, and (optionally) a signing
# configuration. Produces:
#
#   build/KagiStore.ipa
#   build/manifest.plist        (OTA manifest, when --manifest-url is given)
#
# Usage:
#   ./scripts/build_ipa.sh [--configuration Release] \
#                          [--manifest-url https://example.com/manifests/app.plist]

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

CONFIGURATION="Release"
MANIFEST_URL=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --configuration) CONFIGURATION="$2"; shift 2 ;;
    --manifest-url)  MANIFEST_URL="$2"; shift 2 ;;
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
cp "$IPA" build/KagiStore.ipa
echo "==> build/KagiStore.ipa ready"

if [[ -n "$MANIFEST_URL" ]]; then
  echo "==> Writing OTA manifest"
  python3 - "$MANIFEST_URL" > build/manifest.plist <<'PY'
import plistlib, sys
url = sys.argv[1]
plistlib.dump({
    "items": [{
        "assets": [{"kind": "software-package", "url": url}],
        "metadata": {
            "bundle-identifier": "app.kagistore.ios",
            "bundle-version": "1.0.0",
            "kind": "software",
            "title": "KagiStore",
        },
    }],
}, sys.stdout.buffer, fmt=plistlib.FMT_XML)
PY
  echo "==> build/manifest.plist ready"
fi

echo "build_ipa: done"
