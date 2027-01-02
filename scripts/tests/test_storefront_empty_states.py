"""Loading, empty, and refresh-failure copy stays distinct across Store tabs."""

from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]


class StorefrontEmptyStateTests(unittest.TestCase):
    def test_today_distinguishes_loading_first_run_and_refresh_failure(self):
        source = (ROOT / "KagiStore/Features/Store/Today/TodayView.swift").read_text()
        self.assertIn('"Loading sources…"', source)
        self.assertIn('"Start your store"', source)
        self.assertIn('"Couldn\'t load your store"', source)
        self.assertIn("!sourceStore.lastRefreshErrors.isEmpty", source)

    def test_apps_distinguishes_loading_empty_and_refresh_failure(self):
        source = (ROOT / "KagiStore/Features/Store/Apps/AppsCatalogView.swift").read_text()
        self.assertIn('"Loading sources…"', source)
        self.assertIn('"No apps yet"', source)
        self.assertIn('"Couldn\'t load apps"', source)

    def test_games_distinguishes_loading_empty_and_refresh_failure(self):
        source = (ROOT / "KagiStore/Features/Games/GamesCatalogView.swift").read_text()
        self.assertIn('"Loading sources…"', source)
        self.assertIn('"No games yet"', source)
        self.assertIn('"Couldn\'t load games"', source)

    def test_refresh_failure_keeps_retry_path_visible_above_the_empty_state(self):
        banner = (ROOT / "KagiStore/DesignSystem/Components/SourceRefreshBanner.swift").read_text()
        self.assertIn("if !sourceStore.lastRefreshErrors.isEmpty", banner)
        self.assertIn('Label("Retry", systemImage: "arrow.clockwise")', banner)


if __name__ == "__main__":
    unittest.main()
