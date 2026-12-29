"""Contract tests for the account/pairing/Anisette boundaries and remedy surfacing.

Swift is read as text. These pin what must never appear in these files (a network
call of their own, a printed credential, an installed claim) and the remedy wiring,
plus the guards from Stages 1-3A.
"""

from __future__ import annotations

import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent.parent
KIT = REPO_ROOT / "KagiStoreKit" / "Sources"
REMEDY = KIT / "Accounts" / "Sessions" / "AccountFailureRemedy.swift"
PAIRING = REPO_ROOT / "KagiStore" / "App" / "State" / "PairingStore.swift"
ANISETTE = REPO_ROOT / "KagiStore" / "Features" / "Accounts" / "AnisetteServerSheet.swift"
APPLEID = REPO_ROOT / "KagiStore" / "Features" / "Accounts" / "AppleIDSignInSheet.swift"
TESTS = (REPO_ROOT / "KagiStoreKit" / "Tests" / "Accounts"
         / "AccountFailureRemedyTests.swift")


class AccountBoundaryTests(unittest.TestCase):
    def test_none_of_the_three_surfaces_talks_to_the_network_itself(self) -> None:
        for path in (PAIRING, ANISETTE, APPLEID):
            source = path.read_text(encoding="utf-8")
            for forbidden in ("URLSession", "print(", "StoreLog.shared.info"):
                self.assertNotIn(forbidden, source, f"{path.name} contains {forbidden}")

    def test_pairing_data_stays_in_the_keychain(self) -> None:
        source = PAIRING.read_text(encoding="utf-8")
        self.assertIn("Keychain", source)
        self.assertIn("legacy file was left untouched", source)

    def test_the_endpoint_choice_keeps_its_trust_disclosure(self) -> None:
        self.assertIn("Only select a server you trust",
                      ANISETTE.read_text(encoding="utf-8"))

    def test_no_auth_or_pairing_state_is_called_installed(self) -> None:
        for path in (PAIRING, ANISETTE, APPLEID):
            source = path.read_text(encoding="utf-8")
            self.assertNotIn("Installed", source, path.name)

    def test_every_failure_surface_shows_the_remedy(self) -> None:
        self.assertIn("errorRemedy", PAIRING.read_text(encoding="utf-8"))
        self.assertIn("AccountFailureRemedy.guidance(for: errorMessage)",
                      ANISETTE.read_text(encoding="utf-8"))
        self.assertIn("AccountFailureRemedy.guidance(for: errorMessage)",
                      APPLEID.read_text(encoding="utf-8"))

    def test_the_table_offers_no_route_off_the_device(self) -> None:
        source = REMEDY.read_text(encoding="utf-8")
        for forbidden in ("upload", "pastebin", "email the", "relay"):
            self.assertNotIn(forbidden, source.lower())
        self.assertIn("device Keychain", source)

    def test_unknown_messages_get_nothing(self) -> None:
        source = REMEDY.read_text(encoding="utf-8")
        self.assertIn("return nil", source)
        self.assertIn("public static func guidance(for message: String) -> String?", source)

    def test_the_rule_has_its_own_tests(self) -> None:
        source = TESTS.read_text(encoding="utf-8")
        self.assertGreaterEqual(source.count("func test"), 6)


class EarlierStageGuardTests(unittest.TestCase):
    def test_digest_gate_is_still_fail_closed(self) -> None:
        policy = (KIT / "Downloads" / "Admission" / "DownloadIntegrityPolicy.swift").read_text(
            encoding="utf-8")
        self.assertIn("return .refused(.digestMissing)", policy)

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
        for path in ("KagiStore/Features/Store/Apps/AppsCatalogView.swift",
                     "KagiStore/Features/Games/GamesCatalogView.swift"):
            self.assertIn("StoreAppRow(entry: entry)",
                          (REPO_ROOT / path).read_text(encoding="utf-8"))

    def test_signing_fallback_is_still_off(self) -> None:
        config = (KIT / "Signing" / "Contracts" / "SigningConfiguration.swift").read_text(
            encoding="utf-8")
        self.assertIn("allowFallback: Bool = false", config)
        router = (KIT / "Signing" / "Contracts" / "SigningPipelineAdapter.swift").read_text(
            encoding="utf-8")
        self.assertIn("allowFallback: Bool = false", router)
        store = (REPO_ROOT / "KagiStore" / "App" / "State" / "SigningStore.swift").read_text(
            encoding="utf-8")
        self.assertIn("var allowPipelineFallback = false", store)

    def test_signing_remedies_still_reach_the_certificate_screen(self) -> None:
        self.assertIn("SigningFailureRemedy.guidance",
                      (REPO_ROOT / "KagiStore" / "Features" / "Certificates"
                       / "CertificatesView.swift").read_text(encoding="utf-8"))

    def test_the_management_resolver_still_has_no_new_cases(self) -> None:
        source = (REPO_ROOT / "KagiStore" / "Features" / "AppManagement"
                  / "AppManagementStateResolver.swift").read_text(encoding="utf-8")
        for forbidden in ("digestUnpublished", "noSha256", "accountExpired", "anisetteDown"):
            self.assertNotIn(forbidden, source)


if __name__ == "__main__":
    unittest.main()
