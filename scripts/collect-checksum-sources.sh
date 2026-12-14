#!/bin/bash
set -euo pipefail

: "${GITHUB_REPOSITORY:?GITHUB_REPOSITORY must be set}"
limit="${CHECKSUM_SOURCE_LIMIT:-30}"
[[ "$limit" =~ ^[0-9]+$ ]] && (( limit >= 1 && limit <= 100 )) || {
  echo "CHECKSUM_SOURCE_LIMIT must be an integer between 1 and 100." >&2
  exit 2
}
output_dir="${CHECKSUM_SOURCE_DIR:-build/checksum-sources}"
mkdir -p "$output_dir"
release_tags="$(gh release list --repo "$GITHUB_REPOSITORY" --limit "$limit" --json tagName | jq -r '.[].tagName')"
index=0
while IFS= read -r tag; do
  [[ -n "$tag" ]] || continue
  if [[ ! "$tag" =~ ^[A-Za-z0-9._-]+$ ]]; then
    echo "Skipping release with an unsupported tag for checksum history: $tag" >&2
    continue
  fi
  index=$((index + 1))
  destination="$output_dir/${index}-${tag}"
  mkdir -p "$destination"
  if gh release download "$tag" --repo "$GITHUB_REPOSITORY" --pattern checksums.json --dir "$destination"; then
    echo "Collected checksum history from release $tag."
  else
    rmdir "$destination" 2>/dev/null || true
  fi
done <<< "$release_tags"

echo "Collected up to $limit release checksum manifests under $output_dir."
