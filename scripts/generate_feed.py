#!/usr/bin/env python3
"""Generate ``docs/docs/website/source.json`` — KagiStore's release feed.

The feed is the app's own update channel: one entry whose ``downloadURL``
points at the latest GitHub release asset. Version and date are taken from
the arguments (the release workflow passes the tag) or fall back to the
version recorded in ``CHANGELOG.md``.

Usage::

    python3 scripts/generate_feed.py --version 1.2.0
    python3 scripts/generate_feed.py --version 1.2.0 --date 2026-12-18T00:00:00Z

The file is deterministic: same inputs, same bytes, so CI can detect drift
with ``git diff --exit-code``.
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
FEED_PATH = REPO_ROOT / "docs" / "website" / "source.json"

BRANDING = json.loads((REPO_ROOT / "config" / "branding.json").read_text(encoding="utf-8"))
APP_NAME = BRANDING["display_name"]
SITE_BASE = BRANDING["website_url"].rstrip("/")
REPO_BASE = BRANDING["repository_url"].rstrip("/")
IPA_URL = f"{REPO_BASE}/releases/latest/download/{BRANDING['ipa_filename']}"
ICON_URL = f"{SITE_BASE}/assets/app-icon.png"
BUNDLE_IDENTIFIER = BRANDING["bundle_identifier"]


def version_from_changelog() -> str:
    """Reads the topmost version heading out of CHANGELOG.md."""
    changelog = REPO_ROOT / "CHANGELOG.md"
    if changelog.exists():
        match = re.search(r"^##\s*\[?(\d+\.\d+\.\d+)\]?", changelog.read_text(
            encoding="utf-8"), re.MULTILINE)
        if match:
            return match.group(1)
    return "1.0.0"


def build_feed(version: str, date: str, size: int, sha256: str) -> dict:
    return {
        "name": APP_NAME,
        "identifier": f"{BUNDLE_IDENTIFIER}.feed",
        "description": f"Official release feed for {APP_NAME}.",
        "iconURL": ICON_URL,
        "website": f"{SITE_BASE}/",
        "news": [
            {
                "title": f"{APP_NAME} {version} is out",
                "identifier": f"news-{version}",
                "caption": f"Subscribe to receive {APP_NAME} release updates in Discover.",
                "date": date,
                "url": f"{REPO_BASE}/releases",
            }
        ],
        "apps": [
            {
                "name": APP_NAME,
                "bundleIdentifier": BUNDLE_IDENTIFIER,
                "developerName": "KagiStore Contributors",
                "subtitle": "On-device app store with merged sources",
                "description": (
                    "Merge source feeds into one catalog, sign with "
                    "certificates you control, and install packages over a "
                    "loopback tunnel, OTA manifests, or file export."
                ),
                "iconURL": ICON_URL,
                "category": "utilities",
                "version": version,
                "versionDate": date,
                "downloadURL": IPA_URL,
                "size": size,
                "sha256": sha256,
                "website": REPO_BASE,
            }
        ],
    }


def render(feed: dict) -> str:
    return json.dumps(feed, indent=2, sort_keys=True, ensure_ascii=False) + "\n"


_DATE_KEYS = {"date", "versionDate"}


def _strip_dates(value):
    """Recursively drops timestamp fields so ``--check`` ignores the clock."""
    if isinstance(value, dict):
        return {key: _strip_dates(item) for key, item in value.items()
                if key not in _DATE_KEYS}
    if isinstance(value, list):
        return [_strip_dates(item) for item in value]
    return value


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--version", default=None,
                        help="release version (defaults to CHANGELOG top entry)")
    parser.add_argument("--date", default=None,
                        help="ISO-8601 release date (defaults to today, UTC)")
    parser.add_argument("--size", type=int, default=0,
                        help="package size in bytes when known")
    parser.add_argument("--sha256", default="",
                        help="lowercase hex SHA-256 of the package when known")
    parser.add_argument("--check", action="store_true",
                        help="exit non-zero if the on-disk feed differs")
    args = parser.parse_args(argv)

    import datetime as _dt
    version = args.version or version_from_changelog()
    date = args.date or _dt.datetime.now(_dt.timezone.utc).strftime("%Y-%m-%dT00:00:00Z")

    rendered = render(build_feed(version, date, args.size, args.sha256))

    if args.check:
        if not FEED_PATH.exists():
            print("generate_feed: docs/website/source.json is missing")
            return 1
        try:
            current = json.loads(FEED_PATH.read_text(encoding="utf-8"))
        except json.JSONDecodeError as error:
            print(f"generate_feed: source.json does not parse: {error}")
            return 1
        # Timestamps drift with the clock; everything else must match.
        expected = json.loads(rendered)
        if _strip_dates(current) != _strip_dates(expected):
            print("generate_feed: source.json is out of date; "
                  "run scripts/generate_feed.py and commit the result")
            return 1
        print("generate_feed: OK")
        return 0

    FEED_PATH.parent.mkdir(parents=True, exist_ok=True)
    FEED_PATH.write_text(rendered, encoding="utf-8")
    print(f"generate_feed: wrote docs/website/source.json ({version})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
