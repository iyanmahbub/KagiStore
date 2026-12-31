"""Storefront category-chip accessibility and hit-target contracts."""

from __future__ import annotations

import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
COMPONENTS = ROOT / "KagiStore/Features/Store/Today/StoreComponents.swift"


class StoreCategoryChipTests(unittest.TestCase):
    def test_category_chip_exposes_selected_state_to_accessibility(self) -> None:
        source = COMPONENTS.read_text(encoding="utf-8")
        chip = source.split("struct CategoryChip: View {", 1)[1]
        self.assertIn(".accessibilityLabel(title)", chip)
        self.assertIn(".accessibilityAddTraits(isSelected ? .isSelected : [])", chip)

    def test_category_chip_has_a_minimum_platform_touch_target(self) -> None:
        source = COMPONENTS.read_text(encoding="utf-8")
        chip = source.split("struct CategoryChip: View {", 1)[1]
        self.assertIn(".frame(minHeight: Theme.Control.minimumHitTarget)", chip)
        self.assertIn(".contentShape(Rectangle())", chip)

    def test_category_chip_keeps_its_existing_selected_visual_treatment(self) -> None:
        source = COMPONENTS.read_text(encoding="utf-8")
        chip = source.split("struct CategoryChip: View {", 1)[1]
        self.assertIn("isSelected ? Theme.accent : Theme.cardBackground", chip)
        self.assertIn(".foregroundStyle(isSelected ? .white : .primary)", chip)
