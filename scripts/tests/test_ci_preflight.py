"""Unit tests for deterministic Swift autofixes and read-only preflight guards."""
from __future__ import annotations

import importlib.util
import re
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "ci-preflight.py"
spec = importlib.util.spec_from_file_location("ci_preflight", SCRIPT)
assert spec is not None and spec.loader is not None
ci_preflight = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ci_preflight)


class SafeSwiftFixTests(unittest.TestCase):
    def fix(self, source: str) -> str:
        return ci_preflight.fix_swift_source("Fixture.swift", source)

    def test_inserts_only_required_framework_imports_and_is_idempotent(self) -> None:
        source = """struct Fixture: View {
    let url: URL
    let package: AppPackage
    let validator: PreSignValidator
}
"""
        fixed = self.fix(source)
        self.assertIn("import SwiftUI\n", fixed)
        self.assertIn("import Foundation\n", fixed)
        self.assertIn("import Storage\n", fixed)
        self.assertIn("import Signing\n", fixed)
        self.assertEqual(self.fix(fixed), fixed)

    def test_adds_foundation_even_when_uikit_is_already_imported(self) -> None:
        self.assertEqual(self.fix("import UIKit\nlet endpoint: URL\n"), "import UIKit\nimport Foundation\nlet endpoint: URL\n")

    def test_observation_macro_does_not_add_unneeded_swiftui_import(self) -> None:
        source = "import Observation\n@Observable\nfinal class Fixture {}\n"
        self.assertEqual(self.fix(source), source)

    def test_adds_storage_for_swiftdata_model_types(self) -> None:
        source = "import SwiftUI\nfunc use(_ app: StoredLibraryApp) {}\n"
        fixed = self.fix(source)
        self.assertIn("import Storage\n", fixed)
        self.assertEqual(self.fix(fixed), fixed)

    def test_import_parser_handles_blank_lines_and_qualified_imports(self) -> None:
        source = """import SwiftUI

@testable import Storage
import struct Signing.RevocationGuardrail
import KagiStoreNetwork
"""
        self.assertEqual(
            ci_preflight.swift_imported_modules(source),
            {"SwiftUI", "Storage", "Signing", "KagiStoreNetwork"},
        )

    def test_read_only_import_guard_reports_missing_package_module(self) -> None:
        path = ci_preflight.ROOT / "KagiStore/Features/Discover/Sheets/AppDetailView+Presentation.swift"
        source = "var installed: StoredLibraryApp?\n"
        issues = ci_preflight.check_package_imports(path, source)
        self.assertEqual(len(issues), 1)
        self.assertIn("Storage", issues[0])

    def test_property_wrapper_names_do_not_trigger_package_imports(self) -> None:
        path = ci_preflight.ROOT / "KagiStore/Features/Settings/SettingsView.swift"
        source = "@State private var showingHelp = false\n"
        self.assertEqual(ci_preflight.check_package_imports(path, source), [])

    def test_swiftui_binding_does_not_trigger_signing_import(self) -> None:
        path = ci_preflight.ROOT / "KagiStore/App/NavigationShell.swift"
        source = "import SwiftUI\nlet value: Binding<Bool>\n"
        self.assertEqual(ci_preflight.check_package_imports(path, source), [])

    def test_adds_throws_only_for_unhandled_try_in_test_functions(self) -> None:
        source = """func testNeedsThrows() {
    let value = try loadValue()
}
func testAsyncNeedsThrows() async {
    try await loadValue()
}
func testDoCatchIsHandled() {
    do { try loadValue() } catch { }
}
func testThrowsAssertionIsHandled() {
    XCTAssertThrowsError(try loadValue())
    XCTAssertThrowsError { try loadValue() }
}
func testOptionalTryIsHandled() {
    _ = try? loadValue()
}
"""
        fixed = self.fix(source)
        self.assertIn("func testNeedsThrows() throws {", fixed)
        self.assertIn("func testAsyncNeedsThrows() async throws {", fixed)
        self.assertIn("func testDoCatchIsHandled() {", fixed)
        self.assertIn("func testThrowsAssertionIsHandled() {", fixed)
        self.assertIn("func testOptionalTryIsHandled() {", fixed)
        self.assertEqual(self.fix(fixed), fixed)

    def test_normalizes_certificate_cast_and_bare_decoder_encoder_types(self) -> None:
        source = """struct Fixture {
    var decoder: Decoder
    private(set) var storedEncoder: Encoder
    func decode(_ decoder: Decoder, using encoder: Encoder) {
        let certificate = unsafeBitCast(makePointer(), to: SecCertificate.self)
    }
}
"""
        fixed = self.fix(source)
        self.assertIn("var decoder: any Decoder", fixed)
        self.assertIn("private(set) var storedEncoder: any Encoder", fixed)
        self.assertIn("_ decoder: any Decoder", fixed)
        self.assertIn("encoder: any Encoder", fixed)
        self.assertIn("unsafeDowncast(makePointer(), to: SecCertificate.self)", fixed)
        self.assertNotIn("unsafeBitCast", fixed)
        self.assertEqual(self.fix(fixed), fixed)

    def test_normalizes_trailing_whitespace_and_single_final_newline(self) -> None:
        fixed = self.fix("let value = 1  \n\n\t\n")
        self.assertEqual(fixed, "let value = 1\n")
        self.assertEqual(self.fix(fixed), fixed)


class ReadOnlySwiftGuardTests(unittest.TestCase):
    path = Path("Fixture.swift")

    def test_repository_has_no_title_shorthand_section_initializers(self) -> None:
        self.assertEqual(ci_preflight.check_repository_section_headers(), [])

    def test_core_signing_models_are_not_misattributed_to_signing(self) -> None:
        relative = "KagiStoreCore/Sources/Core/CoreCodeSigner.swift"
        source = (ci_preflight.ROOT / relative).read_text(encoding="utf-8")
        self.assertNotIn("Signing", ci_preflight.missing_package_imports(relative, source))

    def test_swiftui_state_does_not_require_nested_macho_state_import(self) -> None:
        relative = "KagiStore/Features/Discover/Components/DiscoverShelfPreferencesSheet.swift"
        source = "import SwiftUI\\n@State private var value = false\\n"
        self.assertNotIn("KagiStoreMachO", ci_preflight.missing_package_imports(relative, source))

    def test_core_signer_target_does_not_depend_on_signing_engine(self) -> None:
        manifest = (ci_preflight.ROOT / "KagiStoreCore/Package.swift").read_text(encoding="utf-8")
        target = re.search(
            r'\.target\(\s*name: "CoreSigner",\s*dependencies: \[([^]]*)\]',
            manifest,
            re.DOTALL,
        )
        self.assertIsNotNone(target)
        assert target is not None
        self.assertNotIn('"Signing"', target.group(1))
        self.assertIn('"SigningModels"', target.group(1))

    def test_ignored_localization_artifacts_are_excluded(self) -> None:
        cache_path = ci_preflight.ROOT / ".cache/signing-audit/test/Base.lproj"
        self.assertTrue(ci_preflight.is_git_ignored_path(cache_path))

    def test_tweak_detail_view_uses_explicit_overview_section(self) -> None:
        source_path = ci_preflight.ROOT / "KagiStore/Features/Studio/TweakVault/TweakDetailView.swift"
        source = source_path.read_text(encoding="utf-8")
        self.assertEqual(
            ci_preflight.check_section_initializer_source(source_path.relative_to(ci_preflight.ROOT), source),
            [],
        )
        self.assertIn('Text("Overview")', source)
        self.assertIn("private var dependencyCount: Int", source)

    def test_section_guard_flags_literal_and_dynamic_title_shorthand(self) -> None:
        shorthand_cases = [
            'var body: some View { List { Section("Overview") { Text("OK") } } }\n',
            'var body: some View { List { Section(title) { Text("OK") } } }\n',
        ]
        for shorthand in shorthand_cases:
            original = shorthand
            issues = ci_preflight.check_section_initializer_source(self.path, shorthand)
            self.assertEqual(len(issues), 1)
            self.assertIn("Section { ... } header:", issues[0])
            self.assertEqual(shorthand, original)

        explicit = 'var body: some View { List { Section { Text("OK") } header: { Text("Overview") } } }\n'
        self.assertEqual(ci_preflight.check_section_initializer_source(self.path, explicit), [])

    def test_spotlight_guard_requires_nonisolated_or_sendable_callback(self) -> None:
        unsafe = """@MainActor
func publish() {
    index.indexSearchableItems(items) { error in }
}
"""
        self.assertEqual(len(ci_preflight.check_spotlight_callback_source(self.path, unsafe)), 1)

        nonisolated = """nonisolated func publish() async {
    index.indexSearchableItems(items) { error in }
}
"""
        sendable = """func publish() {
    index.deleteSearchableItems(withIdentifiers: ids) { @Sendable error in }
}
"""
        self.assertEqual(ci_preflight.check_spotlight_callback_source(self.path, nonisolated), [])
        self.assertEqual(ci_preflight.check_spotlight_callback_source(self.path, sendable), [])

    def test_switch_guard_flags_multistatement_nonvoid_bare_switch(self) -> None:
        unsafe = """func value() -> Int {
    let input = 1
    switch input { case 0: return 0; default: return 1 }
}
"""
        self.assertEqual(len(ci_preflight.check_bare_switch_return_source(self.path, unsafe)), 1)

        implicit_single_expression = """func value() -> Int {
    switch 1 { case 0: return 0; default: return 1 }
}
"""
        explicit_return = """func value() -> Int {
    let input = 1
    return switch input { case 0: 0; default: 1 }
}
"""
        void_with_closure_parameter = """func perform(_ transform: (Int) -> String) {
    let input = 1
    switch input { case 0: transform(0); default: transform(1) }
}
"""
        self.assertEqual(ci_preflight.check_bare_switch_return_source(self.path, implicit_single_expression), [])
        self.assertEqual(ci_preflight.check_bare_switch_return_source(self.path, explicit_return), [])
        self.assertEqual(ci_preflight.check_bare_switch_return_source(self.path, void_with_closure_parameter), [])


class DuplicateSwiftDeclarationGuardTests(unittest.TestCase):
    def test_flags_duplicate_method_and_property_declarations_in_same_scope(self) -> None:
        source = """struct Fixture {
    func encode(_ value: UInt32, into bytes: inout [UInt8]) {}
    func encode(_ value: UInt32, into bytes: inout [UInt8]) {}
    init(_ value: Int) {}
    init(_ value: Int) {}
    let first, payload: Data
    var payload: Data
}
"""
        issues = ci_preflight.duplicate_swift_declaration_issues(Path("Fixture.swift"), source)
        self.assertEqual(len(issues), 3)
        self.assertTrue(all("type/extension 'Fixture'" in issue for issue in issues))

    def test_allows_overloads_and_does_not_cross_nested_type_scopes(self) -> None:
        source = """struct Fixture {
    func encode(_ value: UInt32) {}
    func encode(_ value: Data) {}
    struct Nested {
        func encode(_ value: UInt32) {}
    }
}
"""
        self.assertEqual(
            ci_preflight.duplicate_swift_declaration_issues(Path("Fixture.swift"), source),
            [],
        )

    def test_repository_guard_scans_requested_swift_roots(self) -> None:
        issues = ci_preflight.check_repository_duplicate_swift_declarations()
        self.assertEqual(issues, [])


class CompressionLinkerSettingGuardTests(unittest.TestCase):
    def test_rejects_framework_and_requires_system_library_linkage(self) -> None:
        invalid = 'linkerSettings: [.linkedFramework("Compression")]'
        issues = ci_preflight.compression_linker_setting_issues(invalid)
        self.assertEqual(len(issues), 2)
        self.assertIn('.linkedLibrary("compression")', issues[0])
        self.assertIn("missing .linkedLibrary", issues[1])

    def test_accepts_the_compression_system_library(self) -> None:
        valid = 'linkerSettings: [.linkedLibrary("compression")]'
        self.assertEqual(ci_preflight.compression_linker_setting_issues(valid), [])

    def test_repository_package_uses_compression_library(self) -> None:
        manifest = (ci_preflight.ROOT / "KagiStoreCore/Package.swift").read_text(encoding="utf-8")
        self.assertEqual(ci_preflight.compression_linker_setting_issues(manifest), [])


class CrossTargetCGlobalSymbolGuardTests(unittest.TestCase):
    def test_reports_duplicate_external_functions_across_targets(self) -> None:
        manifest = '''let package = Package(targets: [
            .target(name: "First", path: "Sources/First"),
            .target(name: "Second", path: "Sources/Second")
        ])'''
        sources = {
            "First": {"one.c": "int shared_function(void) { return 1; }\nint shared_object = 1;\nstatic int private_symbol(void) { return 0; }\n"},
            "Second": {"two.c": "int shared_function(void) { return 2; }\nint shared_object = 2;\nstatic int private_symbol(void) { return 0; }\n"},
        }
        issues = ci_preflight.cross_target_c_global_symbol_issues(
            manifest, Path("/fixture"), source_overrides=sources
        )
        self.assertEqual(len(issues), 2)
        self.assertTrue(any("Duplicate external C symbol 'shared_function'" in issue for issue in issues))
        self.assertTrue(any("Duplicate external C symbol 'shared_object'" in issue for issue in issues))
        self.assertTrue(all("'First'" in issue and "'Second'" in issue for issue in issues))

    def test_repository_native_targets_have_unique_c_symbols(self) -> None:
        self.assertEqual(ci_preflight.check_cross_target_c_global_symbols(), [])


class SwiftPMMixedLanguageGuardTests(unittest.TestCase):
    def test_rejects_swift_and_c_sources_in_a_target(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            target = root / "Sources/Mixed"
            target.mkdir(parents=True)
            (target / "Feature.swift").write_text("struct Feature {}\n", encoding="utf-8")
            (target / "engine.c").write_text("int engine(void) { return 0; }\n", encoding="utf-8")
            manifest = '''let package = Package(targets: [
                .target(name: "Mixed", path: "Sources/Mixed")
            ])'''
            issues = ci_preflight.mixed_language_swiftpm_target_issues(manifest, root)
            self.assertEqual(len(issues), 1)
            self.assertIn("target 'Mixed' mixes Swift and C-family", issues[0])

    def test_checks_cpp_objective_c_and_swiftpm_declared_sources(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            target = root / "Sources/Explicit"
            target.mkdir(parents=True)
            filenames = ("feature.swift", "engine.cc", "engine.cpp", "engine.m", "engine.mm", "ignored.c")
            for filename in filenames:
                (target / filename).write_text("", encoding="utf-8")
            manifest = '''let package = Package(targets: [
                .target(name: "Explicit", path: "Sources/Explicit",
                        sources: ["feature.swift", "engine.cc", "engine.cpp", "engine.m", "engine.mm"],
                        exclude: ["ignored.c"])
            ])'''
            self.assertEqual(
                len(ci_preflight.mixed_language_swiftpm_target_issues(manifest, root)),
                1,
            )

    def test_accepts_separate_swift_and_c_targets_and_excludes(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            mixed = root / "Sources/SwiftOnly"
            mixed.mkdir(parents=True)
            (mixed / "feature.swift").write_text("", encoding="utf-8")
            (mixed / "Native").mkdir()
            (mixed / "Native/engine.cpp").write_text("", encoding="utf-8")
            manifest = '''let package = Package(targets: [
                .target(name: "SwiftOnly", path: "Sources/SwiftOnly", exclude: ["Native"]),
                .target(name: "Native", path: "Sources/Native")
            ])'''
            self.assertEqual(
                ci_preflight.mixed_language_swiftpm_target_issues(manifest, root),
                [],
            )


if __name__ == "__main__":
    unittest.main()
