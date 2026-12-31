#!/usr/bin/env bash
set -euo pipefail

# Full mode runs in CI; --fast mode runs in the IPA workflow after deterministic
# branding, website, capability and feed outputs have been regenerated.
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
python3 docs/website/build.py --check
python3 scripts/audit_pages.py --write
python3 scripts/audit_pages.py --check
test -s docs/engineering/page-audit.md
python3 scripts/check_website.py
python3 scripts/check_release_metadata.py
python3 scripts/check_site_data.py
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
# The site's capability page is generated from the app's own catalogue; this
# proves the published copy still matches it.
python3 scripts/capability_catalogue.py --check
python3 scripts/generate_feed.py --check
# The release automation's own wiring: triggers, permissions, publisher arguments,
# site build, deployment order and a rollback path. Local only; `--remote` adds the
# GitHub checks and is run by hand because it needs a token.
python3 scripts/check_release_automation.py
# The app and the site must agree on how KagiStore can be installed, and neither may
# claim a first installation that needs no signature.
python3 scripts/check_installation_routes.py
# The import-to-signer handoff: real re-validation, documented interfaces only, no stage
# claiming a package is installed.
python3 scripts/check_signer_handoff.py
# What a Mac runner will build: one bundle identifier, one App Group, extension
# entitlements that match the app's, and a shared container with no credentials in it.
python3 scripts/check_bringup.py
# The generated page audit is tracked by the unsigned workflow and checked before publication.
# The site as an artifact: every local link and asset resolves, the sitemap lists
# the pages that exist, and any digest in the site data is a digest.
python3 scripts/check_pages_artifacts.py
if [[ "$MODE" == "full" ]]; then
  python3 -m unittest discover -s scripts/tests -v
else
  printf '%s\\n' 'preflight: fast mode — static and repository checks only; unit tests run in CI.'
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
