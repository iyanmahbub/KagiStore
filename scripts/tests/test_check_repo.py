"""Unit tests for scripts/check_repo.py."""

from __future__ import annotations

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
            "docs/website/assets/styles.css",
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
        # The single-sub-folder rule needs a realistic tree: a second
        # feature module beside Store, and more than one entry inside
        # Store itself (the real tree has both).
        (self.root / "KagiStore/Features/Search").mkdir(parents=True,
                                                        exist_ok=True)
        (self.root / "KagiStore/Features/Store/PackageOptionsSheet.swift")\
            .write_text("placeholder", encoding="utf-8")
        self.assertEqual(check_repo.check_layout(), [])

    def test_root_website_is_rejected(self) -> None:
        (self.root / "website").mkdir()
        problems = check_repo.check_layout()
        self.assertTrue(any("root-level website/" in problem for problem in problems))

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


class AuditDocTests(FixtureTree):
    def test_engineering_docs_may_name_reference_repositories(self) -> None:
        self.write("docs/engineering/source-implementation-evidence-matrix.md",
                   "Cloned barismd/BariStore at abc123 for inspection.")
        self.assertEqual(check_repo.check_tokens(), [])

    def test_research_workspace_is_fully_skipped(self) -> None:
        self.write(".research/repos/example/README.md",
                   "sideinstaller altload clone contents")
        (self.root / ".research" / "repos" / "lonely").mkdir(parents=True)
        self.assertEqual(check_repo.check_tokens(), [])
        self.assertFalse(any(".research" in str(p)
                             for p in check_repo.check_layout()))


class TokenTests(FixtureTree):
    def test_forbidden_token_is_caught(self) -> None:
        self.write("docs/note.md", "This mentions SideInstaller in passing.")
        violations = check_repo.check_tokens()
        self.assertEqual(len(violations), 1)
        self.assertIn("sideinstaller", str(violations[0]))

    def test_clean_file_passes(self) -> None:
        self.write("docs/note.md", "KagiStore merges sources and signs packages.")
        self.assertEqual(check_repo.check_tokens(), [])

    def test_case_insensitive_detection(self) -> None:
        self.write("app.py", "label = 'BARIStore'")
        violations = check_repo.check_tokens()
        self.assertEqual(len(violations), 1)


class RootWebsiteReferenceTests(FixtureTree):
    def test_docs_website_is_allowed(self) -> None:
        self.write("docs/page.md", "See docs/website/index.html for the site.")
        self.assertEqual(check_repo.check_root_website_refs(), [])

    def test_bare_website_path_is_rejected(self) -> None:
        self.write("docs/page.md", "Deploy from website/index.html please.")
        violations = check_repo.check_root_website_refs()
        self.assertEqual(len(violations), 1)

    def test_readme_tree_line_is_exempt(self) -> None:
        # README documents the layout, including the docs/website entry.
        self.write("README.md", "  website/           the only website")
        self.assertEqual(check_repo.check_root_website_refs(), [])


class LegacyMetadataTests(FixtureTree):
    def test_legacy_bundle_identifier_is_rejected(self) -> None:
        self.write("Info.plist", "<string>com.kagistore.app</string>")
        violations = check_repo.check_legacy_metadata()
        self.assertEqual(len(violations), 1)

    def test_current_bundle_identifier_is_accepted(self) -> None:
        self.write("Info.plist", "<string>app.kagistore.ios</string>")
        self.assertEqual(check_repo.check_legacy_metadata(), [])


class NamingTests(FixtureTree):
    def test_ai_era_identifier_is_caught(self) -> None:
        self.write("Kit/Thing.swift", "struct SmartCache { }")
        violations = check_repo.check_naming()
        self.assertEqual(len(violations), 1)
        self.assertIn("AI-era name", str(violations[0]))

    def test_ai_standalone_word_is_caught(self) -> None:
        self.write("Kit/Thing.swift", "// powered by AI today")
        self.assertEqual(len(check_repo.check_naming()), 1)

    def test_acronym_stem_is_not_flagged(self) -> None:
        self.write("Kit/Thing.swift", "/// AIA entries first, then OCSP.")
        self.assertEqual(check_repo.check_naming(), [])

    def test_infrastructure_naming_is_caught(self) -> None:
        self.write("docs/arch.md", "The Infrastructure layer handles this.")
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


class CollisionTests(FixtureTree):
    def test_sources_md_is_rejected(self) -> None:
        (self.root / "docs").mkdir(exist_ok=True)
        (self.root / "docs/SOURCES.md").write_text("# sources")
        violations = check_repo.check_collisions()
        self.assertTrue(any("SOURCES.md" in str(v) for v in violations))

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


class RealRepositoryTests(unittest.TestCase):
    """The checks must pass against the actual checkout."""

    def test_repository_passes(self) -> None:
        problems = check_repo.check_layout()
        violations = (check_repo.check_tokens()
                      + check_repo.check_root_website_refs()
                      + check_repo.check_legacy_metadata()
                      + check_repo.check_naming()
                      + check_repo.check_imports()
                      + check_repo.check_secret_logging()
                      + check_repo.check_boundaries())
        self.assertEqual(problems, [])
        self.assertEqual(violations, [])


if __name__ == "__main__":
    unittest.main()
