"""The portal's session-expiry contract, mirrored in Python.

`AppleDeveloperPortalClient.ResultCode` classifies Apple's `resultCode`, and
`SigningStore` decides what to do with the classification. Both are pure enough
to mirror here, so the table is tested twice: once as behaviour in the Python
mirror, and once as the constants and call sites the Swift actually declares.

Copyright © 2026 KagiStore. All rights reserved.
"""

from __future__ import annotations

import re
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
CLIENT = REPO_ROOT / "KagiStoreKit/Sources/Accounts/AppleID/AppleDeveloperPortalClient.swift"
STORE = REPO_ROOT / "KagiStore/App/State/SigningStore.swift"
CERTIFICATES = REPO_ROOT / "KagiStore/Features/Certificates/CertificatesView.swift"
SIGN_IN_SHEET = REPO_ROOT / "KagiStore/Features/Accounts/AppleIDSignInSheet.swift"
SWIFT_TEST = REPO_ROOT / "KagiStoreKit/Tests/Accounts/AppleDeveloperPortalSessionTests.swift"

SUCCESS = 0
SESSION_EXPIRED = 1100


def verdict(result_code: int | None, user_message: str | None, fallback: str) -> tuple[str, str]:
    """Mirror of `AppleDeveloperPortalClient.ResultCode.verdict`."""
    if result_code is None or result_code == SUCCESS:
        return ("success", "")
    if result_code == SESSION_EXPIRED:
        return ("sessionExpired", "")
    return ("rejected", user_message or fallback)


def portal_attempts(failures: list[tuple[str, str]], retry_budget: int = 1) -> dict[str, object]:
    """Mirror of `SigningStore.portalAction`, which retries once and only once."""
    attempts = 0
    retries = 0
    for kind, detail in failures:
        attempts += 1
        if kind == "success":
            return {"outcome": "success", "attempts": attempts, "retries": retries}
        if kind == SESSION_EXPIRED_KIND and retries < retry_budget:
            retries += 1
            continue
        if kind == SESSION_EXPIRED_KIND:
            return {"outcome": "expired", "attempts": attempts, "retries": retries}
        return {"outcome": "failed", "detail": detail, "attempts": attempts, "retries": retries}
    return {"outcome": "none", "attempts": attempts, "retries": retries}


SESSION_EXPIRED_KIND = "sessionExpired"


def read(relative: str) -> str:
    return (REPO_ROOT / relative).read_text(encoding="utf-8")


class PortalVerdictTests(unittest.TestCase):
    """The classification itself."""

    def test_absent_result_code_is_success(self):
        self.assertEqual(verdict(None, None, "refused"), ("success", ""))

    def test_zero_is_success(self):
        self.assertEqual(verdict(0, "ignored", "refused"), ("success", ""))

    def test_1100_is_session_expiry_not_a_refusal(self):
        self.assertEqual(
            verdict(1100, "Your session has expired. Please log in.", "refused"),
            (SESSION_EXPIRED_KIND, ""),
        )

    def test_every_other_code_keeps_apples_sentence(self):
        self.assertEqual(
            verdict(5804, "An App ID with Identifier 'a.b' is not available.", "refused"),
            ("rejected", "An App ID with Identifier 'a.b' is not available."),
        )
        self.assertEqual(verdict(9400, None, "refused with 9400"), ("rejected", "refused with 9400"))


class PortalRetryPolicyTests(unittest.TestCase):
    """One retry, only for expiry, never for an ordinary refusal."""

    def test_success_needs_no_retry(self):
        self.assertEqual(
            portal_attempts([("success", "")]),
            {"outcome": "success", "attempts": 1, "retries": 0},
        )

    def test_expiry_is_retried_once_then_recovers(self):
        self.assertEqual(
            portal_attempts([(SESSION_EXPIRED_KIND, ""), ("success", "")]),
            {"outcome": "success", "attempts": 2, "retries": 1},
        )

    def test_second_expiry_ends_in_re_auth(self):
        self.assertEqual(
            portal_attempts([(SESSION_EXPIRED_KIND, ""), (SESSION_EXPIRED_KIND, "")]),
            {"outcome": "expired", "attempts": 2, "retries": 1},
        )

    def test_a_third_attempt_is_never_made(self):
        self.assertEqual(
            portal_attempts(
                [(SESSION_EXPIRED_KIND, ""), (SESSION_EXPIRED_KIND, ""), ("success", "")]
            ),
            {"outcome": "expired", "attempts": 2, "retries": 1},
        )

    def test_ordinary_refusals_are_not_retried(self):
        self.assertEqual(
            portal_attempts([("rejected", "App ID taken")]),
            {"outcome": "failed", "detail": "App ID taken", "attempts": 1, "retries": 0},
        )


class PortalSwiftContractTests(unittest.TestCase):
    """The same contract, as the Swift declares and uses it."""

    def test_constants_match_the_mirror(self):
        source = CLIENT.read_text(encoding="utf-8")
        self.assertIn(f"public static let success = {SUCCESS}", source)
        self.assertIn(f"public static let sessionExpired = {SESSION_EXPIRED}", source)
        self.assertIn("public static let sessionRefreshAttempts = 1", source)

    def test_expiry_has_its_own_failure_case(self):
        source = CLIENT.read_text(encoding="utf-8")
        self.assertIn("case sessionExpired", source)
        self.assertIn(
            'public static let sessionExpiredMessage = "Session Expired — Sign In Again"', source
        )

    def test_perform_classifies_before_rejecting(self):
        source = CLIENT.read_text(encoding="utf-8")
        perform = source.split("func perform(", 1)[1].split("    /// The identity headers", 1)[0]
        self.assertIn("ResultCode.verdict(", perform)
        self.assertIn("case .sessionExpired: throw Failure.sessionExpired", perform)
        # No `resultCode != 0` shortcut may sit beside the classifier: that shape is
        # what reported expiry as an ordinary refusal with Apple's raw sentence.
        self.assertNotIn('dictionary["resultCode"] as? Int, code != 0', perform)

    def test_retry_regenerates_the_machine_identity_before_the_second_attempt(self):
        store = STORE.read_text(encoding="utf-8")
        helper = store.split("private func portalAction<T: Sendable>(", 1)[1].split(
            "/// Records that this Apple ID", 1
        )[0]
        self.assertEqual(helper.count("operation(session,"), 2, "exactly one retry")
        self.assertIn("currentAnisetteBundle(regenerate: true)", helper)
        self.assertIn("AnisetteRecordVault.clear(", store)

    def test_expiry_is_recorded_with_the_email_for_the_prompt(self):
        store = STORE.read_text(encoding="utf-8")
        self.assertIn("var expiredAppleAccountEmail: String?", store)
        self.assertIn("expiredAppleAccountEmail = session.email", store)
        # A completed sign-in clears the prompt rather than leaving it behind.
        self.assertGreaterEqual(store.count("expiredAppleAccountEmail = nil"), 2)

    def test_certificates_offers_one_prefilled_sign_in(self):
        source = CERTIFICATES.read_text(encoding="utf-8")
        self.assertIn('Text("Session Expired — Sign In Again")', source)
        self.assertIn('accessibilityIdentifier("certificates.sessionExpired.signIn")', source)
        self.assertIn("AppleIDSignInSheet(prefillEmail: signingStore.expiredAppleAccountEmail)", source)

    def test_sign_in_sheet_accepts_the_prefill(self):
        source = SIGN_IN_SHEET.read_text(encoding="utf-8")
        self.assertIn("private let prefillEmail: String?", source)
        self.assertIn("init(prefillEmail: String? = nil)", source)
        self.assertIn("prefillEmail ?? signingStore.expiredAppleAccountEmail", source)

    def test_the_swift_test_target_covers_the_same_table(self):
        source = SWIFT_TEST.read_text(encoding="utf-8")
        for name in (
            "testExpiredSessionIsClassifiedApartFromOtherRefusals",
            "testEveryOtherCodeKeepsApplesOwnSentence",
            "testPortalAnswerOf1100ThrowsSessionExpiredNotARejection",
            "testRetryBudgetIsExactlyOne",
        ):
            with self.subTest(test=name):
                self.assertIn(f"func {name}(", source)
        self.assertIn("import XCTest", source)
        self.assertIn("@testable import KagiStoreKit", source)


class DesignTokenScopeTests(unittest.TestCase):
    """A token that only exists as `Theme.Radius` must be spelled that way.

    `Radius.compactCard` inside a `View` body resolves to nothing at all, and the
    failure only surfaces in the macOS build — which is exactly the round trip
    this test exists to avoid repeating.
    """

    APP = REPO_ROOT / "KagiStore"

    def test_bare_radius_references_do_not_exist(self):
        offenders = []
        for path in sorted(self.APP.rglob("*.swift")):
            for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
                stripped = line.strip()
                if stripped.startswith("//"):
                    continue
                if re.search(r"(?<![.\w])Radius\.", line):
                    offenders.append(f"{path.relative_to(REPO_ROOT)}:{number}")
        self.assertEqual(offenders, [], "use Theme.Radius.* — Radius alone is not in scope")

    def test_the_expiry_banner_uses_the_theme_radius(self):
        source = CERTIFICATES.read_text(encoding="utf-8")
        self.assertIn("Theme.Radius.compactCard", source)
        self.assertNotIn("cornerRadius: Radius.compactCard", source)


class PortalDocumentationTests(unittest.TestCase):
    """A behaviour nobody wrote down is a behaviour the next change removes."""

    DOC = REPO_ROOT / "docs/engineering/implementation/signing-and-provisioning.md"

    def test_the_expiry_contract_is_documented(self):
        text = self.DOC.read_text(encoding="utf-8")
        self.assertIn("1100", text)
        self.assertIn("Session Expired — Sign In Again", text)
        self.assertRegex(text, r"one retry|retried once|exactly one|exactly once")


if __name__ == "__main__":
    unittest.main()
