#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
mode="${1:-both}"
case "$mode" in format|lint|both) ;; *) echo "usage: $0 [format|lint|both]" >&2; exit 2 ;; esac
mapfile -d '' files < <(git diff --cached --name-only --diff-filter=ACMR -z -- '*.swift')
if [[ ${#files[@]} -eq 0 ]]; then
  exit 0
fi
command -v swift >/dev/null 2>&1 || { echo "staged Swift checks require the Swift 6 toolchain" >&2; exit 1; }
command -v swiftlint >/dev/null 2>&1 || { echo "staged Swift checks require SwiftLint" >&2; exit 1; }
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
staged=()
for file in "${files[@]}"; do
  mkdir -p "$tmp/$(dirname "$file")"
  git show ":$file" > "$tmp/$file"
  staged+=("$tmp/$file")
done
if [[ "$mode" == format || "$mode" == both ]]; then
  swift format lint --strict --configuration "$ROOT/.swift-format" "${staged[@]}"
fi
if [[ "$mode" == lint || "$mode" == both ]]; then
  swiftlint lint --strict --config "$ROOT/.swiftlint.yml" "${staged[@]}"
fi
