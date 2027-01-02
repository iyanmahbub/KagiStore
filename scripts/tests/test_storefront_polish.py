"""Contracts for the clipboard, search, chart and fact polish pass.

These are source-level assertions on purpose. The behaviours they describe are
about *when* code runs — no pasteboard read on launch, no ring without a byte
counter, no chart without a catalog — and that is exactly what a Swift file can
promise without an Xcode toolchain in the loop.
"""

from __future__ import annotations

import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]


def read(relative: str) -> str:
    return (REPO_ROOT / relative).read_text(encoding="utf-8")


WATCHER = "KagiStore/App/Clipboard/ClipboardWatcher.swift"
PROMPT = "KagiStore/App/Clipboard/ClipboardImportPrompt.swift"
ROOT = "KagiStore/App/Navigation/RootTabView.swift"
SETTINGS = "KagiStore/Features/Settings/SettingsView.swift"
PASTE_BUTTON = "KagiStore/DesignSystem/Components/ClipboardPasteButton.swift"
CLASSIFIER = "KagiStoreKit/Sources/Files/Import/ClipboardLink.swift"
SEARCH = "KagiStore/Features/Search/SearchView.swift"
SEARCH_GRID = "KagiStore/Features/Search/SearchCategoryGrid.swift"
STOREFRONT = "KagiStore/Features/Store/StorefrontSections.swift"
GAMES = "KagiStore/Features/Games/GamesCatalogView.swift"
APPS = "KagiStore/Features/Store/Apps/AppsCatalogView.swift"
DETAILS = "KagiStore/Features/Store/AppDetails/AppDetailsView.swift"
FACTS = "KagiStore/Features/Store/AppDetails/StoreAppFacts.swift"
CHROME = "KagiStore/DesignSystem/Components/StoreNavigationChrome.swift"


class ClipboardOptInTests(unittest.TestCase):
    """Detection is a choice, and the default is "no"."""

    def test_auto_detect_is_off_until_it_is_turned_on(self) -> None:
        source = read(WATCHER)
        self.assertIn('static let autoDetectKey = "kagi.clipboard.autoDetect"', source)
        # Absent in the defaults must mean off, not "true".
        self.assertIn('defaults.object(forKey: Self.autoDetectKey) as? Bool ?? false', source)
        self.assertIn("func setAutoDetect(_ enabled: Bool)", source)

    def test_the_previous_opt_in_is_carried_across(self) -> None:
        source = read(WATCHER)
        self.assertIn("static let legacyEnabledKey", source)
        self.assertIn("migrateToAutoDetectKeyIfNeeded()", source)

    def test_nothing_reads_the_pasteboard_unless_it_is_on(self) -> None:
        source = read(WATCHER)
        # The guard is the first statement of the only reading path.
        body = source.split("func inspectOnForeground() async {", 1)[1]
        first_statement = body.split("\n", 2)[1].strip()
        self.assertEqual(first_statement, "guard isEnabled else {")
        self.assertIn("return", body.split("guard isEnabled else {", 1)[1][:80])
        # And `start()` cannot begin watching while it is off.
        start = source.split("func start() {", 1)[1].split("}", 1)[0]
        self.assertIn("guard isEnabled", start)

    def test_stopping_forgets_the_change_count(self) -> None:
        source = read(WATCHER)
        stop = source.split("func stop() {", 1)[1].split("\n    }", 1)[0]
        self.assertIn("lastInspectedChangeCount = nil", stop)

    def test_all_three_link_kinds_are_understood(self) -> None:
        source = read(CLASSIFIER)
        self.assertIn("case package(URL)", source)
        self.assertIn("case repository(URL)", source)
        self.assertIn("case deepLink(URL)", source)
        self.assertIn('hasPrefix("kagistore://")', source)
        # Packages go through the existing matcher rather than a second one.
        self.assertIn("ClipboardIPAURLMatcher.match(", source)

    def test_the_pill_offers_the_right_action_per_kind(self) -> None:
        # The wording lives with the suggestion, so the pill and any other
        # surface that offers a copied link agree on it.
        wording = read(WATCHER)
        self.assertIn('case .package: return "Import or Sign"', wording)
        self.assertIn('case .repository: return "Add Source"', wording)
        self.assertIn('case .deepLink: return "Open"', wording)
        source = read(PROMPT)
        self.assertIn("await downloads.enqueueDownload(", source)
        self.assertIn("await sources.addSource(url: url)", source)
        self.assertIn("openDeepLink(url)", source)

    def test_the_pill_floats_at_the_top_of_the_shell(self) -> None:
        source = read(ROOT)
        self.assertIn(".overlay(alignment: .top) {", source)
        self.assertIn("ClipboardImportPrompt(", source)
        self.assertIn("openDeepLink: { environment.handleDeepLink($0) }", source)

    def test_the_settings_toggle_explains_the_permission_cost(self) -> None:
        source = read(SETTINGS)
        self.assertIn('Text("Auto-Detect Copied Links")', source)
        self.assertIn("paste prompt when the app launches", source)
        self.assertIn("setAutoDetect($0)", source)


class OnDemandPasteTests(unittest.TestCase):
    """Every paste is a tap, and every tap is the same classifier."""

    def test_the_paste_button_reads_only_when_tapped(self) -> None:
        source = read(PASTE_BUTTON)
        # The read lives inside the action, not in a task or an initialiser.
        self.assertIn("Button(action: paste)", source)
        self.assertIn("private func paste() {", source)
        self.assertIn("UIPasteboard.general.string", source)
        self.assertIn("ClipboardLink.classify(text)", source)

    def test_the_quick_action_menu_pastes_on_demand(self) -> None:
        source = read(ROOT)
        self.assertIn('Label("Paste from Clipboard", systemImage: "doc.on.clipboard")', source)
        self.assertIn("private func pasteFromClipboard()", source)
        self.assertIn("environment.clipboardWatcher.accept(text)", source)

    def test_every_url_sheet_offers_the_paste_button(self) -> None:
        for relative, identifier in (
            ("KagiStore/Features/Store/Sources/SourceAddSheet.swift", "source.add.paste"),
            ("KagiStore/Features/Store/Sources/SourceEditorSheet.swift", "source.edit.paste"),
            ("KagiStore/Features/Store/GitHubInstallSheet.swift", "install.url.paste"),
        ):
            with self.subTest(file=relative):
                source = read(relative)
                self.assertIn("ClipboardPasteButton(", source)
                self.assertIn(f'accessibilityIdentifier: "{identifier}"', source)


class SearchSurfaceTests(unittest.TestCase):
    def test_the_field_belongs_to_the_navigation_bar(self) -> None:
        source = read(SEARCH)
        self.assertIn(".searchable(", source)
        self.assertIn("text: $searchText", source)
        self.assertIn(".navigationBarDrawer(displayMode: .always)", source)
        self.assertNotIn("SearchBarView(", source)

    def test_browse_is_a_two_column_card_grid_of_real_categories(self) -> None:
        source = read(SEARCH_GRID)
        self.assertIn("GridItem(.flexible(), spacing: Theme.Spacing.medium)", source)
        self.assertEqual(source.count("GridItem(.flexible(), spacing: Theme.Spacing.medium)"), 2)
        self.assertIn("Theme.card", source)
        self.assertIn("RoundedRectangle", source)
        self.assertNotIn("LinearGradient(", source)
        view = read(SEARCH)
        # The tiles come from the catalog, not from a hardcoded list of names.
        self.assertIn("catalog.availableCategories.map", view)
        self.assertIn("SearchCategoryGrid(tiles: categoryTiles)", view)

    def test_a_tile_filters_immediately(self) -> None:
        view = read(SEARCH)
        self.assertIn('storedCategoryFilter = category?.rawValue ?? ""', view)
        self.assertIn("categoryFilter: categoryFilterSelection", view)
        self.assertNotIn("browseCategory", view)
        self.assertIn("search.browse.back", view)


class ChartAndBannerTests(unittest.TestCase):
    def test_banners_page_and_are_built_from_catalog_entries(self) -> None:
        source = read(STOREFRONT)
        self.assertIn(".scrollTargetBehavior(.viewAligned)", source)
        self.assertIn(".scrollTargetLayout()", source)
        self.assertIn("containerRelativeFrame(.horizontal", source)
        for catalog in (GAMES, APPS):
            with self.subTest(file=catalog):
                self.assertIn("StoreFeaturedBannerCarousel(entries:", read(catalog))

    def test_featured_banners_render_lazily_without_changing_snap_layout(self) -> None:
        source = read(STOREFRONT)
        carousel = source.split("struct StoreFeaturedBannerCarousel: View {", 1)[1].split(
            "/// The ranked chart", 1
        )[0]
        self.assertIn("LazyHStack(spacing: Theme.Spacing.medium)", carousel)
        self.assertNotIn("HStack(spacing: 12)", carousel)
        self.assertIn(".scrollTargetLayout()", carousel)
        self.assertIn(".scrollTargetBehavior(.viewAligned)", carousel)
        self.assertIn("containerRelativeFrame(.horizontal", carousel)

    def test_top_charts_are_three_ranked_rows_with_the_pill(self) -> None:
        source = read(STOREFRONT)
        self.assertIn("GridItem(.fixed(rowHeight), spacing: 0)", source)
        self.assertEqual(source.count("GridItem(.fixed(rowHeight), spacing: 0)"), 3)
        self.assertIn('Text("\\(rank)")', source)
        self.assertIn("StoreAcquirePill(phase: .get, isInteractive: false)", source)
        # The hairline starts at the text's leading edge, not the card's.
        self.assertIn(".padding(.leading, Theme.Layout.horizontalScreenInset + 20 + Theme.Spacing.medium + 44 + Theme.Spacing.medium)", source)
        for catalog in (GAMES, APPS):
            with self.subTest(file=catalog):
                self.assertIn("StoreTopChartsRail(entries:", read(catalog))


class DetailFactsTests(unittest.TestCase):
    def test_the_ring_follows_real_bytes(self) -> None:
        source = read(DETAILS)
        self.assertIn("liveDownloadFraction", source)
        self.assertIn("item.installProgress?.fraction ?? item.state.fraction", source)
        self.assertIn("item.expectedBundleIdentifier == identifier", source)
        self.assertIn("item.state.isActive", source)
        self.assertIn("return .working(progress: liveDownloadFraction)", source)

    def test_the_metrics_strip_reports_published_facts(self) -> None:
        source = read(FACTS)
        for label in ("Version", "Size", "SHA-256", "Sources"):
            self.assertIn(f'label: "{label}"', read(DETAILS))
        details = read(DETAILS)
        self.assertIn("VerifiedArchiveHash.isWellFormed(digest)", details)
        self.assertIn('value: hasChecksum ? "Published" : "Not published"', details)
        self.assertIn("Not published", read(DETAILS))

    def test_capabilities_come_from_the_inspector_or_say_so(self) -> None:
        source = read(DETAILS)
        self.assertIn("inspectPackageInBackground(at: url)", source)
        self.assertIn("StoreCapabilitiesCard(", source)
        self.assertIn("linkedLibraries", source)
        self.assertIn("extensions.count", source)
        self.assertIn("LiveContainer", source)
        self.assertIn("Import this app into your Library to read its entitlements", source)
        # A row without an inspection must not be labelled "Inspected".
        self.assertIn("source: report == nil ? .policy : .inspected", source)

    def test_the_card_labels_its_provenance(self) -> None:
        source = read(FACTS)
        self.assertIn("case inspected = \"Inspected\"", source)
        self.assertIn("case feed = \"Feed\"", source)
        self.assertIn("case policy = \"Policy\"", source)


class AccentConsistencyTests(unittest.TestCase):
    """The active accent reaches the storefront's own surfaces."""

    def test_storefront_controls_use_the_theme_accent(self) -> None:
        sources = {
            "pill": read(CHROME),
            "banners": read(STOREFRONT),
            "grid": read(SEARCH_GRID),
            "prompt": read(PROMPT),
            "paste": read(PASTE_BUTTON),
        }
        for name, source in sources.items():
            with self.subTest(surface=name):
                self.assertIn("Theme.accent", source)
                self.assertNotIn("Color.blue", source)
                self.assertNotIn(".foregroundStyle(.blue)", source)
