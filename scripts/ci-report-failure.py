#!/usr/bin/env python3
"""Put a bounded failing-command log tail in the run summary and check annotation."""
from __future__ import annotations

import os
import re
import sys
from pathlib import Path

DIAGNOSTIC = re.compile(
    r"error:|fatal error|failed|failure|exception|traceback|not found|no such file|"
    r"unable|not available|reinstalling it|undefined symbol|ld:|swiftc:|xcodebuild:|make: \*\*\*|brew install",
    re.IGNORECASE,
)


def escape_command(value: str) -> str:
    return value.replace("%", "%25").replace("\r", "%0D").replace("\n", "%0A").replace(":", "%3A").replace(",", "%2C")


def main() -> int:
    if len(sys.argv) != 3:
        print("Usage: ci-report-failure.py <title> <log-path>", file=sys.stderr)
        return 2
    title, raw_path = sys.argv[1:]
    path = Path(raw_path)
    try:
        lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
    except OSError as error:
        lines = [f"Unable to read command log {path}: {error}"]
    tail = lines[-80:]
    selected = [line for line in lines if DIAGNOSTIC.search(line)][-12:] or tail[-20:]
    summary = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary:
        with Path(summary).open("a", encoding="utf-8") as output:
            output.write(f"## {title} (log tail)\n\n```text\n")
            output.write("\n".join(tail) + "\n")
            output.write("```\n")
    details = " | ".join(selected)[:3500]
    print(f"::error title={title} diagnostics::{escape_command(details)}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
