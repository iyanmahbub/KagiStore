"""The capabilities added from the fourteen reference repositories, pinned.

The work these tests describe is a port plus a clean-room implementation, never a
copy: the assertions name the behaviour and the guard that makes it safe, so a
later refactor that quietly drops one fails here instead of shipping.

Copyright © 2026 KagiStore. All rights reserved.
"""

from __future__ import annotations

import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]


def read(relative: str) -> str:
    return (REPO_ROOT / relative).read_text(encoding="utf-8")


class TweakRecoveryTests(unittest.TestCase):
    """Recovering the payloads a package already carries."""

    def test_the_scan_walks_the_app_and_lists_only_injectable_kinds(self):
        recovery = read("KagiStoreKit/Sources/Tweaks/Extraction/TweakRecovery.swift")
        for kind in (".dylib", ".deb", ".framework", ".bundle", ".appex"):
            self.assertIn(kind, recovery)
        self.assertIn("TweakPackage.Kind.inferred(fromFileName:", recovery)
        self.assertIn("public static let maximumPayloads = 200", recovery)
        self.assertIn("public static let maximumPayloadBytes = 64 * 1_024 * 1_024", recovery)

    def test_symlinks_and_traversing_paths_are_refused(self):
        recovery = read("KagiStoreKit/Sources/Tweaks/Extraction/TweakRecovery.swift")
        self.assertIn(".isSymbolicLinkKey", recovery)
        self.assertIn("if values?.isSymbolicLink == true { continue }", recovery)
        self.assertIn("ArchivePathGuard.isSafe(relative)", recovery)
        self.assertIn("case unsafePath(String)", recovery)

    def test_only_dylib_deb_and_framework_can_be_reinjected(self):
        recovery = read("KagiStoreKit/Sources/Tweaks/Extraction/TweakRecovery.swift")
        self.assertIn("case .dylib, .deb, .framework: true", recovery)
        self.assertIn("case .bundle, .appex: false", recovery)

    def test_the_sheet_cleans_up_its_extraction(self):
        sheet = read("KagiStore/Features/Tweaks/TweakRecoverySheet.swift")
        self.assertIn("try? FileManager.default.removeItem(at: scan.packageRoot)", sheet)
        self.assertIn(".onDisappear {", sheet)
        self.assertIn("Task.detached(priority: .userInitiated)", sheet)
        self.assertIn("packageOptionsStore.addPersistentInjection(copied)", sheet)
        self.assertIn(".kagiEnvironment()", read("KagiStore/Features/Tweaks/TweaksView.swift"))
        self.assertIn("TweakRecoverySheet()", read("KagiStore/Features/Tweaks/TweaksView.swift"))


class AppNoteTests(unittest.TestCase):
    """A private note per app, stored on the device only."""

    def test_the_store_is_an_actor_with_a_bounded_note(self):
        store = read("KagiStoreKit/Sources/Apps/Notes/AppNoteStore.swift")
        self.assertIn("public actor AppNoteStore", store)
        self.assertIn("public static let maximumLength = 2_000", store)
        self.assertIn("trimmingCharacters(in: .whitespacesAndNewlines)", store)
        self.assertIn("current.removeValue(forKey: bundleIdentifier)", store)
        self.assertIn("[.atomic, .completeFileProtection]", store)

    def test_the_library_row_offers_the_note_and_shows_it(self):
        view = read("KagiStore/Features/Library/LibraryView.swift")
        self.assertIn('Label(note.isEmpty ? "Add a Note…" : "Edit Note…", systemImage: "note.text")', view)
        self.assertIn("Has a private note", view)
        self.assertIn("noteTarget = AppNoteTarget(", view)
        self.assertIn("appNotes = await appNoteStore.allNotes()", view)
        sheet = read("KagiStore/Features/Library/AppNoteSheet.swift")
        self.assertIn("struct AppNoteSheet: View", sheet)
        self.assertIn("Button(\"Delete Note\", role: .destructive)", sheet)


class AppDataRulesTests(unittest.TestCase):
    """What an app-data archive may hold, and what it must never hold."""

    def test_the_skipped_folders_and_access_roots_are_the_rules(self):
        rules = read("KagiStoreKit/Sources/Backup/AppData/AppDataBackupRules.swift")
        self.assertIn('public static let alwaysSkipped: [String] = ["Library/Caches", "Library/SplashBoard"]', rules)
        self.assertIn('case .full: ["Documents", "Library"]', rules)
        self.assertIn('case .documents: ["Documents"]', rules)
        self.assertIn('case .full: "get-task-allow"', rules)
        self.assertIn('case .documents: "UIFileSharingEnabled"', rules)

    def test_paths_are_normalised_before_anything_is_included(self):
        rules = read("KagiStoreKit/Sources/Backup/AppData/AppDataBackupRules.swift")
        self.assertIn("piece != \".\", piece != \"..\"", rules)
        self.assertIn("trimmed.hasPrefix(\"/\")", rules)
        self.assertIn("CharacterSet.controlCharacters", rules)
        self.assertIn("public static func parents(of path: String) -> [String]", rules)

    def test_the_archive_name_keeps_the_timestamp_and_sanitises_the_app_name(self):
        rules = read("KagiStoreKit/Sources/Backup/AppData/AppDataBackupRules.swift")
        self.assertIn('formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"', rules)
        self.assertIn('Locale(identifier: "en_US_POSIX")', rules)
        self.assertIn("public static let namePrefixLimit = 60", rules)
        self.assertIn('return clipped.isEmpty ? "App" : clipped', rules)

    def test_the_manager_refuses_unsafe_and_empty_manifests(self):
        manager = read("KagiStoreKit/Sources/Backup/AppData/AppDataArchiveManager.swift")
        self.assertIn("case pathsOutsideBackupRoots(String)", manager)
        self.assertIn("case nothingToArchive(String)", manager)
        self.assertIn("AppDataBackupRules.partition(", manager)
        self.assertIn("public let includedPaths: [String]", manager)
        self.assertIn("public let access: AppDataAccess?", manager)

    def test_the_self_test_runs_the_rules_on_the_device(self):
        suite = read("KagiStore/Features/Settings/Diagnostics/SelfTestSuite.swift")
        self.assertIn('SelfTestCheck(id: "appDataRules", name: "App-data backup rules")', suite)
        self.assertIn("AppDataBackupRules.partition(manifest, access: .full)", suite)
        self.assertIn("appDataRules, transferRouter", suite)

    def test_the_kit_tests_cover_the_rules(self):
        rules_tests = read("KagiStoreKit/Tests/Backup/AppDataBackupRulesTests.swift")
        for name in (
            "testNormaliseRejectsEscapesAndAcceptsCleanPaths",
            "testPartitionReportsIncludedSkippedAndRejected",
            "testManagerRefusesAnArchiveThatNamesAnUnsafePath",
            "testManagerRefusesAnArchiveThatWouldHoldOnlyCaches",
        ):
            self.assertIn(name, rules_tests)
        for name in (
            "testPayloadsAreSortedByKindThenName",
            "testSymlinksAreSkipped",
            "testCopyUniquifiesTheDestination",
        ):
            self.assertIn(name, read("KagiStoreKit/Tests/Tweaks/TweakRecoveryTests.swift"))
        for name in (
            "testSavingAndReadingANote",
            "testAnEmptyNoteIsADeletion",
            "testPruneDropsNotesForUninstalledApps",
        ):
            self.assertIn(name, read("KagiStoreKit/Tests/Apps/AppNoteStoreTests.swift"))


if __name__ == "__main__":
    unittest.main()
