#!/usr/bin/env python3
"""Check the app URL scheme declarations and interop queries in the source plist."""

from pathlib import Path
import plistlib
import sys


ROOT = Path(__file__).resolve().parents[1]
PLIST_PATH = ROOT / "KagiStore/Resources/Info.plist"


def main() -> int:
    try:
        with PLIST_PATH.open("rb") as source:
            info = plistlib.load(source)
    except (OSError, plistlib.InvalidFileException) as error:
        print(f"Unable to read {PLIST_PATH.relative_to(ROOT)}: {error}", file=sys.stderr)
        return 1

    required_query_schemes = {
        "$(URL_SCHEME)",
        "livecontainer",
        "livecontainer2",
        "livecontainer3",
        "sidestore",
        "altstore",
    }
    query_schemes = set(info.get("LSApplicationQueriesSchemes", []))
    registered_schemes = {
        scheme
        for entry in info.get("CFBundleURLTypes", [])
        for scheme in entry.get("CFBundleURLSchemes", [])
    }
    problems = []
    if "$(URL_SCHEME)" not in registered_schemes:
        problems.append("CFBundleURLTypes must register the build-configured $(URL_SCHEME).")
    missing_queries = sorted(required_query_schemes - query_schemes)
    if missing_queries:
        problems.append("LSApplicationQueriesSchemes is missing: " + ", ".join(missing_queries))
    if info.get("AppURLScheme") != "$(URL_SCHEME)":
        problems.append("AppURLScheme must resolve from the same $(URL_SCHEME) build setting.")

    if problems:
        print("URL scheme plist check failed:", file=sys.stderr)
        for problem in problems:
            print(f"- {problem}", file=sys.stderr)
        return 1

    print("URL scheme plist check passed: app registration and interop query schemes are aligned.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
