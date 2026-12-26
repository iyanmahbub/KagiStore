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
        self.assertIn("APP_ICON_NAME = AppIcon", first.splitlines())

    def test_manifest_rejects_invalid_bundle_identifier(self) -> None:
        manifest = json.loads(rebrand.DEFAULT_MANIFEST.read_text(encoding="utf-8"))
        manifest["bundle_identifier"] = "invalid"
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "branding.json"
            path.write_text(json.dumps(manifest), encoding="utf-8")
            with self.assertRaises(ValueError):
                rebrand.render(path)

    def test_manifest_rejects_invalid_repository_owner(self) -> None:
        manifest = json.loads(rebrand.DEFAULT_MANIFEST.read_text(encoding="utf-8"))
        manifest["repository_owner"] = "owner with spaces"
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "branding.json"
            path.write_text(json.dumps(manifest), encoding="utf-8")
            with self.assertRaises(ValueError):
                rebrand.render(path)

    def test_manifest_rejects_non_https_repository_url(self) -> None:
        manifest = json.loads(rebrand.DEFAULT_MANIFEST.read_text(encoding="utf-8"))
        manifest["repository_url"] = "http://github.com/iyanmahbub/KagiStore"
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "branding.json"
            path.write_text(json.dumps(manifest), encoding="utf-8")
            with self.assertRaises(ValueError):
                rebrand.render(path)

    def test_manifest_rejects_unsafe_asset_path(self) -> None:
        manifest = json.loads(rebrand.DEFAULT_MANIFEST.read_text(encoding="utf-8"))
        manifest["asset_catalog_path"] = "../outside"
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
        data = rebrand.read_manifest(rebrand.DEFAULT_MANIFEST)
        header = rebrand.render_header(Path("Extensions/Share/Example.swift"), data)
        self.assertIn("//  Example.swift\n//  KagiStoreShare", header)
        self.assertIn("Copyright © 2026 KagiStore. All rights reserved.", header)

    def test_legal_header_is_protected(self) -> None:
        license_text = "// SPDX-License-Identifier: Apache-2.0\n// Copyright 2022 Other Authors\n"
        self.assertTrue(rebrand.has_protected_license_header(license_text))
        self.assertFalse(rebrand.has_protected_license_header("// Copyright © 2026 KagiStore. All rights reserved.\n"))

    def test_asset_metadata_is_deterministic(self) -> None:
        data = rebrand.read_manifest(rebrand.DEFAULT_MANIFEST)
        outputs = rebrand.asset_outputs(data)
        icon = next(content for path, content in outputs.items() if "appiconset" in str(path))
        accent = next(content for path, content in outputs.items() if "colorset" in str(path))
        self.assertIn('"filename": "icon-1024.png"', icon)
        self.assertIn('"red": "0.290"', accent)
        branding = json.loads(outputs[rebrand.ROOT / "docs" / "website" / "assets" / "branding.json"])
        self.assertEqual(branding["repositoryURL"], data["repository_url"])
        self.assertEqual(
            outputs[rebrand.ROOT / "docs" / "website" / "assets" / "app-icon.png"],
            (rebrand.ROOT / data["asset_catalog_path"] / "AppIcon.appiconset" / "icon-1024.png").read_bytes(),
        )
        self.assertEqual(outputs, rebrand.asset_outputs(data))


if __name__ == "__main__":
    unittest.main()
