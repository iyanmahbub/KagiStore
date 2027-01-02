"""Source contracts for self-consistent certificate backup export."""
from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "KagiStoreKit/Sources/Backup/Export/BackupBundle.swift"
TESTS = ROOT / "KagiStoreKit/Tests/Backup/BackupBundleExportValidationTests.swift"


class BackupBundleExportValidationTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.source = SOURCE.read_text(encoding="utf-8")
        cls.tests = TESTS.read_text(encoding="utf-8")
        start = cls.source.index("public static func encode(")
        end = cls.source.index("\n    /// Reads a bundle produced by", start)
        cls.encode = cls.source[start:end]

    def test_export_enforces_the_decoder_certificate_count_limit(self):
        self.assertIn("contents.certificates.count <= 64", self.encode)
        self.assertIn("testExportRejectsCertificateCountBeyondRestoreLimit", self.tests)

    def test_export_validates_metadata_before_writing(self):
        self.assertIn("validateCertificateMetadata(", self.encode)
        self.assertIn("maximumIndexBytes", self.encode)
        self.assertIn("testExportRejectsCertificateMetadataThatRestoreWouldReject", self.tests)

    def test_export_rejects_empty_and_oversized_identity_payloads(self):
        self.assertIn("!certificate.p12.isEmpty", self.encode)
        self.assertIn("PKCS12Identity.maximumImportSize", self.encode)
        self.assertIn("!profile.isEmpty", self.encode)
        self.assertIn("ProvisioningProfile.maximumImportSize", self.encode)
        self.assertIn("testExportRejectsEmptyIdentityOrProfilePayload", self.tests)

    def test_export_enforces_archive_entry_and_expanded_size_limits(self):
        self.assertIn("archiveEntryCount <= maximumArchiveEntries", self.encode)
        self.assertIn("addingReportingOverflow", self.encode)
        self.assertIn("maximumExpandedArchiveBytes", self.encode)
        self.assertIn("testExportRejectsArchiveEntryCountBeyondRestoreLimit", self.tests)
        self.assertIn("testExportRejectsExpandedPayloadBeyondRestoreLimit", self.tests)

    def test_valid_export_round_trip_is_covered(self):
        self.assertIn("testValidExportRemainsDecodable", self.tests)


if __name__ == "__main__":
    unittest.main()
