"""Guards for the root shell's layout and its presentation boundary.

The UI itself cannot be exercised here — there is no simulator — but three of
this batch's decisions are properties of the source rather than of a rendering:
search lives in one tab, the tab bar carries five distinct symbols, and every
sheet that shows a store-backed screen re-injects the stores. Each of those was
broken once already, in a way no compiler caught, so they are checked the same
way the kit's rules are: as facts about the files that must hold.
"""

import pathlib
import re
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[2]
APP = ROOT / "KagiStore"


def read(relative: str) -> str:
    return (APP / relative).read_text(encoding="utf-8")


class SearchBarPlacementTests(unittest.TestCase):
    """Search is the Search tab's job, and only its job."""

    def test_today_and_apps_have_no_inline_search_bar(self):
        for relative in (
            "Features/Store/Today/TodayView.swift",
            "Features/Store/Apps/AppsCatalogView.swift",
        ):
            with self.subTest(file=relative):
                self.assertNotIn("SearchBarView", read(relative))

    def test_search_tab_keeps_its_host(self):
        self.assertIn("SearchView", read("Features/Search/SearchView.swift"))


class TabSymbolTests(unittest.TestCase):
    """Five tabs, five symbols, none of them shared with another tab.

    A tab may name its symbol directly or through `AppIcons`, which is where the
    Games rocket lives so the tab bar, the compact rail and any other caller read
    one value. The test resolves the constant rather than requiring a literal, so
    moving a symbol into `AppIcons` is not a test failure.
    """

    def iconConstants(self) -> dict[str, str]:
        source = read("DesignSystem/Icons/AppIcons.swift")
        return dict(re.findall(r'static let (\w+) = "([^"]+)"', source))

    def tabSymbols(self) -> list[str]:
        source = read("App/Navigation/RootTabView.swift")
        block = re.search(
            r"var systemImage: String \{(.*?)\n    \}", source, re.S)
        self.assertIsNotNone(block)
        icons = self.iconConstants()
        resolved = []
        for literal, constant in re.findall(
            r'case \.\w+: (?:"([^"]+)"|AppIcons\.(\w+))', block.group(1)
        ):
            self.assertTrue(literal or constant in icons, constant)
            resolved.append(literal or icons[constant])
        return resolved

    def test_symbols_are_distinct(self):
        symbols = self.tabSymbols()
        self.assertEqual(len(symbols), 5, symbols)
        self.assertEqual(len(set(symbols)), 5, symbols)

    def test_expected_symbols(self):
        source = read("App/Navigation/RootTabView.swift") + read(
            "DesignSystem/Icons/AppIcons.swift")
        for symbol in (
            "doc.text.image",
            "rocket.fill",
            "square.stack.3d.up.fill",
            "tray.full.fill",
            "magnifyingglass",
        ):
            with self.subTest(symbol=symbol):
                self.assertIn(symbol, source)


class SettingsPresentationTests(unittest.TestCase):
    """The Anisette sheet is presented from the form and carries the stores."""

    def test_anisette_sheet_is_injected(self):
        source = read("Features/Settings/SettingsView.swift")
        self.assertIn("AnisetteServerSheet(", source)
        sheet = source.split(".sheet(isPresented: $showAnisetteSheet)", 1)[1]
        sheet = sheet.split(".alert", 1)[0]
        self.assertIn(".kagiEnvironment()", sheet)


def blanked(text: str) -> str:
    """Same length as `text`, with string literals and comments replaced."""
    out = list(text)
    i = 0
    while i < len(text):
        if text[i] == '"':
            j = i + 1
            while j < len(text):
                if text[j] == "\\":
                    j += 2
                    continue
                if text[j] == '"':
                    break
                j += 1
            for k in range(i, min(j + 1, len(text))):
                if out[k] != "\n":
                    out[k] = " "
            i = j + 1
        elif text.startswith("//", i):
            j = text.find("\n", i)
            j = len(text) if j == -1 else j
            for k in range(i, j):
                out[k] = " "
            i = j
        else:
            i += 1
    return "".join(out)


class PresentationInjectionShapeTests(unittest.TestCase):
    """`.kagiEnvironment()` must attach to a view, not to a control statement.

    Written because it was written wrong twice: `if let x { View }` followed by
    `.kagiEnvironment()` applies the modifier to the `if` statement, and the
    compiler reports it minutes later as "unable to type-check this expression in
    reasonable time" somewhere else in the file.
    """

    CONTROL_KEYWORDS = ("if ", "else", "switch ", "for ", "while ", "guard ")

    def test_modifier_never_follows_a_control_block(self):
        for path in sorted((APP).rglob("*.swift")):
            source = path.read_text(encoding="utf-8")
            if ".kagiEnvironment()" not in source:
                continue
            clean = blanked(source)
            lines = source.splitlines()
            for index, line in enumerate(lines):
                if not line.strip().startswith(".kagiEnvironment()"):
                    continue
                cursor = index - 1
                while cursor >= 0 and lines[cursor].strip() == "":
                    cursor -= 1
                if cursor < 0 or lines[cursor].strip() != "}":
                    continue
                close_offset = sum(len(item) + 1 for item in lines[: cursor + 1]) - 1
                depth = 0
                position = close_offset
                while position >= 0:
                    if clean[position] == "}":
                        depth += 1
                    elif clean[position] == "{":
                        depth -= 1
                        if depth == 0:
                            break
                    position -= 1
                line_start = clean.rfind("\n", 0, position) + 1
                header = clean[line_start:position].strip()
                with self.subTest(file=str(path.relative_to(APP)), line=index + 1):
                    self.assertFalse(
                        header.startswith(self.CONTROL_KEYWORDS)
                        or header.endswith("else"),
                        f"wrap this branch in a Group: {header!r}")


class PresentationEnvironmentTests(unittest.TestCase):
    """A sheet that shows a store-backed screen must re-inject the stores."""

    def test_root_shell_injects_every_sheet(self):
        source = read("App/Navigation/RootTabView.swift")
        self.assertIn("profileDestination(request.target, tool: request.tool)", source)
        # Profile, wizard, Apple ID, Add Source, Install from URL.
        self.assertEqual(source.count(".kagiEnvironment()"), 5, "one per presented sheet")

    def test_profile_hub_injects_its_own_rows(self):
        source = read("Features/ProfileHub/ProfileHubView.swift")
        self.assertIn(
            "profileDestination(request.target, tool: request.tool)\n                    .kagiEnvironment()",
            source)
        self.assertIn("AppleIDSignInSheet()\n                    .kagiEnvironment()", source)

    def test_injection_covers_every_store_the_environment_owns(self):
        source = read("DesignSystem/Modifiers/KagiEnvironmentInjection.swift")
        for store in (
            "sourceStore",
            "libraryStore",
            "downloadStore",
            "signingStore",
            "firstInstallationStore",
            "signerHandoffStore",
            "settingsStore",
            "pairingStore",
            "packageOptionsStore",
        ):
            with self.subTest(store=store):
                self.assertIn(f".environmentObject(environment.{store})", source)
        self.assertIn(".environmentObject(appearance)", source)


class HeaderLayoutTests(unittest.TestCase):
    """One header, one title size, and a corner action on every tab."""

    def test_no_tab_passes_a_subtitle(self):
        for relative in (
            "Features/Store/Today/TodayView.swift",
            "Features/Store/Apps/AppsCatalogView.swift",
            "Features/Games/GamesCatalogView.swift",
            "Features/Library/LibraryView.swift",
            "Features/Search/SearchView.swift",
        ):
            with self.subTest(file=relative):
                self.assertNotIn("subtitle:", read(relative))

    def test_storefront_tabs_offer_add_source_in_the_corner(self):
        for relative in (
            "Features/Store/Today/TodayView.swift",
            "Features/Store/Apps/AppsCatalogView.swift",
            "Features/Games/GamesCatalogView.swift",
        ):
            with self.subTest(file=relative):
                source = read(relative)
                self.assertIn('identifier: "store.addSource"', source)
                self.assertIn("SourceAddSheet()", source)

    def test_library_corner_button_is_the_universal_importer(self):
        source = read("Features/Library/LibraryView.swift")
        self.assertIn('identifier: "library.universalImport"', source)
        self.assertIn("PackageFileTypes.universal", source)


class QuickActionRailTests(unittest.TestCase):
    """The shell's floating '+' carries the seven quick actions."""

    def test_quick_actions_cover_the_advertised_flows(self):
        source = read("App/Navigation/RootTabView.swift")
        for label in (
            "Import IPA / TIPA",
            "Import Certificate",
            "Sign in with Apple ID",
            "Add Source Repository",
            "Install from URL / GitHub",
            "Refresh All Apps",
            "Review JIT readiness",
        ):
            with self.subTest(label=label):
                self.assertIn(label, source)

    def test_jit_quick_action_does_not_claim_to_enable_unavailable_transport(self):
        source = read("App/Navigation/RootTabView.swift")
        self.assertIn('Label("Review JIT readiness", systemImage: "bolt.horizontal.circle")', source)
        self.assertNotIn('Label("Enable JIT",', source)

    def test_profile_destination_cards_respect_dynamic_type(self):
        source = read("Features/ProfileHub/ProfileHubView.swift")
        self.assertNotIn("GridItem(.adaptive(", source)
        self.assertIn(".font(.subheadline.weight(.semibold))", source)
        self.assertIn(".fixedSize(horizontal: false, vertical: true)", source)
        self.assertNotIn(".minimumScaleFactor(0.8)", source)
    def test_scroll_split_is_driven_by_the_environment(self):
        source = read("App/Navigation/RootTabView.swift")
        self.assertIn("environment.rootScrollSplit", source)
        self.assertIn("splitRail", source)

    def test_the_rail_is_two_capsules_beside_each_other(self):
        """One pill for where you are, one for Search and the quick actions."""
        source = read("App/Navigation/RootTabView.swift")
        rail = source.split("private var splitRail: some View {", 1)[1]
        rail = rail.split("private func refreshEverything", 1)[0]
        # Two glass capsules, not one bar and a floating circle.
        self.assertEqual(rail.count(".ultraThinMaterial, in: Capsule()"), 2, rail)
        # They share one row, so they cannot overlap each other.
        self.assertIn("HStack(spacing: 12)", rail)
        self.assertIn("Spacer(minLength: 12)", rail)
        # The quick action is the real button at the size asked for, not a
        # 54-point circle shrunk into a smaller square frame.
        self.assertIn("quickActionButton(size: 44)", rail)
        self.assertNotIn("scaleEffect(0.8", rail)

    def test_the_rail_is_pinned_to_the_bottom_safe_area(self):
        source = read("App/Navigation/RootTabView.swift")
        self.assertIn(".safeAreaInset(edge: .bottom, spacing: 0)", source)
        # And the system bar steps aside rather than sitting under it.
        self.assertIn("hidesTabBar", source)
        self.assertIn("applyTabBarVisibility", source)

    def test_root_lists_leave_room_for_the_rail(self):
        """Bottom room matching the rail's height, not the old taller bar."""
        for relative in (
            "Features/Store/Today/TodayView.swift",
            "Features/Games/GamesCatalogView.swift",
            "Features/Store/Apps/AppsCatalogView.swift",
            "Features/Library/LibraryView.swift",
            "Features/Search/SearchView.swift",
        ):
            with self.subTest(file=relative):
                source = read(relative)
                self.assertIn(".contentMargins(.bottom, 76, for: .scrollContent)", source)
                self.assertNotIn(".contentMargins(.bottom, 96, for: .scrollContent)", source)


class AppUpdatesControlTests(unittest.TestCase):
    """The storefront corner shows App Updates, not a second refresh button."""

    def test_storefront_tabs_use_the_updates_control(self):
        for relative in (
            "Features/Store/Today/TodayView.swift",
            "Features/Games/GamesCatalogView.swift",
            "Features/Store/Apps/AppsCatalogView.swift",
        ):
            with self.subTest(file=relative):
                source = read(relative)
                self.assertIn("StoreUpdatesButton()", source)
                self.assertNotIn('identifier: "store.refresh"', source)

    def test_the_control_presents_updates_view(self):
        source = read("DesignSystem/Components/StoreUpdatesButton.swift")
        self.assertIn("arrow.down.app.fill", source)
        self.assertIn("UpdatesView()", source)
        self.assertIn(".kagiEnvironment()", source)
        # The count is computed off the render path.
        self.assertNotIn("var body: some View {\n        let", source)
        self.assertIn(".task(id: countKey)", source)


class EmptyStateOffersTests(unittest.TestCase):
    """The empty states offer the three beginnings, not a dead end."""

    def test_each_root_tab_offers_guided_setup(self):
        for relative in (
            "Features/Store/Today/TodayView.swift",
            "Features/Store/Apps/AppsCatalogView.swift",
            "Features/Games/GamesCatalogView.swift",
            "Features/Library/LibraryView.swift",
        ):
            with self.subTest(file=relative):
                source = read(relative)
                self.assertIn("StoreEditorialEmptyState", source)
                self.assertIn("environment.guidedSetupRequested = true", source)





class RootHeaderAccessibilityTests(unittest.TestCase):
    """Root navigation controls retain a comfortable minimum touch target."""

    def test_shared_header_controls_have_44_point_hit_targets(self):
        source = read("DesignSystem/Components/StoreTabHeader.swift")
        self.assertIn(".frame(width: Theme.Control.minimumHitTarget, height: Theme.Control.minimumHitTarget)", source)
        self.assertIn(".contentShape(Circle())", source)
        self.assertNotIn("/// same 34-point control", source)

    def test_library_corner_controls_have_44_point_hit_targets(self):
        source = read("Features/Library/LibraryView.swift")
        self.assertIn(".frame(width: 44, height: 44)", source)
        self.assertIn('.accessibilityIdentifier("library.downloads")', source)
        self.assertIn('.accessibilityIdentifier("library.actions")', source)


class DynamicTypeAndFormAccessibilityTests(unittest.TestCase):
    """Long localized titles and key form controls remain accessible."""

    def test_root_header_title_can_grow_vertically(self):
        source = read("DesignSystem/Components/StoreTabHeader.swift")
        self.assertIn(".lineLimit(2)", source)
        self.assertIn(".minimumScaleFactor(0.85)", source)
        self.assertIn(".fixedSize(horizontal: false, vertical: true)", source)

    def test_source_url_field_has_a_spoken_label_and_hint(self):
        source = read("Features/Store/Sources/SourcesView.swift")
        self.assertIn('.accessibilityLabel("Source feed URL")', source)
        self.assertIn('.accessibilityHint("Enter the HTTPS or HTTP address of a compatible source feed.")', source)

    def test_search_scope_picker_explains_its_function(self):
        source = read("Features/Search/SearchView.swift")
        self.assertIn('.accessibilityLabel("Search scope")', source)
        self.assertIn('.accessibilityHint("Choose which content area to search.")', source)


class CompactRailAccessibilityTests(unittest.TestCase):
    """Compact navigation keeps touch targets usable without enlarging glyphs."""

    def test_compact_search_and_quick_actions_have_44_point_targets(self):
        source = read("App/Navigation/RootTabView.swift")
        self.assertIn(".frame(width: 36, height: 36)\n                        .frame(width: 44, height: 44)", source)
        self.assertIn("quickActionButton(size: 44)", source)

    def test_safe_mode_exit_has_minimum_touch_height(self):
        source = read("App/Navigation/RootTabView.swift")
        self.assertIn('.accessibilityIdentifier("safety.leaveSafeMode")', source)
        self.assertIn(".frame(minHeight: 44)", source)

class SearchActionAccessibilityTests(unittest.TestCase):
    """Search pagination and recent-history actions meet minimum touch sizing."""

    def test_search_actions_have_44_point_targets_and_spoken_context(self):
        source = read("Features/Search/SearchView.swift")
        more = source.split('Button("Show more results")', 1)[1].split('.accessibilityIdentifier("search.more")', 1)[0]
        self.assertIn(".frame(maxWidth: .infinity, minHeight: 44)", more)
        self.assertIn('.accessibilityHint("Loads the next 50 matching results.")', more)
        clear = source.split('Button("Clear") { recents.clear() }', 1)[1].split("if recents.terms.isEmpty", 1)[0]
        self.assertIn(".frame(minWidth: Theme.Control.minimumHitTarget, minHeight: Theme.Control.minimumHitTarget)", clear)
        self.assertIn('.accessibilityLabel("Clear recent searches")', clear)
        self.assertIn('.accessibilityHint("Removes all saved recent search terms.")', clear)


if __name__ == "__main__":
    unittest.main()
