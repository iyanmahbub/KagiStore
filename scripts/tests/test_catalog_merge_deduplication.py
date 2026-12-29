"""Regression contracts for linear-time catalog merge deduplication."""

from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]


class CatalogMergeDeduplicationTests(unittest.TestCase):
    def test_versions_use_hash_membership_instead_of_repeated_array_scans(self):
        source = (ROOT / "KagiStoreKit/Sources/Sources/Repository/SourceCatalog.swift").read_text(encoding="utf-8")
        self.assertIn("var seenVersions = Set(primary.versions)", source)
        self.assertIn("seenVersions.insert(version).inserted", source)
        self.assertNotIn("for version in secondary.versions where !versions.contains(version)", source)

    def test_screenshots_preserve_first_seen_order_with_hash_membership(self):
        source = (ROOT / "KagiStoreKit/Sources/Sources/Repository/SourceCatalog.swift").read_text(encoding="utf-8")
        self.assertIn("var seenScreenshots = Set(primary.screenshots)", source)
        self.assertIn("seenScreenshots.insert(screenshot).inserted", source)
        self.assertIn("screenshots: screenshots,", source)

    def test_swift_regression_covers_duplicates_and_order(self):
        tests = (ROOT / "KagiStoreKit/Tests/Sources/StorefrontCatalogTests.swift").read_text(encoding="utf-8")
        self.assertIn("testCatalogMergeDeduplicatesVersionsAndScreenshotsWithoutChangingFirstSeenOrder", tests)
        self.assertIn("XCTAssertEqual(merged?.screenshots, [firstShot, sharedShot, secondShot])", tests)


if __name__ == "__main__":
    unittest.main()
