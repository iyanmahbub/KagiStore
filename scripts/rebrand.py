#!/usr/bin/env python3
"""Generate shared branding settings, asset metadata, and eligible Swift headers."""

from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path
from urllib.parse import quote, urlparse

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
# Explicit exclusions: vendored sources, generated build trees, and license files.
SKIP_DIR_NAMES = {"Dependencies", "Vendor", "ThirdParty", "Pods", "build", "DerivedData"}
SKIP_FILE_NAMES = {"LICENSE", "LICENSE.txt", "NOTICE", "COPYING"}
PROTECTED_LICENSE_MARKERS = (
    "SPDX-License-Identifier:",
    "Licensed under the Apache License",
    "Licensed under the MIT License",
    "Licensed under the BSD License",
    "Permission is hereby granted, free of charge",
    "Permission to use, copy, modify, and/or distribute",
    "Redistribution and use in source and binary forms",
    "ISC License",
    "third-party attribution",
    "third party attribution",
)
FIELDS = {
    "repository_owner": ("APP_REPOSITORY_OWNER", re.compile(r"^[A-Za-z0-9-]{1,39}$")),
    "repository_slug": ("APP_REPOSITORY_SLUG", re.compile(r"^[A-Za-z0-9._-]{1,100}$")),
    "repository_url": ("APP_REPOSITORY_URL", None),
    "website_url": ("APP_WEBSITE_URL", None),
    "display_name": ("APP_DISPLAY_NAME", re.compile(r"^[A-Za-z0-9][A-Za-z0-9 ._-]{0,63}$")),
    "product_name": ("APP_PRODUCT_NAME", re.compile(r"^[A-Za-z0-9][A-Za-z0-9 ._-]{0,63}$")),
    "copyright_holder": ("APP_COPYRIGHT_HOLDER", re.compile(r"^[A-Za-z0-9][A-Za-z0-9 ._-]{0,63}$")),
    "copyright_year": ("APP_COPYRIGHT_YEAR", re.compile(r"^20[0-9]{2}$")),
    "url_scheme": ("URL_SCHEME", re.compile(r"^[a-z][a-z0-9+.-]{1,31}$")),
    "bundle_identifier": ("APP_BUNDLE_ID_BASE", re.compile(r"^[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+$")),
    "entitlements_prefix": ("APP_GROUP_ID", re.compile(r"^group\.[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+$")),
    "ipa_filename": ("APP_IPA_FILENAME", re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]*\.ipa$")),
    "app_icon_name": ("APP_ICON_NAME", re.compile(r"^[A-Za-z][A-Za-z0-9_-]{0,63}$")),
    "app_icon_filename": ("APP_ICON_FILENAME", re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]*\.png$")),
    "accent_color_hex": ("APP_ACCENT_COLOR_HEX", re.compile(r"^#[0-9A-Fa-f]{6}$")),
}
EXPECTED_MANIFEST_KEYS = set(FIELDS) | {"asset_catalog_path"}
REQUIRED_BRANDING_REFERENCES = {
    "project.yml": ("PRODUCT_NAME: $(APP_PRODUCT_NAME)", "ASSETCATALOG_COMPILER_APPICON_NAME: $(APP_ICON_NAME)", "PRODUCT_BUNDLE_IDENTIFIER: $(APP_BUNDLE_ID)"),
    "config/Shared.xcconfig": ('#include "Branding.xcconfig"', "APP_REPOSITORY_FEED_URL = $(APP_WEBSITE_URL)/source.json"),
    "KagiStore/Resources/Info.plist": ("$(APP_DISPLAY_NAME)", "$(URL_SCHEME)", "$(APP_GROUP_ID)", "$(APP_REPOSITORY_URL)"),
    "Extensions/Share/Info.plist": ("$(APP_DISPLAY_NAME)", "$(URL_SCHEME)", "$(APP_GROUP_ID)", "$(APP_REPOSITORY_URL)"),
    "Extensions/Widgets/Info.plist": ("$(APP_DISPLAY_NAME)", "$(URL_SCHEME)", "$(APP_GROUP_ID)", "$(APP_REPOSITORY_URL)"),
    "KagiStore/Resources/KagiStore.entitlements": ("$(APP_GROUP_ID)",),
    "Extensions/Share/KagiStoreShare.entitlements": ("$(APP_GROUP_ID)",),
    "Extensions/Widgets/KagiStoreWidgets.entitlements": ("$(APP_GROUP_ID)",),
}


def validate_reference_templates() -> None:
    for relative, expected_values in REQUIRED_BRANDING_REFERENCES.items():
        text = (ROOT / relative).read_text(encoding="utf-8")
        if any(value not in text for value in expected_values):
            raise ValueError(f"branding placeholders are missing from {relative}")


def read_manifest(manifest_path: Path) -> dict[str, str]:
    data = json.loads(manifest_path.read_text(encoding="utf-8"))
    if not isinstance(data, dict) or set(data) != EXPECTED_MANIFEST_KEYS:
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
                raise ValueError(f"{key} must be an HTTPS URL without query or fragment")
    expected_repo_path = f"/{data['repository_owner']}/{data['repository_slug']}"
    repository = urlparse(data["repository_url"])
    website = urlparse(data["website_url"])
    if repository.netloc != "github.com" or repository.path.rstrip("/") != expected_repo_path:
        raise ValueError("repository_url must match the configured owner and slug")
    if (
        website.netloc != f"{data['repository_owner']}.github.io"
        or website.path.rstrip("/") != f"/{data['repository_slug']}"
    ):
        raise ValueError("website_url must match the configured repository slug")
    asset_path = data["asset_catalog_path"]
    if (
        not isinstance(asset_path, str)
        or not asset_path
        or Path(asset_path).is_absolute()
        or ".." in Path(asset_path).parts
        or not asset_path.startswith("KagiStore/Resources/")
    ):
        raise ValueError("asset_catalog_path must be a safe app resource path")
    if not data["entitlements_prefix"].startswith("group." + data["bundle_identifier"].split(".", 1)[0] + "."):
        raise ValueError("entitlements_prefix must share the app identifier namespace")
    return data


def render(manifest_path: Path) -> str:
    data = read_manifest(manifest_path)
    settings = [
        f"{setting} = {data[key].removeprefix('#') if key == 'accent_color_hex' else data[key]}"
        for key, (setting, _) in FIELDS.items()
    ]
    settings.append(f"APP_ASSET_CATALOG_PATH = {data['asset_catalog_path']}")
    return "".join(f"{line}\n" for line in settings)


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


def render_header(path: Path, data: dict[str, str]) -> str:
    return "\n".join((
        "//",
        f"//  {path.name}",
        f"//  {target_name(path)}",
        "//",
        f"//  Copyright © {data['copyright_year']} {data['copyright_holder']}. All rights reserved.",
        "//",
        "",
    ))


def has_protected_license_header(text: str) -> bool:
    opening = "\n".join(text.splitlines()[:24])
    if any(marker.casefold() in opening.casefold() for marker in PROTECTED_LICENSE_MARKERS):
        return True
    return bool(re.search(r"(?im)^\s*//\s*Copyright\s+\(c\)\s+(?!KagiStore\b)", opening))


def is_excluded(path: Path) -> bool:
    return path.name in SKIP_FILE_NAMES or any(part in SKIP_DIR_NAMES for part in path.parts)


def header_updates(data: dict[str, str]) -> dict[Path, str]:
    updates: dict[Path, str] = {}
    source_paths = sorted(
        path
        for root in SOURCE_ROOTS
        for path in (ROOT / root).rglob("*.swift")
        if path.is_file() and not is_excluded(path.relative_to(ROOT))
    )
    for path in source_paths:
        relative = path.relative_to(ROOT)
        text = path.read_text(encoding="utf-8")
        if has_protected_license_header(text):
            continue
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
        elif lines and lines[0].strip() == "// Copyright (c) KagiStore. All rights reserved.":
            lines = lines[1:]
        expected = prefix + render_header(relative, data) + "".join(lines)
        if expected != text:
            updates[path] = expected
    return updates


def asset_outputs(data: dict[str, str]) -> dict[Path, str]:
    catalog = ROOT / data["asset_catalog_path"]
    r, g, b = (int(data["accent_color_hex"][index:index + 2], 16) / 255 for index in (1, 3, 5))
    accent = {
        "colors": [{"color": {"color-space": "srgb", "components": {
            "alpha": "1.000", "blue": f"{b:.3f}", "green": f"{g:.3f}", "red": f"{r:.3f}"
        }}, "idiom": "universal"}],
        "info": {"author": "xcode", "version": 1},
    }
    icon = {
        "images": [{
            "filename": data["app_icon_filename"],
            "idiom": "universal",
            "platform": "ios",
            "size": "1024x1024",
        }],
        "info": {"author": "xcode", "version": 1},
    }
    repository = data["repository_url"].rstrip("/")
    website = data["website_url"].rstrip("/")
    branding = {
        "displayName": data["display_name"],
        "productName": data["product_name"],
        "installLabel": f"Install {data['display_name']}",
        "downloadLabel": f"Download {data['ipa_filename']}",
        "repositoryOwner": data["repository_owner"],
        "repositorySlug": data["repository_slug"],
        "bundleIdentifier": data["bundle_identifier"],
        "applicationGroupIdentifier": data["entitlements_prefix"],
        "urlScheme": data["url_scheme"],
        "repositoryURL": repository,
        "websiteURL": website,
        "releaseURL": f"{repository}/releases",
        "ipaURL": f"{repository}/releases/latest/download/{data['ipa_filename']}",
        "manifestURL": f"{repository}/releases/latest/download/manifest.plist",
        "otaURL": "itms-services?action=download-manifest&url=" + quote(
            f"{repository}/releases/latest/download/manifest.plist", safe=""
        ),
        "cloneCommand": f"git clone {repository}.git\ncd {data['repository_slug']}\nmake generate & make build",
        "releaseAPIURL": f"https://api.github.com/repos/{data['repository_owner']}/{data['repository_slug']}/releases/latest",
        "feedURL": f"{website}/source.json",
        "readmeURL": f"{repository}/blob/main/README.md",
        "securityURL": f"{repository}/blob/main/SECURITY.md",
        "appIconName": data["app_icon_name"],
        "appIconFilename": data["app_icon_filename"],
        "accentColorHex": data["accent_color_hex"],
    }
    icon_source = catalog / f"{data['app_icon_name']}.appiconset" / data["app_icon_filename"]
    return {
        catalog / "AccentColor.colorset" / "Contents.json": json.dumps(accent, indent=2) + "\n",
        catalog / f"{data['app_icon_name']}.appiconset" / "Contents.json": json.dumps(icon, indent=2) + "\n",
        ROOT / "docs" / "website" / "assets" / "branding.json": json.dumps(branding, indent=2) + "\n",
        ROOT / "docs" / "website" / "assets" / "app-icon.png": icon_source.read_bytes(),
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--manifest", type=Path, default=DEFAULT_MANIFEST)
    parser.add_argument("--output", type=Path, default=DEFAULT_OUTPUT)
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args(argv)
    try:
        data = read_manifest(args.manifest)
        validate_reference_templates()
        outputs = {args.output: render(args.manifest)}
        outputs.update(asset_outputs(data))
        outputs.update(header_updates(data))
    except (OSError, json.JSONDecodeError, ValueError) as error:
        print(f"rebrand: {error}", file=sys.stderr)
        return 1
    if args.check:
        stale = []
        for path, content in outputs.items():
            if not path.exists():
                stale.append(path)
                continue
            current = path.read_bytes() if isinstance(content, bytes) else path.read_text(encoding="utf-8")
            if current != content:
                stale.append(path)
        if stale:
            print("branding outputs need updating; run scripts/rebrand.sh", file=sys.stderr)
            for path in stale:
                print(f" - {path.relative_to(ROOT)}", file=sys.stderr)
            return 1
        return 0
    for path, content in outputs.items():
        path.parent.mkdir(parents=True, exist_ok=True)
        if isinstance(content, bytes):
            path.write_bytes(content)
        else:
            path.write_text(content, encoding="utf-8", newline="\n")
    print(f"Updated {len(outputs) - 1} branding output file(s) and Swift headers")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
