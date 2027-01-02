#!/usr/bin/env python3
"""Publish a built IPA as a verified release entry.

This is the missing step between ``scripts/build_ipa.sh`` and the website. The
build script produces an ``.ipa``; ``releases.json`` is what the site renders and
what a user is told to download. Nothing connected the two, so a published
artifact could only be described by hand — and a hand-written checksum is a claim,
not a measurement.

The script measures instead:

1. The archive is a zip carrying exactly one ``Payload/<Name>.app`` bundle.
2. That bundle's ``Info.plist`` identifies this project's bundle identifier and
   the version and build being published.
3. The bundle is actually signed: it carries ``_CodeSignature/CodeResources`` and
   an ``embedded.mobileprovision``. An unsigned archive is refused, because the
   only thing that can install it is a signer that would re-sign it anyway.
4. The deployment target is at least this project's minimum, taken from
   ``data/compatibility.json`` so the two files cannot disagree.
5. The SHA-256 and byte size are computed from the file itself.
6. The URL is checked against the same allow-list the release validator enforces,
   by importing it — one rule, not two copies.

Only then is a release entry written, with ``status: "verified"`` and an artifact
carrying ``verified: true``. A failure writes nothing.

Usage:

    python3 scripts/publish_release.py --ipa build/KagiStore.ipa \
        --version 1.0.0 --build 1 --channel adhoc \
        --url https://github.com/iyanmahbub/KagiStore/releases/download/v1.0.0/KagiStore.ipa

    python3 scripts/publish_release.py ... --dry-run     # verify, print, write nothing

Run ``python3 scripts/check_release_metadata.py`` afterwards; it is the gate that
decides whether the result is publishable.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import plistlib
import sys
import zipfile
from dataclasses import dataclass
from datetime import date
from pathlib import Path
from typing import Any

REPO_ROOT = Path(__file__).resolve().parent.parent
RELEASES_PATH = REPO_ROOT / "docs" / "website" / "data" / "releases.json"
COMPATIBILITY_PATH = REPO_ROOT / "docs" / "website" / "data" / "compatibility.json"

#: Build script outputs are not expected above this, and reading a larger file to
#: hash it would only hide a mistake.
MAX_IPA_BYTES = 4 * 1024 * 1024 * 1024


def _release_validator() -> Any:
    """The release validator, imported so URL rules are not duplicated."""
    sys.path.insert(0, str(Path(__file__).resolve().parent))
    import check_release_metadata  # noqa: PLC0415 — imported lazily for path reasons

    return check_release_metadata


@dataclass
class Measurement:
    name: str
    sha256: str
    size_bytes: int
    bundle_identifier: str
    version: str
    build: str
    minimum_ios: str


def _version_tuple(text: str) -> tuple[int, ...]:
    parts: list[int] = []
    for piece in text.split("."):
        digits = "".join(character for character in piece if character.isdigit())
        parts.append(int(digits) if digits else 0)
    return tuple(parts)


def _at_least(candidate: str, minimum: str) -> bool:
    left = _version_tuple(candidate)
    right = _version_tuple(minimum)
    width = max(len(left), len(right))
    left = left + (0,) * (width - len(left))
    right = right + (0,) * (width - len(right))
    return left >= right


def read_identity(ipa: Path, expected_bundle: str) -> tuple[dict[str, str] | None, list[str]]:
    """Reads the bundle identifier, version, build and deployment target from the archive.

    The archive is the authority for what it is. A workflow should not have to be told the
    version of the package it just built, and if it is told, the two must agree.
    """
    if not ipa.is_file():
        return None, [f"no file at {ipa}"]
    try:
        archive = zipfile.ZipFile(ipa)
    except zipfile.BadZipFile:
        return None, ["the package is not a zip archive"]
    with archive:
        names = archive.namelist()
        apps = sorted(
            {
                name.split("/")[1]
                for name in names
                if name.startswith("Payload/") and name.count("/") >= 2
                and name.split("/")[1].endswith(".app")
            })
        if len(apps) != 1:
            return None, [
                f"the package must contain exactly one Payload/…app bundle, found {len(apps)}"]
        plist_name = f"Payload/{apps[0]}/Info.plist"
        if plist_name not in names:
            return None, [f"{plist_name} is missing"]
        try:
            info = plistlib.loads(archive.read(plist_name))
        except Exception as error:  # noqa: BLE001 — any parse failure is the same answer
            return None, [f"{plist_name} is unreadable: {error}"]
    fields = {
        "bundleIdentifier": str(info.get("CFBundleIdentifier", "")),
        "version": str(info.get("CFBundleShortVersionString", "")),
        "build": str(info.get("CFBundleVersion", "")),
        "minimumOSVersion": str(info.get("MinimumOSVersion", "")),
    }
    problems: list[str] = []
    if fields["bundleIdentifier"] != expected_bundle:
        problems.append(
            f"the package is {fields['bundleIdentifier']!r}, not {expected_bundle!r}")
    for key in ("version", "build", "minimumOSVersion"):
        if not fields[key]:
            problems.append(f"the package declares no {key}")
    return (fields if not problems else None), problems


def remove_artifact(metadata: dict[str, Any], url: str) -> tuple[dict[str, Any], bool]:
    """Withdraws one artifact, keeping every other release untouched.

    Rollback for a bad publish is usually a revert, but a revert cannot withdraw a single
    artifact from a release that is otherwise sound. An entry left with no verified
    artifact stops claiming to be verified.
    """
    updated = json.loads(json.dumps(metadata))
    changed = False
    for entry in updated.get("releases", []):
        artifacts = entry.get("artifacts", [])
        kept = [item for item in artifacts if item.get("url") != url]
        if len(kept) != len(artifacts):
            changed = True
            entry["artifacts"] = kept
            if not any(item.get("verified") for item in kept):
                entry["status"] = "unverified"
    return updated, changed


def measure(
    ipa: Path, expected_bundle: str, version: str, build: str, minimum_ios: str
) -> tuple[Measurement | None, list[str]]:
    """Reads the archive and returns what it proves, or every reason it does not."""
    problems: list[str] = []
    if not ipa.is_file():
        return None, [f"no file at {ipa}"]
    if ipa.suffix.lower() != ".ipa":
        problems.append(f"{ipa.name} is not an .ipa")
    size = ipa.stat().st_size
    if size == 0:
        return None, ["the package is empty"]
    if size > MAX_IPA_BYTES:
        return None, [f"the package is {size} bytes, larger than {MAX_IPA_BYTES}"]

    try:
        archive = zipfile.ZipFile(ipa)
    except zipfile.BadZipFile:
        return None, ["the package is not a zip archive"]

    with archive:
        names = archive.namelist()
        apps = sorted(
            {
                name.split("/")[1]
                for name in names
                if name.startswith("Payload/") and name.count("/") >= 2
                and name.split("/")[1].endswith(".app")
            }
        )
        if len(apps) != 1:
            problems.append(
                f"the package must contain exactly one Payload/…app bundle, found {len(apps)}"
            )
            return None, problems
        app = f"Payload/{apps[0]}"
        plist_name = f"{app}/Info.plist"
        if plist_name not in names:
            return None, [f"{plist_name} is missing"]
        try:
            info = plistlib.loads(archive.read(plist_name))
        except Exception as error:  # noqa: BLE001 — any parse failure is the same answer
            return None, [f"{plist_name} is unreadable: {error}"]

        bundle_identifier = info.get("CFBundleIdentifier")
        if bundle_identifier != expected_bundle:
            problems.append(
                f"the package is {bundle_identifier!r}, not {expected_bundle!r}"
            )
        if info.get("CFBundleShortVersionString") != version:
            problems.append(
                "the package's version is "
                f"{info.get('CFBundleShortVersionString')!r}, not {version!r}"
            )
        if info.get("CFBundleVersion") != build:
            problems.append(
                f"the package's build is {info.get('CFBundleVersion')!r}, not {build!r}"
            )
        package_minimum = info.get("MinimumOSVersion")
        if not isinstance(package_minimum, str) or not package_minimum:
            problems.append("the package declares no MinimumOSVersion")
        elif not _at_least(package_minimum, minimum_ios):
            problems.append(
                f"the package needs iOS {package_minimum}, below this project's {minimum_ios}"
            )

        if f"{app}/_CodeSignature/CodeResources" not in names:
            problems.append("the bundle is not signed: no _CodeSignature/CodeResources")
        if f"{app}/embedded.mobileprovision" not in names:
            problems.append("the bundle carries no embedded.mobileprovision")

    if problems:
        return None, problems

    digest = hashlib.sha256()
    with ipa.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return (
        Measurement(
            name=ipa.name,
            sha256=digest.hexdigest(),
            size_bytes=size,
            bundle_identifier=expected_bundle,
            version=version,
            build=build,
            minimum_ios=minimum_ios,
        ),
        [],
    )


def apply_release(
    metadata: dict[str, Any],
    measurement: Measurement,
    url: str,
    channel: str,
    notes: list[str],
    today: str,
) -> dict[str, Any]:
    """Returns the metadata with this release published. Does not mutate the input."""
    updated = json.loads(json.dumps(metadata))
    releases = updated.setdefault("releases", [])
    entry = next(
        (
            item
            for item in releases
            if str(item.get("version")) == measurement.version
            and str(item.get("build")) == measurement.build
        ),
        None,
    )
    artifact = {
        "name": url.rsplit("/", 1)[-1] or measurement.name,
        "kind": "ipa",
        "url": url,
        "sha256": measurement.sha256,
        "sizeBytes": measurement.size_bytes,
        "verified": True,
    }
    if entry is None:
        entry = {
            "version": measurement.version,
            "build": measurement.build,
            "date": today,
            "channel": channel,
            "status": "verified",
            "summary": (
                f"KagiStore {measurement.version} ({measurement.build}) published as a "
                "verified package."
            ),
            "notes": notes or ["Published with scripts/publish_release.py."],
            "requirements": [],
            "artifacts": [artifact],
        }
        releases.append(entry)
    else:
        entry["status"] = "verified"
        entry["channel"] = channel
        artifacts = [item for item in entry.get("artifacts", []) if item.get("url") != url]
        artifacts.append(artifact)
        entry["artifacts"] = artifacts
        if notes:
            entry["notes"] = notes
    return updated


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--ipa", type=Path, help="the built package to publish")
    parser.add_argument("--version", help="defaults to the archive's own version")
    parser.add_argument("--build", help="defaults to the archive's own build")
    parser.add_argument(
        "--from-archive", action="store_true",
        help="read version and build from the package instead of being told them")
    parser.add_argument(
        "--tag",
        help="the release tag being published; a v<version> tag must agree with the package")
    parser.add_argument("--date", help="ISO date for a new entry; defaults to today")
    parser.add_argument(
        "--remove-url",
        help="withdraw a previously published artifact URL and exit; nothing else changes")
    parser.add_argument("--channel", choices=sorted(["testflight", "adhoc", "ota", "development"]))
    parser.add_argument("--url")
    parser.add_argument("--note", action="append", default=[], help="repeatable")
    parser.add_argument("--metadata", type=Path, default=RELEASES_PATH)
    parser.add_argument("--dry-run", action="store_true")
    arguments = parser.parse_args(argv)

    metadata = json.loads(arguments.metadata.read_text())
    compatibility = json.loads(COMPATIBILITY_PATH.read_text())
    expected_bundle = metadata.get("bundleIdentifier")
    minimum_ios = str(compatibility.get("ios", {}).get("minimum", "17.0"))

    if arguments.remove_url:
        updated, changed = remove_artifact(metadata, arguments.remove_url)
        if not changed:
            print("publish_release: that URL is not published; nothing to do", file=sys.stderr)
            return 0
        rendered = json.dumps(updated, indent=2, ensure_ascii=False) + "\n"
        if arguments.dry_run:
            print(rendered)
            return 0
        arguments.metadata.write_text(rendered)
        print(f"publish_release: withdrew {arguments.remove_url}")
        return 0

    if arguments.ipa is None:
        print("publish_release: --ipa is required unless --remove-url is given", file=sys.stderr)
        return 1
    if not arguments.channel or not arguments.url:
        print("publish_release: --channel and --url are required when publishing", file=sys.stderr)
        return 1

    if arguments.from_archive or not (arguments.version and arguments.build):
        identity, problems = read_identity(arguments.ipa, expected_bundle)
        if identity is None:
            for problem in problems:
                print(f"publish_release: {problem}", file=sys.stderr)
            return 1
        if arguments.version and arguments.version != identity["version"]:
            print(
                "publish_release: --version disagrees with the package "
                f"({identity['version']})", file=sys.stderr)
            return 1
        if arguments.build and arguments.build != identity["build"]:
            print(
                "publish_release: --build disagrees with the package "
                f"({identity['build']})", file=sys.stderr)
            return 1
        arguments.version = identity["version"]
        arguments.build = identity["build"]

    if arguments.tag:
        tag_version = arguments.tag[1:] if arguments.tag.startswith("v") else arguments.tag
        if tag_version != arguments.version:
            print(
                f"publish_release: tag {arguments.tag} names {tag_version}, "
                f"the package is {arguments.version}", file=sys.stderr)
            return 1

    validator = _release_validator()
    url_problem = validator.check_url(arguments.url)
    if url_problem:
        print(f"publish_release: {url_problem}", file=sys.stderr)
        return 1

    measurement, problems = measure(
        arguments.ipa, expected_bundle, arguments.version, arguments.build, minimum_ios
    )
    if measurement is None:
        for problem in problems:
            print(f"publish_release: {problem}", file=sys.stderr)
        return 1

    updated = apply_release(
        metadata,
        measurement,
        arguments.url,
        arguments.channel,
        arguments.note,
        arguments.date or date.today().isoformat(),
    )
    rendered = json.dumps(updated, indent=2, ensure_ascii=False) + "\n"
    if arguments.dry_run:
        print(rendered)
        return 0
    arguments.metadata.write_text(rendered)
    print(
        f"publish_release: {measurement.name} {measurement.version} ({measurement.build}) "
        f"sha256 {measurement.sha256[:16]}… {measurement.size_bytes} bytes"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
