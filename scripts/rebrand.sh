#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BRAND_FILE="$ROOT/config/Brand.xcconfig"

if [[ ! -f "$BRAND_FILE" ]]; then
  echo "Missing brand configuration: $BRAND_FILE" >&2
  exit 1
fi

DISPLAY_NAME="$(sed -nE 's/^[[:space:]]*APP_DISPLAY_NAME[[:space:]]*=[[:space:]]*//p' "$BRAND_FILE" | head -n 1 | sed -E 's/[[:space:]]*\/\/.*$//; s/^[[:space:]]+//; s/[[:space:]]+$//; s/^"(.*)"$/\1/')"
if [[ -z "$DISPLAY_NAME" || "$DISPLAY_NAME" == *'$('* ]]; then
  echo "APP_DISPLAY_NAME must resolve to a non-empty static value." >&2
  exit 1
fi

python3 - "$ROOT" "$DISPLAY_NAME" <<'PY'
from pathlib import Path
import re
import sys

root = Path(sys.argv[1])
brand = sys.argv[2]
header = f"// Copyright (c) {brand}. All rights reserved."

for folder in ("KagiStore", "KagiStoreWidgets", "KagiStoreTests", "Packages"):
    for path in (root / folder).rglob("*.swift"):
        text = path.read_text(encoding="utf-8")
        lines = text.splitlines()
        first_content = 1 if path.name == "Package.swift" and lines and lines[0].startswith("// swift-tools-version:") else 0
        header_index = next((i for i, line in enumerate(lines) if line.startswith("// Copyright (c) ") and line.endswith(". All rights reserved.")), None)
        if header_index is None:
            lines.insert(first_content, header)
        else:
            lines[header_index] = header
        path.write_text("\n".join(lines) + "\n", encoding="utf-8")

lint_path = root / ".swiftlint.yml"
lint_text = lint_path.read_text(encoding="utf-8")
lint_text, count = re.subn(r'(?m)^(\s*required_string:\s*)"// Copyright \(c\) .*?\. All rights reserved\."\s*$',
                           lambda match: f'{match.group(1)}"{header}"', lint_text, count=1)
if count != 1:
    raise SystemExit("Could not locate the SwiftLint file_header required_string.")
lint_path.write_text(lint_text, encoding="utf-8")

readme_path = root / "README.md"
readme = readme_path.read_text(encoding="utf-8")
readme = re.sub(r'(?m)^(#\s+).+$', lambda _: f"# {brand}", readme, count=1)
readme = re.sub(r'(?m)(<img\s+src="[^"]*favicon\.png"\s+alt=")[^"]*(")', lambda match: f"{match.group(1)}{brand}{match.group(2)}", readme)
readme = re.sub(r'(?m)(<h1\s+align="center">)[^<]*(</h1>)', lambda match: f"{match.group(1)}{brand}{match.group(2)}", readme)
readme = re.sub(r'(?m)^Copyright \(c\) .*?\. All rights reserved\.$', f"Copyright (c) {brand}. All rights reserved.", readme)
readme_path.write_text(readme, encoding="utf-8")
PY

bash "$ROOT/scripts/generate-icons.sh"
echo "Rebranded Swift headers, lint policy, README, and icon artwork to $DISPLAY_NAME."
