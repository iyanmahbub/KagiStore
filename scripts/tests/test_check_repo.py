"""Unit tests for scripts/check_repo.py."""

from __future__ import annotations

import hashlib
import importlib.util
import sys
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]


def _load_module(name: str, path: Path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


check_repo = _load_module("check_repo", REPO_ROOT / "scripts" / "check_repo.py")


class FixtureTree(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.root = Path(self._tmp.name)
        self._original_root = check_repo.REPO_ROOT
        check_repo.REPO_ROOT = self.root

    def tearDown(self) -> None:
        check_repo.REPO_ROOT = self._original_root
        self._tmp.cleanup()

    def write(self, relative: str, content: str) -> Path:
        path = self.root / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content, encoding="utf-8")
        return path


class LayoutTests(FixtureTree):
    def test_clean_layout_passes(self) -> None:
        for required in check_repo.REQUIRED_LAYOUT if hasattr(check_repo, "REQUIRED_LAYOUT") else [
            "docs/website/index.html",
            "docs/website/install.html",
            "docs/website/source.json",
            "docs/website/assets/site.css",
            "KagiStoreKit/Package.swift",
            "project.yml",
            "README.md",
            ".github/workflows/ci.yml",
            ".github/workflows/pages.yml",
            ".github/workflows/unsigned-ipa.yml",
        ]:
            self.write(required, "placeholder")
        for required_dir in getattr(check_repo, "REQUIRED_DIRS", []):
            (self.root / required_dir).mkdir(parents=True, exist_ok=True)
        # The real docs/ tree holds the site beside its own README, engineering
        # and signing records, so its layout rule sees more than one entry.
        self.write("docs/README.md", "placeholder")
        # The single-sub-folder rule needs a realistic tree: a second
        # feature module beside Store, and more than one entry inside
        # Store itself (the real tree has both).
        (self.root / "KagiStore/Features/Search").mkdir(parents=True,
                                                        exist_ok=True)
        (self.root / "KagiStore/Features/Store/PackageOptionsSheet.swift")\
            .write_text("placeholder", encoding="utf-8")
        self.assertEqual(check_repo.check_layout(), [])

    def test_retired_nested_content_folder_is_rejected(self) -> None:
        (self.root / check_repo.FORMER_CONTENT_PATH).mkdir(parents=True)
        problems = check_repo.check_layout()
        self.assertTrue(any("retired nested content directory" in problem for problem in problems))

    def test_engineering_provenance_docs_are_allowed(self) -> None:
        (self.root / "docs/engineering").mkdir(parents=True)
        problems = check_repo.check_layout()
        self.assertFalse(any("docs/engineering" in problem for problem in problems))

    def test_tracked_root_hook_folder_is_allowed(self) -> None:
        (self.root / check_repo.LOCAL_HOOK_DIR).mkdir()
        problems = check_repo.check_layout()
        self.assertFalse(any("local hook directory is prohibited" in problem for problem in problems))

    def test_nested_local_hook_folder_is_rejected(self) -> None:
        (self.root / "nested" / check_repo.LOCAL_HOOK_DIR).mkdir(parents=True)
        problems = check_repo.check_layout()
        self.assertTrue(any("local hook directory is prohibited" in problem for problem in problems))

    def test_instruction_file_is_rejected(self) -> None:
        self.write("nested/" + check_repo.INSTRUCTION_FILE_NAME, "instructions")
        problems = check_repo.check_layout()
        self.assertTrue(any("instruction file is prohibited" in problem for problem in problems))

    def test_missing_required_file_is_reported(self) -> None:
        problems = check_repo.check_layout()
        self.assertTrue(any("missing required file" in problem for problem in problems))

    def test_nested_wrapper_folder_is_rejected(self) -> None:
        (self.root / "KagiStoreKit/Sources/KagiStoreKit").mkdir(parents=True)
        problems = check_repo.check_layout()
        self.assertTrue(any("nested wrapper" in problem for problem in problems))

    def test_nested_tests_wrapper_folder_is_rejected(self) -> None:
        (self.root / "KagiStoreKit/Tests/KagiStoreKitTests").mkdir(parents=True)
        problems = check_repo.check_layout()
        self.assertTrue(any("nested wrapper" in problem for problem in problems))

    def test_loose_workflow_yml_is_rejected(self) -> None:
        (self.root / ".github").mkdir()
        (self.root / ".github/ci.yml").write_text("name: x")
        problems = check_repo.check_layout()
        self.assertTrue(any("directly under .github/" in problem
                            for problem in problems))

    def test_extra_workflow_file_is_rejected(self) -> None:
        (self.root / ".github/workflows").mkdir(parents=True)
        (self.root / ".github/workflows/extra.yml").write_text("name: x")
        problems = check_repo.check_layout()
        self.assertTrue(any("only ci.yml" in problem for problem in problems))

    def test_signed_anisette_catalog_workflow_is_allowed(self) -> None:
        (self.root / ".github/workflows").mkdir(parents=True)
        (self.root / ".github/workflows/sign-anisette-catalog.yml").write_text("name: x")
        problems = check_repo.check_layout()
        self.assertFalse(any("may hold only" in problem for problem in problems))

    def test_loose_file_under_sources_is_rejected(self) -> None:
        (self.root / "KagiStoreKit/Sources").mkdir(parents=True)
        (self.root / "KagiStoreKit/Sources/stray.swift").write_text("")
        problems = check_repo.check_layout()
        self.assertTrue(any("only subsystem folders" in problem
                            for problem in problems))

    def test_lone_subfolder_is_rejected(self) -> None:
        (self.root / "lonely/child").mkdir(parents=True)
        problems = check_repo.check_layout()
        self.assertTrue(any("exactly one sub-folder" in problem
                            for problem in problems))

    def test_single_file_folder_is_allowed(self) -> None:
        (self.root / "lonely").mkdir(parents=True)
        (self.root / "lonely/file.swift").write_text("")
        (self.root / "other").mkdir()
        problems = [p for p in check_repo.check_layout() if "lonely" in p]
        self.assertEqual([], problems)


class TokenTests(FixtureTree):
    def test_digest_match_detects_retired_identifier(self) -> None:
        original = check_repo.FORBIDDEN_TOKEN_HASHES
        token = "neutral-marker"
        check_repo.FORBIDDEN_TOKEN_HASHES = {
            (len(token), hashlib.sha256(token.encode("utf-8")).hexdigest())
        }
        try:
            self.write("source.swift", f"let value = {token}")
            self.assertEqual(len(check_repo.check_tokens()), 1)
        finally:
            check_repo.FORBIDDEN_TOKEN_HASHES = original

    def test_clean_file_passes(self) -> None:
        self.write("readme.md", "KagiStore merges sources and signs packages.")
        self.assertEqual(check_repo.check_tokens(), [])

    def test_legal_notice_can_record_required_source_attribution(self) -> None:
        original = check_repo.FORBIDDEN_TOKEN_HASHES
        token = "neutral-marker"
        check_repo.FORBIDDEN_TOKEN_HASHES = {
            (len(token), hashlib.sha256(token.encode("utf-8")).hexdigest())
        }
        try:
            self.write("NOTICE", f"Required attribution: {token}")
            self.assertEqual(check_repo.check_tokens(), [])
            self.write("KagiStore/source.swift", f"let value = {token}")
            self.assertEqual(len(check_repo.check_tokens()), 1)
        finally:
            check_repo.FORBIDDEN_TOKEN_HASHES = original

    def test_provenance_documents_can_record_retired_identifiers(self) -> None:
        original = check_repo.FORBIDDEN_TOKEN_HASHES
        token = "neutral-marker"
        check_repo.FORBIDDEN_TOKEN_HASHES = {
            (len(token), hashlib.sha256(token.encode("utf-8")).hexdigest())
        }
        try:
            self.write("docs/engineering/phase-2-reference-evidence.md", token)
            self.write("docs/installation/phase-4-reference-evidence.md", token)
            self.write("docs/research/apple-account-anisette-lifecycle.md", token)
            self.write("docs/signing/phase-3-reference-evidence.md", token)
            self.write("docs/engineering/implementation/reference-parity.md", token)
            self.assertEqual(check_repo.check_tokens(), [])
            self.write("KagiStore/source.swift", f"let value = {token}")
            self.assertEqual(len(check_repo.check_tokens()), 1)
        finally:
            check_repo.FORBIDDEN_TOKEN_HASHES = original


class SecretMaterialTests(FixtureTree):
    def test_private_key_marker_is_rejected(self) -> None:
        marker = "-----BEGIN " + "PRIVATE KEY" + "-----"
        self.write("secret.pem", marker)
        violations = check_repo.check_embedded_secrets()
        self.assertEqual(len(violations), 1)

    def test_ordinary_configuration_is_allowed(self) -> None:
        self.write("settings.txt", "APP_DISPLAY_NAME = KagiStore")
        self.assertEqual(check_repo.check_embedded_secrets(), [])


class CommitMarkerTests(FixtureTree):
    def test_disallowed_marker_is_rejected(self) -> None:
        self.assertEqual(
            check_repo.check_commit_message(
                "fix: preserve state\n\n" + "-".join(("Signed", "off", "by")) + ": Example"),
            ["-".join(("Signed", "off", "by")) + ": Example"],
        )

    def test_normal_commit_body_is_allowed(self) -> None:
        self.assertEqual(check_repo.check_commit_message("fix: preserve state\n\nValidate before writing."), [])

    def test_all_coauthor_trailers_are_rejected(self) -> None:
        marker = "Co-authored-by: Example <example@example.invalid>"
        self.assertEqual(
            check_repo.check_commit_message("fix: preserve state\n\n" + marker),
            [marker],
        )


class LegacyMetadataTests(FixtureTree):
    def test_legacy_bundle_identifier_is_rejected(self) -> None:
        self.write("Info.plist", "<string>com.kagistore.app</string>")
        violations = check_repo.check_legacy_metadata()
        self.assertEqual(len(violations), 1)

    def test_current_bundle_identifier_is_accepted(self) -> None:
        self.write("Info.plist", "<string>app.kagistore.ios</string>")
        self.assertEqual(check_repo.check_legacy_metadata(), [])


class NamingTests(FixtureTree):
    def test_infrastructure_naming_is_caught(self) -> None:
        self.write("arch.md", "The Infrastructure layer handles this.")
        violations = check_repo.check_naming()
        self.assertEqual(len(violations), 1)
        self.assertIn("Infrastructure", str(violations[0]))

    def test_clean_names_pass(self) -> None:
        self.write("Kit/Thing.swift", "struct CodeSigner { }")
        self.assertEqual(check_repo.check_naming(), [])


class StaleNameTests(FixtureTree):
    def test_stale_engine_names_are_caught(self) -> None:
        self.write("Kit/Thing.swift", "let x: SigningEngine? = nil")
        violations = check_repo.check_stale_names()
        self.assertEqual(len(violations), 1)
        self.assertIn("stale name", str(violations[0]))

    def test_current_names_pass(self) -> None:
        self.write("Kit/Thing.swift",
                   "let signer: CodeSigner? = nil\n"
                   "let mode = SigningBackendSelection.automatic")
        self.assertEqual(check_repo.check_stale_names(), [])

    def test_audit_attribution_does_not_trigger_stale_product_name_rule(self) -> None:
        token = next(iter(check_repo.STALE_ENGINE_TOKENS))
        self.write("docs/engineering/source-audit.md", f"Observed {token} in source.")
        self.assertEqual(check_repo.check_stale_names(), [])
        self.write("KagiStore/Feature.swift", f"let value = {token}")
        self.assertEqual(len(check_repo.check_stale_names()), 1)


class CollisionTests(FixtureTree):
    def test_file_directory_collision_is_caught(self) -> None:
        (self.root / "Kit").mkdir(parents=True)
        (self.root / "Kit/Thing.swift").write_text("")
        (self.root / "Kit/Thing").mkdir()
        violations = check_repo.check_collisions()
        self.assertTrue(any("collision" in str(v) for v in violations))

    def test_self_nesting_directory_is_caught(self) -> None:
        (self.root / "Kit/CMS/CMS").mkdir(parents=True)
        violations = check_repo.check_collisions()
        self.assertTrue(any("nests inside itself" in str(v)
                            for v in violations))

    def test_package_target_root_may_host_same_named_subsystem(self) -> None:
        # The flat layout: Sources/Sources is the feed subsystem under
        # the target root, not a botched move.
        (self.root / "Pkg/Sources/Sources").mkdir(parents=True)
        (self.root / "Pkg/Package.swift").write_text("// package")
        self.assertEqual(check_repo.check_collisions(), [])


class ImportTests(FixtureTree):
    def test_third_party_import_is_caught(self) -> None:
        self.write("Kit/Thing.swift", "import SomeVendorSDK")
        violations = check_repo.check_imports()
        self.assertEqual(len(violations), 1)
        self.assertIn("third-party import", str(violations[0]))

    def test_apple_and_first_party_imports_pass(self) -> None:
        self.write("Kit/Thing.swift", "import Darwin\nimport SwiftUI\nimport KagiStoreKit")
        self.write("AppTests/T.swift", "@testable import KagiStore")
        self.write("KagiStoreKit/Sources/Devices/Network.swift", "import NetworkExtension")
        self.assertEqual(check_repo.check_imports(), [])

    def test_swiftui_is_rejected_in_kit_sources(self) -> None:
        self.write("KagiStoreKit/Sources/Feature.swift", "import SwiftUI")
        violations = check_repo.check_imports()
        self.assertEqual(len(violations), 1)
        self.assertIn("must not import UI framework SwiftUI", str(violations[0]))

    def test_all_ui_frameworks_are_rejected_in_core_sources(self) -> None:
        for framework in ("UIKit", "AppKit", "WatchKit"):
            self.write("KagiStoreKit/Sources/Feature.swift", f"import {framework}")
            violations = check_repo.check_imports()
            self.assertEqual(len(violations), 1)
            self.assertIn("UI framework", str(violations[0]))
            (self.root / "KagiStoreKit/Sources/Feature.swift").unlink()

    def test_app_cannot_bypass_package_with_low_level_c_modules(self) -> None:
        self.write("KagiStore/Thing.swift", "import CPKCS12Fallback")
        violations = check_repo.check_imports()
        self.assertEqual(len(violations), 1)
        self.assertIn("low-level C module", str(violations[0]))

    def test_package_and_app_self_imports_are_rejected(self) -> None:
        self.write("KagiStoreKit/Sources/Thing.swift", "import KagiStoreKit")
        self.write("KagiStore/Thing.swift", "import KagiStore")
        violations = check_repo.check_imports()
        self.assertEqual(len(violations), 2)
        self.assertTrue(all("must not import" in str(item) for item in violations))

    def test_testable_import_passes(self) -> None:
        self.write("Tests/T.swift", "@testable import KagiStoreKit")
        self.assertEqual(check_repo.check_imports(), [])


class CompositionRootTests(FixtureTree):
    def test_service_construction_outside_root_is_rejected(self) -> None:
        self.write("KagiStore/Features/Library/LibraryView.swift",
                   "let inspector = IPAInspector()")
        violations = check_repo.check_composition_root()
        self.assertEqual(len(violations), 1)
        self.assertIn("must be constructed in AppEnvironment", str(violations[0]))

    def test_composition_root_may_construct_services(self) -> None:
        self.write("KagiStore/App/Environment/AppEnvironment.swift",
                   "let inspector = IPAInspector()")
        self.assertEqual(check_repo.check_composition_root(), [])

    def test_extensions_cannot_construct_parallel_services(self) -> None:
        self.write("Extensions/AppIntents/Install.swift",
                   "let queue = InstallQueue(pipeline: pipeline)")
        self.assertEqual(len(check_repo.check_composition_root()), 1)


class SecretLoggingTests(FixtureTree):
    def test_password_in_log_is_caught(self) -> None:
        self.write("Kit/Thing.swift",
                   'log.info("auth", "password was \(password)")')
        violations = check_repo.check_secret_logging()
        self.assertEqual(len(violations), 1)
        self.assertIn("secret in log output", str(violations[0]))

    def test_token_in_print_is_caught(self) -> None:
        self.write("Kit/Thing.swift", 'print("token \(token)")')
        self.assertEqual(len(check_repo.check_secret_logging()), 1)

    def test_keychain_write_is_allowed(self) -> None:
        self.write("Kit/Thing.swift",
                   'try vault.store(string: password, forKey: key)')
        self.assertEqual(check_repo.check_secret_logging(), [])

    def test_masked_log_is_allowed(self) -> None:
        self.write("Kit/Thing.swift",
                   'log.info("auth", "Signed in as \(maskedEmail)")')
        self.assertEqual(check_repo.check_secret_logging(), [])


class BoundaryTests(FixtureTree):
    def test_unknown_kit_subsystem_is_caught(self) -> None:
        (self.root / "KagiStoreKit/Sources/WidgetFactory")\
            .mkdir(parents=True)
        violations = check_repo.check_boundaries()
        self.assertTrue(any("unknown KagiStoreKit subsystem" in str(v)
                            for v in violations))

    def test_unknown_signing_folder_is_caught(self) -> None:
        (self.root / "KagiStoreKit/Sources/Signing/Widgets")\
            .mkdir(parents=True)
        violations = check_repo.check_boundaries()
        self.assertTrue(any("unknown Signing folder" in str(v)
                            for v in violations))

    def test_unknown_engine_folder_is_caught(self) -> None:
        (self.root / "KagiStoreKit/Sources/Signing/Engines/Magic")\
            .mkdir(parents=True)
        violations = check_repo.check_boundaries()
        self.assertTrue(any("unknown Signing/Engines folder" in str(v)
                            for v in violations))

    def test_unknown_feature_module_is_caught(self) -> None:
        (self.root / "KagiStore/Features/Mascots").mkdir(parents=True)
        violations = check_repo.check_boundaries()
        self.assertTrue(any("unknown feature module" in str(v)
                            for v in violations))

    def test_app_management_feature_module_is_allowed(self) -> None:
        (self.root / "KagiStore/Features/AppManagement").mkdir(parents=True)
        violations = check_repo.check_boundaries()
        self.assertFalse(any("unknown feature module" in str(v)
                             for v in violations))

    def test_engine_referencing_install_pipeline_is_caught(self) -> None:
        self.write(
            "KagiStoreKit/Sources/Signing/Engines/Core/E.swift",
            "let pipeline: InstallPipeline? = nil")
        violations = check_repo.check_boundaries()
        self.assertTrue(any("installation machinery" in str(v)
                            for v in violations))

    def test_installation_referencing_signing_primitives_is_caught(self) -> None:
        self.write(
            "KagiStoreKit/Sources/Installation/InstallationService/P.swift",
            "let builder = CodeSignatureBuilder.self")
        violations = check_repo.check_boundaries()
        self.assertTrue(any("signing primitives" in str(v)
                            for v in violations))

    def test_wiring_through_contract_is_allowed(self) -> None:
        self.write(
            "KagiStoreKit/Sources/Installation/InstallationService/P.swift",
            "private let signer: CodeSigner\nfunc f() { _ = signer }")
        self.assertEqual(check_repo.check_boundaries(), [])


class ProductIdentityTests(FixtureTree):
    def test_distinct_target_product_settings_pass(self) -> None:
        sections = []
        for target, settings in check_repo.XCODE_PRODUCT_IDENTITY.items():
            lines = [f"  {target}:", "    settings:", "      base:"]
            lines.extend(f"        {key}: {value}" for key, value in settings.items())
            sections.extend(lines)
        content = "targets:\n" + "\n".join(sections) + "\nschemes:\n"
        self.write("project.yml", content)
        self.assertEqual(check_repo.check_xcode_product_identity(), [])

    def test_duplicate_or_missing_target_identity_is_rejected(self) -> None:
        sections = []
        for target, settings in check_repo.XCODE_PRODUCT_IDENTITY.items():
            lines = [f"  {target}:", "    settings:", "      base:"]
            lines.extend(f"        {key}: {value}" for key, value in settings.items())
            sections.extend(lines)
        content = "targets:\n" + "\n".join(sections) + "\nschemes:\n"
        content = content.replace(
            "PRODUCT_NAME: KagiStoreShare", "PRODUCT_NAME: KagiStoreWidgets")
        self.write("project.yml", content)
        problems = check_repo.check_xcode_product_identity()
        self.assertTrue(any("PRODUCT_NAME" in problem for problem in problems))
        self.assertTrue(any("must be distinct" in problem for problem in problems))


class RealRepositoryTests(unittest.TestCase):
    """The checks must pass against the actual checkout."""

    def test_repository_passes(self) -> None:
        problems = check_repo.check_layout() + check_repo.check_xcode_product_identity()
        violations = (check_repo.check_tokens()
                      + check_repo.check_legacy_metadata()
                      + check_repo.check_naming()
                      + check_repo.check_imports()
                      + check_repo.check_secret_logging()
                      + check_repo.check_embedded_secrets()
                      + check_repo.check_boundaries())
        self.assertEqual(problems, [])
        self.assertEqual(violations, [])


if __name__ == "__main__":
    unittest.main()


class CMSObjectIdentifierTests(unittest.TestCase):
    """The SignedData identifier is spelled once, in its constant."""

    def test_the_literal_appears_only_in_its_own_constant(self) -> None:
        for path in (REPO_ROOT / "KagiStoreKit" / "Sources").rglob("*.swift"):
            if path.name == "DER.swift":
                continue
            self.assertNotIn(
                "1.2.840.113549.1.7.2", path.read_text(encoding="utf-8"),
                f"{path} spells the CMS SignedData identifier instead of the constant")

    def test_the_three_cms_files_use_the_constant(self) -> None:
        for relative in (
            "KagiStoreKit/Sources/Provisioning/Profiles/ProvisioningProfile.swift",
            "KagiStoreKit/Sources/Provisioning/Profiles/CMS/ProfileCMSVerifier.swift",
            "KagiStoreKit/Sources/Signing/Preparation/CMSSigner.swift",
        ):
            self.assertIn("CMSObjectIdentifier.signedData",
                          (REPO_ROOT / relative).read_text(encoding="utf-8"), relative)
