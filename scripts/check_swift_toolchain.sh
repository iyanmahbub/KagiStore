#!/usr/bin/env bash
set -euo pipefail
if ! command -v swift >/dev/null 2>&1; then
  echo "Swift 6 stable toolchain is required." >&2
  exit 1
fi
version="$(swift --version)"
if ! grep -Eq '^(Apple )?Swift version 6\.[0-9]+(\.[0-9]+)?([[:space:]]|$)' <<< "$version" || grep -qi 'snapshot\|development' <<< "$version"; then
  echo "Expected a stable Swift 6.x toolchain; found:" >&2
  echo "$version" >&2
  exit 1
fi
printf '%s\n' "$version"
