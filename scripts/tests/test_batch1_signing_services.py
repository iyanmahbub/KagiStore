"""Contract tests for the Batch 1 certificate-health and refresh services.

The Swift suite that exercises these types cannot run here, so these tests read
the sources as text and pin the rules that must not drift: only a verified
revocation may start a re-sign, the Anisette retry loop is bounded and treats
`-20970` differently from `-29004`, and a profile-only renewal is never reported
without asking the link.
"""

from __future__ import annotations

import re
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent.parent
KIT = REPO_ROOT / "KagiStoreKit" / "Sources"
TESTS = REPO_ROOT / "KagiStoreKit" / "Tests"

SELF_HEAL = KIT / "Certificates" / "Revocation" / "CertificateSelfHeal.swift"
ROTATION = KIT / "OnDevice" / "Anisette" / "AnisetteIdentityRotation.swift"
PROFILE_REFRESH = KIT / "Installation" / "ProfileRefresh" / "ProfileOnlyRefresh.swift"

SELF_HEAL_TESTS = TESTS / "Certificates" / "CertificateSelfHealTests.swift"
ROTATION_TESTS = TESTS / "Devices" / "AnisetteIdentityRotationTests.swift"
PROFILE_REFRESH_TESTS = TESTS / "Installation" / "ProfileOnlyRefreshTests.swift"

NEW_SOURCES = (SELF_HEAL, ROTATION, PROFILE_REFRESH)


def code_only(text: str) -> str:
    """The file without its comment lines, so prose cannot satisfy a rule."""
    return "\n".join(
        line for line in text.splitlines() if not line.lstrip().startswith("//")
    )


class SelfHealContractTests(unittest.TestCase):
    def setUp(self) -> None:
        self.source = SELF_HEAL.read_text(encoding="utf-8")

    def test_only_a_revoked_answer_starts_healing(self) -> None:
        decide = self.source[self.source.index("public static func decide("):]
        decide = decide[: decide.index("private static func healing(")]
        valid = decide[decide.index("case .valid:"): decide.index("case .revoked:")]
        self.assertIn("return .keepCurrent", valid)
        revoked = decide[decide.index("case .revoked:"): decide.index("case .unknown:")]
        self.assertIn("return healing(", revoked)
        # Neither an unknown nor an unchecked answer may reach the healing path.
        unknown = decide[decide.index("case .unknown:"):]
        self.assertNotIn("healing(", unknown)
        self.assertIn("return .blocked(.unknown", unknown)
        self.assertIn("return .blocked(", unknown)
        self.assertIn(".unverified(", unknown)

    def test_an_answer_must_be_authenticated_dated_and_bound(self) -> None:
        self.assertIn("guard fingerprint == current.certificateFingerprint else", self.source)
        self.assertIn("guard revocation.signatureVerified, revocation.producedAt != nil else",
                      self.source)
        self.assertIn("abs(now.timeIntervalSince(revocation.checkedAt)) <= freshness",
                      self.source)

    def test_the_revoked_certificate_is_never_selected_again(self) -> None:
        self.assertIn("filter { $0.certificateFingerprint != fingerprint }", self.source)
        self.assertIn("case .revokedWithoutBackup", self.source)

    def test_the_choice_is_deterministic(self) -> None:
        self.assertIn("return left > right", self.source)
        self.assertIn("return lhs.identifier < rhs.identifier", self.source)

    def test_a_backup_from_another_team_is_not_a_heal(self) -> None:
        self.assertIn("team != currentTeam", self.source)
        self.assertIn("case .noUsableBackup", self.source)

    def test_the_decision_carries_no_secret_material(self) -> None:
        code = code_only(self.source)
        for forbidden in ("password", "privateKey", "pairingPayload", "rawToken", "certificateDER"):
            self.assertNotIn(forbidden, code)

    def test_every_blocker_is_explained(self) -> None:
        blockers = self.source[self.source.index("public enum Blocker"):]
        blockers = blockers[: blockers.index("/// The decision, as a value")]
        self.assertIn("public var title: String", blockers)
        self.assertIn("public var recovery: String", blockers)

    def test_the_swift_suite_covers_the_rules(self) -> None:
        tests = SELF_HEAL_TESTS.read_text(encoding="utf-8")
        self.assertGreaterEqual(tests.count("func test"), 15)
        for name in (
            "testAFailedCheckNeverStartsAResign",
            "testAnUnknownAnswerNeverStartsAResign",
            "testAnUnauthenticatedAnswerIsRefused",
            "testARevokedIdentityIsNeverSelectedAgain",
            "testABackupFromAnotherTeamIsNotUsable",
            "testARevokedAndExpiredIdentityNeedsRenewalNotHealing",
        ):
            self.assertIn(name, tests)


class AnisetteRotationContractTests(unittest.TestCase):
    def setUp(self) -> None:
        self.source = ROTATION.read_text(encoding="utf-8")

    def test_the_documented_codes_are_constants(self) -> None:
        self.assertIn("public static let identityRejectedCode = -29004", self.source)
        self.assertIn("public static let clientHeadersRequiredCode = -20970", self.source)
        self.assertIn("public static let identitiesPerServer = 20", self.source)

    def test_client_headers_are_not_an_identity_problem(self) -> None:
        next_block = self.source[self.source.index("public static func next("):]
        next_block = next_block[: next_block.index("public static func advance(")]
        headers = next_block[next_block.index("case .clientHeadersRequired:"):
                              next_block.index("case .other(")]
        self.assertIn("return .stop(.clientHeadersRequired)", headers)
        self.assertNotIn("rotateIdentity", headers)

    def test_rejection_rotates_until_the_budget_is_spent(self) -> None:
        next_block = self.source[self.source.index("case .identityRejected:"):]
        self.assertIn("ledger.identitiesUsed < budget.identitiesPerServer", next_block)
        self.assertIn("return .rotateIdentity(", next_block)
        self.assertIn(".stop(.identitiesExhausted(serverIndex: 0))", next_block)

    def test_the_loop_advances_only_through_budgets(self) -> None:
        self.assertIn("public static func advance(", self.source)
        self.assertIn("identitiesUsed: ledger.identitiesUsed + 1", self.source)
        self.assertIn("Ledger(serverIndex: serverIndex, identitiesUsed: 1)", self.source)

    def test_the_swift_suite_pins_the_loop(self) -> None:
        tests = ROTATION_TESTS.read_text(encoding="utf-8")
        self.assertIn("testTwentyIdentitiesAreTheBudgetOnOneServer", tests)
        self.assertIn("the loop must be bounded", tests)
        self.assertIn("testWrongClientHeadersStopImmediately", tests)


class ProfileOnlyRefreshContractTests(unittest.TestCase):
    def setUp(self) -> None:
        self.source = PROFILE_REFRESH.read_text(encoding="utf-8")

    def test_the_plan_needs_a_live_session_and_the_capability(self) -> None:
        self.assertIn("guard case .ready = evidence.linkState else", self.source)
        self.assertIn("return .refuse(.sessionNotAuthenticated)", self.source)
        self.assertIn("guard evidence.capabilities.contains(.renewProvisioningProfile) else",
                      self.source)
        self.assertIn("return .refuse(.capabilityNotNegotiated)", self.source)

    def test_a_version_change_is_an_update_not_a_renewal(self) -> None:
        self.assertIn("installed != available", self.source)
        self.assertIn("return .fullResign(.versionChanged(installed:", self.source)

    def test_an_unhealthy_identity_forces_a_full_resign(self) -> None:
        for case in (".identityRevoked", ".identityExpired(notAfter:", ".identityUnknown"):
            self.assertIn(case, self.source)
        self.assertIn("return .fullResign(.identityRevoked)", self.source)

    def test_a_healthy_profile_produces_no_work(self) -> None:
        self.assertIn("case profileHealthy(until: Date)", self.source)
        self.assertIn("return .refuse(.profileHealthy(until: expiry))", self.source)

    def test_the_service_rechecks_the_link_before_renewing(self) -> None:
        refresh = self.source[self.source.index("public func refresh("):]
        self.assertIn("let state = await link.state", refresh)
        self.assertIn("let capabilities = await link.capabilities", refresh)
        state_check = refresh.index("let state = await link.state")
        renewal = refresh.index("try await link.renewProfile(")
        self.assertLess(state_check, renewal, "the live session is checked before the call")

    def test_a_renewal_is_only_reported_from_the_link_result(self) -> None:
        refresh = self.source[self.source.index("public func refresh("):]
        self.assertEqual(refresh.count("return .renewed("), 1)
        self.assertIn("try await link.renewProfile(bundleIdentifier: identifier)", refresh)
        self.assertNotIn(".renewed(until: Date())", refresh)
        # The stamped date is whatever the device answered, never `now`.
        self.assertIn(".renewed(until: until)", refresh)

    def test_every_transport_failure_is_typed(self) -> None:
        for case in (".noSupportedTransport", ".pairingRequired", ".staleSession",
                     ".deviceRejected", ".timedOut", ".cancelled", ".unknown"):
            self.assertIn(case, self.source, case)

    def test_the_swift_suite_covers_the_refusals(self) -> None:
        tests = PROFILE_REFRESH_TESTS.read_text(encoding="utf-8")
        self.assertGreaterEqual(tests.count("func test"), 12)
        for name in (
            "testAnUnavailableTransportIsNeverReportedAsRenewed",
            "testAHealthyProfileNeverCallsTheLink",
            "testASessionThatDroppedBetweenPlanAndCallIsRefused",
            "testAnEmptyBundleIdentifierIsNotAttempted",
        ):
            self.assertIn(name, tests)


class ProvenanceTests(unittest.TestCase):
    def test_every_new_file_carries_the_repository_header(self) -> None:
        for path in NEW_SOURCES + (SELF_HEAL_TESTS, ROTATION_TESTS, PROFILE_REFRESH_TESTS):
            text = path.read_text(encoding="utf-8")
            self.assertIn("Copyright © 2026 KagiStore. All rights reserved.", text, path.name)

    def test_no_third_party_source_is_copied_in(self) -> None:
        headers = ("GNU AFFERO", "GNU GENERAL PUBLIC", "GPL-3.0", "AGPL", "SPDX-License-Identifier")
        for path in NEW_SOURCES:
            text = path.read_text(encoding="utf-8").upper()
            for marker in headers:
                self.assertNotIn(marker, text, path.name)

    def test_the_new_files_are_structured_subsystem_folders(self) -> None:
        for path in NEW_SOURCES:
            relative = path.relative_to(KIT).parts
            self.assertGreaterEqual(len(relative), 3, path)
        self.assertTrue(SELF_HEAL.parent.name == "Revocation")
        self.assertTrue(ROTATION.parent.name == "Anisette")
        self.assertTrue(PROFILE_REFRESH.parent.name == "ProfileRefresh")

    def test_the_services_do_not_print(self) -> None:
        for path in NEW_SOURCES:
            self.assertNotIn("print(", path.read_text(encoding="utf-8"), path.name)


if __name__ == "__main__":
    unittest.main()
