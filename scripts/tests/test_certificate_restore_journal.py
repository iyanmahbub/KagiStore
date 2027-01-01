"""Source contracts for crash-recoverable certificate restore journaling."""
from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "KagiStore/App/State/SigningStore.swift"


class CertificateRestoreJournalTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.source = SOURCE.read_text(encoding="utf-8")
        start = cls.source.index("func restoreCertificates(")
        end = cls.source.index("\n    /// The stored identities as backup entries", start)
        cls.restore = cls.source[start:end]
        start = cls.source.index("private func recoverCertificateRestoreJournal()")
        end = cls.source.index("\n    // MARK: - Import", start)
        cls.recovery = cls.source[start:end]
        start = cls.source.index("func load() async")
        end = cls.source.index("\n    // MARK: - Import", start)
        cls.load = cls.source[start:end]

    def test_journal_contains_only_fingerprints_and_profile_hashes(self):
        declaration = self.source[self.source.index("private struct CertificateRestoreJournal"):self.source.index("/// Signing identities")]
        self.assertIn("identityFingerprints: [String]", declaration)
        self.assertIn("sha256: String", declaration)
        self.assertNotIn("p12Base64", declaration)
        self.assertNotIn("password:", declaration)

    def test_journal_is_durable_before_profile_moves(self):
        write = self.restore.index('journalData.write(')
        move = self.restore.index('try FileManager.default.moveItem(')
        self.assertLess(write, move)
        self.assertIn('.completeFileProtection', self.restore)

    def test_journal_is_bounded_and_versioned(self):
        self.assertIn("journalData.count <= 32 * 1_024", self.restore)
        self.assertIn("journal.version == 1", self.recovery)
        self.assertIn("journal.profiles.count <= 64", self.recovery)

    def test_keychain_index_commit_is_the_success_boundary(self):
        commit = self.restore.index("try vault.store(string: nextString")
        clear = self.restore.index("removeItem(at: restoreJournalURL)", commit)
        self.assertLess(commit, clear)

    def test_startup_reconciliation_precedes_profile_inventory_scan(self):
        recovery = self.load.index("recoverCertificateRestoreJournal()")
        scan = self.load.index("FileManager.default.contentsOfDirectory")
        self.assertLess(recovery, scan)

    def test_unreadable_or_invalid_identity_index_never_triggers_rollback(self):
        self.assertIn("The certificate-restore journal was retained because the identity index could not be read.", self.recovery)
        self.assertIn("The certificate-restore journal was retained because the identity index was invalid.", self.recovery)

    def test_rollback_requires_exact_profile_hash_and_uuid(self):
        digest = self.recovery.index("SHA256.hash(data: profileData)")
        remove = self.recovery.index("try FileManager.default.removeItem(at: profileURL)")
        self.assertLess(digest, remove)
        self.assertIn("profile.uuid.caseInsensitiveCompare(artifact.uuid)", self.recovery)
        self.assertIn("digest.caseInsensitiveCompare(artifact.sha256)", self.recovery)

    def test_only_safe_bounded_regular_profiles_are_rollback_candidates(self):
        self.assertIn("fileValues.isRegularFile == true", self.recovery)
        self.assertIn("fileValues.isSymbolicLink != true", self.recovery)
        self.assertIn("fileSize <= ProvisioningProfile.maximumImportSize", self.recovery)

    def test_committed_batch_preserves_profiles_and_clears_stale_journal(self):
        committed = self.recovery.index("if expected.isSubset(of: committed)")
        clear = self.recovery.index("try FileManager.default.removeItem(at: url)", committed)
        rollback = self.recovery.index("// A failed Keychain commit", committed)
        self.assertLess(committed, clear)
        self.assertLess(clear, rollback)

    def test_unexpected_recovery_failure_retains_journal(self):
        self.assertIn("could not be reconciled; its journal was retained.", self.recovery)


if __name__ == "__main__":
    unittest.main()
