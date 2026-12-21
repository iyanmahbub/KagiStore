#!/usr/bin/env python3
"""Render the shared build settings from a branding manifest."""

from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path
from urllib.parse import urlparse

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_MANIFEST = ROOT / "config" / "branding.json"
DEFAULT_OUTPUT = ROOT / "config" / "Branding.xcconfig"
FIELDS = {
    "display_name": ("APP_DISPLAY_NAME", re.compile(r"^[A-Za-z0-9][A-Za-z0-9 ._-]{0,63}$")),
    "url_scheme": ("URL_SCHEME", re.compile(r"^[a-z][a-z0-9+.-]{1,31}$")),
    "bundle_identifier": ("APP_BUNDLE_ID_BASE", re.compile(r"^[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+$")),
    "application_group": ("APP_GROUP_ID", re.compile(r"^group\.[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+$")),
    "repository_url": ("APP_REPOSITORY_URL", None),
    "website_url": ("APP_WEBSITE_URL", None),
    "ipa_filename": ("APP_IPA_FILENAME", re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]*\.ipa$")),
}


def render(manifest_path: Path) -> str:
    data = json.loads(manifest_path.read_text(encoding="utf-8"))
    if not isinstance(data, dict) or set(data) != set(FIELDS):
        raise ValueError("manifest must contain exactly the documented branding fields")
    values: list[tuple[str, str]] = []
    for key, (setting, pattern) in FIELDS.items():
        value = data[key]
        if not isinstance(value, str) or not value or "\n" in value or "\r" in value:
            raise ValueError(f"invalid value for {key}")
        if pattern is not None and not pattern.fullmatch(value):
            raise ValueError(f"invalid value for {key}")
        if key.endswith("_url"):
            parsed = urlparse(value)
            if parsed.scheme != "https" or not parsed.netloc or parsed.query or parsed.fragment:
                raise ValueError(f"{key} must be an HTTPS origin or path without query/fragment")
        values.append((setting, value))
    return "".join(f"{key} = {value}\n" for key, value in values)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--manifest", type=Path, default=DEFAULT_MANIFEST)
    parser.add_argument("--output", type=Path, default=DEFAULT_OUTPUT)
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args(argv)
    try:
        content = render(args.manifest)
    except (OSError, json.JSONDecodeError, ValueError) as error:
        print(f"rebrand: {error}", file=sys.stderr)
        return 1
    if args.check:
        try:
            current = args.output.read_text(encoding="utf-8")
        except OSError:
            current = ""
        if current != content:
            print(f"{args.output} does not match {args.manifest}; run scripts/rebrand.py")
            return 1
        return 0
    args.output.write_text(content, encoding="utf-8", newline="\n")
    print(f"Wrote {args.output}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
