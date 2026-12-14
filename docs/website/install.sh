#!/bin/sh
set -eu

fail() {
  printf '%s\n' "$1" >&2
  exit 1
}

: "${KAGISTORE_SITE_URL:?Run the generated command from the project website.}"
: "${KAGISTORE_REPOSITORY_URL:?The generated command must provide a repository URL.}"

case "$KAGISTORE_SITE_URL" in
  https://*) ;;
  *) fail "The website address must use HTTPS." ;;
esac
case "$KAGISTORE_REPOSITORY_URL" in
  https://github.com/*/*) ;;
  *) fail "The repository must be hosted on GitHub." ;;
esac

repository_path=${KAGISTORE_REPOSITORY_URL#https://github.com/}
repository_path=${repository_path%/}
case "$repository_path" in
  */*) ;;
  *) fail "The repository address must include an owner and repository." ;;
esac
owner=${repository_path%%/*}
repository_name=${repository_path#*/}
case "$owner" in
  ""|*[!A-Za-z0-9_.-]*) fail "The repository owner is malformed." ;;
esac
case "$repository_name" in
  ""|*[!A-Za-z0-9_.-]*) fail "The repository name is malformed." ;;
esac
case "$owner:$repository_name" in
  *..*) fail "The repository address is malformed." ;;
esac

api_url="https://api.github.com/repos/$owner/$repository_name/releases/latest"
release_json=$(curl -fsSL -H 'Accept: application/vnd.github+json' "$api_url") || fail "Could not read the latest release."
ipa_url=$(printf '%s' "$release_json" | python3 -c 'import json,sys; data=json.load(sys.stdin); assets=data.get("assets", []); print(next((asset.get("browser_download_url", "") for asset in assets if asset.get("name", "").lower().endswith(".ipa")), ""))')
case "$ipa_url" in
  https://github.com/*) ;;
  *) fail "The latest release does not contain a downloadable IPA." ;;
esac

repository_label=${repository_name##*/}
destination_directory="${HOME:-.}/Documents/$repository_label"
mkdir -p "$destination_directory"
destination="$destination_directory/${repository_label}-latest.ipa"
curl -fL --silent --show-error "$ipa_url" -o "$destination" || fail "The IPA download did not complete."
printf 'Downloaded the latest IPA to %s\n' "$destination"

handoff_query=$(python3 -c 'import sys,urllib.parse; print(urllib.parse.urlencode({"url":sys.argv[1]}))' "$ipa_url")
handoff_url="${KAGISTORE_SITE_URL%/}/open.html?$handoff_query&transfer=1"
if command -v open >/dev/null 2>&1; then
  open "$handoff_url" || true
else
  printf 'Open this handoff in Safari: %s\n' "$handoff_url"
fi
printf '%s\n' 'After on-device signing/installation, return to the handoff page and select the generated pairing record and handoff_certificate.p12 from Files or a-Shell Documents.'
printf '%s\n' 'The page transfers them through the app’s configured pairingFile and certificate URL routes; enter the certificate password when prompted.'
