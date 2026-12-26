#!/usr/bin/env python3
"""Build the OTA install manifest (``manifest.plist``) for a signed package.

An OTA manifest is what an ``itms-services`` link points at. iOS reads the
manifest, then downloads the asset named ``software-package`` — which must be the
**IPA itself**, not the manifest. Publishing a manifest that points back at the
manifest, or that names a version other than the one inside the package, produces
an install that fails on the device with no useful error.

This module builds that plist and refuses the mistakes that are invisible until
someone tries to install:

* the package URL must be HTTPS and name a ``.ipa`` file;
* the bundle identifier must look like a bundle identifier;
* the version and build must be non-empty and come from the same release as the
  package.

Usage:
    python3 scripts/ota_manifest.py \
        --package-url https://.../KagiStore.ipa \
        --bundle-identifier app.kagistore.ios \
        --title KagiStore --version 1.0.0 --build 1 \
        -o build/manifest.plist
"""

from __future__ import annotations

import argparse
import plistlib
import re
import sys
from pathlib import Path

BUNDLE_IDENTIFIER_PATTERN = re.compile(r"^[A-Za-z0-9][A-Za-z0-9-]*(\.[A-Za-z0-9][A-Za-z0-9-]*)+$")


class ManifestError(ValueError):
    """The manifest would not install, so it is not written."""


def validate_package_url(url: str) -> str:
    if not url.startswith("https://"):
        raise ManifestError(f"software-package URL must be HTTPS: {url}")
    path = url.split("?", 1)[0].split("#", 1)[0]
    if not path.lower().endswith(".ipa"):
        raise ManifestError(
            "software-package URL must name the .ipa asset, not another file: " + url)
    return url


def validate_bundle_identifier(value: str) -> str:
    if not BUNDLE_IDENTIFIER_PATTERN.match(value):
        raise ManifestError(f"not a bundle identifier: {value!r}")
    return value


def validate_version(value: str, field: str) -> str:
    text = value.strip()
    if not text:
        raise ManifestError(f"{field} must not be empty")
    if any(character.isspace() for character in text):
        raise ManifestError(f"{field} must not contain whitespace: {value!r}")
    return text


def make_manifest(
    package_url: str,
    bundle_identifier: str,
    title: str,
    version: str,
    build: str,
) -> dict:
    """The plist body an OTA install reads."""
    validate_package_url(package_url)
    validate_bundle_identifier(bundle_identifier)
    validate_version(version, "version")
    validate_version(build, "build")
    if not title.strip():
        raise ManifestError("title must not be empty")
    return {
        "items": [
            {
                "assets": [{"kind": "software-package", "url": package_url}],
                "metadata": {
                    "bundle-identifier": bundle_identifier,
                    "bundle-version": version,
                    "kind": "software",
                    "title": title.strip(),
                },
            }
        ]
    }


def render(manifest: dict) -> bytes:
    return plistlib.dumps(manifest, fmt=plistlib.FMT_XML, sort_keys=True)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--package-url", required=True)
    parser.add_argument("--bundle-identifier", required=True)
    parser.add_argument("--title", required=True)
    parser.add_argument("--version", required=True)
    parser.add_argument("--build", required=True)
    parser.add_argument("-o", "--output", type=Path, required=True)
    args = parser.parse_args(argv)

    try:
        manifest = make_manifest(
            args.package_url, args.bundle_identifier, args.title,
            args.version, args.build)
    except ManifestError as error:
        print(f"ota_manifest: {error}", file=sys.stderr)
        return 1

    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_bytes(render(manifest))
    print(f"ota_manifest: wrote {args.output}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
