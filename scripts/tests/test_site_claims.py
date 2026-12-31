"""Cross-source claims: the site may not state a number the app disagrees with.

The website and the Swift app describe the same limits. Where a page names one — the
weekly App ID allowance, the number of concurrent apps on a free account, the version
floor — this module compares the page with the code and the data file that decide it.
"""

from __future__ import annotations

import json
import re
import sys
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent.parent
SITE = REPO_ROOT / "docs" / "website"


def read(name: str) -> str:
    return (SITE / name).read_text(encoding="utf-8")


class AppIDLimitTests(unittest.TestCase):
    def test_the_page_states_the_limit_the_ledger_enforces(self) -> None:
        swift = (REPO_ROOT / "KagiStoreKit" / "Sources" / "Accounts" / "AppleID" /
                 "AppleIDAppIDUsageLedger.swift").read_text(encoding="utf-8")
        match = re.search(r"weeklyLimit\s*=\s*(\d+)", swift)
        self.assertIsNotNone(match, "the ledger no longer declares a weekly limit")
        limit = int(match.group(1))
        page = read("appids.html")
        # Ten is written out in the heading and as a numeral in the body; both have
        # to be the number the ledger enforces.
        self.assertIn("Ten per week", page)
        self.assertIn(str(limit), page)
        self.assertEqual(limit, 10)

    def test_the_page_states_the_free_concurrency_the_data_publishes(self) -> None:
        data = json.loads((SITE / "data" / "compatibility.json").read_text(encoding="utf-8"))
        concurrent = data["profiles"]["free"]["concurrent_apps"]
        page = read("appids.html")
        self.assertIn("Three apps at once", page)
        self.assertEqual(concurrent, 3)
        self.assertIn(str(concurrent), page)

    def test_the_signing_lifetime_matches_the_data(self) -> None:
        data = json.loads((SITE / "data" / "compatibility.json").read_text(encoding="utf-8"))
        self.assertEqual(data["profiles"]["free"]["lifetime_days"], 7)
        self.assertEqual(data["profiles"]["paid"]["lifetime_days"], 365)
        pairing = read("pairing.html")
        self.assertIn("seven days", read("install.html").lower())
        self.assertIn("iOS 27", pairing)


class RefusedRouteTests(unittest.TestCase):
    def test_the_direct_connection_page_shows_the_registry_card(self) -> None:
        page = read("direct-connection.html")
        self.assertIn('id="method-direct-device-install"', page)
        self.assertIn('data-method-status="unavailable"', page)
        self.assertIn("Nothing yet", page)
        # A page about an unavailable route must not offer to do it.
        self.assertNotIn("install now", page.lower())
        self.assertNotIn("data-ota-cards", page)

    def test_every_route_named_in_the_registry_has_a_page_that_explains_it(self) -> None:
        registry = json.loads(
            (SITE / "data" / "installation-methods.json").read_text(encoding="utf-8"))
        for method in registry["methods"]:
            if method["status"] != "unavailable":
                continue
            target = method["doc"].split("#", 1)[0]
            page = read(target)
            self.assertIn(method["id"], page, f"{method['id']} is not mentioned on {target}")


class SearchIndexTests(unittest.TestCase):
    def test_the_index_is_generated_from_every_page(self) -> None:
        import importlib.util
        import sys

        spec = importlib.util.spec_from_file_location("build_for_search", SITE / "build.py")
        module = importlib.util.module_from_spec(spec)
        sys.modules["build_for_search"] = module
        previous = sys.dont_write_bytecode
        sys.dont_write_bytecode = True
        try:
            spec.loader.exec_module(module)
        finally:
            sys.dont_write_bytecode = previous
        index = json.loads((SITE / "data" / "search-index.json").read_text(encoding="utf-8"))
        slugs = {entry["slug"] for entry in index["pages"]}
        expected = {page.slug for page in module.PAGES} - {"404"}
        self.assertEqual(slugs, expected)
        for entry in index["pages"]:
            self.assertTrue(entry["title"].strip(), entry["slug"])
            self.assertTrue(entry["description"].strip(), entry["slug"])
            self.assertTrue(entry["href"].endswith(".html"), entry["slug"])

    def test_every_indexed_address_exists(self) -> None:
        index = json.loads((SITE / "data" / "search-index.json").read_text(encoding="utf-8"))
        for entry in index["pages"]:
            self.assertTrue((SITE / entry["href"]).is_file(), entry["href"])


class PairingTests(unittest.TestCase):
    def test_pairing_separates_the_two_eras(self) -> None:
        page = read("pairing.html")
        self.assertIn("iOS 27", page)
        self.assertIn("iOS 27", page)
        self.assertIn("mobiledevicepairing", page)
        # The record is a credential, and the page has to say so.
        self.assertIn("credential", page.lower())

    def test_the_version_floors_agree_with_the_registry(self) -> None:
        registry = json.loads(
            (SITE / "data" / "installation-methods.json").read_text(encoding="utf-8"))
        floors = {method["ios"]["minimum"] for method in registry["methods"]}
        data = json.loads((SITE / "data" / "compatibility.json").read_text(encoding="utf-8"))
        self.assertIn(data["ios"]["minimum"], floors)


class WebsitePrivacyDisclosureTests(unittest.TestCase):
    def test_static_host_request_metadata_is_disclosed(self) -> None:
        security = read("security.html")
        terms = read("terms.html")
        policy = "https://docs.github.com/en/site-policy/privacy-policies/github-privacy-statement"
        for page in (security, terms):
            self.assertIn(policy, page)
            self.assertIn("GitHub Pages", page)
            self.assertIn("request metadata", page.lower())
        self.assertIn("no tracking cookies", terms.lower())
        self.assertIn("no analytics", security.lower())

    def test_website_does_not_claim_there_are_no_external_servers(self) -> None:
        for name in ("security.html", "terms.html"):
            page = read(name)
            self.assertNotIn("Zero External Servers", page)
            self.assertNotIn("nothing is uploaded", page.lower())


if __name__ == "__main__":
    unittest.main()
