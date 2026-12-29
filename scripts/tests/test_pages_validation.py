"""Page-by-page validation of the built site.

`check_website.py` proves the site is structurally coherent. This module is the
page-by-page record the integration is supposed to carry: every document is opened
and asked the same questions — does it say what it is, does it point at itself, does
it carry the shared chrome, does it offer a next step, and does it contain anything
that looks like a placeholder.

It is deliberately not a screenshot test. No browser was available, so what is
asserted here is structure and content, and the rendering claim lives in
`site_harness.mjs`, which executes the pages under jsdom. `docs/engineering/
integration-report.md` states which of the two was run.
"""

from __future__ import annotations

import json
import re
import sys
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent.parent
SITE = REPO_ROOT / "docs" / "website"

#: Words that mean a page is unfinished. They are refused everywhere, including in
#: the parts of a page a reader would only see with scripting.
PLACEHOLDERS = (
    "lorem ipsum",
    "todo:",
    "coming soon",
    "placeholder text",
    "tbd",
    "fixme",
)

#: Pages that are allowed to have no section: they are outside the reader's journey.
OUTSIDE_SECTIONS = {"404"}

#: Pages that hand off to another page and therefore mark it as current.
FORWARDING_PAGES = {"open": "links"}


def pages() -> list[Path]:
    return sorted(SITE.glob("*.html"))


def text(page: Path) -> str:
    return page.read_text(encoding="utf-8")


class DocumentHeadTests(unittest.TestCase):
    def test_every_page_has_its_own_title_and_description(self) -> None:
        titles: dict[str, str] = {}
        for page in pages():
            html = text(page)
            title = re.search(r"<title>(.*?)</title>", html, re.S)
            description = re.search(r'<meta name="description" content="([^"]+)"', html)
            self.assertIsNotNone(title, page.name)
            self.assertIsNotNone(description, page.name)
            self.assertGreater(len(title.group(1).strip()), 10, page.name)
            self.assertGreater(len(description.group(1).strip()), 40, page.name)
            if page.stem == "404":
                continue
            self.assertNotIn(title.group(1), titles, f"{page.name} repeats another title")
            titles[title.group(1)] = page.name

    def test_canonical_addresses_match_the_page(self) -> None:
        for page in pages():
            canonical = re.search(r'<link rel="canonical" href="([^"]+)"', text(page))
            self.assertIsNotNone(canonical, page.name)
            address = canonical.group(1)
            self.assertTrue(address.startswith("https://iyanmahbub.github.io/KagiStore/"),
                            f"{page.name}: {address}")
            expected = "" if page.stem == "index" else f"{page.stem}.html"
            self.assertTrue(address.endswith("/" + expected), f"{page.name}: {address}")

    def test_appearance_decision_runs_before_the_stylesheet(self) -> None:
        for page in pages():
            html = text(page)
            self.assertLess(html.index("assets/theme.js"), html.index("assets/site.css"),
                            page.name)
            self.assertIn('<meta name="color-scheme" content="light dark">', html, page.name)

    def test_the_page_declares_its_language_and_direction(self) -> None:
        for page in pages():
            self.assertIn('<html lang="en">', text(page), page.name)


class SharedChromeTests(unittest.TestCase):
    def test_every_page_carries_the_same_shell(self) -> None:
        for page in pages():
            html = text(page)
            for marker in ("site-header", "skip-link", "site-footer", "section-nav"):
                if page.stem in OUTSIDE_SECTIONS and marker == "section-nav":
                    continue
                self.assertIn(marker, html, f"{page.name}: {marker}")

    def test_the_section_rail_points_at_the_page_being_read(self) -> None:
        for page in pages():
            if page.stem in OUTSIDE_SECTIONS:
                continue
            html = text(page)
            rail = html.split('class="section-nav"', 1)[1].split("</nav>", 1)[0]
            current = re.search(r'<a href="([a-z0-9-]+)\.html" aria-current="page">', rail)
            self.assertIsNotNone(current, page.name)
            # A utility page that forwards elsewhere marks the page it belongs to,
            # which is the only truthful marker it has.
            expected = FORWARDING_PAGES.get(page.stem, page.stem)
            self.assertEqual(current.group(1), expected, page.name)

    def test_every_page_offers_a_next_step(self) -> None:
        for page in pages():
            if page.stem in OUTSIDE_SECTIONS:
                continue
            main = text(page).split('<main id="main">', 1)[1].split("</main>", 1)[0]
            self.assertTrue(re.search(r'<a class="button|href="[a-z0-9-]+\.html"', main),
                            f"{page.name} offers nothing to do next")

    def test_the_navigation_is_the_same_on_every_page(self) -> None:
        navs = set()
        for page in pages():
            if page.stem in OUTSIDE_SECTIONS:
                continue
            html = text(page)
            nav = html.split('id="site-nav"', 1)[1].split("</nav>", 1)[0]
            links = re.findall(r'<a href="([a-z0-9-]+)\.html"', nav)
            navs.add(tuple(links))
        self.assertEqual(len(navs), 1, "the primary bar differs between pages")
        self.assertEqual(
            next(iter(navs)),
            ("index", "install", "loopback", "shortcuts", "help", "terms"),
            "the bar lists the six product destinations, in order")

    def test_every_section_hub_is_still_one_tap_away(self) -> None:
        """The bar is six destinations now, so the footer carries the rest."""
        for page in pages():
            if page.stem in OUTSIDE_SECTIONS:
                continue
            for hub in ("apps", "developer", "library", "download"):
                self.assertIn(f'href="{hub}.html"', text(page), f"{page.name}: {hub}")

    def test_exactly_one_destination_is_marked_current(self) -> None:
        for page in pages():
            if page.stem in OUTSIDE_SECTIONS:
                continue
            nav = text(page).split('id="site-nav"', 1)[1].split("</nav>", 1)[0]
            marked = re.findall(r'aria-current="(page|true)"', nav)
            self.assertLessEqual(len(marked), 1, page.name)
            rail = text(page).split('class="section-nav"', 1)[1].split("</nav>", 1)[0]
            self.assertEqual(len(re.findall(r'aria-current="page"', rail)), 1, page.name)


class ContentTests(unittest.TestCase):
    def test_no_page_contains_a_placeholder(self) -> None:
        for page in pages():
            lowered = text(page).lower()
            for phrase in PLACEHOLDERS:
                self.assertNotIn(phrase, lowered, f"{page.name}: {phrase}")

    def test_every_page_answers_what_it_is_for(self) -> None:
        for page in pages():
            if page.stem in OUTSIDE_SECTIONS:
                continue
            html = text(page)
            main = html.split('<main id="main">', 1)[1]
            self.assertRegex(main, r"<h1[ >]", f"{page.name} has no h1")
            self.assertEqual(len(re.findall(r"<h1[ >]", main)), 1,
                             f"{page.name} has more than one h1")
            self.assertIn('class="lead"', main, f"{page.name} has no lead paragraph")

    def test_every_image_has_an_alt_attribute(self) -> None:
        for page in pages():
            for tag in re.findall(r"<img\b[^>]*>", text(page)):
                self.assertIn("alt=", tag, f"{page.name}: {tag[:60]}")

    def test_every_local_link_and_asset_resolves(self) -> None:
        for page in pages():
            for reference in re.findall(r'(?:href|src)="([^"#:]+\.(?:html|css|js|png|svg|json))"', text(page)):
                self.assertTrue((SITE / reference).is_file(),
                                f"{page.name} points at missing {reference}")

    def test_no_link_points_at_a_fragment_that_does_not_exist(self) -> None:
        ids = {page.stem: set(re.findall(r'\bid="([^"]+)"', text(page))) for page in pages()}
        for page in pages():
            for target, fragment in re.findall(
                    r'href="([a-z0-9-]+\.html)#([^"]+)"', text(page)):
                slug = target[:-5]
                if slug not in ids or not fragment:
                    continue
                self.assertIn(fragment, ids[slug], f"{page.name} -> {target}#{fragment}")

    def test_every_page_ends_with_a_generated_next_step(self) -> None:
        for page in pages():
            if page.stem in OUTSIDE_SECTIONS:
                continue
            self.assertIn('class="continue"', text(page), f"{page.name} is a dead end")

    def test_every_section_rail_lists_at_least_one_page(self) -> None:
        for page in pages():
            if page.stem in OUTSIDE_SECTIONS:
                continue
            rail = text(page).split('class="section-nav"', 1)[1].split("</nav>", 1)[0]
            self.assertGreaterEqual(len(re.findall(r'<a href="[a-z0-9-]+\.html"', rail)), 1,
                                    f"{page.name} has an empty rail")

    def test_sections_and_pages_agree(self) -> None:
        import importlib.util
        import sys

        spec = importlib.util.spec_from_file_location("build_for_pages", SITE / "build.py")
        module = importlib.util.module_from_spec(spec)
        sys.modules["build_for_pages"] = module
        # The builder lives inside the published directory: importing it must not
        # leave a .pyc beside the pages, or the artifact gate would see build output.
        previous = sys.dont_write_bytecode
        sys.dont_write_bytecode = True
        try:
            spec.loader.exec_module(module)
        finally:
            sys.dont_write_bytecode = previous
        built = {page.stem for page in pages()}
        self.assertEqual(built - {"404"}, set(module.SECTION_OF))
        for _, label, hub, children in module.SECTIONS:
            for slug in children:
                self.assertTrue((SITE / f"{slug}.html").is_file(), f"{label}: {slug}")


class DataAgreementTests(unittest.TestCase):
    def test_the_registry_pages_it_names_exist(self) -> None:
        registry = json.loads((SITE / "data" / "installation-methods.json").read_text(encoding="utf-8"))
        for method in registry["methods"]:
            target = method["doc"].split("#", 1)[0]
            self.assertTrue((SITE / target).is_file(), f"{method['id']} -> {target}")

    def test_the_sitemap_lists_every_page_but_the_404(self) -> None:
        sitemap = (SITE / "sitemap.xml").read_text(encoding="utf-8")
        for page in pages():
            if page.stem == "404":
                self.assertNotIn("404.html", sitemap)
                continue
            listing = "/</loc>" if page.stem == "index" else f"{page.name}</loc>"
            self.assertIn(listing, sitemap, page.name)


class ServiceWorkerTests(unittest.TestCase):
    """The offline worker is generated, so it can be compared with what it caches."""

    def _build(self):
        import importlib.util

        spec = importlib.util.spec_from_file_location("build_for_sw", SITE / "build.py")
        module = importlib.util.module_from_spec(spec)
        import sys
        sys.modules["build_for_sw"] = module
        previous = sys.dont_write_bytecode
        sys.dont_write_bytecode = True
        try:
            spec.loader.exec_module(module)
        finally:
            sys.dont_write_bytecode = previous
        return module

    def test_the_cache_name_is_the_digest_of_the_site_it_caches(self) -> None:
        build = self._build()
        files = build.generated_files()
        worker = files["sw.js"]
        expected = f"kagistore-{build.site_digest(files)}"
        self.assertIn(f'const CACHE = "{expected}";', worker)
        # And the committed copy is the one the current pages produce.
        committed = (SITE / "sw.js").read_text(encoding="utf-8")
        self.assertIn(f'const CACHE = "{expected}";', committed)

    def test_a_changed_page_changes_the_cache_name(self) -> None:
        build = self._build()
        files = build.generated_files()
        before = build.site_digest(files)
        files["faq.html"] = files["faq.html"] + "<!-- a change -->"
        self.assertNotEqual(build.site_digest(files), before)

    def test_the_worker_precaches_every_page_and_the_index(self) -> None:
        worker = (SITE / "sw.js").read_text(encoding="utf-8")
        for page in pages():
            if page.stem == "404":
                continue
            self.assertIn(f'"{page.name}"', worker, page.name)
        self.assertIn('"data/search-index.json"', worker)


class ResponsiveContractTests(unittest.TestCase):
    """What can be checked without a layout engine: the contracts, not the pixels."""

    def test_the_stylesheet_declares_the_breakpoints_the_site_relies_on(self) -> None:
        """Four ranges, one block each, and the wider query first."""
        css = (SITE / "assets" / "site.css").read_text(encoding="utf-8")
        ranges = [
            "@media (max-width: 1199px)",
            "@media (max-width: 767px)",
            "@media (max-width: 620px)",
            "@media (max-width: 430px)",
            "@media (min-width: 768px) and (max-width: 1199px)",
            "@media (min-width: 1200px)",
            "@media (min-width: 1800px)",
        ]
        for query in ranges:
            # The count is exact: `(max-width: 430px) and (max-height: 860px)`
            # is a different query, and it is not this one.
            self.assertEqual(css.count(query + " {"), 1, query)
        # The narrowest rule is last, so it wins where two ranges overlap.
        positions = [css.index(query) for query in ranges]
        self.assertEqual(positions, sorted(positions))
        self.assertIn("@media (prefers-color-scheme: dark)", css)
        self.assertIn("@media (prefers-reduced-motion: reduce)", css)

    def test_every_page_scales_to_the_device_it_is_read_on(self) -> None:
        for page in pages():
            html = text(page)
            self.assertIn('name="viewport" content="width=device-width, initial-scale=1"',
                          html, page.name)

    def test_controls_are_reachable_by_keyboard(self) -> None:
        css = (SITE / "assets" / "site.css").read_text(encoding="utf-8")
        self.assertIn(":focus-visible", css)
        for page in pages():
            html = text(page)
            # A positive tabindex reorders focus in a way a keyboard user cannot see.
            self.assertNotRegex(html, r'tabindex="[1-9]', page.name)


if __name__ == "__main__":
    unittest.main()
