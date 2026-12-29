"""Regression contracts for tab and catalog scroll/navigation continuity.

The UIKit tab controller intentionally retains one hosting controller per
visited root tab. Each catalog owns its List and presents app details without
replacing that root, so switching tabs or dismissing a detail must not rebuild
the scroll container.
"""

from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]
ROOT_TABS = ROOT / "KagiStore/App/Navigation/RootTabView.swift"
SEARCH = ROOT / "KagiStore/Features/Search/SearchView.swift"
APPS = ROOT / "KagiStore/Features/Store/Apps/AppsCatalogView.swift"
GAMES = ROOT / "KagiStore/Features/Games/GamesCatalogView.swift"
TODAY = ROOT / "KagiStore/Features/Store/Today/TodayView.swift"


class TabScrollContinuityTests(unittest.TestCase):
    def test_tab_switch_updates_selection_without_replacing_existing_hosts(self):
        source = ROOT_TABS.read_text(encoding="utf-8")
        update = source.split("func updateUIViewController", 1)[1].split(
            "/// Hides the system bar", 1
        )[0]
        install = source.split("private func installHostIfNeeded", 1)[1].split(
            "private var selectedIndex", 1
        )[0]

        self.assertIn("controller.selectedIndex = selectedIndex", update)
        self.assertIn("installHostIfNeeded(in: controller, at: selectedIndex)", update)
        self.assertIn("existing[index] is LazyTabPlaceholderController", install)
        self.assertIn("controller.setViewControllers(controllers, animated: false)", install)
        self.assertNotIn("controller.viewControllers = RootTab.allCases", update)

    def test_catalog_detail_is_presented_over_the_existing_root_view(self):
        for path in (TODAY, APPS, GAMES):
            source = path.read_text(encoding="utf-8")
            with self.subTest(file=path.name):
                self.assertIn(".sheet(item: $selectedApp)", source)
                self.assertIn("AppDetailsView(app:", source)

    def test_search_state_survives_while_apps_or_games_detail_is_opened(self):
        source = SEARCH.read_text(encoding="utf-8")
        for key in (
            '@SceneStorage("search.query")',
            '@SceneStorage("search.scope")',
            '@SceneStorage("search.sort")',
            '@SceneStorage("search.category")',
        ):
            with self.subTest(key=key):
                self.assertIn(key, source)
        self.assertIn(
            "environment.requestAppDetail(bundleIdentifier: bundleIdentifier, sourceURL: result.sourceID, tab: .apps)",
            source,
        )
        self.assertIn(
            "environment.requestAppDetail(bundleIdentifier: bundleIdentifier, sourceURL: result.sourceID, tab: .games)",
            source,
        )

    def test_app_and_game_tabs_keep_detail_requests_as_local_sheet_state(self):
        for path in (APPS, GAMES):
            source = path.read_text(encoding="utf-8")
            with self.subTest(file=path.name):
                self.assertIn("@State private var selectedApp: StoreApp?", source)
                self.assertIn(".sheet(item: $selectedApp)", source)
                self.assertIn("AppDetailsView(app:", source)


if __name__ == "__main__":
    unittest.main()
