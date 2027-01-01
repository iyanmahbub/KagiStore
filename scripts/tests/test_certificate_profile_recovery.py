from __future__ import annotations

import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
STORE = (ROOT / "KagiStore/App/State/SigningStore.swift").read_text(encoding="utf-8")


class CertificateProfileRecoveryTests(unittest.TestCase):
    def recovery_block(self) -> str:
        return STORE.split(
            "// A missing profile file may be recovered", 1
        )[1].split("var restoredAccounts:", 1)[0]

    def test_backup_is_bound_to_the_exact_restored_identity(self) -> None:
        block = self.recovery_block()
        self.assertIn("restoredIdentityBackups", block)
        self.assertIn("backup.identity", block)
        self.assertIn("profile.developerCertificates.contains(identity.certificateDER)", block)
        self.assertIn("profile.matches(teamIdentifier: team)", block)

    def test_backup_must_be_cryptographically_valid_and_current(self) -> None:
        block = self.recovery_block()
        self.assertIn("profile.isValid()", block)
        self.assertIn("profile.signatureVerified", block)
        self.assertIn("encoded.count <= ProvisioningProfile.maximumImportSize", block)

    def test_missing_profile_file_is_restored_atomically(self) -> None:
        block = self.recovery_block()
        self.assertIn("createDirectory(", block)
        self.assertIn("try encoded.write(to: destination, options: .atomic)", block)
        self.assertIn("restoredProfiles.append(profile)", block)

    def test_corrupt_file_can_be_repaired_but_valid_conflict_is_preserved(self) -> None:
        block = self.recovery_block()
        self.assertIn("values?.isRegularFile == true", block)
        self.assertIn("values?.isSymbolicLink != true", block)
        self.assertIn("existingProfile.isValid()", block)
        self.assertIn("A saved profile backup conflicted with a different valid profile", block)
        self.assertIn("Replace only a bounded regular file that failed profile", block)

    def test_uuid_conflicts_and_unsafe_files_fail_closed(self) -> None:
        block = self.recovery_block()
        self.assertIn("conflictedProfileUUIDs.contains(key)", block)
        self.assertIn("values?.fileSize", block)
        self.assertIn("unsafe or oversized file occupies its UUID", block)

    def test_corrupt_or_mismatched_backups_are_reported_not_reassociated(self) -> None:
        block = self.recovery_block()
        self.assertIn("failed certificate, team, or signature checks", block)
        self.assertIn("could not be parsed or recovered", block)
        self.assertNotIn("identity.label", block)


if __name__ == "__main__":
    unittest.main()
