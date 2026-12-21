#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

python3 scripts/check_repo.py
python3 scripts/check_website.py
python3 scripts/generate_feed.py --check
python3 -m unittest discover -s scripts/tests -v

git diff --check
for script in scripts/*.sh .githooks/pre-commit .githooks/pre-push; do
  bash -n "$script"
done

grep -q '^// swift-tools-version: 6\.' KagiStoreKit/Package.swift
grep -q 'swiftLanguageModes: \[.v6\]' KagiStoreKit/Package.swift
grep -q 'SWIFT_VERSION: "6\.0"' project.yml
grep -q 'SWIFT_STRICT_CONCURRENCY: complete' project.yml
printf '%s\n' 'preflight: passed'
