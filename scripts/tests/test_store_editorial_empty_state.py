"""Shared storefront empty-state action accessibility and touch-target contracts."""

from __future__ import annotations

import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
EMPTY_STATE = ROOT / "KagiStore/DesignSystem/Components/StoreEditorialEmptyState.swift"


class StoreEditorialEmptyStateTests(unittest.TestCase):
    def test_actions_have_platform_minimum_touch_targets(self) -> None:
        source = EMPTY_STATE.read_text(encoding="utf-8")
        action = source.split("ForEach(actions) { action in", 1)[1]
        self.assertIn(".frame(minHeight: 44)", action)
        self.assertIn(".contentShape(Rectangle())", action)

    def test_action_accessibility_label_uses_visible_title(self) -> None:
        source = EMPTY_STATE.read_text(encoding="utf-8")
        action = source.split("ForEach(actions) { action in", 1)[1]
        self.assertIn(".accessibilityLabel(LocalizedStringKey(action.title))", action)
        self.assertIn('.accessibilityIdentifier("empty.action.\(action.id)")', action)

    def test_existing_prominent_and_secondary_visual_styles_are_preserved(self) -> None:
        source = EMPTY_STATE.read_text(encoding="utf-8")
        self.assertIn("action.isProminent ? Color.white : Color.white.opacity(0.16)", source)
        self.assertIn(".foregroundStyle(action.isProminent ? Theme.accent : Color.white)", source)
        self.assertIn(".background(Theme.appStoreGradient)", source)
