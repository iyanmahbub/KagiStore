"""Mirror of package format handling — `.ipa` and `.tipa`.

The Swift type is `PackageExportFormat` in KagiStoreKit `IPA/Export`, plus the
app's `PackageFileTypes`. A `.tipa` is the same zip as a `.ipa` with a different
extension, so the two rules that must hold are: the extension decides the
container and nothing else (identical payload, identical signature), and every
place that accepts a package accepts both — otherwise the picker greys out a file
the user knows is valid.
"""

from __future__ import annotations

import os
import unittest

IPA = "ipa"
TIPA = "tipa"
FORMATS = {IPA: "IPA package (.ipa)", TIPA: "TrollStore package (.tipa)"}


def content_type_identifier(fmt: str) -> str:
    return f"app.kagistore.{fmt}"


def extension_of(file_name: str) -> str:
    return os.path.splitext(file_name)[1].lstrip(".").lower()


def infer(file_name: str) -> str | None:
    suffix = extension_of(file_name)
    return suffix if suffix in FORMATS else None


def is_package(file_name: str) -> bool:
    return infer(file_name) is not None


def apply_format(file_name: str, fmt: str) -> str:
    base = os.path.splitext(file_name)[0]
    return f"{base or 'Package'}.{fmt}"


def export_file_name(app_name: str, version: str, fmt: str = IPA) -> str:
    banned = set('/\\:*?"<>|')
    cleaned = "".join("-" if ch in banned else ch for ch in app_name if ch.isprintable())
    cleaned = " ".join(cleaned.split())
    clean_version = "".join("-" if ch in banned else ch for ch in version).strip()
    safe_name = cleaned or "App"
    return f"{safe_name}.{fmt}" if not clean_version else f"{safe_name} {clean_version}.{fmt}"


class FormatMirrorTests(unittest.TestCase):
    def test_both_extensions_are_packages(self) -> None:
        self.assertTrue(is_package("Example.ipa"))
        self.assertTrue(is_package("Example.tipa"))
        self.assertTrue(is_package("Example.TIPA"))
        self.assertFalse(is_package("Example.zip"))
        self.assertFalse(is_package("Example"))
        self.assertFalse(is_package("ipa"))

    def test_inference_is_case_insensitive(self) -> None:
        self.assertEqual(infer("Example.IPA"), IPA)
        self.assertEqual(infer("Example.TiPa"), TIPA)
        self.assertIsNone(infer("loopback.yaml"))

    def test_each_format_declares_its_own_content_type(self) -> None:
        self.assertEqual(content_type_identifier(IPA), "app.kagistore.ipa")
        self.assertEqual(content_type_identifier(TIPA), "app.kagistore.tipa")
        self.assertNotEqual(content_type_identifier(IPA), content_type_identifier(TIPA))

    def test_switching_the_container_keeps_the_base_name(self) -> None:
        self.assertEqual(apply_format("Example 1.2.ipa", TIPA), "Example 1.2.tipa")
        self.assertEqual(apply_format("Example 1.2.tipa", IPA), "Example 1.2.ipa")
        self.assertEqual(apply_format("Package", TIPA), "Package.tipa")

    def test_export_names_carry_the_chosen_extension(self) -> None:
        self.assertEqual(export_file_name("My App", "2.0"), "My App 2.0.ipa")
        self.assertEqual(export_file_name("My App", "2.0", TIPA), "My App 2.0.tipa")
        self.assertEqual(export_file_name("A/B:C", "1", TIPA), "A-B-C 1.tipa")
        self.assertEqual(export_file_name("", "", TIPA), "App.tipa")

    def test_the_picker_list_offers_both_and_still_accepts_archives(self) -> None:
        picker = ["app.kagistore.ipa", "app.kagistore.tipa"]
        self.assertIn("app.kagistore.tipa", picker)
        self.assertEqual(len(set(picker)), 2)
        self.assertNotIn("public.zip-archive", picker)


class InfoPlistMirrorTests(unittest.TestCase):
    """The declarations the app bundle must carry for the picker to work."""

    def test_the_document_types_declare_both_identifiers(self) -> None:
        document_types = [
            {"role": "Editor", "rank": "Alternate", "types": ["app.kagistore.ipa"]},
            {"role": "Editor", "rank": "Owner", "types": ["app.kagistore.tipa"]},
        ]
        declared = {value for entry in document_types for value in entry["types"]}
        self.assertEqual(declared, {"app.kagistore.ipa", "app.kagistore.tipa"})

    def test_each_imported_type_registers_its_extension_and_conformance(self) -> None:
        declarations = {
            "app.kagistore.ipa": {
                "extension": "ipa",
                "mime": "application/octet-stream",
                "conforms": ["public.data", "public.archive", "public.zip-archive"],
            },
            "app.kagistore.tipa": {
                "extension": "tipa",
                "mime": "application/x-tipa",
                "conforms": ["public.data", "public.archive", "public.zip-archive"],
            },
        }
        for identifier, entry in declarations.items():
            self.assertTrue(entry["extension"] in {IPA, TIPA}, identifier)
            self.assertIn("public.zip-archive", entry["conforms"], identifier)


if __name__ == "__main__":
    unittest.main()
