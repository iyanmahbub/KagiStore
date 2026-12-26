"""Tests for the installation page's stage grouping and handoff rendering."""

from __future__ import annotations

import importlib.util
import json
import sys
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent.parent


def _load():
    spec = importlib.util.spec_from_file_location(
        "website_build", REPO_ROOT / "docs" / "website" / "build.py")
    module = importlib.util.module_from_spec(spec)
    sys.modules["website_build"] = module
    assert spec.loader is not None
    spec.loader.exec_module(module)
    return module


build = _load()
REGISTRY = json.loads(
    (REPO_ROOT / "docs" / "website" / "data" / "installation-methods.json").read_text())


def method(**overrides):
    body = {
        "id": "sample-method",
        "name": "Sample route",
        "summary": "What it does.",
        "channel": "export",
        "status": "available",
        "ios": {"minimum": "17.0"},
        "requires": ["something"],
        "computer": [],
        "pairing": "none",
        "account": "none",
        "proves": "It proves something concrete.",
        "steps": ["Do the thing."],
        "recovery": "Undo and retry.",
        "doc": "install.html",
        "stage": "first",
        "handoff": {"interface": "xcode", "sendsPackage": False, "returnsPackage": False},
        "validation": {"implemented": True, "unit_tested": False,
                       "device_verified": False, "evidence": ""},
    }
    body.update(overrides)
    return body


class CardRenderingTests(unittest.TestCase):
    def test_a_card_states_its_stage(self) -> None:
        markup = build.method_card(method())
        self.assertIn('data-method-stage="first"', markup)
        self.assertIn("First installation", markup)

    def test_a_card_states_what_crosses_to_another_app(self) -> None:
        markup = build.method_card(method(handoff={
            "interface": "share-sheet", "sendsPackage": True, "returnsPackage": True}))
        self.assertIn('data-handoff-interface="share-sheet"', markup)
        self.assertIn('data-handoff-sends="true"', markup)
        self.assertIn('data-handoff-returns="true"', markup)
        self.assertIn("takes a package back", markup)

    def test_a_route_that_hands_nothing_over_says_so(self) -> None:
        markup = build.method_card(method())
        self.assertIn("No package changes hands", markup)

    def test_an_unknown_stage_is_not_dressed_up_as_a_first_installation(self) -> None:
        markup = build.method_card(method(stage=""))
        self.assertIn("Not stated", markup)
        self.assertNotIn("data-method-stage=\"first\"", markup)


class SectionRenderingTests(unittest.TestCase):
    def setUp(self) -> None:
        self.markup = build.methods_section()

    def test_the_page_groups_first_and_subsequent_routes(self) -> None:
        self.assertIn('id="methods-first"', self.markup)
        self.assertIn('id="methods-subsequent"', self.markup)
        first_at = self.markup.index('id="methods-first"')
        subsequent_at = self.markup.index('id="methods-subsequent"')
        self.assertLess(first_at, subsequent_at)

    def test_every_registry_route_appears_once(self) -> None:
        for entry in REGISTRY["methods"]:
            self.assertEqual(self.markup.count(f'id="method-{entry["id"]}"'), 1, entry["id"])

    def test_the_page_carries_the_verification_cue(self) -> None:
        self.assertIn("data-verification-cue", self.markup)
        self.assertIn("SHA-256", self.markup)
        self.assertIn("not evidence", self.markup)

    def test_the_first_group_admits_there_is_no_signerless_route(self) -> None:
        first = self.markup[self.markup.index('id="methods-first"'):]
        first = first[: first.index('id="methods-subsequent"')]
        self.assertIn("There is no route that needs neither", first)

    def test_no_route_is_placed_in_both_groups(self) -> None:
        first = self.markup[self.markup.index('id="methods-first"'):]
        first, rest = first.split('id="methods-subsequent"')
        for entry in REGISTRY["methods"]:
            in_first = f'id="method-{entry["id"]}"' in first
            in_rest = f'id="method-{entry["id"]}"' in rest
            self.assertNotEqual(in_first, in_rest, entry["id"])


if __name__ == "__main__":
    unittest.main()
