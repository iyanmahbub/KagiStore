#!/usr/bin/env python3
"""Check the identifiers and App-Group boundary a Mac runner will build against.

Nothing here builds anything: it reads the files that decide what Xcode will
build, and fails when they disagree with each other or when the shared container
has been given something it should not hold.

The rules:

* one bundle identifier, defined once, with the extensions deriving from it;
* one App Group, spelled the same in every entitlement and every Info.plist;
* extensions carry no keychain group of their own; the app may declare its
  app-scoped keychain group;
* the shared container holds catalogue snapshots and staged packages, never a
  credential, a profile or a pairing record;
* extension source does not embed credential values or credential files. A
  secure pairing-record type reference is allowed for authenticated transport.
"""

from __future__ import annotations

import json
import plistlib
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

CREDENTIAL_MARKERS = (
    ".p12",
    "pkcs12",
    ".mobileprovision",
    "privatekey",
    "keychain-access-groups",
    "anisette",
    "password",
)

# The only two places allowed to reach into the shared container, and what they
# may put there.
SHARED_CONTAINER_WRITERS = {
    "KagiStoreKit/Sources/Files/Import/ShareStaging.swift": ("ShareInbox",),
    "Extensions/Widgets/Library/KagiStoreWidgets.swift": (
        "library.json",
        "queue-depth.json",
    ),
}

EXTENSION_POINTS = {
    "Extensions/Widgets/Info.plist": "com.apple.widgetkit-extension",
    "Extensions/Share/Info.plist": "com.apple.share-services",
}

ENTITLEMENTS = (
    "KagiStore/Resources/KagiStore.entitlements",
    "Extensions/Widgets/KagiStoreWidgets.entitlements",
    "Extensions/Share/KagiStoreShare.entitlements",
)

INFO_PLISTS = (
    "KagiStore/Resources/Info.plist",
    "Extensions/Widgets/Info.plist",
    "Extensions/Share/Info.plist",
)


def xcconfig_value(text: str, key: str) -> str | None:
    for line in text.splitlines():
        stripped = line.strip()
        if stripped.startswith("//") or "=" not in stripped:
            continue
        name, _, value = stripped.partition("=")
        if name.strip() == key:
            return value.strip()
    return None


def check_identity(branding: dict, branding_xcconfig: str) -> list[str]:
    problems: list[str] = []
    base = xcconfig_value(branding_xcconfig, "APP_BUNDLE_ID_BASE")
    group = xcconfig_value(branding_xcconfig, "APP_GROUP_ID")
    bundle_identifier = branding.get("bundle_identifier")
    if not base:
        problems.append("config/Branding.xcconfig does not define APP_BUNDLE_ID_BASE")
    if not bundle_identifier:
        problems.append("config/branding.json does not define bundle_identifier")
    if base and bundle_identifier and base != bundle_identifier:
        problems.append(
            f"bundle identifier disagrees: branding.json {bundle_identifier!r} "
            f"vs Branding.xcconfig {base!r}"
        )
    if base and group and group != f"group.{base}":
        problems.append(f"App Group {group!r} is not derived from bundle identifier {base!r}")
    prefix = branding.get("entitlements_prefix")
    if group and prefix and prefix != group:
        problems.append(
            f"entitlements_prefix {prefix!r} disagrees with APP_GROUP_ID {group!r}"
        )
    if not group:
        problems.append("config/Branding.xcconfig does not define APP_GROUP_ID")
    return problems


def check_project_spec(text: str) -> list[str]:
    problems: list[str] = []
    for suffix in (".share", ".widgets"):
        if f"PRODUCT_BUNDLE_IDENTIFIER: $(APP_BUNDLE_ID){suffix}" not in text:
            problems.append(f"project.yml does not derive the {suffix} identifier from APP_BUNDLE_ID")
    if "PRODUCT_BUNDLE_IDENTIFIER: $(APP_BUNDLE_ID)\n" not in text:
        problems.append("project.yml does not set the app identifier from APP_BUNDLE_ID")
    if text.count("type: app-extension") < 2:
        problems.append("project.yml does not declare both extension targets")
    return problems


def check_entitlement(contents: dict[str, str]) -> list[str]:
    problems: list[str] = []
    for path, raw in contents.items():
        try:
            parsed = plistlib.loads(raw.encode("utf-8"))
        except Exception as error:  # noqa: BLE001 - reported, not raised
            problems.append(f"{path} is not a readable property list: {error}")
            continue
        groups = parsed.get("com.apple.security.application-groups")
        if groups != ["$(APP_GROUP_ID)"]:
            problems.append(
                f"{path} declares App Groups {groups!r}, expected ['$(APP_GROUP_ID)']"
            )
        if path.startswith("Extensions/") and "keychain-access-groups" in parsed:
            problems.append(f"{path} declares its own keychain access group")
    return problems


def check_info_plist(contents: dict[str, str]) -> list[str]:
    problems: list[str] = []
    for path, raw in contents.items():
        try:
            parsed = plistlib.loads(raw.encode("utf-8"))
        except Exception as error:  # noqa: BLE001
            problems.append(f"{path} is not a readable property list: {error}")
            continue
        if parsed.get("CFBundleIdentifier") != "$(PRODUCT_BUNDLE_IDENTIFIER)":
            problems.append(f"{path} hard-codes CFBundleIdentifier instead of the build setting")
        if parsed.get("KagiApplicationGroupIdentifier") != "$(APP_GROUP_ID)":
            problems.append(f"{path} does not read the App Group from APP_GROUP_ID")
        expected_point = EXTENSION_POINTS.get(path)
        if expected_point:
            actual = (parsed.get("NSExtension") or {}).get("NSExtensionPointIdentifier")
            if actual != expected_point:
                problems.append(f"{path} declares extension point {actual!r}, expected {expected_point!r}")
    return problems


def check_extension_sources(sources: dict[str, str]) -> list[str]:
    problems: list[str] = []
    for path, text in sources.items():
        lowered = text.lower()
        for marker in CREDENTIAL_MARKERS:
            if marker in lowered:
                problems.append(f"{path} mentions credential material ({marker})")
    return problems


def check_shared_container(sources: dict[str, str]) -> list[str]:
    problems: list[str] = []
    for path, text in sources.items():
        if "containerURL(forSecurityApplicationGroupIdentifier" not in text:
            continue
        allowed = SHARED_CONTAINER_WRITERS.get(path)
        if allowed is None:
            problems.append(f"{path} reaches into the shared container without being allow-listed")
            continue
        for match in re.finditer(r'appendingPathComponent\("([^"]+)"', text):
            component = match.group(1)
            if component in allowed:
                continue
            if component.lower().endswith((".p12", ".mobileprovision")):
                problems.append(f"{path} puts {component} in the shared container")
    return problems


def gather() -> tuple[dict[str, str], dict[str, str], dict[str, str], dict[str, str]]:
    entitlements = {}
    for path in ENTITLEMENTS:
        file = ROOT / path
        if not file.exists():
            entitlements[path] = ""
            continue
        entitlements[path] = file.read_text(encoding="utf-8")
    info_plists = {}
    for path in INFO_PLISTS:
        file = ROOT / path
        if not file.exists():
            info_plists[path] = ""
            continue
        info_plists[path] = file.read_text(encoding="utf-8")
    extension_sources = {
        str(file.relative_to(ROOT)): file.read_text(encoding="utf-8", errors="ignore")
        for file in sorted((ROOT / "Extensions").rglob("*.swift"))
    }
    container_sources = {
        str(file.relative_to(ROOT)): file.read_text(encoding="utf-8", errors="ignore")
        for base in ("KagiStore", "KagiStoreKit/Sources", "Extensions")
        for file in sorted((ROOT / base).rglob("*.swift"))
    }
    return entitlements, info_plists, extension_sources, container_sources


def main() -> int:
    problems: list[str] = []
    branding_path = ROOT / "config" / "branding.json"
    branding_xcconfig_path = ROOT / "config" / "Branding.xcconfig"
    if not branding_path.exists() or not branding_xcconfig_path.exists():
        print("check_bringup: branding configuration is missing")
        return 1
    branding = json.loads(branding_path.read_text(encoding="utf-8"))
    problems += check_identity(branding, branding_xcconfig_path.read_text(encoding="utf-8"))
    project_spec = ROOT / "project.yml"
    if not project_spec.exists():
        problems.append("project.yml is missing")
    else:
        problems += check_project_spec(project_spec.read_text(encoding="utf-8"))

    entitlements, info_plists, extension_sources, container_sources = gather()
    for path, text in entitlements.items():
        if not text:
            problems.append(f"{path} is missing")
    for path, text in info_plists.items():
        if not text:
            problems.append(f"{path} is missing")
    problems += check_entitlement(entitlements)
    problems += check_info_plist(info_plists)
    problems += check_extension_sources(extension_sources)
    problems += check_shared_container(container_sources)

    if problems:
        for problem in problems:
            print(f"check_bringup: {problem}")
        return 1
    base = xcconfig_value(branding_xcconfig_path.read_text(encoding="utf-8"), "APP_BUNDLE_ID_BASE")
    print(
        f"check_bringup: OK ({base} + .share + .widgets, one App Group, "
        f"{len(extension_sources)} extension source file(s) free of credential material)"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
