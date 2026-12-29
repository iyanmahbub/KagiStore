"""Shared storefront section-header layout and accessibility contracts."""

from __future__ import annotations

import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
COMPONENTS = ROOT / "KagiStore/DesignSystem/Components/Components.swift"


class StoreSectionHeaderTests(unittest.TestCase):
    def test_section_headers_share_a_minimum_vertical_rhythm(self) -> None:
        source = COMPONENTS.read_text(encoding="utf-8")
        header = source.split("struct SectionHeader: View {", 1)[1].split(
            "/// Empty-state placeholder", 1
        )[0]
        self.assertIn(".frame(minHeight: 44, alignment: .center)", header)

    def test_trailing_action_has_a_full_touch_target_and_visible_label(self) -> None:
        source = COMPONENTS.read_text(encoding="utf-8")
        header = source.split("struct SectionHeader: View {", 1)[1].split(
            "/// Empty-state placeholder", 1
        )[0]
        self.assertIn(".frame(minHeight: 44)", header)
        self.assertIn(".contentShape(Rectangle())", header)
        self.assertIn(".accessibilityLabel(LocalizedStringKey(actionTitle))", header)

    def test_action_keeps_plain_native_text_treatment(self) -> None:
        source = COMPONENTS.read_text(encoding="utf-8")
        header = source.split("struct SectionHeader: View {", 1)[1].split(
            "/// Empty-state placeholder", 1
        )[0]
        self.assertIn(".buttonStyle(.plain)", header)
        self.assertIn(".font(.subheadline)", header)
