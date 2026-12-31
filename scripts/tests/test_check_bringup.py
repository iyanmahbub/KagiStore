"""Tests for the bringup precondition checker.

The positive case runs against this repository. The negative cases feed the same
functions the shapes a Mac runner must fail on, so the checker is not merely
asserting that today's files happen to agree.
"""

from __future__ import annotations

import importlib.util
import json
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent.parent
SPEC = importlib.util.spec_from_file_location(
    "check_bringup", REPO_ROOT / "scripts" / "check_bringup.py")
check_bringup = importlib.util.module_from_spec(SPEC)
assert SPEC.loader is not None
SPEC.loader.exec_module(check_bringup)

ENTITLEMENTS_TEMPLATE = """<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>com.apple.security.application-groups</key>
<array><string>{group}</string></array>
</dict></plist>
"""

INFO_TEMPLATE = """<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>{bundle}</string>
<key>KagiApplicationGroupIdentifier</key><string>{group}</string>
</dict></plist>
"""


class PositiveCaseTests(unittest.TestCase):
    def test_this_repository_passes(self) -> None:
        self.assertEqual(check_bringup.main(), 0)

    def test_the_identity_is_defined_once(self) -> None:
        branding = json.loads((REPO_ROOT / "config" / "branding.json").read_text(encoding="utf-8"))
        xcconfig = (REPO_ROOT / "config" / "Branding.xcconfig").read_text(encoding="utf-8")
        self.assertEqual(check_bringup.check_identity(branding, xcconfig), [])

    def test_both_extensions_derive_their_identifier(self) -> None:
        spec = (REPO_ROOT / "project.yml").read_text(encoding="utf-8")
        self.assertEqual(check_bringup.check_project_spec(spec), [])


class NegativeCaseTests(unittest.TestCase):
    def test_a_second_bundle_identifier_is_reported(self) -> None:
        branding = {"bundle_identifier": "app.other.ios", "entitlements_prefix": "group.app.other.ios"}
        xcconfig = "APP_BUNDLE_ID_BASE = app.kagistore.ios\nAPP_GROUP_ID = group.app.kagistore.other\n"
        problems = check_bringup.check_identity(branding, xcconfig)
        self.assertTrue(any("disagrees" in problem for problem in problems))
        self.assertTrue(any("not derived" in problem for problem in problems))

    def test_an_extra_app_group_is_reported(self) -> None:
        contents = {"x.entitlements": ENTITLEMENTS_TEMPLATE.format(group="group.someone.else")}
        self.assertTrue(check_bringup.check_entitlement(contents))

    def test_an_extension_keychain_group_is_reported(self) -> None:
        raw = ENTITLEMENTS_TEMPLATE.format(group="$(APP_GROUP_ID)").replace(
            "</dict>",
            "<key>keychain-access-groups</key><array><string>shared</string></array></dict>")
        problems = check_bringup.check_entitlement(
            {"Extensions/Share/KagiStoreShare.entitlements": raw})
        self.assertTrue(any("keychain" in problem for problem in problems))

    def test_main_app_keychain_group_is_allowed(self) -> None:
        raw = ENTITLEMENTS_TEMPLATE.format(group="$(APP_GROUP_ID)").replace(
            "</dict>",
            "<key>keychain-access-groups</key><array><string>app-group</string></array></dict>")
        self.assertEqual(
            check_bringup.check_entitlement({"KagiStore/Resources/KagiStore.entitlements": raw}),
            [],
        )

    def test_a_hard_coded_bundle_identifier_is_reported(self) -> None:
        contents = {"Info.plist": INFO_TEMPLATE.format(
            bundle="app.kagistore.ios", group="$(APP_GROUP_ID)")}
        problems = check_bringup.check_info_plist(contents)
        self.assertTrue(any("hard-codes" in problem for problem in problems))

    def test_credential_material_in_an_extension_is_reported(self) -> None:
        problems = check_bringup.check_extension_sources(
            {"Extensions/Share/X.swift": 'let name = "signing.p12"'})
        self.assertTrue(problems)

    def test_pairing_record_type_reference_is_not_credential_material(self) -> None:
        problems = check_bringup.check_extension_sources(
            {"Extensions/PacketTunnel/X.swift": "let pairingRecord: PairingRecord"})
        self.assertEqual(problems, [])

    def test_a_new_writer_into_the_shared_container_is_reported(self) -> None:
        source = (
            'let url = FileManager.default'
            '.containerURL(forSecurityApplicationGroupIdentifier: id)'
            '.appendingPathComponent("Tokens")')
        problems = check_bringup.check_shared_container({"KagiStore/New.swift": source})
        self.assertTrue(problems)

    def test_a_profile_in_the_shared_container_is_reported(self) -> None:
        source = (
            'let url = FileManager.default'
            '.containerURL(forSecurityApplicationGroupIdentifier: id)'
            '.appendingPathComponent("stored.mobileprovision")')
        problems = check_bringup.check_shared_container(
            {"Extensions/Widgets/Library/KagiStoreWidgets.swift": source})
        self.assertTrue(any("shared container" in problem for problem in problems))


class GuardCoverageTests(unittest.TestCase):
    """The Stage 1-4 guards must still have tests of their own, not just a memory."""

    EXPECTED = {
        "test_download_integrity.py": "DownloadIntegrityTests",
        "test_source_readiness.py": "downloadRefusals",
        "test_adapter_wiring.py": "PackageHandoffAdapter",
        "test_signing_router_audit.py": "allowPipelineFallback",
        "test_account_boundaries.py": "errorRemedy",
        "test_container_disclosure.py": "supportsGuestExecution",
    }

    def test_each_stage_still_has_its_contract_module(self) -> None:
        directory = REPO_ROOT / "scripts" / "tests"
        for filename, marker in self.EXPECTED.items():
            path = directory / filename
            self.assertTrue(path.exists(), f"{filename} is missing")
            self.assertIn(marker, path.read_text(encoding="utf-8"), filename)


if __name__ == "__main__":
    unittest.main()
