"""The three import pipelines, pinned to the handlers that do the work.

'A file picker that reports success and imports nothing' is the failure this
guards: the IPA/TIPA route, the certificate route and the Apple ID sign-in are
each one call away from the working engine, and each of those calls is a fact
about the source that no compiler checks.
"""

from __future__ import annotations

import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent.parent
APP = REPO_ROOT / "KagiStore"


def read(relative: str) -> str:
    return (APP / relative).read_text(encoding="utf-8")


class PackageImportTests(unittest.TestCase):
    def test_universal_route_hands_packages_to_the_library_import(self):
        source = read("App/Environment/AppEnvironment+UniversalImport.swift")
        self.assertIn("case .package:", source)
        self.assertIn("await importSelection(from: url)", source)

    def test_staged_package_is_indexed_in_the_library(self):
        source = read("App/Environment/AppEnvironment+FileImports.swift")
        self.assertIn("libraryStore.importStagedPackage(at: staged)", source)
        # An import that rolled back must not be reported as a success.
        self.assertIn("libraryStore.entries.contains(where: { $0.packageURL == imported })", source)

    def test_library_store_retains_ipa_and_tipa(self):
        source = read("App/State/LibraryStore.swift")
        self.assertIn("func importPackage(at url: URL) async", source)
        for suffix in ("ipa", "tipa"):
            with self.subTest(suffix=suffix):
                self.assertIn(suffix, source)


class CertificateImportTests(unittest.TestCase):
    def test_both_files_can_be_selected_together(self):
        source = read("Features/Certificates/ImportCertificateSheet.swift")
        self.assertIn("allowsMultipleSelection: pickingTarget != nil", source)
        pairing = read("Features/Certificates/ImportCertificateSheet+FileSelection.swift")
        self.assertIn("func pairCredentialFiles", pairing)
        self.assertIn('["p12", "pfx"]', pairing)
        self.assertIn("mobileprovision", pairing)

    def test_security_scoped_access_is_released(self):
        source = read("Features/Certificates/ImportCertificateSheet.swift")
        self.assertIn("startAccessingSecurityScopedResource()", source)
        self.assertIn("stopAccessingSecurityScopedResource()", source)

    def test_import_lands_in_the_keychain_backed_store(self):
        sheet = read("Features/Certificates/ImportCertificateSheet.swift")
        self.assertIn("PKCS12Identity.importFrom", sheet)
        store = read("App/State/SigningStore.swift")
        self.assertIn("func importP12(contentsOf", store)


class AppleIDSignInTests(unittest.TestCase):
    def test_sheet_is_three_steps_over_the_native_authorizer(self):
        source = read("Features/Accounts/AppleIDSignInSheet.swift")
        for section in ("accountStep", "verificationStep", "teamStep"):
            with self.subTest(section=section):
                self.assertIn(section, source)
        self.assertIn("await signingStore.signIn(", source)

    def test_store_runs_grand_slam_and_two_factor(self):
        store = read("App/State/SigningStore.swift")
        self.assertIn("GrandSlamNativeAppleAccountAuthorizer", store)
        self.assertIn("func signIn(email: String, password: String, code: String?) async", store)
        kit = (
            REPO_ROOT
            / "KagiStoreKit"
            / "Sources"
            / "Accounts"
            / "AppleID"
        )
        for name in (
            "GrandSlamNativeAppleAccountAuthorizer.swift",
            "AppleIDGrandSlamSRPExchange.swift",
            "AppleIDTwoFactorChallenge.swift",
        ):
            with self.subTest(file=name):
                self.assertTrue((kit / name).is_file(), name)

    def test_anisette_headers_are_generated_on_device(self):
        kit = REPO_ROOT / "KagiStoreKit" / "Sources" / "OnDevice" / "Anisette"
        for name in ("AnisetteGenerator.swift", "AnisetteRecordVault.swift"):
            with self.subTest(file=name):
                self.assertTrue((kit / name).is_file(), name)


class DeveloperPortalTests(unittest.TestCase):
    """The portal half of the Apple ID session, ported from master's contract."""

    PORTAL = REPO_ROOT / "KagiStoreKit" / "Sources" / "Accounts" / "AppleID" / "AppleDeveloperPortalClient.swift"

    def test_actions_are_the_portal_paths(self):
        source = self.PORTAL.read_text(encoding="utf-8")
        for action in (
            "listDevices.action",
            "addDevice.action",
            "listAppIds.action",
            "addAppId.action",
            "downloadTeamProvisioningProfile.action",
        ):
            with self.subTest(action=action):
                self.assertIn(action, source)
        self.assertIn("https://developerservices2.apple.com", source)
        self.assertIn("QH65B2", source)
        self.assertIn("XABBG36SBA", source)

    def test_identity_headers_come_from_the_session_and_anisette(self):
        source = self.PORTAL.read_text(encoding="utf-8")
        for header in (
            "X-MMe-Client-Info",
            "X-Xcode-Version",
            "X-Apple-App-Info",
            "X-Apple-I-Identity-Id",
            "X-Apple-GS-Token",
        ):
            with self.subTest(header=header):
                self.assertIn(header, source)

    def test_body_is_an_xml_plist_with_the_protocol_fields(self):
        source = self.PORTAL.read_text(encoding="utf-8")
        self.assertIn("PropertyListSerialization.data(", source)
        self.assertIn('payload["protocolVersion"] = "QH65B2"', source)
        self.assertIn('payload["requestId"]', source)

    def test_store_refreshes_usage_through_it(self):
        store = read("App/State/SigningStore.swift")
        self.assertIn("AppleDeveloperPortalClient()", store)
        self.assertIn("func refreshDeveloperPortalUsage(teamIdentifier: String) async", store)
        self.assertIn("developerPortal.appIDs(", store)
        self.assertIn("developerPortal.devices(", store)


class QuickActionWiringTests(unittest.TestCase):
    """The floating + menu offers the seven actions and routes them for real."""

    def test_menu_routes_to_the_named_handlers(self):
        source = read("App/Navigation/RootTabView.swift")
        for anchor in (
            "showQuickPackageImporter = true",
            "showQuickCredentialImporter = true",
            "showQuickAppleID = true",
            "showQuickAddSource = true",
            "showQuickInstallFromURL = true",
            "await refreshEverything()",
            "ProfileSheetRequest(target: .tools, tool: .jit)",
        ):
            with self.subTest(anchor=anchor):
                self.assertIn(anchor, source)

    def test_both_importers_share_one_router(self):
        source = read("App/Navigation/RootTabView.swift")
        self.assertEqual(source.count("environment.routeUniversalImport(url)"), 2)
        library = read("Features/Library/LibraryView.swift")
        self.assertIn("PackageFileTypes.universal", library)


if __name__ == "__main__":
    unittest.main()
