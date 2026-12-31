"""Regression contracts for catalog search and discovery facets."""

from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "KagiStoreKit/Sources/Sources/Repository/SourceCatalog.swift"
SEARCH_SERVICE = ROOT / "KagiStore/Features/Search/SearchQueryService.swift"
SEARCH_VIEW = ROOT / "KagiStore/Features/Search/SearchView.swift"
FILTERS = ROOT / "KagiStore/Features/Search/Filters/SearchFiltersView.swift"
TESTS = ROOT / "KagiStoreKit/Tests/Sources/StorefrontCatalogTests.swift"


class CatalogSearchIndexTests(unittest.TestCase):
    def test_search_documents_are_built_once_in_catalog_order(self):
        source = SOURCE.read_text(encoding="utf-8")
        self.assertIn("private let searchDocuments: [SearchDocument]", source)
        self.assertIn("let documents = sortedEntries.map { SearchDocument(entry: $0, locale: locale) }", source)
        self.assertIn(".map { $0.folding(options: [.caseInsensitive], locale: locale) }", source)

    def test_query_uses_precomputed_fields_and_category_index(self):
        source = SOURCE.read_text(encoding="utf-8")
        method = source.split("public func search(_ query: String, category: AppCategory?)", 1)[1].split("/// Entries restricted to one category", 1)[0]
        self.assertIn("searchDocumentsByCategory[$0]", method)
        self.assertIn("document.matches(normalizedQuery)", method)
        self.assertNotIn("localizedCaseInsensitiveContains", method)

    def test_suggestions_are_preindexed_and_search_service_uses_the_index(self):
        source = SOURCE.read_text(encoding="utf-8")
        service = SEARCH_SERVICE.read_text(encoding="utf-8")
        self.assertIn("searchSuggestionDocuments", source)
        self.assertIn("public func searchSuggestions(", source)
        self.assertIn("excluding identities: Set<String> = []", source)
        self.assertIn("normalizedValue.hasPrefix(normalizedPrefix)", source)
        self.assertIn("catalog.searchSuggestions(", service)
        self.assertNotIn("for entry in catalog.entries", service.split("func suggestions(", 1)[1].split("private func compatibilityMatches", 1)[0])

    def test_result_cache_refreshes_lru_recency_on_hit(self):
        service = SEARCH_SERVICE.read_text(encoding="utf-8")
        self.assertIn("cacheOrder.removeAll { $0 == key }", service)
        self.assertIn("cacheOrder.append(key)", service)

    def test_catalog_facets_are_precomputed_and_intersected(self):
        source = SOURCE.read_text(encoding="utf-8")
        self.assertIn("developerEntriesByKey", source)
        self.assertIn("releaseTrackEntriesByKey", source)
        method = source.split("public func filteredEntries(", 1)[1].split("public func releaseVersion", 1)[0]
        self.assertIn("slices.indices.min", method)
        self.assertIn("requiredIDs.allSatisfy", method)
        self.assertIn("$0.offset != seedIndex", method)
        self.assertIn("availableDevelopers", source)
        self.assertIn("availableReleaseTracks", source)

    def test_search_service_and_view_forward_facets(self):
        service = SEARCH_SERVICE.read_text(encoding="utf-8")
        view = SEARCH_VIEW.read_text(encoding="utf-8")
        filters = FILTERS.read_text(encoding="utf-8")
        self.assertIn("developerFilter: String?", service)
        self.assertIn("releaseTrackFilter: String?", service)
        self.assertIn("catalog.filteredEntries(", service)
        self.assertIn("hasCatalogConstraints", service)
        self.assertIn("hasActiveCatalogFilters", view)
        self.assertIn('SceneStorage("search.developer")', view)
        self.assertIn('SceneStorage("search.releaseTrack")', view)
        self.assertIn('Picker("Developer"', filters)
        self.assertIn('Picker("Release track"', filters)

    def test_swift_regressions_cover_facet_combinations_and_release_selection(self):
        tests = TESTS.read_text(encoding="utf-8")
        self.assertIn("testCatalogFacetFiltersIntersectCategoryDeveloperAndReleaseTrack", tests)
        self.assertIn('developer: " NORTH STUDIO "', tests)
        self.assertIn('releaseVersion(for: alpha, track: "beta")', tests)






    def test_source_search_excludes_url_paths_and_result_ids_hash_private_urls(self):
        sources = (ROOT / "KagiStore/Features/Search/Scopes/Sources/SourcesScopeQuery.swift").read_text()
        service = SEARCH_SERVICE.read_text()
        self.assertIn("contains(feedURL?.host ?? \"\")", sources)
        self.assertNotIn("feedURL?.path", sources)
        self.assertIn("Self.sourceIdentity(url)", service)
        self.assertIn("SHA256.hash(data: Data(url.absoluteString.utf8))", service)

    def test_empty_query_catalog_facets_do_not_include_non_catalog_scopes(self):
        service = SEARCH_SERVICE.read_text()
        self.assertIn("if !term.isEmpty && (scope == .library || scope == .all)", service)
        self.assertIn("if !term.isEmpty && (scope == .sources || scope == .all)", service)
        self.assertIn("if !term.isEmpty && (scope == .certificates || scope == .all)", service)
        self.assertIn("if !term.isEmpty && (scope == .activity || scope == .all)", service)


class SearchActivitySnapshotContractTests(unittest.TestCase):
    def test_activity_projection_is_store_revisioned_not_rebuilt_in_view_body(self):
        download = (ROOT / "KagiStore/App/State/DownloadStore.swift").read_text()
        view = (ROOT / "KagiStore/Features/Search/SearchView.swift").read_text()
        self.assertIn("searchActivityRevision", download)
        self.assertIn("searchActivitySnapshot", download)
        self.assertIn("didSet { rebuildSearchActivitySnapshot() }", download)
        self.assertIn("searchActivitySnapshot", view)
        self.assertIn("searchActivityRevision", view)
        self.assertNotIn("private var activityRecords:", view)
        self.assertNotIn("private var activitySignature:", view)

    def test_activity_projection_excludes_paths_and_raw_diagnostics(self):
        download = (ROOT / "KagiStore/App/State/DownloadStore.swift").read_text()
        start = download.index("private func rebuildSearchActivitySnapshot()")
        end = download.index("private static func searchActivityStatus", start)
        projection = download[start:end]
        self.assertNotIn("destination.path", projection)
        self.assertNotIn("installDiagnostic", projection)
        self.assertIn("sourceProvenance?.feedID.host", projection)



if __name__ == "__main__":
    unittest.main()
