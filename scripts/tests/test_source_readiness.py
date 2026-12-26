"""Contract tests for the source readiness counts and their wiring.

Swift is read as text: these hold the shape of the rule and where it is shown, not that the
arithmetic ran.
"""

from __future__ import annotations

import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent.parent
READINESS = (REPO_ROOT / "KagiStoreKit" / "Sources" / "Sources" / "Repository"
             / "SourceReadiness.swift")
STORE = REPO_ROOT / "KagiStore" / "App" / "State" / "SourceStore.swift"
VIEW = REPO_ROOT / "KagiStore" / "Features" / "Store" / "Sources" / "SourcesView.swift"
TESTS = (REPO_ROOT / "KagiStoreKit" / "Tests" / "Sources" / "SourceReadinessTests.swift")


class SourceReadinessTests(unittest.TestCase):
    def setUp(self) -> None:
        self.source = READINESS.read_text(encoding="utf-8")

    def test_it_counts_packages_rather_than_apps(self) -> None:
        self.assertIn("for version in app.versions {", self.source)
        self.assertIn("for link in version.links {", self.source)
        self.assertIn("packages += 1", self.source)

    def test_only_a_usable_sha256_counts_as_a_digest(self) -> None:
        self.assertIn("DownloadIntegrityPolicy.isSHA256(", self.source)
        self.assertIn("digests += 1", self.source)

    def test_an_app_with_no_checksum_never_reports_verified(self) -> None:
        self.assertIn("case empty", self.source)
        self.assertIn("guard packageCount > 0 else { return .empty }", self.source)
        self.assertIn("if digestCount == 0 { return .unverifiable }", self.source)

    def test_the_summary_cannot_promise_more_than_the_feed_offers(self) -> None:
        self.assertIn('"No package publishes a SHA-256"', self.source)
        self.assertIn("packages publish a SHA-256", self.source)
        self.assertIn("will not be downloaded", self.source)

    def test_the_store_rebuilds_readiness_with_the_catalog(self) -> None:
        store = STORE.read_text(encoding="utf-8")
        self.assertIn("@Published private(set) var sourceReadiness: [URL: SourceReadiness]",
                      store)
        self.assertLess(
            store.index("catalog = updatedCatalog"),
            store.index("sourceReadiness = SourceReadiness.evaluateAll(updatedCatalog.sources)"))

    def test_the_source_row_shows_the_count_without_a_redesign(self) -> None:
        view = VIEW.read_text(encoding="utf-8")
        self.assertIn("sourceStore.sourceReadiness[record.feedURL]", view)
        self.assertIn("readiness.summary", view)
        self.assertIn("readiness.warning ?? ", view)

    def test_the_rule_has_its_own_tests(self) -> None:
        source = TESTS.read_text(encoding="utf-8")
        self.assertGreaterEqual(source.count("func test"), 7)
        self.assertIn("testDigestsAreCountedPerLinkNotPerApp", source)
        self.assertIn("testASourceThatShipsNoDigestsIsUnverifiable", source)

    def test_the_catalog_badge_names_the_missing_digest(self) -> None:
        self.assertIn("public var verificationBadge: String?", self.source)
        self.assertIn('"No SHA-256"', self.source)
        self.assertIn("newestVersionPublishesDigest ? nil :", self.source)

    def test_both_catalogs_reach_the_badge_through_the_shared_row(self) -> None:
        row = (REPO_ROOT / "KagiStore" / "Features" / "Store" / "Today"
               / "StoreComponents.swift").read_text(encoding="utf-8")
        self.assertIn("entry.verificationBadge", row)
        self.assertIn("color: Theme.warning", row)
        self.assertIn("publishes no SHA-256", row)
        for path in ("KagiStore/Features/Store/Apps/AppsCatalogView.swift",
                     "KagiStore/Features/Games/GamesCatalogView.swift"):
            view = (REPO_ROOT / path).read_text(encoding="utf-8")
            self.assertIn("StoreAppRow(entry: entry)", view, path)

    def test_the_badge_does_not_claim_installation(self) -> None:
        row = (REPO_ROOT / "KagiStore" / "Features" / "Store" / "Today"
               / "StoreComponents.swift").read_text(encoding="utf-8")
        start = row.index("struct StoreAppRow")
        block = row[start:row.index("\nstruct ", start + 10)]
        for claim in ("Installed", "installed"):
            self.assertNotIn(claim, block)

    def test_the_stage_one_refusals_are_still_intact(self) -> None:
        store = STORE.read_text(encoding="utf-8")
        self.assertIn("func noteDownloadRefusal(", store)
        self.assertIn("downloadRefusals", store)
        view = VIEW.read_text(encoding="utf-8")
        self.assertIn('Text("Not downloaded")', view)
        self.assertIn("sourceStore.dismissDownloadRefusals()", view)


if __name__ == "__main__":
    unittest.main()
