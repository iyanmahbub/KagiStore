"""Regression contracts for app-detail deep-link source preselection."""

from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]


class AppDetailSourcePreselectionTests(unittest.TestCase):
    def test_games_observes_atomic_request_changes_while_detail_is_pending(self):
        source = (ROOT / "KagiStore/Features/Games/GamesCatalogView.swift").read_text()
        self.assertIn(".onChange(of: environment.pendingAppDetailRequest)", source)
        self.assertIn("schedulePendingNavigation()", source)

    def test_apps_and_games_apply_source_url_before_presenting_detail(self):
        for relative_path in (
            "KagiStore/Features/Store/Apps/AppsCatalogView.swift",
            "KagiStore/Features/Games/GamesCatalogView.swift",
        ):
            with self.subTest(view=relative_path):
                source = (ROOT / relative_path).read_text()
                self.assertIn("selectedAppSourceFeedURL = request.sourceURL", source)
                self.assertIn("selectedApp = entry.app", source)

    def test_both_detail_sheets_receive_the_preselected_source(self):
        for relative_path in (
            "KagiStore/Features/Store/Apps/AppsCatalogView.swift",
            "KagiStore/Features/Games/GamesCatalogView.swift",
        ):
            with self.subTest(view=relative_path):
                source = (ROOT / relative_path).read_text()
                self.assertIn(
                    "AppDetailsView(app: app, initialSourceFeedURL: selectedAppSourceFeedURL)",
                    source,
                )
                self.assertIn("if app == nil { selectedAppSourceFeedURL = nil }", source)

    def test_request_also_selects_its_root_tab(self):
        source = (ROOT / "KagiStore/App/Environment/AppEnvironment.swift").read_text()
        request = source[source.index("func requestAppDetail"):source.index("/// Called only after")]
        self.assertIn("guard tab == .apps || tab == .games else { return }", request)
        self.assertIn("pendingRoute = tab == .games ? .games : .apps", request)

    def test_search_delegates_root_routing_to_the_environment(self):
        source = (ROOT / "KagiStore/Features/Search/SearchView.swift").read_text()
        open_method = source[source.index("private func open(_ result: SearchResult)"):source.index("private var recentsSection")]
        self.assertIn("environment.requestAppDetail(bundleIdentifier: bundleIdentifier, sourceURL: result.sourceID, tab: .apps)", open_method)
        self.assertIn("environment.requestAppDetail(bundleIdentifier: bundleIdentifier, sourceURL: result.sourceID, tab: .games)", open_method)
        self.assertNotIn("environment.pendingRoute = .apps", open_method)
        self.assertNotIn("environment.pendingRoute = .games", open_method)

    def test_request_publishes_bundle_source_and_target_as_one_value(self):
        source = (ROOT / "KagiStore/App/Environment/AppEnvironment.swift").read_text()
        request = source[source.index("func requestAppDetail"):source.index("/// Called only after")]
        self.assertIn("pendingAppDetailRequest = AppDetailNavigationRequest(", request)
        self.assertIn("bundleIdentifier: bundleIdentifier", request)
        self.assertIn("sourceURL: sourceURL", request)
        self.assertIn("tab: tab", request)
        self.assertNotIn("pendingAppSourceURL =", request)
        self.assertNotIn("pendingAppDetailTab =", request)


if __name__ == "__main__":
    unittest.main()
