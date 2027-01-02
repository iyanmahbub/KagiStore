from __future__ import annotations

import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
SHEET = (ROOT / "KagiStore/Features/Certificates/ImportCertificateSheet.swift").read_text(
    encoding="utf-8"
)
PERSISTENCE = (
    ROOT / "KagiStore/Features/Certificates/ImportCertificateSheet+Persistence.swift"
).read_text(encoding="utf-8")
SIGNING = (ROOT / "KagiStore/App/State/SigningStore.swift").read_text(encoding="utf-8")


class CertificateProfileFailClosedTests(unittest.TestCase):
    def test_profile_selection_requires_positive_validation_before_button_enables(self) -> None:
        button = SHEET.split("private var importActionButton", 1)[1].split(
            "private func filePickerRow", 1
        )[0]
        self.assertIn("provisionURL != nil && profileMatched != true", button)
        self.assertNotIn("profileMatched == false", button)

    def test_import_entry_point_rejects_unverified_selected_profile(self) -> None:
        method = PERSISTENCE.split("func performImport()", 1)[1].split(
            "func readCredentialFiles", 1
        )[0]
        self.assertIn("passwordValid == true", method)
        self.assertIn("selectedProvisionURL == nil || profileMatched == true", method)

    def test_import_snapshots_and_rechecks_selection_generation_after_async_read(self) -> None:
        method = PERSISTENCE.split("func performImport()", 1)[1].split(
            "func readCredentialFiles", 1
        )[0]
        self.assertIn("let importGeneration = validationGeneration.value", method)
        self.assertIn("validationGeneration.isCurrent(importGeneration)", method)
        self.assertIn("p12URL == selectedP12URL", method)
        self.assertIn("provisionURL == selectedProvisionURL", method)
        self.assertIn("password == importPassword", method)

    def test_profile_requires_verified_signature_authorization_and_explicit_team_match(self) -> None:
        method = PERSISTENCE.split("func performImport()", 1)[1].split(
            "func readCredentialFiles", 1
        )[0]
        for requirement in (
            "profile.isValid()",
            "DeveloperCertificateAuthorizer.authorizes(",
            "!team.isEmpty",
            "!profile.teamIdentifiers.isEmpty",
            "profile.matches(teamIdentifier: team)",
        ):
            self.assertIn(requirement, method)

    def test_signing_store_repeats_profile_checks_at_persistence_boundary(self) -> None:
        method = SIGNING.split("func importP12(data:", 1)[1].split(
            "func ", 1
        )[0]
        for requirement in (
            "profile.isValid()",
            "DeveloperCertificateAuthorizer.authorizes(",
            "!team.isEmpty",
            "!profile.teamIdentifiers.isEmpty",
            "profile.matches(teamIdentifier: team)",
        ):
            self.assertIn(requirement, method)


if __name__ == "__main__":
    unittest.main()
