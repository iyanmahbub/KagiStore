#!/usr/bin/env python3
"""Generate a concise Conventional Commit draft from staged repository paths."""

from __future__ import annotations

import subprocess
import sys
from pathlib import PurePosixPath


def staged_paths() -> list[str]:
    result = subprocess.run(
        ["git", "diff", "--cached", "--name-only", "--diff-filter=ACMR", "-z"],
        check=True, capture_output=True,
    )
    return [path.decode("utf-8", errors="replace")
            for path in result.stdout.split(b"\0") if path]


def classify(paths: list[str]) -> tuple[str, str, str]:
    if any(path.startswith(".github/workflows/") for path in paths):
        return "ci", "workflows", "update automation pipeline"
    if any(path.startswith("docs/release-notes/") or path == "CHANGELOG.md"
           for path in paths):
        return "docs", "release", "update release notes"
    if any(path.startswith("docs/website/") for path in paths):
        return "docs", "website", "update website experience"
    if any(path.startswith("scripts/tests/") for path in paths):
        return "test", "ci", "update regression coverage"
    if any(path.startswith("KagiStoreKit/Sources/Signing/") for path in paths):
        return "fix", "signing", "update signing implementation"
    if any(path.startswith("KagiStoreKit/Sources/") for path in paths):
        return "feat", "core", "update core functionality"
    if any(path.startswith("KagiStore/") for path in paths):
        return "feat", "app", "update app experience"
    if any(path.startswith("scripts/") for path in paths):
        return "chore", "tooling", "update engineering automation"
    return "chore", "repo", "update project files"


def main() -> int:
    try:
        paths = staged_paths()
    except (OSError, subprocess.CalledProcessError) as error:
        print(f"generate_commit_message: cannot inspect staged files: {error}",
              file=sys.stderr)
        return 2
    if not paths:
        print("generate_commit_message: stage changes before creating a commit",
              file=sys.stderr)
        return 2

    kind, scope, summary = classify(paths)
    subject = f"{kind}({scope}): {summary}"
    directories = sorted({str(PurePosixPath(path).parent) for path in paths})
    visible = ", ".join(directories[:3])
    if len(directories) > 3:
        visible += f", and {len(directories) - 3} more areas"
    print(subject)
    print()
    print(f"- Update {len(paths)} staged file(s) across {visible}.")
    print("- Review this summary against the staged diff before committing.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
