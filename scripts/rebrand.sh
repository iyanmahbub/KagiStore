#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MANIFEST="${ROOT}/config/branding.json"
# Protected: KagiStoreKit/Dependencies/**, Vendor/**, ThirdParty/**, Pods/**,
# legal license files, and Swift files with protected attribution headers.
exec python3 "${ROOT}/scripts/rebrand.py" --manifest "${MANIFEST}" "$@"
