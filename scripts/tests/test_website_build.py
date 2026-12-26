"""Tests for the site builder: shared chrome, navigation and freshness."""

from __future__ import annotations

import importlib.util
import json
import re
import sys
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent.parent
SITE_ROOT = REPO_ROOT / "docs" / "website"


def _load():
    spec = importlib.util.spec_from_file_location(
        "kagistore_site_build", SITE_ROOT / "build.py")
    module = importlib.util.module_from_spec(spec)
    sys.modules["kagistore_site_build"] = module
    spec.loader.exec_module(module)
    return module


build = _load()

PAGE_SLUGS = [page.slug for page in build.PAGES]


def has_verified_release() -> bool:
    """True when the site's release metadata claims a verified artifact."""
    path = SITE_ROOT / "data" / "releases.json"
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        return False
    return any(
        release.get("status") == "verified"
        and release.get("artifacts")
        and all(artifact.get("verified") is True
                and str(artifact.get("sha256", ""))
                and str(artifact.get("url", "")).startswith("https://")
                for artifact in release["artifacts"])
        for release in data.get("releases", [])
    )


class PageSetTests(unittest.TestCase):
    def test_expected_pages_exist(self):
        for slug in (
            "index", "download", "install", "releases",
            "docs", "sources", "faq", "support", "404",
        ):
            self.assertIn(slug, PAGE_SLUGS)

    def test_slugs_are_unique(self):
        self.assertEqual(len(PAGE_SLUGS), len(set(PAGE_SLUGS)))

    def test_titles_and_descriptions_are_unique_and_non_empty(self):
        for attribute in ("title", "description"):
            values = [getattr(page, attribute) for page in build.PAGES]
            self.assertTrue(all(value.strip() for value in values), attribute)
            self.assertEqual(len(values), len(set(values)), attribute)

    def test_every_page_is_committed(self):
        for slug in PAGE_SLUGS:
            self.assertTrue((SITE_ROOT / f"{slug}.html").is_file(), slug)


class RenderedShellTests(unittest.TestCase):
    def test_rendering_is_deterministic(self):
        for page in build.PAGES:
            self.assertEqual(build.render(page), build.render(page), page.slug)

    def test_each_page_declares_itself_canonical(self):
        for page in build.PAGES:
            html = build.render(page)
            canonical = re.search(r'<link rel="canonical" href="([^"]+)"', html)
            self.assertIsNotNone(canonical, page.slug)
            self.assertTrue(canonical.group(1).startswith("https://"), page.slug)
            self.assertTrue(
                canonical.group(1).endswith(
                    "/" if page.slug == "index" else f"/{page.slug}.html"),
                page.slug)

    def test_only_the_active_page_is_marked_current(self):
        # The 404 page belongs to no navigation entry, so it marks nothing.
        for page in build.PAGES:
            html = build.render(page)
            expected = 0 if page.slug == "404" else 1
            self.assertEqual(html.count('aria-current="page"'), expected, page.slug)

    def test_no_page_hard_codes_a_host_outside_branding(self):
        for page in build.PAGES:
            html = build.render(page)
            for host in re.findall(r'https?://([A-Za-z0-9.-]+)', html):
                # example.com appears only inside the sample source JSON.
                self.assertIn(host, {
                    "github.com",
                    "iyanmahbub.github.io",
                    "example.com",
                }, f"{page.slug} links to {host}")

    def test_no_page_offers_an_install_link_that_is_not_published(self):
        for page in build.PAGES:
            html = build.render(page)
            # The scheme may be explained in prose, but no page may offer a
            # clickable handoff before a package for it exists.
            self.assertEqual(
                html.count('href="itms-services'), 0,
                f"{page.slug} offers an OTA handoff link")
            if 'data-branding-href="otaURL"' in html:
                self.assertTrue(
                    has_verified_release(),
                    f"{page.slug} offers an OTA install link with no verified release")

    def test_no_page_carries_secret_shaped_text(self):
        for page in build.PAGES:
            html = build.render(page).lower()
            for marker in ("begin rsa private key", "begin private key",
                           "password:", "api_key", "client_secret"):
                self.assertNotIn(marker, html, page.slug)


class DownloadOfferTests(unittest.TestCase):
    """The download page must not offer a package it cannot point at."""

    def download_page(self) -> str:
        return build.render(
            next(page for page in build.PAGES if page.slug == "download"))

    def test_primary_button_is_gated_by_release_metadata(self):
        html = self.download_page()
        self.assertIn("data-release-gated-download", html)
        self.assertIn("data-release-gated-note", html)

    def test_primary_button_does_not_link_to_a_guessed_package(self):
        html = self.download_page()
        start = html.index("data-release-gated-download")
        opening = html[html.rindex("<a ", 0, start):start]
        self.assertNotIn("ipaURL", opening)
        self.assertIn('href="releases.html"', opening)

    def test_the_site_script_only_promotes_verified_artifacts(self):
        script = (SITE_ROOT / "assets" / "site.js").read_text(encoding="utf-8")
        self.assertIn("verifiedIpa", script)
        self.assertIn('artifact.kind === "ipa"', script)
        self.assertIn("artifact.verified === true", script)
        self.assertIn('link.setAttribute("href", "releases.html")', script)


class GeneratedExtrasTests(unittest.TestCase):
    def test_sitemap_lists_every_page_but_the_404(self):
        sitemap = build.render_sitemap()
        for page in build.PAGES:
            expected = build.canonical_url(page.slug)
            if page.slug == "404" or not expected:
                self.assertNotIn(f"<loc>{expected}</loc>", sitemap, page.slug)
            else:
                self.assertIn(f"<loc>{expected}</loc>", sitemap, page.slug)

    def test_sitemap_urls_are_absolute(self):
        for location in re.findall(r"<loc>([^<]+)</loc>", build.render_sitemap()):
            self.assertTrue(location.startswith("https://"), location)

    def test_robots_points_at_the_sitemap(self):
        robots = build.render_robots()
        self.assertIn("User-agent: *", robots)
        self.assertIn("Sitemap: https://", robots)
        self.assertTrue(robots.strip().endswith("sitemap.xml"))

    def test_generated_files_are_committed_and_current(self):
        for name, rendered in build.generated_files().items():
            committed = (SITE_ROOT / name).read_text(encoding="utf-8")
            self.assertEqual(committed, rendered, name)


class FreshnessTests(unittest.TestCase):
    def test_committed_pages_are_current(self):
        for page in build.PAGES:
            committed = (SITE_ROOT / f"{page.slug}.html").read_text(encoding="utf-8")
            self.assertEqual(committed, build.render(page), page.slug)

    def test_check_mode_reports_success_for_current_pages(self):
        self.assertEqual(build.main(["build.py", "--check"]), 0)


class SharedChromeTests(unittest.TestCase):
    def test_navigation_links_every_page_from_every_page(self):
        for page in build.PAGES:
            html = build.render(page)
            for slug in PAGE_SLUGS:
                if slug == "404":
                    continue
                self.assertIn(f'href="{slug}.html"', html, f"{page.slug} -> {slug}")

    def test_footer_is_identical_across_pages(self):
        footers = set()
        for page in build.PAGES:
            html = build.render(page)
            start = html.index('<footer class="site-footer"')
            footers.add(html[start:])
        self.assertEqual(len(footers), 1)


if __name__ == "__main__":
    unittest.main()
