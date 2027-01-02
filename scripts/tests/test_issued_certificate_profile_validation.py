#!/usr/bin/env python3
"""Regression guard for Apple-issued certificate profile acceptance."""

from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "KagiStore" / "App" / "State" / "SigningStore.swift"


class IssuedCertificateProfileValidationTests(unittest.TestCase):
    def test_issued_certificate_profile_must_be_current_and_verified(self):
        source = SOURCE.read_text(encoding="utf-8")
        start = source.index("func importIssuedCertificate(")
        end = source.index("\n    /// Issues a development certificate", start)
        implementation = source[start:end]

        self.assertIn("profile.isValid()", implementation)
        self.assertIn("profile.signatureVerified", implementation)
        self.assertIn("DeveloperCertificateAuthorizer.authorizes(", implementation)
        self.assertIn("profile.matches(teamIdentifier: request.teamIdentifier)", implementation)

    def test_free_team_issuance_checks_inventory_before_creating_a_csr(self):
        source = SOURCE.read_text(encoding="utf-8")
        start = source.index("func issueDevelopmentCertificateForActiveTeam()")
        end = source.index("\n    /// Restores a validated certificate batch", start)
        implementation = source[start:end]

        self.assertIn("pendingCertificateRequest?.submissionAttempted != true", implementation)
        self.assertIn("selected.membership", implementation)
        self.assertIn("if membership == .free", implementation)
        self.assertIn("developmentCertificates(", implementation)
        self.assertIn("No new certificate was requested", implementation)
        self.assertIn("Check existing development certificates before issuance", implementation)


if __name__ == "__main__":
    unittest.main()
