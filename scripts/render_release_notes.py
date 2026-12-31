#!/usr/bin/env python3
"""Render polished release notes from the curated Unreleased section of CHANGELOG.md."""

from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
DEFAULT_CHANGELOG = REPO_ROOT / "CHANGELOG.md"

CATEGORY_LABELS = {
    "Added": ("What's New", "Added"),
    "Changed": ("Improvements", "Improved"),
    "Fixed": ("Bug Fixes", "Fixed"),
    "Security": ("Security", "Security"),
    "Removed": ("Removed", "Removed"),
    "Deprecated": ("Deprecations", "Deprecated"),
}
VERSION_PATTERN = re.compile(r"^[0-9]+\.[0-9]+\.[0-9]+(?:[-+][0-9A-Za-z.-]+)?$")
UNRELEASED_PATTERN = re.compile(r"^##\s+\[?Unreleased\]?(?:\s+-.*)?\s*$", re.IGNORECASE)
SECTION_PATTERN = re.compile(r"^###\s+(.+?)\s*$")
BULLET_PATTERN = re.compile(r"^\s*[-*]\s+(.*)$")


def parse_unreleased(text: str) -> list[tuple[str, list[str]]]:
    """Read curated bullets under supported Keep a Changelog categories."""
    lines = text.splitlines()
    start = next((index for index, line in enumerate(lines)
                  if UNRELEASED_PATTERN.match(line)), None)
    if start is None:
        raise ValueError("CHANGELOG.md has no ## [Unreleased] section")

    categories: dict[str, list[str]] = {}
    current_category: str | None = None
    current_item: list[str] | None = None

    def flush() -> None:
        nonlocal current_item
        if current_category is not None and current_item:
            value = " ".join(" ".join(current_item).split())
            if value:
                categories.setdefault(current_category, []).append(value)
        current_item = None

    for line in lines[start + 1:]:
        if line.startswith("## "):
            break
        section = SECTION_PATTERN.match(line)
        if section:
            flush()
            current_category = section.group(1).strip()
            if current_category not in CATEGORY_LABELS:
                raise ValueError(f"unsupported changelog category: {current_category}")
            categories.setdefault(current_category, [])
            continue
        bullet = BULLET_PATTERN.match(line)
        if bullet and current_category is not None:
            flush()
            current_item = [bullet.group(1).strip()]
            continue
        if current_item is not None and (not line.strip() or line[:1].isspace()):
            if line.strip():
                current_item.append(line.strip())
            continue
        if line.strip() and current_category is not None:
            raise ValueError(f"unstructured changelog line: {line.strip()}")

    flush()
    return [(category, items) for category, items in categories.items() if items]


def render_markdown(version: str, sections: list[tuple[str, list[str]]]) -> str:
    lines = [
        f"# KagiStore {version}",
        "",
        "A considered update focused on new capabilities, refinements and reliability.",
        "",
    ]
    for category, items in sections:
        label, _ = CATEGORY_LABELS[category]
        lines.extend((f"## {label}", ""))
        lines.extend(f"- {item}" for item in items)
        lines.append("")
    return "\n".join(lines).rstrip() + "\n"


def flattened_notes(sections: list[tuple[str, list[str]]]) -> list[str]:
    notes: list[str] = []
    for category, items in sections:
        _, prefix = CATEGORY_LABELS[category]
        notes.extend(f"{prefix}: {item}" for item in items)
    return notes


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--version", required=True)
    parser.add_argument("--changelog", type=Path, default=DEFAULT_CHANGELOG)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--notes-json", type=Path, required=True)
    args = parser.parse_args(argv)

    if not VERSION_PATTERN.fullmatch(args.version):
        print("render_release_notes: version must be semantic version text", file=sys.stderr)
        return 2
    try:
        sections = parse_unreleased(args.changelog.read_text(encoding="utf-8"))
    except (OSError, ValueError) as error:
        print(f"render_release_notes: {error}", file=sys.stderr)
        return 1
    if not sections:
        print("render_release_notes: Unreleased has no user-facing changes", file=sys.stderr)
        return 1

    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.notes_json.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(render_markdown(args.version, sections), encoding="utf-8")
    args.notes_json.write_text(
        json.dumps({"version": args.version, "notes": flattened_notes(sections)},
                   indent=2, ensure_ascii=False) + "\n",
        encoding="utf-8",
    )
    print(f"render_release_notes: rendered {sum(len(items) for _, items in sections)} change(s)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
