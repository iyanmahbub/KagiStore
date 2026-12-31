"""Regression contracts for Today storefront design-token consistency."""

from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]
TODAY = ROOT / "KagiStore/Features/Store/Today/TodayView.swift"
APPS = ROOT / "KagiStore/Features/Store/Apps/AppsCatalogView.swift"


class TodayStorefrontDesignTokenTests(unittest.TestCase):
    def test_today_and_apps_share_horizontal_row_insets(self):
        today = TODAY.read_text(encoding="utf-8")
        apps = APPS.read_text(encoding="utf-8")
        for source in (today, apps):
            self.assertIn("Theme.Layout.horizontalScreenInset", source)
            self.assertIn("Theme.Spacing.xSmall", source)
        self.assertNotIn("EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16)", today)

    def test_today_browse_rail_uses_shared_control_spacing(self):
        source = TODAY.read_text(encoding="utf-8")
        browse = source.split("private var browseSection: some View {", 1)[1].split(
            "private func shelfLabel", 1
        )[0]
        self.assertIn("HStack(spacing: Theme.Spacing.small)", browse)

    def test_games_uses_the_same_row_and_content_width_tokens(self):
        games = (ROOT / "KagiStore/Features/Games/GamesCatalogView.swift").read_text(
            encoding="utf-8"
        )
        for token in (
            "Theme.Layout.regularContentMaximumWidth",
            "Theme.Layout.horizontalScreenInset",
            "Theme.Spacing.xSmall",
        ):
            self.assertIn(token, games)
        self.assertNotIn(
            "EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16)", games
        )

    def test_apps_category_rail_uses_shared_spacing(self):
        apps = APPS.read_text(encoding="utf-8")
        self.assertIn("HStack(spacing: Theme.Spacing.small)", apps)
        self.assertIn(".padding(.vertical, Theme.Spacing.xSmall)", apps)

    def test_category_rail_uses_shared_spacing(self):
        source = TODAY.read_text(encoding="utf-8")
        category = source.split("private var categoryBar: some View {", 1)[1].split(
            "\n    }", 1
        )[0]
        self.assertIn("HStack(spacing: Theme.Spacing.small)", category)

    def test_shelf_chip_padding_uses_shared_spacing_tokens(self):
        source = TODAY.read_text(encoding="utf-8")
        label = source.split("private func shelfLabel", 1)[1].split(
            "private func shelfRoute", 1
        )[0]
        self.assertIn(".padding(.horizontal, Theme.Spacing.medium)", label)
        self.assertIn(".padding(.vertical, Theme.Spacing.xSmall)", label)

    def test_news_rail_uses_shared_section_and_card_spacing(self):
        source = TODAY.read_text(encoding="utf-8")
        news = source.split("private var newsSection: some View {", 1)[1].split(
            "private struct NewsCard", 1
        )[0]
        self.assertIn("spacing: Theme.Spacing.small", news)
        self.assertIn("HStack(spacing: Theme.Spacing.medium)", news)


if __name__ == "__main__":
    unittest.main()
