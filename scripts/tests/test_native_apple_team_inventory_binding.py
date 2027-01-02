"""Regression guards for account-scoped Developer Portal team inventory."""
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]
SOURCE = (ROOT / "KagiStore/App/State/SigningStore.swift").read_text(encoding="utf-8")


class NativeAppleTeamInventoryBindingTests(unittest.TestCase):
    def test_inventory_refresh_requires_the_active_accounts_verified_team(self):
        start = SOURCE.index("func refreshDeveloperPortalUsage(teamIdentifier:")
        end = SOURCE.index("\n    /// Persists a separate App Store Connect", start)
        implementation = SOURCE[start:end]
        guard = 'guard nativeAppleTeamIdentifier(for: session) == normalizedTeam else'
        self.assertIn(guard, implementation)
        self.assertLess(implementation.index(guard), implementation.index("self.developerPortal.appIDs("))
        self.assertIn("portalAppIDs = []", implementation)
        self.assertIn("portalUsageUpdatedAt = nil", implementation)

    def test_removed_team_is_cleared_from_persistent_and_in_memory_selection(self):
        start = SOURCE.index("func refreshNativeAppleTeams(for requestedSession:")
        end = SOURCE.index("\n    @discardableResult\n    func checkAndSelectNativeAppleTeam", start)
        implementation = SOURCE[start:end]
        self.assertIn("selectedTeamIdentifier(for: accountIdentifier)", implementation)
        self.assertIn("!teams.contains(where:", implementation)
        self.assertIn("setSelectedTeamIdentifier(\n                    nil, for: accountIdentifier)", implementation)
        self.assertIn("nativeAppleTeamIdentifiers[accountID] = nil", implementation)
        self.assertIn("portalCertificates = []", implementation)

    def test_team_inventory_is_account_scoped(self):
        self.assertIn("nativeAppleTeams[accountID] = teams", SOURCE)
        self.assertIn("nativeAppleTeamIdentifiers[accountIdentifier.adsid] = inventory.teamIdentifier", SOURCE)

    def test_provisioned_profile_is_verified_before_it_is_persisted(self):
        start = SOURCE.index("func provisionDevelopmentProfile(")
        end = SOURCE.index("\n    func signIn(email:", start)
        implementation = SOURCE[start:end]
        checks = [
            "profile.isValid()",
            "profile.signatureVerified",
            "profile.matches(teamIdentifier: teamIdentifier)",
            "profile.covers(bundleIdentifier: bundleIdentifier)",
        ]
        for check in checks:
            self.assertIn(check, implementation)
        self.assertLess(implementation.index("profile.covers(bundleIdentifier:"), implementation.index("importProfile(data: profile.rawData)"))


if __name__ == "__main__":
    unittest.main()
