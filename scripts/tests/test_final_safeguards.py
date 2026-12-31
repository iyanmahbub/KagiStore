"""Contracts for the `.kagivault`, the connection wizard and the install guards.

Each of the three safeguards exists because a failure used to be discovered late:
a backup that was only half of the device, a connection that failed without
saying which hop failed, and an install that ran out of room, iOS version or App
IDs after signing had already started. The properties worth pinning are the ones
that keep those three from regressing — the seal before the write, the ordered
checks, and the two multipliers — so these are source-level assertions about what
the code refuses to do.
"""

from __future__ import annotations

import re
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]

VAULT = "KagiStoreKit/Sources/Backup/KagiVault/KagiVaultArchive.swift"
ENVELOPE = "KagiStoreKit/Sources/Backup/Encryption/BackupEnvelope.swift"
BACKUP_VIEW = "KagiStore/Features/Backup/BackupView.swift"
ENV = "KagiStore/App/Environment/AppEnvironment.swift"

CHECKLIST = "KagiStoreKit/Sources/Installation/Readiness/ConnectionHealthCheck.swift"
READINESS = "KagiStoreKit/Sources/Installation/Readiness/InstallReadiness.swift"
HEALER = "KagiStore/Features/Installation/Connection/ConnectionHealerModel.swift"
WIZARD = "KagiStore/Features/Installation/Connection/FixConnectionView.swift"
GUARD_VIEW = "KagiStore/Features/Library/InstallReadinessSection.swift"
SUMMARY_VIEW = "KagiStore/Features/Library/SigningPreparationSummaryView.swift"
INSTALLATION_VIEW = "KagiStore/Features/Installation/InstallationView.swift"
SETTINGS_VIEW = "KagiStore/Features/Settings/SettingsView.swift"

EN = "KagiStore/Resources/Localizations/en.lproj/Localizable.strings"
BN = "KagiStore/Resources/Localizations/bn.lproj/Localizable.strings"


def read(relative: str) -> str:
    return (REPO_ROOT / relative).read_text(encoding="utf-8")


def code_lines(source: str) -> list[str]:
    """Source lines with comments and doc comments removed."""
    return [
        line
        for line in source.splitlines()
        if not line.strip().startswith("//") and not line.strip().startswith("///")
    ]


class VaultTests(unittest.TestCase):
    def test_the_vault_reuses_the_one_envelope_implementation(self) -> None:
        vault = read(VAULT)
        envelope = read(ENVELOPE)
        # AES-256-GCM and PBKDF2 live in exactly one place; the vault must not
        # grow a second implementation of either.
        self.assertIn("AES.GCM.seal", envelope)
        self.assertIn("PBKDF2", envelope.upper())
        self.assertNotIn("AES.GCM", vault)
        self.assertIn("BackupEnvelope.seal", vault)
        self.assertIn("envelope.open(password:", vault)

    def test_the_container_is_versioned_and_identifiable(self) -> None:
        vault = read(VAULT)
        self.assertIn('public static let magic = "KAGIVAULT"', vault)
        self.assertIn("public static let currentVersion", vault)
        self.assertIn("case unsupportedVersion", vault)
        self.assertIn("public static func isVault(", vault)
        # A newer format must be refused by version, not misread as corruption.
        self.assertIn("container.version == currentVersion", vault)

    def test_the_payload_carries_what_the_zip_never_did(self) -> None:
        vault = read(VAULT)
        self.assertIn("public let backupBundle: Data", vault)
        self.assertIn("public let pairingRecords: [PairingEntry]", vault)
        self.assertIn("public let preferences: Preferences", vault)
        for field in ("visualTheme", "fontScale", "animationsEnabled", "userTintHex"):
            self.assertIn(field, vault)

    def test_a_wrong_passphrase_and_a_tampered_file_look_the_same(self) -> None:
        vault = read(VAULT)
        self.assertIn("case wrongPassword", vault)
        # One error for both, so a guess reveals nothing about the file.
        self.assertIn("throw VaultError.wrongPassword", vault)

    def test_the_view_seals_before_it_offers_a_document(self) -> None:
        view = read(BACKUP_VIEW)
        self.assertIn("KagiVaultArchive.seal(", view)
        self.assertIn("KagiVaultDocument(data: sealed)", view)
        # The document is only ever built from sealed bytes.
        self.assertNotIn("KagiVaultDocument(data: payload", view)
        self.assertIn(".fileExporter(", view)
        self.assertIn(".fileImporter(", view)
        self.assertIn("KagiVaultArchive.isVault(data)", view)

    def test_a_picked_file_is_routed_by_its_own_bytes(self) -> None:
        view = read(BACKUP_VIEW)
        # One picker, and the header decides the reader.
        self.assertEqual(view.count(".fileImporter("), 1)
        self.assertIn("if KagiVaultArchive.isVault(data) || importIntent == .vault", view)

    def test_opening_a_vault_from_files_lands_in_backup_and_restore(self) -> None:
        env = read(ENV)
        self.assertIn("pendingVaultBytes", env)
        self.assertIn("KagiVaultArchive.fileExtension", env)
        self.assertIn("pendingRoute = .settings", env)
        self.assertIn("importStatus = \"That file is not a KagiStore vault.\"", env)

    def test_the_view_reads_the_handed_over_bytes(self) -> None:
        view = read(BACKUP_VIEW)
        self.assertIn("environment.pendingVaultBytes", view)
        self.assertIn("showingVaultPrompt = true", view)


class ConnectionWizardTests(unittest.TestCase):
    def test_the_four_checks_run_in_the_order_that_explains_a_failure(self) -> None:
        source = read(CHECKLIST)
        order = [
            source.index("case network"),
            source.index("case pairing"),
            source.index("case tunnel"),
            source.index("case anisette"),
        ]
        self.assertEqual(order, sorted(order))
        self.assertIn("public var nextPending", source)
        self.assertIn("checks.first { !$0.verdict.isTerminal }?.kind", source)

    def test_a_running_check_is_not_terminal(self) -> None:
        source = read(CHECKLIST)
        self.assertIn("case .passed, .warning, .failed: return true", source)
        self.assertIn("case .waiting, .running: return false", source)

    def test_a_passing_check_never_keeps_its_remedy(self) -> None:
        source = read(CHECKLIST)
        self.assertIn("self.remedy = verdict.isFailure ? remedy : nil", source)

    def test_the_probes_measure_the_real_thing(self) -> None:
        source = read(HEALER)
        self.assertIn("NWPathMonitor", source)
        self.assertIn("127.0.0.1", source)
        self.assertIn("51820", source)
        probe = read("KagiStoreKit/Sources/OnDevice/Loopback/LoopbackTunnelProbe.swift")
        self.assertIn("loopback.status.isRunning", source)
        self.assertIn("LoopbackTunnelProbe.handshakeRoundTrips", source)
        self.assertIn("NWPathMonitor()", source)
        self.assertIn("NWConnection(", probe)
        # The pairing verdict comes from imported records, not a setting.
        self.assertIn("store.records.filter { !store.isUnusable($0) }", source)
        self.assertIn("provider.headers()", source)

    def test_the_latency_is_measured_and_reported_in_milliseconds(self) -> None:
        source = read(HEALER)
        self.assertIn("timeIntervalSince(started) * 1_000", source)
        self.assertIn("milliseconds", source)
        self.assertIn("AnisetteLatencyRanking.fastest", source)
        self.assertIn("settingsStore.anisetteServerURL = best.serverURL", source)

    def test_a_tie_never_switches_the_configured_server(self) -> None:
        source = read(CHECKLIST)
        self.assertIn("if left.serverURL == current { return true }", source)
        self.assertIn("public static func shouldSwitch", source)

    def test_the_wizard_offers_one_action_per_failure(self) -> None:
        view = read(WIZARD)
        self.assertIn("await loopback.setEnabled(true)", view)
        self.assertIn("showingPairingImporter = true", view)
        self.assertIn("showingAnisetteSheet = true", view)
        self.assertIn("func perform(remedy: String, for kind: ConnectionCheck.Kind)", view)

    def test_both_entry_points_use_the_same_row(self) -> None:
        self.assertIn("FixConnectionEntryRow()", read(SETTINGS_VIEW))
        self.assertIn("FixConnectionEntryRow()", read(INSTALLATION_VIEW))
        self.assertIn("struct FixConnectionEntryRow", read(WIZARD))


class InstallGuardTests(unittest.TestCase):
    def test_storage_needs_two_and_a_half_times_the_package(self) -> None:
        source = read(READINESS)
        self.assertIn("public static let headroomMultiplier = 2.5", source)
        self.assertIn("* headroomMultiplier", source)
        # Round up: a shortfall of one byte is still a shortfall.
        self.assertIn("rounded(.up)", source)

    def test_the_free_space_is_the_number_ios_itself_uses(self) -> None:
        view = read(GUARD_VIEW)
        self.assertIn("volumeAvailableCapacityForImportantUsageKey", view)
        self.assertIn("volumeAvailableCapacityForImportantUsage", view)

    def test_the_os_floor_is_compared_with_the_running_system(self) -> None:
        view = read(GUARD_VIEW)
        self.assertIn("ProcessInfo.processInfo.operatingSystemVersion", view)
        self.assertIn("InstallReadiness.osVerdict(", view)
        source = read(READINESS)
        self.assertIn("case tooNew(packageMinimum: String, deviceVersion: String)", source)
        # A package that declares nothing is not "incompatible".
        self.assertIn("case undeclared", source)

    def test_patch_minimum_os_writes_the_option_the_pipeline_reads(self) -> None:
        view = read(GUARD_VIEW)
        self.assertIn("options.minimumOS = patched", view)
        self.assertIn("packageOptionsStore.options = options", view)
        self.assertIn("InstallReadiness.patchedMinimumOS(deviceVersion:", view)

    def test_dropping_extensions_sets_the_editor_flag(self) -> None:
        view = read(GUARD_VIEW)
        self.assertIn("options.removePlugins = true", view)
        # Only offered when it would help.
        self.assertIn("slotPlan.fitsWithoutExtensions", view)

    def test_slots_come_from_the_existing_weekly_ledger(self) -> None:
        source = read(READINESS)
        self.assertIn("public struct WeeklyAppIDPlan", source)
        self.assertIn("AppleIDAppIDUsageLedger.Status", source)
        self.assertIn("Uses \\(required) of \\(remaining) remaining App IDs.", source)
        self.assertIn("weeklyLimit", source)
        # The screen fills the numbers from the app's own slot tracker, once.
        view = read(GUARD_VIEW)
        self.assertIn("AppIDSlotTracker.shared", view)
        self.assertIn("tracker.ingest(bundleIdentifiers:", view)

    def test_the_guard_is_on_the_screen_that_precedes_signing(self) -> None:
        summary = read(SUMMARY_VIEW)
        self.assertIn("InstallReadinessSection(report: report)", summary)
        placement_report = summary.index("if let report {")
        placement_guard = summary.index("InstallReadinessSection(report: report)")
        placement_main = summary.index("mainAppSection(report)")
        self.assertLess(placement_report, placement_guard)
        self.assertLess(placement_guard, placement_main)


class LocalizationTests(unittest.TestCase):
    NEW_KEYS = (
        "Export .kagivault",
        "Import .kagivault…",
        "Restore this vault?",
        "Pairing records",
        "Fix My Connection",
        "Checks",
        "Loopback tunnel",
        "Anisette server",
        "Start the loopback responder.",
        "Choose an Anisette server.",
        "Before install",
        "Minimum iOS",
        "Apple ID slots",
        "Patch MinimumOSVersion",
        "Drop Extensions (Save App IDs)",
    )

    def test_every_new_string_exists_in_both_languages(self) -> None:
        english = read(EN)
        bengali = read(BN)
        for key in self.NEW_KEYS:
            with self.subTest(key=key):
                self.assertIn(f'"{key}" = ', english)
                self.assertIn(f'"{key}" = ', bengali)

    def test_the_bengali_entries_are_actually_translated(self) -> None:
        bengali = read(BN)
        for key in ("Export .kagivault", "Patch MinimumOSVersion", "Storage"):
            match = re.search(rf'^"{re.escape(key)}" = "(.+)";$', bengali, re.M)
            self.assertIsNotNone(match, key)
            self.assertNotEqual(match.group(1), key, f"{key} is untranslated")

    def test_the_key_sets_still_match(self) -> None:
        def keys(source: str) -> set[str]:
            return set(re.findall(r'^"((?:[^"\\]|\\.)*)"\s*=', source, re.M))

        self.assertEqual(keys(read(EN)), keys(read(BN)))


class CleanRoomTests(unittest.TestCase):
    NEW_FILES = (VAULT, CHECKLIST, READINESS, HEALER, WIZARD, GUARD_VIEW)

    def test_no_external_project_or_author_names_reach_the_source(self) -> None:
        forbidden = (
            "sideloadly", "altstore", "sidestore", "esosign", "gbox",
            "claude", "anthropic", "chatgpt", "copilot", "openai",
        )
        for relative in self.NEW_FILES:
            lowered = read(relative).lower()
            for token in forbidden:
                with self.subTest(file=relative, token=token):
                    self.assertNotIn(token, lowered)

    def test_secrets_are_never_logged(self) -> None:
        for relative in (VAULT, HEALER, GUARD_VIEW, WIZARD):
            lowered = read(relative).lower()
            for token in ("print(", "nslog(", "os_log(", "logger."):
                with self.subTest(file=relative, token=token):
                    self.assertNotIn(token, lowered)


if __name__ == "__main__":
    unittest.main()
