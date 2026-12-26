"""Tests for scripts/check_site_data.py — the website/app data agreement gate."""

from __future__ import annotations

import copy
import importlib.util
import json
import sys
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent.parent


def _load(name: str, relative: str):
    spec = importlib.util.spec_from_file_location(name, REPO_ROOT / relative)
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


checker = _load("check_site_data", "scripts/check_site_data.py")

METHODS = json.loads(
    (REPO_ROOT / "docs" / "website" / "data" / "installation-methods.json").read_text())
ANISETTE = json.loads(
    (REPO_ROOT / "docs" / "website" / "data" / "anisette.json").read_text())
CHANNELS = checker.app_channels()
SLUGS = checker.page_slugs()


def method(**overrides):
    body = {
        "id": "sample-method",
        "name": "Sample",
        "summary": "What it does.",
        "channel": "ota",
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
    }
    body.update(overrides)
    return body


def document(*methods):
    return {"schema": 1, "methods": list(methods)}


class CommittedDataTests(unittest.TestCase):
    def test_the_committed_registry_is_valid(self):
        self.assertEqual(
            checker.check_methods(METHODS, CHANNELS, SLUGS), [])

    def test_the_committed_anisette_snapshot_is_structurally_valid(self):
        problems, _ = checker.check_anisette(ANISETTE)
        self.assertEqual(problems, [])

    def test_the_committed_snapshot_ships_no_third_party_endpoint(self):
        # Nothing can go stale and no community service is implied as supported.
        self.assertEqual(ANISETTE["servers"], [])
        self.assertEqual(ANISETTE["servers_disclosure"], "none-shipped")

    def test_shipping_no_server_without_saying_so_is_refused(self):
        body = copy.deepcopy(ANISETTE)
        body.pop("servers_disclosure")
        problems, _ = checker.check_anisette(body)
        self.assertTrue(any("none-shipped" in problem for problem in problems))

    def test_listing_servers_while_disclosing_none_is_refused(self):
        body = copy.deepcopy(ANISETTE)
        body["servers"] = [{"url": "https://ani.invalid-host.test", "label": "x",
                            "availability": "community"}]
        problems, _ = checker.check_anisette(body)
        self.assertTrue(any("discloses no servers" in problem for problem in problems))

    def test_the_app_really_declares_the_channels_the_registry_uses(self):
        self.assertEqual(CHANNELS, {"tunnel", "ota", "export"})

    def test_every_registry_channel_exists_in_the_app(self):
        used = {m.get("channel") for m in METHODS["methods"] if m.get("channel")}
        self.assertTrue(used)
        self.assertLessEqual(used, CHANNELS)

    def test_unavailable_methods_do_not_advertise_steps(self):
        for method_entry in METHODS["methods"]:
            if method_entry["status"] == "unavailable":
                self.assertEqual(method_entry["steps"], [], method_entry["id"])


class MethodRulesTests(unittest.TestCase):
    def test_a_well_formed_method_passes(self):
        self.assertEqual(checker.check_methods(document(method()), CHANNELS, SLUGS), [])

    def test_unknown_channel_is_refused(self):
        problems = checker.check_methods(
            document(method(channel="carrier-pigeon")), CHANNELS, SLUGS)
        self.assertTrue(any("carrier-pigeon" in problem for problem in problems))

    def test_a_null_channel_is_allowed_for_non_delivery_methods(self):
        self.assertEqual(
            checker.check_methods(
                document(method(channel=None, pairing="lockdown")), CHANNELS, SLUGS),
            [])

    def test_duplicate_ids_are_refused(self):
        problems = checker.check_methods(
            document(method(), method()), CHANNELS, SLUGS)
        self.assertTrue(any("declared twice" in problem for problem in problems))

    def test_non_kebab_ids_are_refused(self):
        for identifier in ("Sample_Method", "Sample Method", "SAMPLE"):
            problems = checker.check_methods(
                document(method(id=identifier)), CHANNELS, SLUGS)
            self.assertTrue(problems, identifier)

    def test_unknown_status_is_refused(self):
        problems = checker.check_methods(
            document(method(status="probably-works")), CHANNELS, SLUGS)
        self.assertTrue(any("status" in problem for problem in problems))

    def test_an_available_method_must_list_steps(self):
        problems = checker.check_methods(
            document(method(steps=[])), CHANNELS, SLUGS)
        self.assertTrue(any("lists no steps" in problem for problem in problems))

    def test_an_unavailable_method_must_not_list_steps(self):
        problems = checker.check_methods(
            document(method(status="unavailable")), CHANNELS, SLUGS)
        self.assertTrue(any("but lists steps" in problem for problem in problems))

    def test_an_unavailable_method_must_say_nothing_works_yet(self):
        problems = checker.check_methods(
            document(method(status="unavailable", steps=[], proves="It works.")),
            CHANNELS, SLUGS)
        self.assertTrue(any("must say so plainly" in problem for problem in problems))

    def test_an_ios_minimum_below_the_target_is_refused(self):
        problems = checker.check_methods(
            document(method(ios={"minimum": "15.0"})), CHANNELS, SLUGS)
        self.assertTrue(any("below the app's minimum" in problem for problem in problems))

    def test_a_malformed_ios_minimum_is_refused(self):
        problems = checker.check_methods(
            document(method(ios={"minimum": "17"})), CHANNELS, SLUGS)
        self.assertTrue(problems)

    def test_unknown_platforms_are_refused(self):
        problems = checker.check_methods(
            document(method(computer=["beos"])), CHANNELS, SLUGS)
        self.assertTrue(any("beos" in problem for problem in problems))

    def test_unknown_pairing_kinds_are_refused(self):
        problems = checker.check_methods(
            document(method(pairing="telepathy")), CHANNELS, SLUGS)
        self.assertTrue(any("pairing" in problem for problem in problems))

    def test_a_doc_target_must_be_a_generated_page(self):
        problems = checker.check_methods(
            document(method(doc="nowhere.html")), CHANNELS, SLUGS)
        self.assertTrue(any("nowhere.html" in problem for problem in problems))

    def test_an_anchor_on_a_real_page_is_accepted(self):
        self.assertEqual(
            checker.check_methods(
                document(method(doc="install.html#ota")), CHANNELS, SLUGS), [])

    def test_missing_required_text_is_refused(self):
        for field in ("name", "summary", "proves", "recovery", "doc"):
            body = method()
            body.pop(field)
            problems = checker.check_methods(document(body), CHANNELS, SLUGS)
            self.assertTrue(any(field in problem for problem in problems), field)

    def test_a_non_list_document_is_refused(self):
        self.assertTrue(checker.check_methods({"schema": 1, "methods": {}}, CHANNELS, SLUGS))


class AnisetteRulesTests(unittest.TestCase):
    def anisette(self, **overrides):
        body = copy.deepcopy(ANISETTE)
        body.pop("servers_disclosure", None)
        body["servers"] = [{"url": "https://ani.example.net", "label": "Example",
                            "availability": "community"}]
        body.update(overrides)
        return body

    def test_plain_http_servers_are_refused(self):
        body = self.anisette()
        body["servers"][0]["url"] = "http://ani.example.net"
        problems, _ = checker.check_anisette(body)
        self.assertTrue(any("HTTPS" in problem for problem in problems))

    def test_placeholder_hosts_are_refused(self):
        body = self.anisette()
        body["servers"][0]["url"] = "https://anisette.example.com"
        problems, _ = checker.check_anisette(body)
        self.assertTrue(any("placeholder" in problem for problem in problems))

    def test_duplicate_servers_are_refused(self):
        body = self.anisette()
        body["servers"].append(copy.deepcopy(body["servers"][0]))
        problems, _ = checker.check_anisette(body)
        self.assertTrue(any("repeats" in problem for problem in problems))

    def test_credentials_inside_a_url_are_refused(self):
        body = self.anisette()
        body["servers"][0]["url"] = "https://user:secret@ani.example.net"
        problems, _ = checker.check_anisette(body)
        self.assertTrue(any("credentials" in problem for problem in problems))

    def test_a_future_timestamp_is_a_failure(self):
        body = self.anisette(checked_at=int(__import__("time").time()) + 86400)
        problems, _ = checker.check_anisette(body)
        self.assertTrue(any("future" in problem for problem in problems))

    def test_a_stale_timestamp_is_only_a_warning(self):
        body = self.anisette(checked_at=1_600_000_000)
        problems, warnings = checker.check_anisette(body)
        self.assertEqual(problems, [])
        self.assertTrue(any("old" in warning for warning in warnings))

    def test_a_non_integer_timestamp_is_refused(self):
        problems, _ = checker.check_anisette(self.anisette(checked_at="recently"))
        self.assertTrue(any("integer" in problem for problem in problems))

    def test_https_must_be_required_by_policy(self):
        body = self.anisette()
        body["policy"]["https_required"] = False
        problems, _ = checker.check_anisette(body)
        self.assertTrue(any("HTTPS" in problem for problem in problems))

    def test_the_server_cap_is_enforced(self):
        body = self.anisette()
        body["servers"] = [
            {"url": f"https://ani{i}.example.net", "label": str(i),
             "availability": "community"} for i in range(3)]
        body["policy"]["maximum_servers"] = 2
        problems, _ = checker.check_anisette(body)
        self.assertTrue(any("more than" in problem for problem in problems))

    def test_provenance_is_required(self):
        for field in ("source", "commit", "license"):
            body = copy.deepcopy(ANISETTE)
            body["provenance"].pop(field)
            problems, _ = checker.check_anisette(body)
            self.assertTrue(any(field in problem for problem in problems), field)


if __name__ == "__main__":
    unittest.main()
