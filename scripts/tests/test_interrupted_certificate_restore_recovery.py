"""Source contracts for interrupted certificate-restore staging recovery."""
from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "KagiStore/App/State/SigningStore.swift"


class InterruptedCertificateRestoreRecoveryTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.source = SOURCE.read_text(encoding="utf-8")
        start = cls.source.index("func load() async")
        end = cls.source.index("\n    ///", start + 1)
        cls.load = cls.source[start:end]

    def test_recovery_runs_during_startup_profile_inventory_load(self):
        cleanup = self.load.index('name.hasPrefix(".restore-")')
        inventory = self.load.index('for file in files where file.pathExtension == "mobileprovision"')
        self.assertLess(cleanup, inventory)

    def test_only_complete_generated_uuid_staging_names_are_candidates(self):
        self.assertIn('name.hasPrefix(".restore-")', self.load)
        self.assertIn('name.hasSuffix(".tmp")', self.load)
        self.assertIn('UUID(uuidString: identifier) != nil', self.load)

    def test_symlinks_and_non_regular_files_are_never_removed(self):
        self.assertIn('values.isRegularFile == true', self.load)
        self.assertIn('values.isSymbolicLink != true', self.load)

    def test_oversized_staging_artifacts_are_retained(self):
        self.assertIn('size <= ProvisioningProfile.maximumImportSize', self.load)
        self.assertIn('was unsafe and was retained.', self.load)

    def test_cleanup_failure_is_reported_without_aborting_profile_loading(self):
        self.assertIn('staging artifact could not be removed.', self.load)
        self.assertIn('catch {', self.load)
        self.assertIn('for file in files where file.pathExtension == "mobileprovision"', self.load)

    def test_normal_profiles_and_unrelated_files_are_not_cleanup_targets(self):
        self.assertIn('for file in files where file.pathExtension == "mobileprovision"', self.load)
        self.assertNotIn('removeItem(at: file)', self.load[self.load.index('for file in files where file.pathExtension == "mobileprovision"'):])

    def test_cleanup_does_not_read_or_delete_keychain_identity_records(self):
        self.assertIn('let blob = try vault.readString(forKey: identityIndexKey)', self.load)
        cleanup_end = self.load.index('for file in files where file.pathExtension == "mobileprovision"')
        self.assertNotIn('vault.store(', self.load[:cleanup_end])


if __name__ == "__main__":
    unittest.main()
