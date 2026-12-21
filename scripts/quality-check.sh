#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
scripts/check_swift_toolchain.sh
scripts/preflight.sh
scripts/format-check.sh --all
scripts/lint.sh --all
scripts/test.sh
