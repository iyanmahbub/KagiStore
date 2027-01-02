"""The three gaps closed from the fourteen reference repositories.

Each assertion here points at the source file that has to carry the behaviour, so
a later refactor that drops it fails locally instead of shipping.

Copyright © 2026 KagiStore. All rights reserved.
"""

from __future__ import annotations

import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
AGGREGATOR = REPO_ROOT / "KagiStoreKit/Sources/Sources/Repository/RepositoryAggregator.swift"
ENVELOPE = (
    REPO_ROOT / "KagiStoreKit/Sources/Sources/Repository/RepositoryEnvelopeAndCompatibility.swift"
)
APP_VERSION = REPO_ROOT / "KagiStoreKit/Sources/Shared/Models/AppVersion.swift"
STORE_APP = REPO_ROOT / "KagiStoreKit/Sources/Shared/Models/StoreApp.swift"
APP_DETAILS = REPO_ROOT / "KagiStore/Features/Store/AppDetails/AppDetailsView.swift"
PORTAL = REPO_ROOT / "KagiStoreKit/Sources/Accounts/AppleID/AppleDeveloperPortalClient.swift"
STORE = REPO_ROOT / "KagiStore/App/State/SigningStore.swift"
SWIFT_TEST = REPO_ROOT / "KagiStoreKit/Tests/Sources/StoreCompatibilityTests.swift"
DOC = REPO_ROOT / "docs/engineering/implementation/reference-parity.md"


def read(path: Path) -> str:
    return path.read_text(encoding="utf-8")


class OperatingSystemWindowTests(unittest.TestCase):
    """AltSource publishes a floor and a ceiling; only the floor was read."""

    def test_the_normalizer_reads_the_ceiling(self):
        source = read(AGGREGATOR)
        self.assertIn('versionObject["maxOSVersion"]', source)
        self.assertIn("maximumOSVersion:", source)

    def test_the_model_carries_both_ends(self):
        source = read(APP_VERSION)
        self.assertIn("public let maxOSVersion: String?", source)
        self.assertIn("case maxOSVersion", source)
        self.assertIn("encodeIfPresent(maxOSVersion", source)
        self.assertIn("maxOSVersion: version.maxOSVersion", read(STORE_APP))

    def test_the_details_screen_states_the_window(self):
        source = read(APP_DETAILS)
        self.assertIn("StoreCompatibility.evaluate(", source)
        self.assertIn("compatibilityVerdict.warning", source)

    def test_the_comparison_is_numeric_not_lexical(self):
        source = read(ENVELOPE)
        self.assertIn("static func compare(", source)
        self.assertIn("let count = max(lhs.count, rhs.count)", source)

    def test_the_swift_test_target_covers_the_verdicts(self):
        source = read(SWIFT_TEST)
        for name in (
            "testVersionComponentsAreNumericPerComponent",
            "testAFloorAboveTheDeviceBlocksInstall",
            "testACeilingBelowTheDeviceWarnsWithoutRefusing",
        ):
            with self.subTest(test=name):
                self.assertIn(f"func {name}(", source)


class EncryptedFeedTests(unittest.TestCase):
    """A wrapped eSign feed is a named document, not a JSON syntax error."""

    def test_the_wrapper_is_detected_before_decoding(self):
        source = read(AGGREGATOR)
        self.assertIn("EncryptedRepositoryEnvelope.detect(in: data)", source)
        self.assertIn("case encryptedEnvelope(", source)

    def test_the_message_says_what_to_do(self):
        source = read(ENVELOPE)
        self.assertIn("eSign encrypted feed", source)
        self.assertIn("plain AltStore/esign repository URL", source)
        # The publishing app's key is not shipped: a reader that guessed would be
        # carrying someone else's obfuscation constant.
        self.assertNotIn("0x8c, 0x15", source)


class AppPermissionsTests(unittest.TestCase):
    """AltSource's appPermissions array is where entitlements live."""

    def test_the_normalizer_reads_app_permissions(self):
        source = read(AGGREGATOR)
        self.assertIn('dictionary["appPermissions"]', source)
        self.assertIn("RepositoryApp.entitlementKeys(", source)

    def test_the_keys_are_merged_with_the_flat_permissions(self):
        source = read(AGGREGATOR)
        self.assertIn("Set(flatPermissions).union(declaredEntitlements).sorted()", source)


class CertificateRevokeTests(unittest.TestCase):
    """The free account's certificate allowance needs a way to free a slot."""

    def test_the_portal_client_revokes(self):
        source = read(PORTAL)
        self.assertIn('action: "revokeDevelopmentCert.action"', source)
        self.assertIn("func revokeCertificate(", source)

    def test_the_store_routes_it_through_the_session_retry(self):
        source = read(STORE)
        self.assertIn("func revokePortalCertificate(", source)
        self.assertIn("developerPortal.revokeCertificate(", source)
        self.assertIn("markAppleSessionExpired(session)", source)


class DocumentationTests(unittest.TestCase):
    def test_the_audit_is_recorded(self):
        text = read(DOC).lower()
        for name in (
            "BariStore",
            "SideInstaller",
            "AltLoad",
            "iLoaderX",
            "RyukSign",
            "Ksign",
            "feather",
            "KorSign",
            "Odysseus",
            "SignOs",
            "Quill",
            "NexStore",
            "DefianceSign",
            "SayoSign",
        ):
            with self.subTest(repo=name):
                self.assertIn(name.lower(), text)
        self.assertIn("maxosversion", text)
        self.assertIn("submitdevelopmentcsr", text)


if __name__ == "__main__":
    unittest.main()
