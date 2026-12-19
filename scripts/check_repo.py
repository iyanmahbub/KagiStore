#!/usr/bin/env python3
"""Repository hygiene checks for KagiStore.

Verifies the rules that keep the tree unified and self-contained:

1. No root-level ``website/`` directory and no references to one — every
   web asset lives under ``docs/website/``.
2. No identifiers, handles, or paths belonging to sibling projects this
   repository was assembled alongside.
3. No leftover legacy bundle identifiers or URL schemes from the previous
   implementation.
4. Required layout pieces exist (package, app target, docs, workflows).

Exit code 0 means the repository passes; any violation prints a report and
exits 1. Run it directly or through ``make hygiene``.
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent

#: Names, handles, and paths that must never appear anywhere in the tree.
FORBIDDEN_TOKENS = [
    "baristore",
    "barismd",
    "sideinstaller",
    "frizzlem",
    "altload",
    "mirazbakis",
    "iloaderx",
    "gasgass",
    "bari-store",
    "side-installer",
]

#: Text patterns that indicate a root-website reference (the real directory
#: lives at docs/website/; anything else is stale).
ROOT_WEBSITE_PATTERNS = [
    re.compile(r"(?<!docs/)(?<![\w.-])website/"),
    re.compile(r"href=[\"']/website"),
    re.compile(r"pages\.yml.*\.\./website"),
]

#: File extensions that are scanned for token violations.
SCAN_SUFFIXES = {
    ".md", ".py", ".sh", ".swift", ".yml", ".yaml", ".json", ".html",
    ".css", ".js", ".plist", ".entitlements", ".xcconfig", ".rb", ".txt",
    ".githooks",
}

#: Directories that are skipped entirely (generated or third-party).
SKIP_DIRS = {
    ".git", "node_modules", "build", "DerivedData", "dist", ".build",
    "__pycache__", ".venv", "vendor",
}

#: Exact file names that are exempt from the root-website pattern (they
#: document where the website lives rather than linking to a stale path).
WEBSITE_DOC_ALLOWLIST = {"README.md", "Makefile", "check_repo.py",
                         "check_website.py", "ARCHITECTURE.md"}


class Violation:
    def __init__(self, path: Path, line_no: int, text: str) -> None:
        self.path = path
        self.line_no = line_no
        self.text = text.strip()

    def __str__(self) -> str:
        return f"{self.path.relative_to(REPO_ROOT)}:{self.line_no}: {self.text}"



def is_exempt(path: Path) -> bool:
    """Files whose content *is* the rule set: the checker itself and the
    test fixtures that deliberately contain forbidden strings."""
    return path.name == "check_repo.py" or "scripts" in path.parts and "tests" in path.parts


def iter_files() -> list[Path]:
    files: list[Path] = []
    for path in REPO_ROOT.rglob("*"):
        if not path.is_file():
            continue
        if any(part in SKIP_DIRS for part in path.parts):
            continue
        if path.suffix.lower() in SCAN_SUFFIXES or path.name in {
            "Makefile", "LICENSE", "NOTICE", "SECURITY.md",
        }:
            files.append(path)
    return sorted(files)


def check_layout() -> list[str]:
    problems: list[str] = []
    if (REPO_ROOT / "website").exists():
        problems.append("root-level website/ exists — web assets belong in docs/website/")
    required = [
        "docs/website/index.html",
        "docs/website/install.html",
        "docs/website/source.json",
        "docs/website/assets/styles.css",
        "KagiStoreKit/Package.swift",
        "project.yml",
        "README.md",
        ".github/workflows/ci.yml",
        ".github/workflows/pages.yml",
    ]
    for relative in required:
        if not (REPO_ROOT / relative).exists():
            problems.append(f"missing required file: {relative}")
    return problems


def check_tokens() -> list[Violation]:
    violations: list[Violation] = []
    lowered = [token.lower() for token in FORBIDDEN_TOKENS]
    for path in iter_files():
        if is_exempt(path):
            continue
        try:
            content = path.read_text(encoding="utf-8")
        except (UnicodeDecodeError, OSError):
            continue
        for line_no, line in enumerate(content.splitlines(), start=1):
            low = line.lower()
            for token in lowered:
                if token in low:
                    violations.append(Violation(path, line_no,
                                                f"forbidden token '{token}': {line.strip()}"))
                    break
    return violations


def check_root_website_refs() -> list[Violation]:
    violations: list[Violation] = []
    for path in iter_files():
        if is_exempt(path) or path.name in WEBSITE_DOC_ALLOWLIST:
            continue
        try:
            content = path.read_text(encoding="utf-8")
        except (UnicodeDecodeError, OSError):
            continue
        for line_no, line in enumerate(content.splitlines(), start=1):
            if "docs/website" in line:
                continue
            for pattern in ROOT_WEBSITE_PATTERNS:
                if pattern.search(line):
                    violations.append(Violation(
                        path, line_no, f"stale root website reference: {line.strip()}"))
                    break
    return violations


def check_legacy_metadata() -> list[Violation]:
    violations: list[Violation] = []
    legacy_patterns = [
        re.compile(r"com\.kagistore\.app\b"),
        re.compile(r"ani\.iloader\.app"),
        re.compile(r"certs\.example\.invalid"),
        re.compile(r"SSL_CERT_BASE_URL"),
    ]
    for path in iter_files():
        if is_exempt(path):
            continue
        try:
            content = path.read_text(encoding="utf-8")
        except (UnicodeDecodeError, OSError):
            continue
        for line_no, line in enumerate(content.splitlines(), start=1):
            for pattern in legacy_patterns:
                if pattern.search(line):
                    violations.append(Violation(
                        path, line_no, f"legacy metadata: {line.strip()}"))
                    break
    return violations


def main() -> int:
    problems = check_layout()
    violations = check_tokens() + check_root_website_refs() + check_legacy_metadata()

    for problem in problems:
        print(f"[layout] {problem}")
    for violation in violations:
        print(f"[token]  {violation}")

    if problems or violations:
        print(f"\ncheck_repo: {len(problems)} layout problem(s), "
              f"{len(violations)} token violation(s)")
        return 1
    print("check_repo: OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
