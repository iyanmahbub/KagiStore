"""Tests for the OTA install manifest builder."""

from __future__ import annotations

import importlib.util
import plistlib
import sys
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent.parent


def _load(name: str, relative: str):
    spec = importlib.util.spec_from_file_location(name, REPO_ROOT / relative)
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


ota = _load("ota_manifest", "scripts/ota_manifest.py")

IPA_URL = (
    "https://github.com/iyanmahbub/KagiStore/releases/download/v1.0.0/KagiStore.ipa")
MANIFEST_URL = (
    "https://github.com/iyanmahbub/KagiStore/releases/latest/download/manifest.plist")


def manifest(**overrides):
    values = {
        "package_url": IPA_URL,
        "bundle_identifier": "app.kagistore.ios",
        "title": "KagiStore",
        "version": "1.0.0",
        "build": "1",
    }
    values.update(overrides)
    return ota.make_manifest(**values)


class ManifestBodyTests(unittest.TestCase):
    def test_software_package_is_the_ipa(self):
        body = manifest()
        asset = body["items"][0]["assets"][0]
        self.assertEqual(asset["kind"], "software-package")
        self.assertEqual(asset["url"], IPA_URL)
        self.assertTrue(asset["url"].endswith(".ipa"))

    def test_metadata_names_the_package_identity(self):
        metadata = manifest()["items"][0]["metadata"]
        self.assertEqual(metadata["bundle-identifier"], "app.kagistore.ios")
        self.assertEqual(metadata["bundle-version"], "1.0.0")
        self.assertEqual(metadata["kind"], "software")
        self.assertEqual(metadata["title"], "KagiStore")

    def test_rendered_plist_round_trips(self):
        data = ota.render(manifest())
        parsed = plistlib.loads(data)
        self.assertEqual(
            parsed["items"][0]["assets"][0]["url"], IPA_URL)
        self.assertEqual(
            parsed["items"][0]["metadata"]["bundle-version"], "1.0.0")


class ManifestRefusalTests(unittest.TestCase):
    def test_manifest_url_is_not_accepted_as_the_package(self):
        with self.assertRaises(ota.ManifestError) as caught:
            manifest(package_url=MANIFEST_URL)
        self.assertIn(".ipa", str(caught.exception))

    def test_plain_http_package_url_is_refused(self):
        with self.assertRaises(ota.ManifestError):
            manifest(package_url="http://example.com/KagiStore.ipa")

    def test_missing_scheme_is_refused(self):
        with self.assertRaises(ota.ManifestError):
            manifest(package_url="example.com/KagiStore.ipa")

    def test_query_string_does_not_hide_the_extension(self):
        with self.assertRaises(ota.ManifestError):
            manifest(package_url="https://example.com/manifest.plist?sig=abc")

    def test_query_string_on_an_ipa_is_accepted(self):
        body = manifest(package_url="https://example.com/KagiStore.ipa?sig=abc")
        self.assertIn(".ipa", body["items"][0]["assets"][0]["url"])

    def test_bundle_identifier_must_have_a_dot_and_no_spaces(self):
        for value in ("kagistore", "app.kagistore .ios", "app..ios", "", ".ios"):
            with self.assertRaises(ota.ManifestError, msg=value):
                manifest(bundle_identifier=value)

    def test_version_and_build_must_be_present_without_spaces(self):
        for field in ("version", "build"):
            with self.assertRaises(ota.ManifestError, msg=field):
                manifest(**{field: "  "})
            with self.assertRaises(ota.ManifestError, msg=field):
                manifest(**{field: "1 0"})

    def test_title_must_be_present(self):
        with self.assertRaises(ota.ManifestError):
            manifest(title="   ")


class CommandLineTests(unittest.TestCase):
    def test_writes_a_manifest_that_points_at_the_package(self):
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory) / "manifest.plist"
            code = ota.main([
                "--package-url", IPA_URL,
                "--bundle-identifier", "app.kagistore.ios",
                "--title", "KagiStore",
                "--version", "1.0.0",
                "--build", "1",
                "-o", str(output),
            ])
            self.assertEqual(code, 0)
            parsed = plistlib.loads(output.read_bytes())
            self.assertEqual(parsed["items"][0]["assets"][0]["url"], IPA_URL)

    def test_refuses_to_write_a_manifest_that_would_not_install(self):
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory) / "manifest.plist"
            code = ota.main([
                "--package-url", MANIFEST_URL,
                "--bundle-identifier", "app.kagistore.ios",
                "--title", "KagiStore",
                "--version", "1.0.0",
                "--build", "1",
                "-o", str(output),
            ])
            self.assertEqual(code, 1)
            self.assertFalse(output.exists())


if __name__ == "__main__":
    unittest.main()
