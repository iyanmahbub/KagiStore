#!/usr/bin/env bash
# Prepare the release signing identity inside a temporary keychain, install the
# provisioning profile, and prove both are usable before any build runs.
#
# A signed archive needs three things the runner does not have by default: the
# certificate in a keychain codesign can read without a prompt, the private key
# unlocked for that use, and the provisioning profile in the location Xcode's
# exporter reads. Missing any one of them turns into an opaque xcodebuild error
# minutes later, so this script fails first, with the reason.
#
# Usage:
#   scripts/ci_signing_setup.sh [--keychain PATH] [--profile-directory DIR]
#
# Environment (all required unless noted):
#   APPLE_TEAM_ID              team the identity belongs to
#   APPLE_CERT_P12_BASE64      base64 of the signing certificate and key (.p12)
#   APPLE_CERT_PASSWORD        password for that .p12
#   APPLE_PROFILE_BASE64       base64 of the .mobileprovision
#   APPLE_KEYCHAIN_PASSWORD    password for the temporary keychain (optional;
#                              a random one is generated when unset)
#   GITHUB_ENV                 when set, derived values are exported to later steps
#
# The keychain is deleted on exit unless --keep-keychain is passed; CI keeps it
# for the build and export steps and deletes it in a final cleanup step. The
# profile is left in place for the same reason, and removed by that cleanup step.
#
# Nothing secret is printed: values are length-checked and hashed, never echoed.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

KEYCHAIN_PATH=""
PROFILE_DIRECTORY="${HOME}/Library/MobileDevice/Provisioning Profiles"
REMOVE_PROFILE_ON_EXIT="no"
DRY_RUN="no"
KEEP_KEYCHAIN="no"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --keychain) KEYCHAIN_PATH="$2"; shift 2 ;;
    --profile-directory) PROFILE_DIRECTORY="$2"; shift 2 ;;
    --remove-profile-on-exit) REMOVE_PROFILE_ON_EXIT="yes"; shift ;;
    --dry-run) DRY_RUN="yes"; shift ;;
    --keep-keychain) KEEP_KEYCHAIN="yes"; shift ;;
    -h|--help) sed -n '2,30p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "ci_signing_setup: unknown argument: $1" >&2; exit 2 ;;
  esac
done

fail() {
  echo "ci_signing_setup: $*" >&2
  exit 1
}

require_command() {
  command -v "$1" >/dev/null 2>&1 || fail "$1 is required on this runner (macOS only)."
}

require_value() {
  local name="$1"
  local value="${!name:-}"
  [[ -n "$value" ]] || fail "$name is not set. See docs/installation/release-workflow.md."
}

# ---------------------------------------------------------------- environment

# Test hook: the keychain and codesign steps are macOS-only, but the validation,
# decoding and profile parsing are not, so the suite can exercise them on Linux
# without ever reaching a security command that would matter.
if [[ "${KAGISTORE_SIGNING_TEST_MODE:-}" == "1" ]]; then
  :
elif [[ "$(uname -s)" != "Darwin" ]]; then
  fail "signing setup needs macOS; this is $(uname -s)."
fi
require_command security
require_command codesign
require_command python3

require_value APPLE_TEAM_ID
require_value APPLE_CERT_P12_BASE64
require_value APPLE_CERT_PASSWORD
require_value APPLE_PROFILE_BASE64

TEAM_ID="${APPLE_TEAM_ID}"
KEYCHAIN_PASSWORD="${APPLE_KEYCHAIN_PASSWORD:-}"
if [[ -z "$KEYCHAIN_PASSWORD" ]]; then
  KEYCHAIN_PASSWORD="$(python3 -c 'import secrets; print(secrets.token_urlsafe(32))')"
fi

WORK_DIRECTORY="$(mktemp -d "${TMPDIR:-/tmp}/kagistore-signing.XXXXXX")"
chmod 700 "$WORK_DIRECTORY"
KEYCHAIN_PATH="${KEYCHAIN_PATH:-$WORK_DIRECTORY/kagistore-signing.keychain-db}"
CERTIFICATE_PATH="$WORK_DIRECTORY/signing-certificate.p12"
PROFILE_PATH="$WORK_DIRECTORY/profile.mobileprovision"
PROFILE_PLIST="$WORK_DIRECTORY/profile.plist"
INSTALLED_PROFILE=""

cleanup() {
  local status=$?
  if [[ "$KEEP_KEYCHAIN" != "yes" ]]; then
    security delete-keychain "$KEYCHAIN_PATH" >/dev/null 2>&1 || true
  fi
  if [[ -n "$INSTALLED_PROFILE" && "$REMOVE_PROFILE_ON_EXIT" == "yes" ]]; then
    rm -f "$INSTALLED_PROFILE" 2>/dev/null || true
  fi
  rm -rf "$WORK_DIRECTORY"
  exit $status
}
trap cleanup EXIT INT TERM

# Decode without the value ever reaching a log or the process table.
decode_base64() {
  local variable="$1" destination="$2" label="$3"
  local value="${!variable}"
  if ! printf '%s' "$value" | base64 --decode > "$destination" 2>/dev/null; then
    fail "$variable is not valid base64 ($label)."
  fi
  [[ -s "$destination" ]] || fail "$variable decoded to an empty file ($label)."
  chmod 600 "$destination"
}

decode_base64 APPLE_CERT_P12_BASE64 "$CERTIFICATE_PATH" "certificate"
decode_base64 APPLE_PROFILE_BASE64 "$PROFILE_PATH" "provisioning profile"

# ------------------------------------------------------------------ keychain

if [[ "$DRY_RUN" == "yes" ]]; then
  echo "==> Dry run: skipping keychain creation, import and identity verification"
else
  echo "==> Creating a temporary keychain"
  security create-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN_PATH" \
    || fail "the temporary keychain could not be created."
  security set-keychain-settings -lut 21600 "$KEYCHAIN_PATH" \
    || fail "the temporary keychain could not be configured."
  security unlock-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN_PATH" \
    || fail "the temporary keychain could not be unlocked."
  # Keep the login keychain in the search list: xcodebuild still reads it for
  # trust settings, and removing it breaks unrelated steps on some runners.
  EXISTING_KEYCHAINS="$(security list-keychains -d user | tr -d '"' | tr '\n' ' ' || true)"
  # shellcheck disable=SC2086 # word splitting is the point: one argument per keychain
  security list-keychains -d user -s "$KEYCHAIN_PATH" $EXISTING_KEYCHAINS \
    || fail "the temporary keychain could not be added to the search list."

  echo "==> Importing the certificate"
  security import "$CERTIFICATE_PATH" -k "$KEYCHAIN_PATH" \
    -P "$APPLE_CERT_PASSWORD" -f pkcs12 \
    -T /usr/bin/codesign -T /usr/bin/security \
    || fail "the certificate could not be imported. Check APPLE_CERT_PASSWORD and that the .p12 is a certificate with its private key."
  # Without a partition list, codesign blocks on a keychain prompt the runner can
  # never answer, and the archive step stalls until it times out.
  security set-key-partition-list -S apple-tool:,apple: -s -k "$KEYCHAIN_PASSWORD" \
    "$KEYCHAIN_PATH" >/dev/null 2>&1 \
    || fail "the imported key could not be authorized for codesign."

  echo "==> Verifying the signing identity"
  IDENTITY_COUNT=0
  IDENTITIES="$(security find-identity -v -p codesigning "$KEYCHAIN_PATH" || true)"
  IDENTITY_COUNT="$(
    sed -n 's/^[[:space:]]*\([0-9]\{1,\}\) valid identities found.*/\1/p' <<<"$IDENTITIES" | head -n 1
  )"
  if [[ -z "$IDENTITIES" || "${IDENTITY_COUNT:-0}" -eq 0 ]]; then
    printf '%s\n' "$IDENTITIES" >&2
    fail "no valid code-signing identity is available after import."
fi
if ! grep -q "$TEAM_ID" <<<"$IDENTITIES"; then
  printf '%s\n' "$IDENTITIES" | grep -E '^\s+[0-9]+\)' >&2 || true
  fail "the imported identity does not belong to team $TEAM_ID."
fi

fi

# ------------------------------------------------------------------- profile

echo "==> Installing the provisioning profile"
mkdir -p "$PROFILE_DIRECTORY"
security cms -D -i "$PROFILE_PATH" > "$PROFILE_PLIST" 2>/dev/null \
  || fail "the provisioning profile is not a CMS-signed .mobileprovision file."

PROFILE_UUID="$(
  python3 - "$PROFILE_PLIST" <<'PY'
import plistlib
import sys

with open(sys.argv[1], "rb") as handle:
    profile = plistlib.load(handle)
values = [profile.get("UUID"), profile.get("Name"), profile.get("TeamIdentifier")]
uuid = values[0]
if not isinstance(uuid, str) or not uuid.strip():
    raise SystemExit("profile has no UUID")
print(uuid.strip())
PY
)" || fail "the provisioning profile has no readable UUID."

PROFILE_NAME="$(
  python3 - "$PROFILE_PLIST" "$TEAM_ID" <<'PY'
import plistlib
import sys

with open(sys.argv[1], "rb") as handle:
    profile = plistlib.load(handle)
name = profile.get("Name")
teams = profile.get("TeamIdentifier") or []
if not isinstance(name, str) or not name.strip():
    raise SystemExit("profile has no name")
if sys.argv[2] not in teams:
    raise SystemExit(f"profile belongs to {teams}, not {sys.argv[2]}")
print(name.strip())
PY
)" || fail "the provisioning profile does not belong to team $TEAM_ID, or has no name."

INSTALLED_PROFILE="$PROFILE_DIRECTORY/$PROFILE_UUID.mobileprovision"
cp "$PROFILE_PATH" "$INSTALLED_PROFILE" || fail "the profile could not be installed."
chmod 600 "$INSTALLED_PROFILE"

# Xcode's automatic signing reads profiles under the login account; a profile
# that is only present in this directory is found by UUID, which is what the
# export options and the build settings below name.

# --------------------------------------------------------------------- output

export_github_value() {
  local name="$1" value="$2"
  if [[ -n "${GITHUB_ENV:-}" ]]; then
    printf '%s=%s\n' "$name" "$value" >> "$GITHUB_ENV"
  fi
  printf '   %s=%s\n' "$name" "$value"
}

echo "==> Signing is ready"
export_github_value "SIGNING_KEYCHAIN" "$KEYCHAIN_PATH"
export_github_value "DEVELOPMENT_TEAM" "$TEAM_ID"
export_github_value "PROVISIONING_PROFILE_UUID" "$PROFILE_UUID"
export_github_value "PROVISIONING_PROFILE_SPECIFIER" "$PROFILE_NAME"
echo "   identity: ${IDENTITY_COUNT:-0} valid, team $TEAM_ID"
echo "ci_signing_setup: ready"
