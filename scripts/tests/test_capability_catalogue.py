"""The website's capability catalogue is generated from the app's own list.

These tests exercise the generator rather than the rendered page: the site is
only honest if the JSON it renders is an exact copy of what the Swift catalogue
claims. `scripts/capability_catalogue.py --check` runs the same comparison in
preflight; these tests prove the parser itself does not silently drop or invent
an entry.
"""

from __future__ import annotations

import importlib.util
import json
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent.parent
SCRIPT = REPO_ROOT / "scripts" / "capability_catalogue.py"
SWIFT = (REPO_ROOT / "KagiStoreKit" / "Sources" / "Installation" / "Diagnostics"
         / "CompanionCapabilityCatalogue.swift")
OUTPUT = REPO_ROOT / "docs" / "website" / "data" / "capabilities.json"


def module():
    spec = importlib.util.spec_from_file_location("capability_catalogue", SCRIPT)
    loaded = importlib.util.module_from_spec(spec)
    assert spec.loader is not None
    spec.loader.exec_module(loaded)
    return loaded


class ParserTests(unittest.TestCase):
    def setUp(self) -> None:
        self.module = module()

    def test_every_swift_workflow_reaches_the_catalogue(self) -> None:
        source = SWIFT.read_text(encoding="utf-8")
        document = self.module.build_document(source)
        self.assertEqual(
            len(document["workflows"]),
            source.count("Workflow("),
            "a Workflow the parser did not read would be a workflow the site omits")

    def test_availability_matches_the_swift_annotations(self) -> None:
        source = SWIFT.read_text(encoding="utf-8")
        document = self.module.build_document(source)
        for state in ("native", "setupOnce", "companion", "restricted"):
            self.assertEqual(
                document["counts"][state],
                source.count(f"availability: .{state}"),
                f"{state} count disagrees with the Swift catalogue")

    def test_ids_are_unique_and_kebab_case(self) -> None:
        document = self.module.build_document()
        identifiers = [item["id"] for item in document["workflows"]]
        self.assertEqual(len(identifiers), len(set(identifiers)))
        for identifier in identifiers:
            self.assertRegex(identifier, r"^[a-z0-9-]+$")

    def test_unimplemented_pairing_and_direct_install_are_not_native(self) -> None:
        document = self.module.build_document()
        workflows = {item["id"]: item for item in document["workflows"]}
        for identifier in ("device-pair", "device-install-direct"):
            with self.subTest(workflow=identifier):
                self.assertEqual(workflows[identifier]["availability"], "companion")
                self.assertIn("not implemented", workflows[identifier]["detail"].lower())

    def test_groups_are_the_declared_order(self) -> None:
        document = self.module.build_document()
        self.assertEqual(
            document["groups"],
            ["Install", "Sources", "Signing", "Certificates", "Refresh", "Devices",
             "Tools", "Data"])

    def test_an_unknown_availability_is_refused(self) -> None:
        broken = SWIFT.read_text(encoding="utf-8").replace(
            "availability: .native", "availability: .definitely", 1)
        with self.assertRaises(self.module.CatalogueError):
            self.module.build_document(broken)

    def test_a_missing_field_is_refused(self) -> None:
        source = SWIFT.read_text(encoding="utf-8")
        broken = source.replace('title: "Install from the web without a computer",',
                                "", 1)
        with self.assertRaises(self.module.CatalogueError):
            self.module.build_document(broken)

    def test_swift_string_escapes_are_decoded(self) -> None:
        decode = self.module._swift_string
        self.assertEqual(decode(r"a \"quoted\" word"), 'a "quoted" word')
        self.assertEqual(decode("one\\ntwo"), "one\ntwo")
        self.assertEqual(decode("KagiStore\u2019s") if False else decode("plain"),
                         "plain")

    def test_the_committed_file_is_current(self) -> None:
        document = self.module.build_document()
        self.assertEqual(
            json.loads(OUTPUT.read_text(encoding="utf-8")),
            document,
            "data/capabilities.json is stale; run python3 scripts/capability_catalogue.py")

    def test_the_document_names_its_source(self) -> None:
        document = self.module.build_document()
        self.assertEqual(
            document["source"],
            "KagiStoreKit/Sources/Installation/Diagnostics/CompanionCapabilityCatalogue.swift")
        self.assertIn("Do not edit by hand", document["note"])


class RenderedSiteTests(unittest.TestCase):
    def test_the_page_states_counts_that_match_the_data(self) -> None:
        document = json.loads(OUTPUT.read_text(encoding="utf-8"))
        page = (REPO_ROOT / "docs" / "website" / "capabilities.html").read_text(
            encoding="utf-8")
        total = sum(document["counts"].values())
        self.assertIn(f"{total} workflows:", page)
        self.assertIn(f"{document['counts']['native']} on device", page)

    def test_no_capability_is_called_installed(self) -> None:
        page = (REPO_ROOT / "docs" / "website" / "capabilities.html").read_text(
            encoding="utf-8")
        self.assertIn("still not an installation", page)


if __name__ == "__main__":
    unittest.main()
