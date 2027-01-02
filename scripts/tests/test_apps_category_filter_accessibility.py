"""Stable accessibility contracts for the Apps category filter rail."""

from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]


class AppsCategoryFilterAccessibilityTests(unittest.TestCase):
    def test_all_and_each_category_have_stable_identifiers(self):
        source = (ROOT / "KagiStore/Features/Store/Apps/AppsCatalogView.swift").read_text()
        self.assertIn('identifier: "store.category.all"', source)
        self.assertIn('identifier: "store.category.\\(category.rawValue)"', source)
        self.assertIn("ForEach(sourceStore.catalog.availableCategories, id: \\.self)", source)

    def test_category_chip_exposes_selection_and_identifier(self):
        source = (ROOT / "KagiStore/Features/Store/Today/StoreComponents.swift").read_text()
        self.assertIn("var identifier: String? = nil", source)
        self.assertIn(".accessibilityAddTraits(isSelected ? .isSelected : [])", source)
        self.assertIn('.accessibilityIdentifier(identifier ?? "store.category.\\(title)")', source)

    def test_category_filter_tap_keeps_toggle_to_all_behavior(self):
        source = (ROOT / "KagiStore/Features/Store/Apps/AppsCatalogView.swift").read_text()
        self.assertIn('storedCategory = selectedCategory == category ? "" : category.rawValue', source)
        self.assertIn('storedCategory = ""', source)
        self.assertIn("AppCategory(rawValue: storedCategory)", source)
