"""Regression contracts for pending Sources navigation from the Apps tab."""

from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]


class AppsPendingSourcesNavigationTests(unittest.TestCase):
    def test_pending_sources_uses_the_root_profile_hub_presentation_route(self):
        source = (ROOT / "KagiStore/Features/Store/Apps/AppsCatalogView.swift").read_text()
        self.assertIn("if environment.pendingSourcesOpen", source)
        self.assertIn("environment.pendingSourcesOpen = false", source)
        self.assertIn("environment.profileRequest = ProfileSheetRequest(target: .sources)", source)

    def test_no_unpresented_source_sheet_state_remains(self):
        source = (ROOT / "KagiStore/Features/Store/Apps/AppsCatalogView.swift").read_text()
        self.assertNotIn("showSourceSheet", source)
        self.assertNotIn("$showSourceSheet", source)

    def test_root_shell_owns_profile_request_sheet(self):
        source = (ROOT / "KagiStore/App/Navigation/RootTabView.swift").read_text()
        self.assertIn(".sheet(item: $environment.profileRequest)", source)
        self.assertIn("profileDestination(request.target, tool: request.tool)", source)

    def test_existing_empty_state_sources_action_uses_same_route(self):
        source = (ROOT / "KagiStore/Features/Store/Apps/AppsCatalogView.swift").read_text()
        self.assertGreaterEqual(source.count("ProfileSheetRequest(target: .sources)"), 2)


if __name__ == "__main__":
    unittest.main()
