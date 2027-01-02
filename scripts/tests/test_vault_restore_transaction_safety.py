#!/usr/bin/env python3
"""Source contracts for atomic pairing-batch and ordered vault restore."""
from pathlib import Path
import unittest
ROOT = Path(__file__).resolve().parents[2]
PAIRING = (ROOT / "KagiStore/App/State/PairingStore.swift").read_text()
BACKUP = (ROOT / "KagiStore/Features/Backup/BackupView.swift").read_text()
class VaultRestoreTransactionSafetyTests(unittest.TestCase):
    def test_pairing_batch_parses_before_mutating(self):
        method = PAIRING.split("func restoreVaultRecords", 1)[1].split("/// Confirms replacement", 1)[0]
        self.assertLess(method.index("PairingRecord.importPlist"), method.index("records = merged"))
        self.assertIn("existing.payload == record.payload", method)
    def test_pairing_batch_persists_once_and_rolls_back_memory(self):
        method = PAIRING.split("func restoreVaultRecords", 1)[1].split("/// Confirms replacement", 1)[0]
        self.assertEqual(method.count("persist()"), 1)
        self.assertIn("records = previous", method)
    def test_bundle_then_pairings_then_appearance(self):
        method = BACKUP.split("private func applyPendingVault()", 1)[1].split("private func applyVaultConfiguration", 1)[0]
        self.assertLess(method.index("restorePendingContents()"), method.index("restoreVaultRecords"))
        self.assertLess(method.index("restoreVaultRecords"), method.index("applyVaultAppearance"))
    def test_configuration_precedes_pairing_and_appearance(self):
        method = BACKUP.split("private func applyPendingVault()", 1)[1].split("private func applyVaultConfiguration", 1)[0]
        self.assertLess(method.index("applyVaultConfiguration"), method.index("restoreVaultRecords"))
        self.assertLess(method.index("restoreVaultRecords"), method.index("applyVaultAppearance"))
    def test_failed_backup_restore_keeps_payload_for_retry(self):
        method = BACKUP.split("private func restorePendingContents(allowExistingWork: Bool = false)", 1)[1].split("struct KagiVaultDocument", 1)[0]
        self.assertNotIn("pendingContents = nil", method.split("do {", 1)[0])
        self.assertIn("pendingContents = nil", method.split("return true", 1)[0])
        self.assertIn('Button("Retry Restore")', BACKUP)

    def test_vault_can_run_nested_restore_while_owning_work_state(self):
        self.assertIn("restorePendingContents(allowExistingWork: true)", BACKUP)
        self.assertIn("let ownsWorkState = !isWorking", BACKUP)

    def test_failed_vault_restore_keeps_payload_for_retry(self):
        method = BACKUP.split("private func applyPendingVault()", 1)[1].split("private func applyVaultConfiguration", 1)[0]
        self.assertNotIn("pendingVaultRestore = nil", method.split("do {", 1)[0])
        self.assertIn("pendingVaultRestore = nil", method.split("applyVaultAppearance", 1)[1])
        self.assertIn('Button("Retry Vault Restore")', BACKUP)

    def test_bundle_failure_stops_vault_restore(self):
        method = BACKUP.split("private func applyPendingVault()", 1)[1].split("private func applyVaultConfiguration", 1)[0]
        self.assertIn("guard restorePendingContents(allowExistingWork: true) else { return }", method)
    def test_partial_cross_store_failure_is_reported(self):
        method = BACKUP.split("private func applyPendingVault()", 1)[1].split("private func applyVaultConfiguration", 1)[0]
        self.assertIn("pairing records and appearance were not applied", method)
    def test_restore_pending_contents_returns_success(self):
        self.assertIn("private func restorePendingContents(allowExistingWork: Bool = false) -> Bool", BACKUP)
        method = BACKUP.split("private func restorePendingContents(allowExistingWork: Bool = false)", 1)[1].split("/// The exported", 1)[0]
        self.assertIn("return true", method)
        self.assertIn("return false", method)
if __name__ == "__main__": unittest.main()
