"""Source-level contracts for consistent storefront refresh follow-up."""

from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]


def read(path: str) -> str:
    return (ROOT / path).read_text(encoding="utf-8")


class StorefrontRefreshConsistencyTests(unittest.TestCase):
    def test_today_apps_and_games_refresh_update_discovery_after_catalog_refresh(self):
        for path in (
            "KagiStore/Features/Store/Today/TodayView.swift",
            "KagiStore/Features/Store/Apps/AppsCatalogView.swift",
            "KagiStore/Features/Games/GamesCatalogView.swift",
        ):
            with self.subTest(path=path):
                source = read(path)
                refresh = source.split(".refreshable {", 1)[1].split("}", 1)[0]
                self.assertIn("await sourceStore.refreshAll()", refresh)
                self.assertIn("libraryStore.checkForUpdates(catalog: sourceStore.catalog)", refresh)

    def test_shared_retry_banner_updates_library_after_refresh(self):
        source = read("KagiStore/DesignSystem/Components/SourceRefreshBanner.swift")
        self.assertIn("@EnvironmentObject private var libraryStore: LibraryStore", source)
        self.assertIn("await sourceStore.refreshAll()", source)
        self.assertIn("libraryStore.checkForUpdates(catalog: sourceStore.catalog)", source)
        self.assertIn(".disabled(sourceStore.isRefreshing)", source)

    def test_apps_and_games_receive_the_library_store_from_the_root_environment(self):
        for path in (
            "KagiStore/Features/Store/Apps/AppsCatalogView.swift",
            "KagiStore/Features/Games/GamesCatalogView.swift",
        ):
            with self.subTest(path=path):
                self.assertIn("@EnvironmentObject private var libraryStore: LibraryStore", read(path))


if __name__ == "__main__":
    unittest.main()
