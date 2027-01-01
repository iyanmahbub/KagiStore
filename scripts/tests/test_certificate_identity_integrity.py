from __future__ import annotations

import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
SIGNING_STORE = (ROOT / "KagiStore/App/State/SigningStore.swift").read_text(encoding="utf-8")
IDENTITY = (ROOT / "KagiStoreKit/Sources/Certificates/Identity/PKCS12Identity.swift").read_text(encoding="utf-8")
PROFILE = (ROOT / "KagiStoreKit/Sources/Provisioning/Profiles/ProvisioningProfile.swift").read_text(encoding="utf-8")


class CertificateIdentityIntegrityTests(unittest.TestCase):
    def test_identity_fingerprint_is_leaf_certificate_sha256(self) -> None:
        self.assertIn("public var stableReference: String", IDENTITY)
        self.assertIn("Self.fingerprint(for: certificateDER)", IDENTITY)
        self.assertIn("SHA256.hash(certificateDER)", IDENTITY)

    def test_import_requires_verified_certificate_private_key_pair(self) -> None:
        method = SIGNING_STORE.split("func importP12(data:", 1)[1].split(
            "/// Persists the non-secret CSR", 1
        )[0]
        self.assertIn("identity.certificateKeyMatchVerified", method)
        self.assertIn("!identity.certificateDER.isEmpty", method)
        self.assertIn("fingerprint.count == 64", method)
        self.assertIn('CharacterSet(charactersIn: "0123456789abcdef")', method)

    def test_profile_must_be_valid_and_authorize_exact_leaf_certificate(self) -> None:
        method = SIGNING_STORE.split("func importP12(data:", 1)[1].split(
            "/// Persists the non-secret CSR", 1
        )[0]
        self.assertIn("profile.isValid()", method)
        self.assertIn("profile.developerCertificates.contains(identity.certificateDER)", method)
        self.assertIn("DeveloperCertificateAuthorizer.authorizes", method)
        self.assertIn("profile.matches(teamIdentifier: team)", method)

    def test_reimport_deduplicates_by_certificate_not_container_bytes(self) -> None:
        method = SIGNING_STORE.split("func importP12(data:", 1)[1].split(
            "/// Persists the non-secret CSR", 1
        )[0]
        self.assertIn("certificateFingerprint(for: $0) == fingerprint", method)
        self.assertIn("let matchingEntries = stored.filter", method)
        self.assertIn("stored.removeAll", method)
        self.assertIn("Duplicate entries for this certificate were consolidated", method)

    def test_profile_model_requires_verified_signature_and_current_dates(self) -> None:
        self.assertIn("signatureVerified && expirationDate > now", PROFILE)
        self.assertIn("(creationDate.map { $0 <= now } ?? true)", PROFILE)


if __name__ == "__main__":
    unittest.main()
