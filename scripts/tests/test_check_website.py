"""Unit tests for scripts/check_website.py."""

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


check_website = _load_module("check_website", REPO_ROOT / "scripts" / "check_website.py")

MINIMAL_BRANDING = {
    "displayName": "KagiStore",
    "bundleIdentifier": "app.kagistore.ios",
}

MINIMAL_FEED = {
    "name": "KagiStore",
    "identifier": "app.kagistore.ios.feed",
    "apps": [
        {
            "name": "KagiStore",
            "bundleIdentifier": "app.kagistore.ios",
            "version": "1.0.0",
            "downloadURL": "https://github.com/iyanmahbub/KagiStore/releases/latest/download/KagiStore.ipa",
        }
    ],
    "news": [],
}


class FixtureSite(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.root = Path(self._tmp.name)
        self._original_root = check_website.REPO_ROOT
        self._original_site = check_website.SITE_ROOT
        check_website.REPO_ROOT = self.root
        check_website.SITE_ROOT = self.root / "website"
        check_website.SITE_ROOT.mkdir(parents=True)
        branding = check_website.SITE_ROOT / "assets" / "branding.json"
        branding.parent.mkdir(parents=True, exist_ok=True)
        branding.write_text(json.dumps(MINIMAL_BRANDING), encoding="utf-8")

    def tearDown(self) -> None:
        check_website.REPO_ROOT = self._original_root
        check_website.SITE_ROOT = self._original_site
        self._tmp.cleanup()

    def write(self, relative: str, content: str) -> Path:
        path = check_website.SITE_ROOT / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content, encoding="utf-8")
        return path


class RequiredFileTests(FixtureSite):
    def test_missing_files_are_reported(self) -> None:
        problems = check_website.check_required_files()
        self.assertTrue(any("index.html" in problem for problem in problems))

    def test_complete_site_passes(self) -> None:
        for name in check_website.REQUIRED_FILES:
            if name.endswith(".png"):
                self.write(name, "png")
            else:
                self.write(name, "x")
        self.assertEqual(check_website.check_required_files(), [])


class LinkTests(FixtureSite):
    def test_broken_local_link_is_reported(self) -> None:
        self.write("index.html", '<a href="missing.html">x</a>')
        problems = check_website.check_links()
        self.assertTrue(any("broken local link" in p for p in problems))

    def test_valid_local_link_passes(self) -> None:
        self.write("target.html", "<h1>ok</h1>")
        self.write("index.html", '<a href="target.html">x</a><img src="assets/favicon.png">')
        # the image reference is missing on purpose
        (check_website.SITE_ROOT / "assets").mkdir(exist_ok=True)
        (check_website.SITE_ROOT / "assets" / "favicon.png").write_bytes(b"png")
        self.assertEqual(check_website.check_links(), [])

    def test_external_and_anchor_links_are_skipped(self) -> None:
        self.write("index.html",
                   '<a href="https://example.com">e</a><a href="#top">a</a>')
        self.assertEqual(check_website.check_links(), [])

    def test_stale_root_website_link_is_rejected(self) -> None:
        self.write("index.html", '<a href="../website/index.html">old</a>')
        problems = check_website.check_links()
        self.assertTrue(any("stale root website link" in p for p in problems))

    def test_localhost_link_is_rejected(self) -> None:
        self.write("index.html", '<script src="http://localhost:8080/app.js"></script>')
        problems = check_website.check_links()
        self.assertTrue(any("localhost" in p for p in problems))


class SourceFeedTests(FixtureSite):
    def test_valid_feed_passes(self) -> None:
        self.write("source.json", json.dumps(MINIMAL_FEED))
        self.assertEqual(check_website.check_source_feed(), [])

    def test_missing_keys_are_reported(self) -> None:
        self.write("source.json", json.dumps({"name": "x"}))
        problems = check_website.check_source_feed()
        self.assertTrue(any("missing key 'apps'" in p for p in problems))

    def test_http_download_url_is_rejected(self) -> None:
        feed = json.loads(json.dumps(MINIMAL_FEED))
        feed["apps"][0]["downloadURL"] = "http://insecure.example.com/a.ipa"
        self.write("source.json", json.dumps(feed))
        problems = check_website.check_source_feed()
        self.assertTrue(any("must be https" in p for p in problems))

    def test_non_release_download_url_is_rejected(self) -> None:
        feed = json.loads(json.dumps(MINIMAL_FEED))
        feed["apps"][0]["downloadURL"] = "https://example.com/random.a.ipa"
        self.write("source.json", json.dumps(feed))
        problems = check_website.check_source_feed()
        self.assertTrue(any("should point at releases" in p for p in problems))

    def test_malformed_json_is_reported(self) -> None:
        self.write("source.json", "{not json")
        problems = check_website.check_source_feed()
        self.assertTrue(any("does not parse" in p for p in problems))


class RealSiteTests(unittest.TestCase):
    """The real website must pass every check."""

    def test_repository_site_passes(self) -> None:
        problems = (check_website.check_required_files()
                    + check_website.check_links()
                    + check_website.check_source_feed())
        self.assertEqual(problems, [])


if __name__ == "__main__":
    unittest.main()
