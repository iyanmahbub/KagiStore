"""Regression contracts for source-aware app detail sheet identity."""

from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]


class AppDetailSourceIdentityTests(unittest.TestCase):
    def test_apps_detail_identity_includes_selected_feed(self):
        source = (ROOT / "KagiStore/Features/Store/Apps/AppsCatalogView.swift").read_text()
        self.assertIn("AppDetailsView(app: app, initialSourceFeedURL: selectedAppSourceFeedURL)", source)
        self.assertIn('.id("\\(app.bundleIdentifier)|\\(selectedAppSourceFeedURL?.absoluteString ?? "default")")', source)

    def test_games_detail_identity_includes_selected_feed(self):
        source = (ROOT / "KagiStore/Features/Games/GamesCatalogView.swift").read_text()
        self.assertIn("AppDetailsView(app: app, initialSourceFeedURL: selectedAppSourceFeedURL)", source)
        self.assertIn('.id("\\(app.bundleIdentifier)|\\(selectedAppSourceFeedURL?.absoluteString ?? "default")")', source)

    def test_pending_source_url_is_forwarded_before_detail_presentation(self):
        for relative in (
            "KagiStore/Features/Store/Apps/AppsCatalogView.swift",
            "KagiStore/Features/Games/GamesCatalogView.swift",
        ):
            source = (ROOT / relative).read_text()
            self.assertIn("selectedAppSourceFeedURL = request.sourceURL", source)
            self.assertIn(".sheet(item: $selectedApp)", source)

    def test_dismissing_detail_clears_the_previous_feed_preference(self):
        for relative in (
            "KagiStore/Features/Store/Apps/AppsCatalogView.swift",
            "KagiStore/Features/Games/GamesCatalogView.swift",
        ):
            source = (ROOT / relative).read_text()
            self.assertIn(".onChange(of: selectedApp) { _, app in", source)
            self.assertIn("if app == nil { selectedAppSourceFeedURL = nil }", source)


if __name__ == "__main__":
    unittest.main()
