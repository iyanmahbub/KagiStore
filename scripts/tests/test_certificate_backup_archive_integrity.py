"""Source contracts for hostile certificate-backup archive handling."""
from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "KagiStoreKit/Sources/Backup/Export/BackupBundle.swift"
TESTS = ROOT / "KagiStoreKit/Tests/Backup/BackupBundleTests.swift"


class CertificateBackupArchiveIntegrityTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.source = SOURCE.read_text(encoding="utf-8")
        cls.tests = TESTS.read_text(encoding="utf-8")

    def test_archive_entry_count_and_expansion_are_bounded(self):
        self.assertIn("maximumArchiveEntries = 128", self.source)
        self.assertIn("maximumExpandedArchiveBytes: Int64 = 64 * 1_048_576", self.source)
        self.assertIn("addingReportingOverflow(entry.uncompressedSize)", self.source)

    def test_duplicate_and_unsafe_archive_paths_are_rejected(self):
        self.assertIn("duplicateArchiveEntry(entry.name)", self.source)
        self.assertIn("entry.name.hasPrefix(\"/\")", self.source)
        self.assertIn('entry.name.contains("\\\\")', self.source)
        self.assertIn("!entry.isSymlink", self.source)

    def test_only_manifest_referenced_files_are_accepted(self):
        self.assertIn("unexpectedArchiveEntry(entry.name)", self.source)
        self.assertIn("var expectedNames: Set<String>", self.source)
        self.assertIn("for entry in reader.allEntries where !expectedNames.contains(entry.name)", self.source)

    def test_manifest_and_certificate_index_have_small_limits(self):
        self.assertIn("maximumManifestBytes: Int64 = 64 * 1_024", self.source)
        self.assertIn("maximumIndexBytes: Int64 = 1 * 1_048_576", self.source)
        self.assertIn("maximumUncompressedBytes: maximumManifestBytes", self.source)
        self.assertIn("indexEntry, maximumUncompressedBytes: maximumIndexBytes", self.source)

    def test_identity_and_profile_payloads_are_bounded_and_nonempty(self):
        self.assertIn("Int64(PKCS12Identity.maximumImportSize)", self.source)
        self.assertIn("Int64(ProvisioningProfile.maximumImportSize)", self.source)
        self.assertIn('undecodable("empty PKCS#12 certificate")', self.source)
        self.assertIn('undecodable("empty provisioning profile")', self.source)

    def test_certificate_metadata_is_bounded(self):
        self.assertIn("label.utf8.count <= 512", self.source)
        self.assertIn("password.utf8.count <= 4_096", self.source)

    def test_regression_tests_cover_unreferenced_files_and_metadata(self):
        self.assertIn("testUnexpectedArchiveEntriesAreRejected", self.tests)
        self.assertIn("testCertificateMetadataMustBeBoundedAndNonEmpty", self.tests)

    def test_legacy_format_reader_remains_supported(self):
        self.assertIn("manifest.format == 1 || manifest.format == currentFormat", self.source)
        self.assertIn("LegacyV1CertificateIndex", self.source)


if __name__ == "__main__":
    unittest.main()
