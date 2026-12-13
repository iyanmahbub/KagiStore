#!/usr/bin/env bash
set -euo pipefail

if [[ $# -lt 2 || $# -gt 3 ]]; then
  echo "Usage: $0 <annotation-title> <log-file> [line-count]" >&2
  exit 2
fi

title="$1"
log_file="$2"
line_count="${3:-20}"
if [[ ! -f "$log_file" ]]; then
  exit 0
fi

{
  grep -E -i '(^|[[:space:]])(error:|fatal error)|Test Case .*failed|Test Suite .*failed|\[FAILED\]' "$log_file" \
    | tail -n "$line_count" || true
  tail -n "$line_count" "$log_file"
} | awk '!seen[$0]++' | while IFS= read -r line; do
  escaped="${line//'%'/'%25'}"
  escaped="${escaped//$'\r'/'%0D'}"
  printf '::error title=%s::%s\n' "$title" "$escaped"
done
