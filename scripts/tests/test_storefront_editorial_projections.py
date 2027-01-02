"""Regression contracts for precomputed storefront editorial projections."""

from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]


def read(path: str) -> str:
    return (ROOT / path).read_text(encoding="utf-8")


class StorefrontEditorialProjectionTests(unittest.TestCase):
    def test_editorial_builds_hero_excluded_shelves_once_per_snapshot(self):
        source = read("KagiStoreKit/Sources/Sources/Repository/SourceCatalogEditorial.swift")
        for name in (
            "featuredExcludingHero",
            "recentExcludingHero",
            "newAndNoteworthyExcludingHero",
        ):
            with self.subTest(name=name):
                self.assertIn("public let " + name, source)
                self.assertIn("self." + name + " =", source)

    def test_today_consumes_precomputed_shelves(self):
        source = read("KagiStore/Features/Store/Today/TodayView.swift")
        self.assertIn("newAndNoteworthyExcludingHero", source)
        self.assertIn("featuredShelf", source)
        self.assertIn("recentExcludingHero", source)
        self.assertNotIn("editorial.newAndNoteworthy.filter", source)
        self.assertNotIn("editorial.recent.filter", source)

    def test_games_consumes_precomputed_featured_shelf(self):
        source = read("KagiStore/Features/Games/GamesCatalogView.swift")
        self.assertIn("editorial.featuredExcludingHero", source)
        self.assertNotIn("editorial.featured.filter", source)


if __name__ == "__main__":
    unittest.main()
