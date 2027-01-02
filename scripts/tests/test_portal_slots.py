"""Executable mirror of the Developer Portal slot arithmetic.

Ten App IDs per rolling seven days is the rule a free account lives under, and
getting the countdown wrong is worse than showing none — so the arithmetic is
restated here and checked, then the Swift source is pinned to the same shapes.
"""

from __future__ import annotations

import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent.parent
KIT = REPO_ROOT / "KagiStoreKit" / "Sources"
PORTAL = KIT / "OnDevice" / "Portal" / "DeveloperPortalService.swift"
ASC_API = KIT / "Accounts" / "DeveloperPortal" / "AppStoreConnectAPI.swift"
SWIFT_TESTS = REPO_ROOT / "KagiStoreKit" / "Tests" / "OnDevice" / "OnDeviceBatch1Tests.swift"

DAY = 86_400.0
CAPACITY = 10
LIFETIME = 7 * DAY
NOW = 1_800_000_000.0


def record(ledger: dict[str, float], identifier: str, at: float) -> None:
    key = identifier.lower()
    if key in ledger:
        ledger[key] = min(ledger[key], at)
    else:
        ledger[key] = at


def evaluate(app_ids: list[str], ledger: dict[str, float], now: float = NOW) -> dict:
    listed = {identifier.lower() for identifier in app_ids}
    occupied = []
    for identifier, created in ledger.items():
        if identifier not in listed:
            continue
        expires = created + LIFETIME
        if expires <= now:
            continue
        occupied.append((identifier, created, expires))
    occupied.sort(key=lambda item: (item[2], item[0]))
    recorded = {item[0] for item in occupied}
    unrecorded = sorted(identifier for identifier in app_ids if identifier.lower() not in recorded)
    return {
        "capacity": CAPACITY,
        "occupied": occupied,
        "free": max(0, CAPACITY - len(occupied)),
        "earliest": occupied[0][2] if occupied else None,
        "unrecorded": unrecorded,
    }


def is_app_group_identifier(text: str) -> bool:
    normalized = text.strip().lower()
    if not normalized.startswith("group."):
        return False
    body = normalized[len("group.") :]
    parts = body.split(".")
    if len(parts) < 2:
        return False
    for part in parts:
        if not part or not part[0].isalnum():
            return False
        if not all(c.isalnum() or c in "-" for c in part):
            return False
    return True


class SlotTests(unittest.TestCase):
    def test_a_fresh_account_has_every_slot_and_reports_the_gap(self) -> None:
        report = evaluate(["com.example.one"], {})
        self.assertEqual(report["free"], 10)
        self.assertIsNone(report["earliest"])
        self.assertEqual(report["unrecorded"], ["com.example.one"])

    def test_a_slot_is_released_seven_days_later(self) -> None:
        ledger: dict[str, float] = {}
        record(ledger, "com.example.old", NOW - 7 * DAY)
        record(ledger, "com.example.new", NOW - DAY)
        report = evaluate(["com.example.old", "com.example.new"], ledger)
        self.assertEqual([item[0] for item in report["occupied"]], ["com.example.new"])
        self.assertEqual(report["free"], 9)
        self.assertAlmostEqual(report["earliest"], NOW + 6 * DAY)

    def test_ten_taken_slots_leave_none_and_the_oldest_frees_first(self) -> None:
        ledger: dict[str, float] = {}
        app_ids = []
        for index in range(10):
            identifier = f"com.example.{index}"
            record(ledger, identifier, NOW - index * 3_600)
            app_ids.append(identifier)
        report = evaluate(app_ids, ledger)
        self.assertEqual(report["free"], 0)
        self.assertAlmostEqual(report["earliest"], NOW + 7 * DAY - 9 * 3_600)

    def test_a_deleted_app_id_releases_its_slot_early(self) -> None:
        ledger: dict[str, float] = {}
        record(ledger, "com.example.deleted", NOW - DAY)
        report = evaluate(["com.example.kept"], ledger)
        self.assertEqual(report["free"], 10)
        self.assertEqual(report["unrecorded"], ["com.example.kept"])

    def test_recording_twice_keeps_the_earliest_date(self) -> None:
        ledger: dict[str, float] = {}
        record(ledger, "com.example.one", NOW)
        record(ledger, "com.example.one", NOW - 2 * DAY)
        self.assertEqual(ledger["com.example.one"], NOW - 2 * DAY)

    def test_group_identifiers_are_reverse_dns_under_group(self) -> None:
        self.assertTrue(is_app_group_identifier("group.com.example.shared"))
        self.assertTrue(is_app_group_identifier(" GROUP.com.example.shared "))
        self.assertFalse(is_app_group_identifier("com.example.shared"))
        self.assertFalse(is_app_group_identifier("group."))
        self.assertFalse(is_app_group_identifier("group..shared"))


class SwiftContractTests(unittest.TestCase):
    def setUp(self) -> None:
        self.source = PORTAL.read_text(encoding="utf-8")

    def test_the_constants_are_the_ones_mirrored_here(self) -> None:
        self.assertIn("public static let freeSlotLimit = 10", self.source)
        self.assertIn(
            "public static let freeSlotLifetime: TimeInterval = 7 * 24 * 60 * 60", self.source)

    def test_a_creation_checks_the_slot_before_asking_apple(self) -> None:
        create = self.source[self.source.index("public func createAppID("):]
        create = create[: create.index("public func deleteAppID(")]
        slot_check = create.index("let report = try await slotReport(at: now)")
        api_call = create.index("api.registerBundleIdentifier(")
        self.assertLess(slot_check, api_call)
        self.assertIn("throw Failure.noFreeSlot(earliestRelease: report.earliestRelease)", create)
        self.assertIn("ledger.record(appID, at: now)", create)

    def test_a_deletion_releases_the_ledger_entry(self) -> None:
        delete = self.source[self.source.index("public func deleteAppID("):]
        delete = delete[: delete.index("public func devices(")]
        self.assertIn("api.deleteBundleIdentifier(resourceID: appID.resourceID)", delete)
        self.assertIn("ledger.forget(identifier: appID.identifier)", delete)

    def test_app_groups_are_refused_with_the_reason_apple_gives(self) -> None:
        self.assertIn("case requiresDeveloperPortalSession", self.source)
        self.assertIn("return (.requiresDeveloperPortalSession, operations)", self.source)
        flat = " ".join(self.source.split())
        self.assertIn("The API key alone cannot create group identifiers.", flat)
        self.assertIn("public func appGroupOperations(", self.source)

    def test_a_profile_export_is_parsed_before_it_is_named(self) -> None:
        self.assertIn("let profile = try ProvisioningProfile.parse(data)", self.source)
        self.assertIn('.mobileprovision"', self.source)
        self.assertIn('replacingOccurrences(of: "/", with: "-")', self.source)

    def test_the_api_gained_only_what_apple_documents(self) -> None:
        api = ASC_API.read_text(encoding="utf-8")
        self.assertIn("public func bundleIdentifiers(limit: Int = 200) async throws", api)
        self.assertIn('path: "/v1/bundleIds/\\(resourceID)", query: [], method: "DELETE")', api)
        self.assertIn("public func deleteBundleIdentifier(resourceID: String) async throws", api)

    def test_the_swift_suite_covers_the_same_rules(self) -> None:
        tests = SWIFT_TESTS.read_text(encoding="utf-8")
        self.assertIn("testASlotIsReleasedSevenDaysAfterItWasTaken", tests)
        self.assertIn("testTenTakenSlotsRefuseTheNextCreationWithADate", tests)
        self.assertIn("testARegistrationThePortalNoLongerListsDoesNotConsumeASlot", tests)
        self.assertIn("testAppGroupIdentifiersAreValidated", tests)


if __name__ == "__main__":
    unittest.main()
