#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

mode="staged"
if [[ "${1:-}" == "--all" ]]; then
  mode="all"
  shift
elif [[ "${1:-}" == "--staged" ]]; then
  scripts/check_staged_swift.sh format
  exit $?
fi

if [[ $# -gt 0 ]]; then
  files=("$@")
elif [[ "$mode" == "all" ]]; then
  files=()
  while IFS= read -r -d '' file; do files+=("$file"); done < <(git ls-files -z -- '*.swift')
else
  files=()
  while IFS= read -r -d '' file; do files+=("$file"); done < <(git diff --cached --name-only --diff-filter=ACMR -z -- '*.swift')
fi

if [[ ${#files[@]} -eq 0 ]]; then
  echo "format-check: no Swift files selected"
  exit 0
fi
command -v swift-format >/dev/null 2>&1 || { echo "format-check: swift-format is required" >&2; exit 1; }
echo "format-check: linting ${#files[@]} Swift file(s) with $(command -v swift-format)"
if ! swift-format lint --strict --configuration .swift-format "${files[@]}"; then
  echo "::error::swift-format failed for the selected Swift sources"
  exit 1
fi
