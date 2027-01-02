"""Unit tests for scripts/swift_syntax.py.

The grammar is an optional dependency, so these tests drive the analyser with a
small stub parser and a temporary source tree. They assert the reporting rules —
what counts as a syntax error, what counts as a redeclaration, and how the
baseline suppresses and expires — not the grammar's own behaviour.
"""

from __future__ import annotations

import importlib.util
import json
import sys
import tempfile
import unittest
from dataclasses import dataclass, field
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]


def _load_module(name: str, path: Path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    # `@dataclass` resolves annotations through `sys.modules`, so the module has
    # to be registered before it executes.
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


swift_syntax = _load_module("swift_syntax", REPO_ROOT / "scripts" / "swift_syntax.py")


@dataclass
class StubNode:
    """The subset of a tree-sitter node the analyser reads."""

    type: str
    start_byte: int = 0
    end_byte: int = 0
    line: int = 0  # zero-based, like `start_point`
    is_missing: bool = False
    children: list["StubNode"] = field(default_factory=list)

    @property
    def start_point(self) -> tuple[int, int]:
        return (self.line, 0)


@dataclass
class StubTree:
    root_node: StubNode


def _source_file(*children: StubNode) -> StubTree:
    return StubTree(StubNode("source_file", children=list(children)))


def _declaration(
    name: str,
    *,
    keyword: str = "struct",
    line: int = 1,
    private: bool = False,
    fileprivate: bool = False,
    start_byte: int = 0,
) -> StubNode:
    """A declaration shaped like the grammar's `class_declaration`."""
    children: list[StubNode] = []
    # Mirrors the grammar: modifiers -> visibility_modifier -> the keyword.
    visibility: list[StubNode] = []
    if private:
        visibility.append(StubNode("visibility_modifier", children=[StubNode("private")]))
    if fileprivate:
        visibility.append(StubNode("visibility_modifier", children=[StubNode("fileprivate")]))
    if visibility:
        children.append(StubNode("modifiers", children=visibility))
    children.append(StubNode(keyword))
    children.append(
        StubNode("type_identifier", start_byte=start_byte, end_byte=start_byte + len(name))
    )
    return StubNode(swift_syntax.TYPE_DECLARATION, children=children, line=line)


def parse_declarations(source: bytes) -> StubTree:
    """Stub parser: one top-level declaration per non-empty line.

    The declaration name and its byte span come from the source itself, which is
    what the analyser decodes, so the fixture text is the single source of truth.
    """
    text = source.decode("utf-8", errors="replace")
    declarations: list[StubNode] = []
    offset = 0
    for index, raw in enumerate(text.splitlines(keepends=True)):
        stripped = raw.strip()
        if stripped:
            start = offset + raw.index(stripped)
            declarations.append(_declaration(stripped, line=index, start_byte=start))
        offset += len(raw)
    return _source_file(*declarations)


def parse_error(line: int = 1):
    """Stub parser: a file whose first derivation fails."""

    def parse(_source: bytes) -> StubTree:
        return StubTree(StubNode("source_file", children=[StubNode("ERROR", line=line - 1)]))

    return parse


def parse_clean(source: bytes = b"") -> StubTree:
    return parse_declarations(source)


class FixtureTree(unittest.TestCase):
    """A temporary checkout with an explicit module layout."""

    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.root = Path(self._tmp.name)
        self._original_roots = dict(swift_syntax.MODULE_ROOTS)
        swift_syntax.MODULE_ROOTS.clear()
        swift_syntax.MODULE_ROOTS.update(
            {
                "Alpha": ("Alpha/Sources",),
                "Beta": ("Beta",),
            }
        )

    def tearDown(self) -> None:
        swift_syntax.MODULE_ROOTS.clear()
        swift_syntax.MODULE_ROOTS.update(self._original_roots)
        self._tmp.cleanup()

    def write(self, relative: str, content: str = "Widget\n") -> Path:
        path = self.root / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content, encoding="utf-8")
        return path

    def collect(self, parse=parse_declarations, baseline=None, files=None):
        return swift_syntax.collect(
            swift_syntax.swift_files(self.root) if files is None else files,
            parse,
            baseline or {},
            root=self.root,
        )


class SyntaxErrorTests(FixtureTree):
    def test_clean_source_reports_nothing(self) -> None:
        analysis = swift_syntax.analyze_source(
            "Alpha/Sources/A.swift", b"Widget\n", parse_declarations
        )
        self.assertEqual(analysis.findings, [])
        self.assertEqual([item.name for item in analysis.declarations], ["Widget"])
        self.assertFalse(analysis.covered_by_baseline)

    def test_error_node_is_reported_once(self) -> None:
        analysis = swift_syntax.analyze_source(
            "Alpha/Sources/A.swift", b"", parse_error(line=13)
        )
        self.assertEqual(len(analysis.findings), 1)
        self.assertEqual(analysis.findings[0].line, 13)
        self.assertIn("cannot derive", analysis.findings[0].message)
        # A partially parsed tree never yields declarations to check.
        self.assertEqual(analysis.declarations, [])

    def test_missing_token_is_reported(self) -> None:
        tree = StubTree(
            StubNode(
                "source_file",
                children=[
                    StubNode(
                        "function_body",
                        children=[StubNode("}", is_missing=True, line=4)],
                    )
                ],
            )
        )
        analysis = swift_syntax.analyze_source(
            "Alpha/Sources/A.swift", b"", lambda _source: tree
        )
        self.assertEqual(len(analysis.findings), 1)
        self.assertEqual(analysis.findings[0].line, 5)

    def test_nested_declarations_are_not_top_level(self) -> None:
        tree = _source_file(
            StubNode(
                swift_syntax.TYPE_DECLARATION,
                children=[
                    StubNode("struct"),
                    StubNode("type_identifier", start_byte=0, end_byte=5),
                    StubNode(
                        "class_body",
                        children=[_declaration("Inner", start_byte=0)],
                    ),
                ],
            )
        )
        analysis = swift_syntax.analyze_source(
            "Alpha/Sources/A.swift", b"Outer", lambda _source: tree
        )
        self.assertEqual([item.name for item in analysis.declarations], ["Outer"])

    def test_first_error_line_is_reported(self) -> None:
        tree = StubTree(
            StubNode(
                "source_file",
                children=[
                    StubNode("class_declaration", children=[StubNode("ERROR", line=30)]),
                    StubNode("ERROR", line=3),
                ],
            )
        )
        self.assertEqual(swift_syntax.first_error_line(tree.root_node), 4)


class BaselineTests(FixtureTree):
    def test_baseline_suppresses_the_grammar_error(self) -> None:
        self.write("Alpha/Sources/A.swift")
        findings = self.collect(
            parse=parse_error(), baseline={"Alpha/Sources/A.swift": "known grammar gap"}
        )
        self.assertEqual(findings, [])

    def test_stale_baseline_entry_is_reported(self) -> None:
        self.write("Alpha/Sources/A.swift")
        findings = self.collect(
            baseline={"Alpha/Sources/A.swift": "known grammar gap"}
        )
        self.assertEqual(len(findings), 1)
        self.assertIn("stale", findings[0].message)

    def test_baseline_entry_for_a_missing_file_is_reported(self) -> None:
        findings = self.collect(baseline={"Gone/Sources/A.swift": "old gap"})
        self.assertEqual(len(findings), 1)
        self.assertIn("no longer exists", findings[0].message)

    def test_a_baselined_file_never_contributes_a_redeclaration(self) -> None:
        self.write("Alpha/Sources/A.swift", "Broken\n")
        self.write("Alpha/Sources/B.swift", "Clash\n")

        findings = swift_syntax.collect(
            [self.root / "Alpha/Sources/A.swift", self.root / "Alpha/Sources/B.swift"],
            lambda source: parse_error()(source)
            if source.startswith(b"Broken")
            else parse_declarations(source),
            {"Alpha/Sources/A.swift": "known grammar gap"},
            root=self.root,
        )
        self.assertEqual(findings, [])

    def test_baseline_requires_a_written_reason(self) -> None:
        path = self.root / "baseline.json"
        path.write_text(
            json.dumps({"files": {"Alpha/Sources/A.swift": ""}}), encoding="utf-8"
        )
        with self.assertRaises(SystemExit):
            swift_syntax.load_baseline(path)

    def test_baseline_rejects_a_non_object(self) -> None:
        path = self.root / "baseline.json"
        path.write_text(json.dumps({"files": []}), encoding="utf-8")
        with self.assertRaises(SystemExit):
            swift_syntax.load_baseline(path)

    def test_missing_baseline_file_is_empty(self) -> None:
        self.assertEqual(swift_syntax.load_baseline(self.root / "absent.json"), {})


class RedeclarationTests(FixtureTree):
    def test_duplicate_top_level_type_in_one_module_is_reported(self) -> None:
        self.write("Alpha/Sources/A.swift", "\n\n\nWidget\n")
        self.write("Alpha/Sources/B.swift", "Widget\n")
        findings = self.collect()
        self.assertEqual(len(findings), 1)
        self.assertIn("declared more than once in module Alpha", findings[0].message)
        self.assertEqual(findings[0].line, 4)

    def test_same_name_in_different_modules_is_allowed(self) -> None:
        self.write("Alpha/Sources/A.swift")
        self.write("Beta/B.swift")
        self.assertEqual(self.collect(), [])

    def test_file_scoped_declarations_may_repeat(self) -> None:
        self.write("Alpha/Sources/A.swift")
        self.write("Alpha/Sources/B.swift")
        for flag in ("private", "fileprivate"):
            with self.subTest(flag=flag):
                findings = self.collect(
                    parse=lambda source, flag=flag: _source_file(
                        _declaration("Helper", **{flag: True})
                    )
                )
                self.assertEqual(findings, [])

    def test_extensions_never_collide(self) -> None:
        self.write("Alpha/Sources/A.swift")
        self.write("Alpha/Sources/B.swift")
        findings = self.collect(
            parse=lambda _source: _source_file(_declaration("Widget", keyword="extension"))
        )
        self.assertEqual(findings, [])

    def test_three_copies_report_every_location(self) -> None:
        for name in ("A", "B", "C"):
            self.write(f"Alpha/Sources/{name}.swift")
        findings = self.collect()
        self.assertEqual(len(findings), 1)
        self.assertTrue(findings[0].path.endswith("A.swift"))
        self.assertEqual(findings[0].line, 1)
        for name in ("B", "C"):
            self.assertIn(f"{name}.swift:1", findings[0].message)


class LayoutTests(FixtureTree):
    def test_module_mapping_uses_the_longest_prefix(self) -> None:
        self.assertEqual(
            swift_syntax.module_for(self.root / "Alpha/Sources/Deep/A.swift", self.root),
            "Alpha",
        )
        self.assertEqual(swift_syntax.module_for(self.root / "Beta/B.swift", self.root), "Beta")
        self.assertIsNone(swift_syntax.module_for(self.root / "Elsewhere/C.swift", self.root))

    def test_package_manifests_get_a_private_namespace(self) -> None:
        self.assertEqual(
            swift_syntax.module_for(self.root / "Alpha/Package.swift", self.root),
            "package:Alpha",
        )

    def test_swift_files_skips_build_output(self) -> None:
        self.write("Alpha/Sources/A.swift")
        self.write("Alpha/.build/checkouts/B.swift")
        self.write("Beta/build/C.swift")
        self.write("Beta/README.md")
        relative = [
            path.relative_to(self.root).as_posix()
            for path in swift_syntax.swift_files(self.root)
        ]
        self.assertEqual(relative, ["Alpha/Sources/A.swift"])

    def test_a_sibling_directory_is_not_inside_the_module(self) -> None:
        # `Alpha/SourcesX` must not be read as part of `Alpha/Sources`.
        self.assertIsNone(
            swift_syntax.module_for(self.root / "Alpha/SourcesX/A.swift", self.root)
        )


class RealTreeTests(unittest.TestCase):
    """Repository expectations that hold without the grammar installed."""

    def test_every_swift_file_maps_to_a_module(self) -> None:
        unmapped = [
            path.relative_to(swift_syntax.REPO_ROOT).as_posix()
            for path in swift_syntax.swift_files()
            if swift_syntax.module_for(path) is None
        ]
        self.assertEqual(unmapped, [])

    def test_committed_baseline_is_readable_and_justified(self) -> None:
        for path, reason in swift_syntax.load_baseline().items():
            with self.subTest(path=path):
                self.assertTrue((swift_syntax.REPO_ROOT / path).is_file())
                self.assertGreater(len(reason.split()), 3)

    def test_signing_and_certificate_sources_are_covered(self) -> None:
        files = {
            path.relative_to(swift_syntax.REPO_ROOT).as_posix()
            for path in swift_syntax.swift_files()
        }
        for expected in (
            "KagiStoreKit/Sources/Signing/Engines/Core/Signing/CoreSigner.swift",
            "KagiStoreKit/Sources/Signing/Engines/Standard/Signing/StandardSigner.swift",
            "KagiStoreKit/Sources/Signing/Engines/Native/Signing/NativeSigner.swift",
            "KagiStoreKit/Sources/Signing/Verification/SigningOutput.swift",
            "KagiStoreKit/Sources/Certificates/CertificateProfileLifecycle.swift",
            "KagiStoreKit/Sources/Provisioning/Profiles/ProvisioningProfile.swift",
        ):
            with self.subTest(path=expected):
                self.assertIn(expected, files)


if __name__ == "__main__":
    unittest.main()


class RealGrammarInjectionTests(FixtureTree):
    """End-to-end gate behaviour with the real grammar.

    A gate is only worth having if it fails on a broken tree. These tests inject
    a known-invalid Swift file into a temporary tree and assert the gate rejects
    it, then assert the same tree passes once it is removed. They skip when the
    optional grammar is not installed, exactly as `make check` does.
    """

    def setUp(self) -> None:
        # Resolve the grammar before touching shared state: a skip raised inside
        # setUp never runs tearDown, which would leave the module map mutated.
        self.parse = swift_syntax._load_parser()
        if self.parse is None:
            self.skipTest("tree-sitter-swift is not installed")
        super().setUp()

    def test_gate_rejects_an_injected_syntax_error(self) -> None:
        self.write(
            "Alpha/Sources/Broken.swift",
            "func f() {\n    for name where name.hasSuffix(\".appex\") {\n        break\n    }\n}\n",
        )
        self.write("Alpha/Sources/Fine.swift", "struct Fine {}\n")
        findings = swift_syntax.collect(
            swift_syntax.swift_files(self.root), self.parse, {}, root=self.root
        )
        self.assertEqual(len(findings), 1, findings)
        self.assertEqual(findings[0].path, "Alpha/Sources/Broken.swift")
        self.assertIn("cannot derive", findings[0].message)

    def test_gate_passes_once_the_broken_file_is_fixed(self) -> None:
        path = self.write(
            "Alpha/Sources/Broken.swift",
            "func f() { for name in names where name.hasSuffix(\".appex\") { break } }\n",
        )
        self.write("Alpha/Sources/Fine.swift", "struct Fine {}\n")
        self.assertEqual(
            swift_syntax.collect(
                swift_syntax.swift_files(self.root), self.parse, {}, root=self.root
            ),
            [],
        )
        self.assertTrue(path.is_file())

    def test_gate_rejects_a_duplicate_top_level_type(self) -> None:
        self.write("Alpha/Sources/One.swift", "struct Shared {}\n")
        self.write("Alpha/Sources/Two.swift", "struct Shared {}\n")
        findings = swift_syntax.collect(
            swift_syntax.swift_files(self.root), self.parse, {}, root=self.root
        )
        self.assertEqual(len(findings), 1, findings)
        self.assertIn("declared more than once in module Alpha", findings[0].message)

    def test_two_compilation_branches_are_not_a_redeclaration(self) -> None:
        # `#if canImport(A) ... #else ... #endif` legitimately declares the same
        # type twice; only one branch ever compiles.
        self.write(
            "Alpha/Sources/Branches.swift",
            "#if canImport(Darwin)\n"
            "public struct Resolver {\n    let host: String\n}\n"
            "#else\n"
            "public struct Resolver {\n    let host: String\n    let port: Int\n}\n"
            "#endif\n",
        )
        self.assertEqual(
            swift_syntax.collect(
                swift_syntax.swift_files(self.root), self.parse, {}, root=self.root
            ),
            [],
        )

    def test_the_same_name_outside_a_branch_is_still_a_redeclaration(self) -> None:
        self.write("Alpha/Sources/A.swift", "struct Duplicate {}\n")
        self.write(
            "Alpha/Sources/B.swift",
            "#if canImport(Darwin)\nstruct Conditional {}\n#endif\nstruct Duplicate {}\n",
        )
        findings = swift_syntax.collect(
            swift_syntax.swift_files(self.root), self.parse, {}, root=self.root
        )
        self.assertEqual(len(findings), 1, findings)
        self.assertIn("declared more than once", findings[0].message)

    def test_a_stale_baseline_entry_is_a_notice_not_a_failure(self) -> None:
        self.write("Alpha/Sources/Fine.swift", "struct Fine {}\n")
        findings = swift_syntax.collect(
            swift_syntax.swift_files(self.root),
            self.parse,
            {"Alpha/Sources/Fine.swift": "a construct the grammar used to want help with"},
            root=self.root,
        )
        self.assertEqual(len(findings), 1, findings)
        self.assertTrue(findings[0].notice)
        self.assertIn("stale", findings[0].message)
        self.assertTrue(findings[0].format().startswith("[swift-notice]"))

    def test_baseline_covers_a_real_grammar_gap(self) -> None:
        # `if await x { ... }` is valid Swift that older grammars cannot derive,
        # so it is the shape the committed baseline exists for.
        self.write(
            "Alpha/Sources/Awaiting.swift",
            "func f() async {\n    if await gate.count > 0 { return }\n}\n",
        )
        relative = "Alpha/Sources/Awaiting.swift"
        findings = swift_syntax.collect(
            swift_syntax.swift_files(self.root), self.parse, {}, root=self.root
        )
        # Whether this is a gap is a property of the installed grammar, not of
        # this repository: a newer tree-sitter-swift derives the shape and the
        # baseline entry for it becomes stale rather than wrong. The pinned
        # version in CI still exercises the suppression path below; a machine
        # with a newer grammar must not fail here, and must not silently lose
        # the suppression check either — so the stale-baseline path is what this
        # test verifies once the grammar has closed the gap.
        if not findings:
            stale = swift_syntax.collect(
                swift_syntax.swift_files(self.root),
                self.parse,
                {relative: "await in a condition"},
                root=self.root,
            )
            self.assertEqual(len(stale), 1, stale)
            self.assertIn("baseline entry is stale", stale[0].message)
            return
        self.assertEqual(len(findings), 1, findings)
        self.assertEqual(
            swift_syntax.collect(
                swift_syntax.swift_files(self.root), self.parse, {relative: "await in a condition"},
                root=self.root,
            ),
            [],
        )
