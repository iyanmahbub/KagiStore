#!/usr/bin/env python3
"""Amend the checked-out commit to a one-line Conventional Commit message."""
from __future__ import annotations

import re
import subprocess
import sys

PREFIXES = "feat|fix|refactor|perf|test|docs|build|ci|chore|style|revert"
SUBJECT = re.compile(rf"(?:{PREFIXES})(?:\([a-z0-9][a-z0-9-]*\))?: [a-z][^\r\n]*")
FALLBACK = "chore: update repository"


def current_message() -> str:
    return subprocess.check_output(
        ["git", "log", "-1", "--format=%B"], text=True, encoding="utf-8"
    ).rstrip("\n")


def is_valid(message: str) -> bool:
    return (
        "\n" not in message
        and message == message.strip()
        and len(message) < 65
        and SUBJECT.fullmatch(message) is not None
        and re.search(r"\s\(#\d+\)$", message) is None
        and re.search(r"\s+\[(?:skip|no)[ -]ci\]$", message, re.IGNORECASE) is None
        and not re.search(r"(?:Co-authored-by|Signed-off-by|Reviewed-by):", message, re.IGNORECASE)
        and not message.endswith(".")
    )


def canonical_subject(message: str) -> str:
    lines = message.splitlines()
    subject = lines[0].strip() if lines else ""
    subject = re.sub(r"\s+\(#\d+\)$", "", subject)
    subject = re.sub(r"\s+\[(?:skip|no)[ -]ci\]$", "", subject, flags=re.IGNORECASE)
    if is_valid(subject):
        return subject
    return FALLBACK


def main() -> int:
    original = current_message()
    if is_valid(original):
        print("Latest commit message already satisfies the one-line Conventional Commit policy.")
        return 0
    subject = canonical_subject(original)
    subprocess.run(["git", "commit", "--amend", "-m", subject], check=True)
    print(f"Amended latest commit message to: {subject}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
