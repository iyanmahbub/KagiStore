"""Regression contracts for scalable source provenance aggregation."""

from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]


class CatalogProvenanceIndexTests(unittest.TestCase):
    def test_merge_tracks_source_membership_with_a_set(self):
        source = (ROOT / "KagiStoreKit/Sources/Sources/Repository/SourceCatalog.swift").read_text(encoding="utf-8")
        self.assertIn("var mergedSourceIDs: [String: Set<URL>]", source)
        self.assertIn("mergedSourceIDs[identifier, default: []].insert(source.id).inserted", source)
        self.assertNotIn("existing.sources.contains(source.id)", source)

    def test_merge_reserves_capacity_from_feed_app_counts(self):
        source = (ROOT / "KagiStoreKit/Sources/Sources/Repository/SourceCatalog.swift").read_text(encoding="utf-8")
        self.assertIn("let appCapacity = sources.reduce(0) { $0 + $1.apps.count }", source)
        self.assertIn("merged.reserveCapacity(appCapacity)", source)
        self.assertIn("order.reserveCapacity(appCapacity)", source)

    def test_duplicate_same_feed_publications_preserve_unique_source_order(self):
        tests = (ROOT / "KagiStoreKit/Tests/Sources/StorefrontCatalogTests.swift").read_text(encoding="utf-8")
        self.assertIn("testDuplicatePublicationsFromOneFeedDoNotDuplicateSourceProvenance", tests)
        self.assertIn("[firstURL, secondURL]", tests)


if __name__ == "__main__":
    unittest.main()
