#!/usr/bin/env python3
"""Render categorized Conventional Commit subjects since the latest tag."""
from __future__ import annotations

import argparse
import os
import re
import subprocess
import sys
import unicodedata
from urllib.parse import urlsplit
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SECTIONS = (
    "Features",
    "Fixes & Stability",
    "Performance & Architecture",
    "CI & Tooling",
)
CONVENTIONAL = re.compile(r"^([a-z][a-z0-9-]*)(?:\([^\r\n)]*\))?(!)?:\s*(.+)$", re.IGNORECASE)


def git(*args: str) -> str:
    result = subprocess.run(["git", *args], cwd=ROOT, text=True, capture_output=True, check=False)
    if result.returncode:
        raise RuntimeError(result.stderr.strip() or f"git {' '.join(args)} failed")
    return result.stdout.strip()


def clean_text(value: str) -> str:
    cleaned = []
    for character in value:
        category = unicodedata.category(character)
        if category in {"So", "Sk", "Cf"}:
            continue
        if category.startswith("C") and character not in "\t ":
            continue
        cleaned.append(character)
    return re.sub(r"\s+", " ", "".join(cleaned)).strip()


def render(revision_range: str, repository: str) -> str:
    commits = git("log", "--no-merges", "--format=%H%x09%s", revision_range).splitlines()
    grouped: dict[str, list[str]] = {section: [] for section in SECTIONS}
    for line in commits:
        commit, separator, subject = line.partition("\t")
        if not separator or not subject.strip():
            continue
        match = CONVENTIONAL.match(subject.strip())
        if not match:
            continue
        kind, breaking, title = match.groups()
        kind = kind.lower()
        if kind in {"feat", "feature"}:
            section = "Features"
        elif kind in {"fix", "bugfix", "security"}:
            section = "Fixes & Stability"
        elif kind in {"perf", "refactor", "architecture"}:
            section = "Performance & Architecture"
        else:
            section = "CI & Tooling"
        title = clean_text(title.strip())
        if not title:
            continue
        if breaking:
            title = f"**BREAKING:** {title}"
        grouped[section].append(f"- {title} ([`{commit[:8]}`](https://github.com/{repository}/commit/{commit}))")

    lines = ["# KagiStore Changelog", ""]
    for heading in SECTIONS:
        lines.extend((f"## {heading}", ""))
        lines.extend(grouped[heading] or ["- No changes."])
        lines.append("")
    return "\n".join(lines).rstrip() + "\n"


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--range", dest="revision_range", help="Git revision range (defaults to latest-tag..HEAD).")
    parser.add_argument("--repository", help="GitHub owner/repository used for commit links.")
    parser.add_argument("--output", type=Path, help="Write Markdown to this file instead of stdout.")
    args = parser.parse_args()
    try:
        revision_range = args.revision_range
        if not revision_range:
            tags = subprocess.run(
                ["git", "describe", "--tags", "--abbrev=0", "HEAD"],
                cwd=ROOT, text=True, capture_output=True, check=False,
            )
            revision_range = f"{tags.stdout.strip()}..HEAD" if tags.returncode == 0 else "HEAD"
        repository = args.repository or os.environ.get("GITHUB_REPOSITORY", "").strip()
        if not repository:
            brand_file = ROOT / "config/Brand.xcconfig"
            brand = {}
            for line in brand_file.read_text(encoding="utf-8").splitlines():
                if "=" in line and not line.lstrip().startswith("#"):
                    key, value = line.split("=", 1)
                    brand[key.strip()] = value.strip().strip('"')
            repository_url = urlsplit(brand.get("APP_REPOSITORY_URL", ""))
            parts = [part for part in repository_url.path.split("/") if part]
            if repository_url.scheme == "https" and repository_url.hostname == "github.com" and len(parts) == 2:
                repository = "/".join(parts)
            else:
                raise RuntimeError("Set GITHUB_REPOSITORY or APP_REPOSITORY_URL in config/Brand.xcconfig.")
        output = render(revision_range, repository)
        if args.output:
            destination = args.output if args.output.is_absolute() else ROOT / args.output
            destination.parent.mkdir(parents=True, exist_ok=True)
            destination.write_text(output, encoding="utf-8")
        else:
            sys.stdout.write(output)
    except (OSError, RuntimeError) as error:
        print(f"generate-changelog: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
