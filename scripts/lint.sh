#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

mode="staged"
if [[ "${1:-}" == "--all" ]]; then
  mode="all"
  shift
elif [[ "${1:-}" == "--staged" ]]; then
  scripts/check_staged_swift.sh lint
  exit $?
fi

if [[ $# -gt 0 ]]; then
  files=("$@")
elif [[ "$mode" == "all" ]]; then
  mapfile -d '' files < <(git ls-files -z -- '*.swift')
else
  mapfile -d '' files < <(git diff --cached --name-only --diff-filter=ACMR -z -- '*.swift')
fi

if [[ ${#files[@]} -eq 0 ]]; then
  echo "lint: no Swift files selected"
  exit 0
fi
command -v swiftlint >/dev/null 2>&1 || { echo "lint: SwiftLint is required" >&2; exit 1; }
echo "lint: checking ${#files[@]} Swift file(s) with $(command -v swiftlint)"
swiftlint lint --strict --config .swiftlint.yml "${files[@]}"
