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
COMPATIBILITY = json.loads(
    (REPO_ROOT / "docs" / "website" / "data" / "compatibility.json").read_text())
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
        "accountEligibility": "none",
        "proves": "It proves something concrete.",
        "steps": ["Do the thing."],
        "recovery": "Undo and retry.",
        "doc": "install.html",
        # Every route declares its stage and how a package crosses to another app; the
        # site, the app and the handoff read the same two facts.
        "stage": "first",
        "handoff": {"interface": "xcode", "sendsPackage": False, "returnsPackage": False},
        # Schema 3: the prerequisites the wizard can test, and the written guide the
        # install page and the wizard both render.
        "needs": {"pairingFile": False, "developerMode": False, "wifi": False, "existingSignerApp": False, "packageAvailable": False},
        "guide": {
            "outcome": "The app appears on the device.",
            "actions": [
                {"do": "Do the first thing.", "expect": "A prompt appears.",
                 "ifFails": "Try again unlocked."},
                {"do": "Do the second thing.", "expect": "The app installs.",
                 "ifFails": "Check the profile."},
            ],
            "verify": ["Settings lists the profile."],
            "warnings": ["A free account signs for seven days."],
            "limits": ["Needs a Mac."],
        },
        "validation": {
            "implemented": True,
            "unit_tested": False,
            "device_verified": False,
            "evidence": "",
        },
    }
    body.update(overrides)
    return body


def document(*methods):
    return {"schema": 3, "methods": list(methods)}


class ValidationClaimTests(unittest.TestCase):
    """A claim about testing is only allowed if it points at the test."""

    def check(self, **overrides):
        return checker.check_methods(
            document(method(**overrides)), CHANNELS, SLUGS)

    def validation(self, **fields):
        body = {"implemented": True, "unit_tested": False,
                "device_verified": False, "evidence": ""}
        body.update(fields)
        return body

    def test_a_route_without_a_guide_is_refused(self):
        body = method()
        body.pop("guide")
        problems = checker.check_methods(document(body), CHANNELS, SLUGS)
        self.assertTrue(any("needs a guide" in problem for problem in problems))

    def test_a_guide_step_without_a_failure_branch_is_refused(self):
        guide = method()["guide"]
        guide["actions"][0]["ifFails"] = ""
        problems = checker.check_methods(document(method(guide=guide)), CHANNELS, SLUGS)
        self.assertTrue(any("ifFails" in problem for problem in problems))

    def test_an_unavailable_route_may_not_carry_actions(self):
        guide = method()["guide"]
        problems = checker.check_methods(document(method(
            status="unavailable", steps=[], guide=guide,
            proves="Nothing yet: this is not implemented.",
            validation={"implemented": False, "unit_tested": False,
                        "device_verified": False, "evidence": ""})), CHANNELS, SLUGS)
        self.assertTrue(any("unavailable but its guide lists actions" in problem
                            for problem in problems))

    def test_a_route_that_declares_wifi_needs_the_flag(self):
        problems = checker.check_methods(
            document(method(needs={"pairingFile": False, "developerMode": False})),
            CHANNELS, SLUGS)
        self.assertTrue(any("needs.wifi" in problem for problem in problems))

    def test_a_missing_validation_block_is_refused(self):
        body = method()
        body.pop("validation")
        problems = checker.check_methods(document(body), CHANNELS, SLUGS)
        self.assertTrue(any("validation object" in problem for problem in problems))

    def test_claiming_a_unit_test_without_a_file_is_refused(self):
        problems = self.check(validation=self.validation(unit_tested=True))
        self.assertTrue(any("without evidence" in problem for problem in problems))

    def test_claiming_a_unit_test_with_a_missing_file_is_refused(self):
        problems = self.check(validation=self.validation(
            unit_tested=True, evidence="KagiStoreTests/Nope/Missing.swift"))
        self.assertTrue(any("does not exist" in problem for problem in problems))

    def test_claiming_a_unit_test_with_a_non_test_file_is_refused(self):
        problems = self.check(validation=self.validation(
            unit_tested=True, evidence="docs/website/build.py"))
        self.assertTrue(any("is not a test file" in problem for problem in problems))

    def test_claiming_a_unit_test_with_a_real_test_file_is_accepted(self):
        problems = self.check(validation=self.validation(
            unit_tested=True,
            evidence="KagiStoreTests/DeviceTests/LoopbackServingTests.swift"))
        self.assertEqual(problems, [])

    def test_device_verification_needs_a_unit_test_first(self):
        problems = self.check(validation=self.validation(
            unit_tested=False, device_verified=True,
            evidence="KagiStoreTests/DeviceTests/LoopbackServingTests.swift"))
        self.assertTrue(any("without a unit test" in problem for problem in problems))

    def test_device_verification_needs_a_record_under_the_evidence_directory(self):
        problems = self.check(validation=self.validation(
            unit_tested=True, device_verified=True,
            evidence="KagiStoreTests/DeviceTests/LoopbackServingTests.swift"))
        self.assertTrue(any("device-evidence" in problem for problem in problems))

    def test_an_unavailable_method_may_not_claim_an_implementation(self):
        body = method(status="unavailable", steps=[], proves="Nothing yet.",
                      validation=self.validation(implemented=True))
        problems = checker.check_methods(document(body), CHANNELS, SLUGS)
        self.assertTrue(any("claims an implementation" in problem for problem in problems))

    def test_an_available_method_may_not_deny_one(self):
        problems = self.check(validation=self.validation(implemented=False))
        self.assertTrue(any("claims no implementation" in problem for problem in problems))

    def test_every_committed_method_names_test_evidence_if_it_claims_tests(self):
        for entry in METHODS["methods"]:
            validation = entry["validation"]
            if not validation["unit_tested"]:
                continue
            self.assertTrue(validation["evidence"], entry["id"])
            self.assertTrue(
                (REPO_ROOT / validation["evidence"]).exists(), entry["id"])

    def test_no_committed_method_claims_device_verification(self):
        # The record directory is empty; pretending otherwise is the one thing
        # this file exists to prevent.
        records = list((REPO_ROOT / "docs" / "engineering" / "device-evidence")
                       .glob("*.md"))
        claimed = [entry["id"] for entry in METHODS["methods"]
                   if entry["validation"]["device_verified"]]
        if not [path for path in records if path.name != "README.md"]:
            self.assertEqual(claimed, [])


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

    def test_unknown_account_eligibility_is_refused(self):
        problems = checker.check_methods(
            document(method(accountEligibility="magical")), CHANNELS, SLUGS)
        self.assertTrue(any("accountEligibility" in problem for problem in problems))

    def test_package_availability_requirement_must_be_explicit(self):
        needs = {"pairingFile": False, "developerMode": False, "wifi": False,
                 "existingSignerApp": False}
        problems = checker.check_methods(document(method(needs=needs)), CHANNELS, SLUGS)
        self.assertTrue(any("packageAvailable" in problem for problem in problems))

    def test_existing_signer_requirement_must_be_explicit(self):
        needs = {"pairingFile": False, "developerMode": False, "wifi": False}
        problems = checker.check_methods(document(method(needs=needs)), CHANNELS, SLUGS)
        self.assertTrue(any("existingSignerApp" in problem for problem in problems))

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

class PairingRouteTruthfulnessTests(unittest.TestCase):
    def test_pairing_import_is_not_described_as_a_live_device_session(self):
        entry = next(
            item for item in METHODS["methods"]
            if item["id"] == "pairing-file-import"
        )
        copy_text = json.dumps(entry, ensure_ascii=False)
        self.assertIn("does not authenticate a session", entry["proves"])
        self.assertIn("live transport is not connected", copy_text)
        self.assertNotIn("iOS 27 pairs itself", copy_text)
        self.assertNotIn("terminal scripts in this repository do it", copy_text)


class CompatibilityTests(unittest.TestCase):
    """The compatibility page may only repeat what the build settings say."""

    def check(self, body=None, **overrides):
        return checker.check_compatibility(
            body if body is not None else copy.deepcopy(COMPATIBILITY),
            METHODS, ios_minimum="17.0", families=["iPhone", "iPad"], warning_days=7,
            **overrides)

    def test_the_committed_compatibility_file_is_valid(self):
        self.assertEqual(checker.check_compatibility(COMPATIBILITY, METHODS), [])

    def test_it_agrees_with_project_yml(self):
        minimum, families = checker.project_facts()
        self.assertEqual(minimum, COMPATIBILITY["ios"]["minimum"])
        self.assertEqual(sorted(families), sorted(COMPATIBILITY["devices"]["families"]))

    def test_signing_minimum_matches_the_onboarding_gate(self):
        self.assertEqual(
            checker.signing_minimum_version(), COMPATIBILITY["ios"]["signing_minimum"])

    def test_a_signing_minimum_that_disagrees_with_onboarding_is_refused(self):
        body = copy.deepcopy(COMPATIBILITY)
        body["ios"]["signing_minimum"] = "17.3"
        self.assertTrue(any("OnboardingPathPlan.swift requires 17.4" in problem
                            for problem in self.check(body)))

    def test_a_signing_minimum_below_the_runtime_minimum_is_refused(self):
        body = copy.deepcopy(COMPATIBILITY)
        body["ios"]["signing_minimum"] = "16.4"
        self.assertTrue(any("below the app runtime minimum" in problem
                            for problem in self.check(body)))

    def test_it_agrees_with_the_expiry_window_in_swift(self):
        self.assertEqual(
            checker.expiry_warning_days(), COMPATIBILITY["ios"]["expiry_warning_days"])

    def test_a_minimum_that_disagrees_with_the_build_is_refused(self):
        body = copy.deepcopy(COMPATIBILITY)
        body["ios"]["minimum"] = "16.0"
        self.assertTrue(any("project.yml builds for" in problem
                            for problem in self.check(body)))

    def test_a_device_family_the_build_does_not_target_is_refused(self):
        body = copy.deepcopy(COMPATIBILITY)
        body["devices"]["families"] = ["iPhone"]
        self.assertTrue(any("project.yml targets" in problem for problem in self.check(body)))

    def test_an_expiry_window_that_disagrees_with_the_app_is_refused(self):
        body = copy.deepcopy(COMPATIBILITY)
        body["ios"]["expiry_warning_days"] = 30
        self.assertTrue(any("the app warns at" in problem for problem in self.check(body)))

    def test_a_verified_version_below_the_minimum_is_refused(self):
        body = copy.deepcopy(COMPATIBILITY)
        body["ios"]["verified_versions"] = ["16.4"]
        self.assertTrue(any("below the minimum" in problem for problem in self.check(body)))

    def test_a_free_profile_outliving_a_paid_one_is_refused(self):
        body = copy.deepcopy(COMPATIBILITY)
        body["profiles"]["free"]["lifetime_days"] = 400
        self.assertTrue(any("as long as a paid one" in problem for problem in self.check(body)))

    def test_a_method_the_registry_does_not_have_is_refused(self):
        body = copy.deepcopy(COMPATIBILITY)
        body["installation"].append({"id": "teleport-install", "status": "available"})
        self.assertTrue(any("not in the registry" in problem for problem in self.check(body)))

    def test_a_method_status_the_registry_contradicts_is_refused(self):
        body = copy.deepcopy(COMPATIBILITY)
        for entry in body["installation"]:
            if entry["id"] == "jit-enable":
                entry["status"] = "available"
        self.assertTrue(any("the registry says unavailable" in problem for problem in self.check(body)))

    def test_omitting_a_registry_method_is_refused(self):
        body = copy.deepcopy(COMPATIBILITY)
        body["installation"] = [entry for entry in body["installation"]
                                if entry["id"] != "testflight"]
        self.assertTrue(any("omits registry method" in problem for problem in self.check(body)))

    def test_the_table_covers_the_registry_exactly(self):
        self.assertEqual(
            sorted(entry["id"] for entry in COMPATIBILITY["installation"]),
            sorted(entry["id"] for entry in METHODS["methods"]))

    def test_no_ios_version_is_claimed_as_verified_without_a_record(self):
        records = [path for path in
                   (REPO_ROOT / "docs" / "engineering" / "device-evidence").glob("*.md")
                   if path.name != "README.md"]
        if not records:
            self.assertEqual(COMPATIBILITY["ios"]["verified_versions"], [])


class StageAndHandoffTests(unittest.TestCase):
    """A route says whether it can install KagiStore first, and how a package crosses."""

    def problems(self, **overrides):
        body = method(**overrides)
        return checker.check_methods(document(body), CHANNELS, SLUGS)

    def test_a_first_installation_needs_no_already_installed_note(self) -> None:
        self.assertFalse(any("already installed" in p for p in self.problems()))

    def test_a_subsequent_route_must_say_kagiStore_is_installed(self) -> None:
        found = self.problems(stage="subsequent")
        self.assertTrue(any("never says KagiStore has to be installed" in p for p in found))

    def test_an_unknown_stage_is_refused(self) -> None:
        found = self.problems(stage="maybe")
        self.assertTrue(any("stage must be one of" in p for p in found))

    def test_an_unknown_handoff_interface_is_refused(self) -> None:
        found = self.problems(handoff={"interface": "telepathy", "sendsPackage": False,
                                       "returnsPackage": False})
        self.assertTrue(any("is not a known route" in p for p in found))

    def test_a_route_cannot_receive_a_package_over_an_interface_that_cannot(self) -> None:
        found = self.problems(handoff={"interface": "xcode", "sendsPackage": False,
                                       "returnsPackage": True})
        self.assertTrue(any("cannot" in p and "receives a package" in p for p in found))

    def test_a_missing_handoff_block_is_refused(self) -> None:
        body = method()
        del body["handoff"]
        found = checker.check_methods(document(body), CHANNELS, SLUGS)
        self.assertTrue(any("must declare handoff routing" in p for p in found))

if __name__ == "__main__":
    unittest.main()
