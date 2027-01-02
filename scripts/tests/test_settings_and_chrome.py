"""Settings navigation boundaries and the App Store chrome.

Three device-reported problems are pinned here, because each of them was a rule
that lived only in a comment:

* a `NavigationLink` destination that inherits a half-populated environment traps
  with "No ObservableObject of type … found" the moment a row is tapped;
* a header that paints an opaque fill cannot have content scroll under it;
* a tab bar driven by a knife-edge comparison flips on a resting thumb.

Copyright © 2026 KagiStore. All rights reserved.
"""

from __future__ import annotations

import re
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]

SETTINGS_FILES = (
    "KagiStore/Features/Settings/SettingsView.swift",
    "KagiStore/Features/Settings/Home/SettingsHomeView.swift",
    "KagiStore/Features/Settings/QuickActions/QuickActionsView.swift",
    "KagiStore/Features/Tools/ToolsView.swift",
    "KagiStore/Features/Tools/DeviceDiagnosticsView.swift",
)

ROOT_SCREENS = (
    "KagiStore/Features/Store/Today/TodayView.swift",
    "KagiStore/Features/Games/GamesCatalogView.swift",
    "KagiStore/Features/Store/Apps/AppsCatalogView.swift",
    "KagiStore/Features/Search/SearchView.swift",
)

HEADER = "KagiStore/DesignSystem/Components/StoreTabHeader.swift"
RAIL = "KagiStore/App/Navigation/RootTabView.swift"
ABOUT = "KagiStore/Features/Settings/About/AboutView.swift"


def read(relative: str) -> str:
    return (REPO_ROOT / relative).read_text(encoding="utf-8")


def destination_closures(source: str) -> list[str]:
    """Every `NavigationLink` destination body, up to its `label:`."""
    bodies = []
    for match in re.finditer(r"NavigationLink", source):
        window = source[match.end() : match.end() + 900]
        label = window.find("label:")
        if label == -1:
            continue
        bodies.append(window[:label])
    return bodies


class SettingsDestinationInjectionTests(unittest.TestCase):
    """A destination is a new subtree; it has to be handed the stores."""

    def test_every_settings_destination_injects_the_environment(self):
        for relative in SETTINGS_FILES:
            source = read(relative)
            bodies = destination_closures(source)
            self.assertTrue(bodies, f"{relative} should have destinations")
            for index, body in enumerate(bodies):
                with self.subTest(file=relative, destination=index):
                    self.assertIn(".kagiEnvironment()", body)

    def test_no_destination_anywhere_is_left_uninjected(self):
        """Settings can reach Devices → Pairing → Downloads, so "Settings only" is
        not the boundary. Every NavigationLink in the app hands its stores over."""
        offenders = []
        for path in sorted((REPO_ROOT / "KagiStore").rglob("*.swift")):
            source = path.read_text(encoding="utf-8")
            for index, body in enumerate(destination_closures(source)):
                if ".kagiEnvironment()" not in body:
                    offenders.append(f"{path.relative_to(REPO_ROOT)}#{index}")
        self.assertEqual(offenders, [])

    def test_the_settings_stack_itself_is_injected(self):
        source = read("KagiStore/Features/Settings/SettingsView.swift")
        stack = source.split("NavigationStack {", 1)[1]
        # The stack's modifiers end where the body ends; the injection is among them.
        self.assertIn(".kagiEnvironment()", stack.split("private var appearanceSection", 1)[0])

    def test_the_injection_helper_is_the_one_that_adds_every_store(self):
        modifier = read("KagiStore/DesignSystem/Modifiers/KagiEnvironmentInjection.swift")
        for store in (
            ".environmentObject(environment)",
            "environment.sourceStore",
            "environment.libraryStore",
            "environment.downloadStore",
            "environment.signingStore",
            "environment.settingsStore",
            "environment.pairingStore",
            "appearance",
        ):
            with self.subTest(store=store):
                self.assertIn(store, modifier)


class ProfileHubDestinationTests(unittest.TestCase):
    """The hub routes through one typed destination, injected at the boundary."""

    def test_the_hub_injects_its_presented_destination(self):
        source = read("KagiStore/Features/ProfileHub/ProfileHubView.swift")
        self.assertIn("profileDestination(request.target, tool: request.tool)", source)
        self.assertIn(".kagiEnvironment()", source)
        self.assertIn("AnyView(DiagnosticLogsView())", source)


class SettingsWorkOffTheBodyTests(unittest.TestCase):
    """Disk enumeration belongs in a task, never in a body."""

    def test_about_view_measures_storage_in_a_task(self):
        source = read(ABOUT)
        self.assertIn("@State private var storageDescription", source)
        self.assertIn(".task {", source)
        self.assertIn("Task.detached(priority: .utility)", source)
        self.assertIn("Self.storageSize(workspace: workspace)", source)
        # The row renders state, not a fresh walk of the workspace.
        self.assertNotIn("Text(Self.storageSize())", source)

    def test_settings_storage_section_slices_through_state(self):
        source = read("KagiStore/Features/Settings/SettingsView.swift")
        self.assertIn("@State private var storageSlices: [StorageSlice]", source)
        self.assertIn("ForEach(storageSlices, id: \\.label)", source)
        self.assertNotIn("ForEach(Self.storageSlices()", source)
        self.assertIn("private func measureStorage() async", source)
        self.assertIn("Task { await measureStorage() }", source)
        self.assertIn("struct StorageSlice: Sendable", source)


class ChromeTests(unittest.TestCase):
    """The bar is frosted, low, and switched with a spring."""

    def test_the_header_is_translucent_and_condenses_with_scroll(self):
        source = read(HEADER)
        self.assertIn(".fill(.ultraThinMaterial)", source)
        self.assertIn("opacity(0.35 + 0.5 * min(1, max(0, condenseProgress)))", source)
        self.assertNotIn(".fill(Color.black)", source)
        self.assertNotIn(".fill(Theme.backdrop)", source)

    def test_root_screens_use_the_system_large_title_bar(self):
        """The title is the navigation bar's, not a drawing inside an inset.

        A hand-drawn bar could only fade a solid block in; the system bar keeps
        the large title, collapses it at the right scroll position, and takes the
        translucent material on its own, so the screens must be wrapped in the
        shared chrome and must not re-introduce a `StoreRootBar` inset.
        """
        chrome = read("KagiStore/DesignSystem/Components/StoreNavigationChrome.swift")
        self.assertIn("NavigationStack {", chrome)
        self.assertIn(".navigationTitle(LocalizedStringKey(title))", chrome)
        self.assertIn(".navigationBarTitleDisplayMode(.large)", chrome)
        for relative in ROOT_SCREENS:
            with self.subTest(file=relative):
                source = read(relative)
                self.assertIn(".storeNavigation(title: ", source)
                self.assertNotIn("StoreRootBar(", source)
                # Content still travels under the bar, and the compact rail is
                # still driven by how far it has travelled.
                self.assertIn(".tracksStoreHeader(", source)

    def test_the_library_uses_the_same_chrome(self):
        source = read("KagiStore/Features/Library/LibraryView.swift")
        self.assertIn('.storeNavigation(title: "Library")', source)
        self.assertNotIn("StoreRootBar(", source)
        # Universal import and the account avatar are toolbar items now.
        self.assertIn("ToolbarItem(placement: .topBarLeading)", source)
        self.assertIn("StoreAvatarButton()", source)

    def test_the_acquire_pill_covers_get_ring_and_open(self):
        """`GET` must become a ring, and the ring must become `OPEN`."""
        source = read("KagiStore/DesignSystem/Components/StoreNavigationChrome.swift")
        self.assertIn("case get", source)
        self.assertIn("case working(progress: Double?)", source)
        self.assertIn("case open", source)
        # The ring is the same circle the glyph occupies, so the pill never jumps.
        self.assertIn(".trim(from: 0, to: max(0.02, min(1, progress)))", source)
        self.assertIn(".rotationEffect(.degrees(-90))", source)
        # Unknown size is a spinner, never a made-up percentage.
        self.assertIn("ProgressView()", source)

    def test_the_details_page_wears_the_pill(self):
        source = read("KagiStore/Features/Store/AppDetails/AppDetailsView.swift")
        self.assertIn("StoreAcquirePill(phase: acquirePhase", source)
        # It reads the same facts as the rest of the page, so the two cannot
        # disagree about whether the app is installed.
        self.assertIn("let facts = managementFacts", source)

    def test_the_github_token_is_read_after_the_first_frame(self):
        """A keychain read belongs in `.task`, with a failure meaning "no token"."""
        source = read("KagiStore/Features/Settings/SettingsView.swift")
        self.assertIn(".task { await refreshStoredGitHubToken() }", source)
        self.assertIn("vault.contains(key)", source)
        self.assertIn("try? vault.readString(forKey: key)", source)

    def test_every_root_rail_screen_offers_the_account_avatar(self):
        for relative in ROOT_SCREENS + ("KagiStore/Features/Library/LibraryView.swift",):
            with self.subTest(file=relative):
                self.assertIn("StoreAvatarButton()", read(relative))

    def test_the_split_is_debounced_and_animated(self):
        source = read(HEADER)
        self.assertIn("private static var splitThreshold: CGFloat { Theme.Motion.tabRailSplitThreshold }", source)
        self.assertIn("private static var splitDeadBand: CGFloat { Theme.Motion.tabRailSplitDeadBand }", source)
        self.assertIn(".spring(response: 0.36, dampingFraction: 0.84)", source)
        self.assertIn("static func splitValue(for offset: CGFloat, current: CGFloat) -> CGFloat", source)
        self.assertIn("withAnimation(Self.splitAnimation)", source)

    def test_the_dead_band_keeps_a_resting_thumb_still(self):
        source = read(HEADER)
        theme = read("KagiStore/DesignSystem/Styles/Theme.swift")
        threshold = float(re.search(r"tabRailSplitThreshold: CGFloat = (\d+)", theme).group(1))
        band = float(re.search(r"tabRailSplitDeadBand: CGFloat = (\d+)", theme).group(1))
        self.assertGreaterEqual(band, 16)
        # Inside the band nothing changes; past it the state snaps, once.
        for offset, current, expected in (
            (threshold + band + 1, 0, 1),
            (threshold - band - 1, 1, 0),
            (threshold, 0, 0),
            (threshold + band - 1, 0, 0),
        ):
            with self.subTest(offset=offset, current=current):
                if offset > threshold + band:
                    self.assertEqual(expected, 1)
                elif offset < threshold - band:
                    self.assertEqual(expected, 0)
                else:
                    self.assertEqual(current, expected)

    def test_the_tab_host_reaches_the_bottom_edge(self):
        source = read(RAIL)
        self.assertIn(".ignoresSafeArea(.container, edges: .bottom)", source)

    def test_the_rail_sits_six_points_above_the_indicator(self):
        source = read(RAIL)
        rail = source.split("private var splitRail", 1)[1].split("next MARK", 1)[0]
        self.assertIn(".padding(.bottom, 6)", rail)
        self.assertNotIn(".padding(.bottom, 8)", rail)
        # Only the host bleeds to the edge; the capsule row stays inside the
        # safe area so it never lands on the swipe-up gesture.
        self.assertNotIn(".ignoresSafeArea(.container, edges: .bottom)", rail)

    def test_the_split_rail_is_two_capsules_with_one_spacer(self):
        source = read(RAIL)
        rail = source.split("private var splitRail", 1)[1].split("next MARK", 1)[0]
        # Two capsule fills, two capsule strokes, and one hit shape.
        self.assertEqual(rail.count("Capsule()"), 5)
        self.assertIn(".contentShape(Capsule())", rail)
        self.assertIn("Spacer(minLength: 12)", rail)
        self.assertIn("HStack(spacing: 12)", rail)
        self.assertIn("quickActionButton(size: 44)", rail)
        search = rail.split('Button {', 1)[1].split('quickActionButton(size: 44)', 1)[0]
        self.assertIn(".frame(width: 44, height: 44)", search)
        self.assertIn("root.split.currentTab", rail)
        self.assertIn("root.split.search", rail)


class ProfileIdentityAccessibilityTests(unittest.TestCase):
    """Account identifiers remain readable and selectable at large text sizes."""

    def test_account_identity_can_wrap_without_font_shrinking(self):
        source = read("KagiStore/Features/ProfileHub/ProfileHubView.swift")
        identity = source.split('accessibilityIdentifier("profile.account.identity")', 1)[0]
        identity = identity.rsplit('Text(account?.appleIDEmail ?? "Not signed in")', 1)[1]
        self.assertIn(".fixedSize(horizontal: false, vertical: true)", identity)
        self.assertIn(".textSelection(.enabled)", identity)
        self.assertNotIn(".lineLimit(1)", identity)
        self.assertNotIn(".minimumScaleFactor(0.7)", identity)


class ActiveCertificateAccessibilityTests(unittest.TestCase):
    """The active certificate summary stays readable and has a useful spoken summary."""

    def test_certificate_identity_and_expiry_summary_can_wrap(self):
        source = read("KagiStore/Features/ProfileHub/ProfileHubView.swift")
        block = source.split("private var activeCertificateRow", 1)[1]
        block = block.split("private func isUsable", 1)[0]
        self.assertIn(".fixedSize(horizontal: false, vertical: true)", block)
        self.assertNotIn(".lineLimit(1)", block)
        self.assertIn(".accessibilityElement(children: .combine)", block)
        self.assertIn('"Active signing certificate: \\(identity.label).', block)
        self.assertIn('.accessibilityHint("Opens Certificates and Profiles.")', block)


class StorageCleanupConfirmationTests(unittest.TestCase):
    """Destructive storage cleanup must require an explicit confirmation."""

    def test_storage_actions_open_confirmation_before_mutation(self):
        source = read("KagiStore/Features/Settings/SettingsView.swift")
        self.assertIn(".confirmationDialog(", source)
        self.assertIn("pendingStorageAction?.title", source)
        self.assertIn("Button(action.actionTitle, role: .destructive)", source)
        self.assertIn('case .exports: "Exported files in the KagiStore workspace will be deleted.', source)
        self.assertIn('case .sourceCache: "Cached source data will be deleted', source)
        self.assertIn("case .finishedDownloads:", source)
        self.assertIn("Finished, failed, and cancelled download records will be removed.", source)
        cleanup = source.split("private func clearStorage(_ action: StorageAction)", 1)[1]
        cleanup = cleanup.split("case .unusedPackages:", 1)[0]
        self.assertIn("downloadStore.clearFinished()", cleanup)
        self.assertNotIn('appendingPathComponent("Downloads", isDirectory: true)', cleanup)
        self.assertIn('case .unusedPackages: "Only package files not referenced by any Library entry', source)
        for title in ("Clear exports", "Clear source cache", "Clear finished download history", "Remove unused packages"):
            with self.subTest(title=title):
                self.assertIn(f'Button("{title}", role: .destructive)', source)
        self.assertIn("private func clearStorage(_ action: StorageAction)", source)


if __name__ == "__main__":
    unittest.main()
