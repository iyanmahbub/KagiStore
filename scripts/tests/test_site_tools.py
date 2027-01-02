"""Tests for the site's tools, PWA and bootstrapper.

These pin the behaviour a reader relies on: a profile is never uploaded, the
verifier computes a real digest, the manifest is a manifest, the service worker
precaches what it claims to, and the bootstrapper refuses to pretend it can sign
anything.

Copyright © 2026 KagiStore. All rights reserved.
"""

from __future__ import annotations

import json
import shutil
import subprocess
import re
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
SITE = REPO_ROOT / "docs" / "website"


def read(relative: str) -> str:
    return (SITE / relative).read_text(encoding="utf-8")


class QRCodeTests(unittest.TestCase):
    """The QR encoder is checked against a decoder, when node is available."""

    def test_the_encoder_round_trips_through_a_decoder(self):
        if not shutil.which("node"):
            self.skipTest("node is not available")
        script = REPO_ROOT / "scripts" / "tests" / "qr_roundtrip.mjs"
        result = subprocess.run(
            ["node", str(script)], capture_output=True, text=True, check=False,
            cwd=REPO_ROOT)
        self.assertEqual(result.returncode, 0, result.stderr or result.stdout)
        self.assertIn("all round trips decoded", result.stdout)

    def test_the_encoder_is_byte_mode_with_level_m(self):
        source = read("assets/qr.js")
        self.assertIn("push(0b0100, 4)", source)
        self.assertIn("FORMAT_EC_BITS.M", source)
        self.assertIn("ALIGNMENT", source)
        self.assertIn("function peel" if False else "function placeAlignment", source)


class InteractionTests(unittest.TestCase):
    """Loads each page, fires the events a reader would, and reads the result."""

    def test_the_pages_behave(self):
        if not shutil.which("node"):
            self.skipTest("node is not available")
        script = REPO_ROOT / "scripts" / "tests" / "site_harness.mjs"
        result = subprocess.run(["node", str(script)], capture_output=True, text=True,
                                check=False, cwd=REPO_ROOT)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("site harness:", result.stdout)
        self.assertNotIn("FAIL", result.stdout)


class SiteToolsTests(unittest.TestCase):
    def test_the_profile_inspector_never_uploads_the_file(self):
        source = read("assets/site.js")
        inspector = source.split("function wireProfileInspector", 1)[1].split(
            "function escapeXML", 1)[0]
        self.assertIn("FileReader", inspector)
        self.assertNotIn("fetch(", inspector)
        self.assertNotIn("XMLHttpRequest", source)

    def test_the_verifier_uses_web_crypto_sha256(self):
        source = read("assets/site.js")
        self.assertIn('window.crypto.subtle.digest("SHA-256"', source)
        self.assertIn("64 hexadecimal characters", source)

    def test_the_manifest_builder_refuses_a_non_https_package(self):
        source = read("assets/site.js")
        self.assertIn("/^https:\\/\\//i.test(values.ipa)", source)
        self.assertIn("itms-services://?action=download-manifest&url=", source)

    def test_the_open_forwarder_only_follows_the_two_schemes(self):
        source = read("assets/site.js")
        self.assertIn(r"/^(kagistore:\/\/|itms-services:\/\/)/i", source)

    def test_the_link_builder_matches_the_app_routes(self):
        source = read("assets/site.js")
        self.assertIn('var LINK_PARAM_ROUTES = { install: "url", source: "url",'
                      ' certificate: "data", app: "id" };', source)
        page = read("links.html")
        for route in ("refresh", "library", "certificates", "pairing", "jit", "settings",
                      "today", "games", "apps", "search", "downloads", "profile"):
            self.assertIn(f"kagistore://{route}", page)

    def test_the_certificate_cards_read_the_published_record(self):
        source = read("assets/site.js")
        self.assertIn('data-ota-source', source)
        self.assertIn('"ota/certificates.json"', source)
        self.assertIn('status === "revoked"', source)


class ProgressiveWebAppTests(unittest.TestCase):
    def test_the_manifest_is_an_installed_app(self):
        manifest = json.loads(read("manifest.webmanifest"))
        self.assertEqual(manifest["display"], "standalone")
        self.assertTrue(manifest["start_url"].endswith(".html"))
        self.assertGreaterEqual(len(manifest["icons"]), 2)
        self.assertTrue(all((SITE / icon["src"]).exists() for icon in manifest["icons"]))

    def test_the_worker_precaches_every_page_and_exists(self):
        worker = read("sw.js")
        self.assertIn("skipWaiting", worker)
        self.assertIn("clients.claim", worker)
        for page in SITE.glob("*.html"):
            if page.name == "404.html":
                continue
            self.assertIn(f'"{page.name}"', worker)

    def test_every_page_registers_the_tools_and_the_manifest(self):
        index = read("index.html")
        self.assertIn('<link rel="manifest" href="manifest.webmanifest">', index)
        self.assertIn('src="assets/site.js"', index)
        self.assertIn('src="assets/theme.js"', index)
        self.assertIn('src="assets/qr.js"', index)


class AppearanceAndLanguageTests(unittest.TestCase):
    def test_the_theme_is_applied_before_paint(self):
        theme = read("assets/theme.js")
        self.assertIn("data-theme", theme)
        self.assertIn("localStorage", theme)
        self.assertLess(read("index.html").index("assets/theme.js"),
                        read("index.html").index("assets/site.css"))

    def test_forty_five_languages_with_right_to_left_support(self):
        data = json.loads(read("assets/i18n.json"))
        self.assertEqual(len(data["languages"]), 45)
        by_code = {language["code"]: language for language in data["languages"]}
        for code in ("en", "bn", "ar", "es", "fr", "de", "hi", "ru", "zh", "ja", "ko", "tr"):
            self.assertIn(code, by_code)
        for code in ("ar", "he", "fa", "ur"):
            self.assertEqual(by_code[code]["dir"], "rtl")


class InstallHubTests(unittest.TestCase):
    def test_the_four_step_hub_is_sequenced(self):
        page = read("install.html")
        self.assertIn('<ol class="steps">', page)
        for marker in ("Get the apps and switch on the loopback bridge",
                       "Turn on Developer Mode", "Run kagiboot in a-Shell mini",
                       "Trust the developer, then open KagiStore"):
            self.assertIn(marker, page)
        self.assertIn("Apple ID sign-in inside KagiStore is available only after KagiStore has been installed and launched.", page)

    def test_the_hero_has_the_three_actions_and_a_code(self):
        page = read("index.html")
        # Sentence case throughout: the hero reads as a product page, and the
        # first action goes straight to the four-step sequence it promises.
        self.assertIn("Install on iPhone", page)
        self.assertIn("Download IPA", page)
        self.assertIn("Add KagiStore source", page)
        self.assertIn("data-hero-qr", page)
        # The two promises that have to be visible before anything is tapped.
        self.assertIn("iyanmahbub.github.io/KagiStore", page)
        self.assertIn("Apple ID authentication is verified directly with Apple using SRP; the password is not sent in plaintext.", page)

    def test_the_showcase_has_a_screen_per_tab(self):
        page = read("index.html")
        tabs = re.findall(r'data-stage="([a-z]+)"', page)
        self.assertEqual(tabs, ["storefront", "backends", "pairing", "library"])
        for slug in tabs:
            self.assertIn(f'data-stage="{slug}"', page)
            self.assertTrue((SITE / "assets" / "showcase" / f"{slug}.svg").exists())

    def test_the_advisor_asks_the_three_questions(self):
        page = read("index.html")
        for name in ('name="ios"', 'name="network"', 'name="credential"'):
            self.assertIn(name, page)

    def test_help_names_the_error_numbers(self):
        page = read("help.html")
        for marker in ("-29004", "-20970", "Portal 1100", "Developer Mode",
                       "Untrusted Enterprise Developer"):
            self.assertIn(marker, page)


class BootstrapperTests(unittest.TestCase):
    def test_the_bootstrapper_binds_loopback_and_promises_nothing_it_cannot_do(self):
        python_script = (REPO_ROOT / "scripts" / "bootstrap" / "kagiboot.py").read_text(
            encoding="utf-8")
        self.assertIn('("127.0.0.1", port)', python_script)
        self.assertIn("it does not sign anything", python_script)
        self.assertIn("ThreadingHTTPServer", python_script)
        node_script = (REPO_ROOT / "scripts" / "bootstrap" / "kagiboot.js").read_text(
            encoding="utf-8")
        self.assertIn('"127.0.0.1"', node_script)
        self.assertIn("kagistore://install?url=", node_script)

    def test_the_served_copy_is_the_repository_script(self):
        for name in ("install.sh", "kagiboot.py", "kagiboot.js"):
            source = (REPO_ROOT / "scripts" / "bootstrap" / name).read_text(encoding="utf-8")
            served = (SITE / "bootstrap" / name).read_text(encoding="utf-8")
            for line in source.splitlines():
                self.assertIn(line, served)

    def test_the_entry_point_checks_the_runtime_before_downloading(self):
        script = (REPO_ROOT / "scripts" / "bootstrap" / "install.sh").read_text(encoding="utf-8")
        self.assertIn("command -v python3", script)
        self.assertIn("command -v node", script)
        self.assertIn("mktemp -d", script)
        self.assertIn("trap cleanup EXIT", script)

    def test_the_python_bootstrapper_reports_its_environment(self):
        script = REPO_ROOT / "scripts" / "bootstrap" / "kagiboot.py"
        result = subprocess.run(
            ["python3", str(script), "--check"], capture_output=True, text=True, check=False)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("environment is usable", result.stdout)


if __name__ == "__main__":
    unittest.main()
