#!/usr/bin/env python3
"""The install surface the landing page promises must exist as files.

The landing page tells a reader to pipe a bootstrapper into a shell, to download
two loopback files, to add a source document and to hand iOS a manifest. Each of
those is a claim about a path being served, so each one is checked here against
what the builder actually writes, and the two documents iOS parses are parsed
back rather than pattern-matched.
"""

from __future__ import annotations

import json
import plistlib
import sys
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SITE = ROOT / "docs" / "website"
BUNDLE = json.loads((SITE / "assets" / "branding.json").read_text(encoding="utf-8"))
RECORD = json.loads((SITE / "data" / "releases.json").read_text(encoding="utf-8"))


def read(relative: str) -> str:
    return (SITE / relative).read_text(encoding="utf-8")


class InstallAssetsTest(unittest.TestCase):
    def test_loopback_profiles_exist_at_both_addresses(self) -> None:
        for root_name, profile_name in (("loopback.yaml", "Loopback.yaml"),
                                        ("Loopback.conf", "Loopback.conf")):
            with self.subTest(name=root_name):
                self.assertTrue((SITE / root_name).is_file(), root_name)
                self.assertEqual((SITE / root_name).read_bytes(),
                                 (SITE / "profiles" / profile_name).read_bytes())

    def test_loopback_yaml_is_a_template_not_a_device_route(self) -> None:
        text = read("loopback.yaml")
        self.assertIn("mixed-port: 51820", text)
        self.assertIn("bind-address: 127.0.0.1", text)
        self.assertIn("server: 10.7.0.1", text)
        self.assertIn("port: 49152", text)
        self.assertIn("allow-lan: false", text)
        self.assertIn("Template only", text)
        self.assertIn("no authenticated device service", text)

    def test_wireguard_profile_does_not_pretend_to_hold_keys(self) -> None:
        text = read("Loopback.conf")
        self.assertIn("[Interface]", text)
        self.assertIn("[Forward]", text)
        self.assertIn("10.7.0.1:49152", text)
        self.assertIn("working remote-device route", text)
        self.assertNotIn("PrivateKey", text)
        self.assertNotIn("PublicKey", text)

    def test_kagiboot_copy_matches_the_tested_bootstrapper(self) -> None:
        served = read("kagiboot/install.sh")
        source = read("bootstrap/install.sh")
        self.assertEqual(served, source.replace("/KagiStore/bootstrap}",
                                                 "/KagiStore/kagiboot}", 1))
        self.assertIn("KagiStore/kagiboot}", served)
        for name in ("kagiboot.py", "kagiboot.js"):
            with self.subTest(script=name):
                self.assertEqual((SITE / "kagiboot" / name).read_bytes(),
                                 (SITE / "bootstrap" / name).read_bytes())

    def test_bootstrapper_keeps_its_promises(self) -> None:
        """It starts a local console and touches nothing on its own."""
        text = read("kagiboot/install.sh")
        self.assertIn("127.0.0.1", text)
        self.assertIn("8848", text)
        for forbidden in ("security add-trusted-cert", "login", "password"):
            self.assertNotIn(forbidden, text.lower().replace("nothing is installed",
                                                             ""))


class IOSDocumentsTest(unittest.TestCase):
    def test_manifest_is_a_plist_ios_can_read(self) -> None:
        data = plistlib.loads((SITE / "manifest.plist").read_bytes())
        items = data["items"]
        verified = [
            artifact
            for release in RECORD["releases"]
            for artifact in release.get("artifacts", [])
            if artifact.get("verified") is True
            and len(str(artifact.get("sha256", ""))) == 64
            and str(artifact.get("url", "")).startswith("https://")
        ]
        if not verified:
            self.assertEqual(items, [])
            return
        self.assertEqual(len(items), 1)
        item = items[0]
        kinds = {asset["kind"]: asset["url"] for asset in item["assets"]}
        self.assertIn("software-package", kinds)
        self.assertTrue(kinds["software-package"].startswith("https://"))
        self.assertIn(".ipa", kinds["software-package"])
        self.assertEqual(item["metadata"]["bundle-identifier"],
                         BUNDLE["bundleIdentifier"])
        self.assertEqual(item["metadata"]["kind"], "software")
        latest = max(RECORD["releases"], key=lambda entry: entry["version"])
        self.assertEqual(item["metadata"]["bundle-version"], latest["version"])

    def test_source_document_lists_only_verified_versions(self) -> None:
        source = json.loads(read("kagistore.json"))
        self.assertTrue(source["identifier"].startswith(BUNDLE["bundleIdentifier"]))
        self.assertEqual(len(source["apps"]), 1)
        app = source["apps"][0]
        self.assertEqual(app["bundleIdentifier"], BUNDLE["bundleIdentifier"])
        verified = [
            artifact
            for release in RECORD["releases"]
            for artifact in release.get("artifacts", [])
            if artifact.get("verified") is True and len(str(artifact.get("sha256", ""))) == 64
        ]
        self.assertEqual(len(app["versions"]), 1 if verified else 0)
        for version in app["versions"]:
            self.assertEqual(len(version["sha256"]), 64)
            self.assertTrue(version["downloadURL"].startswith("https://"))


class LandingPageTest(unittest.TestCase):
    def setUp(self) -> None:
        self.page = read("index.html")
        self.install = read("install.html")
        self.site_js = read("assets/site.js")

    def test_order_matches_the_sequence_a_device_needs(self) -> None:
        anchors = ["#official", "#compatibility", "#steps", "#routes",
                   "#troubleshooting", "#tools"]
        positions = [self.page.index(f'id="{anchor[1:]}"') for anchor in anchors]
        self.assertEqual(positions, sorted(positions))

    def test_official_sources_and_credential_promise(self) -> None:
        self.assertIn("iyanmahbub.github.io/KagiStore", self.page)
        self.assertIn("github.com/iyanmahbub/KagiStore", self.page)
        self.assertIn("Apple handles your sign-in.", self.page)
        self.assertIn("the password is not sent in plaintext", self.page)

    def test_matrix_states_every_supported_release(self) -> None:
        for row in ("iOS 27 and later", "iOS 26.4 – 26.x", "iOS 17.4 – 26.3",
                    "iOS 17.0 – 17.3", "Earlier than iOS 17.0"):
            with self.subTest(row=row):
                self.assertIn(row, self.page)

    def test_first_install_routes_state_real_prerequisites(self) -> None:
        for expectation in (
            "First install needs a signer or computer",
            "Existing on-device signer",
            "Mac with Xcode",
            "Ad Hoc OTA or TestFlight",
            "no supported first-install route",
            "kagiboot runs a local console",
            "does not create a certificate",
            "clashmi://install-config?url=",
        ):
            with self.subTest(fragment=expectation):
                self.assertIn(expectation, self.page)
        self.assertNotIn("Four steps, no computer", self.page)
        self.assertNotIn("No-PC terminal bootstrap", self.page)
        self.assertNotIn("No computer at any point on iOS 27", self.page)

    def test_every_install_guide_respects_the_live_transport_boundary(self) -> None:
        install = read("install.html")
        wizard = read("wizard.html")
        bootstrapper = read("bootstrapper.html")
        pairing = read("pairing.html")
        self.assertIn("live device transport", install)
        self.assertIn("live transport is not connected", wizard)
        self.assertIn("cannot sign or install an app", bootstrapper)
        self.assertIn("not connected end to end", pairing)
        self.assertNotIn("phone pairs itself", install)
        self.assertNotIn("asks for a six-digit code on the phone itself", pairing)
        self.assertNotIn("copies the package over AFC", install)
        self.assertNotIn("scripts/bootstrap/kagiboot.py", pairing)

    def test_loopback_page_describes_only_local_diagnostics(self) -> None:
        loopback = read("loopback.html")
        self.assertIn("A local responder is not a device connection", loopback)
        self.assertIn("no forwarding or outbound connection", loopback)
        self.assertIn("does not create a device connection", loopback)
        self.assertNotIn("works over mobile data", loopback)
        self.assertNotIn("KagiStore sweeps the subnet", loopback)

    def test_runtime_and_signing_floors_are_distinct(self) -> None:
        compatibility = read("compatibility.html")
        self.assertIn("Minimum iOS", compatibility)
        self.assertIn("On-device signing minimum", compatibility)
        self.assertIn("17.0+", self.page)
        self.assertIn("17.4+", self.page)

    def test_bengali_install_copy_does_not_claim_computerless_first_install(self) -> None:
        translations = json.loads(read("assets/i18n.json"))
        bengali = next(item for item in translations["languages"] if item["code"] == "bn")["strings"]
        self.assertIn("সাইনিং অ্যাপ বা কম্পিউটার দরকার", bengali["chipNoPc"])
        self.assertNotIn("কম্পিউটারও লাগে না", bengali["heroLead"])
        self.assertIn("সমর্থিত ইনস্টল হ্যান্ডঅফ", bengali["heroLead"])

    def test_pairing_copy_does_not_claim_a_live_transport(self) -> None:
        self.assertIn("live remote-pairing transport is not connected", self.page)
        self.assertNotIn("phone pairs with itself from a six-digit code", self.page)

    def test_alternative_routes_are_addressable(self) -> None:
        self.assertIn('href="manifest.plist"', self.page)
        self.assertIn('href="kagistore.json"', self.page)
        self.assertIn("itms-services://?action=download-manifest", self.install)
        self.assertIn("manifest.plist", self.install)
        self.assertIn('href="ota-install.html"', self.install)
        self.assertIn('href="verify.html"', self.page)
        self.assertIn('href="links.html"', self.page)

    def test_troubleshooting_covers_the_known_codes(self) -> None:
        for code in ("-29004", "-20970", "127.0.0.1:51820", "10.7.0.1:49152",
                     "ten App IDs in seven days"):
            with self.subTest(code=code):
                self.assertIn(code, self.page)

    def test_prerequisite_apps_are_one_tap_from_the_app_store(self) -> None:
        for app_id, slug, name in (("id1543537943", "a-shell-mini", "a-Shell mini"),
                                   ("id6743051619", "clash-mi", "Clash Mi"),
                                   ("id1441195209", "wireguard", "WireGuard")):
            with self.subTest(app=name):
                self.assertIn(f"https://apps.apple.com/app/{slug}/{app_id}", self.page)
                self.assertIn(name, self.page)

    def test_the_one_tap_profile_names_itself_and_never_overwrites(self) -> None:
        self.assertIn(
            "clashmi://install-config?url=https%3A%2F%2Fiyanmahbub.github.io%2FKagiStore"
            "%2Floopback.yaml&amp;name=KagiStore%20Loopback&amp;overwrite=false",
            self.page)
        self.assertIn('href="Loopback.conf" download', self.page)

    def test_every_published_command_has_a_copy_control(self) -> None:
        self.assertIn('id="kagiboot-command"', self.page)
        self.assertIn('data-copy-target="#kagiboot-command"', self.page)
        self.assertIn('data-copy-target="#source-address"', self.page)
        self.assertIn('data-copy-target="#install-primary-command"', self.install)
        self.assertIn('data-copy-target="#install-mirror-command"', self.install)
        self.assertIn('data-handoff-interface="ota-link"', self.install)

    def test_troubleshooting_is_an_accordion_with_the_five_answers(self) -> None:
        accordion = self.page.split('<div class="faq">', 1)[1].split("</div>", 1)[0]
        self.assertEqual(accordion.count("<details"), 5)
        for fragment in ("-29004", "-20970", "Personal Hotspot", "Direct link",
                         "ten App IDs in seven days"):
            with self.subTest(fragment=fragment):
                self.assertIn(fragment, accordion)

    def test_desktop_companions_are_present(self) -> None:
        self.assertIn("data-companion-qr", self.page)
        self.assertIn('href="links.html"', self.page)
        self.assertIn('href="verify.html"', self.page)
        self.assertIn("crypto.subtle", self.site_js)
        self.assertIn("SHA-256", self.site_js)

    def test_the_hero_states_release_state_and_trust(self) -> None:
        self.assertIn("data-hero-release", self.page)
        self.assertIn("iyanmahbub.github.io/KagiStore", self.page)
        self.assertIn("Direct Apple Authentication · No KagiStore Credential Server", self.page)

    def test_terminology_is_signing_backend(self) -> None:
        lowered = self.page.lower()
        self.assertIn("signing backends", lowered)
        self.assertNotIn("signing engine", lowered)


class MobileLayoutTests(unittest.TestCase):
    """The install page is read on a phone first, often one-handed."""

    def setUp(self) -> None:
        self.css = (SITE / "assets" / "site.css").read_text(encoding="utf-8")
        self.flat = " ".join(self.css.split())

    def block(self, query: str) -> str:
        """The body of one media block, whitespace normalised."""
        start = self.css.index(query)
        depth, i = 0, self.css.index("{", start)
        end = i
        while end < len(self.css):
            depth += self.css[end] == "{"
            depth -= self.css[end] == "}"
            if depth == 0:
                break
            end += 1
        return " ".join(self.css[i + 1:end].split())

    def test_headings_scale_instead_of_jumping(self) -> None:
        for selector in ("h1", "h2"):
            with self.subTest(selector=selector):
                self.assertRegex(self.css, rf"(?m)^{selector} \{{[^}}]*font-size: clamp\(")

    def test_cards_never_pad_less_than_twenty_pixels(self) -> None:
        self.assertIn("padding: clamp(1.25rem, 2.5vw, 1.5rem);", self.css)
        self.assertIn("padding: 20px;", self.block("@media (max-width: 767px)"))

    def test_grids_collapse_to_one_column_on_a_phone(self) -> None:
        phone = self.block("@media (max-width: 767px)")
        self.assertIn(".grid.three", phone)
        self.assertIn("grid-template-columns: minmax(0, 1fr);", phone)
        # The bento is a grid too, and it stacks on a phone.
        self.assertIn(".bento", phone)

    def test_the_narrow_phone_breakpoint_takes_the_full_width(self) -> None:
        narrow = self.block("@media (max-width: 430px)")
        self.assertIn(".store-row { grid-template-columns: minmax(0, 1fr); }", narrow)
        self.assertIn(".cta-row .button { width: 100%; justify-content: center; }", narrow)

    def test_long_addresses_wrap_instead_of_widening_the_page(self) -> None:
        self.assertIn("overflow-wrap: anywhere;", self.css)
        self.assertIn("overflow-wrap: break-word;", self.css)
        self.assertIn(".code code { white-space: pre; }", self.flat)
        self.assertIn("overflow-x: auto;", self.css)
        # A fixed minimum width is how a page starts scrolling sideways. It is
        # allowed only inside a scrolling frame — a wide table, a code block —
        # never on a layout container.
        for match in re.finditer(r"(?s)([^{}]+)\{[^{}]*min-width: (\d+)px", self.css):
            selector, width = match.group(1).strip().splitlines()[-1], int(match.group(2))
            if any(name in selector for name in ("table", "matrix", "code", "pre", "phone")):
                continue
            self.assertLessEqual(width, 375, selector)

    def test_both_appearances_define_their_own_text_and_border_colours(self) -> None:
        # Light, dark and the two explicit appearance blocks all define them.
        self.assertGreaterEqual(self.css.count("--text:"), 2)
        self.assertGreaterEqual(self.css.count("--border:"), 2)
        self.assertIn("prefers-contrast: more", self.css)


if __name__ == "__main__":
    sys.exit(0 if unittest.main(exit=False).result.wasSuccessful() else 1)
