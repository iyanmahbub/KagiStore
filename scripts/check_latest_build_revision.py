#!/usr/bin/env python3
"""Decide whether commits newer than a workflow run invalidate its IPA build."""

from __future__ import annotations

import argparse
import subprocess
import sys

BUILD_PREFIXES = (
    "KagiStore/",
    "KagiStoreKit/Sources/",
    "Extensions/",
    "config/",
)
BUILD_FILES = {
    ".github/workflows/ci.yml",
    ".github/workflows/unsigned-ipa.yml",
    "Package.swift",
    "Package.resolved",
    "KagiStoreKit/Package.swift",
    "KagiStoreKit/Package.resolved",
    "project.yml",
    "docs/release-notes/unreleased.json",
    "scripts/preflight.sh",
    "scripts/render_release_notes.py",
    "scripts/rebrand.sh",
    "scripts/rebrand.py",
    "scripts/check_swift_toolchain.sh",
    "scripts/check_repo.py",
    "scripts/check_staged.py",
    "scripts/check_website.py",
    "scripts/check_release_metadata.py",
    "scripts/check_site_data.py",
    "scripts/check_release_automation.py",
    "scripts/check_installation_routes.py",
    "scripts/check_signer_handoff.py",
    "scripts/check_bringup.py",
    "scripts/check_pages_artifacts.py",
    "scripts/capability_catalogue.py",
    "scripts/generate_feed.py",
    "scripts/check_latest_build_revision.py",
}


def requires_rebuild(paths: list[str]) -> bool:
    return any(
        path in BUILD_FILES or path.startswith(BUILD_PREFIXES)
        for path in paths
    )


def git_output(*arguments: str) -> str:
    result = subprocess.run(
        ["git", *arguments], check=True, capture_output=True, text=True)
    return result.stdout.strip()


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base", required=True)
    parser.add_argument("--latest", required=True)
    args = parser.parse_args(argv)

    try:
        if not git_output("merge-base", "--is-ancestor", args.base, args.latest):
            print("STALE: workflow revision is not an ancestor of the branch head")
            return 10
    except subprocess.CalledProcessError as error:
        # git merge-base --is-ancestor returns 1 for a non-ancestor.
        if error.returncode == 1:
            print("STALE: workflow revision is not an ancestor of the branch head")
            return 10
        print(f"check_latest_build_revision: git ancestry check failed: {error}",
              file=sys.stderr)
        return 2

    try:
        raw = subprocess.run(
            ["git", "diff", "--name-only", "-z", args.base, args.latest],
            check=True, capture_output=True,
        ).stdout
    except subprocess.CalledProcessError as error:
        print(f"check_latest_build_revision: cannot inspect revision diff: {error}",
              file=sys.stderr)
        return 2

    paths = [item.decode("utf-8", errors="replace")
             for item in raw.split(b"\0") if item]
    relevant = [path for path in paths if path in BUILD_FILES
                or path.startswith(BUILD_PREFIXES)]
    if relevant:
        print("STALE: newer commits change IPA build or preflight inputs")
        for path in relevant:
            print(f"  {path}")
        return 10

    print(
        f"SAFE: {len(paths)} newer non-build file(s); "
        "the checked-out app source remains build-equivalent")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
