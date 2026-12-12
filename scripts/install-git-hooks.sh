#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
chmod +x "$root/.githooks/pre-commit" "$root/.githooks/pre-push"
git -C "$root" config core.hooksPath .githooks
echo "Installed KagiStore local Git hooks (repository-local; bypassable with --no-verify)."
