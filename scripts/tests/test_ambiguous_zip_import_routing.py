from __future__ import annotations

import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
IMPORTS = (ROOT / "KagiStore/App/Environment/AppEnvironment+FileImports.swift").read_text(
    encoding="utf-8"
)


class AmbiguousZIPImportRoutingTests(unittest.TestCase):
    def test_mixed_app_and_credential_archives_are_not_auto_imported(self) -> None:
        self.assertIn("let hasPackageCandidate = containsAppPayload || !nestedIPAs.isEmpty", IMPORTS)
        self.assertIn("let hasCredentialCandidate = !identities.isEmpty || !profiles.isEmpty", IMPORTS)
        mixed_guard = IMPORTS.index("if hasPackageCandidate && hasCredentialCandidate")
        inbox_route = IMPORTS.index("moveStagedFileToInbox(archive)", mixed_guard)
        package_route = IMPORTS.index("if containsAppPayload", mixed_guard)
        self.assertLess(mixed_guard, inbox_route)
        self.assertLess(inbox_route, package_route)
        self.assertIn("choose each item explicitly", IMPORTS)

    def test_single_unambiguous_package_or_certificate_routes_remain_available(self) -> None:
        self.assertIn("if containsAppPayload", IMPORTS)
        self.assertIn("if nestedIPAs.count == 1, let nestedIPA = nestedIPAs.first", IMPORTS)
        self.assertIn("if identities.count == 1, profiles.count == 1", IMPORTS)
        self.assertIn("CertificateArchivePasswordDiscovery.discover(in: files)", IMPORTS)

    def test_multiple_or_incomplete_credentials_remain_in_inbox(self) -> None:
        self.assertIn('let destination = try moveStagedFileToInbox(archive)', IMPORTS)
        self.assertIn('importStatus = "Imported \\(destination.lastPathComponent) to the Library inbox."', IMPORTS)


if __name__ == "__main__":
    unittest.main()
