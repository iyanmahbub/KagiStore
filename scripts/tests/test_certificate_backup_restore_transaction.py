"""Source contracts for certificate backup restore transaction ordering."""
from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "KagiStore/App/State/SigningStore.swift"


class CertificateBackupRestoreTransactionTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.source = SOURCE.read_text(encoding="utf-8")
        start = cls.source.index("func restoreCertificates(")
        end = cls.source.index("\n    /// The stored identities as backup entries", start)
        cls.restore = cls.source[start:end]

    def test_all_credentials_are_validated_before_filesystem_or_vault_mutation(self):
        validation = self.restore.index("let prepared = try certificates.map")
        directory = self.restore.index("FileManager.default.createDirectory")
        self.assertLess(validation, directory)
        self.assertLess(self.restore.index("Set(prepared.map"), directory)

    def test_profiles_are_staged_before_identity_index_commit(self):
        stage = self.restore.index("try data.write(to: temporary")
        move = self.restore.index("try FileManager.default.moveItem")
        commit = self.restore.index("try vault.store(string: nextString")
        self.assertLess(stage, move)
        self.assertLess(move, commit)

    def test_commit_failure_removes_only_newly_installed_profiles(self):
        commit = self.restore.index("try vault.store(string: nextString")
        rollback = self.restore.index("for url in installed", commit)
        cleanup = self.restore.index('rollbackErrors.append("new profile cleanup failed")', rollback)
        self.assertLess(commit, rollback)
        self.assertLess(rollback, cleanup)

    def test_preexisting_profiles_are_verified_and_never_added_to_rollback_set(self):
        existing = self.restore.index("if FileManager.default.fileExists(atPath: destination.path)")
        self.assertIn("try readBoundedProfileData(from: destination) == data", self.restore)
        self.assertIn("alreadyPresent.append(profile)", self.restore)
        installed = self.restore.index("var installed: [URL] = []")
        self.assertGreater(installed, existing)
        self.assertIn("installed.append(file.destination)", self.restore)

    def test_failed_restore_cleans_temporary_profile_files(self):
        self.assertIn("for file in staged where FileManager.default.fileExists", self.restore)
        self.assertIn('rollbackErrors.append("staged profile cleanup failed")', self.restore)

    def test_memory_state_changes_only_after_durable_commit(self):
        commit = self.restore.index("try vault.store(string: nextString")
        memory = self.restore.index("for item in prepared {", commit)
        self.assertLess(commit, memory)
        self.assertIn("identityRevision &+= 1", self.restore)


    def test_existing_identity_is_replaced_in_memory_after_index_commit(self):
        commit = self.restore.index("try vault.store(string: nextString")
        memory = self.restore.index("// The durable index now contains exactly one refreshed record")
        replace = self.restore.index("identities.removeAll", memory)
        append = self.restore.index("identities.append(item.identity)", memory)
        self.assertLess(commit, memory)
        self.assertLess(memory, replace)
        self.assertLess(replace, append)
        self.assertIn("$0.stableReference == item.identity.stableReference", self.restore)

    def test_profile_memory_is_reconciled_by_case_insensitive_uuid(self):
        memory = self.restore.index("// UUID is the profile's stable identity")
        self.assertIn("restoredUUIDs.contains($0.uuid.lowercased())", self.restore)
        self.assertIn("profiles.append(contentsOf: restoredProfiles)", self.restore)
        self.assertIn("profiles.sort { $0.expirationDate < $1.expirationDate }", self.restore)
        self.assertGreater(memory, self.restore.index("try vault.store(string: nextString"))

    def test_restore_replaces_stale_in_memory_entries_instead_of_skipping_them(self):
        self.assertNotIn("if !identities.contains(where:", self.restore)
        self.assertNotIn("!profiles.contains(where: { $0.uuid == profile.uuid })", self.restore)


if __name__ == "__main__":
    unittest.main()
