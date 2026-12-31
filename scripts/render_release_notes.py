#!/usr/bin/env python3
"""Render polished user-facing release notes from curated structured metadata."""

from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path
from typing import Any

REPO_ROOT = Path(__file__).resolve().parent.parent
DEFAULT_SOURCE = REPO_ROOT / "docs" / "release-notes" / "unreleased.json"

SECTION_LABELS = {
    "new": "What's New",
    "improved": "Improvements",
    "fixed": "Bug Fixes",
    "security": "Security",
    "removed": "Removed",
}
VERSION_PATTERN = re.compile(r"^[0-9]+\\.[0-9]+\\.[0-9]+(?:[-+][0-9A-Za-z.-]+)?$")
CATEGORY_LABELS = {
    "Added": ("What's New", "Added"),
    "Changed": ("Improvements", "Improved"),
    "Fixed": ("Bug Fixes", "Fixed"),
    "Security": ("Security", "Security"),
    "Removed": ("Removed", "Removed"),
    "Deprecated": ("Deprecations", "Deprecated"),
}
UNRELEASED_PATTERN = re.compile(r"^##\\s+\\[?Unreleased\\]?(?:\\s+-.*)?\\s*$", re.IGNORECASE)
SECTION_PATTERN = re.compile(r"^###\\s+(.+?)\\s*$")
BULLET_PATTERN = re.compile(r"^\\s*[-*]\\s+(.*)$")


def parse_unreleased(text: str) -> list[tuple[str, list[str]]]:
    """Read technical bullets under supported Keep a Changelog categories."""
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


def load_source(path: Path = DEFAULT_SOURCE) -> tuple[str, list[dict[str, Any]]]:
    """Validate the curated release-note document before rendering it."""
    try:
        document = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as error:
        raise ValueError(f"cannot read release-note source: {error}") from error
    if not isinstance(document, dict) or document.get("schema") != 1:
        raise ValueError("release-note source must use schema 1")
    summary = document.get("summary")
    if not isinstance(summary, str) or not summary.strip():
        raise ValueError("release-note source needs a non-empty summary")
    raw_sections = document.get("sections")
    if not isinstance(raw_sections, list) or not raw_sections:
        raise ValueError("release-note source needs at least one section")

    sections: list[dict[str, Any]] = []
    seen: set[str] = set()
    for position, section in enumerate(raw_sections):
        if not isinstance(section, dict):
            raise ValueError(f"sections[{position}] must be an object")
        identifier = section.get("id")
        if not isinstance(identifier, str) or identifier not in SECTION_LABELS:
            raise ValueError(f"sections[{position}] has an unsupported id")
        if identifier in seen:
            raise ValueError(f"duplicate release-note section: {identifier}")
        seen.add(identifier)
        label = SECTION_LABELS[identifier]
        if section.get("title") != label:
            raise ValueError(f"section {identifier!r} must be titled {label!r}")
        items = section.get("items")
        if not isinstance(items, list) or not items:
            raise ValueError(f"section {identifier!r} must contain at least one item")
        normalized_items: list[dict[str, str]] = []
        for item_index, item in enumerate(items):
            if not isinstance(item, dict):
                raise ValueError(f"section {identifier!r} item {item_index} must be an object")
            title, description = item.get("title"), item.get("description")
            if not isinstance(title, str) or not title.strip():
                raise ValueError(f"section {identifier!r} item {item_index} has no title")
            if not isinstance(description, str) or not description.strip():
                raise ValueError(f"section {identifier!r} item {item_index} has no description")
            normalized_items.append({
                "title": " ".join(title.split()),
                "description": " ".join(description.split()),
            })
        sections.append({"id": identifier, "title": label, "items": normalized_items})
    return " ".join(summary.split()), sections


def render_markdown(version: str, summary: str, sections: list[dict[str, Any]]) -> str:
    lines = [f"# KagiStore {version}", "", summary, ""]
    for section in sections:
        lines.extend((f"## {section['title']}", ""))
        for item in section["items"]:
            lines.extend((f"### {item['title']}", "", item["description"], ""))
    return "\\n".join(lines).rstrip() + "\\n"


def flattened_notes(sections: list[dict[str, Any]]) -> list[str]:
    return [
        f"{section['title']}: {item['title']} — {item['description']}"
        for section in sections
        for item in section["items"]
    ]


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--version", required=True)
    parser.add_argument("--source-json", type=Path, default=DEFAULT_SOURCE)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--notes-json", type=Path, required=True)
    args = parser.parse_args(argv)

    if not VERSION_PATTERN.fullmatch(args.version):
        print("render_release_notes: version must be semantic version text", file=sys.stderr)
        return 2
    try:
        summary, sections = load_source(args.source_json)
    except ValueError as error:
        print(f"render_release_notes: {error}", file=sys.stderr)
        return 1

    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.notes_json.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(
        render_markdown(args.version, summary, sections), encoding="utf-8")
    notes = flattened_notes(sections)
    args.notes_json.write_text(
        json.dumps({"version": args.version, "notes": notes},
                   indent=2, ensure_ascii=False) + "\\n",
        encoding="utf-8",
    )
    print(f"render_release_notes: rendered {len(notes)} curated change(s)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
