#!/usr/bin/env python3
"""Check the built site as an artifact, not as source.

`build.py --check` proves the committed pages match the builder. This proves the
result would work when served: every local link and asset resolves inside
`docs/website`, the sitemap agrees with the pages that exist, and every digest in
the site data is a digest rather than a hopeful string.

It runs before upload, so a broken href stops a deployment instead of shipping
one. It reads files only; it never fetches anything.
"""

from __future__ import annotations

import json
import re
import sys
from pathlib import Path
from urllib.parse import urlparse

SITE_ROOT = Path(__file__).resolve().parent.parent / "docs" / "website"
DATA_ROOT = SITE_ROOT / "data"

HREF = re.compile(r'(?:href|src)="([^"]+)"')
LOC = re.compile(r"<loc>\s*([^<\s]+)\s*</loc>")
DIGEST_KEYS = ("sha256", "checksum", "digest")
HEX64 = re.compile(r"^[0-9a-f]{64}$")
LOCAL_HOSTS = ("localhost", "127.0.0.1", "0.0.0.0", "[::1]")
#: Pages that exist to be served but must not be advertised to crawlers.
UNLISTED = {"404.html"}


def pages() -> list[Path]:
    return sorted(path for path in SITE_ROOT.glob("*.html"))


def is_external(target: str) -> bool:
    scheme = urlparse(target).scheme
    return scheme in ("http", "https", "mailto", "tel", "data")


def resolve(target: str) -> tuple[Path, str]:
    parsed = urlparse(target)
    path = parsed.path or ""
    return (SITE_ROOT / path.lstrip("/")).resolve(), parsed.fragment


def check_links() -> list[str]:
    problems: list[str] = []
    for page in pages():
        text = page.read_text(encoding="utf-8")
        for target in HREF.findall(text):
            if not target or target.startswith("#"):
                continue
            if any(host in target for host in LOCAL_HOSTS):
                problems.append(f"{page.name}: links to a loopback host ({target})")
                continue
            if is_external(target):
                continue
            if target.startswith("//"):
                problems.append(f"{page.name}: protocol-relative link ({target}) is not allowed")
                continue
            resolved, _ = resolve(target)
            if not resolved.exists():
                problems.append(f"{page.name}: {target} does not exist in the built site")
            elif resolved.is_dir() or resolved.suffix == "":
                index = resolved / "index.html"
                if not index.exists():
                    problems.append(f"{page.name}: {target} has no index.html")
    for page in pages():
        text = page.read_text(encoding="utf-8")
        if "<h1" not in text:
            problems.append(f"{page.name}: has no h1")
        if text.count("<h1") > 1:
            problems.append(f"{page.name}: has more than one h1")
    return problems


def check_sitemap() -> list[str]:
    problems: list[str] = []
    sitemap = SITE_ROOT / "sitemap.xml"
    if not sitemap.exists():
        return ["sitemap.xml is missing"]
    locations = LOC.findall(sitemap.read_text(encoding="utf-8"))
    if not locations:
        problems.append("sitemap.xml lists no pages")
    listed = set()
    for location in locations:
        name = urlparse(location).path.rsplit("/", 1)[-1]
        # A site root is advertised as ".../" and is served by index.html.
        listed.add(name or "index.html")
    for page in pages():
        if page.name in UNLISTED:
            continue
        if page.name not in listed:
            problems.append(f"sitemap.xml does not list {page.name}")
    for name in sorted(listed):
        if not (SITE_ROOT / name).exists():
            problems.append(f"sitemap.xml lists {name}, which is not in the built site")
    robots = SITE_ROOT / "robots.txt"
    if not robots.exists():
        problems.append("robots.txt is missing")
    elif "sitemap.xml" not in robots.read_text(encoding="utf-8"):
        problems.append("robots.txt does not point at the sitemap")
    return problems


def digests(node: object, path: str = "") -> list[tuple[str, str]]:
    found: list[tuple[str, str]] = []
    if isinstance(node, dict):
        for key, value in node.items():
            where = f"{path}.{key}" if path else key
            if isinstance(value, str) and any(part in key.lower() for part in DIGEST_KEYS):
                found.append((where, value))
            else:
                found.extend(digests(value, where))
    elif isinstance(node, list):
        for index, value in enumerate(node):
            found.extend(digests(value, f"{path}[{index}]"))
    return found


def check_digests() -> list[str]:
    problems: list[str] = []
    if not DATA_ROOT.exists():
        return problems
    for document in sorted(DATA_ROOT.glob("*.json")):
        try:
            parsed = json.loads(document.read_text(encoding="utf-8"))
        except json.JSONDecodeError as error:
            problems.append(f"data/{document.name} is not valid JSON: {error}")
            continue
        for where, value in digests(parsed):
            if not value:
                continue
            if not HEX64.match(value.lower()):
                problems.append(
                    f"data/{document.name}: {where} is not a 64-character hex digest ({value!r})")
    return problems


def main() -> int:
    problems = check_links() + check_sitemap() + check_digests()
    if problems:
        for problem in problems:
            print(f"check_pages_artifacts: {problem}")
        return 1
    print(
        f"check_pages_artifacts: OK ({len(pages())} page(s) linked and listed, "
        f"digests well formed)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
