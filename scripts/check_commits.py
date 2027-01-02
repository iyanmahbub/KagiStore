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

CONVENTIONAL_SUBJECT = re.compile(
    r"^(?:feat|fix|perf|refactor|style|test|docs|build|ci|chore|revert)"
    r"(?:\([a-z0-9._/-]+\))?!?: .{1,60}$"
)

def commit_message_violations(message: str) -> list[str]:
    """Return all disallowed attribution, signing, review and generation trailers."""
    return [
        match.group(0).strip()
        for match in FORBIDDEN_COMMIT_MARKERS.finditer(message)
    ]

def conventional_subject_violations(message: str) -> list[str]:
    """Require a concise Conventional Commit subject for the latest commit."""
    subject = message.splitlines()[0].strip() if message.splitlines() else ""
    if len(subject) > 72 or not CONVENTIONAL_SUBJECT.fullmatch(subject):
        return ["commit subject must use type(scope): summary and be at most 72 characters"]
    return []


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
    parser.add_argument(
        "--require-conventional", action="store_true",
        help="validate the subject of the selected commit range")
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
    if args.require_conventional:
        violations.extend(
            (commit, problem)
            for commit, message in commits
            for problem in conventional_subject_violations(message)
        )
    if violations:
        for commit, marker in violations:
            print(f"{commit[:12]}: disallowed commit message marker: {marker}", file=sys.stderr)
        return 1
    print(f"check_commits: OK ({len(commits)} commit(s))")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
