#!/usr/bin/env python3
"""Cross-checks the installation routes the app declares against the routes the site publishes.

Two surfaces claim the same thing. `FirstInstallationEvaluator.swift` names the routes
the app can judge; `data/installation-methods.json` names the routes the site documents.
If they drift, the app either offers something the site never explains or refuses
something the site promises.

It also enforces the finding the investigation reached, as a rule rather than a
paragraph: **a first installation always needs either a computer or a signer already
on the device.** A route that claims otherwise would be the kind of claim this project
exists not to make, so it fails the gate with the reason.
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
SWIFT = REPO_ROOT / "KagiStoreKit" / "Sources" / "OnDevice" / "Installation" / "FirstInstallationEvaluator.swift"
METHODS = REPO_ROOT / "docs" / "website" / "data" / "installation-methods.json"

STATUSES = {"available", "limited", "planned", "blocked", "unverified", "unavailable"}
SIGNER_WORDS = ("signing app", "signer", "xcode", "certificate", "identity", "profile", "signed")


def swift_routes() -> set[str]:
    text = SWIFT.read_text(encoding="utf-8")
    return set(re.findall(r'case \w+ = "([a-z0-9-]+)"', text))


def is_first_install(method: dict) -> bool:
    return not any("already installed" in str(item).lower() for item in method.get("requires") or [])


def evaluator_first_install_cases() -> set[str]:
    """The cases in the `true` branch of `canPerformFirstInstallation`."""
    text = SWIFT.read_text(encoding="utf-8")
    body = text[text.index("canPerformFirstInstallation"):]
    body = body[body.index("switch self {"):]
    body = body[: body.index("\n        }")]
    true_branch = body.split("true", 1)[0]
    return set(re.findall(r"\.(\w+)", true_branch))


def check() -> list[str]:
    problems: list[str] = []
    methods = json.loads(METHODS.read_text(encoding="utf-8"))["methods"]
    identifiers = {method["id"] for method in methods}
    routes = swift_routes()

    missing_in_swift = sorted(identifiers - routes)
    missing_on_site = sorted(routes - identifiers)
    for identifier in missing_in_swift:
        problems.append(f"the site documents '{identifier}' but the evaluator cannot judge it")
    for identifier in missing_on_site:
        problems.append(f"the evaluator judges '{identifier}' but the site never documents it")

    for method in methods:
        where = method["id"]
        requires = method.get("requires") or []
        if not requires:
            problems.append(f"{where} lists no prerequisites")
        status = method.get("status")
        if status not in STATUSES:
            problems.append(f"{where} has unknown status '{status}'")
        first = is_first_install(method)
        computer = method.get("computer") or []
        signer_named = any(
            word in " ".join(requires).lower() for word in SIGNER_WORDS)
        if first and not computer and not signer_named:
            problems.append(
                f"{where} claims a first installation with no computer and no signer named; "
                "iOS installs only packages signed by an identity, so this claim cannot be true")
        # A first installation that needs no computer must name the signer it uses.
        if first and not computer and method.get("pairing") == "none" and not signer_named:
            problems.append(f"{where} needs no computer and no pairing but never says who signs")

    first_install = [method for method in methods if is_first_install(method)]
    if not first_install:
        problems.append("no route can perform a first installation")
    if not any(method.get("computer") for method in first_install):
        problems.append("no first-install route involves a computer, which contradicts the sources")

    # The evaluator's own vocabulary has to stay honest too: the cases it answers
    # `true` for are exactly the routes it lets perform a first installation.
    first_install_cases = evaluator_first_install_cases()
    normalised = {name.replace("-", "").replace("_", "").lower()
                  for name in first_install_cases}
    for method in first_install:
        key = method["id"].replace("-", "").replace("_", "").lower()
        if key not in normalised:
            problems.append(
                f"{method['id']} is a first installation on the site but the evaluator does not "
                "classify it as one")
    return problems


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--json", action="store_true", help="print the findings as JSON")
    arguments = parser.parse_args(argv)
    problems = check()
    if arguments.json:
        print(json.dumps({"problems": problems}, indent=2))
    else:
        for problem in problems:
            print(f"problem: {problem}", file=sys.stderr)
    if problems:
        print(f"check_installation_routes: {len(problems)} problem(s)", file=sys.stderr)
        return 1
    print("check_installation_routes: OK")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
