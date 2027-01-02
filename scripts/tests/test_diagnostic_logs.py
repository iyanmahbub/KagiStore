"""The in-app diagnostic log, mirrored and pinned.

`AppDiagnosticLogger` (KagiStoreKit) keeps the ring; `DiagnosticLogStore` and
`DiagnosticLogsView` (app) show it, copy it, and share it. The classification
below is a Python mirror of the Swift rule, so the table is tested twice: as
behaviour here, and as the constants and call sites the Swift declares.

Copyright © 2026 KagiStore. All rights reserved.
"""

from __future__ import annotations

import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
LOGGER = REPO_ROOT / "KagiStoreKit/Sources/SystemServices/Logging/AppDiagnosticLogger.swift"
STORE_LOG = REPO_ROOT / "KagiStoreKit/Sources/SystemServices/Logging/StoreLog.swift"
PORTAL = REPO_ROOT / "KagiStoreKit/Sources/Accounts/AppleID/AppleDeveloperPortalClient.swift"
STORE = REPO_ROOT / "KagiStore/Features/Settings/Diagnostics/DiagnosticLogStore.swift"
VIEW = REPO_ROOT / "KagiStore/Features/Settings/Diagnostics/DiagnosticLogsView.swift"
SETTINGS = REPO_ROOT / "KagiStore/Features/Settings/SettingsView.swift"
PROFILE_HUB = REPO_ROOT / "KagiStore/Features/ProfileHub/ProfileHubView.swift"
CERTIFICATES = REPO_ROOT / "KagiStore/Features/Certificates/CertificatesView.swift"
ENVIRONMENT = REPO_ROOT / "KagiStore/App/Environment/AppEnvironment.swift"
SWIFT_TEST = REPO_ROOT / "KagiStoreKit/Tests/SystemServices/AppDiagnosticLoggerTests.swift"
DEVICE_LINK = REPO_ROOT / "KagiStore/Features/Devices/PacketTunnelDeviceLink.swift"

FILTERS = ("all", "errors", "signing", "appleIDPortal", "imports", "network", "installation")

PORTAL_TOKENS = ("portal", "apple", "anisette", "grandslam", "account")
SIGNING_TOKENS = ("sign", "certificate", "identity", "provision", "ocsp")
IMPORT_TOKENS = ("import", "library", "ipa", "archive", "package")
NETWORK_TOKENS = ("network", "http", "download", "source")
INSTALLATION_TOKENS = ("install", "device", "pairing", "transport")


def buckets(category: str, level: str) -> set[str]:
    """Mirror of `DiagnosticCategory.buckets(forCategory:level:)`."""
    lowered = category.lower()
    found: set[str] = set()
    if level == "error":
        found.add("errors")
    if any(token in lowered for token in SIGNING_TOKENS):
        found.add("signing")
    if any(token in lowered for token in PORTAL_TOKENS):
        found.add("appleIDPortal")
    if any(token in lowered for token in IMPORT_TOKENS):
        found.add("imports")
    if any(token in lowered for token in NETWORK_TOKENS):
        found.add("network")
    if any(token in lowered for token in INSTALLATION_TOKENS):
        found.add("installation")
    return found


def matches(record_buckets: set[str], selected: str) -> bool:
    return selected == "all" or selected in record_buckets


def ring_append(records: list[str], capacity: int, line: str) -> list[str]:
    """Mirror of the bounded ring in `AppDiagnosticLogger.append`."""
    records.append(line)
    if len(records) > capacity:
        del records[: len(records) - capacity]
    return records


class ClassificationTests(unittest.TestCase):
    def test_an_error_is_also_filed_under_its_subsystem(self):
        self.assertEqual(buckets("portal", "error"), {"errors", "appleIDPortal"})

    def test_each_subsystem_has_its_own_bucket(self):
        for category, expected in (
            ("signing", "signing"),
            ("certificate", "signing"),
            ("ocsp", "signing"),
            ("portal", "appleIDPortal"),
            ("anisette", "appleIDPortal"),
            ("imports", "imports"),
            ("library", "imports"),
            ("network", "network"),
            ("download", "network"),
            ("install", "installation"),
            ("device", "installation"),
            ("pairing", "installation"),
        ):
            with self.subTest(category=category):
                self.assertIn(expected, buckets(category, "info"))

    def test_unknown_categories_are_still_visible_under_all(self):
        self.assertEqual(buckets("misc", "info"), set())
        self.assertIn("installation", buckets("device", "info"))
        self.assertTrue(matches(set(), "all"))
        self.assertFalse(matches(set(), "signing"))


class RingTests(unittest.TestCase):
    def test_ring_keeps_the_newest_lines(self):
        records: list[str] = []
        for index in range(70):
            ring_append(records, 64, f"line {index}")
        self.assertEqual(len(records), 64)
        self.assertEqual(records[0], "line 6")
        self.assertEqual(records[-1], "line 69")


class SwiftContractTests(unittest.TestCase):
    def test_the_six_filters_exist_in_the_view(self):
        view = VIEW.read_text(encoding="utf-8")
        self.assertIn("DiagnosticLogStore.displayOrder", view)
        self.assertIn("diagnostics.filter.", view)
        logger = LOGGER.read_text(encoding="utf-8")
        for raw in FILTERS:
            with self.subTest(filter=raw):
                self.assertIn(f"case {raw}", logger)

    def test_filters_are_ordered_for_the_person_reading_them(self):
        source = STORE.read_text(encoding="utf-8")
        self.assertIn("displayOrder: [DiagnosticCategory]", source)
        ordered = source.split("static let displayOrder", 1)[1].split("= [", 1)[1].split("]", 1)[0]
        for raw in FILTERS:
            self.assertIn(f".{raw}", ordered)

    def test_copy_and_share_are_both_present(self):
        view = VIEW.read_text(encoding="utf-8")
        self.assertIn('accessibilityIdentifier("diagnostics.copyAll")', view)
        self.assertIn("UIPasteboard.general.string = text", STORE.read_text(encoding="utf-8"))
        self.assertIn("ShareLink(item: exportURL)", view)
        self.assertIn("Share Log (.txt)", view)
        store = STORE.read_text(encoding="utf-8")
        self.assertIn('appendingPathComponent("KagiStore-diagnostics-', store)
        self.assertIn(".txt", store)

    def test_export_is_unfiltered_by_default(self):
        logger = LOGGER.read_text(encoding="utf-8")
        self.assertIn("func exportText(matching filter: DiagnosticCategory = .all)", logger)
        self.assertIn("no matching lines", logger)

    def test_redaction_happens_before_storage(self):
        logger = LOGGER.read_text(encoding="utf-8")
        self.assertIn("message: StoreLog.redact(message)", logger)
        self.assertIn("message: StoreLog.redact(entry.message)", logger)

    def test_the_ring_is_bounded_and_persisted(self):
        logger = LOGGER.read_text(encoding="utf-8")
        self.assertIn("capacity", logger)
        self.assertIn("records.removeFirst(records.count - capacity)", logger)
        self.assertIn("options: .atomic", logger)
        self.assertIn("didLoad", logger)

    def test_ingest_cannot_duplicate_a_line(self):
        logger = LOGGER.read_text(encoding="utf-8")
        self.assertIn("for entry in entries where !seen.contains(Self.key(for: entry))", logger)

    def test_the_ring_is_pointed_at_its_file_at_launch(self):
        source = ENVIRONMENT.read_text(encoding="utf-8")
        self.assertIn("AppDiagnosticLogger.shared.configure(", source)
        self.assertIn('"diagnostic-log.jsonl"', source)

    def test_portal_calls_log_their_status_and_result_code(self):
        source = PORTAL.read_text(encoding="utf-8")
        self.assertIn('StoreLog.shared.info("portal", "\\(action) → HTTP \\(response.statusCode)")', source)
        self.assertIn("resultCode", source.split("StoreLog.shared.log(", 1)[1][:400])

    def test_certificate_archive_extraction_failures_are_visible(self):
        source = (REPO_ROOT / "KagiStoreKit/Sources/Certificates/Import/CertificateArchiveExtraction.swift").read_text(encoding="utf-8")
        self.assertIn('category: "certificates.archive"', source)
        self.assertIn('context: "Extract certificate ZIP archive"', source)
        self.assertIn("throw error", source)

    def test_file_import_failures_are_visible_in_diagnostics(self):
        source = (REPO_ROOT / "KagiStore/App/Environment/AppEnvironment+FileImports.swift").read_text(encoding="utf-8")
        for context in (
            "Stage selected file for import",
            "Import inspected IPA or TIPA",
            "Stage Library package replacement",
            "Move staged file into Library inbox",
            "Classify imported ZIP archive",
            "Resume recovered ZIP import",
            "Prepare ZIP-contained app package",
            "Validate ZIP certificate bundle",
        ):
            with self.subTest(context=context):
                self.assertIn('context: "' + context + '"', source)
        self.assertGreaterEqual(source.count("StoreLog.shared.capture("), 8)

    def test_account_certificate_and_profile_workflows_capture_failures(self):
        source = (REPO_ROOT / "KagiStore/App/State/SigningStore.swift").read_text(encoding="utf-8")
        for context in (
            "Issue Apple development certificate",
            "Revoke Apple development certificate",
            "Provision development profile",
            "Sign in or verify Apple Account",
            "Refresh Apple Developer teams",
            "Select and verify Apple Developer team",
            "Register Apple Developer device",
        ):
            with self.subTest(context=context):
                self.assertIn('context: "' + context + '"', source)

    def test_developer_portal_transport_and_response_failures_are_visible(self):
        source = PORTAL.read_text(encoding="utf-8")
        for fragment in (
            "Developer Portal HTTP transport",
            "Decode Developer Portal property list",
            "portal.session",
            "portal.cooldown",
            "Developer Portal response was not a dictionary.",
        ):
            with self.subTest(fragment=fragment):
                self.assertIn(fragment, source)
        self.assertIn('category: "apple-account.portal.network"', source)
        self.assertIn('category: "apple-account.portal.response"', source)

    def test_apple_account_exchange_failures_are_visible_in_diagnostics(self):
        source = (REPO_ROOT / "KagiStoreKit/Sources/Accounts/AppleID/GrandSlamNativeAppleAccountAuthorizer.swift").read_text(encoding="utf-8")
        for context in (
            "GrandSlam service discovery",
            "GrandSlam primary authentication",
            "Prepare Apple verification challenge",
            "Initial developer token exchange",
            "Refresh Apple developer session",
        ):
            with self.subTest(context=context):
                self.assertIn('context: "' + context + '"', source)
        self.assertGreaterEqual(source.count("StoreLog.shared.capture("), 6)

    def test_packet_tunnel_failures_are_visible_in_diagnostics(self):
        source = DEVICE_LINK.read_text(encoding="utf-8")
        for context in (
            "Read authenticated Packet Tunnel state",
            "Read Packet Tunnel capabilities",
            "Load confirmed RemotePairing peer trust",
            "Discover RemotePairing device",
            "Start authenticated Packet Tunnel",
            "Stop Packet Tunnel provider",
            "Install package through Packet Tunnel",
            "List installed apps through Packet Tunnel",
        ):
            with self.subTest(context=context):
                self.assertIn('context: "' + context + '"', source)
        self.assertGreaterEqual(source.count("StoreLog.shared.capture("), 8)

    def test_the_swift_test_target_covers_the_ring(self):
        source = SWIFT_TEST.read_text(encoding="utf-8")
        for name in (
            "testRingDropsTheOldestLinesAtCapacity",
            "testIngestIsIdempotent",
            "testExportIsFilterableAndNeverSilentlyEmpty",
            "testRelaunchReadsTheLinesThePreviousLaunchWrote",
        ):
            with self.subTest(test=name):
                self.assertIn(f"func {name}(", source)


class EntryPointTests(unittest.TestCase):
    def test_settings_pushes_the_screen_with_the_environment(self):
        source = SETTINGS.read_text(encoding="utf-8")
        self.assertIn("diagnosticsSection", source)
        self.assertIn('accessibilityIdentifier("settings.diagnosticLogs")', source)
        section = source.split("private var diagnosticsSection", 1)[1].split("private var infoSection", 1)[0]
        # The screen may be constructed with a fix router, so the assertion is
        # about the call and the injected environment, not the empty argument list.
        self.assertIn("DiagnosticLogsView(", section)
        self.assertIn(".kagiEnvironment()", section)
        self.assertIn(".kagiEnvironment()", section)
        self.assertIn("Diagnostics", section)

    def test_the_profile_hub_carries_it_too(self):
        source = PROFILE_HUB.read_text(encoding="utf-8")
        self.assertIn("case diagnostics", source)
        self.assertIn("AnyView(DiagnosticLogsView())", source)
        self.assertIn('title: "Diagnostic Logs"', source)

    def test_an_error_alert_offers_the_log(self):
        source = CERTIFICATES.read_text(encoding="utf-8")
        self.assertIn('Button("View Logs")', source)
        self.assertIn('accessibilityIdentifier("certificates.error.viewLogs")', source)
        self.assertIn("DiagnosticLogsView()\n                    .kagiEnvironment()", source)


class DocumentationTests(unittest.TestCase):
    DOC = REPO_ROOT / "docs/engineering/implementation/diagnostics.md"

    def test_the_log_screen_is_documented(self):
        text = self.DOC.read_text(encoding="utf-8")
        self.assertIn("AppDiagnosticLogger", text)
        self.assertIn("DiagnosticLogsView", text)
        self.assertIn("Copy Full Log", text)
        for raw in FILTERS:
            with self.subTest(filter=raw):
                self.assertIn(raw if raw != "appleIDPortal" else "Apple ID & Portal", text)
        self.assertIn("redact", text.lower())


if __name__ == "__main__":
    unittest.main()
