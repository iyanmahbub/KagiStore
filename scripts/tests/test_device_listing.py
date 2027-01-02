"""Contract tests for device listings, presence and shared reconciliation.

Swift is read as text. These pin the rule the whole unit exists for: a failed
listing is never an empty list, missing data is never absence, and only one
listing value feeds both the Library and the installation queue.
"""

from __future__ import annotations

import re
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent.parent
KIT = REPO_ROOT / "KagiStoreKit" / "Sources"
LISTING = KIT / "Devices" / "Communication" / "DeviceAppListing.swift"
SERVICE = KIT / "Devices" / "Communication" / "DeviceListingService.swift"
LINK = KIT / "Devices" / "Communication" / "DeviceLink.swift"
TUNNEL = KIT / "Devices" / "Communication" / "TunnelDeviceLink.swift"
EVIDENCE = (KIT / "Installation" / "InstallationService"
            / "DeviceInstallEvidence.swift")
QUEUE = (KIT / "Installation" / "InstallationService" / "InstallQueue.swift")
OPERATION = (KIT / "Installation" / "InstallationService"
             / "InstallOperationLifecycle.swift")
LIBRARY = REPO_ROOT / "KagiStore" / "App" / "State" / "LibraryStore.swift"
DOWNLOAD_STORE = REPO_ROOT / "KagiStore" / "App" / "State" / "DownloadStore.swift"
ENVIRONMENT = REPO_ROOT / "KagiStore" / "App" / "Environment" / "AppEnvironment.swift"
PRESENCE_VIEW = (REPO_ROOT / "KagiStore" / "Features" / "Installation"
                 / "DevicePresenceSection.swift")
LIBRARY_VIEW = REPO_ROOT / "KagiStore" / "Features" / "Library" / "LibraryView.swift"
INSTALL_VIEW = REPO_ROOT / "KagiStore" / "Features" / "Installation" / "InstallationView.swift"


class ListingContractTests(unittest.TestCase):
    def setUp(self) -> None:
        self.listing = LISTING.read_text(encoding="utf-8")

    def test_a_listing_is_a_page_or_a_typed_unavailability(self) -> None:
        self.assertIn("public enum DeviceAppListing", self.listing)
        self.assertIn("case listed(DeviceListingPage)", self.listing)
        self.assertIn(
            "case unavailable(\n        DeviceListingUnavailability, deviceUDID: String?, at: Date)",
            self.listing)

    def test_unavailability_reasons_are_typed(self) -> None:
        for case in ("noSupportedTransport", "unauthenticated", "pairingRequired",
                     "staleSession", "capabilityNotNegotiated", "timedOut",
                     "cancelled", "deviceRejected"):
            self.assertIn(f"case {case}", self.listing, case)

    def test_unavailability_explains_without_claiming_absence(self) -> None:
        block = self.listing[
            self.listing.index("public var explanation: String"):
            self.listing.index("/// What to do about it.")]
        self.assertGreaterEqual(block.count("unknown, not absent"), 5)
        self.assertNotIn("is absent.", block)
        # The only mention of missing is the negation of a claim.
        self.assertEqual(block.count("missing"), 1)
        self.assertIn("not \"\n                + \"evidence that an app is missing", block)

    def test_provenance_carries_identity_time_and_completeness(self) -> None:
        self.assertIn("public struct DeviceListingProvenance", self.listing)
        for field in ("deviceUDID", "sessionIdentifier", "retrievedAt", "completeness"):
            self.assertIn(f"public let {field}", self.listing, field)

    def test_completeness_is_explicit_and_incomplete_is_justified(self) -> None:
        self.assertIn("case complete", self.listing)
        self.assertIn("case incomplete(reason: String)", self.listing)
        self.assertIn("public var isComplete: Bool", self.listing)

    def test_presence_is_present_absent_or_unknown(self) -> None:
        self.assertIn("public enum AppPresence", self.listing)
        for case in ("case present(version: String?)", "case absent",
                     "case unknown(AppPresenceUnknown)"):
            self.assertIn(case, self.listing)

    def test_unknown_reasons_never_mean_absent(self) -> None:
        self.assertIn("case neverListed", self.listing)
        self.assertIn("case listingUnavailable", self.listing)
        self.assertIn("case listingIncomplete", self.listing)
        self.assertIn(
            "so a missing row does not mean a missing app", self.listing)

    def test_absence_needs_a_complete_current_listing(self) -> None:
        start = self.listing.index("public func canClaimAbsence(")
        block = self.listing[start:start + 700]
        self.assertIn("guard let page else { return false }", block)
        self.assertIn("guard page.isComplete else { return false }", block)
        self.assertIn("maximumAge", block)

    def test_incomplete_pages_cannot_produce_absence(self) -> None:
        self.assertIn(
            "return page.isComplete ? .absent : .unknown(.listingIncomplete)",
            self.listing)

    def test_duplicate_and_out_of_order_pages_are_refused(self) -> None:
        self.assertIn("case ignoredDuplicate(at: Date)", self.listing)
        self.assertIn("case ignoredOutOfOrder(at: Date, acceptedAt: Date)", self.listing)
        self.assertIn("if incoming.retrievedAt == current.retrievedAt {", self.listing)
        self.assertIn("if incoming.retrievedAt < current.retrievedAt {", self.listing)

    def test_a_page_for_another_device_or_session_is_rejected(self) -> None:
        self.assertIn("case wrongDevice", self.listing)
        self.assertIn("case sessionMismatch", self.listing)
        self.assertIn("case stale", self.listing)
        self.assertIn("reason: .wrongDevice", self.listing)

    def test_the_persisted_record_keeps_no_app_identities(self) -> None:
        start = self.listing.index("public struct DeviceListingRecord")
        block = self.listing[start:]
        fields = set(re.findall(r"public let (\w+):", block))
        self.assertEqual(
            fields,
            {"deviceUDID", "lastSuccessfulAt", "lastAttemptAt", "lastUnavailability",
             "appCount", "completeness", "schemaVersion"})
        self.assertNotIn("bundleIdentifier", block)
        self.assertIn("decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 0", block)


class LinkTests(unittest.TestCase):
    def test_the_protocol_returns_a_listing_not_an_array(self) -> None:
        link = LINK.read_text(encoding="utf-8")
        self.assertIn("func installedApps() async -> DeviceAppListing", link)
        self.assertNotIn("func installedApps() async throws -> [DeviceAppRecord]", link)

    def test_the_null_link_reports_unavailability(self) -> None:
        link = LINK.read_text(encoding="utf-8")
        null_block = link[link.index("public final class NullDeviceLink"):]
        self.assertIn(".unavailable(.noSupportedTransport", null_block)
        self.assertNotIn("installedApps() async -> DeviceAppListing {\n        []", null_block)

    def test_the_reserved_tunnel_never_answers_with_an_empty_list(self) -> None:
        tunnel = TUNNEL.read_text(encoding="utf-8")
        start = tunnel.index("public func installedApps() async -> DeviceAppListing")
        block = tunnel[start:tunnel.index("public func renewProfile(", start)]
        self.assertNotIn("return []", block)
        self.assertIn(".capabilityNotNegotiated", block)
        self.assertIn(".unavailable(.noSupportedTransport", block)
        self.assertIn(".unavailable(.unauthenticated", block)

    def test_the_service_checks_the_session_identity_before_accepting(self) -> None:
        service = SERVICE.read_text(encoding="utf-8")
        self.assertIn("case .listed(let page) = listing", service)
        self.assertIn("case .ready(let sessionDevice) = await link.state", service)
        self.assertIn(".deviceRejected", service)
        self.assertIn("public func refresh(", service)
        self.assertIn("public struct DeviceListingRefresh", service)

    def test_one_refresh_is_one_device_query(self) -> None:
        service = SERVICE.read_text(encoding="utf-8")
        self.assertEqual(service.count("await link.installedApps()"), 1)


class EvidenceTests(unittest.TestCase):
    def setUp(self) -> None:
        self.evidence = EVIDENCE.read_text(encoding="utf-8")
        self.queue = QUEUE.read_text(encoding="utf-8")

    def test_page_evidence_requires_a_complete_listing(self) -> None:
        self.assertIn("public static func evidence(in page: DeviceListingPage)"
                      " -> [String: InstallEvidence]", self.evidence)
        self.assertIn("guard page.isComplete else { return [:] }", self.evidence)

    def test_a_report_from_a_page_requires_completeness(self) -> None:
        start = self.evidence.index("public static func report(\n        for bundleIdentifier: String, in page: DeviceListingPage")
        block = self.evidence[start:start + 320]
        self.assertIn("guard page.isComplete else { return InstallEvidence.none.report }",
                      block)

    def test_a_versionless_record_is_not_evidence(self) -> None:
        self.assertIn("guard !identifier.isEmpty, identifier.contains(\".\"), !version.isEmpty",
                      self.evidence)

    def test_the_queue_applies_only_accepted_complete_pages(self) -> None:
        start = self.queue.index("public func applyDeviceListing(")
        block = self.queue[start:start + 1_100]
        self.assertIn("listing.accepted(expectation: expectation, now: now)", block)
        self.assertIn("page.isComplete", block)
        self.assertIn("else { return [] }", block)

    def test_the_device_report_gate_lives_on_the_operation(self) -> None:
        lifecycle = OPERATION.read_text(encoding="utf-8")
        start = lifecycle.index("public func deviceReport(in page: DeviceListingPage)")
        block = lifecycle[start:start + 1_200]
        self.assertIn("guard page.isComplete else { return nil }", block)
        self.assertIn("DeviceInstallEvidence.evidence(in: page)[identifier]", block)
        self.assertIn("state.canTransition(to: .deviceReported)", block)
        self.assertIn("page.deviceUDID", block)
        # The queue routes every operation through that one gate.
        queue_start = self.queue.index("public func applyDeviceListing(")
        queue_block = self.queue[queue_start:queue_start + 1_100]
        self.assertIn("operation.deviceReport(in: page)", queue_block)
        self.assertNotIn("DeviceInstallEvidence.evidence(in: page)", queue_block)

    def test_the_queue_still_has_one_device_report_path(self) -> None:
        self.assertEqual(self.queue.count("recordDeviceReport("), 1)
        self.assertIn("operation.recordDeviceReport(", self.queue)


class SharedSnapshotTests(unittest.TestCase):
    def setUp(self) -> None:
        self.environment = ENVIRONMENT.read_text(encoding="utf-8")

    def test_one_refresh_feeds_both_stores(self) -> None:
        start = self.environment.index("func refreshDevicePresence(")
        block = self.environment[start:start + 1_400]
        self.assertEqual(block.count("deviceListingService.refresh("), 1)
        self.assertIn("libraryStore.applyDevicePresence(", block)
        self.assertIn("downloadStore.applyDeviceListing(", block)
        self.assertIn("refresh.listing", block)
        self.assertIn("refresh.outcome", block)
        self.assertIn("InstallTargetResolver.deviceUDID(", block)

    def test_the_library_reconciles_from_the_outcome(self) -> None:
        library = LIBRARY.read_text(encoding="utf-8")
        self.assertIn("func applyDevicePresence(", library)
        self.assertIn("guard case .applied(let page) = apply else { return apply }",
                      library)
        self.assertIn("func reconcile(page: DeviceListingPage) -> Int", library)
        self.assertNotIn("func reconcileInstalledApps(", library)

    def test_the_library_never_claims_presence_without_the_page(self) -> None:
        library = LIBRARY.read_text(encoding="utf-8")
        start = library.index("func reconcile(page: DeviceListingPage) -> Int")
        block = library[start:start + 2_600]
        self.assertIn("if page.isComplete {", block)
        self.assertIn("guard !isPresent else { continue }", block)
        self.assertNotIn("lastError = \"", block)

    def test_absence_clears_the_installed_status_without_an_error(self) -> None:
        library = LIBRARY.read_text(encoding="utf-8")
        start = library.index("if page.isComplete {", library.index("func reconcile(page:"))
        block = library[start:start + 900]
        self.assertIn("entries[index].installedVersionString = nil", block)
        self.assertIn("entries[index].status = entries[index].packageURL == nil ? .imported : .ready",
                      block)

    def test_presence_is_unknown_when_no_listing_was_taken(self) -> None:
        library = LIBRARY.read_text(encoding="utf-8")
        self.assertIn(
            "@Published private(set) var devicePresence: DevicePresenceSnapshot = .empty",
            library)
        self.assertIn("devicePresence.presence(", library)

    def test_listing_metadata_is_persisted_without_apps(self) -> None:
        library = LIBRARY.read_text(encoding="utf-8")
        self.assertIn('appendingPathComponent("device-listing.json")', library)
        self.assertIn("DeviceListingRecord(snapshot: devicePresence)", library)
        self.assertIn("record.restoredSnapshot", library)

    def test_the_download_store_uses_the_same_listing_type(self) -> None:
        store = DOWNLOAD_STORE.read_text(encoding="utf-8")
        self.assertIn("func applyDeviceListing(\n        _ listing: DeviceAppListing", store)
        self.assertNotIn("func applyDeviceListing(_ records: [DeviceAppRecord])", store)


class UIPresenceTests(unittest.TestCase):
    def setUp(self) -> None:
        self.view = PRESENCE_VIEW.read_text(encoding="utf-8")
        self.install = INSTALL_VIEW.read_text(encoding="utf-8")

    def test_the_section_is_on_the_existing_installation_screen(self) -> None:
        self.assertIn("DevicePresenceSection()", self.install)
        self.assertIn("InstallOperationSection()", self.install)

    def test_present_absent_unknown_are_all_shown(self) -> None:
        for word in ('"Present"', '"Absent"', '"Unknown"'):
            self.assertIn(f"return {word}", LISTING.read_text(encoding="utf-8"), word)
        self.assertIn("presence.title", self.view)
        self.assertIn("row.answer.detail", self.view)

    def test_a_historical_answer_is_shown_as_history(self) -> None:
        self.assertIn("row.answer.freshness", self.view)
        self.assertIn("freshness: DevicePresenceFreshness = .current", self.view)
        self.assertIn('"Last known"', LISTING.read_text(encoding="utf-8"))
        # The Library detail screen states the currency next to the presence.
        library_view = LIBRARY_VIEW.read_text(encoding="utf-8")
        self.assertIn('LabeledContent("Presence is"', library_view)
        self.assertIn("presenceAnswer.presence", library_view)

    def test_the_latest_refresh_status_is_shown(self) -> None:
        self.assertIn("libraryStore.deviceListingStatus()", self.view)
        self.assertIn("snapshot.refreshCurrencyLabel()", self.view)

    def test_unavailability_is_explained_and_never_called_absent(self) -> None:
        self.assertIn("reason.explanation", self.view)
        self.assertIn("reason.recovery", self.view)
        self.assertIn("never means the app is missing", self.view)

    def test_the_last_listing_time_and_device_are_shown(self) -> None:
        self.assertIn('"Last listing",', self.view)
        self.assertIn("snapshot.lastSuccessfulAt", self.view)
        self.assertIn('LabeledContent("Device"', self.view)
        self.assertIn("snapshot.deviceUDID", self.view)

    def test_the_refresh_uses_the_one_environment_entry_point(self) -> None:
        self.assertIn("environment.refreshDevicePresence()", self.view)
        self.assertNotIn("deviceListingService.refresh", self.view)

    def test_library_rows_show_presence(self) -> None:
        library_view = LIBRARY_VIEW.read_text(encoding="utf-8")
        self.assertIn("DevicePresencePill(", library_view)
        self.assertIn("presence: presenceAnswer.presence", library_view)
        self.assertIn('LabeledContent("On device"', library_view)
        self.assertIn("libraryStore.deviceListingHistory", library_view)

    def test_the_shell_is_unchanged(self) -> None:
        root = (REPO_ROOT / "KagiStore" / "App" / "Navigation" / "RootTabView.swift")
        text = root.read_text(encoding="utf-8")
        block = text[text.index("enum RootTab"):text.index("var title: String")]
        self.assertEqual(block.count("    case "), 5)


class GuardTests(unittest.TestCase):
    def test_digest_and_signing_gates_are_untouched(self) -> None:
        policy = (KIT / "Downloads" / "Admission" / "DownloadIntegrityPolicy.swift")
        self.assertIn("return .refused(.digestMissing)",
                      policy.read_text(encoding="utf-8"))
        signing = KIT / "Signing" / "Contracts" / "SigningConfiguration.swift"
        self.assertIn("allowFallback: Bool = false",
                      signing.read_text(encoding="utf-8"))

    def test_the_resolver_has_no_new_cases(self) -> None:
        resolver = (REPO_ROOT / "KagiStore" / "Features" / "AppManagement"
                    / "AppManagementStateResolver.swift").read_text(encoding="utf-8")
        for forbidden in ("deviceReported", "present(", "absent"):
            self.assertNotIn(forbidden, resolver)

    def test_the_new_tests_exist(self) -> None:
        devices = REPO_ROOT / "KagiStoreKit" / "Tests" / "Devices"
        for name, minimum in (
            ("DeviceAppListingTests.swift", 20),
            ("DeviceListingServiceTests.swift", 11),
            ("DevicePresenceCurrencyTests.swift", 20),
        ):
            source = (devices / name).read_text(encoding="utf-8")
            self.assertGreaterEqual(source.count("func test"), minimum, name)

    def test_no_tool_or_project_is_named_in_the_new_sources(self) -> None:
        for path in (LISTING, SERVICE, PRESENCE_VIEW, OPERATION,
                     REPO_ROOT / "KagiStoreKit" / "Tests" / "Devices"
                     / "DeviceAppListingTests.swift",
                     REPO_ROOT / "KagiStoreKit" / "Tests" / "Devices"
                     / "DevicePresenceCurrencyTests.swift",
                     REPO_ROOT / "KagiStoreKit" / "Tests" / "Devices"
                     / "DeviceListingServiceTests.swift"):
            text = path.read_text(encoding="utf-8").lower()
            for token in ("assistant", "model-generated", "ported from", "vendored"):
                self.assertNotIn(token, text, f"{path.name}: {token}")


if __name__ == "__main__":
    unittest.main()
