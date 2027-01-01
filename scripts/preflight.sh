#!/usr/bin/env bash
set -euo pipefail

# Full mode runs the complete repository suite. --fast is the app-only unsigned-IPA
# gate: it deliberately does not build, audit, or regenerate the website.
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

MODE="${1:-full}"
if [[ "$MODE" != "full" && "$MODE" != "--fast" ]]; then
  echo "usage: scripts/preflight.sh [--fast]" >&2
  exit 2
fi

# Checks import `docs/website/build.py` to compare the site with its own source, and
# a `.pyc` written beside it would be published as though it were site content. No
# bytecode is written at all, so the artifact gate sees only files a human wrote.
export PYTHONDONTWRITEBYTECODE=1

scripts/rebrand.sh --check
python3 scripts/check_repo.py
if [[ "$MODE" == "full" ]]; then
  python3 docs/website/build.py --check
  python3 scripts/audit_pages.py --write
  python3 scripts/audit_pages.py --check
  test -s docs/engineering/page-audit.md
  python3 scripts/check_website.py
  python3 scripts/check_release_metadata.py
  python3 scripts/check_site_data.py
fi
# Exercise the real Unreleased changelog against the current app version before
# either a simulator build or an IPA package is allowed to start.
RELEASE_VERSION="$(python3 - <<'PY'
import re
from pathlib import Path

text = Path("project.yml").read_text(encoding="utf-8")
match = re.search(r"^\s*MARKETING_VERSION:\s*[\"\']?([^\"\'\s]+)", text, re.MULTILINE)
if not match:
    raise SystemExit("project.yml has no MARKETING_VERSION")
print(match.group(1))
PY
)"
NOTES_DIR="$(mktemp -d)"
trap 'rm -rf "$NOTES_DIR"' EXIT
python3 scripts/render_release_notes.py \
  --version "$RELEASE_VERSION" \
  --output "$NOTES_DIR/release-notes.md" \
  --notes-json "$NOTES_DIR/release-notes.json"
# The import-to-signer handoff: real re-validation, documented interfaces only, no stage
# claiming a package is installed.
python3 scripts/check_signer_handoff.py
# What a Mac runner will build: one bundle identifier, one App Group, extension
# entitlements that match the app's, and a shared container with no credentials in it.
python3 scripts/check_bringup.py
if [[ "$MODE" == "full" ]]; then
  # Full repository validation includes site data, release automation and deployment
  # contracts. The unsigned-IPA path intentionally does not touch these artifacts.
  python3 scripts/capability_catalogue.py --check
  python3 scripts/generate_feed.py --check
  python3 scripts/check_release_automation.py
  python3 scripts/check_installation_routes.py
  python3 scripts/check_pages_artifacts.py
  python3 -m unittest discover -s scripts/tests -v
else
  printf '%s\\n' 'preflight: app-only fast mode — website checks and unit suites were not run.'
fi
# Optional Swift grammar gate: parses every source so a broken edit fails here
# instead of only on a machine with Xcode. Skips with a notice when the
# grammar is not installed; `scripts/swift_syntax.py --strict` requires it.
python3 scripts/swift_syntax.py

git diff --check
for script in scripts/*.sh .githooks/*; do
  [[ -f "$script" ]] || continue
  bash -n "$script"
done

grep -q '^// swift-tools-version: 6\.' KagiStoreKit/Package.swift
grep -q 'swiftLanguageModes: \[.v6\]' KagiStoreKit/Package.swift
grep -q 'SWIFT_VERSION: "6\.0"' project.yml
grep -q '^SWIFT_VERSION = 6\.0$' config/Shared.xcconfig
grep -q 'SWIFT_STRICT_CONCURRENCY: complete' project.yml
printf '%s\n' 'preflight: passed'
