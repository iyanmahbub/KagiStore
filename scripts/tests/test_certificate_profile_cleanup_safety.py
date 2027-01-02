from __future__ import annotations

import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
STORE = (ROOT / "KagiStore/App/State/SigningStore.swift").read_text(encoding="utf-8")
CERTIFICATES = (ROOT / "KagiStore/Features/Certificates/CertificatesView.swift").read_text(encoding="utf-8")


class CertificateProfileCleanupSafetyTests(unittest.TestCase):
    def test_identity_removal_only_selects_profiles_exclusively_authorizing_that_leaf(self) -> None:
        removal = STORE.split("func removeIdentity(stableReference:", 1)[1].split(
            "/// Convenience for a Files import", 1
        )[0]
        self.assertIn("profile.developerCertificates.count == 1", removal)
        self.assertIn("profile.developerCertificates[0] == removedIdentity.certificateDER", removal)
        self.assertIn("let unusedProfileUUIDs", removal)

    def test_profiles_referenced_by_retained_identity_backups_are_preserved(self) -> None:
        removal = STORE.split("func removeIdentity(stableReference:", 1)[1].split(
            "/// Convenience for a Files import", 1
        )[0]
        self.assertIn("let retainedProfileUUIDs", removal)
        self.assertIn("retained.compactMap", removal)
        self.assertIn("!retainedProfileUUIDs.contains($0.lowercased())", removal)

    def test_profile_cleanup_runs_only_after_identity_index_and_memory_commit(self) -> None:
        removal = STORE.split("func removeIdentity(stableReference:", 1)[1].split(
            "/// Convenience for a Files import", 1
        )[0]
        self.assertLess(removal.index("try vault.store"), removal.index("identities.removeAll"))
        self.assertLess(removal.index("identities.removeAll"), removal.index("try removeProfile(uuid:"))
        self.assertIn("cleanup failed", removal)

    def test_shared_profiles_are_not_auto_removed(self) -> None:
        removal = STORE.split("func removeIdentity(stableReference:", 1)[1].split(
            "/// Convenience for a Files import", 1
        )[0]
        self.assertIn("profile.developerCertificates.count == 1", removal)
        self.assertNotIn("profile.developerCertificates.contains { $0 != removedIdentity.certificateDER }", removal)

    def test_profile_card_reports_exact_and_authorized_identity_links(self) -> None:
        card = CERTIFICATES.split("private func profileCard(", 1)[1].split(
            "private func profileCompatibilityMessage", 1
        )[0]
        self.assertIn("exactIdentityMatches", card)
        self.assertIn("authorizedIdentities", card)
        self.assertIn("Stored certificate links", card)
        self.assertIn("currently authorized", card)

    def test_manual_profile_removal_still_clears_matching_backup_copies(self) -> None:
        removal = STORE.split("func removeProfile(uuid:", 1)[1].split(
            "// MARK: - Account", 1
        )[0]
        self.assertIn("storedProfile.uuid.caseInsensitiveCompare(profile.uuid)", removal)
        self.assertIn("didClearProfile = true", removal)


if __name__ == "__main__":
    unittest.main()
