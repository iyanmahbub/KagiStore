"""Root-domain source resolution and the category fallback.

Pasting `https://repository.apptesters.org` used to fail: a source is a JSON
document, and a website is not one. The resolver's candidate order and the
category heuristic that keeps Games from staying empty after a single source are
both restated here, then the Swift files are pinned to the same shapes.
"""

from __future__ import annotations

import re
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent.parent
KIT = REPO_ROOT / "KagiStoreKit" / "Sources"
RESOLVER = KIT / "Sources" / "Repository" / "SourceEndpointResolver.swift"
HEURISTIC = KIT / "Sources" / "Repository" / "CatalogCategoryHeuristic.swift"
CATALOG = KIT / "Sources" / "Repository" / "SourceCatalog.swift"
STORE_APP = KIT / "Shared" / "Models" / "StoreApp.swift"
SOURCE_STORE = REPO_ROOT / "KagiStore" / "App" / "State" / "SourceStore.swift"

WELL_KNOWN = [
    "repo.json",
    "apps.json",
    "index.json",
    "altstore.json",
    "esign.json",
    "feed.json",
]

GAME_TOKENS = [
    "retroarch",
    "dolphin",
    "delta",
    "ppsspp",
    "utm",
    "melonx",
    "game",
    "emulator",
    "arcade",
    "rpg",
]

SEPARATORS = [" ", ".", "-", "_", "/", ":", "(", ")", ","]


def read(path: Path) -> str:
    return path.read_text(encoding="utf-8")


def is_site_root(url: str) -> bool:
    """Mirror of `SourceEndpointResolver.isSiteRoot`."""
    without_scheme = url.split("://", 1)[-1]
    path = without_scheme.partition("/")[2]
    if "?" in path or "#" in path:
        return False
    last = path.rsplit("/", 1)[-1]
    return "." not in last


def candidates(url: str) -> list[str]:
    """Mirror of `SourceEndpointResolver.candidates`."""
    if not is_site_root(url):
        return [url]
    base = url if url.endswith("/") else url + "/"
    result = [url]
    for path in WELL_KNOWN:
        candidate = base + path
        if candidate not in result:
            result.append(candidate)
    return result


def token_match(haystack: str, tokens: list[str]) -> bool:
    for token in tokens:
        if haystack == token:
            return True
        for separator in SEPARATORS:
            if token + separator in haystack or separator + token in haystack:
                return True
    return False


def classify(bundle_identifier: str, name: str, subtitle: str = "") -> str:
    """Mirror of `CatalogCategoryHeuristic.category`."""
    haystack = " ".join([bundle_identifier, name, subtitle]).lower()
    if token_match(haystack, GAME_TOKENS):
        return "games"
    if token_match(haystack, ["tweak", "theme", "widget", "icon", "jailbreak"]):
        return "customization"
    if token_match(haystack, ["player", "video", "music", "photo", "camera"]):
        return "media"
    if token_match(haystack, ["utility", "tools", "manager", "file"]):
        return "utilities"
    return "other"


class CandidateTests(unittest.TestCase):
    def test_root_gets_the_well_known_paths(self):
        for url in (
            "https://repository.apptesters.org",
            "https://repository.apptesters.org/",
        ):
            with self.subTest(url=url):
                tried = candidates(url)
                self.assertEqual(tried[0], url, "the address given is tried first")
                for path in WELL_KNOWN:
                    self.assertIn(
                        "https://repository.apptesters.org/" + path, tried)

    def test_a_document_url_is_not_probed(self):
        for url in (
            "https://example.com/repo.json",
            "https://example.com/nested/feed.json",
            "https://example.com/repo.json?channel=beta",
        ):
            with self.subTest(url=url):
                self.assertEqual(candidates(url), [url])

    def test_path_without_a_dot_is_a_site(self):
        self.assertTrue(is_site_root("https://example.com/store"))
        self.assertFalse(is_site_root("https://example.com/store/apps.json"))


class HeuristicTests(unittest.TestCase):
    def test_emulators_are_games(self):
        for bundle, name in (
            ("org.libretro.RetroArch", "RetroArch"),
            ("com.utmapp.UTM", "UTM"),
            ("me.melonx", "MelonX"),
            ("com.example.ppsspp", "PPSSPP"),
            ("com.example.delta", "Delta"),
            ("com.example.dolphin", "Dolphin"),
        ):
            with self.subTest(bundle=bundle):
                self.assertEqual(classify(bundle, name), "games")

    def test_declared_categories_are_not_overruled(self):
        # The Swift side only consults the heuristic for `.other`.
        self.assertIn(
            "if app.category != .other { return app.category }",
            read(HEURISTIC))

    def test_unrelated_apps_stay_other(self):
        self.assertEqual(classify("com.example.notes", "Notes"), "other")


class SwiftWiringTests(unittest.TestCase):
    def test_well_known_paths_match(self):
        source = read(RESOLVER)
        listed = re.findall(r'"([a-z]+\.json)"', source)
        self.assertEqual(sorted(set(listed)), sorted(WELL_KNOWN))

    def test_source_store_tries_every_candidate(self):
        source = read(SOURCE_STORE)
        self.assertIn("SourceEndpointResolver.candidates(for: url)", source)
        self.assertIn("advertisedFeedURL", source)
        self.assertIn("alternateFeedURL", source)

    def test_catalog_files_unclaimed_apps_by_the_heuristic(self):
        source = read(CATALOG)
        self.assertIn("CatalogCategoryHeuristic.category(for: entry.app)", source)

    def test_unknown_feed_categories_become_games(self):
        source = read(STORE_APP)
        block = source.split("public init(normalizing raw: String)", 1)[1]
        block = block.split("\n}", 1)[0].lower()
        for word in ("emulator", "arcade", "action", "rpg"):
            with self.subTest(word=word):
                self.assertIn(f'"{word}"', block)


class SourceManagementEmptyStateTests(unittest.TestCase):
    """The empty message must describe the active source-list filter."""

    def test_empty_all_sources_and_empty_favorites_are_distinct(self):
        source = read(REPO_ROOT / "KagiStore" / "Features" / "Store" / "Sources" / "SourcesView.swift")
        self.assertIn('favoritesOnly\n                                ? "No favorites yet', source)
        self.assertIn(': "No sources yet. Add a feed URL or discover sources on GitHub."', source)
        self.assertIn('favoritesOnly ? "sources.empty.favorites" : "sources.empty.all"', source)


class SourceRowAccessibilityTests(unittest.TestCase):
    """Source-row actions expose usable touch targets and contextual names."""

    def test_favorite_and_actions_controls_have_44_point_targets(self):
        source = read(REPO_ROOT / "KagiStore" / "Features" / "Store" / "Sources" / "SourcesView.swift")
        row = source.split("struct SourceRow", 1)[1]
        favorite = row.split("Button {", 1)[1].split("Menu {", 1)[0]
        self.assertIn(".frame(width: 44, height: 44)", favorite)
        self.assertIn("Add \\(record.displayName) to favorites", favorite)
        self.assertIn("Remove \\(record.displayName) from favorites", favorite)
        menu = row.split('Image(systemName: "ellipsis.circle")', 1)[1].split(".accessibilityLabel", 1)[0]
        self.assertIn(".frame(width: 44, height: 44)", menu)
        self.assertIn('Actions for \\(record.displayName)', row)


if __name__ == "__main__":
    unittest.main()
