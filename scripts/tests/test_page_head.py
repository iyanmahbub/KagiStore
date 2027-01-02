"""What every page's `<head>` promises: shareable metadata and a real policy.

GitHub Pages serves static files and sets no response headers, so three things a
hardened site normally does with headers have to be done in markup instead — the
content policy, the referrer policy, and the social-card URLs. Each is easy to get
subtly wrong (a relative `og:image` is silently dropped by every link unfurler, a
policy with no `script-src` does not restrict scripts), so each is asserted here
for all 44 pages rather than for the page someone happened to check.
"""

from __future__ import annotations

import re
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent.parent
SITE = REPO_ROOT / "docs" / "website"
ORIGIN = "https://iyanmahbub.github.io/KagiStore"


def pages() -> list[Path]:
    return sorted(SITE.glob("*.html"))


def text(page: Path) -> str:
    return page.read_text(encoding="utf-8")


def meta(document: str, key: str) -> str:
    """Return the content of a `<meta name|property="key">`, or an empty string."""
    for pattern in (rf'<meta property="{re.escape(key)}" content="([^"]*)"',
                    rf'<meta name="{re.escape(key)}" content="([^"]*)"'):
        found = re.search(pattern, document)
        if found:
            return found.group(1)
    return ""


def policy(document: str) -> dict[str, str]:
    match = re.search(
        r'<meta http-equiv="Content-Security-Policy" content="([^"]*)"', document)
    if not match:
        return {}
    directives: dict[str, str] = {}
    for part in match.group(1).split(";"):
        pieces = part.strip().split()
        if pieces:
            directives[pieces[0]] = " ".join(pieces[1:])
    return directives


class ShareMetadataTests(unittest.TestCase):
    def test_every_page_has_an_absolute_social_url_matching_its_canonical(self) -> None:
        for page in pages():
            document = text(page)
            canonical = re.search(r'<link rel="canonical" href="([^"]+)"', document)
            self.assertIsNotNone(canonical, page.name)
            self.assertEqual(meta(document, "og:url"), canonical.group(1), page.name)
            self.assertTrue(meta(document, "og:url").startswith(ORIGIN), page.name)

    def test_every_social_image_is_an_absolute_https_url(self) -> None:
        for page in pages():
            document = text(page)
            for key in ("og:image", "twitter:image"):
                value = meta(document, key)
                self.assertTrue(value.startswith("https://"), f"{page.name}: {key}={value}")
                self.assertIn(ORIGIN, value, f"{page.name}: {key}")

    def test_a_shared_card_carries_a_title_and_a_description(self) -> None:
        for page in pages():
            document = text(page)
            for key in ("og:title", "og:description", "twitter:title", "twitter:description"):
                self.assertTrue(meta(document, key).strip(), f"{page.name}: {key} empty")


class ContentPolicyTests(unittest.TestCase):
    def test_every_page_states_a_policy(self) -> None:
        for page in pages():
            directives = policy(text(page))
            self.assertTrue(directives, f"{page.name} has no content policy")
            for directive in ("default-src", "script-src", "object-src", "base-uri",
                              "form-action", "connect-src", "img-src"):
                self.assertIn(directive, directives, f"{page.name}: {directive}")

    def test_scripts_are_restricted_to_the_site_itself(self) -> None:
        for page in pages():
            directives = policy(text(page))
            self.assertEqual(directives.get("script-src"), "'self'", page.name)
            self.assertEqual(directives.get("default-src"), "'self'", page.name)
            self.assertEqual(directives.get("object-src"), "'none'", page.name)
            self.assertNotIn("unsafe-eval", text(page), page.name)

    def test_no_page_ships_an_inline_script_that_the_policy_would_block(self) -> None:
        for page in pages():
            for body in re.findall(r"<script(?![^>]*\bsrc=)[^>]*>(.*?)</script>",
                                   text(page), re.S):
                self.assertFalse(body.strip(), f"{page.name} has an inline script")

    def test_every_page_states_a_referrer_policy(self) -> None:
        for page in pages():
            self.assertEqual(meta(text(page), "referrer"),
                             "strict-origin-when-cross-origin", page.name)

    def test_the_policy_matches_the_scripts_the_pages_load(self) -> None:
        """Every `<script src>` is same-origin, which is what `script-src 'self'` says."""
        for page in pages():
            for source in re.findall(r'<script[^>]*\bsrc="([^"]+)"', text(page)):
                self.assertFalse(source.startswith(("http://", "https://", "//")),
                                 f"{page.name}: {source}")


if __name__ == "__main__":  # pragma: no cover
    unittest.main()
