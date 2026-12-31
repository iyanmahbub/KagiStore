"""Phase 9 integration gates for the KagiStore website ecosystem.

These checks cover the published surface as one product: generated pages,
installation guidance, release metadata, feeds, PWA cache and bootstrap copies.
They complement the narrower unit checks without requiring an IPA or a live
Apple account.
"""

from __future__ import annotations

import importlib.util
import json
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SITE = ROOT / "docs" / "website"


def load_module(name: str, path: Path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    previous = sys.dont_write_bytecode
    sys.dont_write_bytecode = True
    try:
        spec.loader.exec_module(module)
    finally:
        sys.dont_write_bytecode = previous
    return module


builder = load_module("phase9_website_builder", SITE / "build.py")
website_checks = load_module("phase9_website_checks", ROOT / "scripts" / "check_website.py")


class GeneratedSurfaceTests(unittest.TestCase):
    def test_every_generated_artifact_matches_the_committed_site(self) -> None:
        for relative, expected in builder.generated_files().items():
            with self.subTest(path=relative):
                target = SITE / relative
                self.assertTrue(target.is_file(), f"missing generated artifact: {relative}")
                self.assertEqual(target.read_text(encoding="utf-8"), expected)

    def test_every_published_page_is_in_search_and_sitemap(self) -> None:
        index = json.loads((SITE / "data" / "search-index.json").read_text(encoding="utf-8"))
        indexed = {entry["slug"] for entry in index["pages"]}
        expected = {page.slug for page in builder.PAGES} - {"404"}
        self.assertEqual(indexed, expected)

        sitemap = (SITE / "sitemap.xml").read_text(encoding="utf-8")
        for slug in expected:
            with self.subTest(slug=slug):
                self.assertIn(builder.canonical_url(slug), sitemap)
        self.assertNotIn(builder.canonical_url("404"), sitemap)

    def test_service_worker_cache_name_covers_the_generated_site(self) -> None:
        files = builder.generated_files()
        worker = files.pop("sw.js")
        self.assertEqual(
            worker,
            builder.render_service_worker(builder.cache_version(files)),
            "the worker cache digest must change whenever generated site content changes",
        )

    def test_bootstrap_downloads_are_the_generated_repository_scripts(self) -> None:
        generated = builder.render_bootstrap_scripts()
        for relative, content in generated.items():
            with self.subTest(path=relative):
                self.assertEqual((SITE / relative).read_text(encoding="utf-8"), content)


class InstallAndReleaseContractTests(unittest.TestCase):
    def test_every_installation_method_has_a_real_explanatory_page(self) -> None:
        registry = json.loads(
            (SITE / "data" / "installation-methods.json").read_text(encoding="utf-8"))
        install = (SITE / "install.html").read_text(encoding="utf-8")
        for method in registry["methods"]:
            target = method["doc"].split("#", 1)[0]
            with self.subTest(method=method["id"]):
                self.assertTrue((SITE / target).is_file())
                self.assertIn(method["id"], (SITE / target).read_text(encoding="utf-8"))
                self.assertIn(f'id="method-{method["id"]}"', install)
                self.assertIn(method["status"], install)

    def test_only_verified_release_metadata_reaches_download_feeds(self) -> None:
        releases = json.loads((SITE / "data" / "releases.json").read_text(encoding="utf-8"))
        source = json.loads((SITE / "source.json").read_text(encoding="utf-8"))
        alternate = json.loads((SITE / "app-repo.json").read_text(encoding="utf-8"))
        for release in releases["releases"]:
            for artifact in release["artifacts"]:
                if artifact.get("verified") is True:
                    self.assertEqual(release["status"], "verified")
                    self.assertTrue(str(artifact.get("url", "")).startswith("https://"))
                    self.assertTrue(builder._is_digest(str(artifact.get("sha256", "")).lower()))

        expected = builder.render_alt_store_source()
        self.assertEqual(source, json.loads(expected))
        self.assertEqual(alternate, json.loads(expected))
        selected = builder.published_artifact(builder.latest_release())
        manifest = builder.render_ota_manifest()
        if selected:
            self.assertTrue(selected["verified"])
            self.assertNotIn("intentionally has no install item", manifest)
        else:
            self.assertIn("<array/>", manifest)

    def test_all_website_validation_layers_accept_the_committed_tree(self) -> None:
        checks = (
            website_checks.check_required_files,
            website_checks.check_page_shells,
            website_checks.check_links,
            website_checks.check_source_feed,
            website_checks.check_javascript,
            website_checks.check_no_inline_secrets,
            website_checks.check_control_labels,
            website_checks.check_manifest,
            website_checks.check_service_worker,
            website_checks.check_languages,
            website_checks.check_bootstrap_copies,
        )
        for check in checks:
            with self.subTest(check=check.__name__):
                self.assertEqual(check(), [], f"{check.__name__} reported website defects")


if __name__ == "__main__":
    unittest.main()
