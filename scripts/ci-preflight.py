#!/usr/bin/env python3
"""Fast, deterministic repository checks used by CI and the optional local hooks."""
from __future__ import annotations

import argparse
import json
import re
import subprocess
import sys
import struct
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CREDENTIAL_SUFFIXES = {".p12", ".pfx", ".key", ".mobileprovision", ".provisionprofile"}
TEXT_SUFFIXES = {
    ".swift", ".py", ".js", ".ts", ".sh", ".yml", ".yaml", ".xcconfig",
    ".plist", ".json", ".xml", ".h", ".c", ".m", ".mm", ".cpp", ".md",
    ".txt", ".pem", ".env", ".conf", ".ini", ".cfg", ".toml", ".properties",
}
SECRET_PATTERNS = [
    ("private-key PEM block", re.compile(rb"-----BEGIN (?:RSA |EC |OPENSSH )?PRIVATE KEY-----")),
    ("OpenAI-style API key", re.compile(rb"\bsk-(?:proj-|live-|test-)?[A-Za-z0-9_-]{24,}\b")),
    ("Google API key", re.compile(rb"\bAIza[0-9A-Za-z_-]{30,}\b")),
    ("GitHub token", re.compile(rb"\bgh[pousr]_[A-Za-z0-9]{30,}\b")),
    ("Slack token", re.compile(rb"\bxox[baprs]-[A-Za-z0-9-]{20,}\b")),
    ("AWS access key", re.compile(rb"\bAKIA[0-9A-Z]{16}\b")),
    ("Telegram bot token", re.compile(rb"\b[0-9]{8,}:[A-Za-z0-9_-]{30,}\b")),
]


def tracked_paths(staged: bool) -> list[Path]:
    command = ["git", "diff", "--cached", "--name-only", "-z"] if staged else [
        "git", "ls-files", "--cached", "--others", "--exclude-standard", "-z"
    ]
    raw = subprocess.check_output(command, cwd=ROOT)
    return [ROOT / item.decode("utf-8", "surrogateescape") for item in raw.split(b"\0") if item]


def security_check(paths: list[Path]) -> list[str]:
    issues: list[str] = []
    for path in paths:
        relative = path.relative_to(ROOT).as_posix()
        if relative.startswith(("KagiStoreCore/Tests/", "KagiStoreTests/")) or "Fixtures" in path.parts:
            continue
        if path.suffix.lower() in CREDENTIAL_SUFFIXES:
            ignored = subprocess.run(
                ["git", "check-ignore", "-q", "--", relative], cwd=ROOT, check=False
            ).returncode == 0
            if not ignored:
                issues.append(f"Unignored credential or signing identity file: {relative}")
            continue
        if not path.is_file() or (path.suffix.lower() not in TEXT_SUFFIXES and not path.name.startswith(".env")):
            continue
        try:
            data = path.read_bytes()
        except OSError:
            continue
        if b"\0" in data[:4096]:
            continue
        for label, pattern in SECRET_PATTERNS:
            if pattern.search(data):
                issues.append(f"Possible {label} in {relative}")
    return issues


def asset_check() -> list[str]:
    issues: list[str] = []
    catalogs = ROOT / "KagiStore/Resources/Assets.xcassets"
    contents_files = sorted(catalogs.rglob("Contents.json"))
    if not contents_files:
        return ["No Contents.json files found under the main asset catalog."]
    for contents in contents_files:
        try:
            data = json.loads(contents.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError) as error:
            issues.append(f"Invalid asset catalog JSON {contents.relative_to(ROOT)}: {error}")
            continue
        for image in data.get("images", []):
            filename = image.get("filename")
            if filename and not (contents.parent / filename).is_file():
                issues.append(f"Missing asset {filename!r} referenced by {contents.relative_to(ROOT)}")
    icon = catalogs / "AppIcon.appiconset/icon-1024.png"
    if not icon.is_file():
        issues.append("Primary 1024-point AppIcon source is missing.")
    else:
        try:
            header = icon.read_bytes()[:24]
            if header[:8] != b"\x89PNG\r\n\x1a\n" or struct.unpack(">II", header[16:24]) != (1024, 1024):
                issues.append("Primary AppIcon source is not a valid 1024x1024 PNG.")
        except OSError as error:
            issues.append(f"Could not read primary AppIcon source: {error}")
    return issues


def plist_check() -> list[str]:
    issues: list[str] = []
    info = ROOT / "KagiStore/Resources/Info.plist"
    try:
        import plistlib
        with info.open("rb") as stream:
            document = plistlib.load(stream)
        schemes = {
            scheme
            for entry in document.get("CFBundleURLTypes", [])
            for scheme in entry.get("CFBundleURLSchemes", [])
        }
        if "$(URL_SCHEME)" not in schemes:
            issues.append("Info.plist does not declare the generated URL_SCHEME placeholder.")
    except Exception as error:  # plistlib reports several format-specific exceptions
        issues.append(f"Invalid app Info.plist: {error}")
    for entitlement in sorted(ROOT.glob("KagiStore*/**/*.entitlements")):
        try:
            import plistlib
            with entitlement.open("rb") as stream:
                plistlib.load(stream)
        except Exception as error:
            issues.append(f"Invalid entitlements plist {entitlement.relative_to(ROOT)}: {error}")
    for privacy in sorted(ROOT.rglob("PrivacyInfo.xcprivacy")):
        try:
            import plistlib
            with privacy.open("rb") as stream:
                plistlib.load(stream)
        except Exception as error:
            issues.append(f"Invalid privacy manifest {privacy.relative_to(ROOT)}: {error}")
    return issues


def localization_check() -> list[str]:
    issues: list[str] = []
    for folder in sorted(ROOT.rglob("*.lproj")):
        if not folder.is_dir():
            continue
        if not list(folder.glob("*.strings")) and not list(folder.glob("*.stringsdict")):
            issues.append(f"Localization directory has no strings resources: {folder.relative_to(ROOT)}")
    return issues


def local_build_inputs_check() -> list[str]:
    """Fail early if the checked-in SwiftPM binaries or zsign sources are incomplete."""
    issues: list[str] = []
    package_manifest = ROOT / "KagiStoreCore/Package.swift"
    manifest_text = package_manifest.read_text(encoding="utf-8") if package_manifest.is_file() else ""
    if '.package(path: "Dependencies/OpenSSL")' not in manifest_text:
        issues.append("KagiStoreCore must resolve its OpenSSL package from the checked-in Dependencies directory.")
    for relative in (
        "KagiStoreCore/Sources/Standard/Native/swift/zsign.mm",
        "KagiStoreCore/Sources/Standard/Native/swift/zsign.hpp",
    ):
        if not (ROOT / relative).is_file():
            issues.append(f"Missing in-tree zsign source required by SwiftPM: {relative}")

    openssl = ROOT / "KagiStoreCore/Dependencies/OpenSSL/Frameworks/OpenSSL.xcframework"
    try:
        import plistlib
        with (openssl / "Info.plist").open("rb") as stream:
            libraries = plistlib.load(stream)["AvailableLibraries"]
        required = {("ios", None, "arm64"), ("ios", "simulator", "arm64"), ("macos", None, "arm64")}
        present = set()
        for library in libraries:
            platform = library.get("SupportedPlatform")
            variant = library.get("SupportedPlatformVariant")
            for architecture in library.get("SupportedArchitectures", []):
                present.add((platform, variant, architecture))
            binary = openssl / library["LibraryIdentifier"] / library["BinaryPath"]
            if not binary.is_file():
                issues.append(f"OpenSSL XCFramework binary is missing: {binary.relative_to(ROOT)}")
        missing = required - present
        if missing:
            issues.append(f"OpenSSL XCFramework is missing required CI slices: {sorted(missing)}")
    except (OSError, KeyError, TypeError, ValueError) as error:
        issues.append(f"Could not validate the checked-in OpenSSL XCFramework: {error}")

    # CI does not need private TLS identities or an extracted Vendor/ directory.
    # ElleKit is optional to unsigned builds; setup-deps verifies its pinned archive
    # when present and stages a non-secret marker if the optional archive is absent.
    return issues


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--staged", action="store_true", help="Scan staged files only (for local hooks).")
    args = parser.parse_args()
    paths = tracked_paths(args.staged)
    issues = security_check(paths)
    if not args.staged:
        website = subprocess.run(
            [sys.executable, str(ROOT / "scripts/verify-website.py")],
            cwd=ROOT, text=True, capture_output=True, check=False,
        )
        if website.returncode:
            issues.extend(line.removeprefix("ERROR: ") for line in website.stderr.splitlines() if line)
        issues.extend(asset_check())
        issues.extend(plist_check())
        issues.extend(localization_check())
        issues.extend(local_build_inputs_check())
    if issues:
        for issue in issues:
            print(f"ERROR: {issue}", file=sys.stderr)
        return 1
    print(f"CI preflight passed ({len(paths)} tracked/untracked candidate paths checked).")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
