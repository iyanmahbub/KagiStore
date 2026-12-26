#!/usr/bin/env python3
"""Static-site validation for ``docs/website``.

Checks that the distribution surface is complete and self-consistent:

1. Required pages and assets exist.
2. Every local ``href``/``src`` resolves to a file inside the site root.
3. ``source.json`` parses, carries the required keys, and points at the
   repository's release assets.
4. No page links outside the site root, to a retired ``website/`` path, or to localhost.
5. JavaScript files are syntactically valid (via ``node --check`` when
   node is available).

Exit code 0 means the site passes. Run directly or through ``make website``.
"""

from __future__ import annotations

import json
import re
import shutil
import subprocess
import sys
from html.parser import HTMLParser
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
SITE_ROOT = REPO_ROOT / "docs" / "website"

REQUIRED_FILES = [
    "index.html",
    "install.html",
    "source.json",
    "assets/styles.css",
    "assets/site.js",
    "assets/favicon.png",
    "assets/branding.json",
]

REQUIRED_SOURCE_KEYS = ["name", "identifier", "apps", "news"]

EXTERNAL_PREFIXES = ("http://", "https://", "//", "mailto:", "itms-services",
                     "#", "data:")


class LinkCollector(HTMLParser):
    def __init__(self) -> None:
        super().__init__()
        self.refs: list[tuple[int, str]] = []

    def handle_starttag(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        for name, value in attrs:
            if name in {"href", "src"} and value:
                self.refs.append((self.getpos()[0], value))


def check_required_files() -> list[str]:
    problems = []
    for relative in REQUIRED_FILES:
        if not (SITE_ROOT / relative).exists():
            problems.append(f"missing: website/{relative}")
    return problems


def check_links() -> list[str]:
    problems: list[str] = []
    for html_file in sorted(SITE_ROOT.glob("*.html")):
        parser = LinkCollector()
        parser.feed(html_file.read_text(encoding="utf-8"))
        for line_no, ref in parser.refs:
            if ref.startswith(EXTERNAL_PREFIXES):
                if "localhost" in ref or "127.0.0.1" in ref:
                    problems.append(
                        f"website/{html_file.name}:{line_no}: localhost link: {ref}")
                continue
            if ref.startswith("/website") or ref.startswith("../website"):
                problems.append(
                    f"website/{html_file.name}:{line_no}: stale root website link: {ref}")
                continue
            target = (html_file.parent / ref.split("#")[0]).resolve()
            if not target.exists():
                problems.append(
                    f"website/{html_file.name}:{line_no}: broken local link: {ref}")
    return problems


def check_source_feed() -> list[str]:
    problems: list[str] = []
    feed_path = SITE_ROOT / "source.json"
    if not feed_path.exists():
        return ["website/source.json missing"]
    try:
        feed = json.loads(feed_path.read_text(encoding="utf-8"))
    except json.JSONDecodeError as error:
        return [f"source.json does not parse: {error}"]

    branding_path = SITE_ROOT / "assets" / "branding.json"
    branding = {}
    if branding_path.exists():
        try:
            branding = json.loads(branding_path.read_text(encoding="utf-8"))
        except json.JSONDecodeError as error:
            problems.append(f"branding.json does not parse: {error}")
    for key in REQUIRED_SOURCE_KEYS:
        if key not in feed:
            problems.append(f"source.json missing key '{key}'")
    if not isinstance(feed.get("apps"), list):
        problems.append("source.json 'apps' must be a list")
    for app in feed.get("apps", []):
        for key in ("name", "bundleIdentifier", "version", "downloadURL"):
            if not app.get(key):
                problems.append(f"source.json app missing '{key}'")
        download = app.get("downloadURL", "")
        if download and not download.startswith("https://"):
            problems.append(f"source.json downloadURL must be https: {download}")
        if "releases" not in download:
            problems.append(f"source.json downloadURL should point at releases: {download}")
    app_identifiers = [app.get("bundleIdentifier") for app in feed.get("apps", [])]
    if app_identifiers and feed.get("identifier") != f"{app_identifiers[0]}.feed":
        problems.append("source.json identifier does not match the app bundle identifier")
    if feed.get("apps") and feed.get("name") != feed["apps"][0].get("name"):
        problems.append("source.json app name does not match feed name")
    if branding:
        if feed.get("name") != branding.get("displayName"):
            problems.append("source.json name does not match branding.json")
        if app_identifiers and app_identifiers[0] != branding.get("bundleIdentifier"):
            problems.append("source.json bundle identifier does not match branding.json")
    return problems


def check_javascript() -> list[str]:
    if not shutil.which("node"):
        print("check_website: node not available; skipping JS syntax check")
        return []
    problems: list[str] = []
    for js_file in sorted(SITE_ROOT.rglob("*.js")):
        result = subprocess.run(
            ["node", "--check", str(js_file)],
            capture_output=True, text=True, check=False)
        if result.returncode != 0:
            problems.append(
                f"website/{js_file.relative_to(SITE_ROOT)}: {result.stderr.strip()}")
    return problems


def check_no_inline_secrets() -> list[str]:
    pattern = re.compile(r"(api[_-]?key|secret|password)\s*[:=]\s*['\"][^'\"]{8,}", re.I)
    problems: list[str] = []
    for path in SITE_ROOT.rglob("*"):
        if path.suffix.lower() not in {".html", ".js", ".css", ".json"}:
            continue
        for line_no, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
            if pattern.search(line):
                problems.append(
                    f"website/{path.relative_to(SITE_ROOT)}:{line_no}: possible embedded secret")
    return problems


def main() -> int:
    if not SITE_ROOT.is_dir():
        print("check_website: website/ is missing")
        return 1

    problems = (
        check_required_files()
        + check_links()
        + check_source_feed()
        + check_javascript()
        + check_no_inline_secrets()
    )
    for problem in problems:
        print(f"[site] {problem}")
    if problems:
        print(f"\ncheck_website: {len(problems)} problem(s)")
        return 1
    print("check_website: OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
