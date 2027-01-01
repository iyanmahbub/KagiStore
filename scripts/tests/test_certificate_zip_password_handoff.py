from __future__ import annotations

import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
ENVIRONMENT = (ROOT / "KagiStore/App/Environment/AppEnvironment.swift").read_text(encoding="utf-8")
IMPORTS = (ROOT / "KagiStore/App/Environment/AppEnvironment+FileImports.swift").read_text(encoding="utf-8")
CERTIFICATES = (ROOT / "KagiStore/Features/Certificates/CertificatesView.swift").read_text(encoding="utf-8")
INCOMING = (ROOT / "KagiStore/App/Environment/AppEnvironment+IncomingCredentials.swift").read_text(encoding="utf-8")
UNIVERSAL = (ROOT / "KagiStore/App/Environment/AppEnvironment+UniversalImport.swift").read_text(encoding="utf-8")


class CertificateZIPPasswordHandoffTests(unittest.TestCase):
    def test_universal_zip_import_discovers_only_supported_password_sidecars(self) -> None:
        self.assertIn(
            "password: CertificateArchivePasswordDiscovery.discover(in: files)",
            IMPORTS,
        )
        self.assertIn(
            "pendingP12Password = password",
            IMPORTS,
        )

    def test_password_stays_transient_until_the_password_prompt(self) -> None:
        self.assertIn("@Published var pendingP12Password: String?", ENVIRONMENT)
        self.assertIn(
            "pendingP12Password = environment.pendingP12Password ?? \"\"",
            CERTIFICATES,
        )
        self.assertIn(
            "environment.pendingP12Password = nil",
            CERTIFICATES,
        )
        self.assertIn(
            "PasswordPromptSheet(initialPassword: pendingP12Password)",
            CERTIFICATES,
        )
        self.assertIn(
            "_password = State(initialValue: initialPassword)",
            CERTIFICATES,
        )

    def test_failed_password_handoff_is_preserved_for_manual_review(self) -> None:
        self.assertIn("let imported = signingStore.importP12(contentsOf: destination, password: password)", INCOMING)
        self.assertIn("if imported, signingStore.lastError == nil", INCOMING)
        self.assertIn("pendingP12URL = destination", INCOMING)
        self.assertIn("pendingRoute = .certificates", INCOMING)
        self.assertIn("The automatic import did not complete", INCOMING)

    def test_incoming_profiles_are_verified_before_being_saved(self) -> None:
        self.assertIn("let profile = try ProvisioningProfile.parse(data)", INCOMING)
        self.assertIn("guard profile.isValid() else", INCOMING)
        self.assertIn("The provisioning profile is expired, not yet valid", INCOMING)

    def test_universal_credential_import_surfaces_the_result(self) -> None:
        self.assertIn("message = try await saveIncomingCertificate(data)", UNIVERSAL)
        self.assertIn("message = try await saveIncomingProvision(data)", UNIVERSAL)
        self.assertIn("importStatus = message", UNIVERSAL)

    def test_submit_and_dismiss_clear_transient_password_state(self) -> None:
        self.assertGreaterEqual(CERTIFICATES.count("pendingP12Password = \"\""), 1)
        self.assertGreaterEqual(CERTIFICATES.count("environment.pendingP12Password = nil"), 2)


if __name__ == "__main__":
    unittest.main()
