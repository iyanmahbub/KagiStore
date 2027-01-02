#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
if ! git rev-parse --show-toplevel >/dev/null 2>&1; then
  echo "install_git_hooks: run this inside a Git checkout" >&2
  exit 2
fi
chmod +x .githooks/prepare-commit-msg .githooks/commit-msg
git config --local core.hooksPath .githooks
printf '%s\n' "install_git_hooks: installed Conventional Commit title and description hooks"
