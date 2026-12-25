#!/usr/bin/env python3
"""Validate commit messages in a revision range."""

from __future__ import annotations

import argparse
import re
import subprocess
import sys

FORBIDDEN_COMMIT_MARKERS = re.compile(
    r"(?im)^(?:co-authored-by|signed-off-by|reviewed-by|tested-by|acked-by|"
    r"co-committed-by|generated-by):\s*.+$"
)
AUTOMATION_COAUTHOR = (
    "Co-authored-by: arena-ai-coding-agent[bot] "
    "<298482267+arena-ai-coding-agent[bot]@users.noreply.github.com>"
)


def commit_message_violations(message: str) -> list[str]:
    """Return disallowed trailers, ignoring only Arena's exact auto-added attribution."""
    message_without_automation_trailer = "\n".join(
        line for line in message.splitlines() if line.strip() != AUTOMATION_COAUTHOR
    )
    return [
        match.group(0).strip()
        for match in FORBIDDEN_COMMIT_MARKERS.finditer(message_without_automation_trailer)
    ]


def messages(base: str | None, head: str) -> list[tuple[str, str]]:
    if base is None:
        result = subprocess.run(
            ["git", "show", "-s", "--format=%H%x00%B", head],
            check=True, capture_output=True, text=True,
        )
        commit, _, message = result.stdout.partition("\0")
        return [(commit, message)]
    result = subprocess.run(
        ["git", "log", "--format=%H%x00%B%x1e", f"{base}..{head}"],
        check=True, capture_output=True, text=True,
    )
    commits: list[tuple[str, str]] = []
    for record in result.stdout.split("\x1e"):
        record = record.strip("\n")
        if not record:
            continue
        commit, separator, message = record.partition("\0")
        if separator:
            commits.append((commit, message))
    return commits


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--range", nargs=2, metavar=("BASE", "HEAD"))
    args = parser.parse_args()
    base, head = args.range if args.range else (None, "HEAD")
    try:
        commits = messages(base, head)
    except (OSError, subprocess.CalledProcessError) as error:
        print(f"check_commits: unable to inspect history: {error}", file=sys.stderr)
        return 2
    violations = [
        (commit, marker)
        for commit, message in commits
        for marker in commit_message_violations(message)
    ]
    if violations:
        for commit, marker in violations:
            print(f"{commit[:12]}: disallowed commit message marker: {marker}", file=sys.stderr)
        return 1
    print(f"check_commits: OK ({len(commits)} commit(s))")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
