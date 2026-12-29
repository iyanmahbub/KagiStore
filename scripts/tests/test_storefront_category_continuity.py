"""Regression contracts for storefront category restoration and stale-filter recovery."""

from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]
TODAY = ROOT / "KagiStore/Features/Store/Today/TodayView.swift"
APPS = ROOT / "KagiStore/Features/Store/Apps/AppsCatalogView.swift"


class StorefrontCategoryContinuityTests(unittest.TestCase):
    def test_today_category_is_restored_from_a_stable_raw_value(self):
        source = TODAY.read_text()
        self.assertIn('@SceneStorage("store.today.category") private var storedCategory = ""', source)
        self.assertIn("AppCategory(rawValue: storedCategory)", source)
        self.assertIn("storedCategory = newValue?.rawValue ?? \"\"", source)

    def test_apps_category_is_restored_from_a_stable_raw_value(self):
        source = APPS.read_text()
        self.assertIn('@SceneStorage("store.apps.category") private var storedCategory = ""', source)
        self.assertIn("AppCategory(rawValue: storedCategory)", source)
        self.assertIn("storedCategory = newValue?.rawValue ?? \"\"", source)

    def test_today_and_apps_clear_only_categories_removed_from_a_loaded_catalog(self):
        for source in (TODAY.read_text(), APPS.read_text()):
            with self.subTest(file="storefront"):
                self.assertIn("restoreAvailableCategoryIfNeeded()", source)
                self.assertIn("!sourceStore.catalog.entries.isEmpty", source)
                self.assertIn("!sourceStore.catalog.availableCategories.contains(selectedCategory)", source)

    def test_today_category_accessibility_identifiers_are_locale_independent(self):
        source = TODAY.read_text()
        self.assertIn('identifier: "today.category.all"', source)
        self.assertIn('identifier: "today.category.\\(category.rawValue)"', source)

    def test_apps_category_accessibility_identifiers_remain_stable(self):
        source = APPS.read_text()
        self.assertIn('identifier: "store.category.all"', source)
        self.assertIn('identifier: "store.category.\\(category.rawValue)"', source)


if __name__ == "__main__":
    unittest.main()
