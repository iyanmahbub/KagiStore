#!/usr/bin/env python3
"""Ensure existing legal header blocks remain unchanged in a revision range."""

from __future__ import annotations

import argparse
import re
import subprocess
import sys

TEXT_SUFFIXES = {".swift", ".h", ".m", ".mm", ".c", ".cc", ".cpp", ".py", ".sh", ".rb", ".md", ".txt"}
LICENSE_MARKERS = (
    "SPDX-License-Identifier:",
    "Licensed under the Apache License",
    "Licensed under the MIT License",
    "Licensed under the BSD License",
    "Permission is hereby granted, free of charge",
    "Permission to use, copy, modify, and/or distribute",
    "Redistribution and use in source and binary forms",
    "ISC License",
    "third-party attribution",
    "third party attribution",
)


def git_bytes(*arguments: str) -> bytes:
    return subprocess.run(
        ["git", *arguments], check=True, capture_output=True
    ).stdout


def protected_header(text: str) -> str | None:
    lines = text.splitlines(keepends=True)
    prefix: list[str] = []
    for line in lines[:40]:
        stripped = line.strip()
        if not stripped or stripped.startswith(("//", "/*", "*", "#", "--")):
            prefix.append(line)
            continue
        break
    block = "".join(prefix)
    if any(marker.casefold() in block.casefold() for marker in LICENSE_MARKERS):
        return block
    if re.search(r"(?im)^\s*(?://|#|\*)\s*Copyright\s+\(c\)\s+(?!KagiStore\b)", block):
        return block
    return None


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("base")
    parser.add_argument("head")
    args = parser.parse_args()
    try:
        raw = git_bytes("diff", "--name-only", "--diff-filter=ACMR", "-z", args.base, args.head)
        paths = [path.decode("utf-8", errors="surrogateescape") for path in raw.split(b"\0") if path]
        checked = 0
        failures: list[str] = []
        for path in paths:
            from pathlib import PurePosixPath
            if PurePosixPath(path).suffix.lower() not in TEXT_SUFFIXES:
                continue
            try:
                before = git_bytes("show", f"{args.base}:{path}").decode("utf-8")
                after = git_bytes("show", f"{args.head}:{path}").decode("utf-8")
            except (subprocess.CalledProcessError, UnicodeDecodeError):
                continue
            header = protected_header(before)
            if header is not None:
                checked += 1
                if not after.startswith(header):
                    failures.append(path)
    except (OSError, subprocess.CalledProcessError) as error:
        print(f"check_license_headers: unable to inspect range: {error}", file=sys.stderr)
        return 2
    if failures:
        print("protected legal header changed: " + ", ".join(failures), file=sys.stderr)
        return 1
    print(f"check_license_headers: OK ({checked} protected header(s) checked)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
