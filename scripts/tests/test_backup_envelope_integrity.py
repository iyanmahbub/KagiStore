"""Source contracts for bounded authenticated backup-envelope inputs."""
from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "KagiStoreKit/Sources/Backup/Encryption/BackupEnvelope.swift"
TESTS = ROOT / "KagiStoreKit/Tests/Backup/BackupEnvelopeIntegrityTests.swift"


class BackupEnvelopeIntegrityTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.source = SOURCE.read_text(encoding="utf-8")
        cls.tests = TESTS.read_text(encoding="utf-8")

    def test_passphrase_utf8_size_is_bounded_on_seal_and_derivation(self):
        self.assertIn("maximumPasswordUTF8Bytes = 4_096", self.source)
        self.assertGreaterEqual(self.source.count("password.utf8.count <= "), 3)
        self.assertIn("testPasswordEnvelopeRejectsOversizedPassphraseOnSealAndOpen", self.tests)

    def test_password_envelope_requires_exact_nonce_and_salt_sizes(self):
        self.assertIn("nonce.count == Self.nonceLength", self.source)
        self.assertIn("salt.count == Self.saltLength", self.source)
        self.assertIn("testPasswordEnvelopeRejectsMalformedNonceBeforeOpening", self.tests)

    def test_authenticated_ciphertext_must_contain_nonce_and_tag(self):
        self.assertIn("sealed.count >= Self.nonceLength + Self.authenticationTagLength", self.source)
        self.assertIn("testPasswordEnvelopeRejectsTruncatedAuthenticatedCiphertext", self.tests)

    def test_key_envelope_checks_nonce_shape(self):
        self.assertIn("nonce.count == Self.nonceLength", self.source)
        self.assertIn("testKeyEnvelopeRejectsMalformedNonceBeforeOpening", self.tests)

    def test_valid_password_envelope_round_trip_is_covered(self):
        self.assertIn("testPasswordEnvelopeRoundTripStillWorks", self.tests)


if __name__ == "__main__":
    unittest.main()
