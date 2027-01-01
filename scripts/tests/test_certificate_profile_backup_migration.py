from __future__ import annotations

import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
STORE = (ROOT / "KagiStore/App/State/SigningStore.swift").read_text(encoding="utf-8")


class CertificateProfileBackupMigrationTests(unittest.TestCase):
    def migration_block(self) -> str:
        return STORE.split(
            "// Migrate legacy records that predate the stable leaf fingerprint.", 1
        )[1].split("// A missing profile file may be recovered", 1)[0]

    def recovery_block(self) -> str:
        return STORE.split(
            "// A missing profile file may be recovered", 1
        )[1].split("var restoredAccounts:", 1)[0]

    def test_legacy_fingerprint_migration_uses_restored_identity_at_original_index(self) -> None:
        block = self.migration_block()
        self.assertIn("restoredIdentityBackups", block)
        self.assertIn("backup.index", block)
        self.assertIn("backup.identity.stableReference", block)
        self.assertIn("certificateFingerprint == nil", block)

    def test_migration_preserves_all_existing_profile_and_key_material(self) -> None:
        block = self.migration_block()
        for field in (
            "old.label",
            "old.p12Base64",
            "old.password",
            "old.profileBase64",
            "old.issuedCertificateDERBase64",
            "old.issuedChainDERBase64",
            "old.issuedKeychainTagBase64",
        ):
            self.assertIn(field, block)

    def test_migration_is_bounded_and_persisted_only_when_needed(self) -> None:
        block = self.migration_block()
        self.assertIn("data.count <= 16 * 1_048_576", block)
        self.assertIn("entries.count <= 64", block)
        self.assertIn("if didMigrateLegacyFingerprint", block)
        self.assertIn("vault.store(string: text, forKey: identityIndexKey)", block)

    def test_failed_migration_keeps_existing_records_and_reports_warning(self) -> None:
        block = self.migration_block()
        self.assertIn("Legacy signing identity metadata could not be migrated", block)
        self.assertIn("existing records were retained", block)

    def test_profile_backup_encoding_and_size_are_checked_before_parse(self) -> None:
        block = self.recovery_block()
        self.assertIn("Data(base64Encoded: entry.profileBase64)", block)
        self.assertIn("was not valid Base64", block)
        self.assertIn("encoded.count <= ProvisioningProfile.maximumImportSize", block)
        self.assertIn("exceeded the import size limit", block)

    def test_backup_still_requires_signature_certificate_and_team_binding(self) -> None:
        block = self.recovery_block()
        self.assertIn("profile.signatureVerified", block)
        self.assertIn("profile.developerCertificates.contains(identity.certificateDER)", block)
        self.assertIn("profile.matches(teamIdentifier: team)", block)


if __name__ == "__main__":
    unittest.main()
