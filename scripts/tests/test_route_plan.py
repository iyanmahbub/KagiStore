"""The installation wizard's decision logic, executed rather than described.

`docs/website/assets/route-plan.js` holds the only implementation of "which route
fits these answers". This test loads it with Node and runs it against the real
registry, so a change to `installation-methods.json` that makes the site recommend
an impossible route fails here.

The suite skips with a notice when Node is not installed — the site still ships,
and CI's Swift/Python gates do not depend on a JavaScript runtime.
"""

from __future__ import annotations

import json
import shutil
import subprocess
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent.parent
PLANNER = REPO_ROOT / "docs" / "website" / "assets" / "route-plan.js"
METHODS = REPO_ROOT / "docs" / "website" / "data" / "installation-methods.json"

NODE = shutil.which("node")


def run(script: str) -> str:
    completed = subprocess.run(
        [NODE, "-e", script],
        cwd=REPO_ROOT,
        capture_output=True,
        text=True,
        timeout=60,
    )
    if completed.returncode != 0:
        raise AssertionError(f"node failed: {completed.stderr.strip()}")
    return completed.stdout.strip()


def methods() -> list[dict]:
    return json.loads(METHODS.read_text(encoding="utf-8"))["methods"]


def plan(answers: dict) -> dict:
    """Ask the planner, through Node, for one set of answers."""
    script = (
        "const p = require('./docs/website/assets/route-plan.js');"
        "const m = JSON.parse(require('fs').readFileSync("
        "'docs/website/data/installation-methods.json','utf8')).methods;"
        f"const answers = {json.dumps(answers)};"
        "process.stdout.write(JSON.stringify(p.chooseRoute(m, answers)));")
    return json.loads(run(script))


@unittest.skipUnless(NODE, "node is not installed; the planner is not executed here")
class PlannerTests(unittest.TestCase):
    def test_no_computer_first_install_picks_the_route_that_needs_none(self) -> None:
        result = plan({"goal": "first", "ios": "27", "computer": "none", "account": "free",
                       "signerApp": "yes", "packageAvailable": "yes"})
        self.assertFalse(result["unavailable"])
        self.assertEqual(result["method"]["id"], "on-device-signer-handoff")
        self.assertEqual(result["method"]["computer"], [])

    def test_xcode_route_requires_an_apple_id_but_not_paid_membership(self) -> None:
        free = plan({"goal": "first", "ios": "17", "computer": "macos",
                     "account": "free", "appleId": "yes", "signerApp": "no", "devMode": "on"})
        self.assertEqual(free["method"]["id"], "development-build")
        no_account = plan({"goal": "first", "ios": "17", "computer": "macos",
                           "account": "none", "appleId": "no", "signerApp": "no"})
        self.assertTrue(no_account["unavailable"])

    def test_a_mac_prefers_the_route_it_unlocks(self) -> None:
        result = plan({"goal": "first", "ios": "17", "computer": "macos", "account": "paid",
                       "devMode": "on"})
        self.assertEqual(result["method"]["id"], "development-build")

    def test_windows_or_linux_gets_an_ota_route_not_a_mac_one(self) -> None:
        result = plan({"goal": "first", "ios": "26", "computer": "other", "account": "paid", "adHocProfileReady": "yes", "adHocIdentityReady": "yes", "adHocDeliveryReady": "yes"})
        self.assertEqual(result["method"]["id"], "adhoc-ota")
        self.assertIn("windows", result["method"]["computer"])

    def test_signer_handoff_needs_a_real_ipa_file(self) -> None:
        result = plan({"goal": "first", "ios": "27", "computer": "none",
                       "account": "free", "signerApp": "yes", "packageAvailable": "no"})
        self.assertTrue(result["unavailable"])
        self.assertEqual(result["reason"], "no-route")

    def test_no_computer_without_an_existing_signer_has_no_first_install_route(self) -> None:
        result = plan({"goal": "first", "ios": "27", "computer": "none",
                       "account": "free", "signerApp": "no"})
        self.assertTrue(result["unavailable"])
        self.assertEqual(result["reason"], "no-route")

    def test_ad_hoc_route_does_not_require_pairing_or_device_transport(self) -> None:
        result = plan({"goal": "first", "ios": "26", "computer": "other",
                       "account": "paid", "signerApp": "no", "pairing": "none", "adHocProfileReady": "yes", "adHocIdentityReady": "yes", "adHocDeliveryReady": "yes"})
        self.assertFalse(result["unavailable"])
        self.assertEqual(result["method"]["id"], "adhoc-ota")
        self.assertEqual(result["method"]["pairing"], "none")
        self.assertFalse(result["method"]["needs"]["pairingFile"])

    def test_a_refresh_picks_the_refresh_route(self) -> None:
        result = plan({"goal": "refresh", "ios": "27", "computer": "none", "account": "free"})
        self.assertEqual(result["method"]["id"], "refresh-installed")
        self.assertEqual(result["method"]["stage"], "subsequent")

    def test_a_second_device_finds_no_route_and_says_which_one_is_missing(self) -> None:
        result = plan({"goal": "second", "ios": "27", "computer": "none", "account": "free"})
        self.assertTrue(result["unavailable"])
        self.assertEqual(result["reason"], "second-device")
        self.assertEqual(result["method"]["id"], "direct-device-install")
        self.assertEqual(result["method"]["status"], "unavailable")

    def test_an_account_requirement_is_respected(self) -> None:
        # With no Apple account, the route that needs one is not recommended; a
        # route that needs no account may still be, which is the useful answer.
        without_account = plan(
            {"goal": "first", "ios": "26", "computer": "none", "account": "none",
             "signerApp": "yes", "packageAvailable": "yes"})
        self.assertNotEqual(without_account["method"]["account"], "required")
        self.assertIn(
            without_account["method"]["id"],
            {"on-device-signer-handoff", "development-build"})

    def test_no_ios_route_below_the_minimum_is_offered(self) -> None:
        # Answering 17 must never reach a route that needs 27.
        result = plan({"goal": "first", "ios": "17", "computer": "none", "account": "free",
                       "signerApp": "yes", "packageAvailable": "yes"})
        self.assertLessEqual(float(result["method"]["ios"]["minimum"]), 17.4)

    def test_every_recommendation_is_one_real_registry_entry(self) -> None:
        identifiers = {method["id"] for method in methods()}
        for answers in (
            {"goal": "first", "ios": "27", "computer": "none", "account": "free", "signerApp": "yes", "packageAvailable": "yes"},
            {"goal": "first", "ios": "27", "computer": "macos", "account": "paid", "devMode": "on"},
            {"goal": "refresh", "ios": "17", "computer": "none", "account": "free"},
        ):
            result = plan(answers)
            self.assertIn(result["method"]["id"], identifiers)

    def test_a_route_that_needs_developer_mode_is_refused_when_it_is_off(self) -> None:
        # The Mac route is explicitly refused when Developer Mode is off.
        method = next(item for item in methods() if item["id"] == "development-build")
        script = (
            "const p = require('./docs/website/assets/route-plan.js');"
            f"const m = {json.dumps(method)};"
            "process.stdout.write(p.rejection(m, {goal:'first',ios:'27',computer:'macos',"
            "account:'paid',appleId:'yes',devMode:'off'}));")
        self.assertEqual(run(script), "developer-mode")
        with_mode = plan({"goal": "first", "ios": "27", "computer": "macos",
                          "account": "paid", "devMode": "on"})
        self.assertEqual(with_mode["method"]["id"], "development-build")

    def test_a_pairing_file_route_is_refused_when_there_is_no_file(self) -> None:
        script = (
            "const p = require('./docs/website/assets/route-plan.js');"
            "process.stdout.write(JSON.stringify(["
            "p.rejection({id:'x',status:'available',stage:'subsequent',ios:{minimum:'17.0'},"
            "computer:[],account:'none',needs:{pairingFile:true}},"
            "{goal:'refresh',ios:'27',computer:'none',account:'free',pairing:'none'}),"
            "p.rejection({id:'x',status:'available',stage:'subsequent',ios:{minimum:'17.0'},"
            "computer:[],account:'none',needs:{pairingFile:true}},"
            "{goal:'refresh',ios:'27',computer:'none',account:'free',pairing:'file'})]));")
        self.assertEqual(json.loads(run(script)), ["pairing-file", ""])

    def test_ad_hoc_ota_does_not_require_wifi_or_pairing(self) -> None:
        script = (
            "const p = require('./docs/website/assets/route-plan.js');"
            "const m = JSON.parse(require('fs').readFileSync("
            "'docs/website/data/installation-methods.json','utf8')).methods;"
            "const answers = {goal:'first',ios:'26',computer:'other',account:'paid',"
            "network:'mobile',devMode:'on',pairing:'none',signerApp:'no',adHocProfileReady:'yes',adHocIdentityReady:'yes',adHocDeliveryReady:'yes'};"
            "process.stdout.write(JSON.stringify({"
            "plan: p.chooseRoute(m, answers),"
            "ota: p.rejection(m.filter(function(x){return x.id==='adhoc-ota';})[0], answers)"
            "}));")
        result = json.loads(run(script))
        self.assertEqual(result["ota"], "")
        self.assertEqual(result["plan"]["method"]["id"], "adhoc-ota")

    def test_every_refusal_can_be_explained_in_words(self) -> None:
        answers = {"goal": "first", "ios": "17", "computer": "none", "account": "free",
                   "signerApp": "no", "pairing": "none", "devMode": "off", "network": "mobile"}
        rows = json.loads(run(
            "const p = require('./docs/website/assets/route-plan.js');"
            "const m = JSON.parse(require('fs').readFileSync("
            "'docs/website/data/installation-methods.json','utf8')).methods;"
            f"const rows = p.rejections(m, {json.dumps(answers)});"
            "process.stdout.write(JSON.stringify(rows.map(function(r){"
            "return [r.method.id, r.reason, p.explain(r.reason)];})));"))
        for identifier, reason, sentence in rows:
            if not reason:
                continue
            self.assertGreater(
                len(sentence), 15,
                f"{identifier} was refused without a reason a reader can read")

    def test_a_second_install_route_is_never_offered_as_a_first_install(self) -> None:
        for answers in (
            {"goal": "first", "ios": "27", "computer": "none", "account": "free", "signerApp": "yes", "packageAvailable": "yes"},
            {"goal": "first", "ios": "27", "computer": "macos", "account": "paid", "devMode": "on"},
            {"goal": "first", "ios": "26", "computer": "other", "account": "paid", "adHocProfileReady": "yes", "adHocIdentityReady": "yes", "adHocDeliveryReady": "yes"},
        ):
            self.assertEqual(plan(answers)["method"]["stage"], "first", answers)

    def test_nothing_recommended_is_marked_unavailable(self) -> None:
        for answers in (
            {"goal": "first", "ios": "27", "computer": "none", "account": "free", "signerApp": "yes", "packageAvailable": "yes"},
            {"goal": "first", "ios": "27", "computer": "macos", "account": "paid", "devMode": "on"},
            {"goal": "refresh", "ios": "17", "computer": "other", "account": "paid"},
        ):
            result = plan(answers)
            self.assertNotEqual(result["method"]["status"], "unavailable")



    def test_testflight_requires_a_processed_build_before_it_is_recommended(self) -> None:
        missing = plan({"goal": "first", "ios": "27", "computer": "macos", "account": "paid",
                        "appleId": "yes", "devMode": "off", "testFlightBuildReady": "no"})
        self.assertTrue(missing["unavailable"])
        method = next(item for item in methods() if item["id"] == "testflight")
        script = (
            "const p = require('./docs/website/assets/route-plan.js');"
            f"const m = {json.dumps(method)};"
            "process.stdout.write(p.rejection(m, {goal:'first',ios:'27',computer:'macos',"
            "account:'paid',testFlightBuildReady:'no'}));")
        self.assertEqual(run(script), "testflight-build")
        ready = plan({"goal": "first", "ios": "27", "computer": "macos", "account": "paid",
                      "appleId": "yes", "devMode": "off", "testFlightBuildReady": "yes"})
        self.assertEqual(ready["method"]["id"], "testflight")

    def test_ad_hoc_requires_profile_identity_and_https_delivery(self) -> None:
        base = {"goal": "first", "ios": "26", "computer": "other", "account": "paid",
                "signerApp": "no", "testFlightBuildReady": "no",
                "adHocProfileReady": "yes", "adHocIdentityReady": "yes",
                "adHocDeliveryReady": "yes"}
        self.assertEqual(plan(base)["method"]["id"], "adhoc-ota")
        for missing in ("adHocProfileReady", "adHocIdentityReady", "adHocDeliveryReady"):
            answers = dict(base)
            answers[missing] = "no"
            result = plan(answers)
            self.assertTrue(result["unavailable"], missing)
            method = next(item for item in methods() if item["id"] == "adhoc-ota")
            script = (
                "const p = require('./docs/website/assets/route-plan.js');"
                f"const m = {json.dumps(method)};"
                f"const a = {json.dumps(answers)};"
                "process.stdout.write(p.rejection(m,a));")
            expected = {"adHocProfileReady":"adhoc-profile",
                        "adHocIdentityReady":"adhoc-identity",
                        "adHocDeliveryReady":"adhoc-delivery"}[missing]
            self.assertEqual(run(script), expected)

    def test_ad_hoc_requires_paid_membership(self) -> None:
        result = plan({"goal": "first", "ios": "26", "computer": "other",
                       "account": "free", "signerApp": "no"})
        self.assertTrue(result["unavailable"])
        method = next(item for item in methods() if item["id"] == "adhoc-ota")
        script = (
            "const p = require('./docs/website/assets/route-plan.js');"
            f"const m = {json.dumps(method)};"
            "process.stdout.write(p.rejection(m, {goal:'first',ios:'26',computer:'other',"
            "account:'free',signerApp:'no'}));")
        self.assertEqual(run(script), "account")


class PlannerSourceTests(unittest.TestCase):
    def test_the_page_uses_the_tested_planner(self) -> None:
        tools = (REPO_ROOT / "docs" / "website" / "assets" / "site.js").read_text(
            encoding="utf-8")
        self.assertIn("window.KagiRoutePlan", tools)
        self.assertNotIn("WIZARD_PREFERENCE", tools,
                         "the page must not keep its own copy of the ordering")

    def test_method_selector_reads_every_route_specific_prerequisite(self) -> None:
        source = (REPO_ROOT / "docs" / "website" / "assets" / "site.js").read_text(
            encoding="utf-8")
        build = (REPO_ROOT / "docs" / "website" / "build.py").read_text(
            encoding="utf-8")
        for field in ("answers.stage", "answers.appleId", "answers.signerApp", "answers.devMode", "answers.packageAvailable", "answers.testFlightBuildReady", "answers.adHocProfileReady", "answers.adHocIdentityReady", "answers.adHocDeliveryReady"):
            self.assertIn(field, source)
        for field in ("data-selector-apple-id", "data-selector-signer-app",
                      "data-selector-dev-mode", "data-method-account-eligibility",
                      "data-method-existing-signer", "data-method-developer-mode",
                      "data-method-package-available", "data-selector-package-available", "data-selector-stage", "data-method-testflight-build-ready", "data-method-adhoc-profile-ready", "data-method-adhoc-identity-ready", "data-method-adhoc-delivery-ready", "data-selector-testflight-build-ready", "data-selector-adhoc-profile-ready", "data-selector-adhoc-identity-ready", "data-selector-adhoc-delivery-ready"):
            self.assertIn(field, build)
        self.assertNotIn("if (!facts.computer.length && answers.computer !== \"none\")",
                         source)

    def test_the_planner_ships_with_every_page(self) -> None:
        page = (REPO_ROOT / "docs" / "website" / "index.html").read_text(encoding="utf-8")
        self.assertIn('assets/route-plan.js', page)
        self.assertIn("data-wizard", page)

    def test_the_registry_is_precached_so_the_wizard_works_offline(self) -> None:
        worker = (REPO_ROOT / "docs" / "website" / "sw.js").read_text(encoding="utf-8")
        self.assertIn("data/installation-methods.json", worker)


if __name__ == "__main__":
    unittest.main()
