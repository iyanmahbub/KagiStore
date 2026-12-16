"""Unit tests for deterministic Swift autofixes and read-only preflight guards."""
from __future__ import annotations

import importlib.util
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

    def test_tweak_detail_view_uses_explicit_overview_section(self) -> None:
        source_path = ci_preflight.ROOT / "KagiStore/Features/Studio/TweakVault/TweakDetailView.swift"
        source = source_path.read_text(encoding="utf-8")
        self.assertEqual(
            ci_preflight.check_section_initializer_source(source_path.relative_to(ci_preflight.ROOT), source),
            [],
        )
        self.assertIn('Text("Overview")', source)
        self.assertIn("private var dependencyCount: Int", source)

    def test_section_guard_flags_only_title_shorthand_without_mutating_source(self) -> None:
        shorthand = 'var body: some View { List { Section("Overview") { Text("OK") } } }\n'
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


if __name__ == "__main__":
    unittest.main()
