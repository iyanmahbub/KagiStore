"""Accessibility contracts for the five native root destinations."""

from __future__ import annotations

import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
ROOT_TAB_VIEW = REPO_ROOT / "KagiStore/App/Navigation/RootTabView.swift"


class RootTabAccessibilityTests(unittest.TestCase):
    def test_every_root_destination_has_a_stable_accessibility_identifier(self) -> None:
        source = ROOT_TAB_VIEW.read_text(encoding="utf-8")
        for tab in ("today", "games", "apps", "library", "search"):
            with self.subTest(tab=tab):
                self.assertIn(f"case {tab}", source)
        self.assertIn('item.accessibilityIdentifier = "root.tab.\\(tab.rawValue)"', source)

    def test_native_tab_item_exposes_its_localized_accessibility_label(self) -> None:
        source = ROOT_TAB_VIEW.read_text(encoding="utf-8")
        factory = source.split("private func tabBarItem(for tab: RootTab, index: Int)", 1)[1]
        factory = factory.split("private func installHostIfNeeded", 1)[0]
        self.assertIn("item.accessibilityLabel = tab.title", factory)
        self.assertIn("item.accessibilityIdentifier =", factory)

    def test_lazy_placeholder_and_host_share_the_same_tab_item_factory(self) -> None:
        source = ROOT_TAB_VIEW.read_text(encoding="utf-8")
        self.assertIn("placeholder.tabBarItem = tabBarItem(for: tab, index: index)", source)
        self.assertIn("host.tabBarItem = tabBarItem(for: tab, index: index)", source)
