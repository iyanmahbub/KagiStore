#!/usr/bin/env python3
"""Dependency-free checks for the static storefront and published metadata."""
from __future__ import annotations

import json
import re
import shutil
import subprocess
import sys
import tempfile
from html.parser import HTMLParser
from pathlib import Path
from urllib.parse import urlsplit

ROOT = Path(__file__).resolve().parent.parent
SITE = ROOT / "docs/website"
HANDOFF_TEMPLATE = re.compile(r"(?:\$\{[^}]+\}|[A-Za-z][A-Za-z0-9+.-]*)://install\?url=")


class PageParser(HTMLParser):
    def __init__(self, path: Path) -> None:
        super().__init__(convert_charrefs=True)
        self.path = path
        self.links: list[str] = []
        self.inline_scripts: list[str] = []
        self._script_open = False
        self._script_chunks: list[str] = []

    def handle_starttag(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        values = dict(attrs)
        for key in ("href", "src"):
            value = values.get(key)
            if value:
                self.links.append(value)
        if tag.lower() == "script" and not values.get("src"):
            self._script_open = True
            self._script_chunks = []

    def handle_endtag(self, tag: str) -> None:
        if tag.lower() == "script" and self._script_open:
            self.inline_scripts.append("".join(self._script_chunks))
            self._script_open = False

    def handle_data(self, data: str) -> None:
        if self._script_open:
            self._script_chunks.append(data)


def valid_https(value: object) -> bool:
    if not isinstance(value, str) or not value:
        return False
    try:
        parts = urlsplit(value)
    except ValueError:
        return False
    return parts.scheme == "https" and bool(parts.netloc) and parts.username is None and parts.password is None


def check_feed(path: Path) -> list[str]:
    issues: list[str] = []
    try:
        feed = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as error:
        return [f"{path.relative_to(ROOT)}: invalid JSON: {error}"]
    label = path.relative_to(ROOT).as_posix()
    if not isinstance(feed, dict) or not isinstance(feed.get("apps"), list):
        return [f"{label}: expected an object with an apps array"]
    for index, app in enumerate(feed["apps"]):
        prefix = f"{label}: apps[{index}]"
        if not isinstance(app, dict):
            issues.append(f"{prefix} must be an object")
            continue
        for field in ("name", "bundleIdentifier"):
            if not isinstance(app.get(field), str) or not app[field].strip():
                issues.append(f"{prefix}.{field} must be a non-empty string")
        for field in ("iconURL", "downloadURL", "manifestURL"):
            if field in app and app[field] is not None and not valid_https(app[field]):
                issues.append(f"{prefix}.{field} must be an HTTPS URL")
        if "versions" in app:
            if not isinstance(app["versions"], list):
                issues.append(f"{prefix}.versions must be an array")
            else:
                for version_index, version in enumerate(app["versions"]):
                    version_prefix = f"{prefix}.versions[{version_index}]"
                    if not isinstance(version, dict):
                        issues.append(f"{version_prefix} must be an object")
                        continue
                    for field in ("version", "downloadURL", "manifestURL", "sha256"):
                        if not isinstance(version.get(field), str) or not version[field]:
                            issues.append(f"{version_prefix}.{field} must be a non-empty string")
                    digest = version.get("sha256")
                    if isinstance(digest, str) and not re.fullmatch(r"[a-fA-F0-9]{64}", digest):
                        issues.append(f"{version_prefix}.sha256 must contain 64 hexadecimal characters")
                    for field in ("downloadURL", "manifestURL"):
                        if field in version and not valid_https(version[field]):
                            issues.append(f"{version_prefix}.{field} must be an HTTPS URL")
    return issues


def check_checksums(path: Path) -> list[str]:
    issues: list[str] = []
    label = path.relative_to(ROOT).as_posix()
    try:
        manifest = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as error:
        return [f"{label}: invalid JSON: {error}"]
    if not isinstance(manifest, dict):
        return [f"{label}: expected a JSON object"]
    if manifest.get("schemaVersion") != 2:
        issues.append(f"{label}.schemaVersion must be 2")
    if not isinstance(manifest.get("repository"), str) or not re.fullmatch(
        r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", manifest.get("repository", "")
    ):
        issues.append(f"{label}.repository must be owner/repository")
    if manifest.get("updatedAt") is not None and not isinstance(manifest.get("updatedAt"), str):
        issues.append(f"{label}.updatedAt must be a string or null")
    channels = manifest.get("channels")
    if not isinstance(channels, dict):
        issues.append(f"{label}.channels must be an object")
    else:
        for name in ("stable", "beta", "nightly"):
            entry = channels.get(name)
            if not isinstance(entry, dict) or entry.get("channel") != name:
                issues.append(f"{label}.channels.{name} must identify its matching channel")
            elif entry.get("release") is not None and not isinstance(entry["release"], dict):
                issues.append(f"{label}.channels.{name}.release must be an object or null")
    releases = manifest.get("releases")
    if not isinstance(releases, list):
        issues.append(f"{label}.releases must be an array")
    else:
        for index, release in enumerate(releases):
            prefix = f"{label}.releases[{index}]"
            if not isinstance(release, dict):
                issues.append(f"{prefix} must be an object")
                continue
            for field in ("tag", "version", "name", "downloadURL", "manifestURL", "sha256", "channel"):
                if not isinstance(release.get(field), str) or not release[field]:
                    issues.append(f"{prefix}.{field} must be a non-empty string")
            digest = release.get("sha256")
            if isinstance(digest, str) and not re.fullmatch(r"[a-fA-F0-9]{64}", digest):
                issues.append(f"{prefix}.sha256 must contain 64 hexadecimal characters")
            channel = release.get("channel")
            if not isinstance(channel, str) or channel not in {"stable", "beta", "rc", "nightly", "dev"}:
                issues.append(f"{prefix}.channel is not a supported release channel")
            for field in ("downloadURL", "manifestURL"):
                if field in release and not valid_https(release[field]):
                    issues.append(f"{prefix}.{field} must be an HTTPS URL")
            if "size" in release and (not isinstance(release["size"], int) or release["size"] < 0):
                issues.append(f"{prefix}.size must be a non-negative integer")
    return issues


def main() -> int:
    issues: list[str] = []
    pages = sorted(SITE.rglob("*.html"))
    for page in pages:
        parser = PageParser(page)
        try:
            parser.feed(page.read_text(encoding="utf-8"))
            parser.close()
        except (OSError, ValueError) as error:
            issues.append(f"{page.relative_to(ROOT)}: HTML parse failed: {error}")
            continue
        for reference in parser.links:
            parts = urlsplit(reference)
            if not reference or parts.scheme or reference.startswith(("#", "//", "data:")):
                continue
            target = (page.parent / parts.path).resolve()
            if not target.is_relative_to(SITE.resolve()):
                issues.append(f"{page.relative_to(ROOT)}: asset link escapes docs/website: {reference}")
            elif not target.exists():
                issues.append(f"{page.relative_to(ROOT)}: missing relative asset {reference}")
        for index, source in enumerate(parser.inline_scripts):
            if source.strip():
                issues.extend(check_javascript(source, f"{page.relative_to(ROOT)} inline script {index + 1}"))

    javascript_files = sorted(SITE.rglob("*.js"))
    for script in javascript_files:
        try:
            source = script.read_text(encoding="utf-8")
        except OSError as error:
            issues.append(f"{script.relative_to(ROOT)}: could not read JavaScript: {error}")
            continue
        issues.extend(check_javascript(source, script.relative_to(ROOT).as_posix()))
    if not any(HANDOFF_TEMPLATE.search(script.read_text(encoding="utf-8")) for script in javascript_files):
        issues.append("docs/website: no kagistore://install?url= handoff template found")

    issues.extend(check_feed(SITE / "app-repo.json"))
    issues.extend(check_checksums(SITE / "checksums.json"))
    if issues:
        for issue in issues:
            print(f"ERROR: {issue}", file=sys.stderr)
        return 1
    print(f"Website verification passed ({len(pages)} HTML pages, {len(javascript_files)} JavaScript files).")
    return 0


def check_javascript(source: str, label: str) -> list[str]:
    node = shutil.which("node")
    if not node:
        return [f"{label}: Node.js is required to syntax-check storefront JavaScript"]
    with tempfile.NamedTemporaryFile("w", encoding="utf-8", suffix=".js") as temporary:
        temporary.write(source)
        temporary.flush()
        result = subprocess.run([node, "--check", temporary.name], text=True, capture_output=True, check=False)
    if result.returncode:
        detail = (result.stderr or result.stdout).strip().replace(temporary.name, label)
        return [f"{label}: JavaScript syntax error: {detail}"]
    return []


if __name__ == "__main__":
    raise SystemExit(main())
