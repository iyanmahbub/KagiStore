"""Regression contracts for safe Search category restoration."""

from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]
SEARCH = ROOT / "KagiStore/Features/Search/SearchView.swift"


class SearchCategoryRestorationTests(unittest.TestCase):
    def test_category_filter_is_restored_as_a_stable_enum_raw_value(self):
        source = SEARCH.read_text()
        self.assertIn('@SceneStorage("search.category") private var storedCategoryFilter = ""', source)
        self.assertIn("AppCategory(rawValue: storedCategoryFilter)", source)
        self.assertIn("storedCategoryFilter = newValue?.rawValue ?? \"\"", source)

    def test_category_grid_and_filter_picker_share_one_selection(self):
        source = SEARCH.read_text()
        self.assertIn("categoryFilter: categoryFilterSelection", source)
        self.assertIn('storedCategoryFilter = category?.rawValue ?? ""', source)
        self.assertIn("searchText.trimmed.isEmpty && scope.supportsCatalogFilters && !hasActiveCatalogFilters", source)
        self.assertIn("if searchText.trimmed.isEmpty, let categoryFilter", source)

    def test_restored_category_participates_in_query_identity_and_results(self):
        source = SEARCH.read_text()
        self.assertIn('categoryFilter?.rawValue ?? "all-categories"', source)
        self.assertIn("categoryFilter: categoryFilter,", source)

    def test_source_url_filter_is_not_persisted(self):
        source = SEARCH.read_text()
        self.assertIn("@State private var sourceFilter: URL?", source)
        self.assertNotIn('SceneStorage("search.source', source)

    def test_back_to_categories_clears_the_restored_selection(self):
        source = SEARCH.read_text()
        self.assertIn('accessibilityIdentifier("search.browse.back")', source)
        self.assertIn('storedCategoryFilter = ""', source)

    def test_category_browsing_is_limited_to_catalog_scopes(self):
        source = SEARCH.read_text()
        self.assertIn("scope.supportsCatalogFilters && !hasActiveCatalogFilters", source)
        self.assertIn('case .library: "Search your Library', source)
        self.assertIn('case .sources: "Search repositories', source)
        self.assertIn('case .certificates: "Search signing identities', source)
        self.assertIn('case .activity: "Search download and signing activity', source)

    def test_compatibility_filter_is_restored_as_a_stable_raw_value(self):
        source = SEARCH.read_text()
        self.assertIn('@SceneStorage("search.compatibility")', source)
        self.assertIn("SearchCompatibilityFilter(rawValue: storedCompatibilityFilter)", source)
        self.assertIn("storedCompatibilityFilter = newValue.rawValue", source)

    def test_games_category_tile_uses_game_noun_and_count(self):
        grid = (ROOT / "KagiStore/Features/Search/SearchCategoryGrid.swift").read_text()
        self.assertIn('var itemNoun: String { category == .games ? "games" : "apps" }', grid)
        self.assertIn('\\(tile.count.formatted()) \\(tile.itemNoun)', grid)
        self.assertIn('\\(tile.title), \\(tile.count) \\(tile.itemNoun)', grid)



if __name__ == "__main__":
    unittest.main()
