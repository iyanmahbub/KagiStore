#!/usr/bin/env bash
# Verify the signed IPA and the Ad Hoc profile that authorizes its devices.
set -euo pipefail
IPA="${1:?usage: verify_adhoc_ipa.sh path/to/KagiStore.ipa expected.bundle.id}"
EXPECTED_BUNDLE_ID="${2:?usage: verify_adhoc_ipa.sh path/to/KagiStore.ipa expected.bundle.id}"
[[ -f "$IPA" ]] || { echo "verify_adhoc_ipa: no IPA at $IPA" >&2; exit 1; }
command -v codesign >/dev/null
command -v security >/dev/null
command -v unzip >/dev/null
TMP="$(mktemp -d "${TMPDIR:-/tmp}/kagistore-ipa.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT
unzip -q "$IPA" -d "$TMP"
shopt -s nullglob
APPS=( "$TMP"/Payload/*.app )
[[ ${#APPS[@]} -eq 1 ]] || { echo "verify_adhoc_ipa: expected exactly one Payload/*.app" >&2; exit 1; }
APP="${APPS[0]}"
codesign --verify --deep --strict --verbose=2 "$APP"
SIGNATURE="$(codesign -dv --verbose=4 "$APP" 2>&1)"
grep -q '^Authority=Apple Distribution:' <<< "$SIGNATURE" || {
  echo "verify_adhoc_ipa: not signed by an Apple Distribution identity" >&2; exit 1;
}
TEAM_ID="$(sed -n 's/^TeamIdentifier=//p' <<< "$SIGNATURE" | head -n 1)"
[[ -n "$TEAM_ID" && "$TEAM_ID" != "not set" ]] || { echo "verify_adhoc_ipa: no signing team" >&2; exit 1; }
PROFILE="$APP/embedded.mobileprovision"
[[ -f "$PROFILE" ]] || { echo "verify_adhoc_ipa: embedded profile missing" >&2; exit 1; }
DECODED="$TMP/profile.plist"
security cms -D -i "$PROFILE" -o "$DECODED"
(cd "$TMP" && codesign -d --extract-certificates "$APP" >/dev/null 2>&1)
[[ -s "$TMP/codesign0" ]] || { echo "verify_adhoc_ipa: signing certificate extraction failed" >&2; exit 1; }
python3 - "$APP/Info.plist" "$DECODED" "$TMP/codesign0" "$TEAM_ID" "$EXPECTED_BUNDLE_ID" <<'PY'
import datetime, plistlib, sys
from pathlib import Path
info_path, profile_path, leaf_path, team, expected_bundle = sys.argv[1:]
with open(info_path, "rb") as handle: info = plistlib.load(handle)
with open(profile_path, "rb") as handle: profile = plistlib.load(handle)
bundle = info.get("CFBundleIdentifier")
if bundle != expected_bundle: raise SystemExit(f"wrong app bundle: {bundle!r}")
if team not in (profile.get("TeamIdentifier") or []): raise SystemExit("profile team does not match signing identity")
entitlements = profile.get("Entitlements") or {}
app_id = str(entitlements.get("application-identifier") or "")
prefixes = profile.get("ApplicationIdentifierPrefix") or []
if not any(app_id == f"{prefix}.{bundle}" for prefix in prefixes): raise SystemExit("profile does not authorize app bundle")
if entitlements.get("get-task-allow") is not False: raise SystemExit("profile is not an Ad Hoc distribution profile")
if profile.get("ProvisionsAllDevices") is True or not profile.get("ProvisionedDevices"): raise SystemExit("profile is not device-scoped")
if Path(leaf_path).read_bytes() not in (profile.get("DeveloperCertificates") or []): raise SystemExit("signing certificate is not authorized by profile")
expiry = profile.get("ExpirationDate")
if not isinstance(expiry, datetime.datetime): raise SystemExit("profile expiry is missing")
now = datetime.datetime.now(datetime.timezone.utc)
if expiry.tzinfo is None: now = now.replace(tzinfo=None)
if expiry <= now: raise SystemExit("profile has expired")
print(f"verified Ad Hoc IPA: {bundle}, team {team}, {len(profile['ProvisionedDevices'])} device(s)")
PY
