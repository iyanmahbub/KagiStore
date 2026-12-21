"""Unit tests for scripts/generate_feed.py."""

from __future__ import annotations

import importlib.util
import json
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]


def _load_module(name: str, path: Path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


generate_feed = _load_module("generate_feed",
                             REPO_ROOT / "scripts" / "generate_feed.py")


class BuildFeedTests(unittest.TestCase):
    def test_feed_shape(self) -> None:
        feed = generate_feed.build_feed(
            version="2.3.4",
            date="2026-12-18T00:00:00Z",
            size=1234,
            sha256="ab12")
        self.assertEqual(feed["identifier"], "app.kagistore.ios.feed")
        app = feed["apps"][0]
        self.assertEqual(app["bundleIdentifier"], "app.kagistore.ios")
        self.assertEqual(app["version"], "2.3.4")
        self.assertEqual(app["size"], 1234)
        self.assertEqual(app["sha256"], "ab12")
        self.assertTrue(app["downloadURL"].endswith("/KagiStore.ipa"))
        self.assertIn("releases", app["downloadURL"])
        self.assertTrue(app["iconURL"].startswith("https://"))
        self.assertEqual(feed["news"][0]["title"], "KagiStore 2.3.4 is out")

    def test_render_is_deterministic(self) -> None:
        first = generate_feed.render(generate_feed.build_feed("1.0.0", "d", 0, ""))
        second = generate_feed.render(generate_feed.build_feed("1.0.0", "d", 0, ""))
        self.assertEqual(first, second)
        self.assertTrue(first.endswith("\n"))
        parsed = json.loads(first)
        self.assertIn("apps", parsed)


class MainTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self._original = generate_feed.FEED_PATH
        generate_feed.FEED_PATH = Path(self._tmp.name) / "source.json"

    def tearDown(self) -> None:
        generate_feed.FEED_PATH = self._original
        self._tmp.cleanup()

    def test_writes_and_checks(self) -> None:
        code = generate_feed.main([
            "--version", "9.9.9",
            "--date", "2026-12-18T00:00:00Z",
        ])
        self.assertEqual(code, 0)
        self.assertTrue(generate_feed.FEED_PATH.exists())

        # Same inputs → check passes.
        code = generate_feed.main([
            "--version", "9.9.9",
            "--date", "2026-12-18T00:00:00Z",
            "--check",
        ])
        self.assertEqual(code, 0)

    def test_check_detects_drift(self) -> None:
        generate_feed.main(["--version", "1.0.0", "--date", "2026-01-01T00:00:00Z"])
        code = generate_feed.main([
            "--version", "2.0.0",
            "--date", "2026-01-01T00:00:00Z",
            "--check",
        ])
        self.assertEqual(code, 1)

    def test_changelog_version_fallback(self) -> None:
        version = generate_feed.version_from_changelog()
        self.assertRegex(version, r"^\d+\.\d+\.\d+$")

    def test_check_ignores_date_only_changes(self) -> None:
        """``--check`` compares content, not the clock."""
        generate_feed.main([
            "--version", "3.0.0",
            "--date", "2026-01-01T00:00:00Z",
        ])
        code = generate_feed.main([
            "--version", "3.0.0",
            "--date", "2026-06-30T12:34:56Z",
            "--check",
        ])
        self.assertEqual(code, 0)

    def test_check_without_a_written_feed_reports_drift(self) -> None:
        code = generate_feed.main([
            "--version", "1.2.3",
            "--date", "2026-01-01T00:00:00Z",
            "--check",
        ])
        self.assertEqual(code, 1, "a missing feed can never pass --check")

    def test_changelog_reader_uses_topmost_heading_or_default(self) -> None:
        original_root = generate_feed.REPO_ROOT
        try:
            with tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                generate_feed.REPO_ROOT = root
                self.assertEqual(generate_feed.version_from_changelog(),
                                 "1.0.0", "no changelog means the default")
                (root / "CHANGELOG.md").write_text(
                    "## [4.5.6] - 2026-01-01\n\n## [1.2.3] - 2025-01-01\n",
                    encoding="utf-8")
                self.assertEqual(generate_feed.version_from_changelog(),
                                 "4.5.6", "the topmost heading wins")
        finally:
            generate_feed.REPO_ROOT = original_root


class RealFeedTests(unittest.TestCase):
    def test_committed_feed_matches_generator_defaults(self) -> None:
        """docs/website/source.json must be a valid, current feed."""
        feed_path = REPO_ROOT / "docs" / "website" / "source.json"
        feed = json.loads(feed_path.read_text(encoding="utf-8"))
        self.assertEqual(feed["identifier"], "app.kagistore.ios.feed")
        self.assertTrue(feed["apps"], "feed must list the app")
        app = feed["apps"][0]
        self.assertEqual(app["bundleIdentifier"], "app.kagistore.ios")
        self.assertIn("releases/latest/download", app["downloadURL"])


if __name__ == "__main__":
    unittest.main()
