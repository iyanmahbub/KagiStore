"""Regression contracts for the Top Charts row's single-action semantics."""

from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]


class TopChartsInteractionTests(unittest.TestCase):
    def test_each_chart_row_has_one_button_and_no_competing_tap_gesture(self):
        source = (ROOT / "KagiStore/Features/Store/StorefrontSections.swift").read_text()
        row = source.split("private func row(rank: Int, entry: SourceCatalog.Entry) -> some View {", 1)[1]
        row = row.split("\n    }\n}", 1)[0]
        self.assertIn("Button {", row)
        self.assertIn("onSelect(entry.app)", row)
        self.assertNotIn(".onTapGesture", row)
        self.assertIn(".accessibilityElement(children: .ignore)", row)
        self.assertIn('.accessibilityIdentifier("store.topCharts.\\(entry.app.bundleIdentifier)")', row)

    def test_get_pill_is_visual_only_inside_chart_row(self):
        source = (ROOT / "KagiStore/Features/Store/StorefrontSections.swift").read_text()
        self.assertIn("StoreAcquirePill(phase: .get, isInteractive: false)", source)
        chrome = (ROOT / "KagiStore/DesignSystem/Components/StoreNavigationChrome.swift").read_text()
        self.assertIn("var isInteractive: Bool = true", chrome)
        self.assertIn("pillSurface", chrome)
        self.assertIn(".accessibilityHidden(true)", chrome)

    def test_other_acquire_pill_callers_keep_interactive_default(self):
        chrome = (ROOT / "KagiStore/DesignSystem/Components/StoreNavigationChrome.swift").read_text()
        self.assertIn("if isInteractive {", chrome)
        self.assertIn("Button(action: action)", chrome)
        self.assertIn("var isInteractive: Bool = true", chrome)


