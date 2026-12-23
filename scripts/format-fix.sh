#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
if [[ $# -eq 0 ]]; then
  echo "usage: scripts/format-fix.sh path/to/File.swift [...]" >&2
  exit 2
fi
for file in "$@"; do
  [[ "$file" == *.swift ]] || { echo "format-fix: expected a Swift source path: $file" >&2; exit 2; }
  git ls-files --error-unmatch -- "$file" >/dev/null
done
command -v swift-format >/dev/null 2>&1 || { echo "format-fix: swift-format is required" >&2; exit 1; }
swift-format format --in-place --configuration .swift-format "$@"
