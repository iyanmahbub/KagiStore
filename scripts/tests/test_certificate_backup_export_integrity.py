"""Source contracts for signing-certificate backup export integrity."""
from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "KagiStore/App/State/SigningStore.swift"
BACKUP_VIEW = ROOT / "KagiStore/Features/Backup/BackupView.swift"


class CertificateBackupExportIntegrityTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.source = SOURCE.read_text(encoding="utf-8")
        start = cls.source.index("func exportableCertificates()")
        end = cls.source.index("\n    /// Resolves one exact certificate", start)
        cls.export = cls.source[start:end]
        cls.view = BACKUP_VIEW.read_text(encoding="utf-8")

    def test_missing_index_is_empty_but_corrupt_index_fails_closed(self):
        self.assertIn("catch VaultError.notFound", self.export)
        self.assertIn("throw VaultError.unexpectedData", self.export)
        self.assertIn("JSONDecoder().decode([StoredSigningIdentity].self, from: data)", self.export)

    def test_each_portable_identity_is_reimported_and_fingerprint_checked(self):
        self.assertIn("PKCS12Identity.importFrom(p12, password: password)", self.export)
        self.assertIn("fingerprint.lowercased() != identity.stableReference", self.export)
        self.assertIn("throw StoreError.preconditionFailed", self.export)

    def test_profile_bytes_must_decode_and_remain_valid_for_exact_identity(self):
        self.assertIn("guard let decodedProfile = Data(base64Encoded: entry.profileBase64)", self.export)
        self.assertIn("parsed.signatureVerified", self.export)
        self.assertIn("DeveloperCertificateAuthorizer.authorizes(", self.export)
        self.assertIn("parsed.matches(teamIdentifier: team)", self.export)

    def test_native_keychain_only_identities_are_not_misrepresented_as_p12(self):
        self.assertIn("guard let p12Text = entry.p12Base64 else { continue }", self.export)

    def test_invalid_credentials_abort_backup_instead_of_being_silently_omitted(self):
        self.assertIn("func exportableCertificates() throws", self.export)
        self.assertNotIn("return entries.compactMap", self.export)
        self.assertIn("certificates: signingStore.exportableCertificates()", self.view)


if __name__ == "__main__":
    unittest.main()
