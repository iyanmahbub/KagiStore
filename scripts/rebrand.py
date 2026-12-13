#!/usr/bin/env python3
"""Zero-trace project rebrander.

Transforms every brand surface in the repository — directory names, Swift types,
imports, bundle identifiers, URL schemes, entitlements, OSLog subsystems, docs,
workflows, and the legal header — so the checkout presents as a fresh project
built under a new identity.

Run through `scripts/rebrand.sh` (or `make rebrand`) rather than directly.
"""

from __future__ import annotations

import argparse
import json
import re
import subprocess
import sys
from pathlib import Path

OLD = "KagiStore"
OLD_LOWER = "kagistore"
OLD_STEM = "kagi"
OLD_USER = "iyanmahbub"
OLD_BUNDLE = "com.kagistore"

# Files whose contents are owned by Git attributes; never rewrite binary blobs.
TEXT_SUFFIXES = {
    ".swift", ".h", ".hpp", ".hh", ".c", ".cc", ".cpp", ".cxx", ".m", ".mm",
    ".md", ".yml", ".yaml", ".json", ".plist", ".xcconfig", ".entitlements",
    ".sh", ".py", ".html", ".css", ".js", ".txt", ".pbxproj", ".resolved",
    ".gitignore", ".gitattributes", ".editorconfig",
}
SKIP_DIRS = {".git", ".build", "build", "DerivedData", "node_modules", "__pycache__", ".swiftpm"}
# Scripts are executing while this runs; rewriting them mid-flight corrupts the
# interpreter's read position (bash reads forward from a byte offset as it runs).
# generate-icons.sh is also skipped because rebrand.sh invokes it afterwards.
SKIP_FILES = {"scripts/rebrand.sh", "scripts/rebrand.py", "scripts/generate-icons.sh"}


def fail(message: str) -> "NoReturn":  # type: ignore[name-defined]
    print(f"error: {message}", file=sys.stderr)
    raise SystemExit(1)


def validate(name: str, user: str, bundle_prefix: str) -> None:
    if not re.fullmatch(r"[A-Za-z][A-Za-z0-9]*", name):
        fail(f"NAME '{name}' must be alphanumeric starting with a letter (used as a module/dir prefix).")
    if not re.fullmatch(r"[A-Za-z0-9](?:[A-Za-z0-9-]{0,38})", user):
        fail(f"USER '{user}' is not a valid GitHub username.")
    if not re.fullmatch(r"[a-z][a-z0-9]*(\.[a-z0-9]+)+", bundle_prefix):
        fail(f"BUNDLE_PREFIX '{bundle_prefix}' must look like com.example.")


def derive_replacements(name: str, user: str, bundle_prefix: str, author: str) -> list[tuple[str, str]]:
    """Ordered longest-first so shorter tokens never corrupt longer ones."""
    lower = name.lower()
    upper_snake = re.sub(r"(?<!^)(?=[A-Z])", "_", name).upper()
    return [
        # --- strongest, most specific identifiers first ------------------
        (f"{OLD}Core", f"{name}Core"),
        (f"{OLD}Widgets", f"{name}Widgets"),
        (f"{OLD}Share", f"{name}Share"),
        (f"{OLD}Tests", f"{name}Tests"),
        (OLD_BUNDLE, bundle_prefix),
        (f"{OLD_STEM.upper()}_STORE", upper_snake),
        (OLD_LOWER.upper(), name.upper()),
        (f"{OLD_STEM.upper()}_", f"{upper_snake}_"),
        (OLD_STEM.upper(), name.upper()),
        (f"{OLD_STEM}_", f"{lower}_"),
        (OLD_STEM, lower),
        # Environment variables and identifiers written in SCREAMING_SNAKE_CASE.
        (f"{OLD_LOWER.upper()}_TLS_CHAIN_FILE", f"{lower.upper()}_TLS_CHAIN_FILE"),
        (f"{OLD_LOWER.upper()}_TLS_CERT_FILE", f"{lower.upper()}_TLS_CERT_FILE"),
        (f"{OLD_LOWER.upper()}_TLS_KEY_FILE", f"{lower.upper()}_TLS_KEY_FILE"),
        (f"{OLD_LOWER.upper()}_TLS_P12_PASSWORD", f"{lower.upper()}_TLS_P12_PASSWORD"),
        (f"{OLD_LOWER.upper()}_SITE_URL", f"{lower.upper()}_SITE_URL"),
        (f"{OLD_LOWER.upper()}_REPOSITORY_URL", f"{lower.upper()}_REPOSITORY_URL"),
        # Vault backup container: extension, magic bytes, and doc references.
        (f"{OLD_STEM.upper()}BACKUP1", f"{lower.upper()}BACKUP1"),
        (f"{OLD_STEM}backup", f"{lower}backup"),
        (f"{OLD_STEM}backup".upper(), f"{lower}backup".upper()),
        # --- Swift / C symbols -------------------------------------------
        (f"{OLD}Domain", f"{name}Domain"),
        ("KagiSubstrateLoader", f"{name}SubstrateLoader"),
        ("KAGI_SUBSTRATE_LOADER_H", f"{name.upper()}_SUBSTRATE_LOADER_H"),
        ("KagiAppIntents", f"{name}AppIntents"),
        ("KagiError", f"{name}Error"),
        ("KagiLogger", f"{name}Logger"),
        ("KagiLogging", f"{name}Logging"),
        # C symbols in the native signer, bundled decoder, and loopback host-name label.
        (f"{OLD_STEM.upper()}_NATIVE", f"{name.upper()}_NATIVE"),
        (f"{OLD_STEM}_native_", f"{lower}_native_"),
        (f"{OLD_STEM}_zstd_decompress", f"{lower}_zstd_decompress"),
        (f"{OLD_STEM}_buf_", f"{lower}_buf_"),
        (f'"{OLD_STEM}-', f'"{lower}-'),
        (f'"{OLD_STEM}.', f'"{lower}.'),
        (f"`{OLD_STEM}-", f"`{lower}-"),
        (f"`{OLD_STEM}.", f"`{lower}."),
        (f"{OLD_STEM}-device", f"{lower}-device"),
        # --- remaining brand tokens ---------------------------------------
        (OLD_USER, user),
        (OLD_LOWER, lower),
        (OLD, name),
        ("Kagi", name),
    ]


def is_text(path: Path) -> bool:
    if path.suffix in TEXT_SUFFIXES:
        return True
    if path.name in {".gitignore", ".gitattributes", ".editorconfig", "CODEOWNERS", "Makefile"}:
        return True
    return False


def rewrite_contents(root: Path, pairs: list[tuple[str, str]], author: str, name: str) -> int:
    touched = 0
    skipped = 0
    project_header_re = re.compile(
        rf"(?m)^([ \t]*)// Copyright \(c\) {re.escape(OLD)}\. All rights reserved\.$"
    )
    for path in sorted(root.rglob("*")):
        if not path.is_file():
            continue
        if any(part in SKIP_DIRS for part in path.parts):
            continue
        if not is_text(path):
            continue
        if path.relative_to(root).as_posix() in SKIP_FILES:
            skipped += 1
            continue
        try:
            original = path.read_text(encoding="utf-8")
        except UnicodeDecodeError:
            continue
        text = project_header_re.sub(
            lambda match: f"{match.group(1)}// Copyright (c) {author}. All rights reserved.",
            original,
        )
        for old, new in pairs:
            text = text.replace(old, new)
        if path.name == ".swiftlint.yml":
            header = f"// Copyright (c) {author}. All rights reserved."
            quoted_header = json.dumps(header)
            text = re.sub(
                r"(?m)^(\s*required_string:\s*).*$",
                lambda match: f"{match.group(1)}{quoted_header}",
                text,
            )
        if text != original:
            path.write_text(text, encoding="utf-8")
            touched += 1
    if skipped:
        print(f"note: left {skipped} running tooling script(s) untouched", file=sys.stderr)
    return touched


def rename_paths(root: Path, name: str) -> None:
    """Deepest-first so parent renames do not invalidate child paths."""
    lower = name.lower()
    upper = name.upper()
    upper_snake = re.sub(r"(?<!^)(?=[A-Z])", "_", name).upper()
    targets = [p for p in root.rglob("*") if re.search(r"kagi", p.name, re.IGNORECASE)]
    for path in sorted(targets, key=lambda p: len(p.parts), reverse=True):
        new_name = path.name
        for old, replacement in (
            ("KagiStore", name), ("kagistore", lower), ("KAGISTORE", upper),
            ("Kagi", name), ("kagi", lower), ("KAGI_STORE", upper_snake),
            ("KAGI", upper),
        ):
            new_name = new_name.replace(old, replacement)
        if path.name == path.parent.name:
            continue
        dest = path.with_name(new_name)
        if dest.exists() and dest != path:
            fail(f"refusing to overwrite existing path: {dest}")
        path.rename(dest)


def audit(root: Path, allowed: set[str]) -> list[str]:
    """Return every surviving trace of the previous brand.

    `allowed` holds repo-relative paths that legitimately still mention it: the
    rebrand tooling describes the migration it performs.
    """
    findings: list[str] = []
    # Word-boundary aware: "packaging" must not read as a brand trace.
    pattern = re.compile(r"(?<![A-Za-z])kagi|iyanmahbub", re.IGNORECASE)
    for path in sorted(root.rglob("*")):
        rel = path.relative_to(root).as_posix()
        if any(part in SKIP_DIRS for part in path.parts):
            continue
        if pattern.search(path.name):
            findings.append(f"path: {rel}")
        if not path.is_file() or rel in allowed:
            continue
        if not is_text(path):
            continue
        try:
            text = path.read_text(encoding="utf-8")
        except UnicodeDecodeError:
            continue
        for lineno, line in enumerate(text.splitlines(), 1):
            if pattern.search(line):
                findings.append(f"{rel}:{lineno}: {line.strip()[:100]}")
    return findings


def main() -> None:
    parser = argparse.ArgumentParser(description="Rebrand the repository with zero trace of the previous identity.")
    parser.add_argument("--root", required=True)
    parser.add_argument("--name", required=True)
    parser.add_argument("--user", required=True)
    parser.add_argument("--author", required=True)
    parser.add_argument("--bundle-prefix", required=True)
    parser.add_argument("--icon", default="")
    parser.add_argument("--report", default="")
    parser.add_argument("--allow", default="", help="Comma-separated repo-relative paths exempt from the audit.")
    args = parser.parse_args()

    root = Path(args.root).resolve()
    validate(args.name, args.user, args.bundle_prefix)
    pairs = derive_replacements(args.name, args.user, args.bundle_prefix, args.author)

    # 1. Icon asset swap happens before generation so `make icons` reads the new master.
    if args.icon:
        icon = Path(args.icon).expanduser()
        if not icon.is_file():
            fail(f"ICON not found: {icon}")
        payload = icon.read_bytes()
        (root / "docs" / "assets").mkdir(parents=True, exist_ok=True)
        (root / "docs" / "assets" / "app-icon.png").write_bytes(payload)
        (root / "docs" / "assets" / "repo-icon.png").write_bytes(payload)

    # 2. Contents, then paths (paths last so file handles stay valid).
    touched = rewrite_contents(root, pairs, args.author, args.name)
    rename_paths(root, args.name)

    report = {
        "name": args.name,
        "user": args.user,
        "author": args.author,
        "bundlePrefix": args.bundle_prefix,
        "lowercase": args.name.lower(),
        "filesRewritten": touched,
        "iconReplaced": bool(args.icon),
    }
    allowed = {p for p in args.allow.split(",") if p}
    findings = audit(root, allowed)
    report["residualTraces"] = len(findings)
    if args.report:
        Path(args.report).write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(report))
    if findings:
        print(f"\n{len(findings)} residual trace(s) of the previous brand:", file=sys.stderr)
        for line in findings[:40]:
            print(f"  {line}", file=sys.stderr)
        if len(findings) > 40:
            print(f"  ... and {len(findings) - 40} more", file=sys.stderr)
        raise SystemExit(3)


if __name__ == "__main__":
    main()
