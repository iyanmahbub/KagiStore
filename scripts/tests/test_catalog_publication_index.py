"""Regression contracts for indexed exact-publication lookup."""

from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]


class CatalogPublicationIndexTests(unittest.TestCase):
    def test_publication_lookup_uses_prebuilt_bundle_and_version_index(self):
        source = (ROOT / "KagiStoreKit/Sources/Sources/Repository/SourceCatalog.swift").read_text(encoding="utf-8")
        self.assertIn("private let publicationIndex: [PublicationLookupKey: [Publication]]", source)
        self.assertIn("publicationsByKey[key, default: []].append(", source)
        self.assertIn("Publication(", source)
        method = source.split("public func publications(bundleIdentifier: String, versionString: String)", 1)[1].split("/// Publications for one selected release track", 1)[0]
        self.assertIn("publicationIndex[", method)
        self.assertIn("PublicationLookupKey(", method)
        self.assertNotIn("sources.enumerated()", method)

    def test_track_filtering_uses_indexed_results_and_channel(self):
        source = (ROOT / "KagiStoreKit/Sources/Sources/Repository/SourceCatalog.swift").read_text(encoding="utf-8")
        self.assertIn(".filter { $0.version.channel == version.channel }", source)

    def test_link_deduplication_uses_hash_membership_and_keeps_signed_urls_out_of_identity(self):
        source = (ROOT / "KagiStoreKit/Sources/Sources/Repository/SourceCatalog.swift").read_text(encoding="utf-8")
        self.assertIn("seenChecksums.contains(PackageChecksumKey(platform: link.platform, checksum: checksum))", source)
        self.assertIn("seenFallbacksWithoutChecksum.contains(fallback)", source)
        self.assertIn("seenFallbacks.contains(fallback)", source)
        self.assertIn("recordDiscriminator: \"\\(sourceIndex).\\(appIndex).\\(versionIndex).\\(linkIndex)\"", source)
        self.assertIn("testIndexedPublicationsPreserveTrackFilteringFeedOrderAndLinkDeduplication", (ROOT / "KagiStoreKit/Tests/Sources/StorefrontCatalogTests.swift").read_text(encoding="utf-8"))


if __name__ == "__main__":
    unittest.main()
