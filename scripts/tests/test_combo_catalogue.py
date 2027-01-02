"""Parity tests for the combined capability catalogue.

The app and the site each list the same workflows. Neither list is allowed to
drift: this compares the Swift catalogue's identifiers with the site's, checks
that every group is rendered, and re-asserts the guards from earlier stages.
"""

from __future__ import annotations

import json
import re
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent.parent
CATALOGUE = (REPO_ROOT / "KagiStoreKit" / "Sources" / "Installation" / "Diagnostics"
             / "CompanionCapabilityCatalogue.swift")
BUILD = REPO_ROOT / "docs" / "website" / "build.py"
SITE_PAGE = REPO_ROOT / "docs" / "website" / "capabilities.html"
CAPABILITIES = REPO_ROOT / "docs" / "website" / "data" / "capabilities.json"
TOOLS = REPO_ROOT / "KagiStore" / "Features" / "Tools" / "ToolsView.swift"
GROUPS = ["Install", "Sources", "Signing", "Certificates", "Refresh", "Devices", "Tools", "Data"]


def swift_ids() -> set[str]:
    source = CATALOGUE.read_text(encoding="utf-8")
    return set(re.findall(r'id: "([a-z0-9-]+)", group:', source))


def site_ids() -> set[str]:
    """The ids the site renders, read from the generated catalogue.

    The site no longer keeps its own copy of the list: `build.py` renders
    `data/capabilities.json`, and `scripts/capability_catalogue.py --check`
    proves that file still matches the Swift catalogue.
    """
    document = json.loads(CAPABILITIES.read_text(encoding="utf-8"))
    return {item["id"] for item in document["workflows"]}


class CatalogueParityTests(unittest.TestCase):
    def test_the_app_and_the_site_list_the_same_workflows(self) -> None:
        self.assertEqual(swift_ids(), site_ids())

    def test_every_group_is_present_in_both(self) -> None:
        source = CATALOGUE.read_text(encoding="utf-8")
        document = json.loads(CAPABILITIES.read_text(encoding="utf-8"))
        for group in GROUPS:
            self.assertIn(f'group: "{group}"', source)
            self.assertIn(group, document["groups"])
            self.assertIn(f"<h2>{group}</h2>", SITE_PAGE.read_text(encoding="utf-8"))

    def test_the_catalogue_keeps_the_honest_states(self) -> None:
        source = CATALOGUE.read_text(encoding="utf-8")
        for state in ("case native", "case companion", "case setupOnce", "case restricted"):
            self.assertIn(state, source)
        self.assertIn("does not execute a guest app", source)
        self.assertIn("an app cannot grant itself the entitlement", source)
        self.assertIn("can be revoked for every user at once", source)

    def test_no_workflow_is_silently_absent(self) -> None:
        # Every entry states a state; an entry with no availability would not parse.
        source = CATALOGUE.read_text(encoding="utf-8")
        entries = re.findall(r"Workflow\(\n\s+id: \"", source)
        stated = re.findall(r"availability: \.(native|companion|setupOnce|restricted)", source)
        self.assertEqual(len(entries), len(stated))

    def test_the_rendered_page_carries_every_workflow(self) -> None:
        page = SITE_PAGE.read_text(encoding="utf-8")
        for identifier in swift_ids():
            self.assertIn(f'data-workflow="{identifier}"', page)
        for group in GROUPS:
            self.assertIn(f"<h2>{group}</h2>", page)

    def test_the_page_does_not_call_anything_installed(self) -> None:
        page = SITE_PAGE.read_text(encoding="utf-8")
        self.assertNotIn("is installed", page.lower())
        self.assertIn("still not an installation", page)

    def test_the_tools_screen_shows_the_summary(self) -> None:
        source = TOOLS.read_text(encoding="utf-8")
        self.assertIn("CompanionCapabilityCatalogue.summary", source)
        self.assertIn("capabilitiesCard", source)


class GuardTests(unittest.TestCase):
    def test_digest_gate_is_still_fail_closed(self) -> None:
        policy = (REPO_ROOT / "KagiStoreKit" / "Sources" / "Downloads" / "Admission"
                  / "DownloadIntegrityPolicy.swift").read_text(encoding="utf-8")
        self.assertIn("return .refused(.digestMissing)", policy)

    def test_refusals_and_readiness_are_intact(self) -> None:
        store = (REPO_ROOT / "KagiStore" / "App" / "State" / "SourceStore.swift").read_text(
            encoding="utf-8")
        self.assertIn("downloadRefusals", store)
        self.assertIn("sourceReadiness", store)
        view = (REPO_ROOT / "KagiStore" / "Features" / "Store" / "Sources"
                / "SourcesView.swift").read_text(encoding="utf-8")
        self.assertIn('Text("Not downloaded")', view)
        row = (REPO_ROOT / "KagiStore" / "Features" / "Store" / "Today"
               / "StoreComponents.swift").read_text(encoding="utf-8")
        self.assertIn("entry.verificationBadge", row)

    def test_signing_defaults_are_unchanged(self) -> None:
        self.assertIn("allowFallback: Bool = false",
                      (REPO_ROOT / "KagiStoreKit" / "Sources" / "Signing" / "Contracts"
                       / "SigningConfiguration.swift").read_text(encoding="utf-8"))
        self.assertIn("var allowPipelineFallback = false",
                      (REPO_ROOT / "KagiStore" / "App" / "State" / "SigningStore.swift")
                      .read_text(encoding="utf-8"))
        self.assertTrue((REPO_ROOT / "KagiStoreKit" / "Sources" / "Signing" / "Contracts"
                         / "SigningFailureRemedy.swift").exists())

    def test_account_and_container_boundaries_are_unchanged(self) -> None:
        self.assertTrue((REPO_ROOT / "KagiStoreKit" / "Sources" / "Accounts" / "Sessions"
                         / "AccountFailureRemedy.swift").exists())
        self.assertIn("supportsGuestExecution = false",
                      (REPO_ROOT / "KagiStoreKit" / "Sources" / "OnDevice" / "GuestContainers"
                       / "ContainerIsolation.swift").read_text(encoding="utf-8"))

    def test_the_management_resolver_is_untouched(self) -> None:
        source = (REPO_ROOT / "KagiStore" / "Features" / "AppManagement"
                  / "AppManagementStateResolver.swift").read_text(encoding="utf-8")
        for forbidden in ("capability", "companion", "digestUnpublished"):
            self.assertNotIn(f"case {forbidden}", source)

    def test_the_bringup_gate_still_runs(self) -> None:
        self.assertIn("check_bringup.py",
                      (REPO_ROOT / "scripts" / "preflight.sh").read_text(encoding="utf-8"))


if __name__ == "__main__":
    unittest.main()
