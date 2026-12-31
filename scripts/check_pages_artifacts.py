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
#: Directory names that never belong in a published tree.
STRAY_DIRECTORIES = {"__pycache__", ".git", ".idea", "node_modules", ".vscode"}
#: File names and suffixes that are build leftovers rather than site content.
STRAY_NAMES = {".DS_Store", "Thumbs.db", ".gitignore"}
STRAY_SUFFIXES = (".pyc", ".pyo", ".swp", ".swo", ".orig", ".rej", ".bak", "~")


def check_stray_files() -> list[str]:
    """Nothing but site content belongs in the directory Pages publishes.

    `upload-pages-artifact` uploads the working tree, not the commit, so a file
    that git ignores — a `__pycache__` written by a check, an editor swap file, a
    `.DS_Store` — is served to the public at a guessable URL anyway. The checks
    above import the builder with bytecode caching off for the same reason; this
    catches anything else that finds its way in.
    """
    problems: list[str] = []
    for path in sorted(SITE_ROOT.rglob("*")):
        relative = path.relative_to(SITE_ROOT)
        if any(part in STRAY_DIRECTORIES for part in relative.parts):
            problems.append(
                f"{relative.as_posix()} is build output, not site content; remove it "
                "before deploying")
            continue
        if path.is_symlink():
            problems.append(
                f"{relative.as_posix()} is a symbolic link; published site files must "
                "remain inside the checked website tree")
            continue
        if not path.is_file():
            continue
        if path.name in STRAY_NAMES or path.name.endswith(STRAY_SUFFIXES):
            problems.append(
                f"{relative.as_posix()} is a stray file and would be published at a "
                "public URL")
    return problems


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
            try:
                resolved.relative_to(SITE_ROOT.resolve())
            except ValueError:
                problems.append(
                    f"{page.name}: {target} resolves outside the published website")
                continue
            if not resolved.exists():
                problems.append(f"{page.name}: {target} does not exist in the built site")
            elif resolved.is_symlink():
                problems.append(f"{page.name}: {target} resolves through a symbolic link")
            elif resolved.is_dir() or resolved.suffix == "":
                index = resolved / "index.html"
                if not index.exists():
                    problems.append(f"{page.name}: {target} has no index.html")
                elif index.is_symlink():
                    problems.append(f"{page.name}: {target} index.html is a symbolic link")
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


#: The fields a published certificate entry may carry. A secret that reaches this
#: file is readable by anyone who opens the site, so the shape is enforced here as
#: well as in the signer.
RECORD_FIELDS = {
    "name", "teamName", "teamIdentifier", "certificateSerial", "expiresAt",
    "checkedAt", "status", "sha256", "packageURL", "manifestURL", "installURL",
    "note", "reason",
}
RECORD_STATUSES = {"Signed", "Revoked", "Unknown"}
SECRET_HINTS = ("password", "p12", "privatekey", "provision", "secret", "token", "apikey")


def check_published_record() -> list[str]:
    """The install cards read this file, so it must be true and it must be clean."""
    problems: list[str] = []
    path = SITE_ROOT / "ota" / "certificates.json"
    if not path.exists():
        return ["ota/certificates.json is missing; the install cards would fall back silently"]
    try:
        document = json.loads(path.read_text(encoding="utf-8"))
    except json.JSONDecodeError as error:
        return [f"ota/certificates.json is not valid JSON: {error}"]
    if not document.get("generated_at"):
        problems.append("ota/certificates.json has no generated_at")
    certificates = document.get("certificates")
    if not isinstance(certificates, list):
        return problems + ["ota/certificates.json has no certificates array"]
    for index, entry in enumerate(certificates):
        if not isinstance(entry, dict):
            problems.append(f"ota/certificates.json entry {index} is not an object")
            continue
        unknown = set(entry) - RECORD_FIELDS
        if unknown:
            problems.append(
                f"ota/certificates.json entry {index} carries unpublished field(s): "
                + ", ".join(sorted(unknown)))
        leaked = [key for key in entry if any(hint in key.lower() for hint in SECRET_HINTS)]
        if leaked:
            problems.append(
                f"ota/certificates.json entry {index} looks like it holds a secret: "
                + ", ".join(sorted(leaked)))
        if entry.get("status") not in RECORD_STATUSES:
            problems.append(
                f"ota/certificates.json entry {index} has status {entry.get('status')!r}, "
                "which is not one of " + ", ".join(sorted(RECORD_STATUSES)))
        if entry.get("status") == "Signed" and not entry.get("installURL"):
            problems.append(
                f"ota/certificates.json entry {index} is Signed but offers no install URL")
        if entry.get("installURL") and not entry["installURL"].startswith("itms-services://"):
            problems.append(
                f"ota/certificates.json entry {index} installURL is not an itms-services link")
    return problems


def check_feed() -> list[str]:
    """The site's own feed is what a fresh install adds as its first source."""
    path = SITE_ROOT / "app-repo.json"
    if not path.exists():
        return ["app-repo.json is missing; a fresh install would have no default source"]
    try:
        feed = json.loads(path.read_text(encoding="utf-8"))
    except json.JSONDecodeError as error:
        return [f"app-repo.json is not valid JSON: {error}"]
    problems: list[str] = []
    if not feed.get("format"):
        problems.append("app-repo.json has no format marker")
    apps = feed.get("apps")
    if not isinstance(apps, list) or not apps:
        return problems + ["app-repo.json lists no apps"]
    for index, app in enumerate(apps):
        if not app.get("bundleIdentifier"):
            problems.append(f"app-repo.json app {index} has no bundleIdentifier")
        for key in ("downloadURL", "tipaURL"):
            address = app.get(key, "")
            if address and not address.startswith("https://"):
                problems.append(f"app-repo.json app {index} {key} is not HTTPS")
        digest = app.get("sha256", "")
        if digest and not HEX64.match(digest.lower()):
            problems.append(f"app-repo.json app {index} sha256 is not a digest")
        if app.get("size") and not isinstance(app["size"], int):
            problems.append(f"app-repo.json app {index} size is not a number of bytes")
    return problems


def main() -> int:
    problems = (check_links() + check_sitemap() + check_digests()
                + check_published_record() + check_feed() + check_stray_files())
    if problems:
        for problem in problems:
            print(f"check_pages_artifacts: {problem}")
        return 1
    published = sum(1 for path in SITE_ROOT.rglob("*") if path.is_file())
    print(
        f"check_pages_artifacts: OK ({len(pages())} page(s) linked and listed, "
        f"{published} file(s) publishable with no stray output, digests well formed, "
        f"certificate record and default feed publishable)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
