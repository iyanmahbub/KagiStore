"""Regression contracts for app-detail recommendation navigation."""

from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]
DETAIL = ROOT / "KagiStore/Features/Store/AppDetails/AppDetailsView.swift"


class AppDetailRecommendationNavigationTests(unittest.TestCase):
    def test_recommendations_push_into_the_existing_navigation_stack(self):
        source = DETAIL.read_text()
        self.assertEqual(source.count("NavigationLink {"), 2)
        self.assertEqual(
            source.count("AppDetailsView(app: entry.app, embedsNavigationStack: false)"),
            2,
        )

    def test_recommendation_details_do_not_create_a_nested_navigation_stack(self):
        source = DETAIL.read_text()
        self.assertIn("private let embedsNavigationStack: Bool", source)
        self.assertIn("if embedsNavigationStack {", source)
        self.assertIn("NavigationStack {\n                detailContent", source)
        self.assertIn("AppDetailsView(app: entry.app, embedsNavigationStack: false)", source)

    def test_both_recommendation_rails_preserve_source_provenance(self):
        source = DETAIL.read_text()
        self.assertIn("private func preferredSourceFeedURL(for entry: SourceCatalog.Entry) -> URL?", source)
        self.assertIn("entry.sources.contains(selectedSourceFeedURL)", source)
        self.assertIn("Set(sources.map(\\.id))", source)
        self.assertEqual(source.count("initialSourceFeedURL: preferredSourceFeedURL(for: entry)"), 2)

    def test_nested_recommendation_sheet_state_is_removed(self):
        source = DETAIL.read_text()
        self.assertNotIn("selectedRecommendation", source)
        self.assertNotIn(".sheet(item: $selectedRecommendation)", source)

    def test_both_recommendation_rails_keep_their_existing_labels(self):
        source = DETAIL.read_text()
        self.assertIn('SectionHeader(title: "More from \\(app.developerName ?? "Developer")")', source)
        self.assertIn('SectionHeader(title: "You Might Also Like")', source)
        self.assertIn('.accessibilityLabel("View recommended app, \\(entry.app.name)")', source)


if __name__ == "__main__":
    unittest.main()
