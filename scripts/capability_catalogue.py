#!/usr/bin/env python3
"""Publish the app's capability catalogue as data the website can render.

The app already answers "what can this build do?" in one place:
``KagiStoreKit/Sources/Installation/Diagnostics/CompanionCapabilityCatalogue.swift``.
The site answers the same question on its Capabilities and Device Center pages.
Two answers written by hand drift; one answer generated from the other cannot.

This module reads that Swift catalogue and writes
``docs/website/data/capabilities.json`` — group order, workflow ids, titles,
detail strings and the availability each one claims. Nothing here decides
availability: the Swift file does, and this file copies it. ``--check`` reports
drift instead of rewriting, so a change to the app that the site has not picked
up is a failing check rather than a quiet inconsistency.

Usage:
    python3 scripts/capability_catalogue.py            # write the JSON
    python3 scripts/capability_catalogue.py --check    # report drift

Exit codes: 0 written or in sync, 1 out of sync, 2 the Swift catalogue cannot be
read.
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path
from typing import Any

REPO_ROOT = Path(__file__).resolve().parent.parent
SWIFT_PATH = (
    REPO_ROOT / "KagiStoreKit" / "Sources" / "Installation" / "Diagnostics"
    / "CompanionCapabilityCatalogue.swift"
)
OUTPUT_PATH = REPO_ROOT / "docs" / "website" / "data" / "capabilities.json"

SCHEMA = 1

#: The availability values the Swift enum declares, in the order they are shown.
#: A value the parser meets but this list does not know is an error: the site
#: must never guess what a new availability means.
AVAILABILITY_TEXT = {
    "native": (
        "On this iPhone",
        "Implemented in the app. No computer and no companion process.",
    ),
    "setupOnce": (
        "One setup step, then the phone",
        "A file is made once on a computer; after it is imported the phone is enough.",
    ),
    "companion": (
        "Needs a companion",
        "Needs a transport adapter or helper that this build does not ship; setup requirements are stated by the route.",
    ),
    "restricted": (
        "Not permitted here",
        "iOS does not allow it for an app distributed this way.",
    ),
}


class CatalogueError(RuntimeError):
    """The Swift catalogue could not be read as a catalogue."""


def _swift_string(raw: str) -> str:
    """Decode the escapes a Swift string literal in this file can contain."""
    out: list[str] = []
    index = 0
    while index < len(raw):
        char = raw[index]
        if char == "\\" and index + 1 < len(raw):
            nxt = raw[index + 1]
            if nxt == "n":
                out.append("\n")
            elif nxt == "t":
                out.append("\t")
            elif nxt == '"':
                out.append('"')
            elif nxt == "\\":
                out.append("\\")
            elif nxt == "u" and raw[index + 2:index + 3] == "{":
                end = raw.find("}", index + 3)
                if end > 0:
                    try:
                        out.append(chr(int(raw[index + 3:end], 16)))
                    except ValueError:
                        out.append(raw[index:end + 1])
                    index = end + 1
                    continue
                out.append(nxt)
            else:
                out.append(nxt)
            index += 2
            continue
        out.append(char)
        index += 1
    return "".join(out)


def _workflow_blocks(text: str) -> list[str]:
    """Every ``Workflow(`` call body, with nested parentheses respected."""
    blocks: list[str] = []
    for match in re.finditer(r"Workflow\(", text):
        start = match.end()
        depth = 1
        index = start
        while index < len(text) and depth:
            char = text[index]
            if char == '"':
                # Skip a string literal so a bracket inside text cannot end the call.
                index += 1
                while index < len(text) and text[index] != '"':
                    if text[index] == "\\":
                        index += 1
                    index += 1
            elif char == "(":
                depth += 1
            elif char == ")":
                depth -= 1
                if depth == 0:
                    break
            index += 1
        blocks.append(text[start:index])
    return blocks


FIELD_RE = {
    "id": re.compile(r'\bid:\s*"((?:[^"\\]|\\.)*)"'),
    "title": re.compile(r'\btitle:\s*"((?:[^"\\]|\\.)*)"'),
    "detail": re.compile(r'\bdetail:\s*"((?:[^"\\]|\\.)*)"'),
    "group": re.compile(r'\bgroup:\s*"((?:[^"\\]|\\.)*)"'),
}
AVAILABILITY_RE = re.compile(r"\bavailability:\s*\.(\w+)")


def parse_workflows(text: str) -> list[dict[str, str]]:
    workflows: list[dict[str, str]] = []
    for block in _workflow_blocks(text):
        record: dict[str, str] = {}
        for field, pattern in FIELD_RE.items():
            match = pattern.search(block)
            if not match:
                raise CatalogueError(f"a Workflow is missing its {field}")
            record[field] = _swift_string(match.group(1))
        availability = AVAILABILITY_RE.search(block)
        if not availability:
            raise CatalogueError(f"workflow {record.get('id')!r} has no availability")
        record["availability"] = availability.group(1)
        if record["availability"] not in AVAILABILITY_TEXT:
            raise CatalogueError(
                f"workflow {record['id']!r} claims availability "
                f"{record['availability']!r}, which this script does not know")
        workflows.append(record)
    return workflows


def parse_groups(text: str) -> list[str]:
    block = re.search(r"static let groups\s*=\s*\[(.*?)\]", text, re.DOTALL)
    if not block:
        raise CatalogueError("the catalogue declares no groups")
    return [_swift_string(item) for item in re.findall(r'"((?:[^"\\]|\\.)*)"', block.group(1))]


def build_document(swift_text: str | None = None) -> dict[str, Any]:
    if swift_text is None:
        try:
            swift_text = SWIFT_PATH.read_text(encoding="utf-8")
        except OSError as error:
            raise CatalogueError(f"cannot read {SWIFT_PATH}: {error}") from error
    groups = parse_groups(swift_text)
    workflows = parse_workflows(swift_text)

    seen: set[str] = set()
    for workflow in workflows:
        if workflow["id"] in seen:
            raise CatalogueError(f"workflow id {workflow['id']!r} is declared twice")
        seen.add(workflow["id"])
        if workflow["group"] not in groups:
            raise CatalogueError(
                f"workflow {workflow['id']!r} names group {workflow['group']!r}, "
                "which the catalogue does not declare")

    counts = {name: 0 for name in AVAILABILITY_TEXT}
    for workflow in workflows:
        counts[workflow["availability"]] += 1

    return {
        "schema": SCHEMA,
        "source": str(SWIFT_PATH.relative_to(REPO_ROOT)).replace("\\", "/"),
        "note": (
            "Generated from the app's own capability catalogue by "
            "scripts/capability_catalogue.py. Availability is the app's claim, not "
            "the site's: a workflow marked as needing a companion needs one, and a "
            "restricted one stays restricted. Do not edit by hand."
        ),
        "availability": {
            name: {"title": title, "detail": detail}
            for name, (title, detail) in AVAILABILITY_TEXT.items()
        },
        "groups": groups,
        "counts": counts,
        "workflows": workflows,
    }


def render(document: dict[str, Any]) -> str:
    return json.dumps(document, indent=2, ensure_ascii=False) + "\n"


def read_current() -> dict[str, Any] | None:
    try:
        return json.loads(OUTPUT_PATH.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        return None


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--check", action="store_true", help="report drift instead of writing")
    args = parser.parse_args(argv[1:])

    try:
        document = build_document()
    except CatalogueError as error:
        print(f"capability_catalogue: {error}", file=sys.stderr)
        return 2

    text = render(document)
    if args.check:
        current = read_current()
        if current is None:
            print(
                f"capability_catalogue: {OUTPUT_PATH.relative_to(REPO_ROOT)} is missing "
                "or does not parse",
                file=sys.stderr)
            return 1
        if current != document:
            print(
                "capability_catalogue: capabilities.json is out of date with "
                f"{document['source']}; run python3 scripts/capability_catalogue.py",
                file=sys.stderr)
            return 1
        print("capability_catalogue: OK")
        return 0

    OUTPUT_PATH.parent.mkdir(parents=True, exist_ok=True)
    OUTPUT_PATH.write_text(text, encoding="utf-8")
    print(
        f"capability_catalogue: wrote {OUTPUT_PATH.relative_to(REPO_ROOT)} "
        f"({len(document['workflows'])} workflow(s), {len(document['groups'])} group(s))")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
