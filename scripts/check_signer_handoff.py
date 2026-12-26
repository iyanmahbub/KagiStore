#!/usr/bin/env python3
"""Checks that the signer handoff exists, is wired in, and does not invent an integration.

Three claims are easy to make and hard to keep true, so each is a rule here:

* a package handed back by another app is **never trusted** — validation must go through
  `SignerHandoffValidator`, which reuses the same inspection KagiStore applies to imports;
* no **undocumented interface** is used — no URL-scheme probing, no `canOpenURL`, because no
  signing app publishes a scheme KagiStore may rely on;
* no stage **claims installation** — iOS gives no such signal to a third-party app.
"""

from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
HANDOFF = REPO_ROOT / "KagiStoreKit" / "Sources" / "OnDevice" / "Installation" / "SignerHandoff.swift"
STORE = REPO_ROOT / "KagiStore" / "App" / "State" / "SignerHandoffStore.swift"
SECTION = REPO_ROOT / "KagiStore" / "Features" / "Installation" / "SignerHandoffSection.swift"
ENVIRONMENT = REPO_ROOT / "KagiStore" / "App" / "Environment" / "AppEnvironment.swift"
INJECTION = REPO_ROOT / "KagiStore" / "KagiStoreApp.swift"
INSTALL_VIEW = REPO_ROOT / "KagiStore" / "Features" / "Installation" / "InstallationView.swift"

STAGES = {
    "imported", "inspected", "awaitingSigner", "sentToSigner", "signedReturned",
    "readyForHandoff", "handoffCompleted", "outcomeUnknown", "failed", "cancelled",
}
METHODS = {"shareSheet", "saveToFiles", "documentPickerReturn"}
FORBIDDEN_INTERFACES = ("canOpenURL", "UIApplication.shared.open", "openURL(", "LSApplicationQueriesSchemes")


def read(path: Path) -> str:
    return path.read_text(encoding="utf-8") if path.is_file() else ""


def check() -> list[str]:
    problems: list[str] = []
    for path in (HANDOFF, STORE, SECTION):
        if not path.is_file():
            problems.append(f"missing {path.relative_to(REPO_ROOT)}")
    if problems:
        return problems

    handoff = read(HANDOFF)
    store = read(STORE)
    section = read(SECTION)

    # The lifecycle vocabulary has to be complete and identical everywhere.
    declared_stages = set(re.findall(r"^    case (\w+)$", handoff, flags=re.MULTILINE))
    missing_stages = sorted(STAGES - declared_stages)
    for stage in missing_stages:
        problems.append(f"SignerHandoffStage is missing '{stage}'")
    documented = ", ".join(sorted(STAGES))
    if documented not in read(REPO_ROOT / "docs" / "engineering" / "implementation" / "signer-handoff.md"):
        problems.append("docs/engineering/implementation/signer-handoff.md does not list the stages")

    declared_methods = set(re.findall(r"^    case (shareSheet|saveToFiles|documentPickerReturn)$",
                                      handoff, flags=re.MULTILINE))
    for method in sorted(METHODS - declared_methods):
        problems.append(f"SignerHandoffMethod is missing '{method}'")

    # No undocumented interface, anywhere in the handoff code.
    for name, text in (("SignerHandoff.swift", handoff), ("SignerHandoffStore.swift", store),
                       ("SignerHandoffSection.swift", section)):
        for forbidden in FORBIDDEN_INTERFACES:
            if forbidden in text:
                problems.append(f"{name} uses '{forbidden}', which is not a documented interface")

    # Validation is real validation, and it is the same one imports get.
    if "service.inspect" not in handoff:
        problems.append("SignerHandoffValidator does not inspect the returned package")
    for requirement in ("signatureVerified", "coversMainBundle", "bundleMismatch", "missingProfile"):
        if requirement not in handoff:
            problems.append(f"SignerHandoffValidator never checks {requirement}")
    if "public var isInstallationEvidence: Bool { false }" not in handoff:
        problems.append("a handoff stage may claim installation; none may")

    # The app drives the workflow through the store, and the store through the validator.
    if "validateReturned" not in store:
        problems.append("SignerHandoffStore never re-validates a returned package")
    if "IPAInspectionService" in section:
        problems.append("SignerHandoffSection inspects packages itself; inspection belongs in the store")
    if "markSent(.shareSheet)" not in section and "markSent(.saveToFiles)" not in section:
        problems.append("SignerHandoffSection never records a handoff method")

    environment = read(ENVIRONMENT)
    if "let signerHandoffStore: SignerHandoffStore" not in environment:
        problems.append("AppEnvironment does not hold a SignerHandoffStore")
    if "SignerHandoffStore()" not in environment:
        problems.append("AppEnvironment never constructs the signer handoff store")
    if "environment.signerHandoffStore" not in read(INJECTION):
        problems.append("KagiStoreApp never injects the signer handoff store")
    if "SignerHandoffSection()" not in read(INSTALL_VIEW):
        problems.append("the installation screen never shows the signer handoff")

    return problems


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.parse_args(argv)
    problems = check()
    for problem in problems:
        print(f"problem: {problem}", file=sys.stderr)
    if problems:
        print(f"check_signer_handoff: {len(problems)} problem(s)", file=sys.stderr)
        return 1
    print("check_signer_handoff: OK")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
