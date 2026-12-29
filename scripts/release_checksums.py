#!/usr/bin/env python3
"""SHA-256 helpers for release artifacts.

A release entry is only trustworthy if the checksum published beside it is the
checksum of the file that was actually shipped. These helpers produce and check
that digest, and write the ``checksums.txt`` statement a release attaches to its
assets.

Usage:
    python3 scripts/release_checksums.py <artifact> [<artifact> ...]
    python3 scripts/release_checksums.py --verify <artifact> <sha256>
    python3 scripts/release_checksums.py --check-metadata <artifact> <version>

``--check-metadata`` reads ``docs/website/data/releases.json`` and fails when the
artifact's digest does not match the published entry for ``version``.
"""

from __future__ import annotations

import hashlib
import json
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
METADATA_PATH = REPO_ROOT / "docs" / "website" / "data" / "releases.json"

CHUNK = 1024 * 1024


def sha256_of(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(CHUNK), b""):
            digest.update(chunk)
    return digest.hexdigest()


def verify(path: Path, expected: str) -> bool:
    return sha256_of(path) == expected.strip().lower()


def statement_for(path: Path) -> str:
    """A single ``<digest>  <name>`` line, in the format ``shasum -a 256`` uses."""
    return f"{sha256_of(path)}  {path.name}"


def published_digest(version: str, name: str, path: Path = METADATA_PATH) -> str | None:
    """The digest recorded for ``name`` in the release named ``version``."""
    data = json.loads(path.read_text(encoding="utf-8"))
    for release in data.get("releases", []):
        if release.get("version") != version:
            continue
        for artifact in release.get("artifacts", []):
            if artifact.get("name") == name:
                digest = artifact.get("sha256")
                return digest if isinstance(digest, str) else None
    return None


def main(argv: list[str]) -> int:
    args = argv[1:]
    if not args:
        print(__doc__.strip(), file=sys.stderr)
        return 2

    if args[0] == "--verify":
        if len(args) != 3:
            print("usage: --verify <artifact> <sha256>", file=sys.stderr)
            return 2
        path = Path(args[1])
        ok = verify(path, args[2])
        print(("verified: " if ok else "MISMATCH: ") + path.name)
        if not ok:
            print(f"  computed {sha256_of(path)}")
            print(f"  recorded {args[2].strip().lower()}")
        return 0 if ok else 1

    if args[0] == "--check-metadata":
        if len(args) != 3:
            print("usage: --check-metadata <artifact> <version>", file=sys.stderr)
            return 2
        path = Path(args[1])
        recorded = published_digest(args[2], path.name)
        if recorded is None:
            print(f"no published digest for {path.name} in {args[2]}", file=sys.stderr)
            return 1
        if not verify(path, recorded):
            print(
                f"MISMATCH: {path.name} does not match the digest published for {args[2]}",
                file=sys.stderr)
            return 1
        print(f"matches published digest: {path.name} ({args[2]})")
        return 0

    status = 0
    for argument in args:
        path = Path(argument)
        if not path.is_file():
            print(f"not a file: {path}", file=sys.stderr)
            status = 1
            continue
        print(statement_for(path))
    return status


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
