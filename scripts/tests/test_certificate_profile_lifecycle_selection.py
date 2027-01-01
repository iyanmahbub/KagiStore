from __future__ import annotations

import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
STORE = (ROOT / "KagiStore/App/State/SigningStore.swift").read_text(encoding="utf-8")
PROVISIONER = (ROOT / "KagiStoreKit/Sources/Accounts/DeveloperPortal/ProfileProvisioner.swift").read_text(encoding="utf-8")


class CertificateProfileLifecycleSelectionTests(unittest.TestCase):
    def test_automatic_selection_receives_the_requested_bundle_hint(self) -> None:
        material = STORE.split("func signingMaterial(", 1)[1].split(
            "/// Picks the identity", 1
        )[0]
        self.assertIn("pickIdentity(identityReference, bundleHint: bundleHint)", material)

    def test_automatic_identity_selection_prefers_a_valid_matching_profile(self) -> None:
        selection = STORE.split("private func pickIdentity(", 1)[1].split(
            "/// Revocation evidence", 1
        )[0]
        self.assertIn("let usable = identities.filter", selection)
        self.assertIn("usable.first(where:", selection)
        self.assertIn("hasEligibleProfile(for: $0, covering: bundleHint)", selection)
        self.assertIn("profile.isValid()", selection)
        self.assertIn("profile.developerCertificates.contains(identity.certificateDER)", selection)
        self.assertIn("profile.matches(teamIdentifier: identity.teamIdentifier ?? \"\")", selection)
        self.assertIn("profile.covers(bundleIdentifier: $0)", selection)

    def test_explicit_fingerprint_remains_pinned_and_never_falls_back(self) -> None:
        selection = STORE.split("private func pickIdentity(", 1)[1].split(
            "/// Revocation evidence", 1
        )[0]
        self.assertIn("$0.stableReference.caseInsensitiveCompare(reference)", selection)
        explicit = selection.split("if let reference", 1)[1].split("let usable =", 1)[0]
        self.assertIn("return match", explicit)
        self.assertNotIn("usable.first", explicit)

    def test_legacy_label_lookup_refuses_ambiguous_identity_names(self) -> None:
        selection = STORE.split("private func pickIdentity(", 1)[1].split(
            "/// Revocation evidence", 1
        )[0]
        self.assertIn("let labelMatches = identities.filter", selection)
        self.assertIn("labelMatches.count == 1", selection)
        self.assertIn("shared by multiple identities", selection)
        self.assertIn("SHA-256 fingerprint", selection)

    def test_preferred_identity_prioritizes_an_identity_with_an_eligible_profile(self) -> None:
        preferred = STORE.split("var preferredIdentity:", 1)[1].split("\n    }", 1)[0]
        self.assertIn("hasEligibleProfile(for: $0, covering: nil)", preferred)
        self.assertIn("?? usable.first", preferred)

    def test_profile_matching_remains_exact_and_ambiguity_fails_closed(self) -> None:
        best_match = PROVISIONER.split("public static func bestMatch(", 1)[1]
        self.assertIn("$0.isValid(now: now)", best_match)
        self.assertIn("$0.covers(bundleIdentifier: bundleIdentifier)", best_match)
        self.assertIn("return exact.count == 1 ? exact[0] : nil", best_match)
        self.assertIn("return wildcard.count == 1 ? wildcard[0] : nil", best_match)


if __name__ == "__main__":
    unittest.main()
