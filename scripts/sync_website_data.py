#!/usr/bin/env python3
"""Synchronise the site's feeds and release metadata before a deployment.

Three files have to agree before the site is published:

* ``data/releases.json`` — the release record the pages render;
* ``source.json`` — the feed format other stores read;
* ``app-repo.json`` — the canonical feed KagiStore itself adds on a first launch.

This script reads the release record, takes the package size and digest when a
package is supplied, and writes the two feeds from that single reading. It does
not invent a version, a date or a digest: when a value is missing the feed says so
in the same words the site uses, and ``--check`` reports the drift instead of
rewriting the file.

Usage:
    python3 scripts/sync_website_data.py --check
    python3 scripts/sync_website_data.py --package build/KagiStore.ipa
    python3 scripts/sync_website_data.py --version 1.2.0 --notes-file notes.md

Exit codes: 0 in sync (or ``--check`` clean), 1 out of sync, 2 bad arguments.
"""

from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import importlib.util
import json
import sys
from pathlib import Path
from typing import Any

REPO_ROOT = Path(__file__).resolve().parent.parent
SITE_ROOT = REPO_ROOT / "docs" / "website"
RELEASES_PATH = SITE_ROOT / "data" / "releases.json"
SOURCE_PATH = SITE_ROOT / "source.json"
APP_REPO_PATH = SITE_ROOT / "app-repo.json"
BRANDING_PATH = SITE_ROOT / "assets" / "branding.json"

FEED_FORMAT = "kagistore-source-v1"

#: Fields that carry a clock. ``--check`` compares everything else, so a run at a
#: different minute does not look like a content change.
CLOCK_FIELDS = {"generatedAt", "date", "versionDate", "checkedAt"}


def _feed_module():
    """Imports ``scripts/generate_feed.py``.

    ``source.json`` has exactly one builder. This script decides *what* the feed
    says; the shape stays with the module that has always written it, so the two
    cannot drift into two slightly different feeds.
    """
    spec = importlib.util.spec_from_file_location(
        "kagistore_generate_feed", REPO_ROOT / "scripts" / "generate_feed.py")
    module = importlib.util.module_from_spec(spec)
    assert spec.loader is not None
    spec.loader.exec_module(module)
    return module


def log(message: str) -> None:
    print(f"sync_website_data: {message}", flush=True)


def read_json(path: Path) -> dict[str, Any]:
    return json.loads(path.read_text(encoding="utf-8"))


def branding() -> dict[str, Any]:
    return read_json(BRANDING_PATH)


def release_record() -> dict[str, Any]:
    document = read_json(RELEASES_PATH)
    releases = document.get("releases")
    if not isinstance(releases, list) or not releases:
        raise SystemExit("sync_website_data: data/releases.json has no releases")
    return document


def latest_release(document: dict[str, Any]) -> dict[str, Any]:
    releases = [release for release in document["releases"] if isinstance(release, dict)]
    releases.sort(key=lambda release: str(release.get("date", "")), reverse=True)
    return releases[0]


def package_figures(path: Path) -> tuple[int, str]:
    digest = hashlib.sha256()
    size = 0
    with path.open("rb") as handle:
        for block in iter(lambda: handle.read(1 << 20), b""):
            digest.update(block)
            size += len(block)
    return size, digest.hexdigest()


def strip_clock(value: Any) -> Any:
    if isinstance(value, dict):
        return {key: strip_clock(item) for key, item in value.items() if key not in CLOCK_FIELDS}
    if isinstance(value, list):
        return [strip_clock(item) for item in value]
    return value


def build_app_repo(
    release: dict[str, Any],
    brand: dict[str, Any],
    size: int,
    sha256: str,
    version: str,
    date: str,
    notes: list[str],
) -> dict[str, Any]:
    """The canonical feed KagiStore adds on a first launch.

    It carries the release record the site renders — version, notes, both package
    addresses and the digest — so the app and the site cannot disagree about what
    the current release is.
    """
    site = str(brand.get("websiteURL") or brand.get("website_url") or "").rstrip("/")
    repository = str(brand.get("repositoryURL") or brand.get("repository_url") or "").rstrip("/")
    display = brand.get("displayName") or brand.get("display_name") or "KagiStore"
    bundle = brand.get("bundleIdentifier") or brand.get("bundle_identifier")
    package_name = "KagiStore.ipa"
    icon = f"{site}/assets/app-icon.png"
    ipa_url = f"{repository}/releases/latest/download/{package_name}"
    tipa_url = f"{repository}/releases/latest/download/KagiStore.tipa"
    release_index = f"{repository}/releases"

    app_entry = {
        "name": display,
        "bundleIdentifier": bundle,
        "developerName": "KagiStore Contributors",
        "subtitle": "On-device app store with merged sources",
        "description": (
            "Merge source feeds into one catalog, sign with certificates you "
            "control, and install packages over a loopback tunnel, OTA manifests, "
            "or file export."),
        "iconURL": icon,
        "category": "utilities",
        "version": version,
        "versionDate": date,
        "downloadURL": ipa_url,
        "tipaURL": tipa_url,
        "size": size,
        "sha256": sha256,
        "website": repository,
        "releaseNotes": notes,
    }
    news = [
        {
            "title": f"{display} {version} is available",
            "identifier": f"news-{version}",
            "caption": f"Release notes for {display} {version}.",
            "date": date,
            "url": release_index,
        }
    ]
    return {
        "format": FEED_FORMAT,
        "generatedAt": dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "name": display,
        "identifier": f"{bundle}.feed",
        "description": (
            f"The canonical feed for {display}. KagiStore adds this address on a "
            "first launch; it is the same release record the site renders."),
        "iconURL": icon,
        "website": f"{site}/",
        "repository": repository,
        "channel": str(release.get("channel") or "source"),
        "news": news,
        "apps": [app_entry],
    }


def render(document: dict[str, Any]) -> str:
    return json.dumps(document, indent=2, ensure_ascii=False, sort_keys=True) + "\n"


def notes_from_args(args: argparse.Namespace, release: dict[str, Any]) -> list[str]:
    if args.notes_file:
        text = Path(args.notes_file).read_text(encoding="utf-8")
        notes = [
            line.strip().lstrip("-*").strip()
            for line in text.splitlines()
            if line.strip() and not line.strip().startswith("#")
        ]
        if notes:
            return notes
    existing = release.get("notes")
    if isinstance(existing, list):
        return [str(note) for note in existing]
    summary = release.get("summary")
    return [str(summary)] if summary else []


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(
        description="Sync the site's feeds and release metadata before deploying.")
    parser.add_argument("--package", type=Path, help="the published package, for size and digest")
    parser.add_argument("--version", help="override the version the release record carries")
    parser.add_argument("--date", help="override the release date (YYYY-MM-DD)")
    parser.add_argument("--notes-file", help="release notes, one bullet per line")
    parser.add_argument("--check", action="store_true",
                        help="report drift instead of writing anything")
    args = parser.parse_args(argv[1:])

    document = release_record()
    release = latest_release(document)
    brand = branding()

    version = args.version or str(release.get("version") or "")
    if not version:
        raise SystemExit("sync_website_data: the release record carries no version")
    date = args.date or str(release.get("date") or dt.date.today().isoformat())
    notes = notes_from_args(args, release)

    size = 0
    sha256 = ""
    if args.package:
        if not args.package.is_file():
            raise SystemExit(f"sync_website_data: no such package: {args.package}")
        size, sha256 = package_figures(args.package)
    else:
        artifacts = release.get("artifacts") or []
        for artifact in artifacts:
            if isinstance(artifact, dict) and artifact.get("kind") == "ipa":
                size = int(artifact.get("size") or 0)
                sha256 = str(artifact.get("sha256") or "")

    feed = _feed_module()
    source_text = feed.render(feed.build_feed(version, date, size, sha256))
    app_repo = build_app_repo(release, brand, size, sha256, version, date, notes)

    if args.check:
        problems = []
        expectations = (
            (SOURCE_PATH, json.loads(source_text)),
            (APP_REPO_PATH, app_repo),
        )
        for path, expected in expectations:
            if not path.exists():
                problems.append(f"{path.relative_to(REPO_ROOT)} is missing")
                continue
            try:
                current = read_json(path)
            except json.JSONDecodeError as error:
                problems.append(f"{path.relative_to(REPO_ROOT)} does not parse: {error}")
                continue
            if strip_clock(current) != strip_clock(expected):
                problems.append(f"{path.relative_to(REPO_ROOT)} is out of date")
        if problems:
            for problem in problems:
                log(problem)
            log("run python3 scripts/sync_website_data.py and commit the result")
            return 1
        log("OK")
        return 0

    SOURCE_PATH.write_text(source_text, encoding="utf-8")
    APP_REPO_PATH.write_text(render(app_repo), encoding="utf-8")
    log(f"wrote source.json and app-repo.json for {version}")
    if sha256:
        log(f"package digest {sha256[:16]}… ({size} bytes)")
    else:
        log("no package supplied: the feeds record an empty digest rather than a guess")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
