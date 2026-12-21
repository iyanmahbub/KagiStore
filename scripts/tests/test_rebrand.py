from __future__ import annotations

import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import rebrand


class BrandingManifestTests(unittest.TestCase):
    def test_default_render_is_stable_and_has_no_timestamp(self) -> None:
        first = rebrand.render(rebrand.DEFAULT_MANIFEST)
        second = rebrand.render(rebrand.DEFAULT_MANIFEST)
        self.assertEqual(first, second)
        self.assertNotIn("generated", first.lower())
        self.assertIn("APP_WEBSITE_URL = https://iyanmahbub.github.io/KagiStore", first.splitlines())
        self.assertIn("APP_IPA_FILENAME = KagiStore.ipa", first.splitlines())

    def test_manifest_rejects_invalid_bundle_identifier(self) -> None:
        manifest = json.loads(rebrand.DEFAULT_MANIFEST.read_text(encoding="utf-8"))
        manifest["bundle_identifier"] = "invalid"
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "branding.json"
            path.write_text(json.dumps(manifest), encoding="utf-8")
            with self.assertRaises(ValueError):
                rebrand.render(path)

    def test_manifest_rejects_non_https_repository_url(self) -> None:
        manifest = json.loads(rebrand.DEFAULT_MANIFEST.read_text(encoding="utf-8"))
        manifest["repository_url"] = "http://example.com/repository"
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "branding.json"
            path.write_text(json.dumps(manifest), encoding="utf-8")
            with self.assertRaises(ValueError):
                rebrand.render(path)

    def test_manifest_rejects_unsafe_ipa_filename(self) -> None:
        manifest = json.loads(rebrand.DEFAULT_MANIFEST.read_text(encoding="utf-8"))
        manifest["ipa_filename"] = "../application.ipa"
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "branding.json"
            path.write_text(json.dumps(manifest), encoding="utf-8")
            with self.assertRaises(ValueError):
                rebrand.render(path)

    def test_header_uses_target_and_copyright_holder(self) -> None:
        header = rebrand.render_header(Path("Extensions/Share/Example.swift"), "KagiStore")
        self.assertIn("//  Example.swift\n//  KagiStoreShare", header)
        self.assertIn("Copyright © 2026 KagiStore. All rights reserved.", header)


if __name__ == "__main__":
    unittest.main()
