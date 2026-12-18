"""Checks the local build inputs used by the package and setup script."""
from __future__ import annotations

import hashlib
import plistlib
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


class BuildInputTests(unittest.TestCase):
    def test_signing_package_resolves_framework_slices(self) -> None:
        manifest = (ROOT / "KagiStoreCore/Package.swift").read_text(encoding="utf-8")
        self.assertIn('.package(path: "Frameworks/OpenSSL")', manifest)

        package = ROOT / "KagiStoreCore/Frameworks/OpenSSL"
        package_manifest = (package / "Package.swift").read_text(encoding="utf-8")
        self.assertIn('path: "Frameworks/OpenSSL.xcframework"', package_manifest)
        framework = package / "Frameworks/OpenSSL.xcframework"
        with (framework / "Info.plist").open("rb") as source:
            libraries = plistlib.load(source)["AvailableLibraries"]
        supported = set()
        for library in libraries:
            binary = framework / library["LibraryIdentifier"] / library["BinaryPath"]
            self.assertTrue(binary.is_file(), f"Missing framework binary: {binary}")
            for architecture in library["SupportedArchitectures"]:
                supported.add((library["SupportedPlatform"], library.get("SupportedPlatformVariant"), architecture))
        self.assertTrue({("ios", None, "arm64"), ("ios", "simulator", "arm64"), ("macos", None, "arm64")} <= supported)

    def test_runtime_archive_matches_setup_checksum(self) -> None:
        script = (ROOT / "scripts/setup-deps.sh").read_text(encoding="utf-8")
        relative = "scripts/resources/ElleKit/ellekit_1.2_iphoneos-arm64.deb"
        self.assertIn(f'${{ROOT_DIR}}/{relative}', script)
        checksum = re.search(r'^ELLEKIT_DEB_SHA256="([0-9a-f]{64})"$', script, re.MULTILINE)
        self.assertIsNotNone(checksum)
        assert checksum is not None
        actual = hashlib.sha256((ROOT / relative).read_bytes()).hexdigest()
        self.assertEqual(actual, checksum.group(1))


if __name__ == "__main__":
    unittest.main()
