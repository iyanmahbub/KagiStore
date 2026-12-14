#!/usr/bin/env python3
"""Generate a stable signature for a failed CI run's actionable diagnostics."""
from __future__ import annotations

import hashlib
import json
import re
import sys
from pathlib import Path

ANSI = re.compile(r"\x1b\[[0-?]*[ -/]*[@-~]")
MARKERS = re.compile(
    r"(?:\berror:|\bfatal error\b|\bwarning:|\btest case .+ failed\b|\btests? failed\b|"
    r"\bbuild failed\b|\barchive failed\b|\bfailure\b|\bexception\b|\bnot found\b|"
    r"\bno such file\b|\bunable to\b|\bprocess completed with exit code\b|##\[error\])",
    re.IGNORECASE,
)
TIMESTAMP = re.compile(r"\b\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}:\d{2}(?:\.\d+)?Z?\b")
UUID = re.compile(r"\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b", re.I)


def normalize(line: str) -> str:
    line = ANSI.sub("", line)
    # `gh run view --log` prefixes each row with workflow, job and step columns.
    if "\t" in line:
        line = line.split("\t", 2)[-1]
    line = TIMESTAMP.sub("<TIME>", line)
    line = UUID.sub("<UUID>", line)
    line = re.sub(r"(?<=\.swift:)\d+(?::\d+)?(?=:\s*(?:error|warning):)", "<LOCATION>", line, flags=re.I)
    line = re.sub(r"\s+", " ", line).strip()
    return line[:1_200]


def signature_for(text: str) -> dict[str, object]:
    diagnostics = sorted({normalized for raw in text.splitlines() if MARKERS.search(raw)
                          if (normalized := normalize(raw))})
    if not diagnostics:
        diagnostics = ["workflow failed without a structured compiler, lint, or test diagnostic"]
    payload = "\n".join(diagnostics).encode("utf-8", errors="replace")
    return {
        "signature": hashlib.sha256(payload).hexdigest(),
        "error_count": len(diagnostics),
    }


def main() -> int:
    if len(sys.argv) != 2:
        print("Usage: ci-repair-signature.py <run-log>", file=sys.stderr)
        return 2
    try:
        text = Path(sys.argv[1]).read_text(encoding="utf-8", errors="replace")
    except OSError as error:
        print(f"Could not read CI log: {error}", file=sys.stderr)
        return 1
    print(json.dumps(signature_for(text), sort_keys=True))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
