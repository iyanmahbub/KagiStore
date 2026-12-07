#!/bin/bash
set -euo pipefail
if [[ $# -lt 2 ]]; then echo "Usage: $0 <archive.xcarchive> <output.ipa>" >&2; exit 2; fi
archive="$1"
output="$2"
app="$archive/Products/Applications/KagiStore.app"
[[ -d "$app" ]] || { echo "App not found: $app" >&2; exit 1; }
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/Payload"
 ditto "$app" "$tmp/Payload/KagiStore.app"
if command -v lipo >/dev/null 2>&1; then
  while IFS= read -r -d '' binary; do
    if file "$binary" | grep -q "Mach-O"; then
      archs="$(lipo -archs "$binary" 2>/dev/null || true)"
      if [[ "$archs" == *i386* || "$archs" == *x86_64* ]]; then lipo -remove i386 -remove x86_64 "$binary" -output "$binary.tmp" 2>/dev/null && mv "$binary.tmp" "$binary" || true; fi
    fi
  done < <(find "$tmp/Payload/KagiStore.app" -type f -print0)
fi
mkdir -p "$(dirname "$output")"
output="$(cd "$(dirname "$output")" && pwd)/$(basename "$output")"
(cd "$tmp" && /usr/bin/zip -qry "$output" Payload)
