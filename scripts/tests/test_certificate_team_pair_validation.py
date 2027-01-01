from __future__ import annotations

import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
SIGNING = (ROOT / "KagiStore/App/State/SigningStore.swift").read_text(encoding="utf-8")
SHEET = (ROOT / "KagiStore/Features/Certificates/ImportCertificateSheet.swift").read_text(
    encoding="utf-8"
)


class CertificateTeamPairValidationTests(unittest.TestCase):
    def test_vault_import_requires_a_nonempty_identity_team_identifier(self) -> None:
        method = SIGNING.split("func importP12(data:", 1)[1].split(
            "func importP12(contentsOf", 1
        )[0]
        self.assertIn("guard let team = identity.teamIdentifier", method)
        self.assertIn("!team.isEmpty", method)
        self.assertIn("!profile.teamIdentifiers.isEmpty", method)
        self.assertIn("profile.matches(teamIdentifier: team)", method)

    def test_team_mismatch_is_rejected_before_vault_persistence(self) -> None:
        method = SIGNING.split("func importP12(data:", 1)[1].split(
            "func importP12(contentsOf", 1
        )[0]
        validation_end = method.index("var stored: [StoredSigningIdentity]")
        validation = method[:validation_end]
        self.assertIn("DeveloperCertificateAuthorizer.authorizes", validation)
        self.assertIn("certificate Team ID is missing or does not match", validation)
        self.assertNotIn("vault.store(string: encodedString", validation)
        self.assertLess(
            method.index("profile.matches(teamIdentifier: team)"),
            method.index("vault.store(string: encodedString"),
        )

    def test_import_sheet_does_not_treat_missing_team_metadata_as_a_match(self) -> None:
        validation = SHEET.split("let teamMatched: Bool", 1)[1].split(
            "let matched = authorized", 1
        )[0]
        self.assertIn("!team.isEmpty", validation)
        self.assertIn("!profile.teamIdentifiers.isEmpty", validation)
        self.assertIn("teamMatched = false", validation)
        self.assertNotIn("profile.teamIdentifiers.isEmpty ||", validation)

    def test_pair_validation_requires_certificate_authorization_and_profile_validity(self) -> None:
        validation = SHEET.split("let teamMatched: Bool", 1)[1].split(
            "return (true, matched, included)", 1
        )[0]
        self.assertIn("let matched = authorized && teamMatched && profile.isValid()", validation)

    def test_rejected_pair_does_not_reach_identity_index_mutation(self) -> None:
        method = SIGNING.split("func importP12(data:", 1)[1].split(
            "func importP12(contentsOf", 1
        )[0]
        self.assertLess(
            method.index("profile.matches(teamIdentifier: team)"),
            method.index("stored.removeAll"),
        )
        self.assertLess(
            method.index("profile.matches(teamIdentifier: team)"),
            method.index("identities.removeAll"),
        )


if __name__ == "__main__":
    unittest.main()
