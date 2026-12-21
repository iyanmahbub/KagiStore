#!/usr/bin/env python3
"""Render shared build settings and normalize first-party Swift headers."""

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
SOURCE_ROOTS = (
    "KagiStore",
    "KagiStoreKit",
    "Extensions",
    "KagiStoreTests",
    "KagiStoreUITests",
)
FIELDS = {
    "display_name": ("APP_DISPLAY_NAME", re.compile(r"^[A-Za-z0-9][A-Za-z0-9 ._-]{0,63}$")),
    "copyright_holder": ("APP_COPYRIGHT_HOLDER", re.compile(r"^[A-Za-z0-9][A-Za-z0-9 ._-]{0,63}$")),
    "url_scheme": ("URL_SCHEME", re.compile(r"^[a-z][a-z0-9+.-]{1,31}$")),
    "bundle_identifier": ("APP_BUNDLE_ID_BASE", re.compile(r"^[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+$")),
    "application_group": ("APP_GROUP_ID", re.compile(r"^group\.[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+$")),
    "repository_url": ("APP_REPOSITORY_URL", None),
    "website_url": ("APP_WEBSITE_URL", None),
    "ipa_filename": ("APP_IPA_FILENAME", re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]*\.ipa$")),
}


def read_manifest(manifest_path: Path) -> dict[str, str]:
    data = json.loads(manifest_path.read_text(encoding="utf-8"))
    if not isinstance(data, dict) or set(data) != set(FIELDS):
        raise ValueError("manifest must contain exactly the documented branding fields")
    for key, (_, pattern) in FIELDS.items():
        value = data[key]
        if not isinstance(value, str) or not value or "\n" in value or "\r" in value:
            raise ValueError(f"invalid value for {key}")
        if pattern is not None and not pattern.fullmatch(value):
            raise ValueError(f"invalid value for {key}")
        if key.endswith("_url"):
            parsed = urlparse(value)
            if parsed.scheme != "https" or not parsed.netloc or parsed.query or parsed.fragment:
                raise ValueError(f"{key} must be an HTTPS origin or path without query/fragment")
    return data


def render(manifest_path: Path) -> str:
    data = read_manifest(manifest_path)
    return "".join(f"{setting} = {data[key]}\n" for key, (setting, _) in FIELDS.items())


def target_name(path: Path) -> str:
    parts = path.parts
    if parts[0] == "KagiStoreKit":
        return "KagiStoreKitTests" if "Tests" in parts else "KagiStoreKit"
    if parts[0] == "KagiStoreTests":
        return "KagiStoreTests"
    if parts[0] == "KagiStoreUITests":
        return "KagiStoreUITests"
    if parts[:2] == ("Extensions", "Share"):
        return "KagiStoreShare"
    if parts[:2] == ("Extensions", "Widgets"):
        return "KagiStoreWidgets"
    return "KagiStore"


def render_header(path: Path, copyright_holder: str) -> str:
    return "\n".join((
        "//",
        f"//  {path.name}",
        f"//  {target_name(path)}",
        "//",
        f"//  Copyright © 2026 {copyright_holder}. All rights reserved.",
        "//",
        "",
    ))


def header_updates(copyright_holder: str) -> dict[Path, str]:
    updates: dict[Path, str] = {}
    source_paths = sorted(
        path
        for root in SOURCE_ROOTS
        for path in (ROOT / root).rglob("*.swift")
        if path.is_file() and "Dependencies" not in path.parts
    )
    for path in source_paths:
        relative = path.relative_to(ROOT)
        text = path.read_text(encoding="utf-8")
        lines = text.splitlines(keepends=True)
        prefix = ""
        if lines and lines[0].startswith("// swift-tools-version:"):
            prefix, lines = lines[0], lines[1:]
        if (
            len(lines) >= 6
            and lines[0].strip() == "//"
            and lines[1].startswith("//  ")
            and lines[2].startswith("//  ")
            and lines[3].strip() == "//"
            and lines[4].startswith("//  Copyright ")
            and lines[5].strip() == "//"
        ):
            lines = lines[6:]
        elif lines and "Copyright (c) KagiStore. All rights reserved." in lines[0]:
            lines = lines[1:]
        expected = prefix + render_header(relative, copyright_holder) + "".join(lines)
        if expected != text:
            updates[path] = expected
    return updates


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--manifest", type=Path, default=DEFAULT_MANIFEST)
    parser.add_argument("--output", type=Path, default=DEFAULT_OUTPUT)
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args(argv)
    try:
        data = read_manifest(args.manifest)
        content = render(args.manifest)
        updates = header_updates(data["copyright_holder"])
    except (OSError, json.JSONDecodeError, ValueError) as error:
        print(f"rebrand: {error}", file=sys.stderr)
        return 1
    if args.check:
        try:
            current = args.output.read_text(encoding="utf-8")
        except OSError:
            current = ""
        if current != content or updates:
            print("branding output or Swift headers need updating; run scripts/rebrand.py")
            return 1
        return 0
    args.output.write_text(content, encoding="utf-8", newline="\n")
    for path, updated in updates.items():
        path.write_text(updated, encoding="utf-8", newline="\n")
    print(f"Updated build settings and {len(updates)} Swift file header(s)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
