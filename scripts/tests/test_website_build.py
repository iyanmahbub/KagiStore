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
    # The builder lives in the directory Pages publishes. Importing it with
    # bytecode caching on would drop a `.pyc` into the deploy tree, which the
    # artifact gate (rightly) refuses; the suite must not fix its own tests by
    # leaving build output behind.
    dont_write = sys.dont_write_bytecode
    sys.dont_write_bytecode = True
    try:
        spec.loader.exec_module(module)
    finally:
        sys.dont_write_bytecode = dont_write
    return module


build = _load()

PAGE_SLUGS = [page.slug for page in build.PAGES]

#: Pages that exist to be reached from outside the site. `open.html` takes a link
#: from a chat app and forwards it to the app; nothing on the site should point at
#: it, so the shared-chrome rule does not apply.
UNLINKED_SLUGS = {"open"}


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

    def test_every_page_marks_one_page_and_at_most_one_destination(self):
        # The rail names the page. The bar names a product destination: the page
        # itself when the page is a destination, the entry that stands for its
        # section otherwise, and nothing at all for a section the bar does not
        # carry (Discover, Signing & Developer, Manage, Download).
        for page in build.PAGES:
            html = build.render(page)
            if page.slug == "404":
                continue
            rail = re.findall(r'<a href="[a-z0-9-]+\.html" aria-current="page">', html)
            self.assertEqual(len(rail), 1, page.slug)
            nav = html.split('id="site-nav"', 1)[1].split("</nav>", 1)[0]
            marks = nav.count('aria-current="page"') + nav.count('aria-current="true"')
            self.assertLessEqual(marks, 1, page.slug)
            self.assertEqual(
                marks, 0 if build.section_for(page.slug) in ("discover", "developer", "manage", "download")
                else 1, page.slug)


    def test_wizard_and_install_selector_collect_all_route_specific_readiness_facts(self):
        build_source = (SITE_ROOT / "build.py").read_text(encoding="utf-8")
        wizard = (SITE_ROOT / "wizard.html").read_text(encoding="utf-8")
        install = (SITE_ROOT / "install.html").read_text(encoding="utf-8")
        for field in ("testFlightBuildReady", "adHocProfileReady",
                      "adHocIdentityReady", "adHocDeliveryReady"):
            with self.subTest(field=field):
                self.assertIn(f'name="{field}"', build_source)
                self.assertIn(f'name="{field}"', wizard)
        for attribute in ("data-selector-testflight-build-ready",
                          "data-selector-adhoc-profile-ready",
                          "data-selector-adhoc-identity-ready",
                          "data-selector-adhoc-delivery-ready"):
            self.assertIn(attribute, install)

    def test_every_available_route_is_written_out_with_its_expected_results(self):
        registry = json.loads(
            (SITE_ROOT / "data" / "installation-methods.json").read_text(encoding="utf-8"))
        install = (SITE_ROOT / "install.html").read_text(encoding="utf-8")
        for method in registry["methods"]:
            self.assertIn(f'id="method-{method["id"]}"', install, method["id"])
            guide = method["guide"]
            if method["status"] == "unavailable":
                # A refused route still explains itself, but offers nothing to do.
                self.assertNotIn(f'id="method-{method["id"]}"', "")
                card = install.split(f'id="method-{method["id"]}"', 1)[1].split("</article>", 1)[0]
                self.assertIn("No steps to follow", card, method["id"])
                self.assertIn(guide["limits"][0].split(";")[0][:30], card, method["id"])
                continue
            for action in guide["actions"]:
                self.assertIn(action["do"][:40], install, method["id"])
                self.assertIn(action["expect"][:40], install, method["id"])
                self.assertIn(action["ifFails"][:40], install, method["id"])
            self.assertIn(guide["verify"][0][:40], install, method["id"])

    def test_the_install_page_orders_each_routes_steps(self):
        install = (SITE_ROOT / "install.html").read_text(encoding="utf-8")
        card = install.split('id="method-development-build"', 1)[1].split("</article>", 1)[0]
        headings = re.findall(r"<h4>(\d)\. ", card)
        self.assertEqual(headings, ["1", "2", "3", "4"])

    def test_every_content_page_belongs_to_exactly_one_section(self):
        children = [slug for _, _, _, slugs in build.SECTIONS for slug in slugs]
        self.assertEqual(len(children), len(set(children)), "a page is in two sections")
        self.assertEqual(
            set(children), {page.slug for page in build.PAGES} - {"404"},
            "a page is missing from every section, or listed but not built")
        for _, _, hub, slugs in build.SECTIONS:
            self.assertIn(hub, slugs, "a section's hub is not one of its pages")

    def test_no_page_hard_codes_a_host_outside_branding(self):
        for page in build.PAGES:
            html = build.render(page)
            for host in re.findall(r'https?://([A-Za-z0-9.-]+)', html):
                # example.com appears only inside the sample source JSON.
                # apps.apple.com is Apple's own storefront: a prerequisite app is
                # linked there so it can be downloaded in one tap, and nothing a
                # page claims about KagiStore is ever served from it.
                # raw.githubusercontent.com serves the same repository, so the
                # mirror command on the install page points at bytes this project
                # publishes — it is a fallback for a filtered network, not a
                # second distributor.
                self.assertIn(host, {
                    "github.com",
                    "docs.github.com",
                    "iyanmahbub.github.io",
                    "raw.githubusercontent.com",
                    "apps.apple.com",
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


    def test_github_asset_digest_alone_never_marks_a_release_verified(self):
        script = (SITE_ROOT / "assets" / "site.js").read_text(encoding="utf-8")
        self.assertNotIn("releaseFromGitHub", script)
        self.assertIn("committed release registry is the authority", script)
        self.assertIn("local()", script)

    def test_computerless_bootstrapper_gates_package_download_on_verified_release(self):
        html = build.render(
            next(page for page in build.PAGES if page.slug == "bootstrapper"))
        self.assertIn("data-release-gated-download", html)
        self.assertIn("data-release-gated-note", html)
        self.assertNotIn("releases/latest/download/KagiStore.ipa", html)
        self.assertIn("GitHub asset URL alone is not proof", html)



    def test_terminal_handoff_warns_against_pasting_apple_credentials(self):
        html = build.render(
            next(page for page in build.PAGES if page.slug == "bootstrapper"))
        self.assertIn("Never paste an Apple ID password", html)
        self.assertIn("two-factor", html)

    def test_computerless_page_hands_the_ipa_to_the_existing_signer(self):
        html = build.render(
            next(page for page in build.PAGES if page.slug == "bootstrapper"))
        self.assertIn("Hand it to the existing signer", html)
        self.assertIn("the terminal", html)
        self.assertNotIn("Open it in KagiStore", html)

    def test_computerless_copy_requires_an_existing_signer_and_package(self):
        html = build.render(
            next(page for page in build.PAGES if page.slug == "bootstrapper"))
        self.assertIn("A terminal can fetch and inspect files", html)
        self.assertIn("An existing signer and a verified package", html)




    def test_wizard_distinguishes_route_readiness_from_install_success(self):
        html = build.render(next(page for page in build.PAGES if page.slug == "wizard"))
        self.assertIn("installation receipt", html)
        self.assertIn("appears on the Home Screen", html)

    def test_wizard_treats_unverified_install_facts_as_not_ready(self):
        html = build.render(next(page for page in build.PAGES if page.slug == "wizard"))
        self.assertIn("answer no", html)
        self.assertIn("SHA-256 digest alone do not", html)

    def test_wizard_package_handoff_is_gated_by_the_verified_release_registry(self):
        html = build.render(next(page for page in build.PAGES if page.slug == "wizard"))
        self.assertIn("data-release-gated-download", html)
        self.assertIn("data-release-gated-note", html)
        self.assertIn("data-release-status", html)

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
                if slug == "404" or slug in UNLINKED_SLUGS:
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
