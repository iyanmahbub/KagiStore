#!/usr/bin/env python3
"""Check staged or committed file content for credentials and oversized files."""

from __future__ import annotations

import re
import subprocess
import sys

MAX_BYTES = 10 * 1024 * 1024
PATTERNS = (
    re.compile(rb"-----BEGIN (?:RSA |EC |OPENSSH |DSA )?PRIVATE KEY-----"),
    re.compile(rb"\bAKIA[0-9A-Z]{16}\b"),
    re.compile(rb"\b(?:gh[pousr]_[A-Za-z0-9_]{20,}|github_pat_[A-Za-z0-9_]{20,})\b"),
    re.compile(
        rb"(?i)\b(?:password|passwd|secret|api[_-]?key|access[_-]?token)"
        rb"\s*[:=]\s*['\"][^'\"\r\n]{12,}['\"]"
    ),
)


TEST_FIXTURE_PREFIXES = (
    "KagiStoreKit/Tests/", "KagiStoreTests/", "KagiStoreUITests/",
    "scripts/tests/",
)


def patterns_for_path(path: str) -> tuple[re.Pattern[bytes], ...]:
    """Allow synthetic password examples in tests but still block real key/token formats."""
    return PATTERNS[:3] if path.startswith(TEST_FIXTURE_PREFIXES) else PATTERNS


def git_output(arguments: list[str]) -> bytes:
    return subprocess.run(
        ["git", *arguments], check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE
    ).stdout


def main() -> int:
    if len(sys.argv) == 4 and sys.argv[1] == "--range":
        base, head = sys.argv[2:]
        paths = [
            path.decode("utf-8", errors="surrogateescape")
            for path in git_output(
                ["diff", "--name-only", "--diff-filter=ACMR", "-z", base, head]
            ).split(b"\0")
            if path
        ]
        source = lambda path: git_output(["show", f"{head}:{path}"])
        label = "Changed-content"
    elif len(sys.argv) == 1:
        paths = [
            path.decode("utf-8", errors="surrogateescape")
            for path in git_output(
                ["diff", "--cached", "--name-only", "--diff-filter=ACMR", "-z"]
            ).split(b"\0")
            if path
        ]
        source = lambda path: git_output(["show", f":{path}"])
        label = "Staged-content"
    else:
        print(f"usage: {sys.argv[0]} [--range BASE HEAD]", file=sys.stderr)
        return 2

    failures: list[str] = []
    for path in paths:
        blob = source(path)
        if len(blob) > MAX_BYTES:
            failures.append(f"{path}: file exceeds the 10 MiB limit")
            continue
        if b"\0" in blob:
            continue
        for pattern in patterns_for_path(path):
            match = pattern.search(blob)
            if match:
                line = blob[: match.start()].count(b"\n") + 1
                failures.append(f"{path}:{line}: possible embedded credential; remove it")
                break
    if failures:
        print(f"{label} checks failed:", file=sys.stderr)
        print("\n".join(f"  {failure}" for failure in failures), file=sys.stderr)
        return 1
    print(f"{label} checks passed ({len(paths)} file(s)).")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
