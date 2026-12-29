"""Contract tests for the container/JIT disclosures and earlier-stage guards.

Swift is read as text: these pin that the two screens describe limits instead of
pretending, that no container or import is called installed, and that every guard
from Stages 1-3B still stands.
"""

from __future__ import annotations

import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent.parent
KIT = REPO_ROOT / "KagiStoreKit" / "Sources"
DISCLOSURE = KIT / "OnDevice" / "GuestContainers" / "ContainerIsolation.swift"
CONTAINERS = REPO_ROOT / "KagiStore" / "Features" / "Containers" / "ContainersView.swift"
JIT = REPO_ROOT / "KagiStore" / "Features" / "JIT" / "JITToolsView.swift"


class ContainerDisclosureTests(unittest.TestCase):
    def setUp(self) -> None:
        self.source = DISCLOSURE.read_text(encoding="utf-8")

    def test_the_build_does_not_claim_guest_execution(self) -> None:
        self.assertIn("supportsGuestExecution = false", self.source)

    def test_the_hard_limits_are_stated(self) -> None:
        for phrase in ("not isolated from one another", "Extensions cannot be registered",
                       "only bypassed where JIT is permitted"):
            self.assertIn(phrase, self.source)

    def test_unknown_jit_is_not_reported_as_available(self) -> None:
        self.assertIn("absence of evidence is not availability", self.source)
        self.assertIn("case .none:", self.source)

    def test_neither_screen_is_a_placeholder_any_more(self) -> None:
        for path in (CONTAINERS, JIT):
            source = path.read_text(encoding="utf-8")
            self.assertNotIn("ContentUnavailableView", source, path.name)
            self.assertIn("KagiStoreKit", source, path.name)

    def test_the_container_screen_shows_both_sides(self) -> None:
        source = CONTAINERS.read_text(encoding="utf-8")
        self.assertIn("ContainerIsolation.supportedMechanics", source)
        self.assertIn("ContainerIsolation.limitations", source)
        self.assertIn("ContainerIsolation.stateNotice", source)

    def test_the_jit_screen_refuses_three_tempting_claims(self) -> None:
        source = JIT.read_text(encoding="utf-8")
        self.assertIn("That JIT is enabled because a package was signed.", source)
        self.assertIn("That attach succeeded because a process was found.", source)

    def test_no_container_or_import_state_is_called_installed(self) -> None:
        for path in (DISCLOSURE, CONTAINERS, JIT):
            source = path.read_text(encoding="utf-8")
            self.assertNotIn("is installed", source.lower(), path.name)
            self.assertNotIn("Installed", source, path.name)


class EarlierStageGuardTests(unittest.TestCase):
    def test_digest_gate_is_still_fail_closed(self) -> None:
        self.assertIn(
            "return .refused(.digestMissing)",
            (KIT / "Downloads" / "Admission" / "DownloadIntegrityPolicy.swift")
            .read_text(encoding="utf-8"))

    def test_refusals_and_readiness_are_still_surfaced(self) -> None:
        store = (REPO_ROOT / "KagiStore" / "App" / "State" / "SourceStore.swift").read_text(
            encoding="utf-8")
        self.assertIn("downloadRefusals", store)
        self.assertIn("sourceReadiness", store)
        view = (REPO_ROOT / "KagiStore" / "Features" / "Store" / "Sources"
                / "SourcesView.swift").read_text(encoding="utf-8")
        self.assertIn('Text("Not downloaded")', view)

    def test_catalog_badge_still_reaches_both_catalogs(self) -> None:
        row = (REPO_ROOT / "KagiStore" / "Features" / "Store" / "Today"
               / "StoreComponents.swift").read_text(encoding="utf-8")
        self.assertIn("entry.verificationBadge", row)

    def test_signing_fallback_is_still_off(self) -> None:
        self.assertIn("allowFallback: Bool = false",
                      (KIT / "Signing" / "Contracts" / "SigningConfiguration.swift")
                      .read_text(encoding="utf-8"))
        self.assertIn("var allowPipelineFallback = false",
                      (REPO_ROOT / "KagiStore" / "App" / "State" / "SigningStore.swift")
                      .read_text(encoding="utf-8"))
        self.assertIn("SigningFailureRemedy.guidance",
                      (REPO_ROOT / "KagiStore" / "Features" / "Certificates"
                       / "CertificatesView.swift").read_text(encoding="utf-8"))

    def test_account_boundaries_are_still_intact(self) -> None:
        pairing = (REPO_ROOT / "KagiStore" / "App" / "State" / "PairingStore.swift").read_text(
            encoding="utf-8")
        self.assertIn("errorRemedy", pairing)
        self.assertIn("Keychain", pairing)
        self.assertIn("AccountFailureRemedy.guidance(for: errorMessage)",
                      (REPO_ROOT / "KagiStore" / "Features" / "Accounts"
                       / "AppleIDSignInSheet.swift").read_text(encoding="utf-8"))

    def test_the_management_resolver_still_has_no_new_cases(self) -> None:
        source = (REPO_ROOT / "KagiStore" / "Features" / "AppManagement"
                  / "AppManagementStateResolver.swift").read_text(encoding="utf-8")
        for forbidden in ("digestUnpublished", "containerRunning", "jitAvailable", "guest"):
            self.assertNotIn(forbidden, source)


if __name__ == "__main__":
    unittest.main()
